-- infectedalert.lua
-- Port of game/server/terror/zombiebot/infected/infectedalert.cpp / .h
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved
--
-- Something happened that shook the infected out of his haze.  Look for threats.

Terror = Terror or {}
Terror.Actions = Terror.Actions or {}

local AcquireTimeVarianceFactor = CreateConVar( "z_acquire_time_variance_factor", "0.25", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )
-- TheDirector->GetNear/FarAcquireRange/Time() read these
local NearAcquireTime  = CreateConVar( "z_acquire_near_time", "0.5", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )
local NearAcquireRange = CreateConVar( "z_acquire_near_range", "200", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )
local FarAcquireTime   = CreateConVar( "z_acquire_far_time", "5.0", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )
local FarAcquireRange  = CreateConVar( "z_acquire_far_range", "2500", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )

-- defined in infectedwander.lua
local ZombieForceAttackFromSoundRange = CreateConVar( "z_force_attack_from_sound_range", "750", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )

local INFECTED_FLAG_UNDISTRACTABLE = Terror.INFECTED_FLAG_UNDISTRACTABLE or 0x08
local INFECTED_FLAG_FLEE           = Terror.INFECTED_FLAG_FLEE or 0x400

local ALERT_FLAGS = bit.bor( NB.MOTION_CONTROLLED_XY, NB.ENTINDEX_PLAYBACK_RATE )

local function ShouldDoBashSideEffects( me )
	if me.ShouldDoBashSideEffects then return me:ShouldDoBashSideEffects() end
	return not me.m_bDontDoBashSideEffects
end

-- Infected::SetIdle/AlertBodyGroupVariant (facial expressions) - only if the entity implements them
local function SetIdleBodyGroupVariant( me, group, part )
	if me.SetIdleBodyGroupVariant then me:SetIdleBodyGroupVariant( group, part ) end
end

local function SetAlertBodyGroupVariant( me, group, part )
	if me.SetAlertBodyGroupVariant then me:SetAlertBodyGroupVariant( group, part ) end
end

--------------------------------------------------------------------------------------------------------------
local InfectedAlert = NB.DefineAction( "InfectedAlert" )
Terror.Actions.InfectedAlert = InfectedAlert

-- AlertCauseType
InfectedAlert.HEARD_NOISE = 0
InfectedAlert.WAS_INJURED = 1

local HEARD_NOISE, WAS_INJURED = InfectedAlert.HEARD_NOISE, InfectedAlert.WAS_INJURED

function InfectedAlert:Init( interestingSpot, cause )
	self.m_interestingSpot = interestingSpot	-- source of event that caused us to become alert
	self.m_cause = cause or HEARD_NOISE			-- what made us become alert

	self.m_maxAlertTimer = NB.CountdownTimer()
	self.m_acquireTimer = NB.CountdownTimer()		-- how long it takes us to 'acquire' a victim once we notice him
	self.m_rageTimer = NB.CountdownTimer()
	self.m_attendTimer = NB.CountdownTimer()		-- minimum attend time before we look at a new threat
	self.m_reorientTimer = NB.CountdownTimer()		-- to simulate reaction times
end

function InfectedAlert:IsAbleToBlockMovementOf( botInMotion ) return false end

function InfectedAlert:IsAcquiring()
	return self.m_acquireTimer:HasStarted()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAlert:LookTowardsDisturbance( me )
	local body = me:GetBodyInterface()
	local injured = self.m_cause == WAS_INJURED

	-- look toward the disturbance
	local to = self.m_interestingSpot - me:GetPos()
	to.z = 0
	to:Normalize()

	local forward = me:GetForward()
	forward.z = 0
	forward:Normalize()

	local c45 = 0.7071
	local dotForward = to:Dot( forward )

	if dotForward > c45 then
		if not body:StartActivity( injured and "ACT_TERROR_IDLE_ALERT_INJURED_AHEAD" or "ACT_TERROR_IDLE_ALERT_AHEAD", ALERT_FLAGS ) then
			return false
		end
	elseif dotForward < -c45 then
		if not body:StartActivity( injured and "ACT_TERROR_IDLE_ALERT_INJURED_BEHIND" or "ACT_TERROR_IDLE_ALERT_BEHIND", ALERT_FLAGS ) then
			return false
		end
	else
		local side = Vector( -forward.y, forward.x, 0 )

		if to:Dot( side ) > c45 then
			if not body:StartActivity( injured and "ACT_TERROR_IDLE_ALERT_INJURED_LEFT" or "ACT_TERROR_IDLE_ALERT_LEFT", ALERT_FLAGS ) then
				return false
			end
		else
			if not body:StartActivity( injured and "ACT_TERROR_IDLE_ALERT_INJURED_RIGHT" or "ACT_TERROR_IDLE_ALERT_RIGHT", ALERT_FLAGS ) then
				return false
			end
		end
	end

	self.m_attendTimer:Start( NB.RandomFloat( 1.0, 2.0 ) )
	self.m_maxAlertTimer:Start( NB.RandomFloat( 5.0, 15.0 ) )

	return true
