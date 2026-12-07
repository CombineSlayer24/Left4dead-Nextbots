-- infectedexecaction.lua
-- Port of game/server/terror/zombiebot/infected/infectedexecaction.cpp / .h
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved
--
-- This is a hack for now.  We need a containing action to allow
-- the InfectedExecAction to return state changes.
-- (In GMod the entity may use InfectedBehavior directly as the root; this wrapper adds gibbing/flinching.)

Terror = Terror or {}
Terror.Actions = Terror.Actions or {}

local InfectedExecAction = NB.DefineAction( "InfectedExecAction" )
Terror.Actions.InfectedExecAction = InfectedExecAction

-- CTakeDamageInfo::IsImpactDamage equivalent
local DMG_IMPACT = bit.bor( DMG_BULLET, DMG_BUCKSHOT, DMG_CLUB, DMG_SLASH, DMG_CRUSH )

-- Build a real CTakeDamageInfo from a persistent damage-info copy (BecomeRagdoll needs one)
local function ToDamageInfo( info )
	local dmg = DamageInfo()
	local attacker, inflictor = info:GetAttacker(), info:GetInflictor()
	if IsValid( attacker ) then dmg:SetAttacker( attacker ) end
	if IsValid( inflictor ) then dmg:SetInflictor( inflictor ) end
	dmg:SetDamage( info:GetDamage() )
	dmg:SetDamageType( info:GetDamageType() )
	dmg:SetDamagePosition( info:GetDamagePosition() )
	dmg:SetDamageForce( info:GetDamageForce() )
	return dmg
end

function InfectedExecAction:Init()
end

function InfectedExecAction:InitialContainedAction( me )
	return Terror.Actions.InfectedBehavior:New()
end

function InfectedExecAction:Update( me, interval )
	return self:Continue()
end

-- SpawnGib() was only used by the (disabled) limb gibbing code below and is not ported.

-- ConVar z_minigun_atomize: "minigun should atomize zombies" - GMod has no mounted-gun survivor state, not ported.

--------------------------------------------------------------------------------------------------------------
-- When bot is damaged by something
--------------------------------------------------------------------------------------------------------------
function InfectedExecAction:OnInjured( me, info )
	-- CTakeDamageInfo::IsFatalBlastDamage
	local shouldGib = info:IsExplosionDamage() and info:GetDamage() >= me:Health()

	if shouldGib then
		-- break body into parts
		-- (limb gibbing via damaged body-group variants was disabled in the SDK)

		-- we are gibbing ourselves, we might as well also die...
		me:SetHealth( -1 )

		if me.InfectedBecomeRagdoll then
			me:InfectedBecomeRagdoll( info )
		elseif not me.m_becameRagdoll then
			me.m_becameRagdoll = true
			Terror.BecomeInfectedRagdoll( me, ToDamageInfo( info ) )
		end

		return self:TryDone( NB.RESULT_CRITICAL )
	end

	if info:IsDamageType( DMG_IMPACT ) then
		-- flinch from injury
		local seq = me:GetBodyInterface():SelectAnimationSequence( "ACT_TERROR_FLINCH" )
		if seq >= 0 and me.AddGestureSequence then
			me:AddGestureSequence( seq, true )
		end
	end

	return self:TryContinue()
end
