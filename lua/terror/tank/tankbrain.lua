-- tankbrain.lua (server)
-- The Tank's AI (game/server/terror/zombieplayerbot/tank/tankbehavior/*). Shared by the l4d_tank NextBot and the
-- FakeClient bot (terror/tank/tankbot.lua). Both provide this actor interface:
--   me:TankChase( subject )   follow a path toward subject this tick, returns false if there's no path
--   me:TankApproach( pos )    move straight toward pos this tick
--   me:TankStop()             don't move this tick
--   me:TankIsOnLadder()       me:TankIsClimbing()      me:TankIsStuck()
--   me:TankInvalidatePath()   me:TankClearStuck()
--   me:NB_Event( name, ... )  forward events to the brain
-- and turns its view towards Tank.GetLookPos( me ) every tick, calling Tank.UpdateLookReply( me ) afterwards.

Terror = Terror or {}
Terror.Tank = Terror.Tank or {}
Terror.Actions = Terror.Actions or {}
local Tank = Terror.Tank
local cv = Tank.cv
local A = Terror.Actions

local tank_throw_loft_rate         = CreateConVar( "tank_throw_loft_rate", "0.01", FCVAR_CHEAT, "Beyond no-loft range, Tank adds this angle/distance when throwing" )
local tank_throw_max_loft_angle    = CreateConVar( "tank_throw_max_loft_angle", "30", FCVAR_CHEAT, "Maximum loft angle for Tank throw angle adjustment" )
local tank_throw_lead_time_factor  = CreateConVar( "tank_throw_lead_time_factor", "0.5", FCVAR_CHEAT, "How much to lead a moving target" )
local tank_throw_allow_range       = CreateConVar( "tank_throw_allow_range", "250", FCVAR_CHEAT, "How far away our victim must be before we'll try to throw debris at them" )
local tank_throw_min_interval      = CreateConVar( "tank_throw_min_interval", "8", FCVAR_CHEAT, "Minimum interval between Tank rock throws" )
local tank_throw_aim_error         = CreateConVar( "tank_throw_aim_error", "100", FCVAR_CHEAT, "Margin of error for Easy mode Tank rock throws" )
local tank_stuck_time_choose_new_target = CreateConVar( "tank_stuck_time_choose_new_target", "2", FCVAR_CHEAT )
local tank_stuck_visibility_tolerance_choose_new_target = CreateConVar( "tank_stuck_visibility_tolerance_choose_new_target", "5", FCVAR_CHEAT )
local tank_stuck_time_suicide      = CreateConVar( "tank_stuck_time_suicide", "10", FCVAR_CHEAT )
local tank_stuck_visibility_tolerance_suicide = CreateConVar( "tank_stuck_visibility_tolerance_suicide", "15", FCVAR_CHEAT )
local tank_visibility_tolerance_suicide = CreateConVar( "tank_visibility_tolerance_suicide", "60", FCVAR_CHEAT )
local tank_attack_on_spawn         = CreateConVar( "tank_attack_on_spawn", "0", FCVAR_ARCHIVE, "Tanks attack right away instead of waiting to be seen (L4D does this in finales)" )
local z_allow_ai_to_use_abilities  = CreateConVar( "z_allow_ai_to_use_abilities", "1", FCVAR_CHEAT )

-- IBody::LookAtPriorityType
local BORING, INTERESTING, IMPORTANT, CRITICAL = 0, 1, 2, 3
Tank.LOOK_BORING, Tank.LOOK_INTERESTING, Tank.LOOK_IMPORTANT, Tank.LOOK_CRITICAL = BORING, INTERESTING, IMPORTANT, CRITICAL

local ATTACK_RANGE = 50		-- TankBehavior opportunistic swing range
local CHASE_RANGE = 30

--------------------------------------------------------------------------------------------------------------
-- Looking (IBody::AimHeadTowards). 'target' is a position or an entity; 'reply' runs once we're looking at it.
--------------------------------------------------------------------------------------------------------------
function Tank.AimAt( me, target, priority, duration, reply )
	local now = CurTime()
	local l = me.m_tankLook
	if l and now < l.expire and priority < l.priority then return end
	if l and l.target == target and l.priority == priority and l.reply == reply then
		l.expire = now + duration
		return
	end
	me.m_tankLook = { target = target, priority = priority, expire = now + duration, reply = reply }
