-- infectedwander.lua
-- Port of game/server/terror/zombiebot/infected/infectedwander.cpp / .h
-- Infected wandering behavior
-- Author: Michael Booth, April 2005
-- Copyright (c) 2005 Turtle Rock Studios, Inc. - All Rights Reserved
--
-- Wander around in a daze, occasionally sitting or lying down.

Terror = Terror or {}
Terror.Actions = Terror.Actions or {}

local ZombieHearGunfireRange    = CreateConVar( "z_hear_gunfire_range", "200", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )
local ZombieHearRunnerNearRange = CreateConVar( "z_hear_runner_near_range", "500", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )
local ZombieHearRunnerFarRange  = CreateConVar( "z_hear_runner_far_range", "750", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )

local ZombieBrawlChance = CreateConVar( "z_brawl_chance", "2", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )
local ZombieAlertRange  = CreateConVar( "z_alert_range", "1000", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )

local ZombieAttentionRangeSittingModifier = CreateConVar( "z_attention_range_sitting_modifier", "0.35", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )
local ZombieAttentionRangeLyingModifier   = CreateConVar( "z_attention_range_lying_modifier", "0.15", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )

local ZombieMustWander = CreateConVar( "z_must_wander", "0", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ), "For testing.  0: default.  1: wandering zombies don't sit/lie down.  -1: wandering zombies always sit/lie down." )
local ZombieForceAttackFromSoundRange = CreateConVar( "z_force_attack_from_sound_range", "750", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )

local ZombieStandStill = CreateConVar( "z_stand_still", "0", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ), "For testing.  0: default.  1: unalerted common infected will stand still instead of wandering, turning, sitting, etc." )

local INFECTED_FLAG_UNDISTRACTABLE = Terror.INFECTED_FLAG_UNDISTRACTABLE or 0x08
local INFECTED_FLAG_FLEE           = Terror.INFECTED_FLAG_FLEE or 0x400

-- InfectedAlert::AlertCauseType (defined again in infectedalert.lua)
local HEARD_NOISE, WAS_INJURED = 0, 1

--------------------------------------------------------------------------------------------------------------
-- Local helpers for L4D systems
--------------------------------------------------------------------------------------------------------------

-- IsTimeOfDayBetween( TIME_MORNING, TIME_DUSK ): GMod has no time of day, use z_daylight
local function IsDaytime()
	local cv = GetConVar( "z_daylight" )
	return cv ~= nil and cv:GetBool()
end

local function ShouldDoBashSideEffects( me )
	if me.ShouldDoBashSideEffects then return me:ShouldDoBashSideEffects() end
	return not me.m_bDontDoBashSideEffects
end

-- Infected::SetIdleBodyGroupVariant (facial expressions) - only if the entity implements it
local function SetIdleBodyGroupVariant( me, group, part )
	if me.SetIdleBodyGroupVariant then me:SetIdleBodyGroupVariant( group, part ) end
end

local function BodyDirection2D( me )
	local fwd = me:GetForward()
	fwd.z = 0
	fwd:Normalize()
	return fwd
end

-- CTerrorPlayer::IsRunning / GetRunningTime approximation, tracked lazily as sounds are heard
local RUN_SPEED = 150.0

local function GetRunningTime( ent )
	local now = CurTime()
	local running = ent:GetVelocity():Length2D() > RUN_SPEED

	-- a long gap since the last check means we don't know - restart
	if not ent.m_terrorRunCheckTime or now - ent.m_terrorRunCheckTime > 0.5 then
		ent.m_terrorRunStartTime = nil
	end
	ent.m_terrorRunCheckTime = now

	if not running then
		ent.m_terrorRunStartTime = nil
		return false, 0
	end

	if not ent.m_terrorRunStartTime then
		ent.m_terrorRunStartTime = now
	end

	return true, now - ent.m_terrorRunStartTime
end

