-- terrorutil.lua
-- GMod replacements for the L4D "Terror" game systems the Infected depend on
-- (survivor collectors from terrorfunctorutils.h, TheNavMesh queries, the NextBot sound/weapon-fired events)
--
-- In L4D the Infected only care about Survivors. In GMod a "target" is any living player, NPC,
-- or non-infected NextBot. All lists are cached and maintained by entity hooks - never scanned per-tick.

Terror = Terror or {}

local IsValid = IsValid
local CurTime = CurTime

local INFECTED_CLASS = "infected"

--------------------------------------------------------------------------------------------------------------
-- Cached entity lists
--------------------------------------------------------------------------------------------------------------
Terror.InfectedList = Terror.InfectedList or {}	-- array of living infected
Terror.NonPlayerTargets = Terror.NonPlayerTargets or {}	-- array of NPCs / NextBots that may be attacked

local ai_ignoreplayers = GetConVar( "ai_ignoreplayers" )
local z_target_npcs = CreateConVar( "z_target_npcs", "1", FCVAR_ARCHIVE, "Infected will attack NPCs" )
local z_target_nextbots = CreateConVar( "z_target_nextbots", "1", FCVAR_ARCHIVE, "Infected will attack other (non-infected) NextBots" )
local z_target_players = CreateConVar( "z_target_players", "1", FCVAR_ARCHIVE, "Infected will attack players" )

function Terror.IsInfected( ent )
	return IsValid( ent ) and ent:GetClass() == INFECTED_CLASS
end

-- Special infected bosses (Tank NPC class names)
Terror.BossClasses = Terror.BossClasses or { l4d_tank = true }
Terror.BossList = Terror.BossList or {}	-- array of living boss NPCs

-- Is this entity on the infected team (commons, boss NPCs, players/bots playing a special infected)?
function Terror.IsInfectedTeam( ent )
	if not IsValid( ent ) then return false end
	local cls = ent:GetClass()
	if cls == INFECTED_CLASS or Terror.BossClasses[ cls ] then return true end
	return ent:IsPlayer() and ent:GetNW2Bool( "TerrorTank", false )
end

