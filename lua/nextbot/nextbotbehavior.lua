-- nextbotbehavior.lua
-- Port of game/server/NextBot/nextbotbehavior.h
--
-- A Behavior is a stack-based state machine of Actions.
-- Each Action may:
--   * CHANGE_TO another Action (replaces itself)
--   * SUSPEND_FOR another Action (new Action goes on top of the stack, this one resumes when it is DONE)
--   * be DONE (resumes the Action buried under it)
-- Each Action may also contain a child Action (InitialContainedAction), which runs while the parent runs.
-- Events are delivered to the active Action, which may request a transition with a priority.

NB = NB or {}

--------------------------------------------------------------------------------------------------------------
-- Result types and priorities
--------------------------------------------------------------------------------------------------------------
local CONTINUE    = 0
local CHANGE_TO   = 1
local SUSPEND_FOR = 2
local DONE        = 3
local SUSTAIN     = 4

NB.CONTINUE, NB.CHANGE_TO, NB.SUSPEND_FOR, NB.DONE, NB.SUSTAIN = CONTINUE, CHANGE_TO, SUSPEND_FOR, DONE, SUSTAIN

NB.RESULT_NONE      = 0
NB.RESULT_TRY       = 1
NB.RESULT_IMPORTANT = 2
NB.RESULT_CRITICAL  = 3

local RESULT_NONE, RESULT_TRY, RESULT_CRITICAL = NB.RESULT_NONE, NB.RESULT_TRY, NB.RESULT_CRITICAL

local TYPE_NAMES = { [CONTINUE] = "CONTINUE", [CHANGE_TO] = "CHANGE_TO", [SUSPEND_FOR] = "SUSPEND_FOR", [DONE] = "DONE", [SUSTAIN] = "SUSTAIN" }

-- QueryResultType
NB.ANSWER_NO        = 0
NB.ANSWER_YES       = 1
NB.ANSWER_UNDEFINED = 2

local ANSWER_UNDEFINED = NB.ANSWER_UNDEFINED

local function MakeResult( resultType, action, reason, priority )
	return { m_type = resultType, m_action = action, m_reason = reason, m_priority = priority or RESULT_TRY }
end

local function IsRequestingChange( r )
	return r.m_type == CHANGE_TO or r.m_type == SUSPEND_FOR or r.m_type == DONE
end

local function IsContinue( r )
	return r.m_type == CONTINUE
end

local NO_RESULT = MakeResult( CONTINUE, nil, nil, RESULT_NONE )

local debugCvar = CreateConVar( "nb_debug_behavior", "0", FCVAR_CHEAT, "Print NextBot Action transitions to the console (1 = all bots, or an entity index)" )

local function IsDebugging( actor )
	local v = debugCvar:GetInt()
	if v == 0 then return false end
	return v == 1 or ( IsValid( actor ) and actor:EntIndex() == v )
end

local function DebugMsg( actor, behavior, ... )
	if not IsDebugging( actor ) then return end
	MsgC( Color( 255, 255, 150 ), string.format( "%3.2f: %s(#%d):%s: ", CurTime(), IsValid( actor ) and actor:GetClass() or "?", IsValid( actor ) and actor:EntIndex() or -1, behavior and behavior.m_name or "?" ) )
	MsgC( Color( 255, 255, 255 ), ..., "\n" )
end

--------------------------------------------------------------------------------------------------------------
-- Action
--------------------------------------------------------------------------------------------------------------
local Action = {}
Action.__index = Action
Action.m_className = "Action"
NB.Action = Action

-- Define a new Action class. 'base' defaults to NB.Action.
function NB.DefineAction( name, base )
	base = base or Action
	local cls = setmetatable( {}, { __index = base } )
	cls.__index = cls
	cls.m_className = name
	cls.BaseClass = base
	return cls
end

