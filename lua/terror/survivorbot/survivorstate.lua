local S = Terror.Survivor
local REVIVE_RANGE = 125
local HEAL_RANGE = 80
local TEMP_DECAY = 0.27
local MAX_DOWNS = 2
S.ReviveRange, S.HealRange = REVIVE_RANGE, HEAL_RANGE

function S.GetTempHealth( ply )
	local amount = ply:GetNW2Float( "L4DSurvivorTempHealth", 0 )
	return math.max( 0, amount - ( CurTime() - ply:GetNW2Float( "L4DSurvivorTempSince", 0 ) ) * TEMP_DECAY )
end

function S.GetTotalHealth( ply )
	return ply:Health() + S.GetTempHealth( ply )
end

function S.GetActionAnimation( ply )
	if ply:GetNW2Float( "L4DSurvivorAnimEnd", 0 ) > CurTime() then
		return ply:GetNW2String( "L4DSurvivorAnim", "" )
	end
end

if CLIENT then
	local lastLife = {
		[ "$pp_colour_addr" ] = 0, [ "$pp_colour_addg" ] = 0, [ "$pp_colour_addb" ] = 0,
		[ "$pp_colour_brightness" ] = 0, [ "$pp_colour_contrast" ] = 1, [ "$pp_colour_colour" ] = 0,
		[ "$pp_colour_mulr" ] = 0, [ "$pp_colour_mulg" ] = 0, [ "$pp_colour_mulb" ] = 0,
	}
	hook.Add( "RenderScreenspaceEffects", "Terror.SurvivorLastLife", function()
		local ply = LocalPlayer()
		if not IsValid( ply ) then return end
		if ply:GetObserverMode() == OBS_MODE_IN_EYE then ply = ply:GetObserverTarget() end
		if IsValid( ply ) and ply:IsPlayer() and ply:Alive() and ply:GetNW2Bool( "L4DSurvivorManaged", false )
			and ply:GetNW2Int( "L4DSurvivorRevives", 0 ) >= MAX_DOWNS then
			DrawColorModify( lastLife )
		end
	end )

	hook.Add( "HUDPaint", "Terror.SurvivorProgress", function()
		local ply = LocalPlayer()
		if not IsValid( ply ) then return end
		local finish = ply:GetNW2Float( "L4DSurvivorActionEnd", 0 )
		local start = ply:GetNW2Float( "L4DSurvivorActionStart", 0 )
		if finish <= CurTime() or finish <= start then return end
		local progress = math.Clamp( ( CurTime() - start ) / ( finish - start ), 0, 1 )
		local x, y = ScrW() / 2, ScrH() * 0.67
		draw.SimpleText( ply:GetNW2String( "L4DSurvivorActionLabel", "" ), "Trebuchet24", x, y - 4, color_white, TEXT_ALIGN_CENTER, TEXT_ALIGN_BOTTOM )
		surface.SetDrawColor( 20, 20, 20, 200 )
		surface.DrawRect( x - 120, y, 240, 12 )
		surface.SetDrawColor( 225, 225, 210, 255 )
		surface.DrawRect( x - 118, y + 2, 236 * progress, 8 )
	end )
end

hook.Add( "SetupMove", "Terror.SurvivorHealth", function( ply, mv )
	if not ply:Alive() then return end
	local down = ply:GetNW2Bool( "L4DSurvivorDown", false )
	local busy = ply:GetNW2Bool( "L4DSurvivorActor", false ) and ply:GetNW2Float( "L4DSurvivorActionEnd", 0 ) > CurTime()
	if down or busy then
		mv:SetForwardSpeed( 0 )
		mv:SetSideSpeed( 0 )
		mv:SetUpSpeed( 0 )
		mv:SetButtons( bit.band( mv:GetButtons(), bit.bnot( bit.bor( IN_JUMP, IN_DUCK ) ) ) )
		return
	end
	local rush = ply:GetNW2Float( "L4DSurvivorAdrenaline", 0 ) > CurTime()
	local cap = rush and 260
		or ( ply:GetNW2Bool( "L4DSurvivorManaged", false ) and S.GetTotalHealth( ply ) < 40 and 150 or nil )
	if cap then
		mv:SetMaxClientSpeed( rush and cap or math.min( mv:GetMaxClientSpeed(), cap ) )
		mv:SetMaxSpeed( rush and cap or math.min( mv:GetMaxSpeed(), cap ) )
	end
end )

