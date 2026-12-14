--------------------------------------------------------------------------------------------------------------
-- Port of game/shared/terror/sharedmusic.cpp/.h
-- Shared enums, net message names, ConVars and the music cue table (scripts/game_sounds_music*.txt) used by both
-- the server CMusic (music.lua) and the client music master (cl_musicmaster.lua / cl_music.lua).
--------------------------------------------------------------------------------------------------------------
Terror = Terror or {}
Terror.Music = Terror.Music or {}
local M = Terror.Music

-- MusicCmdType
M.MUSIC_PLAY = 0
M.MUSIC_PLAYPOS = 1
M.MUSIC_STOP = 2
M.MUSIC_STOPTRACK = 3
M.MUSIC_CMD = 4

-- MusicPriorityType
M.LOW = 1
M.MEDIUM = 2
M.HIGH = 3
M.CRITICAL = 4
M.PRIORITY = { LOW = 1, MEDIUM = 2, HIGH = 3, CRITICAL = 4 }

-- CheckpointType
M.NOT_IN_CHECKPOINT = 0
M.START_CHECKPOINT = 1
M.MID_CHECKPOINT = 2
M.FINALE_CHECKPOINT = 3
M.SURVIVAL = 4

M.MUSIC_COMBAT_MOB_RULES_CLIP = "Event.ZombatMobbed"
M.MUSIC_COMBAT_MOB_RULES_TRACK = "zombatMobbed"
M.MUSIC_AMBIENT_TRACK = "ambient"

M.NET_CMD = "TerrorMusicCmd"
M.NET_STATE = "TerrorMusicState"

-- networked Music state (nv_* members), in wire order
M.STATE_FIELDS = {
	"CIDamageDuck", "CIDamageMob", "zombatMusic", "zombatMusic2", "zombatMusic3",
	"inCheckpoint", "ambientVolume", "witchRage", "adrenaline",
}

if SERVER then
	util.AddNetworkString( M.NET_CMD )
	util.AddNetworkString( M.NET_STATE )
end

local SHARED = FCVAR_ARCHIVE + FCVAR_REPLICATED + FCVAR_NOTIFY
M.cvEnable = CreateConVar( "l4d_music_enable", "1", SHARED, "Enable the Left 4 Dead 2 dynamic music system" )
M.cvManager = CreateConVar( "music_manager", "1", FCVAR_REPLICATED, "Turns music manager on and off" )
M.cvMission = CreateConVar( "l4d_music_mission", "Mall", SHARED,
	"Campaign music set: a campaign name (e.g. Dead Center, The Passing) or a raw L4D2 cue suffix" )

local CAMPAIGN_SETS = {
	deadcenter = "Mall",
	darkcarnival = "Fairgrounds",
	swampfever = "Plankcountry",
	hardrain = "Milltown",
	theparish = "BigEasy",
	thesacrifice = "Sacrifice",
	nomercy = "NoMercy",
	deadair = "Airport",
	bloodharvest = "Farm",
	deathtoll = "SmallTown",
	crashcourse = "Garage",
	thelaststand = "Lighthouse",
	thepassing = "DeadLight",
	coldstream = "coldstream",
}

local function ReadMusicSet()
	local raw = string.Trim( M.cvMission:GetString() )
	local key = string.lower( raw ):gsub( "[%s_%-]", "" )
	return raw ~= "" and raw or "Mall", key
end

function M.GetMissionSuffix()
	if M.World and M.World.survival then return "Survival" end
	local raw, key = ReadMusicSet()
	return CAMPAIGN_SETS[ key ] or raw
end

function M.GetZombatSuffix()
	if M.World and M.World.survival then return "Survival" end
	local raw, key = ReadMusicSet()
	if key == "thepassing" then return "ThePassing" end
	return CAMPAIGN_SETS[ key ] or raw
end

function M.IsEnabled()
	return M.cvEnable:GetBool() and M.cvManager:GetBool()
end