--------------------------------------------------------------------------------------------------------------
local InfectedWander = NB.DefineAction( "InfectedWander" )
Terror.Actions.InfectedWander = InfectedWander

function InfectedWander:Init( initialAction )
	-- optional initial action for debugging
	self.m_initialAction = initialAction

	self.m_breatheTimer = NB.CountdownTimer()
	self.m_alertTimer = NB.CountdownTimer()			-- to simulate reaction time
	self.m_interestingSpot = Vector( 0, 0, 0 )
	self.m_ignoreFriendsTimer = NB.CountdownTimer()
	self.m_ignoreFriendContactTimer = NB.CountdownTimer()
end

-- return true if something has already alerted me and I'm waiting for the reaction delay to expire
function InfectedWander:IsAlerted()
	return self.m_alertTimer:HasStarted()
end

--------------------------------------------------------------------------------------------------------------
-- Create and return the Behavior's initial Action
--------------------------------------------------------------------------------------------------------------
function InfectedWander:InitialContainedAction( me )
	local A = Terror.Actions

	-- if we have a debug initial action, use it
	if self.m_initialAction then
		return self.m_initialAction
	end

	if ZombieStandStill:GetInt() > 0 then
		return A.InfectedStandDazed:New()
	end

	local value = NB.RandomInt( 0, 100 )

	-- TerrorNavArea SPAWN_LYINGDOWN / nav_lying_down_percent have no GMod equivalent

	local bAlwaysWander = false

	if IsDaytime() then
		-- No sitting or lying down in the daytime.
		bAlwaysWander = true
	end

	-- (low violence client check dropped - Director session manager)
	if ZombieMustWander:GetInt() > 0 or bAlwaysWander then
		return A.InfectedStandDazed:New()
	elseif ZombieMustWander:GetInt() < 0 then
		-- forced to NOT wander
		return A.InfectedSitDown:New()
	end

	if me:IsOutside() then
		-- prefer to wander outside
		if value < 5 then
			return A.InfectedLieDown:New()
		elseif value < 10 then
			return A.InfectedSitDown:New()
		end
	else
		-- prefer to lay about inside
		if value < 15 then
			return A.InfectedLieDown:New()
		elseif value < 30 then
			return A.InfectedSitDown:New()
		end
	end

	return A.InfectedStandDazed:New()
end

--------------------------------------------------------------------------------------------------------------
function InfectedWander:OnStart( me, priorAction )
	SetIdleBodyGroupVariant( me, "Head", "Head" )

	local body = me:GetBodyInterface()
	if body then
		body:SetArousal( NB.NEUTRAL )
	end

	-- if we were just alert, ignore alert friends for a bit to avoid
	-- never-ending cascade of group alertness
	self.m_ignoreFriendsTimer:Start( NB.RandomFloat( 8.0, 12.0 ) )

	self.m_breatheTimer:Start( NB.RandomFloat( 0.0, 6.0 ) )

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedWander:OnResume( me, interruptingAction )
	-- restart our wandering
	return self:ChangeTo( InfectedWander:New() )
end

--------------------------------------------------------------------------------------------------------------
function InfectedWander:GetAttentionModifier( me )
	if me:GetBodyInterface():IsActualPosture( NB.LIE ) then
		return ZombieAttentionRangeLyingModifier:GetFloat()
	elseif not me:GetBodyInterface():IsActualPosture( NB.STAND ) then
		return ZombieAttentionRangeSittingModifier:GetFloat()
	end

	return 1.0
end

