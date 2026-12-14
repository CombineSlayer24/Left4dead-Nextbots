-- terrorinfectedvision.lua (shared)
-- Infected player vision (terrorclientmode.cpp): the "infected" color correction plus survivor glows.
--
-- L4D2 blends materials/correction/infected.raw in at +/-0.1 weight per frame while the local player is on the
-- infected team. GMod can't add a client-only color correction from Lua, so the server spawns a real
-- color_correction entity with that LUT for each infected player and only transmits it to that player. If the LUT
-- isn't mounted, the client falls back to an approximation with DrawColorModify.

Terror = Terror or {}
Terror.InfectedVision = Terror.InfectedVision or {}
local Vision = Terror.InfectedVision

local cvVision = CreateConVar( "z_infected_vision", "1", { FCVAR_ARCHIVE, FCVAR_REPLICATED },
	"Infected players see the infected color correction and survivor glows" )

local RAW_FILE = "materials/correction/infected.raw"
-- 0.1 weight per frame at 60fps
local FADE_TIME = 1 / 6

function Vision.IsInfectedPlayer( ply )
	return IsValid( ply ) and ply:IsPlayer() and ply:GetNW2Bool( "TerrorTank", false )
end

if SERVER then
	local hasRaw = file.Exists( RAW_FILE, "GAME" )
	SetGlobal2Bool( "TerrorInfectedCC", hasRaw )

	local corrections = {}

	local function HideFromOthers( cc, owner )
		for _, p in player.Iterator() do
			cc:SetPreventTransmit( p, p ~= owner )
		end
	end

	local function Enable( ply )
		local cc = ents.Create( "color_correction" )
		if not IsValid( cc ) then return end
		cc:SetKeyValue( "filename", RAW_FILE )
		cc:SetKeyValue( "minfalloff", "-1" )
		cc:SetKeyValue( "maxfalloff", "-1" )
		cc:SetKeyValue( "maxweight", "1" )
		cc:SetKeyValue( "fadeInDuration", tostring( FADE_TIME ) )
		cc:SetKeyValue( "fadeOutDuration", tostring( FADE_TIME ) )
		cc:SetKeyValue( "StartDisabled", "1" )
		cc:SetPos( ply:GetPos() )
		cc:Spawn()
		cc:Activate()
		HideFromOthers( cc, ply )
		cc:Fire( "Enable" )
		corrections[ ply ] = cc
	end

	local function Disable( ply )
		local cc = corrections[ ply ]
		corrections[ ply ] = nil
		if IsValid( cc ) then
			cc:Fire( "Disable" )
			SafeRemoveEntityDelayed( cc, FADE_TIME + 0.2 )
		end
	end

	local nextUpdate = 0
	hook.Add( "Think", "Terror.InfectedVision", function()
		local now = CurTime()
		if now < nextUpdate then return end
		nextUpdate = now + 0.2

		local allowed = hasRaw and cvVision:GetBool()
		for ply, cc in pairs( corrections ) do
			if not IsValid( ply ) or not allowed or not Vision.IsInfectedPlayer( ply ) then
				Disable( ply )
			elseif not IsValid( cc ) then
				-- removed by a map cleanup
				corrections[ ply ] = nil
			end
		end

		if not allowed then return end
		for _, ply in player.Iterator() do
			if not corrections[ ply ] and not ply:IsBot() and Vision.IsInfectedPlayer( ply ) then
				Enable( ply )
			end
		end
	end )

	hook.Add( "PlayerInitialSpawn", "Terror.InfectedVision", function( ply )
		for owner, cc in pairs( corrections ) do
			if IsValid( cc ) then cc:SetPreventTransmit( ply, ply ~= owner ) end
		end
	end )

	hook.Add( "PlayerDisconnected", "Terror.InfectedVision", Disable )
	return
end

--------------------------------------------------------------------------------------------------------------
-- Client
--------------------------------------------------------------------------------------------------------------
local cvGlow = CreateClientConVar( "cl_infected_glow", "1", true, false, "Infected players see survivors through walls" )

