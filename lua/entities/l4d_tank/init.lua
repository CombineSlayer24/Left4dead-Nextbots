-- Tank NextBot entity (server)
-- GMod plumbing for the ZombieBot Tank (game/server/terror/zombieplayerbot/tank/*). The rules live in
-- terror/tank/tank.lua, the abilities in tankabilities.lua and the AI in tankbrain.lua.
AddCSLuaFile( "cl_init.lua" )
AddCSLuaFile( "shared.lua" )
include( "shared.lua" )

local MOVING_SPEED = 60		-- start running above this speed
local STOPPED_SPEED = 30	-- and stop below this one
local AIM_TURN_RATE = 540	-- degrees per second the Tank turns its head/aim
local FACE_LOOK_RANGE = 200	-- closer than this, face whatever we're watching even while moving

ENT.FootstepPrefix = "Tank."
ENT.FootstepFallback = Terror.Tank and Terror.Tank.FOOTSTEP_WAVES
ENT.FootstepFallbackLevel = 120

-- The hulk model's activities stand in for the common infected ones used by the shared ZombieBot body and
-- locomotion (falling, landing, ladders, ledge climbs). The table is shared by every Tank (cached per model).
ENT.ActivityAliases = {
	ACT_TERROR_IDLE_NEUTRAL = "ACT_IDLE",
	ACT_TERROR_IDLE_ALERT = "ACT_IDLE",
	ACT_TERROR_IDLE_INTENSE = "ACT_IDLE",
	ACT_TERROR_RUN_INTENSE = "ACT_RUN",
	ACT_TERROR_WALK_NEUTRAL = "ACT_WALK",
	ACT_TERROR_JUMP = "ACT_JUMP",
	ACT_TERROR_FALL = "ACT_JUMP",
	ACT_TERROR_JUMP_LANDING_HARD = "ACT_TERROR_JUMP_LANDING",
	ACT_TERROR_JUMP_LANDING_NEUTRAL = "ACT_TERROR_JUMP_LANDING",
	ACT_TERROR_JUMP_LANDING_HARD_NEUTRAL = "ACT_TERROR_JUMP_LANDING",
	ACT_TERROR_LADDER_DISMOUNT = "ACT_CLIMB_DISMOUNT",
	ACT_TERROR_CLIMB_24_FROM_STAND = "ACT_TERROR_CLIMB_36_FROM_STAND",
	ACT_TERROR_CLIMB_48_FROM_STAND = "ACT_TERROR_CLIMB_50_FROM_STAND",
	ACT_TERROR_CLIMB_60_FROM_STAND = "ACT_TERROR_CLIMB_70_FROM_STAND",
	ACT_TERROR_CLIMB_72_FROM_STAND = "ACT_TERROR_CLIMB_70_FROM_STAND",
	ACT_TERROR_CLIMB_84_FROM_STAND = "ACT_TERROR_CLIMB_115_FROM_STAND",
	ACT_TERROR_CLIMB_96_FROM_STAND = "ACT_TERROR_CLIMB_115_FROM_STAND",
	ACT_TERROR_CLIMB_108_FROM_STAND = "ACT_TERROR_CLIMB_115_FROM_STAND",
	ACT_TERROR_CLIMB_120_FROM_STAND = "ACT_TERROR_CLIMB_115_FROM_STAND",
	ACT_TERROR_CLIMB_132_FROM_STAND = "ACT_TERROR_CLIMB_130_FROM_STAND",
	ACT_TERROR_CLIMB_144_FROM_STAND = "ACT_TERROR_CLIMB_150_FROM_STAND",
	ACT_TERROR_CLIMB_156_FROM_STAND = "ACT_TERROR_CLIMB_150_FROM_STAND",
	ACT_TERROR_CLIMB_168_FROM_STAND = "ACT_TERROR_CLIMB_166_FROM_STAND",
}

-- activities the movement selection may replace (never abilities, rage, death or climbs)
local LOCOMOTION_ACTS = {
	ACT_INVALID = true, ACT_IDLE = true, ACT_RUN = true, ACT_WALK = true,
	ACT_TERROR_IDLE_NEUTRAL = true, ACT_TERROR_IDLE_ALERT = true, ACT_TERROR_RUN_INTENSE = true,
}

--------------------------------------------------------------------------------------------------------------
-- Components: the common infected body / locomotion with the Tank's hull, speed and freezing
--------------------------------------------------------------------------------------------------------------
local TankBody, TankLoco

local function BuildComponents()
	if TankBody then return end
	local Body, Loco = Terror.ZombieBot.Body, Terror.ZombieBot.Locomotion
	local Tank = Terror.Tank

	TankBody = setmetatable( {}, { __index = Body } )
	TankBody.__index = TankBody

	function TankBody:Reset()
		Body.Reset( self )
		self.m_eyeOffset = Vector( 0, 0, 64 )
		self.m_animActivity = NB.ACT_INVALID
		self.m_desiredAnimActivity = "ACT_IDLE"
		self.m_desiredActivityFlags = 0
	end

	function TankBody:GetHullWidth() return 34 end
	function TankBody:GetStandHullHeight() return 72 end
	function TankBody:GetCrouchHullHeight() return 72 end

	-- burning and pain are handled by terror/tank/tank.lua and the entity
	function TankBody:OnInjured() end

	TankLoco = setmetatable( {}, { __index = Loco } )
	TankLoco.__index = TankLoco

	function TankLoco:Reset()
		Loco.Reset( self )
		self.m_runSpeed = Tank.cv.speed:GetFloat()
	end

	function TankLoco:GetRunSpeed() return Tank.cv.speed:GetFloat() end
	function TankLoco:GetWalkSpeed() return Tank.cv.walk_speed:GetFloat() end

	-- TankLocomotion::ClimbUpToLedge: pick by the hulk's own climb heights, never mid-throw, and grunt
	function TankLoco:SelectClimbActivity( ledgeHeight )
		local climb = Tank.SelectClimb( self.m_me, ledgeHeight )
		return climb and climb.act
	end

	function TankLoco:ClimbUpToLedge( landingGoal, landingForward )
		local me = self.m_me
		if me.m_tankThrow or me.m_tankDying then return false end
		if not Loco.ClimbUpToLedge( self, landingGoal, landingForward ) then return false end
		Terror.EmitSound( me, "HulkZombie.StartLedgeClimb" )
		return true
	end

	function TankLoco:Update( interval )
		Loco.Update( self, interval )

		-- rage, throws and swings plant the Tank (SetFrozen)
		local me = self.m_me
		if me.m_tankFrozen then
			self.m_loco:SetDesiredSpeed( 0 )
			local v = self.m_loco:GetVelocity()
			if v.x ~= 0 or v.y ~= 0 then self.m_loco:SetVelocity( Vector( 0, 0, v.z ) ) end
		end
	end
end

--------------------------------------------------------------------------------------------------------------
-- Spawn
--------------------------------------------------------------------------------------------------------------
function ENT:Initialize()
	local Tank = Terror.Tank
	BuildComponents()

	local mdl = self:GetModel()
	if not Tank.IsTankModel( mdl ) then mdl = Tank.SelectModel() end
	if not mdl then
		ErrorNoHalt( "[L4D Tank] No Tank model found - mount Left 4 Dead 2 content.\n" )
		self:SetModel( "models/zombie/poison.mdl" )
		SafeRemoveEntityDelayed( self, 0 )
		return
	end
	self:SetModel( mdl )
	self:SetSurroundingBoundsType( BOUNDS_HITBOXES )

	local hp = Tank.GetMaxHealth()
	self:SetMaxHealth( hp )
	self:SetHealth( hp )

	-- like the commons: players' movement passes through (terrorplayercollision.lua)
	self:SetCustomCollisionCheck( true )
	self:SetCollisionGroup( COLLISION_GROUP_NPC )

	self.m_body = setmetatable( {}, TankBody )
	self.m_body.m_me = self
	self.m_body.m_eyePollTimer = NB.CountdownTimer()
	self.m_body.m_vocalizeInjuryTimer = NB.CountdownTimer()
	self.m_body:OnModelChanged()
	self.m_body:Reset()

	self.m_mover = setmetatable( {}, TankLoco )
	self.m_mover.m_me = self
	self.m_mover.m_loco = self.loco
	self.m_mover:Reset()

	self.m_tankPath = NB.ChasePath()
	self.m_brain = Tank.CreateBrain( self )
	self.m_tankAimVector = self:GetForward()

	self.m_lastBodyUpdate = CurTime()
	self.m_lastBehaveUpdate = CurTime()

	Terror.BossList[ #Terror.BossList + 1 ] = self
	for _, npc in ipairs( Terror.NonPlayerTargets or {} ) do
		if IsValid( npc ) and npc:IsNPC() then Terror.SetupRelationship( self, npc ) end
	end

	self.m_tankRegistered = true
	Tank.OnSpawned( self )
	self.m_body:StartActivity( "ACT_IDLE", 0 )
end

--------------------------------------------------------------------------------------------------------------
-- INextBot interface used by the shared components, the brain and the abilities
--------------------------------------------------------------------------------------------------------------
function ENT:GetBodyInterface() return self.m_body end
function ENT:GetLocomotionInterface() return self.m_mover end
function ENT:GetEyeOffsetUpdateInterval() return 0.2 end
function ENT:IsAlive() return self:Health() > 0 and not self.m_tankDying end

function ENT:NB_Event( name, ... )
	if not self.m_brain then return end

	local mover, body = self.m_mover, self.m_body
	local fn = mover[ name ]
	if fn then fn( mover, ... ) end
	fn = body[ name ]
	if fn then fn( body, ... ) end

	self.m_brain:ProcessEvent( name, ... )
end

-- Tank actor interface (tankbrain.lua)
function ENT:TankChase( subject )
	if not IsValid( subject ) then return false end
	self.m_mover:Run()
	self.m_tankPath:Update( self, subject )
	return self.m_tankPath:IsValid() or self.m_mover:IsUsingLadder() or self.m_mover.m_climb ~= nil
end

function ENT:TankApproach( pos )
	self.m_mover:Run()
	self.m_mover:Approach( pos )
	self.m_mover:FaceTowards( pos )
end

function ENT:TankStop() self.m_mover:Stop() end
function ENT:TankIsOnLadder() return self.m_mover:IsUsingLadder() end
function ENT:TankIsClimbing() return self.m_mover.m_climb ~= nil or self.m_mover:IsClimbingOrJumping() end
function ENT:TankIsStuck() return self.m_mover:IsStuck() end
function ENT:TankInvalidatePath() self.m_tankPath:Invalidate() end
function ENT:TankClearStuck() self.m_mover:ClearStuckStatus( "Tank" ) end

--------------------------------------------------------------------------------------------------------------
-- Think
--------------------------------------------------------------------------------------------------------------
function ENT:BehaveStart() end
function ENT:RunBehaviour() end

-- Turn the head (aim vector) towards what the brain is watching, and the body too when it matters
function ENT:UpdateAim( interval )
	local Tank = Terror.Tank
	local lookPos = Tank.GetLookPos( self )
	local eye = self.m_body:GetEyePosition()

	local desired
	if lookPos then
		desired = ( lookPos - eye ):Angle()
	else
		desired = self:GetAngles()
		desired.p = 0
	end

	local cur = self.m_tankAimVector:Angle()
	local step = AIM_TURN_RATE * interval
	cur.p = math.ApproachAngle( cur.p, desired.p, step )
	cur.y = math.ApproachAngle( cur.y, desired.y, step )
	cur.r = 0
	self.m_tankAimVector = cur:Forward()

	if lookPos and not self.m_tankDying and not self.m_mover:IsUsingLadder() and not self.m_mover.m_climb then
		local look = self.m_tankLook
		local moving = self.m_mover:GetGroundSpeed() > MOVING_SPEED
		local close = ( lookPos - self:GetPos() ):Length2DSqr() < FACE_LOOK_RANGE * FACE_LOOK_RANGE
		if not moving or close or ( look and look.priority >= Tank.LOOK_CRITICAL ) then
			self.m_mover:FaceTowards( lookPos )
		end
		self.m_body:AimHeadTowards( lookPos )
	end

	Tank.UpdateLookReply( self )
end

-- Run or stand depending on how fast we're actually moving
function ENT:UpdateMovementActivity()
	local body, mover = self.m_body, self.m_mover
	if self.m_tankDying or mover.m_climb or mover:IsUsingLadder() or not mover:IsOnGround() then return end

	local act = body:GetActivity()
	if not LOCOMOTION_ACTS[ act ] or body:HasActivityType( NB.ACTIVITY_UNINTERRUPTIBLE ) then return end

	local speed = mover:GetGroundSpeed()
	local want
	if act == "ACT_RUN" or act == "ACT_TERROR_RUN_INTENSE" then
		want = speed < STOPPED_SPEED and "ACT_IDLE" or "ACT_RUN"
	else
		want = speed > MOVING_SPEED and "ACT_RUN" or "ACT_IDLE"
	end

	if act ~= want then body:StartActivity( want, 0 ) end
end

function ENT:BehaveUpdate( interval )
	if not self.m_brain then return end
	local Tank = Terror.Tank

	interval = interval or ( CurTime() - self.m_lastBehaveUpdate )
	self.m_lastBehaveUpdate = CurTime()
	if interval <= 0 then interval = engine.TickInterval() end

	self.m_mover:Update( interval )

	if self.m_tankDying then
		self.m_mover:Stop()
	else
		self.m_brain:Update( self, interval )
		if not IsValid( self ) then return end
	end

	Tank.AbilityThink( self )
	self:UpdateAim( interval )
	self:UpdateMovementActivity()
end

function ENT:BodyUpdate()
	if not self.m_body then return end
	local now = CurTime()
	local interval = now - ( self.m_lastBodyUpdate or now )
	self.m_lastBodyUpdate = now
	if interval <= 0 then interval = engine.TickInterval() end
	self.m_body:Update( interval )
end

-- Called by the body after advancing the animation
function ENT:InfectedDispatchAnimEvents( fromCycle, toCycle )
	if Terror.ZombieBot.DispatchFootsteps then
		Terror.ZombieBot.DispatchFootsteps( self, fromCycle, toCycle )
	end

	if self.m_mover:GetGroundSpeed() > 100 and self.m_mover:IsOnGround() then
		Terror.Tank.FootstepShake( self )
	end
end

function ENT:HandleAnimEvent( event, eventTime, cycle, type, options )
	local name = util.GetAnimEventNameByID( event )
	if name and name ~= "" then
		self:NB_Event( "OnAnimationEvent", name, cycle, options )
	end
end

function ENT:Think()
	if self.loco and not self.loco:IsOnGround() then
		self.m_landingVelocityZ = self.loco:GetVelocity().z
	end
end

--------------------------------------------------------------------------------------------------------------
-- Damage (burning and the death throes are in terror/tank/tank.lua)
--------------------------------------------------------------------------------------------------------------
-- pain sounds are in terror/tank/tanksounds.lua
function ENT:OnInjured( dmginfo )
	if self.m_tankDying then return end

	self:NB_Event( "OnInjured", Terror.CopyDamageInfo( dmginfo ) )
end

function ENT:OnKilled( dmginfo )
	if self.m_tankDead then return end
	self.m_tankDead = true

	hook.Run( "OnNPCKilled", self, dmginfo:GetAttacker(), dmginfo:GetInflictor() )

	local wasOnFire = self:IsOnFire()
	local ragdoll = self:BecomeRagdoll( dmginfo )
	if wasOnFire and IsValid( ragdoll ) then ragdoll:Ignite( math.Rand( 5, 8 ) ) end
end

function ENT:OnRemove()
	Terror.Tank.OnRemoved( self )
end

--------------------------------------------------------------------------------------------------------------
-- Engine NextBot callbacks -> events
--------------------------------------------------------------------------------------------------------------
function ENT:OnContact( other )
	if other == nil or ( not other:IsWorld() and not IsValid( other ) ) then return end
	if Terror.IsInfected( other ) then return end
	self:NB_Event( "OnContact", other )
end

function ENT:OnLeaveGround( ground ) self:NB_Event( "OnLeaveGround", ground ) end

function ENT:OnLandOnGround( ground )
	self:NB_Event( "OnLandOnGround", ground )
	self.m_landingVelocityZ = nil
end

function ENT:OnStuck() self:NB_Event( "OnStuck" ) end

function ENT:OnUnStuck()
	if self.m_mover and self.m_mover:IsStuck() then self:NB_Event( "OnUnStuck" ) end
end