end

--------------------------------------------------------------------------------------------------------------
function InfectedAlert:OnStart( me, priorAction )
	local body = me:GetBodyInterface()

	-- become alert
	body:SetArousal( NB.ALERT )

	Terror.EmitSound( me, "Zombie.BecomeAlert" )
	self.m_rageTimer:Start( NB.RandomFloat( 2.0, 4.0 ) )

	-- get to our feet quickly!
	if body:IsActualPosture( NB.SIT ) or body:IsActualPosture( NB.LIE ) then
		return self:SuspendFor( Terror.Actions.InfectedChangePosture:New( NB.STAND ) )
	end

	if self:LookTowardsDisturbance( me ) then
		self.m_acquireTimer:Invalidate()
		return self:Continue()
	end

	-- something went wrong...
	return self:ChangeTo( Terror.Actions.InfectedWander:New() )
end

--------------------------------------------------------------------------------------------------------------
function InfectedAlert:Update( me, interval )
	-- always attack if we are in the finale or survival mode
	-- (Director finale / survival mode does not exist in GMod)

	if self.m_rageTimer:IsElapsed() then
		me:Vocalize( "Zombie.Alert" )
		self.m_rageTimer:Start( NB.RandomFloat( 2.0, 4.0 ) )
	end

	-- if something has re-alerted us, react to it once our reaction time is up
	if self.m_reorientTimer:HasStarted() and self.m_reorientTimer:IsElapsed() then
		self:LookTowardsDisturbance( me )
		self.m_reorientTimer:Invalidate()
	end

	-- track any victims we notice
	local victim = me:GetVisionInterface():GetPrimaryRecognizedThreat()

	if victim then
		if self:IsAcquiring() then
			-- look at our victim
			me:GetBodyInterface():AimHeadTowards( victim, NB.IMPORTANT, 0.1, "Watch our victim" )

			if self.m_acquireTimer:IsElapsed() then
				return self:ChangeTo( Terror.Actions.InfectedAttack:New( victim ) )
			end
		else
			local nearRange, farRange = NearAcquireRange:GetFloat(), FarAcquireRange:GetFloat()
			local range = me:GetRangeTo( victim ) - nearRange
			local t = range / ( farRange - nearRange )
			t = NB.Clamp( t, 0.0, 1.0 )

			local nearTime, farTime = NearAcquireTime:GetFloat(), FarAcquireTime:GetFloat()
			local time = nearTime + t * ( farTime - nearTime )
			local variance = AcquireTimeVarianceFactor:GetFloat()
			time = time * NB.RandomFloat( 1.0 - variance, 1.0 + variance )

			self.m_acquireTimer:Start( time )

			-- watch them
			local body = me:GetBodyInterface()
			if not body:IsActivity( "ACT_TERROR_IDLE_ACQUIRE" ) then
				body:StartActivity( "ACT_TERROR_IDLE_ACQUIRE", NB.MOTION_CONTROLLED_XY )
			end

			SetAlertBodyGroupVariant( me, "Head", "Head" )
		end
	else
		if self:IsAcquiring() then
			-- lost our acquire - start looking around again
			self.m_acquireTimer:Invalidate()

			local body = me:GetBodyInterface()
			if body then
				body:StartActivity( "ACT_TERROR_IDLE_ALERT", NB.MOTION_CONTROLLED_XY )
			end

			SetIdleBodyGroupVariant( me, "Head", "Head" )
		end
	end

	if self.m_maxAlertTimer:IsElapsed() then
		-- didnt notice anything after awhile - calm down
		local body = me:GetBodyInterface()
		if not body:IsActivity( "ACT_TERROR_ALERT_TO_NEUTRAL" ) then
			body:StartActivity( "ACT_TERROR_ALERT_TO_NEUTRAL", NB.MOTION_CONTROLLED_XY )
		end
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAlert:OnResume( me, interruptingAction )
	if self:LookTowardsDisturbance( me ) then
		self.m_maxAlertTimer:Start( NB.RandomFloat( 8.0, 12.0 ) )
		return self:Continue()
	end

	return self:ChangeTo( Terror.Actions.InfectedWander:New() )
end

--------------------------------------------------------------------------------------------------------------
function InfectedAlert:OnShoved( me, pusher )
	local playerPusher = Terror.IsValidTarget( pusher ) and pusher or nil

	-- if a Survivor whacks us in the back, die
	if ShouldDoBashSideEffects( me ) and playerPusher and not me:IsLookingTowards( pusher, -0.3 ) then
		me:OnAmbushed( playerPusher )
	elseif IsValid( pusher ) then
		return self:TrySuspendFor( Terror.Actions.InfectedShoved:New( pusher ) )
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- Blinded by the light
--------------------------------------------------------------------------------------------------------------
function InfectedAlert:OnBlinded( me, blinder )
	-- become alert after blindness wears off
	local lookat = IsValid( blinder ) and blinder:WorldSpaceCenter() or me:WorldSpaceCenter()
	return self:TryChangeTo( Terror.Actions.InfectedBlinded:New( InfectedAlert:New( lookat, WAS_INJURED ), "Zombie.IgniteScream" ) )
