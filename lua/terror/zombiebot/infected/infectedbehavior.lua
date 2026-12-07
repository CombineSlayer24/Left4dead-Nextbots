-- infectedbehavior.lua
-- Port of game/server/terror/zombiebot/infected/infectedbehavior.cpp / .h
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved

Terror = Terror or {}
Terror.Actions = Terror.Actions or {}

local INFECTED_FLAG_NEVER_BEEN_BASHED = Terror.INFECTED_FLAG_NEVER_BEEN_BASHED or 0x40

-- ConVar ZombieInvulnerability ("z_infected_invuln") is defined in infected.lua
local function IsZombieInvulnerable()
	local cv = GetConVar( "z_infected_invuln" )
	return cv ~= nil and cv:GetBool()
end

-- Infected::ShouldDoBashSideEffects (m_bDontDoBashSideEffects defaults to false)
local function ShouldDoBashSideEffects( me )
	if me.ShouldDoBashSideEffects then return me:ShouldDoBashSideEffects() end
	return not me.m_bDontDoBashSideEffects
end

-- ToTerrorPlayer: in GMod any attackable target (player/NPC/NextBot) can ambush us
local function ToTerrorPlayer( ent )
	if IsValid( ent ) and ( ent:IsPlayer() or Terror.IsValidTarget( ent ) ) then return ent end
	return nil
end

--------------------------------------------------------------------------------------------------------------
-- InfectedPathCost (infected.h) - common infected version (no PZ hiding / smoker logic)
--------------------------------------------------------------------------------------------------------------
local function InfectedPathCost( me )
	local mover = me:GetLocomotionInterface()
	local climbPreference = me.GetClimbingPreference and me:GetClimbingPreference() or 1.0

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
		local climbAversionFactor = 1.0 - climbPreference

		if ladder and ladder:IsValid() then
			local ladderCostFactor = 5.0 + climbAversionFactor * 5.0

			-- much slower to go down a ladder than to just jump
			if area:GetCenter().z < fromArea:GetCenter().z then
				ladderCostFactor = ladderCostFactor * 3.0
			end

			range = ladderCostFactor * ladder:GetLength()
		else
			local deltaZ = fromArea:ComputeAdjacentConnectionHeightChange( area )

			if deltaZ > mover:GetMaxJumpHeight() then
				-- too high to jump
				return -1.0
			end

			-- 'range' is cost of moving between these areas
			range = ( length > 0 ) and length or ( area:GetCenter() - fromArea:GetCenter() ):Length()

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

			-- NAV_BREAKABLEWALL / teammate density (GetPlayerCount) have no GMod equivalent
		end

		return range + fromArea:GetCostSoFar()
	end
end

--------------------------------------------------------------------------------------------------------------
--------------------------------------------------------------------------------------------------------------
-- Drive the bot to the marked position for testing
--------------------------------------------------------------------------------------------------------------
local DebugMoveTo = NB.DefineAction( "DebugMoveTo" )
Terror.Actions.DebugMoveTo = DebugMoveTo

function DebugMoveTo:Init( pos )
	self.m_goal = pos
	self.m_path = NB.PathFollower()
	self.m_timeoutTimer = NB.CountdownTimer()
	self.m_immobileTimer = NB.IntervalTimer()
end

function DebugMoveTo:IsAbleToBlockMovementOf( botInMotion ) return false end

-- INextBot::IsImmobile / GetImmobileDuration approximation
local IMMOBILE_SPEED = 10.0

function DebugMoveTo:UpdateImmobileStatus( me )
	if me:GetLocomotionInterface():GetGroundSpeed() > IMMOBILE_SPEED then
		self.m_immobileTimer:Invalidate()
	elseif not self.m_immobileTimer:HasStarted() then
		self.m_immobileTimer:Start()
	end
end

function DebugMoveTo:OnStart( me, priorAction )
	self.m_path:SetCostFunction( InfectedPathCost( me ) )
	self.m_path:Compute( me, self.m_goal )

	me:GetBodyInterface():SetArousal( NB.ALERT )

	self.m_timeoutTimer:Start( 20.0 )
	-- me->ClearImmobileStatus()
	self.m_immobileTimer:Invalidate()

	return self:Continue()
end

function DebugMoveTo:Update( me, interval )
	local body = me:GetBodyInterface()
	local mover = me:GetLocomotionInterface()

	-- make sure we're standing
	if body:IsActualPosture( NB.SIT ) or body:IsActualPosture( NB.LIE ) then
		return self:SuspendFor( Terror.Actions.InfectedChangePosture:New( NB.STAND ) )
	end

	-- move along our current path
	self.m_path:Update( me )
	self:UpdateImmobileStatus( me )

	local close = 20.0
	if self.m_timeoutTimer:IsElapsed() or not self.m_path:IsValid() or me:GetPos():DistToSqr( self.m_goal ) < close * close then
		return self:Done()
	end

	if self.m_immobileTimer:HasStarted() and self.m_immobileTimer:GetElapsedTime() > 5.0 then
		-- can't reach goal - get mad
		if not body:IsActivity( "ACT_TERROR_UNABLE_TO_REACH_TARGET" ) then
			body:StartActivity( "ACT_TERROR_UNABLE_TO_REACH_TARGET", NB.MOTION_CONTROLLED_XY )
		end

		return self:Done()
	end

	if me:IsDebugging() then
		self.m_path:Draw()
	end

	-- set animation state
	if not mover:IsClimbingOrJumping() and not mover:IsUsingLadder() and mover:IsOnGround() then
		if body:IsActualPosture( NB.STAND ) then
			if not body:IsActivity( "ACT_TERROR_RUN_INTENSE" ) then
				body:StartActivity( "ACT_TERROR_RUN_INTENSE" )
			end
		elseif not body:IsActivity( "ACT_TERROR_CROUCH_RUN_INTENSE" ) then
			body:StartActivity( "ACT_TERROR_CROUCH_RUN_INTENSE" )
		end
	end

	return self:Continue()
