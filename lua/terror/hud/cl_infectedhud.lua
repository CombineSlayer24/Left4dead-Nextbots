-- cl_infectedhud.lua (client)
-- Infected player HUD for the human Tank, ported from game/client/terror/hud:
--   healthpanel.cpp      HudZombieHealth + Resource/UI/HUD/TankHealth.res
--   abilitytimer.cpp     CHudAbilityTimer + Resource/UI/HUD/AbilityTimerHud.res
--   terrorcrosshair.cpp  zombie crosshair + ability ring
--   frustration.cpp      HudFrustrationMeter + Resource/UI/HUD/FrustrationMeter.res
--   zombieteamdisplay.cpp / zombieteamdisplayplayer.cpp  CHudZombieTeamDisplay + ZombieTeamDisplayPlayer.res
--   vgui_controls/circularprogressbar.cpp
-- Layouts are in 640x480 proportional units, like the .res files.

Terror = Terror or {}
Terror.InfectedHUD = Terror.InfectedHUD or {}
local HUD = Terror.InfectedHUD
local Tank = Terror.Tank
local cv = Tank.cv

local cvHUD = CreateClientConVar( "cl_infected_hud", "1", true, false, "Draw the L4D2 infected HUD while playing as the Tank" )
local cvZombieTeam = CreateClientConVar( "hud_zombieteam", "1", true, false, "Show infected team status on the HUD" )
local cvZombieTeamSelf = CreateClientConVar( "hud_zombieteam_showself", "0", true, false, "Show your own status in the zombie team display" )
local cvCrosshair = GetConVar( "crosshair" )
local cvLimpHealth = GetConVar( "survivor_limp_health" )

local floor, tan, sin = math.floor, math.tan, math.sin

local function LoadMaterial( name )
	local mat = Material( name )
	if mat:IsError() then return nil end
	return mat
end

local MAT = {
	healthBg = LoadMaterial( "vgui/hud/PZ_healthbar_3000" ),
	barGrey = LoadMaterial( "vgui/healthbar_grey" ),
	barWhite = LoadMaterial( "vgui/healthbar_white" ),
	barOutline = LoadMaterial( "vgui/hud/s_healthbar_outline" ),
	duck = LoadMaterial( "vgui/hud/crouch_infected" ),
	chargeBg = LoadMaterial( "vgui/hud/PZ_charge_bg" ),
	chargeTank = LoadMaterial( "vgui/hud/PZ_charge_tank" ),
	chargeMeter = LoadMaterial( "vgui/hud/PZ_charge_meter" ),
	chargeCrosshair = LoadMaterial( "vgui/hud/PZ_charge_crosshair" ),
	crosshairs = LoadMaterial( "sprites/crosshairs" ),
	teamBg = LoadMaterial( "vgui/hud/infected_healthbar_bg_1" ),
	iconSheet = LoadMaterial( "vgui/hud/iconsheet" ),
	voice = LoadMaterial( "voice/icntlk_pl" ),
}

-- ClientScheme fonts ("Stubble bold" on hi-def, "Trade Gothic Bold" otherwise; Windows substitutes if missing)
local fontScaleH
local function UpdateFonts()
	local h = ScrH()
	if fontScaleH == h then return end
	fontScaleH = h
	local face = h >= 720 and "Stubble bold" or "Trade Gothic Bold"
	local s = h / 480
	surface.CreateFont( "TerrorHUD_MenuTitle", { font = face, size = math.max( 8, floor( 18 * s ) ), weight = 400, antialias = true } )
	surface.CreateFont( "TerrorHUD_FrameTitle", { font = face, size = math.max( 8, floor( 18 * s ) ), weight = 700, antialias = true } )
	surface.CreateFont( "TerrorHUD_Default", { font = face, size = math.max( 8, floor( 12 * s ) ), weight = 400, antialias = true } )
	surface.CreateFont( "TerrorHUD_PlayerDisplayName", { font = face, size = math.max( 8, floor( 14 * s ) ), weight = 400, antialias = true } )