if not SERVER then return end

local INCAP_HEALTH = 300
local stayDead = CreateConVar( "l4d_survivorbot_stay_dead", "1", FCVAR_ARCHIVE, "Dead SurvivorBots wait for a defibrillator (or l4d_survivorbot_add) instead of respawning" )
local actions, patients, hurt, downed, adrenaline, bufferFloor = {}, {}, {}, {}, {}, {}
S.Corpses = S.Corpses or {}

function S.IsAlly( ply )
	return IsValid( ply ) and ply:IsPlayer() and ply:Alive() and ply:GetObserverMode() == OBS_MODE_NONE
		and not ply.m_tankPending and not Terror.IsInfectedTeam( ply )
		and not ( Terror.Music and Terror.Music.Specials and Terror.Music.Specials[ ply ] )
end

function S.LastHurt( ply )
	return hurt[ ply ] or -math.huge
end

function S.GetAction( ply )
	return actions[ ply ]
end

function S.IsPatient( ply )
	return patients[ ply ] ~= nil
end

function S.IsDowned( ply )
	return downed[ ply ] ~= nil
end

local function TempHealth( ply, amount )
	ply:SetNW2Float( "L4DSurvivorTempHealth", math.Clamp( amount, 0, math.max( 0, ply:GetMaxHealth() - ply:Health() ) ) )
	ply:SetNW2Float( "L4DSurvivorTempSince", CurTime() )
end
S.SetTempHealth = TempHealth

local function Animate( ply, activity, finish )
	ply:SetNW2String( "L4DSurvivorAnim", activity )
	ply:SetNW2Float( "L4DSurvivorAnimEnd", finish )
end
S.Animate = Animate

local function AnimateOnce( ply, activity )
	if not S.UsesAnimations( ply ) then return end
	local seq = Terror.LookupActivitySequence( ply, activity )
	if seq >= 0 then Animate( ply, activity, CurTime() + ply:SequenceDuration( seq ) ) end
end
S.AnimateOnce = AnimateOnce

local function Speak( ply, concept, subject )
	if S.Speak then S.Speak( ply, concept, subject and S.SpeechSubject( subject ) ) end
end

local function SetProgress( ply, start, finish, label, actor, partner )
	if not IsValid( ply ) then return end
	ply:SetNW2Float( "L4DSurvivorActionStart", start )
	ply:SetNW2Float( "L4DSurvivorActionEnd", finish )
	ply:SetNW2String( "L4DSurvivorActionLabel", label )
	ply:SetNW2Bool( "L4DSurvivorActor", actor )
	ply:SetNW2Entity( "L4DSurvivorActionPartner", IsValid( partner ) and partner ~= ply and partner or NULL )
end

local function EndAction( action, interrupted )
	local actor, target = action.actor, action.target
	actions[ actor ], patients[ target ] = nil, nil
	SetProgress( actor, 0, 0, "", false )
	if actor ~= target then SetProgress( target, 0, 0, "", false ) end
	if IsValid( actor ) then Animate( actor, "", 0 ) end
	if action.spec.stop then action.spec.stop( action, interrupted ) end
	if interrupted and S.QueueSpeech and IsValid( actor ) and IsValid( target ) then
		local concept = action.kind == "revive" and "ReviveMeInterrupted" or action.kind == "kit" and "HealMeInterrupted"
		if concept then
			local subject = S.SpeechSubject( actor )
			subject.LedgeHang = action.spec.ledge and 1 or 0
			S.QueueSpeech( target, concept, action.kind == "revive" and 0.2 or 0, subject )
		end
	end
end

local function CancelFor( ply )
	local action = actions[ ply ] or patients[ ply ]
	if action then EndAction( action, true ) end
end

function S.CancelAction( ply )
	if actions[ ply ] then EndAction( actions[ ply ], true ) end
end