end

function DebugMoveTo:OnContact( me, other )
	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
--------------------------------------------------------------------------------------------------------------
-- Common reactions for all Infected (death, burning, etc)
--------------------------------------------------------------------------------------------------------------
local InfectedBehavior = NB.DefineAction( "InfectedBehavior" )
Terror.Actions.InfectedBehavior = InfectedBehavior

function InfectedBehavior:Init()
	-- randomize the number of melee hits to kill us
	self.m_meleeStruckCount = NB.RandomInt( 2, 5 )	-- how many times have we been struck by a melee hit
end

function InfectedBehavior:InitialContainedAction( me )
	return Terror.Actions.InfectedWander:New()
end

function InfectedBehavior:Update( me, interval )
	-- TODO: Figure out why some zombies are not dying
	if me:Health() <= 0 then
		SafeRemoveEntity( me )
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
-- Invoked when we catch on fire!
--------------------------------------------------------------------------------------------------------------
function InfectedBehavior:OnIgnite( me )
	local mover = me:GetLocomotionInterface()
	if mover then
		-- We just go into ragdoll instead of dying, so just kill ourselves now since it's the only chance we got!
		me:SetHealth( -1 )
		return self:TryChangeTo( Terror.Actions.InfectedBurn:New(), NB.RESULT_CRITICAL )
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- Invoked when bot is damaged by something
--------------------------------------------------------------------------------------------------------------
function InfectedBehavior:OnInjured( me, info )
	if me:IsAlive() and not IsZombieInvulnerable() then
		-- headshots are lethal, BUT NOT FOR JIMMY EFFIN GIBBS
		if me:GetLastHitGroup() == HITGROUP_HEAD and me:GetGender() ~= "jimmy" then
			local bHeadshotKills = true
			if me:GetGender() == "fallen" then
				-- For the fallen survivor, headshots only kill if you catch him in an idle state
				bHeadshotKills = me:IsNeutral()
			end

			if bHeadshotKills then
				return self:TryChangeTo( me:CreateDeathAction( info ), NB.RESULT_CRITICAL )
			end
		end

		-- stun the Infected if it's hit with a close-range shotgun blast
		if info:IsDamageType( DMG_BUCKSHOT ) then
			local inflictor = info:GetInflictor()
			if not IsValid( inflictor ) then inflictor = info:GetAttacker() end

			local ShotgunShoveRange = 250.0
			if IsValid( inflictor ) and me:IsRangeLessThan( inflictor, ShotgunShoveRange ) then
				return self:TrySuspendFor( Terror.Actions.InfectedShoved:New( inflictor ) )
			end
		end
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedBehavior:OnKilled( me, info )
	local attacker = info:GetAttacker()
	if IsValid( attacker ) and Terror.IsValidTarget( attacker ) and info:GetDamageType() == DMG_CLUB then
		-- died by melee beatdown - add a blood splash behind their head
		local eye = me:GetBodyInterface():GetEyePosition()
		local to = eye - Terror.GetEyePos( attacker )
		to:Normalize()

		local splatterRange = 100.0
		local tr = util.TraceLine( { start = eye, endpos = eye + splatterRange * to, mask = MASK_SOLID, filter = me } )

		-- UTIL_BloodDecalTrace
		if tr.Hit and not tr.HitSky then
			local bloodColor = me:GetBloodColor()
			local decal = ( bloodColor == BLOOD_COLOR_RED ) and "Blood" or ( bloodColor ~= DONT_BLEED and "YellowBlood" or nil )
			if decal then
				util.Decal( decal, tr.HitPos + tr.HitNormal, tr.HitPos - tr.HitNormal, me )
			end
		end
	end

	return self:TryChangeTo( me:CreateDeathAction( info ), NB.RESULT_CRITICAL )
end

--------------------------------------------------------------------------------------------------------------
function InfectedBehavior:OnShoved( me, pusher )
	if ShouldDoBashSideEffects( me ) then
		-- me->RemoveInfectedFlags( INFECTED_FLAG_NEVER_BEEN_BASHED )
		me.m_infectedFlags = bit.band( me.m_infectedFlags or 0, bit.bnot( INFECTED_FLAG_NEVER_BEEN_BASHED ) )

		-- if we're melee'd too many times, we die, unless we're armored.
		self.m_meleeStruckCount = self.m_meleeStruckCount - 1
		if self.m_meleeStruckCount < 0 and not me:HasInfectedFlags( Terror.INFECTED_FLAG_CHEST_PROTECTED ) and me:GetGender() ~= "jimmy" then
			-- beaten down
			me:OnAmbushed( ToTerrorPlayer( pusher ) )
		end
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- For debugging
--------------------------------------------------------------------------------------------------------------
function InfectedBehavior:OnCommandApproach( me, pos, range )
	return self:TrySuspendFor( DebugMoveTo:New( pos ), NB.RESULT_CRITICAL, "Debug move to" )
end

-- C++ overload OnCommandApproach( Infected *me, CBaseEntity *pGoal )
function InfectedBehavior:OnCommandApproachEntity( me, pGoal )
	return self:TrySuspendFor( Terror.Actions.InfectedAmbientMob:New( pGoal ), NB.RESULT_CRITICAL, "Running in ambient mob" )
end