-- infected.raw fitted with DrawColorModify, only used when the LUT isn't mounted
local CC_FALLBACK = {
	addr = 0.06, addg = 0.0, addb = -0.06,
	brightness = -0.04, contrast = 1.1, colour = 0.85,
	mulr = 0.1, mulg = 0.03, mulb = 0.0,
}
local ccWeight = 0
local ccTab = {}

local function LocalInfected()
	local ply = LocalPlayer()
	return IsValid( ply ) and cvVision:GetBool() and Vision.IsInfectedPlayer( ply )
end

hook.Add( "RenderScreenspaceEffects", "Terror.InfectedVision", function()
	if GetGlobal2Bool( "TerrorInfectedCC", false ) then
		ccWeight = 0
		return
	end

	local step = FrameTime() / FADE_TIME
	ccWeight = math.Clamp( ccWeight + ( LocalInfected() and step or -step ), 0, 1 )
	if ccWeight <= 0 then return end

	local w = ccWeight
	ccTab[ "$pp_colour_addr" ] = CC_FALLBACK.addr * w
	ccTab[ "$pp_colour_addg" ] = CC_FALLBACK.addg * w
	ccTab[ "$pp_colour_addb" ] = CC_FALLBACK.addb * w
	ccTab[ "$pp_colour_brightness" ] = CC_FALLBACK.brightness * w
	ccTab[ "$pp_colour_contrast" ] = 1 + ( CC_FALLBACK.contrast - 1 ) * w
	ccTab[ "$pp_colour_colour" ] = 1 + ( CC_FALLBACK.colour - 1 ) * w
	ccTab[ "$pp_colour_mulr" ] = CC_FALLBACK.mulr * w
	ccTab[ "$pp_colour_mulg" ] = CC_FALLBACK.mulg * w
	ccTab[ "$pp_colour_mulb" ] = CC_FALLBACK.mulb * w
	DrawColorModify( ccTab )
end )

-- Survivor glow colors by health range (C_TerrorPlayer::GetGlowColor)
local GLOW_CRITICAL = Color( 161, 25, 25 )
local GLOW_LOW = Color( 179, 64, 0 )
local GLOW_MEDIUM = Color( 150, 122, 8 )
local GLOW_HIGH = Color( 10, 176, 50 )

local survivorLimpHealth = GetConVar( "survivor_limp_health" )

function Vision.GetSurvivorGlowColor( ply )
	if ply:GetNWBool( "Incapacitated", false ) then return GLOW_CRITICAL end
	local pct = ply:Health() / math.max( ply:GetMaxHealth(), 1 )
	if pct < 0.25 then return GLOW_LOW end
	local limp = survivorLimpHealth and survivorLimpHealth:GetFloat() or 40
	if pct < limp / 100 then return GLOW_MEDIUM end
	return GLOW_HIGH
end

local buckets = {
	[ GLOW_CRITICAL ] = {},
	[ GLOW_LOW ] = {},
	[ GLOW_MEDIUM ] = {},
	[ GLOW_HIGH ] = {},
}

hook.Add( "PreDrawHalos", "Terror.InfectedVision", function()
	if not cvGlow:GetBool() or not LocalInfected() then return end

	for _, list in pairs( buckets ) do
		for i = #list, 1, -1 do list[ i ] = nil end
	end

	local me = LocalPlayer()
	local any = false
	for _, ply in player.Iterator() do
		if ply ~= me and ply:Alive() and not ply:IsDormant() and not Vision.IsInfectedPlayer( ply ) and not Terror.InfectedTeam.IsMember( ply ) then
			local list = buckets[ Vision.GetSurvivorGlowColor( ply ) ]
			list[ #list + 1 ] = ply
			any = true
		end
	end
	if not any then return end

	for color, list in pairs( buckets ) do
		if list[ 1 ] then halo.Add( list, color, 2, 2, 1, true, true ) end
	end
end )
