-- survivorledge.lua: survivor ledge hanging (ledgegrab.cpp CheckForLedges / CheckForLedge / EstimateFallingDamage,
-- CTerrorPlayer::OnLedgeGrabbed / UpdateLedgeHang / OnRevived, terrorplayeranimstate ledge activities) and
-- SurvivorBots rescuing hanging friends (survivorrevivefriend.cpp ledge use point)
if not Terror or not Terror.Survivor then return end
local S = Terror.Survivor

local grabHealth = CreateConVar( "survivor_ledge_grab_health", "300", FCVAR_REPLICATED )
local hangingEyeHeight = CreateConVar( "survivor_hanging_eye_height", "85", bit.bor( FCVAR_REPLICATED, FCVAR_CHEAT ) )
-- GMod adaptation: the addon only incapacitates SurvivorBots by default; humans wearing survivor models may still grab ledges
local humanGrab = CreateConVar( "l4d_survivor_human_ledge_grab", "1", bit.bor( FCVAR_ARCHIVE, FCVAR_REPLICATED ), "Players using survivor models grab ledges like SurvivorBots" )

local VIEW_HEIGHT = 64
local STAGE_ACTS = { "ACT_TERROR_LEDGE_HANG_FIRM", "ACT_TERROR_LEDGE_HANG_WEAK", "ACT_TERROR_LEDGE_HANG_DANGLE" }

local function IsHanging( ply )
	return IsValid( ply ) and ply:IsPlayer() and ply:GetNW2Bool( "L4DLedgeHang", false )
end
S.IsHangingFromLedge = IsHanging

function S.IsFallingFromLedge( ply )
	return IsValid( ply ) and ply:IsPlayer() and ply:GetNW2Bool( "L4DLedgeFalling", false )
end

function S.GetHangPosition( ply )
	return ply:GetNW2Vector( "L4DLedgeHangPos", ply:GetPos() )
end

function S.GetHangStandPosition( ply )
	return ply:GetNW2Vector( "L4DLedgeStandPos", ply:GetPos() )
end

function S.GetHangNormal( ply )
	return ply:GetNW2Vector( "L4DLedgeNormal", Vector( 0, 0, 1 ) )
end

-- SurvivorReviveFriend::GetUsePoint (L4D2): close to where the survivor fell from; must match the revive range check
function S.LedgeUsePoint( ply )
	local normal = S.GetHangNormal( ply )
	return S.GetHangPosition( ply ) + Vector( 0, 0, VIEW_HEIGHT ) - Vector( normal.x, normal.y, 0 ) * 32
end

-- 1 = two hands, 2 = one hand, 3 = fingers (HandleActivity_Incapacitated health thresholds)
function S.LedgeStage( ply )
	local fraction = ply:Health() / math.max( 1, grabHealth:GetFloat() )
	if fraction < 0.333 then return 3 end
	if fraction < 0.666 then return 2 end
	return 1
end

-- CTerrorPlayerAnimState::HandleActivity_Incapacitated while hanging from a ledge
function S.LedgeActivity( ply )
	if not IsHanging( ply ) then return end
	local now = CurTime()
	if ply:GetNW2Float( "L4DSurvivorActionEnd", 0 ) > now and not ply:GetNW2Bool( "L4DSurvivorActor", false ) then
		return ply:Crouching() and "ACT_TERROR_LEDGE_CLIMB_TO_CROUCH" or "ACT_TERROR_LEDGE_CLIMB"
	end
	local seq = Terror.LookupActivitySequence and Terror.LookupActivitySequence( ply, "ACT_TERROR_FALL_GRAB_LEDGE" ) or -1
	if seq >= 0 and now < ply:GetNW2Float( "L4DLedgeGrabTime", 0 ) + ply:SequenceDuration( seq ) then
		return "ACT_TERROR_FALL_GRAB_LEDGE"
	end
	return STAGE_ACTS[ S.LedgeStage( ply ) ]
end

-- CTerrorGameMovement::LedgeMove: ease onto the hang position for the first second, then stay pinned to it
hook.Add( "Move", "Terror.SurvivorLedge", function( ply, mv )
	if not IsHanging( ply ) then return end
	local target = ply:GetNW2Vector( "L4DLedgeHangPos", mv:GetOrigin() )
	local origin = mv:GetOrigin()
	if CurTime() - ply:GetNW2Float( "L4DLedgeGrabTime", 0 ) < 1 and origin:DistToSqr( target ) > 1 then
		target = origin + ( target - origin ) * 0.8
	end
	mv:SetOrigin( target )
	mv:SetVelocity( Vector( 0, 0, 0 ) )
	return true
end )

-- CTerrorPlayer::PlayerRunCommand: a hanging survivor can't attack, use, jump, crouch or move
hook.Add( "StartCommand", "Terror.SurvivorLedge", function( ply, cmd )
	if not IsHanging( ply ) then return end
	local blocked = bit.bor( IN_ATTACK or 0, IN_ATTACK2 or 0, IN_RELOAD or 0, IN_USE or 0, IN_JUMP or 0, IN_DUCK or 0 )
	cmd:ClearMovement()
	cmd:SetButtons( bit.band( cmd:GetButtons(), bit.bnot( blocked ) ) )
end )