local function InReach( actor, target, range, aim )
	if actor == target then return true end
	local src, dst = actor:GetShootPos(), target:WorldSpaceCenter()
	local offset = dst - src
	if offset:LengthSqr() > range ^ 2 or ( aim and offset:GetNormalized():Dot( actor:GetAimVector() ) < aim ) then return false end
	local tr = util.TraceLine( { start = src, endpos = dst, filter = actor, mask = MASK_SHOT } )
	return not tr.Hit or tr.Entity == target
end

function S.CanAssist( actor, target, range )
	return S.IsAlly( actor ) and S.IsAlly( target ) and not Terror.IsIncapacitated( actor ) and InReach( actor, target, range, 0.9 )
end

local function FindPatient( actor, range, predicate )
	local best, dist = nil, math.huge
	for _, target in ipairs( player.GetAll() ) do
		if target ~= actor and S.IsAlly( target ) and predicate( target ) and InReach( actor, target, range, 0.9 ) then
			local d = actor:GetPos():DistToSqr( target:GetPos() )
			if d < dist then best, dist = target, d end
		end
	end
	return best
end

local function StartAction( actor, target, kind, spec )
	if actions[ actor ] or patients[ target ] or patients[ actor ] or actions[ target ] then return end
	local now = CurTime()
	local duration = spec.duration
	if ( kind == "revive" or kind == "kit" ) and actor:GetNW2Float( "L4DSurvivorAdrenaline", 0 ) > now then duration = duration * 0.5 end
	local action = { actor = actor, target = target, kind = kind, spec = spec, finish = now + duration }
	actions[ actor ], patients[ target ] = action, action
	SetProgress( actor, now, action.finish, spec.label, true, target )
	if target ~= actor then SetProgress( target, now, action.finish, spec.receiving, false, actor ) end
	if spec.anim then Animate( actor, spec.anim, action.finish ) end
	return action
end
S.StartAction = StartAction
S.InReach = InReach

function S.TryRevive( actor, target )
	if S.TryLedgeRevive and S.IsHangingFromLedge and S.IsHangingFromLedge( target ) then return S.TryLedgeRevive( actor, target ) end
	if actor == target or not downed[ target ] or not S.CanAssist( actor, target, REVIVE_RANGE ) then return end
	local anim = actor:Crouching() and "ACT_TERROR_CROUCH_HEAL_INCAPACITATED" or "ACT_TERROR_HEAL_INCAPACITATED"
	local action = StartAction( actor, target, "revive", { duration = 5, range = REVIVE_RANGE, button = IN_USE,
		anim = anim, label = "Reviving " .. target:Nick(), receiving = "Being revived" } )
	if action then
		if target:GetNW2Int( "L4DSurvivorRevives", 0 ) >= MAX_DOWNS - 1 and S.Speak then
			S.Speak( actor, "PlayerReviveFriendCritical", S.SpeechSubject( target ), 4 )
		else Speak( actor, "revive", target ) end
		Speak( target, "being_revived", actor )
	end
	return action
end

hook.Add( "KeyPress", "Terror.SurvivorRevive", function( ply, key )
	if key ~= IN_USE or ply:IsBot() or not S.IsAlly( ply ) or Terror.IsIncapacitated( ply ) then return end
	local target = FindPatient( ply, REVIVE_RANGE, function( other ) return downed[ other ] and not patients[ other ] end )
	if target then S.TryRevive( ply, target ) end
end )

