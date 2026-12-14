-- survivoranims.lua: CTerrorPlayerAnimState (game/shared/terror/terrorplayeranimstate.cpp) for survivor-model players.
-- GMod's C++ player animstate is bypassed: both realms run this state machine from networked state, CalcMainActivity
-- returns the main sequence, and the cycle, pose parameters and feet yaw are driven here.
local S = Terror.Survivor

local limpHealth = CreateConVar( "survivor_limp_health", "40", bit.bor( FCVAR_REPLICATED, FCVAR_CHEAT ) )
local fidgetMin = CreateConVar( "fidget_min_interval", "10", 0 )
local fidgetMax = CreateConVar( "fidget_max_interval", "20", 0 )
local minigunAnimSpeed = CreateConVar( "z_minigun_fire_anim_speed", "1", FCVAR_REPLICATED, "cycle rate for main sequence when firing miniguns" )

-- mp_facefronttime, mp_feetyawrate, mp_feetmaxyawrate (engine convars in GMod with different defaults)
local FACE_FRONT_TIME, FEET_YAW_RATE, FEET_MAX_YAW_RATE = 2, 180, 100
local MOVING_MINIMUM_SPEED = 0.5
local SLOT_ATTACK, SLOT_JUMP, SLOT_FIDGET, SLOT_FLINCH = 0, 2, 3, 4
local SLOT_BITS, STOP_SEQUENCE = 65536, 65535

local function Lookup( ply, act )
	return Terror.LookupActivitySequence( ply, act )
end

local loopCache = {}
local function IsLooping( ply, seq )
	local mdl = ply:GetModel() or ""
	local cache = loopCache[ mdl ]
	if not cache then cache = {} loopCache[ mdl ] = cache end
	local looping = cache[ seq ]
	if looping == nil then
		local info = ply:GetSequenceInfo( seq )
		looping = info ~= nil and bit.band( info.flags or 0, 1 ) ~= 0
		cache[ seq ] = looping
	end
	return looping
end

--------------------------------------------------------------------------------------------------------------
-- Player state queries (CTerrorPlayer accessors, from networked values)
--------------------------------------------------------------------------------------------------------------
local function Incapacitated( ply ) return ply:GetNWBool( "Incapacitated", false ) end
local function Hanging( ply ) return S.IsHangingFromLedge ~= nil and S.IsHangingFromLedge( ply ) end
local function FallingFromLedge( ply ) return S.IsFallingFromLedge ~= nil and S.IsFallingFromLedge( ply ) end
local function MountedGun( ply )
	local gun = S.GetMountedGun and S.GetMountedGun( ply )
	return IsValid( gun ) and gun or nil
end
local function PinKind( ply ) return ply:GetNW2String( "L4DPinKind", "" ) end
local function PinnedBy( ply ) return ply:GetNW2Entity( "L4DPinnedBy", NULL ) end
local function InAction( ply ) return ply:GetNW2Float( "L4DSurvivorActionEnd", 0 ) > CurTime() end
-- IsPerformingActionOnSomeoneElse / IsRevivingSomeone
local function IsActor( ply ) return InAction( ply ) and ply:GetNW2Bool( "L4DSurvivorActor", false ) end
-- IsActionBeingPerformedOnMe / IsBeingRevived
local function IsPatient( ply ) return InAction( ply ) and not ply:GetNW2Bool( "L4DSurvivorActor", false ) end
local function IsGoingToDie( ply ) return ply:GetNW2Int( "L4DSurvivorRevives", 0 ) >= 1 end
local function IsOnFumes( ply ) return IsGoingToDie( ply ) and S.GetTempHealth( ply ) <= 0 and ply:Health() <= 1 end
local function OnLadder( ply ) return ply:GetMoveType() == MOVETYPE_LADDER end
local function ActiveWeapon( ply )
	local weapon = ply:GetActiveWeapon()
	return IsValid( weapon ) and weapon or nil
end
local function IsZoomed( weapon ) return weapon ~= nil and weapon.L4DIsZoomed ~= nil and weapon:L4DIsZoomed() == true end
local function IsStaggering( ply )
	return ply:GetNW2Int( "L4DSurvivorStaggerType", -1 ) >= 0 and ply:GetNW2Float( "L4DSurvivorStaggerUntil", 0 ) > CurTime()
end

local function WeaponPose( weapon )
	if not weapon then return nil end
	if weapon.L4DDefibrillator then return "DEFIB" end
	if weapon.L4DMelee and weapon.L4DMeleeData then return "MELEE" end
	return weapon.L4DSurvivorPose or "PISTOL"
end

--------------------------------------------------------------------------------------------------------------
-- Animation state
--------------------------------------------------------------------------------------------------------------
local states = setmetatable( {}, { __mode = "k" } )

local function GetState( ply )
	local st = states[ ply ]
	local mdl = ply:GetModel()
	if st and st.model == mdl then return st end
	st = {
		model = mdl, seq = -1, cycle = 0, rate = 1, wrapped = false, restart = false,
		eyeYaw = 0, eyePitch = 0, lastTurn = 0, feetInit = false, feetGoal = 0, feetCur = 0,
		bodyPitch = 0, headPitch = 0, bodyYaw = 0, headYaw = 0, moveX = 0, moveY = 0, tongueAngle = nil,
		gestures = {}, stamps = {}, airStart = 0, inAir = false, jumping = false, dt = 0,
	}
	states[ ply ] = st
	return st
end
S.GetAnimState = GetState

local function IsComplete( st ) return st.cycle > 0.99 or st.wrapped end
local function Restart( st ) st.restart = true end

-- A networked CurTime stamp changed (a one-shot animation event from the server)
local function Stamp( ply, st, key )
	local value = ply:GetNW2Float( key, 0 )
	local last = st.stamps[ key ]
	st.stamps[ key ] = value
	if value <= 0 or value == last then return false end
	if last == nil then return CurTime() - value < 0.5 end
	return true
end

--------------------------------------------------------------------------------------------------------------
-- Gesture slots (CMultiPlayerAnimState::StartGesture / StopGesture / IsGestureSlotActive / IsGestureSlotPlaying)
--------------------------------------------------------------------------------------------------------------
local function GestureActive( st, slot )
	local g = st.gestures[ slot ]
	return g ~= nil and ( not g.autokill or CurTime() < g.start + g.duration )
end

local function GestureActivity( st, slot )
	return GestureActive( st, slot ) and st.gestures[ slot ].act or nil
end

local function GestureCycle( st, slot )
	local g = st.gestures[ slot ]
	return g and ( CurTime() - g.start ) / g.duration or 0
end

local function StartGestureSequence( ply, st, slot, seq, autokill, act, cycle )
	cycle = cycle or 0
	local duration = math.max( ply:SequenceDuration( seq ), 0.01 )
	ply:AddVCDSequenceToGestureSlot( slot, seq, cycle, autokill )
	st.gestures[ slot ] = { act = act or ply:GetSequenceActivityName( seq ), seq = seq, start = CurTime() - cycle * duration,
		duration = duration, autokill = autokill }
end

local function StartGesture( ply, st, slot, act, autokill )
	local seq = Lookup( ply, act )
	if seq < 0 then return false end
	StartGestureSequence( ply, st, slot, seq, autokill, act )
	return true
