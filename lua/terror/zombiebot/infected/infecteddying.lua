-- infecteddying.lua
-- Port of game/server/terror/zombiebot/infected/infecteddying.cpp / .h
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved
--
-- Dying: play a "death throes" animation if we can, then become a ragdoll.

local InfectedDying = NB.DefineAction( "InfectedDying" )
Terror.Actions.InfectedDying = InfectedDying

local CONE_45_DEGREES = 0.70710678

-- L4D's DMG_FULLGIB is a custom bit; the closest GMod equivalent is DMG_ALWAYSGIB
local DMG_FULLGIB = DMG_ALWAYSGIB

-- If the death animation never reaches an ending, ragdoll anyway after this long
local RAGDOLL_FAILSAFE_TIME = 5.0

local DEATH_THROES_ACTIVITIES = {
	ACT_TERROR_DIE_WHILE_RUNNING = true,
	ACT_TERROR_DIE_FROM_STAND = true,
	ACT_TERROR_DIE_BACKWARD_FROM_SHOTGUN = true,
	ACT_TERROR_DIE_FORWARD_FROM_SHOTGUN = true,
	ACT_TERROR_DIE_LEFTWARD_FROM_SHOTGUN = true,
	ACT_TERROR_DIE_RIGHTWARD_FROM_SHOTGUN = true,
	ACT_BLUDGEON_DEATH_BACK = true,
	ACT_BLUDGEON_DEATH_FORWARD = true,
	ACT_BLUDGEON_DEATH_LEFT = true,
	ACT_BLUDGEON_DEATH_RIGHT = true,
	ACT_SLICING_DEATH_BACK = true,
	ACT_SLICING_DEATH_FORWARD = true,
	ACT_SLICING_DEATH_LEFT = true,
	ACT_SLICING_DEATH_RIGHT = true,
}

local MELEE_DEATH_ACTIVITIES = {
	ACT_BLUDGEON_DEATH_BACK = true,
	ACT_BLUDGEON_DEATH_FORWARD = true,
	ACT_BLUDGEON_DEATH_LEFT = true,
	ACT_BLUDGEON_DEATH_RIGHT = true,
	ACT_SLICING_DEATH_BACK = true,
	ACT_SLICING_DEATH_FORWARD = true,
	ACT_SLICING_DEATH_LEFT = true,
	ACT_SLICING_DEATH_RIGHT = true,
}

local STUMBLING_ACTIVITIES = {
	ACT_TERROR_SHOVED_BACKWARD = true,
	ACT_TERROR_SHOVED_FORWARD = true,
	ACT_TERROR_SHOVED_LEFTWARD = true,
	ACT_TERROR_SHOVED_RIGHTWARD = true,
	ACT_BLUDGEON_DEATH_BACK = true,
	ACT_BLUDGEON_DEATH_FORWARD = true,
	ACT_BLUDGEON_DEATH_LEFT = true,
	ACT_BLUDGEON_DEATH_RIGHT = true,
	ACT_SLICING_DEATH_BACK = true,
	ACT_SLICING_DEATH_FORWARD = true,
	ACT_SLICING_DEATH_LEFT = true,
	ACT_SLICING_DEATH_RIGHT = true,
}

-- CTerrorPlayer equivalent: a living-world "attacker" that isn't one of us
local function IsAttackingCharacter( ent )
	if not IsValid( ent ) or Terror.IsInfected( ent ) then return false end
	return ent:IsPlayer() or ent:IsNPC() or ent:IsNextBot()
end

-- CBaseEntity::GetAbsVelocity equivalent for our bot (root motion or locomotion velocity)
local function GetAbsVelocity( me )
	local body = me:GetBodyInterface()
	if body and body:HasActivityType( bit.bor( NB.MOTION_CONTROLLED_XY, NB.MOTION_CONTROLLED_Z ) ) then
		return body:GetMotionVelocity()
	end
	local mover = me:GetLocomotionInterface()
	return mover and mover:GetVelocity() or me:GetVelocity()
end

local function GetEyePosition( ent )
	if ent:IsPlayer() or ent:IsNPC() then return ent:EyePos() end
	return Terror.GetEyePos( ent )
end