function S.UseItem( item, actor, other, requested )
	if not S.IsAlly( actor ) or Terror.IsIncapacitated( actor ) or item ~= actor:GetActiveWeapon() or actions[ actor ] or patients[ actor ] then return end
	local kind = item.L4DSurvivorItem
	local function CanTreat( ply )
		if Terror.IsIncapacitated( ply ) or patients[ ply ] or actions[ ply ] then return false end
		if kind == "first_aid_kit" then return ply:Health() < ply:GetMaxHealth() - 1 end
		return not ply:HasWeapon( S.Pills ) and not ply:HasWeapon( S.Adrenaline )
	end
	local target = actor
	if other then
		if requested then
			if not S.IsAlly( requested ) or not CanTreat( requested ) or not InReach( actor, requested, HEAL_RANGE, 0.9 ) then return end
			target = requested
		else
			target = FindPatient( actor, HEAL_RANGE, CanTreat )
		end
		if not target then return end
	end
	if kind == "first_aid_kit" then
		if target:Health() >= target:GetMaxHealth() - 1 then return end
		local base = target == actor and "SELF" or "FRIEND"
		local anim = actor:Crouching() and "ACT_TERROR_CROUCH_HEAL_" .. base or "ACT_TERROR_HEAL_" .. base
		local action = StartAction( actor, target, "kit", { duration = 5, range = HEAL_RANGE,
			button = other and IN_ATTACK2 or IN_ATTACK, weapon = item, anim = anim,
			label = other and "Healing " .. target:Nick() or "Healing yourself", receiving = "Being healed" } )
		if action then
			Speak( actor, other and "heal" or "PlayerHealing", target )
			if other then Speak( target, "PlayerBeingHealed", actor ) end
		end
	elseif other then
		if kind ~= "pain_pills" and kind ~= "adrenaline" then return end
		if IsValid( target:Give( item:GetClass(), true ) ) then
			Speak( actor, "PlayerItemForYou", target )
			Speak( target, "PlayerGivenItem", actor )
			item:Remove()
		end
	elseif S.GetTotalHealth( actor ) < actor:GetMaxHealth() - 1 then
		if kind == "pain_pills" then
			TempHealth( actor, S.GetTempHealth( actor ) + 50 )
			Speak( actor, "pills" )
			AnimateOnce( actor, "ACT_TERROR_USE_PILLS" )
			actor:EmitSound( Terror.ResolveSoundName( "PainPills.Use" ) )
			item:Remove()
		elseif kind == "adrenaline" then
			StartAction( actor, actor, "adrenaline", { duration = 1, button = IN_ATTACK, weapon = item,
				anim = "ACT_TERROR_USE_ADRENALINE", label = "Using adrenaline" } )
		end
	end
end

local function SetAdrenaline( ply, finish )
	if not IsValid( ply ) then adrenaline[ ply ] = nil return end
	adrenaline[ ply ] = finish > 0 and finish or nil
	ply:SetNW2Float( "L4DSurvivorAdrenaline", finish )
	local music = Terror.Music
	if music then
		local callback = finish > 0 and music.OnAdrenalineStart or music.OnAdrenalineStop
		if callback then callback( ply ) end
	end
end

local function ClearDown( ply )
	downed[ ply ] = nil
	ply:SetNW2Bool( "L4DSurvivorDown", false )
	ply:SetNWBool( "Incapacitated", false )
end

-- external incapacitation modes (ledge hanging): state = { nextBleed, weapon, attacker, ... } or nil to clear
function S.SetDowned( ply, state )
	if not state then
		if downed[ ply ] then ClearDown( ply ) end
		return
	end
	CancelFor( ply )
	state.nextBleed = state.nextBleed or CurTime() + 1
	downed[ ply ] = state
	bufferFloor[ ply ] = nil
	hurt[ ply ] = CurTime()
	ply:SetNW2Bool( "L4DSurvivorDown", true )
	ply:SetNWBool( "Incapacitated", true )
end

local function StripTemporary( ply )
	for _, weapon in ipairs( ply:GetWeapons() ) do
		if weapon.L4DTemporary then ply:StripWeapon( weapon:GetClass() ) end
	end
end

