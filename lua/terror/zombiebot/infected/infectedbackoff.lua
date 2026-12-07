-- infectedbackoff.lua
-- Port of game/server/terror/zombiebot/infected/infectedbackoff.h
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved

--------------------------------------------------------------------------------------------------------------
--[[
 * If we bump a friend while following a path, this action
 * will step back for a moment to help loosen up logjams and
 * give those in front of us room to move.
--]]
local InfectedBackOff = NB.DefineAction( "InfectedBackOff" )
Terror.Actions.InfectedBackOff = InfectedBackOff

-- who: the entity we bumped into
function InfectedBackOff:Init( who )
	self.m_who = who
	self.m_timer = NB.CountdownTimer()
	self.m_backupTimer = NB.CountdownTimer()
	self.m_way = Vector( 0, 0, 0 )
end

--------------------------------------------------------------------------------------------------------------
function InfectedBackOff:OnStart( me, priorAction )
	local mover = me:GetLocomotionInterface()

	-- don't back off if we're on a ladder
	if mover and mover:IsUsingLadder() then
		return self:Done()
	end

	-- GMod: the entity may have been removed before we started
	if not IsValid( self.m_who ) then
		return self:Done()
	end

	self.m_way = me:GetPos() - self.m_who:GetPos()
	self.m_way:Normalize()

	local forward, right = me:GetForward(), me:GetRight()

	local dot = forward:Dot( self.m_way )
	local waitTime

	if dot < 0.0 then
		-- we are behind - wait for a bit after we back off
		local minWaitTime = 0.2
		local maxWaitTime = 0.3		-- 0.5
		waitTime = minWaitTime + ( maxWaitTime - minWaitTime ) * dot
	else
		-- we are in front - they will back off
		return self:Done()
	end

	local backupTime = NB.RandomFloat( 0.2, 0.4 )
	self.m_timer:Start( waitTime + backupTime )
	self.m_backupTimer:Start( backupTime )

	-- shift a bit to the side as well
	self.m_way = self.m_way + 3.0 * NB.RandomFloat( -1.0, 1.0 ) * right

	if mover then
		mover:Walk()
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedBackOff:Update( me, interval )
	if self.m_timer:IsElapsed() then
		local mover = me:GetLocomotionInterface()
		if mover then
			mover:Run()
		end

		return self:Done()
	end

	if not self.m_backupTimer:IsElapsed() then
		local mover = me:GetLocomotionInterface()
		if mover then
			mover:Approach( me:GetPos() + 100.0 * self.m_way )
		end
	end

	return self:Continue()
end
