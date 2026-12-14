-- CPipeBomb / CMolotov / CVomitJar (CBaseCSGrenade), their projectiles, CInferno, the vomit jar attractor
-- and CGrenadeLauncher_Projectile
local S = Terror.Survivor
local L = S.WeaponLib
local PREFIX = L.Prefix
local THROW_SPEED = 750
S.Throwables = S.Throwables or {}
S.LiveGrenades = S.LiveGrenades or {}
S.Hazards = S.Hazards or {}

S.AddParticles( "particles/weapon_fx.pcf", { "weapon_pipebomb_dirt", "weapon_pipebomb_water", "weapon_pipebomb_water_splash",
	"weapon_grenadelauncher_dirt", "weapon_grenadelauncher_water", "weapon_grenadelauncher_water_splash" } )

local function Snd( name ) return Terror.ResolveSoundName( name ) end

-- best weapon to hold after a throwable / item has been used up
function S.SelectBestWeapon( ply )
	local best, rank
	for _, weapon in ipairs( ply:GetWeapons() ) do
		local def = S.Firearms[ weapon:GetClass() ]
		local score = def and ( def.sidearm and 2 or 3 ) or ( weapon.L4DMelee and 2 ) or 0
		if weapon:GetClass() ~= "weapon_physgun" and weapon:GetClass() ~= "gmod_tool" and weapon:GetClass() ~= "gmod_camera"
			and ( not rank or score > rank ) then best, rank = weapon, score end
	end
	if IsValid( best ) then ply:SelectWeapon( best:GetClass() ) end
	return best
end

