-- infectedblinded.lua
-- Port of game/server/terror/zombiebot/infected/infectedblinded.cpp / .h
-- Stagger around blinded for a bit, then become alert
-- Author: Michael Booth, March 2008

local InfectedBlinded = NB.DefineAction( "InfectedBlinded" )
Terror.Actions.InfectedBlinded = InfectedBlinded

--------------------------------------------------------------------------------------------------------------
-- pass in action to do after we recover from being blind
function InfectedBlinded:Init( nextAction, blindVocal )
	self.m_nextAction = nextAction
	self.m_blindVocal = blindVocal

	self.m_curve = 0					-- rotation we add as we move around
	self.m_screamTimer = NB.CountdownTimer()
	self.m_blindTimer = NB.CountdownTimer()
end

-- (~InfectedBlinded deleted the unused m_nextAction - garbage collected in Lua)

--------------------------------------------------------------------------------------------------------------
-- Stagger around blind for a bit, then become alert.
function InfectedBlinded:OnStart( me, priorAction )
	self.m_curve = NB.RandomFloat( -40.0, 40.0 )
	self.m_blindTimer:Start( NB.RandomFloat( 8.0, 12.0 ) )

	me:GetBodyInterface():SetArousal( NB.INTENSE )

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedBlinded:Update( me, interval )
	local body = me:GetBodyInterface()

	if not body:IsActivity( "ACT_TERROR_RUN_ON_FIRE" ) then
		-- still blind
		body:StartActivity( "ACT_TERROR_RUN_ON_FIRE", NB.MOTION_CONTROLLED_XY )
	end

	-- curve a bit while flailing around
	local ang = me:GetAngles()
	me:SetAngles( Angle( ang.p, ang.y + self.m_curve * interval, ang.r ) )

	-- scream in pain
	if self.m_screamTimer:IsElapsed() then
		if self.m_blindVocal then
			me:Vocalize( self.m_blindVocal, true )
		end
		self.m_screamTimer:Start( NB.RandomFloat( 1.0, 3.0 ) )
	end

	if self.m_blindTimer:HasStarted() and self.m_blindTimer:IsElapsed() then
		-- blindness has worn off, change to next action
		if self.m_nextAction then
			local nextAction = self.m_nextAction

			-- clear the pointer since it is becoming active
			self.m_nextAction = nil

			return self:ChangeTo( nextAction, "Blindness wore off" )
		end

		return self:Done()
	end

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
-- Stumble away from collisions
function InfectedBlinded:OnContact( me, other )
	-- MyCombatCharacterPointer() != NULL
	if IsValid( other ) and ( other:IsPlayer() or other:IsNPC() or other:IsNextBot() ) then
		return self:TrySuspendFor( Terror.Actions.InfectedShoved:New( other ), NB.RESULT_TRY, "Bumped into another Actor while blinded" )
	end
	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
-- If we are hit by a shove attack while blind, die.
function InfectedBlinded:OnShoved( me, other )
	return self:TrySuspendFor( Terror.Actions.InfectedShoved:New( other ), NB.RESULT_IMPORTANT, "Shoved by someone while blind" )
end

--------------------------------------------------------------------------------------------------------------
function InfectedBlinded:OnInjured( me, info )
	-- don't react to damage
	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
function InfectedBlinded:OnSound( me, source, pos, keys )
	-- don't react to sounds
	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
function InfectedBlinded:OnBlinded( me, blinder )
	-- restart the blind timer
	local duration = NB.RandomFloat( 8.0, 12.0 )
	if self.m_blindTimer:GetRemainingTime() < duration then
		self.m_blindTimer:Start( duration )
	end

	return self:TryToSustain()
end
