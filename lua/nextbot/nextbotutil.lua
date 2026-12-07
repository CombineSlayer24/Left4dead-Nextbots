-- nextbotutil.lua
-- Port of the timer and math helpers used by the NextBot system (game/shared/util_shared.h, nextbotutil.h)

NB = NB or {}

local CurTime = CurTime
local math_random = math.random
local math_Rand = math.Rand

--------------------------------------------------------------------------------------------------------------
-- CountdownTimer: Start( duration ), IsElapsed(), GetRemainingTime(), Invalidate(), HasStarted()
--------------------------------------------------------------------------------------------------------------
local CountdownTimer = {}
CountdownTimer.__index = CountdownTimer

function NB.CountdownTimer()
	return setmetatable( { m_timestamp = -1, m_duration = 0 }, CountdownTimer )
end

function CountdownTimer:Reset()
	self.m_timestamp = CurTime() + self.m_duration
end

function CountdownTimer:Start( duration )
	if duration then self.m_duration = duration end
	self.m_timestamp = CurTime() + self.m_duration
end

function CountdownTimer:Invalidate()
	self.m_timestamp = -1
end

function CountdownTimer:HasStarted()
	return self.m_timestamp > 0
end

function CountdownTimer:IsElapsed()
	return CurTime() > self.m_timestamp
end

function CountdownTimer:GetElapsedTime()
	return CurTime() - self.m_timestamp + self.m_duration
end

function CountdownTimer:GetRemainingTime()
	return self.m_timestamp - CurTime()
end

function CountdownTimer:GetCountdownDuration()
	return self.m_timestamp > 0 and self.m_duration or 0
end

--------------------------------------------------------------------------------------------------------------
-- IntervalTimer: Start(), GetElapsedTime(), HasStarted(), Invalidate(), IsLessThan( t ), IsGreaterThan( t )
--------------------------------------------------------------------------------------------------------------
local IntervalTimer = {}
IntervalTimer.__index = IntervalTimer

function NB.IntervalTimer()
	return setmetatable( { m_timestamp = -1 }, IntervalTimer )
end

function IntervalTimer:Reset()
	self.m_timestamp = CurTime()
end

IntervalTimer.Start = IntervalTimer.Reset

function IntervalTimer:Invalidate()
	self.m_timestamp = -1
end

function IntervalTimer:HasStarted()
	return self.m_timestamp > 0
end

-- Matches the SDK: an unstarted timer reports a huge elapsed time
function IntervalTimer:GetElapsedTime()
	return self:HasStarted() and ( CurTime() - self.m_timestamp ) or 99999.9
end

function IntervalTimer:IsLessThan( duration )
	return ( CurTime() - self.m_timestamp < duration ) and self:HasStarted()
end

function IntervalTimer:IsGreaterThan( duration )
	return ( CurTime() - self.m_timestamp > duration ) or not self:HasStarted()
end

--------------------------------------------------------------------------------------------------------------
-- Math helpers (mathlib / util)
--------------------------------------------------------------------------------------------------------------
function NB.RandomFloat( lo, hi )
	return math_Rand( lo, hi )
end

function NB.RandomInt( lo, hi )
	return math_random( lo, hi )
end

-- UTIL_AngleDiff: signed difference in [-180, 180]
function NB.AngleDiff( destAngle, srcAngle )
	local delta = ( destAngle - srcAngle ) % 360
	if delta > 180 then delta = delta - 360 end
	return delta
end

function NB.AngleNormalize( a )
	a = a % 360
	if a > 180 then a = a - 360 end
	return a
end

-- UTIL_VecToYaw
function NB.VecToYaw( v )
	if v.x == 0 and v.y == 0 then return 0 end
	return math.deg( math.atan2( v.y, v.x ) )
end

function NB.RemapVal( val, a, b, c, d )
	if a == b then return val >= b and d or c end
	return c + ( d - c ) * ( val - a ) / ( b - a )
end

function NB.Clamp( v, lo, hi )
	if v < lo then return lo elseif v > hi then return hi end
	return v
end

-- Flatten a vector onto the XY plane (returns a new vector)
function NB.Vec2D( v )
	return Vector( v.x, v.y, 0 )
end
