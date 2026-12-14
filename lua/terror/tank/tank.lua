-- tank.lua (server)
-- Tank game rules shared by every kind of Tank (CTerrorPlayer / Tank, game/server/terror/zombieplayerbot/tank/tank.cpp):
-- player Tanks (human or FakeClient bot), burning, death throes, frustration and music hooks.

Terror = Terror or {}
Terror.Tank = Terror.Tank or {}
local Tank = Terror.Tank
local cv = Tank.cv

local z_frustration_spawn_delay = CreateConVar( "z_frustration_spawn_delay", "10", FCVAR_CHEAT )
local tank_bot_kick_delay = CreateConVar( "tank_bot_kick_delay", "5", FCVAR_ARCHIVE, "Seconds after death before a Tank bot is kicked" )

local tank_music_dormant_delay = CreateConVar( "tank_music_dormant_delay", "3", FCVAR_ARCHIVE, "Seconds an active Tank can go without any valid target (ai_ignoreplayers, notarget, everyone dead) before it goes dormant and its music stops. 0 = never" )

local BURN_INTERVAL_DEFAULT = 0.2	-- FLAME_DAMAGE_INTERVAL
local DORMANT_CHECK_INTERVAL = 0.5

--------------------------------------------------------------------------------------------------------------
-- Music (terror/music) - every call is optional and protected
--------------------------------------------------------------------------------------------------------------
function Tank.MusicCall( name, ... )
	local music = Terror.Music
	local fn = music and music[ name ]
	if not fn then return end
	local ok, err = pcall( fn, ... )
	if not ok then ErrorNoHalt( "[L4D Tank] music ", name, ": ", tostring( err ), "\n" ) end
end

--------------------------------------------------------------------------------------------------------------
-- Living Tanks
--------------------------------------------------------------------------------------------------------------
Tank.ActiveList = Tank.ActiveList or {}

function Tank.GetAll()
	local list = Tank.ActiveList
	for i = #list, 1, -1 do
		local t = list[ i ]
		if not IsValid( t ) or not Tank.IsTank( t ) then table.remove( list, i ) end
	end
	return list
end

