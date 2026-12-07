-- Common Infected NextBot entity (server)
-- Port of the GMod-facing parts of game/server/terror/zombiebot/infected/infected.cpp
AddCSLuaFile( "cl_init.lua" )
AddCSLuaFile( "shared.lua" )
include( "shared.lua" )

-- Mix the Infected class (terror/zombiebot/infected/infected.lua) into the entity
local function MixInfected( tbl )
	if not ( Terror and Terror.Infected ) then return end
	for k, v in pairs( Terror.Infected ) do
		if isfunction( v ) and rawget( tbl, k ) == nil then
			tbl[ k ] = v
		end
	end
end
MixInfected( ENT )

local z_randomskins          = CreateConVar( "z_randomskins", "1", FCVAR_ARCHIVE, "Set to zero to disable random skins on infected" )
local z_randombodygroups     = CreateConVar( "z_randombodygroups", "1", FCVAR_ARCHIVE, "Set to zero to disable random body groups on infected" )
local sv_infected_scale_min  = CreateConVar( "sv_infected_scale_min", "1", FCVAR_ARCHIVE )
local sv_infected_scale_max  = CreateConVar( "sv_infected_scale_max", "1", FCVAR_ARCHIVE )
local sv_fallen_survivor_health_multiplier = CreateConVar( "sv_fallen_survivor_health_multiplier", "20.0", FCVAR_CHEAT )
local z_shove_with_use       = CreateConVar( "z_shove_with_use", "1", FCVAR_ARCHIVE, "Players can shove infected by pressing +use" )
local z_shove_range          = CreateConVar( "z_shove_range", "80", FCVAR_ARCHIVE )
local z_shove_interval       = CreateConVar( "z_shove_interval", "0.7", FCVAR_ARCHIVE )
local z_infected_ragdoll_failsafe = CreateConVar( "z_infected_ragdoll_failsafe", "5", FCVAR_ARCHIVE, "Seconds after death before the corpse is forced to ragdoll" )

--------------------------------------------------------------------------------------------------------------
-- Spawn
--------------------------------------------------------------------------------------------------------------
function ENT:Initialize()
	-- mix into the class table, not the instance: ENT overrides (OnIgnite, ...) live behind __index and would be shadowed
	local stored = scripted_ents.GetStored( self:GetClass() )
	if stored and stored.t then MixInfected( stored.t ) end

	local mdl = self:GetModel()
	if not Terror.IsInfectedModel( mdl ) then
		mdl = Terror.SelectInfectedModel()
	end

	if not mdl then
		ErrorNoHalt( "[L4D Infected] No models with Common Infected animations found - mount Left 4 Dead 2 content or configure a model pool.\n" )
		self:SetModel( "models/zombie/classic.mdl" )
	else
		self:SetModel( mdl )
	end

	self:SetModelScale( math.Rand( sv_infected_scale_min:GetFloat(), sv_infected_scale_max:GetFloat() ), 0 )
	self:SetSurroundingBoundsType( BOUNDS_HITBOXES )

	self.m_gender = nil
	self:InfectedInit()

	-- Zombie health is fixed - damage varies by difficulty level
	local health = GetConVar( "z_health" ):GetFloat()
	self:SetHealth( health )
	self:SetMaxHealth( health )

	-- flags and per-gender health (fallen, jimmy)
	self:SetupInfectedFlags()

	-- Pick a random skin: skins are A, A*, B, B* ... where B is the burnt version of A, so select from every fourth
	local skins = self:SkinCount()
	if z_randomskins:GetBool() and skins > 1 then
		self:SetSkin( math.random( 0, math.floor( ( skins - 1 ) / 4 ) ) * 4 )
	end

	-- Randomize our body groups
	if z_randombodygroups:GetBool() then
		for _, name in ipairs( { "Head", "UpperBody", "LowerBody" } ) do
			local id = self:FindBodygroupByName( name )
			if id >= 0 then
				local count = self:GetBodygroupCount( id )
				if count > 1 then self:SetBodygroup( id, math.random( 0, count - 1 ) ) end
			end
		end
	end

	-- infected material system (L4D Infected Shader addon)
	if L4D2InfectedMat and L4D2InfectedMat.Randomize then
		L4D2InfectedMat.Randomize( self )
	end

	-- infected pass through each other (we avoid neighbors instead). NPC_SCRIPTED vs NPC_SCRIPTED is rejected by
	-- the HL2 game rules at the collision-group level, so engine locomotion/avoidance traces and physics ignore
	-- other infected while players, bullets and props still collide with us.
	self:SetCustomCollisionCheck( true )
	self:SetCollisionGroup( COLLISION_GROUP_NPC_SCRIPTED )

	-- create our components
	self.m_body = Terror.ZombieBot.Body:New( self )
	self.m_mover = Terror.ZombieBot.Locomotion:New( self )
	self.m_vision = Terror.ZombieBot.Vision:New( self )
	self.m_intention = Terror.ZombieBot.Intention:New( self, function()
		return Terror.Actions.InfectedExecAction:New()
	end )

	self.m_body:OnModelChanged()
	local half = self.m_body:GetHullWidth() / 2
	self:SetCollisionBounds( Vector( -half, -half, 0 ), Vector( half, half, self.m_body:GetStandHullHeight() ) )

	self.m_lastBodyUpdate = CurTime()
	self.m_lastBehaveUpdate = CurTime()

	Terror.RegisterInfected( self )

	-- NPCs hate us, we hate them
	for _, npc in ipairs( Terror.NonPlayerTargets or {} ) do
		if IsValid( npc ) and npc:IsNPC() then Terror.SetupRelationship( self, npc ) end
	end