end

-- terrorclient.cpp g_HealthColors
local HEALTH_LOW = Color( 161, 25, 25 )
local HEALTH_MEDIUM = Color( 216, 146, 12 )
local HEALTH_HIGH = Color( 10, 177, 50 )

function HUD.GetHealthColor( health, maxHealth )
	local pct = health / math.max( maxHealth, 1 )
	if pct < 0.25 then return HEALTH_LOW end
	local limp = cvLimpHealth and cvLimpHealth:GetFloat() or 40
	if pct < limp / 100 then return HEALTH_MEDIUM end
	return HEALTH_HIGH
end

--------------------------------------------------------------------------------------------------------------
-- CircularProgressBar::DrawCircleSegment, PROGRESS_CCW (the default; both infected rings use it)
--------------------------------------------------------------------------------------------------------------
local SEGMENT_ANGLE = math.pi / 4
local SEGMENTS = {
	{ 0.0,              0.5, 0.0, 1.0, 0.0,  1,  0 },
	{ math.pi * 0.25,   1.0, 0.0, 1.0, 0.5,  0,  1 },
	{ math.pi * 0.5,    1.0, 0.5, 1.0, 1.0,  0,  1 },
	{ math.pi * 0.75,   1.0, 1.0, 0.5, 1.0, -1,  0 },
	{ math.pi,          0.5, 1.0, 0.0, 1.0, -1,  0 },
	{ math.pi * 1.25,   0.0, 1.0, 0.0, 0.5,  0, -1 },
	{ math.pi * 1.5,    0.0, 0.5, 0.0, 0.0,  0, -1 },
	{ math.pi * 1.75,   0.0, 0.0, 0.5, 0.0,  1,  0 },
}

local poly = { {}, {}, {} }

local function SetVert( v, x, y, u, t )
	v.x, v.y, v.u, v.v = x, y, u, t
end

function HUD.DrawCircularProgress( mat, color, x, y, wide, tall, progress )
	if not mat then return end
	local halfW, halfT = wide / 2, tall / 2
	local endRadians = ( 1 - progress ) * math.pi * 2

	surface.SetMaterial( mat )
	surface.SetDrawColor( color )

	for i = 0, 7 do
		local seg = SEGMENTS[ i + 1 ]
		local segMax = seg[ 1 ] + SEGMENT_ANGLE
		if endRadians < segMax then
			SetVert( poly[ 1 ], x + halfW, y + halfT, 0.5, 0.5 )

			local internal = segMax - endRadians
			if internal < SEGMENT_ANGLE then
				internal = SEGMENT_ANGLE - internal
				local odd = i % 2 == 1
				if odd then internal = SEGMENT_ANGLE - internal end
				local t = tan( internal )
				local dx, dy
				if odd then
					dx = ( halfW - halfT * t ) * seg[ 6 ]
					dy = ( halfT - halfW * t ) * seg[ 7 ]
				else
					dx = halfT * t * seg[ 6 ]
					dy = halfW * t * seg[ 7 ]
				end
				SetVert( poly[ 2 ], x + seg[ 2 ] * wide + dx, y + seg[ 3 ] * tall + dy,
					seg[ 2 ] + ( dx / halfW ) * 0.5, seg[ 3 ] + ( dy / halfT ) * 0.5 )
			else
				SetVert( poly[ 2 ], x + halfW + wide * ( seg[ 2 ] - 0.5 ), y + halfT + tall * ( seg[ 3 ] - 0.5 ), seg[ 2 ], seg[ 3 ] )
			end

			SetVert( poly[ 3 ], x + halfW + wide * ( seg[ 4 ] - 0.5 ), y + halfT + tall * ( seg[ 5 ] - 0.5 ), seg[ 4 ], seg[ 5 ] )
			surface.DrawPoly( poly )
		end
	end
