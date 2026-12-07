-- infectedshoved.lua
-- Port of game/server/terror/zombiebot/infected/infectedshoved.h
-- Author: Michael Booth, May 2006
-- Copyright (c) 2006 Turtle Rock Studios, Inc. - All Rights Reserved
--
-- Stumble backwards from a shove

local InfectedShoved = NB.DefineAction( "InfectedShoved" )
Terror.Actions.InfectedShoved = InfectedShoved

-- defined in infectedattack.cpp (CreateConVar with the same name returns the existing one)
local ZombieShoveFriendSpeed = CreateConVar( "z_shove_friend_speed", "130", FCVAR_CHEAT )

local MOTION_CONTROLLED_XY = NB.MOTION_CONTROLLED_XY

local SHOVED_DONE_ACTIVITIES = {
	ACT_TERROR_SHOVED_FORWARD = true,
	ACT_TERROR_SHOVED_BACKWARD = true,
	ACT_TERROR_SHOVED_LEFTWARD = true,
	ACT_TERROR_SHOVED_RIGHTWARD = true,
	ACT_TERROR_SHOVED_BACKWARD_INTO_WALL = true,
	ACT_TERROR_SHOVED_FORWARD_INTO_WALL = true,
	ACT_TERROR_SHOVED_LEFTWARD_INTO_WALL = true,
	ACT_TERROR_SHOVED_RIGHTWARD_INTO_WALL = true,
}

local SHOVED_FROM_SIT_ACTIVITIES = {
	ACT_TERROR_SHOVED_BACKWARD_FROM_SIT = true,
	ACT_TERROR_SHOVED_LEFTWARD_FROM_SIT = true,
	ACT_TERROR_SHOVED_RIGHTWARD_FROM_SIT = true,
}

-- CBaseEntity::GetAbsVelocity equivalent for our bot (root motion or locomotion velocity)
local function GetAbsVelocity( me )
	local body = me:GetBodyInterface()
	if body and body:HasActivityType( bit.bor( NB.MOTION_CONTROLLED_XY, NB.MOTION_CONTROLLED_Z ) ) then
		return body:GetMotionVelocity()
	end
	local mover = me:GetLocomotionInterface()
	return mover and mover:GetVelocity() or me:GetVelocity()
end

-- GMod's OnContact has no CGameTrace - reconstruct one by sweeping our hull a little along our motion
local function TraceContact( me, velocity )
	local body = me:GetBodyInterface()
	local mover = me:GetLocomotionInterface()

	local dir = Vector( velocity.x, velocity.y, 0 )
	if dir:IsZero() then
		dir = me:GetForward()
		dir.z = 0
	end
	dir:Normalize()

	local step = mover and mover:GetStepHeight() or 18
	local mins, maxs = body:GetHullMins(), body:GetHullMaxs()
	mins.z = step
	if maxs.z <= mins.z then maxs.z = mins.z + 1 end

	local pos = me:GetPos()
	return util.TraceHull( {
		start = pos,
		endpos = pos + dir * 16,
		mins = mins,
		maxs = maxs,
		mask = body:GetSolidMask(),
		filter = Terror.InfectedTraceFilter( me ),
	} )
end

--------------------------------------------------------------------------------------------------------------
function InfectedShoved:Init( pusher, nextAction )
	self.m_pusher = pusher
	if IsValid( pusher ) then
		self.m_pusherPosition = pusher:WorldSpaceCenter()
	else
		self.m_pusherPosition = Vector( 0, 0, 0 )
	end

	self.m_nextAction = nextAction
end

-- (~InfectedShoved deleted the unused m_nextAction - garbage collected in Lua)