-- Instantiate an Action: Class:New( ... ) calls Class:Init( ... ) if present
function Action:New( ... )
	local o = setmetatable( {}, self )
	o.m_parent = nil
	o.m_child = nil
	o.m_buriedUnderMe = nil
	o.m_coveringMe = nil
	o.m_actor = nil
	o.m_behavior = nil
	o.m_isStarted = false
	o.m_isSuspended = false
	o.m_eventResult = NO_RESULT
	if o.Init then o:Init( ... ) end
	return o
end

function Action:GetName() return self.m_className end
function Action:GetActor() return self.m_actor end
function Action:GetParentAction() return self.m_parent end
function Action:GetActiveChildAction() return self.m_child end
function Action:GetActionBuriedUnderMe() return self.m_buriedUnderMe end
function Action:GetActionCoveringMe() return self.m_coveringMe end
function Action:IsActive() return self.m_isStarted and not self.m_isSuspended end
function Action:IsSuspended() return self.m_isSuspended end

-- Is the given action (by class name) anywhere in our parent chain?
function Action:IsNamed( name ) return self.m_className == name end

-- Result constructors --------------------------------------------------------------------------------------
function Action:Continue() return MakeResult( CONTINUE ) end
function Action:ChangeTo( action, reason ) return MakeResult( CHANGE_TO, action, reason ) end
function Action:Done( reason ) return MakeResult( DONE, nil, reason ) end

function Action:SuspendFor( action, reason )
	-- clear any pending transitions requested by events, or this SuspendFor will
	-- immediately be out of scope and destroyed
	self.m_eventResult = NO_RESULT
	return MakeResult( SUSPEND_FOR, action, reason )
end

function Action:TryContinue( priority ) return MakeResult( CONTINUE, nil, nil, priority or RESULT_TRY ) end
function Action:TryChangeTo( action, priority, reason ) return MakeResult( CHANGE_TO, action, reason, priority or RESULT_TRY ) end
function Action:TrySuspendFor( action, priority, reason ) return MakeResult( SUSPEND_FOR, action, reason, priority or RESULT_TRY ) end
function Action:TryDone( priority, reason ) return MakeResult( DONE, nil, reason, priority or RESULT_TRY ) end
function Action:TryToSustain( priority, reason ) return MakeResult( SUSTAIN, nil, reason, priority or RESULT_TRY ) end

-- Overridables ---------------------------------------------------------------------------------------------
function Action:OnStart( me, priorAction ) return self:Continue() end
function Action:Update( me, interval ) return self:Continue() end
function Action:OnEnd( me, nextAction ) end
function Action:OnSuspend( me, interruptingAction ) return self:Continue() end
function Action:OnResume( me, interruptingAction ) return self:Continue() end
function Action:InitialContainedAction( me ) return nil end

-- Fallback for any event handler that an Action doesn't implement
local function DefaultEventHandler( self ) return NO_RESULT end

--------------------------------------------------------------------------------------------------------------
-- Pending event bookkeeping
--------------------------------------------------------------------------------------------------------------
function Action:IsOutOfScope()
	local under = self.m_buriedUnderMe
	while under do
		local t = under.m_eventResult.m_type
		if t == CHANGE_TO or t == DONE then
			return true
		end
		under = under.m_buriedUnderMe
	end
	return false
end

function Action:ProcessPendingEvents()
	-- if an event has requested a change, honor it
	if IsRequestingChange( self.m_eventResult ) then
		local r = self.m_eventResult
		self.m_eventResult = NO_RESULT
		return MakeResult( r.m_type, r.m_action, r.m_reason )
	end

	-- check for pending event changes buried in the stack
	local under = self.m_buriedUnderMe
	while under do
		if under.m_eventResult.m_type == SUSPEND_FOR then
			local r = under.m_eventResult
			under.m_eventResult = NO_RESULT
			return MakeResult( r.m_type, r.m_action, r.m_reason )
		end
		under = under.m_buriedUnderMe
	end

	return self:Continue()
end