local function ArrayRemove( list, ent )
	for i = #list, 1, -1 do
		if list[ i ] == ent then
			list[ i ] = list[ #list ]
			list[ #list ] = nil
			return
		end
	end
end

local function ArrayAddUnique( list, ent )
	for i = 1, #list do
		if list[ i ] == ent then return end
	end
	list[ #list + 1 ] = ent
end

function Terror.RegisterInfected( ent ) ArrayAddUnique( Terror.InfectedList, ent ) end
function Terror.UnregisterInfected( ent ) ArrayRemove( Terror.InfectedList, ent ) end

-- NPC "monsters" that should not be attacked (scripted/unkillable things)
local IGNORED_NPC_CLASSES = {
	npc_bullseye = true, npc_enemyfinder = true, npc_furniture = true, npc_grenade_frag = true,
	npc_launcher = true, npc_maker = true, npc_template_maker = true, npc_heli_avoidsphere = true,
	npc_cranedriver = true, npc_apcdriver = true, npc_missiledefense = true, npc_satchel = true,
	npc_tripmine = true, npc_barnacle_tongue_tip = true, npc_puppet = true,
}

local function IsCandidateNonPlayer( ent )
	if not IsValid( ent ) then return false end
	if ent:GetClass() == INFECTED_CLASS or Terror.BossClasses[ ent:GetClass() ] then return false end
	if ent:IsNPC() then return not IGNORED_NPC_CLASSES[ ent:GetClass() ] end
	if ent:IsNextBot() then return true end
	return false
end

hook.Add( "OnEntityCreated", "Terror_TrackTargets", function( ent )
	-- class/type info is not reliable until the entity has initialized
	timer.Simple( 0, function()
		if IsCandidateNonPlayer( ent ) then
			ArrayAddUnique( Terror.NonPlayerTargets, ent )

			if ent:IsNPC() then
				-- make NPCs hate (and be hated by) the infected
				for _, inf in ipairs( Terror.InfectedList ) do
					if IsValid( inf ) then Terror.SetupRelationship( inf, ent ) end
				end
				for _, boss in ipairs( Terror.BossList ) do
					if IsValid( boss ) then Terror.SetupRelationship( boss, ent ) end
				end
			end
		end
	end )
end )

hook.Add( "EntityRemoved", "Terror_TrackTargets", function( ent )
	ArrayRemove( Terror.NonPlayerTargets, ent )
	ArrayRemove( Terror.BossList, ent )
	if ent:GetClass() == INFECTED_CLASS then
		ArrayRemove( Terror.InfectedList, ent )
	end
end )

-- Populate lists after a Lua refresh
local function RebuildLists()
	Terror.InfectedList = {}
	Terror.NonPlayerTargets = {}
	for _, ent in ipairs( ents.GetAll() ) do
		if ent:GetClass() == INFECTED_CLASS then
			if ent:Health() > 0 then Terror.InfectedList[ #Terror.InfectedList + 1 ] = ent end
		elseif IsCandidateNonPlayer( ent ) then
			Terror.NonPlayerTargets[ #Terror.NonPlayerTargets + 1 ] = ent
		end
	end
end
hook.Add( "InitPostEntity", "Terror_TrackTargets", RebuildLists )
if GAMEMODE then RebuildLists() end

function Terror.SetupRelationship( infected, npc )
	if not ( IsValid( npc ) and npc:IsNPC() ) then return end
	if z_target_npcs:GetBool() then
		npc:AddEntityRelationship( infected, D_HT, 50 )
	else
		npc:AddEntityRelationship( infected, D_NU, 50 )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Target validity ("Survivor" equivalents)
--------------------------------------------------------------------------------------------------------------

-- Is this entity alive?
function Terror.IsAlive( ent )
	if not IsValid( ent ) then return false end
	if ent:IsPlayer() then return ent:Alive() end
	if ent:IsNPC() then return ent:Health() > 0 and ent:GetNPCState() ~= NPC_STATE_DEAD end
	return ent:Health() > 0
end

-- Is this entity something infected want to kill? (CTerrorPlayer::IsOnASurvivorTeam equivalent)
function Terror.IsValidTarget( ent )
	if not IsValid( ent ) then return false end

	if ent:IsPlayer() then
		if not z_target_players:GetBool() then return false end
		if ai_ignoreplayers and ai_ignoreplayers:GetBool() then return false end
		if not ent:Alive() or ent:GetObserverMode() ~= OBS_MODE_NONE then return false end
		if ent:IsFlagSet( FL_NOTARGET ) then return false end
		if ent:GetNW2Bool( "TerrorTank", false ) then return false end
		return true
	end

	if ent:GetClass() == INFECTED_CLASS or Terror.BossClasses[ ent:GetClass() ] then return false end

	if ent:IsNPC() then
		if not z_target_npcs:GetBool() then return false end
		if IGNORED_NPC_CLASSES[ ent:GetClass() ] then return false end
		if ent:IsFlagSet( FL_NOTARGET ) then return false end
		return Terror.IsAlive( ent )
	end

	if ent:IsNextBot() then
		if not z_target_nextbots:GetBool() then return false end
		if ent:IsFlagSet( FL_NOTARGET ) then return false end
		return ent:Health() > 0
	end

	return false
end

-- Iterate all valid targets: fn( ent ) - return false to stop
function Terror.ForEachTarget( fn )
	for _, ply in ipairs( player.GetAll() ) do
		if Terror.IsValidTarget( ply ) then
			if fn( ply ) == false then return false end
		end
	end

	local list = Terror.NonPlayerTargets
	for i = #list, 1, -1 do
		local ent = list[ i ]
		if not IsValid( ent ) then
			table.remove( list, i )
		elseif Terror.IsValidTarget( ent ) then
			if fn( ent ) == false then return false end
		end
	end

	return true
end

-- Return the closest valid target to 'pos' within maxRange (or nil), and its distance
function Terror.GetClosestTarget( pos, maxRange, filter )
	local best, bestDistSq = nil, ( maxRange or 999999 ) ^ 2
	Terror.ForEachTarget( function( ent )
		local d = ent:GetPos():DistToSqr( pos )
		if d < bestDistSq and ( not filter or filter( ent ) ) then
			best, bestDistSq = ent, d
		end
	end )
	return best, best and math.sqrt( bestDistSq ) or nil
end

-- Eye/center helpers that work for players, NPCs and NextBots
function Terror.GetEyePos( ent )
	if ent.GetBodyInterface then
		return ent:GetBodyInterface():GetEyePosition()
	end
	return ent:EyePos()
end

function Terror.GetCenter( ent )
	return ent:WorldSpaceCenter()
end

-- CTerrorPlayer::IsIncapacitated equivalent: GMod has no incap state, but allow other addons to provide one
function Terror.IsIncapacitated( ent )
	if not IsValid( ent ) then return false end
	if ent.IsIncapacitated and isfunction( ent.IsIncapacitated ) then
		return ent:IsIncapacitated() and true or false
	end
	return ent:GetNWBool( "Incapacitated", false )
end

-- Return the nav area the entity is on (cached on the entity, refreshed at most every 0.5 s)
function Terror.GetLastKnownArea( ent )
	if not IsValid( ent ) then return nil end

	local now = CurTime()
	if ent.m_terrorAreaTime and now - ent.m_terrorAreaTime < 0.5 then
		local area = ent.m_terrorArea
		if area and area:IsValid() then return area end
	end

	ent.m_terrorAreaTime = now
	local area = navmesh.GetNearestNavArea( ent:GetPos(), false, 128, false, true )
	if area then ent.m_terrorArea = area end
	return ent.m_terrorArea
end

--------------------------------------------------------------------------------------------------------------
-- Nav area cache (never call navmesh.GetAllNavAreas per call or on a timer)
--------------------------------------------------------------------------------------------------------------
local navCache = nil

function Terror.GetAllNavAreas()
	if navCache then
		-- only rebuild if the mesh has been edited/regenerated and an area went invalid
		local first = navCache[ 1 ]
		if first == nil or first:IsValid() then
			return navCache
		end
	end

	navCache = navmesh.GetAllNavAreas() or {}
	return navCache
end

hook.Add( "InitPostEntity", "Terror_NavCache", function() navCache = nil end )

-- TheNavMesh IsBottleneck() doesn't exist in GMod - approximate with narrow areas
function Terror.IsBottleneck( area )
	if not area then return false end
	return area:GetSizeX() < 60 or area:GetSizeY() < 60
end

--------------------------------------------------------------------------------------------------------------
-- Sounds -> OnSound events (replaces INextBot::OnSound / OnWeaponFired dispatch)
--------------------------------------------------------------------------------------------------------------
local HEAR_BROADCAST_RANGE = 2500

-- Deliver an OnSound event to every infected within 'range' of 'pos'
function Terror.BroadcastSound( source, pos, keys, range )
	range = range or HEAR_BROADCAST_RANGE
	local rangeSq = range * range
	for _, inf in ipairs( Terror.InfectedList ) do
		if IsValid( inf ) and inf.NB_Event and inf ~= source and inf:GetPos():DistToSqr( pos ) < rangeSq then
			inf:NB_Event( "OnSound", source, pos, keys )
		end
	end
end

-- Make infected react to 'source' as if a L4D "reaction" sound had been played
-- reaction: "SeekAndDestroy" or "ChaseFromAnywhere"
function Terror.EmitReactionSound( source, reaction, range )
	if not IsValid( source ) then return end
	Terror.BroadcastSound( source, source:GetPos(), { Reaction = reaction }, range or 99999 )
end

-- Track when targets last fired a weapon
local function RecordGunfire( shooter )
	if not IsValid( shooter ) then return end

	local now = CurTime()
	-- throttle broadcasts for automatic weapons
	if shooter.m_terrorLastFireBroadcast and now - shooter.m_terrorLastFireBroadcast < 0.2 then
		shooter.m_terrorLastFireTime = now
		return
	end

	shooter.m_terrorLastFireTime = now
	shooter.m_terrorLastFireBroadcast = now

	Terror.BroadcastSound( shooter, shooter:GetPos(), { Gunfire = true } )
end

hook.Add( "EntityFireBullets", "Terror_HearGunfire", function( ent, data )
	local shooter = ent
	if IsValid( data.Attacker ) then shooter = data.Attacker end
	if Terror.IsInfected( shooter ) then return end
	if not ( shooter:IsPlayer() or shooter:IsNPC() or shooter:IsNextBot() ) then return end
	RecordGunfire( shooter )
end )

function Terror.GetTimeSinceWeaponFired( ent )
	if not IsValid( ent ) or not ent.m_terrorLastFireTime then return 99999.9 end
	return CurTime() - ent.m_terrorLastFireTime
end

-- Footsteps: let infected hear players moving around
hook.Add( "PlayerFootstep", "Terror_HearFootsteps", function( ply, pos )
	local now = CurTime()
	if ply.m_terrorLastStepBroadcast and now - ply.m_terrorLastStepBroadcast < 0.3 then return end
	ply.m_terrorLastStepBroadcast = now
	Terror.BroadcastSound( ply, pos, { Footstep = true }, 1000 )
end )

--------------------------------------------------------------------------------------------------------------
-- Difficulty (z_difficulty equivalent): GMod skill 1/2/3, plus z_difficulty override
--------------------------------------------------------------------------------------------------------------
local z_difficulty = CreateConVar( "z_difficulty", "", FCVAR_ARCHIVE, "Infected difficulty: Easy, Normal, Hard, Impossible (blank = follow 'skill')" )

-- Returns "Easy", "Normal", "Hard" or "Impossible"
function Terror.GetDifficulty()
	local d = string.lower( z_difficulty:GetString() )
	if d == "easy" then return "Easy" end
	if d == "normal" then return "Normal" end
	if d == "hard" or d == "advanced" then return "Hard" end
	if d == "impossible" or d == "expert" then return "Impossible" end

	local skill = game.GetSkillLevel()
	if skill <= 1 then return "Easy" end
	if skill >= 3 then return "Hard" end
	return "Normal"
end

--------------------------------------------------------------------------------------------------------------
-- Sound helper: only emit sound scripts that exist (L4D2 sound scripts may not be mounted)
--------------------------------------------------------------------------------------------------------------
local soundExists = {}

function Terror.SoundExists( name )
	local e = soundExists[ name ]
	if e == nil then
		e = sound.GetProperties( name ) ~= nil
		soundExists[ name ] = e
	end
	return e
end

local z_sound_fallback = CreateConVar( "z_sound_fallback", "1", FCVAR_ARCHIVE, "Use HL2 zombie sounds when L4D sound scripts are missing" )

-- keyword -> HL2 sounds, checked in order
local FALLBACKS = {
	{ "die", { "npc/zombie/zombie_die1.wav", "npc/zombie/zombie_die2.wav", "npc/zombie/zombie_die3.wav" } },
	{ "death", { "npc/zombie/zombie_die1.wav", "npc/zombie/zombie_die2.wav", "npc/zombie/zombie_die3.wav" } },
	{ "miss", { "npc/zombie/claw_miss1.wav", "npc/zombie/claw_miss2.wav" } },
	{ "punch", { "npc/zombie/claw_strike1.wav", "npc/zombie/claw_strike2.wav", "npc/zombie/claw_strike3.wav" } },
	{ "hit", { "npc/zombie/claw_strike1.wav", "npc/zombie/claw_strike2.wav", "npc/zombie/claw_strike3.wav" } },
	{ "claw", { "npc/zombie/claw_strike1.wav", "npc/zombie/claw_strike2.wav", "npc/zombie/claw_strike3.wav" } },
	{ "door", { "npc/zombie/zombie_pound_door.wav" } },
	{ "bulletimpact", {} },
	{ "ignite", { "npc/zombie/zombie_pain1.wav", "npc/zombie/zombie_pain3.wav", "npc/zombie/zombie_pain5.wav" } },
	{ "shot", { "npc/zombie/zombie_pain1.wav", "npc/zombie/zombie_pain2.wav", "npc/zombie/zombie_pain3.wav", "npc/zombie/zombie_pain4.wav", "npc/zombie/zombie_pain5.wav", "npc/zombie/zombie_pain6.wav" } },
	{ "pain", { "npc/zombie/zombie_pain1.wav", "npc/zombie/zombie_pain2.wav", "npc/zombie/zombie_pain3.wav" } },
	{ "shove", { "npc/zombie/zombie_pain2.wav", "npc/zombie/zombie_pain4.wav", "npc/zombie/zombie_pain6.wav" } },
	{ "rage", { "npc/zombie/zombie_alert1.wav", "npc/zombie/zombie_alert2.wav", "npc/zombie/zombie_alert3.wav" } },
	{ "alert", { "npc/zombie/zombie_alert1.wav", "npc/zombie/zombie_alert2.wav", "npc/zombie/zombie_alert3.wav" } },
	{ "enrage", { "npc/zombie/zombie_alert1.wav", "npc/zombie/zombie_alert2.wav", "npc/zombie/zombie_alert3.wav" } },
	{ "attack", { "npc/zombie/zo_attack1.wav", "npc/zombie/zo_attack2.wav" } },
	{ "", { "npc/zombie/zombie_voice_idle1.wav", "npc/zombie/zombie_voice_idle2.wav", "npc/zombie/zombie_voice_idle3.wav", "npc/zombie/zombie_voice_idle4.wav", "npc/zombie/zombie_voice_idle5.wav", "npc/zombie/zombie_voice_idle6.wav" } },
}

local fallbackCache = {}

local function GetFallback( name )
	local f = fallbackCache[ name ]
	if f == nil then
		local lname = string.lower( name )
		f = false
		for _, entry in ipairs( FALLBACKS ) do
			if string.find( lname, entry[ 1 ], 1, true ) then
				f = entry[ 2 ]
				break
			end
		end
		fallbackCache[ name ] = f
	end
	return f
end

-- $gender expansion: only "female" actors get the female waves (GenderExpandString)
local function IsFemaleActor( ent )
	if ent.GetGender then return ent:GetGender() == "female" end
	local mdl = ent:GetModel()
	return mdl ~= nil and string.find( string.lower( string.GetFileFromFilename( mdl ) ), "female", 1, true ) ~= nil
end

function Terror.EmitSound( ent, name, level, pitch, volume )
	if not IsValid( ent ) then return end
	local gendered = Terror.GenderedSounds and Terror.GenderedSounds[ name ]
	if Terror.ResolveSoundName then name = Terror.ResolveSoundName( name ) end
	if gendered and IsFemaleActor( ent ) then
		name = name .. "#female"
	end
	if Terror.SoundExists( name ) then
		ent:EmitSound( name )
	elseif string.find( name, "[/\\]" ) then
		-- raw wave path
		ent:EmitSound( name, level or 75, pitch or 100, volume or 1 )
	elseif z_sound_fallback:GetBool() then
		local list = GetFallback( name )
		if list and #list > 0 then
			ent:EmitSound( list[ math.random( #list ) ], level or 75, pitch or math.random( 95, 105 ), volume or 1, CHAN_VOICE )
		end
	end
end

--------------------------------------------------------------------------------------------------------------
-- Persistent CTakeDamageInfo copy. GMod's CTakeDamageInfo is only valid inside the hook that created it,
-- but Actions keep damage info around (InfectedDying, etc). This exposes the same read API.
--------------------------------------------------------------------------------------------------------------
local DmgCopy = {}
DmgCopy.__index = DmgCopy

function Terror.CopyDamageInfo( dmginfo )
	if getmetatable( dmginfo ) == DmgCopy then return dmginfo end
	local o = setmetatable( {}, DmgCopy )
	o.attacker = dmginfo:GetAttacker()
	o.inflictor = dmginfo:GetInflictor()
	o.weapon = dmginfo.GetWeapon and dmginfo:GetWeapon() or NULL
	o.damage = dmginfo:GetDamage()
	o.type = dmginfo:GetDamageType()
	o.pos = dmginfo:GetDamagePosition()
	o.force = dmginfo:GetDamageForce()
	o.reported = dmginfo:GetReportedPosition()
	o.headshot = false
	return o
end

function DmgCopy:GetAttacker() return self.attacker end
function DmgCopy:GetInflictor() return self.inflictor end
function DmgCopy:GetWeapon() return self.weapon end
function DmgCopy:GetDamage() return self.damage end
function DmgCopy:SetDamage( d ) self.damage = d end
function DmgCopy:GetDamageType() return self.type end
function DmgCopy:GetDamagePosition() return self.pos end
function DmgCopy:GetDamageForce() return self.force end
function DmgCopy:GetReportedPosition() return self.reported end
function DmgCopy:IsDamageType( t ) return bit.band( self.type, t ) ~= 0 end
function DmgCopy:IsBulletDamage() return bit.band( self.type, DMG_BULLET ) ~= 0 end
function DmgCopy:IsExplosionDamage() return bit.band( self.type, DMG_BLAST ) ~= 0 end
function DmgCopy:IsFallDamage() return bit.band( self.type, DMG_FALL ) ~= 0 end
function DmgCopy:IsHeadshot() return self.headshot end

-- Return the attacker as a "target" entity (players/NPCs/NextBots), or nil
function Terror.GetDamageAttackerTarget( info )
	local a = info:GetAttacker()
	if IsValid( a ) and Terror.IsValidTarget( a ) then return a end
	return nil
end

--------------------------------------------------------------------------------------------------------------
-- Ragdolling. Every infected ragdoll goes through here.
--------------------------------------------------------------------------------------------------------------
local z_ragdoll_max_speed = CreateConVar( "z_ragdoll_max_speed", "300", FCVAR_ARCHIVE, "Max speed of a forceless infected ragdoll (end of death throes) - stops spawn flings" )

local function ClampRagdollSpeed( ragdoll, maxSpeed )
	if not IsValid( ragdoll ) or not ragdoll.GetPhysicsObjectCount then return end
	for i = 0, ragdoll:GetPhysicsObjectCount() - 1 do
		local phys = ragdoll:GetPhysicsObjectNum( i )
		if IsValid( phys ) then
			local vel = phys:GetVelocity()
			local speed = vel:Length()
			if speed > maxSpeed then
				phys:SetVelocity( vel * ( maxSpeed / speed ) )
			end
			local angVel = phys:GetAngleVelocity()
			if angVel:Length() > 720 then
				phys:AddAngleVelocity( angVel * ( 720 / angVel:Length() ) - angVel )
			end
		end
	end
end

-- me:BecomeRagdoll( dmg ), without the GMod flings: the server ragdoll spawned inside the still-solid bot hull and
-- overlapping players/other infected, and the penetration solver launched it. L4D ragdolls never collide with actors.
function Terror.BecomeInfectedRagdoll( me, dmg )
	if not IsValid( me ) then return end

	if me.loco then me.loco:SetVelocity( Vector( 0, 0, 0 ) ) end
	if me.SetAbsVelocity then me:SetAbsVelocity( Vector( 0, 0, 0 ) ) end
	if me.SetNotSolid then me:SetNotSolid( true ) end

	local forceless = dmg:GetDamageForce():IsZero()
	local ragdoll = me:BecomeRagdoll( dmg )

	if IsValid( ragdoll ) then
		ragdoll:SetCollisionGroup( COLLISION_GROUP_DEBRIS )

		if forceless then
			local maxSpeed = z_ragdoll_max_speed:GetFloat()
			ClampRagdollSpeed( ragdoll, maxSpeed )
			-- penetration resolution happens during the first physics steps
			timer.Simple( 0, function() ClampRagdollSpeed( ragdoll, maxSpeed ) end )
			timer.Simple( 0.1, function() ClampRagdollSpeed( ragdoll, maxSpeed ) end )
		end
	end

	return ragdoll
end
