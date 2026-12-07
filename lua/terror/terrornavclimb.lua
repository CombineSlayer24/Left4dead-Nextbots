Terror = Terror or {}

local z_nav_climb_links = CreateConVar( "z_nav_climb_links", "1", FCVAR_ARCHIVE, "Add nav links up climbable ledges once per map so infected can plan climb shortcuts" )

local Body = Terror.ZombieBot.Body
local Loco = Terror.ZombieBot.Locomotion

local HULL_HALF = Body.GetHullWidth() / 2
local CROUCH = Body.GetCrouchHullHeight()
local STEP = Loco.GetStepHeight()
local MAX_CLIMB = 168
local MAX_GAP = 50
local MIN_OVERLAP = 16
local CELL = 256
local BUDGET = 0.003

local MASK = MASK_NPCSOLID

-- Only static geometry decides whether a ledge is climbable; ignore anything that moves around
local function StaticFilter( e )
	if e:IsWorld() then return true end
	return not ( e:IsPlayer() or e:IsNPC() or e:IsNextBot() or e:GetMoveType() == MOVETYPE_VPHYSICS )
end

local function Hull( from, to, mins, maxs )
	return util.TraceHull( { start = from, endpos = to, mins = mins, maxs = maxs, mask = MASK, filter = StaticFilter } )
end

local COLUMN_MIN, COLUMN_MAX = Vector( -HULL_HALF, -HULL_HALF, STEP + 0.1 ), Vector( HULL_HALF, HULL_HALF, CROUCH + 0.1 )
local FOOT_MIN, FIT_MAX = Vector( -HULL_HALF, -HULL_HALF, 0 ), Vector( HULL_HALF, HULL_HALF, CROUCH )

local function CanClimb( start, landing, dir )
	local height = landing.z - start.z

	local column = Hull( start, start + Vector( 0, 0, height ), COLUMN_MIN, COLUMN_MAX )
	if column.StartSolid or column.Fraction < 1 then return false end

	local reach = ( landing - start ):Length2D()
	local face = Hull( start, start + dir * reach, Vector( -1, -1, STEP + 0.1 ), Vector( 1, 1, math.max( height - 1, STEP + 0.2 ) ) )
	if not face.Hit or face.StartSolid then return false end

	local over = Vector( start.x, start.y, landing.z + 2 )
	local top = Hull( over, Vector( landing.x, landing.y, over.z ), FOOT_MIN, FIT_MAX )
	if top.Hit or top.StartSolid then return false end

	local fit = landing + Vector( 0, 0, 1 )
	local tr = Hull( fit, fit, FOOT_MIN, FIT_MAX )
	return not tr.Hit and not tr.StartSolid
end

local function Extent( area )
	local e = area:GetExtentInfo()
	return e.lo, e.hi
end

local function SharedEdge( aLo, aHi, bLo, bHi )
	local overlapX = math.min( aHi.x, bHi.x ) - math.max( aLo.x, bLo.x )
	local overlapY = math.min( aHi.y, bHi.y ) - math.max( aLo.y, bLo.y )

	if overlapY >= MIN_OVERLAP then
		local midY = ( math.max( aLo.y, bLo.y ) + math.min( aHi.y, bHi.y ) ) / 2
		local east, west = bLo.x - aHi.x, aLo.x - bHi.x
		if east >= -1 and east <= MAX_GAP then return Vector( 1, 0, 0 ), aHi.x, bLo.x, midY, true end
		if west >= -1 and west <= MAX_GAP then return Vector( -1, 0, 0 ), aLo.x, bHi.x, midY, true end
	elseif overlapX >= MIN_OVERLAP then
		local midX = ( math.max( aLo.x, bLo.x ) + math.min( aHi.x, bHi.x ) ) / 2
		local north, south = bLo.y - aHi.y, aLo.y - bHi.y
		if north >= -1 and north <= MAX_GAP then return Vector( 0, 1, 0 ), aHi.y, bLo.y, midX, false end
		if south >= -1 and south <= MAX_GAP then return Vector( 0, -1, 0 ), aLo.y, bHi.y, midX, false end
	end
end

local function SkipArea( area )
	return area:HasAttributes( NAV_MESH_STAIRS ) or area:IsUnderwater()
end