end

local function StopGesture( ply, st, slot )
	if not st.gestures[ slot ] then return end
	st.gestures[ slot ] = nil
	ply:AnimResetGestureSlot( slot )
end

-- Gestures are networked as custom anim events: data = slot * 65536 + sequence (65535 stops the slot).
-- Weapon code calls this predicted (server + first-time-predicted client).
function S.PlayGesture( ply, act, slot )
	if not IsValid( ply ) or not S.UsesAnimations( ply ) then return end
	if not slot then
		slot = ( string.find( act, "^ACT_TERROR_FLINCH" ) or act == "ACT_TERROR_FIDGET" ) and SLOT_FLINCH or SLOT_ATTACK
	end
	local seq = Lookup( ply, act )
	if seq < 0 then return end
	ply:DoCustomAnimEvent( PLAYERANIMEVENT_CUSTOM_SEQUENCE, slot * SLOT_BITS + seq )
end

function S.StopGesture( ply, slot )
	if not IsValid( ply ) then return end
	ply:DoCustomAnimEvent( PLAYERANIMEVENT_CUSTOM_SEQUENCE, slot * SLOT_BITS + STOP_SEQUENCE )
end

--------------------------------------------------------------------------------------------------------------
-- TranslateActivity: health state, then the weapon's WeaponTranslateMainActivity
--------------------------------------------------------------------------------------------------------------
local WEAPON_TRANSLATED = {
	ACT_IDLE = true, ACT_CROUCHIDLE = true, ACT_IDLE_INJURED = true, ACT_RUN = true, ACT_WALK = true, ACT_RUN_CROUCH = true,
	ACT_WALK_INJURED = true, ACT_RUN_INJURED = true, ACT_IDLE_CALM = true, ACT_WALK_CALM = true, ACT_RUN_CALM = true,
	ACT_JUMP = true, ACT_FALL = true,
}

-- weapon script activity tables (the "acttable" of each CTerrorWeapon subclass)
local function Pose( suffix, jump, calm, overrides )
	return { suffix = suffix, jump = jump, calm = calm, overrides = overrides or {} }
end
local function CarryPose( name )
	return Pose( name, "ACT_JUMP_" .. name, false, {
		ACT_WALK_INJURED = "ACT_WALK_" .. name, ACT_IDLE_CALM = "ACT_IDLE_CALM_" .. name,
		ACT_WALK_CALM = "ACT_WALK_" .. name, ACT_RUN_CALM = "ACT_RUN_" .. name } )
end
local POSES = {
	RIFLE = Pose( "RIFLE", "ACT_JUMP_RIFLE", true ),
	SMG = Pose( "SMG", "ACT_JUMP_SMG", true ),
	PISTOL = Pose( "PISTOL", "ACT_JUMP_PISTOL", true ),
	ELITES = Pose( "ELITES", "ACT_JUMP_DUAL_PISTOL", true ),
	PUMPSHOTGUN = Pose( "PUMPSHOTGUN", "ACT_JUMP_SHOTGUN", true ),
	SHOTGUN = Pose( "SHOTGUN", "ACT_JUMP_SHOTGUN", true, {
		ACT_IDLE_INJURED = "ACT_IDLE_INJURED_PUMPSHOTGUN", ACT_WALK_INJURED = "ACT_WALK_INJURED_PUMPSHOTGUN",
		ACT_RUN_INJURED = "ACT_RUN_INJURED_PUMPSHOTGUN", ACT_IDLE_CALM = "ACT_IDLE_CALM_SHOTGUN",
		ACT_WALK_CALM = "ACT_WALK_CALM_PUMPSHOTGUN", ACT_RUN_CALM = "ACT_RUN_CALM_PUMPSHOTGUN" } ),
	SNIPER = Pose( "SNIPER", "ACT_JUMP_RIFLE", true ),
	SNIPER_MILITARY = Pose( "SNIPER_MILITARY", "ACT_JUMP_RIFLE", true, { ACT_WALK_CALM = "ACT_RUN_SNIPER_MILITARY" } ),
	FIRSTAIDKIT = Pose( "FIRSTAIDKIT", "ACT_JUMP_ITEM", false ),
	GREN = Pose( "GREN", "ACT_JUMP_ITEM", false ),
	GASCAN = CarryPose( "GASCAN" ),
	O2 = CarryPose( "O2" ),
	GNOME = Pose( "GNOME", "ACT_JUMP_GNOME", true ),
	CHAINSAW = Pose( "CHAINSAW", "ACT_JUMP_CHAINSAW", false ),
	DEFIB = Pose( "ELITES", "ACT_JUMP_ITEM", true ),
}

local function PoseActivity( pose, act )
	if act == "ACT_JUMP" then return pose.jump end
	local override = pose.overrides[ act ]
	if override then return override end
	if not pose.calm then act = ( string.gsub( act, "_CALM$", "" ) ) end
	return act .. "_" .. pose.suffix
end

