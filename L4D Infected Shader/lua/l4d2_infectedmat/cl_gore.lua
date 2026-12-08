-- Wound gore particles, port of C_Infected::EmitWoundParticles and the blood_gib_1 gib trails.
-- Uses L4D2's particles/blood_fx.pcf when it's mounted and GMod can load it, otherwise a Lua
-- rebuild of the same effects (timings/velocities/gravity/hitboxes taken from blood_fx.pcf)
local IsValid = IsValid
local ipairs = ipairs
local CurTime = CurTime
local FrameTime = FrameTime
local Vector = Vector
local Color = Color
local math_random = math.random
local math_Rand = math.Rand
local math_min = math.min
local math_max = math.max
local math_sin = math.sin
local math_floor = math.floor
local bit_band = bit.band
local render = render

local Wound = L4D2InfectedMat.Wound

local Gore = {}

local cvarParticles = CreateClientConVar( "l4d2_infectedmat_wound_particles", "1", true, false, "Gore particles on fresh wounds. 0 = off, 1 = L4D2 blood_fx.pcf if mounted else Lua, 2 = always Lua", 0, 2 )

local PCF = "particles/blood_fx.pcf"
local GMOD_BLOOD_PCF = "particles/blood_impact.pcf"

local MAX_EFFECTS = 32
local MAX_DECALS = 3

local SPRITE, STREAK, ROPE = 1, 2, 3

local SPRITE_MATS = {
	splash = "effects/blood_core",
	cloud = "effects/blood2",
	drop = "effects/blooddrop",
	chunk = "effects/blood",
}

local streamMat = CreateMaterial( "l4d2im_gore_stream", "UnlitGeneric", {
	[ "$basetexture" ] = "effects/bloodstream",
	[ "$translucent" ] = 1,
	[ "$vertexcolor" ] = 1,
	[ "$vertexalpha" ] = 1,
	[ "$nocull" ] = 1,
} )

-- L4D2's own intestine texture if it's mounted, otherwise HL2 flesh
local hasGutTexture = file.Exists( "materials/particle/intestine_beam.vtf", "GAME" )

local gutsMat = CreateMaterial( "l4d2im_gore_guts", "UnlitGeneric", {
	[ "$basetexture" ] = hasGutTexture && "particle/intestine_beam" || "models/flesh",
	[ "$vertexcolor" ] = 1,
	[ "$alphatest" ] = hasGutTexture && 1 || 0,
	[ "$nocull" ] = 1,
} )

---- Effect recipes ----
local function V( x, y, z ) return Vector( x, y, z ) end

local function Merge( base, over )
	local t = {}

	for k, v in pairs( base ) do t[ k ] = v end
	for k, v in pairs( over || {} ) do t[ k ] = v end

	return t

end