--------------------------------------------------------------------------------------------------------------
function InfectedWander:Update( me, interval )
	local vision = me:GetVisionInterface()

	if self:IsAlerted() then
		if self.m_alertTimer:IsElapsed() then
			-- (disabled in the SDK: shamble towards distant survivors in daytime)

			return self:ChangeTo( Terror.Actions.InfectedAlert:New( self.m_interestingSpot, HEARD_NOISE ) )
		end
	else
		-- always attack if we are in the finale or survival mode
		-- (Director finale / survival mode does not exist in GMod)

		-- recognizing enemies causes us to become alert
		local threat = vision:GetPrimaryRecognizedThreat()
		if threat then
			self:BecomeAlert( me, Terror.GetEyePos( threat ) )
		end
	end

	-- make noise
	if self.m_breatheTimer:IsElapsed() then
		self.m_breatheTimer:Start( NB.RandomFloat( 4.0, 6.0 ) )

		if me:GetGender() == "clown" and NB.RandomInt( 1, 100 ) < 50 then
			-- Squirt blood from my flower
			local att = me:LookupAttachment( "flower" )
			if att and att > 0 then
				local a = me:GetAttachment( att )
				if a then
					local ed = EffectData()
					ed:SetOrigin( a.Pos )
					ed:SetNormal( a.Ang:Forward() )
					ed:SetEntity( me )
					util.Effect( "BloodImpact", ed )
				end
			end
			if Terror.SoundExists( "Blood.Spurt" ) then
				me:EmitSound( "Blood.Spurt" )
			end
		end

		if me:GetBodyInterface():IsActualPosture( NB.STAND ) then
			me:Vocalize( "Zombie.Wander" )
		else
			me:Vocalize( "Zombie.Sleeping" )
		end
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
-- If a Survivor hurts us, attack them
--------------------------------------------------------------------------------------------------------------
function InfectedWander:OnInjured( me, info )
	local attacker = info:GetAttacker()
	if IsValid( attacker ) and attacker ~= me then
		if Terror.IsValidTarget( attacker ) then
			-- someone attacked us - become alert
			if me:HasInfectedFlags( INFECTED_FLAG_FLEE ) then
				return self:TryChangeTo( Terror.Actions.InfectedFlee:New() )
			else
				if me:ReactToSurvivorContact() then
					return self:TryChangeTo( Terror.Actions.InfectedAlert:New( Terror.GetEyePos( attacker ), WAS_INJURED ) )
				end
			end
		elseif attacker:IsNextBot() then
			-- an infected slugged us - retaliate
			return self:TryChangeTo( Terror.Actions.InfectedAttack:New( attacker ) )
		end
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- Roll z_brawl_chance against a friend who bumped us (or is standing too close)
--------------------------------------------------------------------------------------------------------------
local function TryBrawl( self, other )
	if self.m_ignoreFriendContactTimer:IsElapsed() then
		-- don't attack witches
		if NB.RandomInt( 0, 100 ) < ZombieBrawlChance:GetInt() and not string.find( other:GetClass(), "witch", 1, true ) then
			-- dont touch me!
			return self:TryChangeTo( Terror.Actions.InfectedAttack:New( other ) )
		else
			-- ignore bumps for a bit
			self.m_ignoreFriendContactTimer:Start( 3.0 )
		end
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- If an excited friend bumps into us, become alert
--------------------------------------------------------------------------------------------------------------
function InfectedWander:OnContact( me, other )
	if IsValid( other ) and Terror.IsAlive( other ) then
		if Terror.IsValidTarget( other ) then
			-- wake up - a survivor bumped into me!
			if me:HasInfectedFlags( INFECTED_FLAG_FLEE ) then
				return self:TryChangeTo( Terror.Actions.InfectedFlee:New() )
			else
				if me:ReactToSurvivorContact() then
					return self:TryChangeTo( Terror.Actions.InfectedAttack:New( other ) )
				end
			end
		elseif other:IsPlayer() then
			-- get out of the way of PZs (non-target players)
			return self:TrySuspendFor( Terror.Actions.InfectedShoved:New( other ) )
		elseif other:IsNextBot() then
			local body = other.GetBodyInterface and other:GetBodyInterface()

			if other:IsOnFire() or ( body and body.IsArousal and body:IsArousal( NB.INTENSE ) ) then
				-- get out of the way
				return self:TrySuspendFor( Terror.Actions.InfectedShoved:New( other ) )
			end

			return TryBrawl( self, other )
		end
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- GMod: a calm friend lingering against us (see Loco:ReportBump) gets the same brawl roll as a bump
--------------------------------------------------------------------------------------------------------------
function InfectedWander:OnFriendTooClose( me, other )
	if IsValid( other ) and Terror.IsAlive( other ) and other:IsNextBot() and not other:IsOnFire() then
		return TryBrawl( self, other )
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedWander:OnShoved( me, pusher )
	local playerPusher = Terror.IsValidTarget( pusher ) and pusher or nil

	-- if a Survivor whacks us when we don't expect it, die
	if ShouldDoBashSideEffects( me ) and playerPusher then
		local to = playerPusher:GetPos() - me:GetPos()
		to.z = 0
		to:Normalize()

		local forward = BodyDirection2D( me )

		local c45 = 0.7071
		local dotForward = to:Dot( forward )

		if me:GetBodyInterface():IsActualPosture( NB.LIE ) or dotForward < -c45 then
			me:OnAmbushed( playerPusher )
		else
			-- shoved from the front - stumble and then become alert
			local pNextAction = me:ReactToSurvivorContact() and Terror.Actions.InfectedAlert:New( pusher:GetPos(), HEARD_NOISE ) or nil
			return self:TrySuspendFor( Terror.Actions.InfectedShoved:New( pusher, pNextAction ) )
		end
	else
		if not me:GetBodyInterface():IsActualPosture( NB.LIE ) and IsValid( pusher ) then
			-- stumble and then become alert
			local pNextAction = me:ReactToSurvivorContact() and Terror.Actions.InfectedAlert:New( pusher:GetPos(), HEARD_NOISE ) or nil
			return self:TrySuspendFor( Terror.Actions.InfectedShoved:New( pusher, pNextAction ) )
		end
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- Someone else has died
--------------------------------------------------------------------------------------------------------------
function InfectedWander:OnOtherKilled( me, victim, info )
	if true or self:IsAlerted() then
		-- we're already becoming alert by something else
		return self:TryContinue()
	end

	-- did a fellow infected die nearby?
	if Terror.IsInfected( victim ) and me:IsRangeLessThan( victim, self:GetAttentionModifier( me ) * ZombieAlertRange:GetFloat() ) then
		if Terror.IsValidTarget( info:GetAttacker() ) then
			-- ignore melee stealth kills unless they are very close
			local noticeAmbushRange = 300.0
			if info:GetDamageType() == DMG_CLUB and me:IsRangeGreaterThan( victim, noticeAmbushRange ) then
				return self:TryContinue()
			end

			-- (IsHiddenByFog: no fog culling in GMod)
			if me:GetVisionInterface():IsLineOfSightClearToEntity( victim ) then
				-- we noticed a friend die at a Survivor's hand - become alert
				if me:ReactToSurvivorVisibility() then
					self:BecomeAlert( me, victim:WorldSpaceCenter() )
				end
			end
		end
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- A sound has been emitted by something
--------------------------------------------------------------------------------------------------------------
function InfectedWander:OnSound( me, source, pos, keys )
	-- attack pipe bombs
	if keys and IsValid( source ) and not me:HasInfectedFlags( INFECTED_FLAG_UNDISTRACTABLE ) then
		local reaction = keys.Reaction

		if reaction then
			if ( reaction == "SeekAndDestroy" and me:IsRangeLessThan( source, ZombieForceAttackFromSoundRange:GetFloat() ) ) or
				reaction == "ChaseFromAnywhere" then
				-- an entity has emitted a sound that causes us to attack it
				local parent = source:GetParent()
				if IsValid( parent ) and parent.GetGender and ( parent:GetGender() == "clown" or parent:GetGender() == "jimmy" ) then
					-- The source is attached to a clown!  Or Jimmy Gibbs, holy crap!
					if me:GetGender() == "clown" or not me:IsLineOfSightClear( parent ) then
						-- Commons do not chase clowns they cannot see
						-- Clowns do not chase themselves or other clowns.
						-- Jimmy does not chase himself.
						return self:TryToSustain()
					end
				end

				return self:TryChangeTo( Terror.Actions.InfectedAttack:New( source ), NB.RESULT_IMPORTANT, "Heard a sound that forced me to attack its source" )
			end
		end
	end

	local player = source
	if IsValid( player ) and Terror.IsValidTarget( player ) and me:ReactToSurvivorNoise() then
		-- crude "listening" for nearby gunfire
		if Terror.GetTimeSinceWeaponFired( player ) < 1.0 then
			if me:GetRangeTo( player ) < self:GetAttentionModifier( me ) * ZombieHearGunfireRange:GetFloat() then
				-- someone fired their gun near enough to rouse me
				self:BecomeAlert( me, player:WorldSpaceCenter() )
				return self:TryContinue()
			end
		end

		-- "listen" for running footfalls
		local runningTime = 2.0
		local isRunning, timeRunning = GetRunningTime( player )
		if isRunning and timeRunning > runningTime then
			-- TODO: Check travel distance here!

			if me:GetRangeTo( player ) < ZombieHearRunnerNearRange:GetFloat() then
				-- someone is running near me
				self:BecomeAlert( me, player:WorldSpaceCenter() )
				return self:TryContinue()
			end

			if me:GetRangeTo( player ) < ZombieHearRunnerFarRange:GetFloat() then
				local to = player:GetPos() - me:GetPos()
				to:Normalize()

				local vel = player:GetVelocity()
				vel:Normalize()

				local twentyDegrees = 0.9396
				if to:Dot( vel ) < -twentyDegrees then
					-- someone is running at me
					self:BecomeAlert( me, player:WorldSpaceCenter() )
				end
			end
		end
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- Ordered to attack something
--------------------------------------------------------------------------------------------------------------
function InfectedWander:OnCommandAttack( me, victim )
	if IsValid( victim ) and Terror.IsAlive( victim ) then
		return self:TryChangeTo( Terror.Actions.InfectedAttack:New( victim ) )
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedWander:OnCommandString( me, command )
	local A = Terror.Actions

	if command == "z_sit_down" then
		return self:TryChangeTo( InfectedWander:New( A.InfectedSitDown:New() ) )
	end

	if command == "z_lie_down" then
		return self:TryChangeTo( InfectedWander:New( A.InfectedLieDown:New() ) )
	end

	if command == "z_stand" then
		return self:TryChangeTo( InfectedWander:New( A.InfectedStandDazed:New() ) )
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- Blinded by the light
--------------------------------------------------------------------------------------------------------------
function InfectedWander:OnBlinded( me, blinder )
	-- become alert after blindness wears off
	local lookat = IsValid( blinder ) and blinder:WorldSpaceCenter() or me:WorldSpaceCenter()
	local pNextAction = me:ReactToSurvivorVisibility() and Terror.Actions.InfectedAlert:New( lookat, WAS_INJURED ) or nil
	return self:TryChangeTo( Terror.Actions.InfectedBlinded:New( pNextAction, "Zombie.IgniteScream" ) )
end

--------------------------------------------------------------------------------------------------------------
-- Become alert after a short reaction time delay
--------------------------------------------------------------------------------------------------------------
function InfectedWander:BecomeAlert( me, interestingSpot )
	if self:IsAlerted() then
		return
	end

	local reactionModifier = 1.0
	if me:GetBodyInterface():IsActualPosture( NB.LIE ) then
		reactionModifier = 3.0
	elseif not me:GetBodyInterface():IsActualPosture( NB.STAND ) then
		reactionModifier = 2.0
	elseif IsDaytime() then
		-- React more quickly in daytime.
		reactionModifier = 0.5
	end

	self.m_alertTimer:Start( reactionModifier * NB.RandomFloat( 0.3, 1.0 ) )
	self.m_interestingSpot = interestingSpot
end
