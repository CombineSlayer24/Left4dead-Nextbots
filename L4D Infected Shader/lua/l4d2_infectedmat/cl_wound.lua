local IsValid = IsValid
local ipairs = ipairs
local pairs = pairs
local CurTime = CurTime
local Vector = Vector
local bit_band = bit.band
local bit_bor = bit.bor
local math_min = math.min
local math_abs = math.abs
local math_huge = math.huge
local string_find = string.find
local file_Exists = file.Exists
local hook_Add = hook.Add
local render = render

local Wound = L4D2InfectedMat.Wound
local Gore = include( "l4d2_infectedmat/cl_gore.lua" )

local NW_WOUND1, NW_WOUND2 = Wound.NW_WOUND1, Wound.NW_WOUND2
local NW_TIME, NW_FORCE = Wound.NW_TIME, Wound.NW_FORCE

local cvarDraw = CreateClientConVar( "l4d2_infectedmat_wound_draw", "1", true, false, "Draw wound cutouts on L4D2 common infected", 0, 1 )
local cvarGuts = CreateClientConVar( "l4d2_infectedmat_wound_guts", "1", true, false, "Draw the gore models inside wounds", 0, 1 )
local cvarGibs = CreateClientConVar( "l4d2_infectedmat_wound_gibs", "1", true, false, "Throw limb gibs off fresh wounds", 0, 1 )
local cvarGibTime = CreateClientConVar( "l4d2_infectedmat_wound_gibtime", "10", true, false, "How long limb gibs stay around", 1, 120 )

local CULL_TEXTURE = "models/infected/common/body_wounds/wound_combined_cull_texture"
local DUMMY_MODEL = "models/shadertest/vertexlit.mdl"

-- From the common infected VMTs
local MAPPING_SCALE = 7
local TEXTURE_BIAS = 0.95

-- Has to match ROW_OFFSET / POS_OFFSET in the wound vertex shaders
local ROW_OFFSET = 16
local POS_OFFSET = 32768

local STENCIL_BIT = 0x80
local MAX_GIBS = 24
local FRESH_TIME = 1

-- A bone gets collapsed when this much of it sits in the cut. Textured cutouts only cut cleanly near the middle
local COLLAPSE_RATIO = 0.95
local TEXTURED_INSIDE = 0.77

-- Wound frames blend the bones skinning the vertices out to this many radii (squared), ignoring tiny shares
local BLEND_REACH = 1.25 * 1.25
local BLEND_MIN = 0.03
local BLEND_ANCHOR = 0.15
local WEIGHT_STRIDE = 4

-- Shadow depth, SSAO depth, translucent submodels. Just draw normally for those
local SKIP_FLAGS = bit.bor( 0x40000000, 0x08000000, 4 )

-- STUDIO_SKIP_DECALS. Decals don't respect the cutout
local SKIP_DECALS = 0x10000000

-- STUDIO_RENDER | STUDIO_NOSHADOWS | STUDIO_SKIP_DECALS. Studiorender redraws a model once per flashlight with the
-- override material, and screenspace_general can't sit that out, so the wound passes must not get flashlight passes
local PASS_FLAGS = bit.bor( 1, 0x80, SKIP_DECALS )

local MODE_BODY, MODE_CUT, MODE_BLOOD, MODE_ALL = 0, 1, 2, 3

local FALLBACK_BLOOD_COLOR = { 0.3, 0.02, 0.02 }
local FALLBACK_BLOOD_RANGE = { 0, 1 }

local ZERO_SCALE = Vector( 0, 0, 0 )

local function CreateWoundMaterial( name, vs, extra )
	
	local params = {
		[ "$pixshader" ] = "l4d2_infectedmat_wound_ps20b",
		[ "$vertexshader" ] = vs,
		[ "$basetexture" ] = CULL_TEXTURE,
		[ "$linearread_basetexture" ] = 1,
		[ "$cull" ] = 1,
		[ "$depthtest" ] = 1,
		[ "$model" ] = 1,
		[ "$softwareskin" ] = 1,
		[ "$vertexnormal" ] = 1,
		[ "$c3_w" ] = TEXTURE_BIAS,
	}

	for k, v in pairs( extra ) do params[ k ] = v end

	return CreateMaterial( name, "screenspace_general", params )

end

local maskMat = CreateWoundMaterial( "l4d2_infectedmat_woundmask", "l4d2_infectedmat_wound_vs20", { [ "$disable_color_writes" ] = 1 } )
local bloodMat = CreateWoundMaterial( "l4d2_infectedmat_woundblood", "l4d2_infectedmat_woundblood_vs20", { [ "$multiplycolor" ] = 1 } )

-- No L4D2 content, no cutouts
local cutoutsAvailable = file_Exists( "materials/" .. CULL_TEXTURE .. ".vtf", "GAME" )

local pending = {}
local wounded = {}
local seenSerials = {}
local gibs = {}
local modelCache = {}
local dummy

