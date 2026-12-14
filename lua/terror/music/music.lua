--------------------------------------------------------------------------------------------------------------
-- Port of game/server/terror/music.cpp/.h (per-survivor Music controller), plus
-- game/server/terror/director_music.cpp/.h (music banks) and game/server/terror/ambientmusic.cpp/.h,
-- and the mob sighting scan from CTerrorPlayer::CheckEnemySightings (terrorplayerthinks.cpp).
-- Server only. Decides which cues each player hears and sends them to the clients (cl_music.lua).
--------------------------------------------------------------------------------------------------------------
local M = Terror and Terror.Music
if not M or not M.IsEnabled then return end

local CurTime, IsValid, math, string = CurTime, IsValid, math, string

--------------------------------------------------------------------------------------------------------------
-- ConVars (L4D2 names and defaults unless noted)
--------------------------------------------------------------------------------------------------------------
local cv = {}
local function Def( key, name, value, help )
	cv[ key ] = CreateConVar( name, tostring( value ), 0, help or "" )
end
local function F( key ) return cv[ key ]:GetFloat() end
local function I( key ) return cv[ key ]:GetInt() end
M.ConVars = cv

Def( "CalmMinInterval", "music_calm_min_interval", 45 )
Def( "MinPendingThreatTime", "music_min_pending_threat_time", 10 )
Def( "MinSafeTime", "music_min_safe_time", 3 )
Def( "MomentOfSilenceStartDelay", "music_moment_of_silence_start_delay", 60 )
Def( "MomentOfSilenceRepeat", "music_moment_of_silence_repeat_interval", 600 )
Def( "LargeAreaRevealRepeat", "music_large_area_reveal_repeat_threshold", 60 )

Def( "DamageDecay", "music_dynamic_damage_decay", 10 )
Def( "DamageIncrement", "music_dynamic_damage_increment", 0.1 )
Def( "CIDuckDamageMin", "music_dynamic_damage_duck_damage_min", 0.5 )
Def( "CIDuckDamageMax", "music_dynamic_damage_duck_damage_max", 1.0 )
Def( "CIDuckMin", "music_dynamic_damage_duck_min", 0.0 )
Def( "CIDuckMax", "music_dynamic_damage_duck_max", 0.37 )
Def( "MobDamageMin", "music_dynamic_mob_damage_min", 0.6 )
Def( "MobDamageMax", "music_dynamic_mob_damage_max", 1.0 )
Def( "MobMin", "music_dynamic_mob_min", 0.5 )
Def( "MobMax", "music_dynamic_mob_max", 1.0 )
Def( "MobDecay", "music_dynamic_mob_decay", 15 )
Def( "MobIncrement", "music_dynamic_mob_increment", 0.1 )
Def( "MobSmall", "music_dynamic_mob_small", 20 )
Def( "MobMed", "music_dynamic_mob_med", 29 )
Def( "MobLarge", "music_dynamic_mob_large", 49 )
Def( "MobActionMin", "music_dynamic_mob_action_min", 0 )
Def( "MobActionMax", "music_dynamic_mob_action_max", 1 )
Def( "MobActionCloseMin", "music_dynamic_mob_action_close_min", 0 )
Def( "MobActionCloseMax", "music_dynamic_mob_action_close_max", 0.42 )
Def( "MobActionDecay", "music_dynamic_mob_action_decay", 15 )
Def( "MobActionIncrement", "music_dynamic_mob_action_increment", 0.1 )

Def( "AttackCIRangeMax", "music_dynamic_attack_CI_distmax", 2400 )
Def( "AttackCIRangeNum", "music_dynamic_attack_CI_num", 30 )
Def( "AttackCINearMax", "music_dynamic_attack_CI_near_distmax", 300 )
Def( "AttackCINearDecay", "music_dynamic_attack_CI_near_decay", 0.2 )
Def( "AttackCICloseMax", "music_dynamic_attack_CI_close_distmax", 600 )
Def( "AttackCICloseDecay", "music_dynamic_attack_CI_close_decay", 0.2 )
Def( "AttackCIVeryCloseMax", "music_dynamic_attack_CI_veryclose_distmax", 94 )
Def( "AttackCIVeryCloseDecay", "music_dynamic_attack_CI_veryclose_decay", 0.2 )

Def( "SIInRangeMax", "music_dynamic_SI_inrange_distmax", 2400 )
Def( "SICloseMax", "music_dynamic_SI_close_distmax", 1200 )
Def( "SIFarMin", "music_dynamic_SI_far_distmin", 1800 )

Def( "GunFireDecay", "music_dynamic_gunfire_decay", 1 )
Def( "GunFireIncrement", "music_dynamic_gunfire_increment", 0.4 )
Def( "GunFireSlowDecay", "music_dynamic_gunfireslow_decay", 3 )
Def( "GunFireSlowIncrement", "music_dynamic_gunfireslow_increment", 0.3 )
Def( "DoDamageDecay", "music_dynamic_dodamage_decay", 4 )
Def( "DoDamageIncrement", "music_dynamic_dodamage_increment", 0.02 )
Def( "SoloSuccessDecay", "music_dynamic_solosuccess_decay", 4 )
Def( "SoloSuccessIncrement", "music_dynamic_solosuccess_increment", 1 )
Def( "SoloSuccessDamageMin", "music_dynamic_solosuccess_damagemin", 0.3 )
Def( "CISightDecay", "music_dynamic_CI_sight_decay", 8 )
Def( "ActionDecay", "music_dynamic_action_decay", 10 )
Def( "ThreatDecay", "music_dynamic_threat_decay", 6 )
Def( "CalmDecay", "music_dynamic_calm_decay", 15 )
Def( "AmbientDecay", "music_dynamic_ambient_decay", 7 )
Def( "AmbientInMin", "music_dynamic_ambient_in_min", 0.5 )
Def( "AmbientInMax", "music_dynamic_ambient_in_max", 0.8 )
Def( "AmbientOutMin", "music_dynamic_ambient_out_min", 0 )
Def( "AmbientOutMax", "music_dynamic_ambient_out_max", 1 )
Def( "AmbientVolMinAlert", "music_dynamic_ambient_vol_min_alert", 0.4 )
Def( "PZBPM", "music_dynamic_PZ_BPM", 80 )
Def( "PZIntervalRandMultMax", "music_dynamic_PZ_interval_randmultmax", 5 )
Def( "PZIntervalBeats", "music_dynamic_specials_interval_beats", 5 )
Def( "MobChoirBPM", "music_dynamic_mob_choir_BPM", 90 )
Def( "MobChoirIntervalBeats", "music_dynamic_mob_choir_interval_beats", 16 )
Def( "MobChoirRandMultMax", "music_dynamic_mob_choir_interval_randmultmax", 3 )
Def( "WitchNearMax", "music_dynamic_witch_near_max", 1800 )
Def( "WitchNearMin", "music_dynamic_witch_near_min", 360 )
Def( "WitchAlertInterval", "music_dynamic_witch_alert_interval", 37 )
Def( "DynamicOn", "music_dynamic_on", 1 )
Def( "DataDebug", "music_dynamic_debug", 0 )
-- SDK default is 0.1; 0.25 keeps the per-player think at ~4 Hz
Def( "UpdateInterval", "music_dynamic_update_interval", 0.25 )
Def( "UseScavengeBeat", "music_dynamic_scavenge_beat", 1 )
Def( "MobMusicSize", "z_mob_music_size", 2 )
-- SDK default 25 (a director mob is ~30 commons); GMod has no director mobs, so trigger on smaller hordes
Def( "MobSpawnSize", "director_music_dynamic_mob_size", 10 )
Def( "MobStopSize", "director_music_dynamic_mobstop_size", 8 )
Def( "MobScanStopSize", "director_music_dynamic_scanmobstop_size", 3 )
Def( "BankMinDuration", "music_bank_min_duration", 900 )
Def( "BankMaxDuration", "music_bank_max_duration", 900 )
-- MusicDynamicSpeed from the L4D2 weapon scripts; GMod weapons can set SWEP.MusicDynamicSpeed
Def( "GunfireRate", "l4d_music_gunfire_rate", 0.5, "Default gunfire music rate for weapons without SWEP.MusicDynamicSpeed" )
Def( "DownHealth", "l4d_music_down_health", 20, "Health at or below which a player who isn't incapacitated still gets the down (Event.Down) music; 0 = off" )
-- CTerrorPlayer: health < 10 * survivor_incap_decay_rate (3) / INCAPACITATED_DECAY_INTERVAL (1)
Def( "BleedOutHealth", "l4d_music_bleedout_health", 30, "Incapacitated health below which the bleeding out (Event.BleedingOut) music plays" )

--------------------------------------------------------------------------------------------------------------
-- Math / timers (mathlib, CountdownTimer, ScalarDeltaMeter)
--------------------------------------------------------------------------------------------------------------
local function clamp( v, a, b ) return v < a and a or ( v > b and b or v ) end

local function RemapVal( v, a, b, c, d )
	if a == b then return v >= b and d or c end
	return c + ( d - c ) * ( v - a ) / ( b - a )
end

local function RemapValClamped( v, a, b, c, d )
	if a == b then return v >= b and d or c end
	local t = clamp( ( v - a ) / ( b - a ), 0, 1 )
	return c + ( d - c ) * t
end

