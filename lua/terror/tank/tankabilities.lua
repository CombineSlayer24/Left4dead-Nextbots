-- tankabilities.lua (server)
-- The Tank's claw (shared/terror/weapons/tankfist.cpp) and rock throw (shared/terror/abilities/throw.cpp).
-- Both work on any "Tank actor": a player/FakeClient bot with weapon_tank_claw, or the l4d_tank NextBot.

Terror = Terror or {}
Terror.Tank = Terror.Tank or {}
local Tank = Terror.Tank
local cv = Tank.cv

local z_tank_hittable_damage = CreateConVar( "z_tank_hittable_damage", "100", FCVAR_CHEAT, "Damage done by a physics prop the Tank punched" )
local z_door_pound_damage = CreateConVar( "z_door_pound_damage", "60", bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE ) )

--------------------------------------------------------------------------------------------------------------
-- Actor abstraction
--------------------------------------------------------------------------------------------------------------
function Tank.GetShootPos( ent )
	if ent:IsPlayer() then return ent:GetShootPos() end
	local body = ent.GetBodyInterface and ent:GetBodyInterface()
	return body and body:GetEyePosition() or ent:EyePos()
end

function Tank.GetAimVector( ent )
	if ent:IsPlayer() then return ent:GetAimVector() end
	if ent.m_tankAimVector then return ent.m_tankAimVector end
	return ent:GetForward()
end

function Tank.GetVelocity( ent )
	if ent:IsPlayer() then return ent:GetVelocity() end
	local mover = ent.GetLocomotionInterface and ent:GetLocomotionInterface()
	return mover and mover:GetVelocity() or ent:GetVelocity()
end

function Tank.IsOnGround( ent )
	if ent:IsPlayer() then return ent:IsOnGround() and ent:GetMoveType() ~= MOVETYPE_LADDER end
	local mover = ent.GetLocomotionInterface and ent:GetLocomotionInterface()
	if mover then return mover:IsOnGround() end
	return ent:IsOnGround()
end

function Tank.SetFrozen( ent, frozen )
	if ent:IsPlayer() then
		ent:SetNW2Bool( "TankFrozen", frozen and true or false )
	else
		ent.m_tankFrozen = frozen and true or false
	end
end

function Tank.IsFrozen( ent )
	if ent:IsPlayer() then return ent:GetNW2Bool( "TankFrozen", false ) end
	return ent.m_tankFrozen or false
end

-- Full-body activity (returns its duration)
local function PlayMain( ent, act )
	if ent:IsPlayer() then
		return Tank.PlayMainActivity( ent, act )
	end
	local body = ent:GetBodyInterface()
	if body.m_activityFlags and bit.band( body.m_activityFlags, NB.ACTIVITY_UNINTERRUPTIBLE ) ~= 0 then
		body.m_activityFlags = 0	-- the Tank's abilities always override its movement animation
	end
	if not body:StartActivity( act, 0 ) then return 0 end
	return ent:SequenceDuration( ent:GetSequence() )
end
Tank.PlayMain = PlayMain

local function StopMain( ent )
	if ent:IsPlayer() then
		Tank.StopMainActivity( ent )
	else
		local body = ent:GetBodyInterface()
		body.m_animActivity = NB.ACT_INVALID
		body.m_activityFlags = 0
	end
end
Tank.StopMain = StopMain

-- Layered attack gesture
local function PlayGesture( ent, act )
	if ent:IsPlayer() then
		Tank.PlayGesture( ent, act )
		return
	end
	local seq = Tank.RandomActivitySequence( ent, act )
	if seq >= 0 then
		local layer = ent:AddGestureSequence( seq, true )
		if layer and layer >= 0 then ent:SetLayerPriority( layer, 1 ) end
	end
end

local function Event( ent, name, ... )
	if ent.NB_Event then ent:NB_Event( name, ... ) end
end

--------------------------------------------------------------------------------------------------------------
-- Damage (CTerrorPlayer::GetTankDamage)
--------------------------------------------------------------------------------------------------------------
local SURVIVOR_DAMAGE = { Easy = 24, Normal = 24, Hard = 33, Impossible = 100 }
local INCAP_DAMAGE = { Easy = 75, Normal = 75, Hard = 75, Impossible = 150 }

