-- weapon_tank_claw: the Tank's fists (CTankClaw). Primary = swing, secondary = rock throw.
-- Used by human and FakeClient bot Tanks; the swing/throw logic lives in terror/tank/tankabilities.lua.
AddCSLuaFile()

SWEP.PrintName = "Tank Claw"
SWEP.Author = "Valve (port)"
SWEP.Category = "Left 4 Dead"
SWEP.Spawnable = false
SWEP.AdminOnly = true

SWEP.ViewModel = "models/v_models/weapons/v_claw_hulk.mdl"
SWEP.WorldModel = ""
SWEP.UseHands = false
SWEP.ViewModelFOV = 60
SWEP.DrawAmmo = false
SWEP.DrawCrosshair = true
SWEP.Slot = 0
SWEP.SlotPos = 0

SWEP.Primary.ClipSize = -1
SWEP.Primary.DefaultClip = -1
SWEP.Primary.Automatic = true
SWEP.Primary.Ammo = "none"

SWEP.Secondary.ClipSize = -1
SWEP.Secondary.DefaultClip = -1
SWEP.Secondary.Automatic = true
SWEP.Secondary.Ammo = "none"

function SWEP:Initialize()
	self:SetHoldType( "fist" )
end

local function UpdateViewModel( self )
	local owner = self:GetOwner()
	if not ( IsValid( owner ) and owner:IsPlayer() ) then return end
	local vm = owner:GetViewModel()
	if not IsValid( vm ) then return end
	local mdl = Terror.Tank.GetViewModel( owner:GetModel() )
	if vm:GetModel() ~= mdl then vm:SetWeaponModel( mdl, self ) end
end

function SWEP:Deploy()
	UpdateViewModel( self )
	self:SendWeaponAnim( ACT_VM_DEPLOY )
	return true
end

function SWEP:PrimaryAttack()
	local owner = self:GetOwner()
	if not Terror.Tank.IsPlayerTank( owner ) then return end
	self:SetNextPrimaryFire( CurTime() + 0.1 )

	if SERVER and Terror.Tank.ClawAttack and Terror.Tank.ClawAttack( owner, self ) then
		self:SendWeaponAnim( ACT_VM_PRIMARYATTACK )
	end
end

function SWEP:SecondaryAttack()
	local owner = self:GetOwner()
	if not Terror.Tank.IsPlayerTank( owner ) then return end
	self:SetNextSecondaryFire( CurTime() + 0.25 )

	if SERVER and Terror.Tank.ThrowStart then
		Terror.Tank.ThrowStart( owner )
	end
end

function SWEP:Reload() end

function SWEP:Think()
	if SERVER then
		local owner = self:GetOwner()
		if Terror.Tank.IsPlayerTank( owner ) and Terror.Tank.AbilityThink then
			Terror.Tank.AbilityThink( owner )
		end
	end
end

function SWEP:Holster() return true end

function SWEP:OnDrop()
	if SERVER then self:Remove() end
end

function SWEP:ShouldDropOnDie() return false end
