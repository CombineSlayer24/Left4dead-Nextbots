-- tankshared.lua (shared)
-- The Tank boss: cvars, models, particles, and the player Tank's animation/movement rules
-- (terrorplayeranimstate.cpp / terrorgamemovement.cpp equivalents). Players and FakeClient bots playing the
-- Tank carry NW2Bool "TerrorTank"; the NPC version is the "l4d_tank" NextBot.

Terror = Terror or {}
Terror.Tank = Terror.Tank or {}
local Tank = Terror.Tank

local SHARED = { FCVAR_ARCHIVE, FCVAR_REPLICATED }
local CHEAT = { FCVAR_CHEAT, FCVAR_REPLICATED }

Tank.cv = Tank.cv or {
	health              = CreateConVar( "z_tank_health", "4000", SHARED, "Tank health (scaled by difficulty)" ),
	speed               = CreateConVar( "z_tank_speed", "210", SHARED, "Tank run speed" ),
	walk_speed          = CreateConVar( "z_tank_walk_speed", "100", SHARED, "Tank walk speed" ),
	allow_human         = CreateConVar( "z_tank_allow_human", "0", SHARED, "Allow players to play as the Tank (l4d_become_tank)" ),
	throw_interval      = CreateConVar( "z_tank_throw_interval", "5", CHEAT, "Seconds between Tank rock throws" ),
	throw_force         = CreateConVar( "z_tank_throw_force", "800", CHEAT ),
	throw_allow         = CreateConVar( "z_tank_throw_allow", "1", SHARED, "Tanks may throw rocks" ),
	rock_gravity        = CreateConVar( "z_tank_rock_gravity", "0.4", CHEAT ),
	rock_radius         = CreateConVar( "z_tank_rock_radius", "48", CHEAT, "Rock hits targets whose center passes this close to its path" ),
	windup_time         = CreateConVar( "tank_windup_time", "0.5", CHEAT ),
	swing_interval      = CreateConVar( "tank_swing_interval", "1.5", CHEAT ),
	swing_fast_interval = CreateConVar( "tank_swing_fast_interval", "0.6", CHEAT ),
	swing_miss_interval = CreateConVar( "tank_swing_miss_interval", "1.0", CHEAT ),
	swing_duration      = CreateConVar( "tank_swing_duration", "0.2", CHEAT ),
	swing_range         = CreateConVar( "tank_swing_range", "56", CHEAT ),
	fist_radius         = CreateConVar( "tank_fist_radius", "15", CHEAT ),
	frustration         = CreateConVar( "z_frustration", "1", SHARED, "Human Tanks lose control when they don't attack for too long" ),
	frustration_lifetime = CreateConVar( "z_frustration_lifetime", "20", CHEAT ),
	frustration_los_delay = CreateConVar( "z_frustration_los_delay", "2", CHEAT ),
	burn_normal         = CreateConVar( "tank_burn_duration", "75", CHEAT, "Seconds a burning Tank lives (Easy/Normal)" ),
	burn_hard           = CreateConVar( "tank_burn_duration_hard", "80", CHEAT ),
	burn_expert         = CreateConVar( "tank_burn_duration_expert", "85", CHEAT ),
	stuck_failsafe      = CreateConVar( "tank_stuck_failsafe", "1", CHEAT, "Bot Tanks that are stuck and unseen kill themselves" ),
	ground_pound_duration = CreateConVar( "tank_ground_pound_duration", "1.5", CHEAT ),
	footstep_shake_amp  = CreateConVar( "z_tank_footstep_shake_amplitude", "5", CHEAT ),
	footstep_shake_radius = CreateConVar( "z_tank_footstep_shake_radius", "750", CHEAT ),
}
local cv = Tank.cv
cv.footstep_shake_duration = cv.footstep_shake_duration or CreateConVar( "z_tank_footstep_shake_duration", "2", CHEAT )
cv.footstep_shake_interval = cv.footstep_shake_interval or CreateConVar( "z_tank_footstep_shake_interval", "0.4", CHEAT )
cv.frustration_blink_percent = cv.frustration_blink_percent or CreateConVar( "z_frustration_blink_percent", "0.75", CHEAT )
cv.frustration_blink_rate = cv.frustration_blink_rate or CreateConVar( "z_frustration_blink_rate", "10", CHEAT )

