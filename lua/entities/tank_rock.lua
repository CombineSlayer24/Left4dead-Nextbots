-- tank_rock: the Tank's thrown rock (CTankRock, shared/terror/abilities/throw.cpp)
-- Flies under reduced gravity with its own hull sweep (no vphysics), hits anything within z_tank_rock_radius of
-- its path, passes through (and flattens) common infected, and can be shot down.
AddCSLuaFile()

ENT.Type = "anim"
ENT.Base = "base_anim"
ENT.PrintName = "Tank Rock"
ENT.Spawnable = false
ENT.AdminOnly = true

local MODEL = "models/props_debris/concrete_chunk01a.mdl"
local GIB_MODELS = {
	"models/props_debris/concrete_chunk05g.mdl", "models/props_debris/concrete_chunk04a.mdl",
	"models/props_debris/concrete_chunk03a.mdl", "models/props_debris/concrete_chunk02a.mdl",
}
local LIFETIME = 10
local START_RADIUS, END_RADIUS, GROW_TIME = 4, 16, 0.5
local ROCK_HEALTH = 50

function ENT:SetupDataTables()
	self:NetworkVar( "Bool", 0, "Released" )
end

if CLIENT then
	function ENT:Draw()
		self:DrawModel()
	end
	return
end

local sv_gravity = GetConVar( "sv_gravity" )

function ENT:Initialize()
	self:SetModel( MODEL )
	self:SetMoveType( MOVETYPE_NONE )
	self:SetSolid( SOLID_BBOX )
	self:SetCollisionBounds( Vector( -8, -8, -8 ), Vector( 8, 8, 8 ) )
	self:AddSolidFlags( FSOLID_NOT_STANDABLE )
	self:SetCollisionGroup( COLLISION_GROUP_DEBRIS_TRIGGER )
	self:SetHealth( ROCK_HEALTH )
	self.m_hitInfected = {}
end

function ENT:SetThrower( ent ) self.m_thrower = ent end
function ENT:GetThrower() return self.m_thrower end

local function Cv( name ) return Terror.Tank.cv[ name ] end

function ENT:Launch( pos, vel )
	self:SetPos( pos )
	self.m_vel = Vector( vel )
	self.m_launchTime = CurTime()
	self.m_lastThink = CurTime()
	self.m_angVel = Angle( 60, math.random( 2 ) == 1 and 120 or -120, 0 )
	self:SetReleased( true )
	self:SetCollisionGroup( COLLISION_GROUP_PROJECTILE )

	local loop = Terror.ResolveSoundName and Terror.ResolveSoundName( "HulkZombie.Throw.FlyLoop" ) or "HulkZombie.Throw.FlyLoop"
	if sound.GetProperties( loop ) then
		self.m_loopSound = loop
		self:EmitSound( loop )
	end

	if Terror.Tank.HasParticles then
		ParticleEffectAttach( "tank_rock_throw_rock", PATTACH_ABSORIGIN_FOLLOW, self, 0 )
	end

	self:NextThink( CurTime() )
end

function ENT:OnRemove()
	if self.m_loopSound then self:StopSound( self.m_loopSound ) end
end

-- Point to segment distance
local function DistToSegment( p, a, b )
	local ab = b - a
	local len2 = ab:LengthSqr()
	if len2 < 0.001 then return p:Distance( a ) end
	local t = math.Clamp( ( p - a ):Dot( ab ) / len2, 0, 1 )
	return p:Distance( a + ab * t )
end

function ENT:TraceFilter()
	local thrower = self.m_thrower
	return function( e )
		if e == self or e == thrower then return false end
		if Terror.IsInfected( e ) or Terror.Tank.IsTank( e ) then return false end
		return true
	end
end

function ENT:Think()
	if not self:GetReleased() or self.m_detonated then
		self:NextThink( CurTime() )
		return true
	end

	local now = CurTime()
	local dt = math.max( now - ( self.m_lastThink or now ), 0 )
	self.m_lastThink = now

	if now - self.m_launchTime > LIFETIME then
		self:Remove()
		return
	end

	if dt <= 0 then
		self:NextThink( now )
		return true
	end

	local pos = self:GetPos()
	local vel = self.m_vel
	vel.z = vel.z - sv_gravity:GetFloat() * Cv( "rock_gravity" ):GetFloat() * dt
	local newPos = pos + vel * dt

	if not util.IsInWorld( newPos ) then
		self:Remove()
		return
	end

	local r = Lerp( math.Clamp( ( now - self.m_launchTime ) / GROW_TIME, 0, 1 ), START_RADIUS, END_RADIUS )
	local hull = Vector( r, r, r )
	local tr = util.TraceHull( { start = pos, endpos = newPos, mins = -hull, maxs = hull, mask = MASK_SHOT_HULL, filter = self:TraceFilter() } )

	-- common infected don't stop the rock, but it flattens them
	for _, e in ipairs( ents.FindInSphere( ( pos + newPos ) * 0.5, END_RADIUS + pos:Distance( newPos ) * 0.5 ) ) do
		if Terror.IsInfected( e ) and not self.m_hitInfected[ e ] and e:Health() > 0 then
			self.m_hitInfected[ e ] = true
			self:DamageVictim( e, vel:GetNormalized() )
		end
	end

	if tr.Hit then
		self:Detonate( tr.HitPos, tr.Entity, vel )
		return
	end

	-- proximity check: survivors near the path get hit (CTankRock::ProximityThink)
	local radius = Cv( "rock_radius" ):GetFloat()
	local victim
	Terror.ForEachTarget( function( t )
		local center = t:WorldSpaceCenter()
		if DistToSegment( center, pos, newPos ) < radius then
			local los = util.TraceLine( { start = newPos, endpos = center, mask = MASK_SOLID_BRUSHONLY } )
			if not los.Hit then
				victim = t
				return false
			end
		end
	end )

	if victim then
		self:Detonate( victim:WorldSpaceCenter(), victim, vel )
		return
	end

	self:SetPos( newPos )
	local ang = self:GetAngles()
	local av = self.m_angVel
	self:SetAngles( Angle( ang.p + av.p * dt, ang.y + av.y * dt, ang.r + av.r * dt ) )

	self:NextThink( now )
	return true
