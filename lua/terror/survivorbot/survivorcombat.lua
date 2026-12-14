-- survivorcombat.lua: SurvivorBot vision, hearing, threat selection, aiming and firing decisions
-- Port of survivorattack.cpp, survivorengagetheenemy.cpp, survivorvision.cpp, survivorbody.cpp and the
-- threat/attention/hearing parts of survivorbot.cpp / survivorintention.cpp
if not Terror or not Terror.Survivor then return end
if not SERVER then return end

local S = Terror.Survivor

local veryCloseRange = CreateConVar( "sb_threat_very_close_range", "150", FCVAR_ARCHIVE, "Range at which a threat is considered very close" )
local closeRange = CreateConVar( "sb_threat_close_range", "150", FCVAR_ARCHIVE, "Range at which a threat is considered close" )
local mediumRange = CreateConVar( "sb_threat_medium_range", "300", FCVAR_ARCHIVE, "Range at which a threat is considered medium distance" )
local farRange = CreateConVar( "sb_threat_far_range", "600", FCVAR_ARCHIVE, "Range at which a threat is considered far" )
local veryFarRange = CreateConVar( "sb_threat_very_far_range", "1500", FCVAR_ARCHIVE, "Range at which a threat is considered very far" )
local combatSaccade = CreateConVar( "sb_combat_saccade_speed", "1000", FCVAR_ARCHIVE, "SurvivorBot head turn speed while in combat (deg/sec)" )
local normalSaccade = CreateConVar( "sb_normal_saccade_speed", "350", FCVAR_ARCHIVE, "SurvivorBot head turn speed out of combat (deg/sec)" )
CreateConVar( "sb_skill", "survivor", FCVAR_ARCHIVE, "SurvivorBot skill profile (unused by the original game)" )
local minAttentionTime = CreateConVar( "sb_min_attention_notice_time", "0.5", FCVAR_ARCHIVE, "How long a human must look at a SurvivorBot before it reacts" )
local nearHearing = CreateConVar( "sb_near_hearing_range", "500", FCVAR_ARCHIVE, "SurvivorBots always hear infected noises within this range" )
local farHearing = CreateConVar( "sb_far_hearing_range", "1500", FCVAR_ARCHIVE, "SurvivorBots never hear infected noises beyond this range" )
local shootThrough = CreateConVar( "sb_allow_shoot_through_survivors", "1", FCVAR_ARCHIVE, "If nonzero, SurvivorBots fire even when a friend is in their line of fire" )
local friendlyFire = CreateConVar( "sb_friendlyfire", "0", FCVAR_ARCHIVE, "If nonzero, SurvivorBot bullets can hurt their friends" )
local sidestepHorde = CreateConVar( "sb_sidestep_for_horde", "0", FCVAR_ARCHIVE, "If nonzero, SurvivorBots sidestep to clear their line of fire on the common horde" )
local vomitBlindTime = CreateConVar( "sb_vomit_blind_time", "5", FCVAR_ARCHIVE, "How long a SurvivorBot is blinded after being vomited on" )
local meleeApproach = CreateConVar( "sb_melee_approach_victim", "0", FCVAR_ARCHIVE, "If nonzero, SurvivorBots holding a melee weapon walk up to their target" )
local dontShoot = CreateConVar( "sb_dont_shoot", "0", FCVAR_NONE, "If nonzero, SurvivorBots never fire" )
local openFire = CreateConVar( "sb_open_fire", "0", FCVAR_NONE, "If nonzero, SurvivorBots fire continuously" )
local dontBash = CreateConVar( "sb_dont_bash", "0", FCVAR_NONE, "If nonzero, SurvivorBots never shove" )
local showThreatAreas = CreateConVar( "sb_show_threat_areas", "0", FCVAR_NONE, "Draw the nav areas SurvivorBots consider unchecked threats" )
local closeThreat = GetConVar( "sb_close_threat_range" ) or CreateConVar( "sb_close_threat_range", "200", FCVAR_ARCHIVE )

local COS_HALF_FOV = math.cos( math.rad( 45 ) )
local BOOMER_RADIUS = 200
local MELEE_RANGE = 80
local WITCH_CLOSE = 96
local ATTENTION_RANGE = 500
local MEMORY_SEEN = 30
local MEMORY_HEARD = 5
local LOOK_HEIGHT = 0.75 * 72
local headAttachments = { "forward", "eyes", "head" }

local function Rand( a, b ) return math.Rand( a, b ) end

--------------------------------------------------------------------------------------------------------------
-- Vomit (IT) state: the addon has no Boomer, so other code may call S.SetVomited
--------------------------------------------------------------------------------------------------------------
function S.SetVomited( ply, duration )
	if not IsValid( ply ) then return end
	local now = CurTime()
	ply.L4DBiledUntil = now + ( duration or 20 )
	ply.L4DVomitedAt = now
	ply:SetNW2Float( "L4DBiledUntil", ply.L4DBiledUntil )
end

function S.IsIT( ply )
	return IsValid( ply ) and ( ply.L4DBiledUntil or 0 ) > CurTime()
end

function S.GetTimeSinceVomitedOn( ply )
	if not IsValid( ply ) or not ply.L4DVomitedAt then return math.huge end
	return CurTime() - ply.L4DVomitedAt
end

function S.IsBlindedByVomit( ply )
	return S.IsIT( ply ) and S.GetTimeSinceVomitedOn( ply ) < vomitBlindTime:GetFloat()
end

--------------------------------------------------------------------------------------------------------------
-- Classification helpers
--------------------------------------------------------------------------------------------------------------
local function SpecialClass( ent )
	return Terror.Music and Terror.Music.Specials and Terror.Music.Specials[ ent ]
end