--------------------------------------------------------------------------------------------------------------
-- Helpers shared by both realms
--------------------------------------------------------------------------------------------------------------

-- V_stristr
function M.stristr( haystack, needle )
	if not haystack or not needle or haystack == "" or needle == "" then return false end
	return string.find( string.lower( haystack ), string.lower( needle ), 1, true ) ~= nil
end

-- ReadInterval: "a, b" -> { a, b }, "a" -> { a, a }
function M.ReadInterval( s )
	s = tostring( s or "" )
	local a, b = string.match( s, "^%s*([^,]+),%s*([^,]+)%s*$" )
	if a then
		return { tonumber( a ) or 0, tonumber( b ) or 0 }
	end
	local n = tonumber( s ) or 0
	return { n, n }
end

function M.RandomInterval( iv )
	if not iv then return 0 end
	if iv[ 1 ] == iv[ 2 ] then return iv[ 1 ] end
	return iv[ 1 ] + math.random() * ( iv[ 2 ] - iv[ 1 ] )
end

--------------------------------------------------------------------------------------------------------------
-- Music cue table: name -> cue. sound.Add drops "GameData", which the music master needs, so parse it here.
--------------------------------------------------------------------------------------------------------------
local SCRIPTS = {
	{ "scripts/game_sounds_music.txt", "Event.Tank" },
	{ "scripts/game_sounds_music_dlc1.txt", "Event.MissionStart_DeadLight" },
	{ "scripts/game_sounds_music_dlc2.txt", "Event.MissionStart_Sacrifice" },
	{ "scripts/game_sounds_music_dlc3.txt", "Event.MissionStart_coldstream" },
	{ "scripts/game_sounds_music_lighthouse.txt", "Event.MissionStart_Lighthouse" },
	{ "scripts/game_sounds_music_waterfront.txt", "Event.MissionStart_Waterfront" },
}

local NAMED = { VOL_NORM = 1.0, PITCH_NORM = 100, PITCH_LOW = 95, PITCH_HIGH = 120, SNDLVL_NONE = 0, SNDLVL_NORM = 75 }

local function ToNumber( s )
	s = string.Trim( s )
	local n = NAMED[ string.upper( s ) ] or tonumber( s )
	if n then return n end
	local db = string.match( string.upper( s ), "^SNDLVL_(%d+)DB$" )
	return db and tonumber( db ) or nil
end

local function ToRange( s, default )
	local a, b = string.match( s, "^([^,]+),([^,]+)$" )
	if a then
		a, b = ToNumber( a ), ToNumber( b )
		if a and b then return { a, b } end
		return a or b or default
	end
	return ToNumber( s ) or default
end

