-- nextbotchasepath.lua
-- Port of the PathFollower / ChasePath helpers (game/server/NextBot/Path/NextBotPathFollow.h, NextBotChasePath.h)
-- built on top of GMod's PathFollower objects.

NB = NB or {}

local nb_path_draw = CreateConVar( "nb_debug_path", "0", FCVAR_CHEAT, "Draw infected paths" )

local SEG_CLIMB_UP = 2

-- Planned climbs get the L4D climb animation before the engine path follower turns them into a physics jump
local function PlannedClimb( pf, mover )
	if not ( mover and mover.CheckClimb and pf.m_path:IsValid() ) then return false end

	local goal = pf.m_path:GetCurrentGoal()
	if not goal or goal.type ~= SEG_CLIMB_UP then return false end

	mover:CheckClimb( pf )
	return mover.m_climb ~= nil
end

--------------------------------------------------------------------------------------------------------------
-- PathFollower
--------------------------------------------------------------------------------------------------------------
local PathFollower = {}
PathFollower.__index = PathFollower
NB.PathFollowerClass = PathFollower

function NB.PathFollower()
	local o = setmetatable( {}, PathFollower )
	o.m_path = Path( "Follow" )
	o.m_path:SetMinLookAheadDistance( 50 )
	o.m_path:SetGoalTolerance( 25 )
	o.m_segments = nil
	o.m_computeTime = -1
	o.m_wasValid = false
	return o
end

function PathFollower:GetPath() return self.m_path end

-- Optional cost function( area, fromArea, ladder, elevator, length ) -> cost (or -1 to disallow)
function PathFollower:SetCostFunction( fn ) self.m_costFn = fn end

function PathFollower:SetGoalTolerance( t ) self.m_path:SetGoalTolerance( t ) end
function PathFollower:SetMinLookAheadDistance( d ) self.m_path:SetMinLookAheadDistance( d ) end

function PathFollower:Compute( me, goal, maxPathLength )
	local ok
	if self.m_costFn then
		ok = self.m_path:Compute( me, goal, self.m_costFn )
	else
		ok = self.m_path:Compute( me, goal )
	end

	self.m_segments = nil
	self.m_computeTime = CurTime()
	self.m_wasValid = self.m_path:IsValid()

	if ok and maxPathLength and maxPathLength > 0 and self.m_path:GetLength() > maxPathLength then
		self.m_path:Invalidate()
		self.m_wasValid = false
		return false
	end

	return ok and self.m_path:IsValid()
end

-- Advance along the path. Fires OnMoveToSuccess when the goal is reached.
function PathFollower:Update( me )
	local path = self.m_path
	if not path:IsValid() then return end

	local mover = me:GetLocomotionInterface()
	if mover and ( mover.m_climb or mover.m_ladder ) then return end

	-- ladders are ours - the engine would mount and never get off
	if mover and mover.LadderUpdate and mover:LadderUpdate( self, path:GetCurrentGoal() ) then
		if nb_path_draw:GetBool() then path:Draw() end
		return
	end

	if PlannedClimb( self, mover ) then return end

	path:Update( me )

	if nb_path_draw:GetBool() then path:Draw() end

	if self.m_wasValid and not path:IsValid() then
		self.m_wasValid = false
		me:NB_Event( "OnMoveToSuccess", self )
		return
	end

	if mover and mover.CheckClimb then mover:CheckClimb( self ) end
end

function PathFollower:IsValid() return self.m_path:IsValid() end

-- Called by the locomotor after using a ladder: the engine path cursor can't tell we got past it
function PathFollower:OnLadderFinished( me )
	if not self.m_path:IsValid() then return end
	if CurTime() < ( self.m_ladderRepathTime or 0 ) then return end
	self.m_ladderRepathTime = CurTime() + 0.5

	if not self:Compute( me, self.m_path:GetEnd() ) then
		me:NB_Event( "OnMoveToFailure", self, "FAIL_NO_PATH_EXISTS" )
	end
end

function PathFollower:Invalidate()
	self.m_path:Invalidate()
	self.m_wasValid = false
	self.m_segments = nil
end

function PathFollower:GetAge() return self.m_path:IsValid() and self.m_path:GetAge() or 99999 end
function PathFollower:GetLength() return self.m_path:GetLength() end
function PathFollower:GetEndPosition() return self.m_path:GetEnd() end
function PathFollower:GetStartPosition() return self.m_path:GetStart() end
function PathFollower:GetCurrentGoal() return self.m_path:GetCurrentGoal() end
function PathFollower:GetCursorData() return self.m_path:GetCursorData() end
function PathFollower:GetCursorPosition() return self.m_path:GetCursorPosition() end
function PathFollower:GetPositionOnPath( dist ) return self.m_path:GetPositionOnPath( dist ) end
function PathFollower:GetClosestPosition( pos ) return self.m_path:GetClosestPosition( pos ) end
function PathFollower:MoveCursorToClosestPosition( pos ) self.m_path:MoveCursorToClosestPosition( pos ) end
function PathFollower:Draw() self.m_path:Draw() end

