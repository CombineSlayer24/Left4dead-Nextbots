-- zombiebotlocomotion.lua
-- Port of game/server/terror/zombiebot/zombiebotlocomotion.cpp
--
-- Wraps GMod's NextBotGroundLocomotion (ent.loco). The engine locomotor handles gravity, ground
-- constraints, step-up and ledge climbing. On top of it this component implements the zombie rules:
--   * MOTION_CONTROLLED_XY animations (root motion) drive position instead of Approach()
--   * Immobile postures (sitting/lying) can't slide
--   * Run speed is randomized per-infected, crouched movement is limited
--   * Infected don't collide with each other - they are pushed apart instead (ResolveZombieCollisions)

Terror = Terror or {}
Terror.ZombieBot = Terror.ZombieBot or {}

local z_speed            = CreateConVar( "z_speed", "250", FCVAR_CHEAT, "Infected run speed" )
local z_walk_speed       = CreateConVar( "z_walk_speed", "75", FCVAR_CHEAT )
local nb_acceleration    = CreateConVar( "z_acceleration", "500", FCVAR_CHEAT )
local nb_yaw_rate        = CreateConVar( "z_yaw_rate", "250", FCVAR_CHEAT )
local z_pushaway_force   = CreateConVar( "z_pushaway_force", "100", FCVAR_CHEAT )

local z_debug_climb      = CreateConVar( "z_debug_climb", "0", FCVAR_CHEAT, "Draw infected ledge-climb traces" )
local z_climb_check_interval = CreateConVar( "z_climb_check_interval", "0.1", FCVAR_ARCHIVE, "Seconds between an infected's ledge-climb checks while following a path" )

local MOTION_CONTROLLED_XY = NB.MOTION_CONTROLLED_XY
local MOTION_CONTROLLED_Z = NB.MOTION_CONTROLLED_Z
local ACTIVITY_TRANSITORY = NB.ACTIVITY_TRANSITORY
local CLIMB_FLAGS = bit.bor( MOTION_CONTROLLED_XY, MOTION_CONTROLLED_Z, ACTIVITY_TRANSITORY )

-- GMod path segment types
local SEG_CLIMB_UP = 2

local INFECTED_CLASS = "infected"

-- Hull trace filter that ignores the infected (they never block one another)
local filterCache = setmetatable( {}, { __mode = "k" } )
function Terror.InfectedTraceFilter( me )
	local f = filterCache[ me ]
	if not f then
		f = function( e ) return e ~= me and e:GetClass() ~= INFECTED_CLASS end
		filterCache[ me ] = f
	end
	return f
end

-- Ledge-finding filter: also ignores players and other bots so we never try to climb onto someone's head
local climbFilterCache = setmetatable( {}, { __mode = "k" } )
local function ClimbTraceFilter( me )
	local f = climbFilterCache[ me ]
	if not f then
		f = function( e )
			return e ~= me and e:GetClass() ~= INFECTED_CLASS and not e:IsPlayer() and not e:IsNPC() and not e:IsNextBot()
		end
		climbFilterCache[ me ] = f
	end
	return f
end

-- ZombieBotLocomotion::ClimbUpToLedge animation table (ledge height -> activity)
local CLIMB_HEIGHTS = { 24, 36, 48, 60, 72, 84, 96, 108, 120, 132, 144, 156, 168 }
local CLIMB_ACTS = {
	"ACT_TERROR_CLIMB_24_FROM_STAND", "ACT_TERROR_CLIMB_36_FROM_STAND", "ACT_TERROR_CLIMB_48_FROM_STAND",
	"ACT_TERROR_CLIMB_60_FROM_STAND", "ACT_TERROR_CLIMB_72_FROM_STAND", "ACT_TERROR_CLIMB_84_FROM_STAND",
	"ACT_TERROR_CLIMB_96_FROM_STAND", "ACT_TERROR_CLIMB_108_FROM_STAND", "ACT_TERROR_CLIMB_120_FROM_STAND",
	"ACT_TERROR_CLIMB_132_FROM_STAND", "ACT_TERROR_CLIMB_144_FROM_STAND", "ACT_TERROR_CLIMB_156_FROM_STAND",
	"ACT_TERROR_CLIMB_168_FROM_STAND",
}
local CLIMB_ACTIVITY = {}
for i, act in ipairs( CLIMB_ACTS ) do
	CLIMB_ACTIVITY[ act ] = CLIMB_HEIGHTS[ i ]
