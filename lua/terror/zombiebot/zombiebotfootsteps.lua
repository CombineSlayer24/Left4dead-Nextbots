-- zombiebotfootsteps.lua
-- Port of C_Infected::FireEvent( AE_FOOTSTEP_LEFT/RIGHT ) and CBaseCombatCharacter::PlayFootstepSound
-- (game/client/terror/zombiebot/clientinfected.cpp, game/shared/footsteps.cpp).
--
-- L4D2 animations mark footfalls with named AE_FOOTSTEP_* events. GMod doesn't know those names, so it registers
-- them as private server-only events that nothing plays. Since ZombieBotBody advances the animation itself, we read
-- the events straight out of the model and play the step when the cycle passes one.

Terror = Terror or {}
Terror.ZombieBot = Terror.ZombieBot or {}

local z_footsteps = CreateConVar( "z_footsteps", "1", FCVAR_ARCHIVE, "Play infected footstep sounds" )
local z_footstep_debug = CreateConVar( "z_footstep_debug", "0", FCVAR_NONE, "Print infected/Tank footstep results to the console" )
local sv_footsteps = GetConVar( "sv_footsteps" )

local FOOTSTEP_INTERVAL = 0.22		-- sv_footstepinterval
local RUN_THRESHOLD = 110			-- GetFootstepRunThreshold
local MAX_VOLUME_SPEED = 100
local MIN_FOOTSTEP_VOLUME = 0.1

-- studio.h
local SEQDESC_SIZE = 212
local EVENT_SIZE = 80
local AE_TYPE_NEWEVENTSYSTEM = 1024
local CL_EVENT_FOOTSTEP_LEFT = 6004
local CL_EVENT_FOOTSTEP_RIGHT = 6005

local FOOT_EVENTS = {
	AE_FOOTSTEP_LEFT = true, AE_FOOTSTEP_RIGHT = false,
	AE_NPC_LEFTFOOT = true, AE_NPC_RIGHTFOOT = false,
}

local function ReadInt( data, pos )
	local a, b, c, d = data:byte( pos, pos + 3 )
	local n = a + b * 256 + c * 65536 + d * 16777216
	return n >= 2147483648 and n - 4294967296 or n
end

local function ReadFloat( data, pos )
	local a, b, c, d = data:byte( pos, pos + 3 )
	local sign = d >= 128 and -1 or 1
	local exponent = ( d % 128 ) * 2 + math.floor( c / 128 )
	local mantissa = ( c % 128 ) * 65536 + b * 256 + a
	if exponent == 0 then return sign * math.ldexp( mantissa, -149 ) end
	if exponent == 255 then return 0 end
	return sign * math.ldexp( mantissa + 8388608, exponent - 150 )
end