-- Shared child systems
local ARTERIAL_BURST = { kind = SPRITE, mat = "splash", n = 8, off = 2, vl = { V( 15, 0, 0 ), V( 25, 0, 0 ) }, vs = 32, vw = { V( 0, 0, 50 ), V( 0, 0, 100 ) }, r = { 3, 5 }, re = 3, life = { 0.45, 0.75 }, g = -400, drag = 0.013 }
local STREAM = { kind = ROPE, mat = "stream", rate = 100, dur = 0.6, smooth = 30, vl = { V( 150, -80, -80 ), V( 180, 80, 80 ) }, vw = { V( 0, 0, 50 ), V( 0, 0, 100 ) }, r = { 1.1, 1.25 }, life = { 0.4, 0.6 }, g = -505, drag = 0.05, a = { 180, 235 }, texel = 0.1 }
local STREAM_3 = Merge( STREAM, { rate = 50, dur = 0.9, vl = { V( 150, -40, -40 ), V( 180, 40, 40 ) }, r = { 1.7, 1.7 }, a = { 180, 230 } } )
local ARTERIAL_DRIP = Merge( STREAM, { dur = 1.3, vl = { V( 20, -80, -80 ), V( 70, 80, 80 ) }, vw = false } )
local SPRAY_5 = { kind = SPRITE, mat = "splash", rate = 30, dur = 1.3, off = 2, vl = { V( 50, 0, 0 ), V( 80, 0, 0 ) }, vw = { V( 0, 0, -30 ), V( 0, 0, 50 ) }, r = { 3, 7 }, re = 3, life = { 0.34, 0.6 }, g = -200, drag = 0.025 }
local SPRAY_6 = Merge( SPRAY_5, { dur = 1.5, r = { 3, 5 } } )
local DRIPS = { kind = STREAK, mat = "drop", rate = 30, dur = 3, vl = { V( 10, 0, 0 ), V( 15, 0, 0 ) }, w = { 1.5, 2.5 }, life = { 0.6, 0.8 }, g = -800, drag = 0.025 }
local SPURT_GENERIC = { kind = SPRITE, mat = "splash", n = 10, vl = { V( 15, 0, 0 ), V( 25, 0, 90 ) }, vs = 32, r = { 3, 5 }, re = 3, life = { 0.34, 0.6 }, g = -400, drag = 0.013 }
local SPURT_GENERIC_2 = Merge( ARTERIAL_BURST, { vl = { V( 15, 0, 0 ), V( 45, 0, 0 ) }, vs = 64, off = 0 } )
local GOOP = { kind = SPRITE, mat = "cloud", n = 3, vl = { V( 92, -40, 24 ), V( 146, 40, 50 ) }, vs = 32, r = { 11, 25 }, life = { 0.34, 0.6 }, g = -400, drag = 0.025, a = { 160, 200 } }
local ABDOMEN_SPURT = { kind = SPRITE, mat = "splash", n = 30, hb = 10, vl = { V( -165, -35, 15 ), V( 185, 35, 50 ) }, r = { 2, 7 }, re = 3, life = { 0.34, 1 }, g = -400, drag = 0.025 }
local GROIN_SPURT = { kind = SPRITE, mat = "splash", n = 8, hb = 1, vl = { V( 30, -35, 50 ), V( 100, 35, 90 ) }, r = { 4, 7 }, re = 3, life = { 0.34, 1 }, g = -300, drag = 0.025 }
local GUT_DRIP = { kind = STREAK, mat = "drop", rate = 45, dur = 6, hb = 10, hbScale = 0.825, vl = { V( 15, 0, 0 ), V( 15, 0, 0 ) }, w = { 2, 3 }, life = { 0.55, 0.75 }, g = -800, drag = 0.025, taper = { 4, 0.2 } }

-- Intestines: one rope through every particle in creation order, lifetime 4s -> 2s over the 2s of emission
local ENTRAILS = {
	kind = ROPE, mat = "guts", n = 16, rate = 12, dur = 2, bursts = { { 1, 12 }, { 1.35, 12 } },
	hb = 10, offl = V( 2, 0, 0 ), vl = { V( 5, 0, 0 ), V( 15, 0, 0 ) }, r = { 2.75, 3.25 },
	lifeRemap = { 2, 4, 2 }, g = -350, drag = 0.05, lock = 0.1, floor = true, texel = 0.04,
}
local ENTRAILS_LOWER = Merge( ENTRAILS, { hb = 1 } )

local function FullBody( hb, inst, rate, dur, r, vl )
	return { kind = SPRITE, mat = "splash", n = inst, rate = rate, dur = dur, hb = hb, vl = vl, r = r, re = 2, life = { 0.35, 0.75 }, g = -400, drag = 0.013 }
end

local FB_SIDE = { V( -50, -50, 0 ), V( 50, 50, 50 ) }
local FB_LOW = { V( -25, -25, -50 ), V( 25, 25, 25 ) }

