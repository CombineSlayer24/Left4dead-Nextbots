-- CItemDefibrillator, CItemUpgradePackIncendiary/Explosive (CBaseUpgradePack) and the deployed
-- upgrade_ammo_* / upgrade_laser_sight boxes (CBaseUpgradeItem)
local S = Terror.Survivor
local L = S.WeaponLib
local PREFIX = L.Prefix
S.Defibrillator = PREFIX .. "defibrillator"
S.UpgradeBoxes = S.UpgradeBoxes or {}

local function Snd( name ) return Terror.ResolveSoundName( name ) end

local function Speak( ply, concept, facts )
	if S.Speak then S.Speak( ply, concept, facts ) end
end

-- the survivor's primary (non-sidearm) firearm, which is what upgrades apply to
function S.GetPrimaryWeapon( ply )
	for _, weapon in ipairs( ply:GetWeapons() ) do
		local def = S.Firearms[ weapon:GetClass() ]
		if def and not def.sidearm then return weapon end
	end
end

local function Finish( item, owner )
	if not SERVER then return end
	if IsValid( item ) then item:Remove() end
	if IsValid( owner ) then timer.Simple( 0, function() if IsValid( owner ) then S.SelectBestWeapon( owner ) end end ) end
end

--------------------------------------------------------------------------------------------------------------
-- Defibrillator
--------------------------------------------------------------------------------------------------------------
local DEFIB_RANGE = 100
local defibDuration = CreateConVar( "defibrillator_use_duration", "3", FCVAR_REPLICATED )
local defibHealth = CreateConVar( "defibrillator_return_to_life_health", "50", FCVAR_REPLICATED )

-- a dead survivor's body (CSurvivorDeathModel) in front of the actor
function S.FindCorpse( actor, range, ignoreAim )
	local best, bestDist
	local eye, aim = actor:GetShootPos(), actor:GetAimVector()
	for ply, corpse in pairs( S.Corpses ) do
		if IsValid( ply ) and not ply:Alive() and not Terror.IsInfectedTeam( ply ) then
			local center = corpse.pos + Vector( 0, 0, 12 )
			local offset = center - eye
			local dist = offset:Length()
			if dist <= ( range or DEFIB_RANGE ) and ( ignoreAim or offset:GetNormalized():Dot( aim ) > 0.5 ) and ( not bestDist or dist < bestDist ) then
				local tr = util.TraceLine( { start = eye, endpos = center, mask = MASK_SOLID_BRUSHONLY } )
				if not tr.Hit then best, bestDist = ply, dist end
			end
		elseif not IsValid( ply ) then
			S.Corpses[ ply ] = nil
		end
	end
	return best
end

-- CTerrorPlayer::OnRevivedByDefibrillator
function S.ReviveFromCorpse( target, reviver )
	local corpse = S.Corpses[ target ]
	if not IsValid( target ) or target:Alive() or not corpse then return false end
	target.L4DDefibrillated = true
	target:Spawn()
	target.L4DDefibrillated = nil
	target:SetPos( corpse.pos )
	target:SetEyeAngles( corpse.ang )
	target:SetHealth( defibHealth:GetInt() )
	S.SetTempHealth( target, 0 )
	target:SetNW2Int( "L4DSurvivorRevives", 0 )
	-- PLAYERANIMEVENT_REVIVE_FROM_DEATH -> HandleActivity_Resurrection
	target:SetNW2Float( "L4DSurvivorResurrect", CurTime() )
	ParticleEffect( "item_defibrillator_body", corpse.pos, angle_zero )
	if S.QueueSpeech then
		S.QueueSpeech( target, "RevivedByDefibrillator", 1, IsValid( reviver ) and S.SpeechSubject( reviver ) or nil )
	end
	hook.Run( "L4DSurvivorDefibrillated", target, reviver )
	return true
end

function S.TryDefibrillate( actor, item, target )
	if not S.IsAlly( actor ) or Terror.IsIncapacitated( actor ) or actor:GetActiveWeapon() ~= item then return end
	target = target or S.FindCorpse( actor )
	if not target then return end
	local crouch = actor:Crouching()
	local action = S.StartAction( actor, target, "defib", {
		duration = defibDuration:GetFloat(), button = IN_ATTACK, weapon = item,
		anim = crouch and "ACT_TERROR_CROUCH_USE_DEFIBRILLATOR" or "ACT_TERROR_USE_DEFIBRILLATOR",
		label = "Defibrillating " .. target:Nick(), receiving = "Being defibrillated",
		validate = function( a )
			local corpse = S.Corpses[ a.target ]
			return S.IsAlly( a.actor ) and not Terror.IsIncapacitated( a.actor ) and IsValid( a.target ) and not a.target:Alive()
				and corpse ~= nil and IsValid( item ) and a.actor:GetActiveWeapon() == item and a.actor:KeyDown( IN_ATTACK )
				and a.actor:GetPos():DistToSqr( corpse.pos ) <= ( DEFIB_RANGE + 32 ) ^ 2
		end,
		complete = function( a )
			a.actor:EmitSound( Snd( "Defibrillator.Use" ) )
			if S.ReviveFromCorpse( a.target, a.actor ) then Finish( item, a.actor ) end
		end,
		stop = function( a ) if IsValid( a.actor ) then a.actor:StopSound( Snd( "Defibrillator.UseStart" ) ) end end,
	} )
	if action then
		actor:EmitSound( Snd( "Defibrillator.UseStart" ) )
		Speak( actor, "PlayerUsingDefibrillator" )
	end
	return action