function Tank.OnSpawned( ent )
	local list = Tank.GetAll()
	for _, t in ipairs( list ) do
		if t == ent then return end
	end
	list[ #list + 1 ] = ent

	-- taking over a bot is the same Tank as far as the music is concerned (Terror.Music.ReplaceTank)
	local from = ent.m_tankTakeOverFrom
	ent.m_tankActive = IsValid( from ) and from.m_tankActive or nil
	ent.m_tankNoTargetSince = nil
	ent.m_tankDormantCheck = nil

	ent.m_tankDying = nil
	ent.m_tankDieAt = nil
	ent.m_tankFinishing = nil
	ent.m_tankClaw = nil
	ent.m_tankThrow = nil
	ent.m_tankThrowReady = nil
	ent.m_tankLastBurn = nil

	hook.Run( "TerrorTankSpawned", ent )
end

local function AnyActive( except )
	for _, t in ipairs( Tank.GetAll() ) do
		if t ~= except and t.m_tankActive then return true end
	end
	return false
end

-- The Tank is "in play" for the music once it has engaged a valid target (seen, hurt by, or attacking one).
-- Targets come from Terror.IsValidTarget, so ai_ignoreplayers / notarget / z_target_* keep it dormant.
function Tank.Activate( ent )
	if not IsValid( ent ) or ent.m_tankActive or ent.m_tankDying then return end
	if not table.HasValue( Tank.GetAll(), ent ) then return end

	local first = not AnyActive( ent )
	ent.m_tankActive = true
	Tank.MusicCall( "OnTankSpawned", ent )
	if first then Tank.MusicCall( "OnTankInPlay", true ) end
	hook.Run( "TerrorTankActivated", ent )
end

function Tank.IsActive( ent )
	return IsValid( ent ) and ent.m_tankActive == true
end

-- Back to dormant once no valid target exists at all; the music stops when no other Tank is active
function Tank.Deactivate( ent )
	if not IsValid( ent ) or not ent.m_tankActive then return end
	ent.m_tankActive = nil
	ent.m_tankNoTargetSince = nil
	Tank.MusicCall( "OnTankDormant", ent )
	if not AnyActive( ent ) then Tank.MusicCall( "OnTankInPlay", false ) end
	hook.Run( "TerrorTankDeactivated", ent )
end

function Tank.OnRemoved( ent )
	local list = Tank.ActiveList
	local found = false
	for i = #list, 1, -1 do
		if list[ i ] == ent or not IsValid( list[ i ] ) then
			if list[ i ] == ent then found = true end
			table.remove( list, i )
		end
	end
	if found and ent.m_tankActive and not AnyActive( ent ) then
		Tank.MusicCall( "OnTankInPlay", false )
	end
	if found then ent.m_tankActive = nil end
end

hook.Add( "EntityRemoved", "Terror.TankList", function( ent )
	if ent.m_tankRegistered then Tank.OnRemoved( ent ) end
end )

--------------------------------------------------------------------------------------------------------------
-- Player Tanks
--------------------------------------------------------------------------------------------------------------
function Tank.MakePlayerTank( ply )
	local mdl = Tank.SelectModel()
	if not mdl then
		ply:ChatPrint( "[L4D Tank] No Tank model found - mount Left 4 Dead 2 content." )
		return false
	end

	ply.m_tankPending = nil
	ply:SetNW2Bool( "TerrorTank", true )
	ply:SetNW2Bool( "TankFrozen", false )
	ply:SetNW2Float( "TankSpeedScale", 1 )
	ply:SetNW2Float( "TankFrustration", 0 )
	ply:SetNW2Float( "TankThrowReady", 0 )
	if Tank.StopMainActivity then Tank.StopMainActivity( ply ) end

	ply:SetModel( mdl )
	ply:SetSkin( 0 )
	for i = 0, ply:GetNumBodyGroups() - 1 do ply:SetBodygroup( i, 0 ) end

	local hp = math.floor( Tank.GetMaxHealth() )
	ply:SetMaxHealth( hp )
	ply:SetHealth( hp )
	ply:SetArmor( 0 )

	-- infected team membership outlives the Tank (dead teammates keep their HUD slot until respawn / kick)
	Terror.InfectedTeam.Set( ply, "Tank" )

	-- CBaseEntity::OnTakeDamage shoves MOVETYPE_WALK entities away from the inflictor (up to 1000 u/s);
	-- the L4D2 Tank isn't pushed around by damage
	ply:AddEFlags( EFL_NO_DAMAGE_FORCES )

	local speed = cv.speed:GetFloat()
	ply:SetRunSpeed( speed )
	ply:SetWalkSpeed( speed )
	ply:SetSlowWalkSpeed( cv.walk_speed:GetFloat() )
	ply:SetCrouchedWalkSpeed( 0.4 )
	ply:SetJumpPower( 200 )
	ply:AllowFlashlight( false )
	if ply:FlashlightIsOn() then ply:Flashlight( false ) end

	ply:StripWeapons()
	ply:StripAmmo()
	ply:Give( "weapon_tank_claw" )
	ply:SelectWeapon( "weapon_tank_claw" )

	ply.m_tankRegistered = true
	ply.m_tankFrustrationTimer = CurTime() + z_frustration_spawn_delay:GetFloat()
	ply.m_tankFrustration = 0

	Tank.OnSpawned( ply )
	return true
end

-- Turn a player Tank back into a normal player (they keep living with their normal loadout on next spawn)
function Tank.ClearPlayerTank( ply )
	ply.m_tankPending = nil
	ply.m_tankRegistered = nil
	ply:SetNW2Bool( "TerrorTank", false )
	ply:RemoveEFlags( EFL_NO_DAMAGE_FORCES )
	ply:SetNW2Bool( "TankFrozen", false )
	ply:SetNW2Bool( "TankDying", false )
	ply:SetNW2Float( "TankSpeedScale", 1 )
	-- a dead Tank keeps its death sequence so the ragdoll starts from that pose
	if Tank.StopMainActivity and ply:Alive() then Tank.StopMainActivity( ply ) end
	if Tank.ThrowAbort and ply.m_tankThrow then Tank.ThrowAbort( ply ) end
	ply.m_tankDying = nil
	ply.m_tankDieAt = nil
	ply:AllowFlashlight( true )
	Tank.OnRemoved( ply )
end

-- the Tank skips the normal loadout and player model
hook.Add( "PlayerLoadout", "Terror.Tank", function( ply )
	if ply.m_tankPending or Tank.IsPlayerTank( ply ) then return true end
end )

hook.Add( "PlayerSetModel", "Terror.Tank", function( ply )
	if ply.m_tankPending or Tank.IsPlayerTank( ply ) then return true end
end )

hook.Add( "PlayerSpawn", "Terror.Tank", function( ply )
	ply.m_tankDiedAsTank = nil
	local wantsTank = ply.m_tankPending or Tank.IsPlayerTank( ply )
	ply:SetNW2Bool( "TerrorTank", false )
	if not wantsTank then
		Terror.InfectedTeam.Remove( ply )
		ply:RemoveEFlags( EFL_NO_DAMAGE_FORCES )
		return
	end
	ply.m_tankPending = true

	-- after the gamemode's spawn (player class speeds, hands, ...)
	timer.Simple( 0, function()
		if IsValid( ply ) and ply:Alive() and ply.m_tankPending then
			Tank.MakePlayerTank( ply )
			if ply.m_tankSpawnPos then
				ply:SetPos( ply.m_tankSpawnPos )
				if ply.m_tankSpawnAng then ply:SetEyeAngles( ply.m_tankSpawnAng ) end
				ply.m_tankSpawnPos, ply.m_tankSpawnAng = nil, nil
			end
			if ply.m_tankSpawnHealth then
				ply:SetHealth( math.min( ply.m_tankSpawnHealth, ply:GetMaxHealth() ) )
				ply.m_tankSpawnHealth = nil
			end
			hook.Run( "TerrorPlayerTankSpawned", ply )
		end
	end )
end )

hook.Add( "PlayerDeath", "Terror.Tank", function( ply )
	if not Tank.IsPlayerTank( ply ) then return end

	if not ply.m_tankDying then Tank.MusicCall( "OnTankKilled", ply ) end
	ply.m_tankDiedAsTank = true
	Tank.ClearPlayerTank( ply )

	if ply:IsBot() and ply.m_isTankBot then
		local delay = tank_bot_kick_delay:GetFloat()
		timer.Simple( delay, function()
			if IsValid( ply ) and not ply:Alive() then ply:Kick( "Tank killed" ) end
		end )
	end
end )

-- dead Tank bots wait to be kicked instead of respawning as normal players
hook.Add( "PlayerDeathThink", "Terror.Tank", function( ply )
	if ply.m_isTankBot then return false end
end )

hook.Add( "PlayerDisconnected", "Terror.Tank", function( ply )
	if ply.m_tankRegistered then Tank.OnRemoved( ply ) end
end )

hook.Add( "PlayerSilentDeath", "Terror.Tank", function( ply )
	if Tank.IsPlayerTank( ply ) then Tank.ClearPlayerTank( ply ) end
end )

-- don't let players pick tank-incompatible stuff up
hook.Add( "PlayerCanPickupItem", "Terror.Tank", function( ply )
	if Tank.IsPlayerTank( ply ) then return false end
end )

hook.Add( "PlayerSwitchFlashlight", "Terror.Tank", function( ply, on )
	if on and Tank.IsPlayerTank( ply ) then return false end
end )

--------------------------------------------------------------------------------------------------------------
-- Damage: burning, death throes
--------------------------------------------------------------------------------------------------------------
local function GetBurnDuration()
	local diff = Tank.GetDifficulty()
	if diff == "Impossible" then return cv.burn_expert:GetFloat() end
	if diff == "Hard" then return cv.burn_hard:GetFloat() end
	return cv.burn_normal:GetFloat()
end

local function IsFlameTick( ent, dmginfo )
	if bit.band( dmginfo:GetDamageType(), DMG_DIRECT ) ~= 0 then return true end
	local inflictor = dmginfo:GetInflictor()
	return IsValid( inflictor ) and inflictor:GetClass() == "entityflame"
end

function Tank.StartDying( ent, dmginfo )
	if ent.m_tankDying then return end
	ent.m_tankDying = true

	ent.m_tankDeathInfo = {
		attacker = dmginfo:GetAttacker(),
		inflictor = dmginfo:GetInflictor(),
		type = dmginfo:GetDamageType(),
		force = dmginfo:GetDamageForce(),
		pos = dmginfo:GetDamagePosition(),
	}

	ent:SetHealth( 1 )
	if Tank.ThrowAbort then Tank.ThrowAbort( ent ) end
	local c = ent.m_tankClaw
	if c then
		c.swingStart = nil
		c.swinging = false
		c.unfreezeAt = nil
	end
	Tank.SetFrozen( ent, true )
	if ent:IsPlayer() then ent:SetNW2Bool( "TankDying", true ) end

	Terror.EmitSound( ent, "HulkZombie.Die" )

	local act = Tank.GetVelocity( ent ):Length2D() > 50 and "ACT_TERROR_DIE_WHILE_RUNNING" or "ACT_TERROR_DIE_FROM_STAND"
	if not Tank.HasActivity( ent, act ) then act = "ACT_TERROR_DIE_FROM_STAND" end

	local duration = 0
	if Tank.HasActivity( ent, act ) then duration = Tank.PlayMain( ent, act ) or 0 end

	if not ent:IsPlayer() then
		-- nothing else may replace the death animation
		local body = ent.GetBodyInterface and ent:GetBodyInterface()
		if body then body.m_activityFlags = bit.bor( body.m_activityFlags or 0, NB.ACTIVITY_UNINTERRUPTIBLE ) end
	end

	-- ragdoll just before the animation ends so the pose carries over
	ent.m_tankDieAt = CurTime() + math.Clamp( duration * 0.95, 0.1, 8 )

	Tank.MusicCall( "OnTankKilled", ent )
	hook.Run( "TerrorTankDying", ent )
end

function Tank.FinishDying( ent )
	if not ent.m_tankDying or ent.m_tankFinishing then return end
	ent.m_tankDieAt = nil

	local info = ent.m_tankDeathInfo or {}
	local dmg = DamageInfo()
	dmg:SetAttacker( IsValid( info.attacker ) and info.attacker or ent )
	dmg:SetInflictor( IsValid( info.inflictor ) and info.inflictor or ent )
	dmg:SetDamage( ent:Health() + 1000 )
	dmg:SetDamageType( info.type or DMG_GENERIC )
	dmg:SetDamageForce( info.force or vector_origin )
	dmg:SetDamagePosition( info.pos or ent:WorldSpaceCenter() )

	ent.m_tankFinishing = true
	ent:TakeDamageInfo( dmg )
	if IsValid( ent ) then
		ent.m_tankFinishing = nil
		if ent:IsPlayer() and ent:Alive() then ent:Kill() end
	end
end

hook.Add( "EntityTakeDamage", "Terror.TankDamage", function( ent, dmginfo )
	if not Tank.IsTank( ent ) then
		-- human Tanks get frustrated unless they hurt someone (ResetFrustrationLevel)
		local attacker = dmginfo:GetAttacker()
		if IsValid( attacker ) and attacker:IsPlayer() and Tank.IsPlayerTank( attacker ) and Terror.IsValidTarget( ent ) and dmginfo:GetDamage() > 0 then
			attacker.m_tankFrustration = 0
			attacker:SetNW2Float( "TankFrustration", 0 )
			attacker.m_tankFrustrationTimer = CurTime() + 2
		end
		return
	end

	if ent.m_tankDying then
		if ent.m_tankFinishing then return end
		return true
	end

	local attacker = dmginfo:GetAttacker()

	-- other infected (and our own punched props / rocks) don't hurt the Tank
	if IsValid( attacker ) and attacker ~= ent and ( Tank.IsTank( attacker ) or Terror.IsInfected( attacker ) ) then
		return true
	end
	local inflictor = dmginfo:GetInflictor()
	if IsValid( inflictor ) and IsValid( inflictor.m_tankHitBy ) and CurTime() <= ( inflictor.m_tankHitUntil or 0 ) then
		return true
	end

	if not ent.m_tankActive and Terror.IsValidTarget( attacker ) then Tank.Activate( ent ) end

	-- TERROR: damage from burning is scaled to last a specific duration
	if dmginfo:IsDamageType( DMG_BURN ) then
		if ent:IsOnFire() and IsFlameTick( ent, dmginfo ) then
			local now = CurTime()
			local interval = ent.m_tankLastBurn and math.Clamp( now - ent.m_tankLastBurn, 0.05, 0.5 ) or BURN_INTERVAL_DEFAULT
			ent.m_tankLastBurn = now
			dmginfo:SetDamage( math.max( ent:GetMaxHealth() / GetBurnDuration() * interval, 1 ) )
			if IsValid( ent.m_tankBurner ) then dmginfo:SetAttacker( ent.m_tankBurner ) end
		else
			if IsValid( attacker ) and attacker ~= ent then ent.m_tankBurner = attacker end
			if not ent:IsOnFire() then
				ent:Ignite( 9999 )
				if Tank.OnIgnited then Tank.OnIgnited( ent ) end
			end
		end
	end

	-- the Tank can't be gibbed by fall damage etc in one hit... but anything lethal starts the death throes
	if dmginfo:GetDamage() >= ent:Health() then
		Tank.StartDying( ent, dmginfo )
		return true
	end
end )

--------------------------------------------------------------------------------------------------------------
-- Per-tick: death throes, frustration, NPC-independent player Tank upkeep
--------------------------------------------------------------------------------------------------------------
local function UpdateFrustration( ply, now )
	if not cv.frustration:GetBool() or ply:IsBot() or ply.m_tankDying then
		if ply.m_tankFrustration ~= 0 then
			ply.m_tankFrustration = 0
			ply:SetNW2Float( "TankFrustration", 0 )
		end
		return
	end

	if Tank.UpdateVision then Tank.UpdateVision( ply ) end

	if now < ( ply.m_tankFrustrationTimer or 0 ) then return end
	-- nil = never seen a survivor, which frustrates too
	local sinceLOS = Tank.GetTimeSinceVisible( ply )
	if sinceLOS and sinceLOS <= cv.frustration_los_delay:GetFloat() then return end

	ply.m_tankFrustrationTimer = now + 1

	local anyAlive = false
	Terror.ForEachTarget( function( t )
		if t:IsPlayer() and not Terror.IsIncapacitated( t ) then anyAlive = true return false end
	end )
	if not anyAlive then
		ply.m_tankFrustration = 0
		ply:SetNW2Float( "TankFrustration", 0 )
		return
	end

	local rate = 100 / math.max( cv.frustration_lifetime:GetInt(), 1 )
	ply.m_tankFrustration = math.min( 100, ( ply.m_tankFrustration or 0 ) + rate )
	ply:SetNW2Float( "TankFrustration", ply.m_tankFrustration )

	if ply.m_tankFrustration >= 100 and not ply:IsOnFire() then
		ply:ChatPrint( "[L4D Tank] You lost control of the Tank!" )
		Tank.ReplaceWithBot( ply )
	end
end

-- Give a player's Tank to a bot (CTerrorPlayer::ReplaceWithBot)
function Tank.ReplaceWithBot( ply )
	local pos, ang, health = ply:GetPos(), ply:EyeAngles(), ply:Health()
	Tank.ClearPlayerTank( ply )
	ply:KillSilent()

	if Tank.SpawnBot then
		Tank.SpawnBot( pos, Angle( 0, ang.y, 0 ), { health = health, attack = true } )
	end
end

local function AnyTargetFor( t )
	local found = false
	Terror.ForEachTarget( function( e )
		if e ~= t then
			found = true
			return false
		end
	end )
	return found
end

-- active <-> dormant: wake on sight of a valid target, sleep once none exist for tank_music_dormant_delay
local function UpdateActivity( t, now )
	if t.m_tankDying then return end
	if not t.m_tankActive then
		if Tank.IsVisibleToTargets( t ) then Tank.Activate( t ) end
		return
	end

	if now < ( t.m_tankDormantCheck or 0 ) then return end
	t.m_tankDormantCheck = now + DORMANT_CHECK_INTERVAL

	local delay = tank_music_dormant_delay:GetFloat()
	if delay <= 0 or AnyTargetFor( t ) then
		t.m_tankNoTargetSince = nil
		return
	end
	t.m_tankNoTargetSince = t.m_tankNoTargetSince or now
	if now - t.m_tankNoTargetSince >= delay then Tank.Deactivate( t ) end
end

hook.Add( "Think", "Terror.Tank", function()
	local list = Tank.ActiveList
	if #list == 0 then return end
	local now = CurTime()

	for i = #list, 1, -1 do
		local t = list[ i ]
		if IsValid( t ) then
			if t.m_tankDying and t.m_tankDieAt and now >= t.m_tankDieAt then
				Tank.FinishDying( t )
			elseif t:IsPlayer() and Tank.IsPlayerTank( t ) and t:Alive() then
				UpdateFrustration( t, now )
				if Tank.UpdatePlayerFootsteps then Tank.UpdatePlayerFootsteps( t ) end
				if Tank.UpdateSounds then Tank.UpdateSounds( t, now ) end
				UpdateActivity( t, now )
			elseif not t:IsPlayer() then
				if Tank.UpdateSounds then Tank.UpdateSounds( t, now ) end
				UpdateActivity( t, now )
			end
		end
	end
end )

--------------------------------------------------------------------------------------------------------------
-- Commands
--------------------------------------------------------------------------------------------------------------
concommand.Add( "l4d_become_tank", function( ply )
	if not IsValid( ply ) then return end
	if not cv.allow_human:GetBool() then
		ply:ChatPrint( "[L4D Tank] Playing as the Tank is disabled (z_tank_allow_human 0)." )
		return
	end
	if Tank.IsPlayerTank( ply ) then return end
	if not Tank.SelectModel() then
		ply:ChatPrint( "[L4D Tank] No Tank model found - mount Left 4 Dead 2 content." )
		return
	end

	ply.m_tankPending = true
	if ply:Alive() then
		ply.m_tankSpawnPos = ply:GetPos()
		ply.m_tankSpawnAng = ply:EyeAngles()
	end
	ply:Spawn()
end, nil, "Become the Tank (requires z_tank_allow_human 1)" )

concommand.Add( "l4d_leave_tank", function( ply )
	if not IsValid( ply ) or not Tank.IsPlayerTank( ply ) then return end
	local pos, ang = ply:GetPos(), ply:EyeAngles()
	Tank.ClearPlayerTank( ply )
	ply:Spawn()
	ply:SetPos( pos )
	ply:SetEyeAngles( ang )
end, nil, "Stop playing as the Tank" )
