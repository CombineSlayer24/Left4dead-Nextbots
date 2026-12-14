-- L4D Infected NextBot loader
-- Lua layout mirrors the Source SDK:
--   lua/nextbot/                      <- game/server/NextBot
--   lua/terror/                       <- game/server/terror
--   lua/terror/zombiebot/infected/    <- game/server/terror/zombiebot/infected

-- L4D2 sound scripts must be registered on both realms
if SERVER then AddCSLuaFile( "terror/terrorsounds.lua" ) end
include( "terror/terrorsounds.lua" )

-- player movement vs infected collision rules must match on both realms (prediction)
if SERVER then AddCSLuaFile( "terror/terrorplayercollision.lua" ) end
include( "terror/terrorplayercollision.lua" )

-- music enums, cvars and cue table (sharedmusic)
if SERVER then AddCSLuaFile( "terror/music/sharedmusic.lua" ) end
include( "terror/music/sharedmusic.lua" )

-- Tank cvars, models and player animation / movement / HUD hooks
if SERVER then AddCSLuaFile( "terror/tank/tankshared.lua" ) end
include( "terror/tank/tankshared.lua" )

local SURVIVOR_SHARED = {
	"terror/survivorbot/survivorcharacters.lua",
	"terror/survivorbot/survivorstate.lua",
	"terror/survivorbot/survivoranims.lua",
	"terror/survivorbot/survivorweapons.lua",
	"terror/survivorbot/survivormelee.lua",
	"terror/survivorbot/survivorthrowables.lua",
	"terror/survivorbot/survivoritems.lua",
	"terror/survivorbot/survivormounted.lua",
	"terror/survivorbot/survivorledge.lua",
	"terror/survivorbot/survivortakeover_shared.lua",
}
for _, path in ipairs( SURVIVOR_SHARED ) do
	if SERVER then AddCSLuaFile( path ) end
	local ok, err = pcall( include, path )
	if not ok then ErrorNoHalt( "[L4D Infected NextBot] failed to load " .. path .. ": " .. tostring( err ) .. "\n" ) end
end

-- infected team roster (HUD team display, teammate glows)
if SERVER then AddCSLuaFile( "terror/terrorinfectedteam.lua" ) end
include( "terror/terrorinfectedteam.lua" )

-- infected color correction + survivor glows (needs tankshared's NW2 vars)
if SERVER then AddCSLuaFile( "terror/terrorinfectedvision.lua" ) end
include( "terror/terrorinfectedvision.lua" )

local MODEL_POOL = "terror/zombiebot/infected/infectedmodels.lua"
local MODEL_PANEL = "terror/cl_infectedmodelpanel.lua"
local INFECTED_HUD = "terror/hud/cl_infectedhud.lua"

if SERVER then
	AddCSLuaFile( MODEL_POOL )
	AddCSLuaFile( MODEL_PANEL )
	AddCSLuaFile( INFECTED_HUD )
	AddCSLuaFile( "terror/music/cl_musicmaster.lua" )
	AddCSLuaFile( "terror/music/cl_music.lua" )
end

if CLIENT then
	include( MODEL_POOL )
	include( MODEL_PANEL )
	include( INFECTED_HUD )
	include( "terror/music/cl_musicmaster.lua" )
	include( "terror/music/cl_music.lua" )
	return
end

NB = NB or {}
Terror = Terror or {}
Terror.ZombieBot = Terror.ZombieBot or {}
Terror.Actions = Terror.Actions or {}

local CORE = {
	"nextbot/nextbotutil.lua",
	"nextbot/nextbotbehavior.lua",
	"nextbot/path/nextbotchasepath.lua",
	"terror/terrorutil.lua",
	"terror/zombiebot/zombiebotactivityflags.lua",
	"terror/zombiebot/zombiebotbody.lua",
	"terror/zombiebot/zombiebotfootsteps.lua",
	"terror/zombiebot/zombiebotlocomotion.lua",
	"terror/terrornavclimb.lua",
	"terror/zombiebot/zombiebotvision.lua",
	"terror/zombiebot/zombiebotintention.lua",
	"terror/zombiebot/infected/infected.lua",
	"terror/music/music.lua",
	"terror/music/musicevents.lua",
	MODEL_POOL,
	-- the Tank (game/server/terror/zombieplayerbot/tank)
	"terror/tank/tankabilities.lua",
	"terror/tank/tankbrain.lua",
	"terror/tank/tank.lua",
	"terror/tank/tanksounds.lua",
	"terror/tank/tankbot.lua",
	"terror/survivorbot/survivorresponses.lua",
	"terror/survivorbot/survivorvocalizer.lua",
	"terror/survivorbot/survivorinteractions.lua",
	"terror/survivorbot/survivorbot.lua",
	-- SDK SurvivorBot subsystems layered on the brain's extension points
	"terror/survivorbot/survivorteam.lua",
	"terror/survivorbot/survivorcombat.lua",
	"terror/survivorbot/survivorlegs.lua",
	"terror/survivorbot/survivorbehaviors.lua",
	"terror/survivorbot/survivorcampaign.lua",
	"terror/survivorbot/survivortakeover.lua",
}

-- Actions used as base classes must be loaded first
local ACTIONS_FIRST = {
	"infectedchangeposture.lua",
	"infectedstandingactivity.lua",
	"infectedexecaction.lua",
}

local ACTION_DIR = "terror/zombiebot/infected/"

local function SafeInclude( path )
	local ok, err = pcall( include, path )
	if not ok then
		ErrorNoHalt( "[L4D Infected NextBot] failed to load " .. path .. ": " .. tostring( err ) .. "\n" )
	end
end

for _, f in ipairs( CORE ) do SafeInclude( f ) end

local loaded = { [ "infected.lua" ] = true, [ "infectedmodels.lua" ] = true }
for _, f in ipairs( ACTIONS_FIRST ) do
	if file.Exists( ACTION_DIR .. f, "LUA" ) then
		SafeInclude( ACTION_DIR .. f )
	end
	loaded[ f ] = true
end

local files = file.Find( ACTION_DIR .. "*.lua", "LUA" ) or {}
table.sort( files )
for _, f in ipairs( files ) do
	if not loaded[ f ] then
		SafeInclude( ACTION_DIR .. f )
		loaded[ f ] = true
	end
end

MsgC( Color( 120, 200, 120 ), "[L4D Infected NextBot] loaded ", table.Count( Terror.Actions ), " infected actions\n" )
