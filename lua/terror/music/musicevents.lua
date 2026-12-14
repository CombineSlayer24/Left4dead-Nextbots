--------------------------------------------------------------------------------------------------------------
-- Drives the Music handlers that L4D2 calls from code GMod doesn't have:
--   * special infected spawn / death  (CTerrorPlayer::OnSpawn -> Music::On<Class>Spawn, BossKilledMusic)
--   * mission start / leaving the start area  (CTerrorPlayer::OnSpawn, OnLeavingCheckpoint)
--   * end saferoom  (changelevel.cpp PlayTransitionMusic -> Music::OnEnterCheckpoint)
--   * l4d_music_event, an admin command that fires any Terror.Music handler (testing, map scripts)
-- Server only, loaded after music.lua.
--------------------------------------------------------------------------------------------------------------
local M = Terror and Terror.Music
if not M or not M.Get then return end

local IsValid, CurTime, string = IsValid, CurTime, string

local cvStartRadius = CreateConVar( "l4d_music_start_area_radius", "400", 0,
	"First spawn on a map plays the mission start music; walking this far from the spawn point plays the leaving-safety music. 0 = off" )
local cvSaferoom = CreateConVar( "l4d_music_saferoom", "1", 0,
	"Play the saferoom (Event.SafeRoom) music inside trigger_changelevel volumes and Terror.Music.AddCheckpointVolume boxes" )
local cvSpecials = CreateConVar( "l4d_music_specials", "1", 0,
	"Detect special infected (L4D2 models, class names or ent.L4DSpecialClass) for their spawn / alert music" )

--------------------------------------------------------------------------------------------------------------
-- Special infected
--------------------------------------------------------------------------------------------------------------
local MODEL_CLASS = {
	boomer = "Boomer", boomette = "Boomer", smoker = "Smoker", hunter = "Hunter",
	jockey = "Jockey", spitter = "Spitter", charger = "Charger",
}
local WITCH_MODELS = { witch = true, witch_bride = true }
local CLASS_NAMES = { "boomer", "smoker", "hunter", "jockey", "spitter", "charger" }
-- HL2 classes that share an SI name
local CLASS_EXCLUDE = { npc_hunter = true }

local function IsCreature( ent )
	return ent:IsPlayer() or ent:IsNPC() or ( ent.IsNextBot ~= nil and ent:IsNextBot() )
end

local function ModelName( ent )
	local mdl = string.lower( ent:GetModel() or "" )
	local name = mdl:match( "^models/infected/([%w_]+)%.mdl$" )
	if not name then return end
	return ( name:gsub( "_l4d1$", "" ) )
end

-- "Boomer".."Charger", "Witch", or nil
function M.ClassifySpecial( ent )
	if not IsValid( ent ) or not IsCreature( ent ) then return end

	local explicit = ent.L4DSpecialClass
	if ( explicit == nil or explicit == "" ) and ent.GetNWString then
		explicit = ent:GetNWString( "L4DSpecialClass", "" )
	end
	if explicit ~= nil and explicit ~= "" then
		local c = string.lower( explicit )
		if c == "witch" then return "Witch" end
		if MODEL_CLASS[ c ] then return MODEL_CLASS[ c ] end
	end

	local name = ModelName( ent )
	if name then
		if WITCH_MODELS[ name ] then return "Witch" end
		if MODEL_CLASS[ name ] then return MODEL_CLASS[ name ] end
	end

	if ent:IsPlayer() then return end
	local cls = string.lower( ent:GetClass() or "" )
	if CLASS_EXCLUDE[ cls ] or cls:find( "combine", 1, true ) then return end
	for _, n in ipairs( CLASS_NAMES ) do
		if cls:find( n, 1, true ) then return MODEL_CLASS[ n ] end
	end
	if cls:find( "witch", 1, true ) then return "Witch" end
end

local tracked = setmetatable( {}, { __mode = "k" } )

local function Untrack( ent )
	local class = tracked[ ent ]
	if not class then return end
	tracked[ ent ] = nil
	if class == "Witch" then
		M.RemoveWitch( ent )
	else
		M.UnregisterSpecial( ent )
		if M.IsEnabled() then M.OnBossDefeated( nil, class ) end
	end
end

function M.TrackSpecial( ent )
	if not cvSpecials:GetBool() or not IsValid( ent ) then return end
	local class = M.ClassifySpecial( ent )
	if tracked[ ent ] == class then return end
	if tracked[ ent ] then Untrack( ent ) end
	if not class then return end
	if ent.Alive and not ent:Alive() then return end

	tracked[ ent ] = class
	if class == "Witch" then
		M.AddWitch( ent )
		return
	end
	M.RegisterSpecial( ent, class )
	-- ZombieManager spawning an SI -> Music::On<Class>Spawn for every survivor
	if M.IsEnabled() then M[ "On" .. class .. "Spawn" ]( nil ) end
end

hook.Add( "OnEntityCreated", "Terror.Music.Specials", function( ent )
	if not cvSpecials:GetBool() or not IsValid( ent ) or not IsCreature( ent ) then return end
	-- model and keyvalues are set after creation
	timer.Simple( 0, function() M.TrackSpecial( ent ) end )
end )

hook.Add( "PlayerSpawn", "Terror.Music.Specials", function( ply )
	Untrack( ply )
	-- player models are applied by the gamemode during spawn
	timer.Simple( 0, function() M.TrackSpecial( ply ) end )
end )

hook.Add( "OnNPCKilled", "Terror.Music.Specials", Untrack )
hook.Add( "PlayerDeath", "Terror.Music.Specials", Untrack )
hook.Add( "EntityRemoved", "Terror.Music.Specials", Untrack )

