-- zombiebotbody.lua
-- Port of game/server/terror/zombiebot/zombiebotbody.cpp
-- Common infected body interface: animation activities, postures, arousal, eye position and root motion.

Terror = Terror or {}
Terror.ZombieBot = Terror.ZombieBot or {}

local GetActivityFlags = Terror.ZombieBot.GetActivityFlags
local band, bor = bit.band, bit.bor

-- IBody::PostureType
NB.STAND  = 0
NB.CROUCH = 1
NB.SIT    = 2
NB.CRAWL  = 3
NB.LIE    = 4

-- IBody::ArousalType
NB.NEUTRAL = 0
NB.ALERT   = 1
NB.INTENSE = 2

-- IBody::LookAtPriorityType
NB.BORING      = 0
NB.INTERESTING = 1
NB.IMPORTANT   = 2
NB.CRITICAL    = 3

local STAND, CROUCH, SIT, LIE = NB.STAND, NB.CROUCH, NB.SIT, NB.LIE
local NEUTRAL = NB.NEUTRAL

local MOTION_CONTROLLED_XY     = NB.MOTION_CONTROLLED_XY
local MOTION_CONTROLLED_Z      = NB.MOTION_CONTROLLED_Z
local ACTIVITY_UNINTERRUPTIBLE = NB.ACTIVITY_UNINTERRUPTIBLE
local ACTIVITY_TRANSITORY      = NB.ACTIVITY_TRANSITORY
local ENTINDEX_PLAYBACK_RATE   = NB.ENTINDEX_PLAYBACK_RATE
local MOTION_CONTROLLED        = bor( MOTION_CONTROLLED_XY, MOTION_CONTROLLED_Z )

local ACT_INVALID = "ACT_INVALID"
NB.ACT_INVALID = ACT_INVALID

local z_falling_land_forward_speed = CreateConVar( "z_falling_land_forward_speed", "200", FCVAR_CHEAT )
local z_falling_land_speed         = CreateConVar( "z_falling_land_speed", "200", FCVAR_CHEAT )
local z_falling_land_hard_speed    = CreateConVar( "z_falling_land_hard_speed", "400", FCVAR_CHEAT )
local z_vocalize_shot_interval     = CreateConVar( "z_vocalize_shot_interval", "0.5", FCVAR_CHEAT )
local z_move                       = CreateConVar( "z_move", "1", FCVAR_CHEAT, "If zero, infected don't move" )

--------------------------------------------------------------------------------------------------------------
-- Per-model sequence cache: activity name -> { {seq, weight}, ... }, totals and looping flags
--------------------------------------------------------------------------------------------------------------
local modelCache = {}