--------------------------------------------------------------------------------------------------------------
function InfectedShoved:OnStart( me, priorAction )
	if Terror.INFECTED_FLAG_FLEE and me:HasInfectedFlags( Terror.INFECTED_FLAG_FLEE ) then
		local pusher = self.m_pusher
		if IsValid( pusher ) and Terror.IsValidTarget( pusher ) then
			self.m_nextAction = Terror.Actions.InfectedFlee:New()
		end
	end

	-- start reaction
	local mover = me:GetLocomotionInterface()

	if mover:IsUsingLadder() or				-- cant be shoved on a ladder
	   not self:StartShovedActivity( me ) then	-- cant do shove animation for some reason
		-- change to "next" Action if we have one
		if self.m_nextAction then
			local nextAction = self.m_nextAction

			-- clear the pointer since it is becoming active
			self.m_nextAction = nil

			return self:ChangeTo( nextAction )
		end

		return self:Done()
	end

	Terror.EmitSound( me, "Weapon.HitInfected" )

	-- (Witch "WitchZombie.Rage" branch dropped - no Witch in GMod)
	me:Vocalize( "Zombie.Shoved", true )

	return self:Continue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedShoved:OnAnimationActivityComplete( me, activity )
	local isDone = false

	if SHOVED_DONE_ACTIVITIES[ activity ] then
		isDone = true
	elseif SHOVED_FROM_SIT_ACTIVITIES[ activity ] then
		-- this activity ends with us standing
		me:GetBodyInterface():SetDesiredPosture( NB.STAND )
		isDone = true
	end

	if isDone then
		-- change to "next" Action if we have one
		if self.m_nextAction then
			local nextAction = self.m_nextAction

			-- clear the pointer since it is becoming active
			self.m_nextAction = nil

			return self:TryChangeTo( nextAction )
		end

		return self:TryDone()
	end

	return self:TryContinue()
end

--------------------------------------------------------------------------------------------------------------
function InfectedShoved:OnShoved( me, pusher )
	-- re-shove
	self:StartShovedActivity( me )

	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
function InfectedShoved:OnInjured( me, info )
	-- don't react until shove is completed
	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
function InfectedShoved:OnContact( me, other )
	local velocity = GetAbsVelocity( me )
	local speed = velocity:Length()

	if speed > ZombieShoveFriendSpeed:GetFloat() then
		if IsValid( other ) and other ~= me and Terror.IsInfected( other ) and other.OnShoved then
			-- we were shoved into another NextBot - shove them, too
			other:OnShoved( me )
		end
	end

	-- if we stumble into a wall, react to it
	local bumpSpeed = 50.0
	if speed > bumpSpeed then
		local result = TraceContact( me, velocity )

		if result.Hit and
		   result.HitWorld and
		   not result.StartSolid and
		   result.HitNormal.z < 0.5 then
			local body = me:GetBodyInterface()
			if body then
				if body:IsActivity( "ACT_TERROR_SHOVED_BACKWARD" ) then
					body:StartActivity( "ACT_TERROR_SHOVED_BACKWARD_INTO_WALL", MOTION_CONTROLLED_XY )
				elseif body:IsActivity( "ACT_TERROR_SHOVED_FORWARD" ) then
					body:StartActivity( "ACT_TERROR_SHOVED_FORWARD_INTO_WALL", MOTION_CONTROLLED_XY )
				elseif body:IsActivity( "ACT_TERROR_SHOVED_LEFTWARD" ) then
					body:StartActivity( "ACT_TERROR_SHOVED_LEFTWARD_INTO_WALL", MOTION_CONTROLLED_XY )
				elseif body:IsActivity( "ACT_TERROR_SHOVED_RIGHTWARD" ) then
					body:StartActivity( "ACT_TERROR_SHOVED_RIGHTWARD_INTO_WALL", MOTION_CONTROLLED_XY )
				end
			end
		end
	end

	return self:TryToSustain()
end

--------------------------------------------------------------------------------------------------------------
-- Don't collide with others if we're both stumbling from a shove
function InfectedShoved:IsAbleToBlockMovementOf( me, botInMotion )
	if IsValid( botInMotion ) and botInMotion.GetBodyInterface then
		local theirBody = botInMotion:GetBodyInterface()
		if theirBody then
			if theirBody:IsActivity( "ACT_TERROR_SHOVED_FORWARD" ) or
			   theirBody:IsActivity( "ACT_TERROR_SHOVED_BACKWARD" ) or
			   theirBody:IsActivity( "ACT_TERROR_SHOVED_LEFTWARD" ) or
			   theirBody:IsActivity( "ACT_TERROR_SHOVED_RIGHTWARD" ) then
				-- we're both being shoved - don't block
				return false
			end
		end
	end

	return true
end

