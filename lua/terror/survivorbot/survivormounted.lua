-- CPropMountedGun (prop_mounted_machine_gun, .50 cal) and CPropMinigun (prop_minigun_l4d1)
local S = Terror.Survivor
S.MountedGuns = S.MountedGuns or {}

local function Snd( name ) return Terror.ResolveSoundName( name ) end

function S.GetMountedGun( ply )
	local gun = IsValid( ply ) and ply:GetNW2Entity( "L4DMountedGun" )
	return IsValid( gun ) and gun or nil
end

local GUNS = {
	l4d2_mounted_50cal = {
		print = ".50 Cal Machine Gun", model = "models/w_models/weapons/50cal.mdl",
		rate = 8, spread = 1, overheat = 15, cooldown = 60, recover = 0, -- mounted_gun_overheat_penalty_time / cooldown
		fire = "50cal.Fire", muzzle = "weapon_muzzle_flash_50cal", shell = "weapon_shell_casing_50cal", tracer = "weapon_tracers_50cal",
		shake = true,
	},
	l4d2_minigun = {
		print = "Minigun", model = "models/w_models/weapons/w_minigun.mdl",
		rate = 25, spread = 7, overheat = 20, cooldown = 3, recover = 0, damage = 48000 / 1500,
		fire = "Minigun.Fire", spinUp = "Minigun.SpinUp", spinDown = "Minigun.SpinDown", loop = true,
		muzzle = "weapon_muzzle_flash_minigun", tracer = "weapon_tracers",
	},
}
S.MountedGunTypes = GUNS

local STAND_DISTANCE = 36
local MOUNT_COOLDOWN = 0.5
local THINK = 0.05
local MAX_YAW, MIN_PITCH, MAX_PITCH = 90, -30, 50
S.MountedGunArc = MAX_YAW

local function CommonHealth()
	local cvar = GetConVar( "z_health" )
	return cvar and cvar:GetFloat() or 50
end