local function GetModelInfo( ent )
	local mdl = ent:GetModel()
	local info = modelCache[ mdl ]
	if info then return info end

	info = { acts = {}, loops = {}, actOf = {} }

	local count = ent.GetSequenceCount and ent:GetSequenceCount() or #( ent:GetSequenceList() or {} ) + 1
	for i = 0, count - 1 do
		local seqInfo = ent:GetSequenceInfo( i )
		if seqInfo then
			local act = seqInfo.activityname
			if act and act ~= "" then
				act = string.upper( act )
				local list = info.acts[ act ]
				if not list then
					list = { total = 0 }
					info.acts[ act ] = list
				end
				local w = math.abs( seqInfo.actweight or 1 )
				if w <= 0 then w = 1 end
				list[ #list + 1 ] = { seq = i, weight = w }
				list.total = list.total + w
				info.actOf[ i ] = act
			end
			info.loops[ i ] = band( seqInfo.flags or 0, 1 ) ~= 0
		end
	end

	-- per-actor activity aliases (e.g. the Tank model's ACT_RUN plays as the common ACT_TERROR_RUN_INTENSE).
	-- The cache is per model, so every entity using a model must share its alias table.
	local aliases = ent.ActivityAliases
	if aliases then
		for alias, real in pairs( aliases ) do
			if not info.acts[ alias ] and info.acts[ real ] then
				info.acts[ alias ] = info.acts[ real ]
			end
		end
	end

	modelCache[ mdl ] = info
	return info
end

Terror.ZombieBot.GetModelInfo = GetModelInfo

-- SelectWeightedSequence equivalent
local function SelectWeightedSequence( ent, act )
	local list = GetModelInfo( ent ).acts[ act ]
	if not list or #list == 0 then return -1 end
	if #list == 1 then return list[ 1 ].seq end

	local r = math.Rand( 0, list.total )
	for _, e in ipairs( list ) do
		r = r - e.weight
		if r <= 0 then return e.seq end
	end
	return list[ #list ].seq
end

function Terror.ZombieBot.HasActivity( ent, act )
	local list = GetModelInfo( ent ).acts[ act ]
	return list ~= nil and #list > 0
end

--------------------------------------------------------------------------------------------------------------
local Body = {}
Body.__index = Body
Terror.ZombieBot.Body = Body

function Body:New( me )
	local o = setmetatable( {}, self )
	o.m_me = me
	o.m_eyePollTimer = NB.CountdownTimer()
	o.m_vocalizeInjuryTimer = NB.CountdownTimer()
	o:OnModelChanged()
	o:Reset()
	return o
end

function Body:GetEntity() return self.m_me end

function Body:Reset()
	local me = self.m_me

	self.m_eyeOffset = Vector( 0, 0, 62 )
	self.m_viewVector = me:GetForward()

	self.m_desiredPosture = STAND
	self.m_actualPosture = STAND
	self.m_isChangingPosture = false

	self:UpdateCollisionBounds()

	self.m_arousal = NEUTRAL

	self.m_animActivity = "ACT_TERROR_IDLE_NEUTRAL"
	self.m_desiredAnimActivity = "ACT_TERROR_IDLE_NEUTRAL"
	self.m_animSequence = -1
	self.m_activityFlags = 0
	self.m_desiredActivityFlags = MOTION_CONTROLLED_XY

	self.m_motionVelocity = Vector( 0, 0, 0 )
	self.m_lastCycle = 0
end

function Body:UpdateCollisionBounds()
	local halfWidth = self:GetHullWidth() / 2
	self.m_me:SetCollisionBounds( Vector( -halfWidth, -halfWidth, 0 ), Vector( halfWidth, halfWidth, self:GetHullHeight() ) )
end

--------------------------------------------------------------------------------------------------------------
-- Eyes / aiming
--------------------------------------------------------------------------------------------------------------
function Body:GetEyePosition()
	return self.m_me:GetPos() + self.m_eyeOffset
end

function Body:GetViewVector()
	return self.m_viewVector
end

function Body:AimHeadTowards( lookAtPos, priority, duration, reason )
	if not isvector( lookAtPos ) then
		-- entity version
		local subject = lookAtPos
		if not IsValid( subject ) then return end
		self:AimHeadTowards( Terror.GetEyePos( subject ), priority, duration, reason )
		self.m_me:SetNW2Entity( "InfLookAt", subject )
		return
	end

	local me = self.m_me
	local view = lookAtPos - self:GetEyePosition()
	view:Normalize()
	self.m_viewVector = view
	self.m_viewLockTime = CurTime() + 0.5

	local angles = view:Angle()
	local myAngles = me:GetAngles()

	if self.m_bodyYawPoseParameter >= 0 then
		me:SetPoseParameter( "body_yaw", NB.AngleDiff( angles.y, myAngles.y ) )
	end
	if self.m_bodyPitchPoseParameter >= 0 then
		me:SetPoseParameter( "body_pitch", NB.AngleDiff( angles.p, myAngles.p ) )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Postures
--------------------------------------------------------------------------------------------------------------
function Body:GetPostureTransitionActivity( desiredPosture )
	local actual = self.m_actualPosture

	if desiredPosture == SIT then
		if actual == SIT then return ACT_INVALID end
		if actual == LIE then return "ACT_TERROR_LIE_TO_SIT" end
		return "ACT_TERROR_SIT_FROM_STAND"
	elseif desiredPosture == LIE then
		if actual == SIT then return "ACT_TERROR_SIT_TO_LIE" end
		if actual == LIE then return ACT_INVALID end
		return "ACT_TERROR_LIE_FROM_STAND"
	else
		if actual == SIT then
			return self.m_arousal == NEUTRAL and "ACT_TERROR_SIT_TO_STAND" or "ACT_TERROR_SIT_TO_STAND_ALERT"
		elseif actual == LIE then
			return self.m_arousal == NEUTRAL and "ACT_TERROR_LIE_TO_STAND" or "ACT_TERROR_LIE_TO_STAND_ALERT"
		end
		return ACT_INVALID
	end
end

function Body:SetDesiredPosture( desiredPosture )
	local transition = self:GetPostureTransitionActivity( desiredPosture )
	if transition ~= ACT_INVALID and self:StartActivity( transition, MOTION_CONTROLLED_XY ) then
		self.m_me:SetPlaybackRate( 1 )
		self.m_desiredPosture = desiredPosture
	else
		-- no transition exists (or the model lacks it) - jump directly to posture
		self.m_desiredPosture = desiredPosture
		self.m_actualPosture = desiredPosture
		self.m_isChangingPosture = false
		self:UpdateCollisionBounds()
	end
end

function Body:GetDesiredPosture() return self.m_desiredPosture end
function Body:IsDesiredPosture( p ) return self.m_desiredPosture == p end
function Body:IsInDesiredPosture() return self.m_desiredPosture == self.m_actualPosture end
function Body:GetActualPosture() return self.m_actualPosture end
function Body:IsActualPosture( p ) return self.m_actualPosture == p end
function Body:IsPostureChanging() return self.m_isChangingPosture end

function Body:IsPostureMobile()
	return not self.m_isChangingPosture and self.m_actualPosture ~= SIT and self.m_actualPosture ~= LIE
end

function Body:SetArousal( a ) self.m_arousal = a end
function Body:GetArousal() return self.m_arousal end
function Body:IsArousal( a ) return self.m_arousal == a end

--------------------------------------------------------------------------------------------------------------
-- Hull
--------------------------------------------------------------------------------------------------------------
function Body:GetHullWidth() return 26 end
function Body:GetStandHullHeight() return 68 end
function Body:GetCrouchHullHeight() return 32 end

function Body:GetHullHeight()
	local p = self.m_actualPosture
	if p == LIE then return 16 end
	if p == SIT or p == CROUCH then return self:GetCrouchHullHeight() end
	return self:GetStandHullHeight()
end

function Body:GetHullMins()
	local h = self:GetHullWidth() / 2
	return Vector( -h, -h, 0 )
end

function Body:GetHullMaxs()
	local h = self:GetHullWidth() / 2
	return Vector( h, h, self:GetHullHeight() )
end

function Body:GetSolidMask() return MASK_NPCSOLID end

--------------------------------------------------------------------------------------------------------------
-- Activities
--------------------------------------------------------------------------------------------------------------
local TRANSITORY = {
	ACT_TERROR_FALL = true,
	ACT_TERROR_FACE_LEFT_NEUTRAL = true, ACT_TERROR_FACE_LEFT_ALERT = true, ACT_TERROR_FACE_LEFT_INTENSE = true,
	ACT_TERROR_FACE_RIGHT_NEUTRAL = true, ACT_TERROR_FACE_RIGHT_ALERT = true, ACT_TERROR_FACE_RIGHT_INTENSE = true,
	ACT_TERROR_ABOUT_FACE_NEUTRAL = true, ACT_TERROR_ABOUT_FACE_ALERT = true, ACT_TERROR_ABOUT_FACE_INTENSE = true,
}

local LANDING = {
	ACT_TERROR_FALL = true,
	ACT_TERROR_JUMP_LANDING_HARD_NEUTRAL = true,
	ACT_TERROR_JUMP_LANDING_NEUTRAL = true,
	ACT_TERROR_JUMP_LANDING_HARD = true,
	ACT_TERROR_JUMP_LANDING = true,
}

local POSTURE_CHANGING = {
	ACT_TERROR_SIT_FROM_STAND = true, ACT_TERROR_SIT_TO_STAND = true, ACT_TERROR_SIT_TO_STAND_ALERT = true,
	ACT_TERROR_SIT_TO_LIE = true, ACT_TERROR_LIE_FROM_STAND = true, ACT_TERROR_LIE_TO_STAND = true,
	ACT_TERROR_LIE_TO_STAND_ALERT = true, ACT_TERROR_LIE_TO_SIT = true,
}

function Body:IsActivityTransitory( act )
	return TRANSITORY[ act ] or LANDING[ act ] or false
end

function Body:IsActivityLandingAfterFalling( act )
	return LANDING[ act ] or false
end

function Body:SelectAnimationSequence( act )
	return SelectWeightedSequence( self.m_me, act )
end

-- Begin an animation activity, return false if we can't do that right now.
-- 'flags' defaults to the ported GetActivityFlags() table.
function Body:StartActivity( act, flags )
	if flags == nil then flags = GetActivityFlags( act ) end

	if self:HasActivityType( ACTIVITY_UNINTERRUPTIBLE ) then
		-- can't interrupt current animation
		return false
	end

	if self.m_animActivity == "ACT_TERROR_FALL" then
		-- falling is uninterruptible until we hit the ground, or a ladder
		local mover = self.m_me:GetLocomotionInterface()
		if mover and not mover:IsOnGround() and not mover:IsUsingLadder() then
			return false
		end
	end

	local seq = self:SelectAnimationSequence( act )
	if seq < 0 then
		return false
	end

	if self.m_animActivity ~= ACT_INVALID then
		-- inform bot that the current animation is being replaced
		self.m_me:NB_Event( "OnAnimationActivityInterrupted", self.m_animActivity )
	end

	local me = self.m_me
	self.m_animSequence = seq
	me:SetPlaybackRate( 1 )
	me:ResetSequence( seq )
	me:SetCycle( 0 )
	self.m_lastCycle = 0

	self.m_activityFlags = flags
	self.m_animActivity = act

	if not self:IsActivityTransitory( act ) and band( flags, ACTIVITY_TRANSITORY ) == 0 then
		self.m_desiredAnimActivity = act
		self.m_desiredActivityFlags = flags
	end

	self.m_isChangingPosture = POSTURE_CHANGING[ act ] or false

	return true
end

function Body:GetActivity() return self.m_animActivity end
function Body:IsActivity( act ) return self.m_animActivity == act end
function Body:HasActivityType( flags ) return band( self.m_activityFlags, flags ) ~= 0 end
function Body:GetActivityFlags() return self.m_activityFlags end

-- Activity name of the currently playing sequence (used when m_animActivity was cleared)
function Body:GetSequenceActivity( seq )
	return GetModelInfo( self.m_me ).actOf[ seq or self.m_me:GetSequence() ] or ACT_INVALID
end

function Body:SequenceLoops()
	return GetModelInfo( self.m_me ).loops[ self.m_me:GetSequence() ] or false
end

-- Velocity produced by motion-controlled (root motion) animation this tick
function Body:GetMotionVelocity()
	return self.m_motionVelocity
end

--------------------------------------------------------------------------------------------------------------
-- Root motion (GetIntervalMovement equivalent)
--------------------------------------------------------------------------------------------------------------
local vector_up = Vector( 0, 0, 1 )

local function GetMovement( me, seq, fromCycle, toCycle, loops )
	if toCycle >= fromCycle then
		local ok, dPos, dAng = me:GetSequenceMovement( seq, fromCycle, toCycle )
		if not ok then return nil end
		return dPos, dAng
	end

	if not loops then return nil end

	-- wrapped around a looping sequence
	local ok1, p1, a1 = me:GetSequenceMovement( seq, fromCycle, 1 )
	local ok2, p2, a2 = me:GetSequenceMovement( seq, 0, toCycle )
	if not ( ok1 and ok2 ) then return nil end
	return p1 + p2, Angle( a1.p + a2.p, a1.y + a2.y, a1.r + a2.r )
end

function Body:ApplyMotionControl( interval, fromCycle, toCycle )
	local me = self.m_me

	local mover = me:GetLocomotionInterface()
	if mover and ( mover.m_climb or mover.m_ladder ) then
		-- the locomotor drives ledge climbs and ladders itself
		self.m_motionVelocity = Vector( 0, 0, 0 )
		return
	end

	local seq = me:GetSequence()

	local dPos, dAng = GetMovement( me, seq, fromCycle, toCycle, self:SequenceLoops() )
	if not dPos then
		self.m_motionVelocity = Vector( 0, 0, 0 )
		return
	end

	local ang = me:GetAngles()
	local controlXY = self:HasActivityType( MOTION_CONTROLLED_XY )
	local controlZ = self:HasActivityType( MOTION_CONTROLLED_Z )

	-- local -> world
	local worldDelta = Vector( dPos.x, dPos.y, dPos.z )
	worldDelta:Rotate( Angle( 0, ang.y, 0 ) )

	if not controlXY then
		worldDelta.x, worldDelta.y = 0, 0
	end
	if not controlZ then
		worldDelta.z = 0
	end

	if dAng and dAng.y ~= 0 then
		me:SetAngles( Angle( 0, ang.y + dAng.y, 0 ) )
	end

	if not z_move:GetBool() then
		self.m_motionVelocity = Vector( 0, 0, 0 )
		return
	end

	local pos = me:GetPos()
	if worldDelta:IsZero() then
		self.m_motionVelocity = Vector( 0, 0, 0 )
		return
	end

	local mins, maxs = self:GetHullMins(), self:GetHullMaxs()
	local mover = me:GetLocomotionInterface()
	local stepHeight = mover and mover:GetStepHeight() or 18
	local mask = self:GetSolidMask()

	local newPos
	if controlZ then
		local tr = util.TraceHull( { start = pos, endpos = pos + worldDelta, mins = mins, maxs = maxs, mask = mask, filter = me, collisiongroup = COLLISION_GROUP_NPC } )
		newPos = tr.HitPos
	else
		-- slide horizontally at step height, then drop back onto the ground
		local up = Vector( 0, 0, stepHeight )
		local tr = util.TraceHull( { start = pos + up, endpos = pos + up + worldDelta, mins = mins, maxs = maxs, mask = mask, filter = Terror.InfectedTraceFilter( me ), collisiongroup = COLLISION_GROUP_NPC } )
		local horizontal = tr.HitPos

		if mover and mover:IsOnGround() then
			local down = util.TraceHull( { start = horizontal, endpos = horizontal - up * 2, mins = mins, maxs = maxs, mask = mask, filter = me, collisiongroup = COLLISION_GROUP_NPC } )
			if down.Hit and not down.StartSolid and down.HitNormal.z >= 0.7 then
				newPos = down.HitPos
			else
				-- stepped off a ledge
				newPos = horizontal - up
			end
		else
			newPos = horizontal - up
		end
	end

	if interval > 0 then
		self.m_motionVelocity = ( newPos - pos ) / interval
	end

	me:SetPos( newPos )
end

--------------------------------------------------------------------------------------------------------------
-- Update
--------------------------------------------------------------------------------------------------------------
function Body:Update( interval )
	local me = self.m_me
	local mover = me:GetLocomotionInterface()
	if interval <= 0 then interval = engine.TickInterval() end

	-- update eye position and view vector
	if self.m_eyeAttachmentIndex > 0 and self.m_eyePollTimer:IsElapsed() then
		local att = me:GetAttachment( self.m_eyeAttachmentIndex )
		if att then
			self.m_eyeOffset = att.Pos - me:GetPos()
		end
		self.m_eyePollTimer:Start( me:GetEyeOffsetUpdateInterval() )
	end

	-- The "forward" attachment sits on Bip01_Head1 with an identity offset, so its X axis runs up the spine,
	-- not out of the face. Using it as the view vector made the 180 degree FOV "above my head" and survivors in
	-- front went unseen. Look where the body faces, unless the head was just aimed somewhere (AimHeadTowards).
	if not self.m_viewLockTime or CurTime() > self.m_viewLockTime then
		self.m_viewVector = me:GetForward()
	end

	-- predict where the cycle will be after this frame, for root motion
	local cycle = me:GetCycle()
	local isMotionControlled = self:HasActivityType( MOTION_CONTROLLED )

	-- fall if we're plummeting through the air
	if mover and not mover:IsOnGround() and not mover:IsUsingLadder() and mover:GetVelocity().z < -5 then
		self:StartActivity( "ACT_TERROR_FALL" )
	end

	-- check if current animation has finished
	if cycle >= 0.999 and not self:SequenceLoops() then
		if self:IsActivityLandingAfterFalling( self.m_animActivity ) then
			-- need to clear here because landing hard is uninterruptible
			self.m_animActivity = ACT_INVALID
			self.m_activityFlags = 0

			-- resume desired activity
			self:StartActivity( self.m_desiredAnimActivity, self.m_desiredActivityFlags )
		else
			local finishedActivity = self.m_animActivity
			if finishedActivity == ACT_INVALID then
				finishedActivity = self:GetSequenceActivity()
			end

			-- clear the activity BEFORE invoking the event, since the event can cause the activity to be changed
			self.m_animActivity = ACT_INVALID
			self.m_activityFlags = 0

			-- inform bot that the animation is done
			me:NB_Event( "OnAnimationActivityComplete", finishedActivity )
		end

		-- did we just finish a posture change
		if self.m_isChangingPosture then
			self.m_actualPosture = self.m_desiredPosture
			self.m_isChangingPosture = false

			self:UpdateCollisionBounds()

			if self.m_actualPosture == SIT then
				self:StartActivity( "ACT_TERROR_SIT_IDLE", MOTION_CONTROLLED_XY )
			elseif self.m_actualPosture == LIE then
				self:StartActivity( "ACT_TERROR_LIE_IDLE", MOTION_CONTROLLED_XY )
			else
				self:StartActivity( "ACT_TERROR_IDLE_NEUTRAL", MOTION_CONTROLLED_XY )
			end

			me:NB_Event( "OnPostureChanged" )
		end
	end

	if self:HasActivityType( ENTINDEX_PLAYBACK_RATE ) then
		-- hash by entindex so adjacent wanderers get divergent rates
		me:SetPlaybackRate( NB.RemapVal( math.cos( me:EntIndex() ), -1, 1, 0.9, 1.1 ) )
	end

	isMotionControlled = self:HasActivityType( MOTION_CONTROLLED )

	if self.m_isChangingPosture or self.m_actualPosture == SIT or self.m_actualPosture == LIE or isMotionControlled then
		self:AdvanceFrame( interval, isMotionControlled )
		return
	end

	self.m_motionVelocity = Vector( 0, 0, 0 )

	-- update the pose parameters
	local vel = mover and mover:GetVelocity() or me:GetVelocity()
	local runSpeed = mover and mover:GetRunSpeed() or 250

	if self.m_moveXPoseParameter >= 0 then
		me:SetPoseParameter( "move_x", vel:Dot( me:GetForward() ) / runSpeed )
	end

	if self.m_moveYPoseParameter >= 0 then
		me:SetPoseParameter( "move_y", vel:Dot( me:GetRight() ) / runSpeed )
	end

	-- match animation to movement rate to avoid feet-slippage
	local speed = vel:Length()
	local animSpeed = me:GetSequenceGroundSpeed( me:GetSequence() )

	if not self:HasActivityType( ENTINDEX_PLAYBACK_RATE ) then
		if self:HasActivityType( MOTION_CONTROLLED_XY ) or speed <= animSpeed or animSpeed <= 0 or ( mover and not mover:IsOnGround() ) then
			me:SetPlaybackRate( 1 )
		else
			me:SetPlaybackRate( NB.Clamp( speed / animSpeed, -4, 12 ) )
		end
	end

	self:AdvanceFrame( interval, false )
end

function Body:AdvanceFrame( interval, applyMotion )
	local me = self.m_me
	local fromCycle = me:GetCycle()

	me:FrameAdvance( interval )

	local toCycle = me:GetCycle()
	self.m_lastCycle = toCycle

	if applyMotion then
		self:ApplyMotionControl( interval, fromCycle, toCycle )
	end

	me:InfectedDispatchAnimEvents( fromCycle, toCycle )
end

--------------------------------------------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------------------------------------------
function Body:OnLeaveGround( ground )
end

function Body:OnLandOnGround( ground )
	if self:HasActivityType( MOTION_CONTROLLED_Z ) then return end

	local me = self.m_me
	local mover = me:GetLocomotionInterface()
	local vz = me.m_landingVelocityZ or mover:GetVelocity().z
	local uninterruptible = bor( MOTION_CONTROLLED_XY, ACTIVITY_UNINTERRUPTIBLE )

	if mover:GetGroundSpeed() > z_falling_land_forward_speed:GetFloat() then
		if vz < -z_falling_land_hard_speed:GetFloat() then
			self:StartActivity( "ACT_TERROR_JUMP_LANDING_HARD", uninterruptible )
		elseif vz < -z_falling_land_speed:GetFloat() then
			self:StartActivity( "ACT_TERROR_JUMP_LANDING", uninterruptible )
		else
			self:StartActivity( self.m_desiredAnimActivity, self.m_desiredActivityFlags )
		end
	else
		if vz < -z_falling_land_hard_speed:GetFloat() then
			self:StartActivity( "ACT_TERROR_JUMP_LANDING_HARD_NEUTRAL", uninterruptible )
		elseif vz < -z_falling_land_speed:GetFloat() then
			self:StartActivity( "ACT_TERROR_JUMP_LANDING_NEUTRAL", uninterruptible )
		else
			self:StartActivity( self.m_desiredAnimActivity, self.m_desiredActivityFlags )
		end
	end
end

function Body:OnInjured( dmginfo )
	local me = self.m_me

	-- fire damage may catch us on fire
	if dmginfo:IsDamageType( DMG_BURN ) then
		if not me:IsOnFire() then
			me:Ignite( 9999 )
			Terror.EmitSound( me, "Zombie.IgniteScream" )
		end
	elseif dmginfo:IsDamageType( DMG_BULLET ) then
		Terror.EmitSound( me, "Zombie.BulletImpact" )
	end

	if me:Health() > 0 and self.m_vocalizeInjuryTimer:IsElapsed() and not dmginfo:IsDamageType( DMG_BURN ) then
		self.m_vocalizeInjuryTimer:Start( z_vocalize_shot_interval:GetFloat() )
		Terror.EmitSound( me, "Zombie.Shot" )
	end
end

function Body:OnModelChanged()
	local me = self.m_me
	self.m_eyeAttachmentIndex = me:LookupAttachment( "forward" ) or 0
	if self.m_eyeAttachmentIndex <= 0 then
		self.m_eyeAttachmentIndex = me:LookupAttachment( "eyes" ) or 0
	end

	self.m_moveXPoseParameter = me:LookupPoseParameter( "move_x" )
	self.m_moveYPoseParameter = me:LookupPoseParameter( "move_y" )
	self.m_bodyYawPoseParameter = me:LookupPoseParameter( "body_yaw" )
	self.m_bodyPitchPoseParameter = me:LookupPoseParameter( "body_pitch" )
	self.m_leanYawPoseParameter = me:LookupPoseParameter( "lean_yaw" )
	self.m_leanPitchPoseParameter = me:LookupPoseParameter( "lean_pitch" )
end
