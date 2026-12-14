local S = Terror.Survivor
local enabled = CreateConVar( "l4d_survivorbot_vocalize", "1", FCVAR_ARCHIVE, "Use mounted L4D2 talker rules and scenes for SurvivorBots" )
local debug = CreateConVar( "l4d_survivorbot_voice_debug", "0", FCVAR_NONE, "Print selected SurvivorBot concepts, rules and scenes" )
local humanVoices = CreateConVar( "l4d_survivor_human_vocalize", "1", FCVAR_ARCHIVE, "Players using survivor models speak L4D2 talker responses" )
local worldContexts, voices, sceneAvailability, sceneSounds = {}, {}, {}, {}
local responseSystem
local ALIASES = {
	reload = { "PlayerReloading", 1, 7 },
	pain = { "Pain", 2, 1 },
	down = { "PlayerIncapacitated", 4, 2 },
	revive = { "PlayerReviveFriend", 3, 5 },
	being_revived = { "ReviveFriendDown", 3, 4 },
	revived = { "RevivedByFriend", 3, 4 },
	heal = { "PlayerHealingOther", 2, 5 },
	pills = { "EatPills", 2, 6 },
	kill = { "KilledZombie", 1, 12 },
	death = { "PlayerDeath", 5, 2 },
}
local SPECIALS = { tank = "Tank", boomer = "Boomer", charger = "Charger", hunter = "Hunter",
	jockey = "Jockey", smoker = "Smoker", spitter = "Spitter", witch = "Witch" }

local function Voice( ply )
	local state = voices[ ply ]
	if not state then
		state = { next = {}, once = {}, contexts = {}, pending = {}, spotted = {}, finish = 0, priority = 0, serial = 0 }
		voices[ ply ] = state
	end
	return state
end

local function AddContexts( destination, text )
	for item in ( text or "" ):gmatch( "[^,]+" ) do
		local key, value, duration = item:match( "^%s*([^:]+):([^:]+):?([^:]*)$" )
		if key then
			key = string.lower( string.Trim( key ) )
			duration = tonumber( duration )
			local old = destination[ key ]
			local number = old and ( not old.expires or old.expires > CurTime() ) and tonumber( old.value ) or 0
			if value:sub( 1, 2 ) == "++" then value = tostring( ( number or 0 ) + ( tonumber( value:sub( 3 ) ) or 0 ) )
			elseif value:sub( 1, 2 ) == "--" then value = tostring( ( number or 0 ) - ( tonumber( value:sub( 3 ) ) or 0 ) )
			elseif value:sub( 1, 1 ) == "!" then value = ( number or 0 ) == 0 and "1" or "0" end
			destination[ key ] = { value = value, expires = duration and duration > 0 and CurTime() + duration or nil }
		else
			ErrorNoHalt( "[L4D Survivor responses] Invalid context: " .. item .. "\n" )
		end
	end
end

function S.AddSpeechContext( ply, text )
	AddContexts( IsValid( ply ) and Voice( ply ).contexts or worldContexts, text )
end

local function AppendContexts( facts, contexts, prefix )
	for key, context in pairs( contexts ) do
		if context.expires and context.expires <= CurTime() then contexts[ key ] = nil
		else facts[ prefix .. key ] = context.value end
	end
end

local function Character( ply )
	local state = ply.L4DSurvivorBot
	return state and state.character or S.GetModelCharacter( ply )
end

-- SurvivorBots always talk; humans talk when they wear a survivor model
local function CanSpeak( ply )
	if not IsValid( ply ) or not ply:IsPlayer() or Terror.IsInfectedTeam( ply ) or not enabled:GetBool() then return false end
	if ply.L4DSurvivorBot then return true end
	return humanVoices:GetBool() and S.GetModelCharacter( ply ) ~= nil
end
S.CanSpeak = CanSpeak

