-- CTerrorMeleeWeapon / CChainsaw port: scripts/melee/<name>.txt drive swings, sounds and third-person activities
local S = Terror.Survivor
local L = S.WeaponLib
local FLAGS = bit.bor( FCVAR_REPLICATED, FCVAR_ARCHIVE )
local meleeRange = CreateConVar( "melee_range", "70", FCVAR_REPLICATED, "L4D2 melee swing reach" )
local comboReset = CreateConVar( "melee_combo_reset_time", "1.2", FCVAR_REPLICATED, "Seconds after a swing until the combo restarts" )
local forceScalar = CreateConVar( "melee_force_scalar", "20", FCVAR_REPLICATED )
local collateral = CreateConVar( "melee_collateral_shove_count", "16", FCVAR_REPLICATED )
local slotRules = CreateConVar( "l4d_survivor_slot_rules", "1", FLAGS, "Melee weapons and pistols share the L4D2 secondary slot" )
local sawDamage = CreateConVar( "chainsaw_damage", "100", FCVAR_REPLICATED )
local sawDistance = CreateConVar( "chainsaw_attack_distance", "50", FCVAR_REPLICATED )
local sawCone = CreateConVar( "chainsaw_attack_cone", "30", FCVAR_REPLICATED )
local sawInterval = CreateConVar( "chainsaw_hit_interval", "0.1", FCVAR_REPLICATED )
local sawForce = CreateConVar( "chainsaw_attack_force", "400", FCVAR_REPLICATED )
local sawAttract = CreateConVar( "chainsaw_attract_distance", "500", FCVAR_REPLICATED )

local MELEE = {
	{ "baseball_bat", "Baseball Bat", "baseball_bat" }, { "cricket_bat", "Cricket Bat", "cricket_bat" },
	{ "crowbar", "Crowbar", "CrowBar" }, { "electric_guitar", "Electric Guitar", "electric_guitar" },
	{ "fireaxe", "Fire Axe", "FireAxe" }, { "frying_pan", "Frying Pan", "frying_pan" },
	{ "golfclub", "Golf Club", "golfclub" }, { "katana", "Katana", "Katana" }, { "knife", "Knife", "Knife" },
	{ "machete", "Machete", "Machete" }, { "pitchfork", "Pitchfork", "Pitchfork" },
	{ "shovel", "Shovel", "shovel" }, { "tonfa", "Nightstick", "tonfa" },
}
S.Melee = {}
S.MeleePrefix = L.Prefix .. "melee_"
S.Chainsaw = L.Prefix .. "chainsaw"

function S.IsMeleeWeapon( weapon )
	return IsValid( weapon ) and weapon.L4DMelee == true
end

local function Block( entries, key )
	for _, entry in ipairs( entries or {} ) do
		if string.lower( entry[ 1 ] ) == key and istable( entry[ 2 ] ) then return entry[ 2 ] end
	end
end

local function ParseVector( text )
	local x, y, z = ( text or "" ):match( "([%-%d%.]+)%s+([%-%d%.]+)%s+([%-%d%.]+)" )
	return Vector( tonumber( x ) or 0, tonumber( y ) or 0, tonumber( z ) or 0 )
end

local function SwingYaw( dir )
	dir = string.upper( dir or "" )
	if dir:find( "E", 1, true ) then return -45 end
	if dir:find( "W", 1, true ) then return 45 end
	return 0
end

local function SwingPitch( dir )
	dir = string.upper( dir or "" )
	if dir:find( "N", 1, true ) then return -45 end
	if dir:find( "S", 1, true ) then return 45 end
	return 0
end

local function ReadAttacks( root, key )
	local list = {}
	for _, entry in ipairs( Block( root, key ) or {} ) do
		if istable( entry[ 2 ] ) then
			local a = L.ReadFields( entry[ 2 ] )
			list[ #list + 1 ] = {
				startdir = a.startdir, enddir = a.enddir,
				duration = tonumber( a.duration ) or 1, starttime = tonumber( a.starttime ) or 0, endtime = tonumber( a.endtime ) or 0.3,
				activity = a.activity or "ACT_VM_PRIMARYATTACK", player = a.player_activity, playerIdle = a.player_activity_idle,
				force = ParseVector( a.force_dir ),
			}
		end
	end
	return list