if CLIENT then
	-- CTerrorPlayer::GetIdealViewDistance: third person while hanging, looking over the ledge
	hook.Add( "CalcView", "Terror.SurvivorLedge", function( ply, origin, angles, fov )
		if not IsHanging( ply ) or ply ~= LocalPlayer() or ply:GetViewEntity() ~= ply then return end
		local eye = ply:GetPos() + Vector( 0, 0, hangingEyeHeight:GetFloat() )
		local wanted = eye - angles:Forward() * 64
		local tr = util.TraceHull( { start = eye, endpos = wanted, mins = Vector( -4, -4, -4 ), maxs = Vector( 4, 4, 4 ),
			mask = MASK_SOLID_BRUSHONLY } )
		return { origin = tr.HitPos, angles = angles, fov = fov, drawviewer = true }
	end )

	hook.Add( "PreDrawViewModel", "Terror.SurvivorLedge", function( _, ply )
		if IsHanging( ply ) then return true end
	end )

	hook.Add( "HUDPaint", "Terror.SurvivorLedge", function()
		local ply = LocalPlayer()
		if not IsValid( ply ) or not ply:Alive() then return end
		local text
		if IsHanging( ply ) then
			text = ply:GetNW2Float( "L4DSurvivorActionEnd", 0 ) > CurTime() and "Being pulled up..."
				or "Hanging from a ledge! Wait for a teammate to pull you up"
		elseif not ply:GetNWBool( "Incapacitated", false ) then
			local tr = ply:GetEyeTrace()
			for _, other in ipairs( player.GetAll() ) do
				if other ~= ply and IsHanging( other ) and ply:GetPos():DistToSqr( S.LedgeUsePoint( other ) ) < 150 ^ 2
					and ( tr.Entity == other or ply:GetAimVector():Dot( ( other:WorldSpaceCenter() - ply:EyePos() ):GetNormalized() ) > 0.85 ) then
					text = "Hold " .. string.upper( input.LookupBinding( "+use" ) or "USE" ) .. " to help " .. other:Nick() .. " up"
					break
				end
			end
		end
		if text then
			draw.SimpleTextOutlined( text, "DermaLarge", ScrW() * 0.5, ScrH() * 0.72, Color( 235, 235, 220 ),
				TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER, 2, Color( 0, 0, 0, 200 ) )
		end
	end )
	return
end

local scalesHealth = CreateConVar( "survivor_ledge_scales_health", "1", FCVAR_CHEAT )
local groundCheckTime = CreateConVar( "survivor_ledge_grab_ground_check_time", "3.0", FCVAR_CHEAT )
local grabSolo = CreateConVar( "z_grab_ledges_solo", "0", FCVAR_CHEAT, "For testing - grab ledges even if you're the last survivor" )
local grabForce = CreateConVar( "z_grab_force", "0", FCVAR_CHEAT, "For testing - always grab ledges regardless of estimated falling damage" )
local debugLedges = CreateConVar( "z_debug_ledges", "0", FCVAR_CHEAT )
local debugFalling = CreateConVar( "z_debug_falling_damage", "0", FCVAR_CHEAT )
local fallSpeedSafe = CreateConVar( "fall_speed_safe", "560" )
local fallSpeedFatal = CreateConVar( "fall_speed_fatal", "720" )
local maxFallDamage = CreateConVar( "survivor_incap_max_fall_damage", "200", FCVAR_CHEAT )
local incapHealth = CreateConVar( "survivor_incap_health", "300", FCVAR_CHEAT )
local reviveHealth = CreateConVar( "survivor_revive_health", "30", FCVAR_CHEAT )
local reviveDuration = CreateConVar( "survivor_revive_duration", "5", FCVAR_CHEAT )
local useRadius = CreateConVar( "player_incap_use_radius", "96", bit.bor( FCVAR_REPLICATED, FCVAR_CHEAT ) )

local hangs, falling, lastLadder = {}, {}, {}
local DIRECTIONS = { Vector( 1, 0, 0 ), Vector( -1, 0, 0 ), Vector( 0, 1, 0 ), Vector( 0, -1, 0 ) }
-- the hang box is lowered for characters whose models are scaled differently (CheckForLedge)
local HANG_OFFSET = { Rochelle = 8, Ellis = 3 }

local function Music( name, ply )
	local music = Terror.Music
	if music and music[ name ] and ( not music.IsEnabled or music.IsEnabled() ) then music[ name ]( ply ) end
end

local function Speak( ply, concept, modifiers, priority )
	if S.Speak then return S.Speak( ply, concept, modifiers, priority ) end
end

local function Character( ply )
	local state = ply.L4DSurvivorBot
	return state and state.character or S.GetModelCharacter( ply )
end

local function IsSurvivor( ply )
	return S.IsAlly( ply ) and ( ply.L4DSurvivorBot ~= nil or S.GetModelCharacter( ply ) ~= nil )
end

local function CanGrab( ply )
	if not IsSurvivor( ply ) or ply.L4DLedgeHangDisabled then return false end
	local bot = ply.L4DSurvivorBot
	if bot then return bot.ready == true end
	return humanGrab:GetBool()
end

-- CTraceFilterNoNPCsOrPlayer
local function NoCharacters( ent )
	return not ( ent:IsPlayer() or ent:IsNPC() or ent:IsNextBot() )
end