---- Model data ----
-- Bind pose vertices, the dominant bone of each one and the bone tree. Built once per model
local function BuildModelCache( model )
	
	local meshes, bindPoses = util.GetModelMeshes( model, 0, 0 )

	if !meshes || !bindPoses || !bindPoses[ 0 ] then return false end

	local pos, dom, wBone, wWeight = {}, {}, {}, {}
	local n = 0
	local sx, sy, sz, cnt = {}, {}, {}, {}

	for _, m in ipairs( meshes ) do
		
		for _, v in ipairs( m.verticies || m.triangles || {} ) do
			local best, bestW = nil, -1

			for _, w in ipairs( v.weights || {} ) do
				
				if w.weight > bestW then best, bestW = w.bone, w.weight end
			
			end

			if best then

				local p = v.pos
				n = n + 1
				pos[ n * 3 - 2 ], pos[ n * 3 - 1 ], pos[ n * 3 ] = p.x, p.y, p.z
				dom[ n ] = best

				for k, w in ipairs( v.weights ) do
					
					if k > WEIGHT_STRIDE then break end

					wBone[ ( n - 1 ) * WEIGHT_STRIDE + k ] = w.bone
					wWeight[ ( n - 1 ) * WEIGHT_STRIDE + k ] = w.weight
				
				end

				if bestW > 0.99 then

					sx[ best ] = ( sx[ best ] || 0 ) + p.x
					sy[ best ] = ( sy[ best ] || 0 ) + p.y
					sz[ best ] = ( sz[ best ] || 0 ) + p.z
					cnt[ best ] = ( cnt[ best ] || 0 ) + 1
				end

			end

		end

	end

	if n == 0 then return false end

	-- The bind matrix should be pose -> bone. Check which way round it really is by seeing which guess puts
	-- each bone next to the vertices that hang off it
	local scorePose, scoreBone = 0, 0

	for b, c in pairs( cnt ) do
		local bp = bindPoses[ b ]

		if bp && bp.matrix then

			local centroid = Vector( sx[ b ] / c, sy[ b ] / c, sz[ b ] / c )
			local inv = bp.matrix:GetInverse()

			if inv then scorePose = scorePose + inv:GetTranslation():DistToSqr( centroid ) end

			scoreBone = scoreBone + bp.matrix:GetTranslation():DistToSqr( centroid )
		end

	end

	local boneCount = #bindPoses + 1
	local poseToBone, parents, origins = {}, {}, {}

	for b = 0, boneCount - 1 do
		local bp = bindPoses[ b ]

		if bp then

			local inv = bp.matrix:GetInverse()

			poseToBone[ b ] = scorePose <= scoreBone && bp.matrix || inv
			origins[ b ] = scorePose <= scoreBone && inv && inv:GetTranslation() || bp.matrix:GetTranslation()
			parents[ b ] = bp.parent || -1
		else

			parents[ b ] = -1
		end

	end

	return { n = n, pos = pos, dom = dom, wBone = wBone, wWeight = wWeight, boneCount = boneCount, poseToBone = poseToBone, origins = origins, parents = parents, wounds = {} }

end

local function GetModelCache( model )
	
	local cache = modelCache[ model ]

	if cache == nil then

		cache = BuildModelCache( model )
		modelCache[ model ] = cache
	end

	return cache || nil

end

-- The bone a wound mostly sits on (gibs, debug output, and the blend fallback). Out of the bones with vertices
-- inside it, take the one whose joint sits closest to the center, so dense bits like hands and faces don't win on vertex count
local function PickBone( cache, ell, skip )
	
	local ToWoundSpace = Wound.ToWoundSpace
	local pos, dom, origins = cache.pos, cache.dom, cache.origins
	local inside = {}
	local near, nearDist = nil, math_huge

	for i = 1, cache.n do
		local b = dom[ i ]

		if !skip[ b ] && !inside[ b ] then

			local x, y, z = pos[ i * 3 - 2 ], pos[ i * 3 - 1 ], pos[ i * 3 ]
			local wx, wy, wz = ToWoundSpace( ell, x, y, z )
			local d = wx * wx + wy * wy + wz * wz

			if d < 1 then

				inside[ b ] = true

			elseif d < nearDist then

				near, nearDist = b, d
			end

		end

	end

	local best, bestDist = nil, math_huge
	local c = ell.center

	for b in pairs( inside ) do
		local o = origins[ b ]

		if o then

			local dx, dy, dz = o.x - c[ 1 ], o.y - c[ 2 ], o.z - c[ 3 ]
			local d = dx * dx + dy * dy + dz * dz

			if d < bestDist then best, bestDist = b, d end
		end

	end

	return best || next( inside ) || near

end

-- Gauss-Jordan on a flat row major 4x4
local function Invert4( m )
	
	local a, inv = {}, { 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 }

	for i = 1, 16 do a[ i ] = m[ i ] end

	for col = 0, 3 do
		local piv, best = col, math_abs( a[ col * 5 + 1 ] )

		for r = col + 1, 3 do
			local v = math_abs( a[ r * 4 + col + 1 ] )

			if v > best then piv, best = r, v end
		
		end

		if best < 1e-9 then return end

		if piv != col then

			for c = 1, 4 do
				local i, j = col * 4 + c, piv * 4 + c

				a[ i ], a[ j ] = a[ j ], a[ i ]
				inv[ i ], inv[ j ] = inv[ j ], inv[ i ]
			end

		end

		local d = 1 / a[ col * 5 + 1 ]

		for c = 1, 4 do a[ col * 4 + c ] = a[ col * 4 + c ] * d inv[ col * 4 + c ] = inv[ col * 4 + c ] * d end

		for r = 0, 3 do
			local f = r != col && a[ r * 4 + col + 1 ] || 0

			if f != 0 then

				for c = 1, 4 do
					
					a[ r * 4 + c ] = a[ r * 4 + c ] - f * a[ col * 4 + c ]
					inv[ r * 4 + c ] = inv[ r * 4 + c ] - f * inv[ col * 4 + c ]
				
				end

			end

		end

	end

	return inv

end

local function AddOuter( acc, w, x, y, z )
	
	local p = { x, y, z, 1 }

	for r = 1, 4 do
		local pr = p[ r ] * w

		for c = 1, 4 do acc[ ( r - 1 ) * 4 + c ] = acc[ ( r - 1 ) * 4 + c ] + pr * p[ c ] end
	
	end

