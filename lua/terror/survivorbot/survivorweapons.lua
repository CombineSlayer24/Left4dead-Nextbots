local S = Terror.Survivor
local PREFIX = "weapon_l4d2_"
S.Pistol = PREFIX .. "pistol"
S.Primary = PREFIX .. "smg"
S.Kit = PREFIX .. "first_aid_kit"
S.Pills = PREFIX .. "pain_pills"
S.Adrenaline = PREFIX .. "adrenaline"
S.SMGReserve = 650
S.Firearms = {}
S.StarterWeaponsReady = false

function S.FindSidearm( owner )
	local best, score
	for _, weapon in ipairs( owner:GetWeapons() ) do
		local def = S.Firearms[ weapon:GetClass() ]
		if def and def.sidearm then
			local rank = weapon:GetClass() == "weapon_l4d2_pistol_magnum" and 3
				or weapon:GetClass() == "weapon_l4d2_pistol_dual" and 2 or 1
			if not score or rank > score then best, score = weapon, rank end
		end
	end
	return best
end

local AMMO = {
	{ "pistol", 150 }, { "pistol_magnum", 80 }, { "smg", S.SMGReserve }, { "shotgun", 56 },
	{ "autoshotgun", 90 }, { "assaultrifle", 360 }, { "huntingrifle", 150 }, { "sniperrifle", 180 },
	{ "grenadelauncher", 30 }, { "pipebomb", 1 }, { "molotov", 1 }, { "vomitjar", 1 },
}

local loadedParticles = {}
function S.AddParticles( pcf, names )
	if not loadedParticles[ pcf ] then
		loadedParticles[ pcf ] = file.Exists( pcf, "GAME" )
		if loadedParticles[ pcf ] then game.AddParticles( pcf ) end
	end
	if not loadedParticles[ pcf ] then return false end
	for _, name in ipairs( names ) do PrecacheParticleSystem( name ) end
	return true
end
S.AddParticles( "particles/weapon_fx.pcf", { "weapon_pipebomb", "weapon_pipebomb_fuse", "weapon_pipebomb_blinking_light",
	"weapon_molotov_thrown", "weapon_molotov_held", "weapon_grenadelauncher_trail", "weapon_grenadelauncher",
	"weapon_muzzle_flash_minigun", "weapon_muzzle_flash_50cal", "minigun_overheat_smoke",
	"impact_incendiary_generic", "impact_explosive_ammo_small", "impact_explosive_ammo_large", "impact_explosive_ammo_world" } )
S.AddParticles( "particles/item_fx.pcf", { "vomit_jar", "item_defibrillator_body" } )
S.AddParticles( "particles/fire_01.pcf", { "molotov_groundfire", "inferno_grow", "fire_small_01", "env_fire_small", "molotov_explosion" } )
S.AddParticles( "particles/boomer_fx.pcf", { "boomer_explode" } )

function S.IsCharacter( ent )
	return IsValid( ent ) and ( ent:IsPlayer() or ent:IsNPC() or ent:IsNextBot() )
end

function S.IsFriendly( ent )
	return IsValid( ent ) and ent:IsPlayer() and not Terror.IsInfectedTeam( ent )
		and not ( Terror.Music and Terror.Music.Specials and Terror.Music.Specials[ ent ] )
end
S.AmmoLimits = {}
for _, entry in ipairs( AMMO ) do S.AmmoLimits[ "l4d2_" .. entry[ 1 ] ] = entry[ 2 ] end
hook.Add( "Initialize", "Terror.SurvivorAmmo", function()
	for _, entry in ipairs( AMMO ) do
		game.AddAmmoType( { name = "l4d2_" .. entry[ 1 ], dmgtype = DMG_BULLET, maxcarry = entry[ 2 ], tracer = TRACER_LINE_AND_WHIZ } )
	end
end )

local function ReadFields( entries )
	local fields = {}
	for _, entry in ipairs( entries or {} ) do
		local value = entry[ 2 ]
		fields[ string.lower( entry[ 1 ] ) ] = istable( value ) and ReadFields( value ) or value
	end
	return fields
end

