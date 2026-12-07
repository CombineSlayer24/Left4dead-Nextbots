-- infectedsitdown.lua
-- Port of game/server/terror/zombiebot/infected/infectedsitdown.cpp / .h
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved

-- Defined in infectedwander.cpp; CreateConVar with the same name/default is harmless if it already exists
local ZombieMustWander = CreateConVar( "z_must_wander", "0", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ), "For testing.  0: default.  1: wandering zombies don't sit/lie down.  -1: wandering zombies always sit/lie down." )

--------------------------------------------------------------------------------------------------------------
--[[
 * Sit down for awhile
--]]
local InfectedSitDown = NB.DefineAction( "InfectedSitDown" )
Terror.Actions.InfectedSitDown = InfectedSitDown

function InfectedSitDown:Init()
	self.m_timer = NB.CountdownTimer()
end

--------------------------------------------------------------------------------------------------------------
function InfectedSitDown:OnStart( me, priorAction )
	local body = me:GetBodyInterface()

	-- don't sit in water
	if bit.band( util.PointContents( me:GetPos() ), MASK_WATER ) ~= 0 then
		return self:ChangeTo( Terror.Actions.InfectedStandDazed:New(), "I don't want to sit in the water here - standing instead" )
	end

	-- verify there is room to sit down.
	local size = 30.0
	if not me:IsGroundLevel( size ) then
		-- no space to sit down here
		return self:ChangeTo( Terror.Actions.InfectedStandDazed:New(), "No room to sit down - standing instead" )
	end

	self.m_timer:Start( NB.RandomFloat( 10.0, 30.0 ) )

	if not body:IsActualPosture( NB.SIT ) then
		-- sit down
		return self:SuspendFor( Terror.Actions.InfectedChangePosture:New( NB.SIT ) )
	end

	-- already sitting
	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedSitDown:Update( me, interval )
	-- z_must_wander 1 forces us standing
	-- we can't sit down if there are low violence clients
	-- (GMod: no low-violence client tracking - only z_must_wander applies)
	if ZombieMustWander:GetInt() > 0 then
		return self:ChangeTo( Terror.Actions.InfectedStandDazed:New(), "Low-violence mode enabled" )
	end

	if self.m_timer:IsElapsed() then
		-- z_must_wander -1 forces us to not stand
		if ZombieMustWander:GetInt() < 0 then
			return self:ChangeTo( Terror.Actions.InfectedLieDown:New() )
		end

		local value = NB.RandomInt( 0, 100 )

		if me:IsOutside() then
			-- prefer to stagger around outdoors
			if value < 25 then
				return self:ChangeTo( Terror.Actions.InfectedLieDown:New() )
			end
		else
			-- prefer to lie down indoors
			if value < 50 then
				return self:ChangeTo( Terror.Actions.InfectedLieDown:New() )
			end
		end

		return self:ChangeTo( Terror.Actions.InfectedStandDazed:New() )
	end

	return self:Continue()
end