local function SimpleSplineRemapVal( v, a, b, c, d )
	if a == b then return v >= b and d or c end
	local t = ( v - a ) / ( b - a )
	t = t * t * ( 3 - 2 * t )
	return c + ( d - c ) * t
end

local function GetDuckValue( v, tmin, tmax, dmin, dmax )
	return 1.0 - RemapVal( clamp( v, tmin, tmax ), tmin, tmax, dmin, dmax )
end

local function ClampRemap( v, tmin, tmax, dmin, dmax )
	return RemapVal( clamp( v, tmin, tmax ), tmin, tmax, dmin, dmax )
end

M.RemapVal, M.RemapValClamped = RemapVal, RemapValClamped

local Countdown = {}
Countdown.__index = Countdown
local function NewCountdown() return setmetatable( { ts = -1, dur = 0 }, Countdown ) end
function Countdown:Start( d ) self.dur = d self.ts = CurTime() + d end
function Countdown:Reset() self.ts = CurTime() + self.dur end
function Countdown:Invalidate() self.ts = -1 end
function Countdown:HasStarted() return self.ts > 0 end
function Countdown:IsElapsed() return CurTime() > self.ts end
function Countdown:GetRemainingTime() return self.ts - CurTime() end
M.NewCountdown = NewCountdown

local Meter = {}
Meter.__index = Meter
local function NewMeter() local m = setmetatable( { decay = NewCountdown() }, Meter ) m:Reset() return m end
function Meter:Reset() self.m = 0 self.old = 0 self.decay:Invalidate() end

local function DecayValue( self, decayTime, slowIn )
	local rem = clamp( self.decay:GetRemainingTime(), 0, decayTime )
	if slowIn then return SimpleSplineRemapVal( rem, 0, decayTime, 0, 1 ) end
	return RemapVal( rem, 0, decayTime, 0, 1 )
end

function Meter:UpdateMeterMax( value, decayTime, slowIn, reverse )
	local old = self.m
	if ( not reverse and value > self.m ) or ( reverse and value < self.m ) then
		self.m = clamp( value, 0, 1 )
		self.decay:Start( decayTime * ( reverse and ( 1 - self.m ) or self.m ) )
	else
		self.m = DecayValue( self, decayTime, slowIn )
		if reverse then self.m = 1 - self.m end
	end
	self.m = clamp( self.m, 0, 1 )
	return self.m - old
end

function Meter:UpdateMeter( delta, inc, decayTime, slowIn )
	local old = self.m
	if delta > 0 then
		self.m = clamp( self.m + delta * inc, 0, 1 )
		self.decay:Start( decayTime * self.m )
	else
		self.m = DecayValue( self, decayTime, slowIn )
	end
	self.m = clamp( self.m, 0, 1 )
	return self.m - old
end

function Meter:UpdateMeterDelta( cur, inc, decayTime, slowIn, invert )
	if self.old == 0 then
		self.old = cur
		return 0
	end
	local delta = invert and ( self.old - cur ) or ( cur - self.old )
	self.old = cur
	return self:UpdateMeter( delta, inc, decayTime, slowIn )
end
M.NewMeter = NewMeter

--------------------------------------------------------------------------------------------------------------
-- World / director state that GMod doesn't have: settable entry points
--------------------------------------------------------------------------------------------------------------
M.World = M.World or { finale = false, missionOver = false, survival = false, scavenge = false, witchesWandering = false }
local World = M.World

M.Tanks = M.Tanks or {}
M.Witches = M.Witches or setmetatable( {}, { __mode = "k" } )
M.Specials = M.Specials or setmetatable( {}, { __mode = "k" } )
M.Players = M.Players or {}

function M.IsTankInPlay()
	if World.tankInPlay then return true end
	for t in pairs( M.Tanks ) do
		if IsValid( t ) then return true end
		M.Tanks[ t ] = nil
	end
	return false
end

-- GMod has no incapacitation of its own. Revive/downed addons are picked up through Terror.IsIncapacitated
-- (ply:IsIncapacitated() or the "Incapacitated" NWBool), the same check the infected and the Tank use.
function M.IsIncapacitated( ply )
	if ply.Terror_Incapacitated == true then return true end
	return Terror.IsIncapacitated ~= nil and Terror.IsIncapacitated( ply )
end

