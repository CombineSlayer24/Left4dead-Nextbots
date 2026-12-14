--------------------------------------------------------------------------------------------------------------
-- L4D2 sound scripts (soundemittersystem)
-- GMod mounts L4D2's sound files but never parses its scripts/game_sounds_*.txt, so names like "Zombie.Punch"
-- don't exist. Read the scripts from the mounted content and register them with sound.Add. Shared: the client
-- needs the definitions to play server-emitted sounds.
--------------------------------------------------------------------------------------------------------------
Terror = Terror or {}

-- name -> true for sounds whose waves use $gender; the female variant is registered as name .. "#female"
Terror.GenderedSounds = Terror.GenderedSounds or {}
Terror.L4DSounds = Terror.L4DSounds or {}
-- script name -> registered name, for L4D2 sounds whose names are already taken by HL2
Terror.SoundAliases = Terror.SoundAliases or {}

local ALIAS_PREFIX = "L4D2."

-- Name to emit for an L4D2 script sound (resolves aliases)
function Terror.ResolveSoundName( name )
	return Terror.SoundAliases[ name ] or name
end

-- file -> { marker name proving it's L4D2's copy (HL2 ships files with the same names),
--           names to register, a name prefix to register, or true for all }
local SCRIPTS = {
	{ "scripts/game_sounds_infected_common.txt", "Zombie.Punch", true },
	{ "scripts/game_sounds_player.txt", "Weapon.HitInfected", { "Weapon.HitInfected", "Player.HitInternal", "Blood.Spurt" } },
	{ "scripts/game_sounds_doors.txt", "WoodenDoor.Pound", { "WoodenDoor.Pound" } },
	-- C_Infected::GetFootstepSound footsteps ("Infected." .. surface step sound)
	{ "scripts/game_sounds_physics.txt", "Infected.Default.RunLeft", "Infected." },
	{ "scripts/game_sounds_physics.txt", "Clown.Default.RunRight", { "Clown.Default.RunRight" } },
	-- Tank
	{ "scripts/game_sounds_infected_special.txt", "HulkZombie.Punch", "HulkZombie." },
	{ "scripts/game_sounds_player.txt", "Claw.Swing", { "Claw.Swing", "Claw.Hit", "Claw.HitFlesh" } },
	{ "scripts/game_sounds_physics.txt", "Tank.Default.RunLeft", "Tank." },
	{ "scripts/game_sounds_weapons.txt", "Pistol.Fire", true },
	{ "scripts/game_sounds_weapons_dlc1.txt", "M60.Fire", "M60." },
	{ "scripts/game_sounds_weapons_dlc2.txt", "M60.Fire", "M60." },
	{ "scripts/game_sounds_player.txt", "PainPills.Use", { "PainPills.Use", "Weapon.Swing", "Player.AmmoPackUse" } },
	{ "scripts/game_sounds_weapons_dlc1.txt", "GolfClub.Miss", "GolfClub." },
}
for _, who in ipairs( { "gambler", "producer", "coach", "mechanic", "namvet", "teengirl", "biker", "manager" } ) do
	for _, suffix in ipairs( { "", "_dlc1", "_dlc2", "_dlc3" } ) do
		SCRIPTS[ #SCRIPTS + 1 ] = { "scripts/game_sounds_" .. who .. suffix .. ".txt", "wave", true }
	end
end
for _, who in ipairs( { "biker", "manager", "teengirl" } ) do
	SCRIPTS[ #SCRIPTS + 1 ] = { "scripts/game_sounds_l4d1dlc2_" .. who .. ".txt", "wave", true }
end

--------------------------------------------------------------------------------------------------------------
-- KeyValues tokenizer: the files hold many root keys, which util.KeyValuesToTable can't parse, and duplicate
-- "wave" keys must be preserved
--------------------------------------------------------------------------------------------------------------
local function Tokenize( text )
	local tokens, i, len = {}, 1, #text
	while i <= len do
		local c = string.sub( text, i, i )
		if string.find( c, "%s" ) then
			i = i + 1
		elseif c == "/" and string.sub( text, i + 1, i + 1 ) == "/" then
			local e = string.find( text, "\n", i, true )
			i = e and e + 1 or len + 1
		elseif c == "{" or c == "}" then
			tokens[ #tokens + 1 ] = { c }
			i = i + 1
		elseif c == "\"" then
			local e = string.find( text, "\"", i + 1, true ) or len + 1
			tokens[ #tokens + 1 ] = { false, string.sub( text, i + 1, e - 1 ) }
			i = e + 1
		else
			local e = ( string.find( text, "[%s{}\"]", i ) or len + 1 ) - 1
			local word = string.sub( text, i, e )
			-- drop [$PLATFORM] conditionals
			if string.sub( word, 1, 1 ) ~= "[" then
				tokens[ #tokens + 1 ] = { false, word }
			end
			i = e + 1
		end
	end
	return tokens
end

-- returns an ordered list of { key, value } where value is a string or a nested list
local function ParseBlock( tokens, pos )
	local out = {}
	while pos <= #tokens do
		local t = tokens[ pos ]
		if t[ 1 ] == "}" then return out, pos + 1 end
		if t[ 1 ] == "{" then
			-- stray block without a key
			local _, nextPos = ParseBlock( tokens, pos + 1 )
			pos = nextPos
		else
			local key = t[ 2 ]
			local v = tokens[ pos + 1 ]
			if not v then break end
			if v[ 1 ] == "{" then
				local sub, nextPos = ParseBlock( tokens, pos + 2 )
				out[ #out + 1 ] = { key, sub }
				pos = nextPos
			elseif v[ 1 ] == "}" then
				pos = pos + 1
			else
				out[ #out + 1 ] = { key, v[ 2 ] }
				pos = pos + 2
			end
		end
	end
	return out, pos
end

--------------------------------------------------------------------------------------------------------------
-- Value conversion (CSoundEmitterSystemBase::InitSoundInternalParameters)
--------------------------------------------------------------------------------------------------------------
local NAMED = {
	VOL_NORM = 1.0,
	PITCH_NORM = 100, PITCH_LOW = 95, PITCH_HIGH = 120,
	SNDLVL_NONE = 0, SNDLVL_NORM = 75, SNDLVL_IDLE = 60, SNDLVL_TALKING = 80, SNDLVL_STATIC = 66, SNDLVL_GUNFIRE = 140,
}

local function ToNumber( s )
	s = string.Trim( s )
	local n = NAMED[ string.upper( s ) ] or tonumber( s )
	if n then return n end
	local db = string.match( string.upper( s ), "^SNDLVL_(%d+)DB$" )
	if db then return tonumber( db ) end
	n = _G[ s ]
	return isnumber( n ) and n or nil
end

-- "95,105" -> { 95, 105 }, "0.8" -> 0.8
local function ToRange( s, default )
	local a, b = string.match( s, "^([^,]+),([^,]+)$" )
	if a then
		a, b = ToNumber( a ), ToNumber( b )
		if a and b then return { a, b } end
		return a or b or default
	end
	return ToNumber( s ) or default
end

local function ToChannel( s )
	local n = tonumber( s ) or _G[ string.upper( string.Trim( s ) ) ]
	return isnumber( n ) and n or CHAN_AUTO
end

local function AddWave( waves, w )
	if isstring( w ) and w ~= "" then waves[ #waves + 1 ] = w end
end

local function RegisterEntry( name, kv, regName )
	regName = regName or name
	local params = { name = regName, channel = CHAN_AUTO, volume = 1.0, level = 75, pitch = 100 }
	local waves = {}

	for _, pair in ipairs( kv ) do
		local key, value = string.lower( pair[ 1 ] ), pair[ 2 ]
		if key == "channel" and isstring( value ) then
			params.channel = ToChannel( value )
		elseif key == "volume" and isstring( value ) then
			params.volume = ToRange( value, 1.0 )
		elseif key == "pitch" and isstring( value ) then
			params.pitch = ToRange( value, 100 )
		elseif key == "soundlevel" and isstring( value ) then
			params.level = ToNumber( value ) or 75
		elseif key == "wave" then
			AddWave( waves, value )
		elseif key == "rndwave" and istable( value ) then
			for _, w in ipairs( value ) do
				if string.lower( w[ 1 ] ) == "wave" then AddWave( waves, w[ 2 ] ) end
			end
		end
	end

	if #waves == 0 then return false end

	local gendered = false
	for _, w in ipairs( waves ) do
		if string.find( w, "$gender", 1, true ) then gendered = true break end
	end

	-- GenderExpandString: only male / female expand. Uncommon actors (ceda, clown, ...) have no folders, so they use male.
	local function Expand( g )
		local out = {}
		for i, w in ipairs( waves ) do out[ i ] = string.Replace( w, "$gender", g ) end
		return #out == 1 and out[ 1 ] or out
	end

	params.sound = Expand( "male" )
	sound.Add( params )

	if gendered then
		local female = table.Copy( params )
		female.name = regName .. "#female"
		female.sound = Expand( "female" )
		sound.Add( female )
		Terror.GenderedSounds[ name ] = true
	end

	Terror.L4DSounds[ name ] = true
	if regName ~= name then Terror.SoundAliases[ name ] = regName end
	return true
end

--------------------------------------------------------------------------------------------------------------
-- Locate L4D2's copy of a script: mounted games have their own path IDs; mount.cfg mounts land in "GAME"
--------------------------------------------------------------------------------------------------------------
local function GetSearchPaths()
	local paths = {}
	local seen = {}
	local function Add( p ) if p and not seen[ p ] then seen[ p ] = true paths[ #paths + 1 ] = p end end

	for _, g in ipairs( engine.GetGames and engine.GetGames() or {} ) do
		if g.mounted and ( g.depot == 550 or g.folder == "left4dead2" ) then Add( g.folder ) end
	end
	Add( "left4dead2" )

	-- mount.cfg keys can also be used as path IDs
	local cfg = file.Read( "cfg/mount.cfg", "MOD" )
	if cfg then
		for key, path in string.gmatch( cfg, "\n%s*\"([^\"]+)\"%s*\"([^\"]+)\"" ) do
			if string.find( string.lower( path ), "left4dead2", 1, true ) then Add( key ) end
		end
	end

	Add( "GAME" )
	return paths
end

local function ReadL4D2Script( filename, marker, paths )
	for _, pathID in ipairs( paths ) do
		local ok, text = pcall( file.Read, filename, pathID )
		if ok and isstring( text ) and ( not marker or string.find( text, "\"" .. marker .. "\"", 1, true ) ) then
			return text
		end
	end
end

function Terror.LoadL4DSoundScripts()
	local paths = GetSearchPaths()
	local count = 0

	for _, script in ipairs( SCRIPTS ) do
		local text = ReadL4D2Script( script[ 1 ], script[ 2 ], paths )
		if text then
			local wanted, prefix
			if istable( script[ 3 ] ) then
				wanted = {}
				for _, n in ipairs( script[ 3 ] ) do wanted[ string.lower( n ) ] = true end
			elseif isstring( script[ 3 ] ) then
				prefix = string.lower( script[ 3 ] )
			end

			local entries = ParseBlock( Tokenize( text ), 1 )
			for _, entry in ipairs( entries ) do
				local name, kv = entry[ 1 ], entry[ 2 ]
				local lname = string.lower( name )
				if istable( kv ) and ( not wanted or wanted[ lname ] )
					and ( not prefix or string.sub( lname, 1, #prefix ) == prefix ) then
					-- HL2 already defines some of these (Zombie.Die, Zombie.Alert, Zombie.AttackMiss): never override
					-- them, register L4D2's version under an alias that Terror.EmitSound resolves
					local regName = name
					if Terror.SoundAliases[ name ] then
						regName = Terror.SoundAliases[ name ]
					elseif not Terror.L4DSounds[ name ] and sound.GetProperties( name ) then
						regName = ALIAS_PREFIX .. name
					end
					if RegisterEntry( name, kv, regName ) then count = count + 1 end
				end
			end
		end
	end

	return count
end

-- Read any L4D2 KeyValues script (one with several root keys) as an ordered list of { key, value } pairs
function Terror.ReadL4D2KeyValues( filename, marker )
	local text = ReadL4D2Script( filename, marker, GetSearchPaths() )
	return text and ParseBlock( Tokenize( text ), 1 ) or nil
end

function Terror.ReadL4D2Text( filename )
	return ReadL4D2Script( filename, nil, GetSearchPaths() )
end

local count = Terror.LoadL4DSoundScripts()
if count > 0 then
	MsgC( Color( 120, 200, 120 ), "[L4D Infected NextBot] registered ", count, " L4D2 sound scripts\n" )
else
	MsgC( Color( 255, 180, 80 ), "[L4D Infected NextBot] L4D2 sound scripts not found (is Left 4 Dead 2 mounted?), using fallback sounds\n" )
end
