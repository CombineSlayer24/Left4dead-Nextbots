-- survivorteam.lua: SurvivorTeamSituation (survivorteamsituation.cpp), orphan timers (terrorplayerthinks.cpp),
-- reachability cache and escort rules (survivorbot.cpp)
if not Terror or not Terror.Survivor then return end
if not SERVER then return end
local S = Terror.Survivor

local neighborRange = CreateConVar( "sb_neighbor_range", "300", FCVAR_CHEAT, "How close a friend needs to be to feel safe" )
local debugBuddy = CreateConVar( "sb_debug_buddy", "0", FCVAR_CHEAT )
local minOrphanTime = CreateConVar( "sb_min_orphan_time_to_cover", "1", FCVAR_CHEAT )
local cacheLifetime = CreateConVar( "sb_reachability_cache_lifetime", "3", FCVAR_CHEAT )
local cacheParanoia = CreateConVar( "sb_reachable_cache_paranoia", "0", FCVAR_CHEAT )
local escort = CreateConVar( "sb_escort", "0", FCVAR_CHEAT )

local UPDATE_INTERVAL = 0.2
local ORPHAN_CHECK_INTERVAL = 0.5
local MAX_PATH_LENGTH = 1500
local MAX_ORPHAN_TRAVEL = 2000
local CACHE_SIZE = 256
local PLATFORMS = { func_movelinear = true, func_tracktrain = true, func_door = true, func_plat = true, func_elevator = true, func_train = true }

--------------------------------------------------------------------------------------------------------------
-- Per-player tracking (CTerrorPlayer orphan / still / running timers)
--------------------------------------------------------------------------------------------------------------
local track = setmetatable( {}, { __mode = "k" } )
local function Track( ply )
	local t = track[ ply ]
	if not t then
		local now = CurTime()
		t = { accompanied = now, still = now, running = nil, lastCheck = -math.huge }
		track[ ply ] = t
	end
	return t
end

-- Character index (SurvivorCharacterType); humans without a bot slot use their entity index
local function Character( ply )
	local state = ply.L4DSurvivorBot
	if state and state.index then return state.index - 1 end
	return ply:EntIndex() % 8
end
S.SurvivorCharacterIndex = Character

local function LOS( a, b )
	local tr = util.TraceLine( { start = a:EyePos(), endpos = b:EyePos(), filter = { a, b }, mask = MASK_VISIBLE } )
	return not tr.Hit
end
S.TeamLineOfSight = LOS

function S.GetOrphanDuration( ply )
	if not IsValid( ply ) then return 0 end
	return CurTime() - Track( ply ).accompanied
end

function S.GetStillTime( ply )
	local t = track[ ply ]
	if not t or not t.still then return 0 end
	return CurTime() - t.still
end

function S.IsStill( ply )
	return ply:GetVelocity():Length2DSqr() < 10 ^ 2
end

function S.IsRunning( ply )
	return ply:GetVelocity():Length2DSqr() > 150 ^ 2
end

function S.GetRunningTime( ply )
	local t = track[ ply ]
	return t and t.running and CurTime() - t.running or 0
end

function S.IsSneaking( ply )
	local speed = ply:GetVelocity():Length2DSqr()
	return speed > 10 ^ 2 and ( speed < 110 ^ 2 or ply:Crouching() )
end

-- CTerrorPlayer::IsInCombat: fired or was attacked recently
function S.IsPlayerInCombat( ply )
	local now = CurTime()
	return Terror.GetTimeSinceWeaponFired( ply ) < 2 or now - S.LastHurt( ply ) < 2
end

-- CBaseEntity::GetMovingPlatform
function S.GetMovingPlatform( ply )
	local ground = ply:GetGroundEntity()
	if IsValid( ground ) and not ground:IsWorld() and PLATFORMS[ ground:GetClass() ] then return ground end
end

-- CTerrorGameRules::HasPlayerControlledZombies
function S.HasPlayerControlledZombies()
	for _, ply in ipairs( player.GetAll() ) do
		if not ply:IsBot() and Terror.IsInfectedTeam( ply ) then return true end
	end
	return false