--------------------------------------------------------------------------------------------------------------
-- 'info' is the persistent damage info copy (Terror.CopyDamageInfo). We keep our own mutable copy of the
-- fields since the C++ scales/replaces the damage force.
function InfectedDying:Init( info )
	local attacker = info and info:GetAttacker() or NULL

	self.m_info = {
		attacker = attacker,
		inflictor = info and info:GetInflictor() or NULL,
		damage = info and info:GetDamage() or 0,
		type = info and info:GetDamageType() or 0,
		pos = info and info:GetDamagePosition() and Vector( info:GetDamagePosition() ) or Vector( 0, 0, 0 ),
		force = info and info:GetDamageForce() and Vector( info:GetDamageForce() ) or Vector( 0, 0, 0 ),
		reported = info and info.GetReportedPosition and info:GetReportedPosition() and Vector( info:GetReportedPosition() ) or Vector( 0, 0, 0 ),
	}

	self.m_curve = 0
	self.m_ragdollTimer = NB.CountdownTimer()

	-- if we were killed during a brawl, play the whole thing for drama
	if IsValid( attacker ) and not attacker:IsPlayer() then
		self.m_whichEnd = 999
	else
		--- @todo Count number of actual AE_OPTIONAL_END in our activity and choose
		self.m_whichEnd = NB.RandomInt( 0, 10 )
	end
end

function InfectedDying:HasDamageType( bits )
	return bit.band( self.m_info.type, bits ) ~= 0
end

--------------------------------------------------------------------------------------------------------------
function InfectedDying:TryToStartDeathThroes( me )
	local mover = me:GetLocomotionInterface()
	local body = me:GetBodyInterface()
	local info = self.m_info

	-- If we were smacked by a Tank, ragdoll so we can be thrown
	-- (no Tank in GMod - dropped)
	local attackingPlayer = IsAttackingCharacter( info.attacker ) and info.attacker or nil

	if self:HasDamageType( DMG_FULLGIB ) then
		local FullGibForceScale = 20.0
		info.force = info.force * FullGibForceScale
	end

	-- ragdoll immediately if blasted by an explosion or full-body gibbed
	if self:HasDamageType( bit.bor( DMG_BLAST, DMG_FULLGIB ) ) then
		return false
	end

	if self:HasDamageType( DMG_BUCKSHOT ) then
		local ShotgunRagdollForceScale = 10.0
		info.force = info.force * ShotgunRagdollForceScale
	end

	-- If our head is blasted off, ragdoll in place, but not if it's melee damage
	if attackingPlayer and me:GetLastHitGroup() == HITGROUP_HEAD and not self:HasDamageType( bit.bor( DMG_SLASH, DMG_CLUB ) ) then
		-- not only do we ragdoll immediately, we want to drop in place
		info.force = Vector( 0, 0, 0 )

		-- emit nasty gore effect
		-- (L4D "Head" attachment limb-force gore effect (SetLimbForce) is not available in GMod - dropped)

		return false
	end

	-- if we're stumbling, just ragdoll
	-- don't do this as long as we use stumbles for "hit by bullet but not dead" reactions
	if self:IsStumbling( me ) and GetAbsVelocity( me ):LengthSqr() > 10.0 * 10.0 then
		return false
	end

	-- ragdoll if we're in the air
	if not mover:IsOnGround() then
		return false
	end

	-- we only have death throes for standing zombies, which includes being on ground
	if mover and ( not mover:IsOnGround() or mover:IsUsingLadder() ) then
		return false
	end

	-- we need a body for death throes
	if not body then
		return false
	end

	-- we only have death throes for standing posture
	if not body:IsActualPosture( NB.STAND ) then
		return false
	end

	-- If we're attacking or running at the survivors, ragdoll immediately to get out of their line of fire
	-- if ( body->IsArousal( IBody::INTENSE ) )
	-- {
	-- 	const float ragdollNearRange = 150.0f;
	-- 	if ( attackingPlayer && me->IsRangeLessThan( attackingPlayer, ragdollNearRange ) )
	-- 	{
	-- 		return false;
	-- 	}
	-- }

	-- If we're changing from sitting etc to standing, we're not really standing
	if body:IsPostureChanging() then
		return false
	end

	-- Check pelvis height above the ground, to make sure we weren't bashed etc
	-- where we can be almost prone, but still in the standing posture.
	local boneIndex = me:LookupBone( "ValveBiped.Bip01_Pelvis" ) or me:LookupBone( "ValveBiped.bip01_pelvis" )
	if boneIndex and boneIndex >= 0 then
		local position = me:GetBonePosition( boneIndex )

		-- Standing pelvis is around 33 inches above the ground.  If my pelvis is below 75% of that (24 inches)
		-- don't pop back to a standing death anim.
		local PelvisMinHeight = 24.0
		if position and position.z - me:GetPos().z < PelvisMinHeight then
			return false
		end
	end

	local act = NB.ACT_INVALID

	-- L4D damage cutout wounds (GetRequestedWound / m_DeathThroes) are L4D-only and not handled here.

	-- shotgun reactions
	if act == NB.ACT_INVALID then
		if self:HasDamageType( DMG_BUCKSHOT ) then
			local ShotgunDeathAnimRange = 500.0
			if attackingPlayer then
				if me:IsRangeLessThan( attackingPlayer, ShotgunDeathAnimRange ) then
					local angles = me:GetAngles()
					local forward, right = angles:Forward(), angles:Right()

					local bulletDir = Vector( info.force )
					bulletDir:Normalize()

					local backwardDot = forward:Dot( bulletDir )
					local leftDot = right:Dot( bulletDir )

					local DotTolerance = CONE_45_DEGREES

					if -backwardDot > DotTolerance then
						act = "ACT_TERROR_DIE_BACKWARD_FROM_SHOTGUN"
						self.m_curve = 0
					elseif backwardDot > DotTolerance then
						act = "ACT_TERROR_DIE_FORWARD_FROM_SHOTGUN"
						self.m_curve = 0
					elseif -leftDot > DotTolerance then
						act = "ACT_TERROR_DIE_LEFTWARD_FROM_SHOTGUN"
						self.m_curve = 0
					elseif leftDot > DotTolerance then
						act = "ACT_TERROR_DIE_RIGHTWARD_FROM_SHOTGUN"
						self.m_curve = 0
					end
				end
			end
		end
	end

	-- melee reactions
	if act == NB.ACT_INVALID then
		if self:HasDamageType( bit.bor( DMG_CLUB, DMG_SLASH ) ) then
			if attackingPlayer then
				local angles = me:GetAngles()
				local forward, right = angles:Forward(), angles:Right()

				-- CTakeDamageInfo::GetDamageDirection: use the damage force, or attacker -> us if there is none
				local attackDir = Vector( info.force )
				if attackDir:IsZero() then
					attackDir = me:WorldSpaceCenter() - attackingPlayer:GetPos()
				end
				attackDir.z = 0  -- only care about left/right component of swings
				attackDir:Normalize()

				local backwardDot = forward:Dot( attackDir )
				local leftDot = right:Dot( attackDir )

				local DotTolerance = CONE_45_DEGREES
				local isClub = self:HasDamageType( DMG_CLUB )

				if -backwardDot > DotTolerance then
					act = isClub and "ACT_BLUDGEON_DEATH_BACK" or "ACT_SLICING_DEATH_BACK"
					self.m_curve = 0
				elseif backwardDot > DotTolerance then
					act = isClub and "ACT_BLUDGEON_DEATH_FORWARD" or "ACT_SLICING_DEATH_FORWARD"
					self.m_curve = 0
				elseif -leftDot > DotTolerance then
					act = isClub and "ACT_BLUDGEON_DEATH_LEFT" or "ACT_SLICING_DEATH_LEFT"
					self.m_curve = 0
				elseif leftDot > DotTolerance then
					act = isClub and "ACT_BLUDGEON_DEATH_RIGHT" or "ACT_SLICING_DEATH_RIGHT"
					self.m_curve = 0
				end
			end
		end
	end

	if act == NB.ACT_INVALID then
		local runningSpeed = 150.0
		if GetAbsVelocity( me ):LengthSqr() > runningSpeed * runningSpeed then
			act = "ACT_TERROR_DIE_WHILE_RUNNING"
			self.m_curve = NB.RandomFloat( -70.0, 70.0 )
		else
			act = "ACT_TERROR_DIE_FROM_STAND"
			self.m_curve = 0
		end
	end

	if not body:StartActivity( act, bit.bor( NB.MOTION_CONTROLLED_XY, NB.ACTIVITY_UNINTERRUPTIBLE ) ) then
		return false
	end

	-- Success!  Don't ragdoll yet!
	info.force = Vector( 0, 0, 0 )

	return true