function Tank.IsBreakable( ent )
	if not IsValid( ent ) then return false end
	local cls = ent:GetClass()
	if cls == "func_breakable" or cls == "func_breakable_surf" or cls == "prop_wall_breakable" then return true end
	return ( string.sub( cls, 1, 11 ) == "prop_physic" or cls == "prop_dynamic" ) and ent:Health() > 0
end

function Tank.GetDamage( victim )
	if Terror.IsValidTarget and Terror.IsValidTarget( victim ) then
		local diff = Tank.GetDifficulty()
		if Terror.IsIncapacitated and Terror.IsIncapacitated( victim ) then
			return INCAP_DAMAGE[ diff ] or 75
		end
		if victim:IsPlayer() then return SURVIVOR_DAMAGE[ diff ] or 24 end
		-- NPCs and NextBots get hit like L4D's "everything else" (z_witch_health)
		return 1000
	end
	if Terror.IsInfected and Terror.IsInfected( victim ) then return 250 end
	if Tank.IsBreakable( victim ) then return 999.9 end
	if victim:GetClass() == "prop_door_rotating" then return 20 * z_door_pound_damage:GetFloat() end
	return 1000
end

local function MakeDamage( attacker, inflictor, amount, dmgType, pos, force )
	local info = DamageInfo()
	info:SetAttacker( attacker )
	info:SetInflictor( IsValid( inflictor ) and inflictor or attacker )
	info:SetDamage( amount )
	info:SetDamageType( dmgType )
	info:SetDamagePosition( pos )
	info:SetDamageForce( force )
	return info
end

--------------------------------------------------------------------------------------------------------------
-- Punched physics props hurt whoever they fly into (L4D "hittables")
--------------------------------------------------------------------------------------------------------------
local HITTABLE_TIME = 3
local HITTABLE_MIN_SPEED = 250

local function HittableCollide( prop, data )
	local tank = prop.m_tankHitBy
	if not IsValid( tank ) or CurTime() > ( prop.m_tankHitUntil or 0 ) then return end
	if data.Speed < HITTABLE_MIN_SPEED then return end

	local other = data.HitEntity
	if not IsValid( other ) or other == tank or not ( Terror.IsValidTarget and Terror.IsValidTarget( other ) ) then return end

	prop.m_tankHitVictims = prop.m_tankHitVictims or {}
	if prop.m_tankHitVictims[ other ] then return end
	prop.m_tankHitVictims[ other ] = true

	local dir = data.OurOldVelocity:GetNormalized()
	timer.Simple( 0, function()
		if not ( IsValid( other ) and IsValid( prop ) ) then return end
		other:TakeDamageInfo( MakeDamage( IsValid( tank ) and tank or prop, prop, z_tank_hittable_damage:GetFloat(), DMG_CRUSH, other:WorldSpaceCenter(), dir * 30000 ) )
		if other:IsPlayer() then other:SetVelocity( dir * 400 + Vector( 0, 0, 200 ) ) end
	end )
end

local function LaunchProp( tank, prop, dir )
	local phys = prop:GetPhysicsObject()
	if not IsValid( phys ) or not phys:IsMoveable() then return false end

	local mass = phys:GetMass()
	-- heavier objects get a bigger push so cars still fly (tankfist.cpp: 1x at 100, 4x at 1500)
	local mult = math.Remap( math.Clamp( mass, 100, 1500 ), 100, 1500, 1, 4 )
	local push = Vector( dir.x, dir.y, 0 )
	push:Normalize()
	push.z = math.max( dir.z, mass / 15000, 0.15 )
	push:Normalize()

	phys:Wake()
	phys:ApplyForceCenter( push * mass * 250 * mult )
	phys:AddAngleVelocity( VectorRand() * 100 )

	-- SetPhysicsAttacker only accepts players; the NPC Tank relies on m_tankHitBy
	if tank:IsPlayer() then prop:SetPhysicsAttacker( tank, HITTABLE_TIME ) end
	prop.m_tankHitBy = tank
	prop.m_tankHitUntil = CurTime() + HITTABLE_TIME
	prop.m_tankHitVictims = {}
	if not prop.m_tankHitCallback then
		prop.m_tankHitCallback = prop:AddCallback( "PhysicsCollide", HittableCollide )
	end

	Tank.Particle( "tank_object_throw", prop:WorldSpaceCenter(), push:Angle() )
	return true
end

--------------------------------------------------------------------------------------------------------------
-- Claw (CTankClaw)
--------------------------------------------------------------------------------------------------------------
local SWING_YAW_START, SWING_YAW_END = 55, -55
local SWING_PITCH_START, SWING_PITCH_END = -15, 25