local function IsTank( ent )
	if Terror.BossClasses and Terror.BossClasses[ ent:GetClass() ] then return true end
	return Terror.Tank and Terror.Tank.IsTank and Terror.Tank.IsTank( ent ) or false
end

local function IsWitch( ent )
	return S.IsWitch and S.IsWitch( ent ) or ( Terror.Music and Terror.Music.Witches and Terror.Music.Witches[ ent ] ~= nil ) or false
end

local function Classify( ent )
	if IsTank( ent ) then return "Tank" end
	if IsWitch( ent ) then return "Witch" end
	return SpecialClass( ent ) or "Normal"
end

local function IsZombie( ent )
	if not IsValid( ent ) or not Terror.IsAlive( ent ) then return false end
	if Terror.IsInfectedTeam and ent:IsPlayer() then return Terror.IsInfectedTeam( ent ) end
	return ( Terror.IsInfected and Terror.IsInfected( ent ) ) or SpecialClass( ent ) ~= nil or IsTank( ent ) or IsWitch( ent )
end

local function IsActor( ent )
	if not IsValid( ent ) then return false end
	if ent:IsPlayer() or ent:IsNPC() then return true end
	return ( Terror.IsInfected and Terror.IsInfected( ent ) ) or ( ent.IsNextBot and ent:IsNextBot() ) or false
end

local tankCacheTime, tankCache = -1, false
local function TankInPlay()
	local now = CurTime()
	if now == tankCacheTime then return tankCache end
	tankCacheTime, tankCache = now, false
	for _, ent in ipairs( Terror.BossList or {} ) do
		if IsValid( ent ) and Terror.IsAlive( ent ) then tankCache = true return true end
	end
	for _, ply in ipairs( player.GetAll() ) do
		if Terror.IsInfectedTeam( ply ) and ply:Alive() and IsTank( ply ) then tankCache = true return true end
	end
	return false
end

local function IsDown( ply )
	return Terror.IsIncapacitated( ply ) or ( S.IsDowned and S.IsDowned( ply ) ) or false
end

local function IsHanging( ply )
	return S.IsHangingFromLedge and S.IsHangingFromLedge( ply ) or false
end

local function IsPinnedPlayer( ply )
	return S.GetPinned and S.GetPinned( ply ) and true or false
end

local function PinAttackerOf( ent )
	for victim, pin in pairs( S.GetPins and S.GetPins() or {} ) do
		if pin.attacker == ent and IsValid( victim ) then return victim, pin end
	end
end

local function ActivePipeBomb()
	for ent in pairs( S.LiveGrenades or {} ) do
		if IsValid( ent ) and ent:GetClass() == "l4d2_pipe_bomb_projectile" then return ent end
	end
end

