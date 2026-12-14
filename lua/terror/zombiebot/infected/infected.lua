-- infected.lua
-- Port of game/server/terror/zombiebot/infected/infected.cpp / infected.h
--
-- The methods in Terror.Infected are mixed into the "infected" scripted entity (lua/entities/infected).
-- The entity file only contains GMod plumbing; game logic lives here, like the SDK.

Terror = Terror or {}
Terror.Actions = Terror.Actions or {}

local Infected = Terror.Infected or {}
Terror.Infected = Infected

--------------------------------------------------------------------------------------------------------------
-- ConVars (infected.cpp)
--------------------------------------------------------------------------------------------------------------
local z_health                       = CreateConVar( "z_health", "50", FCVAR_ARCHIVE, "Common infected health" )
local z_mute_infected                = CreateConVar( "z_mute_infected", "0", FCVAR_ARCHIVE, "If nonzero, common infected will not growl, yell, etc" )
local z_infected_invuln              = CreateConVar( "z_infected_invuln", "0", FCVAR_CHEAT )
local z_max_neighbor_range           = CreateConVar( "z_max_neighbor_range", "200", FCVAR_CHEAT, "Max range for neighbor collection for avoidance" )
local z_non_head_damage_factor_easy  = CreateConVar( "z_non_head_damage_factor_easy", "2", FCVAR_CHEAT )
local z_non_head_damage_factor_normal = CreateConVar( "z_non_head_damage_factor_normal", "1.0", FCVAR_CHEAT )
local z_non_head_damage_factor_hard  = CreateConVar( "z_non_head_damage_factor_hard", "0.75", FCVAR_CHEAT )
local z_non_head_damage_factor_expert = CreateConVar( "z_non_head_damage_factor_expert", "0.5", FCVAR_CHEAT )
local z_non_head_damage_factor_multiplier = CreateConVar( "z_non_head_damage_factor_multiplier", "1.0", FCVAR_CHEAT )
local z_shotgun_bonus_damage_range   = CreateConVar( "z_shotgun_bonus_damage_range", "100", FCVAR_CHEAT )
local z_shotgun_bonus_damage_multiplier = CreateConVar( "z_shotgun_bonus_damage_multiplier", "5", FCVAR_CHEAT )
local z_avoid_max_range              = CreateConVar( "z_avoid_max_range", "100", FCVAR_CHEAT )
local z_avoid_min_range              = CreateConVar( "z_avoid_min_range", "30", FCVAR_CHEAT )
local z_avoid_power                  = CreateConVar( "z_avoid_power", "10", FCVAR_CHEAT )
local z_debug                        = CreateConVar( "z_debug", "0", FCVAR_CHEAT, "Draw infected behavior state above each infected" )
local z_rushing                      = CreateConVar( "z_rushing", "0", bit.bor( FCVAR_ARCHIVE, FCVAR_NOTIFY ), "If nonzero, every common infected immediately rushes the closest target (mob / finale behavior)" )
local z_rush_retarget_interval       = CreateConVar( "z_rush_retarget_interval", "0.5", FCVAR_ARCHIVE, "Seconds between a rushing infected's closest-target re-evaluations" )

Terror.Infected.ConVars = {
	z_health = z_health,
}

--------------------------------------------------------------------------------------------------------------
-- Gender (CTerrorPlayer/Infected::GetGender) derived from the model name
--------------------------------------------------------------------------------------------------------------
local GENDER_PATTERNS = {
	{ "ceda", "ceda" }, { "riot", "riot_control" }, { "clown", "clown" }, { "mud", "mud" },
	{ "roadcrew", "roadcrew" }, { "jimmy", "jimmy" }, { "fallen", "fallen" }, { "female", "female" },
}

function Infected:GetGender()
	if self.m_gender then return self.m_gender end
	local mdl = string.lower( self:GetModel() or "" )
	local g = "male"
	for _, p in ipairs( GENDER_PATTERNS ) do
		if string.find( mdl, p[ 1 ], 1, true ) then g = p[ 2 ] break end
	end
	self.m_gender = g
	return g
end

function Infected:IsUncommonCommon()
	local g = self:GetGender()
	return g ~= "male" and g ~= "female"
end