local RECIPES = {
	gore_wound_arterial_spray_1 = { ARTERIAL_BURST, STREAM, SPRAY_5, STREAM_3 },
	gore_wound_arterial_spray_2 = { ARTERIAL_BURST, STREAM, STREAM_3, DRIPS, SPRAY_6 },
	gore_wound_arterial_spray_3 = { ARTERIAL_BURST, ARTERIAL_DRIP, DRIPS },

	gore_wound_abdomen_through = { GUT_DRIP, ABDOMEN_SPURT },
	gore_wound_abdomen_through_2 = { Merge( GUT_DRIP, { hb = 1, w = { 1.5, 2.5 } } ), ABDOMEN_SPURT, ENTRAILS },

	gore_wound_back = {
		{ kind = SPRITE, mat = "splash", n = 6, hb = 12, vl = { V( -30, -20, 20 ), V( -10, 20, 50 ) }, r = { 3, 4 }, re = 3, life = { 0.45, 0.75 }, g = -400, drag = 0.013 },
		{ kind = STREAK, mat = "drop", rate = 35, dur = 2, hb = 12, vl = { V( -15, 0, 0 ), V( -15, 0, 0 ) }, w = { 2, 3 }, life = { 0.65, 0.75 }, g = -700, drag = 0.025 },
	},
	gore_wound_back_lower = {
		{ kind = SPRITE, mat = "splash", n = 8, hb = 9, vl = { V( -70, -40, -10 ), V( -10, 40, 100 ) }, r = { 2, 5 }, re = 3, life = { 0.45, 0.75 }, g = -400, drag = 0.013 },
		{ kind = STREAK, mat = "drop", rate = 25, dur = 2, hb = 9, vl = { V( -35, 0, 0 ), V( -25, 0, 0 ) }, w = { 1.5, 2 }, life = { 0.65, 0.75 }, g = -800, drag = 0.025 },
	},

	gore_wound_brain = {
		Merge( STREAM, { vl = { V( 190, -80, -80 ), V( 290, 80, 80 ) }, vw = false } ),
		SPURT_GENERIC,
		{ kind = STREAK, mat = "drop", rate = 30, dur = 2, vl = { V( 18, 0, 0 ), V( 27, 0, 0 ) }, w = { 1, 1.5 }, life = { 0.6, 0.8 }, g = -800, drag = 0.025 },
		STREAM_3,
		SPURT_GENERIC_2,
	},
	gore_wound_jaw = {
		{ kind = STREAK, mat = "drop", rate = 30, dur = 4, vl = { V( 18, 0, 0 ), V( 27, 0, 0 ) }, w = { 1, 1.5 }, life = { 0.6, 0.8 }, g = -800, drag = 0.025 },
		GOOP, SPURT_GENERIC,
	},
	gore_wound_jaw2 = {
		{ kind = STREAK, mat = "drop", rate = 10, dur = 4, vl = { V( 17, 0, 0 ), V( 25, 0, 0 ) }, w = { 1, 1.5 }, life = { 0.6, 0.8 }, g = -800, drag = 0.025 },
		GOOP, SPURT_GENERIC, ARTERIAL_DRIP, ARTERIAL_DRIP,
	},

	gore_wound_fullbody_1 = {
		FullBody( 11, 12, 50, 1, { 4, 6 }, { V( -50, -50, 50 ), V( 50, 50, 100 ) } ),
		FullBody( 10, 12, 50, 0.2, { 5, 6 }, { V( -50, -50, 50 ), V( 50, 50, 100 ) } ),
		FullBody( 17, 6, 25, 0.5, { 3, 4 }, FB_SIDE ),
		FullBody( 26, 6, 25, 0.5, { 3, 4 }, FB_SIDE ),
	},
	gore_wound_fullbody_2 = {
		FullBody( 14, 12, 50, 1, { 5, 6 }, { V( -50, -50, -50 ), V( 50, 50, 50 ) } ),
		FullBody( 25, 6, 25, 0.5, { 3, 4 }, FB_SIDE ),
	},
	gore_wound_fullbody_3 = { FullBody( 10, 12, 50, 2, { 4, 6 }, FB_LOW ), ENTRAILS_LOWER },
	gore_wound_fullbody_4 = { FullBody( 10, 12, 50, 2, { 4, 6 }, { V( -25, -25, 20 ), V( 25, 25, 80 ) } ) },
	gore_wound_fullbody_3_entrails = { FullBody( 10, 12, 50, 2, { 4, 6 }, FB_LOW ), ENTRAILS_LOWER },

	gore_wound_belly_left = {
		{ kind = SPRITE, mat = "splash", rate = 45, dur = 2, hb = 2, vl = { V( -10, 10, 0 ), V( 10, 20, 10 ) }, r = { 3, 6 }, re = 2, life = { 0.35, 0.9 }, g = -200, drag = 0.025 },
		{ kind = SPRITE, mat = "splash", n = 10, hb = 2, vl = { V( -35, -10, 10 ), V( 35, 10, 120 ) }, r = { 3, 6 }, re = 2, life = { 0.4, 0.8 }, g = -400, drag = 0.025 },
		Merge( GOOP, { hb = 2, vl = false, vs = false } ),
	},
	gore_wound_belly_right = {
		{ kind = STREAK, mat = "drop", rate = 45, dur = 2, hb = 0, vl = { V( -10, -20, 0 ), V( 10, -10, 10 ) }, w = { 1.5, 2 }, life = { 0.45, 0.8 }, g = -600, drag = 0.025 },
		Merge( GOOP, { hb = 0, vl = false, vs = false } ),
		{ kind = SPRITE, mat = "splash", n = 10, hb = 0, vl = { V( -35, -10, 10 ), V( 35, 10, 120 ) }, r = { 3, 6 }, re = 2, life = { 0.4, 0.8 }, g = -400, drag = 0.025 },
	},
	gore_wound_groin = { Merge( GUT_DRIP, { hb = 1, hbScale = 1, vl = false, w = { 1.5, 2.5 }, taper = false } ), GROIN_SPURT },
	gore_wound_groin_2 = { Merge( GUT_DRIP, { hb = 1, hbScale = 1, vl = false, w = { 1.5, 2.5 }, taper = false } ), GROIN_SPURT, ENTRAILS_LOWER },

	-- Oriented so -X points along the bullet (VectorAngles( -force ))
	blood_impact_headshot_01 = {
		{ kind = SPRITE, mat = "chunk", n = 12, vl = { V( -120, 0, 80 ), V( -50, 0, 170 ) }, vs = 50, r = { 1, 2.5 }, life = { 0.5, 1 }, g = -405, drag = 0.013 },
		{ kind = SPRITE, mat = "chunk", n = 16, vl = { V( -90, 0, 70 ), V( -50, 0, 190 ) }, vs = 80, r = { 0.25, 2 }, life = { 0.2, 1.4 }, g = -450, drag = 0.013 },
		{ kind = SPRITE, mat = "drop", n = 44, vl = { V( -190, 0, 20 ), V( -130, 0, 100 ) }, vs = 150, r = { 0.2, 1.7 }, life = { 0.1, 0.7 }, g = -400, drag = 0.013, col = { 40, 70 } },
		{ kind = SPRITE, mat = "cloud", n = 25, vl = { V( -420, -80, -15 ), V( 0, 80, 180 ) }, r = { 2, 4 }, re = 2, life = { 0.2, 0.8 }, g = -500, drag = 0.025 },
		{ kind = SPRITE, mat = "splash", n = 1, vl = { V( -160, -35, 90 ), V( -50, 35, 110 ) }, vs = 40, r = { 5, 6 }, life = { 0.9, 1.3 }, g = -405, drag = 0.013 },
		{ kind = SPRITE, mat = "cloud", n = 8, vl = { V( -385, -40, 44 ), V( -115, 40, 170 ) }, vs = 100, r = { 7, 10 }, re = 2, life = { 0.6, 0.8 }, g = -400, drag = 0.025, a = { 140, 190 } },
		{ kind = SPRITE, mat = "splash", n = 32, vl = { V( -200, -50, 40 ), V( -110, 50, 150 ) }, vs = 180, r = { 0.5, 1.5 }, life = { 0.2, 0.7 }, g = -405, drag = 0.013 },
		{ kind = SPRITE, mat = "cloud", n = 1, vl = { V( -75, 0, 0 ), V( -75, 0, 0 ) }, r = { 16, 16 }, re = 1.5, life = { 0.15, 0.35 }, g = -205, a = { 200, 220 } },
		{ kind = STREAK, mat = "drop", n = 20, vl = { V( 100, -100, -100 ), V( 300, 100, 100 ) }, w = { 0.5, 1.5 }, life = { 0.25, 1 }, g = -400, drag = 0.025 },
	},

	blood_gib_1 = {
		{ kind = SPRITE, mat = "splash", n = 5, rate = 32, dur = 1.5, hb = -1, vw = { V( -10, -10, -10 ), V( 10, 10, 80 ) }, r = { 1, 4 }, re = 5, life = { 0.34, 1 }, g = -600, drag = 0.025, lock = true },
		{ kind = SPRITE, mat = "cloud", n = 3, rate = 15, dur = 1, hb = -1, vw = { V( -10, -10, -10 ), V( 10, 10, 80 ) }, r = { 4, 8 }, re = 3, life = { 0.34, 1 }, g = -500, drag = 0.025, lock = true, a = { 120, 180 } },
	},
}

