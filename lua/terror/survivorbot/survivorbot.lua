local S = Terror.Survivor
local cast = CreateConVar( "l4d_survivorbot_set", "2", FCVAR_ARCHIVE, "SurvivorBot cast: 1 = L4D1, 2 = L4D2", 1, 2 )
local quota = CreateConVar( "l4d_survivorbot_quota", "0", FCVAR_ARCHIVE, "SurvivorBot autofill: 0 = off, 1-4 = selected cast, 5-8 = both casts", 0, 8 )
local aiDisabled = GetConVar( "ai_disabled" )
local ignorePlayers = GetConVar( "ai_ignoreplayers" )
local VIS_RANGE = 1500
local TANK_RETREAT_RANGE = 500
local SCAN_INTERVAL = 0.15
local UP = Vector( 0, 0, 18 )
local DOWN = Vector( 0, 0, 48 )
local reactionNormal = CreateConVar( "sb_friend_immobilized_reaction_time_normal", "2", FCVAR_ARCHIVE )
local reactionHard = CreateConVar( "sb_friend_immobilized_reaction_time_hard", "1", FCVAR_ARCHIVE )
local reactionExpert = CreateConVar( "sb_friend_immobilized_reaction_time_expert", "0.5", FCVAR_ARCHIVE )
local closeThreat = CreateConVar( "sb_close_threat_range", "200", FCVAR_ARCHIVE )
local useMountedGuns = CreateConVar( "sb_use_mounted_guns", "1", FCVAR_ARCHIVE, "SurvivorBots man nearby miniguns and .50 cals" )
local tempHealthFactor = CreateConVar( "sb_temp_health_consider_factor", "0.5", FCVAR_ARCHIVE, "Temporary health is multiplied by this when SurvivorBots consider who needs healing" )
local toughnessBuffer = CreateConVar( "sb_toughness_buffer", "15", FCVAR_ARCHIVE, "How much more SurvivorBots must be hurt to conider themselves equally valid as a healing target" )
local WITCH_AVOID_RANGE = 300
local WITCH_WARN_RANGE = 750
local RESCUE_RANGE = 1500
local MOUNT_SEARCH_RANGE = 250
local MOUNT_LEASH = 700

local function RescueReaction()
	local versus = S.BotVersusReaction and S.BotVersusReaction()
	if versus then return versus end
	local difficulty = Terror.GetDifficulty and Terror.GetDifficulty() or "Normal"
	if difficulty == "Impossible" then return reactionExpert:GetFloat() end
	if difficulty == "Hard" then return reactionHard:GetFloat() end
	return reactionNormal:GetFloat()
end

local function Report( ply, message )
	message = "[L4D SurvivorBot] " .. message
	if IsValid( ply ) then ply:ChatPrint( message ) else MsgN( message ) end
end

local function ClearShot( bot, target, pos )
	local tr = util.TraceLine( { start = bot:GetShootPos(), endpos = pos, filter = bot, mask = MASK_SHOT } )
	return not tr.Hit or tr.Entity == target
end