-- Infected flags (infected.h)
Terror.INFECTED_FLAG_CHEST_PROTECTED = 0x01
Terror.INFECTED_FLAG_HEADSHOT_ONLY   = 0x02
Terror.INFECTED_FLAG_FALLEN          = 0x04
Terror.INFECTED_FLAG_CRAWL_MOVE      = 0x08
Terror.INFECTED_FLAG_UNDISTRACTABLE  = 0x10
Terror.INFECTED_FLAG_FIRE_RESISTANT  = 0x20
Terror.INFECTED_FLAG_FLEE            = 0x40
Terror.INFECTED_FLAG_RESERVED_WANDERER = 0x80
Terror.INFECTED_FLAG_NEVER_BEEN_BASHED = 0x100
Terror.INFECTED_FLAG_AMBIENT_MOB     = 0x200
Terror.INFECTED_FLAG_MOB_MEMBER      = 0x400

-- Infected::Spawn flag setup. Also applies the gender health multipliers (call after SetHealth/SetMaxHealth).
function Infected:SetupInfectedFlags()
	local g = self:GetGender()
	local flags = 0
	local F = Terror

	if g == "ceda" then
		flags = bit.bor( flags, F.INFECTED_FLAG_FIRE_RESISTANT )
	elseif g == "mud" then
		flags = bit.bor( flags, F.INFECTED_FLAG_CRAWL_MOVE )
	elseif g == "roadcrew" then
		-- ear protection: can't be distracted by pipe bombs etc
		flags = bit.bor( flags, F.INFECTED_FLAG_UNDISTRACTABLE )
	elseif g == "fallen" then
		flags = bit.bor( flags, F.INFECTED_FLAG_FALLEN )
	elseif g == "riot_control" then
		flags = bit.bor( flags, F.INFECTED_FLAG_CHEST_PROTECTED )
	elseif g == "jimmy" then
		flags = bit.bor( flags, F.INFECTED_FLAG_UNDISTRACTABLE, F.INFECTED_FLAG_FIRE_RESISTANT )

		-- Jimmy is one badass mofo
		if Terror.GetDifficulty() ~= "Easy" then
			self:SetMaxHealth( self:GetMaxHealth() * 20 )
			self:SetHealth( self:GetMaxHealth() )
		end
	end

	if bit.band( flags, F.INFECTED_FLAG_FALLEN ) ~= 0 then
		-- Don't make fallen part of mobs, they always wander
		flags = bit.bor( flags, F.INFECTED_FLAG_RESERVED_WANDERER, F.INFECTED_FLAG_FLEE, F.INFECTED_FLAG_UNDISTRACTABLE, F.INFECTED_FLAG_FIRE_RESISTANT )
		flags = bit.band( flags, bit.bnot( F.INFECTED_FLAG_HEADSHOT_ONLY ) )

		local cv = GetConVar( "sv_fallen_survivor_health_multiplier" )
		self:SetMaxHealth( self:GetMaxHealth() * ( cv and cv:GetFloat() or 20 ) )
		self:SetHealth( self:GetMaxHealth() )
	end

	self.m_infectedFlags = flags
end

function Infected:AddInfectedFlags( f ) self.m_infectedFlags = bit.bor( self.m_infectedFlags, f ) end
function Infected:RemoveInfectedFlags( f ) self.m_infectedFlags = bit.band( self.m_infectedFlags, bit.bnot( f ) ) end

--------------------------------------------------------------------------------------------------------------
-- Component access (INextBot interface)
--------------------------------------------------------------------------------------------------------------
function Infected:GetBodyInterface() return self.m_body end
function Infected:GetLocomotionInterface() return self.m_mover end
function Infected:GetVisionInterface() return self.m_vision end
function Infected:GetIntentionInterface() return self.m_intention end

-- Deliver an event to every component, then the behavior (INextBotEventResponder broadcast)
function Infected:NB_Event( name, ... )
	if not self.m_intention then return end

	local mover, body, vision = self.m_mover, self.m_body, self.m_vision

	local fn = mover[ name ]
	if fn then fn( mover, ... ) end

	fn = body[ name ]
	if fn then fn( body, ... ) end

	fn = vision[ name ]
	if fn then fn( vision, ... ) end

	self.m_intention:ProcessEvent( name, ... )
