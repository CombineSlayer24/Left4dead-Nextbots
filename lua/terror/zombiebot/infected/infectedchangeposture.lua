-- infectedchangeposture.lua
-- Port of game/server/terror/zombiebot/infected/infectedchangeposture.h
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved

--------------------------------------------------------------------------------------------------------------
--[[
 * Posture transition helper
 * NOTE: This should go away and be handled by the IBody system
--]]
local InfectedChangePosture = NB.DefineAction( "InfectedChangePosture" )
Terror.Actions.InfectedChangePosture = InfectedChangePosture

-- posture: NB.STAND / NB.CROUCH / NB.SIT / NB.CRAWL / NB.LIE
function InfectedChangePosture:Init( posture )
	self.m_posture = posture
end

--------------------------------------------------------------------------------------------------------------
function InfectedChangePosture:OnStart( me, priorAction )
	-- set the posture we want to achive
	me:GetBodyInterface():SetDesiredPosture( self.m_posture )
	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedChangePosture:Update( me, interval )
	local body = me:GetBodyInterface()

	if body:IsInDesiredPosture() then
		return self:Done()
	end

	if not body:IsPostureChanging() then
		-- restart the posture change in case something prevented it from
		-- starting (like falling)
		body:SetDesiredPosture( self.m_posture )
	end

	return self:Continue()
end
