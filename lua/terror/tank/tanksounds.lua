-- tanksounds.lua (server)
-- Tank vocalizations shared by every kind of Tank (player, FakeClient bot, NextBot NPC):
--   CTerrorPlayer::Vocalize / UpdateZombieSounds (terrorplayerthinks.cpp)
--   CTerrorPlayer::UpdateZombieState / OnZombieStateAlert / EmitInfectedPainSound / Ignite (terrorplayer.cpp)

Terror = Terror or {}
Terror.Tank = Terror.Tank or {}
local Tank = Terror.Tank

local z_tank_vocal_debug = CreateConVar( "z_tank_vocal_debug", "0", FCVAR_NONE, "Print Tank vocalizations to the console" )

local STATE_NORMAL, STATE_ALERT = 0, 1
local STATE_UPDATE_INTERVAL = 0.25
local MIN_PAIN_DURATION = 0.7
local VOCALIZE_DELAY = 0.2
local DEFAULT_SOUND_DURATION = 2

local function RangeValue( v, default )
	if istable( v ) then
		local a, b = tonumber( v[ 1 ] ) or default, tonumber( v[ 2 ] ) or tonumber( v[ 1 ] ) or default
		return a == b and a or math.Rand( math.min( a, b ), math.max( a, b ) )
	end
	return tonumber( v ) or default
end