end

function S.IsTankInPlay()
	if Terror.Music and Terror.Music.IsTankInPlay and Terror.Music.IsTankInPlay() then return true end
	local IsTank = Terror.Tank and Terror.Tank.IsTank
	if not IsTank then return false end
	for _, boss in ipairs( Terror.BossList or {} ) do
		if IsTank( boss ) and Terror.IsAlive( boss ) then return true end
	end
	for _, ply in ipairs( player.GetAll() ) do
		if Terror.Tank and Terror.Tank.IsTank and Terror.Tank.IsTank( ply ) and ply:Alive() then return true end
	end
	return false
end

--------------------------------------------------------------------------------------------------------------
-- Flow distance. GMod has no escape route: a campaign module may provide S.CampaignFlow( pos ); otherwise flow is
-- progress along the direction the human players have been travelling.
--------------------------------------------------------------------------------------------------------------
local flowHeading, flowSample, flowSampleTime

local function UpdateFlowHeading( now, humans )
	if #humans == 0 or ( flowSampleTime and now - flowSampleTime < 1 ) then return end
	local center = Vector()
	for _, h in ipairs( humans ) do center = center + h:GetPos() end
	center = center / #humans
	if not flowSample then flowSample, flowSampleTime = center, now return end
	local moved = center - flowSample
	moved.z = 0
	if moved:Length() > 64 then
		moved:Normalize()
		flowHeading = flowHeading and ( flowHeading * 0.7 + moved * 0.3 ):GetNormalized() or moved
		flowSample = center
	end
	flowSampleTime = now
end

function S.GetFlow( what )
	if not what then return 0 end
	local pos = isvector( what ) and what or what:GetPos()
	if S.CampaignFlow then
		local flow = S.CampaignFlow( pos )
		if flow then return flow end
	end
	if not flowHeading then return 0 end
	return flowHeading.x * pos.x + flowHeading.y * pos.y
end

function S.ResetFlowHeading() flowHeading, flowSample, flowSampleTime = nil, nil, nil end

--------------------------------------------------------------------------------------------------------------
-- Reachability cache (SurvivorBot::IsReachable + CReachabilityCache, shared by all bots, LRU)
--------------------------------------------------------------------------------------------------------------
local cache, cacheOrder = {}, {}

local function PathLength( from, points )
	if not points then return end
	local length, prev = 0, from
	for _, p in ipairs( points ) do
		length = length + prev:Distance( p.pos )
		prev = p.pos
	end
	return length
end

local function ComputeAreaPath( fromArea, toArea )
	if fromArea == toArea then return 0 end
	local from, to = fromArea:GetCenter(), toArea:GetCenter()
	return PathLength( from, Terror.Tank.ComputeNavPath( from, to, 42, 80 ) )
end