end

--------------------------------------------------------------------------------------------------------------
-- Upgrade packs
--------------------------------------------------------------------------------------------------------------
local packDuration = CreateConVar( "upgrade_pack_use_duration", "1.9", FCVAR_REPLICATED )
local packForward = 30
local UPGRADES = {
	incendiary = { pack = "upgradepack_incendiary", box = "l4d2_upgrade_ammo_incendiary", print = "Incendiary Ammo",
		model = "models/props/terror/incendiary_ammo.mdl", response = "UpgradePack_Incendiary" },
	explosive = { pack = "upgradepack_explosive", box = "l4d2_upgrade_ammo_explosive", print = "Explosive Ammo",
		model = "models/props/terror/exploding_ammo.mdl", response = "UpgradePack_Explosive" },
}
S.Upgrades = UPGRADES

-- CTerrorPlayer::AddUpgrade: special ammo for one clip of the primary weapon
function S.GiveUpgradeAmmo( ply, kind )
	local weapon = S.GetPrimaryWeapon( ply )
	if not IsValid( weapon ) then return false end
	local clip = math.max( 1, weapon:GetMaxClip1() )
	weapon:SetClip1( math.max( weapon:Clip1(), clip ) )
	weapon:SetNW2Int( "L4DUpgradeAmmo", clip )
	weapon:SetNW2String( "L4DUpgradeType", kind )
	return true
end

function S.GiveLaserSight( ply )
	local weapon = S.GetPrimaryWeapon( ply )
	if not IsValid( weapon ) or weapon:GetNW2Bool( "L4DLaserSight", false ) then return false end
	weapon:SetNW2Bool( "L4DLaserSight", true )
	return true
end

-- CBaseUpgradePack::OnActionComplete: drop the box on the floor in front of the deployer
local function DeployBox( actor, kind )
	local ang = Angle( 0, actor:EyeAngles().y, 0 )
	local start = actor:GetPos() + ang:Forward() * packForward + Vector( 0, 0, 24 )
	local wall = util.TraceHull( { start = actor:GetPos() + Vector( 0, 0, 24 ), endpos = start, mins = Vector( -8, -8, 0 ), maxs = Vector( 8, 8, 8 ),
		mask = MASK_SOLID, filter = actor } )
	local ground = util.TraceLine( { start = wall.HitPos, endpos = wall.HitPos - Vector( 0, 0, 96 ), mask = MASK_SOLID, filter = actor } )
	local box = ents.Create( UPGRADES[ kind ].box )
	if not IsValid( box ) then return end
	box:SetPos( ground.HitPos )
	box:SetAngles( ang )
	box:Spawn()
	box.L4DDeployer = actor
	return box
end

local function RegisterPack( kind, def )
	local w = L.ReadWeapon( def.pack )
	if not w then return end
	w.printname = def.print .. " Pack"
	local swep = L.Definition( w, "slam", "FIRSTAIDKIT", 4 )
	swep.Primary = { ClipSize = -1, DefaultClip = -1, Ammo = "none", Automatic = false }
	swep.L4DKitSlot = true
	swep.L4DUpgradePack = kind

	function swep:Deploy()
		L.PlayVM( self, "ACT_VM_DEPLOY", ACT_VM_DRAW )
		return true
	end

	function swep:PrimaryAttack()
		self:SetNextPrimaryFire( CurTime() + 0.3 )
		if SERVER then S.DeployUpgradePack( self, self:GetOwner() ) end
	end

	function swep:SecondaryAttack() L.Shove( self, self:GetOwner() ) end
	function swep:Reload() end

	weapons.Register( swep, PREFIX .. def.pack )
end

function S.DeployUpgradePack( item, actor )
	if not SERVER or not S.IsAlly( actor ) or Terror.IsIncapacitated( actor ) or actor:GetActiveWeapon() ~= item then return end
	local kind = item.L4DUpgradePack
	local action = S.StartAction( actor, actor, "upgrade", {
		duration = packDuration:GetFloat(), button = IN_ATTACK, weapon = item,
		anim = actor:Crouching() and "ACT_TERROR_CROUCH_USE_UPGRADEPACK" or "ACT_TERROR_USE_UPGRADEPACK",
		label = "Deploying " .. UPGRADES[ kind ].print,
		complete = function( a )
			if DeployBox( a.actor, kind ) then Finish( item, a.actor ) end
		end,
	} )
	if action then
		actor:EmitSound( Snd( "Player.AmmoPackUse" ) )
		Speak( actor, "PlayerDeployingUpgradeAmmo" )
	end
	return action
end