-- All path segments (cached until the path is recomputed)
function PathFollower:GetSegments()
	if not self.m_path:IsValid() then return {} end
	if not self.m_segments then
		self.m_segments = self.m_path:GetAllSegments() or {}
	end
	return self.m_segments
end

-- Index of the segment the cursor is currently on (call MoveCursorToClosestPosition first)
function PathFollower:GetCursorSegmentIndex()
	local segs = self:GetSegments()
	local cursor = self.m_path:GetCursorPosition()
	for i = 1, #segs do
		local s = segs[ i ]
		if ( s.distanceFromStart or 0 ) + ( s.length or 0 ) >= cursor then
			return math.max( i - 1, 1 )
		end
	end
	return #segs
end

--------------------------------------------------------------------------------------------------------------
-- ChasePath: follow a moving subject, repathing as it moves
--------------------------------------------------------------------------------------------------------------
local ChasePath = setmetatable( {}, { __index = PathFollower } )
ChasePath.__index = ChasePath
NB.ChasePathClass = ChasePath

local nb_chase_lead_time = CreateConVar( "nb_chase_lead_time", "2", FCVAR_CHEAT )
local z_max_path_length = CreateConVar( "z_max_path_length", "5000", FCVAR_CHEAT )

-- GMod's (SDK2013) IsAtGoal only skips a goal we've passed if the next node is also reachable
-- (L4D's accepts either), and Approach() stops exactly on the goal. With no proximity tolerance a
-- goal next to a railing or drop-down could never be reached - the bot parked on it, twitching.
local CHASE_GOAL_TOLERANCE = 25

local function ReachedEnd( me, endPos, subject )
	local feet = me:GetPos()
	local tol = CHASE_GOAL_TOLERANCE + 1
	if endPos and ( endPos - feet ):Length2D() <= tol then return true end
	return ( subject:GetPos() - feet ):Length2D() <= tol
end

function NB.ChasePath()
	local o = setmetatable( {}, ChasePath )
	o.m_path = Path( "Chase" )
	o.m_path:SetMinLookAheadDistance( 50 )
	o.m_path:SetGoalTolerance( CHASE_GOAL_TOLERANCE )
	o.m_segments = nil
	o.m_computeTime = -1
	o.m_wasValid = false
	o.m_failTimer = NB.CountdownTimer()
	return o
end

-- Chase the subject. Repathing is throttled by the engine ChasePath.
function ChasePath:Update( me, subject )
	if not IsValid( subject ) then return end

	local mover = me:GetLocomotionInterface()
	if mover and ( mover.m_climb or mover.m_ladder ) then return end

	-- ladders are ours - the engine would mount and never get off
	if self.m_path:IsValid() and mover and mover.LadderUpdate and mover:LadderUpdate( self, self.m_path:GetCurrentGoal() ) then
		if nb_path_draw:GetBool() then self.m_path:Draw() end
		return
	end

	if PlannedClimb( self, mover ) then return end

	if not self.m_failTimer:IsElapsed() then
		-- recently failed to find a path - don't hammer the pathfinder
		return
	end

	local path = self.m_path
	local hadPath = path:IsValid()
	local before = hadPath and path:GetAge() or -1
	local oldEnd = hadPath and path:GetEnd() or nil

	self:Chase( me, subject )

	if not path:IsValid() and hadPath and ReachedEnd( me, oldEnd, subject ) then
		-- caught up with the end of the path - not a failure, keep chasing from here
		me:NB_Event( "OnMoveToSuccess", self )
		self:Chase( me, subject )
		if not path:IsValid() then return end
		before = -1
	end

	if not path:IsValid() then
		if self.m_wasValid then
			me:NB_Event( "OnMoveToFailure", self, "FAIL_NO_PATH_EXISTS" )
		end
		self.m_wasValid = false
		self.m_failTimer:Start( 0.5 )
		return
	end

	local age = path:GetAge()
	if before < 0 or age < before then
		-- repathed
		self.m_segments = nil
		self.m_computeTime = CurTime()
	end
	self.m_wasValid = true

	if path:GetLength() > z_max_path_length:GetFloat() then
		self:Invalidate()
		self.m_failTimer:Start( 1 )
		return
	end

	if nb_path_draw:GetBool() then path:Draw() end

	if mover and mover.CheckClimb then mover:CheckClimb( self ) end
end

function ChasePath:Chase( me, subject )
	if self.m_costFn then
		self.m_path:Chase( me, subject, self.m_costFn )
	else
		self.m_path:Chase( me, subject )
	end
end

-- Called by the locomotor after using a ladder
function ChasePath:OnLadderFinished( me )
	-- Chase recomputes an invalid path right away
	self:Invalidate()
end

-- Predict where the subject will be (used by actions that lead their target)
function ChasePath:PredictSubjectPosition( me, subject )
	local lead = nb_chase_lead_time:GetFloat()
	local subjectPos = subject:GetPos()
	local to = subjectPos - me:GetPos()
	local range = to:Length2D()

	local mover = me:GetLocomotionInterface()
	local runSpeed = mover and mover:GetRunSpeed() or 250
	local leadTime = math.min( lead, range / ( runSpeed + 0.001 ) )

	local vel = subject:GetVelocity()
	vel.z = 0

	return subjectPos + vel * leadTime
end