-- returns travel length between the two areas or nil when unreachable
function S.AreaTravelDistance( fromArea, toArea )
	if not ( fromArea and toArea ) then return end
	local key = fromArea:GetID() .. ":" .. toArea:GetID()
	local now = CurTime()
	local entry = cache[ key ]
	if entry and now < entry.expires then
		if cacheParanoia:GetBool() then
			local check = ComputeAreaPath( fromArea, toArea )
			if ( check ~= nil ) ~= entry.ok then
				MsgN( string.format( "[L4D SurvivorBot] reachability cache mismatch %s: cached %s, actual %s", key, tostring( entry.ok ), tostring( check ~= nil ) ) )
			end
		end
		entry.used = now
		return entry.length
	end
	local length = ComputeAreaPath( fromArea, toArea )
	if not entry then
		if #cacheOrder >= CACHE_SIZE then
			local oldest, index
			for i, k in ipairs( cacheOrder ) do
				local e = cache[ k ]
				if not oldest or ( e and e.used < oldest ) then oldest, index = e and e.used or -math.huge, i end
			end
			cache[ table.remove( cacheOrder, index ) ] = nil
		end
		cacheOrder[ #cacheOrder + 1 ] = key
	end
	cache[ key ] = { ok = length ~= nil, length = length, expires = now + cacheLifetime:GetFloat(), used = now }
	return length
end

function S.ClearReachabilityCache() cache, cacheOrder = {}, {} end

function S.IsAreaReachable( fromArea, toArea )
	return S.AreaTravelDistance( fromArea, toArea ) ~= nil
end

-- SurvivorBot::IsReachable( CBaseEntity ) / ( CTerrorPlayer )
function S.IsBotReachable( bot, target )
	if not IsValid( bot ) or not IsValid( target ) then return false end
	if bot == target then return true end
	local toArea = Terror.GetLastKnownArea( target )
	if not toArea then return false end
	if target:IsPlayer() then
		local pos = target:GetPos()
		local close = toArea.GetClosestPointOnArea and toArea:GetClosestPointOnArea( pos )
		if close and ( close - pos ):Length2DSqr() > 100 ^ 2 then return false end
	end
	return S.IsAreaReachable( Terror.GetLastKnownArea( bot ), toArea )
end

--------------------------------------------------------------------------------------------------------------
-- Escort (SurvivorBot::IsEscortingHumanPlayers / GetEscortRange)
--------------------------------------------------------------------------------------------------------------
function S.IsEscortingHumanPlayers( bot )
	local team = S.GetTeamSituation( bot )
	if team and team.allBots then return false end
	local finale = S.CampaignFinaleState and S.CampaignFinaleState()
	if finale == "finale" or finale == "battlefield" then return true end
	if S.HasPlayerControlledZombies() then return true end
	return escort:GetBool()
end

function S.GetEscortRange()
	if S.HasPlayerControlledZombies() then return 180 end
	return 150
end

--------------------------------------------------------------------------------------------------------------
-- Team situation
--------------------------------------------------------------------------------------------------------------
local views = setmetatable( {}, { __mode = "k" } )
local nextUpdate = 0
S.TeamPipeBombs = {}

local View = {}
View.__index = View

function View:IsFriendVisible( buddy )
	local seen = self.vis[ buddy ]
	return seen ~= nil and CurTime() - seen < 0.01 + engine.TickInterval()
end

function View:IsFriendHidden( buddy, minHidden )
	local seen = self.vis[ buddy ]
	return not seen or CurTime() - seen >= ( minHidden or 0.1 )
end

function View:GetTimeSinceFriendVisible( buddy )
	local seen = self.vis[ buddy ]
	return seen and CurTime() - seen or 9999999.9
end

function View:GetTimeSinceAnyFriendVisible()
	local best = 999999999.9
	local now = CurTime()
	for buddy, seen in pairs( self.vis ) do
		if IsValid( buddy ) and now - seen < best then best = now - seen end
	end
	return best
end

function View:GetDistanceToFriend( buddy )
	return self.friendRange[ buddy ] or 99999999.9
end

function View:GetRandomVisibleFriend()
	local list = {}
	local now = CurTime()
	for buddy, seen in pairs( self.vis ) do
		if IsValid( buddy ) and now - seen < 0.5 then list[ #list + 1 ] = buddy end
	end
	return list[ math.random( #list ) ]
end

function View:GetCoverageCount() return self.coverageCount end
function View:GetNearestOrphan() return IsValid( self.orphan ) and self.orphan or nil end

function View:AreAnyFriendsDominated()
	return self.tongueVictim ~= nil or self.pounceVictim ~= nil or self.pummelVictim ~= nil
end

-- SurvivorTeamSituation::GetPathToFriend: path length (capped at 1500), nil when unreachable
function View:GetPathToFriend( buddy )
	local me = self.me
	if not ( IsValid( buddy ) and buddy:Alive() and S.IsBotReachable( me, buddy ) ) then return end
	local now = CurTime()
	local p = self.paths[ buddy ]
	if not p or ( now - p.time > 1 and p.goal:DistToSqr( buddy:GetPos() ) > 100 ^ 2 ) then
		local points = Terror.Tank.ComputeNavPath( me:GetPos(), buddy:GetPos(), 42, 80 )
		local length = PathLength( me:GetPos(), points )
		p = { time = now, goal = buddy:GetPos(), length = length and math.min( length, MAX_PATH_LENGTH ) }
		self.paths[ buddy ] = p
	end
	return p.length
end

function View:GetClosestReachableFriend()
	local close, closeLength
	for _, buddy in ipairs( self.friends ) do
		local length = self:GetPathToFriend( buddy )
		if length and ( not closeLength or length < closeLength ) then close, closeLength = buddy, length end
	end
	return close
end

-- CloseFriendType: "any", "move" (ABLE_TO_MOVE), "visible"
function View:GetFriendClosestTo( object, kind )
	if not IsValid( object ) then return end
	local me = self.me
	local objectArea = navmesh.GetNearestNavArea( object:WorldSpaceCenter(), true, 200, true )
	local center = object:WorldSpaceCenter()
	local close, closeSq = nil, 999999.9
	local function Able( ply ) return not Terror.IsIncapacitated( ply ) and not ( S.BotIsPinned and S.BotIsPinned( ply ) ) end
	for _, buddy in ipairs( self.friends ) do
		if ( kind ~= "move" or Able( buddy ) ) and ( kind ~= "visible" or not self:IsFriendHidden( buddy, 0.1 ) ) then
			local d = buddy:WorldSpaceCenter():DistToSqr( center )
			if d < closeSq and objectArea and S.IsAreaReachable( Terror.GetLastKnownArea( buddy ), objectArea ) then
				close, closeSq = buddy, d
			end
		end
	end
	if ( kind ~= "move" or Able( me ) ) and ( kind ~= "visible" or LOS( me, object ) ) then
		if me:WorldSpaceCenter():DistToSqr( center ) < closeSq and S.IsBotReachable( me, object ) then return me end
	end
	return close
end

function View:IsAnyTeammateNearCheckpoint()
	if not S.CampaignNearCheckpoint then return false end
	if S.CampaignNearCheckpoint( self.me ) then return true end
	for _, buddy in ipairs( self.friends ) do
		if buddy:Alive() and S.CampaignNearCheckpoint( buddy ) then return true end
	end
	return false
end

function View:IsAnyTeammateInCombat()
	return CurTime() < self.teamFiringUntil
end

function View:IsSurvivingTeamAllBots() return self.allBots end

local function FindOrphan( view, now )
	if now < view.orphanTimer then return end
	view.orphanTimer = now + math.Rand( 1, 2 )
	view.orphan = nil
	local me = view.me
	local orphanRange = math.huge
	local minTime = minOrphanTime:GetFloat()
	for i, orphan in ipairs( view.friends ) do
		if S.GetOrphanDuration( orphan ) > minTime then
			local length = view:GetPathToFriend( orphan )
			if length then
				local myDistance = length + Character( me )
				if myDistance <= orphanRange then
					local orphanArea = Terror.GetLastKnownArea( orphan )
					for j, them in ipairs( view.friends ) do
						if i ~= j then
							local distance = S.AreaTravelDistance( Terror.GetLastKnownArea( them ), orphanArea )
							if distance and distance <= MAX_ORPHAN_TRAVEL and distance + Character( them ) < myDistance then
								return
							end
						end
					end
					view.orphan, orphanRange = orphan, myDistance
				end
			end
		end
	end
end

local function NewView( bot )
	return setmetatable( { me = bot, vis = setmetatable( {}, { __mode = "k" } ), paths = setmetatable( {}, { __mode = "k" } ),
		orphanTimer = 0, teamFiringUntil = 0, friends = {}, friendRange = {}, friendTo = {} }, View )
end

local function UpdateView( view, survivors, now )
	local me = view.me
	view.down, view.downHuman, view.mostInjured, view.mostInjuredHuman = nil, nil, nil, nil
	local downHealth, downHumanHealth, injuredHealth, injuredHumanHealth = math.huge, math.huge, 200, 200
	view.closest, view.closeRange, view.closestHuman, view.closeHumanRange = nil, math.huge, nil, math.huge
	view.closestInCombat, view.closeInCombatRange, view.closestVisible, view.closestVisibleRange = nil, math.huge, nil, math.huge
	view.farthest, view.farRange = nil, -1
	view.leader, view.leaderHuman, view.leaderBot, view.rearGuard, view.rearGuardHuman = nil, nil, nil, nil, nil
	view.closestAheadOfMe, view.closestBehindMe = nil, nil
	view.tongueVictim, view.pounceVictim, view.pummelVictim, view.jockeyVictim = nil, nil, nil, nil
	view.meleeCount, view.coverageCount = 0, 0
	view.friends, view.friendRange, view.friendTo = {}, {}, {}
	local leaderHumanFlow, leaderBotFlow, rearFlow, rearHumanFlow = -1, -1, math.huge, math.huge
	local aheadFlow, behindFlow = math.huge, math.huge
	local myFlow = S.GetFlow( me )
	local myPos = me:GetPos()
	local neighbor = neighborRange:GetFloat()
	local allBots = true
	for _, survivor in ipairs( survivors ) do
		local pin = S.GetPinned and S.GetPinned( survivor )
		if IsValid( pin ) then
			local kind = S.GetPins()[ survivor ] and S.GetPins()[ survivor ].kind
			if kind == "tongue" or kind == "choke" then view.tongueVictim = survivor
			elseif kind == "pounce" then view.pounceVictim = survivor
			elseif kind == "pummel" then view.pummelVictim = survivor
			elseif kind == "jockey" then view.jockeyVictim = survivor end
		end
		if Terror.GetTimeSinceWeaponFired( survivor ) < engine.TickInterval() + UPDATE_INTERVAL then
			view.teamFiringUntil = now + 3
		end
		local incap = Terror.IsIncapacitated( survivor )
		local health = survivor:Health() + S.GetTempHealth( survivor )
		local isHuman = not survivor:IsBot()
		local reachable
		if not incap and health < injuredHealth then
			reachable = S.IsBotReachable( me, survivor )
			if reachable then view.mostInjured, injuredHealth = survivor, health end
		end
		if not incap and isHuman and health < injuredHumanHealth then
			if reachable == nil then reachable = S.IsBotReachable( me, survivor ) end
			if reachable then view.mostInjuredHuman, injuredHumanHealth = survivor, health end
		end
		local rawFlow = S.GetFlow( survivor )
		local flow = ( S.CampaignFlow and rawFlow <= 0 and 1 or rawFlow ) + Character( survivor )
		if not isHuman then
			if flow > leaderBotFlow then view.leaderBot, leaderBotFlow = survivor, flow end
		elseif flow > leaderHumanFlow or not view.leaderHuman then
			view.leaderHuman, leaderHumanFlow = survivor, flow
		end
		if rawFlow < rearFlow then
			view.rearGuard, rearFlow = survivor, rawFlow
			if isHuman then view.rearGuardHuman, rearHumanFlow = survivor, rawFlow end
		end
		if rawFlow > myFlow then
			if rawFlow < aheadFlow then view.closestAheadOfMe, aheadFlow = survivor, rawFlow end
		elseif rawFlow < behindFlow then
			view.closestBehindMe, behindFlow = survivor, rawFlow
		end
		for _, weapon in ipairs( survivor.GetWeapons and survivor:GetWeapons() or {} ) do
			if weapon.L4DMelee then view.meleeCount = view.meleeCount + 1 break end
		end
		if survivor ~= me then
			if isHuman then allBots = false end
			if incap and S.IsDowned( survivor ) and not S.IsPatient( survivor ) then
				if reachable == nil then reachable = S.IsBotReachable( me, survivor ) end
				if reachable then
					local effective = ( now - S.LastHurt( survivor ) < 3 and 0.1 or 1 ) * survivor:Health()
					if effective < downHealth then view.down, downHealth = survivor, effective end
					if isHuman and effective < downHumanHealth then view.downHuman, downHumanHealth = survivor, effective end
				end
			end
			local to = survivor:GetPos() - myPos
			local range = to:Length()
			to:Normalize()
			if range < view.closeRange then view.closest, view.closeRange = survivor, range end
			if isHuman and range < view.closeHumanRange then view.closestHuman, view.closeHumanRange = survivor, range end
			if range < view.closeInCombatRange and ( Terror.GetTimeSinceWeaponFired( survivor ) < 2 or now - S.LastHurt( survivor ) < 2 ) then
				view.closestInCombat, view.closeInCombatRange = survivor, range
			end
			local visible = LOS( me, survivor )
			if visible then view.vis[ survivor ] = now end
			if visible and range < view.closestVisibleRange then view.closestVisible, view.closestVisibleRange = survivor, range end
			if visible and range < neighbor then view.coverageCount = view.coverageCount + 1 end
			if range > view.farRange then view.farthest, view.farRange = survivor, range end
			view.friends[ #view.friends + 1 ] = survivor
			view.friendRange[ survivor ] = range
			view.friendTo[ survivor ] = to
		end
	end
	view.allBots = allBots
	if view.leaderHuman then
		view.leader = ( view.leaderBot and leaderHumanFlow < leaderBotFlow ) and view.leaderBot or view.leaderHuman
	else
		view.leader = view.leaderBot or me
	end
	FindOrphan( view, now )
	if debugBuddy:GetBool() and IsValid( view.orphan ) then
		debugoverlay.Line( me:EyePos(), view.orphan:EyePos(), UPDATE_INTERVAL + 0.05, Color( 255, 255, 0 ), true )
		debugoverlay.Text( view.orphan:EyePos() + Vector( 0, 0, 12 ), "orphan covered by " .. me:Nick(), UPDATE_INTERVAL + 0.05 )
	end
end

-- survivors this team situation considers (alive, on the survivor team, on the nav mesh)
function S.GetTeamSurvivors()
	local list = {}
	for _, ply in ipairs( player.GetAll() ) do
		if S.IsAlly( ply ) and Terror.GetLastKnownArea( ply ) then list[ #list + 1 ] = ply end
	end
	return list
end

function S.UpdateTeamSituation( now )
	now = now or CurTime()
	if now < nextUpdate then return end
	nextUpdate = now + UPDATE_INTERVAL
	local survivors = S.GetTeamSurvivors()
	local humans = {}
	local neighborSq = neighborRange:GetFloat() ^ 2
	for _, ply in ipairs( survivors ) do
		local t = Track( ply )
		if not ply:IsBot() then humans[ #humans + 1 ] = ply end
		if S.IsStill( ply ) then t.still = t.still or now else t.still = nil end
		if S.IsRunning( ply ) then t.running = t.running or now else t.running = nil end
		-- CTerrorPlayer::UpdateOrphanStatus (VisibleSurvivorScan)
		if now - t.lastCheck >= ORPHAN_CHECK_INTERVAL then
			t.lastCheck = now
			for _, other in ipairs( survivors ) do
				if other ~= ply and other:GetPos():DistToSqr( ply:GetPos() ) < neighborSq and LOS( ply, other ) then
					t.accompanied = now
					break
				end
			end
		end
	end
	UpdateFlowHeading( now, humans )
	S.TeamPipeBombs = ents.FindByClass( "l4d2_pipe_bomb_projectile" )
	for _, bot in ipairs( player.GetBots() ) do
		if bot.L4DSurvivorBot and S.IsAlly( bot ) then
			local view = views[ bot ] or NewView( bot )
			views[ bot ] = view
			UpdateView( view, survivors, now )
		end
	end
end

function S.GetTeamSituation( bot )
	return views[ bot ]
end

function S.ResetTeamSituation( bot )
	if bot then views[ bot ] = nil else views = setmetatable( {}, { __mode = "k" } ) end
	nextUpdate = 0
end