end

-- INextBot range helpers -----------------------------------------------------------------------------------
local function ToPos( x )
	if isvector( x ) then return x end
	return x:GetPos()
end

function Infected:GetPosition() return self:GetPos() end
function Infected:GetRangeTo( x ) return self:GetPos():Distance( ToPos( x ) ) end
function Infected:GetRangeSquaredTo( x ) return self:GetPos():DistToSqr( ToPos( x ) ) end
function Infected:IsRangeLessThan( x, range ) return self:GetPos():DistToSqr( ToPos( x ) ) < range * range end
function Infected:IsRangeGreaterThan( x, range ) return self:GetPos():DistToSqr( ToPos( x ) ) > range * range end
function Infected:IsSelf( ent ) return ent == self end
function Infected:IsAlive() return self:Health() > 0 and not self.m_isDying end
function Infected:IsDebugging() return z_debug:GetBool() end

function Infected:GetLastKnownArea()
	return Terror.GetLastKnownArea( self )
end

-- Field of view test, used by attack actions ("IsLookingTowards")
function Infected:IsLookingTowards( x, cosTolerance )
	local to = ToPos( x ) - self:GetPos()
	to.z = 0
	to:Normalize()
	local fwd = self:GetForward()
	fwd.z = 0
	fwd:Normalize()
	return to:Dot( fwd ) > ( cosTolerance or 0.9 )
end

-- Is there a clear line from our eyes to 'target'?
function Infected:IsLineOfSightClear( target )
	local eye = self.m_body:GetEyePosition()
	local tr = util.TraceLine( { start = eye, endpos = isvector( target ) and target or target:WorldSpaceCenter(), mask = MASK_BLOCKLOS, filter = Terror.InfectedTraceFilter( self ) } )
	return not tr.Hit or ( not isvector( target ) and tr.Entity == target )
end

--------------------------------------------------------------------------------------------------------------
-- Infected state
--------------------------------------------------------------------------------------------------------------
function Infected:InfectedInit()
	self.m_vocalizeTimer = NB.CountdownTimer()
	self.m_vocalizeTimer:Start( NB.RandomFloat( 1.0, 2.0 ) )
	self.m_neighborSearchTimer = NB.CountdownTimer()
	self.m_burningTimer = NB.IntervalTimer()
	self.m_visibleToSurvivorTimer = NB.IntervalTimer()
	self.m_visibilityCheckTimer = NB.CountdownTimer()
	self.m_climbingPreference = math.Rand( 0, 1 )
	self.m_neighbors = {}
	self.m_attackTarget = nil
	self.m_mobRush = false
	self.m_rushTimer = NB.CountdownTimer()
	self.m_ambientMob = false
	self.m_isDying = false
	self.m_isAmbushVictim = false
	self.m_isBurning = false
	self.m_lastHitGroup = HITGROUP_GENERIC
	self.m_lastAttacker = nil
	self.m_infectedFlags = 0
end

-- Infected::Update (called every think before the components)
function Infected:InfectedUpdate()
	self:CheckSurvivorVisibility()
	self:UpdateNeighbors()

	-- if we're part of a mob rush (or z_rushing is on), attack!
	if self:IsMobRush() and not self.m_body:IsArousal( NB.INTENSE ) and self.m_rushTimer:IsElapsed() then
		self.m_rushTimer:Start( z_rush_retarget_interval:GetFloat() )

		-- pick a victim: closest target
		local victim = Terror.GetClosestTarget( self:GetPos() )
		if victim then
			self:NB_Event( "OnCommandAttack", victim )
		end
	end

	if self.m_ambientMob then
		self.m_ambientMob = false
		local goal = self.m_ambientMobGoal
		if IsValid( goal ) then
			self:NB_Event( "OnCommandApproachEntity", goal )
		elseif isvector( goal ) then
			self:NB_Event( "OnCommandApproach", goal, 0 )
		end
	end

	if self:IsDebugging() then
		debugoverlay.Text( self:GetPos() + Vector( 0, 0, 80 ), self.m_intention:DebugString(), 0.1, false )
		debugoverlay.Text( self:GetPos() + Vector( 0, 0, 76 ), tostring( self.m_body:GetActivity() ), 0.1, false )
	end
