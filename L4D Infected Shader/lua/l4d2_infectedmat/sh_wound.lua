local IsValid = IsValid
local tonumber = tonumber
local istable = istable
local ipairs = ipairs
local pairs = pairs
local CurTime = CurTime
local bit_band = bit.band
local math_abs = math.abs
local math_floor = math.floor
local math_random = math.random
local math_sqrt = math.sqrt
local math_huge = math.huge
local math_AngleDifference = math.AngleDifference
local string_lower = string.lower
local string_find = string.find
local string_sub = string.sub
local string_gmatch = string.gmatch
local file_Read = file.Read
local file_Exists = file.Exists
local hook_Add = hook.Add

L4D2InfectedMat = L4D2InfectedMat || {}

local Wound = {}
L4D2InfectedMat.Wound = Wound

local NW_WOUND1 = "l4d2im_wound1"
local NW_WOUND2 = "l4d2im_wound2"
local NW_TIME = "l4d2im_woundtime"
local NW_FORCE = "l4d2im_limbforce"

Wound.NW_WOUND1 = NW_WOUND1
Wound.NW_WOUND2 = NW_WOUND2
Wound.NW_TIME = NW_TIME
Wound.NW_FORCE = NW_FORCE

-- Damage types from terrorshared.cpp
local TYPE_GUNSHOT = 1
local TYPE_EXPLOSION = 2
local TYPE_DISMEMBER = 4
local TYPE_SLASH = 8
local TYPE_BLUNT = 16
local TYPE_CHAINSAW = 32
local TYPE_DECAPITATE = 64
local TYPE_HEADSHOT = 128

local TYPE_NAMES = {
	gunshot = TYPE_GUNSHOT, explosion = TYPE_EXPLOSION, dismember = TYPE_DISMEMBER, slash = TYPE_SLASH,
	blunt = TYPE_BLUNT, chainsaw = TYPE_CHAINSAW, decapitate = TYPE_DECAPITATE, headshot = TYPE_HEADSHOT,
}

Wound.TYPE_GUNSHOT = TYPE_GUNSHOT
Wound.TYPE_EXPLOSION = TYPE_EXPLOSION
Wound.TYPE_DISMEMBER = TYPE_DISMEMBER
Wound.TYPE_SLASH = TYPE_SLASH
Wound.TYPE_BLUNT = TYPE_BLUNT
Wound.TYPE_CHAINSAW = TYPE_CHAINSAW
Wound.TYPE_DECAPITATE = TYPE_DECAPITATE
Wound.TYPE_HEADSHOT = TYPE_HEADSHOT

local MAX_CUTOUTS = 50
local MAX_PARTICLE_EFFECTS = 8

---- KeyValues ----
-- Just enough of a KeyValues reader for the damagecutout scripts. Keys are lowercased and the first one wins, like the engine

local function ConditionPasses( cond )
	
	local name = cond:match( "%$(%w+)" )

	if !name then return true end

	name = name:upper()
	
	local pass = name == "WIN32" || name == "WINDOWS" || name == "PC"

	if string_find( cond, "!", 1, true ) then pass = !pass end

	return pass

end

