-- zombiebotintention.lua
-- Port of game/server/terror/zombiebot/zombiebotintention.cpp (InfectedIntention)
-- Owns the Behavior and routes events and contextual queries into it.

Terror = Terror or {}
Terror.ZombieBot = Terror.ZombieBot or {}

local Intention = {}
Intention.__index = Intention
Terror.ZombieBot.Intention = Intention

-- initialActionFactory() returns the root Action (InfectedExecAction)
function Intention:New( me, initialActionFactory )
	local o = setmetatable( {}, self )
	o.m_me = me
	o.m_factory = initialActionFactory
	o:Reset()
	return o
end

function Intention:Reset()
	if self.m_behavior then
		self.m_behavior:Reset( nil )
	end

	-- start our behavior
	self.m_behavior = NB.CreateBehavior( self.m_factory(), "InfectedBehavior" )
end

function Intention:Update( interval )
	if self.m_behavior then
		self.m_behavior:Update( self.m_me, interval )
	end
end

function Intention:GetBehavior() return self.m_behavior end

function Intention:ProcessEvent( eventName, ... )
	if self.m_behavior then
		self.m_behavior:ProcessEvent( eventName, ... )
	end
end

-- Contextual queries (IContextualQuery)
function Intention:ShouldPickUp( item ) return self.m_behavior:Query( "ShouldPickUp", item ) end
function Intention:ShouldHurry() return self.m_behavior:Query( "ShouldHurry" ) end
function Intention:ShouldRetreat() return self.m_behavior:Query( "ShouldRetreat" ) end
function Intention:ShouldAttack( them ) return self.m_behavior:Query( "ShouldAttack", them ) end
function Intention:IsHindrance( blocker ) return self.m_behavior:Query( "IsHindrance", blocker ) end
function Intention:IsPositionAllowed( pos ) return self.m_behavior:Query( "IsPositionAllowed", pos ) end
function Intention:SelectTargetPoint( subject ) return self.m_behavior:QueryValue( "SelectTargetPoint", subject ) end
function Intention:SelectMoreDangerousThreat( a, b ) return self.m_behavior:QueryValue( "SelectMoreDangerousThreat", a, b ) end

-- If any sub-action can't block, this bot can't block
function Intention:IsAbleToBlockMovementOf( botInMotion ) return false end

function Intention:DebugString()
	return self.m_behavior and self.m_behavior:DebugString() or "<none>"
end