end

-- Build set of all neighbor Infected within z_max_neighbor_range (throttled)
function Infected:UpdateNeighbors()
	if not self.m_neighborSearchTimer:IsElapsed() then return end

	-- randomize a bit to spread out the load
	self.m_neighborSearchTimer:Start( NB.RandomFloat( 0.5, 1.0 ) )

	local rangeSq = z_max_neighbor_range:GetFloat() ^ 2
	local myPos = self:GetPos()
	local neighbors = {}

	for _, them in ipairs( Terror.InfectedList ) do
		if them ~= self and IsValid( them ) and them:GetPos():DistToSqr( myPos ) < rangeSq then
			neighbors[ #neighbors + 1 ] = them
		end
	end

	self.m_neighbors = neighbors
end

function Infected:GetNeighbors() return self.m_neighbors end
function Infected:ClearNeighbors() self.m_neighbors = {} end

-- If any target can see us, record the time (Infected::CheckSurvivorVisibility)
function Infected:CheckSurvivorVisibility()
	if not self.m_visibilityCheckTimer:IsElapsed() then return end
	self.m_visibilityCheckTimer:Start( NB.RandomFloat( 0.5, 1.0 ) )

	local center = self:WorldSpaceCenter()
	for _, ply in ipairs( player.GetAll() ) do
		if Terror.IsValidTarget( ply ) and ply:GetPos():DistToSqr( center ) < 2500 * 2500 then
			local to = center - ply:EyePos()
			to:Normalize()
			if to:Dot( ply:GetAimVector() ) > 0.5 then
				local tr = util.TraceLine( { start = ply:EyePos(), endpos = center, mask = MASK_BLOCKLOS, filter = ply } )
				if not tr.Hit or tr.Entity == self then
					self.m_visibleToSurvivorTimer:Start()
					return
				end
			end
		end
	end
end

function Infected:HasBeenSeenBySurvivors() return self.m_visibleToSurvivorTimer:HasStarted() end
function Infected:GetTimeSinceVisibleToSurvivor() return self.m_visibleToSurvivorTimer:GetElapsedTime() end

-- There is no Director "active set" or flow in GMod
function Infected:IsInActiveSet() return true end
function Infected:GetTimeOutsideOfActiveSet() return 0 end
function Infected:GetFlowDistance() return 0 end

function Infected:SetAttackTarget( target ) self.m_attackTarget = target end
function Infected:GetAttackTarget()
	if IsValid( self.m_attackTarget ) then return self.m_attackTarget end
	return nil
end

function Infected:AttackSurvivorTeam() self.m_mobRush = true end
function Infected:IsMobRush() return self.m_mobRush or z_rushing:GetBool() end

-- goal may be an entity or a position
function Infected:RunAmbientMob( goal )
	self.m_ambientMob = true
	self.m_ambientMobGoal = goal
end
function Infected:IsAmbientMob() return self.m_ambientMob end

-- IT = covered in Boomer bile / a vomit jar (set by the survivor throwables)
function Infected:IsIT() return ( self.L4DBiledUntil or 0 ) > CurTime() end
function Infected:HasInfectedFlags( flags ) return bit.band( self.m_infectedFlags, flags ) == flags end
function Infected:ReactToSurvivorVisibility() return true end
function Infected:ReactToSurvivorNoise() return true end
function Infected:ReactToSurvivorContact() return true end

function Infected:GetBurningDuration()
	return self.m_burningTimer:HasStarted() and self.m_burningTimer:GetElapsedTime() or 0
end

-- returns a value between zero (hates to climb) and one (loves to climb)
function Infected:GetClimbingPreference() return self.m_climbingPreference end

function Infected:GetEyeOffsetUpdateInterval()
	-- no need to be faster rate than this, even if attacking
	return NB.RandomFloat( 1.0, 2.0 )
end

function Infected:GetLastHitGroup() return self.m_lastHitGroup end
function Infected:GetLastAttacker()
	if IsValid( self.m_lastAttacker ) then return self.m_lastAttacker end
	return nil
end

function Infected:IsDying() return self.m_isDying end
function Infected:IsAmbushVictim() return self.m_isAmbushVictim end

-- emit a vocal sound effect
function Infected:Vocalize( soundName, mustSay )
	if z_mute_infected:GetBool() then return end

	if mustSay or self.m_vocalizeTimer:IsElapsed() then
		Terror.EmitSound( self, soundName )
		self.m_vocalizeTimer:Start( NB.RandomFloat( 1.0, 2.0 ) )
	end
end

-- return true if we're in the great outdoors
function Infected:IsOutside()
	local pos = self:GetPos()
	local tr = util.TraceLine( { start = pos + Vector( 0, 0, 8 ), endpos = pos + Vector( 0, 0, 99999 ), mask = MASK_SOLID, filter = self } )
	return not tr.Hit or tr.HitSky
end

-- Return true if ground is fairly level within the given radius around me (UTIL_IsGroundLevel)
function Infected:IsGroundLevel( radius )
	local pos = self:GetPos()
	local height = self.m_body:GetCrouchHullHeight()
	local half = radius * 0.5
	local mins = Vector( -half, -half, 0 )
	local maxs = Vector( half, half, height )
	local filter = Terror.InfectedTraceFilter( self )
	local up = Vector( 0, 0, height )
	local down = Vector( 0, 0, 2 * height )

	for _, off in ipairs( { Vector( half, half, 0 ), Vector( -half, half, 0 ), Vector( half, -half, 0 ), Vector( -half, -half, 0 ) } ) do
		local start = pos + off + up
		local tr = util.TraceHull( { start = start, endpos = start - down, mins = mins, maxs = maxs, mask = MASK_NPCSOLID, filter = filter } )
		if tr.StartSolid or not tr.Hit then return false end
		if tr.HitNormal.z < 0.95 then return false end
		if math.abs( tr.HitPos.z - pos.z ) > 6 then return false end
	end

	return true
end

local STUMBLE_ACTIVITIES = {
	ACT_TERROR_SHOVED_FORWARD = true, ACT_TERROR_SHOVED_BACKWARD = true,
	ACT_TERROR_SHOVED_LEFTWARD = true, ACT_TERROR_SHOVED_RIGHTWARD = true,
	ACT_TERROR_SHOVED_BACKWARD_INTO_WALL = true, ACT_TERROR_SHOVED_FORWARD_INTO_WALL = true,
	ACT_TERROR_SHOVED_LEFTWARD_INTO_WALL = true, ACT_TERROR_SHOVED_RIGHTWARD_INTO_WALL = true,
	ACT_TERROR_SHOVED_BACKWARD_FROM_SIT = true, ACT_TERROR_SHOVED_LEFTWARD_FROM_SIT = true,
	ACT_TERROR_SHOVED_RIGHTWARD_FROM_SIT = true,
}

function Infected:IsStumbling()
	return STUMBLE_ACTIVITIES[ self.m_body:GetActivity() ] or false
end

local NEUTRAL_ACTIVITIES = {
	ACT_TERROR_IDLE_NEUTRAL = true, ACT_TERROR_IDLE_ALERT_AHEAD = true, ACT_TERROR_CROUCH_IDLE_NEUTRAL = true,
	ACT_TERROR_SIT_IDLE = true, ACT_TERROR_WALK_NEUTRAL = true,
}

function Infected:IsNeutral()
	return NEUTRAL_ACTIVITIES[ self.m_body:GetActivity() ] or false
end

-- We've been killed by an ambusher (melee'd while unaware)
function Infected:OnAmbushed( attacker )
	if not IsValid( attacker ) then return end

	self.m_isAmbushVictim = true

	local info = DamageInfo()
	info:SetAttacker( attacker )
	info:SetInflictor( attacker )
	info:SetDamage( self:Health() + 1 )
	info:SetDamageType( DMG_CLUB )
	info:SetDamagePosition( self:WorldSpaceCenter() )
	self:TakeDamageInfo( info )