--------------------------------------------------------------------------------------------------------------
-- Checkpoints
--------------------------------------------------------------------------------------------------------------
local mapVolumes, luaVolumes = {}, {}
local playerState = setmetatable( {}, { __mode = "k" } )

-- Brush bounds are fixed, so trigger_changelevel volumes are cached once per map
local function CacheMapVolumes()
	mapVolumes = {}
	for _, ent in ipairs( ents.FindByClass( "trigger_changelevel" ) ) do
		if IsValid( ent ) then
			local mins, maxs = ent:WorldSpaceAABB()
			mapVolumes[ #mapVolumes + 1 ] = { mins, maxs }
		end
	end
end

-- For maps / gamemodes without trigger_changelevel: an end saferoom box
function M.AddCheckpointVolume( mins, maxs )
	luaVolumes[ #luaVolumes + 1 ] = {
		Vector( math.min( mins.x, maxs.x ), math.min( mins.y, maxs.y ), math.min( mins.z, maxs.z ) ),
		Vector( math.max( mins.x, maxs.x ), math.max( mins.y, maxs.y ), math.max( mins.z, maxs.z ) ),
	}
end

function M.ClearCheckpointVolumes() luaVolumes = {} end

local function InVolumes( list, pos )
	for _, v in ipairs( list ) do
		local a, b = v[ 1 ], v[ 2 ]
		if pos.x >= a.x and pos.x <= b.x and pos.y >= a.y and pos.y <= b.y and pos.z >= a.z and pos.z <= b.z then
			return true
		end
	end
	return false
end

function M.IsInCheckpointVolume( ply )
	local pos = ply:WorldSpaceCenter()
	return InVolumes( mapVolumes, pos ) or InVolumes( luaVolumes, pos )
end

local function State( ply )
	local st = playerState[ ply ]
	if not st then
		st = {}
		playerState[ ply ] = st
	end
	return st
end

-- CTerrorPlayer::OnSpawn: mission start music once per map ("2 x spawn hackery": m_missionStartMusicPlayed)
hook.Add( "PlayerSpawn", "Terror.Music.Checkpoints", function( ply )
	timer.Simple( 0, function()
		if not IsValid( ply ) or not ply:Alive() or not M.IsEnabled() then return end
		local st = State( ply )
		st.inSafe = false
		if st.missionStartPlayed or cvStartRadius:GetFloat() <= 0 or M.World.survival then return end
		st.missionStartPlayed = true
		st.startPos = ply:GetPos()
		M.OnMissionStart( ply )
	end )
end )

local nextCheck = 0
hook.Add( "Think", "Terror.Music.Checkpoints", function()
	local now = CurTime()
	if now < nextCheck then return end
	nextCheck = now + 0.5
	if not M.IsEnabled() then return end

	local radius = cvStartRadius:GetFloat()
	local saferoom = cvSaferoom:GetBool() and ( #mapVolumes > 0 or #luaVolumes > 0 )

	for _, ply in ipairs( player.GetAll() ) do
		local st = playerState[ ply ]
		if st and ply:Alive() then
			-- CTerrorPlayer::OnLeavingCheckpoint
			if st.startPos and radius > 0 and ply:GetPos():DistToSqr( st.startPos ) > radius * radius then
				st.startPos = nil
				M.OnLeaveMissionStartArea( ply )
			end

			if saferoom then
				local inside = M.IsInCheckpointVolume( ply )
				if inside ~= ( st.inSafe or false ) then
					st.inSafe = inside
					if inside then
						M.OnEnterCheckpoint( ply )
					else
						M.Stop( ply, "Event.SafeRoom", 2.0 )
						M.Reset( ply )
					end
				end
			end
		end
	end
end )

hook.Add( "InitPostEntity", "Terror.Music.Checkpoints", CacheMapVolumes )
hook.Add( "PostCleanupMap", "Terror.Music.Checkpoints", function()
	CacheMapVolumes()
	playerState = setmetatable( {}, { __mode = "k" } )
end )
CacheMapVolumes()

--------------------------------------------------------------------------------------------------------------
-- l4d_music_event <Handler> [all] [args...]
--------------------------------------------------------------------------------------------------------------
local function ParseArg( s )
	if s == "true" then return true end
	if s == "false" then return false end
	return tonumber( s ) or s
end

-- Per-player handlers only; OnTankSpawned / OnTankKilled / OnTankInPlay take the Tank, not a player
local function IsPlayerHandler( name )
	if type( M[ name ] ) ~= "function" or name:find( "^OnTank" ) then return false end
	return name:find( "^On" ) ~= nil or name == "PlayInOut" or name == "PlayMomentOfSilence"
end

concommand.Add( "l4d_music_event", function( ply, _, args )
	if IsValid( ply ) and not ply:IsAdmin() then return end
	local name = args[ 1 ]
	if not name or not IsPlayerHandler( name ) then
		print( "l4d_music_event <Handler> [all] [args...]  e.g. l4d_music_event OnEnterCheckpoint, OnPounced, OnLedgeHangTwoHands" )
		return
	end

	local first, target = 2, IsValid( ply ) and ply or nil
	if args[ 2 ] == "all" then first, target = 3, nil end
	local extra = {}
	for i = first, #args do extra[ #extra + 1 ] = ParseArg( args[ i ] ) end
	M[ name ]( target, unpack( extra ) )
end, function( cmd, argStr )
	local out, partial = {}, string.lower( string.Trim( argStr or "" ) )
	for k in pairs( M ) do
		if IsPlayerHandler( k ) and string.lower( k ):find( partial, 1, true ) == 1 then
			out[ #out + 1 ] = cmd .. " " .. k
		end
	end
	table.sort( out )
	return out
end )
