include( "shared.lua" )

ENT.RenderGroup = RENDERGROUP_OPAQUE

function ENT:Initialize()
	-- client movement prediction needs the same ShouldCollide rules as the server (terrorplayercollision.lua)
	self:SetCustomCollisionCheck( true )
end

function ENT:Draw()
	-- The Infected models have no $illumposition, so the engine samples lighting at the origin (the
	-- feet, on / inside the floor), which gives flat, washed out lighting. Sample at the body instead,
	-- like ragdolls do (their lighting comes from the pelvis).
	render.SetLightingOrigin( self:WorldSpaceCenter() )
	self:DrawModel()
end
