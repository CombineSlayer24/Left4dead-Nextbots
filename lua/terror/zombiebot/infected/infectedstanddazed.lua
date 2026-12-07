-- infectedstanddazed.lua
-- Port of game/server/terror/zombiebot/infected/infectedstanddazed.cpp / .h
-- Stand in a daze
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved

local InfectedStandDazed = NB.DefineAction( "InfectedStandDazed" )
Terror.Actions.InfectedStandDazed = InfectedStandDazed

-- defined in infectedwander.cpp (CreateConVar with the same name returns the existing one)
local ZombieMustWander = CreateConVar( "z_must_wander", "0", FCVAR_CHEAT, "For testing.  0: default.  1: wandering zombies don't sit/lie down.  -1: wandering zombies always sit/lie down." )
local ZombieStandStill = CreateConVar( "z_stand_still", "0", FCVAR_CHEAT, "For testing.  0: default.  1: unalerted common infected will stand still instead of wandering, turning, sitting, etc." )

-- L4D IsTimeOfDayBetween( TIME_MORNING, TIME_DUSK ): GMod has no time of day - use the z_daylight convar
local function IsDaytime()
	local z_daylight = GetConVar( "z_daylight" )
	return z_daylight ~= nil and z_daylight:GetBool()
end

-- L4D low violence clients / UTIL_IsLowViolence() have no GMod equivalent
local function IsLowViolence()
	return false
end

--------------------------------------------------------------------------------------------------------------
function InfectedStandDazed:Init()
	self.m_canRelax = true
end

--------------------------------------------------------------------------------------------------------------
-- Stand around in a daze for a bit.
function InfectedStandDazed:OnStart( me, priorAction )
	local body = me:GetBodyInterface()
	if body and ( body:IsActualPosture( NB.SIT ) or body:IsActualPosture( NB.LIE ) ) then
		-- don't relax again if we were just doing so
		self.m_canRelax = false

		-- stand up
		return self:SuspendFor( Terror.Actions.InfectedChangePosture:New( NB.STAND ) )
	else
		self.m_canRelax = true
	end

	-- randomly change facing
	if ZombieStandStill:GetInt() == 0 and	-- z_stand_still prevents facing changes
	   NB.RandomFloat( 0, 100 ) < 50.0 then
		local which = NB.RandomInt( 0, 100 )
		local act

		if which < 33 then
			act = "ACT_TERROR_FACE_LEFT_NEUTRAL"
		elseif which < 66 then
			act = "ACT_TERROR_FACE_RIGHT_NEUTRAL"
		else
			act = "ACT_TERROR_ABOUT_FACE_NEUTRAL"
		end

		return self:SuspendFor( Terror.Actions.InfectedStandingActivity:New( act, NB.RandomFloat( 3.0, 15.0 ) ), "Starting with random facing" )
	end

	-- already standing
	body:StartActivity( "ACT_TERROR_IDLE_NEUTRAL", NB.MOTION_CONTROLLED_XY )

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedStandDazed:OnResume( me, interruptingAction )
	me:GetBodyInterface():StartActivity( "ACT_TERROR_IDLE_NEUTRAL", NB.MOTION_CONTROLLED_XY )

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
-- Current activity has finished, select another
function InfectedStandDazed:OnAnimationActivityComplete( me, activity )
	local Actions = Terror.Actions

	if ZombieStandStill:GetInt() > 0 then	-- z_stand_still prevents sit/lie down/stagger.
		return self:TryChangeTo( Actions.InfectedStandDazed:New() )
	end

	-- z_must_wander 1 forces us standing
	-- we can't sit down if there are low violence clients
	if ZombieMustWander:GetInt() > 0 or IsLowViolence() or IsDaytime() then
		return self:TryChangeTo( Actions.InfectedStaggerAround:New() )
	end

	-- z_must_wander -1 forces us to not stand
	if ZombieMustWander:GetInt() < 0 then
		local value = NB.RandomInt( 0, 10 )
		if value < 5 then
			return self:TryChangeTo( Actions.InfectedLieDown:New() )
		else
			return self:TryChangeTo( Actions.InfectedSitDown:New() )
		end
	end

	if self:CanRelax() then
		local value = NB.RandomInt( 0, 100 )

		if me:IsOutside() then
			-- prefer to stagger around outside
			if value < 5 then
				return self:TryChangeTo( Actions.InfectedLieDown:New() )
			elseif value < 10 then
				return self:TryChangeTo( Actions.InfectedSitDown:New() )
			end
		else
			-- prefer to lie down inside
			if value < 15 then
				return self:TryChangeTo( Actions.InfectedLieDown:New() )
			elseif value < 30 then
				return self:TryChangeTo( Actions.InfectedSitDown:New() )
			end
		end
	end

	return self:TryChangeTo( Actions.InfectedStaggerAround:New() )
end

--------------------------------------------------------------------------------------------------------------
-- Is allowed to sit or lie down
function InfectedStandDazed:CanRelax()
	return ZombieMustWander:GetInt() == 0 and not IsLowViolence() and self.m_canRelax and not IsDaytime()
end