-- scenes/<Who>/<Line>.vcd speaks the soundscript <Who>_<Line> (L4D1 cast: Player.<Who>_<Line>). Playing that
-- directly avoids scenes.image, which GMod can't read, and works on FakeClients.
local function SceneSound( scene )
	local key = string.lower( scene )
	local cached = sceneSounds[ key ]
	if cached ~= nil then return cached or nil end
	local who, line = string.match( key, "scenes[/\\]([^/\\]+)[/\\]([^/\\]+)%.vcd$" )
	local result = false
	if who then
		local text = Terror.ReadL4D2Text( key )
		local param = text and text:match( "event%s+speak%s+\".-\"%s*%{.-param%s+\"([^\"]+)\"" )
		local candidates = { param, who .. "_" .. line, "player." .. who .. "_" .. line }
		for i = 1, 3 do
			local name = candidates[ i ] and Terror.ResolveSoundName( candidates[ i ] )
			if name and sound.GetProperties( name ) then result = name break end
		end
		if not result then
			local wave = "player/survivor/voice/" .. who .. "/" .. line .. ".wav"
			if file.Exists( "sound/" .. wave, "GAME" ) then result = wave end
		end
	end
	sceneSounds[ key ] = result
	return result or nil
end
S.SceneSound = SceneSound