end

--------------------------------------------------------------------------------------------------------------
function InfectedDying:OnStart( me, priorAction )
	local info = self.m_info

	if me:IsDebugging() then
		debugoverlay.Cross( info.pos, 2.0, 10.0, Color( 255, 0, 0 ), true )
		debugoverlay.Line( info.pos, info.pos + 0.002 * info.force, 10.0, Color( 255, 255, 0 ), true )
	end

	me.m_isDying = true

	-- Some things take a living infected directly to InfectedDying (infected headshots, witch grenade damage etc).
	-- We still need an Event_Killed(), so death notices etc work.
	-- (In GMod the entity's OnKilled hook handles death notices - nothing to do here.)

	-- Tell everybody that we were killed
	-- (L4D ZombieDeath player notice / stats - dropped)

	-- stop any gestures (attacking arm animations)
	if me.RemoveAllGestures then
		me:RemoveAllGestures()
	end

	local deathCry = "Zombie.Die"

	-- start 'death throes' animation if we are standing
	if not self:TryToStartDeathThroes( me ) then
		if me:GetLastHitGroup() == HITGROUP_HEAD then
			-- (L4D damaged head body group variants are not available - dropped)
			deathCry = "Zombie.HeadlessCough"
		end

		-- death cry before we're removed
		Terror.EmitSound( me, deathCry )

		-- become a ragdoll using the incoming damage and force that killed us
		self:BecomeRagdoll( me )

		return self:Continue()
	end

	-- death cry
	Terror.EmitSound( me, deathCry )

	self.m_ragdollTimer:Start( RAGDOLL_FAILSAFE_TIME )

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedDying:Update( me, interval )
	-- failsafe: never stand around dead if the death animation doesn't finish for some reason
	if self.m_ragdollTimer:HasStarted() and self.m_ragdollTimer:IsElapsed() then
		self:BecomeRagdoll( me )
		return self:Continue()
	end

	-- curve a bit while staggering
	if self.m_curve ~= 0 then
		local ang = me:GetAngles()
		me:SetAngles( Angle( ang.p, ang.y + self.m_curve * interval, ang.r ) )
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
-- Once we finish thrashing about, ragdoll
function InfectedDying:OnAnimationActivityComplete( me, activity )
	if DEATH_THROES_ACTIVITIES[ activity ] then
		self:BecomeRagdoll( me )
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedDying:OnAnimationEvent( me, event )
	if event == "AE_OPTIONAL_END" then
		self.m_whichEnd = self.m_whichEnd - 1
		if self.m_whichEnd < 0 then
			-- we hit an optional ending - ok to ragdoll here
			self:BecomeRagdoll( me )
		end
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- If we bump anything, ragdoll
function InfectedDying:OnContact( me, other )
	-- If we're playing any of the short melee reaction death anims, keep on playing them
	local body = me:GetBodyInterface()
	if MELEE_DEATH_ACTIVITIES[ body:GetActivity() ] then
		return self:TryContinue()
	end

	-- ignore NextBot collisions so brawling looks good
	if not ( IsValid( other ) and other:IsNextBot() ) then
		if IsValid( other ) and other:IsPlayer() then
			self:ComputeShoveForce( me, other:WorldSpaceCenter() ) -- straight forward shove
		end
		self:BecomeRagdoll( me )
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- If we are shoved, ragdoll
function InfectedDying:OnShoved( me, other )
	if IsValid( other ) then
		self:ComputeShoveForce( me, other:GetPos() ) -- slight upwards shove
	end
	self:BecomeRagdoll( me )

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- Calculate a new damage info to give our ragdoll some force
function InfectedDying:ComputeShoveForce( me, source )
	local damage = 50.0	-- fairly large magnitude
	local damagePosition = me:WorldSpaceCenter()
	local damageForce = damagePosition - source
	damageForce:Normalize()

	-- CalculateMeleeDamageForce(): impulse large enough to push a 75kg man 4 in/sec per point of damage
	local phys_pushscale = GetConVar( "phys_pushscale" )
	local pushScale = phys_pushscale and phys_pushscale:GetFloat() or 1
	local force = damageForce * ( damage * 75 * 4 * pushScale )

	self.m_info = {
		attacker = me,
		inflictor = me,
		damage = damage,
		type = DMG_CLUB,
		pos = Vector( source ),		-- CalculateMeleeDamageForce sets the position to the force origin
		force = force,
		reported = Vector( damagePosition ),
	}
end

--------------------------------------------------------------------------------------------------------------
-- Turn into a ragdoll (exactly once), using the stored damage info
function InfectedDying:BecomeRagdoll( me )
	if me.m_becameRagdoll or not IsValid( me ) then return end
	me.m_becameRagdoll = true
	me.m_isDying = true

	local info = self.m_info
	local dmg = DamageInfo()
	if IsValid( info.attacker ) then dmg:SetAttacker( info.attacker ) end
	if IsValid( info.inflictor ) then dmg:SetInflictor( info.inflictor ) end
	dmg:SetDamage( info.damage or 0 )
	dmg:SetDamageType( info.type or DMG_GENERIC )
	dmg:SetDamagePosition( info.pos or me:WorldSpaceCenter() )
	dmg:SetDamageForce( info.force or Vector( 0, 0, 0 ) )

	local wasOnFire = me:IsOnFire()

	local ragdoll = Terror.BecomeInfectedRagdoll( me, dmg )

	if wasOnFire and IsValid( ragdoll ) then
		ragdoll:Ignite( NB.RandomFloat( 5.0, 8.0 ) )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Return true if we are stumbling from a shove
function InfectedDying:IsStumbling( me )
	return STUMBLING_ACTIVITIES[ me:GetBodyInterface():GetActivity() ] or false
end

--------------------------------------------------------------------------------------------------------------
function InfectedDying:IsAbleToBlockMovementOf( me, botInMotion )
	return false
end