-- hulk.mdl is in left4dead2, the others in the DLC/update content
Tank.MODELS = {
	"models/infected/hulk.mdl",
	"models/infected/hulk_dlc3.mdl",
	"models/infected/hulk_l4d1.mdl",
}

-- matching first-person claws
Tank.VIEWMODELS = {
	[ "models/infected/hulk.mdl" ] = "models/v_models/weapons/v_claw_hulk.mdl",
	[ "models/infected/hulk_dlc3.mdl" ] = "models/v_models/weapons/v_claw_hulk_dlc3.mdl",
	[ "models/infected/hulk_l4d1.mdl" ] = "models/v_models/weapons/v_claw_hulk_l4d1.mdl",
}

function Tank.IsTankModel( mdl )
	if not mdl then return false end
	mdl = string.lower( mdl )
	for _, m in ipairs( Tank.MODELS ) do
		if m == mdl then return true end
	end
	return false
end

function Tank.SelectModel()
	for _, m in ipairs( Tank.MODELS ) do
		if util.IsValidModel( m ) then return m end
	end
	return nil
end

function Tank.GetViewModel( worldModel )
	local vm = Tank.VIEWMODELS[ string.lower( worldModel or "" ) ]
	if vm and util.IsValidModel( vm ) then return vm end
	vm = Tank.VIEWMODELS[ Tank.MODELS[ 1 ] ]
	if util.IsValidModel( vm ) then return vm end
	return "models/weapons/c_arms.mdl"
end

-- Player (human or FakeClient) playing the Tank
function Tank.IsPlayerTank( ent )
	return IsValid( ent ) and ent:IsPlayer() and ent:GetNW2Bool( "TerrorTank", false )
end

-- Any Tank (player or NPC)
function Tank.IsTank( ent )
	if not IsValid( ent ) then return false end
	if ent:IsPlayer() then return ent:GetNW2Bool( "TerrorTank", false ) end
	return ent:GetClass() == "l4d_tank"
end

--------------------------------------------------------------------------------------------------------------
-- Difficulty (shared copy: terrorutil is server-only)
--------------------------------------------------------------------------------------------------------------
function Tank.GetDifficulty()
	if Terror.GetDifficulty then return Terror.GetDifficulty() end
	local skill = game.GetSkillLevel()
	if skill <= 1 then return "Easy" end
	if skill >= 3 then return "Hard" end
	return "Normal"
end

local HEALTH_SCALE = { Easy = 0.75, Normal = 1.0, Hard = 2.0, Impossible = 2.0 }

-- z_tank_health scaled by difficulty (CTerrorPlayer::SetZombieClass for the Tank)
function Tank.GetMaxHealth()
	local scale = HEALTH_SCALE[ Tank.GetDifficulty() ] or 1.0
	return math.max( 1, math.floor( cv.health:GetFloat() * scale ) )
end

--------------------------------------------------------------------------------------------------------------
-- Particles (particles/tank_fx.pcf from Left 4 Dead 2)
--------------------------------------------------------------------------------------------------------------
local TANK_PCF = "particles/tank_fx.pcf"
Tank.PARTICLES = {
	"tank_rock_throw_rock", "tank_rock_throw_impact", "tank_survivor_pound",
	"tank_object_throw", "tank_rock_throw_ground_generic",
}

if Tank.HasParticles == nil then
	Tank.HasParticles = false
	if file.Exists( TANK_PCF, "GAME" ) then
		game.AddParticles( TANK_PCF )
		for _, name in ipairs( Tank.PARTICLES ) do PrecacheParticleSystem( name ) end
		Tank.HasParticles = true
	end
end

-- HL2 stand-ins when L4D2's particles aren't mounted
local PARTICLE_FALLBACK = {
	tank_rock_throw_impact = "ThumperDust",
	tank_survivor_pound = "ThumperDust",
	tank_object_throw = "ThumperDust",
	tank_rock_throw_ground_generic = "ThumperDust",
}

