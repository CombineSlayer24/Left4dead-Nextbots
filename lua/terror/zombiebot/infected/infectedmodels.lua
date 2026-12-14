-- Common Infected model pools. Filenames aren't an animation test.

Terror = Terror or {}
Terror.InfectedModels = Terror.InfectedModels or {}

local Models = Terror.InfectedModels
local IsValid = IsValid
local ipairs = ipairs
local pairs = pairs
local math_Rand = math.Rand
local string_lower = string.lower
local string_Trim = string.Trim

Models.MaxPoolSize = 128
Models.MaxPathLength = 256

local REQUIRED_ACTIVITIES = {
	"ACT_TERROR_IDLE_NEUTRAL",
	"ACT_TERROR_WALK_NEUTRAL",
	"ACT_TERROR_RUN_INTENSE",
	"ACT_TERROR_ATTACK_CONTINUOUSLY",
	"ACT_TERROR_SIT_FROM_STAND",
	"ACT_TERROR_LIE_FROM_STAND",
	"ACT_TERROR_CLIMB_24_FROM_STAND",
}
local requiredSet = {}
for _, activity in ipairs( REQUIRED_ACTIVITIES ) do requiredSet[ activity ] = true end

function Models.NormalizePath( path )
	if not isstring( path ) then return nil end

	path = string_lower( string_Trim( path ):gsub( "\\", "/" ) )

	if #path > Models.MaxPathLength or path:find( "[%z\1-\31\127]" )
		or path:find( "..", 1, true ) or not path:find( "^models/" )
		or not path:find( "%.mdl$" ) then return nil end

	return path

end