local function Complete( action )
	local actor, target = action.actor, action.target
	EndAction( action )
	if action.spec.complete then return action.spec.complete( action ) end
	if action.kind == "revive" then
		local previous = downed[ target ].weapon
		ClearDown( target )
		StripTemporary( target )
		target:SetHealth( 1 )
		bufferFloor[ target ] = nil
		TempHealth( target, 30 )
		target:SetNW2Int( "L4DSurvivorRevives", target:GetNW2Int( "L4DSurvivorRevives", 0 ) + 1 )
		if previous and target:HasWeapon( previous ) then target:SelectWeapon( previous ) end
		if S.Speak then
			local subject = S.SpeechSubject( actor )
			subject.ReviveType = "Incap"
			S.Speak( target, "revived", subject )
		end
	elseif action.kind == "kit" then
		local maximum = target:GetMaxHealth()
		target:SetHealth( math.min( maximum, math.floor( target:Health() + ( maximum - target:Health() ) * 0.8 + 0.5 ) ) )
		bufferFloor[ target ] = nil
		TempHealth( target, 0 )
		target:SetNW2Int( "L4DSurvivorRevives", 0 )
		Speak( target, "RelaxedSigh" )
		if actor ~= target and S.QueueSpeech then S.QueueSpeech( target, "HealedByFriend", 1, S.SpeechSubject( actor ) ) end
		action.spec.weapon:Remove()
	elseif action.kind == "adrenaline" then
		TempHealth( actor, S.GetTempHealth( actor ) + 25 )
		SetAdrenaline( actor, CurTime() + 15 )
		Speak( actor, "UseAdrenaline" )
		actor:EmitSound( Terror.ResolveSoundName( "PainPills.Use" ) )
		action.spec.weapon:Remove()
	end
end

local function IsActionValid( action )
	local actor, target, spec = action.actor, action.target, action.spec
	if spec.validate then return spec.validate( action ) end
	if not S.IsAlly( actor ) or not S.IsAlly( target ) or Terror.IsIncapacitated( actor ) or not actor:KeyDown( spec.button ) then return false end
	if spec.weapon and ( not IsValid( spec.weapon ) or actor:GetActiveWeapon() ~= spec.weapon ) then return false end
	if action.kind == "revive" and not downed[ target ] then return false end
	if action.kind ~= "revive" and Terror.IsIncapacitated( target ) then return false end
	return InReach( actor, target, spec.range, 0.75 )
end

hook.Add( "Think", "Terror.SurvivorHealth", function()
	local now = CurTime()
	for _, action in pairs( actions ) do
		if not IsActionValid( action ) then EndAction( action, true )
		elseif now >= action.finish then Complete( action ) end
	end
	for ply, finish in pairs( adrenaline ) do
		if not S.IsAlly( ply ) or now >= finish then SetAdrenaline( ply, 0 ) end
	end
	for ply, state in pairs( downed ) do
		if not IsValid( ply ) then
			downed[ ply ] = nil
		elseif not S.IsAlly( ply ) then
			ClearDown( ply )
		elseif now >= state.nextBleed then
			state.nextBleed = now + 1
			if not patients[ ply ] then
				local rate = 12
				for _, teammate in ipairs( player.GetAll() ) do
					if S.IsAlly( teammate ) and not Terror.IsIncapacitated( teammate ) then rate = 3 break end
				end
				if ply:Health() <= rate then
					local source = IsValid( state.attacker ) and state.attacker or game.GetWorld()
					ply:TakeDamage( rate, source, source )
				else
					ply:SetHealth( ply:Health() - rate )
				end
			end
		end
	end
end )

