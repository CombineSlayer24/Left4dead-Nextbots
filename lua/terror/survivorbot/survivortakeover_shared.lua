-- SurvivorBot human spectator accessors (survivorbot.h GetHumanSpectator / HasAHumanSpectator), the idle
-- takeover hint and C_SurvivorBot::ShouldShowVOIPIcon (survivorbotclient.cpp)
if not Terror or not Terror.Survivor then return end
local S = Terror.Survivor

function S.GetHumanSpectator( bot )
	if not IsValid( bot ) or not bot:IsPlayer() then return end
	local human = bot:GetNW2Entity( "L4DHumanSpectator", NULL )
	if IsValid( human ) then return human end
end

function S.HasAHumanSpectator( bot )
	return S.GetHumanSpectator( bot ) ~= nil
end

if SERVER then return end

-- PANEL_TAKEOVER_SURVIVOR_BAR
hook.Add( "HUDPaint", "Terror.SurvivorTakeover", function()
	local ply = LocalPlayer()
	if not IsValid( ply ) or ply:Alive() then return end
	local bot = ply:GetNW2Entity( "L4DSurvivorIdleBot", NULL )
	if not IsValid( bot ) then return end
	local key = string.upper( input.LookupBinding( "+attack" ) or "MOUSE1" )
	draw.SimpleTextOutlined( "Press " .. key .. " to take over " .. bot:Nick(), "Trebuchet24", ScrW() / 2, ScrH() * 0.8,
		color_white, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER, 1, color_black )
end )

-- GMod has no per-entity voice icon, so the bot driven by a talking idle human gets a world sprite
local voiceIcon = Material( "voice/icntlk_pl" )
local ICON_OFFSET = Vector( 0, 0, 20 )
hook.Add( "PostDrawTranslucentRenderables", "Terror.SurvivorTakeoverVoice", function( depth, skybox )
	if depth or skybox then return end
	local glow = GetConVar( "sv_disable_glow_survivors" )
	if glow and glow:GetBool() then return end
	local me = LocalPlayer()
	for _, bot in ipairs( player.GetBots() ) do
		local human = bot ~= me and not bot:IsDormant() and S.GetHumanSpectator( bot )
		if human and human ~= me and human:IsSpeaking() then
			render.SetMaterial( voiceIcon )
			render.DrawSprite( bot:EyePos() + ICON_OFFSET, 16, 16, color_white )
		end
	end
end )