local function GetClaw( ent )
	local c = ent.m_tankClaw
	if not c then
		c = { nextAttack = 0, swinging = false }
		ent.m_tankClaw = c
	end
	return c
end

function Tank.IsSwinging( ent )
	local c = ent.m_tankClaw
	return c ~= nil and ( c.swinging or CurTime() < ( c.swingStart or 0 ) )
end

function Tank.CanSwing( ent )
	return CurTime() >= GetClaw( ent ).nextAttack and not Tank.IsThrowing( ent )
end

-- Is an incapacitated victim right in front of us? (ground pound instead of a swing)
local function FindPoundVictim( ent )
	if not Terror.IsIncapacitated then return nil end
	local eye = Tank.GetShootPos( ent )
	local aim = Tank.GetAimVector( ent )
	local range = cv.swing_range:GetFloat() + 40
	local best
	Terror.ForEachTarget( function( t )
		if Terror.IsIncapacitated( t ) then
			local to = t:WorldSpaceCenter() - eye
			if to:LengthSqr() < range * range then
				to:Normalize()
				to.z = 0
				local flat = Vector( aim.x, aim.y, 0 )
				flat:Normalize()
				if to:Dot( flat ) > 0.5 then best = t return false end
			end
		end
	end )
	return best
end

-- Start a swing (PrimaryAttack). Returns true if one started.
function Tank.ClawAttack( ent, weapon )
	local c = GetClaw( ent )
	local now = CurTime()
	if now < c.nextAttack or c.swinging or Tank.IsThrowing( ent ) or Tank.IsFrozen( ent ) then return false end

	c.weapon = weapon
	c.groundPound = FindPoundVictim( ent ) ~= nil
	c.swingStart = now + cv.windup_time:GetFloat()
	c.swingEnd = c.swingStart + cv.swing_duration:GetFloat()
	c.swinging = false
	c.hit = {}
	c.hitSurvivor = false
	c.hitZombie = false
	c.hitOther = false
	c.lastFist = nil
	c.nextAttack = c.swingStart + cv.swing_interval:GetFloat()

	if c.groundPound then
		local duration = cv.ground_pound_duration:GetFloat()
		PlayMain( ent, "ACT_HULK_ATTACK_LOW" )
		Tank.SetFrozen( ent, true )
		c.unfreezeAt = now + duration
	else
		PlayGesture( ent, "ACT_TERROR_ATTACK_MOVING" )
	end

	if Tank.Vocalize then Tank.Vocalize( ent, "HulkZombie.Attack" ) else Terror.EmitSound( ent, "HulkZombie.Attack" ) end
	return true
end

local function FistPosition( ent, c, t )
	local eye = Tank.GetShootPos( ent )
	local ang = Tank.GetAimVector( ent ):Angle()
	local range = cv.swing_range:GetFloat()

	if c.groundPound then
		ang.p = Lerp( t, 30, 75 )
		return eye + ang:Forward() * range * 1.2
	end

	ang.p = math.Clamp( ang.p, -45, 45 ) + Lerp( t, SWING_PITCH_START, SWING_PITCH_END )
	ang.y = ang.y + Lerp( t, SWING_YAW_START, SWING_YAW_END )
	return eye + ang:Forward() * range
end