hook.Add( "EntityTakeDamage", "Terror.SurvivorDown", function( ply, damage )
	if not ply:IsPlayer() or not S.IsAlly( ply ) or ply:HasGodMode() or damage:GetDamage() <= 0 then return end
	if Terror.IsIncapacitated( ply ) then return end
	local hp, amount = ply:Health(), damage:GetDamage()
	if amount < hp then return end
	local buffer = S.GetTempHealth( ply )
	local spend = amount - hp + ( bufferFloor[ ply ] and hp == 1 and 1 or 0 )
	if math.floor( buffer ) > spend then
		ply:SetHealth( 1 )
		bufferFloor[ ply ] = true
		TempHealth( ply, buffer - spend )
		hurt[ ply ] = CurTime()
		CancelFor( ply )
		if S.Speak then
			S.Speak( ply, "pain", { PainLevel = S.IsDowned( ply ) and "Incapacitated"
				or ( ply:Health() < 25 and "Critical" or ( damage:GetDamage() >= 20 and "Major" or "Minor" ) ) } )
		end
		return true
	end
	if not ply.L4DSurvivorBot or not ply.L4DSurvivorBot.ready or ply:GetNW2Int( "L4DSurvivorRevives", 0 ) >= MAX_DOWNS
		or ( damage:IsDamageType( DMG_FALL ) and amount >= 200 ) then return end
	CancelFor( ply )
	hurt[ ply ] = CurTime()
	local weapon = ply:GetActiveWeapon()
	downed[ ply ] = { nextBleed = CurTime() + 1, weapon = IsValid( weapon ) and weapon:GetClass(), attacker = damage:GetAttacker() }
	TempHealth( ply, 0 )
	bufferFloor[ ply ] = nil
	ply:SetHealth( INCAP_HEALTH )
	ply:SetNW2Bool( "L4DSurvivorDown", true )
	ply:SetNWBool( "Incapacitated", true )
	local sidearm = S.FindSidearm( ply )
	if not IsValid( sidearm ) then
		sidearm = ply:Give( S.Pistol, true )
		-- CTerrorPlayer gives a melee user a pistol only for the duration of the incap
		if IsValid( sidearm ) then sidearm.L4DTemporary = true end
	end
	if IsValid( sidearm ) then ply:SelectWeapon( sidearm:GetClass() )
	else ErrorNoHalt( "[L4D SurvivorBot] Cannot equip an incapacitated survivor's sidearm\n" ) end
	Speak( ply, "down" )
	return true
end )

hook.Add( "PostEntityTakeDamage", "Terror.SurvivorHurt", function( ply, damage, took )
	if not took or damage:GetDamage() <= 0 or not ply:IsPlayer() or not S.IsAlly( ply ) then return end
	hurt[ ply ] = CurTime()
	CancelFor( ply )
	Speak( ply, "pain" )
end )

local function Reset( ply )
	CancelFor( ply )
	if downed[ ply ] then ClearDown( ply ) end
	if adrenaline[ ply ] then SetAdrenaline( ply, 0 ) end
	if ply:GetNW2Float( "L4DSurvivorTempHealth", 0 ) > 0 then TempHealth( ply, 0 ) end
	if S.ClearPinned then S.ClearPinned( ply ) end
	hurt[ ply ] = nil
	bufferFloor[ ply ] = nil
end
hook.Add( "PlayerDisconnected", "Terror.SurvivorHealth", function( ply )
	-- CTerrorPlayer::ChangeTeam -> ReplaceWithBot must see the state before it is cleared
	if S.ReplaceDisconnectedSurvivor then S.ReplaceDisconnectedSurvivor( ply ) end
	Reset( ply )
	S.Corpses[ ply ] = nil
end )
hook.Add( "PlayerDeath", "Terror.SurvivorHealth", function( ply )
	Reset( ply )
	if not Terror.IsInfectedTeam( ply ) and not ply.m_tankPending and ( ply.L4DSurvivorBot or S.GetModelCharacter( ply ) ) then
		S.Corpses[ ply ] = { pos = ply:GetPos(), ang = Angle( 0, ply:EyeAngles().y, 0 ), time = CurTime(), model = ply:GetModel() }
	end
end )
hook.Add( "PlayerDeathThink", "Terror.SurvivorStayDead", function( ply )
	if ply.L4DSurvivorBot and stayDead:GetBool() and S.Corpses[ ply ] and not Terror.IsInfectedTeam( ply ) then return false end
end )
hook.Add( "PlayerSpawn", "Terror.SurvivorHealth", function( ply )
	Reset( ply )
	S.Corpses[ ply ] = nil
	if ply.L4DSurvivorBot then
		ply:SetNW2Int( "L4DSurvivorRevives", 0 )
		Animate( ply, "", 0 )
	end
end )

hook.Add( "PlayerSwitchWeapon", "Terror.SurvivorDownWeapon", function( ply, _, nextWeapon )
	if downed[ ply ] and IsValid( nextWeapon ) and not nextWeapon.L4DSidearm then return true end
end )

