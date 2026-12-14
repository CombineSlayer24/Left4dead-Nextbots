-- infectedattack.lua
-- Port of game/server/terror/zombiebot/infected/infectedattack.cpp / .h
-- Author of the original: Michael Booth, May 2006 - Copyright (c) 2006 Turtle Rock Studios, Inc.
--
-- Actions defined here:
--   InfectedAttack  - Enraged and attacking
--   ChaseVictim     - Run them down
--   LostVictim      - We lost our chase subject - stop running
--   PunchVictim     - Hit them!

Terror = Terror or {}
Terror.Actions = Terror.Actions or {}

local CVAR_FLAGS = bit.bor( FCVAR_CHEAT, FCVAR_ARCHIVE )

local z_attack_min_range           = CreateConVar( "z_attack_min_range", "10", CVAR_FLAGS )
local z_attack_max_range           = CreateConVar( "z_attack_max_range", "20", CVAR_FLAGS )
local z_attack_on_the_run_range    = CreateConVar( "z_attack_on_the_run_range", "35", CVAR_FLAGS )
local z_attack_interval            = CreateConVar( "z_attack_interval", "1", CVAR_FLAGS )
local z_attack_change_target_range = CreateConVar( "z_attack_change_target_range", "100", CVAR_FLAGS )
local z_debug_cull                 = CreateConVar( "z_debug_cull", "0", CVAR_FLAGS )
local z_debug_stuck                = CreateConVar( "z_debug_stuck", "0", CVAR_FLAGS )
local z_destroy_on_attack          = CreateConVar( "z_destroy_on_attack", "0", CVAR_FLAGS, "When an infected starts punching its victim, destroy it. Useful for demos." )
local z_shove_friend_speed         = CreateConVar( "z_shove_friend_speed", "130", CVAR_FLAGS )
local z_attack_infected_it_damage  = CreateConVar( "z_attack_infected_it_damage", "10", CVAR_FLAGS, "Damage done per claw hit by infected on other infected who are IT" )

-- extern ConVars (defined in other C++ files: infected.cpp, infectedwander.cpp, director.cpp, zombiemanager.cpp)
local z_no_cull                       = CreateConVar( "z_no_cull", "1", CVAR_FLAGS, "If nonzero, stuck unseen infected are not culled (GMod: no Director to respawn them, so default on)" )
local z_force_attack_from_sound_range = CreateConVar( "z_force_attack_from_sound_range", "750", CVAR_FLAGS )
local z_door_pound_damage             = CreateConVar( "z_door_pound_damage", "60", CVAR_FLAGS )
local z_prevent_burrowing             = CreateConVar( "z_prevent_burrowing", "1", CVAR_FLAGS, "Use extra tracelines to prevent burrowing zombies" )
local z_breakable_damage              = CreateConVar( "z_breakable_damage", "4", CVAR_FLAGS )
local z_attack_incapacitated_damage   = CreateConVar( "z_attack_incapacitated_damage", "10", CVAR_FLAGS )

-- GMod: doors have no breakable prop_data health, so pounding accumulates against this
local z_door_health = CreateConVar( "z_door_health", "600", CVAR_FLAGS, "Pound damage a door absorbs before the infected break it (GMod)" )
local z_door_debris_time = CreateConVar( "z_door_debris_time", "30", CVAR_FLAGS, "Seconds a broken door stays on the ground before it is removed, 0 = keep (GMod)" )

local MOTION_CONTROLLED_XY = NB.MOTION_CONTROLLED_XY

--------------------------------------------------------------------------------------------------------------
-- Local helpers
--------------------------------------------------------------------------------------------------------------

-- CBaseEntity::MyCombatCharacterPointer() equivalent
local function IsCharacter( ent )
	return ent:IsPlayer() or ent:IsNPC() or ent:IsNextBot()
end

-- INextBot::IsRangeLessThan( CBaseEntity * ) measures from our hull to the subject's hull, not origin to origin
local function GetHullRangeTo( me, subject )
	local botPos = me:NearestPoint( subject:WorldSpaceCenter() )
	return subject:NearestPoint( botPos ):Distance( botPos )
end

local function IsHullRangeLessThan( me, subject, range )
	return GetHullRangeTo( me, subject ) < range
end

local function IsHullRangeGreaterThan( me, subject, range )
	return GetHullRangeTo( me, subject ) > range
end

-- Infected flags that may not exist in the GMod port (INFECTED_FLAG_FLEE, _CRAWL_MOVE, _MOB_MEMBER, _UNDISTRACTABLE)
local function HasFlag( me, name )
	local flag = Terror[ name ]
	return flag ~= nil and me:HasInfectedFlags( flag )
end

local function GetGender( ent )
	if IsValid( ent ) and ent.GetGender then return ent:GetGender() end
	return nil
end

local function IsClownOrJimmy( ent )
	local g = GetGender( ent )
	return g == "clown" or g == "jimmy"
end

-- InfectedAlert::AlertCauseType - use the constants of the ported action if it defines them
local function AlertCause( name, default )
	local A = Terror.Actions.InfectedAlert
	return ( A and A[ name ] ) or default
end

-- prop_door_rotating states (DoorState_t)
local DOOR_STATE_CLOSED = 0
local DOOR_STATE_OPEN = 2

local function IsPropDoor( ent )
	return ent:GetClass() == "prop_door_rotating" or string.StartWith( ent:GetClass(), "prop_door" )
end

local function IsFuncDoor( ent )
	return string.StartWith( ent:GetClass(), "func_door" )
end

local function IsAnyDoor( ent )
	return IsPropDoor( ent ) or IsFuncDoor( ent )
end

local function GetDoorState( door )
	return door:GetInternalVariable( "m_eDoorState" ) or DOOR_STATE_CLOSED
end

local function IsDoorLocked( door )
	local locked = door:GetInternalVariable( "m_bLocked" )
	return locked == true or locked == 1
end

-- Is this door (still) shut, i.e. something to pound on?
local function IsDoorShut( door )
	if door.m_infectedDoorBroken then return false end
	if IsPropDoor( door ) then
		return GetDoorState( door ) == DOOR_STATE_CLOSED
	end
	return IsDoorLocked( door )
end