local function ParseCue( name, kv )
	local cue = { name = name, waves = {}, volume = 1.0, pitch = 100, level = 0 }
	local gd

	for _, pair in ipairs( kv ) do
		local key, value = string.lower( pair[ 1 ] ), pair[ 2 ]
		if isstring( value ) then
			if key == "volume" then cue.volume = ToRange( value, 1.0 )
			elseif key == "pitch" then cue.pitch = ToRange( value, 100 )
			elseif key == "soundlevel" then cue.level = ToNumber( value ) or 0
			elseif key == "wave" and value ~= "" then cue.waves[ #cue.waves + 1 ] = value
			end
		elseif istable( value ) then
			if key == "rndwave" then
				for _, w in ipairs( value ) do
					if string.lower( w[ 1 ] ) == "wave" and isstring( w[ 2 ] ) and w[ 2 ] ~= "" then
						cue.waves[ #cue.waves + 1 ] = w[ 2 ]
					end
				end
			elseif key == "gamedata" then
				gd = {}
				for _, w in ipairs( value ) do
					-- KeyValues::GetString returns the first match
					local k = string.lower( w[ 1 ] )
					if isstring( w[ 2 ] ) and gd[ k ] == nil then gd[ k ] = w[ 2 ] end
				end
			end
		end
	end

	if #cue.waves == 0 then return nil end

	cue.hasGameData = gd ~= nil
	gd = gd or {}
	cue.gameData = gd
	cue.track = gd.musictrack
	cue.priority = M.PRIORITY[ string.upper( string.Trim( gd.musicpriority or "" ) ) ] or M.LOW

	local p = gd.musicparameters or ""
	cue.afterDeath = M.stristr( p, "AFTER_DEATH" )
	cue.afterMissionEnd = M.stristr( p, "AFTER_MISSION_END" )

	local mm = gd.musicmaster or ""
	cue.playToEnd = M.stristr( mm, "PLAY_TO_END" )
	cue.playSplit = M.stristr( mm, "PLAY_SPLIT" )
	cue.dontDisengage = M.stristr( mm, "DONT_DISENGAGE" )
	cue.dontEngage = M.stristr( mm, "DONT_ENGAGE" )

	cue.fadeOut = tonumber( gd.musicfadeout or "" ) or 0
	cue.delayInterval = M.ReadInterval( gd.musicdelaytime or "0.0" )
	cue.tagDelayInterval = M.ReadInterval( gd.musictagdelay or "0.0" )
	cue.tagIndex = math.floor( tonumber( gd.musictagindex or "" ) or -1 )
	cue.tagDelayMult = math.floor( tonumber( gd.musictagdelaymult or "" ) or 1 )
	cue.tagTrack = ( gd.musictagtrack and gd.musictagtrack ~= "" ) and gd.musictagtrack or nil
	cue.autoQueue = gd.musicautoqueue or ""
	cue.duckList = gd.musicducktracklist or ""
	cue.stopList = gd.musicstoptracklist or ""
	cue.blockList = gd.musicblocktracklist or ""

	-- MusicMasterClip::GetTagsFromParams
	local tags = {}
	if gd.musicmastertags then
		for t in string.gmatch( gd.musicmastertags, "[^,%s]+" ) do
			local n = tonumber( t )
			if n then tags[ #tags + 1 ] = n end
		end
	end
	cue.tags = tags
	cue.divTags = tonumber( gd.musicmasterdivtags or "" )

	return cue
end

M.Cues = M.Cues or {}
M.CueCount = M.CueCount or 0

function M.LoadCues()
	if not Terror.ReadL4D2KeyValues then return 0 end
	local cues, count, order = {}, 0, {}
	for i, s in ipairs( SCRIPTS ) do
		local ok, entries = pcall( Terror.ReadL4D2KeyValues, s[ 1 ], s[ 2 ] )
		if ok and istable( entries ) then
			for _, e in ipairs( entries ) do
				local name = e[ 1 ]
				-- the sound emitter keeps the first definition of a duplicated name
				if isstring( name ) and istable( e[ 2 ] ) and not cues[ name ] then
					local okc, cue = pcall( ParseCue, name, e[ 2 ] )
					if okc and cue then
						count = count + 1
						cues[ name ] = cue
						local lower = string.lower( name )
						if lower ~= name and not cues[ lower ] then cues[ lower ] = cue end
						-- CDirectorMusicBanks only scans game_sounds_music.txt
						if i == 1 then order[ #order + 1 ] = name end
					end
				end
			end
		end
	end
	M.Cues = cues
	M.CueCount = count
	M.CueOrder = order
	return count
end

-- Script names are case-insensitive in the sound emitter
function M.GetCue( name )
	if not name then return nil end
	return M.Cues[ name ] or M.Cues[ string.lower( name ) ]
end

M.LoadCues()

-- Register the cues on the client too, so other code can EmitSound them by name
if CLIENT and sound and sound.Add then
	for name, cue in pairs( M.Cues ) do
		if name == cue.name and not ( sound.GetProperties and sound.GetProperties( name ) ) then
			sound.Add( { name = name, channel = CHAN_STATIC, volume = cue.volume, level = cue.level, pitch = cue.pitch,
				sound = #cue.waves == 1 and cue.waves[ 1 ] or cue.waves } )
		end
	end
end
