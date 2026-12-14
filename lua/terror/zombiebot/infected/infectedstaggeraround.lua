-- infectedstaggeraround.lua
-- Port of game/server/terror/zombiebot/infected/infectedstaggeraround.cpp / .h
-- Stumble around randomly
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved

local StumbleMaxCurveRate      = CreateConVar( "z_stumble_max_curve_rate", "10", FCVAR_CHEAT, "Maximum degrees/sec turning while stumbling forward" )
local StumbleMaxCurveAccel     = CreateConVar( "z_stumble_max_curve_accel", "5", FCVAR_CHEAT, "Rate of turn increase per second" )
local ZombieLeanWallAlignSpeed = CreateConVar( "z_lean_wall_align_speed", "300", FCVAR_CHEAT )

local MOTION_CONTROLLED_XY = NB.MOTION_CONTROLLED_XY

-- ApproachAngle( target, value, speed ) from mathlib
local function ApproachAngle( target, value, speed )
	local delta = NB.AngleDiff( target, value )

	-- Speed is assumed to be positive
	if speed < 0 then speed = -speed end

	if delta < -180 then
		delta = delta + 360
	elseif delta > 180 then
		delta = delta - 360
	end

	if delta > speed then
		value = value + speed
	elseif delta < -speed then
		value = value - speed
	else
		value = target
	end

	return value
end

-- GMod's OnContact has no CGameTrace - reconstruct one by sweeping our hull a little along our motion
local function TraceContact( me )
	local body = me:GetBodyInterface()
	local mover = me:GetLocomotionInterface()

	local velocity = body:GetMotionVelocity()
	if not body:HasActivityType( MOTION_CONTROLLED_XY ) or velocity:IsZero() then
		velocity = mover:GetVelocity()
	end

	local dir = Vector( velocity.x, velocity.y, 0 )
	if dir:IsZero() then
		dir = me:GetForward()
		dir.z = 0
	end
	dir:Normalize()

	local step = mover:GetStepHeight()
	local mins, maxs = body:GetHullMins(), body:GetHullMaxs()
	mins.z = step
	if maxs.z <= mins.z then maxs.z = mins.z + 1 end

	local pos = me:GetPos()
	return util.TraceHull( {
		start = pos,
		endpos = pos + dir * 16,
		mins = mins,
		maxs = maxs,
		mask = body:GetSolidMask(),
		filter = Terror.InfectedTraceFilter( me ),
	} )
end

--------------------------------------------------------------------------------------------------------------
-- Stagger around aimlessly for a bit
--------------------------------------------------------------------------------------------------------------
local InfectedStaggerAround = NB.DefineAction( "InfectedStaggerAround" )
Terror.Actions.InfectedStaggerAround = InfectedStaggerAround

function InfectedStaggerAround:Init()
	self.m_curve = 0
	self.m_curveLimit = 0
end

function InfectedStaggerAround:OnStart( me, priorAction )
	self:StartStaggering( me )
	return self:Continue()
end

function InfectedStaggerAround:Update( me, interval )
	-- curve a bit while wandering
	self.m_curve = self.m_curve + interval * StumbleMaxCurveAccel:GetFloat()
	if self.m_curve > self.m_curveLimit then
		self.m_curve = self.m_curveLimit
	end

	local ang = me:GetAngles()
	me:SetAngles( Angle( ang.p, ang.y + self.m_curve * interval, ang.r ) )

	return self:Continue()
end

function InfectedStaggerAround:OnResume( me, interruptingAction )
	self:StartStaggering( me )

	return self:Continue()
end

function InfectedStaggerAround:StartStaggering( me )
	me:GetBodyInterface():StartActivity( "ACT_TERROR_WALK_NEUTRAL", MOTION_CONTROLLED_XY )

	self.m_curveLimit = NB.RandomFloat( -StumbleMaxCurveRate:GetFloat(), StumbleMaxCurveRate:GetFloat() )
	self.m_curve = 0
end

function InfectedStaggerAround:OnContact( me, other )
	local world = game.GetWorld()
	local isWorld = ( other == world )

	if other == nil or ( not isWorld and not IsValid( other ) ) then
		return self:TryContinue()
	end

	-- L4D never reported infected touching each other - don't about-face for every friend we brush past
	if not isWorld and Terror.IsInfected( other ) then
		return self:TryContinue()
	end

	local result = TraceContact( me )
	if result.StartSolid then
		return self:TryContinue()
	end

	if not isWorld and Terror.IsValidTarget( other ) and me:ReactToSurvivorContact() then
		-- bumped into a Survivor!
		local InfectedAlert = Terror.Actions.InfectedAlert
		return self:TryChangeTo( InfectedAlert:New( other:WorldSpaceCenter(), InfectedAlert.HEARD_NOISE or 0 ) )
	end

	if self:IsSuspended() then
		-- already doing something else, don't try to avoid the wall again
		return self:TryContinue()
	end

	-- bumped into a wall or something
	if result.Hit and result.HitNormal.z < 0.1 and isWorld then
		return self:TrySuspendFor( Terror.Actions.InfectedLeanOnWall:New( result ), NB.RESULT_TRY, "Bumped into a wall" )
	end

	return self:TrySuspendFor( Terror.Actions.InfectedStandingActivity:New( "ACT_TERROR_ABOUT_FACE_NEUTRAL" ), NB.RESULT_TRY, "Bumped into something" )