local function Register( class, def )
	local ENT = { Type = "anim", Base = "base_anim", PrintName = def.print, Category = "Left 4 Dead", Spawnable = true,
		AutomaticFrameAdvance = true, L4DMountedGun = def, RenderGroup = RENDERGROUP_OPAQUE }

	function ENT:SetupDataTables()
		self:NetworkVar( "Entity", 0, "Gunner" )
		self:NetworkVar( "Float", 0, "Heat" )
		self:NetworkVar( "Bool", 0, "Overheated" )
		self:NetworkVar( "Bool", 1, "Firing" )
	end

	function ENT:Initialize()
		self:SetModel( util.IsValidModel( def.model ) and def.model or "models/props_combine/bunker_gun01.mdl" )
		if not SERVER then return end
		self:PhysicsInit( SOLID_VPHYSICS )
		self:SetMoveType( MOVETYPE_NONE )
		self:SetUseType( SIMPLE_USE )
		self.L4DBaseAngles = self:GetAngles()
		self.L4DPitch, self.L4DYaw = 0, 0
		self.L4DLastFire = 0
		self.L4DMuzzle = self:LookupAttachment( "muzzle_flash" )
		self.L4DShell = self:LookupAttachment( "shell" )
		S.MountedGuns[ self ] = true
	end

	function ENT:SpawnFunction( ply, tr, cls )
		if not tr.Hit then return end
		local ent = ents.Create( cls )
		ent:SetPos( tr.HitPos )
		ent:SetAngles( Angle( 0, ply:EyeAngles().y, 0 ) )
		ent:Spawn()
		return ent
	end

	if CLIENT then
		-- C_PropMinigun heat HUD
		function ENT:Draw() self:DrawModel() end
		return scripted_ents.Register( ENT, class )
	end

	function ENT:StandPosition()
		local base = self:GetPos() - Angle( 0, self.L4DBaseAngles.y, 0 ):Forward() * STAND_DISTANCE
		local tr = util.TraceHull( { start = base + Vector( 0, 0, 32 ), endpos = base - Vector( 0, 0, 64 ),
			mins = Vector( -16, -16, 0 ), maxs = Vector( 16, 16, 8 ), mask = MASK_PLAYERSOLID, filter = self } )
		return tr.StartSolid and base or tr.HitPos
	end

	function ENT:CanMount( ply )
		return not IsValid( self:GetGunner() ) and S.IsAlly( ply ) and not Terror.IsIncapacitated( ply )
			and not ( S.GetPinned and IsValid( S.GetPinned( ply ) ) ) and not S.GetMountedGun( ply )
			and ply:GetPos():DistToSqr( self:GetPos() ) <= 96 * 96
	end

	function ENT:Mount( ply )
		if not self:CanMount( ply ) then return false end
		local weapon = ply:GetActiveWeapon()
		ply.L4DMountWeapon = IsValid( weapon ) and weapon:GetClass() or nil
		ply:SetActiveWeapon( NULL )
		ply:SetPos( self:StandPosition() )
		ply:SetLocalVelocity( vector_origin )
		ply:SetNW2Entity( "L4DMountedGun", self )
		self:SetGunner( ply )
		self.L4DMountTime = CurTime()
		self.L4DLastFire = CurTime()
		self:NextThink( CurTime() )
		hook.Run( "L4DSurvivorMountedGun", ply, self )
		return true
	end

	function ENT:Dismount()
		local ply = self:GetGunner()
		self:StopFiring()
		self:SetGunner( NULL )
		if not IsValid( ply ) then return end
		ply:SetNW2Entity( "L4DMountedGun", NULL )
		if ply.L4DMountWeapon and ply:HasWeapon( ply.L4DMountWeapon ) then
			ply:SelectWeapon( ply.L4DMountWeapon )
		elseif S.SelectBestWeapon then
			S.SelectBestWeapon( ply )
		end
		ply.L4DMountWeapon = nil
	end

	function ENT:Use( activator )
		if self:GetGunner() == activator then
			if CurTime() - ( self.L4DMountTime or 0 ) >= MOUNT_COOLDOWN then self:Dismount() end
			return
		end
		self:Mount( activator )
	end

	function ENT:StartFiring()
		if self:GetFiring() then return end
		self:SetFiring( true )
		if def.spinUp then self:EmitSound( Snd( def.spinUp ) ) end
		if def.loop then
			self.L4DLoop = self.L4DLoop or CreateSound( self, Snd( def.fire ) )
			self.L4DLoop:Play()
		end
	end

	function ENT:StopFiring()
		if not self:GetFiring() then return end
		self:SetFiring( false )
		if self.L4DLoop then self.L4DLoop:Stop() end
		if def.spinDown then self:EmitSound( Snd( def.spinDown ) ) end
	end

	-- CPropMountedGun::UpdateHeat; guns never overheat for bots
	function ENT:UpdateHeat( dt, ply )
		if IsValid( ply ) and ply:IsBot() then return end
		local heat = self:GetHeat()
		heat = self:GetFiring() and math.min( 1, heat + dt / def.overheat ) or math.max( 0, heat - dt / def.cooldown )
		self:SetHeat( heat )
		if heat >= 1 and not self:GetOverheated() then
			self:SetOverheated( true )
			self:StopFiring()
			local att = self.L4DMuzzle > 0 and self.L4DMuzzle or 1
			ParticleEffectAttach( "minigun_overheat_smoke", PATTACH_POINT_FOLLOW, self, att )
			if IsValid( ply ) then hook.Run( "L4DMountedGunOverheated", ply, self ) end
		elseif self:GetOverheated() and heat <= def.recover then
			self:SetOverheated( false )
			self:StopParticles()
		end
	end

	-- CPropMountedGun::UpdatePoseParameters: the barrel follows the gunner's view within the gun's arc
	function ENT:Aim( ply )
		local eye = ply:EyeAngles()
		local yaw = math.Clamp( math.NormalizeAngle( eye.y - self.L4DBaseAngles.y ), -MAX_YAW, MAX_YAW )
		local pitch = math.Clamp( math.NormalizeAngle( eye.p - self.L4DBaseAngles.p ), MIN_PITCH, MAX_PITCH )
		self.L4DYaw, self.L4DPitch = yaw, pitch
		self:SetPoseParameter( "minigun_horizontal", yaw )
		self:SetPoseParameter( "minigun_vertical", -pitch )
		return Angle( self.L4DBaseAngles.p + pitch, self.L4DBaseAngles.y + yaw, 0 )
	end

	function ENT:MuzzlePos( aim )
		if self.L4DMuzzle > 0 then
			local att = self:GetAttachment( self.L4DMuzzle )
			if att then return att.Pos end
		end
		return self:WorldSpaceCenter() + aim:Forward() * 32
	end

	-- MountedGunFire / CPropMinigun::FireThink
	function ENT:Shoot( ply, aim, count )
		local src = self:MuzzlePos( aim )
		local dir = aim:Forward()
		local spread = math.sin( math.rad( def.spread ) )
		local tracerAtt = self.L4DMuzzle > 0 and self.L4DMuzzle or 0
		self:FireBullets( {
			Attacker = ply, Inflictor = self, Src = src, Dir = dir, Num = count, Spread = Vector( spread, spread, 0 ),
			Damage = def.damage or CommonHealth(), Force = 8, HullSize = 6, Tracer = 0, IgnoreEntity = ply, AmmoType = "AR2",
			Callback = function( _, tr )
				util.ParticleTracerEx( def.tracer, src, tr.HitPos, false, self:EntIndex(), tracerAtt )
			end,
		} )
		if self.L4DMuzzle > 0 then ParticleEffectAttach( def.muzzle, PATTACH_POINT_FOLLOW, self, self.L4DMuzzle ) end
		if def.shell and self.L4DShell > 0 then ParticleEffectAttach( def.shell, PATTACH_POINT, self, self.L4DShell ) end
		if not def.loop then ply:EmitSound( Snd( def.fire ) ) end
		if def.shake then util.ScreenShake( ply:WorldSpaceCenter(), 1, 0.5, 0.3, 120 ) end
	end

	function ENT:Think()
		local now = CurTime()
		local ply = self:GetGunner()
		local dt = now - ( self.L4DLastThink or now )
		self.L4DLastThink = now
		self:UpdateHeat( dt, ply )
		if not IsValid( ply ) then
			self:StopFiring()
			self:NextThink( now + 0.2 )
			return true
		end
		if ply:GetNW2Entity( "L4DMountedGun" ) ~= self or not ply:Alive() or Terror.IsIncapacitated( ply ) or Terror.IsInfectedTeam( ply )
			or ( S.GetPinned and IsValid( S.GetPinned( ply ) ) ) or ply:GetPos():DistToSqr( self:GetPos() ) > 128 * 128 then
			self:Dismount()
			self:NextThink( now + 0.2 )
			return true
		end

		local aim = self:Aim( ply )
		local wantFire = ply:KeyDown( IN_ATTACK ) or ply.L4DMountFire
		if wantFire and not self:GetOverheated() then
			self:StartFiring()
			local interval = 1 / def.rate
			local shots = math.floor( ( now - self.L4DLastFire ) / interval )
			if shots > 0 then
				self.L4DLastFire = self.L4DLastFire + shots * interval
				self:Shoot( ply, aim, math.min( shots, 6 ) )
			end
		else
			if wantFire and self:GetOverheated() and now - ( self.L4DEmptyClick or 0 ) > 0.5 then
				self.L4DEmptyClick = now
				ply:EmitSound( Snd( "Default.ClipEmpty_Rifle" ) )
			end
			self:StopFiring()
			self.L4DLastFire = now
			if now - ( self.L4DMountTime or 0 ) >= MOUNT_COOLDOWN
				and ply:KeyDown( bit.bor( IN_ATTACK2, IN_FORWARD, IN_BACK, IN_MOVELEFT, IN_MOVERIGHT, IN_JUMP ) ) then
				self:Dismount()
			end
		end
		self:NextThink( now + THINK )
		return true
	end

	function ENT:OnRemove()
		self:Dismount()
		if self.L4DLoop then self.L4DLoop:Stop() end
		S.MountedGuns[ self ] = nil
	end

	scripted_ents.Register( ENT, class )