end

function Tank.GetLookPos( me )
	local l = me.m_tankLook
	if not l then return nil end
	if CurTime() >= l.expire then
		me.m_tankLook = nil
		return nil
	end
	local t = l.target
	if isvector( t ) then return t end
	if IsValid( t ) then return t:WorldSpaceCenter() end
	me.m_tankLook = nil
	return nil
end

function Tank.IsLookingAt( me, pos, cosTolerance )
	local to = pos - Tank.GetShootPos( me )
	to:Normalize()
	return to:Dot( Tank.GetAimVector( me ) ) >= ( cosTolerance or 0.95 )
end

function Tank.UpdateLookReply( me )
	local l = me.m_tankLook
	if not ( l and l.reply and not l.replied ) then return end
	local pos = Tank.GetLookPos( me )
	if pos and Tank.IsLookingAt( me, pos, 0.9 ) then
		l.replied = true
		l.reply( me )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Buttons
--------------------------------------------------------------------------------------------------------------
function Tank.PressFire( me )
	local weapon = me:IsPlayer() and me:GetActiveWeapon() or nil
	if Tank.ClawAttack( me, weapon ) and IsValid( weapon ) and weapon:GetClass() == "weapon_tank_claw" then
		weapon:SendWeaponAnim( ACT_VM_PRIMARYATTACK )
	end
end

-- Kill ourselves (stuck failsafe)
function Tank.Suicide( me )
	local pos = me:GetPos()
	MsgN( string.format( "Tank committing suicide at %.1f %.1f %.1f", pos.x, pos.y, pos.z ) )
	local info = DamageInfo()
	info:SetAttacker( me )
	info:SetInflictor( me )
	info:SetDamage( me:Health() + 1 )
	info:SetDamageType( DMG_BULLET )
	info:SetDamagePosition( me:WorldSpaceCenter() )
	me:TakeDamageInfo( info )
end

--------------------------------------------------------------------------------------------------------------
-- Vision: who can we see / who can see us (line of sight is symmetric; L4D ignores FOV and light here)
--------------------------------------------------------------------------------------------------------------
local VISION_INTERVAL = 0.2

local function LOSClear( from, to, me, them )
	local tr = util.TraceLine( { start = from, endpos = to, mask = MASK_BLOCKLOS, filter = { me, them } } )
	return not tr.Hit
end

function Tank.CanSee( me, them )
	local eye = Tank.GetShootPos( me )
	if LOSClear( eye, them:WorldSpaceCenter(), me, them ) then return true end
	return LOSClear( eye, Terror.GetEyePos( them ), me, them )
end

function Tank.UpdateVision( me )
	local now = CurTime()
	if ( me.m_tankVisionTime or 0 ) > now then return end
	me.m_tankVisionTime = now + VISION_INTERVAL

	local visible = {}
	local any = false
	Terror.ForEachTarget( function( t )
		if t ~= me and Tank.CanSee( me, t ) then
			visible[ t ] = true
			any = true
		end
	end )

	me.m_tankVisible = visible
	if any then me.m_tankLastSeen = now end
end

function Tank.IsVisible( me, them )
	return me.m_tankVisible ~= nil and me.m_tankVisible[ them ] == true
end

-- nil = never seen (VISION_NEVER_SEEN)
function Tank.GetTimeSinceVisible( me )
	return me.m_tankLastSeen and ( CurTime() - me.m_tankLastSeen ) or nil
end

function Tank.IsVisibleToTargets( me )
	local t = Tank.GetTimeSinceVisible( me )
	return t ~= nil and t <= VISION_INTERVAL * 1.5
end

-- INextBot::IsRangeLessThan: from our center to the nearest point of their bounds
function Tank.RangeTo( me, them )
	local center = me:WorldSpaceCenter()
	return center:Distance( them:NearestPoint( center ) )
end