-- CPropDoorRotatingBreakable::Event_Killed: open the area portals, throw the door off its hinges and remove it.
-- GMod doors can't be killed and map logic may still reference them, so hide the door and throw a physics copy.
local function BreakPropDoor( door, attacker, push )
	if door.m_infectedDoorBroken then return end
	door.m_infectedDoorBroken = true

	local pos, ang = door:GetPos(), door:GetAngles()

	-- opening keeps the area portals the door controls open; locking stops anyone closing them on a door that isn't there
	door:Input( "Unlock" )
	door:Input( "OpenAwayFrom", attacker, attacker, "!activator" )
	door:Input( "Lock" )
	door:SetNoDraw( true )
	door:DrawShadow( false )
	door:SetNotSolid( true )
	local doorPhys = door:GetPhysicsObject()
	if IsValid( doorPhys ) then doorPhys:EnableCollisions( false ) end

	-- _override skips prop_data's "can't be physics" check on door models
	local debris = ents.Create( "prop_physics_override" )
	if not IsValid( debris ) then return end

	local dir = push:GetNormalized()
	debris:SetModel( door:GetModel() )
	debris:SetPos( pos + dir * 10 )	-- offset some so it isn't spawned stuck in the frame
	debris:SetAngles( ang )
	debris:SetSkin( door:GetSkin() )
	for _, group in ipairs( door:GetBodyGroups() ) do debris:SetBodygroup( group.id, door:GetBodygroup( group.id ) ) end
	debris:SetMaterial( door:GetMaterial() )
	debris:SetColor( door:GetColor() )
	debris:SetRenderMode( door:GetRenderMode() )
	debris:Spawn()
	debris:SetCollisionGroup( COLLISION_GROUP_DEBRIS )

	local phys = debris:GetPhysicsObject()
	if not IsValid( phys ) then debris:Remove() return end

	phys:Wake()
	phys:SetVelocity( dir * 300 )	-- capped like the L4D2 break force so it doesn't go spinning off

	-- PhysBreakSound
	local surface = util.GetSurfaceData( util.GetSurfaceIndex( phys:GetMaterial() ) )
	local breakSound = surface and surface.breakSound
	debris:EmitSound( breakSound and breakSound ~= "" and breakSound or "Wood_Plank.Break" )

	local lifetime = z_door_debris_time:GetFloat()
	if lifetime > 0 then SafeRemoveEntityDelayed( debris, lifetime ) end
end

-- the Tank's claw and rocks knock doors off their hinges too
Terror.BreakPropDoor = BreakPropDoor

--------------------------------------------------------------------------------------------------------------
-- INextBot immobile status (nextbotinterface.cpp) - not provided by the entity, so tracked here
--------------------------------------------------------------------------------------------------------------
local IMMOBILE_SPEED_THRESHOLD = 30.0	-- INextBot::GetImmobileSpeedThreshold

local function ClearImmobileStatus( me )
	if me.ClearImmobileStatus then return me:ClearImmobileStatus() end
	me.m_atkImmobileTimer = me.m_atkImmobileTimer or NB.IntervalTimer()
	me.m_atkImmobileTimer:Invalidate()
	me.m_atkImmobileAnchor = me:GetPos()
end

local function UpdateImmobileStatus( me )
	if me.IsImmobile then return end	-- the entity tracks this itself

	me.m_atkImmobileTimer = me.m_atkImmobileTimer or NB.IntervalTimer()
	me.m_atkImmobileCheckTimer = me.m_atkImmobileCheckTimer or NB.CountdownTimer()
	me.m_atkImmobileAnchor = me.m_atkImmobileAnchor or me:GetPos()

	if me.m_atkImmobileCheckTimer:IsElapsed() then
		me.m_atkImmobileCheckTimer:Start( 1.0 )

		-- if we haven't moved farther than this in 1 second, we're immobile
		if me:GetPos():DistToSqr( me.m_atkImmobileAnchor ) > IMMOBILE_SPEED_THRESHOLD * IMMOBILE_SPEED_THRESHOLD then
			-- moved far enough, not immobile
			me.m_atkImmobileAnchor = me:GetPos()
			me.m_atkImmobileTimer:Invalidate()
		elseif not me.m_atkImmobileTimer:HasStarted() then
			-- haven't escaped our anchor - we are immobile
			me.m_atkImmobileTimer:Start()
		end
	end
end

local function IsImmobile( me )
	if me.IsImmobile then return me:IsImmobile() end
	return me.m_atkImmobileTimer ~= nil and me.m_atkImmobileTimer:HasStarted()
end

local function GetImmobileDuration( me )
	if me.GetImmobileDuration then return me:GetImmobileDuration() end
	return me.m_atkImmobileTimer and me.m_atkImmobileTimer:GetElapsedTime() or 0
end

--------------------------------------------------------------------------------------------------------------
-- Gesture layer (AddGesture / IsPlayingGesture / RemoveGesture of ACT_TERROR_ATTACK)
--------------------------------------------------------------------------------------------------------------
local ATTACK_GESTURE = "ACT_TERROR_ATTACK"

local function IsPlayingAttackGesture( me )
	local layer = me.m_attackGestureLayer
	if not layer or not me:IsValidLayer( layer ) then return false end
	return me:GetLayerSequence( layer ) == me.m_attackGestureSeq and me:GetLayerCycle( layer ) < 1.0
end

local function GetAttackGestureCycle( me )
	if not IsPlayingAttackGesture( me ) then return nil end
	return me:GetLayerCycle( me.m_attackGestureLayer )
end

local function AddAttackGesture( me )
	if not me.AddGestureSequence then return false end
	local seq = me:GetBodyInterface():SelectAnimationSequence( ATTACK_GESTURE )
	if seq < 0 then return false end
	me.m_attackGestureLayer = me:AddGestureSequence( seq, true )
	me.m_attackGestureSeq = seq
	return true
end

local function RemoveAttackGesture( me )
	if IsPlayingAttackGesture( me ) then
		me:RemoveLayer( me.m_attackGestureLayer )
	end
	me.m_attackGestureLayer = nil
end

-- cycle at which a running (gesture) swing lands if the model has no AE_ATTACK_HIT for the layer
local GESTURE_HIT_CYCLE = 0.45

--------------------------------------------------------------------------------------------------------------
-- InfectedPathCost (infected.h) for a common infected
--------------------------------------------------------------------------------------------------------------
local function InfectedPathCost( me )
	local mover = me:GetLocomotionInterface()
	local climbPreference = me.GetClimbingPreference and me:GetClimbingPreference() or 1.0
	local climbAversionFactor = 1.0 - climbPreference
	local maxJumpHeight = mover:GetMaxJumpHeight()

	return function( area, fromArea, ladder, elevator, length )
		-- check if we can use this area
		if not mover:IsAreaTraversable( area ) then
			return -1.0
		end

		if not fromArea then
			-- first area in path, no cost
			return 0.0
		end

		-- compute distance traveled along path so far
		local range

		if IsValid( ladder ) then
			local ladderCostFactor = 5.0 + climbAversionFactor * 5.0

			-- much slower to go down a ladder than to just jump
			if area:GetCenter().z < fromArea:GetCenter().z then
				ladderCostFactor = ladderCostFactor * 3.0
			end

			range = ladderCostFactor * ladder:GetLength()
		else
			local deltaZ = fromArea:ComputeAdjacentConnectionHeightChange( area )

			if deltaZ > maxJumpHeight then
				-- too high to jump
				return -1.0
			end

			-- 'range' is cost of moving between these areas
			range = ( length and length > 0 ) and length or area:GetCenter():Distance( fromArea:GetCenter() )

			-- dropping down is free
			if deltaZ < 0 then deltaZ = 0 end

			-- jumping up to ledges takes time - incur additional cost
			local minClimb = 24.0
			local costAtMaxClimb = 1.0 + 3.0 * climbAversionFactor
			if deltaZ >= minClimb then
				deltaZ = deltaZ * costAtMaxClimb
			end

			-- include between-area link cost
			local deltaZAbs = math.abs( deltaZ )
			if deltaZAbs > 3.0 then
				range = range + deltaZAbs
			end

			-- L4D NAV_BREAKABLEWALL attribute and special-infected hiding desires don't exist in GMod
		end

		-- GMod: no per-area infected population count, so the "teammates in the way" cost is dropped
		return range + fromArea:GetCostSoFar()
	end