end

--------------------------------------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------------------------------------
local scale = 1
local function S( v ) return floor( v * scale + 0.5 ) end

local function DrawImage( mat, x, y, w, h, color )
	if not mat then return end
	surface.SetMaterial( mat )
	surface.SetDrawColor( color )
	surface.DrawTexturedRect( x, y, w, h )
end

-- vgui DrawTexturedSubRect with u0 = v0 = 0, v1 = 1
local function DrawSubRect( mat, x0, y0, x1, y1, color, u1 )
	if not mat or x1 <= x0 then return end
	surface.SetMaterial( mat )
	surface.SetDrawColor( color )
	surface.DrawTexturedRectUV( x0, y0, x1 - x0, y1 - y0, 0, 0, u1, 1 )
end

local WHITE = Color( 255, 255, 255, 255 )
local ABILITY_CHARGING = Color( 127, 127, 127, 255 )
local ABILITY_READY = Color( 255, 255, 255, 255 )

-- C_BaseAbility::GetTimerPercent for the Tank's rock throw; nil when the Tank has no throw
function HUD.GetAbilityPercent( ply )
	if not cv.throw_allow:GetBool() then return nil end
	local ready = ply:GetNW2Float( "TankThrowReady", 0 )
	local now = CurTime()
	if ready <= now then return 1 end
	local interval = math.max( cv.throw_interval:GetFloat(), 0.1 )
	return math.Clamp( 1 - ( ready - now ) / interval, 0, 1 )
end

local function AbilityColor( progress )
	return progress < 1 and ABILITY_CHARGING or ABILITY_READY
end

--------------------------------------------------------------------------------------------------------------
-- HudZombieHealth (TankHealth.res): xpos r387, ypos r100, 400x100
--------------------------------------------------------------------------------------------------------------
-- HealthPanel::Paint, old style (infected HUD); "inset" defaults to 2 proportional
local function PaintHealthBar( x, y, wide, tall, health, maxHealth )
	DrawSubRect( MAT.barGrey, x, y, x + wide, y + tall, WHITE, 1 )

	local healthColor = HUD.GetHealthColor( health, maxHealth )
	if health > 0 then
		DrawSubRect( MAT.barOutline, x, y, x + wide, y + tall, healthColor, 1 )
	end

	local inset = S( 2 )
	local bx, by = x + inset, y + inset
	wide, tall = wide - inset * 2, tall - inset * 2

	local pct = math.Clamp( health / math.max( maxHealth, 1 ), 0.03, 1 )
	if health <= 0 then pct = 0 end
	local x1 = floor( wide * pct )
	pct = wide > 0 and x1 / wide or 0
	DrawSubRect( MAT.barWhite, bx, by, bx + x1, by + tall, healthColor, pct )
end

local function PaintHealthPanel( ply, sw, sh )
	local px, py = sw - S( 387 ), sh - S( 100 )

	DrawImage( MAT.healthBg, px + S( 110 ), py, S( 300 ), S( 100 ), WHITE )

	local health = math.max( ply:Health(), 0 )
	PaintHealthBar( px + S( 112 ), py + S( 69 ), S( 278 ), S( 13 ), health, ply:GetMaxHealth() )

	if ply:Crouching() then
		DrawImage( MAT.duck, px + S( 320 ), py + S( 42 ), S( 25 ), S( 25 ), WHITE )
	end

	draw.SimpleText( tostring( health ), "TerrorHUD_MenuTitle", px + S( 335 + 50 ), py + S( 49 + 20 ),
		WHITE, TEXT_ALIGN_RIGHT, TEXT_ALIGN_BOTTOM )
end