-- CTerrorPlayer::ChooseVictim( CHOOSE_VICTIM_IGNORE_INCAP )
function Tank.ChooseVictim( me, current )
	local myPos = me:GetPos()
	local bestVis, bestVisD, best, bestD

	Terror.ForEachTarget( function( t )
		if t == me or Terror.IsIncapacitated( t ) then return end
		local d = t:GetPos():DistToSqr( myPos )
		if Tank.IsVisible( me, t ) and ( not bestVis or d < bestVisD ) then bestVis, bestVisD = t, d end
		if not best or d < bestD then best, bestD = t, d end
	end )

	local candidate = bestVis or best or Terror.GetClosestTarget( myPos )
	if not candidate then return nil end

	if candidate ~= current and IsValid( current ) and Terror.IsValidTarget( current ) then
		if Terror.IsIncapacitated( current ) and not Terror.IsIncapacitated( candidate ) then return candidate end

		local curVis, candVis = Tank.IsVisible( me, current ), Tank.IsVisible( me, candidate )
		if curVis and not candVis then return current end
		if curVis == candVis and candidate:GetPos():Distance( myPos ) > current:GetPos():Distance( myPos ) - 200 then
			return current
		end
	end

	return candidate
end

-- Start the boss approaching music for everyone (TankAttackMusic)
local function BossMusic()
	local music = Terror.Music
	if not ( music and music.OnBossApproaching ) then return end
	for _, ply in player.Iterator() do
		if not Tank.IsPlayerTank( ply ) then
			local ok, err = pcall( music.OnBossApproaching, ply )
			if not ok then ErrorNoHalt( "[L4D Tank] music: ", err, "\n" ) end
		end
	end
end

--------------------------------------------------------------------------------------------------------------
-- TankRage: roar after flattening someone
--------------------------------------------------------------------------------------------------------------
local TankRage = NB.DefineAction( "TankRage" )
A.TankRage = TankRage

function TankRage:Init( victim, incap )
	self.m_victim = victim
	self.m_incap = incap
end

function TankRage:OnStart( me, prior )
	self.m_giveUpAt = CurTime() + 2
	return self:Continue()
end

function TankRage:Update( me, interval )
	local now = CurTime()

	if not self.m_endTime then
		-- wait for the ground pound / swing to finish
		if Tank.IsFrozen( me ) or Tank.IsSwinging( me ) or Tank.IsThrowing( me ) then
			if now > self.m_giveUpAt then return self:Done( "Couldn't rage" ) end
			return self:Continue()
		end

		local act = "ACT_TERROR_RAGE_AT_ENEMY"
		if ( self.m_incap or Tank.GetDifficulty() == "Easy" ) and Tank.HasActivity( me, "ACT_TERROR_RAGE_AT_KNOCKDOWN" ) then
			act = "ACT_TERROR_RAGE_AT_KNOCKDOWN"
		end

		local duration = Tank.PlayMain( me, act )
		if not duration or duration <= 0 then return self:Done( "No rage animation" ) end

		Tank.SetFrozen( me, true )
		self.m_endTime = now + duration
		Tank.Vocalize( me, "HulkZombie.Yell" )
	end

	me:TankStop()

	-- look towards the source of our rage
	if IsValid( self.m_victim ) then
		Tank.AimAt( me, self.m_victim, CRITICAL, 0.2 )
	end

	if now >= self.m_endTime then return self:Done( "Finished raging" ) end
	return self:Continue()
end

function TankRage:OnEnd( me, nextAction )
	if self.m_endTime and not me.m_tankDying then
		Tank.SetFrozen( me, false )
		Tank.StopMain( me )
	end
end

--------------------------------------------------------------------------------------------------------------
-- TankAttack
--------------------------------------------------------------------------------------------------------------
local TankAttack = NB.DefineAction( "TankAttack" )
A.TankAttack = TankAttack

function TankAttack:Init()
	self.m_attackTimer = NB.IntervalTimer()
	self.m_stuckTimer = NB.IntervalTimer()
	self.m_throwTimer = NB.CountdownTimer()
	self.m_victimTimer = NB.CountdownTimer()
	self.m_throwAimError = 0
end

function TankAttack:OnStart( me, prior )
	self.m_attackTimer:Start()
	self.m_stuckTimer:Invalidate()
	self.m_throwTimer:Invalidate()
	self:UpdateThrowAimError()

	me.m_tankAttacking = true
	-- attacking only counts once there's someone to attack (ai_ignoreplayers, notarget, ...)
	if not me.m_tankActive and ( Tank.IsVisibleToTargets( me ) or Terror.GetClosestTarget( me:GetPos() ) ) then
		Tank.Activate( me )
	end
	if me.m_tankActive then BossMusic() end

	return self:Continue()