-- Try to link 'from' up to 'to'. Returns the two link points when it added one.
local function TryLink( from, to, aLo, aHi, bLo, bHi )
	if to:GetCenter().z - from:GetCenter().z > MAX_CLIMB + 64 then return end
	if from:IsConnected( to ) or SkipArea( to ) then return end

	local dir, fromEdge, toEdge, mid, alongX = SharedEdge( aLo, aHi, bLo, bHi )
	if not dir then return end

	local sign = alongX and dir.x or dir.y
	local landing2D = toEdge + sign * ( HULL_HALF + 1 )
	local landingPos = alongX and Vector( landing2D, mid, 0 ) or Vector( mid, landing2D, 0 )
	local landing = to:GetClosestPointOnArea( landingPos )

	-- back away from the wall a little
	for _, back in ipairs( { HULL_HALF + 1, HULL_HALF + 8 } ) do
		local start2D = fromEdge - sign * back
		local startPos = alongX and Vector( start2D, mid, 0 ) or Vector( mid, start2D, 0 )
		local start = from:GetClosestPointOnArea( startPos )
		local height = landing.z - start.z

		if height <= STEP or height > MAX_CLIMB then return end

		if CanClimb( start, landing, dir ) then
			from:ConnectTo( to )
			return start, landing
		end
	end
end

local added = {}

local function Build()
	local areas = Terror.GetAllNavAreas()
	local grid = {}

	local function Key( x, y ) return x .. ":" .. y end

	for _, area in ipairs( areas ) do
		local lo, hi = Extent( area )
		for cx = math.floor( lo.x / CELL ), math.floor( hi.x / CELL ) do
			for cy = math.floor( lo.y / CELL ), math.floor( hi.y / CELL ) do
				local k = Key( cx, cy )
				local cell = grid[ k ]
				if not cell then cell = {} grid[ k ] = cell end
				cell[ #cell + 1 ] = area
			end
		end
	end

	coroutine.yield()

	local deadline = SysTime() + BUDGET
	local count = 0

	for _, from in ipairs( areas ) do
		if from:IsValid() and not SkipArea( from ) and not from:HasAttributes( NAV_MESH_NO_JUMP ) then
			local aLo, aHi = Extent( from )
			local seen = {}

			for cx = math.floor( ( aLo.x - MAX_GAP ) / CELL ), math.floor( ( aHi.x + MAX_GAP ) / CELL ) do
				for cy = math.floor( ( aLo.y - MAX_GAP ) / CELL ), math.floor( ( aHi.y + MAX_GAP ) / CELL ) do
					for _, to in ipairs( grid[ Key( cx, cy ) ] or {} ) do
						if to ~= from and not seen[ to ] and to:IsValid() then
							seen[ to ] = true

							local bLo, bHi = Extent( to )
							-- quick reject: has to be somewhere above us, but not out of reach
							if bHi.z - aLo.z > STEP and bLo.z - aHi.z <= MAX_CLIMB then
								local a, b = TryLink( from, to, aLo, aHi, bLo, bHi )
								if a then
									count = count + 1
									added[ #added + 1 ] = { a, b }
								end
							end
						end
					end
				end
			end
		end

		if SysTime() > deadline then
			coroutine.yield()
			deadline = SysTime() + BUDGET
		end
	end

	return count, #areas
end

local function Start( force )
	if not force and Terror.NavClimbLinksMap == game.GetMap() then return end
	if not z_nav_climb_links:GetBool() or not navmesh.IsLoaded() then return end

	Terror.NavClimbLinksMap = game.GetMap()

	local began = SysTime()
	local co = coroutine.create( Build )

	hook.Add( "Think", "Terror_NavClimbLinks", function()
		local ok, count, total = coroutine.resume( co )

		if not ok then
			hook.Remove( "Think", "Terror_NavClimbLinks" )
			ErrorNoHalt( "[L4D Infected NextBot] climb link pass failed: " .. tostring( count ) .. "\n" )
			return
		end

		if coroutine.status( co ) == "dead" then
			hook.Remove( "Think", "Terror_NavClimbLinks" )
			MsgC( Color( 120, 200, 120 ), string.format( "[L4D Infected NextBot] added %d climb links across %d nav areas (%.1fs)\n", count, total, SysTime() - began ) )
		end
	end )
end

-- The nav mesh is loaded by the time entities are; the area cache resets on InitPostEntity too
hook.Add( "InitPostEntity", "Terror_NavClimbLinks", function() timer.Simple( 1, function() Start() end ) end )

-- Loaded after the map started (lua refresh, late install)
if navmesh.IsLoaded() then timer.Simple( 1, function() Start() end ) end

concommand.Add( "z_nav_climb_links_rebuild", function( ply )
	if IsValid( ply ) and not ply:IsSuperAdmin() then return end
	Start( true )
end, nil, "Look for climbable ledges again and link any new ones (existing links are kept)" )

concommand.Add( "z_nav_climb_links_draw", function( ply )
	if IsValid( ply ) and not ply:IsSuperAdmin() then return end
	for _, l in ipairs( added ) do
		debugoverlay.Line( l[ 1 ], l[ 2 ], 30, Color( 255, 160, 0 ), true )
		debugoverlay.Cross( l[ 2 ], 6, 30, Color( 255, 160, 0 ), true )
	end
	print( #added .. " climb links drawn for 30s (needs developer 1)" )
end, nil, "Draw the climb links added to this map's nav mesh" )