-- Unknown effect names from custom wound scripts still get something
local DEFAULT_RECIPE = { SPURT_GENERIC, DRIPS }

---- L4D2 particles ----
-- nil = not tried yet, true = works, false = not mounted / GMod couldn't load it
local pcfState = false

if file.Exists( PCF, "GAME" ) then
	
	game.AddParticles( PCF )

	-- blood_fx.pcf redefines blood_impact_red_01 and friends, put GMod's versions back
	if file.Exists( GMOD_BLOOD_PCF, "GAME" ) then game.AddParticles( GMOD_BLOOD_PCF ) end

	for name in pairs( RECIPES ) do PrecacheParticleSystem( name ) end

	pcfState = nil
end

local function TryPCF( create )
	
	if pcfState == false || cvarParticles:GetInt() != 1 then return false end

	local ok, fx = pcall( create )

	if ok && fx && fx.IsValid && fx:IsValid() then

		pcfState = true
		return true
	end

	-- First failure means GMod didn't take the pcf (L4D2 pcfs are a newer DMX version)
	if pcfState == nil then

		pcfState = false
		MsgN( "[L4D2 Infected] particles/blood_fx.pcf couldn't be used, falling back to Lua gore particles" )
	end

	return false

end

---- Lua fallback ----
local effects = {}