function Action:StorePendingEventResult( result, eventName )
	if IsContinue( result ) then return end

	local stored = self.m_eventResult
	if result.m_priority > stored.m_priority then
		self.m_eventResult = result
	elseif result.m_priority == stored.m_priority and stored.m_type == SUSTAIN then
		self.m_eventResult = result
	elseif result.m_priority == RESULT_CRITICAL and IsDebugging( self.m_actor ) then
		MsgN( string.format( "%3.2f: WARNING: %s::%s() RESULT_CRITICAL collision", CurTime(), self:GetName(), eventName ) )
	end
end

--------------------------------------------------------------------------------------------------------------
-- State transition machinery
--------------------------------------------------------------------------------------------------------------
function Action:InvokeOnStart( actor, behavior, priorAction, buriedUnderMeAction )
	DebugMsg( actor, behavior, " STARTING ", self:GetName() )

	-- these value must be valid before invoking OnStart, in case an OnSuspend happens
	self.m_isStarted = true
	self.m_actor = actor
	self.m_behavior = behavior

	-- maintain parent/child relationship during transitions
	if priorAction then
		self.m_parent = priorAction.m_parent
	end

	if self.m_parent then
		-- child pointer of an Action always points to the ACTIVE child
		self.m_parent.m_child = self
	end

	-- maintain stack pointers
	self.m_buriedUnderMe = buriedUnderMeAction
	if buriedUnderMeAction then
		buriedUnderMeAction.m_coveringMe = self
	end

	self.m_coveringMe = nil

	-- start ourselves
	local result = self:OnStart( actor, priorAction )

	-- start the optional child action
	self.m_child = self:InitialContainedAction( actor )
	if self.m_child then
		self.m_child.m_parent = self
		self.m_child = self.m_child:ApplyResult( actor, behavior, self:ChangeTo( self.m_child, "Starting child Action" ) )
	end

	return result
end

function Action:InvokeUpdate( actor, behavior, interval )
	-- an explicit "out of scope" check is needed here to prevent any
	-- pending events causing an out of scope action to linger
	if self:IsOutOfScope() then
		return self:Done( "Out of scope" )
	end

	if not self.m_isStarted then
		return self:ChangeTo( self, "Starting Action" )
	end

	-- honor any pending event results
	local eventResult = self:ProcessPendingEvents()
	if not IsContinue( eventResult ) then
		return eventResult
	end

	-- update ourselves
	local result = self:Update( actor, interval )

	-- update our child action
	if not IsRequestingChange( result ) and self.m_child then
		local child = self.m_child
		self.m_child = child:ApplyResult( actor, behavior, child:InvokeUpdate( actor, behavior, interval ) )
	end

	return result
end