local function OnFistHit( ent, c, victim, tr )
	local eye = Tank.GetShootPos( ent )
	local to = victim:WorldSpaceCenter() - eye
	to.z = 0
	to:Normalize()
	local inflictor = IsValid( c.weapon ) and c.weapon or ent
	local damage = Tank.GetDamage( victim )

	if Terror.IsValidTarget( victim ) then
		local incap = Terror.IsIncapacitated( victim )
		local fling = Vector( to.x, to.y, 0.4 ) * 800

		victim:TakeDamageInfo( MakeDamage( ent, inflictor, damage, DMG_CLUB, tr.HitPos, fling * 50 ) )

		if IsValid( victim ) then
			if victim:IsPlayer() and victim:Alive() and not incap then
				victim:SetGroundEntity( NULL )
				victim:SetVelocity( fling )
				victim:ViewPunch( Angle( -10, math.Rand( -10, 10 ), 0 ) )
				-- CTerrorPlayer::OnHitByTankPunch -> CTerrorPlayerAnimState::m_bPunchedByTank
				if not Terror.IsIncapacitated( victim ) then victim:SetNW2Float( "L4DTankPunched", CurTime() ) end
			elseif victim:IsNPC() and victim:Health() > 0 then
				victim:SetVelocity( fling )
			elseif victim:IsNextBot() and victim.loco and victim:Health() > 0 then
				victim.loco:Jump()
				victim.loco:SetVelocity( fling )
			end
		end

		if incap then
			Terror.EmitSound( ent, "HulkZombie.PunchIncap" )
			Tank.Particle( "tank_survivor_pound", tr.HitPos, angle_zero )
		else
			Terror.EmitSound( ent, "HulkZombie.Punch" )
		end

		c.hitSurvivor = true

		-- bots rage after a big hit (TankBehavior::OnAttackSuccess)
		if IsValid( victim ) and ( not Terror.IsAlive( victim ) or victim:Health() < 33 or Terror.IsIncapacitated( victim ) ) then
			Event( ent, "OnTankAttackSuccess", victim, incap )
		end
		return
	end

	if Terror.IsInfected( victim ) then
		victim:TakeDamageInfo( MakeDamage( ent, inflictor, damage, DMG_CLUB, tr.HitPos, Vector( to.x, to.y, 0.5 ) * 40000 ) )
		c.hitZombie = true
		return
	end

	c.hitOther = true

	if victim:GetClass() == "prop_door_rotating" then
		if Terror.BreakPropDoor then Terror.BreakPropDoor( victim, ent, to ) end
		return
	end

	if Tank.IsBreakable( victim ) then
		local dmgType = victim:GetClass() == "func_breakable_surf" and DMG_SLASH or DMG_CLUB
		victim:TakeDamageInfo( MakeDamage( ent, inflictor, damage, dmgType, tr.HitPos, to * 10000 ) )
		if IsValid( victim ) then LaunchProp( ent, victim, Tank.GetAimVector( ent ) ) end
		return
	end

	if victim:GetMoveType() == MOVETYPE_VPHYSICS then
		LaunchProp( ent, victim, Tank.GetAimVector( ent ) )
		Terror.EmitSound( ent, "HulkZombie.Punch" )
		return
	end
end

local fistMins, fistMaxs = Vector(), Vector()

local function SweepFist( ent, c, from, to )
	local r = cv.fist_radius:GetFloat()
	fistMins:SetUnpacked( -r, -r, -r )
	fistMaxs:SetUnpacked( r, r, r )

	local hit = c.hit
	local filter = function( e ) return e ~= ent and not hit[ e ] and not Tank.IsTank( e ) end

	for _ = 1, 6 do
		local tr = util.TraceHull( { start = from, endpos = to, mins = fistMins, maxs = fistMaxs, mask = MASK_SHOT_HULL, filter = filter } )
		local victim = tr.Entity
		if not tr.Hit or not IsValid( victim ) then break end
		hit[ victim ] = true
		OnFistHit( ent, c, victim, tr )
		if not IsValid( ent ) then return end
	end
end

-- Called every tick for every Tank actor (weapon Think / NextBot update)
function Tank.ClawThink( ent )
	local c = ent.m_tankClaw
	if not c then return end
	local now = CurTime()

	if c.unfreezeAt and now >= c.unfreezeAt then
		c.unfreezeAt = nil
		if not Tank.IsThrowing( ent ) and not ent.m_tankDying then
			Tank.SetFrozen( ent, false )
			StopMain( ent )
		end
	end

	if not c.swingStart then return end

	if now < c.swingStart then return end

	c.swinging = true
	local duration = math.max( c.swingEnd - c.swingStart, 0.01 )
	local t = math.Clamp( ( now - c.swingStart ) / duration, 0, 1 )
	local fist = FistPosition( ent, c, t )
	SweepFist( ent, c, c.lastFist or Tank.GetShootPos( ent ), fist )
	if not IsValid( ent ) then return end
	c.lastFist = fist

	if now >= c.swingEnd then
		c.swinging = false
		c.swingStart = nil

		if not ( c.hitSurvivor or c.hitZombie or c.hitOther ) then
			c.nextAttack = c.nextAttack - 0.5	-- tank_swing_miss_interval
			Terror.EmitSound( ent, "Claw.Swing" )
		elseif c.hitZombie and not c.hitSurvivor then
			c.nextAttack = c.nextAttack - 0.9	-- tank_swing_fast_interval
		end
	end
end

