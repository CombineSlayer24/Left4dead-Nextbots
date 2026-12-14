-- Human idle / bot takeover / replacement: CTerrorPlayer::GoAwayFromKeyboard, TakeOverBot, ReplaceWithBot and
-- SurvivorReplacement (terrorplayer.cpp), SurvivorBot human spectator handling (survivorbot.cpp)
if not Terror or not Terror.Survivor then return end
local S = Terror.Survivor

local afkTimeout = CreateConVar( "director_afk_timeout", "45", bit.bor( FCVAR_NOTIFY, FCVAR_ARCHIVE ), "Humans idle longer than this many seconds will be forced to spectator mode" )
local replacementInterval = CreateConVar( "sb_replacement_interval", "0", FCVAR_CHEAT, "Force SurvivorBots to be replaced after this many seconds for stress testing" )
local allBotGame = CreateConVar( "sb_all_bot_game", "0", FCVAR_CHEAT, "Allow a server of nothing but bots" )
local allBotTeam = CreateConVar( "allow_all_bot_survivor_team", "0", FCVAR_NONE, "Allow a survivor team of nothing but bots. Human players are still required for the game to be active." )
local noBots = CreateConVar( "director_no_survivor_bots", "0", FCVAR_CHEAT, "Disable filling out the survivor team with bots" )

-- sb_all_bot_game toggles sv_hibernate_when_empty; GMod's equivalent is sv_hibernate_think (inverted)
cvars.AddChangeCallback( "sb_all_bot_game", function( _, _, value )
	RunConsoleCommand( "sv_hibernate_think", ( tonumber( value ) or 0 ) ~= 0 and "1" or "0" )
end, "Terror.SurvivorTakeover" )

local idle = {} -- human spectator -> SurvivorBot (m_humanSpectatorUserID on the bot)
local lastMovement = {} -- CBasePlayer::m_flLastMovement

local function Message( ply, text )
	if IsValid( ply ) then ply:ChatPrint( text ) else print( text ) end
end

local function IsSurvivorPlayer( ply )
	return IsValid( ply ) and ply:IsPlayer() and not ply.m_tankPending and not Terror.IsInfectedTeam( ply )
end

local function GetHumanSpectator( bot )
	local human = bot.L4DHumanSpectator
	if IsValid( human ) and idle[ human ] == bot then return human end
end

-- SurvivorBot::SetHumanSpectator
local function SetHumanSpectator( bot, human )
	if GetHumanSpectator( bot ) then return false end
	bot.L4DHumanSpectator = human
	bot:SetNW2Entity( "L4DHumanSpectator", human )
	bot:SetNW2Int( "L4DHumanSpectatorUserID", human:UserID() )
	bot:SetNW2Int( "L4DHumanSpectatorEntIndex", human:EntIndex() )
	idle[ human ] = bot
	human:SetNW2Entity( "L4DSurvivorIdleBot", bot )
	return true
end

local function ForgetSpectator( human )
	idle[ human ] = nil
	if IsValid( human ) then human:SetNW2Entity( "L4DSurvivorIdleBot", NULL ) end
end

-- SurvivorBot::ResetHumanSpectator
local function ResetHumanSpectator( bot )
	local human = bot.L4DHumanSpectator
	bot.L4DHumanSpectator = nil
	bot:SetNW2Entity( "L4DHumanSpectator", NULL )
	bot:SetNW2Int( "L4DHumanSpectatorUserID", 0 )
	bot:SetNW2Int( "L4DHumanSpectatorEntIndex", 0 )
	if human and idle[ human ] == bot then ForgetSpectator( human ) end
end
S.SetHumanSpectator, S.ResetHumanSpectator = SetHumanSpectator, ResetHumanSpectator

function S.GetIdleBot( human )
	local bot = idle[ human ]
	return IsValid( bot ) and bot or nil
end

local function CharacterIndex( character )
	for i, other in ipairs( S.Characters ) do
		if other == character then return i end
	end
end