end

function TankAttack:OnEnd( me, nextAction )
	me.m_tankVictim = nil
end

function TankAttack:UpdateThrowAimError()
	if Tank.GetDifficulty() ~= "Easy" then
		self.m_throwAimError = 0
	else
		self.m_throwAimError = math.Rand( -math.pi, math.pi ) * 0.5
	end
end

function TankAttack:TryToThrowRock( me, victim )
	if not z_allow_ai_to_use_abilities:GetBool() then return end

	-- on easier settings, don't immediately throw a rock when we start our attack - wait a bit
	local diff = Tank.GetDifficulty()
	if ( diff == "Easy" or diff == "Normal" ) and self.m_attackTimer:IsLessThan( 10 ) then return end

	-- if we just threw a rock, wait for a bit
	if not self.m_throwTimer:IsElapsed() then
		if Tank.IsThrowing( me ) then
			-- "loft" our aim for far away targets
			local range = me:GetPos():Distance( victim:GetPos() )
			local loftAngle = math.min( range * tank_throw_loft_rate:GetFloat(), tank_throw_max_loft_angle:GetFloat() )

			local lead
			if diff ~= "Easy" then
				-- estimate time to reach them, and lead the victim
				local leadTime = tank_throw_lead_time_factor:GetFloat() + range / math.max( cv.throw_force:GetFloat(), 1 )
				lead = victim:GetVelocity() * leadTime
				lead.z = 0
			else
				-- Easy mode aims in an arc around the victim
				local to = victim:GetPos() - me:GetPos()
				local ang = to:Angle()
				local right, up = ang:Right(), ang:Up()
				local s, c = math.sin( self.m_throwAimError ), math.cos( self.m_throwAimError )
				lead = ( right * s + up * c ) * tank_throw_aim_error:GetFloat()
			end

			local aim = victim:WorldSpaceCenter() + Vector( lead.x, lead.y, lead.z + range * math.tan( math.rad( loftAngle ) ) )
			Tank.AimAt( me, aim, CRITICAL, 0.3 )
			me:TankClearStuck()
		end
		return
	end

	if me:IsPlayer() and me:Crouching() then return end
	if not Tank.IsOnGround( me ) or me:TankIsClimbing() then return end

	-- if victim is incapacitated, don't throw rocks at them, just pound them
	if Terror.IsIncapacitated( victim ) then return end

	-- too close to rock them
	if Tank.RangeTo( me, victim ) < tank_throw_allow_range:GetFloat() then return end

	-- if victim is not visible to us, don't throw yet
	if not Tank.IsVisible( me, victim ) then return end

	if Tank.IsThrowReady( me ) and Tank.IsLookingAt( me, victim:WorldSpaceCenter(), 0.95 ) then
		if Tank.ThrowStart( me ) then
			self.m_throwTimer:Start( tank_throw_min_interval:GetFloat() )
			self:UpdateThrowAimError()
			me:TankClearStuck()
		end
	end
end