local function RandVec( range )
	
	local lo, hi = range[ 1 ], range[ 2 ]

	return math_Rand( lo.x, hi.x ), math_Rand( lo.y, hi.y ), math_Rand( lo.z, hi.z )

end

-- Smooth noise for rope streams so consecutive nodes make a wavy stream instead of a zig-zag
local function SmoothVec( range, t, phase, freq )
	
	local lo, hi = range[ 1 ], range[ 2 ]
	local function N( p ) return 0.5 + 0.3 * math_sin( t * freq + p ) + 0.2 * math_sin( t * freq * 2.3 + p * 1.7 ) end

	return lo.x + ( hi.x - lo.x ) * N( phase[ 1 ] ), lo.y + ( hi.y - lo.y ) * N( phase[ 2 ] ), lo.z + ( hi.z - lo.z ) * N( phase[ 3 ] )

end

local function GetLightTint( pos )
	
	local c = render.GetLightColor( pos )
	local lum = math_min( math_max( c.x, c.y, c.z ), 1 )

	return 0.45 + 0.55 * lum

end

-- Control point = where the effect is attached, like the PATTACH modes EmitWoundParticles uses
local function UpdateControlPoint( fx )
	
	local ent = fx.ent

	if fx.fixed then return true end

	if !IsValid( ent ) then return false end

	if fx.att then

		local a = ent:GetAttachment( fx.att )

		if !a then return false end

		fx.pos, fx.ang = a.Pos, a.Ang
	else
		fx.pos, fx.ang = ent:GetPos(), ent:GetAngles()
	end

	return true

end

-- Position on Model Random: random point inside a hitbox, -1 = any hitbox
local function HitboxPoint( ent, hb, scale )
	
	local set = ent:GetHitboxSet() || 0
	local count = ent:GetHitBoxCount( set ) || 0

	if count <= 0 then

		local mins, maxs = ent:OBBMins(), ent:OBBMaxs()

		return ent:LocalToWorld( Vector( math_Rand( mins.x, maxs.x ), math_Rand( mins.y, maxs.y ), math_Rand( mins.z, maxs.z ) ) * 0.5 )
	end

	if hb < 0 || hb >= count then hb = math_random( 0, count - 1 ) end

	local bone = ent:GetHitBoxBone( hb, set )
	local mins, maxs = ent:GetHitBoxBounds( hb, set )
	local m = bone && ent:GetBoneMatrix( bone )

	if !m || !mins then return ent:WorldSpaceCenter() end

	local lp = Vector( math_Rand( mins.x, maxs.x ), math_Rand( mins.y, maxs.y ), math_Rand( mins.z, maxs.z ) ) * scale

	return LocalToWorld( lp, angle_zero, m:GetTranslation(), m:GetAngles() )

end

local function SpawnPos( fx, L )
	
	local pos

	if L.hb && IsValid( fx.ent ) then
		pos = HitboxPoint( fx.ent, L.hb, L.hbScale || 1 )
	else
		pos = fx.pos
	end

	if L.off && L.off > 0 then pos = pos + VectorRand() * math_Rand( 0, L.off ) end

	if L.offl then pos = pos + fx.ang:Forward() * L.offl.x end

	return pos

end

local function SpawnVel( fx, L, state, t )
	
	local vel = Vector( 0, 0, 0 )

	if L.vl then

		local x, y, z

		if L.smooth then
			x, y, z = SmoothVec( L.vl, t, state.phase, L.smooth )
		else
			x, y, z = RandVec( L.vl )
		end

		-- Particle local space: X forward, Y left, Z up
		local ang = fx.ang
		vel = ang:Forward() * x - ang:Right() * y + ang:Up() * z
	end

	if L.vs then vel = vel + VectorRand():GetNormalized() * math_Rand( 0, L.vs ) end

	if L.vw then vel = vel + Vector( RandVec( L.vw ) ) end

	if L.lock && IsValid( fx.ent ) then vel = vel + fx.ent:GetVelocity() end

	return vel