-- the survivor character a player represents; GMod humans with a non-survivor model are given the
-- first character of the selected cast nobody else is using
local function CharacterOf( ply )
	local state = ply.L4DSurvivorBot
	if state and state.character then return state.character, state.index end
	local character = S.GetModelCharacter( ply )
	if character then return character, CharacterIndex( character ) end
	local used = {}
	for _, other in ipairs( player.GetAll() ) do
		local taken = other ~= ply and ( other.L4DSurvivorBot and other.L4DSurvivorBot.character or S.GetModelCharacter( other ) )
		if taken then used[ taken ] = true end
	end
	local cast = GetConVar( "l4d_survivorbot_set" )
	local selected = cast and cast:GetInt() or 2
	for _, group in ipairs( { selected, selected == 1 and 2 or 1 } ) do
		for i, other in ipairs( S.Characters ) do
			if other.cast == group and not used[ other ] then return other, i end
		end
	end
	return S.Characters[ 1 ], 1
end

local function HumanSurvivors( aliveOnly )
	local count = 0
	for _, ply in ipairs( player.GetHumans() ) do
		if not ply:IsBot() and IsSurvivorPlayer( ply ) and not idle[ ply ] and not ply.L4DSurvivorSpectator
			and ( not aliveOnly or ply:Alive() ) then
			count = count + 1
		end
	end
	return count
end

-- CTerrorGameRules::HasPlayerControlledZombies
local function PlayerControlledZombies()
	for _, ply in ipairs( player.GetHumans() ) do
		if not ply:IsBot() and Terror.IsInfectedTeam( ply ) then return true end
	end
	return false
end