end

-- When bot starts to burn
function Infected:OnIgnite()
	self.m_isBurning = true
	self.m_burningTimer:Start()
end

-- We've been shoved by 'pusher' (shove, stumble damage, armor stagger)
function Infected:OnShoved( pusher )
	self:NB_Event( "OnShoved", pusher )
end

-- Infected::OnTakeDamage pre-filter. Returns true if the damage must be blocked entirely.
function Infected:ShouldBlockDamage( dmginfo )
	local attacker = dmginfo:GetAttacker()

	if self:HasInfectedFlags( Terror.INFECTED_FLAG_CHEST_PROTECTED ) and IsValid( attacker )
		and ( dmginfo:IsBulletDamage() or dmginfo:IsDamageType( DMG_BUCKSHOT ) or dmginfo:IsDamageType( DMG_CLUB ) or dmginfo:IsDamageType( DMG_SLASH ) )
		and not dmginfo:IsExplosionDamage() then

		-- WasAttackedFromFront
		local to = attacker:GetPos() - self:GetPos()
		to.z = 0
		to:Normalize()
		local fwd = self:GetForward()
		fwd.z = 0
		fwd:Normalize()

		if to:Dot( fwd ) > 0 then
			-- the bullet/buckshot struck armor
			local ed = EffectData()
			ed:SetOrigin( dmginfo:GetDamagePosition() )
			ed:SetNormal( to )
			util.Effect( "MetalSpark", ed )

			-- shot from the front with a sniper rifle or a shotgun from close-range: stagger
			local distSq = attacker:GetPos():DistToSqr( self:GetPos() )
			if ( dmginfo:IsDamageType( DMG_BUCKSHOT ) and distSq <= 456 * 456 ) or dmginfo:GetDamage() >= 90 then
				if not self:IsStumbling() then
					self:OnShoved( attacker )
				end
			end

			return true
		end
	end

	return false