end

local function DropCollider( fx )
	
	return function( part, hitPos, hitNormal )
		
		if fx.decals < MAX_DECALS then

			fx.decals = fx.decals + 1
			util.Decal( "Blood", hitPos + hitNormal, hitPos - hitNormal )
		end

		part:SetDieTime( 0 )

	end

end

local function EmitSprite( fx, L, state, t )
	
	if !fx.emitter then return end

	local pos = SpawnPos( fx, L )
	local p = fx.emitter:Add( SPRITE_MATS[ L.mat ] || SPRITE_MATS.splash, pos )

	if !p then return end

	local vel = SpawnVel( fx, L, state, t )
	local col = L.col || ( L.kind == STREAK && { 60, 90 } || { 70, 120 } )
	local a = L.a || { 220, 255 }
	local red = math_Rand( col[ 1 ], col[ 2 ] ) * fx.tint
	local taper = 1

	if L.taper then taper = 1 + ( L.taper[ 2 ] - 1 ) * math_min( t / L.taper[ 1 ], 1 ) end

	p:SetVelocity( vel )
	p:SetDieTime( math_Rand( L.life[ 1 ], L.life[ 2 ] ) )
	p:SetStartAlpha( math_Rand( a[ 1 ], a[ 2 ] ) )
	p:SetEndAlpha( 0 )
	p:SetColor( red, red * 0.04, red * 0.04 )
	p:SetGravity( Vector( 0, 0, L.g || 0 ) )
	p:SetAirResistance( ( L.drag || 0 ) * 30 )

	if L.kind == STREAK then
		
		local w = math_Rand( L.w[ 1 ], L.w[ 2 ] ) * taper

		p:SetStartSize( w )
		p:SetEndSize( w * 0.7 )
		p:SetStartLength( 8 )
		p:SetEndLength( 8 + vel:Length() * 0.05 + math.abs( L.g || 0 ) * 0.03 )
		p:SetCollide( true )
		p:SetBounce( 0 )
		p:SetCollideCallback( fx.onCollide )
	
	else
	
		local r = math_Rand( L.r[ 1 ], L.r[ 2 ] ) * taper

		p:SetStartSize( r )
		p:SetEndSize( r * ( L.re || 1 ) )
		p:SetRoll( math_Rand( 0, 360 ) )
		p:SetRollDelta( math_Rand( -2, 2 ) )
	
	end


end

