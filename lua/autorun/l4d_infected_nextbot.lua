-- L4D Infected NextBot loader
-- Lua layout mirrors the Source SDK:
--   lua/nextbot/                      <- game/server/NextBot
--   lua/terror/                       <- game/server/terror
--   lua/terror/zombiebot/infected/    <- game/server/terror/zombiebot/infected

-- L4D2 sound scripts must be registered on both realms
if SERVER then AddCSLuaFile( "terror/terrorsounds.lua" ) end
include( "terror/terrorsounds.lua" )

local MODEL_POOL = "terror/zombiebot/infected/infectedmodels.lua"
local MODEL_PANEL = "terror/cl_infectedmodelpanel.lua"

if SERVER then
	AddCSLuaFile( MODEL_POOL )
	AddCSLuaFile( MODEL_PANEL )
end

if CLIENT then
	include( MODEL_POOL )
	include( MODEL_PANEL )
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
	"terror/zombiebot/zombiebotlocomotion.lua",
	"terror/terrornavclimb.lua",
	"terror/zombiebot/zombiebotvision.lua",
	"terror/zombiebot/zombiebotintention.lua",
	"terror/zombiebot/infected/infected.lua",
	MODEL_POOL,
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
