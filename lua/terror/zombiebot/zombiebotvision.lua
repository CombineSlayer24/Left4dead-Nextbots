-- zombiebotvision.lua
-- Port of game/server/terror/zombiebot/zombiebotvision.cpp
-- Infected only track a single subject: the closest visible "Survivor" (any valid target in GMod).

Terror = Terror or {}
Terror.ZombieBot = Terror.ZombieBot or {}

local z_vision_range               = CreateConVar( "z_vision_range", "500", FCVAR_CHEAT )
local z_vision_range_alert         = CreateConVar( "z_vision_range_alert", "1500", FCVAR_CHEAT )
local z_vision_range_daylight      = CreateConVar( "z_vision_range_daylight", "2400", FCVAR_CHEAT )
local z_vision_range_obscured      = CreateConVar( "z_vision_range_obscured", "500", FCVAR_CHEAT )
local z_vision_range_obscured_alert = CreateConVar( "z_vision_range_obscured_alert", "750", FCVAR_CHEAT )
local z_notice_near_range          = CreateConVar( "z_notice_near_range", "100", FCVAR_CHEAT )
local z_daylight                   = CreateConVar( "z_daylight", "0", FCVAR_ARCHIVE, "If nonzero, infected see as far as in L4D daytime maps" )
local nb_blind                     = CreateConVar( "nb_blind", "0", FCVAR_CHEAT, "Disable vision" )
local nb_vision_ignore_survivors   = CreateConVar( "nb_vision_ignore_survivors", "0", FCVAR_CHEAT )

NB.VISION_NEVER_SEEN = 999999.9

local SIGHT_MASK = MASK_BLOCKLOS

-- Genders that see far (clowns, Jimmy Gibbs)
local FAR_SIGHTED = { clown = true, jimmy = true }

--------------------------------------------------------------------------------------------------------------
local Vision = {}
Vision.__index = Vision
Terror.ZombieBot.Vision = Vision

function Vision:New( me )
	local o = setmetatable( {}, self )
	o.m_me = me
	o.m_updateTimer = NB.CountdownTimer()
	o.m_timeSinceVisibleTimer = NB.IntervalTimer()
	o:Reset()
	return o
end

function Vision:GetEntity() return self.m_me end

function Vision:Reset()
	self.m_neutralReactionTime = NB.RandomFloat( 0.4, 0.6 )
	self.m_alertReactionTime = NB.RandomFloat( 0.2, 0.4 )

	self.m_subject = nil
	self.m_subjectRangeSq = 999999999.9
	self.m_updateTimer:Invalidate()
	self.m_timeSinceVisibleTimer:Invalidate()
end

function Vision:Update()
	if not self.m_updateTimer:IsElapsed() or nb_blind:GetBool() then
		return
	end

	local me = self.m_me
	local body = me:GetBodyInterface()

	if body:IsArousal( NB.NEUTRAL ) then
		-- wandering zombies need to use their actual visual reaction time
		self.m_updateTimer:Start( 0.5 * self:GetMinRecognizeTime() )
	else
		-- update much less often once the zombie is attacking
		self.m_updateTimer:Start( NB.RandomFloat( 1.0, 2.0 ) )
	end

	-- find the closest visible
	local subjectRangeSq = 99999999999.9
	local close = nil

	local myPos = me:GetPos()
	local myArea = me:GetLastKnownArea()
	local maxRange = self:GetMaxVisionRange()
	local maxRangeSq = maxRange * maxRange

	Terror.ForEachTarget( function( subject )
		if self:IsIgnored( subject ) then return end

		local rangeSq = myPos:DistToSqr( subject:GetPos() )
		if rangeSq < subjectRangeSq and rangeSq <= maxRangeSq then
			local subjectArea = Terror.GetLastKnownArea( subject )

			-- don't trust IsPotentiallyVisible at short ranges - doors incorrectly block it
			if subjectArea == nil or myArea == nil or rangeSq < 200 * 200 or myArea:IsPotentiallyVisible( subjectArea ) then
				if self:IsAbleToSee( subject, true ) then
					close = subject
					subjectRangeSq = rangeSq
				end
			end
		end
	end )

	self.m_subjectRangeSq = subjectRangeSq

	if close ~= nil then
		self.m_timeSinceVisibleTimer:Start()
	end

	-- if subject changed, call event handlers
	if close ~= self.m_subject then
		local oldSubject = self.m_subject

		-- in case event handlers access vision interface
		self.m_subject = close

		if IsValid( oldSubject ) then
			me:NB_Event( "OnLostSight", oldSubject )
		end

		if close then
			me:NB_Event( "OnSight", close )
		end

		me:NB_Event( "OnThreatChanged", close )
	end
end

--------------------------------------------------------------------------------------------------------------
function Vision:GetPrimaryRecognizedThreat()
	if IsValid( self.m_subject ) then return self.m_subject end
	return nil
end

function Vision:GetClosestRecognized()
	return self:GetPrimaryRecognizedThreat()
end

function Vision:GetRecognizedCount( rangeLimit )
	if not IsValid( self.m_subject ) then return 0 end
	if rangeLimit and rangeLimit > 0 and self.m_subjectRangeSq > rangeLimit * rangeLimit then return 0 end
	return 1
end

