-- Based from the source code of the infected shader in Left4Dead2
-- recreate the l4d2 infected shader as close to l4d2 as possibly

local IsValid = IsValid
local pairs = pairs
local ipairs = ipairs
local SortedPairs = SortedPairs
local SysTime = SysTime
local FrameNumber = FrameNumber
local tostring = tostring
local pcall = pcall
local LocalPlayer = LocalPlayer
local EyePos = EyePos
local EyeVector = EyeVector
local CreateMaterial = CreateMaterial
local Material = Material
local Vector = Vector
local ClientsideModel = ClientsideModel
local GetRenderTargetEx = GetRenderTargetEx
local ErrorNoHalt = ErrorNoHalt
local print = print
local next = next
local bit_bor = bit.bor
local concommand_Add = concommand.Add
local cvars_AddChangeCallback = cvars.AddChangeCallback
local ents_GetAll = ents.GetAll
local ents_Iterator = ents.Iterator
local file_Delete = file.Delete
local file_Exists = file.Exists
local file_Find = file.Find
local file_IsDir = file.IsDir
local file_Read = file.Read
local game_GetMap = game.GetMap
local hook_Add = hook.Add
local hook_Remove = hook.Remove
local math_Clamp = math.Clamp
local math_cos = math.cos
local math_floor = math.floor
local math_max = math.max
local math_min = math.min
local math_rad = math.rad
local math_Round = math.Round
local math_sqrt = math.sqrt
local math_tan = math.tan
local player_Iterator = player.Iterator
local render_DrawScreenQuad = render.DrawScreenQuad
local render_OverrideBlend = render.OverrideBlend
local render_OverrideDepthEnable = render.OverrideDepthEnable
local render_PopRenderTarget = render.PopRenderTarget
local render_PushRenderTarget = render.PushRenderTarget
local render_SetMaterial = render.SetMaterial
local string_format = string.format
local system_HasFocus = system.HasFocus
local table_concat = table.concat
local table_remove = table.remove
local timer_Create = timer.Create
local timer_Simple = timer.Simple
local util_CRC = util.CRC

local VMT = include( "l4d2_infectedmat/cl_vmt.lua" )
local BSP = include( "l4d2_infectedmat/cl_bsp.lua" )

local COMPOSE_SHADER = "l4d2_infectedmat_compose_ps20b"
local FALLBACK_TEXTURE = "lights/white"
local MAX_COMPOSE_PER_FRAME = 8
local STARVED_RETRY_DELAY = 0.25

local cvEnable = CreateClientConVar( "l4d2_infectedmat_enable", "1", true, false, "Enable the L4D2 Infected material system port", 0, 1 )
local cvResolution = CreateClientConVar( "l4d2_infectedmat_resolution", "1024", true, false, "Maximum resolution of composed Infected textures", 64, 4096 )
local cvLODDistance = CreateClientConVar( "l4d2_infectedmat_lod_distance", "800", true, false, "Distance beyond which Infected use low resolution textures (0 = never)", 0, 100000 )
local cvLODResolution = CreateClientConVar( "l4d2_infectedmat_lod_resolution", "256", true, false, "Maximum resolution of distant Infected textures", 32, 4096 )
local cvVRAM = CreateClientConVar( "l4d2_infectedmat_vram_mb", "512", true, false, "Maximum video memory (MB) used by Infected render targets", 32, 8192 )
local cvUnload = CreateClientConVar( "l4d2_infectedmat_unload_time", "10", true, false, "Seconds an Infected (or texture) must be unused before its render targets are freed for reuse (0 = only when needed)", 0, 3600 )
local cvEyeGlow = CreateClientConVar( "l4d2_infectedmat_eyeglow_scale", "2", true, false, "Strength of the eye glow approximation", 0, 16 )
local cvFlashlightGlow = CreateClientConVar( "l4d2_infectedmat_eyeglow_flashlight", "1", true, false, "Light up Infected eyes and reflective strips inside flashlights, like L4D2 ($eyeglowflashlightboost)", 0, 1 )
local cvFlashlightGlowScale = CreateClientConVar( "l4d2_infectedmat_eyeglow_flashlight_scale", "1", true, false, "Multiplier for the flashlight eye glow", 0, 16 )
local cvBloodShine = CreateClientConVar( "l4d2_infectedmat_blood_shine", "1", true, false, "Wet blood shine. 0 = stock L4D2, 1 = all blood is glossy, above 1 = even shinier", 0, 4 )
local cvStaticResolution = CreateClientConVar( "l4d2_infectedmat_static_resolution", "512", true, false, "Maximum resolution of Infected textures on map static props (bodypiles). These stay loaded for the whole map", 64, 4096 )

local materialEnabled, fullResolution, lodDistance, lodResolution, staticResolution
local vramBudgetMB, vramBudgetBytes, unloadTime, cleanupTime
local eyeGlowScale, flashlightGlowEnabled, flashlightGlowScale
local bloodShine

-- Read once here, then refresh only when needed
local function RefreshCachedConVars()
	
	materialEnabled = cvEnable:GetBool()
	fullResolution = cvResolution:GetInt()
	lodDistance = cvLODDistance:GetFloat()
	lodResolution = cvLODResolution:GetInt()
	staticResolution = cvStaticResolution:GetInt()
	vramBudgetMB = cvVRAM:GetFloat()
	vramBudgetBytes = vramBudgetMB * 1048576
	unloadTime = cvUnload:GetFloat()
	cleanupTime = unloadTime > 0 && unloadTime || 60
	eyeGlowScale = cvEyeGlow:GetFloat()
	flashlightGlowEnabled = cvFlashlightGlow:GetBool()
	flashlightGlowScale = cvFlashlightGlowScale:GetFloat()
	bloodShine = cvBloodShine:GetFloat()

end

RefreshCachedConVars()

local function ReadGameFile( path )

	return file_Read( path, "GAME" )

end

local function VecString( v )

	return string_format( "[%g %g %g]", v[ 1 ], v[ 2 ], v[ 3 ] )

end

---- Material settings ----
local function ReadSettings( p, shader )
	local N, V, T = VMT.Number, VMT.Vector, VMT.TexturePath
	local phong = shader != "infected"
	-- L4D1 stuff. Plain colour map, no gradient masks to decode
	local plain = phong || N( p[ "$disablevariation" ], 0 ) != 0
	local shinyBlood = N( p[ "$shinyblood" ], 0 ) != 0
	local ranges = V( p[ "$phongfresnelranges" ], { 0, 0.5, 1 } )
	local fresnelX, fresnelY = math_max( ranges[ 1 ], 0 ), math_max( ranges[ 2 ], 0 )
	local fresnelWeight = ( !phong || shinyBlood ) && fresnelX + fresnelY > 0 && fresnelX / ( fresnelX + fresnelY ) || 0

	return {
		plain = plain, --
		phong = phong,
		shinyBlood = shinyBlood,
		shinyBloodExponent = N( p[ "$shinybloodexponent" ], 1 ),
		-- Infected uses $defaultphongexponent here, phong its own $phongexponent
		plainPhongExponent = phong && N( p[ "$phongexponent" ], 5 ) || N( p[ "$defaultphongexponent" ], 5 ),
		bumpMap = plain && T( p[ "$bumpmap" ] ) || nil,
		lightWarp = phong && T( p[ "$lightwarptexture" ] ) || nil,
		baseTexture = T( p[ "$basetexture" ] ),
		detail = T( p[ "$detail" ] ),
		detailScale = N( p[ "$detailscale" ], 4 ),
		burning = N( p[ "$burning" ], 0 ) != 0,
		burnTexture = T( p[ "$burndetailtexture" ] ),
		gradient = T( p[ "$gradienttexture" ] ),
		bloodColor = V( p[ "$bloodcolor" ], { 1, 0, 0 } ),
		bloodMaskRange = V( p[ "$bloodmaskrange" ], { 0, 1 } ),
		eyeGlow = !plain && N( p[ "$eyeglow" ], 0 ) != 0,
		eyeGlowColor = V( p[ "$eyeglowcolor" ], { 1, 1, 0.5 } ),
		eyeGlowFlashlightBoost = N( p[ "$eyeglowflashlightboost" ], 100 ),
		defaultPhongExponent = N( p[ "$defaultphongexponent" ], 5 ),
		skinPhongExponent = N( p[ "$skinphongexponent" ], 5 ),
		detailPhongExponent = N( p[ "$detailphongexponent" ], 5 ),
		bloodPhongExponent = N( p[ "$bloodphongexponent" ], 5 ),
		bloodSpecBoost = N( p[ "$bloodspecboost" ], 1 ),
		phongTint = V( p[ "$phongtint" ], { 1, 1, 1 } ),
		phongFresnelRanges = ranges,
		fresnelWeight = fresnelWeight,
		phongBoost = N( p[ "$phongboost" ], 1 ),
		halfLambert = N( p[ "$halflambert" ], 0 ) != 0,
		staticProp = N( p[ "$staticprop" ], 0 ) != 0,
		skinTintGradient = N( p[ "$skintintgradient" ], 0 ),
		colorTintGradient = N( p[ "$colortintgradient" ], 0 ),
		sheetIndex = N( p[ "$sheetindex" ], 0 ),
		burnStrength = N( p[ "$burnstrength" ], 0 ),
	}