--------------------------------------------------------------------------------------------------------------
-- Start appropriate animation based on direction of the shove
function InfectedShoved:StartShovedActivity( me )
	-- start reaction
	local body = me:GetBodyInterface()

	local to = self.m_pusherPosition - me:GetPos()
	to.z = 0
	to:Normalize()

	-- BodyDirection2D
	local forward = me:GetForward()
	forward.z = 0
	forward:Normalize()

	local c45 = 0.7071
	local dotForward = to:Dot( forward )

	if dotForward > c45 then
		if body:IsActualPosture( NB.STAND ) then
			if not body:StartActivity( "ACT_TERROR_SHOVED_BACKWARD", MOTION_CONTROLLED_XY ) then
				return false
			end

			-- make sure desired posture matches in case we were in the process of changing it
			body:SetDesiredPosture( NB.STAND )
		elseif body:IsActualPosture( NB.SIT ) then
			if not body:StartActivity( "ACT_TERROR_SHOVED_BACKWARD_FROM_SIT", MOTION_CONTROLLED_XY ) then
				-- no sitting stumble - fall back to standing stumble
				if not body:StartActivity( "ACT_TERROR_SHOVED_BACKWARD", MOTION_CONTROLLED_XY ) then
					return false
				end

				-- make sure desired posture matches in case we were in the process of changing it
				body:SetDesiredPosture( NB.STAND )
			end

			-- make sure desired posture matches in case we were in the process of changing it
			body:SetDesiredPosture( NB.SIT )
		else
			return false
		end

		-- align angles to pushaway vector
		me:SetAngles( to:Angle() )
	elseif dotForward < -c45 then
		if body:IsActualPosture( NB.STAND ) or body:IsActualPosture( NB.SIT ) then
			if not body:StartActivity( "ACT_TERROR_SHOVED_FORWARD", MOTION_CONTROLLED_XY ) then
				return false
			end

			-- make sure desired posture matches in case we were in the process of changing it
			body:SetDesiredPosture( NB.STAND )
		else
			return false
		end

		-- align angles to pushaway vector
		me:SetAngles( ( -to ):Angle() )
	else
		local side = Vector( -forward.y, forward.x, 0 )

		if to:Dot( side ) > c45 then
			if body:IsActualPosture( NB.STAND ) then
				if not body:StartActivity( "ACT_TERROR_SHOVED_RIGHTWARD", MOTION_CONTROLLED_XY ) then
					return false
				end

				-- make sure desired posture matches in case we were in the process of changing it
				body:SetDesiredPosture( NB.STAND )
			elseif body:IsActualPosture( NB.SIT ) then
				if not body:StartActivity( "ACT_TERROR_SHOVED_RIGHTWARD_FROM_SIT", MOTION_CONTROLLED_XY ) then
					-- no sitting stumble - fall back to standing stumble
					if not body:StartActivity( "ACT_TERROR_SHOVED_RIGHTWARD", MOTION_CONTROLLED_XY ) then
						return false
					end

					-- make sure desired posture matches in case we were in the process of changing it
					body:SetDesiredPosture( NB.STAND )
				end

				-- make sure desired posture matches in case we were in the process of changing it
				body:SetDesiredPosture( NB.SIT )
			else
				return false
			end

			-- align angles to pushaway vector
			me:SetAngles( Vector( to.y, -to.x, 0 ):Angle() )
		else
			if body:IsActualPosture( NB.STAND ) then
				if not body:StartActivity( "ACT_TERROR_SHOVED_LEFTWARD", MOTION_CONTROLLED_XY ) then
					return false
				end

				-- make sure desired posture matches in case we were in the process of changing it
				body:SetDesiredPosture( NB.STAND )
			elseif body:IsActualPosture( NB.SIT ) then
				if not body:StartActivity( "ACT_TERROR_SHOVED_LEFTWARD_FROM_SIT", MOTION_CONTROLLED_XY ) then
					-- no sitting stumble - fall back to standing stumble
					if not body:StartActivity( "ACT_TERROR_SHOVED_LEFTWARD", MOTION_CONTROLLED_XY ) then
						return false
					end

					-- make sure desired posture matches in case we were in the process of changing it
					body:SetDesiredPosture( NB.STAND )
				end

				-- make sure desired posture matches in case we were in the process of changing it
				body:SetDesiredPosture( NB.SIT )
			else
				return false
			end

			-- align angles to pushaway vector
			me:SetAngles( Vector( -to.y, to.x, 0 ):Angle() )
		end
	end

	return true
end
