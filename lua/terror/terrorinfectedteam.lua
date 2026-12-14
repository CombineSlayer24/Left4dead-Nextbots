-- terrorinfectedteam.lua (shared)
-- Infected team roster (TEAM_ZOMBIE membership + zombie class) for the infected HUD and vision.
-- Sent with a net message instead of per-player NW2 vars: NW2 vars on FakeClients that reuse a kicked bot's
-- slot (Tank takeover -> z_spawn) don't reliably reach clients.
Terror = Terror or {}
Terror.InfectedTeam = Terror.InfectedTeam or {}
local Team = Terror.InfectedTeam

local NET = "TerrorInfectedTeam"
local RESYNC_INTERVAL = 1

-- [ entindex ] = { class = string, maxHealth = number }
Team.roster = Team.roster or {}

function Team.Get( ply )
	if not IsValid( ply ) or not ply:IsPlayer() then return nil end
	return Team.roster[ ply:EntIndex() ]
end

function Team.IsMember( ply )
	return Team.Get( ply ) ~= nil
end

function Team.GetClass( ply )
	local e = Team.Get( ply )
	return e and e.class or nil
end

if SERVER then
	util.AddNetworkString( NET )

	local dirty = false

	function Team.Set( ply, class )
		if not IsValid( ply ) then return end
		Team.roster[ ply:EntIndex() ] = { class = class or "", maxHealth = ply:GetMaxHealth(), ply = ply }
		dirty = true
	end

	function Team.Remove( ply )
		if not IsValid( ply ) then return end
		local idx = ply:EntIndex()
		if Team.roster[ idx ] then
			Team.roster[ idx ] = nil
			dirty = true
		end
	end

	local function Send( target )
		net.Start( NET )
		local n = 0
		for _ in pairs( Team.roster ) do n = n + 1 end
		net.WriteUInt( n, 8 )
		for idx, e in pairs( Team.roster ) do
			net.WriteUInt( idx, 16 )
			net.WriteString( e.class )
			net.WriteUInt( math.Clamp( math.floor( e.maxHealth ), 0, 0xFFFFFF ), 24 )
		end
		if target then net.Send( target ) else net.Broadcast() end
	end

	local nextResync = 0
	hook.Add( "Think", "Terror.InfectedTeam", function()
		for idx, e in pairs( Team.roster ) do
			if not IsValid( e.ply ) or e.ply:EntIndex() ~= idx then
				Team.roster[ idx ] = nil
				dirty = true
			elseif e.ply:GetMaxHealth() ~= e.maxHealth then
				e.maxHealth = e.ply:GetMaxHealth()
				dirty = true
			end
		end

		local now = RealTime()
		if not dirty and ( now < nextResync or next( Team.roster ) == nil ) then return end
		dirty = false
		nextResync = now + RESYNC_INTERVAL
		Send()
	end )

	hook.Add( "PlayerDisconnected", "Terror.InfectedTeam", Team.Remove )
	return
end

net.Receive( NET, function()
	local roster = {}
	for _ = 1, net.ReadUInt( 8 ) do
		local idx = net.ReadUInt( 16 )
		roster[ idx ] = { class = net.ReadString(), maxHealth = net.ReadUInt( 24 ) }
	end
	Team.roster = roster
end )

concommand.Add( "hud_zombieteam_debug", function()
	local lp = LocalPlayer()
	print( "[L4D HUD] local player: " .. tostring( lp ) )
	for _, ply in ipairs( player.GetAll() ) do
		local e = Team.Get( ply )
		print( string.format( "  [%d] %s bot=%s alive=%s local=%s roster=%s NW2 TerrorTank=%s hp=%d/%d",
			ply:EntIndex(), ply:Nick(), tostring( ply:IsBot() ), tostring( ply:Alive() ), tostring( ply == lp ),
			e and ( e.class .. " max " .. e.maxHealth ) or "-", tostring( ply:GetNW2Bool( "TerrorTank", false ) ),
			ply:Health(), ply:GetMaxHealth() ) )
	end
	local self = GetConVar( "hud_zombieteam_showself" )
	print( "  hud_zombieteam_showself = " .. ( self and self:GetString() or "?" ) )
end )