local hazardRange, inferno, blast
if SERVER then
	local infernoMaxFlames = CreateConVar( "inferno_max_flames", "32", FCVAR_NONE, "Maximum number of flames a molotov creates" )
	local infernoSpacing = CreateConVar( "inferno_flame_spacing", "50", FCVAR_NONE, "Minimum distance between separate flames" )
	local infernoLifetime = CreateConVar( "inferno_flame_lifetime", "15", FCVAR_NONE, "Seconds a molotov fire burns" )
	local infernoDamage = CreateConVar( "inferno_damage", "40", FCVAR_NONE, "Fire damage per second" )
	local infernoRange = CreateConVar( "inferno_max_range", "500", FCVAR_NONE, "Maximum distance flames spread from the ignition point" )
	local infernoDepth = CreateConVar( "inferno_child_spawn_max_depth", "4", FCVAR_NONE )
	local infernoAngle = CreateConVar( "inferno_spawn_angle", "45", FCVAR_NONE )
	local infernoFriendly = CreateConVar( "l4d_survivor_inferno_friendly_scale", "0.25", FCVAR_ARCHIVE, "Fire damage scale for survivors" )
	local explosiveFriendly = CreateConVar( "l4d_survivor_explosive_friendly_scale", "0.25", FCVAR_ARCHIVE, "Pipe bomb / grenade launcher damage scale for survivors" )
	local pipeTimer = CreateConVar( "pipe_bomb_timer_duration", "6", FCVAR_NONE )
	local pipeBeep = CreateConVar( "pipe_bomb_initial_beep_interval", "0.5", FCVAR_NONE )
	local pipeDelta = CreateConVar( "pipe_bomb_beep_interval_delta", "0.025", FCVAR_NONE )
	local pipeBeepMin = CreateConVar( "pipe_bomb_beep_min_interval", "0.1", FCVAR_NONE )
	local pipeShake = CreateConVar( "pipe_bomb_shake_amplitude", "50", FCVAR_NONE )
	local pipeShakeRadius = CreateConVar( "pipe_bomb_shake_radius", "750", FCVAR_NONE )
	local pipeAttract = CreateConVar( "l4d_pipe_bomb_attract_range", "2000", FCVAR_ARCHIVE, "How far away common infected hear a pipe bomb's beeping" )
	local vomitRadius = CreateConVar( "vomitjar_radius", "110", FCVAR_NONE )
	local vomitDuration = CreateConVar( "vomitjar_duration_infected_bot", "20", FCVAR_NONE )
	local vomitAttract = CreateConVar( "l4d_vomitjar_attract_range", "1500", FCVAR_ARCHIVE, "How far away common infected are drawn to bile" )
	local glDamage = CreateConVar( "grenadelauncher_damage", "400", FCVAR_NONE )
	local glKill = CreateConVar( "grenadelauncher_radius_kill", "180", FCVAR_NONE )
	local glStumble = CreateConVar( "grenadelauncher_radius_stumble", "250", FCVAR_NONE )
	local glForce = CreateConVar( "grenadelauncher_force_kill", "2000", FCVAR_NONE )
	local BREAKABLE = { func_breakable = true, func_breakable_surf = true, prop_physics = true, prop_physics_multiplayer = true }

	inferno = { maxFlames = infernoMaxFlames, spacing = infernoSpacing, lifetime = infernoLifetime, damage = infernoDamage,
		range = infernoRange, depth = infernoDepth, angle = infernoAngle, friendly = infernoFriendly }
	hazardRange = 30

	local function WorldSound( name, pos )
		EmitSound( Snd( name ), pos, 0, CHAN_AUTO, 1, 140 )
	end

	local function InWater( pos )
		return bit.band( util.PointContents( pos ), CONTENTS_WATER ) ~= 0
	end

	-- CBaseGrenade / CGrenadeLauncher_Projectile::Explode particle selection
	local function ExplosionEffect( pos, prefix )
		if InWater( pos ) then
			ParticleEffect( prefix .. "_water", pos, angle_zero )
			ParticleEffect( prefix .. "_water_splash", pos, angle_zero )
			return
		end
		local ground = util.TraceLine( { start = pos, endpos = pos - Vector( 0, 0, 32 ), mask = MASK_SOLID_BRUSHONLY } )
		if ground.Hit then ParticleEffect( prefix .. "_dirt", ground.HitPos, angle_zero ) end
		ParticleEffect( prefix, pos, angle_zero )
	end

	-- RadiusDamage for survivor explosives: commons always die (DMG_BLAST clears hordes),
	-- survivors take friendly-fire scaled damage and nobody is flung around
	blast = function( inflictor, attacker, pos, damage, radius, stumble, force )
		attacker = IsValid( attacker ) and attacker or inflictor
		local reach = math.max( radius, stumble or 0 )
		for _, ent in ipairs( ents.FindInSphere( pos, reach ) ) do
			local character = S.IsCharacter( ent )
			if ent ~= inflictor and not ent:IsWeapon() and ( character and Terror.IsAlive( ent )
				or not character and ( BREAKABLE[ ent:GetClass() ] or IsValid( ent:GetPhysicsObject() ) ) ) then
				local center = ent:WorldSpaceCenter()
				local los = util.TraceLine( { start = pos, endpos = center, mask = MASK_SOLID_BRUSHONLY } )
				if not los.Hit then
					local distance = pos:Distance( ent:NearestPoint( pos ) )
					if distance <= radius then
						local amount = damage * math.Clamp( 1 - distance / radius, 0, 1 )
						if Terror.IsInfected( ent ) and not ent.m_isDying then amount = math.max( amount, ent:Health() )
						elseif S.IsFriendly( ent ) then amount = amount * explosiveFriendly:GetFloat() end
						if amount > 0 then
							local dir = ( center - pos ):GetNormalized()
							local info = DamageInfo()
							info:SetAttacker( attacker )
							info:SetInflictor( inflictor )
							info:SetDamage( amount )
							info:SetDamageType( DMG_BLAST )
							info:SetDamagePosition( center )
							info:SetReportedPosition( pos )
							info:SetDamageForce( ent:IsPlayer() and vector_origin or dir * ( force or 300 ) * math.max( 0.25, 1 - distance / radius ) )
							ent:TakeDamageInfo( info )
						end
					elseif Terror.IsInfected( ent ) and ent.OnShoved and not ent.m_isDying then
						ent:OnShoved( attacker )
					end
				end
			end
		end
	end
	S.Blast = blast

	-- CBaseCSGrenade::ThrowGrenade (TERROR): straight along the eye, plus the thrower's velocity
	function S.ThrowGrenade( owner, class )
		local eye, forward = owner:GetShootPos(), owner:GetAimVector()
		local tr = util.TraceHull( { start = eye, endpos = eye + forward * 16, mins = Vector( -2, -2, -2 ), maxs = Vector( 2, 2, 2 ),
			mask = MASK_SOLID, filter = owner } )
		local ent = ents.Create( class )
		if not IsValid( ent ) then return end
		ent:SetPos( tr.HitPos )
		ent:SetAngles( owner:EyeAngles() )
		ent:SetOwner( owner )
		ent.L4DThrower = owner
		ent:Spawn()
		local phys = ent:GetPhysicsObject()
		if IsValid( phys ) then
			phys:SetVelocity( forward * THROW_SPEED + owner:GetVelocity() )
			phys:AddAngleVelocity( Vector( 600, math.random( -1200, 1200 ), 0 ) )
		end
		return ent
	end

	-- CGrenadeLauncher::PrimaryAttack projectile
	function S.LaunchGrenade( owner, weapon, origin, aim )
		local angles = aim:Angle()
		local spawn = origin + angles:Forward() * 16 + angles:Right() * 4
		local tr = util.TraceHull( { start = origin, endpos = spawn, mins = Vector( -2, -2, -2 ), maxs = Vector( 2, 2, 2 ), mask = MASK_SOLID, filter = owner } )
		local ent = ents.Create( "l4d2_grenade_launcher_projectile" )
		if not IsValid( ent ) then return end
		ent:SetPos( tr.HitPos )
		ent:SetAngles( angles )
		ent:SetOwner( owner )
		ent.L4DThrower = owner
		ent:Spawn()
		local phys = ent:GetPhysicsObject()
		if IsValid( phys ) then phys:SetVelocity( aim * 1200 + Vector( 0, 0, 100 ) ) end
		return ent
	end

	-- position inside a burning molotov (bots escape these)
	function S.IsInHazard( pos, margin )
		margin = margin or 0
		for fire in pairs( S.Hazards ) do
			if IsValid( fire ) and fire.L4DFlames and fire:GetPos():DistToSqr( pos ) < ( inferno.range:GetFloat() + 100 ) ^ 2 then
				for _, flame in ipairs( fire.L4DFlames ) do
					local offset = pos - flame.pos
					if math.abs( offset.z ) < 100 and offset:Length2DSqr() < ( hazardRange + 16 + margin ) ^ 2 then return fire, flame.pos end
				end
			else
				S.Hazards[ fire ] = nil
			end
		end
	end

	-- the pipe bomb (CPipeBombProjectile)
	inferno.pipe = { timer = pipeTimer, beep = pipeBeep, delta = pipeDelta, min = pipeBeepMin, shake = pipeShake,
		shakeRadius = pipeShakeRadius, attract = pipeAttract }
	inferno.vomit = { radius = vomitRadius, duration = vomitDuration, attract = vomitAttract }
	inferno.gl = { damage = glDamage, kill = glKill, stumble = glStumble, force = glForce }
	inferno.WorldSound, inferno.ExplosionEffect, inferno.InWater = WorldSound, ExplosionEffect, InWater