for kind, def in pairs( UPGRADES ) do RegisterPack( kind, def ) end

-- defibrillator weapon
do
	local w = L.ReadWeapon( "defibrillator" )
	if w then
		w.printname = "Defibrillator"
		local swep = L.Definition( w, "slam", "FIRSTAIDKIT", 4 )
		swep.Primary = { ClipSize = -1, DefaultClip = -1, Ammo = "none", Automatic = false }
		swep.L4DKitSlot = true
		swep.L4DDefibrillator = true

		function swep:Deploy()
			L.PlayVM( self, "ACT_VM_DEPLOY", ACT_VM_DRAW )
			if SERVER then self:EmitSound( Snd( "Defibrillator.Deploy" ) ) end
			return true
		end

		function swep:PrimaryAttack()
			self:SetNextPrimaryFire( CurTime() + 0.3 )
			if SERVER then S.TryDefibrillate( self:GetOwner(), self ) end
		end

		function swep:SecondaryAttack() L.Shove( self, self:GetOwner() ) end
		function swep:Reload() end

		weapons.Register( swep, S.Defibrillator )
	end
end

--------------------------------------------------------------------------------------------------------------
-- Deployed upgrade boxes and laser sights
--------------------------------------------------------------------------------------------------------------
local function UpgradeBox( printName, model, kind, uses )
	local ENT = { Type = "anim", Base = "base_anim", PrintName = printName, Category = "Left 4 Dead", Spawnable = true,
		L4DUpgradeKind = kind, L4DUpgradeUses = uses }

	function ENT:Initialize()
		self:SetModel( util.IsValidModel( model ) and model or "models/items/boxmrounds.mdl" )
		if not SERVER then return end
		self:PhysicsInit( SOLID_VPHYSICS )
		self:SetMoveType( MOVETYPE_NONE )
		self:SetCollisionGroup( COLLISION_GROUP_WEAPON )
		self:SetUseType( SIMPLE_USE )
		self.L4DUsedBy = {}
		self.L4DUsesLeft = uses
		S.UpgradeBoxes[ self ] = true
	end

	function ENT:SpawnFunction( ply, tr, class )
		if not tr.Hit then return end
		local ent = ents.Create( class )
		ent:SetPos( tr.HitPos )
		ent:SetAngles( Angle( 0, ply:EyeAngles().y + 180, 0 ) )
		ent:Spawn()
		return ent
	end

	if SERVER then
		-- CBaseUpgradeItem::Use: each survivor may take one upgrade from a box
		function ENT:Use( activator )
			if not S.IsAlly( activator ) or Terror.IsIncapacitated( activator ) or self.L4DUsedBy[ activator ] then return end
			local given
			if kind == "laser" then given = S.GiveLaserSight( activator ) else given = S.GiveUpgradeAmmo( activator, kind ) end
			if not given then return end
			activator:EmitSound( Snd( kind == "laser" and "Player.LaserOn" or "BaseCombatCharacter.AmmoPickup" ) )
			if uses then
				self.L4DUsedBy[ activator ] = true
				self.L4DUsesLeft = self.L4DUsesLeft - 1
				if self.L4DUsesLeft <= 0 then self:Remove() end
			end
			hook.Run( "L4DSurvivorUpgraded", activator, kind, self )
			return true
		end

		function ENT:CanBeUsedBy( ply )
			return S.IsAlly( ply ) and not self.L4DUsedBy[ ply ] and IsValid( S.GetPrimaryWeapon( ply ) )
				and ( kind ~= "laser" or not S.GetPrimaryWeapon( ply ):GetNW2Bool( "L4DLaserSight", false ) )
		end

		function ENT:OnRemove() S.UpgradeBoxes[ self ] = nil end
	end

	return ENT
end

for kind, def in pairs( UPGRADES ) do
	scripted_ents.Register( UpgradeBox( def.print, def.model, kind, 4 ), def.box )
end
scripted_ents.Register( UpgradeBox( "Laser Sights", "models/w_models/weapons/w_laser_sights.mdl", "laser", nil ), "l4d2_upgrade_laser_sight" )

if not SERVER then return end

-- L4D2 backpack slot: kits, defibrillators and upgrade packs replace each other; pills and adrenaline share a slot
local function SlotKey( weapon )
	if weapon.L4DKitSlot or weapon.L4DSurvivorItem == "first_aid_kit" then return "kit" end
	if weapon.L4DSurvivorItem == "pain_pills" or weapon.L4DSurvivorItem == "adrenaline" then return "pills" end
end
S.ItemSlot = SlotKey

hook.Add( "WeaponEquip", "Terror.SurvivorItemSlots", function( weapon, owner )
	local key = SlotKey( weapon )
	if not key or not IsValid( owner ) or not owner:IsPlayer() then return end
	timer.Simple( 0, function()
		if not IsValid( weapon ) or not IsValid( owner ) or weapon:GetOwner() ~= owner then return end
		for _, other in ipairs( owner:GetWeapons() ) do
			if other ~= weapon and SlotKey( other ) == key then owner:DropWeapon( other ) end
		end
	end )
end )