end

--------------------------------------------------------------------------------------------------------------
-- Helper functions for the clown/jimmy
-- L4D parents an info_goal_infected_chase to the clown which lures other commons after him.
-- GMod: an info_target is parented instead, and it periodically emits a "SeekAndDestroy" reaction
-- sound (see ChaseVictim:Update) which InfectedAttack/InfectedWander OnSound handle exactly like L4D.
-- The "clown" zombat music suffix has no equivalent and is dropped.
--------------------------------------------------------------------------------------------------------------
local ATTRACT_GOAL_INTERVAL = 1.0

local function CreateAttractGoal( me )
	-- Don't create an attract goal if I'm part of a mob. We don't want to redirect all of the
	-- other mob members to follow us, we want them to go on and attack their intended victim.
	if IsClownOrJimmy( me ) and not HasFlag( me, "INFECTED_FLAG_MOB_MEMBER" ) then
		if not IsValid( me.m_attractGoal ) then
			local target = ents.Create( "info_target" )
			if IsValid( target ) then
				target:SetPos( me:WorldSpaceCenter() )
				target:Spawn()
				target:SetParent( me )
				me:DeleteOnRemove( target )
				me.m_attractGoal = target
				me.m_attractGoalTimer = NB.CountdownTimer()
			end
		end
	end
end

local function DestroyAttractGoal( me )
	if IsClownOrJimmy( me ) then
		if IsValid( me.m_attractGoal ) then
			me.m_attractGoal:Remove()
		end
		me.m_attractGoal = nil
	end
end

local function UpdateAttractGoal( me )
	local goal = me.m_attractGoal
	if IsValid( goal ) and me.m_attractGoalTimer:IsElapsed() then
		me.m_attractGoalTimer:Start( ATTRACT_GOAL_INTERVAL )
		Terror.BroadcastSound( goal, goal:GetPos(), { Reaction = "SeekAndDestroy" }, z_force_attack_from_sound_range:GetFloat() )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Is any target's area potentially visible from the given area? (TerrorNavArea::IsPotentiallyVisibleToSurvivorTeam)
local function IsPotentiallyVisibleToTargets( area )
	local visible = false
	Terror.ForEachTarget( function( ent )
		local theirArea = Terror.GetLastKnownArea( ent )
		if theirArea and ( theirArea == area or area:IsPotentiallyVisible( theirArea ) ) then
			visible = true
			return false
		end
	end )
	return visible
end

-- CDirectorTacticalServices::IsVisibleToTeam( me, TEAM_SURVIVOR )
local function IsVisibleToTargets( me )
	return me:HasBeenSeenBySurvivors() and me:GetTimeSinceVisibleToSurvivor() < 1.0
end

local function DrawStuckDebug( me, victim, r, g, b )
	local victimPos = IsValid( victim ) and victim:GetPos() or vector_origin
	debugoverlay.Sphere( me:GetPos(), 5.0, 60.0, Color( r, g, b ), true )
	debugoverlay.Sphere( victimPos, 5.0, 60.0, Color( 255, 255, 0 ), true )
	debugoverlay.Line( me:GetPos(), victimPos, 60.0, Color( 255, 255, 255 ), true )
end

--------------------------------------------------------------------------------------------------------------
-- Action classes (declared up front so they can reference each other)
--------------------------------------------------------------------------------------------------------------
local InfectedAttack = NB.DefineAction( "InfectedAttack" )
Terror.Actions.InfectedAttack = InfectedAttack

local ChaseVictim = NB.DefineAction( "ChaseVictim" )
Terror.Actions.ChaseVictim = ChaseVictim

local LostVictim = NB.DefineAction( "LostVictim" )
Terror.Actions.LostVictim = LostVictim

local PunchVictim = NB.DefineAction( "PunchVictim" )
Terror.Actions.PunchVictim = PunchVictim


--------------------------------------------------------------------------------------------------------------
--------------------------------------------------------------------------------------------------------------
-- ChaseVictim - Run them down
--------------------------------------------------------------------------------------------------------------
function ChaseVictim:Init( parent )
	self.m_attackAction = parent

	self.m_chasePath = NB.ChasePath()

	self.m_attackTimer = NB.CountdownTimer()
	self.m_doorUseTimer = NB.CountdownTimer()
	self.m_rageTimer = NB.CountdownTimer()

	-- GMod: tracks a running swing so it lands exactly once (anim event or cycle fallback)
	self.m_swingPending = false
end

function ChaseVictim:IsAbleToBlockMovementOf( me, botInMotion )
	return not self.m_chasePath:IsValid()
end