function TankAttack:Update( me, interval )
	if cv.stuck_failsafe:GetBool() then
		if me:TankIsClimbing() then
			me:TankClearStuck()
			self.m_stuckTimer:Invalidate()
		elseif me:TankIsStuck() and not self.m_stuckTimer:HasStarted() then
			self.m_stuckTimer:Start()
		end

		local suicide = false
		local sinceVisible = Tank.GetTimeSinceVisible( me )

		if self.m_stuckTimer:HasStarted() then
			local stuckFor = self.m_stuckTimer:GetElapsedTime()
			if stuckFor > tank_stuck_time_choose_new_target:GetFloat() and sinceVisible and sinceVisible < tank_stuck_visibility_tolerance_choose_new_target:GetFloat() then
				-- stuck only a bit and we've seen them - try a new victim
				self.m_stuckTimer:Invalidate()
				me:TankInvalidatePath()
				me.m_tankVictim = nil
				self.m_victimTimer:Invalidate()
			elseif stuckFor > tank_stuck_time_suicide:GetFloat() and ( not sinceVisible or sinceVisible > tank_stuck_visibility_tolerance_suicide:GetFloat() ) then
				suicide = true
			end
		end

		if sinceVisible and sinceVisible > tank_visibility_tolerance_suicide:GetFloat() then
			suicide = true
		end

		if suicide then
			self.m_stuckTimer:Invalidate()
			Tank.Suicide( me )
			return self:Done( "Killing self" )
		end
	end

	local victim = me.m_tankVictim

	-- if we're on a ladder, just follow our path until we're off of it
	if me:TankIsOnLadder() and IsValid( victim ) then
		me:TankChase( victim )
		return self:Continue()
	end

	-- select our victim... but don't change victims mid rock throw
	if not Tank.IsThrowing( me ) and ( self.m_victimTimer:IsElapsed() or not ( IsValid( victim ) and Terror.IsValidTarget( victim ) ) ) then
		self.m_victimTimer:Start( 0.3 )
		victim = Tank.ChooseVictim( me, victim )
		me.m_tankVictim = victim
	end

	if IsValid( victim ) and Terror.IsAlive( victim ) then
		self:TryToThrowRock( me, victim )
		if not IsValid( me ) or me.m_tankDying then return self:Continue() end

		-- watch our victim
		Tank.AimAt( me, victim, IMPORTANT, 0.2 )

		if Tank.IsThrowing( me ) or Tank.IsFrozen( me ) then
			me:TankStop()
		elseif Tank.RangeTo( me, victim ) > CHASE_RANGE then
			-- get them!
			if not me:TankChase( victim ) then
				-- no valid path - just move directly towards them
				me:TankApproach( victim:GetPos() )
			end
		else
			me:TankStop()
		end
	else
		me:TankStop()
	end

	return self:Continue()
end

function TankAttack:OnMoveToSuccess( me )
	self.m_stuckTimer:Invalidate()
	return self:TryContinue()
end

function TankAttack:OnMoveToFailure( me )
	if not self.m_stuckTimer:HasStarted() then self.m_stuckTimer:Start() end
	return self:TryContinue()
end

function TankAttack:OnStuck( me )
	if not self.m_stuckTimer:HasStarted() then self.m_stuckTimer:Start() end
	return self:TryContinue()
end

function TankAttack:OnUnStuck( me )
	self.m_stuckTimer:Invalidate()
	return self:TryContinue()
end

function TankAttack:OnInjured( me, info )
	if info and info:IsDamageType( DMG_BURN ) then self.m_stuckTimer:Invalidate() end
	return self:TryToSustain()
end

function TankAttack:OnContact( me, other )
	if IsValid( other ) and other:IsPlayer() then
		self.m_stuckTimer:Invalidate()
		if Terror.IsValidTarget( other ) and not Terror.IsIncapacitated( other ) then
			me.m_tankVictim = other
			self.m_victimTimer:Start( 0.3 )
		end
	end
	return self:TryToSustain()
end

function TankAttack:OnShoved( me )
	self.m_stuckTimer:Invalidate()
	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
-- TankIdle: the Tank has not yet seen any victims
--------------------------------------------------------------------------------------------------------------
local TankIdle = NB.DefineAction( "TankIdle" )
A.TankIdle = TankIdle

function TankIdle:Update( me, interval )
	-- we care more that a victim saw me than I saw a victim
	if Tank.IsVisibleToTargets( me ) then
		return self:ChangeTo( TankAttack:New(), "We see a victim!" )
	end

	me:TankStop()
	return self:Continue()
end

function TankIdle:OnInjured( me, info )
	local attacker = info and info:GetAttacker()
	if Terror.IsValidTarget( attacker ) then
		return self:TryChangeTo( TankAttack:New(), NB.RESULT_CRITICAL, "Ouch!" )
	end
	return self:TryToSustain()
end

function TankIdle:OnContact( me, other )
	if Terror.IsValidTarget( other ) then
		return self:TryChangeTo( TankAttack:New(), NB.RESULT_CRITICAL, "Don't touch me!" )
	end
	return self:TryToSustain()
end

function TankIdle:OnShoved( me )
	return self:TryChangeTo( TankAttack:New(), NB.RESULT_CRITICAL, "Don't push me!" )
end

--------------------------------------------------------------------------------------------------------------
-- TankBehavior: the root action
--------------------------------------------------------------------------------------------------------------
local TankBehavior = NB.DefineAction( "TankBehavior" )
A.TankBehavior = TankBehavior