end

function ENT:OnRemove()
	Terror.UnregisterInfected( self )
end

--------------------------------------------------------------------------------------------------------------
-- NextBot think: components, then behavior (INextBot::Update)
--------------------------------------------------------------------------------------------------------------
function ENT:BehaveStart()
	-- intentionally empty: we don't use the coroutine RunBehaviour
end

function ENT:RunBehaviour() end

function ENT:BehaveUpdate( interval )
	if not self.m_intention then return end

	interval = interval or ( CurTime() - self.m_lastBehaveUpdate )
	self.m_lastBehaveUpdate = CurTime()

	self.m_mover:Update( interval )
	if not self.m_isDying then
		self.m_vision:Update()
		self:InfectedUpdate()
	end
	self.m_intention:Update( interval )

	-- failsafe: never stay a standing corpse
	if self.m_isDying and not self.m_becameRagdoll and self.m_deathTime
		and CurTime() - self.m_deathTime > z_infected_ragdoll_failsafe:GetFloat() then
		self:InfectedBecomeRagdoll( self.m_deathInfo )
	end
end

function ENT:BodyUpdate()
	if not self.m_body then return end
	local now = CurTime()
	local interval = now - ( self.m_lastBodyUpdate or now )
	self.m_lastBodyUpdate = now
	if interval <= 0 then interval = engine.TickInterval() end
	self.m_body:Update( interval )
end

--------------------------------------------------------------------------------------------------------------
-- Animation events
--------------------------------------------------------------------------------------------------------------
local ATTACK_HIT_CYCLE = 0.45

local function CrossedCycle( from, to, t )
	if to >= from then
		return from < t and to >= t
	end
	-- looped
	return from < t or to >= t
end

-- Called by ZombieBotBody after advancing the animation. Many L4D model events (AE_ATTACK_HIT) are not
-- registered in GMod, so if the model never dispatches them we synthesize them at the hit point.
function ENT:InfectedDispatchAnimEvents( fromCycle, toCycle )
	if self.m_realAttackEvents then return end

	local act = self.m_body:GetActivity()
	if act and string.find( act, "ATTACK", 1, true ) and CrossedCycle( fromCycle, toCycle, ATTACK_HIT_CYCLE ) then
		self:NB_Event( "OnAnimationEvent", "AE_ATTACK_HIT" )
	end
end