local missing = {}
local function ReadWeapon( name )
	local script = "scripts/weapon_" .. name .. ".txt"
	local w = ReadFields( Terror.ReadL4D2KeyValues( script, "ResponseRulesName" ) ).weapondata
	if w and w.viewmodel and w.playermodel then return w end
	missing[ #missing + 1 ] = name
end

local function Definition( w, hold, pose, slot )
	local swep = {
		Base = "weapon_base",
		PrintName = w.printname,
		Category = "Left 4 Dead",
		Spawnable = true,
		ViewModel = string.lower( w.viewmodel ),
		WorldModel = string.lower( w.playermodel ),
		HoldType = hold,
		Slot = slot,
		L4DSurvivorPose = pose,
		L4DResponseName = w.responserulesname,
		Secondary = { ClipSize = -1, DefaultClip = -1, Ammo = "none", Automatic = false },
	}

	function swep:Initialize()
		self:SetHoldType( self.HoldType )
	end

	if CLIENT then
		function swep:PreDrawViewModel( vm, _, ply )
			if self.L4DIsZoomed and self:L4DIsZoomed() then return true end
			local addons = w.characterviewmodeladdon
			local character = S.GetModelCharacter( ply )
			local model = ( character and addons and addons[ string.lower( character.who ) ] )
				or ( character and character.arms ) or ( addons and addons.gambler )
			if not model or not file.Exists( model, "GAME" ) then return end

			if not IsValid( self.L4DArms ) then
				self.L4DArms = ClientsideModel( model, RENDERGROUP_VIEWMODEL )
				if not IsValid( self.L4DArms ) then return end
				self.L4DArms:SetNoDraw( true )
				self.L4DArms:AddEffects( EF_BONEMERGE )
			elseif string.lower( self.L4DArms:GetModel() ) ~= string.lower( model ) then
				self.L4DArms:SetModel( model )
			end
			if self.L4DArms:GetParent() ~= vm then self.L4DArms:SetParent( vm ) end
			self.L4DArms:DrawModel()
		end

		function swep:OnRemove()
			if IsValid( self.L4DArms ) then self.L4DArms:Remove() end
		end
	end

	return swep
end

local function CanAttack( owner, weapon )
	if not IsValid( owner ) or not owner:IsPlayer() or owner:GetNW2Float( "L4DSurvivorActionEnd", 0 ) > CurTime() then return false end
	return not owner:GetNWBool( "Incapacitated", false ) or weapon.L4DSidearm == true
end

local function Gain( x, gain )
	local power = math.log( 1 - gain ) / math.log( 0.5 )
	if x < 0.5 then return ( 2 * x ) ^ power * 0.5 end
	return 1 - ( 2 * ( 1 - x ) ) ^ power * 0.5
end

local function PlayVM( weapon, name, fallback )
	local owner = weapon:GetOwner()
	if not IsValid( owner ) or not owner:IsPlayer() then return end
	local vm = owner:GetViewModel()
	local seq = IsValid( vm ) and Terror.LookupActivitySequence( vm, name ) or -1
	if seq >= 0 then
		vm:SendViewModelMatchingSequence( seq )
		return vm:SequenceDuration( seq )
	end
	if fallback then weapon:SendWeaponAnim( fallback ) end
end

local function Gesture( owner, act )
	if SERVER or IsFirstTimePredicted() then S.PlayGesture( owner, act ) end
end

-- CTerrorWeapon::SecondaryAttack shove shared by guns, melee, items and throwables
local function Shove( self, owner )
	if not CanAttack( owner, self ) or owner:GetNWBool( "Incapacitated", false ) then return end
	local now = CurTime()
	self:SetNextSecondaryFire( now + 0.7 )
	self:SetNextPrimaryFire( math.max( now + 0.2, self:GetNextPrimaryFire() ) )
	local moving = owner:GetVelocity():Length2DSqr() > 1
	Gesture( owner, moving and "ACT_MELEE_SHOVE_RIFLE_RUN" or "ACT_MELEE_SHOVE_RIFLE_IDLE" )
	PlayVM( self, "ACT_VM_MELEE" )
	self:EmitSound( Terror.ResolveSoundName( "Weapon.Swing" ) )
	if not SERVER then return end
	local src = owner:GetShootPos()
	local tr = util.TraceHull( { start = src, endpos = src + owner:GetAimVector() * 75, mask = MASK_SHOT_HULL, filter = owner,
		mins = Vector( -12, -12, -12 ), maxs = Vector( 12, 12, 12 ) } )
	local target = tr.Entity
	local infected = Terror.IsInfected( target ) and Terror.IsAlive( target ) and not target.m_isDying
	local breakable = IsValid( target ) and ( target:GetClass() == "func_breakable" or target:GetClass() == "func_breakable_surf" )
	if S.IsFriendly( target ) and target ~= owner and S.OnShovedFriend then S.OnShovedFriend( target, owner ) end
	if infected or breakable then
		if infected then
			target:OnShoved( owner )
			-- a shove knocks a Hunter/Jockey off and breaks a Smoker's hold; Chargers cannot be shoved off
			for victim, pin in pairs( S.GetPins and S.GetPins() or {} ) do
				if pin.attacker == target and pin.kind ~= "pummel" then S.ClearPinned( victim ) end
			end
		end
		local damage = DamageInfo()
		damage:SetAttacker( owner )
		damage:SetInflictor( self )
		damage:SetDamage( 10 )
		damage:SetDamageType( DMG_CLUB )
		damage:SetDamagePosition( tr.HitPos )
		target:TakeDamageInfo( damage )
	end
	return tr
end

-- bullet.cpp material penetration/damage modifiers (CS-derived table L4D2 still uses)
local PENETRATION = {
	[ MAT_METAL ] = { 0.5, 0.3 }, [ MAT_DIRT ] = { 0.5, 0.3 }, [ MAT_CONCRETE ] = { 0.4, 0.25 },
	[ MAT_GRATE ] = { 1, 0.99 }, [ MAT_VENT ] = { 0.5, 0.45 }, [ MAT_TILE ] = { 0.65, 0.3 },
	[ MAT_COMPUTER ] = { 0.4, 0.45 }, [ MAT_WOOD ] = { 1, 0.6 }, [ MAT_GLASS ] = { 1, 0.99 },
}
local MAX_SHOT_PENETRATION = 24

-- Continuation of a bullet that hit something: returns exit position and damage scale, or nil
local function PenetrationExit( hit, dir, w, travelled )
	local ent = hit.Entity
	if IsValid( ent ) and ( Terror.Tank.IsTank( ent ) or ent:GetClass() == "l4d_tank" ) then return end
	if S.IsCharacter( ent ) then
		local limit = w.characterpenetrationmaxdistance or 0
		if limit > 0 and travelled > limit then return end
		return hit.HitPos + dir * 4, 1, ent
	end
	if w.penetrationmaxdistance and w.penetrationmaxdistance > 0 and travelled > w.penetrationmaxdistance then return end
	local entry = PENETRATION[ hit.MatType ] or { 1, 0.5 }
	if hit.HitSky then return end
	local back = util.TraceLine( { start = hit.HitPos + dir * MAX_SHOT_PENETRATION, endpos = hit.HitPos, mask = MASK_SHOT } )
	if back.StartSolid or back.AllSolid or not back.Hit then return end
	local thickness = back.HitPos:Distance( hit.HitPos )
	local modifier = entry[ 1 ]
	local exitMat = back.MatType
	if ( hit.MatType == MAT_WOOD or hit.MatType == MAT_METAL ) and ( exitMat == MAT_WOOD or exitMat == MAT_METAL ) then modifier = modifier * 2 end
	if thickness > ( w.penetrationpower or 0 ) * modifier then return end
	return back.HitPos + dir * 1, entry[ 2 ], IsValid( ent ) and ent or nil
end
S.PenetrationExit = PenetrationExit

function S.ApplyUpgradeImpact( kind, attacker, inflictor, tr, damage )
	if kind == "incendiary" then
		damage:SetDamageType( bit.bor( damage:GetDamageType(), DMG_BURN ) )
		local ent = tr.Entity
		if IsValid( ent ) and S.IsCharacter( ent ) and not S.IsFriendly( ent ) and ent.Ignite then ent:Ignite( Terror.Tank.IsTank( ent ) and 3 or 6 ) end
		ParticleEffect( "impact_incendiary_generic", tr.HitPos, tr.HitNormal:Angle() )
	elseif kind == "explosive" then
		damage:SetDamageType( bit.bor( damage:GetDamageType(), DMG_BLAST ) )
		local ent = tr.Entity
		if Terror.IsInfected( ent ) and Terror.IsAlive( ent ) and ent.OnShoved then ent:OnShoved( attacker ) end
		ParticleEffect( IsValid( ent ) and "impact_explosive_ammo_small" or "impact_explosive_ammo_world", tr.HitPos, tr.HitNormal:Angle() )
	end
end

S.WeaponLib = { ReadFields = ReadFields, ReadWeapon = ReadWeapon, Definition = Definition, CanAttack = CanAttack, PlayVM = PlayVM,
	Gesture = Gesture, Shove = Shove, Prefix = PREFIX }

local ZOOM_FOV = 30
local SCOPED = { hunting_rifle = true, sniper_military = true, sniper_scout = true, sniper_awp = true }

local function RegisterGun( name, w, pose, hold, fire, reload, mode )
	local class = PREFIX .. name
	local clip = w.clip_size
	local sidearm = hold == "pistol" or hold == "duel"
	local single = mode == "shell" or mode == "semi" or mode == "burst" or mode == "launcher" or sidearm
	local noReload = name == "rifle_m60"
	local scoped = SCOPED[ name ]
	local ammo = noReload and "none" or string.gsub( string.lower( w.primary_ammo ), "^ammo_type_", "l4d2_" )
	local swep = Definition( w, hold, pose, sidearm and 1 or 2 )
	swep.L4DSidearm = sidearm
	swep.L4DFireActivity = "ACT_PRIMARYATTACK_" .. fire
	swep.L4DReloadActivity = "ACT_RELOAD_" .. reload
	swep.L4DUsesShells = mode == "shell" or mode == "auto_shell"
	swep.L4DScoped = scoped
	swep.Primary = { ClipSize = clip, DefaultClip = clip + ( S.AmmoLimits[ ammo ] or 0 ), Ammo = ammo, Automatic = not single }
	S.Firearms[ class ] = { sidearm = sidearm, tier = tonumber( w.tier ) or 0, range = w.range, automatic = not single,
		kind = w.weapontype, ammo = ammo, reserve = S.AmmoLimits[ ammo ] or 0, response = w.responserulesname,
		launcher = mode == "launcher", noReload = noReload }

	function swep:SetupDataTables()
		self:NetworkVar( "Int", 0, "L4DShellStage" )
		self:NetworkVar( "Int", 1, "L4DBurstLeft" )
		self:NetworkVar( "Float", 0, "L4DActionTime" )
		self:NetworkVar( "Float", 1, "L4DBurstReset" )
		self:NetworkVar( "Float", 2, "L4DShotSpread" )
		self:NetworkVar( "Float", 3, "L4DLastShot" )
		self:NetworkVar( "Bool", 0, "L4DZoom" )
	end

	function swep:L4DIsZoomed()
		return scoped and self.GetL4DZoom and self:GetL4DZoom() or false
	end

	local function SetZoom( self, owner, zoomed )
		if not scoped or self:GetL4DZoom() == zoomed then return end
		self:SetL4DZoom( zoomed )
		if IsValid( owner ) and owner:IsPlayer() then
			self:EmitSound( Terror.ResolveSoundName( w.sounddata.special3 or "Default.Zoom" ) )
		end
	end

	function swep:Deploy()
		PlayVM( self, "ACT_VM_DEPLOY", ACT_VM_DRAW )
		local owner = self:GetOwner()
		if scoped and IsValid( owner ) and owner:IsPlayer() and owner.SetCanZoom then owner:SetCanZoom( false ) end
		return true
	end

	function swep:Holster()
		self:SetL4DShellStage( 0 )
		self:SetL4DBurstLeft( 0 )
		if scoped then
			self:SetL4DZoom( false )
			local owner = self:GetOwner()
			if IsValid( owner ) and owner:IsPlayer() and owner.SetCanZoom then owner:SetCanZoom( true ) end
		end
		return true
	end

	if scoped then
		function swep:TranslateFOV( fov ) return self:L4DIsZoomed() and ZOOM_FOV or fov end
		function swep:AdjustMouseSensitivity() return self:L4DIsZoomed() and ZOOM_FOV / 75 or nil end
		if CLIENT then
			function swep:DrawHUD()
				if not self:L4DIsZoomed() then return end
				local sw, sh = ScrW(), ScrH()
				local size = sh
				local x = ( sw - size ) / 2
				surface.SetDrawColor( 0, 0, 0, 255 )
				surface.DrawRect( 0, 0, x, sh )
				surface.DrawRect( x + size, 0, sw - x - size, sh )
				for i = 0, 64 do
					local a1, a2 = math.rad( i * 360 / 64 ), math.rad( ( i + 1 ) * 360 / 64 )
					local r, cx, cy = size / 2, sw / 2, sh / 2
					surface.DrawPoly( {
						{ x = cx + math.cos( a1 ) * r, y = cy + math.sin( a1 ) * r },
						{ x = cx + math.cos( a1 ) * r * 1.5, y = cy + math.sin( a1 ) * r * 1.5 },
						{ x = cx + math.cos( a2 ) * r * 1.5, y = cy + math.sin( a2 ) * r * 1.5 },
						{ x = cx + math.cos( a2 ) * r, y = cy + math.sin( a2 ) * r },
					} )
				end
				surface.DrawLine( x, sh / 2, x + size, sh / 2 )
				surface.DrawLine( sw / 2, 0, sw / 2, sh )
			end
			function swep:DoDrawCrosshair() return self:L4DIsZoomed() end
		end
	end

	local function Fire( self, owner, now )
		local left = hold == "duel" and self:Clip1() % 2 ~= 0
		local incap = owner:GetNWBool( "Incapacitated", false )
		local cycle = incap and math.max( w.cycletime, 0.3 ) or w.cycletime
		self:SetNextPrimaryFire( now + cycle * ( incap and self:Clip1() == 1 and 1.5 or 1 ) )
		self:TakePrimaryAmmo( 1 )
		if left then
			PlayVM( self, "ACT_VM_SECONDARYATTACK", ACT_VM_PRIMARYATTACK )
		else
			self:SendWeaponAnim( ACT_VM_PRIMARYATTACK )
		end
		Gesture( owner, left and "ACT_PRIMARYATTACK_ELITES_L" or swep.L4DFireActivity )
		self:EmitSound( Terror.ResolveSoundName( w.sounddata.single_shot ) )

		local origin = owner:GetShootPos()
		if mode == "launcher" then
			if SERVER and S.LaunchGrenade then S.LaunchGrenade( owner, self, origin, owner:GetAimVector() ) end
			return
		end
		local minimum = not owner:IsOnGround() and w.mininairspread or ( owner:Crouching() and w.minduckingspread or w.minstandingspread )
		if w.maxmovementspread and owner:IsOnGround() then
			local move = math.Clamp( owner:GetVelocity():Length2D() / 220, 0, 1 ) * ( owner:Crouching() and 0.5 or 0.75 )
			minimum = minimum + math.max( 0, w.maxmovementspread - minimum ) * move
		end
		local accuracy = math.max( minimum, self:GetL4DShotSpread() - ( now - self:GetL4DLastShot() ) * w.spreaddecay )
		self:SetL4DShotSpread( math.min( w.maxspread, accuracy + w.spreadpershot ) )
		self:SetL4DLastShot( now )
		if incap then accuracy = accuracy / 0.4 end
		if self:GetNW2Bool( "L4DLaserSight", false ) then accuracy = accuracy * 0.4 end
		if self:L4DIsZoomed() then accuracy = accuracy * ZOOM_FOV / 90 end
		local upgrade = self:GetNW2Int( "L4DUpgradeAmmo", 0 ) > 0 and self:GetNW2String( "L4DUpgradeType", "" ) or nil
		if upgrade and SERVER then
			local left = self:GetNW2Int( "L4DUpgradeAmmo", 0 ) - 1
			self:SetNW2Int( "L4DUpgradeAmmo", left )
			if left <= 0 then self:SetNW2String( "L4DUpgradeType", "" ) end
		end
		local pitch = math.sin( math.rad( accuracy + ( w.pelletscatterpitch or 0 ) ) )
		local yaw = math.sin( math.rad( accuracy + ( w.pelletscatteryaw or 0 ) ) )
		local queue = {}
		local function Bullet( src, dir, damage, distance, num, spread, layers, skip, travelled )
			owner:FireBullets( {
				Src = src, Dir = dir, Spread = spread, IgnoreEntity = skip,
				Damage = damage, Distance = distance, Num = num, Tracer = skip and 0 or 1, AmmoType = ammo, Inflictor = self,
				Callback = function( attacker, tr, dmg )
					if not SERVER then return end
					local hitDistance = travelled + src:Distance( tr.HitPos )
					if layers > 0 and #queue < 32 then
						queue[ #queue + 1 ] = { tr = { Entity = tr.Entity, HitPos = tr.HitPos, MatType = tr.MatType, HitSky = tr.HitSky },
							dir = tr.Normal or dir, travelled = hitDistance, layers = layers - 1, damage = dmg:GetDamage() }
					end
					if S.IsFriendly( tr.Entity ) then return { damage = false, effects = false } end
					local scale = w.rangemodifier ^ ( hitDistance / 500 )
					if w.gainrange and w.gainrange > 0 and w.gainrange < w.range and hitDistance > w.gainrange then
						scale = scale * Gain( math.Clamp( ( w.range - hitDistance ) / ( w.range - w.gainrange ), 0, 1 ), 0.8 )
					end
					dmg:ScaleDamage( scale )
					if upgrade then S.ApplyUpgradeImpact( upgrade, attacker, self, tr, dmg ) end
				end,
			} )
		end
		Bullet( origin, owner:GetAimVector(), w.damage, w.range, w.bullets, Vector( yaw, pitch, 0 ), w.penetrationnumlayers or 0, nil, 0 )
		local processed = 0
		while #queue > 0 and processed < 32 do
			processed = processed + 1
			local item = table.remove( queue, 1 )
			local exit, scale, skip = PenetrationExit( item.tr, item.dir, w, item.travelled )
			if exit and w.range - item.travelled > 1 then
				Bullet( exit, item.dir, item.damage * scale, w.range - item.travelled, 1, vector_origin, item.layers, skip, item.travelled )
			end
		end
	end

	function swep:PrimaryAttack()
		local owner = self:GetOwner()
		if not CanAttack( owner, self ) or self:Clip1() <= 0 then return end
		local now = CurTime()
		if self:GetL4DBurstLeft() > 0 or self:GetL4DBurstReset() > now then return end
		self:SetL4DShellStage( 0 )
		Fire( self, owner, now )
		if mode == "burst" then
			self:SetL4DBurstLeft( math.min( 2, self:Clip1() ) )
			self:SetL4DActionTime( now + w.cycletime )
			self:SetL4DBurstReset( now + 0.35 )
		end
	end

	function swep:SecondaryAttack()
		local owner = self:GetOwner()
		if not CanAttack( owner, self ) or owner:GetNWBool( "Incapacitated", false ) then return end
		self:SetL4DShellStage( 0 )
		self:SetL4DBurstLeft( 0 )
		Shove( self, owner )
	end

	function swep:Reload()
		local owner = self:GetOwner()
		local now = CurTime()
		if noReload or not CanAttack( owner, self ) or now < self:GetNextPrimaryFire() or self:GetL4DBurstLeft() > 0
			or self:GetL4DShellStage() > 0 or self:Clip1() >= clip or owner:GetAmmoCount( self:GetPrimaryAmmoType() ) <= 0 then return end
		if self.L4DUsesShells then
			local duration = PlayVM( self, "ACT_VM_RELOAD", ACT_VM_RELOAD ) or w.reloadduration
			Gesture( owner, self.L4DReloadActivity .. "_START" )
			self:SetL4DShellStage( 1 )
			self:SetL4DActionTime( now + duration )
			self:SetNextPrimaryFire( now + duration )
		elseif self:DefaultReload( ACT_VM_RELOAD ) then
			Gesture( owner, self.L4DReloadActivity )
			if scoped then SetZoom( self, owner, false ) end
		else
			return
		end
		if SERVER and S.Speak then S.Speak( owner, "reload" ) end
	end

	function swep:Think()
		local owner = self:GetOwner()
		if scoped and IsValid( owner ) and owner:IsPlayer() then
			local blocked = not CanAttack( owner, self ) or owner:GetNWBool( "Incapacitated", false ) or not owner:IsOnGround()
				or owner:GetNW2Entity( "L4DPinnedBy", NULL ) ~= NULL
			if blocked then SetZoom( self, owner, false )
			elseif owner.KeyPressed and owner:KeyPressed( IN_ZOOM ) then SetZoom( self, owner, not self:GetL4DZoom() ) end
		end
		if noReload and SERVER and IsValid( owner ) and self:Clip1() <= 0 and self:GetNextPrimaryFire() <= CurTime() then
			owner:StripWeapon( class )
			return
		end
		if not CanAttack( owner, self ) then
			self:SetL4DShellStage( 0 )
			self:SetL4DBurstLeft( 0 )
			return
		end
		local ammoType = self:GetPrimaryAmmoType()
		if sidearm and SERVER and owner:GetAmmoCount( ammoType ) < clip then owner:SetAmmo( clip, ammoType ) end
		local now = CurTime()
		if now < self:GetL4DActionTime() then return end
		local burst = self:GetL4DBurstLeft()
		if burst > 0 then
			if self:Clip1() > 0 then Fire( self, owner, now ) end
			self:SetL4DBurstLeft( burst - 1 )
			self:SetL4DActionTime( now + w.cycletime )
			return
		end
		local stage = self:GetL4DShellStage()
		if stage == 0 then return end
		if stage == 2 and self:Clip1() < clip and owner:GetAmmoCount( ammoType ) > 0 then
			self:SetClip1( self:Clip1() + 1 )
			if SERVER then owner:RemoveAmmo( 1, ammoType ) end
			self:EmitSound( Terror.ResolveSoundName( "Shotgun.LoadShell" ) )
		end
		if self:Clip1() >= clip or owner:GetAmmoCount( ammoType ) <= 0 then
			self:SetL4DShellStage( 0 )
			self:SetNextPrimaryFire( now + ( PlayVM( self, "ACT_VM_RELOAD_END" ) or w.reloadduration ) )
			Gesture( owner, self.L4DReloadActivity .. "_END" )
		else
			PlayVM( self, "ACT_VM_RELOAD_LOOP" )
			Gesture( owner, self.L4DReloadActivity .. "_LOOP" )
			self:SetL4DShellStage( 2 )
			self:SetL4DActionTime( now + w.reloadduration )
		end
	end

	if CLIENT then
		local beam, dot = Material( "sprites/bluelaser1" ), Material( "sprites/light_glow02_add" )
		local red = Color( 255, 30, 30, 200 )
		function swep:DrawWorldModel()
			self:DrawModel()
			local owner = self:GetOwner()
			if not self:GetNW2Bool( "L4DLaserSight", false ) or not IsValid( owner ) or not owner:IsPlayer() then return end
			local attachment = self:GetAttachment( self:LookupAttachment( "muzzle" ) or 0 )
			local src = attachment and attachment.Pos or owner:GetShootPos()
			local tr = util.TraceLine( { start = owner:GetShootPos(), endpos = owner:GetShootPos() + owner:GetAimVector() * 4096, filter = owner, mask = MASK_SHOT } )
			render.SetMaterial( beam )
			render.DrawBeam( src, tr.HitPos, 1, 0, 1, red )
			render.SetMaterial( dot )
			render.DrawSprite( tr.HitPos, 6, 6, red )
		end
	end

	weapons.Register( swep, class )
end

local GUNS = {
	{ "pistol",           "PISTOL",          "pistol",  "PISTOL",      "PISTOL" },
	{ "pistol_magnum",    "PISTOL",          "pistol",  "PISTOL",      "PISTOL" },
	{ "smg",              "SMG",             "smg",     "SMG",         "SMG" },
	{ "smg_silenced",     "SMG",             "smg",     "SMG",         "SMG" },
	{ "smg_mp5",          "RIFLE",           "smg",     "SMG",         "SMG" },
	{ "pumpshotgun",      "PUMPSHOTGUN",     "shotgun", "PUMPSHOTGUN", "PUMPSHOTGUN", "shell" },
	{ "shotgun_chrome",   "PUMPSHOTGUN",     "shotgun", "PUMPSHOTGUN", "PUMPSHOTGUN", "shell" },
	{ "autoshotgun",      "SHOTGUN",         "shotgun", "XM1014",      "SHOTGUN",     "auto_shell" },
	{ "shotgun_spas",     "SHOTGUN",         "shotgun", "XM1014",      "SHOTGUN",     "auto_shell" },
	{ "rifle",            "RIFLE",           "ar2",     "RIFLE",       "M4" },
	{ "rifle_ak47",       "RIFLE",           "ar2",     "RIFLE",       "M4" },
	{ "rifle_desert",     "RIFLE",           "ar2",     "RIFLE",       "M4",          "burst" },
	{ "rifle_sg552",      "SNIPER",          "ar2",     "RIFLE",       "RIFLE" },
	{ "rifle_m60",        "SNIPER_MILITARY", "ar2",     "RIFLE",       "RIFLE" },
	{ "hunting_rifle",    "SNIPER",          "ar2",     "RIFLE",       "RIFLE",       "semi" },
	{ "sniper_military",  "SNIPER_MILITARY", "ar2",     "RIFLE",       "RIFLE",       "semi" },
	{ "sniper_scout",     "SNIPER",          "ar2",     "RIFLE",       "RIFLE",       "semi" },
	{ "sniper_awp",       "SNIPER",          "ar2",     "RIFLE",       "RIFLE",       "semi" },
	{ "grenade_launcher", "PUMPSHOTGUN",     "ar2",     "XM1014",      "GRENADE_LAUNCHER", "launcher" },
}

local NUMBER_FIELDS = { "damage", "range", "rangemodifier", "cycletime", "clip_size", "bullets", "minstandingspread",
	"minduckingspread", "mininairspread", "spreadpershot", "spreaddecay", "maxspread" }
for _, gun in ipairs( GUNS ) do
	local name = gun[ 1 ]
	local w = ReadWeapon( name )
	if w then
		local valid = w.primary_ammo and w.sounddata and w.sounddata.single_shot
		for _, key in ipairs( NUMBER_FIELDS ) do
			w[ key ] = tonumber( w[ key ] )
			valid = valid and w[ key ] ~= nil
		end
		for _, key in ipairs( { "gainrange", "maxmovementspread", "pelletscatterpitch", "pelletscatteryaw", "reloadduration",
			"penetrationnumlayers", "penetrationpower", "penetrationmaxdistance", "characterpenetrationmaxdistance" } ) do
			w[ key ] = tonumber( w[ key ] )
		end
		if valid and ( not gun[ 7 ] or not string.find( gun[ 7 ], "shell", 1, true ) or w.reloadduration ) then
			RegisterGun( name, w, unpack( gun, 2 ) )
			if name == "pistol" and w.viewmodel_dual and w.playermodel_dual and w.sounddata.double_shot then
				local dual = table.Copy( w )
				dual.clip_size, dual.printname = w.clip_size * 2, "Dual Pistols"
				dual.viewmodel, dual.playermodel = w.viewmodel_dual, w.playermodel_dual
				dual.sounddata = { single_shot = w.sounddata.double_shot }
				RegisterGun( "pistol_dual", dual, "ELITES", "duel", "ELITES_R", "ELITES" )
			end
		else
			missing[ #missing + 1 ] = name .. " (incomplete script)"
		end
	end
end

for _, item in ipairs( { { "first_aid_kit", "FIRSTAIDKIT" }, { "pain_pills", "GREN" }, { "adrenaline", "GREN" } } ) do
	local name, pose = item[ 1 ], item[ 2 ]
	local w = ReadWeapon( name )
	if w then
		local swep = Definition( w, "slam", pose, 4 )
		swep.Primary = { ClipSize = -1, DefaultClip = -1, Ammo = "none", Automatic = false }
		swep.L4DSurvivorItem = name

		function swep:Deploy()
			local suffix = name == "pain_pills" and "_PAINPILLS" or ""
			PlayVM( self, "ACT_VM_DEPLOY" .. suffix, ACT_VM_DRAW )
			return true
		end

		function swep:PrimaryAttack()
			self:SetNextPrimaryFire( CurTime() + 0.3 )
			if SERVER then S.UseItem( self, self:GetOwner(), false ) end
		end

		function swep:SecondaryAttack()
			self:SetNextSecondaryFire( CurTime() + 0.3 )
			if SERVER then S.UseItem( self, self:GetOwner(), true ) end
		end

		weapons.Register( swep, PREFIX .. name )
	end
end

S.StarterWeaponsReady = S.Firearms[ S.Pistol ] ~= nil and S.Firearms[ S.Primary ] ~= nil
if #missing > 0 then
	MsgN( "[L4D SurvivorBot] Mounted weapon scripts unavailable: " .. table.concat( missing, ", " ) )
end
