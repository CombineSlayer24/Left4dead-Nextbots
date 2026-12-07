-- infectedshamble.lua
-- Port of game/server/terror/zombiebot/infected/infectedshamble.cpp / .h
--========= Copyright © 1996-2009, Valve Corporation, All rights reserved. ============//
--
-- Purpose: A behavior between 'wander' and 'alert'. Shamble towards something
--			in order to figure out what it is.
--
--=====================================================================================//

--------------------------------------------------------------------------------------------------------------
-- InfectedPathCost (infected.h) - path cost for common infected.
-- Special-infected-only parts (smoker climbing, hide desires, crouch areas for PZs, teammate density of
-- zombie *players*) never apply to commons and are omitted.
--------------------------------------------------------------------------------------------------------------
local function InfectedPathCost( me )
	local mover = me:GetLocomotionInterface()
	local climbPreference = me.GetClimbingPreference and me:GetClimbingPreference() or 1.0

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

		if ladder then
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
			range = ( length > 0.0 ) and length or ( area:GetCenter() - fromArea:GetCenter() ):Length()

			-- dropping down is free
			deltaZ = math.max( deltaZ, 0.0 )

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

			-- (NAV_BREAKABLEWALL has no GMod nav attribute equivalent)
		end

		return range + fromArea:GetCostSoFar()
	end
end

--------------------------------------------------------------------------------------------------------------
local InfectedShamble = NB.DefineAction( "InfectedShamble" )
Terror.Actions.InfectedShamble = InfectedShamble

function InfectedShamble:Init()
	self.m_pShambleTarget = nil
	self.m_shambleChasePath = NB.ChasePath()	-- DirectChasePath
end

--------------------------------------------------------------------------------------------------------------
function InfectedShamble:OnStart( me, priorAction )
	self.m_shambleChasePath:Invalidate()
	self.m_shambleChasePath:SetCostFunction( InfectedPathCost( me ) )
	self.m_pShambleTarget = nil

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedShamble:Update( me, interval )
	local mover = me:GetLocomotionInterface()
	local body = me:GetBodyInterface()

	-- GMod: the target entity may have been removed
	if self.m_pShambleTarget ~= nil and not IsValid( self.m_pShambleTarget ) then
		self.m_pShambleTarget = nil
	end

	-- If there's no target to shamble towards, try to find one, or quit.
	if self.m_pShambleTarget == nil then
		if not self:FindShambleTarget( me ) then
			return self:ChangeTo( Terror.Actions.InfectedWander:New() )
		end
	end

	self.m_shambleChasePath:Update( me, self.m_pShambleTarget )

	if self.m_shambleChasePath:IsValid() then
		-- set animation state
		if not mover:IsClimbingOrJumping() and not mover:IsUsingLadder() and mover:IsOnGround() then
			if not body:IsActivity( "ACT_TERROR_SHAMBLE" ) then
				body:StartActivity( "ACT_TERROR_SHAMBLE", NB.MOTION_CONTROLLED_XY )
			end
		end
	else
		-- no valid path - just move directly towards the
		me:GetLocomotionInterface():Approach( self.m_pShambleTarget:GetPos() )
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
-- Pick an entity to shamble towards.
--------------------------------------------------------------------------------------------------------------
function InfectedShamble:FindShambleTarget( me )
	local vision = me:GetVisionInterface()
	self.m_pShambleTarget = vision:GetPrimaryRecognizedThreat()
	return self.m_pShambleTarget ~= nil
end