end

function Infected:OnHitByVomitJar( attacker )
	self:NB_Event( "OnHitByVomitJar", attacker )
end

function Infected:CreateDeathAction( dmginfo )
	self.m_isDying = true
	return Terror.Actions.InfectedDying:New( dmginfo )
end

function Infected:IsAbleToBlockMovementOf( bot ) return false end

-- Can we climb onto this entity?
function Infected:IsAbleToClimbOnto( object )
	if not IsValid( object ) then return true end
	if object:IsPlayer() or object:IsNPC() or object:IsNextBot() then return false end
	return true
end

-- Can we break this entity?
function Infected:IsAbleToBreak( object )
	if not IsValid( object ) then return false end
	local cls = object:GetClass()
	return cls == "func_breakable" or cls == "func_breakable_surf" or cls == "func_physbox"
		or ( cls == "prop_physics" or cls == "prop_physics_multiplayer" or cls == "prop_dynamic" ) and object:Health() > 0
end

-- Is this entity a door?
function Terror.IsDoor( ent )
	if not IsValid( ent ) then return false end
	local cls = ent:GetClass()
	return cls == "prop_door_rotating" or cls == "func_door" or cls == "func_door_rotating"
end

--------------------------------------------------------------------------------------------------------------
-- Damage (Infected::TraceAttack / OnTakeDamage)
--------------------------------------------------------------------------------------------------------------
local NON_HEAD_FACTOR = {
	Easy = z_non_head_damage_factor_easy,
	Normal = z_non_head_damage_factor_normal,
	Hard = z_non_head_damage_factor_hard,
	Impossible = z_non_head_damage_factor_expert,
}

-- Record the hit group of the trace that hit us (Infected::RememberLastHitGroup)
function Infected:RememberLastHitGroup( hitgroup )
	self.m_lastHitGroup = hitgroup or HITGROUP_GENERIC
	self.m_lastHitGroupTick = engine.TickCount()
end

-- Return true if the damage currently being applied was a headshot
-- (GMod has no DMG_HEADSHOT bit, so the hit group is remembered from the trace)
function Infected:IsHeadshot( dmginfo )
	if self.m_lastDamageHeadshotTick == engine.TickCount() then return true end
	return false
end