local function EmitNode( fx, L, state, t )
	
	local pos = SpawnPos( fx, L )
	local life

	if L.lifeRemap then
		-- Creation time 0..x maps to lifetime a..b
		local rm = L.lifeRemap
		life = rm[ 2 ] + ( rm[ 3 ] - rm[ 2 ] ) * math_min( t / rm[ 1 ], 1 )
	else
		life = math_Rand( L.life[ 1 ], L.life[ 2 ] )
	end

	local node = {
		pos = pos, vel = SpawnVel( fx, L, state, t ),
		born = CurTime(), life = life,
		r = math_Rand( L.r[ 1 ], L.r[ 2 ] ),
		a = L.a && math_Rand( L.a[ 1 ], L.a[ 2 ] ) || 255,
	}

	if L.floor then

		local tr = util.TraceLine( { start = pos + Vector( 0, 0, 4 ), endpos = pos - Vector( 0, 0, 256 ), mask = MASK_SOLID_BRUSHONLY } )
		node.floor = tr.Hit && tr.HitPos.z || -math.huge
	end

	local nodes = state.nodes
	nodes[ #nodes + 1 ] = node

end

local function Emit( fx, L, state, t, count )
	
	for _ = 1, count do
		
		if L.kind == ROPE then
			EmitNode( fx, L, state, t )
		else
			EmitSprite( fx, L, state, t )
		end

	end

	

end

-- Returns true while the layer still has something to emit
local function RunEmitters( fx, L, state, t, alive )
	
	if !alive then return false end

	local pending = false

	if L.n && !state.instDone then

		state.instDone = true
		Emit( fx, L, state, t, L.n )
	end

	if L.bursts then

		for i, b in ipairs( L.bursts ) do
			
			if !state.bursts[ i ] then

				if t >= b[ 1 ] then
					state.bursts[ i ] = true
					Emit( fx, L, state, t, b[ 2 ] )
				else
					pending = true
				end

			end

		end

	end

	if L.rate then

		local target = math_floor( math_min( t, L.dur ) * L.rate )

		if target > state.emitted then

			Emit( fx, L, state, t, target - state.emitted )
			state.emitted = target
		end

		if t < L.dur then pending = true end
	end

	return pending

end

local function SimulateRope( fx, L, state, dt, boneDelta )
	
	local nodes = state.nodes
	local now = CurTime()
	local damp = ( 1 - ( L.drag || 0 ) ) ^ ( dt * 30 )
	local g = ( L.g || 0 ) * dt
	local j = 0

	for i = 1, #nodes do
		local n = nodes[ i ]
		local age = now - n.born

		if age < n.life then

			local vel = n.vel * damp
			vel.z = vel.z + g
			n.vel = vel

			local pos = n.pos + vel * dt

			-- Lock to Bone: follow the body for the start of the node's life
			if boneDelta && L.lock then

				local lockTime = L.lock * n.life

				if age < lockTime then pos = pos + boneDelta * ( 1 - age / lockTime ) end
			end

			if n.floor && pos.z < n.floor + n.r then

				pos.z = n.floor + n.r
				vel.z = 0
				vel.x, vel.y = vel.x * 0.8, vel.y * 0.8
			end

			n.pos = pos

			j = j + 1
			nodes[ j ] = n
		end

	end

	for i = #nodes, j + 1, -1 do nodes[ i ] = nil end

end

local function RemoveEffect( i )
	
	local fx = effects[ i ]

	if fx.emitter then fx.emitter:Finish() end

	table.remove( effects, i )

end

local function StartFallback( name, ent, pos, ang, att )
	
	local recipe = RECIPES[ name ] || DEFAULT_RECIPE

	while #effects >= MAX_EFFECTS do RemoveEffect( 1 ) end

	local fx = {
		ent = ent, att = att, fixed = pos != nil,
		pos = pos || ent:GetPos(), ang = ang || ent:GetAngles(),
		born = CurTime(), recipe = recipe, layers = {}, decals = 0,
	}

	UpdateControlPoint( fx )

	fx.onCollide = DropCollider( fx )
	fx.tint = GetLightTint( fx.pos )
	fx.emitter = ParticleEmitter( fx.pos, false )

	for i, L in ipairs( recipe ) do
		fx.layers[ i ] = {
			emitted = 0, bursts = {}, nodes = {}, active = true,
			phase = { math_Rand( 0, 6.28 ), math_Rand( 0, 6.28 ), math_Rand( 0, 6.28 ) },
		}
	end

	effects[ #effects + 1 ] = fx

	return fx

end

local function ThinkEffect( fx, now, dt )
	
	local alive = UpdateControlPoint( fx )
	local t = now - fx.born
	local busy = false

	if fx.emitter then fx.emitter:SetPos( fx.pos ) end

	-- Bone movement for ropes that stick to the body for a bit
	local boneDelta

	if IsValid( fx.ent ) then

		local p = fx.ent:WorldSpaceCenter()

		if fx.lastCenter then boneDelta = p - fx.lastCenter end

		fx.lastCenter = p
	end

	for i, L in ipairs( fx.recipe ) do
		local state = fx.layers[ i ]

		if state.active then state.active = RunEmitters( fx, L, state, t, alive ) end

		if L.kind == ROPE then

			SimulateRope( fx, L, state, dt, boneDelta )

			if #state.nodes > 0 then busy = true end
		end

		if state.active then busy = true end
	end

	return busy

end

local function DrawRope( fx, L, state, now )
	
	local nodes = state.nodes
	local count = #nodes

	if count < 2 then return end

	local guts = L.mat == "guts"
	local tint = fx.tint
	local col

	if guts then
		local c = 255 * math_min( tint, 0.85 )
		col = Color( c, c, c, 255 )
	else
		col = Color( 110 * tint, 4, 4, 255 )
	end

	render.SetMaterial( guts && gutsMat || streamMat )
	render.StartBeam( count )

	local v, prev = 0, nodes[ 1 ].pos
	local texel = L.texel || 0.1

	for i = 1, count do
		local n = nodes[ i ]
		local age = now - n.born
		local left = n.life - age
		local w = n.r * 2

		if guts then
			-- Opaque, so shrink instead of fading
			if left < 0.25 then w = w * math_max( left / 0.25, 0 ) end
		else
			-- Radius Scale 0.2 -> 1 over 0.25s, then down to 0.25 after 0.5s
			if age < 0.25 then
				w = w * ( 0.2 + 0.8 * age / 0.25 )
			elseif age > 0.5 then
				w = w * math_max( 1 - 0.75 * ( age - 0.5 ) / math_max( n.life - 0.5, 0.01 ), 0.25 )
			end

			col.a = n.a * math_min( left / 0.25, 1 )
		end

		v = v + n.pos:Distance( prev ) * texel
		prev = n.pos

		render.AddBeam( n.pos, w, v, col )
	end

	render.EndBeam()

end

local function DrawRopes( opaque )
	
	if #effects == 0 then return end

	local now = CurTime()

	for _, fx in ipairs( effects ) do
		
		for i, L in ipairs( fx.recipe ) do
			
			if L.kind == ROPE && ( L.mat == "guts" ) == opaque then DrawRope( fx, L, fx.layers[ i ], now ) end
		
		end

	end

end

hook.Add( "Think", "L4D2InfectedMat_Gore", function()
	
	if #effects == 0 then return end

	local now, dt = CurTime(), FrameTime()

	if dt <= 0 then return end

	for i = #effects, 1, -1 do
		
		if !ThinkEffect( effects[ i ], now, dt ) then RemoveEffect( i ) end
	
	end

end )

hook.Add( "PostDrawOpaqueRenderables", "L4D2InfectedMat_Gore", function( depth, sky )
	
	if depth || sky then return end

	DrawRopes( true )

end )

hook.Add( "PostDrawTranslucentRenderables", "L4D2InfectedMat_Gore", function( depth, sky )
	
	if depth || sky then return end

	DrawRopes( false )

end )

-- Effects started on the infected keep going on its ragdoll
hook.Add( "CreateClientsideRagdoll", "L4D2InfectedMat_Gore", function( owner, ragdoll )
	
	if !IsValid( ragdoll ) then return end

	for _, fx in ipairs( effects ) do
		
		if fx.ent == owner then

			fx.ent = ragdoll
			fx.lastCenter = nil

			if fx.attName then

				local att = ragdoll:LookupAttachment( fx.attName )
				fx.att = ( att && att > 0 ) && att || nil

				if !fx.att then fx.fixed = true end
			end

		end

	end

end )

---- API ----
local function PickEffect( entry )
	
	local list = entry.particles

	if !list || #list == 0 then return end

	-- Same as L4D2: RandomInt( 0, total ) inclusive, so there's a tiny chance of nothing
	local cur = math_random( 0, entry.particleTotal || 0 )

	for _, p in ipairs( list ) do
		cur = cur - p.chance

		if cur < 0 then return p.name end
	end

end

local function LookupAttachment( ent, name )
	
	local att = ent:LookupAttachment( name )

	return ( att && att > 0 ) && att || nil

end

-- C_Infected::EmitWoundParticles, true if something got emitted
function Gore.Emit( ent, entry, force )
	
	if cvarParticles:GetInt() == 0 || !IsValid( ent ) then return false end

	local name = PickEffect( entry )

	if !name then return false end

	local attName = entry.particleAttach

	if attName then

		local att = LookupAttachment( ent, attName )

		if !att then return false end

		if bit_band( entry.type, Wound.TYPE_HEADSHOT ) != 0 then

			-- Headshots spray along the shot from a fixed spot
			local a = ent:GetAttachment( att )

			if !a then return false end

			local ang = ( force:IsZero() && -ent:GetForward() || -force ):Angle()

			if !TryPCF( function() return CreateParticleSystemNoEntity( name, a.Pos, ang ) end ) then StartFallback( name, ent, a.Pos, ang ) end

			return true
		end

		if !TryPCF( function() return CreateParticleSystem( ent, name, PATTACH_POINT_FOLLOW, att ) end ) then

			local fx = StartFallback( name, ent, nil, nil, att )
			fx.attName = attName
		end

		return true
	end

	if !TryPCF( function() return CreateParticleSystem( ent, name, PATTACH_ABSORIGIN_FOLLOW ) end ) then StartFallback( name, ent ) end

	return true

end

-- Gibs from a decapitating wound bleed while they fly
function Gore.GibBleed( gib )
	
	if cvarParticles:GetInt() == 0 || !IsValid( gib ) then return end

	if TryPCF( function() return CreateParticleSystem( gib, "blood_gib_1", PATTACH_ABSORIGIN_FOLLOW ) end ) then return end

	StartFallback( "blood_gib_1", gib )

end

function Gore.Status()
	
	local state = pcfState == true && "L4D2 blood_fx.pcf" || pcfState == nil && "L4D2 blood_fx.pcf (untested)" || "Lua fallback"

	return state, #effects

end

Gore.RECIPES = RECIPES

return Gore