end

function Terror.ZombieBot.IsClimbActivity( act )
	return CLIMB_ACTIVITY[ act ] ~= nil
end

local function SelectClimbActivity( me, ledgeHeight )
	local fudge = 6.0
	local best
	for i, h in ipairs( CLIMB_HEIGHTS ) do
		if ledgeHeight < h + fudge or i == #CLIMB_HEIGHTS then
			best = i
			break
		end
	end

	-- models missing the ideal animation use the nearest height they do have
	for offset = 0, #CLIMB_HEIGHTS do
		for _, i in ipairs( { best - offset, best + offset } ) do
			local act = CLIMB_ACTS[ i ]
			if act and Terror.ZombieBot.HasActivity( me, act ) then return act end
		end
	end

	return nil
end

local function SmoothStep( t )
	t = math.Clamp( t, 0, 1 )
	return t * t * ( 3 - 2 * t )
end

--------------------------------------------------------------------------------------------------------------
local Loco = {}
Loco.__index = Loco
Terror.ZombieBot.Locomotion = Loco

function Loco:New( me )
	local o = setmetatable( {}, self )
	o.m_me = me
	o.m_loco = me.loco
	o:Reset()
	return o
end

function Loco:GetEntity() return self.m_me end

function Loco:Reset()
	local loco = self.m_loco

	self.m_runSpeed = NB.RandomFloat( 0.9, 1.1 ) * z_speed:GetFloat()
	self.m_desiredSpeed = 0
	self.m_stuckTimer = NB.IntervalTimer()
	self.m_isStuck = false
	self.m_approachedThisTick = false
	self.m_lastApproachTime = 0

	loco:SetStepHeight( 18 )
	loco:SetJumpHeight( 180 )
	loco:SetDeathDropHeight( 200 )
	loco:SetMaxYawRate( nb_yaw_rate:GetFloat() )
	loco:SetAcceleration( nb_acceleration:GetFloat() )
	loco:SetDeceleration( nb_acceleration:GetFloat() )
	loco:SetDesiredSpeed( 0 )
end

--------------------------------------------------------------------------------------------------------------
-- Update - called from ENT:BehaveUpdate before the intention runs
--------------------------------------------------------------------------------------------------------------
function Loco:Update( interval )
	local me = self.m_me
	local loco = self.m_loco
	local body = me:GetBodyInterface()

	if self.m_climb then
		self:UpdateClimb()
	end

	local motionControlled = body:HasActivityType( MOTION_CONTROLLED_XY ) or not body:IsPostureMobile()

	if motionControlled then
		-- the animation (or lack of one) owns our XY motion - don't let the engine locomotor slide us
		loco:SetAcceleration( 0 )
		local v = loco:GetVelocity()
		if v.x ~= 0 or v.y ~= 0 then
			loco:SetVelocity( Vector( 0, 0, v.z ) )
		end
	else
		loco:SetAcceleration( nb_acceleration:GetFloat() )
	end

	loco:SetDesiredSpeed( math.min( self.m_desiredSpeed, self:GetSpeedLimit() ) )

	self:ResolveZombieCollisions()

	self.m_approachedThisTick = false
end