end

local materialInfo = {}

local function GetMaterialSettings( path )
	path = path:lower()

	local info = materialInfo[ path ]

	if info != nil then return info end

	local shader, params = VMT.Resolve( path, ReadGameFile )
	local isInfected = params && params[ "$basetexture" ] && ( shader == "infected" || params[ "$gradienttexture" ] )

	-- This fixes L4D1 models from being too shiny due to L4D's render engine being different to
	-- gmod's engine
	local isShinyPhong = params && params[ "$basetexture" ] && shader == "vertexlitgeneric"
		&& VMT.Number( params[ "$shinyblood" ], 0 ) != 0 && !params[ "$phongexponenttexture" ]

	if isInfected then

		info = ReadSettings( params, "infected" )

	elseif isShinyPhong then

		info = ReadSettings( params, shader )

	else

		info = false
	end

	materialInfo[ path ] = info

	return info

end


-- Blood shine past 1 just cranks the blood spec
local function BloodSpecBoost( s )

	return math_max( s.bloodSpecBoost, 0 ) * math_max( bloodShine, 1 )

end

local function SpecScale( s )

	return math_max( 1, BloodSpecBoost( s ) )

end

local modelInfo = {}

local ReadCString = L4D2InfectedMat.Util.ReadCString
local ReadInt = L4D2InfectedMat.Util.ReadInt
local NormalizeMaterialPath = L4D2InfectedMat.Util.NormalizePath

