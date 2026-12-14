-- SurvivorBot behaviours ported from game/server/terror/survivorbot/survivorbehavior:
-- SurvivorBehavior event responses (OnInjured, OnSight, OnPickUp, OnShoved, OnSpokeConcept, OnNavAreaChanged),
-- SurvivorLiberateBesiegedFriend (+ SurvivorDislodgeVictim / SurvivorDispatchEnemy), SurvivorEscapeFlames / SurvivorEscapeSpit,
-- SurvivorEscapeLadderAmbush, SurvivorCloseDoor, SurvivorUseObject (SurvivorBot::InteractWithUsables) and
-- SurvivorAttractForItemGive / SurvivorGiveItem, layered on the brain through S.RegisterBotBehavior.
if not Terror or not Terror.Survivor then return end
local S = Terror.Survivor
if not S.RegisterBotBehavior then return end

local function Cvar( name, default, flags, help )
	return CreateConVar( name, default, flags, help )
end
local hindranceRange = Cvar( "sb_hindrance_range", "150", FCVAR_CHEAT )
local veryCloseRange = Cvar( "sb_threat_very_close_range", "150", FCVAR_CHEAT )
local reactionVersus = Cvar( "sb_friend_immobilized_reaction_time_vs", "0.5", FCVAR_CHEAT, "How quickly a SurvivorBot realizes a friend has been Pounced or Tongued" )
local reviveDistance = Cvar( "sb_revive_friend_distance", "125", FCVAR_CHEAT )
local useButtonRange = Cvar( "sb_use_button_range", "1000", FCVAR_CHEAT )
local giveTimeout = Cvar( "survivor_give_attract_timeout", "12", FCVAR_CHEAT, "How long to try and attract a recipient for an item give before giving up" )
local giveItemCvar = Cvar( "l4d1_survivor_give_item", "0", 0 )

local DMG_ACID_BIT, DMG_BURN_BIT, DMG_SLOWBURN_BIT = DMG_ACID or 1048576, DMG_BURN or 8, DMG_SLOWBURN or 2097152
local FIRE_CLASSES = { entityflame = true, env_fire = true, inferno = true, fire_cracker_blast = true, env_entity_igniter = true }

local function Alive( ent ) return Terror.IsAlive( ent ) end

local function TankInPlay()
	if S.BotTankInPlay then return S.BotTankInPlay() end
	for _, boss in ipairs( Terror.BossList ) do
		if Alive( boss ) then return true end
	end
	return false
end

local function WitchInPlay()
	for ent in pairs( Terror.Music and Terror.Music.Witches or {} ) do
		if Alive( ent ) then return true end
	end
	for _, ent in ipairs( Terror.InfectedList ) do
		if S.IsWitch( ent ) and Alive( ent ) then return true end
	end
	return false
end