-- Special-infected pins. GMod has no native SI, so addons can call S.SetPinned directly
-- and repeated Hunter/Smoker/Jockey/Charger damage is treated as a pin otherwise.
local inferPins = CreateConVar( "l4d_survivor_infer_pins", "1", FCVAR_ARCHIVE, "Treat repeated Hunter/Smoker/Jockey/Charger damage as a pin" )
local PINS = {
	pounce = { victim = "ScreamWhilePounced", friends = "SurvivorWasPounced", fact = "PounceVictim", start = "OnPounced", stop = "OnPounceEnded" },
	tongue = { victim = "PlayerGrabbedByTongue", fact = "HangingFromTongue", start = "OnPulledByTongue", stop = "OnReleasedByTongue" },
	choke = { victim = "PlayerChoke", fact = "HangingFromTongue", start = "OnChoked", stop = "OnReleasedByTongue" },
	jockey = { victim = "SurvivorJockeyed", fact = "BeingJockeyed", start = "OnJockeyRide", stop = "OnJockeyRideEnded" },
	pummel = { victim = "chargerpound", start = "OnPummeled", stop = "OnPummeledEnd" },
}
local CLASS_PIN = { Hunter = "pounce", Smoker = "choke", Jockey = "jockey", Charger = "pummel" }
S.PinKinds = PINS
local pins, pinHits = {}, {}

local function MusicEvent( name, ply )
	local music = Terror.Music
	if music and music[ name ] and music.IsEnabled and music.IsEnabled() then music[ name ]( ply ) end
end

function S.GetPinned( victim )
	local pin = pins[ victim ]
	if pin and ( not IsValid( pin.attacker ) or not Terror.IsAlive( pin.attacker ) or not S.IsAlly( victim )
		or ( pin.expires and pin.expires <= CurTime() ) ) then
		S.ClearPinned( victim )
		return
	end
	return pin and pin.attacker, pin and pin.kind
end

function S.ClearPinned( victim )
	local pin = pins[ victim ]
	if not pin then return end
	pins[ victim ] = nil
	if IsValid( victim ) then
		victim:SetNW2Entity( "L4DPinnedBy", NULL )
		victim:SetNW2String( "L4DPinKind", "" )
		MusicEvent( PINS[ pin.kind ].stop, victim )
	end
	hook.Run( "L4DSurvivorPinEnded", victim, pin.attacker, pin.kind )
end

-- kind: "pounce", "tongue", "choke", "jockey" or "pummel"; duration nil = until S.ClearPinned
function S.SetPinned( victim, attacker, kind, duration )
	local def = PINS[ kind ]
	if not def or not IsValid( victim ) or not IsValid( attacker ) then return end
	local pin = pins[ victim ]
	if pin and pin.attacker == attacker and pin.kind == kind then
		pin.expires = duration and CurTime() + duration or nil
		return
	end
	if pin then S.ClearPinned( victim ) end
	pins[ victim ] = { attacker = attacker, kind = kind, start = CurTime(), expires = duration and CurTime() + duration or nil }
	victim:SetNW2Entity( "L4DPinnedBy", attacker )
	victim:SetNW2String( "L4DPinKind", kind )
	CancelFor( victim )
	MusicEvent( def.start, victim )
	if S.Speak then
		local facts = { [ def.fact or "Pinned" ] = 1 }
		S.Speak( victim, def.victim, facts, 4 )
		if def.friends then
			for _, other in ipairs( player.GetAll() ) do
				if other ~= victim and S.IsAlly( other ) and other:GetPos():DistToSqr( victim:GetPos() ) < 1500 ^ 2 then
					S.QueueSpeech( other, def.friends, math.Rand( 0.3, 0.8 ), S.SpeechSubject( victim ) )
				end
			end
		end
	end
	hook.Run( "L4DSurvivorPinned", victim, attacker, kind )
end

function S.GetPins()
	return pins
end

-- Witches are only dangerous once startled; CWitch::OnInjured / attack sets them angry
function S.IsWitchAngry( witch )
	return IsValid( witch ) and ( witch.L4DWitchAngry or ( witch.GetNW2Bool and witch:GetNW2Bool( "L4DWitchAngry", false ) ) ) == true
end

local function IsWitch( ent )
	return IsValid( ent ) and ( ( Terror.Music and Terror.Music.Witches and Terror.Music.Witches[ ent ] ) or ent.Terror_IsWitch ) and true or false