local function Allies()
	local list = {}
	for _, ply in ipairs( player.GetAll() ) do
		if S.IsAlly( ply ) then list[ #list + 1 ] = ply end
	end
	return list
end

-- IsLineOfSightClear( IGNORE_ACTORS ): only world geometry blocks
local function LineOfSight( from, ent, pos )
	local tr = util.TraceLine( { start = from:IsPlayer() and from:GetShootPos() or from:EyePos(), endpos = pos or ent:WorldSpaceCenter(), filter = from, mask = MASK_SHOT } )
	return not tr.Hit or tr.Entity == ent or IsActor( tr.Entity )
end

local function Memory( state )
	if not state.sbKnown then state.sbKnown, state.sbAudible, state.sbDanger = {}, {}, {} end
	return state.sbKnown
end

local function IsKnown( state, ent )
	local mem = state.sbKnown and state.sbKnown[ ent ]
	return mem and mem.known or false
end

--------------------------------------------------------------------------------------------------------------
-- SurvivorBot::IsDangerousTo / Is*ImmediatelyDangerousTo
--------------------------------------------------------------------------------------------------------------
local function KnownThreatsNear( state, pos, range, except )
	local count = 0
	for ent, mem in pairs( state.sbKnown or {} ) do
		if ent ~= except and mem.known and IsValid( ent ) and ent:GetPos():DistToSqr( pos ) < range ^ 2 then count = count + 1 end
	end
	return count
end

local function IsDangerousTo( bot, state, survivor, ent )
	local class = Classify( ent )
	local range = survivor:GetPos():Distance( ent:GetPos() )
	local danger
	if class == "Tank" then
		return true
	elseif class ~= "Normal" then
		danger = range < veryFarRange:GetFloat()
	else
		if ActivePipeBomb() then return false end
		if survivor ~= bot and TankInPlay() then
			return range < 48 and ( IsDown( survivor ) or IsPinnedPlayer( survivor ) )
		end
		local body = ent.m_body
		if ent.m_infectedFlags and ent.HasInfectedFlags and ent:HasInfectedFlags( Terror.INFECTED_FLAG_CHEST_PROTECTED or 1 )
			and body and not ( ent.IsStumbling and ent:IsStumbling() ) and ent.IsLookingTowards
			and ent:IsLookingTowards( survivor:GetPos(), 0.5 ) and range > 48 then
			return false
		end
		if not body or not body.GetArousal or body:GetArousal() ~= ( NB and NB.NEUTRAL or 0 ) then
			danger = true
		elseif range < mediumRange:GetFloat() then
			danger = true
		elseif range < farRange:GetFloat() and KnownThreatsNear( state, ent:GetPos(), 250, ent ) >= 3 then
			danger = true
		end
	end
	if danger and survivor ~= bot and not LineOfSight( survivor, ent ) then return false end
	return danger or false
end

local function IsLookingAt( ent, pos, cos )
	local forward = ent:IsPlayer() and ent:GetAimVector() or ent:GetForward()
	return forward:Dot( ( pos - ent:EyePos() ):GetNormalized() ) > cos
end

local function IsImmediatelyDangerousTo( bot, survivor, ent )
	local class = Classify( ent )
	local range = survivor:GetPos():Distance( ent:GetPos() )
	if class == "Tank" then
		return range < 300 or ( range < 800 and IsLookingAt( ent, survivor:WorldSpaceCenter(), 0.9 ) )
	elseif class == "Witch" then
		return S.IsWitchAngry and S.IsWitchAngry( ent ) and range < 500 or false
	elseif class == "Hunter" then
		if range < 200 then return true end
		local vel = ent:GetVelocity()
		return not ent:IsOnGround() and vel:LengthSqr() > 1 and vel:GetNormalized():Dot( ( survivor:GetPos() - ent:GetPos() ):GetNormalized() ) > 0.8
	elseif class == "Smoker" or class == "Spitter" then
		return range < 900 and LineOfSight( ent, survivor, survivor:WorldSpaceCenter() )
	elseif class == "Boomer" then
		return range < 1.2 * BOOMER_RADIUS and LineOfSight( ent, survivor, survivor:WorldSpaceCenter() )
	elseif class == "Jockey" then
		return range < 200
	elseif class == "Charger" then
		return range < 500 and IsLookingAt( ent, survivor:WorldSpaceCenter(), 0.9 )
	end
	local body = ent.m_body
	return range < veryCloseRange:GetFloat() and ( not body or not body.GetArousal or body:GetArousal() ~= ( NB and NB.NEUTRAL or 0 ) )
end

S.BotIsDangerousTo = function( bot, survivor, ent ) return IsDangerousTo( bot, bot.L4DSurvivorBot or {}, survivor, ent ) end
S.BotIsImmediatelyDangerousTo = IsImmediatelyDangerousTo

local function IsDangerousToTeam( bot, state, ent, now )
	Memory( state )
	local cached = state.sbDanger[ ent ]
	if cached and now - cached.t < 0.15 then return cached.v end
	local danger = IsDangerousTo( bot, state, bot, ent )
	if not danger then
		for _, ally in ipairs( Allies() ) do
			if ally ~= bot and IsDangerousTo( bot, state, ally, ent ) then danger = true break end
		end
	end
	state.sbDanger[ ent ] = { t = now, v = danger }
	return danger
end

--------------------------------------------------------------------------------------------------------------
-- Vision: field of view, recognition delay, memory, vomit blindness (SurvivorVision / IVision)
--------------------------------------------------------------------------------------------------------------
function S.BotNotice( bot, state, ent, distSqr, dot, seen, now, isTank, specialClass )
	local known = Memory( state )
	if S.IsBlindedByVomit( bot ) then return false end
	local mem = known[ ent ]
	local audible = state.sbAudible[ ent ]
	-- an enraged Witch's scream is always heard (the addon's Witch may come from another mod without sound hooks)
	if not audible and not ( mem and mem.known ) and ( specialClass == "Witch" or IsWitch( ent ) ) and distSqr < farHearing:GetFloat() ^ 2 then
		audible = now + Rand( 0.2, 0.3 )
		state.sbAudible[ ent ] = audible
	end
	local pinAttacker = PinAttackerOf( ent ) ~= nil
	local inFov = dot >= COS_HALF_FOV
	local los = seen
	if not los and ( inFov or mem or audible or pinAttacker ) then los = LineOfSight( bot, ent ) end

	if inFov and los then
		if not mem then
			mem = { reaction = Rand( 0.2, 0.3 ) }
			known[ ent ] = mem
		end
		mem.seenSince = mem.seenSince or now
		if not mem.known and now - mem.seenSince >= mem.reaction then mem.known = true end
		if mem.known then mem.everVisible, mem.lastSeen = true, now end
	elseif mem then
		mem.seenSince = nil
	end

	if audible and now >= audible then
		state.sbAudible[ ent ] = nil
		if not mem then
			mem = { reaction = Rand( 0.2, 0.3 ) }
			known[ ent ] = mem
		end
		mem.known, mem.heardAt = true, now
	end
	if pinAttacker then
		if not mem then
			mem = { reaction = 0 }
			known[ ent ] = mem
		end
		mem.known, mem.heardAt = true, now
	end
	return mem ~= nil and mem.known == true and los == true
end