--------------------------------------------------------------------------------------------------------------
function ChaseVictim:OnStart( me, priorAction )
	self.m_chasePath:SetCostFunction( InfectedPathCost( me ) )

	if IsClownOrJimmy( me ) then
		-- As a clown, when I start running around mad, I annoy other infected and they
		-- follow me. So look and see if I have yet to create the info_infected_goal and
		-- create it if I have not.

		-- Firstly, do not do this unless I'm going to run pretty far to get to my victim
		-- otherwise we'll effectively pull off any commons that may be attacking right now.
		local victim = self.m_attackAction:GetVictim()

		if victim == nil or me:GetRangeSquaredTo( victim ) > 360.0 * 360.0 then
			CreateAttractGoal( me )
		end
	end

	ClearImmobileStatus( me )
	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function ChaseVictim:Update( me, interval )
	local mover = me:GetLocomotionInterface()
	local body = me:GetBodyInterface()
	local vision = me:GetVisionInterface()

	local victim = self.m_attackAction:GetVictim()

	-- attack the IT victim, unless we are chasing a Pipe Bomb
	-- GMod: there is no Boomer vomit / IT state, so there is never a closer IT character to switch to

	-- if we lost our victim, we're done
	if victim == nil then
		return self:ChangeTo( LostVictim:New(), "Victim pointer is NULL" )
	end

	-- if our victim is dead, we're done
	if IsCharacter( victim ) and not Terror.IsAlive( victim ) then
		return self:ChangeTo( LostVictim:New(), "Victim died" )
	end

	-- a fellow infected is only a victim while it is IT (covered in Boomer bile / a vomit jar)
	if victim.L4DBiledUntil and victim.L4DBiledUntil <= CurTime() and not Terror.IsValidTarget( victim ) then
		return self:ChangeTo( LostVictim:New(), "Victim is no longer IT" )
	end

	UpdateImmobileStatus( me )
	UpdateAttractGoal( me )

	--
	-- If I've been stuck for too long, cull me
	-- We do this here so we don't get culled if we're banging on a door, etc.
	-- We use Infected::IsImmobile() since the stuck duration of chasePath
	-- gets reset every repath.
	--
	local maxStuckTime = 3.0
	if not z_no_cull:GetBool() and IsImmobile( me ) and GetImmobileDuration( me ) > maxStuckTime then
		local area = me:GetLastKnownArea()
		if not area or not IsPotentiallyVisibleToTargets( area ) then
			if not IsVisibleToTargets( me ) then
				if z_debug_cull:GetBool() or z_debug_stuck:GetBool() then
					local victimPos = victim:GetPos()
					local myPos = me:GetPos()
					MsgN( string.format( "%3.2f: Culled stuck mob rusher at ( %g, %g, %g ), target at ( %g %g %g )", CurTime(), myPos.x, myPos.y, myPos.z, victimPos.x, victimPos.y, victimPos.z ) )
					DrawStuckDebug( me, victim, 255, 0, 0 )
				end

				-- Director pending mob count / Jimmy respawn bookkeeping has no GMod equivalent

				-- I am not visible to the Survivors
				-- remove me
				me:Remove()

				return self:Done()
			else
				if z_debug_stuck:GetBool() then
					local victimPos = victim:GetPos()
					local myPos = me:GetPos()
					MsgN( string.format( "%3.2f: Stuck mob rusher at ( %g, %g, %g ), target at ( %g %g %g )", CurTime(), myPos.x, myPos.y, myPos.z, victimPos.x, victimPos.y, victimPos.z ) )
					DrawStuckDebug( me, victim, 255, 0, 255 )
				end
			end
		else
			-- stuck but potentially visible, become calm so finale/etc doesn't get hung up waiting for my attack
			return self:Done()
		end
	end


	body:AimHeadTowards( victim, NB.IMPORTANT, 0.1, "Watch our victim" )


	-- if we've reached them, hit them
	if mover:IsOnGround() and not mover:IsUsingLadder() then
		local stoppedSpeed = 50.0

		if not ( victim:GetPos().z > body:GetEyePosition().z ) then
			-- Don't try to hit anyone that's clearly much higher than me.
			-- (don't scratch at ankles) (sjb)
			if victim:GetVelocity():LengthSqr() < stoppedSpeed * stoppedSpeed and
				IsHullRangeLessThan( me, victim, z_attack_min_range:GetFloat() ) then
				-- stand and slug them
				mover:SetVelocity( Vector( 0, 0, 0 ) )

				return self:SuspendFor( PunchVictim:New( self.m_attackAction, victim ) )
			elseif IsHullRangeLessThan( me, victim, z_attack_on_the_run_range:GetFloat() ) then
				if not Terror.IsIncapacitated( victim ) then
					-- start swinging if we get close - overlay punched onto running animation
					if self.m_attackTimer:IsElapsed() and not IsPlayingAttackGesture( me ) then
						-- don't swing unless we can see them
						if vision:IsInFieldOfView( victim:WorldSpaceCenter() ) then
							if AddAttackGesture( me ) then
								self.m_swingPending = true
							end

							-- throttle how often they can swing
							self.m_attackTimer:Start( z_attack_interval:GetFloat() )
						end
					end
				end
			end
		end
	end

	-- GMod: land the running swing if the gesture layer doesn't deliver AE_ATTACK_HIT itself
	if self.m_swingPending then
		local cycle = GetAttackGestureCycle( me )
		if cycle == nil then
			self.m_swingPending = false
		elseif cycle >= GESTURE_HIT_CYCLE then
			self.m_swingPending = false
			self.m_attackAction:OnPunch( me, self.m_attackAction:GetVictim() )
		end
	end

	-- if we get very close to another victim, attack them unless our current victim is "IT"
	-- do not change victims if our current victim is a non-character (pipe bombs, chase goals)
	if Terror.IsValidTarget( victim ) then
		-- do we see a closer victim?
		local threat = vision:GetPrimaryRecognizedThreat()
		if threat and threat ~= victim and InfectedAttack.IsValidEnemy( threat ) then
			if me:GetRangeSquaredTo( threat ) < me:GetRangeSquaredTo( victim ) then
				-- new threat is closer than current victim - check if it is very nearby
				if IsHullRangeLessThan( me, threat, z_attack_change_target_range:GetFloat() ) then
					victim = self.m_attackAction:ChangeVictim( threat )
				end
			end
		end
	end


	-- move near our victim
	mover:Run()

	self.m_chasePath:Update( me, victim )

	-- avoid other zombies so we don't "antline"
	Terror.AvoidNeighbors( me, victim, self.m_chasePath )

	-- set animation state
	if not mover:IsClimbingOrJumping() and not mover:IsUsingLadder() and mover:IsOnGround() then
		if self.m_chasePath:IsValid() then
			if HasFlag( me, "INFECTED_FLAG_CRAWL_MOVE" ) then
				if not body:IsActivity( "ACT_TERROR_CRAWL_RUN" ) then
					body:StartActivity( "ACT_TERROR_CRAWL_RUN" )
				end
			elseif body:IsActualPosture( NB.STAND ) then
				if not body:IsActivity( "ACT_TERROR_RUN_INTENSE" ) then
					body:StartActivity( "ACT_TERROR_RUN_INTENSE" )
				end
			elseif not body:IsActivity( "ACT_TERROR_CROUCH_RUN_INTENSE" ) then
				body:StartActivity( "ACT_TERROR_CROUCH_RUN_INTENSE" )
			end
		else
			-- no path to our victim - watch him
			if not body:IsActivity( "ACT_TERROR_UNABLE_TO_REACH_TARGET" ) then
				body:StartActivity( "ACT_TERROR_UNABLE_TO_REACH_TARGET", MOTION_CONTROLLED_XY )
			end

			-- face the target of our anger
			local to = victim:GetPos() - me:GetPos()
			local myAngles = me:GetAngles()
			myAngles.y = to:Angle().y

			me:SetAngles( myAngles )
		end
	end

	-- yell and scream
	if self.m_rageTimer:IsElapsed() then
		if vision and vision:GetPrimaryRecognizedThreat() == nil then
			me:Vocalize( "Zombie.Rage" )
		else
			me:Vocalize( "Zombie.RageAtVictim" )
		end
		self.m_rageTimer:Start( NB.RandomFloat( 1.0, 2.0 ) )
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function ChaseVictim:OnSuspend( me, interruptingAction )
	me:GetLocomotionInterface():SetVelocity( Vector( 0, 0, 0 ) )
	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function ChaseVictim:OnResume( me, interruptingAction )
	ClearImmobileStatus( me )
	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function ChaseVictim:OnEnd( me, nextAction )
	me:GetLocomotionInterface():SetVelocity( Vector( 0, 0, 0 ) )
end

--------------------------------------------------------------------------------------------------------------
-- Commanded to attack the given victim - probably cause by Boomer vomit making someone IT
--------------------------------------------------------------------------------------------------------------
function ChaseVictim:OnCommandAttack( me, victim )
	if IsValid( victim ) and InfectedAttack.IsValidEnemy( victim ) then
		-- update our victim
		self.m_attackAction:ChangeVictim( victim )
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- GMod's OnContact has no CGameTrace, so synthesize the contact surface normal by tracing at 'other'.
-- Returns the normal, or nil if the trace started inside it (result->startsolid).
local function ContactNormal( me, other )
	local start = me:WorldSpaceCenter()
	local point = other:NearestPoint( start )
	local dir = point - start
	if dir:LengthSqr() < 0.01 then return nil end
	dir:Normalize()

	local tr = util.TraceLine( {
		start = start, endpos = point + dir * 8,
		filter = function( e ) return e == other end, ignoreworld = true,
	} )

	if tr.StartSolid or not tr.Hit then return nil end
	return tr.HitNormal
end

-- CBaseEntity::IsAIWalkable approximation: can we just step onto/over it?
local function IsWalkable( me, other )
	if me:GetGroundEntity() == other then return true end
	local mover = me:GetLocomotionInterface()
	local _, maxs = other:WorldSpaceAABB()
	return maxs.z <= mover:GetFeet().z + mover:GetStepHeight()
end

function ChaseVictim:OnContact( me, other )
	if IsValid( other ) and not other:IsWorld() then
		local mover = me:GetLocomotionInterface()

		if IsAnyDoor( other ) then
			if IsPropDoor( other ) then
				local state = GetDoorState( other )

				if state == DOOR_STATE_CLOSED and not other.m_infectedDoorBroken then
					-- bash on the locked door
					return self:TrySuspendFor( PunchVictim:New( self.m_attackAction, other ) )
				elseif state == DOOR_STATE_OPEN then
					if mover:IsStuck() then
						-- touched an open door that is blocking us - destroy it
						BreakPropDoor( other, me, mover:GetGroundMotionVector() )
					end
				end
			else	-- func_door
				if IsDoorLocked( other ) then
					-- bash on the locked door
					return self:TrySuspendFor( PunchVictim:New( self.m_attackAction, other ) )
				elseif self.m_doorUseTimer:IsElapsed() then
					-- open it
					self.m_doorUseTimer:Start( 1.0 )

					other:Use( me, me, USE_ON, 1 )
				end
			end
		elseif other:GetClass() == "prop_wall_breakable" then
			-- Only try to break stuff if our path is taking us right through it
			local MinBreakDot = 0.99
			local forward = mover:GetMotionVector()
			local normal = ContactNormal( me, other )

			if not normal or forward:Dot( normal ) < -MinBreakDot then
				-- attack breakables in our way
				return self:TrySuspendFor( PunchVictim:New( self.m_attackAction, other ) )
			end
		elseif me:IsAbleToBreak( other ) then
			if not mover:IsStuck() then
				-- make sure it's a breakable wall if we're not stuck
				if IsWalkable( me, other ) then
					return self:TryContinue()
				end
			end

			-- Only try to break stuff if we're facing right at this breakable wall, or we're stuck and facing in the general direction
			local MinBreakDot = mover:IsStuck() and 0.0 or 0.9

			local forward = me:GetForward()
			local normal = ContactNormal( me, other )

			if not normal or forward:Dot( normal ) < -MinBreakDot then
				-- attack breakables in our way
				return self:TrySuspendFor( PunchVictim:New( self.m_attackAction, other ) )
			end
		end

		-- L4D: if our current victim is IT, shove other Survivors out of the way (no IT state in GMod)
		if Terror.IsValidTarget( other ) and InfectedAttack.IsValidEnemy( other ) then
			-- attack Survivor we bumped into
			self.m_attackAction:ChangeVictim( other )
		end
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function ChaseVictim:OnAnimationEvent( me, event )
	if event == "AE_ATTACK_HIT" then
		if self.m_swingPending then
			self.m_swingPending = false
		elseif IsPlayingAttackGesture( me ) then
			-- this swing already landed via the cycle fallback
			return self:TryContinue()
		end

		-- land the punch
		self.m_attackAction:OnPunch( me, self.m_attackAction:GetVictim() )
	end

	return self:TryContinue()
end


--------------------------------------------------------------------------------------------------------------
--------------------------------------------------------------------------------------------------------------
-- LostVictim - subtask for ChaseVictim
--------------------------------------------------------------------------------------------------------------
function LostVictim:Init()
	self.m_timer = NB.CountdownTimer()
end

function LostVictim:OnStart( me, prevAction )
	-- L4D SetIdleBodyGroupVariant( "Head", "Head" ) - body group variants are not ported

	local body = me:GetBodyInterface()

	-- start the animation
	if me:GetLocomotionInterface():IsRunning() then
		if body:StartActivity( "ACT_TERROR_RUN_INTENSE_TO_STAND_ALERT", MOTION_CONTROLLED_XY ) then
			self.m_timer:Start( 5.0 )
			return self:Continue()
		end
	end

	return self:Done()
end

--------------------------------------------------------------------------------------------------------------
function LostVictim:Update( me, interval )
	-- if we are no longer stumbling to a stop for any reason, we're done
	if not me:GetBodyInterface():IsActivity( "ACT_TERROR_RUN_INTENSE_TO_STAND_ALERT" ) then
		return self:Done( "No longer stumbling to a stop" )
	end

	-- sanity
	if self.m_timer:IsElapsed() then
		return self:Done( "Spent too long in this state" )
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function LostVictim:OnResume( me, interruptingAction )
	return self:Done()
end

--------------------------------------------------------------------------------------------------------------
function LostVictim:OnAnimationActivityComplete( me, activity )
	-- we must check specific activity, since involuntary activities (like falling) can also invoke this
	if activity == "ACT_TERROR_RUN_INTENSE_TO_STAND_ALERT" then
		-- we're finished stopping
		return self:TryDone()
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function LostVictim:OnContact( me, other )
	-- we're finished stopping
	return self:TryDone()
end


--------------------------------------------------------------------------------------------------------------
--------------------------------------------------------------------------------------------------------------
-- PunchVictim - Hit them!
--------------------------------------------------------------------------------------------------------------
function PunchVictim:Init( parent, target )
	self.m_attackAction = parent
	self.m_punchTarget = target		-- need separate target for breakables such as doors between us and our true victim

	self.m_overkillTimer = NB.CountdownTimer()
	self.m_punchingDuration = NB.IntervalTimer()
	self.m_rageTimer = NB.CountdownTimer()
end

function PunchVictim:OnStart( me, prevAction )
	if z_destroy_on_attack:GetInt() == 1 then
		me:Remove()
	elseif z_destroy_on_attack:GetInt() == 2 then
		local attacker = IsValid( self.m_punchTarget ) and self.m_punchTarget or me
		local info = DamageInfo()
		info:SetAttacker( attacker )
		info:SetInflictor( attacker )
		info:SetDamage( 1000 )
		info:SetDamageType( DMG_BULLET )
		info:SetDamagePosition( me:WorldSpaceCenter() )
		me:TakeDamageInfo( info )
	end

	self.m_punchingDuration:Start()
	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function PunchVictim:Update( me, interval )
	local victim = self.m_punchTarget

	if not IsValid( victim ) then
		-- lost our victim
		return self:Done()
	end

	me:GetBodyInterface():AimHeadTowards( victim, NB.IMPORTANT, 0.1, "Watch our victim" )

	-- yell and scream
	if self.m_rageTimer:IsElapsed() then
		me:Vocalize( "Zombie.RageAtVictim" )
		self.m_rageTimer:Start( NB.RandomFloat( 1.0, 2.0 ) )
	end

	-- if victim is not a player, keep attacking until the object is gone
	-- for bots, this will be when they ragdoll
	-- GMod: NPCs and NextBots are targets just like players
	if Terror.IsValidTarget( victim ) or IsCharacter( victim ) and not Terror.IsInfected( victim ) then
		if Terror.IsAlive( victim ) then
			-- keep attacking for a bit after we kill our victim
			self.m_overkillTimer:Start( NB.RandomFloat( 1.0, 2.0 ) )
		elseif self.m_overkillTimer:IsElapsed() then
			-- player has died, and our overkill timer is up - stop attacking
			return self:Done()
		end
	elseif bit.band( victim:GetSolidFlags(), FSOLID_NOT_SOLID ) ~= 0 or victim:GetSolid() == SOLID_NONE then
		-- has become a ragdoll
		return self:Done()
	elseif IsAnyDoor( victim ) and not IsDoorShut( victim ) then
		-- GMod: doors are broken by hand rather than killed
		return self:Done()
	end

	local isPlayerVictim = Terror.IsValidTarget( victim ) or ( IsCharacter( victim ) and not victim.GetBodyInterface )

	if IsHullRangeGreaterThan( me, victim, z_attack_max_range:GetFloat() ) then
		-- too far away - resume Chase
		return self:Done()
	end

	local body = me:GetBodyInterface()
	local mover = me:GetLocomotionInterface()

	-- start swinging
	if isPlayerVictim then
		if IsClownOrJimmy( me ) then
			-- Now that I'm fighting a survivor, destroy the info_goal_infected_chase that
			-- is parented to me, which will unleash the commons that are following me to
			-- start attacking the survivors along with me.
			DestroyAttractGoal( me )
		end

		-- wait for in-progress swing (from running attack) to finish
		if not IsPlayingAttackGesture( me ) then
			if Terror.IsIncapacitated( victim ) then
				-- kick 'em while they are down
				if not body:IsActivity( "ACT_TERROR_ATTACK_LOW_CONTINUOUSLY" ) then
					body:StartActivity( "ACT_TERROR_ATTACK_LOW_CONTINUOUSLY", MOTION_CONTROLLED_XY )
				end
			else
				if not body:IsActivity( "ACT_TERROR_ATTACK_CONTINUOUSLY" ) then
					body:StartActivity( "ACT_TERROR_ATTACK_CONTINUOUSLY", MOTION_CONTROLLED_XY )
				end
			end
		end

		-- face our victim
		mover:FaceTowards( victim:WorldSpaceCenter() )
	else	-- not attacking a player
		if IsAnyDoor( victim ) then
			-- pounding on a door
			-- L4D: checkpoint exit doors are unbreakable and get ACT_TERROR_REACH_THROUGH_DOOR - no checkpoints in GMod
			if not body:IsActivity( "ACT_TERROR_ATTACK_DOOR_CONTINUOUSLY" ) then
				body:StartActivity( "ACT_TERROR_ATTACK_DOOR_CONTINUOUSLY", MOTION_CONTROLLED_XY )
			end

			-- align to the door surface
			-- hack for now - assumes AABB doors
			local mins, maxs = victim:WorldSpaceAABB()

			local xSize = math.abs( maxs.x - mins.x )
			local ySize = math.abs( maxs.y - mins.y )

			local target = me:GetPos()
			local farAway = 1000.0
			local doorCenter = victim:WorldSpaceCenter()

			if xSize > ySize then
				-- door along X
				if me:GetPos().y < doorCenter.y then
					target.y = target.y + farAway
				else
					target.y = target.y - farAway
				end
			else
				-- door along Y
				if me:GetPos().x < doorCenter.x then
					target.x = target.x + farAway
				else
					target.x = target.x - farAway
				end
			end

			mover:FaceTowards( target )
		else
			if victim.GetBodyInterface then
				-- another NextBot (infected brawl)
				local theirBody = victim:GetBodyInterface()
				if theirBody and theirBody:IsActualPosture( NB.STAND ) then
					if not body:IsActivity( "ACT_TERROR_ATTACK_CONTINUOUSLY" ) then
						body:StartActivity( "ACT_TERROR_ATTACK_CONTINUOUSLY", MOTION_CONTROLLED_XY )
					end
				else
					if not body:IsActivity( "ACT_TERROR_ATTACK_LOW_CONTINUOUSLY" ) then
						body:StartActivity( "ACT_TERROR_ATTACK_LOW_CONTINUOUSLY", MOTION_CONTROLLED_XY )
					end
				end
			else
				-- attacking an object
				if victim:WorldSpaceCenter().z < mover:GetFeet().z then
					if not body:IsActivity( "ACT_TERROR_ATTACK_LOW_CONTINUOUSLY" ) then
						body:StartActivity( "ACT_TERROR_ATTACK_LOW_CONTINUOUSLY", MOTION_CONTROLLED_XY )
					end
				elseif not body:IsActivity( "ACT_TERROR_ATTACK_CONTINUOUSLY" ) then
					body:StartActivity( "ACT_TERROR_ATTACK_CONTINUOUSLY", MOTION_CONTROLLED_XY )
				end

				-- give up after a short time to allow bot to re-evaluate whether to keep attacking this object
				local giveUpTime = 3.0
				if self.m_punchingDuration:IsGreaterThan( giveUpTime ) then
					return self:Done()
				end
			end

			-- face our victim
			mover:FaceTowards( victim:WorldSpaceCenter() )
		end
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function PunchVictim:OnContact( me, other )
	-- ignore contact during our punch
	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
function PunchVictim:OnAnimationEvent( me, event )
	if event == "AE_ATTACK_HIT" then
		-- land the punch
		self.m_attackAction:OnPunch( me, IsValid( self.m_punchTarget ) and self.m_punchTarget or nil )
		return self:TryToSustain()
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function PunchVictim:OnCommandAttack( me, victim )
	-- new attack command - stop current attack if victim has changed
	if IsValid( victim ) and IsValid( self.m_punchTarget ) and victim ~= self.m_punchTarget and InfectedAttack.IsValidEnemy( victim ) then
		-- update our victim
		self.m_attackAction:ChangeVictim( victim )

		return self:TryDone()
	end

	return self:TryContinue()
end


--------------------------------------------------------------------------------------------------------------
--------------------------------------------------------------------------------------------------------------
-- InfectedAttack - Attack the given victim
--------------------------------------------------------------------------------------------------------------
function InfectedAttack:Init( victim )
	self.m_victim = victim
	self.m_rageTimer = NB.CountdownTimer()

	-- GMod: any target (player, NPC, NextBot) counts as a "player" victim
	self.m_didAttackPlayer = IsValid( victim ) and Terror.IsValidTarget( victim ) or false
end

function InfectedAttack:GetVictim()
	local v = self.m_victim
	if IsValid( v ) then return v end
	return nil
end

function InfectedAttack:ChangeVictim( newVictim )
	self.m_victim = newVictim
	return newVictim
end

--------------------------------------------------------------------------------------------------------------
function InfectedAttack:InitialContainedAction( me )
	return ChaseVictim:New( self )
end

--------------------------------------------------------------------------------------------------------------
function InfectedAttack:OnStart( me, priorAction )
	-- L4D SetAlertBodyGroupVariant( "Head", "Head" ) - body group variants are not ported

	local body = me:GetBodyInterface()
	if body then
		if not body:IsArousal( NB.INTENSE ) then
			-- get excited
			body:SetArousal( NB.INTENSE )

			me:Vocalize( "Zombie.BecomeEnraged", true )
		end

		-- stand up
		if body:IsActualPosture( NB.SIT ) or body:IsActualPosture( NB.LIE ) then
			return self:SuspendFor( Terror.Actions.InfectedChangePosture:New( NB.STAND ) )
		end
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAttack:Update( me, interval )
	-- In VS mode, players can switch to the infected side at any time.
	-- If they do switch teams, we need to give up attacking them.
	-- GMod: a living player who is no longer a valid target (spectating, notarget, ...) is the equivalent
	local victim = self:GetVictim()
	local didVictimSwapTeams = victim ~= nil and victim:IsPlayer() and victim:Alive() and not Terror.IsValidTarget( victim )

	if self:GetActiveChildAction() == nil or didVictimSwapTeams then
		-- victim is lost or dead
		if self.m_didAttackPlayer then
			local spot = me:GetPos() + 100.0 * me:GetLocomotionInterface():GetGroundMotionVector()
			return self:ChangeTo( Terror.Actions.InfectedAlert:New( spot, AlertCause( "HEARD_NOISE", 0 ) ) )
		else
			-- was brawling - don't notice Survivors
			local vision = me:GetVisionInterface()
			if vision then
				vision:Reset()
			end

			return self:ChangeTo( Terror.Actions.InfectedWander:New() )
		end
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAttack:OnShoved( me, pusher )
	DestroyAttractGoal( me )
	return self:TrySuspendFor( Terror.Actions.InfectedShoved:New( pusher ), NB.RESULT_IMPORTANT )
end

--------------------------------------------------------------------------------------------------------------
-- Blinded by the light
--------------------------------------------------------------------------------------------------------------
function InfectedAttack:OnBlinded( me, blinder )
	-- become alert after blindness wears off
	DestroyAttractGoal( me )
	local lookat = IsValid( blinder ) and blinder:WorldSpaceCenter() or me:WorldSpaceCenter()
	local alert = Terror.Actions.InfectedAlert:New( lookat, AlertCause( "WAS_INJURED", 1 ) )
	return self:TryChangeTo( Terror.Actions.InfectedBlinded:New( alert, "Zombie.IgniteScream" ) )
end

--------------------------------------------------------------------------------------------------------------
function InfectedAttack:OnContact( me, other )
	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAttack:OnInjured( me, info )
	if HasFlag( me, "INFECTED_FLAG_FLEE" ) then
		return self:TryChangeTo( Terror.Actions.InfectedFlee:New() )
	end

	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
-- Check whether the punch can reach (vs solids) rather than whether we can see the pos.
-- NextBotTraceFilterIgnoreActors: ignore the subject and all actors
--------------------------------------------------------------------------------------------------------------
local REACH_MASK = bit.bor( MASK_SOLID, CONTENTS_MONSTER )

local function IsAbleToReachEntity( me, eyePos, subject )
	--- @todo check more points
	local tr = util.TraceLine( {
		start = eyePos, endpos = subject:WorldSpaceCenter(), mask = REACH_MASK,
		filter = function( e ) return e ~= me and e ~= subject and not IsCharacter( e ) end,
	} )

	return tr.Fraction >= 1.0 and not tr.StartSolid
end

--------------------------------------------------------------------------------------------------------------
function InfectedAttack:IsUnderground( me )
	if not z_prevent_burrowing:GetBool() then
		return false
	end

	local body = me:GetBodyInterface()
	local mover = me:GetLocomotionInterface()
	if not body or not mover then
		return false
	end

	-- Test for spawns under displacement surfaces.
	-- This happens if a nav area is underneath a displacement surface, and is a pain because the space
	-- underneath a displacement is not 'solid'.
	local start = me:GetPos()
	local endpos = start + Vector( 0, 0, 500.0 )

	-- Skip the lowest StepHeight section of the hull, since it is valid for that to be embedded in solid.
	local mins = body:GetHullMins()
	local maxs = body:GetHullMaxs()
	mins.z = mins.z + mover:GetStepHeight() + 0.1
	maxs.z = math.max( mins.z, maxs.z )

	-- CTraceFilterNoNPCsOrPlayer + MASK_ZOMBIESOLID_BRUSHONLY
	local tr = util.TraceHull( { start = start, endpos = endpos, mins = mins, maxs = maxs, mask = MASK_NPCSOLID_BRUSHONLY } )

	if tr.Fraction > 0 then
		endpos = start
		start = tr.HitPos
		tr = util.TraceHull( { start = start, endpos = endpos, mins = mins, maxs = maxs, mask = MASK_NPCSOLID_BRUSHONLY } )
		if tr.Fraction < 1 and tr.HitTexture == "**displacement**" then
			local area = me:GetLastKnownArea()
			local areaID = area and area:GetID() or -1
			MsgN( string.format( "Zombie tried to attack from under displacement in nav area %d, setpos %.1f %.1f %.1f",
				areaID, start.x, start.y, start.z ) )
			return true
		end
	end

	return false
end

--------------------------------------------------------------------------------------------------------------
-- CDirector::GetZombieAttackDamage - amount of damage from a basic zombie strike against players
--------------------------------------------------------------------------------------------------------------
local DIFFICULTY_DAMAGE_SCALE = { Easy = 1, Normal = 2, Hard = 5, Impossible = 20 }

local function GetZombieAttackDamage( target )
	if Terror.IsIncapacitated( target ) then
		return z_attack_incapacitated_damage:GetFloat()
	end

	local damage = 1.0 * ( DIFFICULTY_DAMAGE_SCALE[ Terror.GetDifficulty() ] or 2 )
	return math.max( 1.0, damage )	-- at least 1 damage
end

local function MakeMeleeDamage( me, damage, forward )
	local info = DamageInfo()
	info:SetAttacker( me )
	info:SetInflictor( me )
	info:SetDamage( damage )
	info:SetDamageType( DMG_CLUB )

	-- CalculateMeleeDamageForce
	info:SetDamageForce( forward * damage * 75 * 4 )
	info:SetDamagePosition( me:GetBodyInterface():GetEyePosition() )
	return info
end

local function EmitSoundExcept( ent, name, except )
	local filter = RecipientFilter()
	filter:AddAllPlayers()
	if IsValid( except ) and except:IsPlayer() then filter:RemovePlayer( except ) end
	ent:EmitSound( name, 75, 100, 1, CHAN_AUTO, 0, 0, filter )
end

local function EmitPrivateSound( ply, name )
	local filter = RecipientFilter()
	filter:AddPlayer( ply )
	ply:EmitSound( name, 75, 100, 1, CHAN_AUTO, 0, 0, filter )
end

--------------------------------------------------------------------------------------------------------------
-- Deal punch damage to the given victim
--------------------------------------------------------------------------------------------------------------
function InfectedAttack:OnPunch( me, victim )
	if not IsValid( victim ) then
		return
	end

	DestroyAttractGoal( me )

	if IsHullRangeLessThan( me, victim, z_attack_max_range:GetFloat() ) then
		local eyePos = me:GetBodyInterface():GetEyePosition()

		-- Check whether the punch can reach (vs solids) rather than whether we can see the pos.
		if IsAbleToReachEntity( me, eyePos, victim ) then
			if IsClownOrJimmy( victim ) then
				-- Stagger so that I don't stop the clown/jimmy.
				me:OnShoved( victim )
			end

			local forward = me:GetForward()

			-- pound on doors
			if IsAnyDoor( victim ) then
				Terror.EmitSound( victim, "WoodenDoor.Pound" )

				-- pound on the door
				local info = MakeMeleeDamage( me, z_door_pound_damage:GetFloat(), forward )
				victim:TakeDamageInfo( info )

				-- GMod: doors can't be killed, so accumulate the pounding and break it ourselves once "destroyed"
				if IsValid( victim ) then
					victim.m_infectedDoorHealth = ( victim.m_infectedDoorHealth or z_door_health:GetFloat() ) - z_door_pound_damage:GetFloat()

					if victim.m_infectedDoorHealth <= 0 then
						victim.m_infectedDoorHealth = nil

						if IsPropDoor( victim ) then
							BreakPropDoor( victim, me, forward )
						else
							-- func_door is map brushwork, it can't be thrown off its hinges
							victim:Fire( "Unlock" )
							victim:Fire( "Open" )
						end
					end
				end
			else
				local damage

				if Terror.IsInfected( victim ) then
					damage = victim:IsIT() and z_attack_infected_it_damage:GetFloat() or z_breakable_damage:GetFloat()
				else
					damage = Terror.IsValidTarget( victim ) and GetZombieAttackDamage( victim ) or z_breakable_damage:GetFloat()
				end

				local info = MakeMeleeDamage( me, damage, forward )

				-- Glass breakable surfaces only take blast or slash damage in TakeDamage.  Otherwise we'd
				-- need to use TraceAttack to hurt it.  This is the smaller change.
				if victim:GetClass() == "func_breakable_surf" then
					info:SetDamageType( DMG_SLASH )
				end

				victim:TakeDamageInfo( info )

				if not IsValid( victim ) then
					return
				end

				if victim:IsPlayer() then
					-- If we try to attack while burrowing, just delete ourselves instead
					if self:IsUnderground( me ) then
						-- L4D asks the nav area to respawn us later - no Director spawning in GMod

						-- sacrifice me
						me:Remove()
					elseif not victim:HasGodMode() then
						-- send body thud to everyone else
						if Terror.SoundExists( "Zombie.Punch" ) then
							EmitSoundExcept( victim, "Zombie.Punch", victim )
						else
							Terror.EmitSound( victim, "Zombie.Punch" )
						end

						-- send crunchy painful sound to us
						if Terror.SoundExists( "Player.HitInternal" ) then
							EmitPrivateSound( victim, "Player.HitInternal" )
						end

						-- GMod: L4D kicks the Survivor's view in CTerrorPlayer::OnTakeDamage
						victim:ViewPunch( Angle( NB.RandomFloat( -3.0, -1.0 ), NB.RandomFloat( -2.0, 2.0 ), 0 ) )

						-- L4D crawler/Jimmy mud screen splatter has no GMod equivalent
					end
				elseif IsCharacter( victim ) then
					-- slugged another actor
					Terror.EmitSound( victim, "Zombie.Punch" )
				else
					Terror.EmitSound( me, "Zombie.ClawScrape" )
				end
			end
		end
	else
		Terror.EmitSound( me, "Zombie.AttackMiss" )
	end
end

--------------------------------------------------------------------------------------------------------------
function InfectedAttack:OnSuspend( me, interruptingAction )
	-- remove any punches when we are shoved or otherwise change our behavior
	RemoveAttackGesture( me )

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAttack:OnLeaveGround( me, ground )
	-- remove any punches when we jump, fall, or climb
	RemoveAttackGesture( me )

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedAttack:OnLandOnGround( me, ground )
	if IsValid( ground ) and ground:IsPlayer() then
		-- we landed on a player - stumble off
		return self:TrySuspendFor( Terror.Actions.InfectedShoved:New( ground ), NB.RESULT_CRITICAL, "Landed on a player's head" )
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- When an entity emits a sound. "pos" is world coordinates of sound. "keys" are from sound's GameData
--------------------------------------------------------------------------------------------------------------
function InfectedAttack:OnSound( me, source, pos, keys )
	-- attack pipe bombs
	if keys and IsValid( source ) and not HasFlag( me, "INFECTED_FLAG_UNDISTRACTABLE" ) then
		local reaction = keys.Reaction

		if reaction then
			if ( reaction == "SeekAndDestroy" and me:IsRangeLessThan( source, z_force_attack_from_sound_range:GetFloat() ) ) or
				reaction == "ChaseFromAnywhere" then
				-- an entity has emitted a sound that causes us to attack it
				local parent = source:GetParent()
				if IsValid( parent ) and IsClownOrJimmy( parent ) then
					-- The source is attached to a clown!  Or the baddass that is Jimmy Gibbs.
					if IsClownOrJimmy( me ) or not me:IsLineOfSightClear( parent ) then
						-- Commons do not chase clowns they cannot see
						-- Clowns do not chase themselves or other clowns.
						-- Jimmy does not chase himself
						return self:TryToSustain()
					end
				end

				self:ChangeVictim( source )
			end
		end
	end

	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
-- static
function InfectedAttack.IsValidEnemy( ent )
	if not IsValid( ent ) then
		return false
	end

	-- non-characters (pipe bombs etc.) are always "alive"
	if IsCharacter( ent ) and not Terror.IsAlive( ent ) then
		return false
	end

	-- L4D: L1 Survivors are never enemies. GMod: only valid targets are enemies among characters
	-- (plus anything that is IT: biled infected are attacked by the horde)
	if IsCharacter( ent ) and not Terror.IsValidTarget( ent ) and ( ent.L4DBiledUntil or 0 ) <= CurTime() then
		return false
	end

	return true
end