--------------------------------------------------------------------------------------------------------------
-- CHudAbilityTimer (AbilityTimerHud.res): xpos r72, ypos r120, 80x70; hidden in third person
--------------------------------------------------------------------------------------------------------------
local function PaintAbilityTimer( sw, sh, progress )
	if Tank.IsInThirdPersonView and Tank.IsInThirdPersonView() then return end

	local px, py = sw - S( 72 ), sh - S( 120 )
	local color = AbilityColor( progress )

	-- the 80x80 background is clipped by the 80x70 panel
	render.SetScissorRect( px, py, px + S( 80 ), py + S( 70 ), true )
	DrawImage( MAT.chargeBg, px, py, S( 80 ), S( 80 ), WHITE )
	DrawImage( MAT.chargeTank, px + S( 10 ), py + S( 10 ), S( 60 ), S( 60 ), color )
	HUD.DrawCircularProgress( MAT.chargeMeter, color, px + S( 10 ), py + S( 10 ), S( 60 ), S( 60 ), progress )
	render.SetScissorRect( 0, 0, 0, 0, false )
end

--------------------------------------------------------------------------------------------------------------
-- CHudTerrorCrosshair: PZ_crosshair_open (sprites/crosshairs 32,32 32x32) + ability ring (ability_size 17)
--------------------------------------------------------------------------------------------------------------
local CROSSHAIR_SIZE = 32
local ABILITY_SIZE = 17

local function PaintCrosshair( sw, sh, progress )
	if cvCrosshair and not cvCrosshair:GetBool() then return end

	local x = floor( sw / 2 - CROSSHAIR_SIZE / 2 )
	local y = floor( sh / 2 - CROSSHAIR_SIZE / 2 )

	if MAT.crosshairs then
		surface.SetMaterial( MAT.crosshairs )
		surface.SetDrawColor( WHITE )
		surface.DrawTexturedRectUV( x, y, CROSSHAIR_SIZE, CROSSHAIR_SIZE, 0.25, 0.25, 0.5, 0.5 )
	end

	if progress then
		local size = CROSSHAIR_SIZE + 2 * ABILITY_SIZE
		HUD.DrawCircularProgress( MAT.chargeCrosshair, AbilityColor( progress ),
			x - ABILITY_SIZE, y - ABILITY_SIZE, size, size, progress )
	end
end

--------------------------------------------------------------------------------------------------------------
-- HudFrustrationMeter (FrustrationMeter.res): xpos 10, ypos c0, 300x84
--------------------------------------------------------------------------------------------------------------
local frustColor = Color( 255, 255, 255, 255 )
local lightColor = Color( 255, 255, 255, 255 )
local darkColor = Color( 255, 255, 255, 255 )

local function ScaleColor( out, c, percent )
	out.r = math.Clamp( c.r * percent, 0, 255 )
	out.g = math.Clamp( c.g * percent, 0, 255 )
	out.b = math.Clamp( c.b * percent, 0, 255 )
	out.a = c.a
	return out
end

-- finalemeter.cpp DrawBar (vgui filled rects exclude x2/y2)
local function DrawBar( x1, y1, x2, y2, c, percent )
	local wide, tall = x2 - x1, y2 - y1
	if wide > tall then
		x2 = x1 + floor( wide * percent )
	else
		y1 = y1 + floor( tall * ( 1 - percent ) )
	end
	surface.SetDrawColor( c )
	surface.DrawRect( x1, y1, x2 - x1, y2 - y1 )

	if wide > 2 and tall > 2 and c.a == 255 then
		surface.SetDrawColor( ScaleColor( lightColor, c, 1.25 ) )
		surface.DrawLine( x1, y1, x2, y1 )
		surface.DrawLine( x1, y1, x1, y2 )
		surface.SetDrawColor( ScaleColor( darkColor, c, 0.75 ) )
		surface.DrawLine( x1, y2, x2, y2 )
		surface.DrawLine( x2, y1, x2, y2 )
	end
end

local function DrawLabel( text, font, x, y, tall )
	draw.SimpleText( text, font, x, y + tall / 2, WHITE, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER )
end