--------------------------------------------------------------------------------------------------------------
-- Hearing: SurvivorBot::OnSound for infected noises
--------------------------------------------------------------------------------------------------------------
local botCache, botCacheTime = {}, -1
local function SurvivorBots()
	local now = CurTime()
	if now - botCacheTime >= 1 or now < botCacheTime then
		botCacheTime = now
		botCache = {}
		for _, bot in ipairs( player.GetBots() ) do
			if bot.L4DSurvivorBot then botCache[ #botCache + 1 ] = bot end
		end
	end
	return botCache
end

function S.BotHearSound( ent, pos )
	if not IsZombie( ent ) then return end
	pos = pos or ent:GetPos()
	local now = CurTime()
	local near, far = nearHearing:GetFloat(), farHearing:GetFloat()
	for _, bot in ipairs( SurvivorBots() ) do
		local state = bot.L4DSurvivorBot
		if IsValid( bot ) and state and bot:Alive() and not Terror.IsInfectedTeam( bot ) then
			Memory( state )
			local range = bot:GetPos():Distance( pos )
			if range < far and not IsKnown( state, ent ) and not state.sbAudible[ ent ] then
				local chance = range <= near and 1 or 1 - ( range - near ) / math.max( far - near, 1 )
				if math.random() < chance then state.sbAudible[ ent ] = now + Rand( 0.3, 1 ) end
			end
		end
	end
end

hook.Add( "EntityEmitSound", "Terror.SurvivorCombat", function( data )
	local ent = data and data.Entity
	if IsValid( ent ) and not ent:IsWorld() then S.BotHearSound( ent, data.Pos ) end
end )

--------------------------------------------------------------------------------------------------------------
-- Damage: sb_friendlyfire and SurvivorBot::OnInjured
--------------------------------------------------------------------------------------------------------------
hook.Add( "EntityTakeDamage", "Terror.SurvivorCombat", function( victim, info )
	local attacker = info:GetAttacker()
	if IsValid( attacker ) and attacker:IsPlayer() and attacker.L4DSurvivorBot and not Terror.IsInfectedTeam( attacker )
		and victim ~= attacker and IsValid( victim ) and victim:IsPlayer() and S.IsAlly( victim ) and not friendlyFire:GetBool() then
		info:SetDamage( 0 )
		return
	end
	local state = IsValid( victim ) and victim:IsPlayer() and victim.L4DSurvivorBot
	if state and IsZombie( attacker ) then
		local now = CurTime()
		local known = Memory( state )
		local mem = known[ attacker ] or { reaction = 0 }
		known[ attacker ] = mem
		mem.known, mem.everVisible, mem.lastSeen = true, true, now
		state.sbInjuredCount = ( state.sbInjuredCount or 0 ) + 1
		state.sbAttackedAt = now
	end
end )

--------------------------------------------------------------------------------------------------------------
-- SurvivorEngageTheEnemy: kill tally and "many kills" cheer
--------------------------------------------------------------------------------------------------------------
local function CreditKill( victim, attacker )
	if not IsValid( attacker ) or not attacker:IsPlayer() then return end
	local state = attacker.L4DSurvivorBot
	if not state or not state.sbEngage then return end
	local class = Classify( victim )
	state.sbEngage.kills = state.sbEngage.kills + ( ( class == "Tank" or class == "Witch" ) and 10 or class ~= "Normal" and 3 or 1 )
end

hook.Add( "OnNPCKilled", "Terror.SurvivorCombat", function( npc, attacker ) CreditKill( npc, attacker ) end )
hook.Add( "PlayerDeath", "Terror.SurvivorCombat", function( victim, _, attacker )
	if IsValid( victim ) and Terror.IsInfectedTeam( victim ) then CreditKill( victim, attacker ) end
end )

local function AnyAllyInCombat( bot )
	for _, ply in ipairs( player.GetAll() ) do
		local state = ply ~= bot and ply.L4DSurvivorBot
		if state and state.combat and S.IsAlly( ply ) then return true end
	end
	return false
end

local function UpdateEngage( bot, state, target, now )
	local engage = state.sbEngage
	if target and not engage then
		engage = { kills = 0, safeUntil = now + 5 }
		state.sbEngage = engage
	end
	if not engage then return end
	if target then engage.safeUntil = math.max( engage.safeUntil, now + 5 ) end
	for ent, mem in pairs( state.sbKnown or {} ) do
		if mem.known and mem.lastSeen and now - mem.lastSeen < 3 and IsValid( ent ) and IsDangerousTo( bot, state, bot, ent ) then
			engage.safeUntil = math.max( engage.safeUntil, now + 5 )
			break
		end
	end
	if now >= engage.safeUntil then
		state.sbEngage = nil
		if engage.kills > 5 and not AnyAllyInCombat( bot ) and not Terror.IsIncapacitated( bot ) and S.Speak then
			S.Speak( bot, "SurvivorBotHurrahManyKills" )
		end
	end
end

--------------------------------------------------------------------------------------------------------------
-- Attention: AcknowledgeFriendsAttention (a human looking at us)
--------------------------------------------------------------------------------------------------------------
local function UpdateAttention( bot, state, now )
	if now < ( state.sbAttentionCheck or 0 ) then return end
	if state.combat or AnyAllyInCombat( bot ) then
		state.sbAttentionCheck, state.sbLooker = now + 0.25, nil
		return
	end
	state.sbAttentionCheck = now + 0.1
	local eye = bot:EyePos()
	local looker, lookerRange = nil, ATTENTION_RANGE
	for _, ply in ipairs( player.GetAll() ) do
		if ply ~= bot and not ply:IsBot() and S.IsAlly( ply ) and not Terror.IsIncapacitated( ply ) and not IsHanging( ply ) and not S.IsIT( ply ) then
			local to = eye - ply:EyePos()
			local range = to:Length()
			if range < lookerRange and ply:GetAimVector():Dot( to:GetNormalized() ) > 0.98 and LineOfSight( bot, ply, ply:EyePos() ) then
				looker, lookerRange = ply, range
			end
		end
	end
	if looker ~= state.sbLooker then state.sbLooker, state.sbLookerSince = looker, now end
	if not looker then
		state.sbAttentionCheck = now + 0.25
		return
	end
	if now - state.sbLookerSince >= minAttentionTime:GetFloat() then
		if S.Speak then
			local subject = S.SpeechSubject and S.SpeechSubject( looker ) or nil
			local concept = ( S.GetTotalHealth and S.GetTotalHealth( bot ) < 40 ) and "SurvivorBotNoteHumanAttentionNeedHelp" or "SurvivorBotNoteHumanAttention"
			S.Speak( bot, concept, subject )
		end
		state.sbAttentionLook, state.sbAttentionUntil = looker, now + 1
		state.sbAttentionCheck, state.sbLooker = now + 2, nil
	end
end

--------------------------------------------------------------------------------------------------------------
-- Threat areas (SurvivorBot::OnNavAreaChanged / ExposedAreaCollector / LookAround)
--------------------------------------------------------------------------------------------------------------
local clearedAreas = {}

local function AreaKey( area )
	return area.GetID and area:GetID() or area
end

local function CollectThreatAreas( bot, state, area )
	local list = {}
	local candidates
	if area.GetVisibleAreas then candidates = area:GetVisibleAreas() end
	if not candidates or #candidates == 0 then candidates = area.GetAdjacentAreas and area:GetAdjacentAreas() or {} end
	for _, other in ipairs( candidates ) do
		if other ~= area and not clearedAreas[ AreaKey( other ) ]
			and ( not area.IsCompletelyVisible or area:IsCompletelyVisible( other ) or not area.GetVisibleAreas ) then
			list[ #list + 1 ] = other
		end
	end
	state.sbThreatAreas = list
end

function S.GetThreatAreas( bot )
	local state = IsValid( bot ) and bot.L4DSurvivorBot
	return state and state.sbThreatAreas or {}
end

function S.GetThreatExposure( bot )
	local total = 0
	for _, area in ipairs( S.GetThreatAreas( bot ) ) do
		total = total + ( area.GetSizeX and area:GetSizeX() * area:GetSizeY() or 0 )
	end
	return total
end

local function UpdateThreatAreas( bot, state, now )
	local area = Terror.GetLastKnownArea and Terror.GetLastKnownArea( bot )
	if not area then return end
	local key = AreaKey( area )
	if key ~= state.sbArea then
		state.sbArea = key
		clearedAreas[ key ] = true
		CollectThreatAreas( bot, state, area )
		state.sbAreaCheck = now + 1
	elseif now >= ( state.sbAreaCheck or 0 ) then
		state.sbAreaCheck = now + 1
		local kept = {}
		for _, other in ipairs( state.sbThreatAreas or {} ) do
			if not clearedAreas[ AreaKey( other ) ] and ( not area.IsPotentiallyVisible or area:IsPotentiallyVisible( other ) ) then
				kept[ #kept + 1 ] = other
			end
		end
		state.sbThreatAreas = kept
	end
	if showThreatAreas:GetBool() and debugoverlay and debugoverlay.Box then
		for _, other in ipairs( state.sbThreatAreas or {} ) do
			local hx, hy = ( other.GetSizeX and other:GetSizeX() or 50 ) / 2, ( other.GetSizeY and other:GetSizeY() or 50 ) / 2
			debugoverlay.Box( other:GetCenter(), Vector( -hx, -hy, 0 ), Vector( hx, hy, 4 ), 0.2, Color( 255, 100, 0, 30 ) )
		end
	end
end

--------------------------------------------------------------------------------------------------------------
-- Target selection (SurvivorBot::UpdateThreats sort + SurvivorAttack::SelectTarget / ThreatSelector)
--------------------------------------------------------------------------------------------------------------
local function PruneMemory( state, now )
	for ent, mem in pairs( state.sbKnown ) do
		if not IsValid( ent ) or not Terror.IsAlive( ent ) or ent.m_isDying
			or ( mem.everVisible and now - ( mem.lastSeen or 0 ) > MEMORY_SEEN )
			or ( not mem.everVisible and mem.known and now - ( mem.heardAt or 0 ) > MEMORY_HEARD )
			or ( not mem.known and not mem.seenSince ) then
			state.sbKnown[ ent ] = nil
			state.sbDanger[ ent ] = nil
		end
	end
	for ent, when in pairs( state.sbAudible ) do
		if not IsValid( ent ) or now - when > 5 then state.sbAudible[ ent ] = nil end
	end
	for ent, cached in pairs( state.sbDanger ) do
		if not IsValid( ent ) or now - cached.t > 1 then state.sbDanger[ ent ] = nil end
	end
	if state.sbInjuredCount and state.sbInjuredCount > 0 and now >= ( state.sbInjuredDecay or 0 ) then
		state.sbInjuredCount = state.sbInjuredCount - 1
		state.sbInjuredDecay = now + 0.9
	end
end

function S.BotChooseTarget( bot, state, threats, default, now )
	Memory( state )
	PruneMemory( state, now )
	UpdateThreatAreas( bot, state, now )
	UpdateAttention( bot, state, now )

	local target
	if not S.IsBlindedByVomit( bot ) and #threats > 0 then
		local origin = bot:GetPos()
		local sorted = {}
		for _, threat in ipairs( threats ) do
			local ent = threat.ent
			local rank = IsImmediatelyDangerousTo( bot, bot, ent ) and 0 or threat.tank and 1 or IsDangerousTo( bot, state, bot, ent ) and 2 or 3
			sorted[ #sorted + 1 ] = { ent = ent, rank = rank, range = origin:DistToSqr( ent:GetPos() ) }
		end
		table.sort( sorted, function( a, b )
			if a.rank ~= b.rank then return a.rank < b.rank end
			return a.range < b.range
		end )
		state.sbSortedThreats = sorted

		local near, bestError
		local closeSqr = closeThreat:GetFloat() ^ 2
		local aim = bot:GetAimVector()
		local aim2 = Vector( aim.x, aim.y, 0 ):GetNormalized()
		local eye = bot:GetShootPos()
		for _, threat in ipairs( sorted ) do
			if threat.range < closeSqr then
				local to = threat.ent:EyePos() - eye
				to.z = 0
				local aimError = 1 - 0.5 * ( aim2:Dot( to:GetNormalized() ) + 1 )
				if not bestError or aimError < bestError then near, bestError = threat.ent, aimError end
			end
		end
		target = near or sorted[ 1 ].ent
	else
		state.sbSortedThreats = {}
	end
	UpdateEngage( bot, state, target, now )
	return target
end

--------------------------------------------------------------------------------------------------------------
-- Aiming (SurvivorBot::SelectTargetPoint) and head steadiness (SurvivorBody)
--------------------------------------------------------------------------------------------------------------
function S.BotAimPoint( bot, state, target, now )
	local class = Classify( target )
	local origin = target:GetPos()
	local height = target:OBBMaxs().z - target:OBBMins().z
	local z = 0.85
	if class == "Witch" or class == "Hunter" then
		z = 0.25
	elseif class == "Jockey" then
		if not PinAttackerOf( target ) then z = 0.25 end
	elseif class == "Normal" then
		local body = target.m_body
		if body then
			if target.IsStumbling and target:IsStumbling() then
				for _, name in ipairs( headAttachments ) do
					local id = target:LookupAttachment( name )
					if id and id > 0 then
						local att = target:GetAttachment( id )
						if att and att.Pos then return att.Pos end
					end
				end
			end
			local posture = body.GetActualPosture and body:GetActualPosture()
			if posture == ( NB and NB.CROUCH or 1 ) or posture == ( NB and NB.SIT or 2 ) then
				z = 0.5
			elseif posture == ( NB and NB.LIE or 4 ) or posture == ( NB and NB.CRAWL or 3 ) then
				z = 0.25
			else
				z = 0.6
			end
		end
	end
	return Vector( origin.x, origin.y, origin.z + z * height )
end

function S.BotTurnRate( bot, state, now )
	local angles = bot:EyeAngles()
	local last, lastTime = state.sbLastAngles, state.sbLastAngleTime
	if last and lastTime and now > lastTime then
		local limit = 100 * ( now - lastTime )
		local steady = math.abs( math.AngleDifference( angles.p, last.p ) ) <= limit and math.abs( math.AngleDifference( angles.y, last.y ) ) <= limit
		if not steady then state.sbSteadySince = nil
		elseif not state.sbSteadySince then state.sbSteadySince = now end
	end
	if not last or now > ( lastTime or 0 ) then state.sbLastAngles, state.sbLastAngleTime = angles, now end
	return state.combat and combatSaccade:GetFloat() or normalSaccade:GetFloat()
end

function S.IsHeadSteady( bot, duration )
	local state = bot.L4DSurvivorBot
	return state and state.sbSteadySince and CurTime() - state.sbSteadySince >= ( duration or 0 ) or false
end

--------------------------------------------------------------------------------------------------------------
-- SurvivorAttack::FireWeapon: when the line of fire is clear
--------------------------------------------------------------------------------------------------------------
local function RequestSidestep( state, target, now )
	local class = Classify( target )
	local friendDown = false
	for _, ply in ipairs( Allies() ) do
		if IsDown( ply ) or IsPinnedPlayer( ply ) then friendDown = true break end
	end
	if class ~= "Normal" or sidestepHorde:GetBool() or friendDown then
		state.sbSidestepUntil = now + 0.3
		if now >= ( state.sbSidestepRoll or 0 ) then
			state.sbSidestepRoll = now + Rand( 2, 3 )
			state.sbSidestepRight = math.random( 2 ) == 1
		end
	end
end

local function FriendBlocks( ply, target )
	if not IsValid( ply ) or ply == target or not ply:IsPlayer() or not ply:Alive() then return false end
	if not S.IsAlly( ply ) then return false end
	return not ( IsDown( ply ) or IsPinnedPlayer( ply ) or IsHanging( ply ) )
end

local function BoomerTooClose( boomer )
	for _, ply in ipairs( Allies() ) do
		if not Terror.IsIncapacitated( ply ) then
			local to = ply:GetPos() - boomer:GetPos()
			local range = to:Length()
			if range < 1.1 * BOOMER_RADIUS and ( range < 1 or to.z / range >= -0.7071 ) and LineOfSight( ply, boomer ) then
				return true
			end
		end
	end
	return false
end

local function FiringLineClear( bot, state, target, pos, now )
	if not IsDangerousToTeam( bot, state, target, now ) then return false end
	local class = Classify( target )
	if class ~= "Witch" then
		for witch in pairs( Terror.Music and Terror.Music.Witches or {} ) do
			if IsValid( witch ) and witch ~= target and not ( S.IsWitchAngry and S.IsWitchAngry( witch ) )
				and witch:GetPos():DistToSqr( target:GetPos() ) < WITCH_CLOSE ^ 2 then
				return false
			end
		end
	end
	local weapon = bot:GetActiveWeapon()
	local melee = IsValid( weapon ) and ( weapon.L4DMelee or weapon.L4DChainsaw )
	local eye = bot:GetShootPos()
	local to = pos - eye
	local range = to:Length()
	if melee and range > MELEE_RANGE then return false end
	local def = IsValid( weapon ) and S.Firearms and S.Firearms[ weapon:GetClass() ]
	local kind = def and def.kind
	local aim = bot:GetAimVector()
	local dir = range > 0 and to / range or aim
	local spray = range < veryCloseRange:GetFloat() and aim:Dot( dir ) >= COS_HALF_FOV
	if not spray and not melee then
		local sightTime = Lerp( math.Clamp( ( range - 500 ) / 2500, 0, 1 ), 0.3, 1.0 )
		if not state.sbSteadySince or now - state.sbSteadySince < sightTime then return false end
		local size = 0.5 * math.max( target:OBBMaxs().x - target:OBBMins().x, 16 )
		if aim:Dot( dir ) < math.cos( math.atan( size / math.max( range, 1 ) ) ) then return false end
	end
	if not Terror.IsIncapacitated( bot ) and not melee then
		if not shootThrough:GetBool() then
			local hull = kind == "shotgun" and 4 or kind == "sniper_rifle" and 1 or 2
			local length = kind == "sniper_rifle" and math.max( range, 2000 ) or range
			local tr = util.TraceHull( { start = eye, endpos = eye + aim * length, mins = Vector( -hull, -hull, -hull ),
				maxs = Vector( hull, hull, hull ), filter = bot, mask = MASK_SHOT } )
			if tr.Hit and FriendBlocks( tr.Entity, target ) then return false end
		end
		if not S.IsIT( bot ) then
			local spread = kind == "shotgun" and 0.5 or 0.8
			local boomer, boomerRange
			for ent, special in pairs( Terror.Music and Terror.Music.Specials or {} ) do
				if special == "Boomer" and IsValid( ent ) and Terror.IsAlive( ent ) and IsKnown( state, ent ) then
					local d = bot:GetPos():DistToSqr( ent:GetPos() )
					if not boomerRange or d < boomerRange then boomer, boomerRange = ent, d end
				end
			end
			if boomer and aim:Dot( ( boomer:WorldSpaceCenter() - eye ):GetNormalized() ) > spread and BoomerTooClose( boomer ) then
				return false
			end
		end
	end
	return LineOfSight( bot, target, pos )
end

function S.BotFiringLineClear( bot, state, target, pos )
	local now = CurTime()
	local clear = FiringLineClear( bot, state, target, pos, now )
	if not clear then RequestSidestep( state, target, now ) end
	return clear
end

function S.BotDontShoot( bot )
	if dontShoot:GetBool() then return true end
	local action = S.GetAction and S.GetAction( bot )
	if action and action.kind == "revive" then return true end
	return S.IsBlindedByVomit( bot )
end

-- SurvivorAttack tryShove rules
function S.BotDontBash( bot )
	if dontBash:GetBool() then return true end
	local state = bot.L4DSurvivorBot
	local target = state and state.target
	if not IsValid( target ) then return false end
	if state.rescue and state.rescue.attacker == target then return false end
	local class = Classify( target )
	if class == "Tank" or class == "Witch" or class == "Charger" then return true end
	local now = CurTime()
	if class == "Hunter" or class == "Jockey" then
		if now >= ( state.sbShoveRoll or 0 ) then
			state.sbShoveRoll = now + 0.5
			state.sbShoveAllowed = math.random() < 0.25
		end
		return not state.sbShoveAllowed
	end
	local weapon = bot:GetActiveWeapon()
	local reloading = IsValid( weapon ) and weapon:GetMaxClip1() > 0 and ( weapon:Clip1() <= 0 or now - ( state.sbReloadAt or -10 ) < 1.5 )
	if now < ( state.sbMeleeTimer or 0 ) and not reloading then return true end
	return false
end

--------------------------------------------------------------------------------------------------------------
-- SurvivorAttack::EquipBestWeapon (pistol at range for shotguns, melee up close, primary for bosses)
--------------------------------------------------------------------------------------------------------------
function S.BotChooseGun( bot, state, gun, now )
	if not IsValid( gun ) or Terror.IsIncapacitated( bot ) then return gun end
	local def = S.Firearms and S.Firearms[ gun:GetClass() ]
	local target = state.target
	if not def or def.sidearm or not IsValid( target ) then return gun end
	local choice = gun
	local class = Classify( target )
	if class ~= "Tank" and class ~= "Witch" then
		local range = bot:GetPos():Distance( target:GetPos() )
		local finale = S.IsFinale and S.IsFinale() or false
		local melee
		for _, weapon in ipairs( bot:GetWeapons() ) do
			if weapon.L4DMelee or weapon.L4DChainsaw then melee = weapon break end
		end
		local sidearm = S.FindSidearm and S.FindSidearm( bot )
		if def.kind == "shotgun" then
			if range > 750 and IsValid( sidearm ) then choice = sidearm
			elseif range < 180 and melee and not finale then choice = melee end
		elseif def.kind == "sniper_rifle" then
			if range < 180 and melee then choice = melee
			elseif range < 300 and IsValid( sidearm ) then choice = sidearm end
		end
	end
	local current = state.sbGunChoice
	if IsValid( current ) and current ~= choice and now < ( state.sbGunSwitchAt or 0 ) then
		for _, weapon in ipairs( bot:GetWeapons() ) do
			if weapon == current then return current end
		end
	end
	if current ~= choice then state.sbGunChoice, state.sbGunSwitchAt = choice, now + 5 end
	return choice
end

--------------------------------------------------------------------------------------------------------------
-- Idle looking (SurvivorBot::LookAround / LookAtRandomSpot) and attention acknowledgement
--------------------------------------------------------------------------------------------------------------
local function LookAtRandomSpot( bot, state, now )
	if now < ( state.sbLookAgain or 0 ) and state.sbLookSpot then return state.sbLookSpot end
	state.sbLookAgain = now + Rand( 3, 5 )
	local eye = bot:EyePos()
	if math.random( 3 ) == 1 then
		local friends = {}
		for _, ply in ipairs( Allies() ) do
			if ply ~= bot and LineOfSight( bot, ply, ply:EyePos() ) then friends[ #friends + 1 ] = ply end
		end
		if #friends > 0 then
			state.sbLookSpot = friends[ math.random( #friends ) ]:EyePos()
			return state.sbLookSpot
		end
	end
	local yaw = bot:EyeAngles().y + ( math.random( 2 ) == 1 and 1 or -1 ) * Rand( 30, 90 )
	local spot = eye + Angle( 0, yaw, 0 ):Forward() * 300
	local tr = util.TraceLine( { start = eye, endpos = spot, filter = bot, mask = MASK_SOLID_BRUSHONLY } )
	if not tr.Hit then state.sbLookSpot = spot end
	return state.sbLookSpot
end

function S.BotIdleLook( bot, state, now )
	if state.combat or S.GetAction and S.GetAction( bot ) or IsDown( bot ) then return end
	local eye = bot:EyePos()
	local areas = state.sbThreatAreas
	local area = areas and areas[ #areas ]
	if area then
		local spot = area:GetCenter() + Vector( 0, 0, LOOK_HEIGHT )
		local to = spot - eye
		local cleared = to:Length2DSqr() < 100 ^ 2
		if not cleared and bot:GetAimVector():Dot( to:GetNormalized() ) > 0.8 then
			local size = area.GetSizeX and math.sqrt( area:GetSizeX() * area:GetSizeY() ) or 0
			cleared = S.IsHeadSteady( bot, math.Clamp( 0.005 * size, 0, 1 ) )
		end
		if cleared then
			clearedAreas[ AreaKey( area ) ] = true
			table.remove( areas )
		else
			return to:Angle()
		end
	end
	local spot = LookAtRandomSpot( bot, state, now )
	if spot then return ( spot - eye ):Angle() end
end

--------------------------------------------------------------------------------------------------------------
-- Extra buttons: sb_open_fire, ladder escape, shove timer, overwhelmed callout
--------------------------------------------------------------------------------------------------------------
local function ExtraButtons( bot, state, now, buttons )
	if openFire:GetBool() then
		state.sbOpenFire = not state.sbOpenFire
		if state.sbOpenFire then buttons = bit.bor( buttons, IN_ATTACK ) end
	end
	if bot:GetMoveType() == MOVETYPE_LADDER and now - ( state.sbAttackedAt or -10 ) < 1 then
		buttons = bit.bor( buttons, IN_JUMP )
	end
	if bit.band( buttons, IN_RELOAD ) ~= 0 then state.sbReloadAt = now end
	if bit.band( buttons, IN_ATTACK2 ) ~= 0 and IsValid( state.target ) then
		state.sbMeleeTimer = now + Rand( 1, 2 )
		if ( state.sbInjuredCount or 0 ) > 2 and now >= ( state.sbOverwhelmedAt or 0 ) and S.Speak then
			local friends = 0
			for _, ply in ipairs( Allies() ) do
				if ply ~= bot and ply:GetPos():DistToSqr( bot:GetPos() ) < 750 ^ 2 then friends = friends + 1 end
			end
			if friends > 0 and KnownThreatsNear( state, bot:GetPos(), 500 ) > 3 then
				state.sbOverwhelmedAt = now + 10
				S.Speak( bot, "SurvivorBotHelpOverwhelmed" )
			end
		end
	end
	return buttons
end

local installedExtra
local function InstallExtraButtons()
	local previous = S.BotExtraButtons
	if previous and previous == installedExtra then return end
	local busy = false
	installedExtra = function( bot, state, now, buttons )
		if previous and not busy then
			busy = true
			local ok, result = pcall( previous, bot, state, now, buttons )
			busy = false
			if ok and result then buttons = result end
		end
		-- another module may have chained this wrapper too; run once per tick
		if state.sbExtraDone == now then return buttons end
		state.sbExtraDone = now
		return ExtraButtons( bot, state, now, buttons )
	end
	S.BotExtraButtons = installedExtra
end
InstallExtraButtons()
hook.Add( "Initialize", "Terror.SurvivorCombat", InstallExtraButtons )

--------------------------------------------------------------------------------------------------------------
-- Reactive behaviours
--------------------------------------------------------------------------------------------------------------
-- SurvivorAttack while blinded by vomit: flail the view and shove
S.RegisterBotBehavior( {
	name = "SurvivorReactToVomitOnMe",
	priority = -5,
	Update = function( bot, state, now )
		return S.IsBlindedByVomit( bot )
	end,
	View = function( bot, state, now )
		if now >= ( state.sbFlailAt or 0 ) or not state.sbFlailView then
			state.sbFlailAt = now + Rand( 0.5, 1 )
			state.sbFlailView = Angle( Rand( -20, 20 ), bot:EyeAngles().y + Rand( -90, 90 ), 0 )
		end
		return state.sbFlailView
	end,
	Buttons = function( bot, state, now )
		if dontBash:GetBool() or now < ( state.sbBlindShove or 0 ) then return 0 end
		state.sbBlindShove = now + Rand( 0.5, 1 )
		return IN_ATTACK2
	end,
} )

-- SurvivorAttack: step aside when a friend blocks the line of fire
S.RegisterBotBehavior( {
	name = "SurvivorAttackSidestep",
	priority = -10,
	Update = function( bot, state, now )
		return now < ( state.sbSidestepUntil or 0 ) and IsValid( state.target ) and not state.rescue and not state.assist
	end,
	Move = function( bot, state, now )
		local right = bot:GetRight()
		right.z = 0
		local dir = right:GetNormalized() * ( state.sbSidestepRight and 1 or -1 )
		if S.BotCanWalkTo( bot, bot:GetPos() + dir * 25 ) then return dir, false, nil end
		if S.BotCanWalkTo( bot, bot:GetPos() - dir * 25 ) then
			state.sbSidestepRight = not state.sbSidestepRight
			return -dir, false, nil
		end
	end,
} )

-- SurvivorAttack: walk up to the victim with a melee weapon (sb_melee_approach_victim)
S.RegisterBotBehavior( {
	name = "SurvivorMeleeApproach",
	priority = -20,
	Update = function( bot, state, now )
		if not meleeApproach:GetBool() or not Terror.IsAlive( state.target ) or state.rescue then return false end
		local weapon = bot:GetActiveWeapon()
		return IsValid( weapon ) and ( weapon.L4DMelee or weapon.L4DChainsaw ) and Classify( state.target ) ~= "Tank" or false
	end,
	Move = function( bot, state, now )
		return S.BotFollow( bot, state, now, state.target, 40 )
	end,
} )

-- SurvivorBot::AcknowledgeFriendsAttention: look back at the human for a moment
S.RegisterBotBehavior( {
	name = "SurvivorAcknowledgeAttention",
	priority = -100,
	Update = function( bot, state, now )
		return IsValid( state.sbAttentionLook ) and now < ( state.sbAttentionUntil or 0 ) and not state.combat
	end,
	View = function( bot, state, now )
		local looker = state.sbAttentionLook
		if IsValid( looker ) then return ( looker:EyePos() - bot:EyePos() ):Angle() end
	end,
} )