end

--------------------------------------------------------------------------------------------------------------
-- Projectiles
--------------------------------------------------------------------------------------------------------------
local function Projectile( model, printName, group )
	local ENT = { Type = "anim", Base = "base_anim", PrintName = printName, Spawnable = false, L4DModel = model }

	function ENT:Initialize()
		if util.IsValidModel( model ) then self:SetModel( model ) else self:SetModel( "models/props_junk/PopCan01a.mdl" ) end
		if not SERVER then return end
		self:PhysicsInit( SOLID_VPHYSICS )
		if not IsValid( self:GetPhysicsObject() ) then self:PhysicsInitSphere( 3, "metal" ) end
		self:SetMoveType( MOVETYPE_VPHYSICS )
		self:SetCollisionGroup( group or COLLISION_GROUP_DEBRIS )
		local phys = self:GetPhysicsObject()
		if IsValid( phys ) then phys:Wake() end
		self.L4DSpawned = CurTime()
		self.L4DLastPos = self:GetPos()
		if self.L4DInit then self:L4DInit() end
	end

	return ENT
end

local function AttachParticle( ent, name, attachment )
	local index = attachment and ent:LookupAttachment( attachment ) or 0
	ParticleEffectAttach( name, index and index > 0 and PATTACH_POINT_FOLLOW or PATTACH_ABSORIGIN_FOLLOW, ent, index or 0 )
end

-- CMolotovProjectile::Touch / CVomitJarProjectile::Touch: break on the floor, drop off walls and ceilings
local function BreakOnSurface( self, data, onBreak )
	if self.L4DBroken then return end
	if data.HitEntity and data.HitEntity:IsWorld() then
		local tr = util.TraceLine( { start = data.HitPos - data.HitNormal * 8, endpos = data.HitPos + data.HitNormal * 8, mask = MASK_SOLID_BRUSHONLY } )
		if tr.HitSky then
			self.L4DBroken = true
			SafeRemoveEntityDelayed( self, 0 )
			return
		end
	end
	if data.HitNormal.z < 0 then
		self.L4DBroken = true
		local pos = data.HitPos
		timer.Simple( 0, function() if IsValid( self ) then onBreak( self, pos ) end end )
	else
		local vel = data.OurOldVelocity * 0.5
		vel.z = -10
		timer.Simple( 0, function()
			local phys = IsValid( self ) and self:GetPhysicsObject()
			if IsValid( phys ) then phys:SetVelocity( vel ) end
		end )
		self:EmitSound( Snd( "GlassBottle.ImpactHard" ) )
	end