--------------------------------------------------------------------------------------------------------------
-- Rock throw (CThrow)
--------------------------------------------------------------------------------------------------------------
-- cycle the rock appears in the hand / leaves it (anim_hulk AE_ATTACK_HIT / AE_ATTACK_END)
local THROW_TIMING = {
	ACT_TANK_OVERHEAD_THROW = { 0.32, 0.8 },
	ACT_HULK_THROW = { 0.35, 0.67 },
}

function Tank.IsThrowing( ent )
	return ent.m_tankThrow ~= nil
end

function Tank.IsThrowReady( ent )
	if not cv.throw_allow:GetBool() then return false end
	return CurTime() >= ( ent.m_tankThrowReady or 0 ) and not Tank.IsThrowing( ent )
end

local function HoldPosition( ent )
	local id = ent:LookupAttachment( "debris" )
	if id and id > 0 then
		local att = ent:GetAttachment( id )
		if att then return att.Pos end
	end
	return Tank.GetShootPos( ent ) + Vector( 0, 0, 24 )
end
Tank.GetRockHoldPosition = HoldPosition

-- Activate the ability (SecondaryAttack). Returns true if a throw started.
function Tank.ThrowStart( ent )
	if not Tank.IsThrowReady( ent ) or Tank.IsSwinging( ent ) or ent.m_tankDying then return false end

	if not Tank.IsOnGround( ent ) then
		Terror.EmitSound( ent, "HulkZombie.Throw.Fail" )
		ent.m_tankThrowReady = CurTime() + 1
		return false
	end

	local act = "ACT_HULK_THROW"
	if Tank.HasActivity( ent, "ACT_TANK_OVERHEAD_THROW" ) and ( math.random( 2 ) == 1 or not Tank.HasActivity( ent, act ) ) then
		act = "ACT_TANK_OVERHEAD_THROW"
	end

	local duration = PlayMain( ent, act )
	if duration <= 0 then return false end

	local now = CurTime()
	local timing = THROW_TIMING[ act ]
	ent.m_tankThrow = {
		act = act,
		createAt = now + duration * timing[ 1 ],
		releaseAt = now + duration * timing[ 2 ],
		endAt = now + duration,
	}

	local ready = now + cv.throw_interval:GetFloat()
	ent.m_tankThrowReady = ready
	if ent:IsPlayer() then ent:SetNW2Float( "TankThrowReady", ready ) end

	Tank.SetFrozen( ent, true )
	Terror.EmitSound( ent, "HulkZombie.Throw.Pickup" )
	return true
end

function Tank.ThrowAbort( ent )
	local t = ent.m_tankThrow
	if not t then return end
	ent.m_tankThrow = nil
	if IsValid( t.rock ) and not t.released then t.rock:Remove() end
	if not ent.m_tankDying then
		Tank.SetFrozen( ent, false )
		StopMain( ent )
	end
end

function Tank.ThrowThink( ent )
	local t = ent.m_tankThrow
	if not t then return end
	local now = CurTime()

	if not t.rock and now >= t.createAt then
		local rock = ents.Create( "tank_rock" )
		if IsValid( rock ) then
			rock:SetPos( HoldPosition( ent ) )
			rock:SetOwner( ent )
			rock:Spawn()
			rock:SetThrower( ent )
			t.rock = rock
		else
			t.rock = false
		end
	end

	if t.rock and IsValid( t.rock ) and not t.released then
		t.rock:SetPos( HoldPosition( ent ) )

		if now >= t.releaseAt then
			t.released = true
			local vel = Tank.GetAimVector( ent ) * cv.throw_force:GetFloat() + Tank.GetVelocity( ent )
			t.rock:Launch( HoldPosition( ent ), vel )
			if Tank.Vocalize then Tank.Vocalize( ent, "HulkZombie.Throw" ) else Terror.EmitSound( ent, "HulkZombie.Throw" ) end
			Event( ent, "OnTankRockThrown", t.rock )
		end
	end

	if now >= t.endAt then
		ent.m_tankThrow = nil
		if IsValid( t.rock ) and not t.released then t.rock:Remove() end
		if not ent.m_tankDying then
			Tank.SetFrozen( ent, false )
			StopMain( ent )
		end
		Event( ent, "OnTankThrowFinished" )
	end
end

-- Everything a Tank actor runs per tick
function Tank.AbilityThink( ent )
	Tank.ClawThink( ent )
	if IsValid( ent ) then Tank.ThrowThink( ent ) end
end