end

local function Zero16() return { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 } end

-- L4D2 cuts in bind pose, so a wound stays put on the skin however the body bends. Our shaders only ever see
-- skinned world positions, so the ellipsoid has to be skinned along with the skin around it instead. A single
-- rigid bone lets skin that's shared with the neighbouring bones (spine, shoulders, hips) slide through the
-- wound and its blood as the body moves.
--
-- fit: the affine map that best matches how the vertices in and around the wound get skinned, in the
-- least squares sense. Skinning is linear in the bone matrices, so that map is sum( M_bone * K_bone ) with
-- K_bone = S_bone * C^-1 (S = that bone's weighted share of C = sum( p p^T ) over the vertices), all fixed per model.
-- A few points on the ellipsoid itself skinned by the average weights keep it sane off the surface.
-- alpha: those average weights, for when one of the fitted bones has been collapsed by another wound
local function BlendBones( cache, ell, skip, fallback )
	
	local ToWoundSpace = Wound.ToWoundSpace
	local pos, wBone, wWeight = cache.pos, cache.wBone, cache.wWeight
	local sum, total = {}, 0
	local S, C = {}, Zero16()
	local wts = {}

	for i = 1, cache.n do
		local x, y, z = pos[ i * 3 - 2 ], pos[ i * 3 - 1 ], pos[ i * 3 ]
		local wx, wy, wz = ToWoundSpace( ell, x, y, z )
		local d = wx * wx + wy * wy + wz * wz

		if d < BLEND_REACH then

			local g = 1 - d / BLEND_REACH
			local base = ( i - 1 ) * WEIGHT_STRIDE
			local own = 0

			for k = base + 1, base + WEIGHT_STRIDE do
				local b = wBone[ k ]

				if b && !skip[ b ] then own = own + wWeight[ k ] end
			
			end

			-- Skin that's going away with the cut doesn't count
			if own > 1e-3 then

				AddOuter( C, g, x, y, z )

				for k = base + 1, base + WEIGHT_STRIDE do
					local b = wBone[ k ]

					if b && !skip[ b ] then

						local w = wWeight[ k ] / own * g

						sum[ b ] = ( sum[ b ] || 0 ) + w
						total = total + w

						S[ b ] = S[ b ] || Zero16()
						AddOuter( S[ b ], w, x, y, z )
					end

				end

			end

		end

	end

	local alpha, kept = {}, 0

	for b, w in pairs( sum ) do
		
		if w >= total * BLEND_MIN then

			alpha[ #alpha + 1 ] = { b, w }
			kept = kept + w
		end
	
	end

	if kept <= 0 then

		if !fallback then return end

		return { alpha = { { fallback, 1 } } }
	end

	for _, bw in ipairs( alpha ) do bw[ 2 ] = bw[ 2 ] / kept end

	table.sort( alpha, function( a, b ) return a[ 2 ] > b[ 2 ] end )

	-- Anchor points: center and +-radius along each axis, at roughly 1/6 of the vertex weight between them
	local c, rows = ell.center, ell.rows
	local norms = 0

	for k = 1, 3 do norms = norms + math.sqrt( rows[ k ][ 1 ] ^ 2 + rows[ k ][ 2 ] ^ 2 + rows[ k ][ 3 ] ^ 2 ) end

	local r = 3 / math.max( norms, 1e-6 )
	local lambda = total * BLEND_ANCHOR / 7
	local anchors = { { 0, 0, 0 }, { r, 0, 0 }, { -r, 0, 0 }, { 0, r, 0 }, { 0, -r, 0 }, { 0, 0, r }, { 0, 0, -r } }

	for _, o in ipairs( anchors ) do
		local x, y, z = c[ 1 ] + o[ 1 ], c[ 2 ] + o[ 2 ], c[ 3 ] + o[ 3 ]

		AddOuter( C, lambda, x, y, z )

		for _, bw in ipairs( alpha ) do AddOuter( S[ bw[ 1 ] ], lambda * bw[ 2 ], x, y, z ) end
	
	end

	local Cinv = Invert4( C )
	local fit

	if Cinv then

		-- Fold bones with next to no say into the main one. Keeps the per frame cost down, and sum( K ) stays identity
		local main = alpha[ 1 ][ 1 ]

		for b, s in pairs( S ) do
			
			if b != main && sum[ b ] < total * BLEND_MIN then

				for i = 1, 16 do S[ main ][ i ] = S[ main ][ i ] + s[ i ] end

				S[ b ] = nil
			end
		
		end

		fit = {}

		for b, s in pairs( S ) do
			local K = Zero16()

			for row = 0, 3 do
				
				for col = 1, 4 do
					local v = 0

					for k = 1, 4 do v = v + s[ row * 4 + k ] * Cinv[ ( k - 1 ) * 4 + col ] end

					K[ row * 4 + col ] = v
				end

			end

			fit[ #fit + 1 ] = { b, K }
		end

	end

	return { alpha = alpha, fit = fit }

end
-- Bones that end up entirely inside the cut. Collapsing them stops a cut off limb from
-- covering (and stencilling out) whatever is behind it
local function GetWoundCache( cache, entry )
	
	local wc = cache.wounds[ entry.index ]

	if wc then return wc end

	local ToWoundSpace = Wound.ToWoundSpace
	local pos, dom = cache.pos, cache.dom
	local primary, secondary = entry.primary, entry.secondary
	local slash = bit_band( entry.type, Wound.TYPE_SLASH ) != 0
	local total, inside = {}, {}

	for i = 1, cache.n do
		local b = dom[ i ]
		local x, y, z = pos[ i * 3 - 2 ], pos[ i * 3 - 1 ], pos[ i * 3 ]
		local cut = false

		if secondary then
			
			local wx, wy, wz = ToWoundSpace( secondary, x, y, z )
			cut = wx * wx + wy * wy + wz * wz < 1

		end

		if !cut && !slash then
			
			local wx, wy, wz = ToWoundSpace( primary, x, y, z )
			cut = wx * wx + wy * wy + wz * wz < TEXTURED_INSIDE

		end

		total[ b ] = ( total[ b ] || 0 ) + 1

		if cut then inside[ b ] = ( inside[ b ] || 0 ) + 1 end

	end

	-- Children always have higher indices than their parents, so walk up for the subtree checks and down for the collapse
	local parents = cache.parents
	local eligible, badChild, subtree = {}, {}, {}

	for b = cache.boneCount - 1, 0, -1 do
		local t = total[ b ] || 0

		subtree[ b ] = ( subtree[ b ] || 0 ) + t
		eligible[ b ] = !badChild[ b ] && ( t == 0 || ( inside[ b ] || 0 ) >= t * COLLAPSE_RATIO )

		local p = parents[ b ]

		if p >= 0 then

			subtree[ p ] = ( subtree[ p ] || 0 ) + subtree[ b ]

			if !eligible[ b ] then badChild[ p ] = true end
		end

	end

	local collapse, set = {}, {}

	for b = 0, cache.boneCount - 1 do
		local p = parents[ b ]

		if eligible[ b ] && ( subtree[ b ] > 0 || ( p >= 0 && set[ p ] ) ) then
			
			set[ b ] = true
			collapse[ #collapse + 1 ] = b
		end

	end

	wc = {
		collapse = collapse,
		collapseSet = set,
		primary = primary,
		secondary = secondary,
		primaryBone = PickBone( cache, primary, set ),
		secondaryBone = secondary && PickBone( cache, secondary, set ),
	}

	wc.primaryBlend = BlendBones( cache, primary, set, wc.primaryBone )
	wc.secondaryBlend = secondary && BlendBones( cache, secondary, set, wc.secondaryBone )

	cache.wounds[ entry.index ] = wc

	return wc

end

-- Pose -> world for a bone, nil if it's collapsed
local function PoseToWorld( ent, cache, bone )
	
	local boneMatrix = ent:GetBoneMatrix( bone )
	local pose = cache.poseToBone[ bone ]

	if !boneMatrix || !pose then return end

	local m = boneMatrix * pose
	local x1, x2, x3 = m:GetField( 1, 1 ), m:GetField( 2, 1 ), m:GetField( 3, 1 )

	if x1 * x1 + x2 * x2 + x3 * x3 > 1e-4 then return m end

end

local acc = {}

-- acc = top 3 rows of sum( M_bone * K_bone )
local function AccumulateFit( ent, cache, fit )
	
	for i = 1, 12 do acc[ i ] = 0 end

	for _, bk in ipairs( fit ) do
		local m = PoseToWorld( ent, cache, bk[ 1 ] )

		if !m then return false end

		local K = bk[ 2 ]

		for r = 1, 3 do
			local m1, m2, m3, m4 = m:GetField( r, 1 ), m:GetField( r, 2 ), m:GetField( r, 3 ), m:GetField( r, 4 )
			local o = ( r - 1 ) * 4

			for c = 1, 4 do acc[ o + c ] = acc[ o + c ] + m1 * K[ c ] + m2 * K[ 4 + c ] + m3 * K[ 8 + c ] + m4 * K[ 12 + c ] end
		
		end

	end

	return true

end

-- acc = top 3 rows of the weighted average of the bones still standing
local function AccumulateAlpha( ent, cache, alpha )
	
	for i = 1, 12 do acc[ i ] = 0 end

	local total = 0

	for _, bw in ipairs( alpha ) do
		local m = PoseToWorld( ent, cache, bw[ 1 ] )

		if m then

			local w = bw[ 2 ]
			total = total + w

			for r = 1, 3 do
				
				for c = 1, 4 do acc[ ( r - 1 ) * 4 + c ] = acc[ ( r - 1 ) * 4 + c ] + w * m:GetField( r, c ) end
			
			end

		end

	end

	-- Most of the skin around it is gone
	if total < 0.3 then return false end

	for i = 1, 12 do acc[ i ] = acc[ i ] / total end

	return true

end

-- World space center and rows for an ellipsoid skinned with the skin around it. That map isn't rigid,
-- so the rows go through its inverse transpose: row_world = cofactor( L ) * row_bind / det( L )
local function WorldEllipsoid( ent, cache, blend, ell, out )
	
	if !blend then return false end

	if !( blend.fit && AccumulateFit( ent, cache, blend.fit ) ) && !AccumulateAlpha( ent, cache, blend.alpha ) then return false end

	local a11, a12, a13, a14 = acc[ 1 ], acc[ 2 ], acc[ 3 ], acc[ 4 ]
	local a21, a22, a23, a24 = acc[ 5 ], acc[ 6 ], acc[ 7 ], acc[ 8 ]
	local a31, a32, a33, a34 = acc[ 9 ], acc[ 10 ], acc[ 11 ], acc[ 12 ]

	local c11, c12, c13 = a22 * a33 - a23 * a32, a23 * a31 - a21 * a33, a21 * a32 - a22 * a31
	local c21, c22, c23 = a13 * a32 - a12 * a33, a11 * a33 - a13 * a31, a12 * a31 - a11 * a32
	local c31, c32, c33 = a12 * a23 - a13 * a22, a13 * a21 - a11 * a23, a11 * a22 - a12 * a21
	local det = a11 * c11 + a12 * c12 + a13 * c13

	if math_abs( det ) < 1e-6 then return false end

	local inv = 1 / det
	local c, rows = ell.center, ell.rows

	out.c = Vector( a11 * c[ 1 ] + a12 * c[ 2 ] + a13 * c[ 3 ] + a14, a21 * c[ 1 ] + a22 * c[ 2 ] + a23 * c[ 3 ] + a24, a31 * c[ 1 ] + a32 * c[ 2 ] + a33 * c[ 3 ] + a34 )

	for k = 1, 3 do
		local r1, r2, r3 = rows[ k ][ 1 ], rows[ k ][ 2 ], rows[ k ][ 3 ]

		out[ k ] = Vector( ( c11 * r1 + c12 * r2 + c13 * r3 ) * inv, ( c21 * r1 + c22 * r2 + c23 * r3 ) * inv, ( c31 * r1 + c32 * r2 + c33 * r3 ) * inv )
	end

	return true

end

---- Gibs and blood ----
local function GetBloodSettings( ent )
	
	for _, v in pairs( ent.l4d2im_Variants || {} ) do
		local s = v.settings

		if s && s.bloodColor then return s.bloodColor, s.bloodMaskRange || FALLBACK_BLOOD_RANGE end

	end

	return FALLBACK_BLOOD_COLOR, FALLBACK_BLOOD_RANGE

end

local function RemoveGib( i )
	
	local gib = gibs[ i ].ent

	if IsValid( gib ) then gib:Remove() end

	table.remove( gibs, i )

end

local function SpawnGibs( ent, entry, force )
	
	if !cvarGibs:GetBool() || #entry.gibs == 0 then return end

	local count = #entry.gibs
	local dieTime = CurTime() + cvarGibTime:GetFloat()
	local appearance = L4D2InfectedMat.GetAppearance && L4D2InfectedMat.GetAppearance( ent )

	for _, path in ipairs( entry.gibs ) do
		
		if file_Exists( path, "GAME" ) then

			local gib = ClientsideRagdoll( path )

			if IsValid( gib ) then
				
				gib.l4d2im_Appearance = appearance
				gib:SetSkin( ent:GetSkin() )
				gib:DrawShadow( false )
				gib:SetNoDraw( false )

				-- Line every physics bone up with the same bone on the body, then fling it
				for i = 0, gib:GetPhysicsObjectCount() - 1 do
					local phys = gib:GetPhysicsObjectNum( i )
					local bone = gib:TranslatePhysBoneToBone( i )
					local parentBone = bone && ent:LookupBone( gib:GetBoneName( bone ) || "" )
					local matrix = parentBone && ent:GetBoneMatrix( parentBone )

					if IsValid( phys ) then
						
						if matrix then

							phys:SetPos( matrix:GetTranslation(), true )
							phys:SetAngles( matrix:GetAngles() )
						end

						local vel = force / math.max( phys:GetMass(), 1 )

						-- Lots of little head bits, spread them out
						if count >= 5 then vel = vel + VectorRand() * 150 end

						if vel:Length() > 600 then vel = vel:GetNormalized() * 600 end

						phys:Wake()
						phys:SetVelocity( ent:GetVelocity() + vel )
						phys:AddAngleVelocity( VectorRand() * 300 )
					end

				end

				gibs[ #gibs + 1 ] = { ent = gib, die = dieTime }

				if bit_band( entry.type, Wound.TYPE_DECAPITATE ) != 0 then Gore.GibBleed( gib ) end
			end

		end

	end

	while #gibs > MAX_GIBS do RemoveGib( 1 ) end

end

local function SpawnBlood( ent, cache, wc, force, impact )
	
	local pos = ent:WorldSpaceCenter()
	local world = {}

	if cache && WorldEllipsoid( ent, cache, wc.primaryBlend, wc.primary, world ) then pos = world.c end

	-- Stand-in for wounds without gore particles
	if impact then

		local dir = force:IsZero() && VectorRand() || force:GetNormalized()
		local ed = EffectData()
		ed:SetOrigin( pos )
		ed:SetNormal( dir )
		ed:SetColor( BLOOD_COLOR_RED )
		ed:SetScale( 4 )
		util.Effect( "BloodImpact", ed )
	end

	util.Decal( "Blood", pos, pos + Vector( 0, 0, -96 ), ent )

end

---- Wound state ----
local function ClearWound( ent )
	
	local state = ent.l4d2im_WoundState

	if !state then return end

	for _, gut in ipairs( state.guts ) do
		
		if IsValid( gut ) then gut:Remove() end
	
	end

	if IsValid( ent ) then

		for b, prev in pairs( state.collapsed ) do ent:ManipulateBoneScale( b, prev ) end

		if ent.RenderOverride == state.override then ent.RenderOverride = state.prevOverride end
	end

	ent.l4d2im_WoundState = nil
	ent.l4d2im_Wounded = nil
	wounded[ ent ] = nil

end

local function GetWoundValues( ent )
	
	local o = ent.l4d2im_WoundOverride

	if o then return o.p1, o.p2, o.time, o.force end

	return ent:GetNW2Int( NW_WOUND1, 0 ), ent:GetNW2Int( NW_WOUND2, 0 ), ent:GetNW2Float( NW_TIME, 0 ), ent:GetNW2Vector( NW_FORCE, vector_origin )

end

local WoundRenderOverride

-- Gore packs share the body's skeleton by name (only their unweighted root bones are extra)
local function CopyBodyBones( gut, body, count )
	
	if !IsValid( body ) then return end

	local map = gut.l4d2im_BoneMap

	if !map then

		map = {}

		for i = 0, count - 1 do
			
			local b = body:LookupBone( gut:GetBoneName( i ) )

			if b then map[ i ] = b end
		
		end

		gut.l4d2im_BoneMap = map
	end

	for i, b in pairs( map ) do
		
		local m = body:GetBoneMatrix( b )

		if m then gut:SetBoneMatrix( i, m ) end
	
	end

end

local function ProcessWound( ent )
	
	local p1, p2, time, force = GetWoundValues( ent )
	local state = ent.l4d2im_WoundState
	local model = ent:GetModel()

	if p1 == 0 && p2 == 0 then

		ClearWound( ent )
		return
	end

	if state && state.p1 == p1 && state.p2 == p2 && state.model == model then return end

	local data = Wound.GetData( model )

	ClearWound( ent )

	if !data then return end

	local i1, serial1 = Wound.Unpack( p1 )
	local i2, serial2 = Wound.Unpack( p2 )
	local e1, e2 = data.entries[ i1 + 1 ], data.entries[ i2 + 1 ]

	if !e1 then e1, e2, serial1, serial2 = e2, nil, serial2, 0 end
	if !e1 then return end

	local cache = GetModelCache( model )
	local wc1 = cache && GetWoundCache( cache, e1 )
	local wc2 = cache && e2 && GetWoundCache( cache, e2 )

	state = {
		model = model, p1 = p1, p2 = p2, cache = cache,
		e1 = e1, e2 = e2, wc1 = wc1, wc2 = wc2,
		collapsed = {}, guts = {},
		override = WoundRenderOverride,
		prevOverride = ent.RenderOverride,
	}

	-- New wounds throw their gibs before the bones get collapsed
	local now = CurTime()
	local fresh = now - time < FRESH_TIME

	ent:SetupBones()

	for _, w in ipairs( { { e1, wc1, serial1 }, { e2, wc2, serial2 } } ) do
		local entry, wc, serial = w[ 1 ], w[ 2 ], w[ 3 ]

		if entry && serial > 0 && !seenSerials[ serial ] then

			seenSerials[ serial ] = now

			if fresh then

				SpawnGibs( ent, entry, force )

				local emitted = Gore.Emit( ent, entry, force )

				if wc then SpawnBlood( ent, cache, wc, force, !emitted ) end
			end

		end

		if entry then
			
			if wc then

				for _, b in ipairs( wc.collapse ) do
					
					if !state.collapsed[ b ] then

						state.collapsed[ b ] = ent:GetManipulateBoneScale( b )
						ent:ManipulateBoneScale( b, ZERO_SCALE )
					end

				end

			end

			if cvarGuts:GetBool() && file_Exists( entry.model, "GAME" ) then

				local gut = ClientsideModel( entry.model, RENDERGROUP_OPAQUE )

				if IsValid( gut ) then
					
					-- Like FollowEntity: sit on the body's origin, or the lighting gets sampled at the map origin
					gut:SetPos( ent:GetPos() )
					gut:SetAngles( ent:GetAngles() )
					gut:SetParent( ent )
					gut:SetLocalPos( vector_origin )
					gut:SetLocalAngles( angle_zero )
					-- Engine bonemerge goes stale on a hidden, hand-drawn model once the ragdoll moves,
					-- so copy the body's bones in ourselves every time the pack sets up its bones
					gut:AddCallback( "BuildBonePositions", function( g, count ) CopyBodyBones( g, ent, count ) end )
					gut:AddEffects( EF_NOSHADOW )
					gut:AddEffects( EF_NORECEIVESHADOW )
					gut:DrawShadow( false )
					gut:SetNoDraw( true )
					state.guts[ #state.guts + 1 ] = gut
				end

			end

			-- Head wounds and half bodies leave nothing for the eyes to glow on
			if string_find( entry.name, "head", 1, true ) || string_find( entry.name, "neck", 1, true ) || bit_band( entry.type, Wound.TYPE_EXPLOSION ) != 0 then
				
				ent.l4d2im_Wounded = true
			end

		end

	end

	ent.l4d2im_WoundState = state
	ent.RenderOverride = WoundRenderOverride
	ent:RemoveAllDecals()
	wounded[ ent ] = true

end

---- Rendering ----
local function BaseDraw( ent, flags, state )
	
	local prev = state && state.prevOverride

	if prev then

		prev( ent, flags )

	elseif ent.Draw then

		ent:Draw( flags )

	else

		ent:DrawModel( flags )
	end

end

local function DrawGuts( state )
	
	for _, gut in ipairs( state.guts ) do
		
		if IsValid( gut ) then
			-- rebuild from this frame's ragdoll pose
			gut:InvalidateBoneCache()
			gut:DrawModel()
		end
	
	end

end

-- The ambient cube registers carry the first ellipsoid. screenspace_general never touches them,
-- so a vertexlit dummy pushes them right before our draws
local function PushCube( ent, w, scale, bloodColor, bloodRange )
	
	if !IsValid( dummy ) then

		dummy = ClientsideModel( DUMMY_MODEL, RENDERGROUP_OTHER )

		if !IsValid( dummy ) then return false end

		dummy:SetNoDraw( true )
		dummy:SetModelScale( 0 )
	end

	local r1, r2, r3, c = w[ 1 ], w[ 2 ], w[ 3 ], w.c

	render.SuppressEngineLighting( true )
	render.SetModelLighting( 0, r1.x + ROW_OFFSET, r1.y + ROW_OFFSET, r1.z + ROW_OFFSET )
	render.SetModelLighting( 1, r2.x + ROW_OFFSET, r2.y + ROW_OFFSET, r2.z + ROW_OFFSET )
	render.SetModelLighting( 2, r3.x + ROW_OFFSET, r3.y + ROW_OFFSET, r3.z + ROW_OFFSET )
	render.SetModelLighting( 3, c.x + POS_OFFSET, c.y + POS_OFFSET, c.z + POS_OFFSET )
	render.SetModelLighting( 4, scale + ROW_OFFSET, bloodRange[ 1 ] + ROW_OFFSET, bloodRange[ 2 ] + ROW_OFFSET )
	render.SetModelLighting( 5, bloodColor[ 1 ] + ROW_OFFSET, bloodColor[ 2 ] + ROW_OFFSET, bloodColor[ 3 ] + ROW_OFFSET )

	dummy:SetPos( ent:GetPos() )
	dummy:DrawModel( PASS_FLAGS )

	return true

end

local function SetPixelConstants( mat, w, scale, clean, mode )
	
	local r1, r2, r3, c = w[ 1 ], w[ 2 ], w[ 3 ], w.c

	mat:SetFloat( "$c0_x", r1.x ) mat:SetFloat( "$c0_y", r1.y ) mat:SetFloat( "$c0_z", r1.z ) mat:SetFloat( "$c0_w", c.x )
	mat:SetFloat( "$c1_x", r2.x ) mat:SetFloat( "$c1_y", r2.y ) mat:SetFloat( "$c1_z", r2.z ) mat:SetFloat( "$c1_w", c.y )
	mat:SetFloat( "$c2_x", r3.x ) mat:SetFloat( "$c2_y", r3.y ) mat:SetFloat( "$c2_z", r3.z ) mat:SetFloat( "$c2_w", c.z )
	mat:SetFloat( "$c3_x", scale )
	mat:SetFloat( "$c3_y", clean )
	mat:SetFloat( "$c3_z", mode )

end

local function SetStencil( compare, pass, fail, zfail )
	
	render.SetStencilCompareFunction( compare )
	render.SetStencilPassOperation( pass )
	render.SetStencilFailOperation( fail )
	render.SetStencilZFailOperation( zfail )

end

local world1, world2 = {}, {}
local zeroWorld = { Vector(), Vector(), Vector(), c = Vector() }

-- Pass order:
-- 1. stencil bit cleared over the whole model
-- 2. depth of the uncut body (pushed back a touch)
-- 3. stencil bit set where cut away surface is in front
-- 4. the real model everywhere the bit isn't set
-- 5. blood multiplied around the hole
-- then the gore models
WoundRenderOverride = function( self, flags )
	
	local state = self.l4d2im_WoundState

	if !state then

		self.RenderOverride = nil
		self:DrawModel( flags )
		return
	end

	if self:GetModel() != state.model then pending[ self ] = true end

	local cache, e1, e2, wc1, wc2 = state.cache, state.e1, state.e2, state.wc1, state.wc2

	if !cutoutsAvailable || !cache || !wc1 || !cvarDraw:GetBool() || bit_band( flags || 0, SKIP_FLAGS ) != 0 then

		BaseDraw( self, flags, state )
		DrawGuts( state )
		return
	end

	self:SetupBones()

	-- Vertex shader slot: wound 1's textured cutout. Pixel shader slot: wound 1's clean cull, or wound 2's cutout
	local have1 = WorldEllipsoid( self, cache, wc1.primaryBlend, wc1.primary, world1 )
	local scale1 = have1 && ( bit_band( e1.type, Wound.TYPE_SLASH ) != 0 && -MAPPING_SCALE || MAPPING_SCALE ) || 0
	local have2, scale2, clean2 = false, 0, 0

	if wc1.secondaryBlend then

		have2 = WorldEllipsoid( self, cache, wc1.secondaryBlend, wc1.secondary, world2 )
		clean2 = have2 && 1 || 0

	elseif e2 && wc2 then

		have2 = WorldEllipsoid( self, cache, wc2.primaryBlend, wc2.primary, world2 )
		scale2 = have2 && ( bit_band( e2.type, Wound.TYPE_SLASH ) != 0 && -MAPPING_SCALE || MAPPING_SCALE ) || 0
	end

	if !have1 && !have2 then

		BaseDraw( self, flags, state )
		DrawGuts( state )
		return
	end

	local w1 = have1 && world1 || zeroWorld
	local w2 = have2 && world2 || zeroWorld
	local bloodColor, bloodRange = GetBloodSettings( self )

	SetPixelConstants( maskMat, w2, scale2, clean2, MODE_ALL )
	SetPixelConstants( bloodMat, w2, scale2, clean2, MODE_BLOOD )

	render.SetStencilEnable( true )
	render.SetStencilWriteMask( STENCIL_BIT )
	render.SetStencilTestMask( STENCIL_BIT )
	render.SetStencilReferenceValue( STENCIL_BIT )

	if PushCube( self, w1, scale1, bloodColor, bloodRange ) then

		render.MaterialOverride( maskMat )

		SetStencil( STENCIL_ALWAYS, STENCIL_ZERO, STENCIL_ZERO, STENCIL_ZERO )
		self:DrawModel( PASS_FLAGS )

		maskMat:SetFloat( "$c3_z", MODE_BODY )
		SetStencil( STENCIL_ALWAYS, STENCIL_KEEP, STENCIL_KEEP, STENCIL_KEEP )
		render.OverrideDepthEnable( true, true )
		self:DrawModel( PASS_FLAGS )
		render.OverrideDepthEnable( false )

		maskMat:SetFloat( "$c3_z", MODE_CUT )
		SetStencil( STENCIL_ALWAYS, STENCIL_REPLACE, STENCIL_KEEP, STENCIL_KEEP )
		self:DrawModel( PASS_FLAGS )

		render.MaterialOverride()
		render.SuppressEngineLighting( false )
	end

	-- The body keeps its flashlight passes, the stencil still cuts them
	SetStencil( STENCIL_NOTEQUAL, STENCIL_KEEP, STENCIL_KEEP, STENCIL_KEEP )
	BaseDraw( self, bit_bor( flags || 1, SKIP_DECALS ), state )

	if PushCube( self, w1, scale1, bloodColor, bloodRange ) then

		render.MaterialOverride( bloodMat )
		self:DrawModel( PASS_FLAGS )
		render.MaterialOverride()
		render.SuppressEngineLighting( false )
	end

	render.SetStencilEnable( false )

	DrawGuts( state )

end

---- Hooks ----
hook_Add( "EntityNetworkedVarChanged", "L4D2InfectedMat_Wound", function( ent, name )
	
	if name == NW_WOUND1 || name == NW_WOUND2 then pending[ ent ] = true end

end )

hook_Add( "NetworkEntityCreated", "L4D2InfectedMat_Wound", function( ent )
	
	pending[ ent ] = true

end )

hook_Add( "CreateClientsideRagdoll", "L4D2InfectedMat_Wound", function( owner, ragdoll )
	
	if !IsValid( owner ) || !IsValid( ragdoll ) then return end

	local p1, p2, time, force = GetWoundValues( owner )

	if p1 == 0 && p2 == 0 then return end

	ragdoll.l4d2im_WoundOverride = { p1 = p1, p2 = p2, time = time, force = force }
	pending[ ragdoll ] = true

end )

hook_Add( "EntityRemoved", "L4D2InfectedMat_Wound", function( ent, fullUpdate )
	
	if ent.l4d2im_WoundState then ClearWound( ent ) end

	if fullUpdate then pending[ ent ] = true end

end )

local nextSweep = 0

hook_Add( "Think", "L4D2InfectedMat_Wound", function()
	
	if next( pending ) then

		for ent in pairs( pending ) do
			
			pending[ ent ] = nil

			if IsValid( ent ) then ProcessWound( ent ) end
		
		end

	end

	local now = CurTime()

	-- Bullet decals keep landing on wounded bodies. Drop them before they get drawn
	for ent in pairs( wounded ) do
		
		if IsValid( ent ) then ent:RemoveAllDecals() else wounded[ ent ] = nil end
	
	end

	for i = #gibs, 1, -1 do
		
		if gibs[ i ].die < now || !IsValid( gibs[ i ].ent ) then RemoveGib( i ) end
	
	end

	if now > nextSweep then

		nextSweep = now + 30

		for serial, t in pairs( seenSerials ) do
			
			if now - t > 60 then seenSerials[ serial ] = nil end
		
		end

	end

end )

concommand.Add( "l4d2_infectedmat_wound_debug", function()
	
	local ent = LocalPlayer():GetEyeTrace().Entity

	if !IsValid( ent ) then return end

	local state = ent.l4d2im_WoundState
	local data = Wound.GetData( ent:GetModel() )

	print( string.format( "[L4D2 InfectedMat] %s, cutout data: %s, cull texture: %s", ent:GetModel(), data && data.file || "none", tostring( cutoutsAvailable ) ) )

	local goreMode, goreCount = Gore.Status()
	print( string.format( "  Gore particles: %s, %d active", goreMode, goreCount ) )

	if !state then print( "  No wounds." ) return end

	for i, w in ipairs( { { state.e1, state.wc1 }, { state.e2, state.wc2 } } ) do
		local entry, wc = w[ 1 ], w[ 2 ]

		if entry then
			
			print( string.format( "  wound %d: [%d] %s, primary bone %s, secondary bone %s, %d bones collapsed, gibs %d",
				i, entry.index, entry.name,
				wc && wc.primaryBone && ent:GetBoneName( wc.primaryBone ) || "-",
				wc && wc.secondaryBone && ent:GetBoneName( wc.secondaryBone ) || "-",
				wc && #wc.collapse || 0, #entry.gibs ) )

			for _, key in ipairs( { "primaryBlend", "secondaryBlend" } ) do
				local blend = wc && wc[ key ]

				if blend then

					local parts = {}

					for _, bw in ipairs( blend.alpha ) do parts[ #parts + 1 ] = string.format( "%s %.2f", ent:GetBoneName( bw[ 1 ] ) || bw[ 1 ], bw[ 2 ] ) end

					print( "    " .. key .. ( blend.fit && " (fitted)" || "" ) .. ": " .. table.concat( parts, ", " ) )
				end

			end
		end

	end

	if !state.cache then print( "  No mesh data for this model, cutouts are off." ) end

	for i, gut in ipairs( state.guts ) do
		
		if IsValid( gut ) then

			print( string.format( "  gore %d: %s, %.1f units from the body, parent ok: %s", i, gut:GetModel(), gut:GetPos():Distance( ent:GetPos() ), tostring( gut:GetParent() == ent ) ) )

		else

			print( string.format( "  gore %d: removed", i ) )
		end

	end

	if #state.guts == 0 then print( string.format( "  No gore models (l4d2_infectedmat_wound_guts %d).", cvarGuts:GetInt() ) ) end

end )

Wound.Process = ProcessWound
Wound.Clear = ClearWound
