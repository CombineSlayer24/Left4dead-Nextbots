-- infectedflee.lua
-- Port of game/server/terror/zombiebot/infected/infectedflee.cpp / .h
--====== Copyright © 1996-2005, Valve Corporation, All rights reserved. =======
--
-- Purpose: Fleeing behavior for common infected
--
--=============================================================================

local z_Infected_debug = CreateConVar( "z_Infected_debug", "0", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )

-- GMod: max number of nav areas visited when searching for a place to flee to (replaces TheEscapeRoute)
local FLEE_MAX_SEARCH_AREAS = 1500
-- GMod: only targets within this range count as "the survivors" we are fleeing from
local FLEE_THREAT_RANGE = 4000
-- GMod: max number of survivor areas tested for visibility in the path cost
local FLEE_MAX_SURVIVOR_AREAS = 8

--------------------------------------------------------------------------------------------------------------
-- GMod: ILocomotion::IsAttemptingToMove. Path movement goes through the engine locomotor directly, so a valid
-- path counts as attempting to move, as does an Approach() during the last quarter second.
local function IsAttemptingToMove( mover, path )
	if path and path:IsValid() then return true end
	return CurTime() - ( mover.m_lastApproachTime or -1000 ) < 0.25
end

--------------------------------------------------------------------------------------------------------------
-- Gather the positions/areas of the "survivor team" (valid targets near us).
-- Returns average position of non-incapacitated survivors (or nil) and a list of their nav areas.
local function GatherSurvivors( me )
	local myPos = me:GetPos()
	local rangeSq = FLEE_THREAT_RANGE * FLEE_THREAT_RANGE
	local sum, count = Vector( 0, 0, 0 ), 0
	local areas = {}

	Terror.ForEachTarget( function( ent )
		local pos = ent:GetPos()
		if pos:DistToSqr( myPos ) > rangeSq then return end

		-- AverageFlowDistance::IGNORE_INCAPACITATED
		if not Terror.IsIncapacitated( ent ) then
			sum:Add( pos )
			count = count + 1
		end

		if #areas < FLEE_MAX_SURVIVOR_AREAS then
			local area = Terror.GetLastKnownArea( ent )
			if area then areas[ #areas + 1 ] = area end
		end
	end )

	return ( count > 0 ) and ( sum / count ) or nil, areas
end

--------------------------------------------------------------------------------------------------------------
--[[
* Pathfinding cost functor for fleeing infected.  They want to be hidden, follow the flow, and don't like climbing.
--]]
local function InfectedFleePathCost( me, survivorAreas )
	local mover = me:GetLocomotionInterface()

	local function IsCompletelyVisibleToSurvivorTeam( area )
		for _, s in ipairs( survivorAreas ) do
			if s == area or ( s.IsCompletelyVisible and s:IsCompletelyVisible( area ) ) then return true end
		end
		return false
	end

	local function IsPotentiallyVisibleToSurvivorTeam( area )
		for _, s in ipairs( survivorAreas ) do
			if s.IsPotentiallyVisible and s:IsPotentiallyVisible( area ) then return true end
		end
		return false
	end

	return function( goal, fromArea, ladder, elevator, length )
		-- check if we can use this area
		if mover:IsAreaTraversable( goal ) then
			if fromArea == nil then
				-- first area in path, no cost
				return 0.0
			else
				-- compute distance traveled along path so far
				local range
				local flCostMultiplier = 1.0
				local pGoalArea = goal

				if ladder then
					-- much slower to go down a ladder than to just jump
					if pGoalArea:GetCenter().z < fromArea:GetCenter().z then
						flCostMultiplier = flCostMultiplier * 3.0
					else
						flCostMultiplier = flCostMultiplier * 20.0
					end

					range = ladder:GetLength()
				else
					-- (GMod nav areas have no door association - TerrorNavArea::GetDoor() check dropped)

					-- Don't path through crouch areas
					if pGoalArea:HasAttributes( NAV_MESH_CROUCH ) then
						return -1
					end

					local deltaZ = fromArea:ComputeAdjacentConnectionHeightChange( pGoalArea )

					if deltaZ > mover:GetMaxJumpHeight() then
						-- too high to jump
						return -1.0
					end

					-- penalize climbing
					if deltaZ > mover:GetStepHeight() then
						flCostMultiplier = flCostMultiplier * 20.0
					end

					-- Try to break the survivors' sight-lines
					if IsCompletelyVisibleToSurvivorTeam( pGoalArea ) then
						flCostMultiplier = flCostMultiplier * 10.0
					elseif IsPotentiallyVisibleToSurvivorTeam( pGoalArea ) then
						flCostMultiplier = flCostMultiplier * 5.0
					end

					-- (HasAvoidanceObstacle / NAV_BREAKABLEWALL have no GMod equivalent)

					-- avoid nav areas marked to avoid
					if pGoalArea:HasAttributes( NAV_MESH_AVOID ) then
						flCostMultiplier = flCostMultiplier * 10.0
					end

					-- 'range' is cost of moving between these areas
					range = ( length > 0.0 ) and length or ( pGoalArea:GetCenter() - fromArea:GetCenter() ):Length()

					-- include between-area link cost
					range = range + math.abs( deltaZ )
				end

				return range * flCostMultiplier + fromArea:GetCostSoFar()
			end
		else
			return -1.0
		end
	end
end

--------------------------------------------------------------------------------------------------------------
-- GMod replacement for TheEscapeRoute()->GetAreaFromFlow(): GMod has no escape route / flow distances, so walk
-- the nav graph outward from our area (via adjacent areas) and pick an area about 'goalTravelDistance' away that
-- is as far as possible from the survivors (or random if there are none).
local function SelectFleeArea( me, goalTravelDistance, threatPos )
	local startArea = me:GetLastKnownArea()
	if not startArea then return nil end

	local mover = me:GetLocomotionInterface()
	local maxJump = mover:GetMaxJumpHeight()
	local myThreatDistSq = threatPos and me:GetPos():DistToSqr( threatPos ) or 0

	local travel = { [ startArea:GetID() ] = 0 }
	local queue = { startArea }
	local head = 1

	local best, bestScore = nil, -1
	local fallback, fallbackScore = nil, -1

	while head <= #queue do
		local area = queue[ head ]
		head = head + 1

		local d = travel[ area:GetID() ]
		local score = threatPos and area:GetCenter():DistToSqr( threatPos ) or math.random()

		if d >= goalTravelDistance then
			-- far enough along - candidate destination (must take us away from the survivors)
			if ( not threatPos or score > myThreatDistSq ) and score > bestScore then
				best, bestScore = area, score
			end
		else
			-- dead-end fallback: furthest-along area that is still farther from the survivors than we are
			if area ~= startArea and ( not threatPos or score > myThreatDistSq ) and d > fallbackScore then
				fallback, fallbackScore = area, d
			end

			if #queue < FLEE_MAX_SEARCH_AREAS then
				local center = area:GetCenter()
				for _, adj in ipairs( area:GetAdjacentAreas() ) do
					local id = adj:GetID()
					if travel[ id ] == nil and mover:IsAreaTraversable( adj ) and area:ComputeAdjacentConnectionHeightChange( adj ) <= maxJump then
						travel[ id ] = d + center:Distance( adj:GetCenter() )
						queue[ #queue + 1 ] = adj
					end
				end
			end
		end
	end

	return best or fallback
end

--------------------------------------------------------------------------------------------------------------
local InfectedFlee = NB.DefineAction( "InfectedFlee" )
Terror.Actions.InfectedFlee = InfectedFlee

function InfectedFlee:Init()
	self.m_followPath = NB.PathFollower()
	self.m_pTargetArea = nil
	self.m_bApproachingGoal = false
end

--------------------------------------------------------------------------------------------------------------
function InfectedFlee:OnStart( me, priorAction )
	self.m_pTargetArea = nil
	self.m_followPath:Invalidate()
	self.m_bApproachingGoal = true

	-- GMod: desired speed isn't driven by the run activity here - make sure we run while fleeing
	me:GetLocomotionInterface():Run()

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedFlee:Update( me, interval )
	local bArrivedAtTarget = false

	-- GMod: nav areas can become invalid if the mesh is regenerated
	if self.m_pTargetArea and not self.m_pTargetArea:IsValid() then
		self.m_pTargetArea = nil
	end

	if self.m_pTargetArea then
		if me:GetPos():DistToSqr( self.m_pTargetArea:GetCenter() ) < ( 500.0 * 500.0 ) then
			bArrivedAtTarget = true
		end
	end

	if bArrivedAtTarget or self.m_pTargetArea == nil then
		-- Try to find a location far from survivors. By default, flee toward the end of the map.
		-- GMod: there is no escape route/flow, so instead of fleeing along the flow (toward the end of the map,
		-- or toward the start if the survivors are ahead of us or we're near the end) we flee to an area
		-- 1500-3000 units of travel away that takes us away from the (non-incapacitated) survivors.
		local flGoalFlowDistance = NB.RandomFloat( 1500.0, 3000.0 )

		-- Find out where the active survivors are
		local averageSurvivorPos, survivorAreas = GatherSurvivors( me )

		-- Only use nav areas connected to ours so we don't run into a dead-end.
		local pNewTargetArea = SelectFleeArea( me, flGoalFlowDistance, averageSurvivorPos )

		-- If we've found a new area to head toward, update our target
		if pNewTargetArea ~= nil then
			self.m_followPath:SetCostFunction( InfectedFleePathCost( me, survivorAreas ) )
			self.m_followPath:Compute( me, pNewTargetArea:GetCenter() )
			self.m_pTargetArea = pNewTargetArea
		end
	end

	-- If we've found a place to head, head there
	if self.m_pTargetArea then
		if z_Infected_debug:GetBool() or me:IsDebugging() then
			debugoverlay.Line( me:GetPos(), self.m_pTargetArea:GetCenter(), 0.2, Color( 255, 255, 0, 255 ), true )
		end

		self.m_followPath:Update( me )
	end

	Terror.AvoidNeighbors( me, nil, self.m_followPath )

	-- set animation state
	local mover = me:GetLocomotionInterface()
	if not mover:IsClimbingOrJumping() and not mover:IsUsingLadder() and mover:IsOnGround() then
		local body = me:GetBodyInterface()

		-- INFECTED_FLAG_CRAWL_MOVE (swamp guy always crawls) - only if the flag is defined
		local crawlMove = Terror.INFECTED_FLAG_CRAWL_MOVE
		if crawlMove and me:HasInfectedFlags( crawlMove ) then
			if not body:IsActivity( "ACT_TERROR_CRAWL_RUN" ) then
				body:StartActivity( "ACT_TERROR_CRAWL_RUN" )
			end
		elseif body:IsActualPosture( NB.STAND ) then
			if not body:IsActivity( "ACT_TERROR_RUN_INTENSE" ) then
				body:StartActivity( "ACT_TERROR_RUN_INTENSE" )
			end
		elseif not body:IsActivity( "ACT_TERROR_CROUCH_RUN_INTENSE" ) then
			body:StartActivity( "ACT_TERROR_CROUCH_RUN_INTENSE" )
		end
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedFlee:OnContact( me, other )
	if Terror.IsValidTarget( other ) then
		local mover = me:GetLocomotionInterface()
		if IsAttemptingToMove( mover, self.m_followPath ) then
			return self:TryChangeTo( Terror.Actions.InfectedAttack:New( other ) )
		end
	end

	-- keep fleeing!
	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
function InfectedFlee:OnShoved( me, pusher )
	return self:TrySuspendFor( Terror.Actions.InfectedShoved:New( pusher ), NB.RESULT_IMPORTANT )
end

--------------------------------------------------------------------------------------------------------------
function InfectedFlee:OnStuck( me )
	-- we're stuck - make a new path
	self.m_pTargetArea = nil
	return self:TryToSustain( NB.RESULT_TRY )
end
