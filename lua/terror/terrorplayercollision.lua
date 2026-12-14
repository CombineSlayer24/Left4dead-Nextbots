-- Player <-> Common Infected collision (shared: client movement prediction must agree with the server).
--
-- L4D2 decides this per collision group in Infected::ShouldCollide (COLLISION_GROUP_PLAYER_MOVEMENT).
-- GMod NextBots aren't predicted: the client sees a running infected ~100ms behind its server position
-- (about a hull width), so a player body-blocked by one keeps getting corrected by the server and is
-- stuck rubber-banding against it. Instead, player *movement* passes through infected and the infected
-- step out of the player (ZombieBotLocomotion:ResolvePlayerOverlap). Bullets, melee traces and the
-- infected's own movement still collide with players.

local z_player_collide = CreateConVar( "z_player_collide", "0", { FCVAR_ARCHIVE, FCVAR_REPLICATED },
	"1 = Common Infected block player movement (players can get stuck on them), 0 = players move through and the infected step aside" )

-- the NextBot Tank (l4d_tank) is unpredicted too, so it follows the same rules
local INFECTED_CLASSES = { infected = true, l4d_tank = true }

-- only flag the engine's player movement (between SetupMove and FinishMove, before weapons fire)
hook.Add( "SetupMove", "Terror.InfectedPlayerMove", function( ply )
	ply.m_terrorInMove = true
end )

hook.Add( "FinishMove", "Terror.InfectedPlayerMove", function( ply )
	ply.m_terrorInMove = nil
end )

local function PassesThrough( ply )
	return ply:IsPlayer() and ply.m_terrorInMove and not z_player_collide:GetBool()
end

hook.Add( "ShouldCollide", "Terror.InfectedCollide", function( a, b )
	if INFECTED_CLASSES[ a:GetClass() ] then
		-- infected (and the Tank) never block each other
		if INFECTED_CLASSES[ b:GetClass() ] then return false end
		if PassesThrough( b ) then return false end
	elseif INFECTED_CLASSES[ b:GetClass() ] and PassesThrough( a ) then
		return false
	end
end )