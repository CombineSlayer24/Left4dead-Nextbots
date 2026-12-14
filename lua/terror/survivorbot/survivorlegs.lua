-- survivorlegs.lua: SurvivorBot "legs" (where the bot stands relative to its team) and locomotion
-- survivorlegs/survivorlegsstayclose.cpp (StayClose, MoveOn, Regroup, CoverOrphan, CoverFriendInCombat, ApproachElevator),
-- survivorlegsretreat.cpp, survivorlegsapproach.cpp, survivorlegsmoveup.cpp, survivorlegswait.cpp,
-- survivorlocomotion.cpp and the movement parts of survivorbot.cpp / survivorintention.cpp
-- (GetPace, IsAvailable, IsAbleToCoverFriend, GetAvoidRange, ResolveStuckSituation, EnforceProximityToHumans,
-- narrow corridor test, sb_stop / sb_move / sb_hold_position / sb_crouch, perf crawl).
-- The battlestation and rescue vehicle legs live in survivorcampaign.lua (they run as bot behaviours, which
-- outrank the legs in the brain's GetMovement).
if not Terror or not Terror.Survivor then return end
if not SERVER then return end
local S = Terror.Survivor

local separationRange = CreateConVar( "sb_separation_range", "200", FCVAR_CHEAT, "Desired distance between Survivors" )
local dangerMinRange = CreateConVar( "sb_separation_danger_min_range", "200", FCVAR_CHEAT, "A Survivor teammate this far away is straying from the group" )
local dangerMaxRange = CreateConVar( "sb_separation_danger_max_range", "600", FCVAR_CHEAT, "A Survivor teammate this far away needs to be gathered back into the group" )
local allowLeading = CreateConVar( "sb_allow_leading", "0", FCVAR_ARCHIVE, "If nonzero, SurvivorBots can take the lead and won't always wait behind the lead human player" )
CreateConVar( "sb_path_lookahead_range", "200", FCVAR_CHEAT ) -- the brain's path follower already looks ahead along its corners
local debugTeamAvoidance = CreateConVar( "sb_debug_team_avoidance", "0", FCVAR_CHEAT )
local debugRetreat = CreateConVar( "sb_debug_retreat", "0", FCVAR_CHEAT )
local debugApproachWait = CreateConVar( "sb_debug_apoproach_wait_time", "5", FCVAR_CHEAT, "How long a SurvivorBot waits once it reaches its debug move-to spot" )
CreateConVar( "sb_follow_stress_factor", "0.5", FCVAR_CHEAT ) -- declared by the SDK, never read there either
local narrowCorridorWidth = CreateConVar( "sb_narrow_corridor_width", "100", FCVAR_CHEAT )
local moveCvar = CreateConVar( "sb_move", "1", FCVAR_CHEAT, "Stop all SurvivorBots from moving" )
local unstick = CreateConVar( "sb_unstick", "1", FCVAR_CHEAT )
local perfDump = CreateConVar( "sb_perf_dump", "0", FCVAR_CHEAT, "If true, low perf places will be dumped" )
local perfDumpBots = CreateConVar( "sb_perf_dump_bots", "", FCVAR_CHEAT, "Which bots to use for dumping: namvet, girl, biker, manager" )
local perfCrawl = CreateConVar( "sb_perf_crawl", "0", FCVAR_CHEAT, "If true, survivor bot will be doing a perf-crawl walk through the map" )
local perfCrawlDist = CreateConVar( "sb_perf_crawl_dist", "128", FCVAR_CHEAT, "Distance between perf-crawl snapshots in the map" )
local perfCrawlAng = CreateConVar( "sb_perf_crawl_ang", "5", FCVAR_CHEAT, "Rotation angles at perf-crawl snapshots in the map" )
local perfCrawlTime = CreateConVar( "sb_perf_crawl_time", "1.0", FCVAR_CHEAT, "How much time is spent at each perf-crawl spot/ang in the map" )
local crouch = CreateConVar( "sb_crouch", "0", FCVAR_CHEAT, "Forces survivor bots to crouch" )
local stop = CreateConVar( "sb_stop", "0", FCVAR_CHEAT, "Forces survivor bots to stand still" )
CreateConVar( "sb_threat_exposure_stop", "200000", FCVAR_CHEAT ) -- the SDK's STOP pace using it is commented out
local exposureWalk = CreateConVar( "sb_threat_exposure_walk", "50000", FCVAR_CHEAT )
local proximityRange = CreateConVar( "sb_enforce_proximity_range", "1500", FCVAR_CHEAT )
local proximityLookat = CreateConVar( "sb_enforce_proximity_lookat_timeout", "10", FCVAR_CHEAT )
local holdPosition = CreateConVar( "sb_hold_position", "0", FCVAR_CHEAT, "Force SurvivorBots to stand still" )
local waitThreshold = CreateConVar( "sb_locomotion_wait_threshold", "10", FCVAR_CHEAT )
local debugLocomotion = CreateConVar( "sb_debug_locomotion", "0", FCVAR_CHEAT )

local STEP_HEIGHT, JUMP_HEIGHT, DEATH_DROP = 18, 42, 200
local STUCK_RADIUS = 100
local WITCH_HOSTILE_RANGE = 600 -- z_witch_threat_hostile_range
local MAX_TRANSITIONS = 8
local RETREAT_MAX_AREAS = 256
local UP = Vector( 0, 0, 1 )

--------------------------------------------------------------------------------------------------------------
-- Queries (SurvivorBot / SurvivorIntention)
--------------------------------------------------------------------------------------------------------------
local function Team( bot ) return S.GetTeamSituation and S.GetTeamSituation( bot ) end
local function Character( ply ) return S.SurvivorCharacterIndex and S.SurvivorCharacterIndex( ply ) or 0 end
local function Flow( ent ) return S.GetFlow and S.GetFlow( ent ) or 0 end
local function Alive( ent )
	if not IsValid( ent ) then return false end
	if ent:GetClass() == "l4d2_pipe_bomb_projectile" then return true end
	return Terror.IsAlive( ent )
end
local function Dist( a, b ) return a:GetPos():Distance( isvector( b ) and b or b:GetPos() ) end
local function TimeSinceAttacked( bot ) return CurTime() - S.LastHurt( bot ) end
local function InCombat( ply ) return S.IsPlayerInCombat and S.IsPlayerInCombat( ply ) or false end
local function Reachable( bot, ent ) return not S.IsBotReachable or S.IsBotReachable( bot, ent ) end
local function Escorting( bot ) return S.IsEscortingHumanPlayers and S.IsEscortingHumanPlayers( bot ) or false end
local function VehicleReady() return S.CampaignRescueVehicleReady and S.CampaignRescueVehicleReady() or false end
local function NearCheckpoint( team ) return team and team:IsAnyTeammateNearCheckpoint() end
local function PlayerZombies() return S.HasPlayerControlledZombies and S.HasPlayerControlledZombies() or false end

local function LOS( bot, ent )
	local tr = util.TraceLine( { start = bot:EyePos(), endpos = isvector( ent ) and ent or ent:WorldSpaceCenter(), filter = { bot, not isvector( ent ) and ent or nil }, mask = MASK_VISIBLE } )
	return not tr.Hit
end

local function Platform( ply )
	if S.Campaign and S.Campaign.GetPlatform then return S.Campaign.GetPlatform( ply ) end
	return S.GetMovingPlatform and S.GetMovingPlatform( ply )
end

-- GetDesiredDangerMinSeparationRange
local function DangerMin( bot ) return dangerMinRange:GetFloat() + 10 * Character( bot ) end

local function ThreatClass( ent )
	if not IsValid( ent ) then return end
	if ent:GetClass() == "l4d2_pipe_bomb_projectile" then return "PipeBomb" end
	if Terror.Tank and Terror.Tank.IsTank and Terror.Tank.IsTank( ent ) then return "Tank" end
	if S.IsWitch and S.IsWitch( ent ) then return "Witch" end
	local special = Terror.Music and Terror.Music.Specials and Terror.Music.Specials[ ent ]
	if special then
		special = tostring( special ):lower()
		return special:sub( 1, 1 ):upper() .. special:sub( 2 )
	end
	if Terror.IsInfected( ent ) then return "Common" end
end

local function IsReloading( bot )
	local weapon = bot:GetActiveWeapon()
	if not IsValid( weapon ) then return false end
	if weapon.L4DReloading or weapon.m_bInReload then return true end
	return weapon.GetNW2Bool and weapon:GetNW2Bool( "L4DReloading", false ) or false
end

-- SurvivorBot::GetAvoidRange
local function GetAvoidRange( bot, ent )
	local class = ThreatClass( ent )
	if class == "Boomer" and LOS( bot, ent ) then
		return Dist( bot, ent ) < 100 and 0 or 500
	end
	if class == "Boomer" or class == "Tank" then return 450 end -- the SDK switch falls through from Boomer to Tank
	if class == "Witch" then return 300 end
	if class == "Smoker" or class == "Hunter" or class == "Spitter" or class == "Charger" or class == "Jockey" then return 125 end
	if class == "Common" then
		if IsReloading( bot ) then return 125 end
		local count, state = 0, bot.L4DSurvivorBot
		for _, threat in ipairs( state and state.threats or {} ) do
			if Terror.IsInfected( threat.ent ) and threat.distance < 500 ^ 2 then count = count + 1 end
		end
		return count >= 5 and 125 or 0
	end
	if class == "PipeBomb" then return 425 end
	return 0
end
S.BotGetAvoidRange = GetAvoidRange

-- SurvivorIntention::IsImmediatelyDangerousTo (the combat module owns the shared definition)
local function IsLookingAt( ent, pos, cos )
	local forward = ent:IsPlayer() and ent:GetAimVector() or ent:GetForward()
	return forward:Dot( ( pos - ent:EyePos() ):GetNormalized() ) > cos
end

local function PinnedBy( victim )
	return S.GetPinned and S.GetPinned( victim )
end

local function LocalImmediatelyDangerous( bot, survivor, ent )
	local class = ThreatClass( ent )
	local range = Dist( survivor, ent )
	local los = LOS( survivor, ent )
	if class == "Tank" then
		if range < 300 then return true end
		return range < 750 and los and IsLookingAt( ent, survivor:WorldSpaceCenter(), 0.7 )
	elseif class == "Witch" then
		return S.IsWitchAngry and S.IsWitchAngry( ent ) or false
	elseif class == "Hunter" or class == "Charger" or class == "Jockey" then
		local pinned = PinnedBy( survivor )
		if pinned == ent then return true end
		for _, ply in ipairs( player.GetAll() ) do
			if PinnedBy( ply ) == ent then return false end
		end
		return range < ( class == "Jockey" and 200 or 300 ) and los
	elseif class == "Spitter" then
		return range < 900 and los
	elseif class == "Smoker" then
		if PinnedBy( survivor ) == ent then return true end
		return range < ( los and 750 * 1.25 or 300 ) and los
	elseif class == "Boomer" then
		return los and ( range < 1.2 * 250 or range < 2 * 300 )
	elseif class == "Common" then
		local close = ( S.IsTankInPlay and S.IsTankInPlay() ) and 36 or 100
		return range < close and IsLookingAt( ent, survivor:WorldSpaceCenter(), 0.5 ) and los
	elseif class == "PipeBomb" then
		return true
	end
	return false
end

local function IsImmediatelyDangerous( bot, ent )
	if not Alive( ent ) then return false end
	if ent:GetClass() == "l4d2_pipe_bomb_projectile" then return true end
	if S.BotIsImmediatelyDangerousTo then return S.BotIsImmediatelyDangerousTo( bot, bot, ent ) and true or false end
	return LocalImmediatelyDangerous( bot, bot, ent )
end
if not S.IsImmediatelyDangerousTo then
	S.IsImmediatelyDangerousTo = function( bot, survivor, ent ) return LocalImmediatelyDangerous( bot, survivor or bot, ent ) end
end

local function IsAbleToMove( bot )
	return bot:Alive() and not Terror.IsIncapacitated( bot ) and not ( S.BotIsPinned and S.BotIsPinned( bot ) )
		and not ( S.GetAction and S.GetAction( bot ) ) and not ( S.IsPatient and S.IsPatient( bot ) )
end

-- SurvivorBot::IsAvailable
local function IsAvailable( bot, state )
	if TimeSinceAttacked( bot ) < 1 then return false end
	if Alive( state.target ) and IsImmediatelyDangerous( bot, state.target ) then return false end
	return IsAbleToMove( bot ) and moveCvar:GetBool() and not stop:GetBool() and not holdPosition:GetBool()
end

-- SurvivorBot::IsAbleToCoverFriend
local function IsAbleToCoverFriend( bot, state, buddy )
	local range = GetConVar( "sb_neighbor_range" )
	if Dist( bot, buddy ) > ( range and range:GetFloat() or 300 ) then return false end
	if InCombat( buddy ) and not Alive( state.target ) then return false end
	return LOS( bot, buddy )
end

-- SurvivorBot::IsNearCheckpoint
if not S.BotIsNearCheckpoint then
	function S.BotIsNearCheckpoint( bot ) return S.CampaignNearCheckpoint and S.CampaignNearCheckpoint( bot ) or false end
end

local function AnyHumanInCheckpoint()
	if not S.CampaignInCheckpoint then return false end
	for _, ply in ipairs( player.GetHumans() ) do
		if S.IsAlly( ply ) and S.CampaignInCheckpoint( ply ) then return true end
	end
	return false
end

local function Speak( bot, concept, subject, elapsed )
	if not S.Speak then return end
	local modifiers = subject and S.SpeechSubject and table.Copy( S.SpeechSubject( subject ) ) or {}
	if elapsed then modifiers.TimeToReunite = string.format( "%f", elapsed ) end
	S.Speak( bot, concept, modifiers )
end

--------------------------------------------------------------------------------------------------------------
-- Per-bot legs state and the action stack (NextBot Action<SurvivorBot>: ChangeTo / SuspendFor / Done)
--------------------------------------------------------------------------------------------------------------
local Actions = {}
local function Define( name, def )
	def.name = name
	def.__index = def
	Actions[ name ] = def
	return def
end
local function New( name, ... )
	local action = setmetatable( {}, Actions[ name ] )
	if action.Init then action:Init( ... ) end
	return action
end

local function Legs( bot )
	local state = bot.L4DSurvivorBot
	local L = state.legs
	if not L then
		L = { stack = {}, out = {}, stuckSince = nil, stopUntil = 0, burnedAt = -math.huge, immobileSince = CurTime() }
		state.legs = L
	end
	return L
end

local function Log( bot, text )
	if debugLocomotion:GetBool() or ( bot.L4DSurvivorBot and bot.L4DSurvivorBot.debugLegs ) then
		MsgN( string.format( "%.2f: %s legs: %s", CurTime(), bot:Nick(), text ) )
	end
end

local Begin
local function Apply( L, stack, bot, state, now, result, nextAction, reason )
	if not result then return end
	L.transitions = ( L.transitions or 0 ) + 1
	if L.transitions > MAX_TRANSITIONS then return end
	local top = stack[ #stack ]
	if result == "change" then
		Log( bot, ( top and top.name or "?" ) .. " -> " .. nextAction.name .. ( reason and ( " (" .. reason .. ")" ) or "" ) )
		if top and top.OnEnd then top:OnEnd( bot, state, now ) end
		stack[ #stack ] = nextAction
		Begin( L, stack, bot, state, now, nextAction )
	elseif result == "suspend" then
		Log( bot, ( top and top.name or "?" ) .. " suspended for " .. nextAction.name .. ( reason and ( " (" .. reason .. ")" ) or "" ) )
		local child = top and top.child and top.child[ #top.child ]
		if child and child.OnSuspend and child:OnSuspend( bot, state, now ) == "done" then
			if child.OnEnd then child:OnEnd( bot, state, now ) end
			top.child[ #top.child ] = nil
		end
		if top and top.OnSuspend and top:OnSuspend( bot, state, now ) == "done" then
			if top.OnEnd then top:OnEnd( bot, state, now ) end
			stack[ #stack ] = nil
		end
		stack[ #stack + 1 ] = nextAction
		Begin( L, stack, bot, state, now, nextAction )
	elseif result == "done" then
		Log( bot, ( top and top.name or "?" ) .. " done" .. ( nextAction and ( " (" .. tostring( nextAction ) .. ")" ) or "" ) )
		if top and top.OnEnd then top:OnEnd( bot, state, now ) end
		stack[ #stack ] = nil
		local below = stack[ #stack ]
		if below and below.OnResume then
			Apply( L, stack, bot, state, now, below:OnResume( bot, state, now ) )
		end
	end
end

function Begin( L, stack, bot, state, now, action )
	action.startTime = now
	if action.InitialChild then
		local child = action:InitialChild( bot, state, now )
		action.child = {}
		if child then
			action.child[ 1 ] = child
			Begin( L, action.child, bot, state, now, child )
		end
	end
	if action.OnStart then Apply( L, stack, bot, state, now, action:OnStart( bot, state, now ) ) end
end

local function UpdateStack( L, stack, bot, state, now )
	local top = stack[ #stack ]
	if not top then return end
	if top.child then UpdateStack( L, top.child, bot, state, now ) end
	if stack[ #stack ] ~= top then return end
	Apply( L, stack, bot, state, now, top:Update( bot, state, now ) )
end

-- events go to the innermost action first and bubble up until one handles them
local function Dispatch( L, stack, bot, state, now, event, ... )
	local top = stack[ #stack ]
	if not top then return false end
	if top.child and Dispatch( L, top.child, bot, state, now, event, ... ) then return true end
	local handler = top[ event ]
	if not handler then return false end
	local result, nextAction, reason = handler( top, bot, state, now, ... )
	if result == "sustain" then return true end
	if result then
		Apply( L, stack, bot, state, now, result, nextAction, reason )
		return true
	end
	return false
end

--------------------------------------------------------------------------------------------------------------
-- Movement output helpers (PathFollower / ChasePath through the brain's Follow)
--------------------------------------------------------------------------------------------------------------
local function Output( bot, dir, jump, view )
	local L = Legs( bot )
	if dir then L.out.dir, L.out.jump, L.out.view, L.out.attempted = dir, jump, view, true end
	return dir
end

local function Chase( bot, state, now, goal, tolerance )
	return Output( bot, S.BotFollow( bot, state, now, goal, tolerance or 25 ) )
end

local function InvalidatePath( state )
	state.path, state.following, state.nextPath = nil, nil, 0
end

local function PressWalk( bot ) Legs( bot ).out.walk = true end
local function Hurry( bot ) Legs( bot ).out.hurry = true end
local function Look( bot, pos ) Legs( bot ).out.look = pos end

local function IsScrambling( bot, L )
	return bot:GetMoveType() == MOVETYPE_LADDER or CurTime() - ( L.leftLadder or -math.huge ) < 1
end

local function ShouldHurry( bot )
	if Legs( bot ).out.hurry then return true end
	if S.BotShouldHurry then return S.BotShouldHurry( bot ) end
	return PlayerZombies()
end

-- SurvivorBot::GetPace: "run", "walk" or "stop"
local function GetPace( bot, state )
	local team = Team( bot )
	if ShouldHurry( bot ) then return "run" end
	local pace = "run"
	local vel = bot:GetVelocity()
	vel.z = 0
	if vel:LengthSqr() > 10 ^ 2 and vel:Dot( bot:GetAimVector() ) < 0 then pace = "walk" end
	if team and team.leader == bot and S.GetThreatExposure and S.GetThreatExposure( bot ) > exposureWalk:GetFloat() then
		pace = "walk"
	end
	local leader = team and team.leaderHuman
	if IsValid( leader ) and leader ~= bot then
		local range = Dist( bot, leader )
		if range > dangerMinRange:GetFloat() then return "run" end
		if range < separationRange:GetFloat() then
			if S.GetRunningTime and S.GetRunningTime( leader ) > 0.5 then return "run" end
			if S.IsSneaking and S.IsSneaking( leader ) then return "walk" end
		end
	end
	return pace
end
S.BotPace = GetPace

--------------------------------------------------------------------------------------------------------------
-- SurvivorBot::ResolveStuckSituation
--------------------------------------------------------------------------------------------------------------
local function TestPosition( bot, pos, ignore )
	local mins, maxs = bot:GetHull()
	local tr = util.TraceHull( { start = pos, endpos = pos, mins = mins, maxs = maxs, mask = MASK_PLAYERSOLID, filter = { bot, ignore } } )
	return not tr.Hit and not tr.StartSolid
end

local MindWipe, PerfCrawl
local function Teleport( bot, pos, why )
	bot:SetPos( pos )
	bot:SetVelocity( -bot:GetVelocity() )
	local L = Legs( bot )
	L.stuckPos, L.stuckSince, L.isStuck = nil, nil, false
	L.immobileSince = CurTime()
	Log( bot, "teleported: " .. why )
end

local function BehindBuddy( buddy )
	local forward = buddy:GetAimVector()
	forward.z = 0
	if S.GetHangStandPosition and Terror.IsHanging and Terror.IsHanging( buddy ) then return S.GetHangStandPosition( buddy ) end
	return buddy:GetPos() - 10 * forward
end

local function ResolveStuck( bot, state, now )
	if not unstick:GetBool() then return end
	local L = Legs( bot )
	if not IsAbleToMove( bot ) or not moveCvar:GetBool() then
		L.stuckPos, L.stuckSince, L.isStuck = nil, nil, false
		return
	end
	if TimeSinceAttacked( bot ) < 1 then return end
	L.needsMindWipe = true
	local path = state.path
	if path then
		local skipped = 0
		for i = state.point or 1, #path do
			if skipped >= 3 then break end
			local goal = path[ i ].pos
			if bot:GetPos():DistToSqr( goal ) >= 50 ^ 2 then
				local adjusted = goal + Vector( 0, 0, STEP_HEIGHT )
				if TestPosition( bot, adjusted ) then
					state.point = i
					Teleport( bot, adjusted, "farther along the path" )
					return
				end
			end
			skipped = skipped + 1
		end
	end
	local team = Team( bot )
	local buddies = team and table.Copy( team.friends ) or {}
	for i = 1, #buddies - 1 do
		local r = math.random( i, #buddies )
		buddies[ i ], buddies[ r ] = buddies[ r ], buddies[ i ]
	end
	for _, buddy in ipairs( buddies ) do
		if IsValid( buddy ) and TestPosition( bot, buddy:GetPos(), buddy ) then
			Teleport( bot, BehindBuddy( buddy ), "behind " .. buddy:Nick() )
			return
		end
	end
end
S.BotResolveStuck = function( bot ) local state = bot.L4DSurvivorBot if state then ResolveStuck( bot, state, CurTime() ) end end

--------------------------------------------------------------------------------------------------------------
-- SurvivorLegsWait
--------------------------------------------------------------------------------------------------------------
local Wait = Define( "Wait", {} )
function Wait:Init( duration ) self.duration = duration or 0 end
function Wait:OnStart( bot, state, now )
	if self.duration <= 0 then self.duration = 10 end
	self.waitUntil = now + self.duration
end
function Wait:Update( bot, state, now )
	if now >= self.waitUntil then return "done", nil, "Wait duration elapsed" end
end
function Wait:OnSuspend() return "done" end
function Wait:OnCommandPause( bot, state, now, duration )
	if self.waitUntil - now < duration then self.waitUntil = now + duration end
	return "sustain"
end
function Wait:OnCommandResume() return "done" end

--------------------------------------------------------------------------------------------------------------
-- SurvivorLegsRegroup
--------------------------------------------------------------------------------------------------------------
local Regroup = Define( "Regroup", {} )
function Regroup:Init( who ) self.who = who end
function Regroup:OnStart( bot, state, now )
	Speak( bot, "SurvivorBotRegroupWithTeam" )
	InvalidatePath( state )
end
function Regroup:Update( bot, state, now )
	local team = Team( bot )
	local them = IsValid( self.who ) and self.who:Alive() and self.who or ( team and team:GetClosestReachableFriend() )
	if not them then return "done", nil, "No reachable teammates left alive" end
	if bot:GetMoveType() ~= MOVETYPE_LADDER and bot:IsOnGround() then
		local desired = Escorting( bot ) and S.GetEscortRange() or DangerMin( bot )
		if Dist( bot, them ) < desired and team and team:GetTimeSinceAnyFriendVisible() < 0.5 then
			if not Escorting( bot ) then Speak( bot, "SurvivorBotHasRegroupedWithTeam", nil, now - self.startTime ) end
			return "done", nil, "Near our team again"
		end
	end
	Chase( bot, state, now, them, 0 )
end

--------------------------------------------------------------------------------------------------------------
-- SurvivorLegsCoverOrphan
--------------------------------------------------------------------------------------------------------------
local CoverOrphan = Define( "CoverOrphan", {} )
function CoverOrphan:Init( orphan ) self.orphan = orphan end
function CoverOrphan:OnStart( bot, state ) InvalidatePath( state ) end
function CoverOrphan:Update( bot, state, now )
	local orphan = self.orphan
	if not IsValid( orphan ) then return "done", nil, "Orphan is gone" end
	local elapsed = now - self.startTime
	if not orphan:Alive() then
		Speak( bot, "SurvivorBotOrphanedFriendDiedBeforeReunite", orphan, elapsed )
		return "done", nil, "Orphan is dead"
	end
	if not IsScrambling( bot, Legs( bot ) ) and S.GetOrphanDuration( orphan ) < 0.5 and IsAbleToCoverFriend( bot, state, orphan ) then
		Speak( bot, "SurvivorBotReunitedWithOrphanedFriend", orphan, elapsed )
		Look( bot, orphan:EyePos() )
		return "done", nil, "Reunited with orphaned friend"
	end
	if S.GetOrphanDuration( orphan ) < 0.1 then return "done", nil, "The orphan is no longer an orphan" end
	if not Reachable( bot, orphan ) then
		Speak( bot, "SurvivorBotOrphanedFriendBecameUnreachable", orphan, elapsed )
		return "done", nil, "The orphan is no longer reachable"
	end
	Chase( bot, state, now, orphan, 0 )
end

--------------------------------------------------------------------------------------------------------------
-- SurvivorLegsCoverFriendInCombat
--------------------------------------------------------------------------------------------------------------
local CoverFriend = Define( "CoverFriendInCombat", {} )
function CoverFriend:Init( buddy ) self.buddy = buddy end
function CoverFriend:OnStart( bot, state ) InvalidatePath( state ) end
function CoverFriend:Update( bot, state, now )
	local buddy = self.buddy
	if not IsValid( buddy ) then return "done", nil, "Friend is gone" end
	local elapsed = now - self.startTime
	if not buddy:Alive() then
		Speak( bot, "SurvivorBotFriendDiedBeforeSupportArrived", buddy, elapsed )
		return "done", nil, "Friend is dead"
	end
	if not InCombat( buddy ) then return "done", nil, "Friend is no longer in combat" end
	if not Reachable( bot, buddy ) then
		Speak( bot, "SurvivorBotCantSupportUnreachableFriend", buddy, elapsed )
		return "done", nil, "Friend is not reachable"
	end
	if not IsScrambling( bot, Legs( bot ) ) and IsAbleToCoverFriend( bot, state, buddy ) then
		return "done", nil, "In position to assist friend in combat"
	end
	if Dist( bot, buddy ) > 75 then
		Chase( bot, state, now, buddy, 0 )
	else
		Look( bot, buddy:EyePos() + 1000 * buddy:GetAimVector() )
	end
end

--------------------------------------------------------------------------------------------------------------
-- SurvivorLegsApproachElevator
--------------------------------------------------------------------------------------------------------------
local ApproachElevator = Define( "ApproachElevator", {} )
function ApproachElevator:Update( bot, state, now )
	local team = Team( bot )
	local leader = team and team.leader
	if not IsValid( leader ) then return "done", nil, "No leader" end
	local platform = Platform( leader )
	if not platform then return "done", nil, "Leader not on an elevator" end
	if Platform( bot ) == platform then return "done", nil, "I'm on the elevator with the team leader" end
	Chase( bot, state, now, leader, 0 )
end

--------------------------------------------------------------------------------------------------------------
-- SurvivorLegsRetreat: a cost-weighted flood away from the threat
--------------------------------------------------------------------------------------------------------------
local function ClosestOnSegment( from, to, point )
	local seg = to - from
	local len2 = seg:LengthSqr()
	if len2 < 0.001 then return from end
	local t = math.Clamp( ( point - from ):Dot( seg ) / len2, 0, 1 )
	return from + seg * t
end

local function InfectedPerArea( bot, range )
	local counts = {}
	local origin = bot:GetPos()
	for _, ent in ipairs( Terror.InfectedList or {} ) do
		if Alive( ent ) and ent:GetPos():DistToSqr( origin ) < range ^ 2 then
			local area = Terror.GetLastKnownArea( ent )
			if area then counts[ area:GetID() ] = ( counts[ area:GetID() ] or 0 ) + 1 end
		end
	end
	return counts
end

local function ComputeRetreatPath( bot, threat, avoidRange )
	local start = Terror.GetLastKnownArea( bot )
	if not start then return end
	local origin, threatPos = bot:GetPos(), threat:GetPos()
	local threatArea = Terror.GetLastKnownArea( threat )
	local away = ( threatPos - origin ):GetNormalized()
	local infected = InfectedPerArea( bot, avoidRange * 2 )
	local dangerRange = 500
	local open, cost, parent, closed = { start }, { [ start:GetID() ] = 0 }, {}, {}
	local best, bestRange = nil, -1
	local expanded = 0
	while #open > 0 and expanded < RETREAT_MAX_AREAS do
		local index, area = 1, open[ 1 ]
		for i = 2, #open do
			if cost[ open[ i ]:GetID() ] < cost[ area:GetID() ] then index, area = i, open[ i ] end
		end
		table.remove( open, index )
		local id = area:GetID()
		if not closed[ id ] then
			closed[ id ] = true
			expanded = expanded + 1
			local center = area:GetCenter()
			local range = center:DistToSqr( threatPos )
			if area ~= start and range > bestRange then best, bestRange = area, range end
			for _, adj in ipairs( area:GetAdjacentAreas() ) do
				local adjId = adj:GetID()
				local adjCenter = adj:GetCenter()
				local dz = area:ComputeAdjacentConnectionHeightChange( adj )
				if not closed[ adjId ] and adj ~= threatArea and not adj:IsBlocked( -2, false )
					and adjCenter:DistToSqr( origin ) <= avoidRange ^ 2
					and dz <= JUMP_HEIGHT and dz >= -DEATH_DROP
					and ( adjCenter - threatPos ):Dot( away ) <= 0 then
					local step = center:Distance( adjCenter ) + 10 * math.abs( dz )
					local r = ClosestOnSegment( center, adjCenter, threatPos ):Distance( threatPos )
					if r < dangerRange then step = step + 1000 * ( 1 - r / dangerRange ) end
					local count = infected[ adjId ]
					if count then step = step + 50000 * count / ( ( adj:GetSizeX() + adj:GetSizeY() ) / 2 ) end
					local total = cost[ id ] + step
					if not cost[ adjId ] or total < cost[ adjId ] then
						cost[ adjId ], parent[ adjId ] = total, area
						open[ #open + 1 ] = adj
					end
				end
			end
		end
	end
	if not best then return end
	local chain = {}
	local area = best
	while area and area ~= start do
		table.insert( chain, 1, { pos = area:GetCenter() } )
		area = parent[ area:GetID() ]
	end
	return chain, best:GetCenter()
end

local Retreat = Define( "Retreat", {} )
function Retreat:Init( threat ) self.threat = threat end
function Retreat:OnStart( bot, state, now ) self:Repath( bot, state, now ) end
function Retreat:Repath( bot, state, now )
	local threat = self.threat
	self.threatPos = threat:GetPos()
	local avoid = math.max( GetAvoidRange( bot, threat ), 1 )
	local chain, goal = ComputeRetreatPath( bot, threat, avoid )
	if chain and #chain > 0 then
		self.goal = goal
		state.path, state.point, state.following, state.nextPath = chain, 1, goal, math.huge
	else
		self.goal = bot:GetPos() - ( threat:GetPos() - bot:GetPos() )
		InvalidatePath( state )
	end
	if debugRetreat:GetBool() then
		local prev = bot:GetPos()
		for _, point in ipairs( state.path or {} ) do
			debugoverlay.Line( prev, point.pos, 1, Color( 255, 128, 0 ), true )
			prev = point.pos
		end
		debugoverlay.Sphere( self.goal, 16, 1, Color( 255, 0, 0 ), true )
		debugoverlay.Line( bot:GetPos(), threat:GetPos(), 1, Color( 255, 0, 0 ), true )
	end
end
function Retreat:Update( bot, state, now )
	local threat = self.threat
	if not Alive( threat ) then return "done", nil, "Threat is dead" end
	local target = state.target
	if Alive( target ) and target ~= threat and IsImmediatelyDangerous( bot, target ) and LOS( bot, target )
		and Dist( bot, target ) < GetAvoidRange( bot, target ) then
		self.threat, threat = target, target
		self:Repath( bot, state, now )
	end
	local avoid = GetAvoidRange( bot, threat )
	if Dist( bot, threat ) > 1.5 * avoid then return "done", nil, "Got far enough away" end
	if LOS( bot, threat ) then self.seen = now end
	if now - ( self.seen or self.startTime ) > 1 then
		Speak( bot, "SurvivorBotRetreatedOutOfSight", threat:IsPlayer() and threat or nil )
		return "done", nil, "Threat is out of sight"
	end
	if threat:GetPos():DistToSqr( self.threatPos ) > 50 ^ 2 then self:Repath( bot, state, now ) end
	Hurry( bot )
	local dir, jump, view
	if state.following == self.goal and state.path then
		dir, jump, view = S.BotFollow( bot, state, now, self.goal, 24 )
	end
	if not dir then
		dir = S.BotRetreat( bot, threat )
		state.nextPath = 0
	end
	Output( bot, dir, jump, view )
end
function Retreat:OnEnd( bot, state ) if state.nextPath == math.huge then InvalidatePath( state ) end end
function Retreat:OnSuspend( bot, state ) if state.nextPath == math.huge then InvalidatePath( state ) end end
function Retreat:OnStuck( bot, state, now ) ResolveStuck( bot, state, now ) return "sustain" end

--------------------------------------------------------------------------------------------------------------
-- SurvivorLegsApproach (and the debug move-to-cursor variant)
--------------------------------------------------------------------------------------------------------------
local Approach = Define( "Approach", {} )
function Approach:Init( goal, data )
	self.goal, self.data = goal, data or {}
end
function Approach:OnStart( bot, state, now )
	InvalidatePath( state )
	self.repathAt = now + 2
end
function Approach:Update( bot, state, now )
	local pace = GetPace( bot, state )
	if pace == "stop" then return end
	if pace == "walk" then PressWalk( bot ) end
	if now >= self.repathAt and not IsScrambling( bot, Legs( bot ) ) then
		InvalidatePath( state )
		self.repathAt = now + 2
	end
	local goal = self.goal
	if isentity( goal ) then
		if not IsValid( goal ) then return "done", nil, "Goal is gone" end
		if goal == bot then return end
	end
	local tolerance = self.data.tolerance or 25
	if self.data.waitTime then
		local pos = isvector( goal ) and goal or goal:GetPos()
		if bot:GetPos():DistToSqr( pos ) < 50 ^ 2 then
			self.arrived = self.arrived or now
			if now - self.arrived >= self.data.waitTime then return "done", nil, "Waited at the goal" end
			return
		end
	end
	Chase( bot, state, now, goal, tolerance )
end
function Approach:OnResume( bot, state ) InvalidatePath( state ) end

--------------------------------------------------------------------------------------------------------------
-- SurvivorLegsMoveUp: move to the open edge of an area near the leader
--------------------------------------------------------------------------------------------------------------
local MoveUp = Define( "MoveUp", {} )
function MoveUp:OnStart( bot, state, now )
	local team = Team( bot )
	local leader = team and team.leader
	if not IsValid( leader ) then return "done", nil, "No friend" end
	local maxRange = 300
	local leaderArea = Terror.GetLastKnownArea( leader )
	local leaderFlow = Flow( leader )
	local spots = {}
	local margin = 16
	for _, area in ipairs( navmesh.Find( leader:GetPos(), maxRange, JUMP_HEIGHT, DEATH_DROP ) or {} ) do
		if leaderFlow <= Flow( area:GetCenter() ) + 250 and ( not leaderArea or leaderArea:IsCompletelyVisible( area ) ) then
			local ext = area:GetExtentInfo()
			local lo, hi = ext.lo, ext.hi
			for side = 0, 3 do
				if area:GetAdjacentCount( side ) == 0 then
					local x, y
					if side == 0 then x, y = math.Rand( lo.x + margin, hi.x - margin ), lo.y + margin
					elseif side == 2 then x, y = math.Rand( lo.x + margin, hi.x - margin ), hi.y - margin
					elseif side == 3 then x, y = lo.x + margin, math.Rand( lo.y + margin, hi.y - margin )
					else x, y = hi.x - margin, math.Rand( lo.y + margin, hi.y - margin ) end
					x, y = math.Clamp( x, lo.x, hi.x ), math.Clamp( y, lo.y, hi.y )
					local spot = Vector( x, y, area:GetZ( Vector( x, y, 0 ) ) )
					if leader:GetPos():DistToSqr( spot ) < maxRange ^ 2 then spots[ #spots + 1 ] = spot end
				end
			end
		end
	end
	if #spots == 0 then return "done", nil, "Can't find a spot to move up to" end
	self.spot = spots[ math.random( #spots ) ]
	InvalidatePath( state )
end
function MoveUp:Update( bot, state, now )
	for _, ply in ipairs( player.GetAll() ) do
		if ply ~= bot and S.IsAlly( ply ) and ply:GetPos():DistToSqr( bot:GetPos() ) < 34 ^ 2 then
			return "done", nil, "Bumped into a teammate"
		end
	end
	if bot:GetPos():DistToSqr( self.spot ) < 25 ^ 2 then return "done", nil, "Reached the spot" end
	if not Chase( bot, state, now, self.spot, 0 ) and not state.path then return "done", nil, "Failed to reach goal" end
end

--------------------------------------------------------------------------------------------------------------
-- SurvivorLegsMoveOn
--------------------------------------------------------------------------------------------------------------
local MoveOn = Define( "MoveOn", {} )
function MoveOn:OnStart( bot, state, now )
	InvalidatePath( state )
	self.waitUntil, self.attendAt = nil, 0
end
function MoveOn:Wait()
	if PlayerZombies() or allowLeading:GetBool() then return end
	self.waitUntil = CurTime() + math.Rand( 1, 2 )
end
function MoveOn:IsWaiting() return self.waitUntil ~= nil and CurTime() < self.waitUntil end

-- the escape path: towards the next checkpoint / finale when the campaign knows it, else behind the leader
function MoveOn:ApproachEscape( bot, state, now )
	local goal = S.CampaignEscapeGoal and S.CampaignEscapeGoal( bot )
	if goal then return Chase( bot, state, now, goal, 32 ) end
	local team = Team( bot )
	local leader = team and team.leader
	if IsValid( leader ) and leader ~= bot then return Chase( bot, state, now, leader, separationRange:GetFloat() ) end
end

function MoveOn:MoveTowardsNextCheckpoint( bot, state, now )
	local team = Team( bot )
	local myFlow = Flow( bot )
	local leaderHuman = team.leaderHuman
	if IsValid( leaderHuman ) and S.CampaignLeftStartArea and S.CampaignLeftStartArea( leaderHuman ) == false then
		self:Wait()
		return
	end
	if S.CampaignTeamReady and not S.CampaignTeamReady() then
		self:Wait()
		return
	end
	local maxRange = dangerMaxRange:GetFloat()
	if IsValid( team.closest ) and myFlow < Flow( team.closest ) and Dist( bot, team.closest ) > maxRange then
		self:ApproachEscape( bot, state, now )
		return
	end
	if NearCheckpoint( team ) or VehicleReady() then
		self:ApproachEscape( bot, state, now )
		return
	end
	local farthest = team.farthest
	if IsValid( farthest ) and myFlow > Flow( farthest ) and Dist( bot, farthest ) > maxRange then
		if not Terror.IsIncapacitated( farthest ) or Reachable( bot, farthest ) then
			self:Wait()
			return
		end
	end
	if not ShouldHurry( bot ) and now >= self.attendAt then
		local sep = separationRange:GetFloat()
		if Terror.GetTimeSinceWeaponFired( bot ) < 1 then
			if #team.friends == 0 then self:Wait() end
			if IsValid( team.closest ) and Dist( bot, team.closest ) < sep then
				if not IsValid( team.leader ) or Dist( bot, team.leader ) < maxRange then self:Wait() end
			end
		end
		if IsValid( team.closestInCombat ) and Dist( bot, team.closestInCombat ) < sep then self:Wait() end
		self.attendAt = now + math.Rand( 0.25, 1 )
	end
	local vanguard = leaderHuman
	if IsValid( vanguard ) then
		local vanguardFlow = Flow( vanguard )
		if myFlow < vanguardFlow then
			local witch = state.witch
			if IsValid( witch ) and now - ( Legs( bot ).witchSeen or -math.huge ) < 3 and not ( S.IsWitchAngry and S.IsWitchAngry( witch ) )
				and Dist( bot, witch ) < WITCH_HOSTILE_RANGE then
				self:ApproachEscape( bot, state, now )
				return
			end
		end
		for _, buddy in ipairs( team.friends ) do
			if buddy ~= vanguard and not buddy:IsBot() and buddy:GetPos():DistToSqr( vanguard:GetPos() ) < 150 ^ 2 then
				vanguardFlow = math.min( vanguardFlow, Flow( buddy ) )
			end
		end
		if myFlow + 100 >= vanguardFlow then self:Wait() end
	end
	if not self:IsWaiting() then self:ApproachEscape( bot, state, now ) end
end

function MoveOn:Update( bot, state, now )
	local team = Team( bot )
	if not team then return end
	local L = Legs( bot )
	if #team.friends > 0 and not IsScrambling( bot, L ) then
		if IsAvailable( bot, state ) then
			local buddyInTrouble, buddyRange = nil, math.huge
			for _, buddy in ipairs( team.friends ) do
				if InCombat( buddy ) and not IsAbleToCoverFriend( bot, state, buddy ) then
					local length = team:GetPathToFriend( buddy )
					if length and length < buddyRange then buddyInTrouble, buddyRange = buddy, length end
				end
			end
			if buddyInTrouble and ( not buddyInTrouble:IsBot() or ( not NearCheckpoint( team ) and not VehicleReady() ) )
				and not PlayerZombies() and Reachable( bot, buddyInTrouble ) then
				return "suspend", New( "CoverFriendInCombat", buddyInTrouble ), "A friend is in combat and I'm not - moving to assist"
			end
		end
		local orphan = team:GetNearestOrphan()
		if orphan and S.GetOrphanDuration( orphan ) > 3 and not orphan:IsBot() and not Escorting( bot ) then
			return "suspend", New( "CoverOrphan", orphan ), "A friend is orphaned, and I'm the closest to him"
		end
		local maxSeparation = Escorting( bot ) and S.GetEscortRange() + 48 or dangerMaxRange:GetFloat()
		if IsValid( team.closestHuman ) and team.closeHumanRange > maxSeparation and Reachable( bot, team.closestHuman ) then
			return "suspend", New( "Regroup", team.closestHuman ), "I'm too far away from the closest human survivor"
		end
		if team:GetTimeSinceAnyFriendVisible() > 3 and team:GetClosestReachableFriend() then
			return "suspend", New( "Regroup" ), "I've lost sight of the team"
		end
		local leader = team.leader
		local platform = IsValid( leader ) and Platform( leader )
		if platform and Platform( bot ) ~= platform then
			return "suspend", New( "ApproachElevator" ), "Joining team leader on a platform"
		end
	end
	local pace = GetPace( bot, state )
	if pace == "stop" then
		L.stuckPos, L.stuckSince, L.isStuck = nil, nil, false
		return
	end
	if pace == "walk" then PressWalk( bot ) end
	if not Escorting( bot ) or AnyHumanInCheckpoint() then self:MoveTowardsNextCheckpoint( bot, state, now ) end
end
function MoveOn:OnResume( bot, state ) InvalidatePath( state ) end

--------------------------------------------------------------------------------------------------------------
-- SurvivorLegsStayClose (the root of the legs)
--------------------------------------------------------------------------------------------------------------
local StayClose = Define( "StayClose", {} )
function StayClose:InitialChild( bot )
	local team = Team( bot )
	if not team then return end
	self.hasChild = true
	if team.allBots then return New( "MoveOn" ) end
	return New( "Wait" )
end
function StayClose:Update( bot, state, now )
	local team = Team( bot )
	if not team then return end
	if not self.hasChild then
		-- the team view wasn't ready when we started
		local child = self:InitialChild( bot )
		self.child = { child }
		Begin( Legs( bot ), self.child, bot, state, now, child )
	end
	if NearCheckpoint( team ) then return "change", New( "MoveOn" ), "A teammate is near the checkpoint" end
	local bomb, bombRange = nil, math.huge
	for _, ent in ipairs( S.TeamPipeBombs or {} ) do
		if IsValid( ent ) then
			local d = Dist( bot, ent )
			if d < bombRange then bomb, bombRange = ent, d end
		end
	end
	if bomb and bombRange <= 1.5 * GetAvoidRange( bot, bomb ) then
		return "suspend", New( "Retreat", bomb ), "Retreating from nearby pipe bomb!"
	end
	local leader = team.leader
	local platform = IsValid( leader ) and Platform( leader )
	if platform and Platform( bot ) ~= platform then
		return "suspend", New( "ApproachElevator" ), "Joining team leader on a platform"
	end
	local L = Legs( bot )
	local threat = Alive( state.target ) and state.target or nil
	local witch = IsValid( state.witch ) and state.witch or ( threat and ThreatClass( threat ) == "Witch" and threat )
	if witch then L.witchSeen = now end
	if witch and now - L.witchSeen < 3 and not ( S.IsWitchAngry and S.IsWitchAngry( witch ) ) then PressWalk( bot ) end
	if threat and IsImmediatelyDangerous( bot, threat ) and LOS( bot, threat ) and Dist( bot, threat ) < GetAvoidRange( bot, threat ) then
		if ThreatClass( threat ) ~= "Common" or ( not NearCheckpoint( team ) and not VehicleReady() ) then
			return "suspend", New( "Retreat", threat ), "Retreating from dangerous threat!"
		end
	end
	if not L.out.attempted then
		local human = team.closestHuman
		if IsValid( human ) and team.closeHumanRange > DangerMin( bot ) and Reachable( bot, human ) then
			return "suspend", New( "Regroup", human ), "I'm too far away from the closest human survivor"
		end
		if IsValid( human ) and IsAvailable( bot, state ) and team.closeHumanRange > 36 and InCombat( human ) and not InCombat( bot )
			and not NearCheckpoint( team ) and not VehicleReady() and Reachable( bot, human ) then
			return "suspend", New( "CoverFriendInCombat", human ), "Moving to assist human in combat"
		end
	end
end
function StayClose:OnCommandRetreat( bot, state, now, threat )
	if not IsValid( threat ) then return end
	return "suspend", New( "Retreat", threat ), "Retreating from threat"
end
function StayClose:OnCommandPause( bot, state, now, duration )
	return "suspend", New( "Wait", duration ), "Standing still..."
end

-- every chase action resolves stuck situations through its path (TryToSustain)
for _, name in ipairs( { "Regroup", "CoverOrphan", "CoverFriendInCombat", "ApproachElevator", "Approach", "MoveOn" } ) do
	Actions[ name ].OnStuck = function( self, bot, state, now ) ResolveStuck( bot, state, now ) return "sustain" end
end

--------------------------------------------------------------------------------------------------------------
-- Public API: legs modes for other modules
--------------------------------------------------------------------------------------------------------------
local MODES = {
	stayclose = function() return New( "StayClose" ) end,
	moveon = function() return New( "MoveOn" ) end,
	wait = function( data ) return New( "Wait", data and data.duration ) end,
	approach = function( data ) return New( "Approach", data.goal, data ) end,
	retreat = function( data ) return New( "Retreat", data.threat ) end,
	regroup = function( data ) return New( "Regroup", data and data.who ) end,
	moveup = function() return New( "MoveUp" ) end,
	coverfriend = function( data ) return New( "CoverFriendInCombat", data.who ) end,
	coverorphan = function( data ) return New( "CoverOrphan", data.who ) end,
	elevator = function() return New( "ApproachElevator" ) end,
}

-- S.SetBotLegs( bot, mode, data ): replace the legs with a mode until it finishes (then StayClose resumes).
-- modes: "stayclose", "moveon", "wait" { duration }, "approach" { goal = Vector|Entity, tolerance, waitTime },
-- "retreat" { threat }, "regroup" { who }, "moveup", "coverfriend" { who }, "coverorphan" { who }, "elevator";
-- mode nil restores the default StayClose
function S.SetBotLegs( bot, mode, data )
	local state = IsValid( bot ) and bot.L4DSurvivorBot
	if not state then return false end
	local make = MODES[ mode or "stayclose" ]
	if not make then error( "S.SetBotLegs: unknown legs mode " .. tostring( mode ), 2 ) end
	local L = Legs( bot )
	for i = #L.stack, 1, -1 do
		if L.stack[ i ].OnEnd then L.stack[ i ]:OnEnd( bot, state, CurTime() ) end
	end
	L.stack = {}
	L.mode = mode
	InvalidatePath( state )
	local action = make( data or {} )
	L.stack[ 1 ] = action
	L.pending = action
	return true
end

-- returns the active legs action names, outermost first (e.g. { "StayClose", "Retreat" }), and the mode
function S.GetBotLegs( bot )
	local state = IsValid( bot ) and bot.L4DSurvivorBot
	local L = state and state.legs
	if not L then return {}, nil end
	local names = {}
	local function Walk( stack )
		for _, action in ipairs( stack ) do names[ #names + 1 ] = action.name end
		local top = stack[ #stack ]
		if top and top.child then Walk( top.child ) end
	end
	Walk( L.stack )
	return names, L.mode
end

local function SendEvent( bot, event, ... )
	local state = IsValid( bot ) and bot.L4DSurvivorBot
	if not state then return false end
	local L = Legs( bot )
	L.transitions = 0
	return Dispatch( L, L.stack, bot, state, CurTime(), event, ... )
end
function S.BotCommandRetreat( bot, threat, range ) return SendEvent( bot, "OnCommandRetreat", threat, range ) end
function S.BotCommandPause( bot, duration ) return SendEvent( bot, "OnCommandPause", duration or 0 ) end
function S.BotCommandResume( bot ) return SendEvent( bot, "OnCommandResume" ) end
S.BotIsAvailable = function( bot ) return bot.L4DSurvivorBot ~= nil and IsAvailable( bot, bot.L4DSurvivorBot ) end
S.BotIsAbleToCoverFriend = function( bot, buddy ) return bot.L4DSurvivorBot ~= nil and IsAbleToCoverFriend( bot, bot.L4DSurvivorBot, buddy ) end
S.BotIsScrambling = function( bot ) return bot.L4DSurvivorBot ~= nil and IsScrambling( bot, Legs( bot ) ) end

function MindWipe( bot, state )
	local L = Legs( bot )
	L.needsMindWipe = nil
	S.SetBotLegs( bot, nil )
	L.mode = nil
end

--------------------------------------------------------------------------------------------------------------
-- The brain hook: S.BotLegs replaces the default follow-the-leader movement
--------------------------------------------------------------------------------------------------------------
local function TeamAvoidance( bot, state, dir )
	if not dir or state.legsNarrow then return dir end
	local team = Team( bot )
	if not team then return dir end
	local push = Vector()
	local origin = bot:GetPos()
	local forward = Vector( dir.x, dir.y, 0 ):GetNormalized()
	local avoidRange = 50
	local count = 0
	for _, buddy in ipairs( team.friends ) do
		local to = buddy:GetPos() - origin
		to.z = 0
		local range = to:Length()
		if range < avoidRange and range > 0.1 and forward:Dot( to / range ) > 0 then
			push = push - to / range * ( 1 - range / avoidRange )
			count = count + 1
			if debugTeamAvoidance:GetBool() then debugoverlay.Line( origin + UP * 36, buddy:GetPos() + UP * 36, 0.2, Color( 255, 0, 255 ), true ) end
		end
	end
	Legs( bot ).approachCount = 1 + count
	if count == 0 then return dir end
	local blended = forward + push
	blended.z = 0
	if blended:LengthSqr() < 0.01 then return dir end
	return blended:GetNormalized()
end

function S.BotLegs( bot, state, now )
	local L = Legs( bot )
	L.out = {}
	L.transitions = 0
	L.approachCount = 1
	if L.needsMindWipe then MindWipe( bot, state ) end
	if #L.stack == 0 then
		L.mode = nil
		L.stack[ 1 ] = New( "StayClose" )
		L.pending = L.stack[ 1 ]
	end
	if L.pending then
		local action = L.pending
		L.pending = nil
		Begin( L, L.stack, bot, state, now, action )
	end
	UpdateStack( L, L.stack, bot, state, now )
	-- a transition this tick: let the new action steer right away instead of idling until the next think
	if L.transitions > 0 and L.transitions < MAX_TRANSITIONS and not L.out.dir and #L.stack > 0 then
		UpdateStack( L, L.stack, bot, state, now )
	end
	if #L.stack == 0 then L.mode = nil end
	local out = L.out
	state.legsWalkUntil = out.walk and not out.hurry and now + 0.3 or nil
	state.legsLook = out.look
	L.drove = out.dir ~= nil
	return TeamAvoidance( bot, state, out.dir ), out.jump, out.view
end

--------------------------------------------------------------------------------------------------------------
-- SurvivorLocomotion::Update, stuck monitor, proximity enforcement and the narrow corridor test
--------------------------------------------------------------------------------------------------------------
local function IsInHazard( pos )
	return S.IsInHazard and S.IsInHazard( pos, 0 ) and true or false
end

local function UpdateNarrowCorridor( bot, state, dir )
	if not dir then return end
	local forward = Vector( dir.x, dir.y, 0 ):GetNormalized()
	local right = Vector( -forward.y, forward.x, 0 )
	local side = right * ( narrowCorridorWidth:GetFloat() / 2 )
	local feet = bot:GetPos()
	local function Traversable( to )
		local tr = util.TraceHull( { start = feet + Vector( 0, 0, STEP_HEIGHT ), endpos = to + Vector( 0, 0, STEP_HEIGHT ),
			mins = Vector( -1, -1, 0 ), maxs = Vector( 1, 1, 36 ), mask = MASK_PLAYERSOLID, filter = bot } )
		return not tr.Hit
	end
	local function Gap( to )
		local tr = util.TraceLine( { start = to + Vector( 0, 0, STEP_HEIGHT ), endpos = to - Vector( 0, 0, JUMP_HEIGHT ), mask = MASK_PLAYERSOLID, filter = bot } )
		return not tr.Hit
	end
	if Traversable( feet + side ) or Traversable( feet - side ) then
		state.legsNarrow = Gap( feet + side ) and Gap( feet - side )
	else
		state.legsNarrow = true
	end
	if debugLocomotion:GetBool() then
		debugoverlay.Line( feet - side, feet + side, 0.2, state.legsNarrow and Color( 255, 0, 255 ) or Color( 0, 255, 0 ), true )
	end
end
function S.BotIsInNarrowCorridor( bot ) return bot.L4DSurvivorBot ~= nil and bot.L4DSurvivorBot.legsNarrow == true end

local function Immobile( bot, L, now )
	if bot:GetVelocity():Length2DSqr() > 10 ^ 2 then L.immobileSince = now end
	return now - L.immobileSince
end

-- SurvivorBot::EnforceProximityToHumans
local function EnforceProximity( bot, state, now )
	local L = Legs( bot )
	if not IsAbleToMove( bot ) then L.immobileSince = now return end
	if S.CampaignFinaleState and S.CampaignFinaleState() ~= nil then return end
	if TimeSinceAttacked( bot ) < 1.5 then return end
	if Immobile( bot, L, now ) < 5 then return end
	if PlayerZombies() then return end
	local team = Team( bot )
	local human = team and team.closestHuman
	if not IsValid( human ) then return end
	if team.closeHumanRange <= proximityRange:GetFloat() then
		L.fovTimer = nil
		return
	end
	if not L.fovTimer or now - L.fovTimer < proximityLookat:GetFloat() then
		for _, ply in ipairs( player.GetHumans() ) do
			if S.IsAlly( ply ) and IsLookingAt( ply, bot:WorldSpaceCenter(), math.cos( math.rad( 45 ) ) ) and LOS( ply, bot ) then
				L.fovTimer = L.fovTimer or now
				return
			end
		end
		L.fovTimer = nil
	end
	Teleport( bot, BehindBuddy( human ), "enforcing proximity to " .. human:Nick() )
	MindWipe( bot, state )
end

-- the NextBot stuck monitor: escape time = stuck radius / ( 10% of desired speed )
local function StuckMonitor( bot, state, now, L )
	local trying = state.move ~= nil and not IsScrambling( bot, L )
	if not trying then
		L.stuckPos, L.stuckSince, L.isStuck = nil, nil, false
		return
	end
	local pos = bot:GetPos()
	if not L.stuckPos or pos:DistToSqr( L.stuckPos ) > STUCK_RADIUS ^ 2 then
		if L.isStuck then Log( bot, "no longer stuck" ) end
		L.stuckPos, L.stuckSince, L.isStuck = pos, now, false
		return
	end
	if L.isStuck then
		if now >= L.nextStuckEvent then
			L.nextStuckEvent = now + 1
			SendEvent( bot, "OnStuck" ) -- only the moving legs actions handle it (ResolveStuckSituation)
		end
		return
	end
	local speed = S.RUN_SPEED or 220
	local escapeTime = STUCK_RADIUS / ( 0.1 * speed + 0.1 )
	if now - L.stuckSince > escapeTime then
		L.isStuck, L.nextStuckEvent = true, now + 1
		Log( bot, "stuck at " .. tostring( pos ) )
		if debugLocomotion:GetBool() then debugoverlay.Cross( pos, 16, 2, Color( 255, 0, 0 ), true ) end
		SendEvent( bot, "OnStuck" ) -- only the moving legs actions handle it (ResolveStuckSituation)
	end
end

-- PathFollower hindrance: wait for a non-survivor blocker across our path up ahead
local function Hindrance( bot, state, dir )
	if not S.BotIsHindrance or not dir then return end
	local origin = bot:GetPos()
	local forward = Vector( dir.x, dir.y, 0 ):GetNormalized()
	for _, threat in ipairs( state.threats or {} ) do
		local ent = threat.ent
		if Alive( ent ) then
			local to = ent:GetPos() - origin
			to.z = 0
			local ahead = to:Dot( forward )
			if ahead > 0 and ( to - forward * ahead ):Length2DSqr() < 32 ^ 2 and S.BotIsHindrance( bot, ent ) then return ent end
		end
	end
end

-- brain hook: false stops this tick's movement
function S.BotMayMove( bot, state, now )
	local L = Legs( bot )
	if stop:GetBool() or not moveCvar:GetBool() or holdPosition:GetBool() then
		L.stuckPos, L.stuckSince, L.isStuck = nil, nil, false
		L.immobileSince = now
		return false
	end
	if bot:GetMoveType() == MOVETYPE_LADDER then L.leftLadder = now end
	EnforceProximity( bot, state, now )
	if PerfCrawl and PerfCrawl( bot, state, now ) then return false end
	if now < L.stopUntil then
		L.stuckPos, L.stuckSince, L.isStuck = nil, nil, false
		return false
	end
	local dir = state.move
	if not dir then
		L.wasMoving = false
		StuckMonitor( bot, state, now, L )
		return true
	end
	-- SurvivorLocomotion::Update: conflicting approaches that stall us -> stop and let them sort out
	local onLadder = bot:GetMoveType() == MOVETYPE_LADDER
	if ( L.approachCount or 1 ) > 1 and bot:IsOnGround() and not onLadder then
		if bot:GetVelocity():Length2D() > waitThreshold:GetFloat() then
			L.wasMoving = true
		elseif L.wasMoving then
			L.wasMoving = false
			L.stopUntil = now + math.Rand( 2, 3 )
			Log( bot, "stalled by teammates, waiting" )
			L.stuckPos, L.stuckSince, L.isStuck = nil, nil, false
			return false
		end
	end
	-- don't walk into fire we've just been burned by
	local ahead = bot:GetPos() + Vector( dir.x, dir.y, 0 ):GetNormalized() * 50
	if now - L.burnedAt < 10 and not IsInHazard( bot:GetPos() ) and IsInHazard( ahead ) then
		L.stopUntil = now + math.Rand( 2, 3 )
		Log( bot, "waiting for the fire ahead to die down" )
		L.stuckPos, L.stuckSince, L.isStuck = nil, nil, false
		return false
	end
	UpdateNarrowCorridor( bot, state, dir )
	if L.drove then
		local blocker = Hindrance( bot, state, dir )
		if blocker then
			Log( bot, "waiting for hindrance " .. tostring( blocker ) )
			L.stuckPos, L.stuckSince, L.isStuck = nil, nil, false
			return false
		end
	end
	StuckMonitor( bot, state, now, L )
	return true
end

--------------------------------------------------------------------------------------------------------------
-- Buttons: sb_stop / sb_move / sb_crouch, breakables in the way (SurvivorLocomotion breakable lookahead)
--------------------------------------------------------------------------------------------------------------
local BREAKABLES = { func_breakable = true, func_breakable_surf = true, prop_physics = true, prop_physics_multiplayer = true }
local previousButtons = S.BotExtraButtons
S.BotExtraButtons = function( bot, state, now, buttons )
	if previousButtons then buttons = previousButtons( bot, state, now, buttons ) or buttons end
	if stop:GetBool() then return 0 end
	if not moveCvar:GetBool() then buttons = bit.band( buttons, bit.bnot( IN_JUMP ) ) end
	if crouch:GetBool() then buttons = bit.bor( buttons, IN_DUCK ) end
	local dir = state.move
	if dir and not state.target and Legs( bot ).drove then
		local origin = bot:WorldSpaceCenter()
		local mins, maxs = bot:GetHull()
		local tr = util.TraceHull( { start = origin, endpos = origin + Vector( dir.x, dir.y, 0 ):GetNormalized() * 50,
			mins = mins * 0.5, maxs = maxs * 0.5, mask = MASK_PLAYERSOLID, filter = bot } )
		local ent = tr.Entity
		if IsValid( ent ) and BREAKABLES[ ent:GetClass() ] and ent:Health() > 0 then
			buttons = bit.bor( buttons, IN_ATTACK2 )
		end
	end
	return buttons
end

-- the legs' WALK pace caps the move speed at the walk speed
hook.Add( "SetupMove", "Terror.SurvivorLegs", function( ply, mv )
	local state = ply.L4DSurvivorBot
	if not state or not state.legsWalkUntil or state.legsWalkUntil < CurTime() then return end
	local walk = S.WALK_SPEED or 85
	if walk <= 0 then return end
	mv:SetMaxClientSpeed( math.min( mv:GetMaxClientSpeed(), walk ) )
	mv:SetMaxSpeed( math.min( mv:GetMaxSpeed(), walk ) )
end )

-- focus requested by the legs (CoverFriend support look, reunited orphan) when nothing else drives the view
local previousIdleLook = S.BotIdleLook
S.BotIdleLook = function( bot, state, now )
	if state.legsLook then return ( state.legsLook - bot:GetShootPos() ):Angle() end
	if previousIdleLook then return previousIdleLook( bot, state, now ) end
end

hook.Add( "EntityTakeDamage", "Terror.SurvivorLegs", function( target, dmg )
	local state = IsValid( target ) and target.L4DSurvivorBot
	if state and state.legs and bit.band( dmg:GetDamageType(), bit.bor( DMG_BURN, DMG_SLOWBURN or 0 ) ) ~= 0 then
		state.legs.burnedAt = CurTime()
	end
end )

--------------------------------------------------------------------------------------------------------------
-- sb_perf_crawl / sb_perf_dump: tour the nav mesh in snapshots, dumping slow spots
--------------------------------------------------------------------------------------------------------------
local crawl
local function CrawlSpots()
	local spots = {}
	local step = math.max( 16, perfCrawlDist:GetFloat() )
	for _, area in ipairs( Terror.GetAllNavAreas() ) do
		local ext = area:GetExtentInfo()
		for x = ext.lo.x + step * 0.5, ext.hi.x, step do
			for y = ext.lo.y + step * 0.5, ext.hi.y, step do
				spots[ #spots + 1 ] = Vector( x, y, area:GetZ( Vector( x, y, 0 ) ) )
			end
		end
		if #spots == 0 or ( ext.hi.x - ext.lo.x < step and ext.hi.y - ext.lo.y < step ) then spots[ #spots + 1 ] = area:GetCenter() end
	end
	return spots
end

local function CrawlBot( bot )
	local wanted = perfDumpBots:GetString()
	if wanted == "" then return true end
	local name = ( bot.L4DSurvivorBot and bot.L4DSurvivorBot.character or bot:Nick() ):lower()
	for token in wanted:lower():gmatch( "[^,%s]+" ) do
		if name:find( token, 1, true ) then return true end
	end
	return false
end

function PerfCrawl( bot, state, now )
	if not perfCrawl:GetBool() then
		crawl = nil
		return false
	end
	if not CrawlBot( bot ) then return false end
	crawl = crawl or { spots = CrawlSpots(), index = 0, yaw = 360, next = 0, slow = {} }
	if crawl.owner ~= nil and crawl.owner ~= bot and IsValid( crawl.owner ) then return true end
	crawl.owner = bot
	if now < crawl.next then return true end
	if perfDump:GetBool() and crawl.pos and FrameTime() > 1 / 30 then
		MsgN( string.format( "[sb_perf_dump] %.1f ms at setpos %.0f %.0f %.0f; setang 0 %.0f 0", FrameTime() * 1000, crawl.pos.x, crawl.pos.y, crawl.pos.z, crawl.yaw ) )
	end
	crawl.next = now + perfCrawlTime:GetFloat()
	crawl.yaw = crawl.yaw + math.max( 1, perfCrawlAng:GetFloat() )
	if crawl.yaw >= 360 then
		crawl.yaw = 0
		crawl.index = crawl.index + 1
		local pos = crawl.spots[ crawl.index ]
		if not pos then
			MsgN( "[sb_perf_crawl] finished " .. #crawl.spots .. " spots" )
			RunConsoleCommand( "sb_perf_crawl", "0" )
			crawl = nil
			return false
		end
		crawl.pos = pos
		bot:SetPos( pos )
	end
	bot:SetEyeAngles( Angle( 0, crawl.yaw, 0 ) )
	return true
end

--------------------------------------------------------------------------------------------------------------
-- sb_move_to_cursor (SurvivorLegsDebugApproach): every SurvivorBot walks to where you look, waits, then resumes
--------------------------------------------------------------------------------------------------------------
concommand.Add( "sb_move_to_cursor", function( ply )
	if IsValid( ply ) and not ply:IsAdmin() then return end
	local goal
	if IsValid( ply ) then
		local tr = util.TraceLine( { start = ply:EyePos(), endpos = ply:EyePos() + ply:GetAimVector() * 8192, filter = ply, mask = MASK_PLAYERSOLID } )
		goal = tr.HitPos
	end
	if not goal then return end
	for _, bot in ipairs( player.GetBots() ) do
		if bot.L4DSurvivorBot and S.IsAlly( bot ) then
			S.SetBotLegs( bot, "approach", { goal = goal, waitTime = debugApproachWait:GetFloat() } )
		end
	end
end, nil, "Moves every SurvivorBot to the spot under your crosshair (they wait sb_debug_apoproach_wait_time seconds there)", FCVAR_CHEAT )

hook.Add( "PlayerSpawn", "Terror.SurvivorLegs", function( ply )
	local state = ply.L4DSurvivorBot
	if state then state.legs = nil end
end )