end

local function DamageFlags( text )
	local flags = 0
	for value in tostring( text or "" ):gmatch( "%d+" ) do flags = bit.bor( flags, tonumber( value ) ) end
	return flags ~= 0 and flags or DMG_CLUB
end

-- CTerrorMeleeWeapon::GetDamageForVictim
function S.MeleeDamageForVictim( victim, base )
	if not S.IsCharacter( victim ) then return 175 end
	local maximum = math.max( victim:GetMaxHealth(), victim:Health(), 1 )
	if Terror.Tank.IsTank( victim ) then return maximum * 0.05 end
	local class = Terror.Music and Terror.Music.ClassifySpecial and Terror.Music.ClassifySpecial( victim )
	if class == "Witch" then return maximum * 0.25 end
	if class == "Charger" then return maximum * 0.65 end
	if class or Terror.IsInfected( victim ) then return math.max( base, victim:Health() ) end
	return base
end

local function CollateralShove( owner, victim )
	local list = {}
	local origin = victim:GetPos()
	for _, ent in ipairs( Terror.InfectedList ) do
		if ent ~= victim and Terror.IsAlive( ent ) and not ent.m_isDying and ent.OnShoved then
			local d = ent:GetPos():DistToSqr( origin )
			if d <= 72 ^ 2 then list[ #list + 1 ] = { ent, d } end
		end
	end
	table.sort( list, function( a, b ) return a[ 2 ] < b[ 2 ] end )
	for i = 1, math.min( #list, collateral:GetInt() ) do list[ i ][ 1 ]:OnShoved( owner ) end
end

local function SwingVector( owner, attack, fraction )
	local angles = owner:EyeAngles()
	angles.y = angles.y + SwingYaw( attack.startdir ) * ( 1 - fraction ) + SwingYaw( attack.enddir ) * fraction
	angles.p = angles.p + SwingPitch( attack.startdir ) * ( 1 - fraction ) + SwingPitch( attack.enddir ) * fraction
	return angles:Forward()
end

-- CTerrorMeleeWeapon::TestMeleeSwingCollision
local function TestSwing( self, owner, swing, dir )
	local start = owner:GetShootPos()
	local forward, right, up = owner:EyeAngles():Forward(), owner:EyeAngles():Right(), owner:EyeAngles():Up()
	local reach = meleeRange:GetFloat() * math.max( 0, forward:Dot( dir ) )
	local tr = util.TraceLine( { start = start, endpos = start + dir * reach, filter = owner,
		mask = bit.bor( MASK_SOLID, CONTENTS_DEBRIS, CONTENTS_HITBOX ) } )
	if not tr.Hit then return false end
	local victim = tr.Entity
	if not tr.HitWorld and not IsValid( victim ) then return false end
	if IsValid( victim ) and ( victim:GetCollisionGroup() == COLLISION_GROUP_WEAPON or S.IsFriendly( victim ) ) then return false end
	local key = tr.HitWorld and "world" or victim
	if swing.hit[ key ] then return true end
	swing.hit[ key ] = true
	local w = self.L4DMeleeData
	local character = IsValid( victim ) and S.IsCharacter( victim )
	local sounds = w.sounddata or {}
	local hitSound = character and sounds.melee_hit or sounds.melee_hit_world
	if hitSound then self:EmitSound( Terror.ResolveSoundName( hitSound ) ) end
	if not IsValid( victim ) then return true end

	local flags = w.flags
	if bit.band( flags, DMG_SLASH ) ~= 0 and S.IsCharacter( victim ) then
		local effect = EffectData()
		effect:SetOrigin( tr.HitPos )
		effect:SetNormal( dir )
		util.Effect( "BloodImpact", effect )
	end
	local f = swing.attack.force
	local force = ( forward * f.x + right * f.y + up * f.z ) * forceScalar:GetFloat()
	if character and not victim:IsPlayer() then force = force * 5 end
	local info = DamageInfo()
	info:SetAttacker( owner )
	info:SetInflictor( self )
	info:SetDamage( S.MeleeDamageForVictim( victim, w.damage ) )
	info:SetDamageType( flags )
	info:SetDamagePosition( tr.HitPos )
	info:SetReportedPosition( start )
	info:SetDamageForce( force )
	local physics = victim:GetPhysicsObject()
	if IsValid( physics ) and physics:GetMass() > 400 then info:SetDamageForce( vector_origin ) end
	if character then
		victim:DispatchTraceAttack( info, tr, right * f.y )
		if Terror.IsInfected( victim ) then CollateralShove( owner, victim ) end
	else
		victim:TakeDamageInfo( info )
	end
	return true
end

local function DoSwing( self, owner, now )
	local swing = self.L4DSwing
	if not swing then return end
	local attack = swing.attack
	local elapsed = now - swing.start
	if elapsed > attack.duration then self.L4DSwing = nil return end
	if elapsed < attack.starttime or elapsed > attack.endtime then return end
	local fraction = math.Clamp( ( elapsed - attack.starttime ) / math.max( 0.01, attack.endtime - attack.starttime ), 0, 1 )
	local vector = SwingVector( owner, attack, fraction )
	if swing.last and owner:IsPlayer() then
		if not owner:IsBot() then owner:LagCompensation( true ) end
		for i = 0, 3 do
			local lerp = ( swing.last + ( vector - swing.last ) * ( i / 3 ) ):GetNormalized()
			TestSwing( self, owner, swing, lerp )
		end
		if not owner:IsBot() then owner:LagCompensation( false ) end
	end
	swing.last = vector
end

local function MeleeArms()
	local data = Terror.ReadL4D2KeyValues( "scripts/weapon_melee.txt", "CharacterViewmodelAddon" )
	local fields = data and L.ReadFields( data ).weapondata
	return fields and fields.characterviewmodeladdon
end
local arms = MeleeArms()

local function RegisterMelee( name, printName, response )
	local root = Terror.ReadL4D2KeyValues( "scripts/melee/" .. name .. ".txt", "refire_delay" )
	local data = root and Block( root, "meleeweapondata" )
	if not data then return end
	local w = L.ReadFields( data )
	if not w.viewmodel or not w.playermodel then return end
	w.printname, w.responserulesname, w.characterviewmodeladdon = printName, response, arms
	w.damage = tonumber( w.damage ) or 50
	w.flags = DamageFlags( w.damage_flags )
	w.attacks = ReadAttacks( data, "primaryattacks" )
	if #w.attacks == 0 then return end
	local pose = ( w.activity_idle or "ACT_IDLE_BAT" ):match( "^ACT_IDLE_(.+)$" ) or "BAT"
	local swep = L.Definition( w, pose == "FRYINGPAN" and "melee" or "melee2", pose, 1 )
	swep.Primary = { ClipSize = -1, DefaultClip = -1, Ammo = "none", Automatic = true }
	swep.L4DMelee = true
	swep.L4DMeleeData = w
	swep.L4DResponseName = response

	function swep:Deploy()
		self.L4DSwing = nil
		L.PlayVM( self, "ACT_VM_DEPLOY", ACT_VM_DRAW )
		self:SetNextPrimaryFire( CurTime() + 0.5 )
		return true
	end

	function swep:Holster()
		self.L4DSwing = nil
		return true
	end

	function swep:PrimaryAttack()
		local owner = self:GetOwner()
		if not L.CanAttack( owner, self ) or owner:GetNWBool( "Incapacitated", false ) then return end
		local now = CurTime()
		if now - ( self.L4DLastSwing or -math.huge ) > comboReset:GetFloat() then self.L4DCombo = 1 end
		local index = self.L4DCombo or 1
		if index > #w.attacks then index = 1 end
		local attack = w.attacks[ index ]
		self.L4DCombo, self.L4DLastSwing = index + 1, now
		local duration = L.PlayVM( self, attack.activity, ACT_VM_PRIMARYATTACK )
		self:SetNextPrimaryFire( now + math.max( tonumber( w.refire_delay ) or 0, duration or attack.duration ) )
		self:SetNextSecondaryFire( now + 0.7 )
		local moving = owner:GetVelocity():Length2DSqr() > 1
		local act = moving and attack.player or attack.playerIdle or attack.player
		if act then L.Gesture( owner, act ) end
		if w.sounddata and w.sounddata.melee_miss then self:EmitSound( Terror.ResolveSoundName( w.sounddata.melee_miss ) ) end
		if SERVER then
			self.L4DSwing = { attack = attack, start = now, hit = {} }
			DoSwing( self, owner, now )
		end
	end

	function swep:SecondaryAttack()
		L.Shove( self, self:GetOwner() )
	end

	function swep:Reload() end

	function swep:Think()
		if SERVER and self.L4DSwing then
			local owner = self:GetOwner()
			if IsValid( owner ) and owner:GetActiveWeapon() == self then DoSwing( self, owner, CurTime() ) else self.L4DSwing = nil end
		end
	end

	S.Melee[ S.MeleePrefix .. name ] = { name = name, pose = pose, damage = w.damage, response = response }
	weapons.Register( swep, S.MeleePrefix .. name )
end

for _, entry in ipairs( MELEE ) do RegisterMelee( unpack( entry ) ) end

-- CChainsaw
local function RegisterChainsaw()
	local w = L.ReadWeapon( "chainsaw" )
	if not w then return end
	w.printname = "Chainsaw"
	local fuel = tonumber( w.clip_size ) or 30
	local swep = L.Definition( w, "physgun", "CHAINSAW", 1 )
	swep.Primary = { ClipSize = fuel, DefaultClip = fuel, Ammo = "none", Automatic = true }
	swep.L4DMelee = true
	swep.L4DChainsaw = true

	local function Loop( self, name )
		if self.L4DSawSound == name then return end
		if self.L4DSawLoop then self.L4DSawLoop:Stop() end
		self.L4DSawSound, self.L4DSawLoop = name, nil
		if name then
			self.L4DSawLoop = CreateSound( self, Terror.ResolveSoundName( name ) )
			self.L4DSawLoop:Play()
		end
	end

	local function Hit( self, owner )
		local eye, aim = owner:GetShootPos(), owner:GetAimVector()
		local reach, cone = sawDistance:GetFloat(), math.cos( math.rad( sawCone:GetFloat() ) )
		for _, ent in ipairs( ents.FindInSphere( eye, reach + 48 ) ) do
			if ent ~= owner and not S.IsFriendly( ent ) and ( S.IsCharacter( ent ) and Terror.IsAlive( ent )
				or ent:GetClass() == "func_breakable" or ent:GetClass() == "func_breakable_surf" or ent:GetClass() == "prop_physics" ) then
				local offset = ent:NearestPoint( eye ) - eye
				local center = ent:WorldSpaceCenter() - eye
				if offset:Length() <= reach and center:GetNormalized():Dot( aim ) >= cone then
					local tr = util.TraceLine( { start = eye, endpos = ent:WorldSpaceCenter(), filter = owner, mask = MASK_SHOT } )
					if not tr.Hit or tr.Entity == ent then
						local info = DamageInfo()
						info:SetAttacker( owner )
						info:SetInflictor( self )
						info:SetDamage( sawDamage:GetFloat() )
						info:SetDamageType( DMG_SLASH )
						info:SetDamagePosition( tr.HitPos )
						info:SetDamageForce( ent:IsPlayer() and vector_origin or aim * sawForce:GetFloat() )
						ent:TakeDamageInfo( info )
						if S.IsCharacter( ent ) then ent:EmitSound( Terror.ResolveSoundName( "Chainsaw.Gore" ) ) end
					end
				end
			end
		end
	end

	function swep:Deploy()
		L.PlayVM( self, "ACT_VM_DEPLOY", ACT_VM_DRAW )
		if SERVER and self:Clip1() > 0 then
			self:EmitSound( Terror.ResolveSoundName( "Chainsaw.Start" ) )
			self.L4DSawIdleAt = CurTime() + 1
		end
		self.L4DSawFuel = 0
		return true
	end

	local function Shutdown( self, sound )
		if not SERVER then return end
		local running = self.L4DSawSound ~= nil
		Loop( self, nil )
		if running and sound then self:EmitSound( Terror.ResolveSoundName( sound ) ) end
	end

	function swep:Holster()
		Shutdown( self, "Chainsaw.Stop" )
		self.L4DSawRevving = false
		return true
	end

	function swep:OnRemove()
		if SERVER then Loop( self, nil ) end
		if CLIENT and IsValid( self.L4DArms ) then self.L4DArms:Remove() end
	end

	function swep:PrimaryAttack() end
	function swep:SecondaryAttack() L.Shove( self, self:GetOwner() ) end
	function swep:Reload() end

	function swep:Think()
		if not SERVER then return end
		local owner = self:GetOwner()
		if not IsValid( owner ) or owner:GetActiveWeapon() ~= self then return end
		local now = CurTime()
		if self:Clip1() <= 0 then
			if self.L4DSawSound then Shutdown( self, "Chainsaw.Die" ) end
			if not self.L4DSawRemoving then
				self.L4DSawRemoving = true
				timer.Simple( 1, function()
					if IsValid( self ) and IsValid( self:GetOwner() ) then self:GetOwner():StripWeapon( self:GetClass() ) end
				end )
			end
			return
		end
		local revving = owner:KeyDown( IN_ATTACK ) and L.CanAttack( owner, self ) and not owner:GetNWBool( "Incapacitated", false )
		if revving then
			if not self.L4DSawRevving then
				L.PlayVM( self, "ACT_VM_PRIMARYATTACK", ACT_VM_PRIMARYATTACK )
				L.Gesture( owner, "ACT_PRIMARYATTACK_CHAINSAW" )
			end
			Loop( self, "Chainsaw.FullThrottle" )
			self.L4DSawFuel = ( self.L4DSawFuel or 0 ) + FrameTime()
			while self.L4DSawFuel > 1 do
				self.L4DSawFuel = self.L4DSawFuel - 1
				self:SetClip1( math.max( 0, self:Clip1() - 1 ) )
			end
			if now >= ( self.L4DSawNextHit or 0 ) then
				self.L4DSawNextHit = now + sawInterval:GetFloat()
				Hit( self, owner )
			end
		elseif now >= ( self.L4DSawIdleAt or 0 ) then
			if self.L4DSawRevving then L.PlayVM( self, "ACT_VM_IDLE", ACT_VM_IDLE ) end
			Loop( self, "Chainsaw.Idle" )
		end
		self.L4DSawRevving = revving
		if now >= ( self.L4DSawAttract or 0 ) then
			self.L4DSawAttract = now + 1
			Terror.BroadcastSound( owner, owner:GetPos(), { Reaction = "ChaseFromAnywhere" }, sawAttract:GetFloat() )
		end
	end

	S.Melee[ S.Chainsaw ] = { name = "chainsaw", pose = "CHAINSAW", damage = sawDamage:GetFloat(), response = "chainsaw", chainsaw = true }
	weapons.Register( swep, S.Chainsaw )
end
RegisterChainsaw()

if not SERVER then return end

-- L4D2 secondary slot: a melee weapon replaces the pistols and vice versa
hook.Add( "WeaponEquip", "Terror.SurvivorSlots", function( weapon, owner )
	if not slotRules:GetBool() or not IsValid( owner ) or not owner:IsPlayer() then return end
	local def = S.Firearms[ weapon:GetClass() ]
	local melee = weapon.L4DMelee == true
	if not melee and not ( def and def.sidearm ) then return end
	timer.Simple( 0, function()
		if not IsValid( weapon ) or not IsValid( owner ) or weapon:GetOwner() ~= owner then return end
		if owner:GetNW2Bool( "L4DSurvivorDown", false ) or weapon.L4DTemporary then return end
		for _, other in ipairs( owner:GetWeapons() ) do
			if other ~= weapon then
				local otherDef = S.Firearms[ other:GetClass() ]
				local conflict = other.L4DMelee or ( melee and otherDef and otherDef.sidearm )
				if conflict then
					if other.L4DTemporary then owner:StripWeapon( other:GetClass() ) else owner:DropWeapon( other ) end
				end
			end
		end
	end )
end )