end

-- CMolotovProjectile::DetonateThink: break when it has come to rest
local function BreakWhenStill( self, onBreak )
	if self.L4DBroken then return end
	local now = CurTime()
	if self:GetVelocity():Length() > 5 then self.L4DStill = nil
	elseif not self.L4DStill then self.L4DStill = now
	elseif now - self.L4DStill > 0.5 then
		self.L4DBroken = true
		onBreak( self, self:GetPos() )
	end
end

-- pipe bomb
local PIPE = Projectile( "models/w_models/weapons/w_eq_pipebomb.mdl", "Pipe Bomb" )
if SERVER then
	function PIPE:L4DInit()
		local p = inferno.pipe
		self.L4DDetonate = CurTime() + p.timer:GetFloat()
		self.L4DBeepInterval = p.beep:GetFloat()
		self.L4DNextBeep = CurTime()
		S.LiveGrenades[ self ] = true
		timer.Simple( 0, function()
			if not IsValid( self ) then return end
			AttachParticle( self, "weapon_pipebomb_fuse", "fuse" )
			AttachParticle( self, "weapon_pipebomb_blinking_light", "pipebomb_light" )
		end )
	end

	function PIPE:PhysicsCollide( data )
		if data.Speed > 60 and CurTime() - ( self.L4DLastBounce or 0 ) > 0.1 then
			self.L4DLastBounce = CurTime()
			self:EmitSound( Snd( "PipeBomb.Bounce" ) )
		end
	end

	function PIPE:Detonate()
		if self.L4DExploded then return end
		self.L4DExploded = true
		local p = inferno.pipe
		local pos = self:WorldSpaceCenter()
		inferno.ExplosionEffect( pos, "weapon_pipebomb" )
		inferno.WorldSound( "BaseGrenade.Explode", pos )
		util.ScreenShake( pos, p.shake:GetFloat(), 150, 1, p.shakeRadius:GetFloat() )
		blast( self, self.L4DThrower, pos, 25, 400, nil, 400 )
		self:Remove()
	end

	function PIPE:Think()
		local now = CurTime()
		if now >= self.L4DDetonate then self:Detonate() return end
		if now >= self.L4DNextBeep then
			local p = inferno.pipe
			self:EmitSound( Snd( "PipeBomb.TimerBeep" ) )
			self.L4DNextBeep = now + self.L4DBeepInterval
			self.L4DBeepInterval = math.max( p.min:GetFloat(), self.L4DBeepInterval - p.delta:GetFloat() )
			Terror.BroadcastSound( self, self:GetPos(), { Reaction = "ChaseFromAnywhere" }, p.attract:GetFloat() )
		end
		self:NextThink( now )
		return true
	end

	function PIPE:OnRemove()
		S.LiveGrenades[ self ] = nil
	end
end
scripted_ents.Register( PIPE, "l4d2_pipe_bomb_projectile" )

-- molotov
local MOLOTOV = Projectile( "models/w_models/weapons/w_eq_molotov.mdl", "Molotov" )
if SERVER then
	local function Ignite( self, pos )
		if not IsValid( self ) then return end
		local ground = util.TraceLine( { start = pos + Vector( 0, 0, 8 ), endpos = pos - Vector( 0, 0, 96 ), mask = MASK_SOLID_BRUSHONLY } )
		local origin = ground.Hit and ground.HitPos or pos
		local vel = self:GetVelocity()
		self:Remove()
		if inferno.InWater( origin + Vector( 0, 0, 4 ) ) then return end
		ParticleEffect( "molotov_explosion", origin, angle_zero )
		local fire = ents.Create( "l4d2_inferno" )
		if not IsValid( fire ) then return end
		fire:SetPos( origin )
		fire.L4DThrower = self.L4DThrower
		fire.L4DDirection = vel:Length2DSqr() > 1 and math.deg( math.atan2( vel.y, vel.x ) ) or nil
		fire:Spawn()
	end

	function MOLOTOV:L4DInit()
		self:EmitSound( Snd( "Molotov.Throw" ) )
		self.L4DLoop = CreateSound( self, Snd( "Molotov.Loop" ) )
		self.L4DLoop:Play()
		timer.Simple( 0, function() if IsValid( self ) then AttachParticle( self, "weapon_molotov_thrown", "Wick" ) end end )
	end

	function MOLOTOV:PhysicsCollide( data ) BreakOnSurface( self, data, Ignite ) end

	function MOLOTOV:Think()
		BreakWhenStill( self, Ignite )
		if IsValid( self ) and CurTime() - self.L4DSpawned > 10 then Ignite( self, self:GetPos() ) return end
		self:NextThink( CurTime() + 0.1 )
		return true
	end

	function MOLOTOV:OnRemove()
		if self.L4DLoop then self.L4DLoop:Stop() end
	end
