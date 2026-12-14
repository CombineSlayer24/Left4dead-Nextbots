-- Campaign flow for SurvivorBots: game/server/terror/survivorbot/survivorbehavior/checkpointbehavior/*,
-- elevatorbehavior/*, finalebehavior/*, l4d1survivorbehavior.cpp, l4d1survivorminigunattack.cpp,
-- survivorlegs/survivorlegsenterrescuevehicle.cpp, survivorlegsbattlestations.cpp, l4d1survivorlegsbattlestations.cpp
-- plus the minimum CDirector / CDirectorScriptedEventManager / CFinaleTrigger / checkpoint state they read.
-- GMod has no director, nav spawn attributes (CHECKPOINT, FINALE, BATTLESTATION, RESCUE_VEHICLE) or L4D campaign
-- entities, so checkpoints, elevators, the finale and the rescue vehicle are zones on S.Campaign that are detected
-- from map entities or defined in Sandbox with the l4d_campaign_* admin commands. Gamemodes can drive it all
-- through S.Campaign.* and the L4D* hooks.
if not Terror or not Terror.Survivor then return end
local S = Terror.Survivor
S.Campaign = S.Campaign or {}
local C = S.Campaign

-- SDK convars (FCVAR_CHEAT in L4D2; left unflagged so Sandbox servers can tune them)
local closeDoorInterval = CreateConVar( "sb_close_checkpoint_door_interval", "2", FCVAR_NONE, "Seconds between SurvivorBot attempts to seal the checkpoint door" )
local loadingRange = CreateConVar( "sb_rescue_vehicle_loading_range", "300", FCVAR_NONE, "How close to the arrival point of the rescue vehicle SurvivorBots try to get" )
local useButtonRange = CreateConVar( "sb_use_button_range", "1000", FCVAR_NONE, "How far SurvivorBots look for buttons, finale triggers and mounted guns to use" )
local maxStationRange = CreateConVar( "sb_max_battlestation_range_from_human", "750", FCVAR_NONE, "Battlestations farther than this from the closest human are ignored" )
local giveUpStationRange = CreateConVar( "sb_battlestation_give_up_range_from_human", "1500", FCVAR_NONE, "A held battlestation is abandoned when the closest human is farther than this" )
local stationHoldTime = CreateConVar( "sb_battlestation_human_hold_time", "4", FCVAR_NONE, "How long the nearest human must hold their place before SurvivorBots will re-evaluate their Battlestations" )
local l4d1Behavior = CreateConVar( "sb_l4d1_survivor_behavior", "1", FCVAR_ARCHIVE, "If nonzero, survivors flagged as L4D1 'The Passing' helpers use L4D1SurvivorBehavior" )
local stageDelay = CreateConVar( "director_finale_stage_delay", "5", FCVAR_NONE, "Seconds between finale stages once the survivors are clear" )
local panicWaves = CreateConVar( "director_finale_panic_waves", "2", FCVAR_NONE, "Mob waves per finale horde stage" )
local mobSize = CreateConVar( "z_mob_spawn_max_size", "30", FCVAR_NONE, "Commons per director mob wave" )
-- Sandbox director replacements
local directorSpawns = CreateConVar( "l4d_campaign_director_spawns", "1", FCVAR_ARCHIVE, "If nonzero, the Sandbox finale director spawns mobs and Tanks itself (hooks L4DCampaignSpawnMob/Tank can take over)" )
local rescueTime = CreateConVar( "l4d_campaign_rescue_time", "60", FCVAR_ARCHIVE, "Seconds from the finale escape call until the rescue vehicle is ready (map scripts do this in L4D2)" )
local autodetect = CreateConVar( "l4d_campaign_autodetect", "1", FCVAR_ARCHIVE, "If nonzero, checkpoints/finale/rescue areas are detected from L4D-style map entities when none are saved" )

local USE_RANGE = 75			-- SurvivorUseObject::GetUseRange
local ELEVATOR_BUTTON_RANGE = 500
local RESCUE_HUMAN_RANGE = 40 * 12	-- NumHumansInRescueVehicleScan
local CHECKPOINT_DOOR_AVOID = 64
local LEAVE_DOOR_RANGE = 150	-- SurvivorCheckpointReached: move away from an open door
local PLATFORMS = { func_elevator = true, func_movelinear = true, func_tracktrain = true, func_train = true }
local BUTTONS = { func_button = true, func_rot_button = true, gmod_button = true }
local DOORS = { prop_door_rotating = true, prop_door_rotating_checkpoint = true, func_door = true, func_door_rotating = true }

local function Report( ply, message )
	message = "[L4D Campaign] " .. message
	if IsValid( ply ) then ply:ChatPrint( message ) else MsgN( message ) end
end

local function Speak( ply, concept, modifiers )
	if S.Speak and IsValid( ply ) then return S.Speak( ply, concept, modifiers ) end
end

local function Music( name, ... )
	local M = Terror.Music
	if M and M[ name ] then pcall( M[ name ], ... ) end
end

--------------------------------------------------------------------------------------------------------------
-- Zones (TerrorNavArea spawn attributes)
--------------------------------------------------------------------------------------------------------------
function C.MakeZone( center, radius, height )
	radius, height = radius or 256, height or 128
	return { mins = center - Vector( radius, radius, 48 ), maxs = center + Vector( radius, radius, height ), doors = {} }
end

function C.Contains( zone, pos )
	if not zone or not pos then return false end
	local lo, hi = zone.mins, zone.maxs
	return pos.x >= lo.x and pos.x <= hi.x and pos.y >= lo.y and pos.y <= hi.y and pos.z >= lo.z and pos.z <= hi.z
end

function C.ZoneCenter( zone )
	local c = ( zone.mins + zone.maxs ) * 0.5
	c.z = zone.mins.z + 48
	return c
end

local function InZone( ent, zone ) return IsValid( ent ) and C.Contains( zone, ent:GetPos() ) end

--------------------------------------------------------------------------------------------------------------
-- Team scans
--------------------------------------------------------------------------------------------------------------
local function IsTeamSurvivor( ply )
	return S.IsAlly( ply ) and not ply.L4D1PassingSurvivor
end
C.IsTeamSurvivor = IsTeamSurvivor

function C.Survivors()
	local out = {}
	for _, ply in ipairs( player.GetAll() ) do
		if IsTeamSurvivor( ply ) then out[ #out + 1 ] = ply end
	end
	return out
end

function C.IsAllBotTeam()
	for _, ply in ipairs( C.Survivors() ) do
		if not ply:IsBot() then return false end
	end
	return true
end

function C.IsTankInPlay()
	local M = Terror.Music
	if M and M.IsTankInPlay and M.IsTankInPlay() then return true end
	for _, boss in ipairs( Terror.BossList or {} ) do
		if Terror.IsAlive( boss ) then return true end
	end
	return false
end

local function IsPinned( ply ) return S.GetPinned ~= nil and IsValid( S.GetPinned( ply ) ) end

function C.IsAnyoneDominated()
	for _, ply in ipairs( C.Survivors() ) do
		if IsPinned( ply ) then return true end
	end
	return false
end

-- combat: bots in combat, or living infected close to any survivor
function C.IsAnySurvivorInCombat()
	local survivors = C.Survivors()
	for _, ply in ipairs( survivors ) do
		local state = ply.L4DSurvivorBot
		if state and state.combat then return true end
	end
	for _, ent in ipairs( Terror.InfectedList or {} ) do
		if Terror.IsAlive( ent ) then
			for _, ply in ipairs( survivors ) do
				if ent:GetPos():DistToSqr( ply:GetPos() ) < 500 ^ 2 then return true end
			end
		end
	end
	return false
end

local function ClosestSurvivorTo( pos, filter )
	local best, bestDist
	for _, ply in ipairs( C.Survivors() ) do
		if not Terror.IsIncapacitated( ply ) and ( not filter or filter( ply ) ) then
			local d = ply:GetPos():DistToSqr( pos )
			if not bestDist or d < bestDist then best, bestDist = ply, d end
		end
	end
	return best
end

--------------------------------------------------------------------------------------------------------------
-- Checkpoints (checkpoint.cpp / prop_door_rotating_checkpoint)
--------------------------------------------------------------------------------------------------------------
function C.IsDoorOpen( door )
	if not IsValid( door ) then return false end
	local doorState = door:GetInternalVariable( "m_eDoorState" )		-- prop_door_rotating: 0 closed 1 opening 2 open 3 closing
	if doorState ~= nil then return doorState == 1 or doorState == 2 end
	local toggle = door:GetInternalVariable( "m_toggle_state" )		-- func_door: 1 = TS_AT_BOTTOM (closed)
	if toggle ~= nil then return toggle ~= 1 end
	return false
end

function C.InCheckpoint( pos )
	return C.Contains( C.Start, pos ) or C.Contains( C.Goal, pos )
end

local function OpenDoor( zone, near )
	local best, bestDist
	for _, door in ipairs( zone and zone.doors or {} ) do
		if C.IsDoorOpen( door ) then
			local d = near and door:WorldSpaceCenter():DistToSqr( near ) or 0
			if not bestDist or d < bestDist then best, bestDist = door, d end
		end
	end
	return best
end
C.GetOpenDoor = OpenDoor

local function AllDoorsClosed( zone )
	for _, door in ipairs( zone.doors ) do
		if C.IsDoorOpen( door ) then return false end
	end
	return true
end

-- HumanSurvivorsInCheckPointScan: "NO" / "SOME" / "ALL"
function C.HumansInCheckpoint()
	local total, inside = 0, 0
	for _, ply in ipairs( C.Survivors() ) do
		if not ply:IsBot() then
			total = total + 1
			if C.InCheckpoint( ply:GetPos() ) then inside = inside + 1 end
		end
	end
	if inside == total then return "ALL" end
	return inside == 0 and "NO" or "SOME"
end

-- SurvivorBot::ShouldLeaveSaferoomToHelpTeammates
function C.ShouldLeaveSaferoomToHelpTeammates()
	local humans = C.HumansInCheckpoint()
	if C.IsTankInPlay() and humans ~= "ALL" then return true end
	if humans ~= "ALL" and C.IsAnyoneDominated() then return true end
	return false
end

-- CheckpointReached::SealCheckpointCheck: am I the bot that should close the door?
function C.SealCheckpointCheck( me, zone, door )
	local everyoneInside, allHumansIncapacitated, allBots = true, true, true
	local closest, closestDist
	local doorPos = door:WorldSpaceCenter()
	for _, ply in ipairs( C.Survivors() ) do
		if not InZone( ply, zone ) then everyoneInside = false end
		if not ply:IsBot() then
			allBots = false
			if not Terror.IsIncapacitated( ply ) then allHumansIncapacitated = false end
		elseif not Terror.IsIncapacitated( ply ) then
			local action = S.GetAction( ply )
			if not ( action and action.kind == "revive" ) then
				local d = ply:GetPos():DistToSqr( doorPos )
				if not closestDist or d < closestDist then closest, closestDist = ply, d end
			end
		end
	end
	return ( allBots or allHumansIncapacitated ) and everyoneInside and closest == me
end

function C.UseEntity( user, ent )
	if not IsValid( ent ) then return false end
	if hook.Run( "PlayerUse", user, ent ) == false then return false end
	if ent.Use then ent:Use( user, user, USE_ON, 0 ) end
	return true
end

function C.CloseDoor( user, door )
	if not IsValid( door ) or hook.Run( "PlayerUse", user, door ) == false then return false end
	door:Fire( "Close" )
	hook.Run( "L4DCheckpointDoorClosed", door, user )
	return true
end

--------------------------------------------------------------------------------------------------------------
-- Elevators (func_elevator / func_movelinear / func_tracktrain platforms)
--------------------------------------------------------------------------------------------------------------
C.Platforms = C.Platforms or {}		-- [platform] = button or true
local platformMotion = setmetatable( {}, { __mode = "k" } )

function C.IsPlatform( ent )
	return IsValid( ent ) and ( C.Platforms[ ent ] ~= nil or PLATFORMS[ ent:GetClass() ] == true )
end

function C.GetPlatform( ply )
	local ground = IsValid( ply ) and ply:GetGroundEntity()
	if C.IsPlatform( ground ) then return ground end
end

function C.IsPlatformMoving( platform )
	if not IsValid( platform ) then return false end
	local now = CurTime()
	local m = platformMotion[ platform ]
	if not m then
		m = { pos = platform:GetPos(), t = now, moving = false }
		platformMotion[ platform ] = m
	elseif now - m.t >= 0.2 then
		local pos = platform:GetPos()
		m.moving = pos:DistToSqr( m.pos ) > 0.25 or platform:GetVelocity():LengthSqr() > 1
		m.pos, m.t = pos, now
	end
	return m.moving or platform:GetVelocity():LengthSqr() > 1
end

-- SurvivorElevatorEnter: the linked button, else the nearest button within 500
function C.FindElevatorButton( platform, from )
	local linked = C.Platforms[ platform ]
	if IsValid( linked ) and linked ~= true then return linked end
	local best, bestDist
	for _, ent in ipairs( ents.FindInSphere( from, ELEVATOR_BUTTON_RANGE ) ) do
		if BUTTONS[ ent:GetClass() ] then
			local d = ent:WorldSpaceCenter():DistToSqr( from )
			if not bestDist or d < bestDist then best, bestDist = ent, d end
		end
	end
	return best
end

--------------------------------------------------------------------------------------------------------------
-- Battlestations (TerrorNavArea::SPAWN_BATTLESTATION)
--------------------------------------------------------------------------------------------------------------
C.BattleStations = C.BattleStations or {}

function C.AddBattleStation( pos, radius )
	local spot = { pos = Vector( pos ), radius = radius or 64 }
	C.BattleStations[ #C.BattleStations + 1 ] = spot
	return spot
end

-- SurvivorLegsBattleStations::IsOccupied
local function IsOccupied( me, spot, l4d1 )
	local count = 0
	for _, ply in ipairs( player.GetAll() ) do
		if ply ~= me and S.IsAlly( ply ) and ( ply.L4D1PassingSurvivor == true ) == ( l4d1 == true )
			and ply:GetPos():DistToSqr( spot.pos ) <= spot.radius ^ 2 then count = count + 1 end
	end
	local allowed = math.max( 1, math.floor( ( 2 * spot.radius ) ^ 2 / 75 ^ 2 ) )
	return count >= allowed
end

local function AtStation( bot, spot ) return bot:GetPos():DistToSqr( spot.pos ) <= spot.radius ^ 2 end

--------------------------------------------------------------------------------------------------------------
-- Finale (CFinaleTrigger + CDirectorScriptedEventManager standard finale)
--------------------------------------------------------------------------------------------------------------
-- stages use the SDK enum names; PREPARATION is the radio-call wait between the trigger's first and finale use
C.STAGES = { "NONE", "PREPARATION", "HORDE_ATTACK_1", "HALFTIME_BOSS", "HORDE_ATTACK_2", "FINAL_BOSS", "HORDE_ESCAPE", "WON" }

function C.IsFinale()
	local F = C.Finale
	return F ~= nil and F.stage ~= "NONE" and F.stage ~= "PREPARATION"
end

function C.FinaleStage() return C.Finale and C.Finale.stage or "NONE" end

-- CDirectorScriptedEventManager::IsBattlefieldWon (finale: the escape has begun)
function C.IsBattlefieldWon() return C.Finale ~= nil and ( C.Finale.stage == "HORDE_ESCAPE" ) end

-- CDirector::IsFinaleVehicleReady
function C.IsFinaleVehicleReady()
	local F = C.Finale
	return C.IsFinale() and F.escape == "WAITING" and not C.MissionOver
end

local function SetStage( stage )
	local F = C.Finale
	local old = F.stage
	if old == stage then return end
	F.stage, F.stageTimer, F.stageStart = stage, nil, CurTime()
	hook.Run( "L4DFinaleStageChanged", stage, old )
end
C.SetFinaleStage = function( stage ) if C.Finale then SetStage( stage ) end end

function C.SetFinale( trigger, point, zone, twoStep )
	C.Finale = { trigger = IsValid( trigger ) and trigger or nil, point = point and Vector( point ) or ( IsValid( trigger ) and trigger:WorldSpaceCenter() ),
		zone = zone, twoStep = twoStep == true, triggerState = twoStep and "READY_FOR_FIRST_USE" or "READY_FOR_FINALE_USE",
		stage = "NONE", escape = "NONE", auto = true }
	return C.Finale
end

function C.FinaleUsePoint()
	local F = C.Finale
	if not F then return end
	if IsValid( F.trigger ) then return F.trigger:WorldSpaceCenter() end
	return F.point
end

-- CFinaleTrigger: a finale can only start when every standing survivor is in the finale area
function C.AreAllSurvivorsInFinaleArea()
	local F = C.Finale
	if not F or not F.zone then return true end
	for _, ply in ipairs( C.Survivors() ) do
		if not Terror.IsIncapacitated( ply ) and not InZone( ply, F.zone ) then return false end
	end
	return true
end

-- CFinaleTrigger::InputUse
function C.UseFinaleTrigger( user, force )
	local F = C.Finale
	if not F or C.MissionOver then return false end
	if F.triggerState == "READY_FOR_FIRST_USE" then
		F.triggerState = "READY_FOR_FINALE_USE"
		SetStage( "PREPARATION" )
		hook.Run( "L4DFinaleRadio", user )
		return true
	end
	if F.triggerState ~= "READY_FOR_FINALE_USE" then return false end
	if not force and not C.AreAllSurvivorsInFinaleArea() then
		if IsValid( user ) and not user:IsBot() then Report( user, "Everyone must be in the finale area to start the finale." ) end
		return false
	end
	return C.StartFinale( user )
end

-- CDirectorScriptedEventManager::StartFinale / OnFinaleStarted
function C.StartFinale( user )
	local F = C.Finale
	if not F or C.IsFinale() then return false end
	if hook.Run( "L4DFinaleStart", user ) == false then return false end
	F.triggerState = "USED"
	if IsValid( user ) then Speak( user, "FinaleTriggered", { TriggeredBy = user.L4DSurvivorBot and user.L4DSurvivorBot.character.who or "" } ) end
	Music( "SetFinale", true )
	SetStage( "HORDE_ATTACK_1" )
	C.StartPanicEvent( panicWaves:GetInt() )
	return true
end

-- panic events: waves of mobs; over once every wave is spawned and dead
function C.StartPanicEvent( waves )
	C.Panic = { waves = waves, wave = 0, next = CurTime(), mob = {} }
	hook.Run( "L4DCampaignPanicEvent", waves )
end
function C.IsPanicActive() return C.Panic ~= nil end
function C.EndPanicEvent() C.Panic = nil end

local navAreas
local function SpawnPosition( minRange, maxRange )
	navAreas = navAreas or Terror.GetAllNavAreas()
	local survivors = C.Survivors()
	if #navAreas == 0 or #survivors == 0 then return end
	local fallback
	for _ = 1, 16 do
		local area = navAreas[ math.random( #navAreas ) ]
		local pos = area and area:IsValid() and area:GetRandomPoint()
		if pos then
			local nearest = math.huge
			for _, ply in ipairs( survivors ) do nearest = math.min( nearest, ply:GetPos():Distance( pos ) ) end
			if nearest >= minRange and nearest <= maxRange then
				fallback = fallback or pos
				local hidden = true
				for _, ply in ipairs( survivors ) do
					local tr = util.TraceLine( { start = ply:EyePos(), endpos = pos + Vector( 0, 0, 50 ), mask = MASK_OPAQUE, filter = ply } )
					if not tr.Hit then hidden = false break end
				end
				if hidden then return pos end
			end
		end
	end
	return fallback
end
C.FindSpawnPosition = SpawnPosition
hook.Add( "InitPostEntity", "Terror.CampaignNav", function() navAreas = nil end )

function C.SpawnMob( count, panic )
	if hook.Run( "L4DCampaignSpawnMob", count, panic and panic.wave or 0 ) ~= nil then return end
	if not directorSpawns:GetBool() then return end
	for _ = 1, count do
		local pos = SpawnPosition( 600, 1500 )
		if not pos then break end
		local ent = ents.Create( "infected" )
		if not IsValid( ent ) then break end
		ent:SetPos( pos )
		ent:Spawn()
		ent:Activate()
		if ent.AttackSurvivorTeam then ent:AttackSurvivorTeam() end
		if panic then panic.mob[ ent ] = CurTime() end
	end
end

-- returns true when a Tank was (or will be) provided
function C.SpawnTank()
	if hook.Run( "L4DCampaignSpawnTank" ) ~= nil then return true end
	if not directorSpawns:GetBool() then return false end
	local pos = SpawnPosition( 800, 2000 )
	if not pos then return false end
	local tank = ents.Create( "l4d_tank" )
	if not IsValid( tank ) then return false end
	tank:SetPos( pos )
	tank:Spawn()
	tank:Activate()
	return true
end

local function UpdatePanic( now )
	local P = C.Panic
	if not P then return end
	local alive = 0
	for ent, born in pairs( P.mob ) do
		if Terror.IsAlive( ent ) and now - born < 90 then alive = alive + 1 else P.mob[ ent ] = nil end
	end
	if P.waves >= 0 and P.wave >= P.waves then
		if alive == 0 and now >= P.next then C.Panic = nil end
		return
	end
	if alive <= 3 and now >= P.next then
		P.wave = P.wave + 1
		P.next = now + stageDelay:GetFloat() + 5
		C.SpawnMob( mobSize:GetInt(), P )
	end
end

-- SendInRescueVehicle: FinaleEscapeStarted
function C.SendInRescueVehicle()
	local F = C.Finale
	if not F or F.escape ~= "NONE" then return end
	F.escape, F.vehicleAt = "INCOMING", CurTime() + rescueTime:GetFloat()
	Music( "OnFinaleFinalBattle" )
	hook.Run( "L4DFinaleEscapeStarted" )
end

-- FinaleEscapeVehicleReadyForSurvivors -> "FinalVehicleArrived"
function C.SetVehicleReady()
	local F = C.Finale
	if not F or F.escape == "WAITING" or F.escape == "LEAVING" or F.escape == "FINISHED" then return end
	if F.escape == "NONE" then C.SendInRescueVehicle() end
	if F.stage ~= "HORDE_ESCAPE" then SetStage( "HORDE_ESCAPE" ) end
	F.escape = "WAITING"
	local survivors = C.Survivors()
	if #survivors > 0 then Speak( survivors[ math.random( #survivors ) ], "FinalVehicleArrived" ) end
	hook.Run( "L4DFinaleVehicleReady" )
end

-- FinaleEscapeForceSurvivorPositions: the vehicle leaves
function C.VehicleLeave()
	local F = C.Finale
	if not F or F.escape ~= "WAITING" then return end
	F.escape, F.leaveAt = "LEAVING", CurTime() + 4
	hook.Run( "L4DFinaleVehicleLeaving" )
end

-- FinaleEscapeFinished
function C.FinaleWon()
	local F = C.Finale
	if not F then return end
	local rescued = {}
	for _, ply in ipairs( C.Survivors() ) do
		if C.InRescueVehicle( ply ) then rescued[ #rescued + 1 ] = ply end
	end
	F.escape = "FINISHED"
	SetStage( "WON" )
	C.Panic = nil
	C.MissionOver = true
	Music( "OnMissionWon" )
	Music( "SetMissionOver", true )
	Music( "SetFinale", false )
	hook.Run( "L4DFinaleWon", rescued )
end

-- skip the current stage's wait (gamemodes / l4d_campaign_finale_advance)
function C.AdvanceFinale()
	local F = C.Finale
	if not F then return end
	local nextStage = { NONE = "HORDE_ATTACK_1", PREPARATION = "HORDE_ATTACK_1", HORDE_ATTACK_1 = "HALFTIME_BOSS",
		HALFTIME_BOSS = "HORDE_ATTACK_2", HORDE_ATTACK_2 = "FINAL_BOSS", FINAL_BOSS = "HORDE_ESCAPE" }
	if F.stage == "NONE" or F.stage == "PREPARATION" then return C.StartFinale() end
	if F.stage == "HORDE_ESCAPE" then
		if F.escape == "WAITING" then C.VehicleLeave() else C.SetVehicleReady() end
		return
	end
	local stage = nextStage[ F.stage ]
	if not stage then return end
	C.Panic = nil
	if stage == "HORDE_ATTACK_2" then C.StartPanicEvent( panicWaves:GetInt() ) end
	if stage == "HORDE_ESCAPE" then C.SendInRescueVehicle() C.StartPanicEvent( -1 ) end
	F.tankSeen = nil
	SetStage( stage )
end

function C.StopFinale()
	local F = C.Finale
	if not F then return end
	F.stage, F.escape, F.tankSeen, F.stageTimer = "NONE", "NONE", nil, nil
	F.triggerState = F.twoStep and "READY_FOR_FIRST_USE" or "READY_FOR_FINALE_USE"
	C.Panic, C.MissionOver = nil, nil
	Music( "SetFinale", false )
	Music( "SetMissionOver", false )
end

-- CDirectorScriptedEventManager::UpdateStandardFinale
function C.UpdateFinale( now )
	local F = C.Finale
	if not F or not C.IsFinale() or F.stage == "WON" then return end
	UpdatePanic( now )
	if F.escape == "INCOMING" and F.vehicleAt and now >= F.vehicleAt and F.auto then C.SetVehicleReady() end
	if F.escape == "WAITING" then
		local survivors, boarded = 0, 0
		for _, ply in ipairs( C.Survivors() ) do
			if not Terror.IsIncapacitated( ply ) then
				survivors = survivors + 1
				if C.InRescueVehicle( ply ) then boarded = boarded + 1 end
			end
		end
		if survivors > 0 and boarded == survivors and F.auto then C.VehicleLeave() end
	elseif F.escape == "LEAVING" then
		if now >= F.leaveAt then C.FinaleWon() end
		return
	end
	if not F.auto then return end
	local quiet = not C.IsPanicActive() and not C.IsAnySurvivorInCombat()
	local tank = C.IsTankInPlay()
	local function Delayed( condition )
		if not condition then F.stageTimer = nil return false end
		F.stageTimer = F.stageTimer or now + stageDelay:GetFloat()
		return now >= F.stageTimer
	end
	local stage = F.stage
	if stage == "HORDE_ATTACK_1" or stage == "HORDE_ATTACK_2" then
		if Delayed( quiet ) then
			F.tankSeen = not C.SpawnTank() or nil
			SetStage( stage == "HORDE_ATTACK_1" and "HALFTIME_BOSS" or "FINAL_BOSS" )
		end
	elseif stage == "HALFTIME_BOSS" or stage == "FINAL_BOSS" then
		if tank then F.tankSeen = true end
		if Delayed( F.tankSeen and not tank and quiet ) then
			F.tankSeen = nil
			if stage == "HALFTIME_BOSS" then
				SetStage( "HORDE_ATTACK_2" )
				C.StartPanicEvent( panicWaves:GetInt() )
			else
				C.SendInRescueVehicle()
				F.escapePanicAt = now + stageDelay:GetFloat()
				SetStage( "HORDE_ESCAPE" )
			end
		end
	elseif stage == "HORDE_ESCAPE" then
		if F.escapePanicAt and now >= F.escapePanicAt then
			F.escapePanicAt = nil
			C.StartPanicEvent( -1 )
		end
		-- the Tanks keep coming during the escape
		if F.escape ~= "FINISHED" and Delayed( not tank ) then
			F.stageTimer = nil
			C.SpawnTank()
		end
	end
end

--------------------------------------------------------------------------------------------------------------
-- Rescue vehicle (TerrorNavArea::RESCUE_VEHICLE)
--------------------------------------------------------------------------------------------------------------
function C.SetRescueVehicle( zone, loading )
	C.Rescue = { zone = zone, center = C.ZoneCenter( zone ), loading = loading and Vector( loading ) or nil }
	return C.Rescue
end

function C.InRescueVehicle( ply )
	return C.Rescue ~= nil and InZone( ply, C.Rescue.zone )
end

-- NumHumansInRescueVehicleScan
function C.NumHumansInRescueVehicle()
	local R = C.Rescue
	if not R then return 0 end
	local count = 0
	for _, ply in ipairs( C.Survivors() ) do
		if not ply:IsBot() and ( InZone( ply, R.zone ) or ply:GetPos():DistToSqr( R.center ) <= RESCUE_HUMAN_RANGE ^ 2 ) then count = count + 1 end
	end
	return count
end

-- SurvivorBot::IsEscortingHumanPlayers / IsAllowedToMoveToRescueVehicle
function C.IsEscortingHumans() return not C.IsAllBotTeam() and C.IsFinale() end
function C.IsAllowedToMoveToRescueVehicle()
	if not C.IsEscortingHumans() then return true end
	return C.NumHumansInRescueVehicle() > 0
end

--------------------------------------------------------------------------------------------------------------
-- Director think: safe area, checkpoint, finale
--------------------------------------------------------------------------------------------------------------
C.HumanStill = C.HumanStill or setmetatable( {}, { __mode = "k" } )
C.Reached = C.Reached or setmetatable( {}, { __mode = "k" } )

function C.HumanStillTime( ply, now )
	local still = C.HumanStill[ ply ]
	return still and ( now or CurTime() ) - still.since or 0
end

function C.Think( now )
	now = now or CurTime()
	local survivors = C.Survivors()
	for _, ply in ipairs( survivors ) do
		if not ply:IsBot() then
			local still = C.HumanStill[ ply ]
			if not still or still.pos:DistToSqr( ply:GetPos() ) > 16 ^ 2 then C.HumanStill[ ply ] = { pos = ply:GetPos(), since = now } end
		end
	end
	-- CDirector::HasAnySurvivorLeftSafeArea
	if C.Start and not C.LeftSafeArea then
		for _, ply in ipairs( survivors ) do
			if not InZone( ply, C.Start ) and not InZone( ply, C.Goal ) then
				C.LeftSafeArea = true
				Music( "OnLeaveMissionStartArea" )
				hook.Run( "L4DCampaignLeftSafeArea", ply )
				break
			end
		end
	end
	if C.Goal then
		local inside, standing = 0, 0
		for _, ply in ipairs( survivors ) do
			if InZone( ply, C.Goal ) then
				if not C.Reached[ ply ] then
					C.Reached[ ply ] = true
					if not ply:IsBot() then Music( "OnCheckpointReached", ply ) end
					hook.Run( "L4DCheckpointReached", ply, C.Goal )
				end
				if not Terror.IsIncapacitated( ply ) then inside = inside + 1 end
			end
			if not Terror.IsIncapacitated( ply ) then standing = standing + 1 end
		end
		local sealed = standing > 0 and inside == standing and AllDoorsClosed( C.Goal )
		if sealed and not C.Sealed then
			C.Sealed = true
			hook.Run( "L4DCheckpointSealed", C.Goal )
		elseif not sealed then
			C.Sealed = nil
		end
	end
	C.UpdateFinale( now )
end

timer.Create( "Terror.Campaign", 0.25, 0, function() C.Think( CurTime() ) end )

-- restart progress (new round / l4d_campaign_reset)
function C.ResetProgress()
	C.LeftSafeArea, C.Sealed, C.MissionOver = nil, nil, nil
	C.Reached = setmetatable( {}, { __mode = "k" } )
	C.StopFinale()
	for _, ply in ipairs( player.GetAll() ) do
		local state = ply.L4DSurvivorBot
		if state then state.cmpLeftCheckpoint, state.cmpLeaving, state.cmpReached = nil, nil, nil end
	end
end

function C.ClearAll()
	C.Start, C.Goal, C.Finale, C.Rescue = nil, nil, nil, nil
	C.Platforms, C.BattleStations = {}, {}
	C.ResetProgress()
end

--------------------------------------------------------------------------------------------------------------
-- Map detection (L4D maps ported to GMod, or maps built with these entity names)
--------------------------------------------------------------------------------------------------------------
local function FindDoors( zone, pad )
	local doors = {}
	pad = pad or 48
	local grown = { mins = zone.mins - Vector( pad, pad, 0 ), maxs = zone.maxs + Vector( pad, pad, 0 ) }
	for class in pairs( DOORS ) do
		for _, door in ipairs( ents.FindByClass( class ) ) do
			if C.Contains( grown, door:WorldSpaceCenter() ) then doors[ #doors + 1 ] = door end
		end
	end
	return doors
end
C.FindDoors = FindDoors

local function BrushZone( ent )
	local mins, maxs = ent:WorldSpaceAABB()
	if mins and maxs and ( maxs - mins ):LengthSqr() > 1 then return { mins = mins, maxs = maxs + Vector( 0, 0, 16 ), doors = {} } end
end

function C.DetectMap()
	local found = {}
	local checkpointDoors = {}
	for class in pairs( DOORS ) do
		for _, door in ipairs( ents.FindByClass( class ) ) do
			local name = string.lower( door:GetName() or "" )
			if class == "prop_door_rotating_checkpoint" or name:find( "checkpoint", 1, true ) then checkpointDoors[ #checkpointDoors + 1 ] = door end
		end
	end
	-- the starting saferoom: survivor spawn points + the "checkpoint_exit" door
	local spawns = {}
	for _, class in ipairs( { "info_survivor_position", "info_player_start" } ) do
		for _, ent in ipairs( ents.FindByClass( class ) ) do spawns[ #spawns + 1 ] = ent:GetPos() end
		if #spawns > 0 then break end
	end
	if #spawns > 0 then
		local zone = C.MakeZone( spawns[ 1 ], 160 )
		for _, pos in ipairs( spawns ) do
			zone.mins = Vector( math.min( zone.mins.x, pos.x - 160 ), math.min( zone.mins.y, pos.y - 160 ), math.min( zone.mins.z, pos.z - 48 ) )
			zone.maxs = Vector( math.max( zone.maxs.x, pos.x + 160 ), math.max( zone.maxs.y, pos.y + 160 ), math.max( zone.maxs.z, pos.z + 128 ) )
		end
		local center = C.ZoneCenter( zone )
		for _, door in ipairs( checkpointDoors ) do
			if string.lower( door:GetName() or "" ):find( "exit", 1, true ) and door:GetPos():Distance( center ) < 1024 then zone.doors[ #zone.doors + 1 ] = door end
		end
		if #zone.doors > 0 then C.Start = zone found[ #found + 1 ] = "start checkpoint" end
	end
	-- the goal saferoom: the changelevel volume (or landmark) + the "checkpoint_entrance" door
	local volume = ents.FindByClass( "trigger_changelevel" )[ 1 ] or ents.FindByClass( "info_changelevel" )[ 1 ]
	local zone = IsValid( volume ) and BrushZone( volume )
	local landmark = ents.FindByClass( "info_landmark" )[ 1 ]
	if not zone and IsValid( landmark ) then zone = C.MakeZone( landmark:GetPos(), 256 ) end
	if zone then
		zone.doors = FindDoors( zone, 96 )
		C.Goal = zone
		found[ #found + 1 ] = "goal checkpoint"
	end
	-- finale
	local trigger = ents.FindByClass( "trigger_finale" )[ 1 ] or ents.FindByName and ents.FindByName( "trigger_finale" )[ 1 ]
	if IsValid( trigger ) then
		C.SetFinale( trigger, nil, C.MakeZone( trigger:GetPos(), 1500, 512 ), false )
		found[ #found + 1 ] = "finale"
	end
	-- rescue vehicle: the escape trigger volume
	for _, ent in ipairs( ents.FindByClass( "trigger_multiple" ) ) do
		local name = string.lower( ent:GetName() or "" )
		if name:find( "escape", 1, true ) or name:find( "rescue", 1, true ) then
			local rescue = BrushZone( ent )
			if rescue then C.SetRescueVehicle( rescue ) found[ #found + 1 ] = "rescue vehicle" break end
		end
	end
	return found
end

--------------------------------------------------------------------------------------------------------------
-- Persistence (data/l4d_campaign/<map>.json): Sandbox setups survive map reloads
--------------------------------------------------------------------------------------------------------------
local function Ref( ent ) return IsValid( ent ) and { class = ent:GetClass(), pos = ent:GetPos() } or nil end
local function Resolve( ref )
	if not ref or not ref.class or not ref.pos then return end
	local best, bestDist
	for _, ent in ipairs( ents.FindByClass( ref.class ) ) do
		local d = ent:GetPos():DistToSqr( ref.pos )
		if d <= 48 ^ 2 and ( not bestDist or d < bestDist ) then best, bestDist = ent, d end
	end
	return best
end
local function SaveZone( zone )
	if not zone then return end
	local doors = {}
	for _, door in ipairs( zone.doors or {} ) do doors[ #doors + 1 ] = Ref( door ) end
	return { mins = zone.mins, maxs = zone.maxs, doors = doors }
end
local function LoadZone( data )
	if not data or not data.mins or not data.maxs then return end
	local zone = { mins = Vector( data.mins ), maxs = Vector( data.maxs ), doors = {} }
	for _, ref in ipairs( data.doors or {} ) do
		local door = Resolve( ref )
		if door then zone.doors[ #zone.doors + 1 ] = door end
	end
	return zone
end

local function DataPath() return "l4d_campaign/" .. string.lower( game.GetMap() ) .. ".json" end

function C.Save()
	local data = { start = SaveZone( C.Start ), goal = SaveZone( C.Goal ), stations = C.BattleStations, platforms = {} }
	if C.Finale then data.finale = { trigger = Ref( C.Finale.trigger ), point = C.Finale.point, zone = SaveZone( C.Finale.zone ), twoStep = C.Finale.twoStep } end
	if C.Rescue then data.rescue = { zone = SaveZone( C.Rescue.zone ), loading = C.Rescue.loading } end
	for platform, button in pairs( C.Platforms ) do
		if IsValid( platform ) then data.platforms[ #data.platforms + 1 ] = { platform = Ref( platform ), button = button ~= true and Ref( button ) or nil } end
	end
	file.CreateDir( "l4d_campaign" )
	file.Write( DataPath(), util.TableToJSON( data, true ) )
	return DataPath()
end

function C.Load()
	local text = file.Read( DataPath(), "DATA" )
	local data = text and util.JSONToTable( text )
	if not data or not next( data ) then return false end
	C.ClearAll()
	C.Start, C.Goal = LoadZone( data.start ), LoadZone( data.goal )
	if data.finale then C.SetFinale( Resolve( data.finale.trigger ), data.finale.point, LoadZone( data.finale.zone ), data.finale.twoStep ) end
	if data.rescue and data.rescue.zone then C.SetRescueVehicle( LoadZone( data.rescue.zone ), data.rescue.loading ) end
	for _, spot in ipairs( data.stations or {} ) do if spot.pos then C.AddBattleStation( Vector( spot.pos ), spot.radius ) end end
	for _, entry in ipairs( data.platforms or {} ) do
		local platform = Resolve( entry.platform )
		if platform then C.Platforms[ platform ] = Resolve( entry.button ) or true end
	end
	return true
end

local function Setup()
	if C.Load() then return end
	C.ClearAll()
	if autodetect:GetBool() then C.DetectMap() end
end
hook.Add( "InitPostEntity", "Terror.Campaign", Setup )
hook.Add( "PostCleanupMap", "Terror.Campaign", Setup )

-- a human pressing the finale trigger
hook.Add( "PlayerUse", "Terror.Campaign", function( ply, ent )
	local F = C.Finale
	if F and IsValid( F.trigger ) and ent == F.trigger and IsTeamSurvivor( ply ) and CurTime() >= ( ply.L4DCampaignNextUse or 0 ) then
		ply.L4DCampaignNextUse = CurTime() + 1
		C.UseFinaleTrigger( ply )
	end
end )

--------------------------------------------------------------------------------------------------------------
-- Interfaces read by the legs (survivorlegs.lua / survivorteam.lua)
--------------------------------------------------------------------------------------------------------------
-- straight-line flow from the start saferoom towards the goal (no flow distances in GMod nav meshes)
function S.CampaignFlow( pos )
	if not C.Start or not C.Goal then return end
	if isentity( pos ) then pos = pos:GetPos() end
	local from, to = C.ZoneCenter( C.Start ), C.ZoneCenter( C.Goal )
	local dir = to - from
	local len = dir:Length()
	if len < 1 then return end
	return ( pos - from ):Dot( dir / len )
end
function S.CampaignNearCheckpoint( ply ) return C.Goal ~= nil and IsValid( ply ) and ply:GetPos():DistToSqr( C.ZoneCenter( C.Goal ) ) < 1500 ^ 2 end
function S.CampaignInCheckpoint( ply ) return IsValid( ply ) and C.InCheckpoint( ply:GetPos() ) end
function S.CampaignLeftStartArea( ply )
	if not C.Start then return nil end
	return C.LeftSafeArea == true
end
function S.CampaignTeamReady()
	for _, ply in ipairs( C.Survivors() ) do
		local state = ply:IsBot() and ply.L4DSurvivorBot
		if state and not ( state.cmpLeftCheckpoint or ( state.cmpLeaving and state.cmpLeaving.ready ) ) then return false end
	end
	return true
end
-- where MoveTowardsNextCheckpoint walks: the goal saferoom, else the finale trigger
function S.CampaignEscapeGoal( bot )
	if C.Goal and not InZone( bot, C.Goal ) then return C.ZoneCenter( C.Goal ) end
	local F = C.Finale
	if F and F.stage == "NONE" and F.zone and not InZone( bot, F.zone ) then return C.FinaleUsePoint() end
end
function S.CampaignFinaleState()
	local F = C.Finale
	if not F or F.stage == "NONE" then return nil end
	if F.stage == "PREPARATION" then return "battlefield" end
	if F.stage == "HORDE_ESCAPE" or F.stage == "WON" then return "won" end
	return "finale"
end
function S.CampaignRescueVehicleReady() return C.IsFinaleVehicleReady() end

--------------------------------------------------------------------------------------------------------------
-- SurvivorBot behaviours
--------------------------------------------------------------------------------------------------------------
-- PERFORM( SaveFriends / UseHealing / RescueImmobilized / Scavenge ): those fragments outrank the campaign
local function Busy( state )
	return state.rescue ~= nil or state.assist ~= nil or state.scavenge ~= nil or IsValid( state.mountGoal )
end

local function Follow( bot, state, now, goal, stop ) return S.BotFollow( bot, state, now, goal, stop ) end

local function LookAt( bot, pos ) return ( pos - bot:GetShootPos() ):Angle() end

-- SurvivorUseObject: in range and facing the use point
local function CanUse( bot, point )
	local eye = bot:GetShootPos()
	if eye:DistToSqr( point ) >= USE_RANGE ^ 2 and bot:GetPos():DistToSqr( point ) >= USE_RANGE ^ 2 then return false end
	return ( point - eye ):GetNormalized():Dot( bot:GetAimVector() ) > 0.7
end

-- CheckIfReadyToLeaveCheckpoint: a primary weapon, dual pistols, a melee weapon or a magnum
function C.IsReadyToLeaveCheckpoint( bot )
	if S.GetPrimaryWeapon and IsValid( S.GetPrimaryWeapon( bot ) ) then return true end
	if bot:HasWeapon( "weapon_l4d2_pistol_dual" ) or bot:HasWeapon( "weapon_l4d2_pistol_magnum" ) then return true end
	for _, weapon in ipairs( bot:GetWeapons() ) do
		if weapon.L4DMelee then return true end
	end
	return false
end

local function HealSelfButtons( bot, state )
	if S.GetAction( bot ) or not bot:HasWeapon( S.Kit ) then return 0 end
	local kit = bot:GetWeapon( S.Kit )
	if bot:GetActiveWeapon() ~= kit then bot:SelectWeapon( S.Kit ) return 0 end
	S.UseItem( kit, bot )
	return IN_ATTACK
end

-- SurvivorCheckpointLeaving: mill about the starting saferoom until someone leaves
local function LeavingWanderGoal( bot, zone )
	local origin = bot:GetPos()
	local area = navmesh.GetNavArea( origin, 64 )
	local candidates = {}
	if area then
		for _, adjacent in ipairs( area:GetAdjacentAreas() ) do
			local center = adjacent:GetCenter()
			local ok = C.Contains( zone, center ) and math.abs( center.z - origin.z ) < 9
			for _, door in ipairs( zone.doors ) do
				if IsValid( door ) and door:WorldSpaceCenter():DistToSqr( center ) < CHECKPOINT_DOOR_AVOID ^ 2 then ok = false end
			end
			if ok then
				for _, ply in ipairs( player.GetAll() ) do
					if ply ~= bot and S.IsAlly( ply ) and ply:GetPos():DistToSqr( center ) < 32 ^ 2 then ok = false break end
				end
			end
			if ok then candidates[ #candidates + 1 ] = center end
		end
	end
	if #candidates > 0 then return candidates[ math.random( #candidates ) ] end
	for _ = 1, 6 do
		local yaw, dist = math.Rand( 0, 360 ), math.Rand( 48, 160 )
		local pos = origin + Angle( 0, yaw, 0 ):Forward() * dist
		local ok = C.Contains( zone, pos )
		for _, door in ipairs( zone.doors ) do
			if IsValid( door ) and door:WorldSpaceCenter():DistToSqr( pos ) < CHECKPOINT_DOOR_AVOID ^ 2 then ok = false end
		end
		if ok and S.BotCanWalkTo( bot, pos ) then return pos end
	end
end

local function DoorAhead( bot, dir )
	if not dir then return false end
	local origin = bot:WorldSpaceCenter()
	local tr = util.TraceHull( { start = origin, endpos = origin + dir:GetNormalized() * 50, mins = Vector( -8, -8, -8 ), maxs = Vector( 8, 8, 8 ), filter = bot, mask = MASK_PLAYERSOLID } )
	return IsValid( tr.Entity ) and DOORS[ tr.Entity:GetClass() ] == true
end

S.RegisterBotBehavior( {
	name = "CheckpointLeaving", priority = 60,
	Update = function( bot, state, now )
		local zone = C.Start
		if not zone or state.cmpLeftCheckpoint or bot.L4D1PassingSurvivor then return false end
		if C.LeftSafeArea then
			state.cmpLeftCheckpoint = true
			Speak( bot, "SurvivorBotLeavingCheckpoint" )
			return false
		end
		if not InZone( bot, zone ) then state.cmpLeftCheckpoint = true return false end
		local L = state.cmpLeaving
		if not L then
			L = { wait = now + math.Rand( 2, 4 ) }
			state.cmpLeaving = L
		end
		L.heal = Terror.GetDifficulty() ~= "Impossible" and bot:Health() < 75 and bot:HasWeapon( S.Kit )
		L.ready = not L.heal and C.IsReadyToLeaveCheckpoint( bot )
		if Busy( state ) then return false end
		-- TryLeaveCheckpoint: an all-bot team goes once everyone is ready
		if C.IsAllBotTeam() and S.CampaignTeamReady() then
			state.cmpLeftCheckpoint = true
			return false
		end
		if L.goal and bot:GetPos():DistToSqr( L.goal ) < 24 ^ 2 then
			L.goal, L.wait = nil, now + math.Rand( 3, 20 )
		end
		if now < L.wait then return true end
		-- don't bump into friends
		for _, ply in ipairs( player.GetAll() ) do
			if ply ~= bot and S.IsAlly( ply ) and ply:GetPos():DistToSqr( bot:GetPos() ) < 50 ^ 2 then
				local to = ( ply:GetPos() - bot:GetPos() ):GetNormalized()
				if to:Dot( bot:GetForward() ) > 0.5 then
					L.goal, L.wait = nil, now + math.Rand( 1, 3 )
					return true
				end
			end
		end
		if not L.goal then
			L.goal = LeavingWanderGoal( bot, zone )
			if not L.goal then L.wait = now + math.Rand( 1, 3 ) end
		end
		return true
	end,
	Move = function( bot, state, now )
		local L = state.cmpLeaving
		if not L or not L.goal or now < L.wait or L.heal then return end
		local dir, jump, ladder = Follow( bot, state, now, L.goal, 16 )
		-- OnContact( door ): stop and wait rather than opening the saferoom door
		if DoorAhead( bot, dir ) then
			L.goal, L.wait = nil, now + math.Rand( 1, 3 )
			return
		end
		return dir, jump, ladder
	end,
	View = function( bot, state, now )
		local L = state.cmpLeaving
		if L and L.goal and not Terror.IsAlive( state.target ) then return LookAt( bot, L.goal + Vector( 0, 0, 56 ) ) end
	end,
	Buttons = function( bot, state, now )
		local L = state.cmpLeaving
		if L and L.heal and not Terror.IsAlive( state.target ) then return HealSelfButtons( bot, state ) end
		return 0
	end,
} )

-- SurvivorCheckpointReached + SurvivorCloseDoor
local function FarthestPointFrom( bot, zone, from )
	local lo, hi = zone.mins, zone.maxs
	local z = bot:GetPos().z
	local best, bestDist
	for _, fx in ipairs( { 0.2, 0.5, 0.8 } ) do
		for _, fy in ipairs( { 0.2, 0.5, 0.8 } ) do
			local pos = Vector( lo.x + ( hi.x - lo.x ) * fx, lo.y + ( hi.y - lo.y ) * fy, z )
			local d = pos:DistToSqr( from )
			if not bestDist or d > bestDist then best, bestDist = pos, d end
		end
	end
	return best
end

S.RegisterBotBehavior( {
	name = "CheckpointReached", priority = 55,
	Update = function( bot, state, now )
		local zone = C.Goal
		if not zone or bot.L4D1PassingSurvivor or not InZone( bot, zone ) or C.ShouldLeaveSaferoomToHelpTeammates() then
			state.cmpReached = nil
			return false
		end
		local R = state.cmpReached
		if not R then
			R = { closeDoorAt = now + closeDoorInterval:GetFloat(), nextCheck = now }
			state.cmpReached = R
			Speak( bot, "SurvivorBotReachedCheckpoint" )
		end
		if Busy( state ) then return false end
		if R.closing then
			local door = R.closing
			if not C.IsDoorOpen( door ) or now > R.giveUp then
				R.closing = nil
			elseif CanUse( bot, door:WorldSpaceCenter() ) then
				C.CloseDoor( bot, door )
				Speak( bot, "SurvivorBotClosingDoorBehindUs" )
				R.closing = nil
			end
			return true
		end
		if now >= R.nextCheck then
			R.nextCheck = now + math.Rand( 1, 2 )
			local door = OpenDoor( zone, bot:GetPos() )
			if door and now >= R.closeDoorAt then
				R.closeDoorAt = now + closeDoorInterval:GetFloat()
				if C.SealCheckpointCheck( bot, zone, door ) then
					Speak( bot, "SurvivorBotMovingToCloseCheckpointDoor" )
					R.closing, R.giveUp = door, now + 5
					return true
				end
			end
			R.away = nil
			if door and door:WorldSpaceCenter():DistToSqr( bot:GetPos() ) < LEAVE_DOOR_RANGE ^ 2 then
				R.away = FarthestPointFrom( bot, zone, door:WorldSpaceCenter() )
			end
		end
		return true
	end,
	Move = function( bot, state, now )
		local R = state.cmpReached
		if not R then return end
		if IsValid( R.closing ) then
			if R.closing:WorldSpaceCenter():DistToSqr( bot:GetShootPos() ) < ( USE_RANGE * 0.75 ) ^ 2 then return end
			return Follow( bot, state, now, R.closing:WorldSpaceCenter(), USE_RANGE * 0.5 )
		end
		if R.away then return Follow( bot, state, now, R.away, 24 ) end
	end,
	View = function( bot, state, now )
		local R = state.cmpReached
		if R and IsValid( R.closing ) and R.closing:WorldSpaceCenter():DistToSqr( bot:GetShootPos() ) < 200 ^ 2 then
			return LookAt( bot, R.closing:WorldSpaceCenter() )
		end
	end,
} )

-- SurvivorElevatorEnter / SurvivorElevatorRide
S.RegisterBotBehavior( {
	name = "Elevator", priority = 50,
	Update = function( bot, state, now )
		local platform = not bot.L4D1PassingSurvivor and C.GetPlatform( bot )
		if not platform then state.cmpElevator = nil return false end
		local E = state.cmpElevator
		if not E or E.platform ~= platform then
			E = { platform = platform, since = now }
			state.cmpElevator = E
		end
		if C.IsPlatformMoving( platform ) then
			E.riding, E.button = true, nil
			E.since = now
			return true
		end
		if E.riding then E.arrived, E.riding = true, nil end
		if E.arrived or Busy( state ) then return false end
		local leader = state.leader
		if IsValid( leader ) and not leader:IsBot() and C.GetPlatform( leader ) ~= platform then return false end
		if E.button then
			if not IsValid( E.button ) or now > E.giveUp then E.button = nil
			elseif CanUse( bot, E.button:WorldSpaceCenter() ) then
				C.UseEntity( bot, E.button )
				E.button, E.since = nil, now + 1
			end
			return true
		end
		if C.IsAllBotTeam() and now - E.since > 5 then
			local button = C.FindElevatorButton( platform, bot:GetPos() )
			if not button then
				E.since = now
			elseif ClosestSurvivorTo( button:WorldSpaceCenter() ) == bot then
				E.button, E.giveUp = button, now + 10
			end
		end
		return true
	end,
	Move = function( bot, state, now )
		local E = state.cmpElevator
		if E and IsValid( E.button ) then return Follow( bot, state, now, E.button:WorldSpaceCenter(), 40 ) end
	end,
	View = function( bot, state, now )
		local E = state.cmpElevator
		if E and IsValid( E.button ) and E.button:WorldSpaceCenter():DistToSqr( bot:GetShootPos() ) < 200 ^ 2 then
			return LookAt( bot, E.button:WorldSpaceCenter() )
		end
	end,
} )

-- SurvivorLegsMeetRescueVehicleArrival / SurvivorLegsEnterRescueVehicle
S.RegisterBotBehavior( {
	name = "RescueVehicle", priority = 45,
	Update = function( bot, state, now )
		local R = C.Rescue
		if not R or bot.L4D1PassingSurvivor or not C.IsFinale() or C.MissionOver or Busy( state ) or not C.IsAllowedToMoveToRescueVehicle() then
			state.cmpRescue = nil
			return false
		end
		local mode
		if C.IsFinaleVehicleReady() then mode = "enter"
		elseif C.IsBattlefieldWon() then mode = "meet"
		else state.cmpRescue = nil return false end
		if state.cmpRescue ~= mode then
			state.cmpRescue = mode
			Speak( bot, mode == "enter" and "SurvivorBotEnteringRescueVehicle" or "SurvivorBotMovingToRescueVehicle" )
		end
		-- inside, but the humans aren't: go back and escort them
		if mode == "enter" and C.InRescueVehicle( bot ) and not C.IsAllBotTeam() and C.NumHumansInRescueVehicle() == 0 then return false end
		return true
	end,
	Move = function( bot, state, now )
		local R = C.Rescue
		if not R then return end
		if state.cmpRescue == "enter" then
			if C.InRescueVehicle( bot ) and bot:GetPos():DistToSqr( R.center ) < 48 ^ 2 then return end
			return Follow( bot, state, now, R.center, 16 )
		end
		local goal = R.loading or R.center
		return Follow( bot, state, now, goal, loadingRange:GetFloat() )
	end,
} )

-- InteractWithUsables: an all-bot team starts the finale once everyone is in the finale area
S.RegisterBotBehavior( {
	name = "UseFinaleTrigger", priority = 40,
	Update = function( bot, state, now )
		local F = C.Finale
		local U = state.cmpUse
		if not F or bot.L4D1PassingSurvivor or F.triggerState == "USED" or Busy( state ) or not C.IsAllBotTeam()
			or C.IsPanicActive() or C.IsTankInPlay() then
			if U then U.point = nil end
			return false
		end
		if not U then U = { next = now } state.cmpUse = U end
		if not U.point and now >= U.next then
			U.next = now + math.Rand( 3, 5 )
			local point = C.FinaleUsePoint()
			if point and bot:GetPos():DistToSqr( point ) <= useButtonRange:GetFloat() ^ 2 and C.AreAllSurvivorsInFinaleArea()
				and ClosestSurvivorTo( point ) == bot then
				U.point, U.giveUp = point, now + 20
			end
		end
		if not U.point then return false end
		if now > U.giveUp then U.point, U.next = nil, now + math.Rand( 20, 30 ) return false end
		if CanUse( bot, U.point ) then
			-- a trigger entity reaches C.UseFinaleTrigger through the PlayerUse hook
			if IsValid( F.trigger ) then C.UseEntity( bot, F.trigger ) else C.UseFinaleTrigger( bot ) end
			U.point, U.next = nil, now + math.Rand( 20, 30 )
		end
		return true
	end,
	Move = function( bot, state, now )
		local U = state.cmpUse
		if U and U.point then return Follow( bot, state, now, U.point, 40 ) end
	end,
	View = function( bot, state, now )
		local U = state.cmpUse
		if U and U.point and U.point:DistToSqr( bot:GetShootPos() ) < 200 ^ 2 then return LookAt( bot, U.point ) end
	end,
} )

-- SurvivorLegsBattleStations::FindBattleStation
local function FindBattleStation( bot, B, now )
	if now < ( B.find or 0 ) then return B.spot end
	B.find = now + math.Rand( 0.5, 2 )
	local stations = C.BattleStations
	if #stations == 0 then return B.spot end
	local human
	local humanDist
	for _, ply in ipairs( C.Survivors() ) do
		if not ply:IsBot() then
			local d = ply:GetPos():DistToSqr( bot:GetPos() )
			if not humanDist or d < humanDist then human, humanDist = ply, d end
		end
	end
	if human then
		if C.HumanStillTime( human, now ) < stationHoldTime:GetFloat() then return B.spot end
		local current = B.spot
		if current and human:GetPos():DistToSqr( current.pos ) > maxStationRange:GetFloat() ^ 2 then current = nil end
		local best = current
		local bestDist = current and 0.5 * human:GetPos():DistToSqr( current.pos ) or maxStationRange:GetFloat() ^ 2
		for _, spot in ipairs( stations ) do
			if not IsOccupied( bot, spot ) then
				local d = human:GetPos():DistToSqr( spot.pos )
				if d < bestDist then best, bestDist = spot, d end
			end
		end
		return best
	end
	return stations[ math.random( #stations ) ]
end

local BATTLE_STAGES = { PREPARATION = true, HORDE_ATTACK_1 = true, HALFTIME_BOSS = true, HORDE_ATTACK_2 = true, FINAL_BOSS = true }
S.RegisterBotBehavior( {
	name = "BattleStations", priority = 20,
	Update = function( bot, state, now )
		local F = C.Finale
		if not F or bot.L4D1PassingSurvivor or not BATTLE_STAGES[ F.stage ] or C.IsTankInPlay() or #C.BattleStations == 0 or Busy( state ) then
			state.cmpBattle = nil
			return false
		end
		local B = state.cmpBattle
		if not B then
			B = { retry = now }
			state.cmpBattle = B
			Speak( bot, "SurvivorBotMovingToBattleStation", { Where = "FINALE" } )
		end
		local spot = B.spot
		if spot then
			if AtStation( bot, spot ) then
				if now >= B.retry then
					local human = state.leader
					if IsValid( human ) and not human:IsBot() and human:GetPos():DistToSqr( spot.pos ) > giveUpStationRange:GetFloat() ^ 2 then B.spot = nil end
					B.spot = FindBattleStation( bot, B, now )
					B.retry = now + math.Rand( 0.5, 2 )
				end
			elseif IsOccupied( bot, spot ) then
				B.spot = nil
			else
				B.retry = now + math.Rand( 5, 10 )
			end
			return true
		end
		B.spot = FindBattleStation( bot, B, now )
		return B.spot ~= nil
	end,
	Move = function( bot, state, now )
		local B = state.cmpBattle
		if B and B.spot and not AtStation( bot, B.spot ) then return Follow( bot, state, now, B.spot.pos, B.spot.radius * 0.5 ) end
	end,
} )

-- SurvivorLegsStayClose: follow the leader onto an elevator
S.RegisterBotBehavior( {
	name = "StayCloseElevator", priority = 15,
	Update = function( bot, state, now )
		local leader = state.leader
		if bot.L4D1PassingSurvivor or Busy( state ) or not IsValid( leader ) or leader:IsBot() then return false end
		local platform = C.GetPlatform( leader )
		return platform ~= nil and C.GetPlatform( bot ) ~= platform and not C.IsPlatformMoving( platform )
	end,
	Move = function( bot, state, now )
		if IsValid( state.leader ) then return Follow( bot, state, now, state.leader, 48 ) end
	end,
} )

-- MoveTowardsNextCheckpoint for an all-bot team when no legs module provides it
S.RegisterBotBehavior( {
	name = "MoveToNextCheckpoint", priority = 10,
	Update = function( bot, state, now )
		if S.BotLegs or bot.L4D1PassingSurvivor or Busy( state ) or not C.IsAllBotTeam() then return false end
		if C.Start and not C.LeftSafeArea and not state.cmpLeftCheckpoint then return false end
		state.cmpGoal = S.CampaignEscapeGoal( bot )
		return state.cmpGoal ~= nil
	end,
	Move = function( bot, state, now )
		if state.cmpGoal then return Follow( bot, state, now, state.cmpGoal, 32 ) end
	end,
} )

--------------------------------------------------------------------------------------------------------------
-- L4D1SurvivorBehavior (The Passing): passive helpers who hold battlestations and man the guns
--------------------------------------------------------------------------------------------------------------
function C.SetL4D1Survivor( bot, enable )
	if not IsValid( bot ) then return end
	bot.L4D1PassingSurvivor = enable and true or nil
	local gun = not enable and S.GetMountedGun( bot )
	if gun and gun.Dismount then gun:Dismount() end
end

local function L4D1Active( bot )
	return bot.L4D1PassingSurvivor and l4d1Behavior:GetBool()
end

-- L4D1SurvivorLegsBattleStations: a random unoccupied battlestation every 10-15 s
local function L4D1Station( bot, state, now )
	local B = state.cmpL4D1Station or {}
	state.cmpL4D1Station = B
	if B.spot and ( not AtStation( bot, B.spot ) and IsOccupied( bot, B.spot, true ) ) then B.spot = nil end
	if not B.spot or now >= ( B.repick or 0 ) then
		local free = {}
		for _, spot in ipairs( C.BattleStations ) do
			if not IsOccupied( bot, spot, true ) or spot == B.spot then free[ #free + 1 ] = spot end
		end
		B.spot = #free > 0 and free[ math.random( #free ) ] or nil
		B.repick = now + ( B.spot and math.Rand( 10, 15 ) or math.Rand( 0.5, 2 ) )
	end
	return B.spot
end

S.RegisterBotBehavior( {
	name = "L4D1Survivor", priority = 70,
	Update = function( bot, state, now )
		if not L4D1Active( bot ) then state.cmpL4D1 = nil return false end
		local P = state.cmpL4D1
		if not P then P = { next = now } state.cmpL4D1 = P end
		if bot.Flashlight and not bot:FlashlightIsOn() then bot:Flashlight( true ) end
		-- OnSight: a big wave coming
		if #( state.threats or {} ) >= 8 and now >= ( P.warn or 0 ) then
			P.warn = now + 10
			Speak( bot, "SurvivorBotWarnIncoming" )
		end
		-- L4D1_InteractWithUsables: Louis mans the machine gun
		local character = state.character
		if character and character.name == "Louis" and S.FindMountedGun then
			if IsValid( P.gun ) and ( IsValid( P.gun:GetGunner() ) or now > P.giveUp ) then
				P.gun, P.next = nil, now + math.Rand( 20, 30 )
			end
			if not P.gun and now >= P.next then
				P.next = now + math.Rand( 3, 5 )
				P.gun = S.FindMountedGun( bot, useButtonRange:GetFloat() )
				P.giveUp = now + 20
			end
			local gun = P.gun
			if IsValid( gun ) and ( bot:GetPos():DistToSqr( gun:StandPosition() ) <= 40 ^ 2 or bot:GetPos():DistToSqr( gun:GetPos() ) <= 64 ^ 2 ) then
				if gun:Mount( bot ) then P.gun = nil end
				P.next = now + math.Rand( 20, 30 )
			end
		else
			P.gun = nil
		end
		return true
	end,
	Move = function( bot, state, now )
		local P = state.cmpL4D1
		if P and IsValid( P.gun ) then return Follow( bot, state, now, P.gun:StandPosition(), 24 ) end
		if state.scavenge and IsValid( state.scavenge.target ) then return Follow( bot, state, now, state.scavenge.target, 50 ) end
		local spot = L4D1Station( bot, state, now )
		if spot and not AtStation( bot, spot ) then return Follow( bot, state, now, spot.pos, spot.radius * 0.5 ) end
	end,
} )

-- ShouldPickUp: a bot in the goal saferoom leaves the kits for the next map's humans
if not C.WantsScavengeItem then
	C.WantsScavengeItem = S.WantsScavengeItem
	S.WantsScavengeItem = function( bot, item )
		local state = bot.L4DSurvivorBot
		if state and state.cmpReached and IsValid( item ) and item:GetClass() == S.Kit then return false end
		return C.WantsScavengeItem( bot, item )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Sandbox setup commands
--------------------------------------------------------------------------------------------------------------
local function Admin( ply ) return not IsValid( ply ) or ply:IsAdmin() end
local function Origin( ply ) return IsValid( ply ) and ply:GetPos() or Vector() end
local function Aimed( ply )
	if not IsValid( ply ) then return end
	local tr = ply:GetEyeTrace()
	return tr, IsValid( tr.Entity ) and not tr.Entity:IsWorld() and tr.Entity or nil
end

local function Command( name, help, fn )
	concommand.Add( name, function( ply, _, args )
		if not Admin( ply ) then Report( ply, "Admin only." ) return end
		fn( ply, args or {} )
	end, nil, help )
end

local function StatusText()
	local lines = {}
	local function Zone( label, zone )
		if not zone then return label .. ": none" end
		return string.format( "%s: %s .. %s, %d door(s)", label, tostring( zone.mins ), tostring( zone.maxs ), #( zone.doors or {} ) )
	end
	lines[ #lines + 1 ] = Zone( "Start checkpoint", C.Start ) .. ( C.LeftSafeArea and " (left)" or "" )
	lines[ #lines + 1 ] = Zone( "Goal checkpoint", C.Goal ) .. ( C.Sealed and " (sealed)" or "" )
	local F = C.Finale
	lines[ #lines + 1 ] = F and string.format( "Finale: stage %s, trigger %s, escape %s, panic %s", F.stage, F.triggerState, F.escape,
		C.Panic and ( C.Panic.wave .. "/" .. C.Panic.waves ) or "no" ) or "Finale: none"
	lines[ #lines + 1 ] = C.Rescue and Zone( "Rescue vehicle", C.Rescue.zone ) or "Rescue vehicle: none"
	lines[ #lines + 1 ] = "Elevators: " .. table.Count( C.Platforms ) .. ", battlestations: " .. #C.BattleStations
	return lines
end
C.StatusText = StatusText

Command( "l4d_campaign_checkpoint", "<start|goal> [radius] [height]: define a saferoom around you; doors inside are its checkpoint doors", function( ply, args )
	local kind = args[ 1 ] == "start" and "Start" or args[ 1 ] == "goal" and "Goal"
	if not kind then Report( ply, "Usage: l4d_campaign_checkpoint <start|goal> [radius] [height]" ) return end
	local zone = C.MakeZone( Origin( ply ), tonumber( args[ 2 ] ) or 256, tonumber( args[ 3 ] ) or 128 )
	zone.doors = FindDoors( zone )
	C[ kind ] = zone
	if kind == "Start" then C.LeftSafeArea = nil else C.Sealed = nil end
	Report( ply, kind .. " checkpoint set with " .. #zone.doors .. " door(s)." )
end )

Command( "l4d_campaign_checkpoint_door", "<start|goal>: add/remove the door you are looking at", function( ply, args )
	local zone = C[ args[ 1 ] == "start" and "Start" or "Goal" ]
	local _, door = Aimed( ply )
	if not zone or not door or not DOORS[ door:GetClass() ] then Report( ply, "Define the checkpoint first and look at a door." ) return end
	for i, existing in ipairs( zone.doors ) do
		if existing == door then table.remove( zone.doors, i ) Report( ply, "Door removed." ) return end
	end
	zone.doors[ #zone.doors + 1 ] = door
	Report( ply, "Door added." )
end )

Command( "l4d_campaign_finale", "[radius] [twostep]: the entity (or spot) you look at is the finale trigger; the finale area is around you", function( ply, args )
	local tr, ent = Aimed( ply )
	local point = tr and tr.HitPos or Origin( ply )
	C.SetFinale( ent, point, C.MakeZone( Origin( ply ), tonumber( args[ 1 ] ) or 1500, 512 ), args[ 2 ] == "1" )
	Report( ply, "Finale trigger set on " .. ( ent and ent:GetClass() or "a point" ) .. ". Press it with +use or run l4d_campaign_finale_start." )
end )

Command( "l4d_campaign_rescue", "[radius]: the rescue vehicle area is around you (the loading spot is where you look)", function( ply, args )
	local tr = Aimed( ply )
	local R = C.SetRescueVehicle( C.MakeZone( Origin( ply ), tonumber( args[ 1 ] ) or 160, 160 ) )
	if tr and tr.HitPos and not C.Contains( R.zone, tr.HitPos ) then R.loading = tr.HitPos end
	Report( ply, "Rescue vehicle area set." )
end )

Command( "l4d_campaign_elevator", "Register the platform you look at (or stand on) as an elevator", function( ply )
	local _, ent = Aimed( ply )
	ent = ent or ( IsValid( ply ) and ply:GetGroundEntity() )
	if not IsValid( ent ) or ent:IsWorld() then Report( ply, "Look at or stand on the elevator platform." ) return end
	C.Platforms[ ent ] = C.Platforms[ ent ] or true
	C.LastPlatform = ent
	Report( ply, "Elevator platform registered (" .. ent:GetClass() .. ")." )
end )

Command( "l4d_campaign_elevator_button", "Link the button you look at to the last registered elevator", function( ply )
	local _, ent = Aimed( ply )
	if not IsValid( C.LastPlatform ) or not ent then Report( ply, "Register the elevator first, then look at its button." ) return end
	C.Platforms[ C.LastPlatform ] = ent
	Report( ply, "Elevator button linked." )
end )

Command( "l4d_campaign_battlestation", "[radius]: add a battlestation (finale / L4D1 holding spot) where you stand", function( ply, args )
	C.AddBattleStation( Origin( ply ), tonumber( args[ 1 ] ) or 64 )
	Report( ply, #C.BattleStations .. " battlestation(s)." )
end )

Command( "l4d_campaign_battlestation_clear", "Remove every battlestation", function( ply )
	C.BattleStations = {}
	Report( ply, "Battlestations cleared." )
end )

Command( "l4d_campaign_finale_start", "Start the finale now (ignores the finale area)", function( ply )
	if not C.Finale then C.SetFinale( nil, Origin( ply ), nil, false ) end
	C.Finale.triggerState = "READY_FOR_FINALE_USE"
	Report( ply, C.UseFinaleTrigger( IsValid( ply ) and ply or nil, true ) and "Finale started." or "The finale could not start." )
end )
Command( "l4d_campaign_finale_advance", "Skip to the next finale stage", function( ply )
	C.AdvanceFinale()
	Report( ply, "Finale stage: " .. C.FinaleStage() )
end )
Command( "l4d_campaign_finale_vehicle_ready", "The rescue vehicle arrives now", function( ply ) C.SetVehicleReady() end )
Command( "l4d_campaign_finale_vehicle_leave", "The rescue vehicle leaves now", function( ply ) C.VehicleLeave() end )
Command( "l4d_campaign_finale_stop", "Stop the finale", function( ply ) C.StopFinale() Report( ply, "Finale stopped." ) end )
Command( "l4d_campaign_reset", "Reset progress (safe area, checkpoint, finale)", function( ply ) C.ResetProgress() Report( ply, "Campaign progress reset." ) end )
Command( "l4d_campaign_clear", "Remove every campaign definition", function( ply ) C.ClearAll() Report( ply, "Campaign cleared." ) end )
Command( "l4d_campaign_detect", "Detect checkpoints/finale/rescue from map entities", function( ply )
	local found = C.DetectMap()
	Report( ply, #found > 0 and ( "Detected: " .. table.concat( found, ", " ) ) or "No L4D campaign entities found." )
end )
Command( "l4d_campaign_save", "Save this map's campaign setup", function( ply ) Report( ply, "Saved to data/" .. C.Save() ) end )
Command( "l4d_campaign_load", "Load this map's campaign setup", function( ply ) Report( ply, C.Load() and "Loaded." or "Nothing saved for this map." ) end )
Command( "l4d_campaign_status", "Print the campaign state", function( ply )
	for _, line in ipairs( StatusText() ) do Report( ply, line ) end
end )
Command( "l4d_campaign_draw", "Draw the campaign zones for 10 seconds", function( ply )
	local function Draw( zone, color )
		if zone then debugoverlay.Box( vector_origin, zone.mins, zone.maxs, 10, color ) end
	end
	Draw( C.Start, Color( 0, 255, 0, 20 ) )
	Draw( C.Goal, Color( 0, 128, 255, 20 ) )
	Draw( C.Finale and C.Finale.zone, Color( 255, 128, 0, 10 ) )
	Draw( C.Rescue and C.Rescue.zone, Color( 255, 255, 0, 20 ) )
	for _, spot in ipairs( C.BattleStations ) do debugoverlay.Sphere( spot.pos, spot.radius, 10, Color( 255, 0, 0, 20 ) ) end
end )
Command( "l4d_campaign_l4d1", "[name|all|none]: toggle L4D1 'The Passing' helper behaviour on the bot you look at, a named bot, or every L4D1 cast bot", function( ply, args )
	local which = args[ 1 ] and string.lower( args[ 1 ] )
	local changed = 0
	for _, bot in ipairs( player.GetBots() ) do
		local state = bot.L4DSurvivorBot
		if state then
			local name = string.lower( state.character and state.character.name or bot:Nick() )
			if which == "all" or which == "none" then
				if which == "none" or ( state.character and state.character.cast == 1 ) then
					C.SetL4D1Survivor( bot, which == "all" )
					changed = changed + 1
				end
			elseif which and name == which then
				C.SetL4D1Survivor( bot, not bot.L4D1PassingSurvivor )
				changed = changed + 1
			end
		end
	end
	if not which then
		local _, ent = Aimed( ply )
		if IsValid( ent ) and ent:IsPlayer() and ent.L4DSurvivorBot then
			C.SetL4D1Survivor( ent, not ent.L4D1PassingSurvivor )
			changed = 1
		end
	end
	Report( ply, changed .. " bot(s) changed." )
end )
