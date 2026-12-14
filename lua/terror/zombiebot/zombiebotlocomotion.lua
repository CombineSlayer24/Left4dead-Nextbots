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
local SEG_LADDER_UP = 4
local SEG_LADDER_DOWN = 5

-- NavTraverseType
local GO_LADDER_UP = 4
local GO_LADDER_DOWN = 5

-- PathFollower::LadderUpdate mount range, and how close we take the ladder away from the engine path follower
local LADDER_MOUNT_RANGE = 25
local LADDER_TAKEOVER_RANGE = 60
-- used when a model's ladder animation has no root motion
local LADDER_FALLBACK_SPEED = 100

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

	if self.m_ladder then
		self:UpdateLadder( interval )
	end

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
	self:ResolvePlayerOverlap()

	local bumps = self.m_pendingBumps
	if bumps then
		self.m_pendingBumps = nil
		for _, b in ipairs( bumps ) do
			if not IsValid( me ) then break end
			if IsValid( b[ 1 ] ) then self:ReportBump( b[ 1 ], b[ 2 ], b[ 3 ], b[ 4 ] ) end
		end
	end

	self.m_approachedThisTick = false
end

--------------------------------------------------------------------------------------------------------------
-- Push away from overlapping neighbors (we can't collide with other infected)
--------------------------------------------------------------------------------------------------------------
-- L4D's DetectCollision tells both bots when one moves into the other. GMod infected never collide
-- with each other, so bumps (which can start a z_brawl_chance fight) are reported from here instead.
local CONTACT_MIN_SPEED = 20
local CONTACT_REPEAT_INTERVAL = 1.0
-- infected standing this far beyond touching hulls are "too close" (they can start a z_brawl_chance fight too)
local TOO_CLOSE_MARGIN = 4

local function PairTimer( loco, key, them, now )
	local times = loco[ key ]
	if not times then
		times = setmetatable( {}, { __mode = "k" } )
		loco[ key ] = times
	end
	if ( times[ them ] or 0 ) > now then return false end
	times[ them ] = now + CONTACT_REPEAT_INTERVAL
	return true
end

function Loco:ReportBump( them, dx, dy, dist )
	local me = self.m_me
	local now = CurTime()
	local vel = self:GetVelocity()

	-- only the one moving into the other bumps (dx, dy point from them to us)
	if vel:Length2D() >= CONTACT_MIN_SPEED and ( vel.x * -dx + vel.y * -dy ) / dist > 0 then
		if not PairTimer( self, "m_bumpTimes", them, now ) then return end

		-- they're told too - don't let them also count us as merely standing too close
		local theirLoco = them.GetLocomotionInterface and them:GetLocomotionInterface()
		if theirLoco and theirLoco.ReportBump then PairTimer( theirLoco, "m_closeTimes", me, now ) end
		PairTimer( self, "m_closeTimes", them, now )

		me:NB_Event( "OnContact", them )
		if IsValid( me ) and IsValid( them ) and them.NB_Event then
			them:NB_Event( "OnContact", me )
		end
		return
	end

	-- not moving into them, but standing too close. Each infected reports this for itself, and only
	-- the brawl roll listens - real contact reactions (stumbling, ending LostVictim, ...) need a bump.
	local myBody, theirBody = me:GetBodyInterface(), them.GetBodyInterface and them:GetBodyInterface()
	if not ( myBody:IsPostureMobile() and theirBody and theirBody.IsPostureMobile and theirBody:IsPostureMobile() ) then return end
	if not PairTimer( self, "m_closeTimes", them, now ) then return end

	me:NB_Event( "OnFriendTooClose", them )
end

function Loco:ResolveZombieCollisions()
	local me = self.m_me
	local neighbors = me.m_neighbors
	if self.m_climb or self.m_ladder or not neighbors or #neighbors == 0 then return end

	local pos = me:GetPos()
	local body = me:GetBodyInterface()
	local hullWidth = body:GetHullWidth()
	local hullHeight = body:GetHullHeight()

	local push = Vector( 0, 0, 0 )
	local any = false
	local bumped
	local closeRange = hullWidth + TOO_CLOSE_MARGIN

	for i = 1, #neighbors do
		local them = neighbors[ i ]
		if IsValid( them ) and them:Health() > 0 then
			local themPos = them:GetPos()
			if math.abs( themPos.z - pos.z ) < hullHeight then
				local dx, dy = pos.x - themPos.x, pos.y - themPos.y
				local distSq = dx * dx + dy * dy
				if distSq < closeRange * closeRange then
					local dist = math.sqrt( distSq )
					if dist < 0.1 then
						-- exactly overlapping, pick a direction based on entindex
						local a = me:EntIndex()
						dx, dy, dist = math.cos( a ), math.sin( a ), 1
					end
					if dist < hullWidth then
						local overlap = ( hullWidth - dist ) / hullWidth
						push.x = push.x + dx / dist * overlap
						push.y = push.y + dy / dist * overlap
						any = true
					end
					bumped = bumped or {}
					bumped[ #bumped + 1 ] = { them, dx, dy, dist }
				end
			end
		end
	end

	-- events may change our action (or kill us), so they're sent after the push (from Update)
	if bumped then
		self.m_pendingBumps = bumped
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
-- Player movement passes through us (terrorplayercollision.lua), so step out of any player overlapping
-- our hull. Players are never moved here - teleporting a predicted player causes its own rubber-banding.
-- The engine can't report a player walking into us anymore, so that contact is reported from here.
--------------------------------------------------------------------------------------------------------------
local OVERLAP_EPSILON = 0.5
local SEPARATION_GAP = 1
local PLAYER_CONTACT_INTERVAL = 0.5

local function ShouldSeparateFrom( ply )
	return ply:Alive() and ply:GetMoveType() ~= MOVETYPE_NOCLIP and ply:GetObserverMode() == OBS_MODE_NONE
		and ply:GetSolid() ~= SOLID_NONE and ply:GetCollisionGroup() ~= COLLISION_GROUP_DEBRIS
end

function Loco:ResolvePlayerOverlap()
	local me = self.m_me
	if self.m_climb or self.m_ladder then return end

	local pos = me:GetPos()
	local body = me:GetBodyInterface()
	local half = body:GetHullWidth() / 2
	local top = pos.z + body:GetHullHeight()
	local contacts

	for _, ply in player.Iterator() do
		if ShouldSeparateFrom( ply ) then
			local pmin, pmax = ply:WorldSpaceAABB()
			local ox = math.min( pos.x + half, pmax.x ) - math.max( pos.x - half, pmin.x )
			local oy = math.min( pos.y + half, pmax.y ) - math.max( pos.y - half, pmin.y )
			local oz = math.min( top, pmax.z ) - math.max( pos.z, pmin.z )

			if ox > OVERLAP_EPSILON and oy > OVERLAP_EPSILON and oz > OVERLAP_EPSILON then
				-- leave along the axis that needs the shortest move, away from the player's center
				local dx = pos.x - ( pmin.x + pmax.x ) * 0.5
				local dy = pos.y - ( pmin.y + pmax.y ) * 0.5
				local dir
				if ox < oy then
					dir = Vector( dx < 0 and -1 or 1, 0, 0 )
				else
					dir = Vector( 0, dy < 0 and -1 or 1, 0 )
				end
				local delta = dir * ( math.min( ox, oy ) + SEPARATION_GAP )

				local up = Vector( 0, 0, 4 )
				local tr = util.TraceHull( {
					start = pos + up, endpos = pos + up + delta,
					mins = body:GetHullMins(), maxs = body:GetHullMaxs(), mask = MASK_NPCSOLID,
					filter = function( e ) return e ~= me and e ~= ply and e:GetClass() ~= INFECTED_CLASS end,
				} )

				-- if we're boxed in, stay put - the player can still walk out of us
				if not tr.StartSolid and tr.Fraction >= 1 then
					me:SetPos( tr.HitPos - up )
					pos = me:GetPos()
				end

				-- stop driving into them
				local vel = self.m_loco:GetVelocity()
				local into = vel.x * -dir.x + vel.y * -dir.y
				if into > 0 then
					self.m_loco:SetVelocity( Vector( vel.x + dir.x * into, vel.y + dir.y * into, vel.z ) )
				end

				contacts = contacts or {}
				contacts[ #contacts + 1 ] = ply
			end
		end
	end

	if not contacts then return end

	-- events can change our action (or kill us), so they're sent last
	local now = CurTime()
	local times = self.m_playerContactTimes
	if not times then
		times = setmetatable( {}, { __mode = "k" } )
		self.m_playerContactTimes = times
	end
	for _, ply in ipairs( contacts ) do
		if not IsValid( me ) then return end
		if IsValid( ply ) and ( times[ ply ] or 0 ) <= now then
			times[ ply ] = now + PLAYER_CONTACT_INTERVAL
			me:NB_Event( "OnContact", ply )
		end
	end
end

--------------------------------------------------------------------------------------------------------------
-- Movement requests
--------------------------------------------------------------------------------------------------------------
-- Move directly towards the given position
function Loco:Approach( pos, goalWeight )
	self.m_approachedThisTick = true
	self.m_lastApproachTime = CurTime()

	-- the ladder code moves us while we're on one
	if self.m_ladder then return end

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
	-- stay facing the ladder while climbing it
	if self.m_ladder then return end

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

	local landing = Terror.ZombieBot.FindClimbLedge( me, feet, climbDir, hullWidth, stepHeight, body:GetCrouchHullHeight(), self:GetMaxJumpHeight(), body:GetSolidMask() )
	if landing then
		return self:ClimbUpToLedge( landing, climbDir )
	end
end

-- PathFollower::Climb's ledge search: the landing spot on top of whatever blocks 'climbDir' right in front
-- of 'feet', or nil. Shared with the Tank bot (terror/tank/tankbot.lua).
function Terror.ZombieBot.FindClimbLedge( me, feet, climbDir, hullWidth, stepHeight, crouchHeight, maxJump, mask )
	local halfSize = hullWidth / 2
	local filter = ClimbTraceFilter( me )
	local minLedgeHeight = stepHeight + 0.1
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
					return landing
				end
			end
		end
	end

	return nil
end

-- The (horizontal) normal of the wall we're about to climb, or nil if there's nothing solid to climb
function Terror.ZombieBot.FindClimbFace( me, feet, landingForward, hullWidth, stepHeight, ledgeHeight, mask )
	-- find actual climbing surface - use narrow hull for more accuracy with shallow glancing hits
	local hullBottom = Vector( -1, -1, stepHeight + 0.1 )
	local hullTop = Vector( 1, 1, math.max( ledgeHeight - 1, hullBottom.z + 0.1 ) )
	local face = Trace( feet, feet + landingForward * 3 * hullWidth, hullBottom, hullTop, mask, ClimbTraceFilter( me ) )

	if not face.Hit or face.StartSolid then return nil end

	local ledgeNormal = Vector( face.HitNormal.x, face.HitNormal.y, 0 )
	if ledgeNormal:Length2D() < 0.1 then
		ledgeNormal = -landingForward
	end
	ledgeNormal:Normalize()
	return ledgeNormal
end

-- Climb activity for a ledge this high (the Tank picks by its own animations' heights)
function Loco:SelectClimbActivity( ledgeHeight )
	return SelectClimbActivity( self.m_me, ledgeHeight )
end

-- Initiate a climb to an adjacent high ledge
function Loco:ClimbUpToLedge( landingGoal, landingForward )
	if not self:IsOnGround() or self.m_climb then return false end

	local me = self.m_me
	local body = me:GetBodyInterface()
	local feet = me:GetPos()
	local ledgeHeight = landingGoal.z - feet.z

	local climbActivity = self:SelectClimbActivity( ledgeHeight )
	if not climbActivity then return false end

	local ledgeNormal = Terror.ZombieBot.FindClimbFace( me, feet, landingForward, body:GetHullWidth(), self:GetStepHeight(), ledgeHeight, body:GetSolidMask() )
	if not ledgeNormal then
		-- its better to be stuck than to climb thru thin air
		self.m_loco:SetVelocity( Vector( 0, 0, 0 ) )
		return false
	end

	-- match ledge orientation
	if not self:StartScriptedClimb( climbActivity, landingGoal, ( -ledgeNormal ):Angle().y, self.m_loco:GetGravity() ) then
		-- body can't climb right now
		return false
	end

	me:NB_Event( "OnLeaveGround", me:GetGroundEntity() )

	return true
end

-- Play a motion-controlled climb animation that ends exactly on 'goal' (ledge climbs and ladder dismounts)
function Loco:StartScriptedClimb( act, goal, yaw, gravity, onFinish )
	local me = self.m_me
	local body = me:GetBodyInterface()

	if not body:StartActivity( act, CLIMB_FLAGS ) then
		return false
	end

	me:SetAngles( Angle( 0, yaw, 0 ) )

	local seq = me:GetSequence()
	local ok, total = me:GetSequenceMovement( seq, 0, 1 )

	self.m_climb = {
		act = act,
		seq = seq,
		start = me:GetPos(),
		goal = Vector( goal ),
		totalZ = ok and total.z or 0,
		totalXY = ok and total:Length2D() or 0,
		startTime = CurTime(),
		lastCycle = 0,
		gravity = gravity > 0 and gravity or 1000,
		onFinish = onFinish,
	}

	-- the animation drives us now
	self.m_loco:SetGravity( 0 )
	self.m_loco:SetVelocity( Vector( 0, 0, 0 ) )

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

	if c.onFinish then c.onFinish() end
end

--------------------------------------------------------------------------------------------------------------
-- Ladders (PathFollower::LadderUpdate + ZombieBotLocomotion::ClimbLadder/DescendLadder/TraverseLadder).
-- GMod's engine locomotor has a stub TraverseLadder: its ClimbLadder marks the bot as using a ladder it never
-- moves along or lets go of, which freezes the bot for good. So the path followers give ladder segments to
-- LadderUpdate before the engine gets close enough to mount, and we climb with the L4D ladder animations.
--------------------------------------------------------------------------------------------------------------
local function LadderDirection( goal )
	if not goal or not goal.ladder or not goal.ladder:IsValid() then return nil end
	if goal.how == GO_LADDER_UP or goal.type == SEG_LADDER_UP then return "up" end
	if goal.how == GO_LADDER_DOWN or goal.type == SEG_LADDER_DOWN then return "down" end
	return nil
end

local function Flat( v )
	return Vector( v.x, v.y, 0 )
end

local function RefreshPath( pf, me )
	if pf and pf.OnLadderFinished then pf:OnLadderFinished( me ) end
end

function Loco:ApproachLadder( pos )
	self:Approach( pos )
	self:FaceTowards( pos )
end

-- Called by the path followers in place of the engine update. Returns true while we're handling a ladder.
function Loco:LadderUpdate( pf, goal )
	if self.m_ladder then return true end
	if self.m_climb then return false end

	local dir = LadderDirection( goal )
	if not dir then
		self.m_ladderApproach = nil
		return false
	end

	local me = self.m_me
	local body = me:GetBodyInterface()
	local ladder = goal.ladder
	local feet = me:GetPos()
	local bottom, top = ladder:GetBottom(), ladder:GetTop()
	local normal = Flat( ladder:GetNormal() )
	normal:Normalize()

	local range, mount

	if dir == "up" then
		-- the top area can sit below the top of the ladder, which the engine doesn't count as being up
		local dismountZ = top.z
		if goal.area then dismountZ = math.min( dismountZ, goal.area:GetClosestPointOnArea( top ).z ) end
		if feet.z > dismountZ - self:GetStepHeight() then
			RefreshPath( pf, me )
			return true
		end

		local to = Flat( bottom - feet )
		range = to:Length()
		if range >= LADDER_TAKEOVER_RANGE then return false end

		if range < 1 then
			mount = true
		else
			to:Normalize()
			local dot = normal:Dot( to )

			if dot < -0.9 then
				-- lined up - continue approach
				self:ApproachLadder( bottom )
				mount = range < LADDER_MOUNT_RANGE
			else
				-- rotate around ladder and maintain distance from it
				local myPerp = Vector( -to.y, to.x, 0 )
				local ladderPerp = Vector( -normal.y, normal.x, 0 )
				local alignRange = LADDER_TAKEOVER_RANGE

				if dot < 0 then
					-- we are on the correct side of the ladder, align range drops off as we line up
					alignRange = LADDER_MOUNT_RANGE + ( 1 + dot ) * ( alignRange - LADDER_MOUNT_RANGE )
				end

				local target = bottom - to * alignRange
				if to:Dot( ladderPerp ) < 0 then
					target = target + myPerp * 10
				else
					target = target - myPerp * 10
				end

				self:ApproachLadder( target )
			end
		end
	else
		-- fell off or already down - the engine moves on to the next segment
		if feet.z < bottom.z + self:GetStepHeight() then return false end

		local mountPoint = top + normal * ( 0.5 * body:GetHullWidth() )
		range = Flat( mountPoint - feet ):Length()
		if range >= LADDER_TAKEOVER_RANGE then return false end

		if range < LADDER_MOUNT_RANGE then
			mount = true
		else
			self:ApproachLadder( mountPoint )
		end
	end

	-- don't circle the ladder forever if something is in the way
	local a = self.m_ladderApproach
	if not a or a.ladder ~= ladder then
		a = { ladder = ladder, start = CurTime() }
		self.m_ladderApproach = a
	end

	if not mount and CurTime() - a.start > 4 and range < LADDER_TAKEOVER_RANGE * 0.5 then
		mount = true
	end

	if mount and not self:MountLadder( pf, ladder, goal.area, dir == "up" ) and CurTime() - a.start > 4 then
		-- can't get on it, try another way
		self.m_ladderApproach = nil
		RefreshPath( pf, me )
	end

	return true
end

function Loco:MountLadder( pf, ladder, area, up )
	if self.m_ladder or self.m_climb then return false end

	local me = self.m_me
	local body = me:GetBodyInterface()
	local loco = self.m_loco

	local feet = me:GetPos()
	local normal = Flat( ladder:GetNormal() )
	normal:Normalize()

	-- line them up to climb in XY
	local spot = ( up and ladder:GetBottom() or ladder:GetTop() ) + normal * ( 0.75 * body:GetHullWidth() )
	spot.z = feet.z

	local step = Vector( 0, 0, self:GetStepHeight() )
	local tr = Trace( feet + step, spot + step, body:GetHullMins(), body:GetHullMaxs(), body:GetSolidMask(), Terror.InfectedTraceFilter( me ) )
	if tr.StartSolid or tr.Fraction < 1 then return false end

	me:SetPos( spot )
	me:SetAngles( Angle( 0, ( -normal ):Angle().y, 0 ) )

	local act = up and "ACT_CLIMB_UP" or "ACT_CLIMB_DOWN"
	local hasAct = Terror.ZombieBot.HasActivity( me, act )

	-- transitory, so the running activity is resumed when we get off
	local flags = bit.bor( MOTION_CONTROLLED_Z, ACTIVITY_TRANSITORY )
	if hasAct then body:StartActivity( act, flags ) end

	local gravity = loco:GetGravity()
	self.m_ladder = {
		ladder = ladder,
		area = area,
		up = up,
		pos = Vector( spot ),
		pf = pf,
		act = act,
		flags = flags,
		hasAct = hasAct,
		seq = -1,
		lastCycle = 0,
		blocked = 0,
		startTime = CurTime(),
		timeout = 4 + ladder:GetLength() / 40,
		gravity = gravity > 0 and gravity or 1000,
	}
	self.m_ladderApproach = nil

	-- we move ourselves along the ladder
	loco:SetGravity( 0 )
	loco:SetVelocity( Vector( 0, 0, 0 ) )

	me:NB_Event( "OnLeaveGround", me:GetGroundEntity() )

	return true
end

-- How far the ladder animation moved us up/down since last tick
function Loco:LadderStep( L, interval )
	local me = self.m_me
	local body = me:GetBodyInterface()

	if not L.hasAct then
		return LADDER_FALLBACK_SPEED * interval
	end

	if not body:IsActivity( L.act ) then
		-- something interrupted the climb (flinch etc) - hang on until we can climb again
		body:StartActivity( L.act, L.flags )
		if not body:IsActivity( L.act ) then
			L.seq = -1
			return 0
		end
	end

	local seq, cycle = me:GetSequence(), me:GetCycle()
	if seq ~= L.seq then
		local ok, total = me:GetSequenceMovement( seq, 0, 1 )
		L.seq = seq
		L.lastCycle = cycle
		L.rootMotion = ok and math.abs( total.z ) > 4
		return 0
	end

	if not L.rootMotion then
		L.lastCycle = cycle
		return LADDER_FALLBACK_SPEED * interval
	end

	local dz = 0
	if cycle >= L.lastCycle then
		local ok, d = me:GetSequenceMovement( seq, L.lastCycle, cycle )
		if ok then dz = d.z end
	else
		-- looped
		local ok1, d1 = me:GetSequenceMovement( seq, L.lastCycle, 1 )
		local ok2, d2 = me:GetSequenceMovement( seq, 0, cycle )
		if ok1 and ok2 then dz = d1.z + d2.z end
	end

	L.lastCycle = cycle

	return math.abs( dz )
end

-- ZombieBotLocomotion::TraverseLadder
function Loco:UpdateLadder( interval )
	local L = self.m_ladder
	local me = self.m_me
	local body = me:GetBodyInterface()
	local ladder = L.ladder

	if not ladder:IsValid() or CurTime() - L.startTime > L.timeout then
		return self:FinishLadder()
	end

	if not interval or interval <= 0 then interval = engine.TickInterval() end

	local bottom, top = ladder:GetBottom(), ladder:GetTop()
	local normal = Flat( ladder:GetNormal() )
	normal:Normalize()

	local dz = self:LadderStep( L, interval )
	if not L.up then dz = -dz end

	-- ladders may be sloped - assign XY based on our Z position on the ladder.
	-- Our height on the ladder is tracked here, not read back from GetPos: the engine locomotor doesn't know we're
	-- on a ladder and snaps our feet back onto the floor while it's within step height, so we'd climb in place.
	local feet = L.pos
	local z = feet.z + dz
	local height = top.z - bottom.z
	local t = height > 0 and ( z - bottom.z ) / height or 0
	local onLadder = bottom + ( top - bottom ) * t
	local spot = onLadder + normal * ( 0.75 * body:GetHullWidth() )
	local target = Vector( spot.x, spot.y, z )

	local tr = Trace( feet, target, body:GetHullMins(), body:GetHullMaxs(), body:GetSolidMask(), Terror.InfectedTraceFilter( me ) )
	local blocked = false

	if tr.StartSolid then
		-- already overlapping something, don't get caught on it
		me:SetPos( target )
	else
		me:SetPos( tr.HitPos )
		blocked = dz ~= 0 and tr.Fraction < 0.5
	end

	me:SetAngles( Angle( 0, ( -normal ):Angle().y, 0 ) )
	self.m_loco:SetVelocity( Vector( 0, 0, 0 ) )

	feet = me:GetPos()
	L.pos = feet

	if L.up then
		-- must use dismount goal area to find the actual top, in case of rough terrain at the end of the ladder
		local dismountZ = top.z
		if L.area then dismountZ = math.max( dismountZ, L.area:GetClosestPointOnArea( top ).z ) end

		if dismountZ - feet.z < body:GetStandHullHeight() then
			return self:DismountLadder()
		end

		if blocked then
			L.blocked = L.blocked + interval
			-- something overhead - give up and drop off
			if L.blocked > 1 then return self:FinishLadder() end
		else
			L.blocked = 0
		end
	else
		local floorZ = L.area and L.area:GetCenter().z or bottom.z

		-- reached bottom (or the floor below a ladder that stops short of it)
		if feet.z < floorZ + self:GetStepHeight() or blocked then
			return self:FinishLadder()
		end
	end
end

-- Get off the top of the ladder onto the dismount area
function Loco:DismountLadder()
	local L = self.m_ladder
	local me = self.m_me
	local body = me:GetBodyInterface()
	local ladder = L.ladder

	local feet = me:GetPos()
	local top = ladder:GetTop()
	local normal = Flat( ladder:GetNormal() )
	normal:Normalize()

	-- the dismount spot is over the top, on the far side from where we climbed
	local hullWidth = body:GetHullWidth()
	local over = top - normal * hullWidth
	local landing = L.area and L.area:GetClosestPointOnArea( over ) or over

	local half = hullWidth / 2
	local step = Vector( 0, 0, self:GetStepHeight() )
	local down = Trace( landing + step, landing - step, Vector( -half, -half, 0 ), Vector( half, half, 1 ), body:GetSolidMask(), Terror.InfectedTraceFilter( me ) )
	if down.Hit and not down.StartSolid then landing = down.HitPos end

	local pf, gravity = L.pf, L.gravity
	self.m_ladder = nil

	local act = Terror.ZombieBot.HasActivity( me, "ACT_TERROR_LADDER_DISMOUNT" ) and "ACT_TERROR_LADDER_DISMOUNT" or SelectClimbActivity( me, landing.z - feet.z )
	local onFinish = function() RefreshPath( pf, me ) end

	if not act or not self:StartScriptedClimb( act, landing, ( -normal ):Angle().y, gravity, onFinish ) then
		me:SetPos( landing )
		self.m_loco:SetGravity( gravity )
		self.m_loco:SetVelocity( Vector( 0, 0, 0 ) )
		onFinish()
	end
end

function Loco:FinishLadder()
	local L = self.m_ladder
	if not L then return end
	self.m_ladder = nil

	local me = self.m_me
	local loco = self.m_loco

	loco:SetGravity( L.gravity )
	loco:SetVelocity( Vector( 0, 0, 0 ) )

	-- resume our movement animation
	local body = me:GetBodyInterface()
	if body:IsActivity( L.act ) and body.m_desiredAnimActivity and body.m_desiredAnimActivity ~= ACT_INVALID then
		body:StartActivity( body.m_desiredAnimActivity, body.m_desiredActivityFlags )
	end

	self:ClearStuckStatus( "Used ladder" )

	RefreshPath( L.pf, me )
end

--------------------------------------------------------------------------------------------------------------
-- State queries
--------------------------------------------------------------------------------------------------------------
function Loco:IsOnGround() return not self.m_climb and not self.m_ladder and self.m_loco:IsOnGround() end
function Loco:IsClimbingOrJumping() return self.m_climb ~= nil or self.m_loco:IsClimbingOrJumping() end
function Loco:IsClimbingUpToLedge() return self.m_climb ~= nil or ( self.m_loco:IsClimbingOrJumping() and self.m_loco:GetVelocity().z > 0 ) end
function Loco:IsJumpingAcrossGap() return false end
function Loco:IsUsingLadder() return self.m_ladder ~= nil end
function Loco:IsAscendingOrDescendingLadder() return self.m_ladder ~= nil end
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