-- Overridable: returns { { ent = , class = "Boomer"|"Smoker"|..., dist = }, ... } within range
function M.GetSpecialsInRange( ply, range )
	local out
	local pos = ply:GetPos()
	for ent, class in pairs( M.Specials ) do
		if ent ~= ply and IsValid( ent ) and ( not ent.Alive or ent:Alive() ) and ( not ent.Health or ent:Health() > 0 ) then
			local d = ent:GetPos():Distance( pos )
			if d <= range then
				out = out or {}
				out[ #out + 1 ] = { ent = ent, class = class, dist = d }
			end
		end
	end
	return out
end

function M.IsWitchAttacking( witch )
	if witch.Terror_WitchAttacking ~= nil then return witch.Terror_WitchAttacking end
	local body = witch.GetBodyInterface and witch:GetBodyInterface()
	return body ~= nil and body.IsArousal ~= nil and body:IsArousal( NB and NB.INTENSE or 2 )
end

-- Player Tanks (human or bot) are on the infected team: no survivor music for them, and their death isn't a survivor death.
-- m_tankDiedAsTank covers hook order: Terror.Tank's PlayerDeath clears TerrorTank before ours may run.
function M.IsSurvivor( ply )
	if ply:GetNW2Bool( "TerrorTank", false ) or ply.m_tankPending or ply.m_tankDiedAsTank or ply.m_isTankBot then return false end
	return true
end

local function Survivors()
	local out = {}
	for _, p in ipairs( player.GetAll() ) do
		if M.IsSurvivor( p ) then out[ #out + 1 ] = p end
	end
	return out
end

--------------------------------------------------------------------------------------------------------------
-- Music (one per player)
--------------------------------------------------------------------------------------------------------------
local Music = {}
Music.__index = Music
M.MusicClass = Music

local SI_ORDER = { "Boomer", "Smoker", "Hunter", "Jockey", "Spitter", "Charger" }

function M.Create( ply )
	local m = setmetatable( { me = ply }, Music )
	m.updateIntervalTimer = NewCountdown()
	m.zombieChoirEntTimer = NewCountdown()
	m.calmTimer = NewCountdown()
	m.ambientMusicTimer = NewCountdown()
	m.safeMusicTimer = NewCountdown()
	m.mobChoirTimer = NewCountdown()
	m.largeRevealTimer = NewCountdown()
	m.smallRevealTimer = NewCountdown()
	m.wanderWitchMusicTimer = NewCountdown()
	m.zombieSightingTimer = NewCountdown()
	m.alertTimers = {}
	for _, c in ipairs( SI_ORDER ) do m.alertTimers[ c ] = NewCountdown() end

	for _, k in ipairs( { "damage", "gunFire", "gunFireSlow", "doDamage", "zombieSight", "mobRules", "action",
		"threat", "calm", "ambient", "soloSuccess" } ) do
		m[ k .. "Meter" ] = NewMeter()
	end

	m.CIWanderList = {}
	m.witchesInRange = {}
	m.nv = {}
	m.nvSent = {}
	m:Init()
	return m
end

function Music:Init()
	for _, k in ipairs( { "damage", "gunFire", "gunFireSlow", "doDamage", "zombieSight", "mobRules", "action",
		"threat", "calm", "ambient", "soloSuccess" } ) do
		self[ k .. "Meter" ]:Reset()
	end
	self.attackCICloseMeter = 0
	self.attackCIVeryCloseMeter = 0
	self.playingZombatMusic = 0
	self.lowHealth = false
	self.bleedingOut = false

	for _, t in pairs( self.alertTimers ) do t:Invalidate() end
	self.pounced, self.ridden, self.pummeled, self.tongued, self.puked = false, false, false, false, false
	self.ambientMusicPlayed = false

	local idx = IsValid( self.me ) and self.me:EntIndex() or 1
	self.updateIntervalTimer:Start( ( F( "UpdateInterval" ) / 8 ) * idx )
	self.zombieChoirEntTimer:Start( 0.1 )
	self.calmTimer:Start( 3.0 )
	self.ambientMusicTimer:Start( F( "CalmMinInterval" ) )
	self.safeMusicTimer:Start( F( "CalmMinInterval" ) + 10 )
	self.mobChoirTimer:Start( F( "MobChoirIntervalBeats" ) * math.random( 1, math.max( 1, I( "MobChoirRandMultMax" ) ) )
		* ( 60 / F( "MobChoirBPM" ) ) )
	self.largeRevealTimer:Start( F( "LargeAreaRevealRepeat" ) )
	self.isAmbientMusicPending = false
	self.isSafeMusicPending = false

	self.mobApproachingNear = 0
	self.doDamage = 0
	self.firedWeapon = false
	self.CIDamageMobLast = 0
	self.stopZombatMusic = true
	self.tankAttacking = false
	self.witchAttacking = false
	self.witchBurning = false
	self.witchExists = false
	self.zombieChoirEntIndex = 0
	self.mobSpawned = false
	self.tankExists = false
	self.customZombatSuffix = ""
	self.wanderWitchMusicTimer:Invalidate()
	self.playingWWitchMusic = false
	self.witchesInRange = {}

	local nv = self.nv
	nv.CIDamageDuck = 1
	nv.CIDamageMob = 0
	nv.zombatMusic = 0
	nv.zombatMusic2 = 0
	nv.zombatMusic3 = 0
	nv.inCheckpoint = M.NOT_IN_CHECKPOINT
	nv.ambientVolume = 0
	nv.witchRage = 0
	nv.adrenaline = 0

	self.numAttackCITotal, self.numWanderCITotal, self.numAttackCIWithTarget = 0, 0, 0
	self.cumAttackCIInRange, self.cumWanderCIInRange, self.cumAttackCIClose, self.cumAttackCIVeryClose = 0, 0, 0, 0
	self.numWanderCIInRange = 0
end

function Music:Reset()
	self:Init()
	self:SendCommand( "Reset", nil, nil, -10 )
end

--------------------------------------------------------------------------------------------------------------
-- Networking (sharedmusic usermessages "MusicCmd")
--------------------------------------------------------------------------------------------------------------
local function WriteHeader( cmd, owner )
	net.Start( M.NET_CMD )
	net.WriteUInt( cmd, 3 )
	net.WriteUInt( owner:EntIndex(), 16 )
end

-- every client keeps a Music per survivor (spectators hear the observed player's music), so commands go to all
local function SendToAll()
	net.Broadcast()
end

function Music:CanPlay( sound )
	if not M.IsEnabled() or not IsValid( self.me ) or not sound or sound == "" then return false end
	if M.stristr( sound, "Checkpoint" ) then return true end
	local cue = M.GetCue( sound )
	if not cue then return false end
	if cue.hasGameData then
		if not self.me:Alive() and not cue.afterDeath then return false end
		if World.missionOver and not cue.afterMissionEnd then return false end
	end
	return true
end

local function SendPlay( owner, sound, emitIndex, fadeTime, posEnt )
	WriteHeader( posEnt and M.MUSIC_PLAYPOS or M.MUSIC_PLAY, owner )
	net.WriteString( sound )
	net.WriteFloat( fadeTime )
	net.WriteInt( emitIndex, 16 )
	if posEnt then net.WriteVector( posEnt:GetPos() ) end
	SendToAll()
end

function Music:Play( sound, emitIndex, fadeTime, broadcastToOthers, position )
	emitIndex = emitIndex or 0
	fadeTime = fadeTime or -1
	if emitIndex < 0 then return end
	if not self:CanPlay( sound ) then return end

	local posEnt
	if position then
		posEnt = Entity( emitIndex )
		if not IsValid( posEnt ) then posEnt = nil end
	end

	if not broadcastToOthers then
		SendPlay( self.me, sound, emitIndex, fadeTime, posEnt )
	else
		-- the "hit" stinger is also heard by every other living survivor, through their own Music
		for _, p in ipairs( Survivors() ) do
			if p ~= self.me and p:Alive() then
				SendPlay( p, sound, emitIndex, fadeTime, posEnt )
			end
		end
	end
end
Music.PlayMusic = Music.Play

function Music:StopPlaying( sound, fadeTime, stopTrack )
	if not M.IsEnabled() or not IsValid( self.me ) or not sound then return end
	WriteHeader( stopTrack and M.MUSIC_STOPTRACK or M.MUSIC_STOP, self.me )
	net.WriteString( sound )
	net.WriteFloat( fadeTime or -1 )
	SendToAll()
end

function Music:SendCommand( cmd, argOne, argTwo, entArg )
	if not M.IsEnabled() or not IsValid( self.me ) then return end
	WriteHeader( M.MUSIC_CMD, self.me )
	net.WriteString( cmd or "" )
	net.WriteString( argOne or "" )
	net.WriteString( argTwo or "" )
	net.WriteInt( entArg or -10, 16 )
	SendToAll()
end

-- nv_* network vars: only the owner and players spectating it engage this Music
function Music:SyncState( force )
	local changed = force
	for _, k in ipairs( M.STATE_FIELDS ) do
		if math.abs( ( self.nv[ k ] or 0 ) - ( self.nvSent[ k ] or -1 ) ) > 0.001 then changed = true break end
	end
	if not changed or not IsValid( self.me ) then return end

	local rf = { self.me }
	for _, p in ipairs( player.GetAll() ) do
		if p ~= self.me and p.GetObserverTarget and p:GetObserverTarget() == self.me then rf[ #rf + 1 ] = p end
	end
	net.Start( M.NET_STATE )
	net.WriteUInt( self.me:EntIndex(), 16 )
	for _, k in ipairs( M.STATE_FIELDS ) do
		local v = self.nv[ k ] or 0
		net.WriteFloat( v )
		self.nvSent[ k ] = v
	end
	net.Send( rf )
end

function Music:AppendMissionStr( src )
	return src .. "_" .. M.GetMissionSuffix()
end

function Music:AppendZombatMissionStr( src )
	return src .. "_" .. self:GetZombatSuffix()
end

function Music:GetZombatSuffix()
	return self.customZombatSuffix ~= "" and self.customZombatSuffix or M.GetZombatSuffix()
end

function Music:IsPlayingZombatMusic() return self.playingZombatMusic > 0 end

function Music:SetCheckPoint( status )
	if not M.IsEnabled() then return end
	self.nv.inCheckpoint = status
	self:SyncState()
end

--------------------------------------------------------------------------------------------------------------
-- CollectZombieData
--------------------------------------------------------------------------------------------------------------
local INTENSE = 2

local function IsAttacker( inf )
	local body = inf.GetBodyInterface and inf:GetBodyInterface()
	return body ~= nil and body:IsArousal( NB and NB.INTENSE or INTENSE )
end

local function HasThreat( inf )
	local vision = inf.GetVisionInterface and inf:GetVisionInterface()
	if vision and vision.GetPrimaryRecognizedThreat then
		local ok, threat = pcall( vision.GetPrimaryRecognizedThreat, vision )
		if ok then return threat ~= nil and threat ~= NULL end
	end
	if inf.GetAttackTarget then return IsValid( inf:GetAttackTarget() ) end
	return false
end

function Music:CollectZombieData()
	local rangeMax = F( "AttackCIRangeMax" )
	local nearMax, closeMax, veryCloseMax = F( "AttackCINearMax" ), F( "AttackCICloseMax" ), F( "AttackCIVeryCloseMax" )
	local inc = 1.0 / math.max( F( "AttackCIRangeNum" ), 1 )

	local cumVeryClose, cumClose, cumNear, cumWithTarget = 0, 0, 0, 0
	local numWithTarget, numAttackInRange, numWanderInRange, numAttackTotal, numWanderTotal = 0, 0, 0, 0, 0
	local wander = {}
	local witches = {}
	local pos = self.me:GetPos()

	for _, inf in ipairs( Terror.InfectedList or {} ) do
		if IsValid( inf ) and not ( inf.IsDying and inf:IsDying() ) then
			if inf.Terror_IsWitch or M.Witches[ inf ] then
				witches[ #witches + 1 ] = inf
			else
				local dist = inf:GetPos():Distance( pos )
				if IsAttacker( inf ) then
					numAttackTotal = numAttackTotal + 1
					if dist < rangeMax then
						numAttackInRange = numAttackInRange + 1
						if dist <= nearMax then cumNear = cumNear + ( 1 - RemapVal( dist, 0, nearMax, 0, 1 ) ) * inc end
						if dist <= closeMax then cumClose = cumClose + ( 1 - RemapVal( dist, 0, closeMax, 0, 1 ) ) * inc end
						if dist <= veryCloseMax then cumVeryClose = cumVeryClose + ( 1 - RemapVal( dist, 0, veryCloseMax, 0, 1 ) ) * inc end
						if HasThreat( inf ) then
							numWithTarget = numWithTarget + 1
							cumWithTarget = cumWithTarget + 1.0 / 30.0
						end
					end
				else
					numWanderTotal = numWanderTotal + 1
					if dist < rangeMax then
						numWanderInRange = numWanderInRange + 1
						wander[ numWanderInRange ] = inf
					end
				end
			end
		end
	end

	for w in pairs( M.Witches ) do
		if IsValid( w ) and not w.Terror_IsWitch and not table.HasValue( witches, w ) then witches[ #witches + 1 ] = w end
	end

	self.cumAttackCIVeryClose, self.cumAttackCIClose, self.cumAttackCINear = cumVeryClose, cumClose, cumNear
	self.cumAttackCIWithTarget, self.numAttackCIWithTarget = cumWithTarget, numWithTarget
	self.numAttackCIInRange, self.numWanderCIInRange = numAttackInRange, numWanderInRange
	self.numAttackCITotal, self.numWanderCITotal = numAttackTotal, numWanderTotal
	self.cumAttackCIInRange = numAttackInRange * inc
	self.cumWanderCIInRange = numWanderInRange * inc
	self.CIWanderList = wander
	self.witchList = witches
end

--------------------------------------------------------------------------------------------------------------
-- UpdateMeters
--------------------------------------------------------------------------------------------------------------
function Music:UpdateWitch()
	local wandering = World.witchesWandering
	local wasExisting, wasAttacking, wasBurning = self.witchExists, self.witchAttacking, self.witchBurning
	self.witchExists, self.witchAttacking, self.witchBurning = false, false, false
	self.nv.witchRage = 0

	local MAX = 32768 * 32768
	local closestDist = MAX
	local closest
	local nearMax = F( "WitchNearMax" )
	local pos = self.me:GetPos()

	for _, witch in ipairs( self.witchList or {} ) do
		if not closest then closest = witch end
		self.witchExists = true
		if M.IsWitchAttacking( witch ) then
			self.witchesInRange[ witch ] = nil
			self.witchAttacking = true
			if witch.IsOnFire and witch:IsOnFire() then self.witchBurning = true end
		end
		if not wandering then
			-- straight-line distance in place of NavAreaTravelDistance
			local d = witch:GetPos():DistToSqr( pos )
			if d >= nearMax * nearMax then d = MAX end
			if closestDist > d then
				closestDist = d
				closest = witch
			end
		end
	end

	if self.witchExists then
		closestDist = math.sqrt( closestDist )
		self.nv.witchRage = clamp( 1.0 - RemapValClamped( closestDist, F( "WitchNearMin" ), nearMax, 0.01, 1 ), 0, 1 )
		if self.witchBurning then
			if not wasBurning then self:Play( "Event.WitchBurning" ) end
		elseif self.witchAttacking then
			if not wasAttacking or wasBurning then self:Play( "Event.WitchAttack" ) end
		elseif not wasExisting and not wandering and IsValid( closest ) then
			self:Play( closest.IsBride and "Event.WitchRageBride" or "Event.WitchRage", closest:EntIndex(), -1, false, true )
		end
	elseif wasExisting and not wandering then
		self:StopPlaying( "Event.WitchRage", 1.0 )
		self:StopPlaying( "Event.WitchRageBride", 1.0 )
	end
	if wasBurning and not self.witchBurning then self:StopPlaying( "Event.WitchBurning", 2.0 ) end
	if wasAttacking and ( not self.witchAttacking or self.witchBurning ) then self:StopPlaying( "Event.WitchAttack", 2.0 ) end

	-- wandering (daytime) witches
	if wandering and not self.witchBurning and not self.witchAttacking then
		local any, minRatio = false, 1.0
		for w in pairs( self.witchesInRange ) do
			if IsValid( w ) then
				any = true
				minRatio = math.min( minRatio, w.GetWitchNearbySurvivorRatio and w:GetWitchNearbySurvivorRatio() or 1 )
			else
				self.witchesInRange[ w ] = nil
			end
		end
		if any then
			if self.wanderWitchMusicTimer:IsElapsed() then
				if minRatio < 0.25 then self:Play( "Event.WanderingAngryWitch4" )
				elseif minRatio < 0.5 then self:Play( "Event.WanderingAngryWitch3" )
				elseif minRatio < 0.75 then self:Play( "Event.WanderingAngryWitch2" )
				else self:Play( "Event.WanderingAngryWitch" ) end
				self.wanderWitchMusicTimer:Start( 2.5 )
				self.playingWWitchMusic = true
			end
		elseif self.playingWWitchMusic then
			self:StopPlaying( "witchChoir", -1, true )
			self.playingWWitchMusic = false
		end
	end
end

local function GunfireRate( ply )
	local wep = ply.GetActiveWeapon and ply:GetActiveWeapon()
	if IsValid( wep ) and isnumber( wep.MusicDynamicSpeed ) then return wep.MusicDynamicSpeed end
	return F( "GunfireRate" )
end

function Music:UpdateMeters()
	local me, nv = self.me, self.nv
	local incap = M.IsIncapacitated( me )
	local tankInPlay = M.IsTankInPlay()

	local duckDT = self.damageMeter:UpdateMeterDelta( me:Health(), F( "DamageIncrement" ), F( "DamageDecay" ), false, true )

	local curGunFire = self.firedWeapon and GunfireRate( me ) or 0
	self.firedWeapon = false
	self.gunFireMeter:UpdateMeter( curGunFire, F( "GunFireIncrement" ), F( "GunFireDecay" ) )
	self.gunFireSlowMeter:UpdateMeter( curGunFire, F( "GunFireSlowIncrement" ), F( "GunFireSlowDecay" ) )

	self.doDamageMeter:UpdateMeter( self.doDamage, F( "DoDamageIncrement" ), F( "DoDamageDecay" ) )
	self.doDamage = 0

	self.zombieSightMeter:UpdateMeterMax( self.mobApproachingNear / math.max( F( "MobMusicSize" ), 1 ), F( "CISightDecay" ) )

	self:UpdateWitch()

	self.attackCICloseMeter = self.attackCICloseMeter + ( self.cumAttackCIClose - self.attackCICloseMeter ) * F( "AttackCICloseDecay" )
	self.attackCIVeryCloseMeter = self.attackCIVeryCloseMeter + ( self.cumAttackCIVeryClose - self.attackCIVeryCloseMeter ) * F( "AttackCIVeryCloseDecay" )

	-- PZ in range
	local specials = M.GetSpecialsInRange( me, F( "SIInRangeMax" ) )
	if specials then
		for _, s in ipairs( specials ) do
			self:OnSpecialAlert( s.class, IsValid( s.ent ) and s.ent:EntIndex() or 0, s.dist )
		end
	end
	local SIInRange = specials ~= nil and #specials > 0

	-- damage duck
	local veryCloseForDuck = RemapVal( self.attackCIVeryCloseMeter, 0, 0.2, 0, 1 )
	local cumDamageForDuck = math.min( self.damageMeter.m, veryCloseForDuck )
	nv.CIDamageDuck = 1.0
	if duckDT ~= 0 then
		nv.CIDamageDuck = GetDuckValue( cumDamageForDuck, F( "CIDuckDamageMin" ), F( "CIDuckDamageMax" ), F( "CIDuckMin" ), F( "CIDuckMax" ) )
	end

	-- mob rules
	local veryCloseForMob = RemapVal( self.attackCIVeryCloseMeter, 0, 0.25, 0, 1 )
	local cumDamageForMob = math.min( self.damageMeter.m, veryCloseForMob )
	local mapMob = ClampRemap( cumDamageForMob, F( "MobDamageMin" ), F( "MobDamageMax" ), F( "MobMin" ), F( "MobMax" ) )
	if cumDamageForMob < F( "MobDamageMin" ) then mapMob = 0 end
	self.mobRulesMeter:UpdateMeterMax( mapMob, F( "MobDecay" ) )
	nv.CIDamageMob = self.mobRulesMeter.m < 0.1 and 0 or self.mobRulesMeter.m
	if incap then nv.CIDamageMob = 0 end

	if nv.CIDamageMob ~= self.CIDamageMobLast then
		if nv.CIDamageMob == 0 then
			self:StopPlaying( "Event.Mobbed" )
		elseif self.CIDamageMobLast == 0 and not incap then
			self.stopZombatMusic = true
			self:Play( "Event.Mobbed" )
		end
	end
	self.CIDamageMobLast = nv.CIDamageMob

	-- action / threat / calm / ambient
	local fAction = ( World.finale or self.ridden or self.pummeled or self.pounced or self.tongued or self.puked
		or tankInPlay or self.witchAttacking ) and 1 or 0
	fAction = math.max( fAction, RemapVal( self.cumAttackCIInRange, 0, 0.2, 0, 1 ), self.gunFireMeter.m )
	self.actionMeter:UpdateMeterMax( fAction, F( "ActionDecay" ) )

	local fThreat = ( SIInRange or self.tankExists or self.witchExists ) and 1 or 0
	fThreat = math.max( fThreat, self.cumWanderCIInRange, RemapVal( self.cumAttackCIInRange, 0, 0.5, 0, 1 ) )
	self.threatMeter:UpdateMeterMax( fThreat, F( "ThreatDecay" ), false, true )

	self.calmMeter:UpdateMeterMax( 1.0 - fAction, F( "CalmDecay" ), false, true )

	self.ambientMeter:UpdateMeterMax( RemapVal( self.calmMeter.m, 0.3, 1.0, 0, 1 ), F( "AmbientDecay" ) )
	local ambientVolume = clamp( RemapValClamped( self.ambientMeter.m, F( "AmbientInMin" ), F( "AmbientInMax" ),
		F( "AmbientOutMin" ), F( "AmbientOutMax" ) ), 0, 1 )
	ambientVolume = ambientVolume * clamp( 1.0 - nv.witchRage, 0, 1 )
	nv.ambientVolume = ambientVolume

	-- mob choir
	if self.ambientMeter.m > 0.2 then
		if self.mobChoirTimer:IsElapsed() and self.numWanderCIInRange > 0 and self.zombieChoirEntIndex == 0 then
			self.mobChoirTimer:Start( F( "MobChoirIntervalBeats" ) * math.random( 1, math.max( 1, I( "MobChoirRandMultMax" ) ) )
				* ( 60 / F( "MobChoirBPM" ) ) )
			local singer = self.CIWanderList[ math.random( 1, self.numWanderCIInRange ) ]
			self.zombieChoirEntIndex = IsValid( singer ) and singer:EntIndex() or 0
			self.zombieChoirEntTimer:Start( 0.1 )
		elseif self.zombieChoirEntIndex > 0 and self.zombieChoirEntTimer:IsElapsed() then
			self:Play( "Event.ZombieChoir", self.zombieChoirEntIndex, -1, false, true )
			self.zombieChoirEntIndex = 0
		end
	end

	-- solo success
	local notDamage = RemapValClamped( 1.0 - self.damageMeter.m, F( "SoloSuccessDamageMin" ), 1.0, 0, 1 )
	self.soloSuccessMeter:UpdateMeterDelta( math.min( self.doDamageMeter.m, notDamage ), F( "SoloSuccessIncrement" ), F( "SoloSuccessDecay" ) )

	nv.zombatMusic2 = RemapValClamped( self.doDamageMeter.m, 0, 0.5, 0, 1 )

	-- combat music
	if I( "DynamicOn" ) > 0 then
		if self.mobApproachingNear > 0 and not World.scavenge and self.playingZombatMusic == 0
			and not incap and not tankInPlay and not self.witchAttacking then
			self.stopZombatMusic = false
			self.playingZombatMusic = 1
			self.doDamageMeter:Reset()

			self:Play( "Event.Zombat_Intro_" .. math.random( 1, 11 ) )
			self.passingZombat = string.lower( self:GetZombatSuffix() ) == "thepassing"
			if self.passingZombat then self:Play( "Event.Zombat_ThePassing" ) end
			self:Play( self:AppendZombatMissionStr( "Event.Zombat2_Intro" ) )
			self:Play( self:AppendZombatMissionStr( "Event.Zombat3_Intro" ) )
		end

		if self.playingZombatMusic > 0 then
			if math.max( self.zombieSightMeter.m, self.gunFireSlowMeter.m ) < 0.01
				or self.stopZombatMusic or incap or tankInPlay or self.witchAttacking
				or ( self.numAttackCITotal <= I( "MobStopSize" ) and self.numAttackCIWithTarget <= I( "MobScanStopSize" ) ) then
				self:StopZombat()
			end
		end

		nv.zombatMusic3 = clamp( RemapVal( self.cumAttackCIClose, F( "MobActionCloseMin" ), F( "MobActionCloseMax" ),
			F( "MobActionMin" ), F( "MobActionMax" ) ), 0, 1 )
	end
	nv.zombatMusic = self.playingZombatMusic
end

function Music:StopZombat()
	self.mobApproachingNear = 0
	self.stopZombatMusic = true
	self.playingZombatMusic = 0
	if self.passingZombat then self:StopPlaying( "zombat_tp", 2.0, true ) end
	self.passingZombat = false
	self:StopPlaying( "zombat", 2.0, true )
	self:StopPlaying( "zombat2", 2.0, true )
	self:StopPlaying( "zombat2c", 2.0, true )
	self:StopPlaying( "zombat3", 2.0, true )
end

--------------------------------------------------------------------------------------------------------------
-- Update
--------------------------------------------------------------------------------------------------------------
function Music:Update()
	if not M.IsEnabled() then return end
	if not self.updateIntervalTimer:IsElapsed() then return end
	self.updateIntervalTimer:Start( F( "UpdateInterval" ) )

	-- "bandaid for random tank music problems"
	if M.IsTankInPlay() then
		self.tankExists = true
		if not self.tankAttacking then self:OnBossApproaching() end
	elseif self.tankExists then
		self.tankExists = false
		self:OnBossDefeated( "Tank" )
	end

	self:CollectZombieData()
	self:CheckLowHealth()

	if self.mobSpawned then
		self.mobSpawned = false
		self.updateIntervalTimer:Start( ( F( "UpdateInterval" ) / 4 ) * self.me:EntIndex() )
	end

	self:UpdateMeters()
	self:SyncState()

	-- GMod has no start saferoom: CTerrorPlayer::HasDoneOnLeavingCheckpoint is always true here
	self.isSafeMusicPending = self.threatMeter.m == 0 and self.safeMusicTimer:IsElapsed()
	self.isAmbientMusicPending = self.nv.ambientVolume > 0 and self.ambientMusicTimer:IsElapsed()
		and not World.survival and not World.scavenge

	if self.ambientMusicPlayed and self.nv.ambientVolume == 0 then
		self.ambientMusicPlayed = false
		self:StopPlaying( self:AppendMissionStr( "Event.DangerAtmosphere" ), 0.0 )
	end

	if self.isSafeMusicPending then
		if self.calmTimer:IsElapsed() then
			self:Play( self:AppendMissionStr( "Event.SafeAtmosphere" ) )
			self.safeMusicTimer:Start( F( "CalmMinInterval" ) + 10 )
			self.isSafeMusicPending = false
			self.calmTimer:Start( 3.0 )
		end
	elseif self.isAmbientMusicPending then
		if self.calmTimer:IsElapsed() then
			self:Play( self:AppendMissionStr( "Event.DangerAtmosphere" ) )
			self.ambientMusicPlayed = true
			self.ambientMusicTimer:Start( F( "CalmMinInterval" ) )
			self.isAmbientMusicPending = false
			self.calmTimer:Start( 3.0 )
		end
	else
		self.calmTimer:Start( 3.0 )
	end
end

--------------------------------------------------------------------------------------------------------------
-- CTerrorPlayer::CheckEnemySightings / IncomingMobScan (nav IsCompletelyVisible test skipped)
--------------------------------------------------------------------------------------------------------------
local function CountAttackersGlobal()
	local n = 0
	for _, inf in ipairs( Terror.InfectedList or {} ) do
		if IsValid( inf ) and not ( inf.IsDying and inf:IsDying() ) and IsAttacker( inf ) then n = n + 1 end
	end
	return n
end

function Music:IncomingMobScan( maxCount )
	local me = self.me
	local eyes = me:EyePos()
	local fwd = me:GetAimVector()
	local rangeMax = F( "AttackCIRangeMax" )
	local count = 0
	for _, inf in ipairs( Terror.InfectedList or {} ) do
		if IsValid( inf ) and not ( inf.IsDying and inf:IsDying() ) and not inf.Terror_IsWitch then
			local body = inf.GetBodyInterface and inf:GetBodyInterface()
			if body and not body:IsArousal( NB and NB.NEUTRAL or 0 ) then
				local to = inf:EyePos() - eyes
				if to:Dot( fwd ) >= 0 and to:Length() <= rangeMax then
					count = count + 1
					if count >= maxCount then break end
				end
			end
		end
	end
	return count
end

function Music:CheckEnemySightings()
	if not self.zombieSightingTimer:IsElapsed() or not self.me:Alive() then return end
	-- SDK rescans every 0.1 s; throttled to the update interval
	self.zombieSightingTimer:Start( math.max( 0.1, F( "UpdateInterval" ) ) )

	if not self:IsPlayingZombatMusic() then
		if M.AttackerCount( ) > I( "MobSpawnSize" ) then
			local n = self:IncomingMobScan( I( "MobMusicSize" ) )
			if n >= I( "MobMusicSize" ) then self:OnMobApproachingNear( n ) end
		end
	else
		self.zombieSightingTimer:Start( 1.0 )
		self:OnMobApproachingNear( self:IncomingMobScan( I( "MobScanStopSize" ) ) )
	end
end

-- director tactical services count, cached for the frame
local attackerCache, attackerCacheTime = 0, -1
function M.AttackerCount()
	local now = CurTime()
	if attackerCacheTime ~= now then
		attackerCacheTime = now
		attackerCache = CountAttackersGlobal()
	end
	return attackerCache
end

--------------------------------------------------------------------------------------------------------------
-- Event handlers (Music public interface)
--------------------------------------------------------------------------------------------------------------
function Music:OnMissionStart()
	self:Reset()
	self:SetCheckPoint( M.START_CHECKPOINT )
end

function Music:OnLeaveMissionStartArea()
	self:SetCheckPoint( M.NOT_IN_CHECKPOINT )
	self:StopPlaying( "checkpoint_0", 3.0 )
	self:Play( self:AppendMissionStr( "Event.LeavingSafety" ) )
	self:Play( self:AppendMissionStr( "Event.StartAtmosphere" ) )
	self.safeMusicTimer:Start( F( "CalmMinInterval" ) + 10 )
	self.ambientMusicTimer:Start( F( "CalmMinInterval" ) )
end

function Music:OnEnterSurvival()
	self:Reset()
	self:SetCheckPoint( M.SURVIVAL )
	self.safeMusicTimer:Start( F( "CalmMinInterval" ) + 10 )
	self.ambientMusicTimer:Start( F( "CalmMinInterval" ) )
end

function Music:OnSurvivalStart()
	self:StopPlaying( "all", 1.0 )
	self:Play( "Event.SurvivalStart" )
end

function Music:OnCheckpointReached()
	self:Reset()
	self:SetCheckPoint( M.MID_CHECKPOINT )
end

function Music:OnFinaleCheckpointReached()
	self:Reset()
	self:SetCheckPoint( M.FINALE_CHECKPOINT )
end

function Music:OnLeaveCheckpoint()
	self:SetCheckPoint( M.NOT_IN_CHECKPOINT )
	self:StopPlaying( "checkpoint_2", 3.0 )
	if World.scavenge then return end
	self:Play( self:AppendMissionStr( "Event.LeavingSafety" ) )
	self:Play( self:AppendMissionStr( "Event.StartAtmosphere" ) )
	self.safeMusicTimer:Start( F( "CalmMinInterval" ) + 10 )
	self.ambientMusicTimer:Start( F( "CalmMinInterval" ) )
end

function Music:OnLandmarkRevealed( eventName )
	self:Play( eventName )
end

-- CDirector::ShouldPlayBossMusic: no boss music during a finale (finale scripts play their own)
function M.ShouldPlayBossMusic()
	return not World.finale
end

function Music:OnBossApproaching()
	self.stopZombatMusic = true
	self.tankAttacking = true
	if M.ShouldPlayBossMusic() then
		self:Play( "Event.Tank" )
	end
end

function Music:OnBossDefeated( bossType )
	bossType = bossType or "Tank"
	if bossType == "Tank" then
		if not M.IsTankInPlay() then
			self.tankAttacking = false
			self.tankExists = false
			self:StopPlaying( "tank", 2.0, true )
			self:StopPlaying( "tank2", 2.0, true )
		end
	elseif table.HasValue( SI_ORDER, bossType ) then
		self:StopPlaying( "Event." .. bossType .. "Alert", 0.0, true )
		if bossType == "Charger" then
			self:OnStruckEnd()
			self:OnPummeledEnd()
		end
	end
end

function Music:OnDown()
	self.stopZombatMusic = true
	self:Play( "Event.DownHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.Down" )
end

function Music:OnDownEnded() self:StopPlaying( "Event.Down", 2.0 ) end
function Music:OnDownAndBeaten() end
function Music:OnDownAndBeatenEnded() end

function Music:OnBleedingOut()
	self.stopZombatMusic = true
	self:StopPlaying( "Event.OnDown", -1 )
	self:Play( "Event.BleedingOutHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.BleedingOut" )
end

function Music:OnBleedingOutEnded() self:StopPlaying( "Event.BleedingOut", 1.0 ) end

function Music:OnLedgeHangTwoHands()
	self.stopZombatMusic = true
	self:Play( "Event.LedgeHangTwoHandsHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.LedgeHangTwoHands" )
end

function Music:OnLedgeHangOneHand()
	self:Play( "Event.LedgeHangOneHandHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.LedgeHangOneHand" )
end

function Music:OnLedgeHangFingers()
	self:Play( "Event.LedgeHangFingersHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.LedgeHangFingers" )
end

function Music:OnLedgeHangBleedingOut()
	self:Play( "Event.LedgeHangAboutToFallHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.LedgeHangAboutToFall" )
end

function Music:OnFellToDeathFromLedgeHang() self:Play( "Event.LedgeHangFalling" ) end

local LEDGE = { "Event.LedgeHangTwoHands", "Event.LedgeHangOneHand", "Event.LedgeHangFingers", "Event.LedgeHangAboutToFall", "Event.LedgeHangFalling" }
function Music:OnSavedFromLedgeHang()
	for _, s in ipairs( LEDGE ) do self:StopPlaying( s, 2.0 ) end
end
function Music:OnDroppedFromLedgeHang()
	for _, s in ipairs( LEDGE ) do self:StopPlaying( s, -1 ) end
end

function Music:OnKilled( wasBleedingOut )
	-- SDK skips this for the last survivor (OnMissionLost takes over); GMod has no mission loss, so always play it
	self:StopPlaying( "all", 2.0 )
	if wasBleedingOut then self:Play( "Event.BleedingOutEnd" ) end
	self:Play( "Event.SurvivorDeathHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.SurvivorDeath" )
end

function Music:OnRevivedFromDeath() self:StopPlaying( "Event.SurvivorDeath", 1.0 ) end
function Music:OnFinaleFinalBattle() self:Play( "Event.FinalBattle" ) end

function Music:OnMissionWon()
	self:StopPlaying( "all", -1 )
	self:SendCommand( "GameOver", nil, nil, -10 )
	self:Play( "Event.ScenarioWin" )
end

function Music:OnMissionWonDone() self:StopPlaying( "Event.ScenarioWin", 2.0 ) end

function Music:OnEnterCheckpoint()
	self:StopPlaying( "all", 1.0 )
	self:SendCommand( "GameOver", nil, nil, -10 )
	self:Play( "Event.SafeRoom" )
end

function Music:OnMissionLost()
	self:StopPlaying( "all", -1 )
	self:SendCommand( "GameOver", nil, nil, -10 )
	self:Play( "Event.ScenarioLose" )
end

local function StopAllAndPlay( name )
	return function( self ) self:StopPlaying( "all", 1.0 ) self:Play( name ) end
end
Music.OnApproachingScavengeRoundWin = StopAllAndPlay( "Event.ApproachingScavengeRoundWin" )
Music.OnScavengeRoundStart = StopAllAndPlay( "Event.ScavengeRoundStart" )
Music.OnScavengeRoundHalftime = StopAllAndPlay( "Event.ScavengeRoundHalftime" )
Music.OnScavengeRoundEnd = StopAllAndPlay( "Event.ScavengeRoundEnd" )
Music.OnScavengeOvertimeStart = StopAllAndPlay( "Event.ScavengeOvertimeStart" )
Music.OnScavengeOvertimeTimeAdded = StopAllAndPlay( "Event.ScavengeOvertimeTimeAdded" )

function Music:OnScavengeLevelChange( level )
	if I( "UseScavengeBeat" ) == 0 then return end
	if level < 1 then
		self:StopPlaying( "all", 1.0 )
		return
	end
	self:Play( "Event.ScavengeLevel" .. math.min( level, 8 ) )
end

-- Special infected alerts (Music::OnPZAlert / On<Class>Spawn / On<Class>Alert)
function Music:OnPZAlert( entIndex, dist, name, intervalTime )
	local randMultMax = I( "PZIntervalRandMultMax" )
	local randMultMin = 1
	if intervalTime < 0.1 and self.nv.ambientVolume > 0.1 then
		if dist <= F( "SICloseMax" ) then
			randMultMin = randMultMax
			randMultMax = math.max( math.floor( randMultMax * 1.4 ), 1 )
			self:Play( "Event." .. name .. "AlertClose", entIndex, -1, false, true )
		elseif dist > F( "SIFarMin" ) then
			randMultMin = randMultMax * 2
			randMultMax = math.max( math.floor( randMultMax * 2.5 ), 3 )
			self:Play( "Event." .. name .. "AlertFar", entIndex, -1, false, true )
		else
			randMultMin = randMultMax
			randMultMax = math.max( randMultMax * 2, 2 )
			self:Play( "Event." .. name .. "Alert", entIndex, -1, false, true )
		end
		return F( "PZIntervalBeats" ) * math.random( math.min( randMultMin, randMultMax ), randMultMax ) * ( 60 / F( "PZBPM" ) )
	end
	return -1
end

-- staggers the other classes' alerts so two stingers never start together
function Music:OnSpecialSpawn( class )
	local start
	for i, c in ipairs( SI_ORDER ) do if c == class then start = i break end end
	if not start then return end
	for n = 0, #SI_ORDER - 1 do
		local t = self.alertTimers[ SI_ORDER[ ( start - 1 + n ) % #SI_ORDER + 1 ] ]
		local min = n == 0 and 0.5 or ( 1.4 + n * 0.1 )
		if t:GetRemainingTime() < min then
			t:Start( n == 0 and ( 0.5 + math.random() * 0.5 ) or min )
		end
	end
end

function Music:OnSpecialAlert( class, entIndex, dist )
	local t = self.alertTimers[ class ]
	if not t then return end
	local interval = self:OnPZAlert( entIndex, dist, class, t:GetRemainingTime() )
	if interval >= 0 then
		t:Start( interval )
		self:OnSpecialSpawn( class )
	end
end

for _, c in ipairs( SI_ORDER ) do
	Music[ "On" .. c .. "Spawn" ] = function( self ) self:OnSpecialSpawn( c ) end
	Music[ "On" .. c .. "Alert" ] = function( self, entIndex, dist ) self:OnSpecialAlert( c, entIndex, dist ) end
end

function Music:OnPZInRange() end

function Music:OnVomitedUpon()
	self.puked = true
	self.stopZombatMusic = true
	self:Play( "Event.BoomerHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.VomitInTheFace" )
end

function Music:OnITExpired()
	self.puked = false
	self:StopPlaying( "Event.VomitInTheFace", -1 )
end

function Music:OnPulledByTongue()
	self:Play( "Event.SmokerDrag" )
	self:Play( "Event.SmokerDragHit", self.me:EntIndex(), -1, true )
	self.stopZombatMusic = true
end

function Music:OnChoked()
	self.tongued = true
	self.stopZombatMusic = true
	self:Play( "Event.SmokerChokeHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.SmokerChoke" )
end

function Music:OnReleasedByTongue()
	self.tongued = false
	self:StopPlaying( "Event.SmokerChoke", -1 )
	self:StopPlaying( "Event.SmokerDrag", -1 )
end

function Music:OnLunged() end

function Music:OnPounced()
	self.stopZombatMusic = true
	self.pounced = true
	self:Play( "Event.HunterHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.HunterPounce" )
end

function Music:OnPounceEnded()
	self.pounced = false
	self:StopPlaying( "Event.HunterPounce", -1 )
end

function Music:OnJockeyRide()
	self.stopZombatMusic = true
	self.ridden = true
	self:Play( "Event.JockeyHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.JockeyRide" )
end

function Music:OnJockeyRideEnded()
	self.ridden = false
	self:StopPlaying( "Event.JockeyRide", -1 )
end

function Music:OnStruck()
	self:Play( "Event.ChargerHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.ChargerSmash" )
end

function Music:OnStruckEnd() self:StopPlaying( "Event.ChargerSmash", 1.0 ) end

function Music:OnPummeled()
	self.stopZombatMusic = true
	self.pummeled = true
	self:Play( "Event.ChargerSlamHit", self.me:EntIndex(), -1, true )
	self:Play( "Event.ChargerSlam" )
end

function Music:OnPummeledEnd()
	self.pummeled = false
	self:StopPlaying( "Event.ChargerSlam", -1 )
end

function Music:OnSpitterSpit( spitEntIndex ) self:Play( "Event.SpitterSpit", spitEntIndex or 0, -1, false, true ) end
function Music:OnSpitterSpitEnded() self:StopPlaying( "Event.SpitterSpit", 1.0 ) end
function Music:OnSpitterSpitAttack() self:Play( "Event.SpitterBurn" ) end
function Music:OnSpitterSpitAttackEnded() self:StopPlaying( "Event.SpitterBurn", 1.0 ) end

-- mobSpawnSize / behind: ZombieManager pending mob ("behind" plays MobSignal2)
function Music:OnMobSpawn( mobSpawnSize, behind )
	self.updateIntervalTimer:Reset()
	self.mobSpawned = true
	if World.finale then return end
	self:Play( self:AppendMissionStr( behind and "Event.MobSignal2" or "Event.MobSignal1" ) )
end

function Music:OnAmbientMobSpawn() self:Play( "Event.AmbientMob" ) end

function Music:OnMobApproachingNear( mobSize ) self.mobApproachingNear = mobSize end

function Music:OnLargeAreaRevealed()
	if self.largeRevealTimer:IsElapsed() then
		self:Play( "Event.LargeAreaRevealed" )
		self.largeRevealTimer:Start( F( "LargeAreaRevealRepeat" ) )
	end
end

function Music:OnSmallAreaRevealed()
	if self.smallRevealTimer:IsElapsed() then
		self:Play( "Event.SmallAreaRevealed" )
		self.smallRevealTimer:Start( F( "LargeAreaRevealRepeat" ) )
	end
end

function Music:SetCustomZombatSuffix( suffix ) self.customZombatSuffix = suffix or "" end

function Music:OnAdrenalineStart() self.nv.adrenaline = 1 self:SyncState() end
function Music:OnAdrenalineStop() self.nv.adrenaline = 0 self:SyncState() end

function Music:PlayInOut( inside, outside, entIndex ) self:SendCommand( "playInOut", inside, outside, entIndex or 0 ) end

function Music:OnPlayerRestored( oldPlayer )
	if not IsValid( oldPlayer ) then return end
	self:SendCommand( "PlayerRestored", tostring( oldPlayer:EntIndex() ), "", -10 )
end

function Music:PlayMomentOfSilence()
	local name = M.Banks.GetMomentOfSilence()
	if name then self:Play( name ) end
end

function Music:OnWitchInRange( witch ) if IsValid( witch ) then self.witchesInRange[ witch ] = true end end

--------------------------------------------------------------------------------------------------------------
-- director_music: CDirectorMusicBanks
--------------------------------------------------------------------------------------------------------------
local Banks = { disturbing = {}, silence = {}, reveal = {}, aDist = 1, aSil = 1, aRev = 1, timer = NewCountdown() }
M.Banks = Banks

local function Shuffle( t, noDup )
	local n = #t
	for i = 1, n - ( noDup and 2 or 1 ) do
		local r = math.random( i, n )
		t[ i ], t[ r ] = t[ r ], t[ i ]
	end
end

local function Collect( prefix )
	local out = {}
	local lp = string.lower( prefix )
	for _, name in ipairs( M.CueOrder or {} ) do
		if string.sub( string.lower( name ), 1, #lp ) == lp then out[ #out + 1 ] = name end
	end
	Shuffle( out )
	while #out > 4 do table.remove( out, 1 ) end
	return out
end

function Banks.OnRoundStart()
	Banks.disturbing = Collect( "Event.DisturbingAtmosphere" )
	Banks.silence = Collect( "Event.MomentOfSilence" )
	Banks.reveal = Collect( "Event.Reveal" )
	Banks.aDist, Banks.aSil, Banks.aRev = 1, 1, 1
	Banks.timer:Start( F( "BankMinDuration" ) + math.random() * math.max( 0, F( "BankMaxDuration" ) - F( "BankMinDuration" ) ) )
end

function Banks.UpdateMusic()
	if not Banks.timer:IsElapsed() then return end
	Banks.timer:Start( F( "BankMinDuration" ) + math.random() * math.max( 0, F( "BankMaxDuration" ) - F( "BankMinDuration" ) ) )
	for _, k in ipairs( { { "disturbing", "aDist" }, { "silence", "aSil" }, { "reveal", "aRev" } } ) do
		Banks[ k[ 2 ] ] = Banks[ k[ 2 ] ] + 1
		if Banks[ k[ 2 ] ] > #Banks[ k[ 1 ] ] then
			Shuffle( Banks[ k[ 1 ] ], true )
			Banks[ k[ 2 ] ] = 1
		end
	end
end

function Banks.GetDisturbingAtmosphere() return Banks.disturbing[ Banks.aDist ] end
function Banks.GetMomentOfSilence() return Banks.silence[ Banks.aSil ] end
function Banks.GetReveal() return Banks.reveal[ Banks.aRev ] end

--------------------------------------------------------------------------------------------------------------
-- Public API: Terror.Music.*  (all safe no-ops while l4d_music_enable / music_manager is 0)
--------------------------------------------------------------------------------------------------------------
function M.Get( ply )
	if not IsValid( ply ) or not ply:IsPlayer() then return nil end
	local m = M.Players[ ply ]
	if not m then
		m = M.Create( ply )
		M.Players[ ply ] = m
	end
	return m
end

local function ForEach( ply, fn )
	if not M.IsEnabled() then return end
	if ply == nil then
		for _, p in ipairs( Survivors() ) do
			local m = M.Get( p )
			if m then fn( m ) end
		end
	else
		local m = M.Get( ply )
		if m then fn( m ) end
	end
end
M.ForEach = ForEach

-- Play( ply, cueName, emitIndex = 0, fadeTime = -1, broadcastToOthers = false, position = false ); ply nil = everyone
function M.Play( ply, cue, emitIndex, fadeTime, broadcast, position )
	ForEach( ply, function( m ) m:Play( cue, emitIndex, fadeTime, broadcast, position ) end )
end

-- Stop( ply, cueOrTrack, fadeTime = -1, stopTrack = false ); cue "all" stops everything
function M.Stop( ply, cue, fadeTime, stopTrack )
	ForEach( ply, function( m ) m:StopPlaying( cue, fadeTime, stopTrack ) end )
end

function M.SendCommand( ply, cmd, a1, a2, ent )
	ForEach( ply, function( m ) m:SendCommand( cmd, a1, a2, ent ) end )
end

function M.Reset( ply ) ForEach( ply, function( m ) m:Reset() end ) end

-- PlayMusicToSurvivors (music.h)
function M.PlayToSurvivors( cue ) M.Play( nil, cue ) end

-- Tank: TankAttack::OnStart -> every survivor's Music::OnBossApproaching. ply nil = all survivors.
function M.OnBossApproaching( ply )
	ForEach( ply, function( m ) m:OnBossApproaching() end )
end

-- Tank spawned: it counts toward CDirector::IsTankInPlay, which starts Event.Tank via Music::Update's bandaid
function M.OnTankSpawned( tank )
	if not IsValid( tank ) then return end
	M.Tanks[ tank ] = true
	ForEach( nil, function( m )
		m.tankExists = true
		if not m.tankAttacking then m:OnBossApproaching() end
	end )
end

-- Tank died: BossKilledMusic -> Music::OnBossDefeated( ZOMBIE_TANK ) (stops the tank tracks once no tank is left)
function M.OnTankKilled( tank )
	M.Tanks[ tank or false ] = nil
	ForEach( nil, function( m ) m:OnBossDefeated( "Tank" ) end )
end

-- Tank lost every valid target (ai_ignoreplayers, notarget, ...): no longer counts toward IsTankInPlay
function M.OnTankDormant( tank )
	M.Tanks[ tank or false ] = nil
	ForEach( nil, function( m ) m:OnBossDefeated( "Tank" ) end )
end

-- A player took over a Tank bot: same Tank, no new cues
function M.ReplaceTank( old, new )
	if not M.Tanks[ old ] then return end
	M.Tanks[ old ] = nil
	if IsValid( new ) then M.Tanks[ new ] = true end
end

-- Force CDirector::IsTankInPlay for tanks not registered through OnTankSpawned
function M.OnTankInPlay( inPlay )
	World.tankInPlay = inPlay and true or nil
	if inPlay then
		ForEach( nil, function( m )
			m.tankExists = true
			if not m.tankAttacking then m:OnBossApproaching() end
		end )
	else
		ForEach( nil, function( m ) m:OnBossDefeated( "Tank" ) end )
	end
end

function M.OnBossDefeated( ply, bossType )
	ForEach( ply, function( m ) m:OnBossDefeated( bossType ) end )
end

-- Every other Music handler as Terror.Music.<Name>( ply, ... ); ply nil = all survivors
for _, name in ipairs( {
	"OnMissionStart", "OnLeaveMissionStartArea", "OnEnterSurvival", "OnSurvivalStart", "OnCheckpointReached",
	"OnFinaleCheckpointReached", "OnLeaveCheckpoint", "OnLandmarkRevealed", "OnDown", "OnDownEnded",
	"OnDownAndBeaten", "OnDownAndBeatenEnded", "OnBleedingOut", "OnBleedingOutEnded", "OnLedgeHangTwoHands",
	"OnLedgeHangOneHand", "OnLedgeHangFingers", "OnLedgeHangBleedingOut", "OnFellToDeathFromLedgeHang",
	"OnSavedFromLedgeHang", "OnDroppedFromLedgeHang", "OnKilled", "OnRevivedFromDeath", "OnFinaleFinalBattle",
	"OnMissionWon", "OnMissionWonDone", "OnEnterCheckpoint", "OnMissionLost", "OnApproachingScavengeRoundWin",
	"OnScavengeRoundStart", "OnScavengeRoundHalftime", "OnScavengeRoundEnd", "OnScavengeOvertimeStart",
	"OnScavengeOvertimeTimeAdded", "OnScavengeLevelChange", "OnPZInRange", "OnSpecialSpawn", "OnSpecialAlert",
	"OnBoomerSpawn", "OnBoomerAlert", "OnVomitedUpon", "OnITExpired", "OnSmokerSpawn", "OnSmokerAlert",
	"OnPulledByTongue", "OnChoked", "OnReleasedByTongue", "OnHunterSpawn", "OnHunterAlert", "OnLunged", "OnPounced",
	"OnPounceEnded", "OnJockeySpawn", "OnJockeyAlert", "OnJockeyRide", "OnJockeyRideEnded", "OnChargerSpawn",
	"OnChargerAlert", "OnStruck", "OnStruckEnd", "OnPummeled", "OnPummeledEnd", "OnSpitterSpawn", "OnSpitterAlert",
	"OnSpitterSpit", "OnSpitterSpitEnded", "OnSpitterSpitAttack", "OnSpitterSpitAttackEnded", "OnMobSpawn",
	"OnAmbientMobSpawn", "OnMobApproachingNear", "OnLargeAreaRevealed", "OnSmallAreaRevealed",
	"SetCustomZombatSuffix", "OnAdrenalineStart", "OnAdrenalineStop", "PlayInOut", "OnPlayerRestored",
	"PlayMomentOfSilence", "OnWitchInRange",
} ) do
	M[ name ] = function( ply, ... )
		local args = { ... }
		local n = select( "#", ... )
		ForEach( ply, function( m ) m[ name ]( m, unpack( args, 1, n ) ) end )
	end
end

function M.IsPlayingZombatMusic( ply )
	local m = M.Players[ ply ]
	return m ~= nil and m:IsPlayingZombatMusic()
end

-- Director state setters
function M.SetFinale( b ) World.finale = b and true or false end
function M.SetMissionOver( b ) World.missionOver = b and true or false end
function M.SetSurvivalMode( b ) World.survival = b and true or false end
function M.SetScavengeMode( b ) World.scavenge = b and true or false end
function M.SetWitchesWandering( b ) World.witchesWandering = b and true or false end

-- Witches / special infected registration (GMod has neither natively)
function M.AddWitch( witch ) if IsValid( witch ) then M.Witches[ witch ] = true end end
function M.RemoveWitch( witch ) M.Witches[ witch or false ] = nil end
function M.RegisterSpecial( ent, class ) if IsValid( ent ) then M.Specials[ ent ] = class end end
function M.UnregisterSpecial( ent ) M.Specials[ ent or false ] = nil end

--------------------------------------------------------------------------------------------------------------
-- ambientmusic.cpp: PlayMusicToPlayers / sv_play_music / sv_stop_music
--------------------------------------------------------------------------------------------------------------
function M.PlayMusicToPlayers( name, stop, entIndex )
	if not M.IsEnabled() or not name or name == "" then return end
	for _, p in ipairs( Survivors() ) do
		if p:Alive() then
			local m = M.Get( p )
			if stop then m:StopPlaying( name, -1 )
			else m:Play( name, entIndex or 0, -1, false, entIndex ~= nil and entIndex > 0 ) end
		end
	end
end

local function Admin( ply ) return not IsValid( ply ) or ply:IsAdmin() end

concommand.Add( "sv_play_music", function( ply, _, args )
	if Admin( ply ) and args[ 1 ] then M.PlayMusicToPlayers( args[ 1 ], false ) end
end )
concommand.Add( "sv_stop_music", function( ply, _, args )
	if Admin( ply ) and args[ 1 ] then M.PlayMusicToPlayers( args[ 1 ], true ) end
end )
concommand.Add( "snd_set_custom_zombat_suffix", function( ply, _, args )
	if IsValid( ply ) and ply:Alive() then M.SetCustomZombatSuffix( ply, args[ 1 ] or "" ) end
end )
concommand.Add( "l4d2_snd_adrenaline", function( ply, _, args )
	if not IsValid( ply ) or not ply:Alive() then return end
	if tonumber( args[ 1 ] or "1" ) == 0 then M.OnAdrenalineStop( ply ) else M.OnAdrenalineStart( ply ) end
end )
concommand.Add( "snd_play_in_out", function( ply, _, args )
	if IsValid( ply ) and ply:Alive() and args[ 1 ] then M.PlayInOut( ply, args[ 1 ], args[ 2 ] or args[ 1 ], ply:EntIndex() ) end
end )

--------------------------------------------------------------------------------------------------------------
-- Game event hooks
--------------------------------------------------------------------------------------------------------------
hook.Add( "Think", "Terror.Music.Update", function()
	if not M.IsEnabled() then return end
	Banks.UpdateMusic()
	for _, ply in ipairs( player.GetAll() ) do
		local m = M.Get( ply )
		if m then
			m:CheckEnemySightings()
			m:Update()
		end
	end
end )

hook.Add( "PlayerInitialSpawn", "Terror.Music", function( ply )
	if M.IsEnabled() then M.Get( ply ) end
end )

hook.Add( "PlayerSpawn", "Terror.Music", function( ply )
	local m = M.Players[ ply ]
	if m and M.IsEnabled() then
		m:OnRevivedFromDeath()
		m:Reset()
	end
end )

hook.Add( "PlayerDeath", "Terror.Music", function( victim )
	if M.IsEnabled() and M.IsSurvivor( victim ) then
		local m = M.Get( victim )
		if m then
			local wasBleedingOut = m.bleedingOut
			m.lowHealth, m.bleedingOut = false, false
			m:OnKilled( wasBleedingOut )
		end
	end
end )

-- CTerrorPlayer::OnIncapacitated -> OnDown; bleeding out (terrorplayerthinks) -> OnBleedingOut;
-- OnRevived -> OnBleedingOutEnded or OnDownEnded. Without a revive addon, dropping to l4d_music_down_health
-- counts as going down.
function Music:CheckLowHealth()
	local me = self.me
	local alive = me:Alive()
	local incap = alive and M.IsIncapacitated( me )
	local limit = F( "DownHealth" )
	local down = incap or ( alive and limit > 0 and me:Health() <= limit )

	if down ~= ( self.lowHealth or false ) then
		self.lowHealth = down
		if down then
			self:OnDown()
		elseif self.bleedingOut then
			self.bleedingOut = false
			self:OnBleedingOutEnded()
		else
			self:OnDownEnded()
		end
	end

	if incap and not self.bleedingOut and me:Health() < F( "BleedOutHealth" ) then
		self.bleedingOut = true
		self:OnBleedingOut()
	end
end

hook.Add( "PostEntityTakeDamage", "Terror.Music.LowHealth", function( target )
	if not M.IsEnabled() or not IsValid( target ) or not target:IsPlayer() then return end
	local m = M.Players[ target ]
	if m then m:CheckLowHealth() end
end )

hook.Add( "PlayerDisconnected", "Terror.Music", function( ply )
	M.Players[ ply ] = nil
end )

-- ZombieBotBody::OnInjured: damage done to infected drives the "solo success" / zombat2 layers
hook.Add( "EntityTakeDamage", "Terror.Music.DoDamage", function( target, dmg )
	if not M.IsEnabled() then return end
	local attacker = dmg:GetAttacker()
	if IsValid( attacker ) and attacker:IsPlayer() and Terror.IsInfected and Terror.IsInfected( target ) then
		local m = M.Players[ attacker ]
		if m then m.doDamage = m.doDamage + dmg:GetDamage() end
	end
end )

-- CTerrorPlayer::OnWeaponFired
hook.Add( "EntityFireBullets", "Terror.Music.Gunfire", function( ent )
	if IsValid( ent ) and ent:IsPlayer() then
		local m = M.Players[ ent ]
		if m then m.firedWeapon = true end
	end
end )

hook.Add( "EntityRemoved", "Terror.Music.Tank", function( ent )
	if M.Tanks[ ent ] then M.OnTankKilled( ent ) end
end )

hook.Add( "InitPostEntity", "Terror.Music.Banks", Banks.OnRoundStart )
hook.Add( "PostCleanupMap", "Terror.Music.Banks", function()
	Banks.OnRoundStart()
	M.Tanks = {}
	World.tankInPlay = nil
	M.Reset( nil )
end )
Banks.OnRoundStart()

cvars.AddChangeCallback( "l4d_music_enable", function( _, _, new )
	if tonumber( new ) ~= 0 then
		for _, m in pairs( M.Players ) do m:Init() end
	end
end, "Terror.Music" )