-- Emit a sound script with a wave we pick ourselves, so we know how long it lasts (EmitSound( name, 0, &duration ))
local function EmitTimed( ent, name )
	local resolved = Terror.ResolveSoundName and Terror.ResolveSoundName( name ) or name
	local props = Terror.SoundExists( resolved ) and sound.GetProperties( resolved )
	local waves = props and props.sound
	if istable( waves ) then waves = waves[ math.random( #waves ) ] end

	if not isstring( waves ) or waves == "" then
		Terror.EmitSound( ent, name )
		return DEFAULT_SOUND_DURATION
	end

	-- strip soundchars (")", "^", "#" ...) for the duration lookup
	local file = string.gsub( waves, "^[%*#@><%^%)%(}%$!?&~`+%%]+", "" )
	ent:EmitSound( waves, tonumber( props.level ) or 75, RangeValue( props.pitch, 100 ), RangeValue( props.volume, 1 ), tonumber( props.channel ) or CHAN_VOICE )

	local duration = SoundDuration( file ) or 0
	return duration > 0 and duration or DEFAULT_SOUND_DURATION
end

-- CTerrorPlayer::Vocalize: < 0 just emits, > 0 holds the vocalize timer that long, 0 waits for the sound to end
function Tank.Vocalize( ent, name, vocalizeDuration )
	if not IsValid( ent ) then return end
	vocalizeDuration = vocalizeDuration or 0
	local now = CurTime()

	if vocalizeDuration < 0 then
		Terror.EmitSound( ent, name )
	elseif vocalizeDuration > 0 then
		Terror.EmitSound( ent, name )
		ent.m_tankVocalizeTimer = now + vocalizeDuration
	else
		ent.m_tankVocalizeTimer = now + EmitTimed( ent, name ) + VOCALIZE_DELAY
	end

	if z_tank_vocal_debug:GetBool() then
		print( string.format( "[L4D Tank] %s vocalize %s (%.2f)", tostring( ent ), name, ( ent.m_tankVocalizeTimer or now ) - now ) )
	end
end

local function IsVocalizeElapsed( ent, now )
	return now >= ( ent.m_tankVocalizeTimer or 0 )
end

-- CTerrorPlayer::EmitInfectedPainSound
function Tank.EmitPainSound( ent, dmginfo )
	if ent.m_tankDying then return end
	local now = CurTime()
	if now < ( ent.m_tankPainTimer or 0 ) then return end
	ent.m_tankPainTimer = now + MIN_PAIN_DURATION
	Tank.Vocalize( ent, "HulkZombie.Pain", MIN_PAIN_DURATION )
end

-- CTerrorPlayer::Ignite
function Tank.OnIgnited( ent )
	if ent.m_tankDying then return end
	local now = CurTime()
	if not IsVocalizeElapsed( ent, now ) then return end
	Tank.Vocalize( ent, "HulkZombie.PainFire", 3 )
	ent.m_tankBreatheTimer = now + 3
end

-- CTerrorPlayer::OnZombieStateAlert: "I see you!"
local function OnStateAlert( ent )
	if not ent:IsOnFire() then
		Tank.Vocalize( ent, "HulkZombie.Yell", math.Rand( 3, 5 ) )
	end
end

-- CTerrorPlayer::UpdateZombieState (Tank part): alert while a survivor has been seen in the last second
local function UpdateState( ent, now )
	if now < ( ent.m_tankStateTimer or 0 ) then return end
	ent.m_tankStateTimer = now + STATE_UPDATE_INTERVAL

	local since = Tank.GetTimeSinceVisible and Tank.GetTimeSinceVisible( ent )
	local state = ent.m_tankZombieState or STATE_NORMAL

	if state == STATE_NORMAL then
		if since and since < 1 then
			ent.m_tankZombieState = STATE_ALERT
			OnStateAlert( ent )
		end
	elseif not since or since > 5 then
		ent.m_tankZombieState = STATE_NORMAL
	end
end

function Tank.IsAlert( ent )
	return ent.m_tankZombieState == STATE_ALERT
end

-- CTerrorPlayer::UpdateZombieSounds (ZOMBIE_TANK)
local function UpdateIdleSounds( ent, now )
	if not IsVocalizeElapsed( ent, now ) or now < ( ent.m_tankBreatheTimer or 0 ) then return end

	-- the rock throw does the voices for us
	if Tank.IsThrowing and Tank.IsThrowing( ent ) then return end

	if ent:IsOnFire() then
		local t = math.Rand( 3, 5 )
		ent.m_tankBreatheTimer = now + t
		Tank.Vocalize( ent, "HulkZombie.PainFire", t )
	elseif Tank.IsAlert( ent ) then
		Tank.Vocalize( ent, "HulkZombie.Yell" )
		ent.m_tankBreatheTimer = now + math.Rand( 4, 6 )
	elseif math.random( 0, 100 ) < 25 then
		local t = math.Rand( 1, 2 )
		Tank.Vocalize( ent, "HulkZombie.Growl", t )
		ent.m_tankBreatheTimer = now + t
	else
		Tank.Vocalize( ent, "HulkZombie.Breathe" )
		ent.m_tankBreatheTimer = now + math.Rand( 1, 2 )
	end
end

-- Called every tick for each living Tank from the "Terror.Tank" Think hook
function Tank.UpdateSounds( ent, now )
	if ent.m_tankDying then return end
	if ent:IsPlayer() and not ent:Alive() then return end

	-- vision is self-throttled; human Tanks only update it for frustration otherwise
	if Tank.UpdateVision then Tank.UpdateVision( ent ) end

	UpdateState( ent, now )
	UpdateIdleSounds( ent, now )
end

hook.Add( "TerrorTankSpawned", "Terror.TankSounds", function( ent )
	ent.m_tankVocalizeTimer = nil
	ent.m_tankBreatheTimer = nil
	ent.m_tankPainTimer = nil
	ent.m_tankStateTimer = nil
	ent.m_tankZombieState = STATE_NORMAL
end )

-- pain for every kind of Tank (fire has its own PainFire loop)
hook.Add( "PostEntityTakeDamage", "Terror.TankSounds", function( ent, dmginfo, took )
	if not took or not Tank.IsTank( ent ) or ent.m_tankDying then return end
	if dmginfo:GetDamage() <= 0 or dmginfo:IsDamageType( DMG_BURN ) then return end
	Tank.EmitPainSound( ent, dmginfo )
end )