local function SoundLength( name )
	local properties = sound.GetProperties( name )
	local wave = properties and properties.sound or name
	if istable( wave ) then wave = wave[ math.random( #wave ) ] end
	return wave and SoundDuration( wave ) or 0
end

function S.SpeechSubject( ply )
	local character = IsValid( ply ) and Character( ply )
	return { Subject = character and character.who or "Unknown", SubjectTeam = "Survivor" }
end

function S.GetSpeechCriteria( ply, concept, modifiers )
	local bot, voice = ply.L4DSurvivorBot, Voice( ply )
	local now, combat = CurTime(), bot and bot.combat
	local lastCombat = math.max( bot and bot.lastCombat or -1000, voice.lastCombat or -1000, S.LastHurt( ply ) )
	local revives = ply:GetNW2Int( "L4DSurvivorRevives", 0 )
	local action = S.GetAction( ply )
	local ledge = S.IsHangingFromLedge ~= nil and S.IsHangingFromLedge( ply )
	local facts = {
		concept = concept, who = Character( ply ).who, team = "Survivor", map = game.GetMap(), gamemode = "coop",
		randomnum = math.random( 1, 100 ), speaking = voice.finish > now and 1 or 0,
		coughing = 0, onfire = ply:IsOnFire() and 1 or 0, sneaking = ply:Crouching() and 1 or 0,
		incapacitated = S.IsDowned( ply ) and not ledge and 1 or 0, isincapacitated = S.IsDowned( ply ) and not ledge and 1 or 0,
		incapacitatedcount = revives + ( S.IsDowned( ply ) and not ledge and 1 or 0 ), onthirdstrike = revives >= 2 and 1 or 0,
		hangingfromledge = ledge and 1 or 0, pouncevictim = 0, hangingfromtongue = 0, beingjockeyed = 0,
		currenthealth = ply:Health(), currenttemporaryhealth = S.GetTempHealth( ply ),
		healthfrac = ply:Health() / math.max( 1, ply:GetMaxHealth() ),
		hasfirstaidkit = ply:HasWeapon( S.Kit ) and 1 or 0, haspainpills = ply:HasWeapon( S.Pills ) and 1 or 0,
		hasgrenade = ply:HasWeapon( "weapon_l4d2_pipe_bomb" ) and 1 or 0, hasmolotov = ply:HasWeapon( "weapon_l4d2_molotov" ) and 1 or 0,
		activeweapon = "", subject = "None", subjectteam = "", movementspeed = ply:GetVelocity():Length2D(),
		incombat = combat and 1 or 0, incombatmusic = Terror.Music.IsPlayingZombatMusic( ply ) and 1 or 0,
		timesincecombat = now - lastCombat, timesincegroupincombat = 1000,
		beinghealed = S.IsPatient( ply ) and not S.IsDowned( ply ) and 1 or 0,
		incheckpoint = 0, instartarea = 0, insafespot = 0, inbattlefield = 0,
		numberinsafespot = 0, numberoutsidesafespot = 0, lowviolence = 0,
		numberofteamalive = 0, numberofteamincapacitated = 0, numberofteamdead = 0,
		zombieskilledwhileincapacitated = voice.downedKills or 0,
	}
	local weapon = ply:GetActiveWeapon()
	if IsValid( weapon ) then facts.activeweapon = weapon.L4DResponseName or weapon:GetClass():gsub( "^weapon_l4d2_", "" ) end
	facts.smartlooktype = "auto"
	facts.hasdefibrillator = ply:HasWeapon( S.Defibrillator or "" ) and 1 or 0
	facts.hasvomitjar = ply:HasWeapon( "weapon_l4d2_vomitjar" ) and 1 or 0
	facts.biled = ( ply.L4DBiledUntil or 0 ) > now and 1 or 0
	facts.usingmountedweapon = S.GetMountedGun and S.GetMountedGun( ply ) and 1 or 0
	local pinner, pinKind = S.GetPinned( ply )
	if pinner then
		local def = S.PinKinds[ pinKind ]
		if def and def.fact then facts[ string.lower( def.fact ) ] = 1 end
		facts.pinned = 1
	end
	local nearest = math.huge
	for _, character in ipairs( S.Characters ) do facts[ "distto" .. string.lower( character.who ) ] = 999999 end
	for _, other in ipairs( player.GetAll() ) do
		local character = Character( other )
		if not Terror.IsInfectedTeam( other ) and ( S.IsAlly( other ) or character ) then
			if other:Alive() then
				facts.numberofteamalive = facts.numberofteamalive + 1
				if Terror.IsIncapacitated( other ) then facts.numberofteamincapacitated = facts.numberofteamincapacitated + 1 end
				if other ~= ply then
					local distance = ply:GetPos():Distance( other:GetPos() )
					if character then facts[ "distto" .. string.lower( character.who ) ] = distance end
					if distance < nearest then nearest, facts.closestsurvivor = distance, character and character.who or "Unknown" end
				end
				local state = other.L4DSurvivorBot
				local otherVoice = voices[ other ]
				local last = math.max( state and state.lastCombat or -1000, otherVoice and otherVoice.lastCombat or -1000, S.LastHurt( other ) )
				facts.timesincegroupincombat = math.min( facts.timesincegroupincombat, now - last )
			else facts.numberofteamdead = facts.numberofteamdead + 1 end
		end
	end
	facts.disttoclosestsurvivor = nearest == math.huge and 999999 or nearest
	for _, class in ipairs( { "Normal", "Tank", "Witch", "Smoker", "Boomer", "Hunter", "Charger", "Jockey", "Spitter" } ) do
		facts[ "zombiepresent" .. string.lower( class ) ] = bot and bot.visibleClasses and bot.visibleClasses[ class ] and 1 or 0
		facts[ string.lower( class ) .. "skilled" ] = voice.kills and voice.kills[ class ] or 0
	end
	if action then facts.beinghealed = action.target == ply and action.kind == "kit" and 1 or facts.beinghealed end
	AppendContexts( facts, voice.contexts, "" )
	AppendContexts( facts, worldContexts, "world" )
	for key, value in pairs( modifiers or {} ) do facts[ string.lower( key ) ] = value end
	return facts
end

local function Rules()
	if responseSystem then return responseSystem end
	responseSystem = S.ResponseSystem.New()
	responseSystem.verbose = debug:GetBool()
	if responseSystem:Load( "talker/terror_player.txt", Terror.ReadL4D2Text ) then responseSystem:BuildIndex() end
	if responseSystem.count == 0 then responseSystem:Warn( "No survivor talker rules loaded. Mount Left 4 Dead 2 before spawning SurvivorBots." ) end
	return responseSystem
end

local function Available( response )
	if response.kind == "print" or response.kind == "entityio" then return true end
	if response.kind == "speak" then
		local found = sound.GetProperties( Terror.ResolveSoundName( response.value ) ) ~= nil
		if not found then Rules():Warn( "Speech sound not registered: " .. response.value ) end
		return found
	end
	if response.kind ~= "scene" then Rules():Warn( "Unsupported response type: " .. response.kind ) return false end
	local key = string.lower( response.value )
	if SceneSound( key ) then return true end
	-- Scenes without a matching sound may still play from the engine's scenes.image.
	if sceneAvailability[ key ] == nil then sceneAvailability[ key ] = true end
	return sceneAvailability[ key ]
end

local function Stop( ply, voice )
	voice.serial = voice.serial + 1
	if IsValid( voice.scene ) then voice.scene:Remove() end
	if voice.sound then ply:StopSound( voice.sound ) end
	voice.scene, voice.sound, voice.finish = nil, nil, 0
end

local function Followup( ply, concept, context, target )
	if not IsValid( ply ) or not enabled:GetBool() then return end
	local source = Character( ply )
	if not source then return end
	local modifiers = { from = source.who }
	for item in ( context or "" ):gmatch( "[^,]+" ) do
		local key, value = item:match( "^%s*([^:]+):([^:]+)" )
		if key then modifiers[ string.lower( key ) ] = value end
	end
	target = string.lower( target or "any" )
	if target == "self" then S.Speak( ply, concept, modifiers ) return end
	local best, bestFacts, bestScore, ties = nil, nil, 0, 0
	for _, other in ipairs( player.GetAll() ) do
		if other ~= ply and S.IsAlly( other ) and CanSpeak( other ) and ply:GetPos():DistToSqr( other:GetPos() ) < 1000 ^ 2 then
			local character = Character( other )
			if target == "any" or target == "all" or string.lower( character.who ) == target then
				local facts = S.GetSpeechCriteria( other, concept, modifiers )
				local _, score = Rules():FindRule( facts )
				if target == "all" and score > 0 then S.Speak( other, concept, facts )
				elseif score > bestScore then best, bestFacts, bestScore, ties = other, facts, score, 1
				elseif score > 0 and score == bestScore then
					ties = ties + 1
					if math.random( ties ) == 1 then best, bestFacts = other, facts end
				end
			end
		end
	end
	if best and target ~= "all" then S.Speak( best, concept, bestFacts ) end
end

local function Fire( ply, fire )
	if not fire or not fire.target or not fire.input then return end
	for _, target in ipairs( ents.FindByName( fire.target ) ) do
		target:Fire( fire.input, "", math.max( 0, fire.delay ), ply, ply )
	end
end

local function Play( ply, voice, response, priority )
	if response.kind == "print" then
		if string.Trim( response.value or "" ) ~= "" then MsgN( "[L4D Survivor] " .. response.value ) end
		return 0
	elseif response.kind == "entityio" then
		local target, input, parameter = response.value:match( "([^:]+):([^:]+):?(.*)" )
		if target then
			for _, entity in ipairs( ents.FindByName( target ) ) do entity:Fire( input, parameter, 0, ply, ply ) end
		else Rules():Warn( "Invalid entityio response: " .. response.value ) end
		return 0
	end
	Stop( ply, voice )
	local delay, duration = S.ResponseSystem.Interval( response.predelay, true ), 0
	local name = response.kind == "scene" and SceneSound( response.value ) or nil
	if response.kind == "scene" and not name then
		duration, voice.scene = ply:PlayScene( response.value, math.max( 0, delay ) )
		if not duration or duration <= 0 or not IsValid( voice.scene ) then
			Stop( ply, voice )
			sceneAvailability[ string.lower( response.value ) ] = false
			Rules():Warn( "Engine could not play mounted scene: " .. response.value )
			return nil
		end
	else
		name = name or Terror.ResolveSoundName( response.value )
		duration = SoundLength( name )
		if duration <= 0 then Rules():Warn( "Cannot determine speech duration: " .. name ) return nil end
		voice.sound = name
		local serial = voice.serial
		local level = response.soundlevel and tonumber( response.soundlevel:match( "%d+" ) )
		timer.Simple( math.max( 0, delay ), function()
			if IsValid( ply ) and voices[ ply ] == voice and voice.serial == serial then
				if level then ply:EmitSound( name, level ) else ply:EmitSound( name ) end
			end
		end )
	end
	voice.finish, voice.priority = CurTime() + delay + duration, priority
	return delay + duration
end

function S.Speak( ply, concept, modifiers, priority )
	if not CanSpeak( ply ) then return false end
	local requested = concept
	local alias, now, voice = ALIASES[ concept ], CurTime(), Voice( ply )
	local special = SPECIALS[ concept ]
	modifiers = table.Copy( modifiers or {} )
	local cooldown = alias and alias[ 3 ] or 0
	if special then
		modifiers.SpecialType, concept, priority, cooldown = special, "PlayerWarnSpecial", priority or 1, 5
	elseif alias then concept, priority = alias[ 1 ], priority or alias[ 2 ] end
	priority = priority or 1
	local key = string.lower( concept )
	if not ply:Alive() and key ~= "playerdeath" then return false end
	if ( voice.next[ key ] or 0 ) > now or voice.once[ key ] or voice.pending[ key ]
		or ( voice.finish > now and voice.priority > priority ) then return false end
	local facts = S.GetSpeechCriteria( ply, concept, modifiers )
	if key == "pain" and not facts.painlevel then
		facts.painlevel = S.IsDowned( ply ) and "Incapacitated" or ( ply:Health() < 25 and "Critical" or "Minor" )
	end
	local response = Rules():Find( facts, Available )
	if not response then
		if debug:GetBool() then MsgN( "[L4D Survivor voice] No rule for " .. facts.who .. " / " .. concept ) end
		return false
	end
	local duration = Play( ply, voice, response, priority )
	if duration == nil then return false end
	voice.next[ key ] = now + math.max( cooldown, S.ResponseSystem.Interval( response.respeakdelay, true ),
		duration + S.ResponseSystem.Interval( response.delay, true ) )
	if response.speakonce then voice.once[ key ] = true end
	AddContexts( response.world and worldContexts or voice.contexts, response.context )
	Fire( ply, response.fire )
	if response.followup and response.followup.concept then
		local followup, serial = response.followup, voice.serial
		local target = string.lower( followup.target or "any" )
		if target == "from" then target = facts.from
		elseif target == "subject" then target = facts.subject end
		timer.Simple( math.max( 0, duration + followup.delay ), function()
			if IsValid( ply ) and voices[ ply ] == voice and voice.serial == serial then
				Followup( ply, followup.concept, followup.context, target )
			end
		end )
	end
	if debug:GetBool() then MsgN( "[L4D Survivor voice] " .. facts.who .. " / " .. concept .. " -> " .. response.rule .. " -> " .. response.value ) end
	hook.Run( "L4DSurvivorSpokeConcept", ply, concept, facts, requested )
	return true
end

function S.WarnSpecial( ply, target, class )
	local name = SPECIALS[ string.lower( class or "" ) ]
	if not name or not IsValid( target ) then return end
	local voice, now = Voice( ply ), CurTime()
	local previous = voice.spotted[ name ]
	if previous and ( previous.target == target or now - previous.time < 5 ) then return end
	local already = false
	for other, state in pairs( voices ) do
		if other ~= ply and S.IsAlly( other ) and state.spotted[ name ] and state.spotted[ name ].target == target then already = true break end
	end
	if S.Speak( ply, already and "PlayerAlsoWarnSpecial" or "PlayerWarnSpecial", { SpecialType = name } ) then
		voice.spotted[ name ] = { target = target, time = now }
	end
end

function S.QueueSpeech( ply, concept, delay, modifiers, priority )
	if not CanSpeak( ply ) then return end
	local voice, key = Voice( ply ), string.lower( concept )
	if voice.pending[ key ] then return end
	voice.pending[ key ] = true
	timer.Simple( math.max( 0, delay ), function()
		if not IsValid( ply ) or voices[ ply ] ~= voice then return end
		voice.pending[ key ] = nil
		if S.IsAlly( ply ) then S.Speak( ply, concept, modifiers, priority ) end
	end )
end

function S.UpdateVocalizer( ply, bot, now )
	local voice = Voice( ply )
	if ( voice.nextScan or 0 ) > now then return end
	voice.nextScan = now + 0.2
	if not bot.ready or not enabled:GetBool() then return end
	if S.IsDowned( ply ) then
		if not S.IsPatient( ply ) and now >= ( voice.nextHelp or 0 ) then
			voice.nextHelp = now + 7.5
			S.Speak( ply, "PlayerHelp" )
		end
		return
	end
	if bot.combat or S.GetAction( ply ) or S.IsPatient( ply ) then return end
	if ply:Health() <= 1 and S.GetTempHealth( ply ) > 0 and now >= ( voice.nextDying or 0 ) then
		voice.nextDying = now + 20
		if S.Speak( ply, "PlayerGoingToDie" ) then return end
	end
	if now >= ( voice.nextSpot or 0 ) then
		voice.nextSpot = now + 1.5
		if S.SpotItems( ply, voice ) then return end
	end
	if now >= ( voice.nextIdle or 0 ) then
		voice.nextIdle = now + math.Rand( 10, 20 )
		S.Speak( ply, "TLK_IDLE" )
	end
end

local SPOT_RANGE = 400

local function ItemResponse( ent )
	if not IsValid( ent ) or not ent:IsWeapon() or IsValid( ent:GetOwner() ) then return end
	return ent.L4DResponseName
end

-- SurvivorBot item callouts (PlayerSpotWeapon with smartlooktype auto); one callout per item per bot
function S.SpotItems( ply, voice )
	voice = voice or Voice( ply )
	voice.spottedItems = voice.spottedItems or {}
	local eye = ply:EyePos()
	for _, ent in ipairs( ents.FindInSphere( eye, SPOT_RANGE ) ) do
		local response = ItemResponse( ent )
		if response and not voice.spottedItems[ ent ] then
			local tr = util.TraceLine( { start = eye, endpos = ent:WorldSpaceCenter(), mask = MASK_SOLID_BRUSHONLY } )
			if not tr.Hit then
				voice.spottedItems[ ent ] = true
				return S.Speak( ply, "PlayerSpotWeapon", { WeaponName = response, SmartLookType = "auto" } )
			end
		end
	end
end

-- CTerrorPlayer::OnShovedBySurvivor -> SurvivorBotWasShoved
function S.OnShovedFriend( target, shover )
	-- SurvivorBehavior::OnShoved: apologize only to a human shover
	if target.L4DSurvivorBot and IsValid( shover ) and not shover:IsBot() then
		S.QueueSpeech( target, "SurvivorBotWasShoved", math.Rand( 1, 2 ), S.SpeechSubject( shover ) )
	end
	hook.Run( "L4DSurvivorShovedFriend", target, shover )
end

function S.WarnWitch( ply, witch )
	local voice = Voice( ply )
	voice.warnedWitches = voice.warnedWitches or {}
	if voice.warnedWitches[ witch ] then return end
	voice.warnedWitches[ witch ] = true
	local already = false
	for other, state in pairs( voices ) do
		if other ~= ply and state.warnedWitches and state.warnedWitches[ witch ] then already = true break end
	end
	S.Speak( ply, already and "PlayerAlsoWarnWitch" or "PlayerWarnWitch", nil, 2 )
end

-- PlayerFriendlyFire: the victim complains about the attacker
hook.Add( "EntityTakeDamage", "Terror.SurvivorVoiceFriendlyFire", function( victim, damage )
	local attacker = damage:GetAttacker()
	if not IsValid( attacker ) or not attacker:IsPlayer() or attacker == victim or not victim:IsPlayer() then return end
	if not S.IsAlly( victim ) or not S.IsAlly( attacker ) or damage:GetDamage() <= 0 then return end
	local voice, now = Voice( victim ), CurTime()
	if ( voice.nextFriendlyFire or 0 ) > now then return end
	voice.nextFriendlyFire = now + 3
	local facts = S.SpeechSubject( attacker )
	facts.DamageType = damage:IsDamageType( DMG_BLAST ) and "DMG_BLAST" or ( damage:IsDamageType( DMG_BURN ) and "DMG_BURN" or "DMG_BULLET" )
	S.QueueSpeech( victim, "PlayerFriendlyFire", 0.2, facts )
end )

-- player vocalize menu (L4D2 "vocalize" command); smartlook picks a concept from what the player is looking at
S.VocalizeConcepts = { "smartlook", "PlayerLook", "PlayerLookHere", "PlayerHurryUp", "PlayerWaitHere", "PlayerFollowMe",
	"PlayerLeadOn", "PlayerImWithYou", "PlayerStayTogether", "PlayerCoverMe", "PlayerWarnCareful", "PlayerBackUp", "PlayerLookOut",
	"PlayerAskReady", "PlayerYes", "PlayerNo", "PlayerThanks", "PlayerSorry", "PlayerNiceShot", "PlayerNiceJob", "PlayerLaugh",
	"PlayerTaunt", "PlayerHelp" }
local vocalizeLookup = {}
for _, concept in ipairs( S.VocalizeConcepts ) do vocalizeLookup[ string.lower( concept ) ] = concept end

local function SmartLook( ply )
	local tr = util.TraceLine( { start = ply:EyePos(), endpos = ply:EyePos() + ply:GetAimVector() * 1500, filter = ply, mask = MASK_SHOT } )
	local ent = tr.Entity
	local manual = { SmartLookType = "manual" }
	if IsValid( ent ) and ent:IsPlayer() and S.IsAlly( ent ) and Character( ent ) then
		local facts = S.SpeechSubject( ent )
		facts.SmartLookType = "manual"
		return S.Speak( ply, "PlayerLook", facts, 3 )
	end
	local response = ItemResponse( ent )
	if response then
		return S.Speak( ply, "PlayerSpotWeapon", { WeaponName = response, SmartLookType = "manual" }, 3 )
	end
	local special = IsValid( ent ) and Terror.Music and Terror.Music.Specials and Terror.Music.Specials[ ent ]
	if special then S.WarnSpecial( ply, ent, special ) return true end
	if IsValid( ent ) and S.IsWitch( ent ) then return S.Speak( ply, "PlayerWarnWitch", manual, 3 ) end
	return S.Speak( ply, "PlayerLookHere", manual, 3 )
end

concommand.Add( "l4d_vocalize", function( ply, _, args )
	if not IsValid( ply ) or not S.IsAlly( ply ) or not CanSpeak( ply ) then return end
	local voice, now = Voice( ply ), CurTime()
	if ( voice.nextVocalize or 0 ) > now then return end
	voice.nextVocalize = now + 0.5
	local concept = vocalizeLookup[ string.lower( args[ 1 ] or "smartlook" ) ]
	if not concept then
		ply:PrintMessage( HUD_PRINTCONSOLE, "l4d_vocalize: unknown concept. Valid: " .. table.concat( S.VocalizeConcepts, ", " ) )
		return
	end
	if concept == "smartlook" or concept == "PlayerLook" then SmartLook( ply ) return end
	S.Speak( ply, concept, { SmartLookType = "manual" }, 3 )
end, function( cmd, args )
	local typed, out = string.lower( string.Trim( args or "" ) ), {}
	for _, concept in ipairs( S.VocalizeConcepts ) do
		if string.find( string.lower( concept ), typed, 1, true ) == 1 then out[ #out + 1 ] = cmd .. " " .. concept end
	end
	return out
end, "Speak a Left 4 Dead 2 survivor vocalization (default: smartlook)" )

local function Killed( victim, killer )
	if not IsValid( killer ) or not killer:IsPlayer() or not CanSpeak( killer ) then return end
	if not Terror.IsInfectedTeam( victim ) and not ( Terror.Music and Terror.Music.Specials[ victim ] ) then return end
	local class = Terror.Tank.IsTank( victim ) and "Tank" or ( Terror.Music and Terror.Music.Specials[ victim ] ) or "Normal"
	local voice = Voice( killer )
	voice.kills = voice.kills or {}
	voice.kills[ class ] = ( voice.kills[ class ] or 0 ) + 1
	if S.IsDowned( killer ) then voice.downedKills = ( voice.downedKills or 0 ) + 1 end
	local distance = killer:GetPos():Distance( victim:GetPos() )
	S.Speak( killer, "kill", { Subject = class, SubjectIsA = class, SubjectTeam = "Infected", Distance = distance, dist_from_subject = distance } )
end
hook.Add( "EntityFireBullets", "Terror.SurvivorVoice", function( shooter )
	if S.IsAlly( shooter ) then Voice( shooter ).lastCombat = CurTime() end
end )
hook.Add( "OnNPCKilled", "Terror.SurvivorVoice", Killed )
hook.Add( "PlayerDeath", "Terror.SurvivorVoice", function( ply, _, attacker )
	if Terror.IsInfectedTeam( ply ) then Killed( ply, attacker ) return end
	S.Speak( ply, "death" )
	local character = Character( ply )
	if character then
		for _, other in ipairs( player.GetAll() ) do
			if other ~= ply and S.IsAlly( other ) and CanSpeak( other ) then
				S.QueueSpeech( other, "PlayerSeeDeadPlayer", math.Rand( 1, 2 ), { Subject = character.who, SubjectTeam = "Survivor" } )
			end
		end
	end
end )
local function Reset( ply )
	if voices[ ply ] then Stop( ply, voices[ ply ] ) voices[ ply ] = nil end
end
hook.Add( "PlayerSpawn", "Terror.SurvivorVoice", Reset )
hook.Add( "PlayerDisconnected", "Terror.SurvivorVoice", Reset )
hook.Add( "PostCleanupMap", "Terror.SurvivorVoice", function()
	for ply in pairs( voices ) do if IsValid( ply ) then Reset( ply ) else voices[ ply ] = nil end end
	worldContexts = {}
	if responseSystem then responseSystem.ruleStates, responseSystem.groupStates = {}, {} end
end )