local function UpdatePerception( bot, state, now )
	local near, far, tank, special, specialEntity, witch
	local visible = {}
	local bestDot, farDist, tankDist, specialDist, witchDist = -1, VIS_RANGE ^ 2, VIS_RANGE ^ 2, VIS_RANGE ^ 2, WITCH_WARN_RANGE ^ 2
	local eye, aim = bot:GetShootPos(), bot:GetAimVector()
	local threatRange = closeThreat:GetFloat()
	local considered, threats = {}, {}
	local function Consider( ent, isTank, specialClass )
		if considered[ ent ] then return end
		considered[ ent ] = true
		if not Terror.IsAlive( ent ) or ent.m_isDying or ent.m_tankDying or ent.m_tankStasis or ent:IsFlagSet( FL_NOTARGET ) then return end
		local center = ent:WorldSpaceCenter()
		local offset = center - eye
		local distance = offset:LengthSqr()
		if distance > VIS_RANGE ^ 2 then return end
		-- SurvivorBots never shoot a calm Witch; they note it and give it room
		if S.IsWitch( ent ) and not S.IsWitchAngry( ent ) then
			if distance < witchDist and ClearShot( bot, ent, center ) then
				witch, witchDist = ent, distance
				visible.Witch = true
			end
			return
		end
		local dot = offset:GetNormalized():Dot( aim )
		local seen = ( dot >= 0 or distance <= 150 ^ 2 ) and ClearShot( bot, ent, center )
		if S.BotNotice then
			-- extension: vision field, attention delay, vomit blindness and hearing (survivorcombat.lua)
			seen = S.BotNotice( bot, state, ent, distance, dot, seen, now, isTank, specialClass )
		end
		if not seen then return end
		threats[ #threats + 1 ] = { ent = ent, distance = distance, dot = dot, tank = isTank, class = specialClass }
		visible[ isTank and "Tank" or specialClass or "Normal" ] = true

		if isTank and distance < tankDist then
			tank, tankDist = ent, distance
		end
		if specialClass and distance < specialDist then
			special, specialEntity, specialDist = specialClass, ent, distance
		end
		if distance <= threatRange ^ 2 and dot > bestDot then
			near, bestDot = ent, dot
		elseif distance < farDist then
			far, farDist = ent, distance
		end
	end

	for ent in pairs( Terror.Music and Terror.Music.Witches or {} ) do
		if IsValid( ent ) then Consider( ent, false, "Witch" ) end
	end
	for _, ent in ipairs( Terror.InfectedList ) do Consider( ent, false ) end
	for _, ent in ipairs( Terror.BossList ) do Consider( ent, true ) end
	local canTargetPlayers = not ignorePlayers or not ignorePlayers:GetBool()
	for ent, class in pairs( Terror.Music and Terror.Music.Specials or {} ) do
		if IsValid( ent ) and ( not ent:IsPlayer() or canTargetPlayers ) then Consider( ent, false, class ) end
	end

	local leader, fallback
	local leaderDist = math.huge
	for _, ply in ipairs( player.GetAll() ) do
		if ply ~= bot then
			if Terror.IsInfectedTeam( ply ) then
				if canTargetPlayers then Consider( ply, Terror.Tank.IsTank( ply ), Terror.Music and Terror.Music.Specials[ ply ] ) end
			elseif S.IsAlly( ply ) and not Terror.IsIncapacitated( ply ) then
				if not ply:IsBot() then
					local d = bot:GetPos():DistToSqr( ply:GetPos() )
					if d < leaderDist then leader, leaderDist = ply, d end
				elseif ply.L4DSurvivorBot and ply:EntIndex() < bot:EntIndex()
					and ( not fallback or ply:EntIndex() < fallback:EntIndex() ) then
					fallback = ply
				end
			end
		end
	end

	local target = near or ( tankDist < TANK_RETREAT_RANGE ^ 2 and tank ) or far
	state.threats = threats
	if S.BotChooseTarget then target = S.BotChooseTarget( bot, state, threats, target, now ) end

	-- SurvivorBot::UpdateImmobilizedFriend: after the reaction time, the pinning attacker becomes the priority target
	local rescue, rescueDist
	local reaction = RescueReaction()
	for victim, pin in pairs( S.GetPins() ) do
		if victim ~= bot and IsValid( victim ) and S.GetPinned( victim ) and now - pin.start >= reaction then
			local d = bot:GetPos():DistToSqr( victim:GetPos() )
			if d < RESCUE_RANGE ^ 2 and ( not rescueDist or d < rescueDist ) then
				rescue, rescueDist = { victim = victim, attacker = pin.attacker, kind = pin.kind }, d
			end
		end
	end
	state.rescue = rescue
	if rescue and Terror.IsAlive( rescue.attacker ) then
		local center = rescue.attacker:WorldSpaceCenter()
		if ClearShot( bot, rescue.attacker, center ) and not ( S.BotDontShoot and S.BotDontShoot( bot ) ) then target = rescue.attacker end
	end
	state.witch = witch
	if witch and S.WarnWitch then S.WarnWitch( bot, witch ) end

	if target ~= state.target then state.fireAt = now + math.Rand( 0.2, 0.3 ) end
	state.target, state.tank, state.leader, state.visibleClasses = target, tank, leader or fallback, visible
	if target then state.combatUntil, state.lastCombat = now + 4, now end
	local combat = now < ( state.combatUntil or 0 )
	if combat ~= state.combat then
		state.combat = combat
		bot:SetNW2Bool( "L4DSurvivorCombat", combat )
	end
	if S.WarnSpecial then
		if tank then S.WarnSpecial( bot, tank, "Tank" )
		elseif special then S.WarnSpecial( bot, specialEntity, special ) end
	end
end

local function CanWalkTo( bot, pos )
	local origin = bot:GetPos()
	local mins, maxs = bot:GetHull()
	local tr = util.TraceHull( { start = origin + UP, endpos = pos + UP, mins = mins, maxs = maxs, mask = MASK_PLAYERSOLID, filter = bot } )
	if tr.Hit and not S.IsDoor( tr.Entity ) then return false end

	local delta = pos - origin
	local samples = math.max( 1, math.ceil( delta:Length2D() / 24 ) )
	for i = 1, samples do
		local sample = origin + delta * ( i / samples )
		local floor = util.TraceLine( { start = sample + UP, endpos = sample - DOWN, mask = MASK_PLAYERSOLID, filter = bot } )
		if not floor.Hit or floor.HitNormal.z < 0.7 then return false end
	end
	return true
end

local function Retreat( bot, threat )
	local origin = bot:GetPos()
	local away = origin - ( isvector( threat ) and threat or threat:GetPos() )
	away.z = 0
	local yaw = away:Angle().y
	for _, offset in ipairs( { 0, 45, -45, 90, -90 } ) do
		local dir = Angle( 0, yaw + offset, 0 ):Forward()
		if CanWalkTo( bot, origin + dir * 72 ) then return dir end
	end
end

local function Follow( bot, state, now, leader, stopDistance )
	local goal, center, entity
	if isvector( leader ) then
		goal, center = leader, leader + Vector( 0, 0, 16 )
	else
		if not IsValid( leader ) then return end
		if leader:IsPlayer() and not leader:Alive() then return end
		goal, center, entity = leader:GetPos(), leader:WorldSpaceCenter(), leader
	end
	local origin = bot:GetPos()
	local delta = goal - origin
	if bot:GetShootPos():DistToSqr( center ) <= stopDistance ^ 2 and ClearShot( bot, entity, center ) then
		state.path, state.following = nil, nil
		return
	end

	if leader ~= state.following then
		state.path, state.nextPath, state.following = nil, 0, leader
	end
	local onLadder = bot:GetMoveType() == MOVETYPE_LADDER
	if now >= ( state.nextPath or 0 ) and ( not onLadder or not state.path ) then
		state.nextPath = now + 1
		state.path = Terror.Tank.ComputeNavPath( origin, goal, 42, 80 )
		state.point = 1
	end
	if not state.path then
		if delta:Length2DSqr() == 0 or math.abs( delta.z ) > 18 then return end
		local dir = Vector( delta.x, delta.y, 0 ):GetNormalized()
		local advance = math.min( 72, math.max( 12, delta:Length2D() - stopDistance * 0.5 ) )
		if CanWalkTo( bot, origin + dir * advance ) then return dir end
		return
	end

	while state.point <= #state.path do
		local point = state.path[ state.point ]
		local lateral = Vector( point.pos.x - origin.x, point.pos.y - origin.y, 0 )
		if point.ladder and IsValid( point.ladder ) then
			local exit = point.up and point.ladder:GetTop() or point.ladder:GetBottom()
			if ( point.up and origin.z < exit.z - 6 ) or ( not point.up and origin.z > exit.z + 6 ) then
				if onLadder or lateral:Length2DSqr() < 36 ^ 2 then
					local normal = point.ladder:GetNormal()
					local dir = point.up and -normal or normal
					return dir, false, Angle( point.up and -60 or 70, dir:Angle().y, 0 )
				end
				return lateral
			end
		elseif lateral:Length2DSqr() > 24 ^ 2 or point.pos.z - origin.z > 18 then
			if lateral:Length2DSqr() < 8 ^ 2 and point.dir then lateral = point.dir end
			return lateral, point.climb and point.pos.z - origin.z > 18 and bot:IsOnGround()
		end
		state.point = state.point + 1
	end
end

local function IsRetreating( bot, state )
	return Terror.IsAlive( state.tank ) and bot:GetPos():DistToSqr( state.tank:GetPos() ) < TANK_RETREAT_RANGE ^ 2
		and bot:GetMoveType() ~= MOVETYPE_LADDER
end

local function IsOwned( ply, class )
	return IsValid( ply:GetWeapon( class ) )
end

local function IsPinned( ply )
	return S.GetPinned ~= nil and IsValid( S.GetPinned( ply ) )
end

local function MountedGun( bot )
	return S.GetMountedGun and S.GetMountedGun( bot ) or nil
end

-- where the bot must stand/look to perform an assist: a corpse for the defibrillator, otherwise the patient
local function AssistPoint( assist )
	if assist.kind == "defib" then
		local corpse = S.Corpses[ assist.target ]
		return corpse and corpse.pos + Vector( 0, 0, 8 )
	end
	return IsValid( assist.target ) and assist.target:WorldSpaceCenter() or nil
end

local function AssistRange( assist )
	if assist.kind == "defib" then return 80 end
	return assist.kind == "revive" and math.min( S.ReviveRange, S.BotReviveRange and S.BotReviveRange() or S.ReviveRange ) or S.HealRange
end

local function TankInPlay()
	for _, boss in ipairs( Terror.BossList ) do
		if Terror.IsAlive( boss ) then return true end
	end
	return false
end

-- CDirectorTacticalServices::GetSurvivorAbleToReachEntityFirst (straight-line distance; ties broken by character)
local function Guardian( patient, has )
	local best, bestDist
	for _, other in ipairs( player.GetAll() ) do
		if other ~= patient and S.IsAlly( other ) and has( other ) and not Terror.IsIncapacitated( other ) and not IsPinned( other ) then
			local state = other.L4DSurvivorBot
			local d = other:GetPos():Distance( patient:GetPos() ) + ( state and state.index or 0 )
			if not bestDist or d < bestDist then best, bestDist = other, d end
		end
	end
	return best, bestDist
end

local function HasKit( ply ) return IsOwned( ply, S.Kit ) end
local function HasBeltItem( ply ) return IsOwned( ply, S.Pills ) or IsOwned( ply, S.Adrenaline ) end

-- SurvivorTeamSituation m_mostInjuredHuman / m_mostInjured as picked by SurvivorBot::UseHealingItems
local function HealingPatient( bot, now )
	local factor = tempHealthFactor:GetFloat()
	local human, humanHealth, injured, injuredHealth
	for _, other in ipairs( player.GetAll() ) do
		if S.IsAlly( other ) and not Terror.IsIncapacitated( other ) then
			local health = other:Health() + S.GetTempHealth( other ) * factor
			if not other:IsBot() and ( not humanHealth or health < humanHealth ) then human, humanHealth = other, health end
			if not injuredHealth or health < injuredHealth then injured, injuredHealth = other, health end
		end
	end
	if injured == bot then injured = nil end
	local patient, health = human, humanHealth
	if not patient or ( injured and patient:GetNW2Int( "L4DSurvivorRevives", 0 ) < 2 and injuredHealth < humanHealth ) then
		patient, health = injured, injuredHealth
	end
	if not patient or patient == bot or S.IsPatient( patient ) or S.GetAction( patient ) then return end
	if patient:GetNW2Bool( "L4DSurvivorCombat", false ) or patient:GetMoveType() == MOVETYPE_LADDER
		or patient:GetNW2Float( "L4DSurvivorAdrenaline", 0 ) > now then return end
	return patient, health
end

local function PlanAssist( bot, state, now )
	if S.GetAction( bot ) then return end
	local assist = state.assist
	if IsRetreating( bot, state ) or Terror.IsIncapacitated( bot ) or S.IsPatient( bot ) or IsPinned( bot ) or MountedGun( bot ) then
		state.assist = nil
		return
	end
	-- a bot elected heroic (CTerrorPlayer::ElectHeroicSurvivorBot) ignores recent damage to rescue
	local safe = now - S.LastHurt( bot ) >= 3 or ( S.IsBeingHeroic ~= nil and S.IsBeingHeroic( bot ) )
	local safeToRevive = safe and not ( IsValid( state.target ) and bot:GetPos():DistToSqr( state.target:GetPos() ) <= 150 ^ 2 )
	local kit = IsOwned( bot, S.Kit ) and S.Kit
	local defib = S.Defibrillator and IsOwned( bot, S.Defibrillator ) and S.Defibrillator
	local pills = ( IsOwned( bot, S.Pills ) and S.Pills ) or ( IsOwned( bot, S.Adrenaline ) and S.Adrenaline )
	local apparent = bot:Health() + S.GetTempHealth( bot ) * tempHealthFactor:GetFloat()
	-- SurvivorBot::UseHealingItems: no kits while a Tank is in play, near a checkpoint or in combat
	local kitAllowed = not TankInPlay() and not state.combat and not ( S.BotIsNearCheckpoint and S.BotIsNearCheckpoint( bot ) )
	if assist then
		local patient = assist.target
		if now >= assist.expires then
			state.retryAssist = now + 2
		elseif assist.kind == "defib" then
			if defib and safeToRevive and not state.rescue and IsValid( patient ) and not patient:Alive() and S.Corpses[ patient ] then return end
		elseif S.IsAlly( patient ) and not S.IsPatient( patient ) and not S.GetAction( patient )
			and ( ( assist.kind == "revive" and S.IsDowned( patient ) and safeToRevive )
			or ( assist.weapon and IsOwned( bot, assist.weapon ) and not Terror.IsIncapacitated( patient )
				and ( ( patient == bot and assist.weapon ~= S.Kit )
				or ( safe and not state.target and ( patient == bot or ( S.GetTotalHealth( patient ) < 70
					and now - S.LastHurt( patient ) >= 3 and not IsPinned( patient ) ) ) ) ) ) ) then
			return
		end
		state.assist = nil
	end
	if now < ( state.retryAssist or 0 ) then return end

	local function Set( kind, target, weapon )
		state.assist = { kind = kind, target = target, weapon = weapon, expires = now + ( kind == "defib" and 15 or 10 ) }
		if S.Speak and kind == "revive" then
			S.Speak( bot, "SurvivorBotMovingToReviveFriend", S.SpeechSubject( target ) )
		end
	end
	if state.rescue then return end

	if safeToRevive then
		local down, downScore
		local claimed = {}
		for _, other in ipairs( player.GetBots() ) do
			local plan = other.L4DSurvivorBot and other.L4DSurvivorBot.assist
			if other ~= bot and other:Alive() and plan then claimed[ plan.target ] = true end
		end
		for _, other in ipairs( player.GetAll() ) do
			if other ~= bot and not claimed[ other ] and S.IsAlly( other ) and not S.IsPatient( other ) and not S.GetAction( other ) then
				local distance = bot:GetPos():DistToSqr( other:GetPos() )
				-- SurvivorBot::SaveFriendsInImmediateTrouble: downed humans first (unless a Tank is in play); bots once safe or bleeding out
				if distance <= 1000 ^ 2 and S.IsDowned( other ) and ( now - S.LastHurt( other ) > 1.5 or other:Health() < 150
					or ( not other:IsBot() and not TankInPlay() ) ) then
					local score = distance + ( other:IsBot() and 1000 ^ 2 or 0 )
					if not downScore or score < downScore then down, downScore = other, score end
				end
			end
		end
		if down then return Set( "revive", down ) end
		-- SurvivorBot::UseHealingItems: heal the patient only if this bot is the nearest holder of the item (within 1000)
		local patient, health = HealingPatient( bot, now )
		if patient and not state.target and not claimed[ patient ] and now - S.LastHurt( patient ) >= 3
			and health < 60 and health < apparent + toughnessBuffer:GetFloat() then
			if health < 40 and kit and kitAllowed then
				local guardian, travel = Guardian( patient, HasKit )
				local active = patient:GetActiveWeapon()
				local holdingKit = not patient:IsBot() and IsValid( active ) and active:GetClass() == S.Kit
				if guardian == bot and travel < 1000 and not holdingKit then return Set( "item", patient, kit ) end
			end
			if pills and not HasBeltItem( patient ) then
				local guardian, travel = Guardian( patient, HasBeltItem )
				if guardian == bot and travel < 1000 then return Set( "item", patient, pills ) end
			end
		end
		-- SurvivorBot: a bot holding a defibrillator brings a dead friend back when the area is clear
		if defib and not state.target then
			local claimedCorpse
			for _, other in ipairs( player.GetBots() ) do
				local plan = other ~= bot and other.L4DSurvivorBot and other.L4DSurvivorBot.assist
				if plan and plan.kind == "defib" then claimedCorpse = claimedCorpse or {}; claimedCorpse[ plan.target ] = true end
			end
			local corpse = S.FindCorpse( bot, 1000, true )
			if corpse and not ( claimedCorpse and claimedCorpse[ corpse ] ) then return Set( "defib", corpse, defib ) end
		end
	end
	if kit and kitAllowed and safe and not state.target and apparent < 40 then
		-- SurvivorBot::UseHealingItems: don't stop to heal alone when the nearest teammate is more than 400 units away
		local nearest
		for _, other in ipairs( player.GetAll() ) do
			if other ~= bot and S.IsAlly( other ) then
				local d = other:GetPos():DistToSqr( bot:GetPos() )
				if not nearest or d < nearest then nearest = d end
			end
		end
		if not nearest or nearest <= 400 ^ 2 then return Set( "item", bot, kit ) end
	end
	if pills and S.GetTotalHealth( bot ) < 60 and ( pills ~= S.Adrenaline or now - S.LastHurt( bot ) > 2 ) then
		return Set( "item", bot, pills )
	end
end

local function Hazard( bot )
	if not S.IsInHazard then return end
	local fire, flamePos = S.IsInHazard( bot:GetPos(), 48 )
	return fire and flamePos
end

-- SurvivorBot::UseMountedGun: man a free minigun / .50 cal covering the threat, stay on it while it is useful
local function PlanMount( bot, state, now )
	local gun = MountedGun( bot )
	local leader = IsValid( state.leader ) and state.leader
	local target = Terror.IsAlive( state.target ) and state.target
	if gun then
		if target and S.InMountedArc( gun, target:WorldSpaceCenter() ) then state.mountTargetAt = now end
		-- L4D1 'The Passing' helpers stay on their gun (L4D1SurvivorMinigunAttack, survivorcampaign.lua)
		local passing = bot.L4D1PassingSurvivor
		local idle = not passing and now - ( state.mountTargetAt or now ) > 4
		local strayed = not passing and leader and leader:GetPos():DistToSqr( gun:GetPos() ) > MOUNT_LEASH ^ 2
		if idle or strayed or IsRetreating( bot, state ) or state.rescue or state.assist or Hazard( bot ) or not useMountedGuns:GetBool() then
			state.mountGoal, bot.L4DMountFire = nil, nil
			if gun.Dismount then gun:Dismount() end
		end
		return
	end
	state.mountGoal = nil
	if not useMountedGuns:GetBool() or not target or not S.FindMountedGun or state.rescue or state.assist
		or IsRetreating( bot, state ) or Terror.IsIncapacitated( bot ) or now < ( state.retryMount or 0 ) then return end
	-- SurvivorApproachMinigun: give up when injured or a threat is immediately dangerous
	if now - S.LastHurt( bot ) < 1 or bot:GetPos():DistToSqr( target:GetPos() ) < 150 ^ 2 then return end
	local candidate = S.FindMountedGun( bot, MOUNT_SEARCH_RANGE )
	if not candidate or not S.InMountedArc( candidate, target:WorldSpaceCenter() ) then return end
	if leader and leader:GetPos():DistToSqr( candidate:GetPos() ) > MOUNT_LEASH ^ 2 then return end
	for _, other in ipairs( player.GetBots() ) do
		local plan = other ~= bot and other.L4DSurvivorBot
		if plan and plan.mountGoal == candidate then return end
	end
	state.mountGoal = candidate
	if bot:GetPos():DistToSqr( candidate:StandPosition() ) <= 40 ^ 2 or bot:GetPos():DistToSqr( candidate:GetPos() ) <= 64 ^ 2 then
		if candidate:Mount( bot ) then
			state.mountGoal, state.mountTargetAt, state.path = nil, now, nil
		else
			state.mountGoal, state.retryMount = nil, now + 5
		end
	end
end

local function GetMovement( bot, state, now )
	if Terror.IsIncapacitated( bot ) or S.GetAction( bot ) or S.IsPatient( bot ) or IsPinned( bot ) or MountedGun( bot ) then return end
	local fire = Hazard( bot )
	if fire then return Retreat( bot, fire ) end
	if IsRetreating( bot, state ) then return Retreat( bot, state.tank ) end
	-- extension behaviours (ledge rescue, acid escape, ladder ambush, campaign...) outrank everything but escaping
	local behavior = state.behavior
	if behavior and behavior.Move then return behavior.Move( bot, state, now ) end
	local rescue = state.rescue
	if rescue and IsValid( rescue.victim ) then
		local attacker = rescue.attacker
		-- close in on the attacker to shove it off; a Smoker is shot from range, so go to its victim only when it is hidden
		if rescue.kind == "pounce" or rescue.kind == "jockey" or rescue.kind == "pummel" or state.target ~= attacker then
			return Follow( bot, state, now, IsValid( attacker ) and rescue.kind ~= "tongue" and rescue.kind ~= "choke" and attacker or rescue.victim, 60 )
		end
	end
	local assist = state.assist
	if assist then
		if assist.target == bot then return end
		local point = AssistPoint( assist )
		if not point then return end
		if assist.kind == "defib" then return Follow( bot, state, now, point - Vector( 0, 0, 8 ), AssistRange( assist ) * 0.8 ) end
		return Follow( bot, state, now, assist.target, AssistRange( assist ) * 0.8 )
	end
	if IsValid( state.mountGoal ) then return Follow( bot, state, now, state.mountGoal:StandPosition(), 24 ) end
	if state.scavenge then return Follow( bot, state, now, state.scavenge.target, 50 ) end
	-- give a calm Witch a wide berth
	if IsValid( state.witch ) and bot:GetPos():DistToSqr( state.witch:GetPos() ) < WITCH_AVOID_RANGE ^ 2 then
		local leader = state.leader
		if not IsValid( leader ) or leader:GetPos():DistToSqr( state.witch:GetPos() ) > bot:GetPos():DistToSqr( state.witch:GetPos() ) then
			return Retreat( bot, state.witch )
		end
	end
	if S.BotLegs then return S.BotLegs( bot, state, now ) end
	return Follow( bot, state, now, state.leader, 200 + 10 * ( state.index - 1 ) )
end

S.BotClearShot, S.BotCanWalkTo, S.BotRetreat, S.BotFollow = ClearShot, CanWalkTo, Retreat, Follow
S.BotIsRetreating, S.BotHazard, S.BotIsPinned, S.BotMountedGun = IsRetreating, Hazard, IsPinned, MountedGun
S.BotRescueReaction, S.BotTankInPlay = RescueReaction, TankInPlay

-- extension behaviours: { name, priority, Update( bot, state, now ) -> bool, Move, View, Buttons, Stop }
S.BotBehaviors = S.BotBehaviors or {}
function S.RegisterBotBehavior( behavior )
	for i, existing in ipairs( S.BotBehaviors ) do
		if existing.name == behavior.name then table.remove( S.BotBehaviors, i ) break end
	end
	S.BotBehaviors[ #S.BotBehaviors + 1 ] = behavior
	table.sort( S.BotBehaviors, function( a, b ) return ( a.priority or 0 ) > ( b.priority or 0 ) end )
end

local function UpdateBehavior( bot, state, now )
	local chosen
	if not Terror.IsIncapacitated( bot ) and not IsPinned( bot ) and not MountedGun( bot ) then
		for _, behavior in ipairs( S.BotBehaviors ) do
			local ok, active = pcall( behavior.Update, bot, state, now )
			if not ok then ErrorNoHalt( "[L4D SurvivorBot] behaviour " .. tostring( behavior.name ) .. ": " .. tostring( active ) .. "\n" )
			elseif active then chosen = behavior break end
		end
	end
	if state.behavior ~= chosen then
		if state.behavior and state.behavior.Stop then state.behavior.Stop( bot, state, now ) end
		state.behavior = chosen
	end
end

local function SelectWeapon( bot, state, weapon, now )
	if MountedGun( bot ) then return false end
	if bot:GetActiveWeapon() == weapon then return true end
	if now >= ( state.nextSwitch or 0 ) then
		state.nextSwitch = now + 0.5
		bot:SelectWeapon( weapon:GetClass() )
	end
end

local function FindMelee( bot )
	for _, weapon in ipairs( bot:GetWeapons() ) do
		if weapon.L4DMelee then return weapon end
	end
end

local function ChooseGun( bot )
	local weapon, bestScore
	local down = Terror.IsIncapacitated( bot )
	local active = bot:GetActiveWeapon()
	for _, candidate in ipairs( bot:GetWeapons() ) do
		local def = S.Firearms[ candidate:GetClass() ]
		if def and ( not down or def.sidearm ) then
			local ammoType = candidate:GetPrimaryAmmoType()
			if def.sidearm or candidate:Clip1() > 0 or ( ammoType ~= -1 and bot:GetAmmoCount( ammoType ) > 0 ) then
				local score = ( def.sidearm and 0 or 10 ) + def.tier + ( candidate == active and 0.25 or 0 )
				if not bestScore or score > bestScore then weapon, bestScore = candidate, score end
			end
		end
	end
	if not weapon and not down then weapon = FindMelee( bot ) end
	return weapon
end

local MELEE_ENGAGE = 80

local function CombatButtons( bot, state, now, view, target )
	local down = Terror.IsIncapacitated( bot )
	local weapon = state.gun
	if down and ( not IsValid( weapon ) or not weapon.L4DSidearm ) then weapon = S.FindSidearm( bot ) end
	local rescue = state.rescue
	local pinAttacker = rescue and rescue.attacker == target
	-- swap to the melee weapon for close Common/Special infected (never a Tank)
	if target and not down and target ~= state.tank and bot:GetShootPos():DistToSqr( target:WorldSpaceCenter() ) <= MELEE_ENGAGE ^ 2 then
		local melee = FindMelee( bot )
		if melee then weapon = melee end
	end
	if not IsValid( weapon ) or not SelectWeapon( bot, state, weapon, now ) then return 0 end
	local isMelee = weapon.L4DMelee == true

	if target and now >= state.fireAt and not ( S.BotDontShoot and S.BotDontShoot( bot ) ) then
		local pos = S.BotAimPoint and S.BotAimPoint( bot, state, target, now ) or target:WorldSpaceCenter()
		local offset = pos - bot:GetShootPos()
		local lineClear
		if S.BotFiringLineClear then lineClear = S.BotFiringLineClear( bot, state, target, pos ) else lineClear = ClearShot( bot, target, pos ) end
		if view:Forward():Dot( offset:GetNormalized() ) > ( isMelee and 0.9 or 0.995 ) and lineClear then
			local shoveable = Terror.IsInfected( target ) or pinAttacker
			if not down and shoveable and offset:LengthSqr() <= 75 ^ 2 and weapon:GetNextSecondaryFire() <= now
				and ( not isMelee or pinAttacker ) and not ( pinAttacker and rescue.kind == "pummel" )
				and not ( S.BotDontBash and S.BotDontBash( bot ) ) then
				return IN_ATTACK2
			end
			if isMelee then
				if offset:LengthSqr() <= MELEE_ENGAGE ^ 2 and weapon:GetNextPrimaryFire() <= now then
					state.lastFire = now
					return IN_ATTACK
				end
				return 0
			end
			local def = S.Firearms[ weapon:GetClass() ]
			if def and weapon:Clip1() > 0 and weapon:GetNextPrimaryFire() <= now and offset:LengthSqr() <= def.range ^ 2
				and ( def.automatic or not state.attackHeld ) then
				state.lastFire = now
				return IN_ATTACK
			end
		end
	end
	if isMelee or weapon:GetMaxClip1() <= 0 then return 0 end
	if weapon:Clip1() <= 0 or ( not target and weapon:Clip1() < weapon:GetMaxClip1()
		and now - ( state.lastFire or 0 ) >= ( weapon.L4DUsesShells and 1 or 5 ) ) then
		return IN_RELOAD
	end
	return 0
end

-- a mounted bot only aims and fires; the gun reads L4DMountFire
local function MountedButtons( bot, state, gun, view, target )
	local fire = false
	if target then
		local pos = target:WorldSpaceCenter()
		fire = S.InMountedArc( gun, pos ) and view:Forward():Dot( ( pos - bot:GetShootPos() ):GetNormalized() ) > 0.98
			and ClearShot( bot, target, pos )
	end
	bot.L4DMountFire = fire or nil
	return 0
end

local function AssistButtons( bot, state, now, action )
	if action then return action.spec.button end
	local assist = state.assist
	if not assist then return 0 end
	local point = AssistPoint( assist )
	if not point then return 0 end
	local other = assist.target ~= bot
	if other and bot:GetShootPos():DistToSqr( point ) > AssistRange( assist ) ^ 2 then return end
	if assist.kind == "defib" then
		local item = bot:GetWeapon( assist.weapon )
		if IsValid( item ) and SelectWeapon( bot, state, item, now ) and S.TryDefibrillate( bot, item, assist.target ) then
			return IN_ATTACK
		end
		return 0
	end
	if not S.IsAlly( assist.target ) then return 0 end
	if assist.kind == "revive" then
		if S.TryRevive( bot, assist.target ) then return IN_USE end
		return 0
	end
	local item = bot:GetWeapon( assist.weapon )
	if IsValid( item ) and ( not other or S.CanAssist( bot, assist.target, S.HealRange ) )
		and SelectWeapon( bot, state, item, now ) then
		S.UseItem( item, bot, other, other and assist.target or nil )
		return other and IN_ATTACK2 or IN_ATTACK
	end
	return 0
end

hook.Add( "StartCommand", "Terror.SurvivorBot", function( bot, cmd )
	local state = bot.L4DSurvivorBot
	if not state or Terror.IsInfectedTeam( bot ) then return end
	cmd:ClearMovement()
	cmd:ClearButtons()
	if not state.ready or not bot:Alive() or ( aiDisabled and aiDisabled:GetBool() ) then return end

	local now = CurTime()
	if S.UpdateTeamSituation then S.UpdateTeamSituation( now ) end
	if now >= state.nextScan then
		state.nextScan = now + SCAN_INTERVAL
		UpdatePerception( bot, state, now )
		if IsRetreating( bot, state ) or Hazard( bot ) then S.CancelAction( bot ) end
		PlanAssist( bot, state, now )
		PlanMount( bot, state, now )
		if not MountedGun( bot ) and not IsValid( state.mountGoal ) then S.PlanScavenge( bot, state, now ) else state.scavenge = nil end
		UpdateBehavior( bot, state, now )
		state.gun = ChooseGun( bot )
		if S.BotChooseGun then state.gun = S.BotChooseGun( bot, state, state.gun, now ) or state.gun end
		state.move, state.jump, state.ladderView = GetMovement( bot, state, now )
		if S.BotMayMove and not S.BotMayMove( bot, state, now ) then state.move, state.jump = nil, nil end
	end
	if S.UpdateVocalizer then S.UpdateVocalizer( bot, state, now ) end

	local gun = MountedGun( bot )
	local pinned = IsPinned( bot ) or ( S.IsHangingFromLedge ~= nil and S.IsHangingFromLedge( bot ) )
	local action = S.GetAction( bot )
	local assist = not Terror.IsIncapacitated( bot ) and not gun and ( action or state.assist )
	local dir, jump, ladderView = state.move, state.jump, state.ladderView
	if pinned or gun then dir, jump, ladderView = nil, nil, nil end
	local target = not ladderView and Terror.IsAlive( state.target ) and state.target or nil
	local view = ladderView
	local patient = assist and assist.target
	local point = assist and ( action and action.kind ~= "defib" and IsValid( patient ) and patient:WorldSpaceCenter() or AssistPoint( assist ) )
	local assistingInRange = point and ( patient == bot or bot:GetShootPos():DistToSqr( point ) <= AssistRange( assist ) ^ 2 )
	if not view and assistingInRange and patient ~= bot then
		view = ( point - bot:GetShootPos() ):Angle()
	end
	local collecting = not assist and state.scavenge and IsValid( state.scavenge.target )
		and bot:GetPos():DistToSqr( state.scavenge.target:GetPos() ) < 100 ^ 2
	if not view and collecting then view = ( state.scavenge.target:WorldSpaceCenter() - bot:GetShootPos() ):Angle() end
	local behavior = state.behavior
	if not view and behavior and behavior.View then view = behavior.View( bot, state, now ) end
	if not view and target then
		local aimAt = S.BotAimPoint and S.BotAimPoint( bot, state, target, now ) or target:WorldSpaceCenter()
		view = ( aimAt - bot:GetShootPos() ):Angle()
	end
	if not view and dir then view = Angle( 0, dir:Angle().y, 0 ) end
	if not view and S.BotIdleLook then view = S.BotIdleLook( bot, state, now ) end
	view = view or bot:EyeAngles()
	local current = bot:EyeAngles()
	local turn = ( S.BotTurnRate and S.BotTurnRate( bot, state, now ) or ( state.combat and 1000 or 350 ) ) * engine.TickInterval()
	view = Angle( math.ApproachAngle( current.p, math.Clamp( view.p, -89, 89 ), turn ), math.ApproachAngle( current.y, view.y, turn ), 0 )
	cmd:SetViewAngles( view )
	bot:SetEyeAngles( view )

	if dir and not dir:IsZero() and not action and not Terror.IsIncapacitated( bot ) and not S.IsPatient( bot ) then
		local diff = math.rad( math.AngleDifference( dir:Angle().y, view.y ) )
		local speed = bot:GetNW2Float( "L4DSurvivorAdrenaline", 0 ) > now and 260
			or ( S.GetTotalHealth( bot ) < 40 and 150 or S.RUN_SPEED )
		cmd:SetForwardMove( math.cos( diff ) * speed )
		cmd:SetSideMove( -math.sin( diff ) * speed )
	end
	local buttons = 0
	if pinned then
		bot.L4DMountFire = nil
		cmd:SetButtons( 0 )
		return
	end
	if gun then
		MountedButtons( bot, state, gun, view, target )
		state.attackHeld = false
		cmd:SetButtons( 0 )
		return
	end
	bot.L4DMountFire = nil
	if action or ( not ladderView and not S.IsPatient( bot ) ) then
		buttons = assist and AssistButtons( bot, state, now, action ) or CombatButtons( bot, state, now, view, target )
	end
	if not assist and not ladderView and not Terror.IsIncapacitated( bot ) then S.CollectItem( bot, state, view ) end
	local obstacle = S.ObstacleButtons( bot, state, dir, now )
	if obstacle ~= 0 and not assist then buttons = bit.bor( buttons, obstacle ) end
	if jump and not action then buttons = bit.bor( buttons, IN_JUMP ) end
	if behavior and behavior.Buttons and not action then buttons = bit.bor( buttons, behavior.Buttons( bot, state, now, view ) or 0 ) end
	if S.BotExtraButtons then buttons = S.BotExtraButtons( bot, state, now, buttons ) or buttons end
	state.attackHeld = bit.band( buttons, IN_ATTACK ) ~= 0
	cmd:SetButtons( buttons )
end )

hook.Add( "PlayerLoadout", "Terror.SurvivorBot", function( bot )
	if bot.L4DSurvivorBot and not bot.m_tankPending and not Terror.IsInfectedTeam( bot ) then return true end
end )

hook.Add( "PlayerSetModel", "Terror.SurvivorBot", function( bot )
	local state = bot.L4DSurvivorBot
	if state and not bot.m_tankPending and not Terror.IsInfectedTeam( bot ) then
		bot:SetModel( state.character.model )
		return true
	end
end )

hook.Add( "PlayerSpawn", "Terror.SurvivorBot", function( bot )
	local previous = bot.L4DSurvivorBot
	if not previous or bot.m_tankPending or Terror.IsInfectedTeam( bot ) then return end

	local state = { character = previous.character, index = previous.index, automatic = previous.automatic, nextScan = CurTime() }
	bot.L4DSurvivorBot = state
	-- a defibrillated survivor keeps the defibrillator health and comes back with only a pistol
	local defibrillated = bot.L4DDefibrillated == true
	-- a replacement bot (survivortakeover.lua) already holds the replaced player's loadout
	local restored = bot.L4DSurvivorRestored == true
	bot.L4DSurvivorRestored = nil
	timer.Simple( 0, function()
		if not IsValid( bot ) or not bot:Alive() or bot.L4DSurvivorBot ~= state or Terror.IsInfectedTeam( bot ) then return end

		bot:SetModel( state.character.model )
		bot:SetNW2Bool( "L4DSurvivorCombat", false )
		bot:SetNW2Bool( "L4DSurvivorManaged", true )
		bot:SetMaxHealth( 100 )
		-- GMod's unmodified max speed is WalkSpeed; L4D2 survivors run at 220 and walk (IN_SPEED) at 85
		bot:SetWalkSpeed( S.RUN_SPEED )
		bot:SetRunSpeed( S.WALK_SPEED )
		bot:SetCrouchedWalkSpeed( S.CROUCH_SPEED / S.RUN_SPEED )
		if restored then
			state.ready = true
			return
		end
		if defibrillated then
			local pistol = bot:Give( S.Pistol, true )
			if IsValid( pistol ) then
				pistol:SetClip1( pistol:GetMaxClip1() )
				bot:SelectWeapon( S.Pistol )
			end
			state.ready = true
			return
		end
		bot:SetHealth( 100 )
		local pistol = bot:Give( S.Pistol, true )
		local primary = bot:Give( S.Primary, true )
		if not IsValid( pistol ) or not IsValid( primary ) then
			Report( nil, "Could not equip " .. state.character.name .. "; check that the gamemode allows the L4D2 starter weapons." )
			return
		end
		pistol:SetClip1( pistol:GetMaxClip1() )
		primary:SetClip1( primary:GetMaxClip1() )
		bot:SetAmmo( pistol:GetMaxClip1(), pistol:GetPrimaryAmmoType() )
		bot:SetAmmo( S.SMGReserve, primary:GetPrimaryAmmoType() )
		if weapons.GetStored( S.Kit ) then bot:Give( S.Kit, true ) end
		if weapons.GetStored( S.Pills ) then bot:Give( S.Pills, true ) end
		bot:SelectWeapon( S.Primary )
		state.ready = true
		if S.QueueSpeech then S.QueueSpeech( bot, "Spawn", 1 ) end
	end )
end )

local function SpawnBot( index, automatic )
	if game.SinglePlayer() then return nil, "FakeClients require a multiplayer game." end
	if player.GetCount() >= game.MaxPlayers() then return nil, "No free player slots." end
	if not S.StarterWeaponsReady then return nil, "L4D2 starter weapon scripts are not mounted." end

	local character = S.Characters[ index ]
	if not util.IsValidModel( character.model ) then
		return nil, "Survivor model not mounted: " .. character.model
	end
	local bot = player.CreateNextBot( character.name )
	if not IsValid( bot ) then return nil, "Could not create a FakeClient." end

	bot.L4DSurvivorBot = { character = character, index = index, automatic = automatic }
	bot:Spawn()
	return bot
end

local function Roster()
	local occupied = {}
	for _, bot in ipairs( player.GetBots() ) do
		if bot.L4DSurvivorBot then occupied[ bot.L4DSurvivorBot.index ] = bot end
	end
	-- a human who took over a SurvivorBot (survivortakeover.lua) still holds that character
	for _, ply in ipairs( player.GetHumans() ) do
		local index = ply.L4DSurvivorTakeover
		if index and not occupied[ index ] then occupied[ index ] = ply end
	end
	return occupied
end

local function WantedCharacters( count )
	local wanted = {}
	local selected = cast:GetInt()
	for _, group in ipairs( { selected, selected == 1 and 2 or 1 } ) do
		for i, character in ipairs( S.Characters ) do
			if character.cast == group and #wanted < count then wanted[ #wanted + 1 ] = i end
		end
	end
	return wanted
end

concommand.Add( "l4d_survivorbot_add", function( ply, _, args )
	if IsValid( ply ) and not ply:IsAdmin() then return Report( ply, "This command is admin only." ) end
	local occupied = Roster()
	local name = args[ 1 ] and string.lower( args[ 1 ] )
	local choice
	for _, i in ipairs( WantedCharacters( name and 8 or 4 ) ) do
		local character = S.Characters[ i ]
		if ( name and name == string.lower( character.name ) ) or ( not name and not occupied[ i ] ) then
			choice = i
			break
		end
	end
	if not choice then
		return Report( ply, name and "Unknown survivor name." or "The selected cast is full." )
	end
	local existing = occupied[ choice ]
	if IsValid( existing ) then
		if existing:Alive() then return Report( ply, S.Characters[ choice ].name .. " is already in the game." ) end
		existing:Spawn()
		return
	end
	local bot, err = SpawnBot( choice, false )
	if not bot then Report( ply, err ) end
end, nil, "Add a SurvivorBot from the current cast, or specify a survivor by name." )

local lastError
local function FillQuota()
	if game.SinglePlayer() then return end
	local occupied = Roster()
	local ordered = WantedCharacters( quota:GetInt() )
	local wanted = {}
	for _, i in ipairs( ordered ) do wanted[ i ] = true end

	for index, bot in pairs( occupied ) do
		if not wanted[ index ] and bot.L4DSurvivorBot and bot.L4DSurvivorBot.automatic then bot:Kick( "SurvivorBot quota changed" ) end
	end
	for _, index in ipairs( ordered ) do
		if not occupied[ index ] and player.GetCount() < game.MaxPlayers() then
			local bot, err = SpawnBot( index, true )
			if not bot then
				if err ~= lastError then Report( nil, err ) end
				lastError = err
				return
			end
			break
		end
	end
	lastError = nil
end

timer.Create( "Terror.SurvivorBotQuota", 2, 0, FillQuota )
