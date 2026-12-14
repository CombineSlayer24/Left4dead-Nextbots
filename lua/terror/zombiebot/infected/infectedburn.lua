-- infectedburn.lua
-- Port of game/server/terror/zombiebot/infected/infectedburn.h
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved
--
-- Run around on fire until we die

local InfectedBurn = NB.DefineAction( "InfectedBurn" )
Terror.Actions.InfectedBurn = InfectedBurn

-- UTIL_IsLowViolence() has no GMod equivalent
local function IsLowViolence()
	return false
end

-- CTakeDamageInfo info; me->BecomeRagdoll( info, vec3_origin ) - exactly once
local function BecomeRagdoll( me )
	if me.m_becameRagdoll or not IsValid( me ) then return end
	me.m_becameRagdoll = true
	me.m_isDying = true

	local wasOnFire = me:IsOnFire()

	local dmg = DamageInfo()
	dmg:SetAttacker( me )
	dmg:SetInflictor( me )
	dmg:SetDamage( 0 )
	dmg:SetDamageType( DMG_BURN )
	dmg:SetDamagePosition( me:WorldSpaceCenter() )
	dmg:SetDamageForce( Vector( 0, 0, 0 ) )

	local ragdoll = Terror.BecomeInfectedRagdoll( me, dmg )

	if wasOnFire and IsValid( ragdoll ) then
		ragdoll:Ignite( NB.RandomFloat( 5.0, 8.0 ) )
	end
end

--------------------------------------------------------------------------------------------------------------
function InfectedBurn:Init()
	self.m_curve = 0					-- rotation we add as we move around
	self.m_screamTimer = NB.CountdownTimer()
	self.m_lifeTimer = NB.CountdownTimer()
	self.m_inFireTimer = NB.CountdownTimer()
end

function InfectedBurn:OnStart( me, priorAction )
	self.m_curve = NB.RandomFloat( -40.0, 40.0 )
	self.m_lifeTimer:Start( NB.RandomFloat( 5.0, 8.0 ) )
	self.m_inFireTimer:Invalidate()

	return self:Continue()
end

function InfectedBurn:Update( me, interval )
	local body = me:GetBodyInterface()
	if body and not body:IsActivity( "ACT_TERROR_RUN_ON_FIRE" ) and not body:IsActivity( "ACT_TERROR_LADDER_DISMOUNT" ) then
		body:StartActivity( "ACT_TERROR_RUN_ON_FIRE", NB.MOTION_CONTROLLED_XY )
	end

	if self.m_inFireTimer:IsElapsed() then
		-- curve a bit while burning
		local ang = me:GetAngles()
		me:SetAngles( Angle( ang.p, ang.y + self.m_curve * interval, ang.r ) )
	end

	-- char our appearance as we burn up (L4D Infected Shader addon, may be absent)
	if L4D2InfectedMat and L4D2InfectedMat.SetBurn then
		local duration = self.m_lifeTimer:GetCountdownDuration()
		local fraction = duration > 0 and NB.Clamp( 1.0 - self.m_lifeTimer:GetRemainingTime() / duration, 0, 1 ) or 1
		L4D2InfectedMat.SetBurn( me, fraction )
	end

	-- scream in pain
	if self.m_screamTimer:IsElapsed() then
		if not IsLowViolence() then
			me:Vocalize( "Zombie.IgniteScream", true )
		end
		self.m_screamTimer:Start( NB.RandomFloat( 1.0, 3.0 ) )
	end

	if self.m_lifeTimer:IsElapsed() then
		-- burned up - become a ragdoll
		BecomeRagdoll( me )
		return self:Done()
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
-- If we bump anything, ragdoll
function InfectedBurn:OnContact( me, other )
	-- L4D never reported infected touching each other; only bumping into the world/survivors ragdolls us
	if Terror.IsInfected( other ) then return self:TryContinue() end

	BecomeRagdoll( me )
	return self:TryDone()
end

--------------------------------------------------------------------------------------------------------------
-- If we are shoved, ragdoll
function InfectedBurn:OnShoved( me, other )
	BecomeRagdoll( me )
	return self:TryDone()
end

--------------------------------------------------------------------------------------------------------------
-- We can still be injured by other things while burning
function InfectedBurn:OnInjured( me, info )
	if info:IsDamageType( DMG_BURN ) then
		-- still in the fire
		self.m_inFireTimer:Start( NB.RandomFloat( 0.3, 0.6 ) )
	end

	-- headshots still pop heads, even on fire
	if me:GetLastHitGroup() == HITGROUP_HEAD then
		return self:TryChangeTo( me:CreateDeathAction( info ), NB.RESULT_CRITICAL )
	end

	return self:TryContinue()
end
