-- infectedambientmob.lua
-- Port of game/server/terror/zombiebot/infected/infectedambientmob.cpp / .h
-- Copyright (c) 1996-2009, Valve Corporation, All rights reserved.
--
-- Purpose: Ambient mob behavior, for 'decorative' mobs that run in down times.

Terror = Terror or {}
Terror.Actions = Terror.Actions or {}

local INFECTED_FLAG_AMBIENT_MOB = Terror.INFECTED_FLAG_AMBIENT_MOB or 0x80

-- CAmbientMobMarker (info_ambient_mob_start / info_ambient_mob_end point entities) is not ported:
-- in GMod the goal may be any entity or a position Vector.

--------------------------------------------------------------------------------------------------------------
-- InfectedAmbientMobPathCost
--------------------------------------------------------------------------------------------------------------
local function InfectedAmbientMobPathCost( me )
	local mover = me:GetLocomotionInterface()
	local climbPreference = NB.RandomFloat( 0.0, 0.75 )

	return function( area, fromArea, ladder, elevator, length )
		-- check if we can use this area
		if not mover:IsAreaTraversable( area ) then
			return -1.0
		end

		if not fromArea then
			-- first area in path, no cost
			return 0.0
		end

		-- compute distance traveled along path so far
		local range
		local climbAversionFactor = 1.0 - climbPreference

		if ladder and ladder:IsValid() then
			local ladderCostFactor = 5.0 + climbAversionFactor * 5.0

			-- much slower to go down a ladder than to just jump
			if area:GetCenter().z < fromArea:GetCenter().z then
				ladderCostFactor = ladderCostFactor * 3.0
			end

			range = ladderCostFactor * ladder:GetLength()
		else
			local deltaZ = fromArea:ComputeAdjacentConnectionHeightChange( area )

			if deltaZ > mover:GetMaxJumpHeight() then
				-- too high to jump
				return -1.0
			end

			-- 'range' is cost of moving between these areas
			range = ( length > 0 ) and length or ( area:GetCenter() - fromArea:GetCenter() ):Length()

			-- dropping down is free
			if deltaZ < 0 then deltaZ = 0 end

			-- jumping up to ledges takes time - incur additional cost
			local minClimb = 24.0
			local costAtMaxClimb = 1.0 + 3.0 * climbAversionFactor
			if deltaZ >= minClimb then
				deltaZ = deltaZ * costAtMaxClimb
			end

			-- include between-area link cost
			local deltaZAbs = math.abs( deltaZ )
			if deltaZAbs > 3.0 then
				range = range + deltaZAbs
			end

			-- (NAV_BREAKABLEWALL attribute has no GMod equivalent)
		end

		-- Fiddle with the range a bit to break up the paths.
		range = range * NB.RandomFloat( 0.8, 1.2 )

		return range + fromArea:GetCostSoFar()
	end
end

--------------------------------------------------------------------------------------------------------------
local InfectedAmbientMob = NB.DefineAction( "InfectedAmbientMob" )
Terror.Actions.InfectedAmbientMob = InfectedAmbientMob

-- pGoalEntity: entity (or, in GMod, a position Vector)
function InfectedAmbientMob:Init( pGoalEntity )
	self.m_pGoalEntity = pGoalEntity
	self.m_timer = NB.CountdownTimer()
	self.m_path = NB.PathFollower()
end

-- returns the goal position, or nil if the goal entity is gone
function InfectedAmbientMob:GetGoalPos()
	local goal = self.m_pGoalEntity
	if isvector( goal ) then return goal end
	if IsValid( goal ) then return goal:GetPos() end
	return nil
end

function InfectedAmbientMob:ComputePath( me, goalPos )
	self.m_path:SetCostFunction( InfectedAmbientMobPathCost( me ) )
	self.m_path:Compute( me, goalPos )
end

--------------------------------------------------------------------------------------------------------------
function InfectedAmbientMob:OnStart( me, priorAction )
	self.m_path:Invalidate()

	local goalPos = self:GetGoalPos()
	if not goalPos then
		return self:Done( "No ambient mob goal" )
	end

	-- find a place
	self:ComputePath( me, goalPos )

	-- me->AddInfectedFlags( INFECTED_FLAG_AMBIENT_MOB )
	me.m_infectedFlags = bit.bor( me.m_infectedFlags or 0, INFECTED_FLAG_AMBIENT_MOB )

	self.m_timer:Start( 1.0 )

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAmbientMob:Update( me, interval )
	local mover = me:GetLocomotionInterface()
	local body = me:GetBodyInterface()

	local goalPos = self:GetGoalPos()
	if not goalPos then
		return self:Done( "Ambient mob goal is gone" )
	end

	if self.m_path:IsValid() then
		self.m_path:Update( me )

		-- set animation state
		if not mover:IsClimbingOrJumping() and not mover:IsUsingLadder() and mover:IsOnGround() then
			if not body:IsActivity( "ACT_TERROR_RUN_INTENSE" ) then
				body:StartActivity( "ACT_TERROR_RUN_INTENSE" )
			end
		end

		-- 2D check for reaching goal.
		local vecDiff = me:GetPos() - goalPos
		if vecDiff:Length2DSqr() <= 24.0 * 24.0 then
			SafeRemoveEntity( me )
		end
	elseif self.m_timer:HasStarted() and self.m_timer:IsElapsed() then
		self:ComputePath( me, goalPos )
		self.m_timer:Start( 2.0 )
	else
		if GetConVar( "developer" ):GetInt() > 0 then
			MsgN( "Ambient Mob has no path to the destination!" )
		end
	end

	return self:Continue()
end