end
S.IsWitch = IsWitch

hook.Add( "EntityTakeDamage", "Terror.SurvivorPins", function( victim, damage )
	local attacker = damage:GetAttacker()
	if IsWitch( victim ) and ( S.IsAlly( attacker ) or ( IsValid( attacker ) and IsValid( attacker:GetOwner() ) and S.IsAlly( attacker:GetOwner() ) ) ) then
		victim.L4DWitchAngry = true
		victim:SetNW2Bool( "L4DWitchAngry", true )
		if S.AddSpeechContext then S.AddSpeechContext( nil, "WitchAggro:1:60" ) end
	end
	if not victim:IsPlayer() or not S.IsAlly( victim ) or not IsValid( attacker ) then return end
	if IsWitch( attacker ) then
		attacker.L4DWitchAngry = true
		attacker:SetNW2Bool( "L4DWitchAngry", true )
		return
	end
	if not inferPins:GetBool() then return end
	local class = Terror.Music and Terror.Music.Specials and Terror.Music.Specials[ attacker ]
	local kind = CLASS_PIN[ class or "" ]
	if not kind then return end
	local now = CurTime()
	local record = pinHits[ victim ]
	if record and record.attacker == attacker and now - record.time <= 1.2 then
		if kind == "choke" and attacker:GetPos():DistToSqr( victim:GetPos() ) > 100 ^ 2 then kind = "tongue" end
		S.SetPinned( victim, attacker, kind, 1.5 )
	end
	pinHits[ victim ] = { attacker = attacker, time = now }
end )

hook.Add( "Think", "Terror.SurvivorPins", function()
	for victim in pairs( pins ) do
		if not IsValid( victim ) then pins[ victim ] = nil else S.GetPinned( victim ) end
	end
end )

-- SurvivorReplacement::Save / Restore of the health, incap, adrenaline and pin state (ReplaceWithBot / TakeOverBot).
-- In-progress revives and heals are cancelled rather than retargeted.
function S.TransferSurvivorState( from, to )
	if not IsValid( from ) or not IsValid( to ) or from == to then return end
	CancelFor( from )
	CancelFor( to )
	to:SetNW2Float( "L4DSurvivorTempHealth", from:GetNW2Float( "L4DSurvivorTempHealth", 0 ) )
	to:SetNW2Float( "L4DSurvivorTempSince", from:GetNW2Float( "L4DSurvivorTempSince", 0 ) )
	to:SetNW2Int( "L4DSurvivorRevives", from:GetNW2Int( "L4DSurvivorRevives", 0 ) )
	to:SetNW2String( "L4DSurvivorAnim", from:GetNW2String( "L4DSurvivorAnim", "" ) )
	to:SetNW2Float( "L4DSurvivorAnimEnd", from:GetNW2Float( "L4DSurvivorAnimEnd", 0 ) )
	hurt[ to ], bufferFloor[ to ] = hurt[ from ], bufferFloor[ from ]
	hurt[ from ], bufferFloor[ from ] = nil, nil
	local down = downed[ from ]
	if down then
		ClearDown( from )
		downed[ to ] = down
		to:SetNW2Bool( "L4DSurvivorDown", true )
		to:SetNWBool( "Incapacitated", true )
	elseif downed[ to ] then
		ClearDown( to )
	end
	local rush = adrenaline[ from ]
	if rush then
		SetAdrenaline( from, 0 )
		SetAdrenaline( to, rush )
	end
	local pin = pins[ from ]
	if pin then
		pins[ from ], pins[ to ] = nil, pin
		from:SetNW2Entity( "L4DPinnedBy", NULL )
		from:SetNW2String( "L4DPinKind", "" )
		to:SetNW2Entity( "L4DPinnedBy", pin.attacker )
		to:SetNW2String( "L4DPinKind", pin.kind )
	end
	pinHits[ to ], pinHits[ from ] = pinHits[ from ], nil
	from:SetNW2Float( "L4DSurvivorTempHealth", 0 )
	from:SetNW2Int( "L4DSurvivorRevives", 0 )
	Animate( from, "", 0 )
end