local function PaintFrustration( ply, sh )
	if not cv.frustration:GetBool() then return end
	local frustration = ply:GetNW2Float( "TankFrustration", 0 )
	if frustration <= 0 or ply:IsOnFire() then return end

	local px, py = S( 10 ), floor( sh / 2 )

	DrawLabel( "ATTACK THE SURVIVORS", "TerrorHUD_FrameTitle", px, py + S( 4 ), S( 20 ) )
	DrawLabel( "You must attack or you will", "TerrorHUD_Default", px, py + S( 22 ), S( 14 ) )
	DrawLabel( "lose control of the Tank", "TerrorHUD_Default", px, py + S( 34 ), S( 14 ) )

	-- CHudFrustrationMeter::UpdateFrustrationBar
	local frac = frustration * 0.01
	local percent = 1 - frac
	local c = 255
	if frac >= cv.frustration_blink_percent:GetFloat() then
		c = floor( 255 * ( 0.5 + 0.5 * sin( CurTime() * cv.frustration_blink_rate:GetFloat() ) ) )
	end
	frustColor.r, frustColor.g, frustColor.b = c, c, c

	-- CFrustrationMeterBarPanel::Paint, east aligned
	local bx, by = px, py + S( 53 )
	local wide, tall = S( 150 ), S( 8 )
	surface.SetDrawColor( frustColor )
	surface.DrawOutlinedRect( bx, by, wide, tall )
	local xStart = 2 + floor( ( wide - 3 ) * ( 1 - percent ) )
	DrawBar( bx + xStart, by + 2, bx + wide - 3, by + tall - 3, frustColor, 1 )

	DrawLabel( "CONTROL", "TerrorHUD_Default", px, py + S( 63 ), S( 12 ) )
end

--------------------------------------------------------------------------------------------------------------
-- CHudZombieTeamDisplay (hudlayout.res): xpos 0, ypos r75, HorizPanelSpacing 140, 3 panels
-- L4D2 skips fake clients here; infected bots are shown too, since in GMod they're most of the team
--------------------------------------------------------------------------------------------------------------
local MAX_ZOMBIE_TEAM_DISPLAY_PLAYERS = 3
local TEAM_BG_COLOR = Color( 64, 64, 64, 255 )
local teamImages = {}
local teamList = {}

-- icon_skull (mod_textures.txt): vgui/hud/iconsheet 320,192 64x64 of 512x512
local SKULL_U0, SKULL_V0, SKULL_U1, SKULL_V1 = 320 / 512, 192 / 512, 384 / 512, 256 / 512

local function TeamImage( class )
	local mat = teamImages[ class ]
	if mat == nil then
		mat = LoadMaterial( "vgui/hud/ZombieTeamImage_" .. class ) or false
		teamImages[ class ] = mat
	end
	return mat or nil
end

function HUD.IsInfectedTeam( ply )
	return IsValid( ply ) and ply:IsPlayer() and ( Terror.InfectedTeam.IsMember( ply ) or ply:GetNW2Bool( "TerrorTank", false ) )
end

-- CHudZombieTeamDisplay::OnTick, panels in player index order
function HUD.GetZombieTeam( localPlayer )
	local count = 0
	local localIndex = localPlayer:EntIndex()
	local showSelf = cvZombieTeamSelf:GetBool()
	for _, ply in ipairs( player.GetAll() ) do
		if count >= MAX_ZOMBIE_TEAM_DISPLAY_PLAYERS then break end
		if HUD.IsInfectedTeam( ply ) and ( showSelf or ply:EntIndex() ~= localIndex ) then
			count = count + 1
			teamList[ count ] = ply
		end
	end
	for i = count + 1, #teamList do teamList[ i ] = nil end
	return teamList
end