local function ReadModelMaterials( model )
	local data = file_Read( model, "GAME" )

	if !data || #data < 220 || data:sub( 1, 4 ) != "IDST" then return nil end

	local numTex, texIndex = ReadInt( data, 205 ), ReadInt( data, 209 )
	local numCd, cdIndex = ReadInt( data, 213 ), ReadInt( data, 217 )

	if numTex <= 0 || numTex > 1024 || numCd < 0 || numCd > 64 then return nil end

	local cds = {}

	for i = 0, numCd - 1 do
		cds[ #cds + 1 ] = ReadCString( data, ReadInt( data, cdIndex + i * 4 + 1 ) + 1 )

	end

	if #cds == 0 then cds[ 1 ] = "" end

	local mats = {}

	for i = 0, numTex - 1 do
		
		local base = texIndex + i * 64
		local name = ReadCString( data, base + ReadInt( data, base + 1 ) + 1 )

		local found

		for _, cd in ipairs( cds ) do
			
			local path = NormalizeMaterialPath( cd .. "/" .. name )

			if file_Exists( "materials/" .. path .. ".vmt", "GAME" ) then

				found = path

				break
			
			end


		end

		mats[ i ] = found || NormalizeMaterialPath( cds[ 1 ] .. "/" .. name )

	end

	local layout
	local numSkinRef, numFamilies, skinIndex = ReadInt( data, 221 ), ReadInt( data, 225 ), ReadInt( data, 229 )
	local numParts, partIndex = ReadInt( data, 233 ), ReadInt( data, 237 )

	if numSkinRef > 0 && numSkinRef <= 1024 && numFamilies > 0 && numFamilies <= 256 && numParts >= 0 && numParts <= 256 then

		local ok = pcall( function()

			local skins = {}

			for f = 0, numFamilies - 1 do

				local fam = {}

				for r = 0, numSkinRef - 1 do

					local pos = skinIndex + ( f * numSkinRef + r ) * 2 + 1
					local lo, hi = data:byte( pos, pos + 1 )
					fam[ r ] = lo + hi * 256

				end

				skins[ f ] = fam

			end

			local parts = {}

			for p = 0, numParts - 1 do

				local pbase = partIndex + p * 16
				local numModels, modelIndex = ReadInt( data, pbase + 5 ), ReadInt( data, pbase + 13 )
				local models = {}

				for m = 0, numModels - 1 do

					local mbase = pbase + modelIndex + m * 148	-- mstudiomodel_t
					local numMeshes, meshIndex = ReadInt( data, mbase + 73 ), ReadInt( data, mbase + 77 )
					local refs = {}

					for k = 0, numMeshes - 1 do

						refs[ #refs + 1 ] = ReadInt( data, mbase + meshIndex + k * 116 + 1 )

					end

					models[ m ] = refs

				end

				parts[ p ] = models

			end

			layout = { skins = skins, numFamilies = numFamilies, parts = parts, numParts = numParts }

		end )

		if !ok then layout = nil end
	end

	return mats, layout

end

local function GetModelInfo( ent, model )

	local info = modelInfo[ model ]

	if info != nil then return info end

	if !model:lower():find( "%.mdl$" ) then

		modelInfo[ model ] = false

		return false

	end

	local mats, layout = ReadModelMaterials( model )

	if !mats then

		local list = ent:GetMaterials()

		if !list || #list == 0 then

			modelInfo[ model ] = false

			return false

		end



		mats = {}

		for i, path in ipairs( list ) do mats[ i - 1 ] = NormalizeMaterialPath( path ) end

	end

	local infected = {}
	local any = false

	for idx, path in pairs( mats ) do

	
	
		if GetMaterialSettings( path ) then

			infected[ idx ] = path
			any = true

		end



	end

	info = any && { materials = infected, layout = layout } || false
	modelInfo[ model ] = info

	return info

end

local function GetVisibleMaterials( ent, info )

	local layout = info.layout

	if !layout then return info.materials, "" end





	local skin = math_Clamp( ent:GetSkin() || 0, 0, layout.numFamilies - 1 )
	local family = layout.skins[ skin ]
	local keyParts = { skin }
	local visible = {}

	for p = 0, layout.numParts - 1 do

		local models = layout.parts[ p ]
		local choice = ent:GetBodygroup( p ) || 0
		keyParts[ #keyParts + 1 ] = choice

		for _, ref in ipairs( models[ choice ] || models[ 0 ] || {} ) do

			local idx = family[ ref ] || ref
			local path = info.materials[ idx ]

			if path then visible[ idx ] = path end

		end

	end

	return visible, table_concat( keyParts, "," )

end

---- Textures ----
local baseTexture = CreateMaterial( "l4d2_infectedmat_baseTexture", "UnlitGeneric", { [ "$basetexture" ] = FALLBACK_TEXTURE } )
local textureInfo = {}

local function GetTextureSize( path )

	local info = textureInfo[ path ]

	if info != nil then return info end

	baseTexture:SetTexture( "$basetexture", path )

	local tex = baseTexture:GetTexture( "$basetexture" )
	info = ( tex && !tex:IsError() ) && { w = tex:Width(), h = tex:Height() } || false
	textureInfo[ path ] = info

	return info

end

local placeholder = CreateMaterial( "l4d2_infectedmat_placeholder", "VertexLitGeneric", {
	[ "$basetexture" ] = FALLBACK_TEXTURE,
	[ "$color2" ] = "[0.35 0.32 0.3]",
	[ "$model" ] = 1,
} )

---- Render target pool ----

local RT_SIZE_LITERAL_ = RT_SIZE_LITERAL || 1
local MATERIAL_RT_DEPTH_NONE_ = MATERIAL_RT_DEPTH_NONE || 2
local IMAGE_FORMAT_ = IMAGE_FORMAT_BGRA8888 || 12

local slots = { albedo = {}, spec = {} }
local rtCounters = {}
local vramUsed = 0
local frame = 0

local function CreateRT( kind, w, h )

	local counterKey = kind .. w .. "x" .. h
	rtCounters[ counterKey ] = ( rtCounters[ counterKey ] || 0 ) + 1

	local name = string_format( "l4d2_infectedmat_%s_%dx%d_%d", kind, w, h, rtCounters[ counterKey ] )
	vramUsed = vramUsed + w * h * 4

	return GetRenderTargetEx( name, w, h, RT_SIZE_LITERAL_, MATERIAL_RT_DEPTH_NONE_, 0, 0, IMAGE_FORMAT_ ), name

end

local function CreateComposeMaterial( name, mode, linearWrite )

	local mat = CreateMaterial( name, "screenspace_general", {
		[ "$pixshader" ] = COMPOSE_SHADER,
		[ "$basetexture" ] = FALLBACK_TEXTURE,
		[ "$texture1" ] = FALLBACK_TEXTURE,
		[ "$texture2" ] = FALLBACK_TEXTURE,
		[ "$texture3" ] = FALLBACK_TEXTURE,
		[ "$linearread_basetexture" ] = 1,
		[ "$linearread_texture1" ] = 1,
		[ "$linearread_texture2" ] = 0,
		[ "$linearread_texture3" ] = 0,
		[ "$linearwrite" ] = linearWrite && 1 || 0,
		[ "$copyalpha" ] = 1,
		[ "$writealpha" ] = 1,
		[ "$ignorez" ] = 1,
		[ "$vertextransform" ] = 1,
		[ "$c3_x" ] = mode,
	} )

	mat:SetFloat( "$c3_x", mode )

	return mat

end

local function NewSlot( kind, w, h )

	local slot = { kind = kind, w = w, h = h, lastUsed = 0, usedFrame = -1 }

	if kind == "albedo" then

		slot.rt, slot.id = CreateRT( "a", w, h )
		slot.compose = CreateComposeMaterial( "l4d2_infectedmat_compose_" .. slot.id, 0, false )

	else

		slot.rt, slot.id = CreateRT( "e", w, h )
		slot.compose = CreateComposeMaterial( "l4d2_infectedmat_compose_" .. slot.id, -1, true )

	end

	local list = slots[ kind ]
	list[ #list + 1 ] = slot

	return slot

end

local function IsLiveVariant( v )

	for i = #v.users, 1, -1 do
		local u = v.users[ i ]

		if IsValid( u.ent ) && ( u.ent.l4d2im_Key == u.entKey || u.ent.l4d2im_PrevKey == u.entKey ) then return true end

		table_remove( v.users, i )

	end

	-- Map static props hold on to theirs for good
	return v.pinned == true

end

-- Drop the old appearance once all its replacements finish.
local function UpdatePrevKey( ent )

	if !ent.l4d2im_PrevKey then return end

	for _, v in pairs( ent.l4d2im_Variants ) do
		if v.state != "ready" && v.state != "failed" then return end

	end

	ent.l4d2im_PrevKey = nil

end

local function IsLiveSpec( spec )

	for v in pairs( spec.variants ) do
		if IsLiveVariant( v ) then return true end

	end

	return false

end

local variants = {}	-- key -> variant
local specs = {}	-- key -> spec

local function ReleaseVariant( v )

	if variants[ v.key ] == v then variants[ v.key ] = nil end

	if v.slot && v.slot.owner == v then v.slot.owner = nil end

	if v.spec then v.spec.variants[ v ] = nil end

	v.slot, v.state = nil, "released"

end

local function ReleaseSpec( spec )

	if specs[ spec.key ] == spec then specs[ spec.key ] = nil end

	if spec.slot && spec.slot.owner == spec then spec.slot.owner = nil end

	for v in pairs( spec.variants ) do ReleaseVariant( v ) end
	spec.slot, spec.state = nil, "released"

end

local function AcquireSlot( kind, w, h, owner )

	local free, lru

	for _, slot in ipairs( slots[ kind ] ) do
		if slot.w == w && slot.h == h && slot.usedFrame != frame then

			if !slot.owner then

				free = slot
				break
			end

			local evictable = slot.owner != owner && ( kind == "albedo" && !IsLiveVariant( slot.owner ) || kind == "spec" && !IsLiveSpec( slot.owner ) )

			if evictable && ( !lru || slot.lastUsed < lru.lastUsed ) then lru = slot end
		end

	end

	local slot = free

	if !slot then

		if vramUsed + w * h * 4 <= vramBudgetBytes then

			slot = NewSlot( kind, w, h )

		elseif lru then

			slot = lru

			if kind == "albedo" then ReleaseVariant( slot.owner ) else ReleaseSpec( slot.owner ) end

		else

			return nil
		end
	end

	slot.owner = owner
	slot.usedFrame = frame
	slot.lastUsed = SysTime()

	return slot

end

---- Material composition ----

local function DrawInto( rt, mat )
	render_PushRenderTarget( rt )
	render_SetMaterial( mat )
	render_DrawScreenQuad()
	render_PopRenderTarget()

end

-- Out of constants, so c1.w carries three things. Detail flag is the sign,
-- blood shine the fraction and the fresnel weight (in 32nds) the even part
local function PackC1W( hasDetail, shine, fresnelWeight )

	return ( 1 + math_min( shine, 1 ) + 2 * math_floor( fresnelWeight * 32 + 0.5 ) ) * ( hasDetail && 1 || -1 )

end

local function SetSharedConstants( mat, s, sheet )
	mat:SetFloat( "$c0_z", 0.5 * math_floor( sheet / 2 ) )
	mat:SetFloat( "$c0_w", 0.5 * ( sheet % 2 ) )
	mat:SetFloat( "$c1_x", s.bloodMaskRange[ 1 ] )
	mat:SetFloat( "$c1_y", s.bloodMaskRange[ 2 ] )
	mat:SetFloat( "$c1_z", s.detailScale )
	mat:SetFloat( "$c1_w", PackC1W( s.detail, bloodShine, s.fresnelWeight ) )
	mat:SetTexture( "$basetexture", s.baseTexture )
	mat:SetTexture( "$texture1", s.detail || FALLBACK_TEXTURE )

end

-- Plain mode only needs the colour map and a handful of numbers
local function ComposePlain( mat, rt, s, mode )
	mat:SetTexture( "$basetexture", s.baseTexture )
	mat:SetTexture( "$texture1", FALLBACK_TEXTURE )
	mat:SetTexture( "$texture2", FALLBACK_TEXTURE )
	mat:SetTexture( "$texture3", FALLBACK_TEXTURE )
	mat:SetFloat( "$c0_z", 0 )
	mat:SetFloat( "$c0_w", 0 )
	mat:SetFloat( "$c1_w", PackC1W( false, 0, s.fresnelWeight ) )
	mat:SetFloat( "$c2_x", s.plainPhongExponent )
	mat:SetFloat( "$c2_y", s.shinyBloodExponent )
	-- Infected cranks the red mask 10x, phong doesn't
	mat:SetFloat( "$c2_z", s.shinyBlood && ( s.phong && 1 || 10 ) || 0 )
	mat:SetFloat( "$c2_w", s.phong && 1 || 0 )
	mat:SetFloat( "$c3_x", mode )
	mat:SetFloat( "$c3_y", 0 )
	mat:SetFloat( "$c3_z", 0 )
	mat:SetFloat( "$c3_w", 0 )
	DrawInto( rt, mat )

end

local function ComposeSpec( spec )
	local s, slot = spec.settings, spec.slot
	local mat = slot.compose

	if s.plain then

		ComposePlain( mat, slot.rt, s, -3 )
		slot.usedFrame = frame
		spec.state = "ready"

		return
	end

	SetSharedConstants( mat, s, spec.sheet )
	mat:SetTexture( "$texture2", FALLBACK_TEXTURE )
	mat:SetTexture( "$texture3", FALLBACK_TEXTURE )
	mat:SetFloat( "$c2_x", s.detailPhongExponent )
	mat:SetFloat( "$c2_y", s.skinPhongExponent )
	mat:SetFloat( "$c2_z", s.defaultPhongExponent )
	mat:SetFloat( "$c2_w", s.bloodPhongExponent )
	mat:SetFloat( "$c3_x", -1 )
	mat:SetFloat( "$c3_y", 0 )
	mat:SetFloat( "$c3_z", 0 )
	mat:SetFloat( "$c3_w", 0 )
	DrawInto( slot.rt, mat )

	slot.usedFrame = frame
	spec.state = "ready"

end

local function ComposeAlbedo( v )
	local s, mat = v.settings, v.slot.compose

	if s.plain then

		ComposePlain( mat, v.slot.rt, s, -2 )
		v.slot.usedFrame = frame

		return
	end

	local grad = s.gradient && GetTextureSize( s.gradient )
	local gradHeight = grad && grad.h || 1
	local eye = s.eyeGlow && v.eyeGlowScale || 0

	SetSharedConstants( mat, s, v.sheet )
	mat:SetTexture( "$texture2", grad && s.gradient || FALLBACK_TEXTURE )
	mat:SetTexture( "$texture3", ( v.burn > 0 && s.burnTexture ) || FALLBACK_TEXTURE )

	mat:SetFloat( "$c0_x", ( v.skin + 0.5 ) / gradHeight )
	mat:SetFloat( "$c0_y", ( v.tint + 0.5 ) / gradHeight )
	mat:SetFloat( "$c2_x", s.bloodColor[ 1 ] )
	mat:SetFloat( "$c2_y", s.bloodColor[ 2 ] )
	mat:SetFloat( "$c2_z", s.bloodColor[ 3 ] )
	mat:SetFloat( "$c2_w", ( v.burn > 0 && s.burnTexture ) && 2 * v.burn / L4D2InfectedMat.BURN_LEVELS || 0 )
	mat:SetFloat( "$c3_x", BloodSpecBoost( s ) )
	mat:SetFloat( "$c3_y", s.eyeGlowColor[ 1 ] * eye )
	mat:SetFloat( "$c3_z", s.eyeGlowColor[ 2 ] * eye )
	mat:SetFloat( "$c3_w", s.eyeGlowColor[ 3 ] * eye )
	DrawInto( v.slot.rt, mat )
	v.slot.usedFrame = frame

end

local drawMaterials = {}

local function GetDrawMaterial( v )
	local s, a, sp = v.settings, v.slot, v.spec.slot
	local key = a.id .. "|" .. sp.id .. "|" .. v.matPath .. "|" .. bloodShine
	local mat = drawMaterials[ key ]

	if mat then return mat end

	local params = {
		[ "$basetexture" ] = a.rt:GetName(),
		[ "$phong" ] = 1,
		[ "$basemapalphaphongmask" ] = 1,
		[ "$phongexponenttexture" ] = sp.rt:GetName(),
		-- Plain ones have no blood spec boost to fold in
		[ "$phongboost" ] = s.plain && s.phongBoost || s.phongBoost * SpecScale( s ),
		[ "$phongtint" ] = VecString( s.phongTint ),
		[ "$phongfresnelranges" ] = VecString( s.phongFresnelRanges ),
		[ "$halflambert" ] = s.halfLambert && 1 || 0,
		[ "$model" ] = 1,
	}

	if s.bumpMap && GetTextureSize( s.bumpMap ) then params[ "$bumpmap" ] = s.bumpMap end
	if s.lightWarp && GetTextureSize( s.lightWarp ) then params[ "$lightwarptexture" ] = s.lightWarp end

	mat = CreateMaterial( "l4d2_infectedmat_draw_" .. util_CRC( key ), "VertexLitGeneric", params )
	mat:SetTexture( "$basetexture", a.rt )
	mat:SetTexture( "$phongexponenttexture", sp.rt )
	mat:Recompute()

	drawMaterials[ key ] = mat

	return mat

end

---- Static props ----
-- hack to get bodypilles on L4D2 maps to function
L4D2InfectedMat.StaticSaved = L4D2InfectedMat.StaticSaved || {}

local staticSaved = L4D2InfectedMat.StaticSaved
local RestoreStaticMaterials, PatchStaticMaterial

do
	local STATIC_TEXTURES = { "$basetexture", "$phongexponenttexture", "$bumpmap", "$lightwarptexture" }
	local STATIC_INTS = { "$phong", "$basemapalphaphongmask", "$halflambert" }
	local STATIC_FLOATS = { "$phongboost", "$detailblendfactor" }
	local STATIC_VECTORS = { "$phongtint", "$phongfresnelranges" }

	local function SaveStaticMaterial( mat )
		local saved = { mat = mat, textures = {}, ints = {}, floats = {}, vectors = {} }

		for _, k in ipairs( STATIC_TEXTURES ) do
			local tex = mat:GetTexture( k )
			saved.textures[ k ] = tex && !tex:IsError() && tex || false

		end

		for _, k in ipairs( STATIC_INTS ) do saved.ints[ k ] = mat:GetInt( k ) || false end
		for _, k in ipairs( STATIC_FLOATS ) do saved.floats[ k ] = mat:GetFloat( k ) || false end
		for _, k in ipairs( STATIC_VECTORS ) do saved.vectors[ k ] = mat:GetVector( k ) || false end

		return saved

	end

	local function RestoreValue( mat, k, value, set )

		if value == false then

			if mat.SetUndefined then mat:SetUndefined( k ) end

		else

			set( mat, k, value )
			
		end

	end

	function RestoreStaticMaterials()

		for path, saved in pairs( staticSaved ) do
			local mat = saved.mat

			for k, val in pairs( saved.textures ) do RestoreValue( mat, k, val, mat.SetTexture ) end
			for k, val in pairs( saved.ints ) do RestoreValue( mat, k, val, mat.SetInt ) end
			for k, val in pairs( saved.floats ) do RestoreValue( mat, k, val, mat.SetFloat ) end
			for k, val in pairs( saved.vectors ) do RestoreValue( mat, k, val, mat.SetVector ) end
			mat:Recompute()

			staticSaved[ path ] = nil
		end

	end

	function PatchStaticMaterial( v )
		local s = v.settings
		local mat = Material( v.matPath )

		if mat:IsError() then return end

		staticSaved[ v.matPath ] = staticSaved[ v.matPath ] || SaveStaticMaterial( mat )

		local tint, ranges = s.phongTint, s.phongFresnelRanges

		mat:SetTexture( "$basetexture", v.slot.rt )
		mat:SetInt( "$phong", 1 )
		mat:SetInt( "$basemapalphaphongmask", 1 )
		mat:SetTexture( "$phongexponenttexture", v.spec.slot.rt )
		mat:SetFloat( "$phongboost", s.plain && s.phongBoost || s.phongBoost * SpecScale( s ) )
		mat:SetVector( "$phongtint", Vector( tint[ 1 ], tint[ 2 ], tint[ 3 ] ) )
		mat:SetVector( "$phongfresnelranges", Vector( ranges[ 1 ], ranges[ 2 ], ranges[ 3 ] ) )
		mat:SetInt( "$halflambert", s.halfLambert && 1 || 0 )

		-- we don't need detail on bodypiles, disable it
		mat:SetFloat( "$detailblendfactor", 0 )

		if s.bumpMap && GetTextureSize( s.bumpMap ) then mat:SetTexture( "$bumpmap", s.bumpMap ) end
		if s.lightWarp && GetTextureSize( s.lightWarp ) then mat:SetTexture( "$lightwarptexture", s.lightWarp ) end

		mat:Recompute()

	end

end

local function ApplyToUsers( v )

	if v.pinned && v.state == "ready" then PatchStaticMaterial( v ) end

	for _, u in ipairs( v.users ) do
		local ent = u.ent

		if IsValid( ent ) && ent.l4d2im_Key == u.entKey then

			if v.state == "ready" then

				ent:SetSubMaterial( u.idx, "!" .. v.material:GetName() )

			elseif v.state == "failed" then

				ent:SetSubMaterial( u.idx, nil )
			end

			UpdatePrevKey( ent )
		end

	end

end

local queue = {}
local dirty = {}

-- woomp womp
local function Fail( v, err )
	v.state = "failed"
	v.settings.failed = true	-- no repeat attempts or error spam
	ErrorNoHalt( "[L4D2 InfectedMat] " .. v.matPath .. ": " .. err .. "\n" )
	ApplyToUsers( v )

end

-- False means wait
local function ProcessVariant( v )
	local s = v.settings
	local base = GetTextureSize( s.baseTexture )

	if !base then Fail( v, "missing base texture " .. tostring( s.baseTexture ) ) return true end

	local scale = math_min( 1, v.maxRes / math_max( base.w, base.h ) )
	local w, h = math_max( 1, math_floor( base.w * scale ) ), math_max( 1, math_floor( base.h * scale ) )
	-- The exponent only shapes the highlight. Half resolution is plenty.
	local ew, eh = math_max( 1, math_floor( w / 2 ) ), math_max( 1, math_floor( h / 2 ) )

	local specKey = table_concat( { v.matPath, ew, eh, v.sheet }, "|" )
	local spec = specs[ specKey ]

	if !spec then

		spec = { key = specKey, settings = s, sheet = v.sheet, state = "pending", variants = {} }
		specs[ specKey ] = spec
	end

	spec.variants[ v ] = true
	v.spec = spec

	if spec.state != "ready" then

		spec.slot = AcquireSlot( "spec", ew, eh, spec )

		if !spec.slot then return false end
		ComposeSpec( spec )
	end

	spec.slot.lastUsed = SysTime()

	v.slot = AcquireSlot( "albedo", w, h, v )

	if !v.slot then return false end

	if spec.state != "ready" then

		v.slot.owner = nil
		v.slot = nil

		return false
	end

	ComposeAlbedo( v )
	v.material = GetDrawMaterial( v )
	v.state = "ready"
	ApplyToUsers( v )

	return true

end

local lastFocus = true
local nextRetry = 0

hook_Add( "PreRender", "L4D2InfectedMat_Compose", function()
	frame = frame + 1

	-- Alt tabbing or gmod loses focus will make renders bad
	-- mark em ready 
	local focus = system_HasFocus()

	if focus && !lastFocus then

		for _, v in pairs( variants ) do
			if v.state == "ready" then dirty[ #dirty + 1 ] = v end

		end
	end

	lastFocus = focus

	if #dirty > 0 then

		local done = {}

		for _, v in ipairs( dirty ) do
			if v.state == "ready" && v.slot then

				if !done[ v.spec ] then

					done[ v.spec ] = true
					ComposeSpec( v.spec )
				end

				ComposeAlbedo( v )
			end

		end
		dirty = {}
	end

	local composed = 0
	-- Give a full pool a breather instead of scanning it every frame
	if SysTime() < nextRetry then return end

	-- Don't shift the whole queue for every item
	local head, count = 1, #queue

	while composed < MAX_COMPOSE_PER_FRAME && head <= count do
		local v = queue[ head ]
		head = head + 1

		if v.state == "pending" then

			if !IsLiveVariant( v ) then

				ReleaseVariant( v )

			elseif ProcessVariant( v ) then

				composed = composed + 1

			else

				head = head - 1	-- keep it at the front
				nextRetry = SysTime() + STARVED_RETRY_DELAY
				break
			end
		end

	end

	if head > 1 then

		local rest = {}

		for i = head, count do rest[ #rest + 1 ] = queue[ i ] end
		queue = rest
	end

end )

---- Entity materials ----

local function ResolveInstance( s, app )
	local skin, tint, sheet, burn = app.skin, app.tint, app.sheet, app.burn

	if s.staticProp then

		skin, tint, sheet = s.skinTintGradient, s.colorTintGradient, s.sheetIndex
		burn = math_Round( math_Clamp( s.burnStrength, 0, 1 ) * L4D2InfectedMat.BURN_LEVELS )
	end

	if !s.burning then burn = 0 end

	-- Nothing to vary, so every appearance can share one texture
	if s.plain then return 0, 0, 0, 0 end

	return skin, tint, sheet % 4, burn

end

local function GetVariant( matPath, app, maxRes )
	local s = GetMaterialSettings( matPath )

	if s.failed then return { state = "failed", users = {} } end

	local skin, tint, sheet, burn = ResolveInstance( s, app )
	-- Small textures don't need separate LOD copies.
	local base = GetTextureSize( s.baseTexture )

	if base then maxRes = math_min( maxRes, math_max( base.w, base.h ) ) end

	local key = table_concat( { matPath, sheet, skin, tint, burn, eyeGlowScale, bloodShine, maxRes }, "|" )
	local v = variants[ key ]

	if v then return v end

	v = {
		key = key, matPath = matPath, settings = s, maxRes = maxRes,
		skin = skin, tint = tint, sheet = sheet, burn = burn, eyeGlowScale = eyeGlowScale,
		state = "pending", users = {},
	}
	variants[ key ] = v
	queue[ #queue + 1 ] = v

	return v

end

local staticScan = {}	-- models still to look through
local staticMaterials = {}	-- Infected materials found on static props
local RefreshStaticProps

do

local STATIC_APPEARANCE = { skin = 0, tint = 0, sheet = 0, burn = 0 }
local STATIC_MODELS_PER_FRAME = 4
local staticProps	-- read once per map

local function PinStaticMaterial( path )

	if !materialEnabled then return end

	local v = GetVariant( path, STATIC_APPEARANCE, staticResolution )

	if v.state == "failed" then return end

	v.pinned = true

	if v.state == "ready" then PatchStaticMaterial( v ) end

end

local function ScanStaticModel( model, skins )
	local mats, layout = ReadModelMaterials( model )

	if !mats then return end

	local found = {}

	if layout then

		for skin in pairs( skins ) do
			local family = layout.skins[ math_Clamp( skin, 0, layout.numFamilies - 1 ) ]

			for _, idx in pairs( family ) do
				if mats[ idx ] then found[ mats[ idx ] ] = true end

			end

		end

	else

		for _, path in pairs( mats ) do found[ path ] = true end
	end

	for path in pairs( found ) do
		if !staticMaterials[ path ] && GetMaterialSettings( path ) then

			staticMaterials[ path ] = true
			PinStaticMaterial( path )
		end

	end

end

-- Reading every model at once would hitch, so take a few per frame
local function ScanStaticProps()
	for _ = 1, STATIC_MODELS_PER_FRAME do
		local model = next( staticScan )

		if !model then

			hook_Remove( "Think", "L4D2InfectedMat_StaticProps" )

			return
		end

		ScanStaticModel( model, staticScan[ model ] )
		staticScan[ model ] = nil
	end

end

function RefreshStaticProps()

	if !staticProps then

		staticProps = BSP.StaticProps( game_GetMap() )

		for model, skins in pairs( staticProps ) do staticScan[ model ] = skins end

		hook_Add( "Think", "L4D2InfectedMat_StaticProps", ScanStaticProps )
	end

	for path in pairs( staticMaterials ) do PinStaticMaterial( path ) end

end

end

local tracked = {}

local function ClearEntity( ent )

	if ent.l4d2im_Indices then

		for idx in pairs( ent.l4d2im_Indices ) do ent:SetSubMaterial( idx, nil ) end
	end

	ent.l4d2im_Indices = nil
	ent.l4d2im_Variants = nil
	ent.l4d2im_Key = nil
	ent.l4d2im_PrevKey = nil
	ent.l4d2im_Parked = nil

	if IsValid( ent.l4d2im_FlashlightGlowModel ) then ent.l4d2im_FlashlightGlowModel:Remove() end
	ent.l4d2im_FlashlightGlowModel = nil
	ent.l4d2im_FlashlightGlowModelKey = nil
	ent.l4d2im_GlowSubMaterialsKey = nil
	ent.l4d2im_GlowSubMaterials = nil
	tracked[ ent ] = nil

end

-- Out of sight? Let other appearances borrow the slots until this one returns.
local function ParkEntity( ent )

	for idx in pairs( ent.l4d2im_Indices ) do ent:SetSubMaterial( idx, "!" .. placeholder:GetName() ) end
	ent.l4d2im_Key, ent.l4d2im_PrevKey = nil, nil
	ent.l4d2im_Variants = {}
	ent.l4d2im_Parked = true

end

local function InView( ent, eye, fwd, cosLimit )

	if ent:IsDormant() || ent:GetNoDraw() then return false end

	local dir = ent:WorldSpaceCenter() - eye
	local dist = dir:Length()

	if dist < 256 then return true end

	return dir:Dot( fwd ) > dist * cosLimit

end

-- Visible textures go to the back
local function TouchEntity( ent, now )

	for _, v in pairs( ent.l4d2im_Variants ) do
		if v.slot then v.slot.lastUsed = now end

		if v.spec && v.spec.slot then v.spec.slot.lastUsed = now end

	end

end

local LOD_HYSTERESIS = 0.1

local viewFrame, viewEye, viewFov = -1, nil, 75

local function UpdateViewer()
	local frame = FrameNumber()

	if frame == viewFrame then return end
	viewFrame = frame
	viewEye = EyePos()

	local ply = LocalPlayer()
	viewFov = IsValid( ply ) && ply:GetFOV() || 75

end

local function WantsLowRes( ent )
	
	if lodDistance <= 0 then return false end

	UpdateViewer()

	local zoom = math_max( viewFov, 1 ) / 75
	local d = ent:GetPos():Distance( viewEye ) * zoom
	local margin = ent.l4d2im_LowRes && -LOD_HYSTERESIS || LOD_HYSTERESIS

	return d > lodDistance * ( 1 + margin )

end

local function MaxResolution( lowRes )
	return lowRes && math_min( fullResolution, lodResolution ) || fullResolution

end

local function RefreshEntity( ent )

	if !IsValid( ent ) || ent.l4d2im_IsFlashlightGlowModel then return end

	local model = ent:GetModel()
	local info = materialEnabled && model && GetModelInfo( ent, model )

	if !info then

		if ent.l4d2im_Indices then ClearEntity( ent ) end

		return
	end

	if ent.l4d2im_Parked then return end

	local visible, selKey = GetVisibleMaterials( ent, info )
	local app = L4D2InfectedMat.GetAppearance( ent )
	local lowRes = WantsLowRes( ent )
	local maxRes = MaxResolution( lowRes )
	local entKey = model .. "|" .. L4D2InfectedMat.Pack( app ) .. "|" .. selKey .. "|" .. maxRes
	ent.l4d2im_LowRes = lowRes

	if ent.l4d2im_Key == entKey then return end


	local previous = ent.l4d2im_Variants || {}
	ent.l4d2im_PrevKey = ent.l4d2im_Key
	ent.l4d2im_Key = entKey
	ent.l4d2im_Indices = ent.l4d2im_Indices || {}
	ent.l4d2im_Variants = {}
	ent.l4d2im_LastSeen = ent.l4d2im_LastSeen || SysTime()
	tracked[ ent ] = true

	for idx, matPath in pairs( visible ) do
		ent.l4d2im_Indices[ idx ] = true

		local v = GetVariant( matPath, app, maxRes )
		ent.l4d2im_Variants[ idx ] = v
		v.users[ #v.users + 1 ] = { ent = ent, idx = idx, entKey = entKey }

		if v.state == "ready" then

			ent:SetSubMaterial( idx, "!" .. v.material:GetName() )
			v.slot.lastUsed = SysTime()
			v.spec.slot.lastUsed = SysTime()

		elseif v.state == "failed" then

			ent:SetSubMaterial( idx, nil )

		elseif !( previous[ idx ] && previous[ idx ].state == "ready" && previous[ idx ].matPath == matPath ) then

			ent:SetSubMaterial( idx, "!" .. placeholder:GetName() )
		end

	end

	UpdatePrevKey( ent )

end

local function RefreshAll()

	for _, ent in ents_Iterator() do RefreshEntity( ent ) end

end

hook_Add( "OnEntityCreated", "L4D2InfectedMat_Apply", function( ent )
	timer_Simple( 0, function() RefreshEntity( ent ) end )

end )

hook_Add( "NetworkEntityCreated", "L4D2InfectedMat_Apply", function( ent )
	timer_Simple( 0, function() RefreshEntity( ent ) end )

end )

local SCAN_PER_FRAME = 32
local VISIBILITY_CHECK_INTERVAL = 0.1
local nextVisibilityCheck = 0
local scanList, scanPos = {}, 1

hook_Add( "Think", "L4D2InfectedMat_Scan", function()
	if scanPos > #scanList then

		scanList, scanPos = ents_GetAll(), 1
	end

	local last = math_min( #scanList, scanPos + SCAN_PER_FRAME - 1 )

	for i = scanPos, last do RefreshEntity( scanList[ i ] ) end
	scanPos = last + 1

	-- Check visible infected periodically so LOD changes still keep up
	local now = SysTime()
	if now < nextVisibilityCheck then return end
	nextVisibilityCheck = now + VISIBILITY_CHECK_INTERVAL
	
	UpdateViewer()

	local eye, fwd = viewEye, EyeVector()
	
	-- A little beyond the screen edges, so textures are ready before we see them
	local cosLimit = math_cos( math_rad( math_min( 85, viewFov * 0.8 + 15 ) ) )

	for ent in pairs( tracked ) do
		if !IsValid( ent ) || !ent.l4d2im_Indices then

			tracked[ ent ] = nil

		elseif InView( ent, eye, fwd, cosLimit ) then

			ent.l4d2im_LastSeen = now

			if ent.l4d2im_Parked then

				ent.l4d2im_Parked = nil
				RefreshEntity( ent )

			elseif WantsLowRes( ent ) != ent.l4d2im_LowRes then

				RefreshEntity( ent )
			end

			TouchEntity( ent, now )

		elseif unloadTime > 0 && !ent.l4d2im_Parked && now - ent.l4d2im_LastSeen > unloadTime then

			ParkEntity( ent )
		end

	end

end )

---- Flashlight eye glow ----
local GLOW_PS, GLOW_VS = "l4d2_infectedmat_eyeglow_ps20b", "l4d2_infectedmat_eyeglow_vs20"
local FLASHLIGHT_GLOW_MODEL_TIMEOUT = 10

local function CreateGlowMaterial( name, texture, sheet )
	
	local mat = CreateMaterial( name, "screenspace_general", {
		[ "$pixshader" ] = GLOW_PS,
		[ "$vertexshader" ] = GLOW_VS,
		[ "$basetexture" ] = texture,
		[ "$linearread_basetexture" ] = 1,
		[ "$cull" ] = 1,
		[ "$depthtest" ] = 1,
		[ "$model" ] = 1,
		[ "$softwareskin" ] = 1,
		[ "$vertexnormal" ] = 1,
	} )
	
	mat:SetFloat( "$c0_x", 0.5 * math_floor( sheet / 2 ) )
	mat:SetFloat( "$c0_y", 0.5 * ( sheet % 2 ) )

	return mat

end

-- Hide non-glowing submaterials. Black adds nothing
local glowNone = CreateGlowMaterial( "l4d2_infectedmat_eyeglow_none", FALLBACK_TEXTURE, 0 )
glowNone:SetInt( "$flags", bit_bor( glowNone:GetInt( "$flags" ) || 0, 4 ) )	-- MATERIAL_VAR_NO_DRAW

local glowMaterials = {}
local glowCount = 0

local function SetGlowColor( entry )
	
	local s = entry.settings
	local scale = s.eyeGlowFlashlightBoost * flashlightGlowScale
	
	entry.mat:SetFloat( "$c1_x", s.eyeGlowColor[ 1 ] * scale )
	entry.mat:SetFloat( "$c1_y", s.eyeGlowColor[ 2 ] * scale )
	entry.mat:SetFloat( "$c1_z", s.eyeGlowColor[ 3 ] * scale )

end

local function GetGlowMaterial( glowSubMaterial )
	local entry = glowMaterials[ glowSubMaterial.key ]

	if entry then return entry.mat end

	glowCount = glowCount + 1
	entry = { mat = CreateGlowMaterial( "l4d2_infectedmat_eyeglow_" .. glowCount, glowSubMaterial.settings.baseTexture, glowSubMaterial.sheet ), settings = glowSubMaterial.settings }
	SetGlowColor( entry )
	glowMaterials[ glowSubMaterial.key ] = entry

	return entry.mat

end


local function GetGlowSubMaterials( ent )

	if ent.l4d2im_GlowSubMaterialsKey == ent.l4d2im_Key then return ent.l4d2im_GlowSubMaterials end

	local glowSubMaterials = false

	for idx, v in pairs( ent.l4d2im_Variants ) do
		local s = v.settings

		if s && s.eyeGlow then

			glowSubMaterials = glowSubMaterials || {}
			glowSubMaterials[ idx ] = { key = v.matPath .. "|" .. v.sheet, settings = s, sheet = v.sheet }
		end

	end

	ent.l4d2im_GlowSubMaterialsKey, ent.l4d2im_GlowSubMaterials = ent.l4d2im_Key, glowSubMaterials
	ent.l4d2im_FlashlightGlowModelKey = nil

	return glowSubMaterials

end

local function RemoveFlashlightGlowModel( ent )

	if IsValid( ent.l4d2im_FlashlightGlowModel ) then ent.l4d2im_FlashlightGlowModel:Remove() end
	ent.l4d2im_FlashlightGlowModel, ent.l4d2im_FlashlightGlowModelKey = nil, nil

end

local function GetFlashlightGlowModel( ent, glowSubMaterials )
	
	local modelPath = ent:GetModel()
	local glowModel = ent.l4d2im_FlashlightGlowModel

	if IsValid( glowModel ) && glowModel:GetModel() != modelPath then

		RemoveFlashlightGlowModel( ent )
		glowModel = nil
	end

	if !IsValid( glowModel ) then

		glowModel = ClientsideModel( modelPath, RENDERGROUP_OPAQUE )

		if !IsValid( glowModel ) then return nil end
		glowModel.l4d2im_IsFlashlightGlowModel = true
		glowModel:SetNoDraw( true )
		glowModel:SetPos( ent:GetPos() )
		glowModel:SetParent( ent )
		glowModel:AddEffects( EF_BONEMERGE )
		ent.l4d2im_FlashlightGlowModel = glowModel
		ent.l4d2im_FlashlightGlowModelKey = nil
	end

	if ent.l4d2im_FlashlightGlowModelKey != ent.l4d2im_Key then

		glowModel:SetSkin( ent:GetSkin() || 0 )

		for _, bg in ipairs( ent:GetBodyGroups() || {} ) do
			glowModel:SetBodygroup( bg.id, ent:GetBodygroup( bg.id ) )

		end

		local none = "!" .. glowNone:GetName()

		for idx = 0, #( glowModel:GetMaterials() || {} ) - 1 do
			local glowSubMaterial = glowSubMaterials[ idx ]
			glowModel:SetSubMaterial( idx, glowSubMaterial && "!" .. GetGlowMaterial( glowSubMaterial ):GetName() || none )

		end
		
		ent.l4d2im_FlashlightGlowModelKey = ent.l4d2im_Key
	end

	return glowModel

end

local cvFlashlightFov = GetConVar( "r_flashlightfov" )
local cvFlashlightFar = GetConVar( "r_flashlightfar" )
local SQRT2 = math_sqrt( 2 )
local lights = {}
local lightCount = 0

local function AddLight( pos, dir, fov, far )

	if far <= 0 then return end
	lightCount = lightCount + 1

	local l = lights[ lightCount ] || {}
	l.pos, l.dir, l.far = pos, dir, far
	l.tanHalf = math_tan( math_rad( math_Clamp( fov, 1, 170 ) * 0.5 ) ) * SQRT2
	l.cosHalf = 1 / math_sqrt( 1 + l.tanHalf * l.tanHalf )
	lights[ lightCount ] = l

end

local function CollectLights()
	lightCount = 0

	if flashlightGlowEnabled then

		local fov = cvFlashlightFov && cvFlashlightFov:GetFloat() || 45
		local far = cvFlashlightFar && cvFlashlightFar:GetFloat() || 750

		for _, ply in player_Iterator() do
			if ply:FlashlightIsOn() && ply:Alive() then AddLight( ply:EyePos(), ply:GetAimVector(), fov, far ) end

		end
	end

	for i = lightCount + 1, #lights do lights[ i ] = nil end

	return lightCount

end


local function InFlashlight( center, radius )

	for i = 1, lightCount do
		local l = lights[ i ]
		local d = center - l.pos
		local along = d:Dot( l.dir )

		if along > -radius && along < l.far + radius then

			local perp = math_sqrt( math_max( 0, d:LengthSqr() - along * along ) )

			if perp <= math_max( along, 0 ) * l.tanHalf + radius / l.cosHalf then return true end
		end

	end

	return false

end

hook_Add( "PostDrawOpaqueRenderables", "L4D2InfectedMat_EyeGlow", function( depth, skybox, skybox3d )
	
	-- Don't trust bDrawingSkybox, it's true for the main view on maps without a 3D skybox (or r_3dsky 0)
	if depth || skybox3d then return end

	if CollectLights() == 0 then return end

	local now = SysTime()
	local drawing = false
	local eye, fwd = EyePos(), EyeVector()
	local ply = LocalPlayer()
	local cosView = math_cos( math_rad( math_min( 89, IsValid( ply ) && ply:GetFOV() || 75 ) ) )

	for ent in pairs( tracked ) do
		
		if IsValid( ent ) && ent.l4d2im_Variants && !ent.l4d2im_Parked && !ent.l4d2im_Wounded && !ent:IsDormant() && !ent:GetNoDraw() then

			local center, radius = ent:WorldSpaceCenter(), ent:BoundingRadius()
			local d = center - eye
			local dist = d:Length()

			if dist < radius || d:Dot( fwd ) > dist * cosView - radius then

				local glowSubMaterials = InFlashlight( center, radius ) && GetGlowSubMaterials( ent )
				local glowModel = glowSubMaterials && GetFlashlightGlowModel( ent, glowSubMaterials )

				if glowModel then

					if !drawing then

						drawing = true
						render_OverrideBlend( true, BLEND_ONE, BLEND_ONE, BLENDFUNC_ADD, BLEND_ZERO, BLEND_ONE, BLENDFUNC_ADD )
						render_OverrideDepthEnable( true, false )
					
					end

					glowModel:DrawModel()

					ent.l4d2im_FlashlightGlowLastDrawn = now
					
				end

			end

		end


	end

	if drawing then

		render_OverrideDepthEnable( false, false )
		render_OverrideBlend( false )

	end

end )

hook_Add( "EntityRemoved", "L4D2InfectedMat_EyeGlow", function( ent )

	if ent.l4d2im_FlashlightGlowModel then RemoveFlashlightGlowModel( ent ) end

end )

cvars_AddChangeCallback( "l4d2_infectedmat_eyeglow_flashlight_scale", function()
	RefreshCachedConVars()
	
	for _, entry in pairs( glowMaterials ) do SetGlowColor( entry ) end

end, "L4D2InfectedMat" )

---- Cleanup / rebuild ----
local CLEANUP_INTERVAL = 5

local function Cleanup()
	
	local now = SysTime()

	for _, v in pairs( variants ) do
		if v.state == "ready" then

			if IsLiveVariant( v ) then

				v.lastLive = now

			elseif now - ( v.lastLive || now ) > cleanupTime then

				ReleaseVariant( v )

			else

				v.lastLive = v.lastLive || now
			end
		end

	end

	for _, spec in pairs( specs ) do
		
		if spec.state == "ready" && next( spec.variants ) == nil && now - spec.slot.lastUsed > cleanupTime then

			ReleaseSpec( spec )

		end

	end

	-- Don't keep unused flashlight glow models hanging around
	for ent in pairs( tracked ) do
		
		if IsValid( ent ) && ent.l4d2im_FlashlightGlowModel && now - ( ent.l4d2im_FlashlightGlowLastDrawn || 0 ) > FLASHLIGHT_GLOW_MODEL_TIMEOUT then

			RemoveFlashlightGlowModel( ent )
		
		end

	end
end

timer_Create( "L4D2InfectedMat_Cleanup", CLEANUP_INTERVAL, 0, Cleanup )

local function ResetAll()
	
	RestoreStaticMaterials()

	for _, ent in ents_Iterator() do
	
		if ent.l4d2im_Indices then ClearEntity( ent ) end

	end

	for _, list in pairs( slots ) do
	
		for _, slot in ipairs( list ) do slot.owner = nil end

	end

	variants, specs, queue, dirty, tracked = {}, {}, {}, {}, {}
	materialInfo, modelInfo, textureInfo = {}, {}, {}
	
	nextRetry = 0

	RefreshAll()
	RefreshStaticProps()

end

-- InitPostEntity can get eaten by other addons returning from their hooks, so wait for the player ourselves
-- also covers Lua refresh mid-game
hook_Add( "Think", "L4D2InfectedMat_StaticPropsInit", function()

	if !IsValid( LocalPlayer() ) then return end

	hook_Remove( "Think", "L4D2InfectedMat_StaticPropsInit" )
	RefreshStaticProps()

end )

-- Patched materials outlive the map, so hand the originals back
hook_Add( "ShutDown", "L4D2InfectedMat_StaticProps", RestoreStaticMaterials )

local function ResetForConVarChange()
	RefreshCachedConVars()
	ResetAll()

end

cvars_AddChangeCallback( "l4d2_infectedmat_enable", ResetForConVarChange, "L4D2InfectedMat" )
cvars_AddChangeCallback( "l4d2_infectedmat_resolution", ResetForConVarChange, "L4D2InfectedMat" )
cvars_AddChangeCallback( "l4d2_infectedmat_lod_distance", ResetForConVarChange, "L4D2InfectedMat" )
cvars_AddChangeCallback( "l4d2_infectedmat_lod_resolution", ResetForConVarChange, "L4D2InfectedMat" )
cvars_AddChangeCallback( "l4d2_infectedmat_static_resolution", ResetForConVarChange, "L4D2InfectedMat" )
cvars_AddChangeCallback( "l4d2_infectedmat_eyeglow_scale", ResetForConVarChange, "L4D2InfectedMat" )
cvars_AddChangeCallback( "l4d2_infectedmat_blood_shine", ResetForConVarChange, "L4D2InfectedMat" )
cvars_AddChangeCallback( "l4d2_infectedmat_vram_mb", RefreshCachedConVars, "L4D2InfectedMat" )
cvars_AddChangeCallback( "l4d2_infectedmat_unload_time", RefreshCachedConVars, "L4D2InfectedMat" )
cvars_AddChangeCallback( "l4d2_infectedmat_eyeglow_flashlight", RefreshCachedConVars, "L4D2InfectedMat" )

hook_Add( "OnScreenSizeChanged", "L4D2InfectedMat_Redraw", function()
	
	for _, v in pairs( variants ) do
	
		if v.state == "ready" then dirty[ #dirty + 1 ] = v end

	end

end )

---- Console commands ----

concommand_Add( "l4d2_infectedmat_rebuild", function()
	
	
	ResetAll()

end )

concommand_Add( "l4d2_infectedmat_debug", function()
	
	local ent = LocalPlayer():GetEyeTrace().Entity

	if IsValid( ent ) then

		local info = GetModelInfo( ent, ent:GetModel() || "" )
		print( "[L4D2 InfectedMat] " .. tostring( ent ) .. " model: " .. tostring( ent:GetModel() ) )

		if !info then

			print( "  No Infected materials. Resolved materials:" )

			for idx, path in SortedPairs( ReadModelMaterials( ent:GetModel() || "" ) || {} ) do
				
				print( string_format( "  [%d] %s (%s)", idx, path, VMT.Resolve( path, ReadGameFile ) || "not found" ) )

			end

		else

			local app = L4D2InfectedMat.GetAppearance( ent )
			print( string_format( "  appearance: skin %d, tint %d, sheet %d, burn %d/%d", app.skin, app.tint, app.sheet, app.burn, L4D2InfectedMat.BURN_LEVELS ) )

			local visible = GetVisibleMaterials( ent, info )

			for idx, path in SortedPairs( info.materials ) do
				
				local v = ent.l4d2im_Variants && ent.l4d2im_Variants[ idx ]
				local state = v && ( v.state .. ( v.slot && string_format( " %s (%dx%d)", v.slot.id, v.slot.w, v.slot.h ) || "" ) ) || "-"
				
				print( string_format( "  [%d] %s%s -> %s", idx, path, visible[ idx ] && "" || " (not drawn, skipped)", state ) )

			end

			-- Flashlight glow state, so we can tell which step is bailing out
			local lightTotal = CollectLights()
			local center, radius = ent:WorldSpaceCenter(), ent:BoundingRadius()
			local glowSubMaterials = ent.l4d2im_Variants && GetGlowSubMaterials( ent )
			local glowModel = ent.l4d2im_FlashlightGlowModel
			local lastDrawn = ent.l4d2im_FlashlightGlowLastDrawn

			print( string_format( "  flashlight glow: enabled %s, scale %g, lights %d, in flashlight %s, parked %s, dormant %s, nodraw %s",
				tostring( flashlightGlowEnabled ), flashlightGlowScale, lightTotal, tostring( InFlashlight( center, radius ) ),
				tostring( ent.l4d2im_Parked || false ), tostring( ent:IsDormant() ), tostring( ent:GetNoDraw() ) ) )

			if glowSubMaterials then

				for idx, g in SortedPairs( glowSubMaterials ) do

					local mat = GetGlowMaterial( g )
					print( string_format( "    glow [%d] %s: shader %s, texture %s, color [%g %g %g]", idx, mat:GetName(), mat:GetShader(),
						tostring( g.settings.baseTexture ), mat:GetFloat( "$c1_x" ), mat:GetFloat( "$c1_y" ), mat:GetFloat( "$c1_z" ) ) )

				end

			else

				print( "    no $eyeglow submaterials" )
			
			end

			print( string_format( "    glow model: %s, last drawn %s", IsValid( glowModel ) && tostring( glowModel ) .. " parent " .. tostring( glowModel:GetParent() ) || "none",
				lastDrawn && string_format( "%.1fs ago", SysTime() - lastDrawn ) || "never" ) )
		end

	else

		print( "[L4D2 InfectedMat] Not looking at an entity." )
	
	end

	local used, parked, total = 0, 0, 0

	for _, list in pairs( slots ) do
		
		for _, slot in ipairs( list ) do
			
			if slot.owner then used = used + 1 end

		end

	end

	for ent in pairs( tracked ) do
		total = total + 1

		if ent.l4d2im_Parked then parked = parked + 1 end

	end
	print( string_format( "  render targets: %d albedo, %d exponent (%d in use, %d free), %.1f / %d MB; %d queued",
		#slots.albedo, #slots.spec, used, #slots.albedo + #slots.spec - used, vramUsed / 1048576, math_floor( vramBudgetMB ), #queue ) )
	print( string_format( "  infected entities: %d (%d out of view, textures released)", total, parked ) )

	local staticTotal, patched = 0, 0

	for _ in pairs( staticMaterials ) do staticTotal = staticTotal + 1 end
	for _ in pairs( staticSaved ) do patched = patched + 1 end
	print( string_format( "  static prop materials: %d found, %d patched%s", staticTotal, patched, next( staticScan ) && " (still scanning)" || "" ) )

end )

concommand_Add( "l4d2_infectedmat_cleanup", function()
	
	Cleanup()
	
	print( "[L4D2 InfectedMat] Released unused textures." )

end )

L4D2InfectedMat.RefreshEntity = RefreshEntity
L4D2InfectedMat.GetMaterialSettings = GetMaterialSettings