function Action:InvokeOnEnd( actor, behavior, nextAction )
	if not self.m_isStarted then return end

	DebugMsg( actor, behavior, " ENDING ", self:GetName() )

	self.m_isStarted = false

	-- leave ourself
	self:OnEnd( actor, nextAction )

	-- tell child Action(s) to leave (but don't disturb the list itself)
	local child = self.m_child
	while child do
		local nextChild = child.m_buriedUnderMe
		child:InvokeOnEnd( actor, behavior, nextAction )
		child = nextChild
	end

	-- leave any Actions stacked on top of me
	if self.m_coveringMe then
		self.m_coveringMe:InvokeOnEnd( actor, behavior, nextAction )
	end
end

function Action:InvokeOnSuspend( actor, behavior, interruptingAction )
	DebugMsg( actor, behavior, " SUSPENDING ", self:GetName() )

	self.m_isSuspended = true
	local result = self:OnSuspend( actor, interruptingAction )

	if result.m_type == DONE then
		-- we want to be replaced instead of suspended
		self:InvokeOnEnd( actor, behavior, nil )
		return self.m_buriedUnderMe
	end

	-- suspend child Action
	if self.m_child then
		self.m_child = self.m_child:InvokeOnSuspend( actor, behavior, interruptingAction )
	end

	return self
end

function Action:InvokeOnResume( actor, behavior, interruptingAction )
	DebugMsg( actor, behavior, " RESUMING ", self:GetName() )

	if not self.m_isSuspended then
		return self:Continue()
	end

	if IsRequestingChange( self.m_eventResult ) then
		-- not actually being resumed, a change is already pending from a prior event
		return self:Continue()
	end

	self.m_isSuspended = false
	self.m_coveringMe = nil

	if self.m_parent then
		self.m_parent.m_child = self
	end

	local result = self:OnResume( actor, interruptingAction )

	-- resume child Action
	if not IsRequestingChange( result ) and self.m_child then
		local child = self.m_child
		self.m_child = child:ApplyResult( actor, behavior, child:InvokeOnResume( actor, behavior, interruptingAction ) )
	end

	return result
end

function Action:ApplyResult( actor, behavior, result )
	local newAction = result.m_action
	local rtype = result.m_type

	if rtype == CHANGE_TO then
		if not newAction then
			ErrorNoHalt( "NextBot: Attempted CHANGE_TO to a nil Action from " .. self:GetName() .. "\n" )
			return self
		end

		if self == newAction then
			DebugMsg( actor, behavior, "START ", newAction:GetName(), result.m_reason and ( "  (" .. result.m_reason .. ")" ) or "" )
		else
			DebugMsg( actor, behavior, self:GetName(), " CHANGE_TO ", newAction:GetName(), result.m_reason and ( "  (" .. result.m_reason .. ")" ) or "" )
		end

		-- we are done
		self:InvokeOnEnd( actor, behavior, newAction )

		-- start the new Action
		local startResult = newAction:InvokeOnStart( actor, behavior, self, self.m_buriedUnderMe )

		return newAction:ApplyResult( actor, behavior, startResult )

	elseif rtype == SUSPEND_FOR then
		-- interrupting Action always goes on the TOP of the stack - find it
		local topAction = self
		while topAction.m_coveringMe do
			topAction = topAction.m_coveringMe
		end

		DebugMsg( actor, behavior, self:GetName(), " caused ", topAction:GetName(), " to SUSPEND_FOR ", newAction:GetName(), result.m_reason and ( "  (" .. result.m_reason .. ")" ) or "" )

		-- suspend the Action we just covered up
		topAction = topAction:InvokeOnSuspend( actor, behavior, newAction )

		-- begin the interrupting Action
		local startResult = newAction:InvokeOnStart( actor, behavior, topAction, topAction )

		return newAction:ApplyResult( actor, behavior, startResult )

	elseif rtype == DONE then
		-- resume buried action
		local resumedAction = self.m_buriedUnderMe

		if not resumedAction then
			-- all Actions complete
			self:InvokeOnEnd( actor, behavior, nil )
			return nil
		end

		DebugMsg( actor, behavior, self:GetName(), " DONE, RESUME ", resumedAction:GetName(), result.m_reason and ( "  (" .. result.m_reason .. ")" ) or "" )

		-- we are finished
		self:InvokeOnEnd( actor, behavior, resumedAction )

		-- resume uncovered action
		local resumeResult = resumedAction:InvokeOnResume( actor, behavior, self )

		return resumedAction:ApplyResult( actor, behavior, resumeResult )
	end

	-- CONTINUE / SUSTAIN
	return self
end

--------------------------------------------------------------------------------------------------------------
-- Event propagation (PROCESS_EVENT macro)
--------------------------------------------------------------------------------------------------------------
function Action:ProcessEvent( eventName, ... )
	if not self.m_isStarted then return end

	local actor = self.m_actor
	local action = self
	local result

	while action do
		local handler = action[ eventName ]
		if handler then
			result = handler( action, actor, ... ) or NO_RESULT
		else
			result = NO_RESULT
		end

		if not IsContinue( result ) then break end

		action = action.m_buriedUnderMe
	end

	if action then
		if IsRequestingChange( result ) then
			DebugMsg( actor, self.m_behavior, action:GetName(), " responded to EVENT ", eventName, " with ", TYPE_NAMES[ result.m_type ], " ", result.m_action and result.m_action:GetName() or "", " ", result.m_reason or "" )
		end
		action:StorePendingEventResult( result, eventName )
	end

	-- propagate event to our active child (the contained responder)
	local child = self.m_child
	if child then
		child:ProcessEvent( eventName, ... )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Debug
--------------------------------------------------------------------------------------------------------------
function Action:BuildDecoratedName( action )
	local name = action:GetName()
	if action.m_child then
		name = name .. "( " .. self:BuildDecoratedName( action.m_child ) .. " )"
	end
	if action.m_buriedUnderMe then
		name = name .. "<<" .. self:BuildDecoratedName( action.m_buriedUnderMe )
	end
	return name
end

function Action:GetFullName()
	local names = {}
	local a = self
	while a do
		table.insert( names, 1, a:GetName() )
		a = a.m_parent
	end
	return table.concat( names, "/" )
end

function Action:DebugString()
	-- find root
	local root = self
	while root.m_parent do root = root.m_parent end
	return self:BuildDecoratedName( root )
end

--------------------------------------------------------------------------------------------------------------
-- Behavior
--------------------------------------------------------------------------------------------------------------
local Behavior = {}
Behavior.__index = Behavior
NB.Behavior = Behavior

function NB.CreateBehavior( initialAction, name )
	return setmetatable( { m_action = initialAction, m_name = name or "Behavior", m_me = nil }, Behavior )
end

function Behavior:Reset( action )
	if self.m_me and self.m_action then
		self.m_action:InvokeOnEnd( self.m_me, self, nil )
		self.m_me = nil
	end
	self.m_action = action
end

function Behavior:IsEmpty()
	return self.m_action == nil
end

function Behavior:GetName()
	return self.m_name
end

function Behavior:Update( me, interval )
	if not me or not self.m_action then return end
	self.m_me = me
	local action = self.m_action
	self.m_action = action:ApplyResult( me, self, action:InvokeUpdate( me, self, interval ) )
end

function Behavior:Resume( me )
	if not me or not self.m_action then return end
	local action = self.m_action
	self.m_action = action:ApplyResult( me, self, action:InvokeOnResume( me, self, nil ) )
end

function Behavior:ProcessEvent( eventName, ... )
	if self.m_action then
		self.m_action:ProcessEvent( eventName, ... )
	end
end

function Behavior:DebugString()
	return self.m_action and self.m_action:DebugString() or "<empty>"
end

-- Contextual query: innermost child first, then buried Actions, then the parent's stack
function Behavior:Query( queryName, ... )
	local result = ANSWER_UNDEFINED
	local action = self.m_action
	if not action then return result end

	local child = action.m_child
	while child do
		action = child
		child = action.m_child
	end

	while action and result == ANSWER_UNDEFINED do
		local containingAction = action.m_parent

		while action and result == ANSWER_UNDEFINED do
			local fn = action[ queryName ]
			if fn then
				local r = fn( action, self.m_me, ... )
				if r ~= nil then result = r end
			end
			action = action.m_buriedUnderMe
		end

		action = containingAction
	end

	return result
end

-- Contextual query that returns a value (SelectTargetPoint, SelectMoreDangerousThreat, etc). Returns nil if undefined.
function Behavior:QueryValue( queryName, ... )
	local action = self.m_action
	if not action then return nil end

	local child = action.m_child
	while child do
		action = child
		child = action.m_child
	end

	while action do
		local containingAction = action.m_parent
		while action do
			local fn = action[ queryName ]
			if fn then
				local r = fn( action, self.m_me, ... )
				if r ~= nil then return r end
			end
			action = action.m_buriedUnderMe
		end
		action = containingAction
	end

	return nil
end
