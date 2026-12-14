-- tankbot.lua (server)
-- The authentic Tank: a FakeClient player (L4D's ZombieBot is a CTerrorPlayer bot) running the Tank brain
-- (tankbrain.lua). Players can't use the engine's NextBot Path, so the bot does its own A* over the nav mesh
-- (with ladders) and steers with user commands. Spawned with "z_spawn tank".

Terror = Terror or {}
Terror.Tank = Terror.Tank or {}
local Tank = Terror.Tank

local tank_bot_debug = CreateConVar( "tank_bot_debug", "0", FCVAR_CHEAT, "Draw Tank bot paths" )

local REPATH_INTERVAL = 0.5
local REPATH_GOAL_MOVE = 64				-- repath early when the goal moved this far
local WAYPOINT_TOLERANCE = 24
local STEP_HEIGHT = 18
local MAX_STEP_UP = 58					-- highest ledge a jumping Tank gets onto without a ladder (or climbing)
local MAX_DROP = 400
local MAX_SEARCH = 3000					-- A* node expansion limit
local STUCK_SPEED = 20
local STUCK_JUMP_TIME = 0.6
local STUCK_TIME = 1.5
local CONTACT_INTERVAL = 0.5
local VIEW_TURN_RATE = 540				-- degrees per second
local HULL_WIDTH = 32
local STAND_HEIGHT = 72
local CLIMB_CHECK_INTERVAL = 0.1
local CLIMB_REACH = 96					-- start looking for the ledge this close to a climb waypoint
local CLIMB_STUCK_TIME = 0.3			-- or after being blocked this long
local CLIMB_COST = 2					-- path cost per unit climbed

-- Like TankLocomotion (and unlike a player in Versus), the AI Tank climbs ledges with its climb animations
local tank_bot_climb = CreateConVar( "tank_bot_climb", "1", FCVAR_ARCHIVE, "AI Tank bots climb up ledges like the infected (human Tanks only use ladders)" )

--------------------------------------------------------------------------------------------------------------
-- A* over nav areas
--------------------------------------------------------------------------------------------------------------
local function HeapPush( heap, node )
	heap[ #heap + 1 ] = node
	local i = #heap
	while i > 1 do
		local p = math.floor( i / 2 )
		if heap[ p ].f <= heap[ i ].f then break end
		heap[ p ], heap[ i ] = heap[ i ], heap[ p ]
		i = p
	end
end

local function HeapPop( heap )
	local top = heap[ 1 ]
	local last = table.remove( heap )
	if #heap > 0 then
		heap[ 1 ] = last
		local i, n = 1, #heap
		while true do
			local l, r, s = i * 2, i * 2 + 1, i
			if l <= n and heap[ l ].f < heap[ s ].f then s = l end
			if r <= n and heap[ r ].f < heap[ s ].f then s = r end
			if s == i then break end
			heap[ s ], heap[ i ] = heap[ i ], heap[ s ]
			i = s
		end
	end
	return top
end

-- Neighbours of 'area': { area, ladder, up, climb }. 'maxUp' is the highest ledge we can get onto.
local function Neighbors( area, maxUp, maxDrop )
	local out = {}
	for _, adj in ipairs( area:GetAdjacentAreas() ) do
		local dz = area:ComputeAdjacentConnectionHeightChange( adj )
		if dz <= maxUp and dz >= -maxDrop then
			out[ #out + 1 ] = { area = adj, climb = dz > STEP_HEIGHT and dz or nil }
		end
	end

	for _, ladder in ipairs( area:GetLadders() or {} ) do
		if IsValid( ladder ) then
			local bottom = ladder:GetBottomArea()
			if bottom == area then
				for _, top in ipairs( { ladder:GetTopForwardArea(), ladder:GetTopBehindArea(), ladder:GetTopLeftArea(), ladder:GetTopRightArea() } ) do
					if IsValid( top ) then out[ #out + 1 ] = { area = top, ladder = ladder, up = true } end
				end
			elseif IsValid( bottom ) then
				out[ #out + 1 ] = { area = bottom, ladder = ladder, up = false }
			end
		end
	end

	return out
end

-- 'maxUp': highest ledge the path may climb (default: what a jump reaches)
function Tank.ComputeNavPath( fromPos, goalPos, maxUp, maxDrop )
	maxUp = maxUp or MAX_STEP_UP
	maxDrop = maxDrop or MAX_DROP
	local start = navmesh.GetNearestNavArea( fromPos, false, 200, false, true )
	local goal = navmesh.GetNearestNavArea( goalPos, false, 400, false, true )
	if not ( IsValid( start ) and IsValid( goal ) ) then return nil end

	if start == goal then
		return { { pos = goalPos } }
	end

	local goalCenter = goal:GetCenter()
	local nodes = {}
	local heap = {}

	local first = { area = start, g = 0, f = start:GetCenter():Distance( goalCenter ) }
	nodes[ start:GetID() ] = first
	HeapPush( heap, first )

	local found
	local expanded = 0
	while #heap > 0 do
		local cur = HeapPop( heap )
		if not cur.closed then
			if cur.area == goal then found = cur break end
			cur.closed = true
			expanded = expanded + 1
			if expanded > MAX_SEARCH then break end

			local curCenter = cur.area:GetCenter()
			for _, n in ipairs( Neighbors( cur.area, maxUp, maxDrop ) ) do
				local a = n.area
				local id = a:GetID()
				local node = nodes[ id ]
				if not ( node and node.closed ) then
					local cost = curCenter:Distance( a:GetCenter() )
					if n.ladder then cost = cost + n.ladder:GetLength() * 2 end
					if n.climb then cost = cost + n.climb * CLIMB_COST end
					if a:IsUnderwater() then cost = cost * 2 end
					local g = cur.g + cost
					if not node or g < node.g then
						node = { area = a, g = g, f = g + a:GetCenter():Distance( goalCenter ), parent = cur, ladder = n.ladder, up = n.up, climb = n.climb }
						nodes[ id ] = node
						HeapPush( heap, node )
					end
				end
			end
		end
	end

	if not found then return nil end

	-- walk back, building waypoints at the area transitions
	local chain = {}
	local n = found
	while n do
		table.insert( chain, 1, n )
		n = n.parent
	end

	local points = {}
	local prevPos = fromPos
	for i = 2, #chain do
		local node = chain[ i ]
		if node.ladder then
			local L = node.ladder
			points[ #points + 1 ] = { pos = node.up and L:GetBottom() or L:GetTop(), ladder = L, up = node.up }
			prevPos = node.up and L:GetTop() or L:GetBottom()
			points[ #points + 1 ] = { pos = node.area:GetClosestPointOnArea( prevPos ) }
		else
			local entry = node.area:GetClosestPointOnArea( prevPos )
			local exit = chain[ i - 1 ].area:GetClosestPointOnArea( entry )
			if node.climb then
				-- up onto the next area: done once we're standing at its height
				local dir = node.area:GetCenter() - exit
				dir.z = 0
				points[ #points + 1 ] = { pos = entry, climb = true, dir = dir:GetNormalized() }
			else
				points[ #points + 1 ] = { pos = ( entry + exit ) * 0.5 }
			end
			prevPos = entry
		end
	end
	points[ #points + 1 ] = { pos = goalPos }

	return points
end

--------------------------------------------------------------------------------------------------------------
-- Bot state and actor interface
--------------------------------------------------------------------------------------------------------------
local function State( bot )
	local s = bot.m_tankBot
	if not s then
		s = { contacts = setmetatable( {}, { __mode = "k" } ) }
		bot.m_tankBot = s
	end
	return s
end

local BotMethods = {}

function BotMethods:NB_Event( name, ... )
	if self.m_brain then self.m_brain:ProcessEvent( name, ... ) end
end

function BotMethods:TankChase( subject )
	if not IsValid( subject ) then return false end
	local s = State( self )
	local goal = subject:GetPos()
	local now = CurTime()

	local needPath = not s.path or s.pathIndex > #s.path
		or ( now >= ( s.repathTime or 0 ) and ( not s.pathGoal or s.pathGoal:DistToSqr( goal ) > REPATH_GOAL_MOVE * REPATH_GOAL_MOVE ) )

	-- never repath halfway up a ladder or a ledge
	if needPath and s.path and ( self:GetMoveType() == MOVETYPE_LADDER or s.climb ) then needPath = false end

	if needPath and now >= ( s.repathTime or 0 ) then
		s.repathTime = now + REPATH_INTERVAL
		local maxUp = tank_bot_climb:GetBool() and math.max( MAX_STEP_UP, Tank.GetMaxClimbHeight( self ) + STEP_HEIGHT ) or MAX_STEP_UP
		s.path = Tank.ComputeNavPath( self:GetPos(), goal, maxUp )
		s.pathIndex = 1
		s.pathGoal = goal
		if not s.path then
			s.move = nil
			if s.hadPath then self:NB_Event( "OnMoveToFailure", nil, "FAIL_NO_PATH_EXISTS" ) end
			s.hadPath = false
			return false
		end
		s.hadPath = true
	end

	if not s.path then return false end

	-- the last waypoint follows the subject
	s.path[ #s.path ].pos = goal
	s.move = { path = true }
	return true
end

function BotMethods:TankApproach( pos )
	State( self ).move = { pos = pos }
end

function BotMethods:TankStop()
	State( self ).move = nil
end

function BotMethods:TankIsOnLadder() return self:GetMoveType() == MOVETYPE_LADDER or State( self ).onLadderSeg == true end
function BotMethods:TankIsClimbing() return self:GetMoveType() == MOVETYPE_LADDER or State( self ).climb ~= nil end
function BotMethods:TankIsStuck() return State( self ).stuck == true end
function BotMethods:TankInvalidatePath()
	local s = State( self )
	s.path = nil
	s.repathTime = 0
end
function BotMethods:TankClearStuck()
	local s = State( self )
	s.stuck = false
	s.slowSince = nil
end

local function InstallMethods( bot )
	for k, v in pairs( BotMethods ) do bot[ k ] = v end
end

local function RemoveMethods( bot )
	for k in pairs( BotMethods ) do bot[ k ] = nil end
	bot.m_brain = nil
	bot.m_tankBot = nil
end

--------------------------------------------------------------------------------------------------------------
-- Steering
--------------------------------------------------------------------------------------------------------------
-- Where we're heading this tick: returns target pos, plus the ladder waypoint if we're using one
local function CurrentWaypoint( bot, s )
	local mv = s.move
	if not mv then return nil end
	if mv.pos then return mv.pos end

	local path = s.path
	if not path then return nil end

	local pos = bot:GetPos()
	while s.pathIndex <= #path do
		local wp = path[ s.pathIndex ]
		if wp.ladder then
			local L = wp.ladder
			if not IsValid( L ) then
				s.pathIndex = s.pathIndex + 1
			else
				local done
				if wp.up then
					done = pos.z >= L:GetTop().z - 8
				else
					done = pos.z <= L:GetBottom().z + 12 and ( bot:IsOnGround() or bot:GetMoveType() ~= MOVETYPE_LADDER )
				end
				if done then
					s.pathIndex = s.pathIndex + 1
					s.onLadderSeg = false
				else
					s.onLadderSeg = true
					return wp.pos, wp
				end
			end
		elseif wp.climb then
			if s.climb then return wp.pos, wp end
			if bot:IsOnGround() and pos.z >= wp.pos.z - STEP_HEIGHT and s.pathIndex < #path then
				s.pathIndex = s.pathIndex + 1
			else
				return wp.pos, wp
			end
		else
			local d = wp.pos - pos
			local close = d:Length2DSqr() < WAYPOINT_TOLERANCE * WAYPOINT_TOLERANCE and math.abs( d.z ) < 72
			if close and s.pathIndex < #path then
				s.pathIndex = s.pathIndex + 1
			else
				return wp.pos, nil
			end
		end
	end

	return nil
end

local function ApproachAngles( cur, desired, step )
	return Angle( math.ApproachAngle( cur.p, desired.p, step ), math.ApproachAngle( cur.y, desired.y, step ), 0 )
end

--------------------------------------------------------------------------------------------------------------
-- Ledge climbing (TankLocomotion::ClimbUpToLedge). Player movement can't climb, so the climb sequence is
-- played as a networked main sequence and the Move hook carries us along its root motion onto the ledge
-- (no collision, like the MOVETYPE_CUSTOM climb in L4D).
--------------------------------------------------------------------------------------------------------------
local function SmoothStep( t )
	t = math.Clamp( t, 0, 1 )
	return t * t * ( 3 - 2 * t )
end

local function HullClear( bot, pos )
	local tr = util.TraceHull( { start = pos, endpos = pos, mins = Vector( -HULL_WIDTH / 2, -HULL_WIDTH / 2, 0 ), maxs = Vector( HULL_WIDTH / 2, HULL_WIDTH / 2, STAND_HEIGHT ), mask = MASK_PLAYERSOLID, filter = bot } )
	return not tr.StartSolid
end

-- Look for a ledge ahead and start climbing it. Returns "climb", "jump" (too low to climb), or nil.
local function TryClimb( bot, s, dir )
	local ZB = Terror.ZombieBot
	if not ( ZB and ZB.FindClimbLedge ) or not tank_bot_climb:GetBool() then return nil end
	if bot.m_tankThrow or bot.m_tankDying or Tank.IsFrozen( bot ) or Tank.GetMainSequence( bot ) then return nil end
	if not bot:IsOnGround() or bot:GetMoveType() ~= MOVETYPE_WALK then return nil end

	local now = CurTime()
	if now < ( s.nextClimbCheck or 0 ) then return nil end
	s.nextClimbCheck = now + CLIMB_CHECK_INTERVAL

	dir = Vector( dir.x, dir.y, 0 )
	if dir:Length2DSqr() < 0.01 then return nil end
	dir:Normalize()

	local feet = bot:GetPos()
	local maxClimb = Tank.GetMaxClimbHeight( bot ) + STEP_HEIGHT
	local landing = ZB.FindClimbLedge( bot, feet, dir, HULL_WIDTH, STEP_HEIGHT, STAND_HEIGHT, maxClimb, MASK_PLAYERSOLID )
	if not landing then return nil end

	local height = landing.z - feet.z
	if height < Tank.LOW_LEDGE_MIN_HEIGHT then return "jump" end

	local climb = Tank.SelectClimb( bot, height )
	if not climb then return "jump" end

	local normal = ZB.FindClimbFace( bot, feet, dir, HULL_WIDTH, STEP_HEIGHT, height, MASK_PLAYERSOLID )
	if not normal then return nil end

	local yaw = ( -normal ):Angle().y
	local ok, total = bot:GetSequenceMovement( climb.seq, 0, 1 )
	local duration = Tank.PlayMainSequence( bot, climb.seq )

	s.climb = {
		seq = climb.seq,
		start = feet,
		goal = Vector( landing ),
		totalZ = ( ok and total ) and total.z or 0,
		totalXY = ( ok and total ) and total:Length2D() or 0,
		startTime = now,
		duration = duration,
	}
	s.view = Angle( 0, yaw, 0 )
	bot:SetEyeAngles( s.view )
	s.moveDir = nil
	s.jump = false
	s.slowSince = nil
	if s.stuck then
		s.stuck = false
		bot:NB_Event( "OnUnStuck" )
	end

	Terror.EmitSound( bot, "HulkZombie.StartLedgeClimb" )
	return "climb"
end

-- Where the climb has carried us by now: the animation's root motion shapes the path, scaled to land on the ledge
local function ClimbPosition( bot, c, now )
	local cycle = math.Clamp( ( now - c.startTime ) / c.duration, 0, 1 )

	local d
	if cycle > 0 then
		local ok, delta = bot:GetSequenceMovement( c.seq, 0, cycle )
		if ok then d = delta end
	end

	local fz = ( d and math.abs( c.totalZ ) > 1 ) and d.z / c.totalZ or SmoothStep( cycle / 0.6 )
	local fxy = ( d and c.totalXY > 1 ) and d:Length2D() / c.totalXY or SmoothStep( ( cycle - 0.4 ) / 0.6 )
	fz = math.Clamp( fz, 0, 1 )
	fxy = math.Clamp( fxy, 0, 1 )

	local s, g = c.start, c.goal
	return Vector( s.x + ( g.x - s.x ) * fxy, s.y + ( g.y - s.y ) * fxy, s.z + ( g.z - s.z ) * fz ), cycle >= 1
end

-- Done (or interrupted): put us somewhere we aren't stuck in the world
local function FinishClimb( bot, s, pos, reachedTop )
	local c = s.climb
	s.climb = nil
	s.nextClimbCheck = CurTime() + 0.5
	if not c then return pos end

	if reachedTop or not HullClear( bot, pos ) then
		local up = Vector( 0, 0, STEP_HEIGHT )
		local tr = util.TraceHull( { start = c.goal + up, endpos = c.goal - up, mins = Vector( -HULL_WIDTH / 2, -HULL_WIDTH / 2, 0 ), maxs = Vector( HULL_WIDTH / 2, HULL_WIDTH / 2, STAND_HEIGHT ), mask = MASK_PLAYERSOLID, filter = bot } )
		if tr.Hit and not tr.StartSolid then
			pos = tr.HitPos
		elseif HullClear( bot, c.goal ) then
			pos = c.goal
		else
			pos = c.start
		end
	end

	if bot:GetNW2Int( "TankSeq", -1 ) == c.seq then Tank.StopMainActivity( bot ) end
	return pos
end

local function UpdateSteering( bot, s, interval )
	local pos = bot:GetPos()

	-- the climb moves us (Move hook) - just keep facing the ledge
	if s.climb then
		s.moveDir = nil
		s.jump = false
		s.slowSince = nil
		bot:SetEyeAngles( s.view )
		return
	end

	local target, wp = CurrentWaypoint( bot, s )
	local ladderWp = wp and wp.ladder and wp or nil

	local wantView
	local moveDir
	local jump = false

	if target then
		moveDir = target - pos
		moveDir.z = 0

		if ladderWp then
			local normal = ladderWp.ladder:GetNormal()
			local onLadder = bot:GetMoveType() == MOVETYPE_LADDER
			if ladderWp.up then
				-- walk into the ladder from the front, looking up
				if onLadder or moveDir:Length2DSqr() < 40 * 40 then
					wantView = Angle( -60, ( -normal ):Angle().y, 0 )
					moveDir = -normal
				end
			else
				-- walk off the top towards the ladder, looking down
				if onLadder or moveDir:Length2DSqr() < 40 * 40 then
					wantView = Angle( 70, normal:Angle().y, 0 )
					moveDir = normal
				end
			end
		else
			local close = moveDir:Length2DSqr() < CLIMB_REACH * CLIMB_REACH
			if wp and wp.climb and close and target.z - pos.z > STEP_HEIGHT then
				-- planned climb: up onto the next area
				local dir = moveDir:Length2DSqr() > 8 * 8 and moveDir or wp.dir
				local result = TryClimb( bot, s, dir )
				if result == "climb" then return end
				if result == "jump" then jump = true end
				if moveDir:Length2DSqr() < 8 * 8 then moveDir = Vector( wp.dir ) end
			end
			if not jump and bot:IsOnGround() and target.z - pos.z > 20 and moveDir:Length2DSqr() < 80 * 80 then
				jump = true
			end
		end
	end

	-- look where the brain wants, otherwise where we're going
	if not wantView then
		local lookPos = Tank.GetLookPos( bot )
		if lookPos then
			wantView = ( lookPos - bot:GetShootPos() ):Angle()
		elseif moveDir and not moveDir:IsZero() then
			wantView = Angle( 0, moveDir:Angle().y, 0 )
		else
			wantView = Angle( 0, bot:EyeAngles().y, 0 )
		end
	end

	local view = ApproachAngles( s.view or bot:EyeAngles(), wantView, VIEW_TURN_RATE * interval )
	if view.p > 89 then view.p = 89 elseif view.p < -89 then view.p = -89 end
	s.view = view
	bot:SetEyeAngles( view )

	-- stuck detection (ILocomotion::StuckMonitor)
	local now = CurTime()
	local wantsToMove = moveDir and moveDir:Length2DSqr() > 4 and not Tank.IsFrozen( bot )
	if wantsToMove and bot:GetVelocity():Length2D() < STUCK_SPEED then
		s.slowSince = s.slowSince or now
		local slowFor = now - s.slowSince
		-- blocked: climb over whatever's in the way (PathFollower::Climb when the path ahead is obstructed)
		if slowFor > CLIMB_STUCK_TIME and not ladderWp then
			local result = TryClimb( bot, s, moveDir )
			if result == "climb" then return end
			if result == "jump" then jump = true end
		end
		if slowFor > STUCK_JUMP_TIME and bot:IsOnGround() then jump = true end
		if slowFor > STUCK_TIME and not s.stuck then
			s.stuck = true
			s.path = nil
			s.repathTime = 0
			bot:NB_Event( "OnStuck" )
		end
	else
		s.slowSince = nil
		if s.stuck and wantsToMove then
			s.stuck = false
			bot:NB_Event( "OnUnStuck" )
		end
	end

	s.moveDir = wantsToMove and moveDir or nil
	s.jump = jump

	if tank_bot_debug:GetBool() and s.path then
		local prev = pos
		for i = s.pathIndex, #s.path do
			local p = s.path[ i ].pos
			debugoverlay.Line( prev, p, 0.1, s.path[ i ].ladder and Color( 0, 255, 255 ) or Color( 255, 128, 0 ), true )
			prev = p
		end
	end
end

-- Bump detection: player movement can't report contacts like the NextBot locomotor does
local function UpdateContacts( bot, s )
	local mins, maxs = bot:WorldSpaceAABB()
	local pad = Vector( 6, 6, 2 )
	local now = CurTime()
	for _, ent in ipairs( ents.FindInBox( mins - pad, maxs + pad ) ) do
		if ent ~= bot and IsValid( ent ) and ent:GetSolid() ~= SOLID_NONE and not ent:IsWeapon()
			and ent:GetOwner() ~= bot and not Terror.IsInfected( ent ) and ent:GetClass() ~= "tank_rock" then
			if ( s.contacts[ ent ] or 0 ) <= now then
				s.contacts[ ent ] = now + CONTACT_INTERVAL
				bot:NB_Event( "OnContact", ent )
				if not IsValid( bot ) or not bot.m_brain then return end
			end
		end
	end
end

--------------------------------------------------------------------------------------------------------------
-- Hooks
--------------------------------------------------------------------------------------------------------------
local lastThink = CurTime()

hook.Add( "Think", "Terror.TankBot", function()
	local now = CurTime()
	local interval = math.max( now - lastThink, engine.TickInterval() )
	lastThink = now

	for _, bot in ipairs( player.GetBots() ) do
		if bot.m_brain and bot:Alive() and Tank.IsPlayerTank( bot ) then
			local s = State( bot )
			if bot.m_tankDying or bot.m_tankStasis then
				s.move = nil
				s.moveDir = nil
			else
				s.move = nil
				bot.m_brain:Update( bot, interval )
				if IsValid( bot ) and bot.m_brain then
					UpdateSteering( bot, s, interval )
					Tank.UpdateLookReply( bot )
					UpdateContacts( bot, s )
				end
			end
		end
	end
end )

hook.Add( "StartCommand", "Terror.TankBot", function( ply, cmd )
	if not ply:IsBot() or not ply.m_brain then return end
	local s = State( ply )

	cmd:ClearMovement()
	cmd:ClearButtons()
	if s.view then cmd:SetViewAngles( s.view ) end

	if not ply:Alive() or ply.m_tankDying or ply.m_tankStasis then return end

	local dir = s.moveDir
	if dir then
		local view = s.view or ply:EyeAngles()
		local speed = ply:GetRunSpeed()
		local diff = math.rad( math.AngleDifference( dir:Angle().y, view.y ) )
		cmd:SetForwardMove( math.cos( diff ) * speed )
		cmd:SetSideMove( -math.sin( diff ) * speed )
	end

	local buttons = 0
	if s.jump then buttons = bit.bor( buttons, IN_JUMP ) end
	if s.jump and not ply:IsOnGround() then buttons = bit.bor( buttons, IN_DUCK ) end
	cmd:SetButtons( buttons )
end )

hook.Add( "Move", "Terror.TankBot", function( ply, mv )
	local s = ply.m_tankBot
	local c = s and s.climb
	if not c then return end

	local pos, done
	if not ply:Alive() or ply:GetNW2Int( "TankSeq", -1 ) ~= c.seq then
		-- something else (death throes, a takeover) replaced the climb animation
		pos = FinishClimb( ply, s, mv:GetOrigin(), false )
	else
		pos, done = ClimbPosition( ply, c, CurTime() )
		if done then pos = FinishClimb( ply, s, pos, true ) end
	end

	mv:SetOrigin( pos )
	mv:SetVelocity( vector_origin )
	return true
end )

-- bots get their brain once they've become the Tank
hook.Add( "TerrorPlayerTankSpawned", "Terror.TankBot", function( ply )
	if not ( ply:IsBot() and ply.m_isTankBot ) then return end
	InstallMethods( ply )
	ply.m_tankBot = nil
	State( ply ).view = ply:EyeAngles()
	ply.m_brain = Tank.CreateBrain( ply )
end )

hook.Add( "PlayerDeath", "Terror.TankBot", function( ply )
	if ply.m_isTankBot then RemoveMethods( ply ) end
end )

--------------------------------------------------------------------------------------------------------------
-- Spawning
--------------------------------------------------------------------------------------------------------------
-- opts: health (start health), attack (attack right away)
function Tank.SpawnBot( pos, ang, opts )
	opts = opts or {}

	if game.SinglePlayer() then
		return nil, "FakeClient bots need a multiplayer game - spawn the Tank NPC (l4d_tank) from the spawn menu instead."
	end
	if player.GetCount() >= game.MaxPlayers() then
		return nil, "The server is full - no slot for a Tank bot."
	end
	if not Tank.SelectModel() then
		return nil, "No Tank model found - mount Left 4 Dead 2 content."
	end

	local bot = player.CreateNextBot( "Tank" )
	if not IsValid( bot ) then
		return nil, "Couldn't create a bot."
	end

	bot.m_isTankBot = true
	bot.m_tankPending = true
	bot.m_tankSpawnPos = pos
	bot.m_tankSpawnAng = ang
	bot.m_tankSpawnHealth = opts.health
	bot.m_tankAttackOnSpawn = opts.attack or nil
	bot.m_tankOfferTo = opts.offerTo
	bot:Spawn()

	return bot
end

--------------------------------------------------------------------------------------------------------------
-- Tank lottery (CDirector::UpdateTankLottery / CTerrorPlayer::TakeOverZombieBot): with z_tank_allow_human,
-- the bot is held in stasis for director_tank_lottery_selection_time, then the chosen player takes it over
--------------------------------------------------------------------------------------------------------------
local director_tank_lottery_selection_time = CreateConVar( "director_tank_lottery_selection_time", "4", FCVAR_CHEAT, "Time it takes for selection in the tank lottery" )

local function CanTakeOver( ply )
	return IsValid( ply ) and ply:IsPlayer() and not ply:IsBot() and Tank.cv.allow_human:GetBool() and not Tank.IsPlayerTank( ply ) and not ply.m_tankPending
end

function Tank.TakeOverBot( ply, bot )
	if not CanTakeOver( ply ) or not IsValid( bot ) or not bot:Alive() or bot.m_tankDying or not Tank.IsPlayerTank( bot ) then return false end

	ply.m_tankTakeOverFrom = bot
	ply.m_tankPending = true
	ply.m_tankSpawnPos = ( bot.m_tankBot and bot.m_tankBot.climb ) and bot.m_tankBot.climb.goal or bot:GetPos()
	ply.m_tankSpawnAng = Angle( 0, bot:EyeAngles().y, 0 )
	ply.m_tankSpawnHealth = bot:Health()
	ply.m_tankTakeOverBurning = bot:IsOnFire() or nil

	-- out of the way until the player has replaced it (removed in TerrorPlayerTankSpawned)
	bot.m_tankStasis = true
	bot:SetNotSolid( true )
	bot:SetNoDraw( true )
	bot:Extinguish()

	ply:Spawn()
	return true
end

hook.Add( "TerrorPlayerTankSpawned", "Terror.TankLottery", function( ply )
	local bot = ply.m_tankTakeOverFrom
	if not bot then return end
	ply.m_tankTakeOverFrom = nil
	if ply.m_tankTakeOverBurning then
		ply.m_tankTakeOverBurning = nil
		ply:Ignite( 9999 )
	end
	if not IsValid( bot ) then return end

	if Terror.Music and Terror.Music.ReplaceTank then Terror.Music.ReplaceTank( bot, ply ) end
	if bot.m_tankThrow and Tank.ThrowAbort then Tank.ThrowAbort( bot ) end
	bot.m_tankRegistered = nil
	bot:SetNW2Bool( "TerrorTank", false )
	Tank.OnRemoved( bot )
	bot:Kick( "Tank taken over by " .. ply:Nick() )
end )

hook.Add( "TerrorPlayerTankSpawned", "Terror.TankOffer", function( bot )
	local ply = bot.m_tankOfferTo
	bot.m_tankOfferTo = nil
	if not ( bot:IsBot() and bot.m_isTankBot ) or not CanTakeOver( ply ) then return end

	bot.m_tankStasis = true
	Tank.SetFrozen( bot, true )
	ply:ChatPrint( "[L4D Tank] You will become the Tank in " .. director_tank_lottery_selection_time:GetFloat() .. " seconds." )

	timer.Simple( director_tank_lottery_selection_time:GetFloat(), function()
		if not IsValid( bot ) then return end
		if not Tank.TakeOverBot( ply, bot ) and bot:Alive() and not bot.m_tankDying then
			-- ReleaseLotteryTank
			bot.m_tankStasis = nil
			Tank.SetFrozen( bot, false )
		end
	end )
end )

-- A spot on the nav mesh near where 'ply' is looking
local function FindSpawnSpot( ply )
	local tr = util.TraceLine( { start = ply:EyePos(), endpos = ply:EyePos() + ply:GetAimVector() * 4096, filter = ply, mask = MASK_PLAYERSOLID_BRUSHONLY } )
	local pos = tr.HitPos + tr.HitNormal * 16

	local area = navmesh.GetNearestNavArea( pos, false, 500, false, true )
	if IsValid( area ) then pos = area:GetClosestPointOnArea( pos ) + Vector( 0, 0, 2 ) end

	-- make sure the Tank's hull fits
	local hull = util.TraceHull( { start = pos + Vector( 0, 0, 32 ), endpos = pos, mins = Vector( -16, -16, 0 ), maxs = Vector( 16, 16, 72 ), mask = MASK_PLAYERSOLID } )
	if hull.StartSolid then return nil end
	return hull.HitPos
end

local SPAWNABLE = {
	tank = function( ply )
		local pos = FindSpawnSpot( ply )
		if not pos then return nil, "No room for a Tank there." end
		local ang = Angle( 0, ( ply:GetPos() - pos ):Angle().y, 0 )
		return Tank.SpawnBot( pos, ang, { offerTo = ply } )
	end,
}

concommand.Add( "z_spawn", function( ply, cmd, args )
	if IsValid( ply ) and not ply:IsAdmin() then
		ply:ChatPrint( "[L4D] z_spawn is admin only." )
		return
	end
	if not IsValid( ply ) then
		MsgN( "[L4D] z_spawn must be run by a player (it spawns where you look)." )
		return
	end

	local what = string.lower( args[ 1 ] or "" )
	local fn = SPAWNABLE[ what ]
	if not fn then
		ply:ChatPrint( "[L4D] Usage: z_spawn tank" )
		return
	end

	local ent, err = fn( ply )
	if not ent then ply:ChatPrint( "[L4D] z_spawn " .. what .. ": " .. tostring( err ) ) end
end, function( cmd, argStr )
	return { "z_spawn tank" }
end, "Spawn a special infected bot where you look (z_spawn tank)", FCVAR_CHEAT )