-- 100 takes priority. Otherwise these are weights, not independent dice rolls.
function Models.BuildChoices( rows )
	local choices, guaranteed = {}, {}
	local total = 0

	for _, row in ipairs( rows ) do
		if row.weight == 100 then
			guaranteed[ #guaranteed + 1 ] = row
		elseif row.weight > 0 then
			choices[ #choices + 1 ] = row
			total = total + row.weight
		end

	end

	if #guaranteed > 0 then return guaranteed, #guaranteed * 100 end

	return choices, total

end

function Models.Pick( choices, total )
	if #choices == 0 then return nil end

	local roll = math_Rand( 0, total )
	for _, row in ipairs( choices ) do
		roll = roll - row.weight
		if roll <= 0 then return row.model end

	end

	return choices[ #choices ].model

end

if CLIENT then return end

local file_Find = file.Find
local file_Read = file.Read
local util_IsValidModel = util.IsValidModel
local SysTime = SysTime
local NET_REQUEST = "l4d_infected_modelpool_request"
local NET_POOL = "l4d_infected_modelpool_data"
local NET_SAVE = "l4d_infected_modelpool_save"
local NET_CATALOG = "l4d_infected_modelpool_catalog"
local POOL_FILE = "l4d_infected_nextbot/modelpool.json"
local TEMP_FILE = "l4d_infected_nextbot/modelpool_pending.json"
local BACKUP_FILE = "l4d_infected_nextbot/modelpool_backup.json"
local SCAN_HOOK = "L4DInfected_ModelScan"
local BATCH_SIZE = 48

for _, name in ipairs( { NET_REQUEST, NET_POOL, NET_SAVE, NET_CATALOG } ) do
	util.AddNetworkString( name )
end

local z_forcezombiemodel = CreateConVar( "z_forcezombiemodel", "0", FCVAR_ARCHIVE, "Use z_forcezombiemodelname instead of the infected model pool" )
local z_forcezombiemodelname = CreateConVar( "z_forcezombiemodelname", "common_male01", FCVAR_ARCHIVE, "Infected model base name or full models/...mdl path" )
local z_spawn_uncommon = CreateConVar( "z_spawn_uncommon", "0", FCVAR_ARCHIVE, "Allow uncommon infected in the automatic model pool" )

local validationCache, metadataCache = {}, {}
local automatic, pool, choices, total, revision = true, {}, {}, 0, 1
local defaultCommon, defaultUncommon
local catalog, scan = nil, nil
local catalogInspected = 0
local watchers, requestTimes = {}, {}

local function ReadUInt( data, pos )
	local a, b, c, d = data:byte( pos, pos + 3 )
	return a + b * 256 + c * 65536 + d * 16777216

end

-- SDK studio.h: read activity names and $includemodels before loading any geometry.
local function ReadAnimationMetadata( path, visiting, depth )
	if metadataCache[ path ] ~= nil then return metadataCache[ path ] end
	if visiting[ path ] or depth >= 32 then return false end

	local stream = file.Open( path, "rb", "GAME" )
	if not stream then metadataCache[ path ] = false return false end

	local header = stream:Read( 352 )
	if not header or #header < 352 or header:sub( 1, 4 ) ~= "IDST"
		or ( ReadUInt( header, 5 ) ~= 48 and ReadUInt( header, 5 ) ~= 49 ) then
		stream:Close()
		metadataCache[ path ] = false
		return false
	end

	local count, offset = ReadUInt( header, 189 ), ReadUInt( header, 193 )
	local includes, includeOffset = ReadUInt( header, 337 ), ReadUInt( header, 341 )
	local size = stream:Size()
	if count > 16384 or includes > 64 or ( count > 0 and offset < 352 ) or ( includes > 0 and includeOffset < 352 )
		or offset + count * 212 > size or includeOffset + includes * 8 > size then
		stream:Close()
		metadataCache[ path ] = false
		return false
	end

	visiting[ path ] = true
	local info = { bodyParts = ReadUInt( header, 233 ), activities = {}, complete = true }
	local function ReadName( pos )
		if pos < 0 or pos >= size then return nil end

		stream:Seek( pos )
		local text = stream:Read( math.min( 256, size - pos ) )
		return text and text:match( "^([^%z]*)%z" )

	end

	for seq = 0, count - 1 do
		local base = offset + seq * 212
		stream:Seek( base + 8 )
		local bytes = stream:Read( 4 )
		local nameOffset = bytes and #bytes == 4 and ReadUInt( bytes, 1 )
		if not nameOffset then info.complete = false break end

		if nameOffset > 0 then
			local name = ReadName( base + nameOffset )
			if not name then info.complete = false break end
			name = string.upper( name )
			if requiredSet[ name ] then info.activities[ name ] = true end
		end
	end

	for i = 0, includes - 1 do
		local base = includeOffset + i * 8
		stream:Seek( base + 4 )
		local bytes = stream:Read( 4 )
		local nameOffset = bytes and #bytes == 4 and ReadUInt( bytes, 1 )
		local name = nameOffset and ReadName( base + nameOffset )
		if name and not name:find( "^models/" ) then name = "models/" .. name end
		local includedPath = Models.NormalizePath( name )
		local included = includedPath and ReadAnimationMetadata( includedPath, visiting, depth + 1 )

		if not included or not included.complete then
			info.complete = false
		else
			for activity in pairs( included.activities ) do info.activities[ activity ] = true end
		end
	end

	stream:Close()
	visiting[ path ] = nil
	metadataCache[ path ] = info
	return info

end

-- Validation only reads MDL headers. SetModel/PrecacheModel would put the model in the networked
-- precache table and make every client load it and its textures; that waits until one actually spawns.
local function CheckModel( path )
	local cached = validationCache[ path ]
	if cached then return cached.valid, cached.reason end

	local valid, reason = false, "model is not installed or cannot be loaded"

	if file.Exists( path, "GAME" ) then
		local metadata = ReadAnimationMetadata( path, {}, 0 )
		if not metadata or not metadata.complete then
			reason = "unsupported or unreadable model (needs an L4D-era v48/v49 model)"
			validationCache[ path ] = { valid = false, reason = reason }
			return false, reason
		end

		if metadata.bodyParts == 0 then
			validationCache[ path ] = { valid = false, reason = "model has no body parts" }
			return false, "model has no body parts"
		end

		for _, activity in ipairs( REQUIRED_ACTIVITIES ) do
			if not metadata.activities[ activity ] then
				reason = "missing " .. activity
				validationCache[ path ] = { valid = false, reason = reason }
				return false, reason
			end
		end

		if util_IsValidModel( path ) then valid, reason = true, nil end
	end

	validationCache[ path ] = { valid = valid, reason = reason }
	return valid, reason

end

function Terror.IsInfectedModel( path )
	path = Models.NormalizePath( path )
	if not path then return false end

	return CheckModel( path )

end

local function BuildAutomaticLists( paths )
	defaultCommon, defaultUncommon = {}, {}
	local patterns = { "ceda", "riot", "clown", "mud", "roadcrew", "jimmy", "fallen" }

	for _, path in ipairs( paths ) do
		local uncommon = false
		for _, pattern in ipairs( patterns ) do
			if path:find( pattern, 1, true ) then uncommon = true break end

		end

		local list = uncommon and defaultUncommon or defaultCommon
		list[ #list + 1 ] = path
	end

end

local function BuildDefaults()
	local paths, dirs, head = {}, { "models/infected" }, 1

	while head <= #dirs do
		local dir = dirs[ head ]
		head = head + 1
		local files, folders = file_Find( dir .. "/*", "GAME" )

		for _, name in ipairs( folders ) do dirs[ #dirs + 1 ] = dir .. "/" .. name end
		for _, name in ipairs( files ) do
			local path = Models.NormalizePath( dir .. "/" .. name )
			if path and CheckModel( path ) then paths[ #paths + 1 ] = path end

		end

	end

	metadataCache = {}
	BuildAutomaticLists( paths )

end

local warnedForcedModel

local function ForcedModelName()
	local name = string_lower( string_Trim( z_forcezombiemodelname:GetString() ):gsub( "\\", "/" ) )
	local forced = name:find( "^models/" ) and name or "models/infected/" .. name
	if not forced:lower():find( "%.mdl$" ) then forced = forced .. ".mdl" end
	return name, Models.NormalizePath( forced )
end

function Terror.SelectInfectedModel()
	if z_forcezombiemodel:GetBool() then
		local name, forced = ForcedModelName()

		if forced and CheckModel( forced ) then return forced end

		if warnedForcedModel ~= name then
			warnedForcedModel = name
			ErrorNoHalt( "[L4D Infected] Invalid forced infected model: " .. name .. ". Using the model pool.\n" )
		end
	end

	if not automatic then return Models.Pick( choices, total ) end

	if not defaultCommon then BuildDefaults() end
	if not defaultCommon then return nil end

	local list = defaultCommon
	if z_spawn_uncommon:GetBool() and #defaultUncommon > 0
		and ( #list == 0 or math_Rand( 0, 1 ) < 0.15 ) then list = defaultUncommon end
	if #list == 0 then list = defaultUncommon end
	if #list == 0 then return nil end

	return list[ math.random( #list ) ]

end

-- Map load warm-up: find/validate the spawnable models and read their footstep data now, instead of
-- stalling the first infected spawn on the models/infected scan and file reads. No precaching: clients
-- load a model's textures only once an infected using it spawns.
local function WarmUp()
	local began = SysTime()
	local models, seen = {}, {}
	local function Add( path )
		if path and not seen[ path ] then seen[ path ] = true models[ #models + 1 ] = path end
	end

	if automatic then
		if not defaultCommon then BuildDefaults() end
		for _, path in ipairs( defaultCommon or {} ) do Add( path ) end
		for _, path in ipairs( defaultUncommon or {} ) do Add( path ) end
	else
		for _, row in ipairs( pool ) do
			if CheckModel( row.model ) then Add( row.model ) end
		end
	end

	if z_forcezombiemodel:GetBool() then
		local _, forced = ForcedModelName()
		if forced and CheckModel( forced ) then Add( forced ) end
	end

	if Terror.ZombieBot and Terror.ZombieBot.PrecacheFootsteps then
		Terror.ZombieBot.PrecacheFootsteps( models )
	end

	MsgC( Color( 120, 200, 120 ), string.format( "[L4D Infected NextBot] prepared %d infected models (%.2fs)\n", #models, SysTime() - began ) )
end

local warmedUp = false
local function WarmUpOnce()
	if warmedUp then return end
	warmedUp = true
	WarmUp()
end

hook.Add( "InitPostEntity", "L4DInfected_WarmUp", WarmUpOnce )
-- another addon's InitPostEntity hook can return early and skip ours; also covers a Lua refresh mid-map
timer.Simple( 0, WarmUpOnce )

local function ValidatePool( rows )
	if not istable( rows ) or #rows == 0 or #rows > Models.MaxPoolSize then
		return nil, "Choose between 1 and " .. Models.MaxPoolSize .. " models."
	end

	local result, seen = {}, {}
	for key in pairs( rows ) do
		if not isnumber( key ) or key % 1 ~= 0 or key < 1 or key > #rows then
			return nil, "The model pool must be a list."
		end
	end

	for _, row in ipairs( rows ) do
		local path = istable( row ) and Models.NormalizePath( row.model )
		if not path then return nil, "Invalid model path." end
		if seen[ path ] then return nil, "Duplicate model: " .. path end

		local weight = row.weight
		if not isnumber( weight ) or weight ~= weight or weight < 0 or weight > 100 or weight % 1 ~= 0 then
			return nil, "Spawn chances must be whole numbers from 0 to 100."
		end

		local valid, reason = CheckModel( path )
		if not valid then return nil, path .. ": " .. reason end

		seen[ path ] = true
		result[ #result + 1 ] = { model = path, weight = weight }
	end

	local eligible = Models.BuildChoices( result )
	if #eligible == 0 then return nil, "Enable at least one model (chance above zero)." end

	return result

end

local function SavePool( useAutomatic, rows )
	local encoded = util.TableToJSON( { version = 1, automatic = useAutomatic, models = rows }, true )
	if not encoded then return false, "Could not encode the model pool." end

	file.CreateDir( "l4d_infected_nextbot" )
	if not file.Write( TEMP_FILE, encoded ) or file_Read( TEMP_FILE, "DATA" ) ~= encoded then
		file.Delete( TEMP_FILE )
		return false, "Could not write the model pool."
	end

	local hadFile = file.Exists( POOL_FILE, "DATA" )
	if hadFile then
		file.Delete( BACKUP_FILE )
		if not file.Rename( POOL_FILE, BACKUP_FILE ) then
			file.Delete( TEMP_FILE )
			return false, "Could not back up the previous model pool."
		end
	end

	if not file.Rename( TEMP_FILE, POOL_FILE ) then
		if hadFile and not file.Rename( BACKUP_FILE, POOL_FILE ) then
			ErrorNoHalt( "[L4D Infected] Could not restore modelpool.json; previous pool is in modelpool_backup.json.\n" )
		end
		file.Delete( TEMP_FILE )
		return false, "Could not replace the model pool."
	end

	file.Delete( BACKUP_FILE )
	return true

end

if not file.Exists( POOL_FILE, "DATA" ) and file.Exists( BACKUP_FILE, "DATA" ) then
	if not file.Rename( BACKUP_FILE, POOL_FILE ) then
		ErrorNoHalt( "[L4D Infected] Could not recover the saved model pool.\n" )
	end
end

if file.Exists( POOL_FILE, "DATA" ) then
	local text = file_Read( POOL_FILE, "DATA" )
	local data = text and #text <= 65536 and util.JSONToTable( text )
	local err = "invalid model pool file"

	if istable( data ) and data.version == 1 and isbool( data.automatic ) then
		if data.automatic then
			err = nil
		else
			pool, err = ValidatePool( data.models )
			if pool then automatic = false choices, total = Models.BuildChoices( pool ) end
		end
	end

	if err then
		pool = {}
		ErrorNoHalt( "[L4D Infected] " .. err .. "; using automatic models. Saved file left untouched.\n" )
	end
end

local function SendPool( ply, ok, message )
	net.Start( NET_POOL )
	net.WriteBool( ok )
	net.WriteString( message or "" )
	net.WriteUInt( revision, 32 )

	if ok then
		net.WriteBool( automatic )
		net.WriteUInt( #pool, 8 )
		for _, row in ipairs( pool ) do
			net.WriteString( row.model )
			net.WriteUInt( row.weight, 7 )
		end
	end

	net.Send( ply )

end

local function SendCatalog( ply, paths, reset, done, inspected )
	net.Start( NET_CATALOG )
	net.WriteBool( reset )
	net.WriteBool( done )
	net.WriteUInt( inspected, 32 )
	net.WriteUInt( #paths, 6 )
	for _, path in ipairs( paths ) do net.WriteString( path ) end
	net.Send( ply )

end

local function FlushScan( done )
	local pending = scan.pending
	for ply in pairs( watchers ) do
		if IsValid( ply ) and ply:IsAdmin() then
			SendCatalog( ply, pending, false, done, scan.inspected )
		else
			watchers[ ply ] = nil
		end
	end

	scan.pending = {}
	scan.nextSend = SysTime() + 0.25

end

local function StartScan()
	validationCache, metadataCache = {}, {}
	catalog = {}
	scan = {
		dirs = { "models" }, seen = { models = true }, dirHead = 1,
		files = {}, fileHead = 1, inspected = 0, pending = {}, nextSend = 0,
	}

	hook.Add( "Think", SCAN_HOOK, function()
		local started, processed, directories = SysTime(), 0, 0

		-- Header reads are cheap, IsValidModel loads aren't. Stop after one of those per tick.
		while SysTime() - started < 0.003 and processed < 64 do
			local path = scan.files[ scan.fileHead ]

			if path then
				scan.fileHead = scan.fileHead + 1
				scan.inspected = scan.inspected + 1
				processed = processed + 1

				if CheckModel( path ) then
					catalog[ #catalog + 1 ] = path
					scan.pending[ #scan.pending + 1 ] = path
					if #scan.pending == BATCH_SIZE then FlushScan( false ) end
					break
				end

			elseif scan.dirHead <= #scan.dirs then
				if directories == 4 then break end
				directories = directories + 1
				local dir = scan.dirs[ scan.dirHead ]
				scan.dirHead = scan.dirHead + 1
				local files, folders = file_Find( dir .. "/*", "GAME" )
				scan.files, scan.fileHead = {}, 1

				for _, name in ipairs( folders ) do
					local subdir = dir .. "/" .. name
					if not scan.seen[ subdir ] then
						scan.seen[ subdir ] = true
						scan.dirs[ #scan.dirs + 1 ] = subdir
					end
				end
				for _, name in ipairs( files ) do
					local model = Models.NormalizePath( dir .. "/" .. name )
					if model then scan.files[ #scan.files + 1 ] = model end
				end

			else
				BuildAutomaticLists( catalog )
				catalogInspected = scan.inspected
				metadataCache = {}
				FlushScan( true )
				scan = nil
				watchers = {}
				hook.Remove( "Think", SCAN_HOOK )
				return
			end

		end

		if SysTime() >= scan.nextSend then FlushScan( false ) end

	end )

	return true

end

local function PermitRequest( ply, kind, delay )
	if not IsValid( ply ) then return false end
	if not ply:IsAdmin() then SendPool( ply, false, "Only admins can edit infected model pools." ) return false end

	local times = requestTimes[ ply ] or {}
	requestTimes[ ply ] = times
	if ( times[ kind ] or 0 ) > CurTime() then SendPool( ply, false, "Please wait before trying again." ) return false end

	times[ kind ] = CurTime() + delay
	return true

end

net.Receive( NET_REQUEST, function( len, ply )
	if not PermitRequest( ply, "request", 1 ) then return end
	if len > 8 then SendPool( ply, false, "Invalid model list request." ) return end

	local rescan = net.ReadBool()
	if rescan and not PermitRequest( ply, "rescan", 5 ) then return end

	if not scan and ( not catalog or rescan ) then
		local ok, err = StartScan()
		if not ok then SendPool( ply, false, err ) return end
	end

	SendPool( ply, true )
	SendCatalog( ply, {}, true, false, scan and scan.inspected or catalogInspected )
	for first = 1, #catalog, BATCH_SIZE do
		local batch = {}
		for i = first, math.min( first + BATCH_SIZE - 1, #catalog ) do batch[ #batch + 1 ] = catalog[ i ] end
		SendCatalog( ply, batch, false, false, scan and scan.inspected or catalogInspected )
	end

	if scan then
		watchers[ ply ] = true
	else
		SendCatalog( ply, {}, false, true, catalogInspected )
	end

end )

net.Receive( NET_SAVE, function( len, ply )
	if not PermitRequest( ply, "save", 1 ) then return end
	if len < 41 then SendPool( ply, false, "Incomplete model pool message." ) return end
	if len > 300000 then SendPool( ply, false, "Model pool message is too large." ) return end
	if net.ReadUInt( 32 ) ~= revision then SendPool( ply, false, "The pool changed. Reload it before saving." ) return end

	local useAutomatic, count = net.ReadBool(), net.ReadUInt( 8 )
	if count > Models.MaxPoolSize or ( useAutomatic and count ~= 0 ) then
		SendPool( ply, false, "Invalid model pool size." )
		return
	end

	local rows = {}
	for i = 1, count do rows[ i ] = { model = net.ReadString(), weight = net.ReadUInt( 7 ) } end

	if not useAutomatic then
		local err
		rows, err = ValidatePool( rows )
		if not rows then SendPool( ply, false, err ) return end
	end

	local ok, err = SavePool( useAutomatic, rows )
	if not ok then SendPool( ply, false, err ) return end

	automatic, pool = useAutomatic, rows
	choices, total = Models.BuildChoices( pool )
	revision = ( revision + 1 ) % 4294967296
	WarmUp()
	SendPool( ply, true, useAutomatic and "Automatic models enabled." or "Model pool saved." )

end )

hook.Add( "PlayerDisconnected", "L4DInfected_ModelPool", function( ply )
	watchers[ ply ], requestTimes[ ply ] = nil, nil
end )
