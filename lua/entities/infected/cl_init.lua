include( "shared.lua" )

ENT.RenderGroup = RENDERGROUP_OPAQUE

function ENT:Draw()
	-- The Infected models have no $illumposition, so the engine samples lighting at the origin (the
	-- feet, on / inside the floor), which gives flat, washed out lighting. Sample at the body instead,
	-- like ragdolls do (their lighting comes from the pelvis).
	render.SetLightingOrigin( self:WorldSpaceCenter() )
	self:DrawModel()
end