--------------------------------------------------------------------------------------------------------------
-- Push away from overlapping neighbors (we can't collide with other infected)
--------------------------------------------------------------------------------------------------------------
function Loco:ResolveZombieCollisions()
	local me = self.m_me
	local neighbors = me.m_neighbors
	if self.m_climb or not neighbors or #neighbors == 0 then return end

	local pos = me:GetPos()
	local body = me:GetBodyInterface()
	local hullWidth = body:GetHullWidth()
	local hullHeight = body:GetHullHeight()

	local push = Vector( 0, 0, 0 )
	local any = false

	for i = 1, #neighbors do
		local them = neighbors[ i ]
		if IsValid( them ) and them:Health() > 0 then
			local themPos = them:GetPos()
			if math.abs( themPos.z - pos.z ) < hullHeight then
				local dx, dy = pos.x - themPos.x, pos.y - themPos.y
				local distSq = dx * dx + dy * dy
				if distSq < hullWidth * hullWidth then
					local dist = math.sqrt( distSq )
					if dist < 0.1 then
						-- exactly overlapping, pick a direction based on entindex
						local a = me:EntIndex()
						dx, dy, dist = math.cos( a ), math.sin( a ), 1
					end
					local overlap = ( hullWidth - dist ) / hullWidth
					push.x = push.x + dx / dist * overlap
					push.y = push.y + dy / dist * overlap
					any = true
				end
			end
		end
	end

	if not any then return end

	local interval = engine.TickInterval()
	local delta = push * z_pushaway_force:GetFloat() * interval

	-- don't shove a sitting/lying zombie around, and never push through walls
	if not body:IsPostureMobile() then return end

	local tr = util.TraceHull( {
		start = pos + Vector( 0, 0, 4 ), endpos = pos + Vector( 0, 0, 4 ) + delta,
		mins = body:GetHullMins(), maxs = body:GetHullMaxs(),
		mask = MASK_NPCSOLID, filter = Terror.InfectedTraceFilter( me ),
	} )

	if not tr.StartSolid then
		me:SetPos( tr.HitPos - Vector( 0, 0, 4 ) )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Movement requests
--------------------------------------------------------------------------------------------------------------
-- Move directly towards the given position
function Loco:Approach( pos, goalWeight )
	self.m_approachedThisTick = true
	self.m_lastApproachTime = CurTime()

	local body = self.m_me:GetBodyInterface()
	if body:HasActivityType( MOTION_CONTROLLED_XY ) or not body:IsPostureMobile() then
		-- root motion drives XY position
		return
	end

	self.m_loco:Approach( pos, goalWeight or 1 )
end

function Loco:DidApproachThisTick()
	return self.m_approachedThisTick
end

-- Rotate body to face towards "target" (ZombieBotLocomotion::FaceTowards)
function Loco:FaceTowards( target )
	local me = self.m_me
	local deltaT = engine.TickInterval()

	local angles = me:GetAngles()
	local desiredYaw = NB.VecToYaw( target - me:GetPos() )
	local angleDiff = NB.AngleDiff( desiredYaw, angles.y )
	local deltaYaw = self:GetYawRate() * deltaT

	if angleDiff < -deltaYaw then
		angles.y = angles.y - deltaYaw
	elseif angleDiff > deltaYaw then
		angles.y = angles.y + deltaYaw
	else
		angles.y = desiredYaw
	end

	angles.p, angles.r = 0, 0
	me:SetAngles( angles )
end

function Loco:Jump()
	if not self:IsOnGround() then return end

	local me = self.m_me
	local body = me:GetBodyInterface()
	if not body:StartActivity( "ACT_TERROR_JUMP", ACTIVITY_TRANSITORY ) then
		return
	end

	-- the engine jump defaults to ACT_JUMP, which infected models don't have
	self.m_loco:Jump( me:GetSequenceActivity( me:GetSequence() ) )
end

function Loco:Run() self.m_desiredSpeed = self:GetRunSpeed() end
function Loco:Walk() self.m_desiredSpeed = self:GetWalkSpeed() end
function Loco:Stop() self.m_desiredSpeed = 0 end

function Loco:SetDesiredSpeed( speed ) self.m_desiredSpeed = speed end
function Loco:GetDesiredSpeed() return self.m_desiredSpeed end

function Loco:GetRunSpeed() return self.m_runSpeed end
function Loco:GetWalkSpeed() return z_walk_speed:GetFloat() end

function Loco:GetSpeedLimit()
	-- if we're crouched, move at reduced speed
	if not self.m_me:GetBodyInterface():IsActualPosture( NB.STAND ) then
		return 0.75 * self:GetRunSpeed()
	end
	return 99999999.9
end

function Loco:GetGroundAcceleration() return nb_acceleration:GetFloat() end
function Loco:GetYawRate() return nb_yaw_rate:GetFloat() end

function Loco:GetStepHeight() return 18 end
function Loco:GetMaxJumpHeight() return 180 end
function Loco:GetDeathDropHeight() return 200 end

--------------------------------------------------------------------------------------------------------------
-- Ledge climbing (ZombieBotLocomotion::ClimbUpToLedge + the ledge search from PathFollower::Climbing).
-- GMod's engine PathFollower climbs by calling the engine Jump, which requires ACT_JUMP - infected models
-- only have the ACT_TERROR_* set, so we find ledges ourselves and play the L4D climb animations.
--------------------------------------------------------------------------------------------------------------
local function Trace( start, endpos, mins, maxs, mask, filter )
	return util.TraceHull( { start = start, endpos = endpos, mins = mins, maxs = maxs, mask = mask, filter = filter } )
end

-- Return the segment after 'goal' in the path follower's segment list
local function NextSegment( pf, goal )
	local segs = pf:GetSegments()
	for i = 1, #segs - 1 do
		if segs[ i ] == goal or ( segs[ i ].pos == goal.pos and segs[ i ].type == goal.type ) then
			return segs[ i + 1 ]
		end
	end
	return nil
end

-- Called by PathFollower/ChasePath after they move us. Looks for a ledge in our way and climbs it.
function Loco:CheckClimb( pf )
	if self.m_climb then return end

	local now = CurTime()
	if now < ( self.m_nextClimbCheck or 0 ) then return end
	self.m_nextClimbCheck = now + z_climb_check_interval:GetFloat()

	local loco = self.m_loco
	if loco.GetClimbAllowed and not loco:GetClimbAllowed() then return end
	if not self:IsOnGround() or loco:IsClimbingOrJumping() or self:IsUsingLadder() then return end

	local me = self.m_me
	local body = me:GetBodyInterface()
	if not body:IsPostureMobile() or body:HasActivityType( NB.ACTIVITY_UNINTERRUPTIBLE ) then return end

	local path = pf.m_path
	if not path:IsValid() then return end

	local goal = path:GetCurrentGoal()
	if not goal or not goal.pos then return end

	-- don't try to climb up stairs
	if goal.area and goal.area:HasAttributes( NAV_MESH_STAIRS ) then return end

	local feet = me:GetPos()
	local plannedClimb = goal.type == SEG_CLIMB_UP

	-- use the 2D direction towards our goal (or towards the area we're climbing onto)
	local climbDir = goal.pos - feet
	if plannedClimb then
		local afterClimb = NextSegment( pf, goal )
		if afterClimb and afterClimb.area then
			climbDir = afterClimb.area:GetClosestPointOnArea( feet ) - feet
		end
	end
	climbDir.z = 0
	if climbDir:Length2D() < 0.1 then
		climbDir = me:GetForward()
		climbDir.z = 0
	end
	climbDir:Normalize()

	local hullWidth = body:GetHullWidth()
	local halfSize = hullWidth / 2
	local stepHeight = self:GetStepHeight()

	-- if the path immediately ahead isn't obstructed, don't climb (we may want to run *under* a ledge)
	if not plannedClimb and not self:IsStuck() and self:IsPotentiallyTraversable( feet, feet + climbDir * hullWidth ) then
		return
	end

	local mask = body:GetSolidMask()
	local filter = ClimbTraceFilter( me )
	local minLedgeHeight = stepHeight + 0.1
	local crouchHeight = body:GetCrouchHullHeight()
	local maxJump = self:GetMaxJumpHeight()
	local hullMin = Vector( -halfSize, -halfSize, minLedgeHeight )

	-- find the highest height we can stand at our current location (back up a little if we're against a lip)
	local start = feet
	local ceil = Trace( start, start + Vector( 0, 0, maxJump ), hullMin, Vector( halfSize, halfSize, crouchHeight + 0.1 ), mask, filter )
	if ceil.StartSolid or ceil.Fraction < 1 then
		local backup = feet - climbDir * hullWidth * 0.25
		local tr = Trace( backup, backup + Vector( 0, 0, maxJump ), hullMin, Vector( halfSize, halfSize, crouchHeight + 0.1 ), mask, filter )
		if not tr.StartSolid and ( ceil.StartSolid or tr.Fraction > ceil.Fraction ) then
			ceil = tr
			start = backup
		end
	end
	if ceil.StartSolid then return end

	local maxLedgeHeight = ceil.Fraction * maxJump
	if maxLedgeHeight <= stepHeight then return end

	-- find the face of whatever is in our way
	local ahead = Trace( start, start + climbDir * hullWidth, hullMin, Vector( halfSize, halfSize, maxLedgeHeight ), mask, filter )

	if z_debug_climb:GetBool() then
		debugoverlay.SweptBox( start, start + climbDir * hullWidth, hullMin, Vector( halfSize, halfSize, maxLedgeHeight ), angle_zero, 0.2, ahead.Hit and Color( 255, 100, 0 ) or Color( 0, 255, 0 ) )
	end

	if not ahead.Hit or ahead.StartSolid then return end

	-- find the top of the ledge just beyond the face
	local top = feet.z + maxLedgeHeight
	local footMin, footMax = Vector( -halfSize, -halfSize, 0 ), Vector( halfSize, halfSize, 1 )
	local fitMax = Vector( halfSize, halfSize, crouchHeight )

	for _, dist in ipairs( { hullWidth + 1, hullWidth * 1.5 } ) do
		local p = ahead.HitPos + climbDir * dist
		local down = Trace( Vector( p.x, p.y, top ), Vector( p.x, p.y, feet.z + minLedgeHeight ), footMin, footMax, mask, filter )

		if down.Hit and not down.StartSolid and down.HitNormal.z >= 0.7 then
			local landing = down.HitPos
			local ledgeHeight = landing.z - feet.z

			if ledgeHeight > stepHeight then
				-- make sure we fit (at least crouched) on top of the ledge
				local up = landing + Vector( 0, 0, 1 )
				local fit = Trace( up, up, footMin, fitMax, mask, filter )
				if not fit.Hit and not fit.StartSolid then
					if z_debug_climb:GetBool() then
						debugoverlay.Line( feet, landing, 5, Color( 0, 255, 0 ), true )
						debugoverlay.Cross( landing, 5, 5, Color( 0, 255, 0 ), true )
					end
					return self:ClimbUpToLedge( landing, climbDir )
				end
			end
		end
	end
end

-- Initiate a climb to an adjacent high ledge
function Loco:ClimbUpToLedge( landingGoal, landingForward )
	if not self:IsOnGround() or self.m_climb then return false end

	local me = self.m_me
	local body = me:GetBodyInterface()
	local feet = me:GetPos()
	local ledgeHeight = landingGoal.z - feet.z

	local climbActivity = SelectClimbActivity( me, ledgeHeight )
	if not climbActivity then return false end

	-- find actual climbing surface - use narrow hull for more accuracy with shallow glancing hits
	local hullWidth = body:GetHullWidth()
	local hullBottom = Vector( -1, -1, self:GetStepHeight() + 0.1 )
	local hullTop = Vector( 1, 1, math.max( ledgeHeight - 1, hullBottom.z + 0.1 ) )
	local face = Trace( feet, feet + landingForward * 3 * hullWidth, hullBottom, hullTop, body:GetSolidMask(), ClimbTraceFilter( me ) )

	if not face.Hit or face.StartSolid then
		-- its better to be stuck than to climb thru thin air
		self.m_loco:SetVelocity( Vector( 0, 0, 0 ) )
		return false
	end

	local ledgeNormal = Vector( face.HitNormal.x, face.HitNormal.y, 0 )
	if ledgeNormal:Length2D() < 0.1 then
		ledgeNormal = -landingForward
	end
	ledgeNormal:Normalize()

	if not body:StartActivity( climbActivity, CLIMB_FLAGS ) then
		-- body can't climb right now
		return false
	end

	-- match ledge orientation
	me:SetAngles( Angle( 0, ( -ledgeNormal ):Angle().y, 0 ) )

	local seq = me:GetSequence()
	local ok, total = me:GetSequenceMovement( seq, 0, 1 )

	local gravity = self.m_loco:GetGravity()
	self.m_climb = {
		act = climbActivity,
		seq = seq,
		start = feet,
		goal = Vector( landingGoal ),
		totalZ = ok and total.z or 0,
		totalXY = ok and total:Length2D() or 0,
		startTime = CurTime(),
		lastCycle = 0,
		gravity = gravity > 0 and gravity or 1000,
	}

	-- the animation drives us now
	self.m_loco:SetGravity( 0 )
	self.m_loco:SetVelocity( Vector( 0, 0, 0 ) )

	me:NB_Event( "OnLeaveGround", me:GetGroundEntity() )

	return true
end

-- Move along the climb, shaping the path by the animation's root motion and scaling it to land exactly on the ledge
function Loco:UpdateClimb()
	local c = self.m_climb
	local me = self.m_me
	local body = me:GetBodyInterface()

	if CurTime() - c.startTime > 5 then
		return self:FinishClimb( true )
	end

	if body:GetActivity() ~= c.act or me:GetSequence() ~= c.seq then
		-- animation finished or was interrupted
		return self:FinishClimb( c.lastCycle >= 0.75 )
	end

	local cycle = me:GetCycle()
	local fz, fxy

	local d
	if cycle > 0 then
		local ok, delta = me:GetSequenceMovement( c.seq, 0, cycle )
		if ok then d = delta end
	end

	if d and math.abs( c.totalZ ) > 1 then
		fz = d.z / c.totalZ
	else
		fz = SmoothStep( cycle / 0.6 )
	end

	if d and c.totalXY > 1 then
		fxy = d:Length2D() / c.totalXY
	else
		fxy = SmoothStep( ( cycle - 0.4 ) / 0.6 )
	end

	fz = math.Clamp( fz, 0, 1 )
	fxy = math.Clamp( fxy, 0, 1 )

	local s, g = c.start, c.goal
	me:SetPos( Vector( s.x + ( g.x - s.x ) * fxy, s.y + ( g.y - s.y ) * fxy, s.z + ( g.z - s.z ) * fz ) )
	self.m_loco:SetVelocity( Vector( 0, 0, 0 ) )

	c.lastCycle = cycle

	if cycle >= 0.99 then
		self:FinishClimb( true )
	end
end

function Loco:FinishClimb( reachedTop )
	local c = self.m_climb
	if not c then return end
	self.m_climb = nil

	local me = self.m_me
	local loco = self.m_loco

	if reachedTop then
		-- settle onto the ledge
		local body = me:GetBodyInterface()
		local up = Vector( 0, 0, self:GetStepHeight() )
		local tr = Trace( c.goal + up, c.goal - up, body:GetHullMins(), body:GetHullMaxs(), body:GetSolidMask(), Terror.InfectedTraceFilter( me ) )
		me:SetPos( ( tr.Hit and not tr.StartSolid ) and tr.HitPos or c.goal )
		self:ClearStuckStatus( "Climbed ledge" )
	end

	loco:SetGravity( c.gravity )
	loco:SetVelocity( Vector( 0, 0, 0 ) )
	self.m_nextClimbCheck = CurTime() + 0.5

	-- resume our movement animation if nothing else took over when the climb ended
	local body = me:GetBodyInterface()
	if body:GetActivity() == ACT_INVALID and body.m_desiredAnimActivity and body.m_desiredAnimActivity ~= ACT_INVALID then
		body:StartActivity( body.m_desiredAnimActivity, body.m_desiredActivityFlags )
	end
end

--------------------------------------------------------------------------------------------------------------
-- State queries
--------------------------------------------------------------------------------------------------------------
function Loco:IsOnGround() return not self.m_climb and self.m_loco:IsOnGround() end
function Loco:IsClimbingOrJumping() return self.m_climb ~= nil or self.m_loco:IsClimbingOrJumping() end
function Loco:IsClimbingUpToLedge() return self.m_climb ~= nil or ( self.m_loco:IsClimbingOrJumping() and self.m_loco:GetVelocity().z > 0 ) end
function Loco:IsJumpingAcrossGap() return false end
function Loco:IsUsingLadder() return self.m_loco:IsUsingLadder() end
function Loco:IsAscendingOrDescendingLadder() return self.m_loco:IsUsingLadder() end
function Loco:GetFeet() return self.m_me:GetPos() end
function Loco:GetGround() return self.m_me:GetGroundEntity() end

function Loco:GetGroundNormal()
	local pos = self.m_me:GetPos()
	local tr = util.TraceLine( { start = pos + Vector( 0, 0, 4 ), endpos = pos - Vector( 0, 0, 32 ), mask = MASK_NPCSOLID_BRUSHONLY } )
	return tr.Hit and tr.HitNormal or Vector( 0, 0, 1 )
end

-- Actual velocity, including root-motion driven movement
function Loco:GetVelocity()
	local body = self.m_me:GetBodyInterface()
	local v = self.m_loco:GetVelocity()
	if body and body:HasActivityType( MOTION_CONTROLLED_XY ) then
		local mv = body:GetMotionVelocity()
		return Vector( mv.x, mv.y, v.z )
	end
	return v
end

function Loco:SetVelocity( vel ) self.m_loco:SetVelocity( vel ) end

function Loco:GetGroundSpeed()
	return self:GetVelocity():Length2D()
end

function Loco:GetGroundMotionVector()
	local v = self:GetVelocity()
	v.z = 0
	if v:IsZero() then return self.m_me:GetForward() end
	v:Normalize()
	return v
end

function Loco:GetMotionVector()
	local v = self:GetVelocity()
	if v:IsZero() then return self.m_me:GetForward() end
	v:Normalize()
	return v
end

function Loco:IsRunning()
	return self:GetGroundSpeed() > 0.9 * self:GetWalkSpeed() + 0.1 * self:GetRunSpeed()
end

function Loco:IsStuck() return self.m_isStuck end

function Loco:GetStuckDuration()
	return self.m_isStuck and self.m_stuckTimer:GetElapsedTime() or 0
end

function Loco:ClearStuckStatus( reason )
	if self.m_isStuck then
		self.m_isStuck = false
		self.m_me:NB_Event( "OnUnStuck" )
	end
	self.m_loco:ClearStuck()
end

-- Return true if this area is traversable (not blocked)
function Loco:IsAreaTraversable( area )
	if not area then return false end
	return not area:IsBlocked( -2, false )
end

-- Return true if we can walk/step from 'from' to 'to' without being blocked
function Loco:IsPotentiallyTraversable( from, to )
	local body = self.m_me:GetBodyInterface()
	local up = Vector( 0, 0, self:GetStepHeight() )
	local mins = body:GetHullMins()
	local maxs = body:GetHullMaxs()
	maxs.z = math.max( maxs.z - up.z, 1 )

	local tr = util.TraceHull( {
		start = from + up, endpos = to + up, mins = mins, maxs = maxs,
		mask = MASK_NPCSOLID, filter = Terror.InfectedTraceFilter( self.m_me ),
	} )
	return not tr.Hit, tr.Fraction
end

-- Return true if there is a gap (drop deeper than step height) along the way to 'pos'
function Loco:HasPotentialGap( from, to )
	local dir = to - from
	local len = dir:Length2D()
	if len < 1 then return false end
	dir.z = 0
	dir:Normalize()

	local step = 12
	local feet = from
	for d = step, len, step do
		local p = from + dir * d
		local tr = util.TraceLine( { start = p + Vector( 0, 0, 18 ), endpos = p - Vector( 0, 0, 64 ), mask = MASK_NPCSOLID_BRUSHONLY } )
		if not tr.Hit then return true end
		if feet.z - tr.HitPos.z > self:GetDeathDropHeight() then return true end
	end
	return false
end

--------------------------------------------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------------------------------------------
function Loco:OnStuck()
	if not self.m_isStuck then
		self.m_isStuck = true
		self.m_stuckTimer:Start()
	end
end

function Loco:OnUnStuck()
	self.m_isStuck = false
end

function Loco:OnMoveToSuccess()
	self.m_loco:SetVelocity( Vector( 0, 0, self.m_loco:GetVelocity().z ) )
end

function Loco:OnMoveToFailure()
	self.m_loco:SetVelocity( Vector( 0, 0, self.m_loco:GetVelocity().z ) )
end

function Loco:OnLeaveGround( ground )
	-- climbing up a ledge or jumping a gap: play the jump animation without changing the desired activity
	local loco = self.m_loco
	if loco:IsClimbingOrJumping() and loco:GetVelocity().z > 0 then
		local body = self.m_me:GetBodyInterface()
		if Terror.ZombieBot.HasActivity( self.m_me, "ACT_TERROR_JUMP" ) then
			body:StartActivity( "ACT_TERROR_JUMP", ACTIVITY_TRANSITORY )
		end
	end
end