function ENT:HandleAnimEvent( event, eventTime, cycle, type, options )
	local name = util.GetAnimEventNameByID( event )
	if name and name ~= "" then
		if name == "AE_ATTACK_HIT" then
			self.m_realAttackEvents = true
		end
		self:NB_Event( "OnAnimationEvent", name, cycle, options )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Damage
--------------------------------------------------------------------------------------------------------------
function ENT:OnTraceAttack( dmginfo, dir, trace )
	self:RememberLastHitGroup( trace.HitGroup )

	-- the hitbox picks the wound cutout
	self.m_lastHitBox = trace.HitBox
	self.m_lastHitBoxTick = engine.TickCount()
end

hook.Add( "EntityTakeDamage", "Terror.InfectedDamage", function( ent, dmginfo )
	if ent:GetClass() ~= "infected" or not ent.AdjustDamage then return end

	if ent:ShouldBlockDamage( dmginfo ) then return true end

	local rawDamage = dmginfo:GetDamage()

	ent:AdjustDamage( dmginfo )

	-- blast or full-gib damage is always fatal to common infected
	if dmginfo:IsExplosionDamage() or dmginfo:IsDamageType( DMG_ALWAYSGIB ) then
		dmginfo:SetDamage( math.max( dmginfo:GetDamage(), ent:Health() ) )
	end

	-- wound cutouts (L4D Infected Shader addon)
	local wound = L4D2InfectedMat and L4D2InfectedMat.Wound
	if wound and wound.HandleDamage and dmginfo:GetDamage() > 0 then
		local thisTick = engine.TickCount()
		local hitBox = ent.m_lastHitBoxTick == thisTick and ent.m_lastHitBox or nil
		local hitGroup = ent:IsHeadshot( dmginfo ) and HITGROUP_HEAD or ( ent.m_lastHitGroupTick == thisTick and ent.m_lastHitGroup or HITGROUP_GENERIC )
		wound.HandleDamage( ent, dmginfo, hitBox, hitGroup, rawDamage )
	end
end )

function ENT:OnInjured( dmginfo )
	if self.m_isDying then return end

	local info = Terror.CopyDamageInfo( dmginfo )
	info.headshot = self:IsHeadshot( dmginfo )
	self.m_lastInjuryInfo = info

	self:NB_Event( "OnInjured", info )
end

function ENT:OnKilled( dmginfo )
	if self.m_isDying then return end

	local info = Terror.CopyDamageInfo( dmginfo )
	info.headshot = self:IsHeadshot( dmginfo )

	hook.Run( "OnNPCKilled", self, dmginfo:GetAttacker(), dmginfo:GetInflictor() )

	self.m_deathTime = CurTime()
	self.m_deathInfo = info

	-- To be safe, only bullets cause the suit deflation sound.
	if self:GetGender() == "ceda" and bit.band( info:GetDamageType(), DMG_BULLET ) ~= 0 then
		Terror.EmitSound( self, "CEDA.suit.deflate" )
	end

	self:NB_Event( "OnKilled", info )

	-- if no action took responsibility for our death, die now
	if not self.m_isDying then
		self.m_isDying = true
		self.m_intention:GetBehavior():Reset( self:CreateDeathAction( info ) )
	end

	-- tell other infected
	for _, inf in ipairs( Terror.InfectedList ) do
		if inf ~= self and IsValid( inf ) and not inf.m_isDying and inf:GetPos():DistToSqr( self:GetPos() ) < 1000 * 1000 then
			inf:NB_Event( "OnOtherKilled", self, info )
		end
	end
end

function ENT:OnOtherKilled( victim, dmginfo )
	if self.m_isDying or not IsValid( victim ) or Terror.IsInfected( victim ) then return end
	if victim:GetPos():DistToSqr( self:GetPos() ) > 1500 * 1500 then return end
	self:NB_Event( "OnOtherKilled", victim, Terror.CopyDamageInfo( dmginfo ) )
end