end

for class, def in pairs( GUNS ) do Register( class, def ) end

-- the gunner is locked in place behind the gun
hook.Add( "SetupMove", "Terror.SurvivorMountedGun", function( ply, mv )
	if not S.GetMountedGun( ply ) then return end
	mv:SetForwardSpeed( 0 )
	mv:SetSideSpeed( 0 )
	mv:SetUpSpeed( 0 )
	mv:SetVelocity( vector_origin )
	mv:SetButtons( bit.band( mv:GetButtons(), bit.bnot( IN_JUMP + IN_DUCK ) ) )
end )

if CLIENT then
	hook.Add( "HUDPaint", "Terror.SurvivorMountedGun", function()
		local ply = LocalPlayer()
		local gun = S.GetMountedGun( ply )
		if not gun or not gun.GetHeat or ply:IsBot() then return end
		local heat = gun:GetHeat()
		if heat <= 0 then return end
		local w, h = 200, 10
		local x, y = ScrW() / 2 - w / 2, ScrH() * 0.62
		surface.SetDrawColor( 0, 0, 0, 160 )
		surface.DrawRect( x - 2, y - 2, w + 4, h + 4 )
		local over = gun:GetOverheated()
		surface.SetDrawColor( 255, over and 40 or math.floor( 200 * ( 1 - heat ) ), 0, 220 )
		surface.DrawRect( x, y, w * heat, h )
		if over then draw.SimpleText( "OVERHEATED", "DermaDefaultBold", ScrW() / 2, y - 6, Color( 255, 60, 30 ), TEXT_ALIGN_CENTER, TEXT_ALIGN_BOTTOM ) end
	end )
	return
end

-- SurvivorBot use of mounted guns (SurvivorBot::UseMountedGun / sb_minigun_distance)
function S.FindMountedGun( ply, range )
	local best, bestDist
	for gun in pairs( S.MountedGuns ) do
		if IsValid( gun ) and not IsValid( gun:GetGunner() ) then
			local dist = ply:GetPos():DistToSqr( gun:GetPos() )
			if dist <= range * range and ( not bestDist or dist < bestDist ) then best, bestDist = gun, dist end
		end
	end
	return best
end

-- a threat inside the gun's firing arc
function S.InMountedArc( gun, pos )
	local offset = pos - gun:GetPos()
	local ang = offset:Angle()
	local base = gun.L4DBaseAngles or gun:GetAngles()
	return math.abs( math.NormalizeAngle( ang.y - base.y ) ) <= MAX_YAW
		and math.NormalizeAngle( ang.p - base.p ) >= MIN_PITCH and math.NormalizeAngle( ang.p - base.p ) <= MAX_PITCH
end

hook.Add( "PlayerDeath", "Terror.SurvivorMountedGun", function( ply )
	local gun = S.GetMountedGun( ply )
	if gun and gun.Dismount then gun:Dismount() end
end )
