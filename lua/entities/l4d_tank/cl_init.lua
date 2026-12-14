include( "shared.lua" )

ENT.RenderGroup = RENDERGROUP_OPAQUE

function ENT:Initialize()
	-- client movement prediction needs the same ShouldCollide rules as the server (terrorplayercollision.lua)
	self:SetCustomCollisionCheck( true )
end

function ENT:Draw()
	-- light the body, not the feet (the model has no $illumposition)
	render.SetLightingOrigin( self:WorldSpaceCenter() )
	self:DrawModel()
end