-- Turn into a ragdoll exactly once (called by InfectedDying)
function ENT:InfectedBecomeRagdoll( info )
	if self.m_becameRagdoll then return end
	self.m_becameRagdoll = true

	local dmg = DamageInfo()
	info = info or self.m_deathInfo
	if info then
		if IsValid( info:GetAttacker() ) then dmg:SetAttacker( info:GetAttacker() ) end
		if IsValid( info:GetInflictor() ) then dmg:SetInflictor( info:GetInflictor() ) end
		dmg:SetDamage( info:GetDamage() )
		dmg:SetDamageType( info:GetDamageType() )
		dmg:SetDamagePosition( info:GetDamagePosition() )
		dmg:SetDamageForce( info:GetDamageForce() )
	else
		dmg:SetDamage( 1 )
		dmg:SetDamageType( DMG_GENERIC )
		dmg:SetDamagePosition( self:WorldSpaceCenter() )
	end

	local wasOnFire = self:IsOnFire()
	local ragdoll = Terror.BecomeInfectedRagdoll( self, dmg )
	if wasOnFire and IsValid( ragdoll ) then
		ragdoll:Ignite( math.Rand( 5.0, 8.0 ) )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Engine NextBot callbacks -> events
--------------------------------------------------------------------------------------------------------------
function ENT:OnIgnite()
	if self:HasInfectedFlags( Terror.INFECTED_FLAG_FIRE_RESISTANT ) then
		self:Extinguish()
		return
	end

	Terror.Infected.OnIgnite( self )

	-- burnt skin is two after the normal one
	local skin = self:GetSkin() + 2
	if skin < self:SkinCount() then self:SetSkin( skin ) end

	self:NB_Event( "OnIgnite" )
end

function ENT:OnContact( other )
	if other == nil or ( not other:IsWorld() and not IsValid( other ) ) then return end
	if Terror.IsInfected( other ) then return end
	self:NB_Event( "OnContact", other )
end

function ENT:OnLeaveGround( ground )
	self:NB_Event( "OnLeaveGround", ground )
end

function ENT:OnLandOnGround( ground )
	self:NB_Event( "OnLandOnGround", ground )
	self.m_landingVelocityZ = nil
end

function ENT:OnStuck()
	self:NB_Event( "OnStuck" )
end

function ENT:OnUnStuck()
	if self.m_mover and self.m_mover:IsStuck() then
		self:NB_Event( "OnUnStuck" )
	end
end

function ENT:Think()
	-- remember our fall speed for the landing animation
	if self.loco and not self.loco:IsOnGround() then
		self.m_landingVelocityZ = self.loco:GetVelocity().z
	end
end

--------------------------------------------------------------------------------------------------------------
-- Collision: infected never block each other
--------------------------------------------------------------------------------------------------------------
hook.Add( "ShouldCollide", "Terror.InfectedCollide", function( a, b )
	if a:GetClass() == "infected" and b:GetClass() == "infected" then return false end
end )

--------------------------------------------------------------------------------------------------------------
-- Shoving with +use
--------------------------------------------------------------------------------------------------------------
hook.Add( "KeyPress", "Terror.InfectedShove", function( ply, key )
	if key ~= IN_USE or not z_shove_with_use:GetBool() or not ply:Alive() then return end

	local now = CurTime()
	if ( ply.m_terrorNextShove or 0 ) > now then return end

	local eye = ply:EyePos()
	local aim = ply:GetAimVector()
	local range = z_shove_range:GetFloat()
	local rangeSq = range * range
	local shoved = false

	for _, inf in ipairs( Terror.InfectedList ) do
		if IsValid( inf ) and not inf.m_isDying then
			local center = inf:WorldSpaceCenter()
			if center:DistToSqr( eye ) < rangeSq then
				local to = center - eye
				to:Normalize()
				if to:Dot( aim ) > 0.6 then
					inf:OnShoved( ply )
					shoved = true
				end
			end
		end
	end

	if shoved then
		ply.m_terrorNextShove = now + z_shove_interval:GetFloat()
		ply:EmitSound( "Weapon_Crowbar.Single", 70, 90 )
		ply:ViewPunch( Angle( -2, 0, 0 ) )
	end
end )