end

function ENT:DamageVictim( victim, dir )
	local thrower = IsValid( self.m_thrower ) and self.m_thrower or self
	local info = DamageInfo()
	info:SetAttacker( thrower )
	info:SetInflictor( self )
	info:SetDamage( Terror.Tank.GetDamage( victim ) )
	info:SetDamageType( DMG_CLUB )
	info:SetDamagePosition( victim:WorldSpaceCenter() )
	info:SetDamageForce( dir * 40000 )
	victim:TakeDamageInfo( info )
end

function ENT:Detonate( pos, victim, vel )
	if self.m_detonated then return end
	self.m_detonated = true

	local dir = vel:GetNormalized()

	if IsValid( victim ) then
		if victim:GetClass() == "prop_door_rotating" and Terror.BreakPropDoor then
			Terror.BreakPropDoor( victim, IsValid( self.m_thrower ) and self.m_thrower or self, dir )
		else
			self:DamageVictim( victim, dir )
			if IsValid( victim ) then
				if victim:IsPlayer() and victim:Alive() then
					victim:SetGroundEntity( NULL )
					victim:SetVelocity( Vector( dir.x, dir.y, 0.4 ) * 400 )
				elseif victim:GetMoveType() == MOVETYPE_VPHYSICS then
					local phys = victim:GetPhysicsObject()
					if IsValid( phys ) then phys:ApplyForceCenter( dir * phys:GetMass() * 300 ) end
				end
			end
		end
	end

	-- everything else hears and feels it
	Terror.EmitSound( self, "HulkZombie.ThrownProjectileHit" )
	util.ScreenShake( pos, 50, 150, 1, 750 )
	Terror.Tank.Particle( "tank_rock_throw_impact", pos, angle_zero )

	if self.m_loopSound then
		self:StopSound( self.m_loopSound )
		self.m_loopSound = nil
	end

	-- gibs
	for i = 1, 4 do
		local mdl = GIB_MODELS[ i ]
		if util.IsValidModel( mdl ) then
			local gib = ents.Create( "prop_physics" )
			if IsValid( gib ) then
				gib:SetModel( mdl )
				gib:SetPos( pos + VectorRand() * 8 )
				gib:SetAngles( AngleRand() )
				gib:Spawn()
				gib:SetCollisionGroup( COLLISION_GROUP_DEBRIS )
				local phys = gib:GetPhysicsObject()
				if IsValid( phys ) then phys:SetVelocity( -dir * 100 + VectorRand() * 200 + Vector( 0, 0, 150 ) ) end
				SafeRemoveEntityDelayed( gib, 6 )
			end
		end
	end

	-- keep the entity around briefly so the impact sound isn't cut off
	self:SetReleased( false )
	self:SetNoDraw( true )
	self:SetNotSolid( true )
	self:StopParticles()
	SafeRemoveEntityDelayed( self, 2 )
end

-- shooting the rock breaks it apart harmlessly
function ENT:OnTakeDamage( dmginfo )
	if self.m_detonated or not self:GetReleased() then return 0 end
	local attacker = dmginfo:GetAttacker()
	if attacker == self.m_thrower or Terror.Tank.IsTank( attacker ) then return 0 end

	self:SetHealth( self:Health() - dmginfo:GetDamage() )
	if self:Health() <= 0 then
		self.m_detonated = true
		Terror.Tank.Particle( "tank_rock_throw_impact", self:GetPos(), angle_zero )
		Terror.EmitSound( self, "HulkZombie.ThrownProjectileHit" )
		if self.m_loopSound then self:StopSound( self.m_loopSound ) self.m_loopSound = nil end
		self:SetReleased( false )
		self:SetNoDraw( true )
		self:SetNotSolid( true )
		self:StopParticles()
		SafeRemoveEntityDelayed( self, 2 )
	end
	return dmginfo:GetDamage()
end
