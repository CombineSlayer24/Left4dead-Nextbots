-- infectedliedown.lua
-- Port of game/server/terror/zombiebot/infected/infectedliedown.cpp / .h
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved

-- Defined in infectedwander.cpp; CreateConVar with the same name/default is harmless if it already exists
local ZombieMustWander = CreateConVar( "z_must_wander", "0", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ), "For testing.  0: default.  1: wandering zombies don't sit/lie down.  -1: wandering zombies always sit/lie down." )

--------------------------------------------------------------------------------------------------------------
--[[
 * Lie down for awhile
--]]
local InfectedLieDown = NB.DefineAction( "InfectedLieDown" )
Terror.Actions.InfectedLieDown = InfectedLieDown

function InfectedLieDown:Init()
	self.m_timer = NB.CountdownTimer()
end

--------------------------------------------------------------------------------------------------------------
function InfectedLieDown:OnStart( me, priorAction )
	local body = me:GetBodyInterface()

	-- don't lie down in water
	if bit.band( util.PointContents( me:GetPos() ), MASK_WATER ) ~= 0 then
		return self:ChangeTo( Terror.Actions.InfectedStandDazed:New(), "I don't want to lie down in the water here - standing instead" )
	end

	-- verify there is room to lie down.
	local size = 50.0
	if not me:IsGroundLevel( size ) then
		-- no space to lie down here
		return self:ChangeTo( Terror.Actions.InfectedSitDown:New(), "No room to lie down - sitting instead" )
	end

	self.m_timer:Start( NB.RandomFloat( 15.0, 30.0 ) )

	if not body:IsActualPosture( NB.LIE ) then
		-- lie down
		return self:SuspendFor( Terror.Actions.InfectedChangePosture:New( NB.LIE ) )
	end

	-- already lying down
	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedLieDown:Update( me, interval )
	-- z_must_wander 1 forces us standing
	-- we can't sit down if there are low violence clients
	-- (GMod: no low-violence client tracking - only z_must_wander applies)
	if ZombieMustWander:GetInt() > 0 then
		return self:ChangeTo( Terror.Actions.InfectedStandDazed:New(), "Low-violence mode enabled" )
	end

	if self.m_timer:IsElapsed() then
		-- z_must_wander -1 forces us to not stand
		if ZombieMustWander:GetInt() < 0 then
			return self:ChangeTo( Terror.Actions.InfectedSitDown:New() )
		end

		-- time to get up
		local value = NB.RandomInt( 0, 100 )

		if me:IsOutside() then
			-- prefer to stagger around outdoors
			if value < 25 then
				return self:ChangeTo( Terror.Actions.InfectedSitDown:New() )
			end
		else
			-- prefer to lie down indoors
			if value < 75 then
				return self:ChangeTo( Terror.Actions.InfectedSitDown:New() )
			end
		end

		return self:ChangeTo( Terror.Actions.InfectedStandDazed:New() )
	end

	return self:Continue()
end