local function ReadString( data, pos )
	if pos < 1 or pos > #data then return nil end
	local e = string.find( data, "\0", pos, true )
	return string.sub( data, pos, ( e or #data + 1 ) - 1 )
end

local function NormalizeModelPath( name )
	if not name or name == "" then return nil end
	name = string.lower( string.gsub( name, "\\", "/" ) )
	if not string.find( name, "^models/" ) then name = "models/" .. name end
	return name
end

--------------------------------------------------------------------------------------------------------------
-- Model footstep events: file -> { seqs = { label -> { { cycle, left }... } }, includes = { path... } }
--------------------------------------------------------------------------------------------------------------
local fileCache = {}

local function ReadModelFile( path )
	if fileCache[ path ] ~= nil then return fileCache[ path ] end
	fileCache[ path ] = false

	local f = file.Open( path, "rb", "GAME" )
	if not f then return false end
	local data = f:Read( f:Size() ) or ""
	f:Close()

	if #data < 352 or string.sub( data, 1, 4 ) ~= "IDST" then return false end
	local version = ReadInt( data, 5 )
	if version ~= 48 and version ~= 49 then return false end

	local size = #data
	local numSeq, seqIndex = ReadInt( data, 189 ), ReadInt( data, 193 )
	local numInc, incIndex = ReadInt( data, 337 ), ReadInt( data, 341 )
	if numSeq < 0 or numSeq > 16384 or seqIndex + numSeq * SEQDESC_SIZE > size then return false end

	local info = { seqs = {}, includes = {} }

	for i = 0, numSeq - 1 do
		local base = seqIndex + i * SEQDESC_SIZE
		local label = ReadString( data, base + ReadInt( data, base + 5 ) + 1 )
		local numEvents, eventIndex = ReadInt( data, base + 25 ), ReadInt( data, base + 29 )

		if label and numEvents > 0 and numEvents < 1024 and base + eventIndex + numEvents * EVENT_SIZE <= size then
			local steps
			for j = 0, numEvents - 1 do
				local e = base + eventIndex + j * EVENT_SIZE
				local event, eventType = ReadInt( data, e + 5 ), ReadInt( data, e + 9 )
				local left

				if bit.band( eventType, AE_TYPE_NEWEVENTSYSTEM ) ~= 0 then
					local nameOffset = ReadInt( data, e + 77 )
					local name = nameOffset ~= 0 and ReadString( data, e + nameOffset + 1 )
					if name then left = FOOT_EVENTS[ string.upper( name ) ] end
				elseif event == CL_EVENT_FOOTSTEP_LEFT then
					left = true
				elseif event == CL_EVENT_FOOTSTEP_RIGHT then
					left = false
				end

				if left ~= nil then
					steps = steps or {}
					steps[ #steps + 1 ] = { cycle = ReadFloat( data, e + 1 ), left = left }
				end
			end

			label = string.lower( label )
			if steps and info.seqs[ label ] == nil then info.seqs[ label ] = steps end
		end
	end

	if numInc > 0 and numInc <= 64 and incIndex + numInc * 8 <= size then
		for i = 0, numInc - 1 do
			local base = incIndex + i * 8
			local inc = NormalizeModelPath( ReadString( data, base + ReadInt( data, base + 5 ) + 1 ) )
			if inc then info.includes[ #info.includes + 1 ] = inc end
		end
	end

	fileCache[ path ] = info
	return info
end

-- Like the virtual model: the model's own sequences come first, then those of its $includemodels
local function FindSequenceSteps( path, label, visiting, depth )
	if visiting[ path ] or depth > 16 then return nil end
	visiting[ path ] = true

	local info = ReadModelFile( path )
	if not info then return nil end

	local steps = info.seqs[ label ]
	if steps then return steps end

	for _, inc in ipairs( info.includes ) do
		steps = FindSequenceSteps( inc, label, visiting, depth + 1 )
		if steps then return steps end
	end
end

-- model -> sequence index -> steps or false
local modelCache = {}

local function GetSequenceSteps( me, seq )
	local model = NormalizeModelPath( me:GetModel() )
	if not model or not seq or seq < 0 then return nil end

	local bySeq = modelCache[ model ]
	if not bySeq then
		bySeq = {}
		modelCache[ model ] = bySeq
	end

	local steps = bySeq[ seq ]
	if steps == nil then
		local label = me:GetSequenceName( seq )
		steps = label and FindSequenceSteps( model, string.lower( label ), {}, 0 ) or false
		bySeq[ seq ] = steps
	end

	return steps or nil
end

--------------------------------------------------------------------------------------------------------------
-- Surface step sounds (L4D2 surfaceproperties: "runleft" "concrete.RunLeft", ...)
--------------------------------------------------------------------------------------------------------------
local STEP_KEYS = { "runleft", "runright", "walkleft", "walkright" }
local surfaceSteps

local function LoadSurfaceSteps()
	surfaceSteps = {}

	local kv = Terror.ReadL4D2KeyValues and Terror.ReadL4D2KeyValues( "scripts/surfaceproperties_left4dead.txt", "strongman_bell" )
	if not kv then return end

	local raw = {}
	for _, entry in ipairs( kv ) do
		if istable( entry[ 2 ] ) then
			local t = {}
			for _, pair in ipairs( entry[ 2 ] ) do
				if isstring( pair[ 2 ] ) then t[ string.lower( pair[ 1 ] ) ] = pair[ 2 ] end
			end
			raw[ string.lower( entry[ 1 ] ) ] = t
		end
	end

	local function Resolve( name, key, depth )
		local t = raw[ name ]
		if not t or depth > 16 then return nil end
		if t[ key ] then return t[ key ] end
		return t.base and Resolve( string.lower( t.base ), key, depth + 1 )
	end

	for name in pairs( raw ) do
		local steps = {}
		for _, key in ipairs( STEP_KEYS ) do steps[ key ] = Resolve( name, key, 0 ) end
		surfaceSteps[ name ] = steps
	end
end

local soundIndex

-- registered (case-insensitive) L4D2 script sound, or nil
local function FindSound( name )
	if not name then return nil end
	if not soundIndex then
		soundIndex = {}
		for n in pairs( Terror.L4DSounds or {} ) do
			soundIndex[ string.lower( n ) ] = Terror.ResolveSoundName and Terror.ResolveSoundName( n ) or n
		end
	end
	return soundIndex[ string.lower( name ) ]
end

-- surface + step key -> sound name or false
local stepSoundCache = {}

-- 'prefix' is the actor's step sound family: "Infected." for commons, "Tank." for the Tank
local function GetStepSound( surface, surfaceProps, key, prefix )
	prefix = prefix or "Infected."
	local cacheKey = prefix .. surface .. "|" .. key
	local cached = stepSoundCache[ cacheKey ]
	if cached ~= nil then return cached or nil end

	if not surfaceSteps then LoadSurfaceSteps() end

	-- GetFootstepSound: prefix .. the surface's step sound
	local steps = surfaceSteps[ surface ]
	local name = steps and steps[ key ] and FindSound( prefix .. steps[ key ] )

	-- surfaces L4D2 doesn't have (HL2 / map-specific): use the family of GMod's own step sound
	if not name and surfaceProps then
		local data = util.GetSurfaceData( surfaceProps )
		local gmodStep = data and ( string.find( key, "left", 1, true ) and data.stepLeftSound or data.stepRightSound )
		local family = isstring( gmodStep ) and string.match( gmodStep, "^(.-)%." )
		if family then
			local suffix = ( string.sub( key, 1, 3 ) == "run" and "Run" or "Walk" ) .. ( string.find( key, "left", 1, true ) and "Left" or "Right" )
			name = FindSound( prefix .. family .. "." .. suffix )
		end
	end

	if not name then
		steps = surfaceSteps[ "default" ]
		name = FindSound( prefix .. ( steps and steps[ key ] or ( "Default." .. key ) ) )
	end

	stepSoundCache[ cacheKey ] = name or false
	return name
end

-- Step sound for an actor standing on 'surface' ("run"/"walk" .. "left"/"right" key), e.g. for player Tanks
function Terror.ZombieBot.GetStepSound( surface, surfaceProps, key, prefix )
	return GetStepSound( string.lower( surface or "default" ), surfaceProps, key, prefix )
end


-- Map load warm-up: parse the step sound tables and these models' (and their $includemodels') footstep
-- events now, so the first infected of each model doesn't stall on file reads
function Terror.ZombieBot.PrecacheFootsteps( models )
	if not surfaceSteps then LoadSurfaceSteps() end
	FindSound( "Infected.Default.RunLeft" )

	local function Read( path, depth )
		if depth > 16 or fileCache[ path ] ~= nil then return end
		local info = ReadModelFile( path )
		if info then
			for _, inc in ipairs( info.includes ) do Read( inc, depth + 1 ) end
		end
	end

	for _, model in ipairs( models or {} ) do
		local path = NormalizeModelPath( model )
		if path then Read( path, 0 ) end
	end
end

local function RandomInRange( v, default )
	if istable( v ) then
		local a, b = tonumber( v[ 1 ] ), tonumber( v[ 2 ] or v[ 1 ] )
		if a and b then return a + ( b - a ) * math.random() end
		return default
	end
	return tonumber( v ) or default
end

local function EmitStep( me, name, volume )
	local props = sound.GetProperties( name )
	if not props then return false end

	local wave = props.sound
	if istable( wave ) then wave = wave[ math.random( #wave ) ] end
	if not isstring( wave ) or wave == "" then return false end

	local pitch = math.Round( RandomInRange( props.pitch, 100 ) )
	local vol = math.Clamp( RandomInRange( props.volume, 1 ) * volume, 0, 1 )

	me:EmitSound( wave, props.level or 75, pitch, vol, props.channel or CHAN_BODY )
	return true
end

Terror.ZombieBot.EmitStepSound = EmitStep

--------------------------------------------------------------------------------------------------------------
-- CBaseCombatCharacter::PlayFootstepSound
--------------------------------------------------------------------------------------------------------------
local groundTrace = {}
local groundMins, groundMaxs = Vector( -8, -8, 0 ), Vector( 8, 8, 4 )

local function Debug( me, msg )
	if z_footstep_debug:GetBool() then
		print( string.format( "[L4D footstep] %s: %s", tostring( me ), msg ) )
	end
end

local function PlayFootstepSound( me, leftFoot )
	local now = CurTime()
	if now < ( me.m_nextFootstepTime or 0 ) then return end

	local isPlayer = me:IsPlayer()
	local mover = me.GetLocomotionInterface and me:GetLocomotionInterface()
	local vel = mover and mover:GetVelocity() or me:GetVelocity()
	local speed = math.sqrt( vel.x * vel.x + vel.y * vel.y )

	-- players always step at full volume
	local volume = isPlayer and 1 or math.min( speed / MAX_VOLUME_SPEED, 1 )
	if volume < MIN_FOOTSTEP_VOLUME then return end

	local waterLevel = me:WaterLevel()
	local surface, surfaceProps

	if waterLevel >= 2 then
		surface = "wade"
	elseif waterLevel == 1 then
		surface = "water"
	else
		-- GetGroundSurface
		local pos = me:GetPos()
		groundTrace.start = pos + Vector( 0, 0, 4 )
		groundTrace.endpos = pos - Vector( 0, 0, 16 )
		groundTrace.mins = groundMins
		groundTrace.maxs = groundMaxs
		groundTrace.mask = MASK_NPCSOLID
		groundTrace.filter = Terror.InfectedTraceFilter and Terror.InfectedTraceFilter( me ) or me
		local tr = util.TraceHull( groundTrace )
		if tr.Hit and not tr.StartSolid then
			surfaceProps = tr.SurfaceProps
			surface = string.lower( util.GetSurfacePropName( surfaceProps ) or "default" )
		elseif isPlayer and me:IsOnGround() then
			-- the movement code says we're grounded (e.g. standing on a prop the hull missed)
			surface = "default"
		else
			return Debug( me, "no ground under feet" )
		end
	end

	local key = ( speed >= RUN_THRESHOLD and "run" or "walk" ) .. ( leftFoot and "left" or "right" )
	local name = GetStepSound( surface, surfaceProps, key, me.FootstepPrefix )
	local played = name and EmitStep( me, name, volume )

	-- L4D2's sound scripts aren't available: use the actor's raw step waves
	if not played and me.FootstepFallback then
		local waves = me.FootstepFallback
		me:EmitSound( waves[ math.random( #waves ) ], me.FootstepFallbackLevel or 90, math.random( 95, 105 ), volume, CHAN_AUTO )
		played = true
	end

	if not played then
		return Debug( me, "no step sound for " .. tostring( me.FootstepPrefix or "Infected." ) .. surface .. " " .. key )
	end
	Debug( me, string.format( "%s %s on %s (%s)", leftFoot and "left" or "right", key, surface, tostring( name or "fallback" ) ) )

	me.m_nextFootstepTime = now + FOOTSTEP_INTERVAL

	if not leftFoot and waterLevel == 0 and me.GetGender and me:GetGender() == "clown" then
		local clown = FindSound( "Clown.Default.RunRight" )
		if clown then me:EmitSound( clown ) end
	end
end

local function CrossedCycle( from, to, t )
	if to >= from then
		return from < t and to >= t
	end
	-- looped
	return from < t or to >= t
end

-- Called after the body advances the animation from fromCycle to toCycle; false if the sequence has no step events
function Terror.ZombieBot.DispatchFootsteps( me, fromCycle, toCycle )
	if not z_footsteps:GetBool() then return true end
	if sv_footsteps and not sv_footsteps:GetBool() then return true end

	local steps = GetSequenceSteps( me, me:GetSequence() )
	if not steps then return false end
	if fromCycle == toCycle then return true end

	for i = 1, #steps do
		local step = steps[ i ]
		if CrossedCycle( fromCycle, toCycle, step.cycle ) then
			PlayFootstepSound( me, step.left )
		end
	end
	return true
end

Terror.ZombieBot.PlayFootstepSound = PlayFootstepSound