local function Hull( start, endpos, mins, maxs )
	return util.TraceHull( { start = start, endpos = endpos, mins = mins, maxs = maxs, mask = MASK_PLAYERSOLID, filter = NoCharacters } )
end

local function DuckHull( ply )
	if ply.GetHullDuck then return ply:GetHullDuck() end
	return Vector( -16, -16, 0 ), Vector( 16, 16, 36 )
end

-- IsAbleToGrabEntity: never a character, nor something that could move or break
local function Grabbable( tr )
	if tr.HitWorld then return true end
	local ent = tr.Entity
	if not IsValid( ent ) then return false end
	if ent:IsPlayer() or ent:IsNPC() or ent:IsNextBot() then return false end
	local class = ent:GetClass()
	return not ( class:find( "^func_door" ) or class:find( "^prop_door" ) or class:find( "^prop_dynamic" ) )
end

local function FallingDamageForSpeed( speed )
	if speed < 0 then return 0 end
	return 100 * ( speed / ( fallSpeedFatal:GetFloat() - fallSpeedSafe:GetFloat() ) ) ^ 2
end

-- CTerrorPlayer::EstimateFallingDamage
function S.EstimateFallingDamage( ply )
	if not ply:Alive() or ply:IsOnGround() or ply:GetMoveType() == MOVETYPE_LADDER then return 0 end
	if grabForce:GetBool() then return 9999999 end
	local interval = 0.1
	local mins, maxs = ply:GetHull()
	local start = ply:GetPos()
	-- only extrapolate using half our velocity -- this better approximates the fall
	local velocity = ply:GetVelocity() * 0.5
	local gravity = GetConVarNumber( "sv_gravity" ) * interval
	local scale = ply.GetGravity and ply:GetGravity() or 0
	if scale ~= 0 then gravity = gravity * scale end
	local dangerous = maxFallDamage:GetInt() + 50
	local damage, iterations = 0, 0
	while damage < dangerous and iterations < 30 do
		iterations = iterations + 1
		local tr = Hull( start, start + velocity * interval, mins, maxs )
		if tr.AllSolid or tr.StartSolid then return 0 end
		local hit = tr.Fraction < 1
		if hit and tr.HitNormal.z > 0.7 then velocity.z = velocity.z + gravity * ( 1 - tr.Fraction ) * 0.5 end
		damage = math.max( 0, FallingDamageForSpeed( -velocity.z - fallSpeedSafe:GetFloat() ) )
		if debugFalling:GetBool() and debugoverlay then debugoverlay.Line( start, tr.HitPos, 30, Color( 255 * math.Clamp( damage, 0, 100 ) * 0.01, 255, 0 ), true ) end
		if hit then
			local normal = tr.HitNormal
			if normal.z > 0.7 then return damage end
			-- bounce off of steep slopes
			if velocity.x == 0 and velocity.y == 0 then
				local planeRight = normal:Cross( Vector( 0, 0, 1 ) )
				local planeDown = planeRight:Cross( normal )
				velocity = -planeDown * velocity:Length()
			else
				-- PhysicsClipVelocity with a damped (1.5) reflection
				local reflection = velocity - normal * ( velocity:Dot( normal ) * 1.5 )
				if velocity.x * reflection.x + velocity.y * reflection.y <= 0 then
					velocity = Vector( 0, 0, math.min( reflection.z, velocity.z ) )
				else
					velocity = reflection
				end
			end
			start = tr.HitPos
		else
			start = tr.HitPos
			velocity.z = velocity.z - gravity
		end
	end
	return damage
end