local function Tokenize( text )
	local toks, kinds = {}, {}
	local i, n = 1, #text

	while i <= n do
		local c = string_sub( text, i, i )

		if c == " " || c == "\t" || c == "\r" || c == "\n" then

			i = i + 1

		elseif c == "/" && string_sub( text, i + 1, i + 1 ) == "/" then

			local e = string_find( text, "\n", i, true )
			i = e && e + 1 || n + 1

		elseif c == "{" || c == "}" then

			toks[ #toks + 1 ] = c
			kinds[ #kinds + 1 ] = c
			i = i + 1

		elseif c == "\"" then

			local e = string_find( text, "\"", i + 1, true ) || n + 1
			toks[ #toks + 1 ] = string_sub( text, i + 1, e - 1 )
			kinds[ #kinds + 1 ] = "s"
			i = e + 1

		elseif c == "[" then

			local e = string_find( text, "]", i, true ) || n
			toks[ #toks + 1 ] = string_sub( text, i + 1, e - 1 )
			kinds[ #kinds + 1 ] = "c"
			i = e + 1

		else

			local e = i

			while e <= n do
				local d = string_sub( text, e, e )

				if d == " " || d == "\t" || d == "\r" || d == "\n" || d == "\"" || d == "{" || d == "}" then break end

				e = e + 1
			end

			toks[ #toks + 1 ] = string_sub( text, i, e - 1 )
			kinds[ #kinds + 1 ] = "s"
			i = e

		end

	end

	return toks, kinds

end

local function ParseBlock( toks, kinds, pos )
	local block = {}

	while pos <= #toks do
		local kind = kinds[ pos ]

		if kind == "}" then return block, pos + 1 end

		if kind != "s" then

			pos = pos + 1

		else

			local key = string_lower( toks[ pos ] )
			local value
			pos = pos + 1

			if kinds[ pos ] == "{" then

				value, pos = ParseBlock( toks, kinds, pos + 1 )

			elseif kinds[ pos ] == "s" then

				value = toks[ pos ]
				pos = pos + 1

			end

			local pass = true

			if kinds[ pos ] == "c" then

				pass = ConditionPasses( toks[ pos ] )
				pos = pos + 1

			end

			if pass && value != nil && block[ key ] == nil then block[ key ] = value end

		end

	end

	return block, pos

end

function Wound.ParseKeyValues( text )
	
	local toks, kinds = Tokenize( text )
	local root = ParseBlock( toks, kinds, 1 )

	return root

end

---- Cutout data ----
local function ParseVec( s )
	
	if !s then return end

	local out = {}

	for num in string_gmatch( s, "%S+" ) do out[ #out + 1 ] = tonumber( num ) end

	if !out[ 1 ] || !out[ 2 ] || !out[ 3 ] then return end

	return out

end

local function Normalize( v )
	
	local len = math_sqrt( v[ 1 ] * v[ 1 ] + v[ 2 ] * v[ 2 ] + v[ 3 ] * v[ 3 ] )

	if len < 1e-6 then return { 0, 0, 0 } end

	return { v[ 1 ] / len, v[ 2 ] / len, v[ 3 ] / len }

end

local function Cross( a, b )
	
	return { a[ 2 ] * b[ 3 ] - a[ 3 ] * b[ 2 ], a[ 3 ] * b[ 1 ] - a[ 1 ] * b[ 3 ], a[ 1 ] * b[ 2 ] - a[ 2 ] * b[ 1 ] }

end

-- Same basis as CShaderAPIDx8::SetCutoutDecalData. w = rows * ( p - center ), the cutout lives inside |w| < 1
local function ParseEllipsoid( kv )
	
	if !istable( kv ) then return end

	local center, scale = ParseVec( kv.center ), ParseVec( kv.scale )
	local lookAt, up = ParseVec( kv.lookat ), ParseVec( kv.up )

	if !center || !scale || !lookAt || !up then return end
	if scale[ 1 ] == 0 || scale[ 2 ] == 0 || scale[ 3 ] == 0 then return end

	lookAt = Normalize( lookAt )
	up = Normalize( up )

	local side = Cross( lookAt, up )
	up = Cross( side, lookAt )

	return {
		center = center,
		rows = {
			{ side[ 1 ] / scale[ 1 ], side[ 2 ] / scale[ 1 ], side[ 3 ] / scale[ 1 ] },
			{ -up[ 1 ] / scale[ 2 ], -up[ 2 ] / scale[ 2 ], -up[ 3 ] / scale[ 2 ] },
			{ lookAt[ 1 ] / scale[ 3 ], lookAt[ 2 ] / scale[ 3 ], lookAt[ 3 ] / scale[ 3 ] },
		},
	}

end

-- Wound space position of a model space point
function Wound.ToWoundSpace( ell, x, y, z )
	
	local c, r = ell.center, ell.rows
	x, y, z = x - c[ 1 ], y - c[ 2 ], z - c[ 3 ]

	return r[ 1 ][ 1 ] * x + r[ 1 ][ 2 ] * y + r[ 1 ][ 3 ] * z,
		r[ 2 ][ 1 ] * x + r[ 2 ][ 2 ] * y + r[ 2 ][ 3 ] * z,
		r[ 3 ][ 1 ] * x + r[ 3 ][ 2 ] * y + r[ 3 ][ 3 ] * z

end

local function ParseFlags( s )
	
	local flags = 0

	for name in string_gmatch( string_lower( s ), "%S+" ) do flags = flags + ( TYPE_NAMES[ name ] || 0 ) end

	return flags

end

local function ParseCutouts( text )
	
	local root = Wound.ParseKeyValues( text )
	local list = root.damagecutoutdata

	if !istable( list ) then
		
		for _, v in pairs( root ) do
			
			if istable( v ) then list = v break end
		
		end

	end

	if !istable( list ) then return end

	local entries, halfBody, byName = {}, {}, {}

	for i = 1, MAX_CUTOUTS do
		local kv = list[ "damagecutout" .. i ]

		if istable( kv ) && kv.model && kv.hitboxes && kv.exclusionlist && kv.type && kv.fatal then
			
			local primary = ParseEllipsoid( kv.primary )

			if primary then

				local index = #entries
				local flags = ParseFlags( kv.type )
				local hitBoxes = {}

				for num in string_gmatch( kv.hitboxes, "%S+" ) do hitBoxes[ #hitBoxes + 1 ] = tonumber( num ) || -1 end

				local gibs = {}

				for name in string_gmatch( kv.gibs || "", "%S+" ) do gibs[ #gibs + 1 ] = "models/infected/limbs/" .. string_lower( name ) .. ".mdl" end

				local exclusions = {}

				for name in string_gmatch( string_lower( kv.exclusionlist ), "%S+" ) do exclusions[ #exclusions + 1 ] = name end

				-- "name chance name chance ...", at most MAX_PARTICLE_EFFECTS - 1 of them like ParseStringToEffectArray
				local particles, particleTotal = {}, 0
				local toks = {}

				for tok in string_gmatch( kv.particleeffect || "", "%S+" ) do toks[ #toks + 1 ] = tok end

				for t = 1, #toks - 1, 2 do
					
					if #particles >= MAX_PARTICLE_EFFECTS - 1 then break end

					local chance = math_floor( tonumber( toks[ t + 1 ] ) || 0 )

					particles[ #particles + 1 ] = { name = toks[ t ], chance = chance }
					particleTotal = particleTotal + chance
				end

				local attach = kv.particleattach

				local secondary = ParseEllipsoid( kv.secondary )
				local name = string_lower( kv.model )

				local entry = {
					index = index,
					name = name,
					model = "models/infected/" .. name .. ".mdl",
					hitBoxes = hitBoxes,
					type = flags,
					fatal = ( tonumber( kv.fatal ) || 0 ) != 0,
					back = ( tonumber( kv.back ) || 0 ) != 0,
					gibs = gibs,
					particles = particles,
					particleTotal = particleTotal,
					particleAttach = ( attach && attach != "" ) && attach || nil,
					particleHitbox = math_floor( tonumber( kv.particleattachhitbox ) || -1 ),
					exclusionNames = exclusions,
					primary = primary,
					secondary = secondary,
					cutouts = secondary && 2 || 1,
				}

				entries[ index + 1 ] = entry

				if !byName[ name ] then byName[ name ] = index end

				if bit_band( flags, TYPE_EXPLOSION ) != 0 then halfBody[ #halfBody + 1 ] = index end

			end

		end

	end

	if #entries == 0 then return end

	for _, entry in ipairs( entries ) do
		local set = {}

		for _, name in ipairs( entry.exclusionNames ) do
			local idx = byName[ name ]

			if idx then set[ idx ] = true end

		end

		entry.exclusions = set
	end

	return { entries = entries, halfBody = halfBody }

end

Wound.ParseCutouts = ParseCutouts

local fileCache = {}
local modelCache = {}

local function LoadFile( path )
	
	local cached = fileCache[ path ]

	if cached != nil then return cached || nil end

	local text = file_Read( path, "GAME" )
	local data = text && ParseCutouts( text )

	if data then data.file = path end

	fileCache[ path ] = data || false

	return data

end

-- Which damagecutout script a model uses. Mirrors the L4D2 gender/uncommon checks
function Wound.GetDataFile( model )
	
	if !model then return end

	local m = string_lower( model )

	if !string_find( m, "infected/", 1, true ) || !string_find( m, "common", 1, true ) then return end
	if string_find( m, "common_infected_w_", 1, true ) || string_find( m, "/limbs/", 1, true ) then return end
	if string_find( m, "jimmy", 1, true ) || string_find( m, "patient", 1, true ) then return end

	local suffix = ""

	if string_find( m, "ceda", 1, true ) then

		suffix = "_ceda"

	elseif string_find( m, "riot", 1, true ) then

		suffix = "_laughriot"

	elseif string_find( m, "female", 1, true ) then

		suffix = "_female"

	end

	if string_find( m, "l4d1", 1, true ) && ( suffix == "" || suffix == "_female" ) then
		
		local l4d1 = "scripts/damagecutout" .. suffix .. "_l4d1.txt"

		if file_Exists( l4d1, "GAME" ) then return l4d1 end

	end

	return "scripts/damagecutout" .. suffix .. ".txt"

end

function Wound.GetData( model )
	
	if !model then return end

	local cached = modelCache[ model ]

	if cached != nil then return cached || nil end

	local path = Wound.GetDataFile( model )
	local data = path && LoadFile( path )

	modelCache[ model ] = data || false

	return data

end

---- Network packing ----
-- serial * 64 + index + 1, 0 = no wound. The serial lets clients tell a fresh wound from one they already gibbed
function Wound.Pack( serial, index )
	
	return serial * 64 + index + 1

end

function Wound.Unpack( packed )
	
	if !packed || packed <= 0 then return -1, 0 end

	return packed % 64 - 1, math_floor( packed / 64 )

end

function Wound.GetPacked( ent )
	
	return ent:GetNW2Int( NW_WOUND1, 0 ), ent:GetNW2Int( NW_WOUND2, 0 )

end

function Wound.GetRequested( ent )
	
	local a, b = Wound.GetPacked( ent )

	return ( Wound.Unpack( a ) ), ( Wound.Unpack( b ) )

end

---- Server ----
if SERVER then

	local cvarEnabled = CreateConVar( "l4d2_infectedmat_wounds", "1", FCVAR_ARCHIVE, "Let damage cut wounds into L4D2 common infected", 0, 1 )
	local cvarMinDamage = CreateConVar( "l4d2_infectedmat_wound_min_damage", "20", FCVAR_ARCHIVE, "Bullet damage needed for a wound. Buckshot always counts", 0 )
	local cvarRagdolls = CreateConVar( "l4d2_infectedmat_wound_ragdolls", "1", FCVAR_ARCHIVE, "Shooting common infected ragdolls can wound them too", 0, 1 )

	local serial = 0

	local function NextSerial()
		
		serial = serial % 1000000 + 1

		return serial

	end

	function Wound.SetLimbForce( ent, force )
		
		ent:SetNW2Vector( NW_FORCE, force )

	end

	-- Same rules as Infected::RequestWound. -1 clears both
	function Wound.Request( ent, index )
		
		if !IsValid( ent ) then return false end

		if index < 0 then

			ent:SetNW2Int( NW_WOUND1, 0 )
			ent:SetNW2Int( NW_WOUND2, 0 )

			return true
		end

		local data = Wound.GetData( ent:GetModel() )
		local entry = data && data.entries[ index + 1 ]

		if !entry then return false end

		local w1, w2 = Wound.GetRequested( ent )

		if w1 == index || w2 == index || w2 >= 0 then return false end

		local packed = Wound.Pack( NextSerial(), index )

		if #entry.hitBoxes == 0 then

			ent:SetNW2Int( NW_WOUND1, packed )
			ent:SetNW2Int( NW_WOUND2, 0 )

		elseif w1 < 0 then

			ent:SetNW2Int( NW_WOUND1, packed )

		else

			local first = data.entries[ w1 + 1 ]

			if !first || first.cutouts >= 2 || entry.cutouts >= 2 || first.exclusions[ index ] then return false end

			ent:SetNW2Int( NW_WOUND2, packed )

		end

		ent:SetNW2Float( NW_TIME, CurTime() )

		return true

	end

	local function HitBoxMatches( entry, hitBox )
		
		if hitBox == -1 then return true end

		for _, hb in ipairs( entry.hitBoxes ) do
			
			if hb >= 0 && hb == hitBox then return true end
		
		end

		return false

	end

	local function RequestRandom( ent, list )
		
		while #list > 0 do
			local pick = math_random( #list )

			if Wound.Request( ent, list[ pick ] ) then return true end

			table.remove( list, pick )
		end

		return false

	end

	function Wound.CheckBullet( ent, hitBox, fatal )
		
		local data = Wound.GetData( ent:GetModel() )

		if !data || hitBox == nil || hitBox < 0 then return false end

		local w1, w2 = Wound.GetRequested( ent )

		if w1 >= 0 && w2 >= 0 then return false end

		local matches = {}

		for _, entry in ipairs( data.entries ) do
			
			if #matches >= 8 then break end

			if ( fatal || !entry.fatal ) && bit_band( entry.type, TYPE_GUNSHOT ) != 0 && HitBoxMatches( entry, hitBox ) then

				matches[ #matches + 1 ] = entry.index
			end

		end

		return RequestRandom( ent, matches )

	end

	function Wound.CheckMelee( ent, hitBox, slash, back )
		
		local data = Wound.GetData( ent:GetModel() )

		if !data || hitBox == nil then return false end

		local w1, w2 = Wound.GetRequested( ent )

		if w1 >= 0 && w2 >= 0 then return false end

		local first = w1 >= 0 && data.entries[ w1 + 1 ]
		local mask = slash && bit.bor( TYPE_SLASH, TYPE_DISMEMBER ) || TYPE_BLUNT
		local matches = {}

		for _, entry in ipairs( data.entries ) do
			
			if #matches >= 8 then break end

			local isSlash = bit_band( entry.type, TYPE_SLASH ) != 0

			if bit_band( entry.type, mask ) != 0 && HitBoxMatches( entry, hitBox ) then

				if !isSlash || ( entry.back == back && !( first && bit_band( first.type, TYPE_SLASH ) != 0 ) ) then
					
					matches[ #matches + 1 ] = entry.index
				end

			end

		end

		return RequestRandom( ent, matches )

	end

	function Wound.CheckCustom( ent, typeMask, hitBox )
		
		local data = Wound.GetData( ent:GetModel() )

		if !data then return false end

		local matches = {}

		for _, entry in ipairs( data.entries ) do
			
			if #matches >= 8 then break end

			if bit_band( entry.type, typeMask ) != 0 && HitBoxMatches( entry, hitBox || -1 ) then matches[ #matches + 1 ] = entry.index end

		end

		return RequestRandom( ent, matches )

	end

	function Wound.HalfBody( ent )
		
		local data = Wound.GetData( ent:GetModel() )

		if !data || #data.halfBody == 0 then return false end

		local list = {}

		for i, idx in ipairs( data.halfBody ) do list[ i ] = idx end

		return RequestRandom( ent, list )

	end

	-- Closest hitbox to a world position, for damage that didn't come with a trace
	function Wound.HitBoxFromPos( ent, pos )
		
		local count = ent:GetHitBoxCount( 0 ) || 0
		local best, bestDist = nil, math_huge

		for hb = 0, count - 1 do
			local bone = ent:GetHitBoxBone( hb, 0 )
			local mins, maxs = ent:GetHitBoxBounds( hb, 0 )
			local matrix = bone && ent:GetBoneMatrix( bone )

			if matrix && mins then
				
				local lp = WorldToLocal( pos, angle_zero, matrix:GetTranslation(), matrix:GetAngles() )
				local dx = math.max( mins.x - lp.x, 0, lp.x - maxs.x )
				local dy = math.max( mins.y - lp.y, 0, lp.y - maxs.y )
				local dz = math.max( mins.z - lp.z, 0, lp.z - maxs.z )
				local dist = dx * dx + dy * dy + dz * dz

				if dist < bestDist then best, bestDist = hb, dist end

			end

		end

		return best

	end

	local function RandomUp( lo, hi )
		
		return Vector( 0, 0, math.Rand( lo, hi ) )

	end

	-- Infected::TraceAttack, trimmed to the damage GMod hands us
	-- hitBox can be nil, rawDamage is the damage before any headshot scaling
	function Wound.HandleDamage( ent, dmginfo, hitBox, hitGroup, rawDamage )
		
		if !cvarEnabled:GetBool() || !IsValid( ent ) then return false end
		if !Wound.GetData( ent:GetModel() ) then return false end

		local dmgType = dmginfo:GetDamageType()
		local force = dmginfo:GetDamageForce()
		local fatal = dmginfo:GetDamage() >= ent:Health()
		local headshot = hitGroup == HITGROUP_HEAD

		if hitBox == nil then hitBox = Wound.HitBoxFromPos( ent, dmginfo:GetDamagePosition() ) end

		local slash = bit_band( dmgType, DMG_SLASH ) != 0
		local club = bit_band( dmgType, DMG_CLUB ) != 0

		if fatal && headshot && slash then
			
			Wound.SetLimbForce( ent, force * 0.05 + RandomUp( 400, 500 ) )

			if Wound.CheckCustom( ent, TYPE_DECAPITATE, -1 ) then return true end

		end

		if fatal && bit_band( dmgType, bit.bor( DMG_BLAST, DMG_ALWAYSGIB ) ) != 0 then
			
			Wound.SetLimbForce( ent, force * 0.1 )

			return Wound.HalfBody( ent )

		end

		Wound.SetLimbForce( ent, force * 10 )

		if slash || club then
			
			local attacker = dmginfo:GetAttacker()
			local back = IsValid( attacker ) && math_abs( math_AngleDifference( attacker:GetAngles().y, ent:GetAngles().y ) ) < 90

			if club then Wound.SetLimbForce( ent, force * 10 + RandomUp( 300, 300 ) ) end

			return Wound.CheckMelee( ent, hitBox, slash, back )

		end

		if bit_band( dmgType, bit.bor( DMG_BULLET, DMG_BUCKSHOT ) ) != 0 then
			
			local buckshot = bit_band( dmgType, DMG_BUCKSHOT ) != 0

			if !buckshot && ( rawDamage || dmginfo:GetDamage() ) < cvarMinDamage:GetFloat() then return false end

			return Wound.CheckBullet( ent, hitBox, fatal || headshot )

		end

		return false

	end

	-- Corpses keep their wounds
	hook_Add( "CreateEntityRagdoll", "L4D2InfectedMat_WoundRagdoll", function( owner, ragdoll )
		
		if !IsValid( owner ) || !IsValid( ragdoll ) then return end

		local a, b = Wound.GetPacked( owner )

		if a == 0 && b == 0 then return end

		ragdoll:SetNW2Vector( NW_FORCE, owner:GetNW2Vector( NW_FORCE, vector_origin ) )
		ragdoll:SetNW2Float( NW_TIME, owner:GetNW2Float( NW_TIME, 0 ) )
		ragdoll:SetNW2Int( NW_WOUND1, a )
		ragdoll:SetNW2Int( NW_WOUND2, b )

	end )

	-- Shooting dead commons. NextBots call HandleDamage themselves
	hook_Add( "EntityTakeDamage", "L4D2InfectedMat_WoundRagdoll", function( ent, dmginfo )
		
		if !cvarRagdolls:GetBool() || !IsValid( ent ) || ent:GetClass() != "prop_ragdoll" then return end

		local data = Wound.GetData( ent:GetModel() )

		if !data then return end

		local hitBox = Wound.HitBoxFromPos( ent, dmginfo:GetDamagePosition() )
		local hitGroup = hitBox && ent:GetHitBoxHitGroup( hitBox, 0 )

		Wound.HandleDamage( ent, dmginfo, hitBox, hitGroup, dmginfo:GetDamage() )

	end )

	-- l4d2_infectedmat_wound <index | -1 | random>, on whatever you're looking at
	concommand.Add( "l4d2_infectedmat_wound", function( ply, _, args )
		
		if IsValid( ply ) && !ply:IsAdmin() then return end

		local ent = IsValid( ply ) && ply:GetEyeTrace().Entity

		if !IsValid( ent ) then return end

		local data = Wound.GetData( ent:GetModel() )

		if !data then
			
			ply:PrintMessage( HUD_PRINTCONSOLE, "[L4D2 InfectedMat] No damage cutout data for " .. tostring( ent:GetModel() ) )
			return

		end

		Wound.SetLimbForce( ent, ply:GetAimVector() * 300 + Vector( 0, 0, 200 ) )

		local arg = args[ 1 ] || "random"

		if arg == "random" then

			local list = {}

			for i, entry in ipairs( data.entries ) do list[ i ] = entry.index end

			if !RequestRandom( ent, list ) then

				Wound.Request( ent, -1 )
				RequestRandom( ent, { math_random( 0, #data.entries - 1 ) } )
			end

		else

			local index = tonumber( arg )

			if index && !Wound.Request( ent, math_floor( index ) ) then
				
				ply:PrintMessage( HUD_PRINTCONSOLE, "[L4D2 InfectedMat] Wound " .. arg .. " was rejected (slots full, excluded or out of range)" )
			end

		end

		local w1, w2 = Wound.GetRequested( ent )
		local e1, e2 = data.entries[ w1 + 1 ], data.entries[ w2 + 1 ]

		ply:PrintMessage( HUD_PRINTCONSOLE, string.format( "[L4D2 InfectedMat] %s wounds: %s, %s (%d available in %s)",
			ent:GetModel(), e1 && ( w1 .. " " .. e1.name ) || "none", e2 && ( w2 .. " " .. e2.name ) || "none", #data.entries, data.file ) )

	end )

end