end

function InfectedStaggerAround:OnAnimationActivityComplete( me, activity )
	if activity == "ACT_TERROR_WALK_NEUTRAL" then
		-- done with our stagger - stand for a moment
		return self:TryChangeTo( Terror.Actions.InfectedStandDazed:New() )
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- Lean against a wall/surface
--------------------------------------------------------------------------------------------------------------
local InfectedLeanOnWall = NB.DefineAction( "InfectedLeanOnWall" )
Terror.Actions.InfectedLeanOnWall = InfectedLeanOnWall

-- 'result' is a GMod trace result table (or the wall normal Vector)
function InfectedLeanOnWall:Init( result )
	if isvector( result ) then
		self.m_wallNormal = Vector( result )
	else
		self.m_wallNormal = Vector( result.HitNormal )
	end

	self.m_desiredYaw = 0
	self.m_desiredActivity = NB.ACT_INVALID
	self.m_timer = NB.CountdownTimer()
end

function InfectedLeanOnWall:OnStart( me, priorAction )
	local alignAngles
	local forward, right = me:GetForward(), me:GetRight()
	local wallNormal = self.m_wallNormal

	local c45 = 0.7071
	local dot = forward:Dot( wallNormal )
	if dot < -c45 then
		self.m_desiredActivity = "ACT_TERROR_LEAN_FORWARD_IDLE"

		-- match wall orientation
		alignAngles = ( -wallNormal ):Angle()
	elseif dot > c45 then
		self.m_desiredActivity = "ACT_TERROR_LEAN_BACKWARD_IDLE"

		-- match wall orientation
		alignAngles = wallNormal:Angle()
	else
		if right:Dot( wallNormal ) > 0 then
			self.m_desiredActivity = "ACT_TERROR_LEAN_LEFTWARD_IDLE"

			-- match wall orientation
			alignAngles = Vector( -wallNormal.y, wallNormal.x, 0 ):Angle()
		else
			self.m_desiredActivity = "ACT_TERROR_LEAN_RIGHTWARD_IDLE"

			-- match wall orientation
			alignAngles = Vector( wallNormal.y, -wallNormal.x, 0 ):Angle()
		end
	end

	-- verify there is something to lean on
	local body = me:GetBodyInterface()
	local halfSize = body:GetHullWidth() / 2
	local hullWidth = 0.5 * halfSize
	local standHeight = body:GetStandHullHeight()
	local mins, maxs

	if self.m_desiredActivity == "ACT_TERROR_LEAN_BACKWARD_IDLE" then
		-- hip height support
		mins = Vector( -hullWidth, -hullWidth, 0.4 * standHeight )
		maxs = Vector( hullWidth, hullWidth, 0.6 * standHeight )
	else
		-- shoulder height support
		mins = Vector( -hullWidth, -hullWidth, 0.75 * standHeight )
		maxs = Vector( hullWidth, hullWidth, standHeight )
	end

	local pos = me:GetPos()
	local supportResult = util.TraceHull( {
		start = pos,
		endpos = pos - halfSize * wallNormal,
		mins = mins,
		maxs = maxs,
		mask = body:GetSolidMask(),
		filter = Terror.InfectedTraceFilter( me ),	-- NextBotTraversableTraceFilter
	} )

	if not supportResult.Hit then
		-- no support - turn around
		return self:ChangeTo( Terror.Actions.InfectedStandingActivity:New( "ACT_TERROR_ABOUT_FACE_NEUTRAL" ), "No support for lean" )
	end

	self.m_desiredYaw = alignAngles.y

	body:StartActivity( self.m_desiredActivity, MOTION_CONTROLLED_XY )

	self.m_timer:Start( NB.RandomFloat( 5.0, 20.0 ) )

	return self:Continue()
end

function InfectedLeanOnWall:Update( me, interval )
	if self.m_timer:IsElapsed() then
		if self.m_desiredActivity == "ACT_TERROR_LEAN_BACKWARD_IDLE" then
			-- don't need to turn around - we're facing away from the wall
			return self:Done()
		end

		return self:ChangeTo( Terror.Actions.InfectedStandingActivity:New( "ACT_TERROR_ABOUT_FACE_NEUTRAL" ), "Finished with lean" )
	end

	local currentAngles = me:GetAngles()
	local desiredAngles = Angle( currentAngles.p, self.m_desiredYaw, 0 )

	local speed = ZombieLeanWallAlignSpeed:GetFloat() * interval
	local alignYaw = ApproachAngle( desiredAngles.y, currentAngles.y, speed )
	local alignPitch = ApproachAngle( desiredAngles.p, currentAngles.p, speed )

	me:SetAngles( Angle( alignPitch, alignYaw, 0 ) )

	return self:Continue()
end

function InfectedLeanOnWall:OnResume( me, interruptingAction )
	return self:Done()
end