end
scripted_ents.Register( MOLOTOV, "l4d2_molotov_projectile" )

-- CInferno: flames spread out from the impact point, burning everything standing in them
local INFERNO = { Type = "anim", Base = "base_anim", PrintName = "Inferno", Spawnable = false }
function INFERNO:Initialize()
	self:DrawShadow( false )
	if not SERVER then return end
	self:SetMoveType( MOVETYPE_NONE )
	self:SetSolid( SOLID_NONE )
	local now = CurTime()
	self.L4DFlames = {}
	self.L4DEnd = now + inferno.lifetime:GetFloat()
	self.L4DNextDamage = now
	self:SetNW2Float( "L4DFireEnd", self.L4DEnd )
	self:AddFlame( self:GetPos(), 0, self.L4DDirection or math.Rand( -180, 180 ) )
	self:EmitSound( Snd( "Inferno.Start" ) )
	self.L4DLoop = CreateSound( self, Snd( "Inferno.Loop" ) )
	self.L4DLoop:Play()
	S.Hazards[ self ] = true
end

if SERVER then
	function INFERNO:UpdateTransmitState() return TRANSMIT_ALWAYS end

	function INFERNO:AddFlame( pos, depth, yaw )
		local now = CurTime()
		local flame = { pos = pos, depth = depth, yaw = yaw, born = now, nextSpawn = now, spawnUntil = now + 5 }
		table.insert( self.L4DFlames, flame )
		ParticleEffect( "molotov_groundfire", pos, angle_zero, self )
		self:SetNW2Int( "L4DFlameCount", #self.L4DFlames )
		return flame
	end

	-- CInferno::Spread: child flames step outward from their parent, never through walls or over drops
	function INFERNO:TrySpread( parent )
		local spacing = inferno.spacing:GetFloat()
		local spread = parent.depth == 0 and 180 or inferno.angle:GetFloat()
		local yaw = parent.yaw + math.Rand( -spread, spread )
		local dir = Angle( 0, yaw, 0 ):Forward()
		local from = parent.pos + Vector( 0, 0, 20 )
		local to = from + dir * spacing
		if util.TraceLine( { start = from, endpos = to, mask = MASK_SOLID_BRUSHONLY } ).Hit then return end
		local down = util.TraceLine( { start = to, endpos = to - Vector( 0, 0, 80 ), mask = MASK_SOLID_BRUSHONLY } )
		if not down.Hit or down.HitSky or inferno.InWater( down.HitPos + Vector( 0, 0, 4 ) ) then return end
		local pos = down.HitPos
		if pos:Distance( self:GetPos() ) > inferno.range:GetFloat() then return end
		for _, flame in ipairs( self.L4DFlames ) do
			if flame.pos:DistToSqr( pos ) < ( spacing * 0.75 ) ^ 2 then return end
		end
		self:AddFlame( pos, parent.depth + 1, yaw )
	end

	function INFERNO:Burn( now )
		local interval = 0.2
		local friendly = inferno.friendly:GetFloat()
		local attacker = IsValid( self.L4DThrower ) and self.L4DThrower or self
		local burnt = {}
		for _, ent in ipairs( ents.FindInSphere( self:GetPos(), inferno.range:GetFloat() + 100 ) ) do
			if ent ~= self and not burnt[ ent ] and ( S.IsCharacter( ent ) and Terror.IsAlive( ent )
				or ent:GetClass() == "func_breakable" or ent:GetClass() == "prop_physics" ) then
				local pos = ent:GetPos()
				for _, flame in ipairs( self.L4DFlames ) do
					local offset = pos - flame.pos
					if offset.z > -40 and offset.z < 80 and offset:Length2DSqr() < ( hazardRange + 16 ) ^ 2 then
						burnt[ ent ] = true
						local ramp = math.Clamp( ( now - flame.born ) / 2, 0.25, 1 )
						local amount = inferno.damage:GetFloat() * interval * ramp
						local survivor = S.IsFriendly( ent )
						if survivor then amount = amount * friendly end
						if amount > 0 then
							local info = DamageInfo()
							info:SetAttacker( attacker )
							info:SetInflictor( self )
							info:SetDamage( amount )
							info:SetDamageType( DMG_BURN )
							info:SetDamagePosition( pos )
							ent:TakeDamageInfo( info )
						end
						if IsValid( ent ) and not survivor and S.IsCharacter( ent ) and ent.Ignite and not ent:IsOnFire() then ent:Ignite( 15 ) end
						break
					end
				end
			end
		end
	end

	function INFERNO:Think()
		local now = CurTime()
		if now >= self.L4DEnd then
			self:EmitSound( Snd( "Inferno.FadeOut" ) )
			self:Remove()
			return
		end
		local maximum = inferno.maxFlames:GetInt()
		local depth = inferno.depth:GetInt()
		local count = #self.L4DFlames
		for i = 1, count do
			local flame = self.L4DFlames[ i ]
			if #self.L4DFlames >= maximum then break end
			if flame.depth < depth and now < flame.spawnUntil and now >= flame.nextSpawn then
				flame.nextSpawn = now + math.min( 1, 0.05 * ( 1 + flame.depth ) )
				self:TrySpread( flame )
			end
		end
		if now >= self.L4DNextDamage then
			self.L4DNextDamage = now + 0.2
			self:Burn( now )
		end
		self:NextThink( now + 0.05 )
		return true
	end

	function INFERNO:OnRemove()
		if self.L4DLoop then self.L4DLoop:Stop() end
		S.Hazards[ self ] = nil
	end
else
	function INFERNO:Draw() end

	function INFERNO:Think()
		local light = DynamicLight( self:EntIndex() )
		if light then
			local left = self:GetNW2Float( "L4DFireEnd", 0 ) - CurTime()
			light.pos = self:GetPos() + Vector( 0, 0, 24 )
			light.r, light.g, light.b = 255, 120, 30
			light.brightness = 2
			light.decay = 1000
			light.size = 160 + math.min( 32, self:GetNW2Int( "L4DFlameCount", 1 ) ) * 8 * math.Clamp( left, 0, 1 )
			light.dietime = CurTime() + 0.2
		end
	end
end
scripted_ents.Register( INFERNO, "l4d2_inferno" )

-- vomit jar
local VOMIT = Projectile( "models/w_models/weapons/w_eq_bile_flask.mdl", "Bile Bomb" )
if SERVER then
	-- CVomitJarProjectile::Detonate
	local function Splash( self, pos )
		if not IsValid( self ) then return end
		local thrower = self.L4DThrower
		self:Remove()
		local v = inferno.vomit
		local now = CurTime()
		local duration = v.duration:GetFloat()
		ParticleEffect( "vomit_jar", pos, angle_zero )
		inferno.WorldSound( "CedaJar.Explode", pos )
		local biled = {}
		for _, ent in ipairs( ents.FindInSphere( pos, v.radius:GetFloat() ) ) do
			if S.IsCharacter( ent ) and Terror.IsAlive( ent ) and not S.IsFriendly( ent ) then
				local los = util.TraceLine( { start = pos + Vector( 0, 0, 8 ), endpos = ent:WorldSpaceCenter(), mask = MASK_SOLID_BRUSHONLY } )
				if not los.Hit then
					ent.L4DBiledUntil = now + duration
					ent:SetNW2Float( "L4DBiledUntil", ent.L4DBiledUntil )
					if ent.OnHitByVomitJar then ent:OnHitByVomitJar( thrower ) end
					biled[ #biled + 1 ] = ent
				end
			end
		end
		local lure = ents.Create( "l4d2_vomitjar_attractor" )
		if IsValid( lure ) then
			lure:SetPos( pos )
			lure.L4DBiled = biled
			lure.L4DEnd = now + duration
			lure:Spawn()
		end
	end

	function VOMIT:L4DInit() end
	function VOMIT:PhysicsCollide( data ) BreakOnSurface( self, data, Splash ) end

	function VOMIT:Think()
		BreakWhenStill( self, Splash )
		if IsValid( self ) and CurTime() - self.L4DSpawned > 10 then Splash( self, self:GetPos() ) return end
		self:NextThink( CurTime() + 0.1 )
		return true
	end
end
scripted_ents.Register( VOMIT, "l4d2_vomitjar_projectile" )

-- the splash point the horde attacks once every biled victim is dead
local LURE = { Type = "anim", Base = "base_anim", PrintName = "Bile", Spawnable = false }
function LURE:Initialize()
	self:DrawShadow( false )
	if not SERVER then return end
	self:SetMoveType( MOVETYPE_NONE )
	self:SetSolid( SOLID_NONE )
	self.L4DBiled = self.L4DBiled or {}
	self.L4DEnd = self.L4DEnd or CurTime() + 20
	S.LiveGrenades[ self ] = true
end
if SERVER then
	function LURE:UpdateTransmitState() return TRANSMIT_ALWAYS end

	function LURE:Think()
		local now = CurTime()
		if now >= self.L4DEnd then self:Remove() return end
		local range = inferno.vomit.attract:GetFloat()
		local any = false
		for _, ent in ipairs( self.L4DBiled ) do
			if IsValid( ent ) and Terror.IsAlive( ent ) and ( ent.L4DBiledUntil or 0 ) > now then
				any = true
				Terror.BroadcastSound( ent, ent:GetPos(), { Reaction = "ChaseFromAnywhere" }, range )
			end
		end
		if not any then Terror.BroadcastSound( self, self:GetPos(), { Reaction = "ChaseFromAnywhere" }, range ) end
		self:NextThink( now + 1 )
		return true
	end

	function LURE:OnRemove()
		S.LiveGrenades[ self ] = nil
	end
else
	function LURE:Draw() end
end
scripted_ents.Register( LURE, "l4d2_vomitjar_attractor" )

-- grenade launcher round: explodes on contact with anything, characters included
local GRENADE = Projectile( "models/w_models/weapons/w_he_grenade.mdl", "Grenade", COLLISION_GROUP_PROJECTILE )
if SERVER then
	function GRENADE:L4DInit()
		timer.Simple( 0, function() if IsValid( self ) then AttachParticle( self, "weapon_grenadelauncher_trail" ) end end )
	end

	function GRENADE:Explode( pos )
		if self.L4DExploded then return end
		self.L4DExploded = true
		local g = inferno.gl
		pos = pos or self:GetPos()
		inferno.ExplosionEffect( pos, "weapon_grenadelauncher" )
		inferno.WorldSound( "GrenadeLauncher.Explode", pos )
		util.ScreenShake( pos, 25, 150, 1, 750 )
		blast( self, self.L4DThrower, pos, g.damage:GetFloat(), g.kill:GetFloat(), g.stumble:GetFloat(), g.force:GetFloat() )
		SafeRemoveEntityDelayed( self, 0 )
	end

	function GRENADE:PhysicsCollide( data )
		local pos = data.HitPos - data.HitNormal * 2
		timer.Simple( 0, function() if IsValid( self ) then self:Explode( pos ) end end )
	end

	-- physics shadows of NextBots are unreliable: sweep for characters between thinks
	function GRENADE:Think()
		local pos = self:GetPos()
		local tr = util.TraceHull( { start = self.L4DLastPos, endpos = pos, mins = Vector( -3, -3, -3 ), maxs = Vector( 3, 3, 3 ),
			mask = MASK_SHOT, filter = { self, self.L4DThrower } } )
		if tr.Hit and IsValid( tr.Entity ) and S.IsCharacter( tr.Entity ) then self:Explode( tr.HitPos ) return end
		if CurTime() - self.L4DSpawned > 10 then self:Explode( pos ) return end
		self.L4DLastPos = pos
		self:NextThink( CurTime() )
		return true
	end
end
scripted_ents.Register( GRENADE, "l4d2_grenade_launcher_projectile" )

--------------------------------------------------------------------------------------------------------------
-- Throwable weapons
--------------------------------------------------------------------------------------------------------------
local THROWABLES = {
	{ "pipe_bomb", "Pipe Bomb", "PipeBomb", "l4d2_pipe_bomb_projectile" },
	{ "molotov", "Molotov", "Molotov", "l4d2_molotov_projectile", "Molotov.IdleLoop" },
	{ "vomitjar", "Bile Bomb", "VomitJar", "l4d2_vomitjar_projectile" },
}

local function RegisterThrowable( name, printName, grenadeType, projectile, idleLoop )
	local w = L.ReadWeapon( name )
	if not w then return end
	w.printname = printName
	local swep = L.Definition( w, "grenade", "GREN", 3 )
	swep.Primary = { ClipSize = -1, DefaultClip = -1, Ammo = "none", Automatic = false }
	swep.L4DThrowable = name
	swep.L4DGrenadeType = grenadeType

	function swep:SetupDataTables()
		self:NetworkVar( "Int", 0, "L4DThrowStage" )
		self:NetworkVar( "Float", 0, "L4DThrowTime" )
	end

	local function StopLoop( self )
		if self.L4DIdleLoop then self.L4DIdleLoop:Stop() self.L4DIdleLoop = nil end
	end

	function swep:Deploy()
		self:SetL4DThrowStage( 0 )
		L.PlayVM( self, "ACT_VM_DEPLOY", ACT_VM_DRAW )
		self:SetNextPrimaryFire( CurTime() + 0.5 )
		if SERVER and idleLoop then
			StopLoop( self )
			self.L4DIdleLoop = CreateSound( self, Snd( idleLoop ) )
			self.L4DIdleLoop:Play()
		end
		return true
	end

	function swep:Holster()
		if SERVER then StopLoop( self ) end
		if self:GetL4DThrowStage() == 1 then self:SetL4DThrowStage( 0 ) end
		return true
	end

	function swep:OnRemove()
		if SERVER then StopLoop( self ) end
		if CLIENT and IsValid( self.L4DArms ) then self.L4DArms:Remove() end
	end

	function swep:PrimaryAttack()
		local owner = self:GetOwner()
		if self:GetL4DThrowStage() ~= 0 or not L.CanAttack( owner, self ) or owner:GetNWBool( "Incapacitated", false ) then return end
		local now = CurTime()
		local duration = L.PlayVM( self, "ACT_VM_PULLPIN", ACT_VM_PULLPIN ) or 0.5
		self:SetL4DThrowStage( 1 )
		self:SetL4DThrowTime( now + math.min( duration, 1 ) )
		self:SetNextPrimaryFire( now + 2 )
		self:SetNextSecondaryFire( now + 2 )
	end

	function swep:SecondaryAttack()
		if self:GetL4DThrowStage() == 0 then L.Shove( self, self:GetOwner() ) end
	end

	function swep:Reload() end

	function swep:Think()
		local owner = self:GetOwner()
		if not IsValid( owner ) or not owner:IsPlayer() then return end
		local now = CurTime()
		local stage = self:GetL4DThrowStage()
		if stage == 1 and now >= self:GetL4DThrowTime() and not owner:KeyDown( IN_ATTACK ) then
			L.PlayVM( self, "ACT_VM_THROW", ACT_VM_THROW )
			local moving = owner:GetVelocity():Length2DSqr() > 1
			L.Gesture( owner, moving and "ACT_PRIMARYATTACK_GREN1_RUN" or "ACT_PRIMARYATTACK_GREN1_IDLE" )
			self:SetL4DThrowStage( 2 )
			self:SetL4DThrowTime( now + 0.5 )
			if SERVER then
				StopLoop( self )
				S.ThrowGrenade( owner, projectile )
				if S.Speak then S.Speak( owner, "ThrewGrenade", { GrenadeType = grenadeType } ) end
			end
		elseif stage == 2 and now >= self:GetL4DThrowTime() and SERVER then
			self:SetL4DThrowStage( 3 )
			owner:StripWeapon( self:GetClass() )
			S.SelectBestWeapon( owner )
		end
	end

	S.Throwables[ PREFIX .. name ] = { name = name, grenadeType = grenadeType, projectile = projectile }
	weapons.Register( swep, PREFIX .. name )
end

for _, entry in ipairs( THROWABLES ) do RegisterThrowable( unpack( entry ) ) end

if not SERVER then return end

-- L4D2 grenade slot: picking up a throwable drops the one already carried
hook.Add( "WeaponEquip", "Terror.SurvivorGrenadeSlot", function( weapon, owner )
	if not weapon.L4DThrowable or not IsValid( owner ) or not owner:IsPlayer() then return end
	timer.Simple( 0, function()
		if not IsValid( weapon ) or not IsValid( owner ) or weapon:GetOwner() ~= owner then return end
		for _, other in ipairs( owner:GetWeapons() ) do
			if other ~= weapon and other.L4DThrowable then owner:DropWeapon( other ) end
		end
	end )
end )