-- Adjust incoming damage like Infected::TraceAttack
function Infected:AdjustDamage( dmginfo )
	if z_infected_invuln:GetBool() then
		dmginfo:SetDamage( 0 )
		return
	end

	local attacker = dmginfo:GetAttacker()
	if IsValid( attacker ) and attacker ~= self then
		self.m_lastAttacker = attacker
	end

	local thisTick = engine.TickCount()
	local isTraceHit = self.m_lastHitGroupTick == thisTick
	local isBullet = dmginfo:IsBulletDamage() or dmginfo:IsDamageType( DMG_BUCKSHOT )

	if not isTraceHit then
		-- not a trace attack (explosion, fire, melee without trace info)
		if not isBullet then self.m_lastHitGroup = HITGROUP_GENERIC end
	end

	if dmginfo:IsDamageType( DMG_BURN ) and isBullet then
		-- incendiary ammo
		self:Ignite( 30 )
	end

	-- shotgun hits are extra damaging if close - quadratically ramp up to max at point blank range
	if dmginfo:IsDamageType( DMG_BUCKSHOT ) and IsValid( attacker ) then
		local range = self:GetRangeTo( attacker )
		local maxRange = z_shotgun_bonus_damage_range:GetFloat()
		if range <= maxRange then
			local factor = 1 - range / maxRange
			factor = factor * factor
			local dmg = dmginfo:GetDamage()
			dmginfo:SetDamage( dmg + factor * dmg * ( z_shotgun_bonus_damage_multiplier:GetFloat() - 1 ) )
		end
	end

	if isTraceHit and self.m_lastHitGroup == HITGROUP_HEAD then
		self.m_lastDamageHeadshotTick = thisTick
	elseif isBullet and not dmginfo:IsDamageType( DMG_CLUB + DMG_SLASH ) then
		-- non-headshot damage is reduced on harder difficulty levels
		local cv = NON_HEAD_FACTOR[ Terror.GetDifficulty() ]
		if cv then dmginfo:ScaleDamage( cv:GetFloat() ) end
		dmginfo:ScaleDamage( z_non_head_damage_factor_multiplier:GetFloat() )
	end
end

--------------------------------------------------------------------------------------------------------------
-- AvoidNeighbors (infected.cpp) - steer away from nearby infected while following a path
--------------------------------------------------------------------------------------------------------------
function Terror.AvoidNeighbors( me, victim, followPath )
	local mover = me:GetLocomotionInterface()

	local nearVictimRange = 250
	if mover:IsClimbingOrJumping() or not mover:IsOnGround() or ( IsValid( victim ) and me:IsRangeLessThan( victim, nearVictimRange ) ) then
		return
	end

	-- don't avoid if we're approaching a bottleneck area or a ladder
	local neighbors = me:GetNeighbors()
	if #neighbors == 0 then return end

	if followPath and followPath:IsValid() then
		local feet = mover:GetFeet()
		local rangeAlong = 0
		local maxLookAheadRange = 750
		local bottleneckRange = -1

		followPath:MoveCursorToClosestPosition( feet )
		local segs = followPath:GetSegments()
		local i = followPath:GetCursorSegmentIndex()

		while segs[ i ] and rangeAlong < maxLookAheadRange do
			local s = segs[ i ]
			if s.ladder then
				bottleneckRange = ( s.pos - feet ):Length()
				break
			end

			local area = s.area
			if area and Terror.IsBottleneck( area ) then
				bottleneckRange = area:GetClosestPointOnArea( feet ):Distance( feet )
				break
			end

			rangeAlong = rangeAlong + ( s.length or 0 )
			i = i + 1
		end

		-- don't avoid as we approach a bottleneck
		if bottleneckRange > 0 and bottleneckRange < 300 then return end
	end

	local avoidance = Vector( 0, 0, 0 )
	local minDist = z_avoid_min_range:GetFloat()
	local maxDist = z_avoid_max_range:GetFloat()
	local maxDistSq = maxDist * maxDist
	local ooRange = 1 / ( maxDist - minDist )
	local myPos = me:GetPos()

	for _, them in ipairs( neighbors ) do
		if IsValid( them ) then
			local to = them:GetPos() - myPos
			local distSq = to:LengthSqr()
			if distSq < maxDistSq then
				local range = math.sqrt( distSq ) + 0.001
				to:Div( range )
				local power = ( range <= minDist ) and 1 or ( maxDist - range ) * ooRange
				avoidance:Sub( to * power )
			end
		end
	end

	if avoidance:LengthSqr() > 1 then
		avoidance:Normalize()
	end

	if not avoidance:IsZero() then
		mover:Approach( mover:GetFeet() + z_avoid_power:GetFloat() * avoidance, 1 )
	end
end