-- SurvivorReplacement::Save
local function Save( ply )
	local gun = S.GetMountedGun and S.GetMountedGun( ply )
	if gun and gun.Dismount then gun:Dismount() end
	local active = ply:GetActiveWeapon()
	local alive = ply:Alive()
	local data = {
		alive = alive, pos = ply:GetPos(), ang = ply:EyeAngles(), vel = ply:GetVelocity(),
		health = ply:Health(), maxHealth = ply:GetMaxHealth(), armor = ply:Armor(),
		model = ply:GetModel(), skin = ply:GetSkin(),
		active = IsValid( active ) and active:GetClass() or nil,
		weapons = {}, ammo = {},
		corpse = S.Corpses[ ply ] or ( not alive and { pos = ply:GetPos(), ang = Angle( 0, ply:EyeAngles().y, 0 ), time = CurTime(), model = ply:GetModel() } or nil ),
	}
	for _, weapon in ipairs( ply:GetWeapons() ) do
		data.weapons[ #data.weapons + 1 ] = { ent = weapon, class = weapon:GetClass(), clip1 = weapon:Clip1(), clip2 = weapon.Clip2 and weapon:Clip2() or nil }
		for _, kind in ipairs( { weapon:GetPrimaryAmmoType(), weapon.GetSecondaryAmmoType and weapon:GetSecondaryAmmoType() or -1 } ) do
			if kind and kind ~= -1 then data.ammo[ kind ] = ply:GetAmmoCount( kind ) end
		end
	end
	for kind, count in pairs( ply:GetAmmo() or {} ) do data.ammo[ kind ] = count end
	hook.Run( "L4DSurvivorReplacementSave", ply, data )
	return data
end

-- the upgrade / laser / temporary-sidearm state lives on the weapon entity
local function CopyWeapon( from, to )
	if from.GetNW2VarTable then
		for key, var in pairs( from:GetNW2VarTable() ) do to:SetNW2Var( key, var.value ) end
	end
	to.L4DTemporary = from.L4DTemporary
end

-- GMod: Weapon_Detach / Weapon_Equip become DropWeapon / PickupWeapon, falling back to a copy
local function MoveWeapons( data, from, to )
	for _, info in ipairs( data.weapons ) do
		local original, weapon = info.ent, nil
		if IsValid( original ) and IsValid( from ) and original:GetOwner() == from then
			from:DropWeapon( original )
			to:PickupWeapon( original )
			if to:GetWeapon( info.class ) == original then weapon = original end
		end
		if not weapon and not to:HasWeapon( info.class ) then
			weapon = to:Give( info.class, true )
			if IsValid( weapon ) and IsValid( original ) then CopyWeapon( original, weapon ) end
		end
		if IsValid( weapon ) then
			weapon:SetClip1( info.clip1 )
			if info.clip2 and weapon.SetClip2 then weapon:SetClip2( info.clip2 ) end
		end
		if IsValid( original ) and original ~= weapon and original:GetOwner() ~= to then original:Remove() end
	end
end

local UNSTICK = { Vector( 0, 0, 0 ), Vector( 0, 0, 16 ), Vector( 32, 0, 0 ), Vector( -32, 0, 0 ), Vector( 0, 32, 0 ), Vector( 0, -32, 0 ), Vector( 0, 0, 48 ) }

-- CTerrorPlayer::WarpToValidPositionIfStuck
local function Unstick( ply, ignore )
	local pos = ply:GetPos()
	local mins, maxs = ply:GetHull()
	for i, offset in ipairs( UNSTICK ) do
		local tr = util.TraceHull( { start = pos + offset, endpos = pos + offset, mins = mins, maxs = maxs, mask = MASK_PLAYERSOLID, filter = { ply, ignore } } )
		if not tr.StartSolid then
			if i > 1 then ply:SetPos( pos + offset ) end
			return
		end
	end
end

-- SurvivorReplacement::Restore
local function Restore( data, from, to )
	to:StripWeapons()
	to:RemoveAllAmmo()
	if not data.alive then
		if to:Alive() then to:KillSilent() end
		if data.corpse then
			S.Corpses[ to ], S.Corpses[ from ] = data.corpse, nil
			to:SetPos( data.corpse.pos )
			if data.corpse.model then to:SetModel( data.corpse.model ) end
			if to.CreateRagdoll then to:CreateRagdoll() end
		end
		hook.Run( "L4DSurvivorReplacementRestore", from, to, data )
		return
	end
	to:SetPos( data.pos )
	to:SetEyeAngles( data.ang )
	to:SetLocalVelocity( data.vel )
	to:SetMaxHealth( data.maxHealth )
	to:SetHealth( data.health )
	to:SetArmor( data.armor or 0 )
	if S.TransferSurvivorState then S.TransferSurvivorState( from, to ) end
	MoveWeapons( data, from, to )
	for kind, count in pairs( data.ammo ) do to:SetAmmo( count, kind ) end
	if data.active and to:HasWeapon( data.active ) then to:SelectWeapon( data.active ) end
	hook.Run( "L4DSurvivorReplacementRestore", from, to, data )
	Unstick( to, from )
end

local function CreateReplacementBot( character, index, automatic )
	if game.SinglePlayer() then return nil, "FakeClients require a multiplayer game." end
	if player.GetCount() >= game.MaxPlayers() then return nil, "No free player slots." end
	local bot = player.CreateNextBot( character.name )
	if not IsValid( bot ) then return nil, "Could not create a FakeClient." end
	bot.L4DSurvivorBot = { character = character, index = index, automatic = automatic }
	-- survivorbot.lua skips the starter kit; the replaced player's loadout is restored instead
	bot.L4DSurvivorRestored = true
	bot.L4DSurvivorJoined = CurTime()
	bot:Spawn()
	return bot
end

-- a replaced bot goes to the spectator team in the SDK; GMod has none, so it is kicked
local function RemoveBot( bot )
	bot.L4DSurvivorReplaced = true
	if bot.L4DSurvivorBot then bot.L4DSurvivorBot.automatic = false end
	if bot:Alive() then bot:KillSilent() end
	timer.Simple( 0, function()
		if IsValid( bot ) then bot:Kick( "Replaced by another player" ) end
	end )
end

-- CTerrorPlayer::ReplaceWithBot
function S.ReplaceWithBot( ply, allowReplacingBots )
	if not IsSurvivorPlayer( ply ) or ( ply:IsBot() and not allowReplacingBots ) or noBots:GetBool() then return end
	local character, index = CharacterOf( ply )
	local data = Save( ply )
	local bot, err = CreateReplacementBot( character, index, ply.L4DSurvivorBot and ply.L4DSurvivorBot.automatic or false )
	if not bot then return nil, err end
	Restore( data, ply, bot )
	if ply:IsBot() then RemoveBot( ply ) else ply.L4DSurvivorTakeover = nil end
	hook.Run( "L4DPlayerBotReplace", ply, bot )
	return bot
end

local function Observe( ply, bot )
	ply.L4DSurvivorSpectator = nil
	ply:Spectate( OBS_MODE_IN_EYE )
	ply:SpectateEntity( bot )
end

-- CTerrorPlayer::GoAwayFromKeyboard
function S.GoAwayFromKeyboard( ply )
	if not IsValid( ply ) or ply:IsBot() or idle[ ply ] or not ply:Alive() or not S.IsAlly( ply ) then return false end
	local look = { model = ply:GetModel(), skin = ply:GetSkin() }
	local bot, err = S.ReplaceWithBot( ply )
	if not bot then
		if err then Message( ply, err ) end
		return false
	end
	ply:KillSilent()
	SetHumanSpectator( bot, ply )
	look.bot = bot
	ply.L4DIdleModel = look
	Observe( ply, bot )
	hook.Run( "L4DPlayerAFK", ply, bot )
	return true
end

-- CTerrorPlayer::TakeOverBot
function S.TakeOverBot( ply, force )
	if not IsValid( ply ) or ply:IsBot() or ( not force and ply:Alive() ) then return false end
	local bot = idle[ ply ]
	if not IsValid( bot ) or bot.L4DHumanSpectator ~= ply then return false end
	ResetHumanSpectator( bot )
	local look = ply.L4DIdleModel
	ply.L4DIdleModel = nil
	local data = Save( bot )
	ply.L4DSurvivorSpectator = nil
	ply:UnSpectate()
	if data.alive then
		ply:Spawn()
		local state = bot.L4DSurvivorBot
		if look and look.bot == bot then
			ply:SetModel( look.model )
			ply:SetSkin( look.skin or 0 )
		else
			ply:SetModel( state and state.character.model or data.model )
		end
	end
	Restore( data, bot, ply )
	if bot.L4DSurvivorBot then ply.L4DSurvivorTakeover = bot.L4DSurvivorBot.index end
	lastMovement[ ply ] = CurTime()
	RemoveBot( bot )
	hook.Run( "L4DBotPlayerReplace", ply, bot )
	return true
end

local function GoSpectator( ply )
	local previous = idle[ ply ]
	if IsValid( previous ) then ResetHumanSpectator( previous ) else ForgetSpectator( ply ) end
	ply.L4DIdleModel = nil
	if ply:Alive() then
		S.ReplaceWithBot( ply )
		ply:KillSilent()
	end
	ply.L4DSurvivorTakeover = nil
	ply.L4DSurvivorSpectator = true
	ply:Spectate( OBS_MODE_ROAMING )
end

-- claim a bot and watch it until the player takes over (jointeam 2 / sb_takecontrol)
local function Claim( ply, bot )
	if GetHumanSpectator( bot ) and GetHumanSpectator( bot ) ~= ply then return false end
	GoSpectator( ply )
	if not IsValid( bot ) or not bot.L4DSurvivorBot then return false end
	SetHumanSpectator( bot, ply )
	Observe( ply, bot )
	lastMovement[ ply ] = CurTime()
	return true
end

local function SurvivorBots()
	local bots = {}
	for _, bot in ipairs( player.GetBots() ) do
		if bot.L4DSurvivorBot and not bot.L4DSurvivorReplaced and IsSurvivorPlayer( bot ) then bots[ #bots + 1 ] = bot end
	end
	table.sort( bots, function( a, b ) return ( a.L4DSurvivorBot.index or 0 ) < ( b.L4DSurvivorBot.index or 0 ) end )
	return bots
end

local function FindBotByName( name )
	name = string.lower( name )
	for _, bot in ipairs( SurvivorBots() ) do
		if string.lower( bot.L4DSurvivorBot.character.name ) == name then return bot end
	end
end

-- CDirector::NewPlayerFindAndPossessBot / FindUnusedSurvivorCharacter: prefer the healthiest standing bot
local function FindUnusedBot()
	local best, bestHealth
	for _, bot in ipairs( SurvivorBots() ) do
		if bot:Alive() and not GetHumanSpectator( bot ) then
			local health = Terror.IsIncapacitated( bot ) and -1 or S.GetTotalHealth( bot )
			if not bestHealth or health > bestHealth then best, bestHealth = bot, health end
		end
	end
	return best
end

local function JoinSurvivors( ply, name )
	local bot = name and FindBotByName( name )
	if bot and GetHumanSpectator( bot ) and GetHumanSpectator( bot ) ~= ply then bot = nil end
	bot = bot or FindUnusedBot()
	if not bot then
		-- no bot to take over: join as a new survivor if the player is not one already
		if not ply:Alive() then
			local previous = idle[ ply ]
			if IsValid( previous ) then ResetHumanSpectator( previous ) else ForgetSpectator( ply ) end
			ply.L4DSurvivorSpectator = nil
			ply:UnSpectate()
			ply:Spawn()
		end
		return
	end
	if not Claim( ply, bot ) then return end
	if not bot:Alive() then S.TakeOverBot( ply, true ) end
end

-- HandleCommand_JoinTeam: 1 / spectator, 2 / survivor [character]
local function JoinTeam( ply, args )
	if not IsValid( ply ) or ply:IsBot() then return end
	local team = string.lower( args[ 1 ] or "" )
	if team == "1" or team == "spectator" then
		GoSpectator( ply )
	elseif team == "2" or team == "survivor" then
		JoinSurvivors( ply, args[ 2 ] )
	end
end

-- CTerrorPlayer::Input_GoAwayFromKeyboard
function S.InputGoAwayFromKeyboard( ply )
	if PlayerControlledZombies() then return false end
	-- GMod adaptation: allow_all_bot_survivor_team / sb_all_bot_game also let the last human go idle
	if not allBotTeam:GetBool() and not allBotGame:GetBool() and IsSurvivorPlayer( ply ) and HumanSurvivors() <= 1 then
		Message( ply, "You cannot go idle while you are the only human survivor." )
		return false
	end
	lastMovement[ ply ] = CurTime() - afkTimeout:GetFloat() - 1
	return S.GoAwayFromKeyboard( ply )
end

-- CTerrorPlayer::IsAwayFromKeyboard
function S.IsAwayFromKeyboard( ply )
	local interval = afkTimeout:GetFloat()
	if interval ~= 0 and not ply:IsBot() and ( idle[ ply ] or ply.L4DSurvivorSpectator ) then interval = interval - 1 end
	return ( lastMovement[ ply ] or CurTime() ) + interval < CurTime()
end

concommand.Add( "go_away_from_keyboard", function( ply )
	if IsValid( ply ) then S.InputGoAwayFromKeyboard( ply ) end
end, nil, "Go away from the keyboard so a bot will take over." )

concommand.Add( "sb_takecontrol", function( ply, _, args )
	if not IsValid( ply ) or ply:IsBot() then return end
	local cheats = GetConVar( "sv_cheats" )
	if not ply:IsAdmin() and not ( cheats and cheats:GetBool() ) then return Message( ply, "sb_takecontrol requires admin or sv_cheats 1." ) end
	local name = args[ 1 ] and string.lower( args[ 1 ] )
	local bot = name and name ~= "next" and FindBotByName( name )
	if not bot and not name then
		local target = ply:GetEyeTrace().Entity
		if IsValid( target ) and target:IsPlayer() and target.L4DSurvivorBot and not target.L4DSurvivorReplaced then bot = target end
	end
	if not bot and ( not name or name == "next" ) then
		local bots, current = SurvivorBots(), idle[ ply ]
		for i, other in ipairs( bots ) do
			if other == current then bot = bots[ i % #bots + 1 ] break end
		end
		bot = bot or bots[ 1 ]
	end
	if not bot then return Message( ply, "No SurvivorBot to take control of." ) end
	if Claim( ply, bot ) then S.TakeOverBot( ply, true ) end
end, nil, "Take control of a SurvivorBot: sb_takecontrol [name|next]" )

local existing = concommand.GetTable and concommand.GetTable() or {}
if not existing.jointeam then
	concommand.Add( "jointeam", function( ply, _, args ) JoinTeam( ply, args ) end, nil, "jointeam <1|spectator|2|survivor> [character]" )
end
if not existing.spectate then
	concommand.Add( "spectate", function( ply ) JoinTeam( ply, { "1" } ) end, nil, "Become a spectator; a SurvivorBot takes over your survivor" )
end

-- called by survivorstate.lua before the disconnecting player's survivor state is cleared
function S.ReplaceDisconnectedSurvivor( ply )
	if not IsValid( ply ) or ply:IsBot() or idle[ ply ] or ply.L4DSurvivorSpectator then return end
	if ply:Alive() and not S.IsAlly( ply ) then return end
	if not ply:Alive() and not S.Corpses[ ply ] then return end
	if not S.GetModelCharacter( ply ) and not ply.L4DSurvivorTakeover then return end
	S.ReplaceWithBot( ply )
end

local function Release( human )
	ForgetSpectator( human )
	human.L4DIdleModel = nil
	if human:Alive() then return end
	human:UnSpectate()
	human:Spawn()
end

hook.Add( "PlayerDisconnected", "Terror.SurvivorTakeover", function( ply )
	lastMovement[ ply ] = nil
	local bot = idle[ ply ]
	if bot then
		if IsValid( bot ) then ResetHumanSpectator( bot ) else ForgetSpectator( ply ) end
	end
	local human = ply.L4DHumanSpectator
	if IsValid( human ) and idle[ human ] == ply then Release( human ) end
end )

-- SurvivorBot::Event_Killed: the human spectator takes over the dead survivor
hook.Add( "PlayerDeath", "Terror.SurvivorTakeover", function( bot )
	if bot.L4DSurvivorBot and GetHumanSpectator( bot ) then S.TakeOverBot( bot.L4DHumanSpectator, true ) end
end )

hook.Add( "PlayerDeathThink", "Terror.SurvivorTakeover", function( ply )
	if idle[ ply ] or ply.L4DSurvivorSpectator or ply.L4DSurvivorReplaced then return false end
end )

-- spectator +attack (spec_next) takes over the watched bot; a free spectator claims one first
hook.Add( "KeyPress", "Terror.SurvivorTakeover", function( ply, key )
	if key ~= IN_ATTACK or ply:Alive() or ply:IsBot() then return end
	if idle[ ply ] then S.TakeOverBot( ply )
	elseif ply.L4DSurvivorSpectator then JoinSurvivors( ply ) end
end )

hook.Add( "StartCommand", "Terror.SurvivorTakeover", function( ply, cmd )
	if ply:IsBot() then return end
	if cmd:GetButtons() ~= 0 or cmd:GetForwardMove() ~= 0 or cmd:GetSideMove() ~= 0 or cmd:GetUpMove() ~= 0 then
		lastMovement[ ply ] = CurTime()
	end
end )

hook.Add( "PlayerSay", "Terror.SurvivorTakeover", function( ply )
	lastMovement[ ply ] = CurTime()
end )

hook.Add( "PlayerSpawn", "Terror.SurvivorTakeover", function( ply )
	if not ply:IsBot() then lastMovement[ ply ] = CurTime() end
end )

local nextThink = 0
hook.Add( "Think", "Terror.SurvivorTakeover", function()
	local now = CurTime()
	if now < nextThink then return end
	nextThink = now + 0.25

	-- SurvivorBot::PhysicsSimulate
	for human, bot in pairs( idle ) do
		if not IsValid( human ) then
			idle[ human ] = nil
			if IsValid( bot ) then ResetHumanSpectator( bot ) end
		elseif not IsValid( bot ) then
			Release( human )
		elseif human:Alive() or human:GetObserverTarget() ~= bot then
			-- decided not to take over the bot
			ResetHumanSpectator( bot )
			human.L4DIdleModel = nil
		end
	end
	local interval = replacementInterval:GetFloat()
	if interval > 0 then
		for _, bot in ipairs( SurvivorBots() ) do
			bot.L4DSurvivorJoined = bot.L4DSurvivorJoined or now
			if bot:Alive() and not GetHumanSpectator( bot ) and now - bot.L4DSurvivorJoined > interval then
				S.ReplaceWithBot( bot, true )
			end
		end
	end

	-- CTerrorPlayer::PreThink; GMod adaptation: only humans wearing a survivor model are forced idle
	local timeout = afkTimeout:GetFloat()
	if timeout == 0 then return end
	local humans
	for _, ply in ipairs( player.GetHumans() ) do
		if not ply:IsBot() and not idle[ ply ] and S.IsAlly( ply ) and S.GetModelCharacter( ply ) then
			lastMovement[ ply ] = lastMovement[ ply ] or now
			if S.IsAwayFromKeyboard( ply ) then
				humans = humans or HumanSurvivors( true )
				if timeout < 0 or ( not noBots:GetBool() and humans > 1 ) then
					PrintMessage( HUD_PRINTTALK, ply:Nick() .. " is now idle." )
					if S.GoAwayFromKeyboard( ply ) then humans = humans - 1 end
				end
			end
		end
	end
end )