-- CTerrorGameMovement::CheckForLedge; returns the grab target or nil
function S.CheckForLedge( ply, ledgeDir, dropDistance, reach )
	dropDistance, reach = dropDistance or 40, reach or 64
	if ledgeDir.z < -400 then return end
	-- if we're not moving in 2D, don't bother to reach back
	local flat = Vector( ledgeDir.x, ledgeDir.y, 0 )
	if flat.x == 0 and flat.y == 0 then return end
	flat = flat:GetNormalized()
	local mins, maxs = ply:GetHull()
	local duckMins, duckMaxs = DuckHull( ply )
	local origin = ply:GetPos()

	-- open space in the grab direction: don't grab yet
	local tr = Hull( origin, origin - flat * reach, mins, maxs )
	if tr.StartSolid or tr.Fraction >= 1 then return end
	-- can't trace down: there's no drop-off we need to grab a ledge to save ourselves from
	tr = Hull( origin, origin - Vector( 0, 0, dropDistance ), mins, maxs )
	if tr.StartSolid or tr.Fraction < 1 then return end
	local landingPos = tr.HitPos

	for i = 0, 2 do
		tr = Hull( origin, origin - flat * reach - Vector( 0, 0, dropDistance * i ), mins, maxs )
		if not tr.StartSolid and tr.Fraction < 1 then break end
	end
	if tr.StartSolid or tr.Fraction >= 1 or not Grabbable( tr ) then return end
	local normal, hangPos, entity = Vector( tr.HitNormal ), Vector( tr.HitPos ), tr.HitWorld and game.GetWorld() or tr.Entity

	-- make sure there's space to pull ourselves up
	tr = Hull( hangPos, hangPos + Vector( 0, 0, 64 ), duckMins, duckMaxs )
	if tr.Fraction ~= 1 then
		local start = Vector( origin.x, origin.y, hangPos.z )
		tr = Hull( start, start + Vector( 0, 0, 64 ), duckMins, duckMaxs )
		if tr.StartSolid or tr.Fraction ~= 1 then return end
	end
	local top = Vector( tr.HitPos )
	tr = Hull( top, top - flat * 32, duckMins, duckMaxs )
	if tr.StartSolid or tr.Fraction < 0.1 then return end
	local over = Vector( tr.HitPos )
	tr = Hull( over, over - Vector( 0, 0, 65 ), duckMins, duckMaxs )
	if tr.StartSolid or tr.Fraction == 1 or tr.HitNormal.z < 0.7 or not Grabbable( tr ) then return end
	local standPos = Vector( tr.HitPos )
	hangPos.z = standPos.z - maxs.z

	-- bail when there's ground very near: grabbing a fence on flat ground looks dumb
	local start = Vector( hangPos.x, hangPos.y, standPos.z )
	tr = Hull( start, start - Vector( 0, 0, 60 ), Vector( -8, -8, 0 ), Vector( 8, 8, 1 ) )
	if tr.StartSolid or ( tr.Fraction < 1 and tr.HitNormal.z >= 0.7 ) then return end

	-- the grab must be near the walkable mesh (TerrorNavArea flow isn't available; any nav area counts)
	local area
	if navmesh and navmesh.GetNavAreaCount and navmesh.GetNavAreaCount() > 0 then
		area = navmesh.GetNearestNavArea( hangPos, true, 120, false, false )
		if not IsValid( area ) then return end
	end

	-- move closer to the wall on diagonal surfaces because the trace hits the corner of the bounding box
	local fallPos = Vector( hangPos )
	local yaw = normal:Angle().y
	while yaw > 90 do yaw = yaw - 90 end
	while yaw < 0 do yaw = yaw + 90 end
	local scale = 1 - math.max( math.cos( math.rad( yaw ) ), math.sin( math.rad( yaw ) ) )
	hangPos.x = hangPos.x + ( standPos.x - hangPos.x ) * scale
	hangPos.y = hangPos.y + ( standPos.y - hangPos.y ) * scale

	local character = Character( ply )
	hangPos.z = hangPos.z + ( character and HANG_OFFSET[ character.name ] or 0 )
	if debugLedges:GetBool() and debugoverlay then
		debugoverlay.Box( standPos, mins, maxs, 10, Color( 0, 255, 0, 40 ) )
		debugoverlay.Box( hangPos, mins, maxs, 10, Color( 0, 0, 255, 40 ) )
	end
	return { hangPos = hangPos, standPos = standPos, fallPos = fallPos, normal = normal, landingPos = landingPos, entity = entity, area = area }
end

function S.GetLedgeGrabStandArea( ply )
	local hang = hangs[ ply ]
	if not hang then return end
	if hang.area == nil and navmesh and navmesh.GetNearestNavArea then
		hang.area = navmesh.GetNearestNavArea( hang.standPos, false, 120, false, true ) or false
	end
	return hang.area or nil
end

-- LiveSurvivorCounter( SKIP_INCAPACITATED )
local function LiveSurvivors()
	local count = 0
	for _, ply in ipairs( player.GetAll() ) do
		if IsSurvivor( ply ) and not Terror.IsIncapacitated( ply ) then count = count + 1 end
	end
	return count
end

local function IsBeingHeroic( ply )
	return ( ply.L4DHeroicUntil or 0 ) > CurTime()
end

-- CTerrorPlayer::ElectHeroicSurvivorBot: the nearest bot within 1800 is reckless for 20 seconds to help
local function ElectHeroicSurvivorBot( ply )
	if ply:IsBot() then
		-- a bot may elect a hero only when no human is in trouble
		for _, other in ipairs( player.GetAll() ) do
			if not other:IsBot() and other:Alive() and IsSurvivor( other ) and ( Terror.IsIncapacitated( other )
				or ( S.GetPinned and IsValid( S.GetPinned( other ) ) ) ) then return end
		end
	end
	local hero, best = nil, 1800 ^ 2
	for _, other in ipairs( player.GetBots() ) do
		if other ~= ply and other.L4DSurvivorBot and IsSurvivor( other ) and not Terror.IsIncapacitated( other )
			and not ( S.GetPinned and IsValid( S.GetPinned( other ) ) ) then
			local d = other:GetPos():DistToSqr( ply:GetPos() )
			if d < best then hero, best = other, d end
		end
	end
	if hero then hero.L4DHeroicUntil = CurTime() + 20 end
	return hero
end
S.IsBeingHeroic = S.IsBeingHeroic or IsBeingHeroic
S.ElectHeroicSurvivorBot = S.ElectHeroicSurvivorBot or ElectHeroicSurvivorBot

local function SetNetworked( ply, hang )
	ply:SetNW2Bool( "L4DLedgeHang", hang ~= nil )
	if hang then
		ply:SetNW2Vector( "L4DLedgeHangPos", hang.hangPos )
		ply:SetNW2Vector( "L4DLedgeStandPos", hang.standPos )
		ply:SetNW2Vector( "L4DLedgeNormal", hang.normal )
		ply:SetNW2Float( "L4DLedgeGrabTime", hang.grabbed )
	end
end

-- leave the hanging state without touching health or position
local function ClearHang( ply )
	local hang = hangs[ ply ]
	hangs[ ply ] = nil
	if not IsValid( ply ) then return end
	SetNetworked( ply, nil )
	if hang and hang.viewOffset then
		ply:SetViewOffset( hang.viewOffset )
		ply:SetViewOffsetDucked( hang.viewOffsetDucked )
	end
	if S.IsDowned( ply ) and S.SetDowned then S.SetDowned( ply, nil ) end
end

-- CTerrorPlayer::OnLedgeGrabbed
local function GrabLedge( ply, target )
	if hangs[ ply ] or not ply:Alive() or Terror.IsIncapacitated( ply ) or not S.SetDowned then return end
	local now = CurTime()
	local entity = target.entity
	local hang = target
	hang.grabbed, hang.nextGroundCheck, hang.stage = now, now + groundCheckTime:GetFloat(), 1
	hang.pre, hang.preBuffer = ply:Health(), S.GetTempHealth( ply )
	if IsValid( entity ) and not entity:IsWorld() then hang.entityPos, hang.entityAng = entity:GetPos(), entity:GetAngles() end
	hang.viewOffset, hang.viewOffsetDucked = ply:GetViewOffset(), ply:GetViewOffsetDucked()
	if S.GetPinned and IsValid( S.GetPinned( ply ) ) and S.ClearPinned then S.ClearPinned( ply ) end
	local weapon = ply:GetActiveWeapon()
	-- StopRevivingSomeone happens inside SetDowned
	S.SetDowned( ply, { nextBleed = now + 1, weapon = IsValid( weapon ) and weapon:GetClass() or nil, ledge = true, attacker = game.GetWorld() } )
	hangs[ ply ] = hang
	S.SetTempHealth( ply, 0 )
	ply:SetHealth( grabHealth:GetInt() )
	ply:SetLocalVelocity( Vector( 0, 0, 0 ) )
	ply:SetViewOffset( Vector( 0, 0, hangingEyeHeight:GetFloat() ) )
	ply:SetViewOffsetDucked( Vector( 0, 0, hangingEyeHeight:GetFloat() ) )
	SetNetworked( ply, hang )
	Speak( ply, "PlayerLedgeHangStart" )
	Music( "OnLedgeHangTwoHands", ply )
	local character = Character( ply )
	for _, other in ipairs( player.GetAll() ) do
		if other ~= ply and IsSurvivor( other ) and not Terror.IsIncapacitated( other ) then
			local tr = util.TraceLine( { start = other:EyePos(), endpos = ply:EyePos(), mask = MASK_VISIBLE, filter = NoCharacters } )
			if not tr.Hit then Speak( other, "SurvivorGrabbedLedge", { HangingCharacter = character and character.who or "Unknown" } ) end
		end
	end
	hook.Run( "L4DPlayerLedgeGrab", ply )
	S.ElectHeroicSurvivorBot( ply )
	return true
end
S.GrabLedge = GrabLedge

-- CTerrorGameMovement::CheckForLedges (ledges only; the ladder auto-grab relies on engine ladder surfaces)
local function CheckForLedges( ply, now )
	if ply:GetMoveType() == MOVETYPE_NOCLIP or ply:GetMoveType() == MOVETYPE_LADDER then return end
	-- Smoker victims may grab ledges, other pins prevent it
	local pinner, kind = nil, nil
	if S.GetPinned then pinner, kind = S.GetPinned( ply ) end
	if IsValid( pinner ) and kind ~= "choke" and kind ~= "tongue" then return end
	local damage = S.EstimateFallingDamage( ply )
	if damage < 95 then return end
	if now - ( lastLadder[ ply ] or -math.huge ) < 1 then return end
	-- don't grab ledges if we're the last one alive: nobody would come to rescue us
	if LiveSurvivors() <= 1 and not grabSolo:GetBool() then return end
	if ply:KeyDown( IN_JUMP ) then return end
	local velocity = ply:GetVelocity()
	local yaw = ply:EyeAngles().y
	for i = 1, 8 do
		local dir = DIRECTIONS[ i ] or Angle( 0, yaw + 90 * ( i - 5 ), 0 ):Forward()
		dir = Vector( dir.x, dir.y, velocity.z )
		local target = S.CheckForLedge( ply, dir, 40, 64 )
		if target then return GrabLedge( ply, target ) end
	end
end

local function Restore( ply, hang )
	ply:SetHealth( math.max( 1, hang.pre ) )
	S.SetTempHealth( ply, hang.preBuffer )
end

local function SafeStanding( ply, fallback, area )
	local mins, maxs = ply:GetHull()
	local function Empty( pos )
		local tr = util.TraceHull( { start = pos, endpos = pos, mins = mins, maxs = maxs, mask = MASK_PLAYERSOLID, filter = NoCharacters } )
		return not tr.StartSolid and not tr.Hit
	end
	local step = 18
	local origin = Vector( fallback )
	local candidates = { origin, origin + Vector( 0, 0, step ), origin + Vector( 0, 0, step * 2 ),
		origin + Vector( step, 0, step ), origin + Vector( -step, 0, step ), origin + Vector( 0, step, step ), origin + Vector( 0, -step, step ) }
	for _, pos in ipairs( candidates ) do
		if Empty( pos ) then return pos end
	end
	if IsValid( area ) then
		local points = { area:GetCenter() }
		for corner = 0, 3 do points[ #points + 1 ] = area:GetCorner( corner ) end
		for _, point in ipairs( points ) do
			local offset = point - fallback
			local length = math.min( offset:Length(), maxs.x * 2 - 1 )
			local pos = fallback + offset:GetNormalized() * length + Vector( 0, 0, step )
			if Empty( pos ) then return pos end
		end
	end
	return fallback
end

-- CTerrorPlayer::OnRevived for a ledge hang (pulled up by a friend, or letting go)
local function FinishHang( ply, lettingGo, healer )
	local hang = hangs[ ply ]
	if not hang then return end
	Music( lettingGo and "OnDroppedFromLedgeHang" or "OnSavedFromLedgeHang", ply )
	local hangHealth = ply:Health()
	ClearHang( ply )
	ply:SetHealth( 1 )
	S.SetTempHealth( ply, reviveHealth:GetFloat() )
	if not lettingGo then
		hook.Run( "L4DReviveSuccess", healer, ply, true )
		if S.QueueSpeech then
			local subject = S.SpeechSubject( IsValid( healer ) and healer or ply )
			subject.ReviveType = "Ledge"
			S.QueueSpeech( ply, "RevivedByFriend", 0, subject )
		end
	else
		hook.Run( "L4DPlayerLedgeRelease", ply )
	end
	-- scale health based on how much we had before, and how long we were left out to dry
	local before = hang.pre + hang.preBuffer
	if scalesHealth:GetBool() and before > 1 then
		local drained = math.floor( before * ( hangHealth / incapHealth:GetFloat() ) )
		if drained > 1 then
			local damage = before - drained
			if hang.preBuffer > damage then
				ply:SetHealth( hang.pre )
				S.SetTempHealth( ply, hang.preBuffer - damage )
			else
				ply:SetHealth( math.max( 1, math.floor( before - damage ) ) )
				S.SetTempHealth( ply, 0 )
			end
		end
	end
	if lettingGo then
		ply:SetPos( hang.fallPos )
	else
		ply:SetPos( SafeStanding( ply, hang.standPos, S.GetLedgeGrabStandArea and hang.area or nil ) )
	end
	ply:SetLocalVelocity( Vector( 0, 0, 0 ) )
	if hang.weapon and ply:HasWeapon( hang.weapon ) then ply:SelectWeapon( hang.weapon ) end
end
S.FinishLedgeHang = FinishHang

-- CTerrorPlayer::OnTakeDamage: decay can't kill a hanging survivor; at the end of the hang health they let go and fall
function S.LedgeBleedOut( ply )
	local hang = hangs[ ply ]
	if not hang then return false end
	if S.GetPinned and IsValid( S.GetPinned( ply ) ) and S.ClearPinned then S.ClearPinned( ply ) end
	ClearHang( ply )
	ply:SetPos( hang.fallPos )
	ply:SetLocalVelocity( Vector( 0, 0, -1 ) )
	ply:SetHealth( 1 )
	S.SetTempHealth( ply, 0 )
	falling[ ply ] = true
	ply.L4DFellFromLedge = true
	ply:SetNW2Bool( "L4DLedgeFalling", true )
	ply:EmitSound( Terror.ResolveSoundName and Terror.ResolveSoundName( "Player.Fall" ) or "Player.Fall" )
	Music( "OnFellToDeathFromLedgeHang", ply )
	return true
end

local function StopFalling( ply )
	falling[ ply ] = nil
	if IsValid( ply ) then ply:SetNW2Bool( "L4DLedgeFalling", false ) end
end

-- CTerrorPlayer::UpdateFallingFromLedge: the landing is always fatal
local function UpdateFalling( ply )
	if not IsValid( ply ) or not ply:Alive() then return StopFalling( ply ) end
	if ply:IsOnGround() or ply:GetVelocity().z >= 0 then
		ply:SetLocalVelocity( Vector( 0, 0, 0 ) )
		local info = DamageInfo()
		-- at least survivor_incap_max_fall_damage so the fall kills instead of incapacitating
		info:SetDamage( math.max( maxFallDamage:GetFloat(), ply:Health() + S.GetTempHealth( ply ) + 1 ) )
		info:SetDamageType( DMG_FALL )
		info:SetAttacker( game.GetWorld() )
		info:SetInflictor( game.GetWorld() )
		ply:TakeDamageInfo( info )
		if ply:Alive() then ply:Kill() end
		StopFalling( ply )
	end
end

-- CTerrorPlayer::UpdateLedgeHang and the per-frame parts of the hanging state
local function UpdateHang( ply, hang, now )
	if not IsValid( ply ) then hangs[ ply ] = nil return end
	if not ply:Alive() or not S.IsDowned( ply ) then return ClearHang( ply ) end
	local entity = hang.entity
	if hang.entityPos then
		-- OnLedgeMoved: the grabbed entity was removed or moved, so let go
		if not IsValid( entity ) or entity:GetPos() ~= hang.entityPos or entity:GetAngles() ~= hang.entityAng then
			return FinishHang( ply, true )
		end
	end
	local beingRevived = S.IsPatient( ply )
	if not beingRevived and now >= hang.nextGroundCheck then
		hang.nextGroundCheck = now + groundCheckTime:GetFloat()
		local start = hang.hangPos + hang.normal * 12
		local tr = util.TraceHull( { start = start, endpos = start - Vector( 0, 0, 100 ), mins = Vector( -2, -2, 0 ),
			maxs = Vector( 2, 2, 1 ), mask = MASK_PLAYERSOLID, filter = NoCharacters } )
		if tr.StartSolid or ( tr.Hit and tr.HitNormal.z >= 0.7 ) then
			-- there is ground right below us after all: just drop down unhurt
			Music( "OnSavedFromLedgeHang", ply )
			ClearHang( ply )
			Restore( ply, hang )
			ply:SetPos( hang.hangPos )
			hook.Run( "L4DPlayerLedgeRelease", ply )
			return
		end
	end
	if not beingRevived then
		local stage = S.LedgeStage( ply )
		if stage > hang.stage then
			hang.stage = stage
			if stage == 2 then
				Music( "OnLedgeHangOneHand", ply )
				Speak( ply, "PlayerLedgeHangMiddle" )
			else
				Music( "OnLedgeHangFingers", ply )
				Speak( ply, "PlayerLedgeHangEnd" )
			end
		end
		if not hang.bleeding and ply:Health() < 30 then
			hang.bleeding = true
			Music( "OnLedgeHangBleedingOut", ply )
		end
	end
end

hook.Add( "Think", "Terror.SurvivorLedge", function()
	local now = CurTime()
	for ply, hang in pairs( hangs ) do UpdateHang( ply, hang, now ) end
	for ply in pairs( falling ) do UpdateFalling( ply ) end
	for _, ply in ipairs( player.GetAll() ) do
		if ply:GetMoveType() == MOVETYPE_LADDER then lastLadder[ ply ] = now end
		if not hangs[ ply ] and not falling[ ply ] and not ply:IsOnGround() and CanGrab( ply ) and not Terror.IsIncapacitated( ply ) then
			CheckForLedges( ply, now )
		end
	end
end )

-- reviving range: out of range only when both our origin and eyes are beyond sb_revive_friend_distance from the use point
local function InLedgeReach( actor, target, slack )
	local range = ( S.BotReviveRange and S.BotReviveRange() or 125 ) + ( slack or 0 )
	local point = S.LedgeUsePoint( target )
	return actor:GetPos():DistToSqr( point ) <= range ^ 2 or actor:EyePos():DistToSqr( point ) <= range ^ 2
end
S.InLedgeReach = InLedgeReach

-- CTerrorPlayer::StartReviving for a ledge hanger (pulling them up over the ledge)
function S.TryLedgeRevive( actor, target )
	if actor == target or not IsHanging( target ) or not S.IsDowned( target ) or not S.IsAlly( actor ) or not S.IsAlly( target )
		or Terror.IsIncapacitated( actor ) or not InLedgeReach( actor, target ) then return end
	local anim = actor:Crouching() and "ACT_TERROR_CROUCH_HEAL_INCAPACITATED" or "ACT_TERROR_HEAL_INCAPACITATED"
	if actor:GetPos().z + 16 < target:GetPos().z then anim = "ACT_TERROR_HEAL_INCAPACITATED_ABOVE" end
	local action = S.StartAction( actor, target, "revive", { duration = reviveDuration:GetFloat(), button = IN_USE, ledge = true, anim = anim,
		label = "Helping " .. target:Nick() .. " up", receiving = "Being pulled up",
		validate = function( act )
			local a, t = act.actor, act.target
			return S.IsAlly( a ) and S.IsAlly( t ) and not Terror.IsIncapacitated( a ) and a:KeyDown( IN_USE )
				and IsHanging( t ) and S.IsDowned( t ) and InLedgeReach( a, t, 32 )
		end,
		complete = function( act ) FinishHang( act.target, false, act.actor ) end } )
	if action then
		local subject = S.SpeechSubject and S.SpeechSubject( target )
		if target:GetNW2Int( "L4DSurvivorRevives", 0 ) >= ( S.MaxDowns or 2 ) - 1 then
			Speak( actor, "PlayerLedgeSaveCritical", subject, 4 )
		else
			Speak( actor, "PlayerLedgeSave", subject, 4 )
		end
	end
	return action
end

-- CTerrorPlayer::FindUseEntity: incapacitated players in range, aiming at the hang point (raised when above it)
function S.FindHangingFriend( ply )
	local best, bestDot = nil, 0.85
	local eye, forward = ply:EyePos(), ply:GetAimVector()
	for _, other in ipairs( player.GetAll() ) do
		if other ~= ply and IsHanging( other ) and S.IsDowned( other ) and not S.IsPatient( other ) then
			local pos = other:GetPos()
			if ply:GetPos().z > pos.z then pos = pos + Vector( 0, 0, VIEW_HEIGHT ) end
			local los = pos - eye
			if los:LengthSqr() < useRadius:GetFloat() ^ 2 then
				local dot = forward:Dot( los:GetNormalized() )
				if dot > bestDot then
					local tr = util.TraceLine( { start = pos, endpos = eye, mask = MASK_SOLID, filter = NoCharacters } )
					if not tr.Hit then best, bestDot = other, dot end
				end
			end
		end
	end
	return best
end

hook.Add( "KeyPress", "Terror.SurvivorLedge", function( ply, key )
	if key ~= IN_USE or ply:IsBot() or not S.IsAlly( ply ) or Terror.IsIncapacitated( ply ) or S.GetAction( ply ) then return end
	local target = S.FindHangingFriend( ply )
	if target then S.TryLedgeRevive( ply, target ) end
end )

-- the hanging flinch (ACT_TERROR_FLINCH_LEDGE) is picked by S.Flinch in survivoranims.lua (CTerrorPlayer::OnTakeDamage_Alive)

-- damage (including the hang-health decay) can't kill a hanging survivor outright: they lose their grip and fall
hook.Add( "EntityTakeDamage", "Terror.SurvivorLedge", function( ply, damage )
	if not hangs[ ply ] or not IsValid( ply ) or damage:GetDamage() < ply:Health() then return end
	S.LedgeBleedOut( ply )
	return true
end )

-- map inputs EnableLedgeHang / DisableLedgeHang
hook.Add( "AcceptInput", "Terror.SurvivorLedge", function( ent, name )
	if not IsValid( ent ) or not ent:IsPlayer() then return end
	name = string.lower( name or "" )
	if name == "disableledgehang" then ent.L4DLedgeHangDisabled = true
	elseif name == "enableledgehang" then ent.L4DLedgeHangDisabled = nil end
end )

hook.Add( "PlayerDeath", "Terror.SurvivorLedge", function( ply )
	if hangs[ ply ] then ClearHang( ply ) end
	if falling[ ply ] then StopFalling( ply ) end
	-- a survivor who fell to their death leaves no body to defibrillate
	if ply.L4DFellFromLedge then
		timer.Simple( 0, function() if IsValid( ply ) and not ply:Alive() and ply.L4DFellFromLedge then S.Corpses[ ply ] = nil end end )
	end
end )

local stayDead = GetConVar( "l4d_survivorbot_stay_dead" )
hook.Add( "PlayerDeathThink", "Terror.SurvivorLedge", function( ply )
	if ply.L4DSurvivorBot and ply.L4DFellFromLedge and stayDead and stayDead:GetBool() and not Terror.IsInfectedTeam( ply ) then return false end
end )

local function Forget( ply )
	if hangs[ ply ] then ClearHang( ply ) end
	if falling[ ply ] then StopFalling( ply ) end
	ply.L4DFellFromLedge, ply.L4DHeroicUntil = nil, nil
	lastLadder[ ply ] = nil
end
hook.Add( "PlayerSpawn", "Terror.SurvivorLedge", Forget )
hook.Add( "PlayerDisconnected", "Terror.SurvivorLedge", function( ply )
	Forget( ply )
	hangs[ ply ], falling[ ply ] = nil, nil
end )

-- SurvivorReviveFriend for a ledge hanger: approach the use point on the ledge top (never the hanger, or we fall too),
-- walk once within 150 of it, and look at the friend while pulling them up
local function LedgeFriend( state )
	local assist = state.assist
	local friend = assist and assist.kind == "revive" and assist.target
	if IsHanging( friend ) and S.IsDowned( friend ) then return friend end
end

local function Reviver( victim )
	for _, other in ipairs( player.GetAll() ) do
		local action = S.GetAction( other )
		if action and action.target == victim then return other end
	end
end

local LEDGE_RESCUE = {
	name = "LedgeRescue",
	priority = 90,
	Update = function( bot, state, now )
		local friend = LedgeFriend( state )
		local previous = state.ledgeFriend
		if previous and previous ~= friend and IsValid( previous ) and S.SpeechSubject then
			if not previous:Alive() then
				Speak( bot, "SurvivorBotMovingToReviveFriendWhoDied", S.SpeechSubject( previous ) )
			elseif S.IsPatient( previous ) and IsHanging( previous ) then
				local savior = Reviver( previous )
				if savior and savior ~= bot then
					local modifiers = S.SpeechSubject( previous )
					modifiers.Savior = S.SpeechSubject( savior ).Subject
					Speak( bot, "SurvivorBotSomeoneElseReviveFriend", modifiers )
				end
			end
		end
		state.ledgeFriend = friend
		return friend ~= nil
	end,
	Move = function( bot, state, now )
		local friend = state.ledgeFriend
		if not IsValid( friend ) or InLedgeReach( bot, friend ) then return end
		return S.BotFollow( bot, state, now, S.GetHangStandPosition( friend ), 16 )
	end,
	View = function( bot, state )
		local friend = state.ledgeFriend
		if IsValid( friend ) and InLedgeReach( bot, friend, 64 ) then
			return ( friend:WorldSpaceCenter() - bot:GetShootPos() ):Angle()
		end
	end,
	Buttons = function( bot, state )
		local friend = state.ledgeFriend
		if IsValid( friend ) and bot:GetPos():DistToSqr( S.LedgeUsePoint( friend ) ) < 150 ^ 2 then return IN_WALK or 0 end
		return 0
	end,
	Stop = function( bot, state ) state.ledgeFriend = nil end,
}

local function Register()
	if S.RegisterBotBehavior then S.RegisterBotBehavior( LEDGE_RESCUE ) end
end
Register()
hook.Add( "Initialize", "Terror.SurvivorLedge", Register )
timer.Simple( 0, Register )
