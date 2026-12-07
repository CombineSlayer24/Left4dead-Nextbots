-- infectedstandingactivity.lua
-- Port of game/server/terror/zombiebot/infected/infectedstandingactivity.h
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved

--------------------------------------------------------------------------------------------------------------
--[[
 * Utility for simple states that play an animation and exit.
 * If 'maxDuration' is specified, the action will exit at that time
 * even if the animation has not yet finished.
--]]
local InfectedStandingActivity = NB.DefineAction( "InfectedStandingActivity" )
Terror.Actions.InfectedStandingActivity = InfectedStandingActivity

-- act: activity string, maxDuration: number (default -1), nextAction: action instance or nil
function InfectedStandingActivity:Init( act, maxDuration, nextAction )
	maxDuration = maxDuration or -1.0

	self.m_activity = act
	self.m_nextAction = nextAction
	self.m_isDone = false
	self.m_timer = NB.CountdownTimer()

	if maxDuration > 0.0 then
		self.m_timer:Start( maxDuration )
	end
end

--------------------------------------------------------------------------------------------------------------
function InfectedStandingActivity:OnStart( me, priorAction )
	me:GetBodyInterface():StartActivity( self.m_activity, NB.MOTION_CONTROLLED_XY )
	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedStandingActivity:Update( me, interval )
	if self.m_timer:HasStarted() and self.m_timer:IsElapsed() then
		-- timed out
		self.m_isDone = true
	end

	if self.m_isDone then
		-- change to "next" Action if we have one
		if self.m_nextAction then
			local nextAction = self.m_nextAction

			-- clear the pointer since it is becoming active
			self.m_nextAction = nil

			return self:ChangeTo( nextAction )
		end

		return self:Done()
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedStandingActivity:OnAnimationActivityComplete( me, activity )
	if activity == self.m_activity then
		self.m_isDone = true
	end

	return self:TryContinue()
end