function Vision:GetTimeSinceVisible()
	return self.m_timeSinceVisibleTimer:HasStarted() and self.m_timeSinceVisibleTimer:GetElapsedTime() or NB.VISION_NEVER_SEEN
end

function Vision:GetDefaultFieldOfView() return 180 end

function Vision:IsDaylight()
	return z_daylight:GetBool() or FAR_SIGHTED[ self.m_me:GetGender() ] or false
end

function Vision:GetMaxVisionRange()
	local body = self.m_me:GetBodyInterface()
	local isAlert = body and not body:IsArousal( NB.NEUTRAL )

	if self.m_me.m_isObscured then
		return isAlert and z_vision_range_obscured_alert:GetFloat() or z_vision_range_obscured:GetFloat()
	end

	if self:IsDaylight() then
		return z_vision_range_daylight:GetFloat()
	end

	return isAlert and z_vision_range_alert:GetFloat() or z_vision_range:GetFloat()
end

function Vision:GetMinRecognizeTime()
	if not self.m_me:GetBodyInterface():IsArousal( NB.NEUTRAL ) then
		return self.m_alertReactionTime
	end
	return self.m_neutralReactionTime
end

function Vision:GetNearNoticeRange()
	if self:IsDaylight() then
		return z_vision_range_daylight:GetFloat()
	end
	return z_notice_near_range:GetFloat()
end

--------------------------------------------------------------------------------------------------------------
-- IVision::IsAbleToSee
--------------------------------------------------------------------------------------------------------------
function Vision:IsInFieldOfView( pos )
	local me = self.m_me
	local to = pos - self:GetEyePos()
	to:Normalize()
	-- 180 degree FOV: anything in front of the view plane
	return to:Dot( me:GetBodyInterface():GetViewVector() ) >= math.cos( math.rad( self:GetDefaultFieldOfView() * 0.5 ) ) - 0.001
end

function Vision:GetEyePos()
	return self.m_me:GetBodyInterface():GetEyePosition()
end

function Vision:IsLineOfSightClear( pos, subject )
	local tr = util.TraceLine( { start = self:GetEyePos(), endpos = pos, mask = SIGHT_MASK, filter = Terror.InfectedTraceFilter( self.m_me ) } )
	return not tr.Hit or ( subject and tr.Entity == subject )
end

function Vision:IsLineOfSightClearToEntity( subject )
	if self:IsLineOfSightClear( subject:WorldSpaceCenter(), subject ) then return true end
	if self:IsLineOfSightClear( Terror.GetEyePos( subject ), subject ) then return true end
	return false
end

function Vision:IsAbleToSee( subject, useFOV )
	if not IsValid( subject ) then return false end

	if self.m_me:GetPos():DistToSqr( subject:GetPos() ) > self:GetMaxVisionRange() ^ 2 then
		return false
	end

	if useFOV and not self:IsInFieldOfView( subject:WorldSpaceCenter() ) then
		return false
	end

	if not self:IsLineOfSightClearToEntity( subject ) then
		return false
	end

	return self:IsNoticed( subject )
end

function Vision:IsAbleToSeePosition( pos, useFOV )
	if self.m_me:GetPos():DistToSqr( pos ) > self:GetMaxVisionRange() ^ 2 then return false end
	if useFOV and not self:IsInFieldOfView( pos ) then return false end
	return self:IsLineOfSightClear( pos )
end

--------------------------------------------------------------------------------------------------------------
-- Return true if we 'notice' the subject, even if we have clear LOS
--------------------------------------------------------------------------------------------------------------
function Vision:IsNoticed( subject )
	if self:IsIgnored( subject ) then return false end

	if not subject:IsPlayer() then
		-- NPCs / NextBots are always noticed
		return true
	end

	if nb_vision_ignore_survivors:GetBool() then return false end

	local me = self.m_me
	if me.ReactToSurvivorVisibility and not me:ReactToSurvivorVisibility() then return false end

	-- if we are alert, notice everything
	local body = me:GetBodyInterface()
	if body and not body:IsArousal( NB.NEUTRAL ) then
		return true
	end

	local vel = subject:GetVelocity()
	local playerSpeedSq = vel:LengthSqr()
	local runSpeed, walkSpeed = 150, 30

	if playerSpeedSq > runSpeed * runSpeed then
		-- always notice runners so Survivors can't just run through the world
		return true
	end

	-- notice if they point their flashlight at me
	local isShiningFlashlightOnMe = false
	if subject:FlashlightIsOn() and body then
		local toMe = body:GetEyePosition() - subject:EyePos()
		toMe:Normalize()
		if toMe:Dot( subject:GetAimVector() ) > 0.9396 then
			isShiningFlashlightOnMe = true
		end
	end

	if isShiningFlashlightOnMe or playerSpeedSq > walkSpeed * walkSpeed then
		-- notice walkers if they get close, or anyone shining a flashlight at me
		if me:GetPos():DistToSqr( subject:GetPos() ) < self:GetNearNoticeRange() ^ 2 then
			return true
		end
	end

	-- survivors who are standing still are only noticed if we bump into them
	return false
end

-- Ignore other zombies - too expensive to track them all
function Vision:IsIgnored( subject )
	-- if we're sitting or lying down with our eyes closed, we don't see anything
	if not self.m_me:GetBodyInterface():IsActualPosture( NB.STAND ) then
		return true
	end

	return Terror.IsInfected( subject )
end