-- CTerrorMeleeWeapon::WeaponTranslateMainActivity (scripts/melee/*.txt activity_* keys)
local MELEE_KEYS = {
	ACT_IDLE = "activity_idle", ACT_WALK = "activity_walk", ACT_RUN = "activity_run", ACT_CROUCHIDLE = "activity_crouchidle",
	ACT_RUN_CROUCH = "activity_crouchwalk", ACT_IDLE_INJURED = "activity_idleinjured", ACT_WALK_INJURED = "activity_walkinjured",
	ACT_RUN_INJURED = "activity_runinjured", ACT_IDLE_CALM = "activity_idlecalm", ACT_WALK_CALM = "activity_walkcalm",
	ACT_RUN_CALM = "activity_runcalm", ACT_JUMP = "activity_jump",
}
local function MeleeActivity( weapon, act )
	local value = weapon.L4DMeleeData[ MELEE_KEYS[ act ] or "" ]
	if not isstring( value ) or value == "" then return act end
	return string.upper( value )
end

local SNIPER_ZOOMED = { ACT_IDLE = "ACT_IDLE_SNIPER_ZOOMED", ACT_RUN = "ACT_WALK_SNIPER",
	ACT_CROUCHIDLE = "ACT_CROUCHIDLE_SNIPER_ZOOMED", ACT_IDLE_INJURED = "ACT_IDLE_INJURED_SNIPER_ZOOMED" }
local MILITARY_ZOOMED = { ACT_IDLE = "ACT_IDLE_SNIPER_MILITARYZOOMED", ACT_CROUCHIDLE = "ACT_CROUCHIDLE_SNIPER_MILITARYZOOMED",
	ACT_IDLE_INJURED = "ACT_IDLE_INJURED_SNIPER_MILITARYZOOMED" }
local PIN_PULLED = { ACT_IDLE = "ACT_IDLE_GREN_PULL_BACK", ACT_CROUCHIDLE = "ACT_CROUCHIDLE_GREN_PULL_BACK",
	ACT_IDLE_INJURED = "ACT_IDLE_INJURED_GREN_PULL_BACK", ACT_RUN = "ACT_RUN_GREN_PULL_BACK", ACT_WALK = "ACT_WALK_GREN_PULL_BACK",
	ACT_RUN_CROUCH = "ACT_RUN_CROUCH_GREN_PULL_BACK", ACT_WALK_INJURED = "ACT_WALK_INJURED_GREN_PULL_BACK",
	ACT_RUN_INJURED = "ACT_RUN_INJURED_GREN_PULL_BACK", ACT_IDLE_CALM = "ACT_IDLE_GREN_PULL_BACK",
	ACT_WALK_CALM = "ACT_WALK_GREN_PULL_BACK", ACT_RUN_CALM = "ACT_RUN_GREN_PULL_BACK" }

local function WeaponTranslateMainActivity( weapon, act )
	if act == "ACT_FALL" then act = "ACT_JUMP" end
	local pose = WeaponPose( weapon )
	if pose == "SNIPER" and IsZoomed( weapon ) and SNIPER_ZOOMED[ act ] then return SNIPER_ZOOMED[ act ] end
	if pose == "SNIPER_MILITARY" and IsZoomed( weapon ) then
		local zoomed = MILITARY_ZOOMED[ act ] or SNIPER_ZOOMED[ act ]
		if zoomed then return zoomed end
	end
	if weapon.GetL4DThrowStage and weapon:GetL4DThrowStage() ~= 0 and PIN_PULLED[ act ] then return PIN_PULLED[ act ] end
	if pose == "MELEE" then return MeleeActivity( weapon, act ) end
	return PoseActivity( POSES[ pose ] or POSES.PISTOL, act )
end

local function HealthTranslate( ply, act )
	if act ~= "ACT_IDLE" and act ~= "ACT_WALK" and act ~= "ACT_RUN" then return act end
	if IsOnFumes( ply ) then
		return act == "ACT_IDLE" and "ACT_IDLE_INJURED" or "ACT_WALK_INJURED"
	elseif S.GetTotalHealth( ply ) < limpHealth:GetFloat() then
		return act .. "_INJURED"
	elseif ply:GetNW2Bool( "L4DSurvivorCalm", false ) then
		return act .. "_CALM"
	end
	return act
end

local function TranslateActivity( ply, act )
	local weapon = ActiveWeapon( ply )
	if not weapon then
		if act == "ACT_IDLE" then return "ACT_IDLE_CALM_PISTOL" end
		return act
	end
	local translated = HealthTranslate( ply, act )
	if WEAPON_TRANSLATED[ translated ] then return WeaponTranslateMainActivity( weapon, translated ) end
	return act
end
S.TranslateActivity = TranslateActivity

--------------------------------------------------------------------------------------------------------------
-- HandleActivity_* (CTerrorPlayerAnimState::CalcMainActivity)
--------------------------------------------------------------------------------------------------------------
local function IncapIdle( ply )
	return WeaponPose( ActiveWeapon( ply ) ) == "ELITES" and "ACT_IDLE_INCAP_ELITES" or "ACT_IDLE_INCAP_PISTOL"
end

local function HandleResurrection( ply, st )
	if not st.resurrect then return end
	if st.main == "ACT_TERROR_INCAP_TO_STAND" and IsComplete( st ) then
		st.resurrect = false
		return
	end
	if st.main ~= "ACT_TERROR_INCAP_TO_STAND" then Restart( st ) end
	return "ACT_TERROR_INCAP_TO_STAND"
end

local function HandlePummeledByCharger( ply, st )
	if not st.pummeled then return end
	if PinKind( ply ) == "pummel" then
		if st.main ~= "ACT_TERROR_CHARGER_PUMMELED" then Restart( st ) end
		return "ACT_TERROR_CHARGER_PUMMELED"
	end
	if Incapacitated( ply ) then
		st.pummeled = false
		return
	end
	if st.main ~= "ACT_TERROR_CHARGERHIT_LAND_SLOW" then
		Restart( st )
		return "ACT_TERROR_CHARGERHIT_LAND_SLOW"
	elseif IsComplete( st ) then
		st.pummeled = false
		return "ACT_IDLE"
	end
	return "ACT_TERROR_CHARGERHIT_LAND_SLOW"
end

-- m_nButtons & ( IN_FORWARD | IN_BACK | IN_MOVELEFT | IN_MOVERIGHT | IN_JUMP ); bots and remote clients use velocity
local function WantsToMove( ply, vel )
	if ply:IsBot() or ( CLIENT and ply ~= LocalPlayer() ) then return vel:Length2D() > MOVING_MINIMUM_SPEED end
	for _, key in ipairs( { IN_FORWARD, rawget( _G, "IN_BACK" ), rawget( _G, "IN_MOVELEFT" ), rawget( _G, "IN_MOVERIGHT" ), IN_JUMP } ) do
		if key and ply:KeyDown( key ) then return true end
	end
	return false
end

local TANK_PUNCH = { ACT_TERROR_HIT_BY_TANKPUNCH = true, ACT_TERROR_IDLE_FALL_FROM_TANKPUNCH = true, ACT_TERROR_TANKPUNCH_LAND = true }
local function HandlePunchedByTank( ply, st, ctx )
	if not st.punched then return end
	local main = st.main
	if ( main == "ACT_TERROR_HIT_BY_TANKPUNCH" or main == "ACT_TERROR_IDLE_FALL_FROM_TANKPUNCH" )
		and ( ctx.onGround or ( st.cycle < 0.25 and ctx.vel:Length() < 5 ) ) then
		Restart( st )
		return "ACT_TERROR_TANKPUNCH_LAND"
	end
	if IsComplete( st ) then
		if main == "ACT_TERROR_HIT_BY_TANKPUNCH" then
			Restart( st )
			return "ACT_TERROR_IDLE_FALL_FROM_TANKPUNCH"
		elseif main == "ACT_TERROR_IDLE_FALL_FROM_TANKPUNCH" then
			Restart( st )
			return "ACT_TERROR_TANKPUNCH_LAND"
		elseif main == "ACT_TERROR_TANKPUNCH_LAND" then
			st.punched = false
			return
		end
	elseif main == "ACT_TERROR_TANKPUNCH_LAND" then
		if PinKind( ply ) == "jockey" or ( st.cycle > 0.5 and WantsToMove( ply, ctx.vel ) ) then
			st.punched = false
			return
		end
	end
	if TANK_PUNCH[ main ] then return main end
	Restart( st )
	return "ACT_TERROR_HIT_BY_TANKPUNCH"
end

local function HandleTongueAttacked( ply, st, ctx )
	if not st.tongued then return end
	local kind = PinKind( ply )
	if kind == "tongue" or kind == "choke" then
		local act
		if not ctx.onGround then
			act = "ACT_TERROR_HANGING_FROM_TONGUE"
		elseif kind == "choke" then
			act = "ACT_TERROR_CHOKING_TONGUE_GROUND"
		elseif CurTime() - ( st.tongueStart or CurTime() ) > 1.0 then
			act = "ACT_TERROR_DRAGGING_FROM_TONGUE"
		else
			act = "ACT_TERROR_PULLED_RUN_RIFLE"
		end
		if st.main ~= act or IsComplete( st ) then Restart( st ) end
		return act
	end
	st.tongued = false
	if Incapacitated( ply ) then
		Restart( st )
		return "ACT_TERROR_INCAP_FROM_TONGUE"
	end
end

local function HandlePouncedByHunter( ply, st, ctx )
	if not st.pounced then return end
	if PinKind( ply ) == "pounce" then
		if st.main ~= "ACT_TERROR_IDLE_POUNCED" or IsComplete( st ) then Restart( st ) end
		return "ACT_TERROR_IDLE_POUNCED"
	end
	if Incapacitated( ply ) then
		st.pounced = false
		Restart( st )
		return IncapIdle( ply )
	end
	if PinKind( ply ) == "jockey" then
		st.pounced = false
		return
	end
	if st.main == "ACT_TERROR_POUNCED_TO_STAND" then
		if IsComplete( st ) or ( ctx.speed2d > 50 and st.cycle > 0.2 ) then
			st.pounced = false
			return
		end
		return "ACT_TERROR_POUNCED_TO_STAND"
	end
	Restart( st )
	return "ACT_TERROR_POUNCED_TO_STAND"
end

local function HandleRiddenByJockey( ply, st )
	if PinKind( ply ) ~= "jockey" or Incapacitated( ply ) then return end
	if st.main ~= "ACT_TERROR_JOCKEY_RIDDEN" or IsComplete( st ) then Restart( st ) end
	return "ACT_TERROR_JOCKEY_RIDDEN"
end

local HANG_ACTS = { ACT_TERROR_LEDGE_HANG_FIRM = true, ACT_TERROR_LEDGE_HANG_WEAK = true, ACT_TERROR_LEDGE_HANG_DANGLE = true,
	ACT_TERROR_FALL_GRAB_LEDGE = true }
local LEDGE_STAGES = { "ACT_TERROR_LEDGE_HANG_FIRM", "ACT_TERROR_LEDGE_HANG_WEAK", "ACT_TERROR_LEDGE_HANG_DANGLE" }

local function HandleIncapacitated( ply, st )
	local main = st.main
	if Hanging( ply ) then
		if IsPatient( ply ) then
			if main == "ACT_TERROR_LEDGE_CLIMB" or main == "ACT_TERROR_LEDGE_CLIMB_TO_CROUCH" then return main end
			Restart( st )
			return ply:Crouching() and "ACT_TERROR_LEDGE_CLIMB_TO_CROUCH" or "ACT_TERROR_LEDGE_CLIMB"
		end
		if not HANG_ACTS[ main ] then
			Restart( st )
			return "ACT_TERROR_FALL_GRAB_LEDGE"
		end
		if main == "ACT_TERROR_FALL_GRAB_LEDGE" and not IsComplete( st ) then return main end
		return LEDGE_STAGES[ S.LedgeStage and S.LedgeStage( ply ) or 1 ] or LEDGE_STAGES[ 1 ]
	end
	if not Incapacitated( ply ) then return end

	local idle = IncapIdle( ply )
	if main == "ACT_TERROR_INCAP_FROM_TONGUE" then
		if IsComplete( st ) then
			Restart( st )
			return idle
		end
		return main
	end
	if main == "ACT_TERROR_CHARGER_POUNDED_DOWN" or main == "ACT_TERROR_CHARGER_POUNDED_INCAP" then return idle end
	if IsPatient( ply ) then
		local act = ply:Crouching() and "ACT_TERROR_INCAP_TO_CROUCH" or "ACT_TERROR_INCAP_TO_STAND"
		if main ~= act then Restart( st ) end
		return act
	end
	if main == "ACT_IDLE_INCAP_PISTOL" or main == "ACT_IDLE_INCAP_ELITES" then
		if IsComplete( st ) then Restart( st ) end
		return main
	end
	if main == "ACT_DIESIMPLE" then
		if IsComplete( st ) then
			Restart( st )
			return idle
		end
		return "ACT_DIESIMPLE"
	end
	Restart( st )
	return "ACT_DIESIMPLE"
end

local function HandleFalling( ply )
	if FallingFromLedge( ply ) then return "ACT_TERROR_FALL" end
end

local function HandleLadders( ply, st, ctx )
	if not OnLadder( ply ) then return end
	if ctx.vel.z > 0 then return "ACT_CLIMB_UP" end
	if ctx.vel.z == 0 then
		return st.main == "ACT_CLIMB_DOWN" and "ACT_CLIMB_DOWN" or "ACT_CLIMB_UP"
	end
	return "ACT_CLIMB_DOWN"
end

local STAGGER_DIRECTIONS = { [ 0 ] = "FORWARD", "BACKWARD", "LEFTWARD", "RIGHTWARD" }
local KNOCKOFF = { [ 4 ] = "ACT_TERROR_HUNTER_POUNCE_KNOCKOFF_FORWARD", "ACT_TERROR_HUNTER_POUNCE_KNOCKOFF_BACKWARD",
	"ACT_TERROR_HUNTER_POUNCE_KNOCKOFF_L", "ACT_TERROR_HUNTER_POUNCE_KNOCKOFF_R" }

local function ZeroLookYawAndPitch( st )
	st.bodyYaw, st.headYaw, st.bodyPitch, st.headPitch = 0, 0, 0, 0
end

local function HandleStagger( ply, st )
	local kind = ply:GetNW2Int( "L4DSurvivorStaggerType", -1 )
	if kind < 0 then return end
	if ply:GetNW2Float( "L4DSurvivorStaggerUntil", 0 ) <= CurTime() then return end
	ZeroLookYawAndPitch( st )
	local act = KNOCKOFF[ kind ]
	if not act then
		local weapon = ActiveWeapon( ply )
		local base = "ACT_TERROR_SHOVED_FORWARD"
		if weapon and weapon.L4DChainsaw then
			base = "ACT_TERROR_SHOVED_FORWARD_CHAINSAW"
		elseif weapon and weapon.L4DMelee and weapon.L4DMeleeData and isstring( weapon.L4DMeleeData.activity_shove ) then
			base = string.upper( weapon.L4DMeleeData.activity_shove )
		elseif weapon and ( weapon.L4DSidearm or WeaponPose( weapon ) == "PISTOL" ) then
			base = "ACT_TERROR_SHOVED_FORWARD_MELEE"
		end
		act = string.gsub( base, "FORWARD", STAGGER_DIRECTIONS[ kind ] or "FORWARD" )
	end
	if st.main ~= act then
		Restart( st )
		return act
	end
	if IsComplete( st ) then return end
	return act
end

local NO_JUMP = { ACT_TERROR_HIT_BY_TANKPUNCH = true, ACT_TERROR_HIT_BY_CHARGER = true, ACT_TERROR_IDLE_FALL_FROM_TANKPUNCH = true,
	ACT_TERROR_IDLE_FALL_FROM_CHARGERHIT = true, ACT_TERROR_TANKPUNCH_LAND = true, ACT_TERROR_CHARGERHIT_LAND_SLOW = true }

local function HandleJumping( ply, st, ctx )
	if NO_JUMP[ st.main ] then return end
	local now = CurTime()
	local wasInAir, inAir = st.inAir, not ctx.onGround
	if inAir and not wasInAir then st.airStart = now end
	if inAir and st.jumping and ctx.vel.z < 0 then st.jumping = false end
	if wasInAir and not inAir and now > st.airStart + 0.2 then
		StartGesture( ply, st, SLOT_JUMP, "ACT_TERROR_JUMP_LANDING", true )
		st.jumping = false
	end
	st.inAir = inAir
	-- falling for more than a second without having jumped bails out of the jump state
	if now > st.airStart + 1 then return end
	if inAir then return "ACT_JUMP" end
end

local function HandleDucking( ply, st, ctx )
	if st.inAir then return end
	if not ply:Crouching() then return end
	if ctx.speed2d < MOVING_MINIMUM_SPEED then return "ACT_CROUCHIDLE" end
	return "ACT_RUN_CROUCH"
end

local function IsWalking( ply )
	if CLIENT and ply == LocalPlayer() then
		local walk = rawget( _G, "IN_WALK" )
		if walk and ply:KeyDown( walk ) then return true end
		if ply:KeyDown( IN_SPEED ) and ply:GetRunSpeed() < ply:GetWalkSpeed() then return true end
		return false
	end
	return ply:GetNW2Bool( "L4DSurvivorWalking", false )
end

-- client half of HandleMoving: swap a playing shove between its idle and running versions, keeping its cycle
local SHOVE_IDLE, SHOVE_RUN = "ACT_MELEE_SHOVE_RIFLE_IDLE", "ACT_MELEE_SHOVE_RIFLE_RUN"
local function UpdateAttackGestureForMovement( ply, st )
	local act = GestureActivity( st, SLOT_ATTACK )
	if act ~= SHOVE_IDLE and act ~= SHOVE_RUN then return end
	local desired = ( st.main == "ACT_IDLE" or st.main == "ACT_CROUCHIDLE" ) and SHOVE_IDLE or SHOVE_RUN
	if desired == act then return end
	local seq = Lookup( ply, desired )
	if seq >= 0 then StartGestureSequence( ply, st, SLOT_ATTACK, seq, true, desired, GestureCycle( st, SLOT_ATTACK ) ) end
end

local function HandleMoving( ply, st, ctx )
	UpdateAttackGestureForMovement( ply, st )
	if PinKind( ply ) == "jockey" then
		return ctx.speed2d < MOVING_MINIMUM_SPEED and "ACT_IDLE" or "ACT_RUN"
	end
	if ctx.speed2d < MOVING_MINIMUM_SPEED then return "ACT_IDLE" end
	if IsWalking( ply ) then return "ACT_WALK" end
	return "ACT_RUN"
end

local function CalcMainActivity( ply, st, ctx )
	if MountedGun( ply ) then return "ACT_PRIMARYATTACK_MINIGUN" end
	local act = HandleResurrection( ply, st )
		or HandlePummeledByCharger( ply, st )
		or HandlePunchedByTank( ply, st, ctx )
		or HandleTongueAttacked( ply, st, ctx )
		or HandlePouncedByHunter( ply, st, ctx )
		or HandleRiddenByJockey( ply, st )
		or HandleIncapacitated( ply, st )
		or HandleFalling( ply )
		or HandleLadders( ply, st, ctx )
		or HandleStagger( ply, st )
	if act then return act end
	return HandleJumping( ply, st, ctx ) or HandleDucking( ply, st, ctx ) or HandleMoving( ply, st, ctx )
end

--------------------------------------------------------------------------------------------------------------
-- ComputeMainSequence
--------------------------------------------------------------------------------------------------------------
local NO_CLIENT_LOOP = {
	ACT_DIESIMPLE = true, ACT_TERROR_POUNCED_TO_STAND = true, ACT_TERROR_TANKPUNCH_LAND = true,
	ACT_TERROR_CHARGERHIT_LAND_SLOW = true, ACT_TERROR_CHARGER_PUMMELED = true,
}
for _, dir in ipairs( { "FORWARD", "BACKWARD", "LEFTWARD", "RIGHTWARD" } ) do
	for _, suffix in ipairs( { "", "_CHAINSAW", "_BAT", "_MELEE" } ) do
		NO_CLIENT_LOOP[ "ACT_TERROR_SHOVED_" .. dir .. suffix ] = true
	end
end
local MOVING_ACTS = { ACT_WALK = true, ACT_RUN = true }

local function SelectSequence( ply, act, translated )
	local seq = Lookup( ply, translated )
	if seq < 0 then
		seq = Lookup( ply, PoseActivity( POSES.PISTOL, HealthTranslate( ply, act ) ) )
	end
	if seq < 0 then seq = Lookup( ply, act ) end
	if seq < 0 and act == "ACT_PRIMARYATTACK_MINIGUN" then seq = Lookup( ply, "ACT_IDLE_MINIGUN" ) end
	if seq < 0 then seq = Lookup( ply, "ACT_IDLE_PISTOL" ) end
	return seq
end

local function ComputeMainSequence( ply, st, act )
	if act == st.main and not st.restart and IsComplete( st ) and not NO_CLIENT_LOOP[ act ]
		and ( st.seq < 0 or not IsLooping( ply, st.seq ) ) then
		st.restart = true
	end
	local translated = TranslateActivity( ply, act )
	if translated ~= st.translated or st.seq < 0 then
		local seq = SelectSequence( ply, act, translated )
		if seq ~= st.seq and not ( MOVING_ACTS[ act ] and MOVING_ACTS[ st.main ] ) then
			st.cycle, st.wrapped = 0, false
		end
		st.seq, st.translated = seq, translated
	end
	if st.restart then st.cycle, st.wrapped = 0, false end
	st.restart = false
	st.main = act
end

--------------------------------------------------------------------------------------------------------------
-- Feet yaw and pose parameters
--------------------------------------------------------------------------------------------------------------
local function GetCurrentMaxGroundSpeed( ply, st )
	local main = st.main
	if main == "ACT_IDLE" or main == "ACT_WALK" then return S.WALK_SPEED or 85 end
	if main == "ACT_JUMP" or main == "ACT_RUN" or main == "ACT_TERROR_PULLED_RUN_RIFLE" then
		local speed = S.RUN_SPEED or 220
		if ply:GetNW2Float( "L4DSurvivorAdrenaline", 0 ) > CurTime() then
			speed = 260
		elseif IsOnFumes( ply ) then
			speed = 85
		elseif S.GetTotalHealth( ply ) < limpHealth:GetFloat() then
			speed = 150
		end
		if ply:WaterLevel() >= 2 then speed = math.min( speed, 115 ) end
		if IsZoomed( ActiveWeapon( ply ) ) then speed = math.min( speed, 85 ) end
		return speed
	end
	if main == "ACT_RUN_CROUCH" then return S.CROUCH_SPEED or 75 end
	return 0
end

local function GetTurnRate( ply, st, ctx )
	if Hanging( ply ) or OnLadder( ply ) or st.pummeled then return 5 end
	if ctx.speed2d > MOVING_MINIMUM_SPEED then return 2 end
	return 1
end

local FORCE_FEET_GESTURES = {
	ACT_MELEE_SWEEP_RIFLE_IDLE = true, ACT_MELEE_SWEEP_RIFLE_RUN = true, ACT_MELEE_SHOVE_RIFLE_IDLE = true,
	ACT_MELEE_SHOVE_RIFLE_RUN = true, ACT_MELEE_STRAIGHT_RIFLE_IDLE = true, ACT_MELEE_STRAIGHT_RIFLE_RUN = true,
	ACT_MELEE_STOMP_RIFLE_IDLE = true, ACT_MELEE_STOMP_RIFLE_WALK = true, ACT_TERROR_ATTACK = true, ACT_TERROR_ATTACK_MOVING = true,
}
local CLIMBING_LEDGE = { ACT_TERROR_LEDGE_CLIMB = true, ACT_TERROR_LEDGE_CLIMB_TO_CROUCH = true }

local function ShouldForceFeetToEyes( ply, st )
	if FORCE_FEET_GESTURES[ GestureActivity( st, SLOT_ATTACK ) or "" ] then return true end
	local hanging = Hanging( ply )
	if Incapacitated( ply ) and not hanging then return false end
	local weapon = ActiveWeapon( ply )
	local meleeAttacking = GestureActive( st, SLOT_ATTACK ) and weapon ~= nil and weapon.L4DMelee == true
	return meleeAttacking or hanging or CLIMBING_LEDGE[ st.main ] == true or OnLadder( ply )
		or st.tongued == true or st.pounced == true or st.pummeled == true or IsStaggering( ply )
		or PinKind( ply ) == "jockey" or InAction( ply )
end

local function ConvergeAngles( goal, bias, rate, maxRate, dt, current )
	local diff = math.NormalizeAngle( goal - current )
	local absDiff = math.abs( diff )
	if absDiff > 90 then diff = math.NormalizeAngle( bias - current ) end
	local scale = absDiff < 45 and math.Clamp( absDiff / 45, 0.01, 1 ) or 1
	local move = math.min( maxRate, rate * scale ) * dt
	if absDiff < move then return math.NormalizeAngle( goal ) end
	return math.NormalizeAngle( current + ( diff > 0 and move or -move ) )
end

local function UpdateFootYaw( ply, st, ctx )
	if ctx.incap then
		st.feetCur = st.feetGoal
		return
	end
	local eye = st.eyeYaw
	if not st.feetInit then
		st.feetInit, st.feetGoal, st.feetCur, st.lastTurn = true, eye, eye, 0
	end
	local gun = MountedGun( ply )
	if gun then
		st.feetGoal = math.NormalizeAngle( gun:GetAngles().y )
	else
		if ctx.speed2d > MOVING_MINIMUM_SPEED and ctx.speed2d > 0.9 * ctx.maxGround then
			local velYaw = math.deg( math.atan2( ctx.vel.y, ctx.vel.x ) )
			if math.abs( math.NormalizeAngle( velYaw - eye ) ) > 100 then velYaw = velYaw + 180 end
			st.feetGoal = math.NormalizeAngle( velYaw )
		end
		if ShouldForceFeetToEyes( ply, st ) or CurTime() - st.lastTurn > FACE_FRONT_TIME then
			st.feetGoal = eye
		end
	end
	local range = ctx.incap and 360 or 90
	local offset = math.NormalizeAngle( st.feetGoal - eye )
	if offset > range then
		st.feetGoal = math.NormalizeAngle( eye + range )
	elseif offset < -range then
		st.feetGoal = math.NormalizeAngle( eye - range )
	end
	if st.feetCur ~= st.feetGoal then
		local turn = GetTurnRate( ply, st, ctx )
		st.feetCur = ConvergeAngles( st.feetGoal, eye, FEET_YAW_RATE * turn, FEET_MAX_YAW_RATE * turn, st.dt, st.feetCur )
	end
end

-- move 'value' toward 'target' at 'rate' * delta per second without overshooting
local function Approach( value, target, rate, dt )
	local delta = target - value
	local step = delta * rate * dt
	if math.abs( step ) >= math.abs( delta ) then return target end
	return value + step
end

local function ComputeAimPitch( st )
	local mult = st.aimMultiplier
	st.bodyPitch = Approach( st.bodyPitch, st.eyePitch, 12 * mult, st.dt )
	st.headPitch = Approach( st.headPitch, st.eyePitch - st.bodyPitch, 12 * mult, st.dt )
end

local function YawTo( from, to )
	local d = to - from
	return math.deg( math.atan2( d.y, d.x ) )
end

local function ComputeAimYaw( ply, st, ctx )
	local eye = st.eyeYaw
	local attacker = PinnedBy( ply )
	local kind = PinKind( ply )
	if Hanging( ply ) then
		local normal = S.GetHangNormal( ply )
		eye = math.deg( math.atan2( -normal.y, -normal.x ) )
	elseif ( kind == "tongue" or kind == "choke" ) and IsValid( attacker ) then
		eye = YawTo( attacker:GetPos(), ply:GetPos() )
	elseif ( kind == "pounce" or kind == "pummel" ) and IsValid( attacker ) then
		eye = ( attacker:IsPlayer() and attacker:EyeAngles().y or attacker:GetAngles().y ) + 180
	elseif InAction( ply ) then
		local partner = ply:GetNW2Entity( "L4DSurvivorActionPartner", NULL )
		if IsValid( partner ) then eye = YawTo( ply:GetPos(), partner:GetPos() ) end
	end

	local target = math.NormalizeAngle( eye - st.feetCur )
	if not MountedGun( ply ) then
		if target > 90 then
			target = 180 - target
		elseif target < -90 then
			target = -180 - target
		end
	end
	local mult = st.aimMultiplier
	local moving = ctx.speed2d > MOVING_MINIMUM_SPEED and 5 or 3
	st.bodyYaw = Approach( st.bodyYaw, target, 2 * mult * moving, st.dt )
	st.headYaw = Approach( st.headYaw, target - st.bodyYaw, 20 * mult, st.dt )
end

local function ComputeMoveYaw( ply, st, ctx )
	UpdateFootYaw( ply, st, ctx )
	local velYaw = math.deg( math.atan2( ctx.vel.y, ctx.vel.x ) )
	local moveYaw = math.rad( math.NormalizeAngle( st.feetCur - velYaw ) )
	if ctx.speed2d > MOVING_MINIMUM_SPEED and ctx.maxGround > 0 then
		local rate = math.Clamp( ctx.speed2d / ctx.maxGround, 0.01, 1 )
		st.moveX, st.moveY = math.cos( moveYaw ) * rate, math.sin( moveYaw ) * rate
	else
		st.moveX, st.moveY = 0, 0
	end
end

--------------------------------------------------------------------------------------------------------------
-- Fidgeting (CTerrorPlayerAnimState::UpdateFidgeting / CanFidget), server: networked as a gesture
--------------------------------------------------------------------------------------------------------------
local NO_FIDGET_POSES = { FIRSTAIDKIT = true, GREN = true, GASCAN = true, O2 = true, ELITES = true, DEFIB = true }

local function CanFidget( ply, st )
	if Incapacitated( ply ) or Hanging( ply ) or OnLadder( ply ) or InAction( ply ) then return false end
	local weapon = ActiveWeapon( ply )
	if weapon then
		if ( weapon.GetL4DShellStage and weapon:GetL4DShellStage() > 0 ) or weapon.m_bInReload then return false end
		if NO_FIDGET_POSES[ WeaponPose( weapon ) ] or IsZoomed( weapon ) then return false end
	end
	if S.LastHurt and CurTime() - S.LastHurt( ply ) < 5 then return false end
	if PinKind( ply ) ~= "" then return false end
	return true
end

local function UpdateFidgeting( ply, st )
	if not SERVER then return end
	local now = CurTime()
	if not st.fidgetAt then
		st.fidgetAt = now + math.random( fidgetMin:GetInt(), math.max( fidgetMin:GetInt(), fidgetMax:GetInt() ) )
		return
	end
	if now < st.fidgetAt then return end
	st.fidgetAt = now + math.random( fidgetMin:GetInt(), math.max( fidgetMin:GetInt(), fidgetMax:GetInt() ) )
	if ply:IsFlagSet( FL_FROZEN ) or not CanFidget( ply, st ) then return end
	if Terror.GetTimeSinceWeaponFired and Terror.GetTimeSinceWeaponFired( ply ) < 4 then return end
	if st.main ~= "ACT_IDLE" and st.main ~= "ACT_WALK" then return end
	S.PlayGesture( ply, "ACT_TERROR_FIDGET", SLOT_FLINCH )
end

--------------------------------------------------------------------------------------------------------------
-- CTerrorPlayerAnimState::Update
--------------------------------------------------------------------------------------------------------------
local function UpdateGestures( ply, st )
	-- ladder idle on the fidget slot
	if OnLadder( ply ) then
		if GestureActivity( st, SLOT_FIDGET ) ~= "ACT_TERROR_IDLE_LADDER" then
			StartGesture( ply, st, SLOT_FIDGET, "ACT_TERROR_IDLE_LADDER", true )
		end
	elseif st.gestures[ SLOT_FIDGET ] and st.gestures[ SLOT_FIDGET ].act == "ACT_TERROR_IDLE_LADDER" then
		StopGesture( ply, st, SLOT_FIDGET )
	end

	-- use-action animations (heal, revive, defib, pills...) held on the attack slot (UseAction_* gestures)
	local action = S.GetActionAnimation( ply )
	if action and action ~= "" then
		if st.actionAct ~= action or GestureActivity( st, SLOT_ATTACK ) ~= action then
			if StartGesture( ply, st, SLOT_ATTACK, action, false ) then st.actionAct = action end
		end
	elseif st.actionAct then
		local g = st.gestures[ SLOT_ATTACK ]
		if g and g.act == st.actionAct then StopGesture( ply, st, SLOT_ATTACK ) end
		st.actionAct = nil
	end
end

local function Update( ply, vel )
	local st = GetState( ply )
	local real = UnPredictedCurTime()
	if st.updated == real then return st end
	st.dt = st.updated and math.Clamp( real - st.updated, 0, 0.2 ) or 0
	st.updated = real
	local now = CurTime()

	-- advance the main sequence
	st.wrapped = false
	if st.seq >= 0 then
		local duration = ply:SequenceDuration( st.seq )
		local cycle = st.cycle + ( duration > 0 and st.dt * st.rate / duration or 0 )
		if cycle >= 1 then
			if IsLooping( ply, st.seq ) then
				cycle, st.wrapped = cycle % 1, true
			else
				cycle = 1
			end
		end
		st.cycle = cycle
	end

	-- pinned / hit state flags (set by PLAYERANIMEVENT_* in the SDK)
	local kind = PinKind( ply )
	if kind == "pummel" then st.pummeled = true end
	if kind == "pounce" then st.pounced = true end
	if kind == "tongue" or kind == "choke" then
		if not st.tongued then st.tongueStart = now end
		st.tongued = true
	end
	if Stamp( ply, st, "L4DTankPunched" ) then st.punched, st.pounced = true, false end
	if Stamp( ply, st, "L4DSurvivorResurrect" ) then st.resurrect = true end

	-- ShouldLockEyeYaw
	if not ( IsStaggering( ply ) or kind == "pummel" ) then
		local eyes = ply:EyeAngles()
		local yaw = math.NormalizeAngle( eyes.y )
		if st.eyeYaw ~= yaw then st.lastTurn = now end
		st.eyeYaw, st.eyePitch = yaw, math.NormalizeAngle( eyes.p )
	end

	local ctx = { vel = vel, speed2d = vel:Length2D(), onGround = ply:IsOnGround(), incap = Incapacitated( ply ) }
	ComputeMainSequence( ply, st, CalcMainActivity( ply, st, ctx ) )
	UpdateGestures( ply, st )
	UpdateFidgeting( ply, st )

	ctx.maxGround = GetCurrentMaxGroundSpeed( ply, st )
	st.aimMultiplier = GestureActive( st, SLOT_ATTACK ) and 5 or 1
	ComputeAimPitch( st )
	ComputeAimYaw( ply, st, ctx )
	ComputeMoveYaw( ply, st, ctx )

	local rate = 1
	if OnLadder( ply ) then
		rate = math.abs( vel.z ) / 100
	elseif MountedGun( ply ) and Terror.GetTimeSinceWeaponFired and Terror.GetTimeSinceWeaponFired( ply ) < 0.3 then
		rate = minigunAnimSpeed:GetFloat()
	end
	st.rate = rate

	-- tongue victim pose (usToThem.z, eyes to chest)
	st.tongueAngle = nil
	if st.main == "ACT_TERROR_DRAGGING_FROM_TONGUE" or st.main == "ACT_TERROR_HANGING_FROM_TONGUE" then
		local attacker = PinnedBy( ply )
		if IsValid( attacker ) then
			local dir = attacker:GetPos() - ply:GetPos()
			dir.z = dir.z + 32
			dir:Normalize()
			st.tongueAngle = math.Clamp( dir.z, st.main == "ACT_TERROR_DRAGGING_FROM_TONGUE" and 0 or -0.5, 1 )
		end
	end
	return st
end
S.UpdateAnimState = Update

function S.GetMainActivity( ply )
	local st = states[ ply ]
	return st and st.main, st and st.translated
end

local POSE_PARAMS = { "body_pitch", "head_pitch", "body_yaw", "head_yaw", "move_x", "move_y", "lean_x", "lean_y", "tongue_angle" }
local function ApplyPose( ply, st )
	ply:SetPlaybackRate( 0 )
	if st.seq >= 0 and ply:GetSequence() ~= st.seq then ply:SetSequence( st.seq ) end
	ply:SetCycle( st.cycle )
	local values = { st.bodyPitch, st.headPitch, st.bodyYaw, st.headYaw, st.moveX, st.moveY, 0, 0, st.tongueAngle }
	for i, name in ipairs( POSE_PARAMS ) do
		if values[ i ] ~= nil and ply:LookupPoseParameter( name ) >= 0 then ply:SetPoseParameter( name, values[ i ] ) end
	end
end

hook.Add( "CalcMainActivity", "Terror.Survivor", function( ply, vel )
	if not S.UsesAnimations( ply ) then return end
	local st = Update( ply, vel )
	return ACT_IDLE, st.seq
end )

hook.Add( "UpdateAnimation", "Terror.Survivor", function( ply, vel )
	if not S.UsesAnimations( ply ) then return end
	local st = Update( ply, vel )
	ApplyPose( ply, st )
	if CLIENT then
		ply:SetRenderAngles( Angle( 0, st.feetCur, 0 ) )
		if GAMEMODE and GAMEMODE.MouthMoveAnimation then GAMEMODE:MouthMoveAnimation( ply ) end
	end
	return true
end )

-- PLAYERANIMEVENT_* : networked gestures, jumping, and plain GMod weapons' attack/reload events
hook.Add( "DoAnimationEvent", "Terror.Survivor", function( ply, event, data )
	if not S.UsesAnimations( ply ) then return end
	local st = GetState( ply )
	if event == PLAYERANIMEVENT_CUSTOM_SEQUENCE then
		local slot, seq = math.floor( ( data or 0 ) / SLOT_BITS ), ( data or 0 ) % SLOT_BITS
		if seq == STOP_SEQUENCE then
			StopGesture( ply, st, slot )
		elseif seq >= 0 then
			StartGestureSequence( ply, st, slot, seq, true )
		end
	elseif event == PLAYERANIMEVENT_JUMP then
		st.jumping = true
	elseif event == PLAYERANIMEVENT_ATTACK_PRIMARY or event == PLAYERANIMEVENT_RELOAD then
		local weapon = ActiveWeapon( ply )
		if weapon and not weapon.L4DSurvivorPose then
			local prefix = event == PLAYERANIMEVENT_RELOAD and "ACT_RELOAD_" or "ACT_PRIMARYATTACK_"
			StartGesture( ply, st, SLOT_ATTACK, prefix .. "PISTOL", true )
		end
	end
	return ACT_INVALID
end )

if CLIENT then
	-- GMod's C++ animstate rewrites pose parameters and render angles after UpdateAnimation; re-apply ours
	hook.Add( "PrePlayerDraw", "Terror.Survivor", function( ply )
		if not S.UsesAnimations( ply ) then return end
		local st = states[ ply ]
		if not st then return end
		ApplyPose( ply, st )
		ply:SetRenderAngles( Angle( 0, st.feetCur, 0 ) )
		ply:InvalidateBoneCache()

		-- ShouldHideWeapon
		local weapon = ActiveWeapon( ply )
		if weapon then
			local kind = PinKind( ply )
			weapon:SetNoDraw( IsActor( ply ) or kind == "pounce" or kind == "pummel" or kind == "jockey" )
		end
	end )
end

if not SERVER then return end

--------------------------------------------------------------------------------------------------------------
-- Server: walking flag, stagger, flinch, calm
--------------------------------------------------------------------------------------------------------------
hook.Add( "SetupMove", "Terror.SurvivorAnimWalk", function( ply, mv )
	if not S.UsesAnimations( ply ) then return end
	local walking
	local bot = ply.L4DSurvivorBot
	if bot then
		walking = ( bot.legsWalkUntil or 0 ) > CurTime() or mv:KeyDown( IN_SPEED )
	else
		local walk = rawget( _G, "IN_WALK" )
		walking = ( walk ~= nil and mv:KeyDown( walk ) ) or ( mv:KeyDown( IN_SPEED ) and ply:GetRunSpeed() < ply:GetWalkSpeed() )
	end
	if ply:GetNW2Bool( "L4DSurvivorWalking", false ) ~= walking then ply:SetNW2Bool( "L4DSurvivorWalking", walking ) end
end )

-- type: 0-3 shoved forward/backward/left/right, 4-7 hunter pounce knockoff forward/backward/left/right
function S.SetStagger( ply, kind, duration )
	ply:SetNW2Int( "L4DSurvivorStaggerType", kind )
	ply:SetNW2Float( "L4DSurvivorStaggerUntil", CurTime() + ( duration or 1 ) )
end

-- CTerrorPlayerAnimState::DoAnimationEvent( PLAYERANIMEVENT_FLINCH_* )
function S.Flinch( ply )
	local st = GetState( ply )
	if GestureActive( st, SLOT_FLINCH ) and GestureCycle( st, SLOT_FLINCH ) < 0.5 then return end
	if PinKind( ply ) == "jockey" then return end
	S.PlayGesture( ply, Hanging( ply ) and "ACT_TERROR_FLINCH_LEDGE" or "ACT_TERROR_FLINCH", SLOT_FLINCH )
end

local calmInhibit = setmetatable( {}, { __mode = "k" } )
local CALM_WEAPON_DELAY, CALM_DAMAGE_DELAY, CALM_DEPLOY_DELAY, CALM_RECENT_ENEMY_DELAY = 5, 5, 2, 5

-- CTerrorPlayer::InhibitCalm
function S.InhibitCalm( ply, seconds )
	local until_ = CurTime() + seconds
	if ( calmInhibit[ ply ] or 0 ) > until_ then return end
	calmInhibit[ ply ] = until_
end

hook.Add( "PostEntityTakeDamage", "Terror.SurvivorAnimDamage", function( victim, dmg, took )
	if not took or not IsValid( victim ) or not victim:IsPlayer() or not S.UsesAnimations( victim ) then return end
	S.InhibitCalm( victim, CALM_DAMAGE_DELAY )
	local attacker = dmg:GetAttacker()
	if IsValid( attacker ) and ( ( Terror.IsInfected and Terror.IsInfected( attacker ) )
		or ( Terror.IsInfectedTeam and Terror.IsInfectedTeam( attacker ) ) ) then
		S.Flinch( victim )
	end
end )

hook.Add( "PlayerSwitchWeapon", "Terror.SurvivorAnimCalm", function( ply )
	if S.UsesAnimations( ply ) then S.InhibitCalm( ply, CALM_DEPLOY_DELAY ) end
end )

-- NearbyCalmInhibitor: gunfire un-calms survivors within 500 units
hook.Add( "EntityFireBullets", "Terror.SurvivorAnimCalm", function( shooter )
	if not IsValid( shooter ) or ( Terror.IsInfectedTeam and Terror.IsInfectedTeam( shooter ) ) then return end
	local origin = shooter:GetPos()
	for _, ply in ipairs( player.GetAll() ) do
		if ply:Alive() and S.UsesAnimations( ply ) then
			local distance = ply:GetPos():Distance( origin )
			if distance <= 500 then
				S.InhibitCalm( ply, 1 + ( 500 - distance ) / 500 * ( CALM_WEAPON_DELAY - 1 ) )
			end
		end
	end
end )

-- CTerrorPlayer::UpdateCalmAnimState
local function UpdateCalm( ply )
	local now = CurTime()
	local bot = ply.L4DSurvivorBot
	if Incapacitated( ply ) or IsGoingToDie( ply ) or IsOnFumes( ply ) or ( calmInhibit[ ply ] or 0 ) > now
		or ( bot and now - ( bot.lastCombat or -math.huge ) < CALM_RECENT_ENEMY_DELAY ) then
		return false
	end
	if ply:FlashlightIsOn() or IsZoomed( ActiveWeapon( ply ) ) then
		S.InhibitCalm( ply, 4 )
		return false
	end
	return not InAction( ply )
end

local nextCalm = 0
hook.Add( "Think", "Terror.SurvivorAnimCalm", function()
	local now = CurTime()
	if now < nextCalm then return end
	nextCalm = now + 0.25
	for _, ply in ipairs( player.GetAll() ) do
		if ply:Alive() and S.UsesAnimations( ply ) then
			local calm = UpdateCalm( ply )
			if ply:GetNW2Bool( "L4DSurvivorCalm", false ) ~= calm then ply:SetNW2Bool( "L4DSurvivorCalm", calm ) end
		end
	end
end )