-- CHudZombieTeamDisplayPlayer::Update + Paint, children in zpos order
local function PaintZombieTeamPlayer( ply, px, py )
	local alive = ply:Alive()
	local entry = Terror.InfectedTeam.Get( ply )
	local class = entry and entry.class or ""
	if class == "" and ply:GetNW2Bool( "TerrorTank", false ) then class = "Tank" end

	if not alive and MAT.iconSheet then
		surface.SetMaterial( MAT.iconSheet )
		surface.SetDrawColor( WHITE )
		surface.DrawTexturedRectUV( px + S( 8 ), py + S( 24 ), S( 24 ), S( 24 ), SKULL_U0, SKULL_V0, SKULL_U1, SKULL_V1 )
	end

	DrawImage( MAT.teamBg, px, py + S( 10 ), S( 128 ), S( 64 ), TEAM_BG_COLOR )

	if alive then
		local maxHealth = entry and entry.maxHealth > 0 and entry.maxHealth or ply:GetMaxHealth()
		PaintHealthBar( px + S( 38 ), py + S( 41 ), S( 86 ), S( 12 ), math.max( ply:Health(), 0 ), maxHealth )

		-- AbilityProgress: no ring for Hunters
		if class ~= "Hunter" then
			local progress = class == "Tank" and HUD.GetAbilityPercent( ply ) or 0
			HUD.DrawCircularProgress( MAT.chargeMeter, WHITE, px + S( 2 ), py + S( 18 ), S( 36 ), S( 36 ), progress or 0 )
		end

		local img = class ~= "" and TeamImage( class )
		if img then DrawImage( img, px + S( 9 ), py + S( 23 ), S( 24 ), S( 24 ), WHITE ) end
	end

	-- NameLabel, west aligned and clipped to its 120x12 box
	local nx, ny = px + S( 13 ), py + S( 55 )
	render.SetScissorRect( nx, ny, nx + S( 120 ), ny + S( 12 ), true )
	draw.SimpleText( ply:Nick(), "TerrorHUD_PlayerDisplayName", nx, ny + S( 12 ) / 2, WHITE, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER )
	render.SetScissorRect( 0, 0, 0, 0, false )

	-- Voice (voice_player is an L4D_Icons font glyph; GMod's talk icon stands in)
	if ply:IsSpeaking() then DrawImage( MAT.voice, px + S( 38 ), py + S( 14 ), S( 16 ), S( 16 ), WHITE ) end
end

local function PaintZombieTeam( localPlayer, sh )
	if not cvZombieTeam:GetBool() then return end
	local list = HUD.GetZombieTeam( localPlayer )
	local py = sh - S( 75 )
	for i, ply in ipairs( list ) do
		PaintZombieTeamPlayer( ply, S( 140 ) * ( i - 1 ), py )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Hooks
--------------------------------------------------------------------------------------------------------------
local function LocalTank()
	if not cvHUD:GetBool() then return nil end
	local ply = LocalPlayer()
	if IsValid( ply ) and ply:GetNW2Bool( "TerrorTank", false ) then return ply end
	return nil
end

local HIDE = {
	CHudHealth = true,
	CHudBattery = true,
	CHudAmmo = true,
	CHudSecondaryAmmo = true,
	CHudCrosshair = true,
}

hook.Add( "HUDShouldDraw", "Terror.InfectedHUD", function( name )
	if HIDE[ name ] and LocalTank() then return false end
end )

hook.Add( "HUDPaint", "Terror.InfectedHUD", function()
	if not cvHUD:GetBool() then return end
	local ply = LocalPlayer()
	if not HUD.IsInfectedTeam( ply ) then return end

	local sw, sh = ScrW(), ScrH()
	scale = sh / 480
	UpdateFonts()

	PaintZombieTeam( ply, sh )

	if not ply:Alive() or not ply:GetNW2Bool( "TerrorTank", false ) then return end

	local progress = HUD.GetAbilityPercent( ply )

	PaintHealthPanel( ply, sw, sh )
	if progress then PaintAbilityTimer( sw, sh, progress ) end
	PaintCrosshair( sw, sh, progress )
	PaintFrustration( ply, sh )
end )