local function Allies( except )
	local list = {}
	for _, ply in ipairs( player.GetAll() ) do
		if ply ~= except and ply:Alive() and S.IsAlly( ply ) then list[ #list + 1 ] = ply end
	end
	return list
end

local function Visible( bot, ent )
	if not IsValid( ent ) then return false end
	if S.BotClearShot then return S.BotClearShot( bot, ent, ent:WorldSpaceCenter() ) end
	local tr = util.TraceLine( { start = bot:GetShootPos(), endpos = ent:WorldSpaceCenter(), filter = bot, mask = MASK_SHOT } )
	return not tr.Hit or tr.Entity == ent
end

local function Facing( bot, view, point, limit )
	local to = point - bot:GetShootPos()
	if to:LengthSqr() < 1 then return true end
	return to:GetNormalized():Dot( view:Forward() ) > limit
end

local function Wielding( bot, test )
	local weapon = bot:GetActiveWeapon()
	return IsValid( weapon ) and test( weapon )
end
local function IsMeleeWeapon( weapon ) return weapon.L4DMelee == true or weapon:GetClass() == S.Chainsaw end

local function Speak( bot, concept, subject )
	if S.Speak then return S.Speak( bot, concept, IsValid( subject ) and S.SpeechSubject( subject ) or nil ) end
end

-- SurvivorBot::IsAvailable: not busy fighting, helping or being helped
local function IsAvailable( bot, state, now )
	return not state.combat and not state.assist and not state.rescue and not S.GetAction( bot ) and not S.IsPatient( bot )
		and now - S.LastHurt( bot ) >= 1 and not ( S.BotMountedGun and S.BotMountedGun( bot ) )
end

local function HumanInfected()
	for _, ply in ipairs( player.GetAll() ) do
		if not ply:IsBot() and Terror.IsInfectedTeam and Terror.IsInfectedTeam( ply ) then return true end
	end
	return false
end

--------------------------------------------------------------------------------------------------------------
-- Queries exposed to the brain and other extensions
--------------------------------------------------------------------------------------------------------------
-- SurvivorBot::SaveFriendsInImmediateTrouble: versus uses its own immobilized-friend reaction time
function S.BotVersusReaction()
	if HumanInfected() then return reactionVersus:GetFloat() end
end

function S.BotReviveRange() return reviveDistance:GetFloat() end

-- SurvivorBehavior::ShouldHurry (plus the escape/liberate overrides)
function S.BotShouldHurry( bot )
	local state = bot.L4DSurvivorBot
	if not state then return false end
	local now = CurTime()
	if ( state.hurryUntil or 0 ) > now or state.escape or state.liberate then return true end
	return HumanInfected()
end

-- SurvivorBehavior::IsHindrance: should the bot wait for 'blocker' across its path?
function S.BotIsHindrance( bot, blocker )
	local state = bot.L4DSurvivorBot
	if not state or state.escape or state.liberate or HumanInfected() then return false end
	if not IsValid( blocker ) or bot:GetPos():DistToSqr( blocker:GetPos() ) > hindranceRange:GetFloat() ^ 2 then return false end
	if blocker:IsPlayer() and S.IsAlly( blocker ) then return false end
	if S.BotIsNearCheckpoint and S.BotIsNearCheckpoint( bot ) then return false end
	if blocker:IsPlayer() and Terror.Tank and Terror.Tank.IsTank and Terror.Tank.IsTank( blocker ) or S.IsWitch( blocker ) then return false end
	for _, threat in ipairs( state.threats or {} ) do
		if threat.ent == blocker then return not threat.tank end
	end
	return false
end

function S.BotFlashlightInhibited( bot )
	local state = bot.L4DSurvivorBot
	return state ~= nil and ( state.flashlightOffUntil or 0 ) > CurTime()
end

-- CDirector::L4D1SurvivorGiveItem (script hook): the next idle L4D1 survivor bot hands out an item
local giveRequested, givenOnce = false, {}
function S.L4D1SurvivorGiveItem() giveRequested = true end
hook.Add( "PostCleanupMap", "Terror.SurvivorBehaviors", function() giveRequested, givenOnce = false, {} end )

-- the IIntention::AddThreat equivalent: a bot told about / hurt by an enemy recognizes it even outside its view cone
local function AddThreat( bot, ent, seconds )
	local state = bot.L4DSurvivorBot
	if not state or not IsValid( ent ) then return end
	state.addedThreats = state.addedThreats or setmetatable( {}, { __mode = "k" } )
	state.addedThreats[ ent ] = CurTime() + ( seconds or 10 )
end
S.BotAddThreat = AddThreat

local previousNotice = S.BotNotice
function S.BotNotice( bot, state, ent, distance, dot, seen, now, ... )
	if previousNotice then seen = previousNotice( bot, state, ent, distance, dot, seen, now, ... ) end
	if not seen and state.addedThreats and ( state.addedThreats[ ent ] or 0 ) > now and Visible( bot, ent ) then return true end
	return seen
end

-- SurvivorBot::OnFavorGiven / IsFriendInMyDebt
local function Favor( bot, friend )
	local state = IsValid( bot ) and bot.L4DSurvivorBot
	if not state or not IsValid( friend ) then return end
	state.favors = state.favors or setmetatable( {}, { __mode = "k" } )
	state.favors[ friend ] = CurTime() + 10
end
S.BotOnFavorGiven = Favor

local function InMyDebt( state, friend )
	return state.favors ~= nil and ( state.favors[ friend ] or 0 ) > CurTime()
end

--------------------------------------------------------------------------------------------------------------
-- Damage events: OnInjured, OnIgnite, OnEnteredSpit, witch attackers
--------------------------------------------------------------------------------------------------------------
local witchAttacker = setmetatable( {}, { __mode = "k" } )

local function MarkDamage( state, pos, now )
	local spots = state.damageSpots or {}
	state.damageSpots = spots
	for i = #spots, 1, -1 do
		if now - spots[ i ].time > 5 then table.remove( spots, i ) end
	end
	if #spots >= 8 then table.remove( spots, 1 ) end
	spots[ #spots + 1 ] = { pos = pos, time = now }
end

hook.Add( "PostEntityTakeDamage", "Terror.SurvivorBehaviors", function( victim, damage, took )
	if not took or not IsValid( victim ) or not victim:IsPlayer() or not S.IsAlly( victim ) then return end
	local attacker, inflictor = damage:GetAttacker(), damage:GetInflictor()
	if S.IsWitch( attacker ) then witchAttacker[ victim ] = attacker end
	local state = victim.L4DSurvivorBot
	if not state then return end
	local now = CurTime()
	local class = IsValid( inflictor ) and inflictor:GetClass() or ""
	if damage:IsDamageType( DMG_ACID_BIT ) or class:find( "spit", 1, true ) or class == "insect_swarm" then
		state.spitAt = now
		MarkDamage( state, victim:GetPos(), now )
	elseif damage:IsDamageType( DMG_BURN_BIT ) or damage:IsDamageType( DMG_SLOWBURN_BIT ) or FIRE_CLASSES[ class ] then
		state.burnAt = now
		MarkDamage( state, victim:GetPos(), now )
	end
	local enemy = IsValid( attacker ) and attacker ~= victim and attacker ~= game.GetWorld() and not S.IsAlly( attacker )
	-- SurvivorBehavior::OnInjured: attacked on a ladder -> get off; attacked by an infected -> attend to it
	if enemy and victim:GetMoveType() == MOVETYPE_LADDER then state.ladderAmbush = true end
	if enemy and ( attacker:IsNPC() or attacker:IsNextBot() or ( attacker:IsPlayer() and Terror.IsInfectedTeam( attacker ) ) ) then
		AddThreat( victim, attacker, 10 )
	end
end )

--------------------------------------------------------------------------------------------------------------
-- SurvivorBehavior event reactions that don't take over the bot (OnSight warn, flashlight)
--------------------------------------------------------------------------------------------------------------
local INTENSE = 2
S.RegisterBotBehavior( {
	name = "Reactions", priority = 1000,
	Update = function( bot, state, now )
		-- OnSight: "if we see a lot of Infected, warn the team"
		if now >= ( state.nextWarnIncoming or 0 ) then
			local count = 0
			for _, threat in ipairs( state.threats or {} ) do
				local ent = threat.ent
				local body = IsValid( ent ) and ent.GetBodyInterface and ent:GetBodyInterface()
				if body and body.IsArousal and body:IsArousal( NB and NB.INTENSE or INTENSE ) then count = count + 1 end
			end
			if count >= 8 then
				state.nextWarnIncoming = now + 1
				if S.QueueSpeech then S.QueueSpeech( bot, "SurvivorBotWarnIncoming", math.Rand( 0.5, 1 ), nil, 2 ) end
			end
		end
		local inhibited = ( state.flashlightOffUntil or 0 ) > now
		if inhibited and bot:FlashlightIsOn() then
			bot:Flashlight( false )
			state.flashlightWasOn = true
		elseif not inhibited and state.flashlightWasOn then
			-- SurvivorBehavior::OnResume: FlashlightTurnOn
			state.flashlightWasOn = nil
			bot:Flashlight( true )
		end
		return false
	end,
} )

--------------------------------------------------------------------------------------------------------------
-- SurvivorEscapeLadderAmbush: jump backwards off the ladder while being hit on it
--------------------------------------------------------------------------------------------------------------
S.RegisterBotBehavior( {
	name = "EscapeLadderAmbush", priority = 95,
	Update = function( bot, state, now )
		if not state.ladderAmbush then return false end
		if bot:GetMoveType() ~= MOVETYPE_LADDER then
			state.ladderAmbush = nil
			return false
		end
		return true
	end,
	Move = function( bot, state, now )
		local back = -bot:EyeAngles():Forward()
		back.z = 0
		return back:GetNormalized(), true
	end,
	Buttons = function() return bit.bor( IN_JUMP, IN_BACK ) end,
} )

--------------------------------------------------------------------------------------------------------------
-- SurvivorEscapeFlames / SurvivorEscapeSpit
--------------------------------------------------------------------------------------------------------------
local function DamagingArea( area, state, now )
	if area.IsDamaging and area:IsDamaging() then return true end
	local center = area:GetCenter()
	if S.IsInHazard and S.IsInHazard( center, 0 ) then return true end
	for _, spot in ipairs( state.damageSpots or {} ) do
		if now - spot.time < 3 and ( center:DistToSqr( spot.pos ) < 100 ^ 2 or area:Contains( spot.pos ) ) then return true end
	end
	return false
end

-- EscapeFlamesScan / EscapeSpitScan: nearest non-damaging area; flames also spread survivors out (1 per 50x50)
local function FindSafeSpot( bot, state, now, spit )
	local origin = bot:GetPos()
	local best, bestCost
	for _, area in ipairs( navmesh.Find( origin, spit and 1200 or 1000, 200, 200 ) or {} ) do
		if IsValid( area ) and not DamagingArea( area, state, now ) then
			local center = area:GetCenter()
			local cost = center:Distance( origin )
			if not spit then
				local occupants = 0
				for _, other in ipairs( Allies( bot ) ) do
					if area:Contains( other:GetPos() ) then occupants = occupants + 1 end
				end
				local capacity = math.max( 1, area:GetSizeX() * area:GetSizeY() / ( 50 * 50 ) )
				cost = cost + 200 * occupants / capacity
			end
			if not bestCost or cost < bestCost then best, bestCost = center, cost end
		end
	end
	return best
end

S.RegisterBotBehavior( {
	name = "EscapeFlames", priority = 90,
	Update = function( bot, state, now )
		local burning = bot:IsOnFire() or now - ( state.burnAt or -100 ) < 0.75
		local inSpit = now - ( state.spitAt or -100 ) < 1
		local escape = state.escape
		if not escape then
			if not burning and not inSpit then return false end
			escape = { spit = inSpit and not burning, hotAt = now, retry = 0 }
			state.escape = escape
			Speak( bot, "SurvivorBotEscapingFlames" )
		end
		if inSpit and not escape.spit and not burning then escape.spit = true end
		local hot = escape.spit and inSpit or ( not escape.spit and burning )
		if hot then
			escape.hotAt = now
			local moving = bot:GetVelocity():Length2DSqr() > 10 ^ 2
			if ( not moving or not escape.goal or escape.goalDamaging ) and now >= escape.retry then
				escape.goal, escape.retry = FindSafeSpot( bot, state, now, escape.spit ), now + 1
				escape.goalDamaging = nil
			end
		else
			escape.goal = nil
			-- wait for a moment before moving on
			if now - escape.hotAt > ( escape.spit and 6 or 3 ) then
				state.escape = nil
				Speak( bot, escape.spit and "SurvivorBotHasEscapedSpit" or "SurvivorBotHasEscapedFlames" )
				return false
			end
		end
		return true
	end,
	Move = function( bot, state, now )
		local escape = state.escape
		if not escape or not escape.goal and now - escape.hotAt > 0.75 then return end
		if escape.goal then return S.BotFollow( bot, state, now, escape.goal, 40 ) end
		-- no way out: back up away from where it hurts
		local spots = state.damageSpots
		local spot = spots and spots[ #spots ]
		if spot and S.BotRetreat then return S.BotRetreat( bot, spot.pos ) end
		local back = -bot:EyeAngles():Forward()
		back.z = 0
		return back:GetNormalized()
	end,
	Stop = function( bot, state )
		if state.escape then state.escape = nil end
	end,
} )

--------------------------------------------------------------------------------------------------------------
-- SurvivorBot::SaveFriendsInImmediateTrouble -> SurvivorLiberateBesiegedFriend (+ DislodgeVictim / DispatchEnemy)
--------------------------------------------------------------------------------------------------------------
local PIN_ORDER = { pounce = 1, tongue = 2, choke = 2, pummel = 3, jockey = 4 }
local PIN_SPEECH = { pounce = "SurvivorBotMoveToSavePouncedFriend", tongue = "SurvivorBotMoveToSaveTonguedFriend",
	choke = "SurvivorBotMoveToSaveTonguedFriend", pummel = "SurvivorBotMoveToSavePummeledFriend" }
local TONGUE = { tongue = true, choke = true }
local DISLODGE_ON_SHOVE = { tongue = true, choke = true, pounce = true }

local function FindCaptive( bot, now )
	-- highest priority is saving friends from witches
	if not TankInPlay() then
		local human, down
		for victim, witch in pairs( witchAttacker ) do
			if not IsValid( victim ) or not S.IsDowned( victim ) or not Alive( witch ) then
				witchAttacker[ victim ] = nil
			elseif victim ~= bot and S.IsAlly( victim ) and ( not S.IsWitchAngry or S.IsWitchAngry( witch ) ) then
				if victim:IsBot() then down = down or victim else human = human or victim end
			end
		end
		local victim = human or down
		if victim then return { victim = victim, kind = "witch", enemy = witchAttacker[ victim ] } end
	end
	local reaction = S.BotRescueReaction and S.BotRescueReaction() or 1
	local best, bestOrder, bestDist
	for victim, pin in pairs( S.GetPins() ) do
		local order = PIN_ORDER[ pin.kind ]
		if order and victim ~= bot and IsValid( victim ) and S.GetPinned( victim ) and S.IsAlly( victim )
			and ( order > 2 or now - pin.start > reaction ) then
			local distance = bot:GetPos():DistToSqr( victim:GetPos() )
			if distance < 1500 ^ 2 and ( not bestOrder or order < bestOrder or ( order == bestOrder and distance < bestDist ) ) then
				best, bestOrder, bestDist = { victim = victim, kind = pin.kind, enemy = pin.attacker }, order, distance
			end
		end
	end
	return best
end

local function ThreatClass( state, ent )
	for _, threat in ipairs( state.threats or {} ) do
		if threat.ent == ent then return threat.class, threat end
	end
end

S.RegisterBotBehavior( {
	name = "LiberateBesiegedFriend", priority = 60,
	Update = function( bot, state, now )
		if now < ( state.liberateRetry or 0 ) then return false end
		local captive = FindCaptive( bot, now )
		local lib = state.liberate
		if lib and ( not captive or captive.victim ~= lib.victim or captive.kind ~= lib.kind ) then lib = nil end
		if not captive or not captive.victim:Alive() then
			state.liberate = nil
			return false
		end
		if not lib then
			lib = { victim = captive.victim, kind = captive.kind, start = now }
			state.liberate = lib
			if captive.kind == "witch" then Speak( bot, "SurvivorBotMovingToReviveFriend", captive.victim )
			elseif PIN_SPEECH[ captive.kind ] then Speak( bot, PIN_SPEECH[ captive.kind ], captive.victim ) end
		end
		lib.enemy = captive.enemy
		-- OnInjured: "Ouch! I have to defend myself!"
		if S.LastHurt( bot ) > lib.start and S.GetTotalHealth( bot ) < 50 then
			state.liberate, state.liberateRetry = nil, now + 3
			return false
		end
		local victim = lib.victim
		lib.view, lib.moving = nil, true
		local melee = Wielding( bot, IsMeleeWeapon )
		if lib.phase then
			lib.moving = false
			if now >= lib.phaseUntil then
				state.liberate, state.liberateRetry = nil, now + 1
				return false
			end
			if lib.phase == "dispatch" then
				if not Alive( lib.enemy ) then
					state.liberate = nil
					return false
				end
				lib.view = lib.enemy:WorldSpaceCenter()
			else
				lib.view = victim:WorldSpaceCenter()
			end
			return true
		end
		local rescueDist = 50
		if melee and lib.kind ~= "witch" then rescueDist = 24
		elseif lib.kind == "witch" and bot:GetPos().z - victim:GetPos().z >= 12 then rescueDist = 24 end
		local distance = bot:GetPos():Distance( victim:GetPos() )
		if distance < rescueDist then
			if TONGUE[ lib.kind ] and now >= ( lib.nextShove or 0 ) then
				lib.wantShove, lib.nextShove = true, now + math.Rand( 1, 2 )
			end
			if lib.wantShove then lib.view = victim:WorldSpaceCenter() end
			if ( now - S.LastHurt( victim ) > 1.5 or not victim:IsBot() ) and Visible( bot, victim ) then
				-- reached our besieged friend: dispatch the witch / charger, or dislodge the attacker
				lib.phase = ( lib.kind == "witch" or lib.kind == "pummel" ) and "dispatch" or "dislodge"
				lib.phaseUntil = now + ( lib.phase == "dispatch" and 8 or 2 )
				lib.moving = false
			end
		elseif TONGUE[ lib.kind ] and IsValid( lib.enemy ) and math.abs( lib.enemy:GetPos().z - victim:GetPos().z ) > 60 then
			local class = ThreatClass( state, state.target )
			if not ( class and class ~= "Smoker" ) and not TankInPlay() and not WitchInPlay() then
				lib.view = lib.enemy:WorldSpaceCenter()
			end
		elseif distance < 300 and Visible( bot, victim ) then
			local threat = Alive( state.target ) and state.target
			if threat then
				lib.view = threat:WorldSpaceCenter()
				if now - ( state.lastFire or -100 ) < 1 and not melee then lib.moving = false end
			end
			local dangerous = threat and ( threat:GetPos():DistToSqr( victim:GetPos() ) < veryCloseRange:GetFloat() ^ 2
				or threat:GetPos():DistToSqr( bot:GetPos() ) < veryCloseRange:GetFloat() ^ 2 )
			if not dangerous and now - S.LastHurt( victim ) > 1.5 then
				lib.phase = ( lib.kind == "witch" or lib.kind == "pummel" ) and "dispatch" or "dislodge"
				lib.phaseUntil = now + ( lib.phase == "dispatch" and 8 or 2 )
			end
		end
		lib.rescueDist = rescueDist
		return true
	end,
	Move = function( bot, state, now )
		local lib = state.liberate
		if not lib or not lib.moving then return end
		if lib.phase == "dislodge" then return S.BotFollow( bot, state, now, lib.victim, 60 ) end
		return S.BotFollow( bot, state, now, lib.victim, lib.rescueDist or 50 )
	end,
	View = function( bot, state, now )
		local lib = state.liberate
		if lib and lib.view then return ( lib.view - bot:GetShootPos() ):Angle() end
	end,
	Buttons = function( bot, state, now, view )
		local lib = state.liberate
		if not lib or not IsValid( lib.victim ) then return 0 end
		if lib.phase == "dispatch" then
			-- SurvivorDispatchEnemy: tap the trigger at the enemy
			lib.fire = not lib.fire
			return lib.fire and IN_ATTACK or 0
		end
		local center = lib.victim:WorldSpaceCenter()
		if ( lib.wantShove or lib.phase == "dislodge" ) and bot:GetShootPos():DistToSqr( center ) < 75 ^ 2 and Facing( bot, view, center, 0.9 ) then
			lib.wantShove = nil
			return IN_ATTACK2
		end
		return 0
	end,
	Stop = function( bot, state ) state.liberate = nil end,
} )

-- CTerrorPlayer::OnShovedBySurvivor: a shove knocks a Smoker's tongue / a Hunter off the friend (DislodgeVictim relies on it)
hook.Add( "L4DSurvivorShovedFriend", "Terror.SurvivorBehaviors", function( target, shover )
	local pin = S.GetPinned( target ) and S.GetPins()[ target ]
	if pin and DISLODGE_ON_SHOVE[ pin.kind ] then
		S.ClearPinned( target )
		Favor( shover, target )
	end
end )

--------------------------------------------------------------------------------------------------------------
-- SurvivorBehavior::OnNavAreaChanged -> SurvivorCloseDoor (checkpoint doors belong to the campaign logic)
--------------------------------------------------------------------------------------------------------------
local DOOR_CLOSED, DOOR_OPEN = 0, 2
local function DoorState( door )
	return door:GetInternalVariable( "m_eDoorState" )
end

local function IsCheckpointDoor( door )
	if S.IsCheckpointDoor then return S.IsCheckpointDoor( door ) end
	if door.L4DCheckpointDoor then return true end
	local name, model = string.lower( door:GetName() or "" ), string.lower( door:GetModel() or "" )
	return name:find( "checkpoint", 1, true ) ~= nil or model:find( "checkpoint", 1, true ) ~= nil
end

local function TrackDoors( bot, state, now )
	local seen = state.doorsSeen or setmetatable( {}, { __mode = "k" } )
	state.doorsSeen = seen
	local origin = bot:GetPos()
	for _, door in ipairs( ents.FindInSphere( origin, 80 ) ) do
		if door:GetClass() == "prop_door_rotating" and not seen[ door ] then
			local dir = door:GetPos() - origin
			dir.z = 0
			if dir:LengthSqr() > 1 then seen[ door ] = { dir = dir:GetNormalized(), time = now } end
		end
	end
	for door, info in pairs( seen ) do
		if not IsValid( door ) or now - info.time > 30 then
			seen[ door ] = nil
		else
			local past = ( origin - door:GetPos() ):Dot( info.dir )
			if past > 60 then
				seen[ door ] = nil
				-- is the whole team through the door?
				local through = true
				for _, other in ipairs( Allies( bot ) ) do
					if ( other:GetPos() - door:GetPos() ):Dot( info.dir ) <= 0 then through = false break end
				end
				if through then state.closeDoor = { door = door, at = now + math.Rand( 0.5, 0.7 ) } end
			elseif past < -150 then
				seen[ door ] = nil
			end
		end
	end
end

S.RegisterBotBehavior( {
	name = "CloseDoor", priority = 20,
	Update = function( bot, state, now )
		TrackDoors( bot, state, now )
		local plan = state.closeDoor
		if not plan then return false end
		local door = plan.door
		-- if we've fallen behind, give up on going back to close doors
		local leader = IsValid( state.leader ) and state.leader ~= bot and state.leader
		if state.combat or ( leader and leader:GetPos():DistToSqr( bot:GetPos() ) > 750 ^ 2 ) or not IsValid( door ) or plan.done then
			state.closeDoor = nil
			return false
		end
		if not plan.giveUp then
			if now < plan.at or not IsAvailable( bot, state, now ) then return false end
			if DoorState( door ) ~= DOOR_OPEN or door.m_infectedDoorBroken or IsCheckpointDoor( door ) then
				state.closeDoor = nil
				return false
			end
			plan.giveUp = now + 5
			Speak( bot, "SurvivorBotMovingToCloseDoorBehindUs" )
		end
		if now >= plan.giveUp or DoorState( door ) == DOOR_CLOSED then
			state.closeDoor = nil
			return false
		end
		return true
	end,
	Move = function( bot, state, now )
		local plan = state.closeDoor
		if plan and IsValid( plan.door ) then return S.BotFollow( bot, state, now, plan.door:WorldSpaceCenter(), 80 ) end
	end,
	View = function( bot, state, now )
		local plan = state.closeDoor
		if not plan or not IsValid( plan.door ) then return end
		local point = plan.door:WorldSpaceCenter()
		if bot:GetPos():DistToSqr( point ) < 200 ^ 2 then return ( point - bot:GetShootPos() ):Angle() end
	end,
	Buttons = function( bot, state, now, view )
		local plan = state.closeDoor
		if not plan or plan.done or not IsValid( plan.door ) then return 0 end
		local door, point = plan.door, plan.door:WorldSpaceCenter()
		if bot:GetPos():DistToSqr( point ) < 100 ^ 2 and DoorState( door ) == DOOR_OPEN and Facing( bot, view, point, 0.7 ) then
			plan.done = true
			if hook.Run( "PlayerUse", bot, door ) ~= false then door:Use( bot, bot, USE_ON, 0 ) end
			Speak( bot, "SurvivorBotClosingDoorBehindUs" )
		end
		return 0
	end,
} )

--------------------------------------------------------------------------------------------------------------
-- SurvivorBot::InteractWithUsables -> SurvivorUseObject: an all-bot team presses buttons to move the plot along
--------------------------------------------------------------------------------------------------------------
local USE_RANGE = 75

local function UsePoint( bot, object )
	if object.NearestPoint then return object:NearestPoint( bot:WorldSpaceCenter() ) end
	return object:WorldSpaceCenter()
end

local function AnyHumanSurvivor()
	for _, ply in ipairs( Allies() ) do
		if not ply:IsBot() then return true end
	end
	return false
end

local function NearestButton( bot, range )
	local best, bestDist
	for _, button in ipairs( ents.FindByClass( "func_button" ) ) do
		local d = bot:GetPos():DistToSqr( button:WorldSpaceCenter() )
		if d < range ^ 2 and ( not bestDist or d < bestDist ) then best, bestDist = button, d end
	end
	return best
end

S.RegisterBotBehavior( {
	name = "UseObject", priority = 10,
	Update = function( bot, state, now )
		local plan = state.useObject
		if not plan then
			if now < ( state.nextUsable or 0 ) or not IsAvailable( bot, state, now ) then return false end
			state.nextUsable = now + math.Rand( 3, 5 )
			if AnyHumanSurvivor() or TankInPlay() then return false end
			local range = useButtonRange:GetFloat()
			local button = NearestButton( bot, range )
			if not button then return false end
			local center = button:WorldSpaceCenter()
			local area = navmesh.GetNearestNavArea( center, false, 2 * range, false, false )
			if not area then return false end
			state.nextUsable = now + math.Rand( 20, 30 )
			plan = { target = button, pos = area:GetClosestPointOnArea( center ) or center, start = now }
			state.useObject = plan
		end
		local object = plan.target
		local owner = IsValid( object ) and object:GetOwner()
		local threat = Alive( state.target ) and state.target
		if not IsValid( object ) or ( IsValid( owner ) and owner:IsPlayer() )
			or ( threat and threat:GetPos():DistToSqr( bot:GetPos() ) < veryCloseRange:GetFloat() ^ 2 )
			or ( plan.usedAt and now - plan.usedAt >= 1 ) or ( not plan.usedAt and now - plan.start > 20 ) then
			state.useObject = nil
			return false
		end
		return true
	end,
	Move = function( bot, state, now )
		local plan = state.useObject
		if not plan or plan.usedAt then return end
		local point = UsePoint( bot, plan.target )
		if bot:GetShootPos():DistToSqr( point ) < USE_RANGE ^ 2 or bot:GetPos():DistToSqr( point ) < USE_RANGE ^ 2 then return end
		return S.BotFollow( bot, state, now, plan.pos, 24 )
	end,
	View = function( bot, state, now )
		local plan = state.useObject
		if not plan or not IsValid( plan.target ) then return end
		local point = UsePoint( bot, plan.target )
		if bot:GetShootPos():DistToSqr( point ) < USE_RANGE ^ 2 or bot:GetPos():DistToSqr( point ) < USE_RANGE ^ 2 then
			return ( point - bot:GetShootPos() ):Angle()
		end
	end,
	Buttons = function( bot, state, now, view )
		local plan = state.useObject
		if not plan or plan.usedAt or not IsValid( plan.target ) then return 0 end
		local object = plan.target
		local point = UsePoint( bot, object )
		if ( bot:GetShootPos():DistToSqr( point ) < USE_RANGE ^ 2 or bot:GetPos():DistToSqr( point ) < USE_RANGE ^ 2 )
			and Facing( bot, view, point, 0.7 ) then
			plan.usedAt = now
			if hook.Run( "PlayerUse", bot, object ) ~= false then object:Use( bot, bot, USE_ON, 0 ) end
		end
		return 0
	end,
} )

--------------------------------------------------------------------------------------------------------------
-- L4D1 survivor bots: SurvivorAttractForItemGive -> SurvivorGiveItem
--------------------------------------------------------------------------------------------------------------
local SHORT_RANGE, MEDIUM_RANGE = 450, 800
local GRENADES = { "weapon_l4d2_molotov", "weapon_l4d2_vomitjar", "weapon_l4d2_pipe_bomb" }

local function Exists( class ) return class ~= nil and weapons.GetStored( class ) ~= nil end

local function FindRecipient( bot )
	local best, bestDot, closeSq = nil, -1, math.huge
	local eye = bot:EyePos()
	for _, other in ipairs( Allies( bot ) ) do
		if not Terror.IsIncapacitated( other ) then
			local to = eye - other:EyePos()
			local rangeSq = to:LengthSqr()
			if rangeSq <= MEDIUM_RANGE ^ 2 and not ( rangeSq > SHORT_RANGE ^ 2 and ( bestDot > -1 or rangeSq >= closeSq ) ) then
				local ok = true
				if rangeSq < SHORT_RANGE ^ 2 then
					-- inside 'short' range, compare how closely they are looking at me
					local dot = to:GetNormalized():Dot( other:GetAimVector() )
					if dot < bestDot then ok = false else bestDot = dot end
				end
				if ok then best, closeSq = other, rangeSq end
			end
		end
	end
	return best, bestDot, closeSq
end

-- SurvivorGiveItem::GetItemToGive
local function ItemToGive()
	local alive, defibs, kits, low = 0, 0, 0, 0
	for _, ply in ipairs( Allies() ) do
		alive = alive + 1
		if ply:HasWeapon( S.Kit ) then kits = kits + 1 end
		if S.Defibrillator and ply:HasWeapon( S.Defibrillator ) then defibs = defibs + 1 end
		if ply:Health() < 50 then low = low + 1 end
	end
	if alive < 4 and defibs <= 0 and not givenOnce.defib and Exists( S.Defibrillator ) then
		givenOnce.defib = true
		return S.Defibrillator
	end
	if low > kits then return S.Kit end
	-- super weapons are linked
	if not givenOnce.super then
		local roll = math.random( 0, 100 )
		if roll < 2 and Exists( S.Chainsaw ) then givenOnce.super = true return S.Chainsaw end
		if roll >= 2 and roll < 4 and Exists( "weapon_l4d2_rifle_m60" ) then givenOnce.super = true return "weapon_l4d2_rifle_m60" end
	end
	local choice = ( { GRENADES[ 1 ], GRENADES[ 2 ], GRENADES[ 3 ], S.Pills, S.Adrenaline } )[ math.random( 1, 5 ) ]
	return Exists( choice ) and choice or S.Pills
end

local function ThrowItem( bot, plan )
	local item = plan.item
	if not IsValid( item ) or item:GetOwner() ~= bot then return end
	local recipient = IsValid( plan.recipient ) and plan.recipient:Alive() and plan.recipient
	local goal = recipient and recipient:GetPos() or ( bot:GetPos() + bot:GetAimVector() * 100 )
	-- find the best info_target to throw the item at
	local bestDot, toRecipient = -1, ( goal - bot:GetPos() ):GetNormalized()
	for _, target in ipairs( ents.FindByName( "throw_item_target" ) ) do
		local dot = toRecipient:Dot( ( target:GetPos() - bot:GetPos() ):GetNormalized() )
		if dot > bestDot then goal, bestDot = target:GetPos(), dot end
	end
	local velocity = ( goal - bot:GetShootPos() ):GetNormalized() * 250 + Vector( 0, 0, 120 )
	bot:DropWeapon( item, goal, velocity )
	-- if we did not throw the item for some reason, destroy it
	if IsValid( item ) and item:GetOwner() == bot then item:Remove() end
end

S.RegisterBotBehavior( {
	name = "AttractAndGiveItem", priority = 15,
	Update = function( bot, state, now )
		local plan = state.giveItem
		if not plan then
			local character = state.character
			if not character or character.cast ~= 1 or character.who == "Manager" then return false end
			if now < ( state.nextGiveCheck or 0 ) or not IsAvailable( bot, state, now ) then return false end
			state.nextGiveCheck = now + math.Rand( 1, 2 )
			local claim = giveItemCvar:GetBool()
			if not claim and giveRequested and bot:GetVelocity():Length2DSqr() < 1 then
				giveRequested, claim = false, true
			end
			if not claim then return false end
			plan = { giveUp = now + giveTimeout:GetFloat(), shout = now + 0.1 }
			state.giveItem = plan
		end
		if plan.throwAt then
			if now >= plan.throwAt then
				ThrowItem( bot, plan )
				state.giveItem = nil
				return false
			end
			return true
		end
		local recipient, dot, rangeSq = FindRecipient( bot )
		local function Give( target )
			local class = ItemToGive()
			local item = bot:Give( class )
			if not IsValid( item ) then state.giveItem = nil return false end
			bot:SelectWeapon( class )
			plan.item, plan.recipient, plan.throwAt = item, target, now + 2
			if S.Speak then S.Speak( bot, "SurvivorBotTakeThisItem", IsValid( target ) and { GiveTarget = S.SpeechSubject( target ).Subject } or nil ) end
			return true
		end
		if now >= plan.giveUp then return Give( nil ) end
		if recipient and rangeSq < SHORT_RANGE ^ 2 and dot > 0.9 then return Give( recipient ) end
		if recipient and now >= plan.shout then
			plan.shout = now + math.Rand( 3, 5 )
			if S.Speak then S.Speak( bot, "SurvivorBotAttractPlayerForThrow", { GiveTarget = S.SpeechSubject( recipient ).Subject } ) end
		end
		return true
	end,
	View = function( bot, state, now )
		local plan = state.giveItem
		local recipient = plan and plan.recipient
		if IsValid( recipient ) then return ( recipient:EyePos() - bot:GetShootPos() ):Angle() end
	end,
	Stop = function( bot, state )
		local plan = state.giveItem
		if plan and IsValid( plan.item ) and plan.item:GetOwner() == bot then plan.item:Remove() end
		state.giveItem = nil
	end,
} )

--------------------------------------------------------------------------------------------------------------
-- SurvivorBehavior::OnSpokeConcept
--------------------------------------------------------------------------------------------------------------
local function ClosestOf( origin, list, test )
	local best, bestDist
	for _, ent in ipairs( list ) do
		if test( ent ) and Alive( ent ) then
			local d = origin:DistToSqr( ent:GetPos() )
			if not bestDist or d < bestDist then best, bestDist = ent, d end
		end
	end
	return best
end

local function OnSpokeConcept( bot, state, them, concept, facts, now )
	local subject = S.SpeechSubject( them )
	if concept == "PlayerAskReady" then
		-- bots are always ready, and agree with whatever the player wants to do
		S.Speak( bot, "SurvivorBotYesReady", subject )
	elseif concept == "PlayerHurrah" then
		S.Speak( bot, "SurvivorBotHurrahAlso", subject )
	elseif concept == "PlayerWarnWitch" then
		local witches = {}
		for ent in pairs( Terror.Music and Terror.Music.Witches or {} ) do witches[ #witches + 1 ] = ent end
		for _, ent in ipairs( Terror.InfectedList ) do witches[ #witches + 1 ] = ent end
		local witch = ClosestOf( bot:GetPos(), witches, S.IsWitch )
		if witch then AddThreat( bot, witch ) end
	elseif concept == "PlayerWarnTank" then
		local tank = ClosestOf( bot:GetPos(), Terror.BossList, function() return true end )
		if tank then AddThreat( bot, tank ) end
	end
	if concept == "PlayerMoveOn" or concept == "PlayerHurryUp" or concept == "PlayerStayTogether" or concept == "PlayerFollowMe" then
		if bot:GetPos():DistToSqr( them:GetPos() ) < 400 ^ 2 then
			S.Speak( bot, "SurvivorBotReassureNearby", subject )
		elseif IsAvailable( bot, state, now ) then
			S.Speak( bot, "SurvivorBotReassureComing", subject )
		end
		-- hustle for a bit
		state.hurryUntil = now + math.Rand( 10, 20 )
	end
	-- if someone says "thank you" and we recently did them a favor, reply "you're welcome"
	if concept == "PlayerThanks" and InMyDebt( state, them ) then
		S.Speak( bot, "SurvivorBotYouAreWelcome", subject )
	end
	if concept == "PlayerKillThatLight" then
		state.flashlightOffUntil = now + math.Rand( 30, 45 )
		S.Speak( bot, "SurvivorBotYesFlashlightOff", subject )
	end
end

hook.Add( "L4DSurvivorSpokeConcept", "Terror.SurvivorBehaviors", function( speaker, concept, facts, requested )
	if not IsValid( speaker ) or not S.IsAlly( speaker ) then return end
	local name = requested or concept
	if concept == "PlayerWarnSpecial" and facts then
		local special = facts.SpecialType or facts.specialtype
		if special == "Tank" or special == "Witch" then name = "PlayerWarn" .. special end
	end
	local now = CurTime()
	for _, bot in ipairs( player.GetBots() ) do
		local state = bot.L4DSurvivorBot
		if bot ~= speaker and state and bot:Alive() and S.IsAlly( bot ) then OnSpokeConcept( bot, state, speaker, name, facts, now ) end
	end
end )

--------------------------------------------------------------------------------------------------------------
-- Favors and gifts: SurvivorGivePillsToFriend / SurvivorReviveFriend record a favor, SurvivorBehavior::OnPickUp thanks the giver
--------------------------------------------------------------------------------------------------------------
local BELT = { pain_pills = true, adrenaline = true }
local baseUseItem = S.UseItem
function S.UseItem( item, actor, other, requested )
	local class = IsValid( item ) and item:GetClass()
	local gift = other and IsValid( item ) and BELT[ item.L4DSurvivorItem ]
	local lacking
	if gift then
		lacking = {}
		for _, ply in ipairs( Allies( actor ) ) do
			if not ply:HasWeapon( class ) then lacking[ #lacking + 1 ] = ply end
		end
	end
	local result = baseUseItem( item, actor, other, requested )
	if gift and not IsValid( item ) then
		for _, ply in ipairs( lacking ) do
			if ply:HasWeapon( class ) then
				Favor( actor, ply )
				if ply.L4DSurvivorBot and S.QueueSpeech then
					S.QueueSpeech( ply, "SurvivorBotThanksForGift", math.Rand( 1, 2 ), S.SpeechSubject( actor ) )
				end
				break
			end
		end
	end
	return result
end

local baseTryRevive = S.TryRevive
function S.TryRevive( actor, target )
	local action = baseTryRevive( actor, target )
	if action then Favor( actor, target ) end
	return action
end