end

--------------------------------------------------------------------------------------------------------------
function InfectedAlert:OnInjured( me, info )
	local attacker = info:GetAttacker()
	if IsValid( attacker ) and attacker ~= me then
		if attacker:IsNextBot() then
			-- an infected slugged us - retaliate
			return self:TryChangeTo( Terror.Actions.InfectedAttack:New( attacker ) )
		else
			if me:HasInfectedFlags( INFECTED_FLAG_FLEE ) then
				return self:TryChangeTo( Terror.Actions.InfectedFlee:New() )
			end
		end

		-- if ( attacker->IsPlayer() && ( info.GetDamageType() & DMG_BULLET ) )
		-- {
		-- 	return TrySuspendFor( new InfectedShoved( info.GetAttacker() ) );
		-- }
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAlert:OnContact( me, other )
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
		end
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAlert:OnAnimationActivityComplete( me, activity )
	if activity == "ACT_TERROR_NEUTRAL_TO_ALERT" then
		-- continue alert animation sequence
		me:GetBodyInterface():StartActivity( "ACT_TERROR_IDLE_ALERT", NB.MOTION_CONTROLLED_XY )
	elseif activity == "ACT_TERROR_IDLE_ALERT_AHEAD" or
		activity == "ACT_TERROR_IDLE_ALERT_BEHIND" or
		activity == "ACT_TERROR_IDLE_ALERT_LEFT" or
		activity == "ACT_TERROR_IDLE_ALERT_RIGHT" then
		-- never noticed an enemy - relax
		me:GetBodyInterface():StartActivity( "ACT_TERROR_ALERT_TO_NEUTRAL", NB.MOTION_CONTROLLED_XY )
	elseif activity == "ACT_TERROR_ALERT_TO_NEUTRAL" then
		-- give up looking around
		return self:TryChangeTo( Terror.Actions.InfectedWander:New() )
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAlert:OnPostureChanged( me )
	-- finished standing up - become alert
	local body = me:GetBodyInterface()
	if body then
		body:StartActivity( "ACT_TERROR_IDLE_ALERT", NB.MOTION_CONTROLLED_XY )
	end
	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAlert:OnOtherKilled( me, victim, info )
	if not self:IsAcquiring() and self.m_reorientTimer:IsElapsed() and self.m_attendTimer:IsElapsed() and Terror.IsInfected( victim ) then
		if Terror.IsValidTarget( info:GetAttacker() ) then
			-- ignore melee stealth kills unless they are very close
			local noticeAmbushRange = 300.0
			if info:GetDamageType() == DMG_CLUB and me:IsRangeGreaterThan( victim, noticeAmbushRange ) then
				return self:TryToSustain()
			end

			-- (IsHiddenByFog: no fog culling in GMod)
			if me:GetVisionInterface():IsLineOfSightClearToEntity( victim ) then
				-- we noticed a friend die at a Survivor's hand - become alert
				self.m_interestingSpot = victim:WorldSpaceCenter()
				self.m_reorientTimer:Start( NB.RandomFloat( 0.3, 2.0 ) )
			end
		end
	end

	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAlert:OnSound( me, source, pos, keys )
	-- attack pipe bombs
	if keys and IsValid( source ) and not me:HasInfectedFlags( INFECTED_FLAG_UNDISTRACTABLE ) then
		local reaction = keys.Reaction

		if reaction then
			if ( reaction == "SeekAndDestroy" and me:IsRangeLessThan( source, ZombieForceAttackFromSoundRange:GetFloat() ) ) or
				reaction == "ChaseFromAnywhere" then
				-- an entity has emitted a sound that causes us to attack it.
				local parent = source:GetParent()
				if IsValid( parent ) and parent.GetGender and ( parent:GetGender() == "clown" or parent:GetGender() == "jimmy" ) then
					-- The source is attached to a clown!  Or OMG IT'S JIMMY GIBBS.
					if me:GetGender() == "clown" or me:GetGender() == "jimmy" or not me:IsLineOfSightClear( parent ) then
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

	if not self:IsAcquiring() and self.m_reorientTimer:IsElapsed() and self.m_attendTimer:IsElapsed() and IsValid( source ) and Terror.IsAlive( source ) and Terror.IsValidTarget( source ) then
		local closeRange = 50.0

		-- is this the same threat we're already looking towards?
		if self.m_interestingSpot:DistToSqr( pos ) > closeRange * closeRange then
			-- look at new threat
			self.m_interestingSpot = pos
			self.m_reorientTimer:Start( NB.RandomFloat( 0.3, 2.0 ) )
		end
	end

	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
-- Ordered to attack something
--------------------------------------------------------------------------------------------------------------
function InfectedAlert:OnCommandAttack( me, victim )
	if IsValid( victim ) and Terror.IsAlive( victim ) then
		return self:TryChangeTo( Terror.Actions.InfectedAttack:New( victim ) )
	end

	return self:TryContinue()
end