-- Spawn a particle at a position (server: networked to everyone)
function Tank.Particle( name, pos, ang )
	if Tank.HasParticles then
		ParticleEffect( name, pos, ang or angle_zero )
		return
	end
	local fallback = PARTICLE_FALLBACK[ name ]
	if fallback then
		local ed = EffectData()
		ed:SetOrigin( pos )
		ed:SetScale( 64 )
		ed:SetMagnitude( 1 )
		util.Effect( fallback, ed, true, true )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Sequence lookup by activity name (L4D activities aren't GMod ACT_* enums)
--------------------------------------------------------------------------------------------------------------
local seqCache = {}

-- Rebuilt whenever the sequence count disagrees (the client can see the new model name before the
-- studio model is ready). Tables without ACT_IDLE aren't trusted for long, so a bad build can't T-pose forever.
local function GetSequenceTable( ent )
	local mdl = ent:GetModel() or ""
	local count = ent:GetSequenceCount() or 0
	local entry = seqCache[ mdl ]
	if entry and entry.count == count and ( entry.valid or CurTime() < entry.retry ) then return entry.acts end

	local t = {}
	for i = 0, count - 1 do
		local name = ent:GetSequenceActivityName( i )
		if name and name ~= "" then
			name = string.upper( name )
			t[ name ] = t[ name ] or {}
			table.insert( t[ name ], i )
		end
	end
	seqCache[ mdl ] = { acts = t, count = count, valid = t.ACT_IDLE ~= nil or t.ACT_IDLE_PISTOL ~= nil, retry = CurTime() + 1 }
	return t
end

-- First sequence playing 'act' (deterministic, so both realms agree), or -1
function Terror.LookupActivitySequence( ent, act )
	local list = GetSequenceTable( ent )[ act ]
	return list and list[ 1 ] or -1
end
Tank.LookupActivitySequence = Terror.LookupActivitySequence

-- Random sequence playing 'act' (server picks, then networks the index), or -1
function Tank.RandomActivitySequence( ent, act )
	local list = GetSequenceTable( ent )[ act ]
	if not list then return -1 end
	return list[ math.random( #list ) ]
end

function Tank.HasActivity( ent, act )
	return GetSequenceTable( ent )[ act ] ~= nil
end

--------------------------------------------------------------------------------------------------------------
-- TankLocomotion::ClimbUpToLedge's climb table. The heights come from each sequence's root motion ("they
-- don't quite match the values in the activity name!"), measured once per model.
--------------------------------------------------------------------------------------------------------------
local CLIMB_ACTS = {
	"ACT_TERROR_CLIMB_36_FROM_STAND", "ACT_TERROR_CLIMB_38_FROM_STAND", "ACT_TERROR_CLIMB_50_FROM_STAND",
	"ACT_TERROR_CLIMB_70_FROM_STAND", "ACT_TERROR_CLIMB_115_FROM_STAND", "ACT_TERROR_CLIMB_130_FROM_STAND",
	"ACT_TERROR_CLIMB_150_FROM_STAND", "ACT_TERROR_CLIMB_166_FROM_STAND",
}
Tank.LOW_LEDGE_MIN_HEIGHT = 30	-- lower than this, just jump
local climbCache = {}

local function GetClimbs( ent )
	local mdl = ent:GetModel() or ""
	local list = climbCache[ mdl ]
	if list then return list end

	list = {}
	for _, act in ipairs( CLIMB_ACTS ) do
		local seq = Tank.LookupActivitySequence( ent, act )
		if seq >= 0 then
			local ok, delta = ent:GetSequenceMovement( seq, 0, 1 )
			local height = ( ok and delta and delta.z > 1 ) and delta.z or tonumber( string.match( act, "(%d+)_FROM" ) )
			list[ #list + 1 ] = { act = act, seq = seq, height = height }
		end
	end
	if #list > 0 then climbCache[ mdl ] = list end
	return list
end

-- The highest climb at or below the ledge (we rise into it), except the mantle ("jump" climb), which is only
-- used for ledges below its own height. Returns the climb { act, seq, height }, or nil if the model has none.
function Tank.SelectClimb( ent, ledgeHeight )
	local list = GetClimbs( ent )
	if #list == 0 then return nil end
	if #list == 1 then return list[ 1 ] end

	local which = 2
	for i = #list, 3, -1 do
		if ledgeHeight >= list[ i ].height then
			which = i
			break
		end
	end
	if which == 2 and ledgeHeight < list[ 1 ].height then which = 1 end
	return list[ which ]
end

-- Highest ledge the Tank's animations reach
function Tank.GetMaxClimbHeight( ent )
	local best = 0
	for _, c in ipairs( GetClimbs( ent ) ) do best = math.max( best, c.height ) end
	return best
end

--------------------------------------------------------------------------------------------------------------
-- Player Tank animation (CTerrorPlayerAnimState for ZOMBIE_CLASS_TANK)
-- Full-body "main" sequences (throw, rage, ground pound, death) are networked by the server:
--   NW2Int TankSeq, NW2Float TankSeqStart, NW2Float TankSeqEnd
--------------------------------------------------------------------------------------------------------------
if SERVER then
	-- Play a full-body sequence on a player Tank; returns its duration (0 if the model lacks 'act')
	function Tank.PlayMainActivity( ply, act )
		local seq = Tank.RandomActivitySequence( ply, act )
		if seq < 0 then return 0 end
		return Tank.PlayMainSequence( ply, seq ), seq
	end

	function Tank.PlayMainSequence( ply, seq )
		local duration = ply:SequenceDuration( seq )
		if duration <= 0 then duration = 1 end
		local now = CurTime()
		ply:SetNW2Int( "TankSeq", seq )
		ply:SetNW2Float( "TankSeqStart", now )
		ply:SetNW2Float( "TankSeqEnd", now + duration )
		return duration
	end

	function Tank.StopMainActivity( ply )
		ply:SetNW2Int( "TankSeq", -1 )
		ply:SetNW2Float( "TankSeqEnd", 0 )
	end
end

local function GetMainSequence( ply )
	local seq = ply:GetNW2Int( "TankSeq", -1 )
	if seq < 0 or seq >= ( ply:GetSequenceCount() or 0 ) then return nil end
	local endTime = ply:GetNW2Float( "TankSeqEnd", 0 )
	if CurTime() >= endTime then return nil end
	return seq, ply:GetNW2Float( "TankSeqStart", 0 ), endTime
end
Tank.GetMainSequence = GetMainSequence

local RUN_THRESHOLD = 150
local MOVE_THRESHOLD = 10

-- The hulk has none of the player ACT_MP_* activities, so any frame using the default player
-- animations T-poses. Also match on the model: NW2 vars can arrive after the model (spawn) or be
-- cleared before the player stops drawing (death -> ClearPlayerTank).
local tankModelMemo = {}
local function UsesTankAnims( ply )
	if ply:GetNW2Bool( "TerrorTank", false ) then return true end
	local mdl = ply:GetModel()
	if not mdl then return false end
	local is = tankModelMemo[ mdl ]
	if is == nil then
		is = Tank.IsTankModel( mdl )
		tankModelMemo[ mdl ] = is
	end
	return is
end
Tank.UsesTankAnims = UsesTankAnims

hook.Add( "CalcMainActivity", "Terror.Tank", function( ply, vel )
	if not UsesTankAnims( ply ) then return end

	local seq = GetMainSequence( ply )
	if seq then return ACT_IDLE, seq end

	local act
	local speed = vel:Length2D()

	if ply:GetMoveType() == MOVETYPE_LADDER then
		act = vel.z < -5 and "ACT_CLIMB_DOWN" or "ACT_CLIMB_UP"
	elseif not ply:IsOnGround() and ply:WaterLevel() < 2 then
		act = "ACT_JUMP"
	elseif ply:Crouching() then
		act = speed > MOVE_THRESHOLD and "ACT_RUN_CROUCH" or "ACT_CROUCHIDLE"
	elseif speed > RUN_THRESHOLD then
		act = "ACT_RUN"
	elseif speed > MOVE_THRESHOLD then
		act = "ACT_WALK"
	else
		act = "ACT_IDLE"
	end

	local s = Tank.LookupActivitySequence( ply, act )
	if s < 0 then s = Tank.LookupActivitySequence( ply, "ACT_IDLE" ) end
	if s < 0 then s = ply:SelectWeightedSequence( ACT_IDLE ) or -1 end
	if s < 0 then s = ply:LookupSequence( "idle" ) or -1 end
	return ACT_IDLE, s
end )

hook.Add( "UpdateAnimation", "Terror.Tank", function( ply, vel, maxSeqGroundSpeed )
	if not UsesTankAnims( ply ) then return end

	local seq, start, finish = GetMainSequence( ply )
	if seq then
		-- drive the cycle from time so every realm (and the server's hitboxes) agree
		ply:SetPlaybackRate( 0 )
		ply:SetCycle( math.Clamp( ( CurTime() - start ) / math.max( finish - start, 0.01 ), 0, 1 ) )
	else
		local speed = vel:Length()
		local groundSpeed = ply:GetSequenceGroundSpeed( ply:GetSequence() )
		local rate = 1
		if ply:GetMoveType() == MOVETYPE_LADDER then
			rate = math.Clamp( math.abs( vel.z ) / 60, 0, 2 )
		elseif speed > MOVE_THRESHOLD and groundSpeed > 1 then
			rate = math.Clamp( speed / groundSpeed, 0.5, 2 )
		end
		ply:SetPlaybackRate( rate )
	end

	-- aim the torso (body_pitch, like ZombieBotBody:AimHeadTowards)
	if ply:LookupPoseParameter( "body_pitch" ) >= 0 then
		ply:SetPoseParameter( "body_pitch", math.Clamp( math.NormalizeAngle( ply:EyeAngles().p ), -90, 90 ) )
	end
	if ply:LookupPoseParameter( "body_yaw" ) >= 0 then
		ply:SetPoseParameter( "body_yaw", 0 )
	end

	return true
end )

-- Attack gestures (layered over running): ply:DoCustomAnimEvent( PLAYERANIMEVENT_CUSTOM_SEQUENCE, seq )
hook.Add( "DoAnimationEvent", "Terror.Tank", function( ply, event, data )
	if not UsesTankAnims( ply ) then return end
	if event == PLAYERANIMEVENT_CUSTOM_SEQUENCE then
		if data and data >= 0 then
			ply:AddVCDSequenceToGestureSlot( GESTURE_SLOT_ATTACK_AND_RELOAD, data, 0, true )
		end
		return ACT_INVALID
	end
	if event == PLAYERANIMEVENT_ATTACK_PRIMARY or event == PLAYERANIMEVENT_ATTACK_SECONDARY then
		-- the claw plays its own gestures
		return ACT_INVALID
	end
end )

-- Play an attack gesture on a player Tank (predicted: call on both realms from weapon code)
function Tank.PlayGesture( ply, act )
	local seq = Tank.LookupActivitySequence( ply, act )
	if seq < 0 then return end
	if SERVER or IsFirstTimePredicted() then
		ply:DoCustomAnimEvent( PLAYERANIMEVENT_CUSTOM_SEQUENCE, seq )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Movement (CTerrorGameMovement): frozen while throwing/raging/dying, slowed by fire and gunfire
--------------------------------------------------------------------------------------------------------------
local FREEZE_BUTTONS = bit.bnot( bit.bor( IN_JUMP, IN_DUCK ) )

hook.Add( "SetupMove", "Terror.Tank", function( ply, mv, cmd )
	if not ply:GetNW2Bool( "TerrorTank", false ) then return end

	if ply:GetNW2Bool( "TankFrozen", false ) then
		mv:SetForwardSpeed( 0 )
		mv:SetSideSpeed( 0 )
		mv:SetUpSpeed( 0 )
		mv:SetButtons( bit.band( mv:GetButtons(), FREEZE_BUTTONS ) )
		local v = mv:GetVelocity()
		mv:SetVelocity( Vector( 0, 0, math.min( v.z, 0 ) ) )
		return
	end

	local scale = ply:GetNW2Float( "TankSpeedScale", 1 )
	if scale < 1 then
		mv:SetMaxClientSpeed( mv:GetMaxClientSpeed() * scale )
		mv:SetMaxSpeed( mv:GetMaxSpeed() * scale )
	end
end )

-- raw step waves, used if L4D2's "Tank.*" sound scripts didn't register
Tank.FOOTSTEP_WAVES = {
	"player/footsteps/tank/walk/tank_walk01.wav", "player/footsteps/tank/walk/tank_walk02.wav",
	"player/footsteps/tank/walk/tank_walk03.wav", "player/footsteps/tank/walk/tank_walk04.wav",
	"player/footsteps/tank/walk/tank_walk05.wav", "player/footsteps/tank/walk/tank_walk06.wav",
}

if SERVER then
	-- CTerrorPlayer::OnFootstep - the ground shakes around a running Tank
	function Tank.FootstepShake( ent )
		local now = CurTime()
		if ( ent.m_tankNextShake or 0 ) > now then return end
		ent.m_tankNextShake = now + cv.footstep_shake_interval:GetFloat()
		util.ScreenShake( ent:GetPos(), cv.footstep_shake_amp:GetFloat(), 150, cv.footstep_shake_duration:GetFloat(), cv.footstep_shake_radius:GetFloat() )
	end

	-- Player Tanks: the hulk model's steps are AE_FOOTSTEP anim events, which players never handle
	-- (the "Unhandled animation event" spam with developer 1). The server doesn't reliably advance a player's
	-- cycle, so run our own clock over the locomotion sequence (duration / playback rate) and step when it
	-- passes an event, like the NPC's body does.
	function Tank.UpdatePlayerFootsteps( ply )
		local ZB = Terror.ZombieBot
		if not ( ZB and ZB.DispatchFootsteps ) then return end

		ply.FootstepPrefix = "Tank."
		ply.FootstepFallback = Tank.FOOTSTEP_WAVES
		ply.FootstepFallbackLevel = 120

		local now = CurTime()
		local dt = math.Clamp( now - ( ply.m_tankStepTime or now ), 0, 0.25 )
		ply.m_tankStepTime = now

		local onGround = ply:IsOnGround() and ply:GetMoveType() == MOVETYPE_WALK
		local speed = ply:GetVelocity():Length2D()
		local moving = onGround and speed > MOVE_THRESHOLD and not GetMainSequence( ply )

		if not moving then
			ply.m_tankStepCycle = nil
			return
		end

		local seq = ply:GetSequence()
		local duration = seq >= 0 and ply:SequenceDuration( seq ) or 0
		local rate = 1
		local groundSpeed = seq >= 0 and ply:GetSequenceGroundSpeed( seq ) or 0
		if groundSpeed > 1 then rate = math.Clamp( speed / groundSpeed, 0.5, 2 ) end

		local hasEvents = false
		if duration > 0 then
			local from = ply.m_tankStepCycle
			local to = ( ( from or ply:GetCycle() or 0 ) + dt * rate / duration ) % 1
			if from and seq == ply.m_tankStepSeq then
				hasEvents = ZB.DispatchFootsteps( ply, from, to )
			else
				hasEvents = true
			end
			ply.m_tankStepSeq, ply.m_tankStepCycle = seq, to
		end

		-- sequences without step events: alternate feet on a timer
		if not hasEvents and ZB.PlayFootstepSound and now >= ( ply.m_tankStepTimer or 0 ) then
			ply.m_tankStepTimer = now + ( speed >= RUN_THRESHOLD and 0.35 or 0.55 )
			ply.m_tankStepLeft = not ply.m_tankStepLeft
			ZB.PlayFootstepSound( ply, ply.m_tankStepLeft )
		end

		if speed >= RUN_THRESHOLD then
			Tank.FootstepShake( ply )
		end
	end
end

-- Footsteps are played by Tank.UpdatePlayerFootsteps; silence the default player steps
hook.Add( "PlayerFootstep", "Terror.Tank", function( ply )
	if UsesTankAnims( ply ) then return true end
end )

-- The Tank only holds its claws
hook.Add( "PlayerCanPickupWeapon", "Terror.Tank", function( ply, wep )
	if ply:GetNW2Bool( "TerrorTank", false ) and wep:GetClass() ~= "weapon_tank_claw" then return false end
end )

--------------------------------------------------------------------------------------------------------------
-- HUD for a player Tank: health, frustration and rock cooldown
--------------------------------------------------------------------------------------------------------------
if CLIENT then
	----------------------------------------------------------------------------------------------------------
	-- C_TerrorPlayer::CalcViewModifications: a Tank playing a full-body sequence (rock throw, rage, victory,
	-- death) swings the camera behind itself (GetIdealViewDistance: -96 for IsMotionControlledXY /
	-- IsExternalViewDesired activities) and back again when it ends
	----------------------------------------------------------------------------------------------------------
	local TANK_VIEW_DISTANCE = -96
	local ZOOM_IN_SPEED = 58		-- toward the ideal offset (moving out)
	local ZOOM_OUT_SPEED = 512		-- "Bigger, so zoom back faster"
	local VIEW_RAISE = 24			-- "go a little higher if this is a 3rd-person tank"
	local RAISE_SPEED = 50 / 0.5	-- first_aid_kit_view_duration
	local WALL_MIN, WALL_MAX = Vector( -7, -7, -7 ), Vector( 7, 7, 7 )

	local viewDistance, viewRaise = 0, 0
	local viewTrace = {
		mins = WALL_MIN, maxs = WALL_MAX, mask = MASK_SOLID,
		filter = function( e ) return not ( e:IsPlayer() or e:IsNPC() or e:IsNextBot() ) end,
	}

	local function IdealViewDistance( ply )
		if ply:Alive() and UsesTankAnims( ply ) and GetMainSequence( ply ) then return TANK_VIEW_DISTANCE end
		return 0
	end

	function Tank.IsInThirdPersonView()
		return viewDistance ~= 0
	end

	hook.Add( "CalcView", "Terror.Tank", function( ply, origin, angles, fov, znear, zfar )
		if ply ~= LocalPlayer() then return end
		local viewEnt = ply:GetViewEntity()
		if ply:InVehicle() or ( IsValid( viewEnt ) and viewEnt ~= ply ) then
			viewDistance, viewRaise = 0, 0
			return
		end

		local ideal = IdealViewDistance( ply )
		local ft = FrameTime()
		if viewDistance < ideal then
			viewDistance = math.min( viewDistance + ft * ZOOM_OUT_SPEED, ideal )
		elseif viewDistance > ideal then
			viewDistance = math.max( viewDistance - ft * ZOOM_IN_SPEED, ideal )
		end

		local targetRaise = viewDistance ~= 0 and VIEW_RAISE or 0
		local raiseStep = ft * RAISE_SPEED * ( targetRaise == 0 and 2 or 1 )
		viewRaise = viewRaise + math.Clamp( targetRaise - viewRaise, -raiseStep, raiseStep )

		if viewDistance == 0 and viewRaise == 0 then return end

		local eye = origin + Vector( 0, 0, viewRaise )
		local camPos = eye
		if viewDistance ~= 0 then
			viewTrace.start = eye
			viewTrace.endpos = eye + angles:Forward() * viewDistance
			local tr = util.TraceHull( viewTrace )
			if tr.Fraction < 1 then
				viewDistance = math.min( -0.1, -tr.HitPos:Distance( eye ) )
			end
			camPos = tr.HitPos
		end

		return { origin = camPos, angles = angles, fov = fov, znear = znear, zfar = zfar, drawviewer = viewDistance ~= 0 }
	end )

	hook.Add( "ShouldDrawLocalPlayer", "Terror.Tank", function( ply )
		if viewDistance ~= 0 then return true end
	end )

	hook.Add( "PreDrawViewModel", "Terror.Tank", function( vm, ply )
		if viewDistance ~= 0 then return true end
	end )

	-- the infected HUD is in terror/hud/cl_infectedhud.lua
end