function TankBehavior:InitialContainedAction( me )
	if tank_attack_on_spawn:GetBool() or me.m_tankAttackOnSpawn then
		return TankAttack:New()
	end
	-- wait around until a victim sees me, hurts me, etc
	return TankIdle:New()
end

function TankBehavior:Update( me, interval )
	if me.m_tankDying then return self:Continue() end

	Tank.UpdateVision( me )

	-- opportunistically swipe at victims (but not while climbing a ladder)
	if not me:TankIsOnLadder() and Tank.CanSwing( me ) and not Tank.IsFrozen( me ) then
		local victim = me.m_tankVictim
		if not ( IsValid( victim ) and Terror.IsValidTarget( victim ) ) then
			victim = Terror.GetClosestTarget( me:GetPos(), ATTACK_RANGE + 64, function( t ) return Tank.IsVisible( me, t ) end )
		end

		-- don't swing unless we can actually hit them
		if victim and Tank.RangeTo( me, victim ) < ATTACK_RANGE and Tank.CanSee( me, victim ) then
			-- look at our victim for the duration of the attack
			local duration = Terror.IsIncapacitated( victim ) and cv.ground_pound_duration:GetFloat() or ( cv.windup_time:GetFloat() + cv.swing_duration:GetFloat() )
			Tank.AimAt( me, victim, IMPORTANT, duration )
			Tank.PressFire( me )
		end
	end

	return self:Continue()
end

local function IsDoor( cls )
	return string.sub( cls, 1, 9 ) == "prop_door" or string.sub( cls, 1, 9 ) == "func_door"
end

function TankBehavior:OnContact( me, other )
	if not IsValid( other ) or me.m_tankDying then return self:TryContinue() end
	local cls = other:GetClass()

	if Tank.IsBreakable( other ) and other:GetMoveType() ~= MOVETYPE_VPHYSICS or IsDoor( cls ) then
		-- if we don't look at the door and break it, we're stuck...
		Tank.AimAt( me, other:WorldSpaceCenter(), CRITICAL, 1, Tank.PressFire )
		return self:TryContinue()
	end

	local prop = other
	if other:GetMoveType() ~= MOVETYPE_VPHYSICS and cls == "prop_dynamic" and IsValid( other:GetParent() ) then
		prop = other:GetParent()	-- the glass in a car
	end

	if prop:GetMoveType() == MOVETYPE_VPHYSICS and not prop:IsPlayer() and not prop:IsNPC() then
		local phys = prop:GetPhysicsObject()
		if IsValid( phys ) then
			local mass = phys:GetMass()
			if mass < 25 then
				-- knock small objects aside when moving through them
				local force = prop:GetPos() - me:GetPos()
				force.z = 0
				force:Normalize()
				force.z = 0.4
				phys:ApplyForceCenter( force * mass * 1000 )
				phys:AddAngleVelocity( VectorRand():GetNormalized() * 1000 )
			else
				-- slug large physics props around
				Tank.PressFire( me )
			end
		end
		return self:TryContinue()
	end

	if me:TankIsOnLadder() then
		-- knock away players when climbing ladders
		if other:IsPlayer() and not other:IsFlagSet( FL_FROZEN ) and not other:IsFlagSet( FL_ATCONTROLS ) then
			local force = other:GetPos() - me:GetPos()
			if other:GetMoveType() == MOVETYPE_LADDER then
				other:SetMoveType( MOVETYPE_WALK )
			end
			force.z = 0
			force:Normalize()
			force.z = 0.4
			other:SetVelocity( force * 400 )
		end
	elseif other:IsPlayer() or other:IsNPC() or other:IsNextBot() then
		if not Tank.IsTank( other ) then
			-- attack actors in our way
			Tank.AimAt( me, other, IMPORTANT, 1, Tank.PressFire )
		end
	end

	return self:TryContinue()
end

function TankBehavior:OnTankAttackSuccess( me, victim, incap )
	if me.m_tankDying or me:TankIsOnLadder() then return self:TryContinue() end
	return self:TrySuspendFor( TankRage:New( victim, incap ), NB.RESULT_IMPORTANT, "Rage!" )
end

-- Create the brain for a Tank actor
function Tank.CreateBrain( me )
	return NB.CreateBehavior( TankBehavior:New(), "TankBehavior" )
end
