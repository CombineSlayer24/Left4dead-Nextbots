local S = Terror.Survivor
local items = {}
local rejections = setmetatable( {}, { __mode = "k" } )
local MEDICAL = { [ S.Kit ] = "kit", [ S.Pills ] = "belt", [ S.Adrenaline ] = "belt" }
if S.Defibrillator then MEDICAL[ S.Defibrillator ] = "kit" end
local maxMelee = CreateConVar( "sb_max_team_melee_weapons", "0", FCVAR_ARCHIVE, "How many SurvivorBots may carry melee weapons instead of pistols" )
local useUpgrades = CreateConVar( "sb_use_upgrades", "1", FCVAR_CHEAT )
local maxSeparation = CreateConVar( "sb_max_scavenge_separation", "750", FCVAR_CHEAT, "SurvivorBots won't scavenge items farther away from the group than this" )
local SCAVENGE_RANGE = 420

-- SurvivorBot::ScavengeNearbyItems: medical items in the wild go to whichever survivor is closest
local function ClosestSurvivor( bot, item )
	local mine = bot:GetPos():DistToSqr( item:GetPos() )
	for _, other in ipairs( player.GetAll() ) do
		if other ~= bot and S.IsAlly( other ) and not Terror.IsIncapacitated( other ) and other:GetPos():DistToSqr( item:GetPos() ) < mine then return false end
	end
	return true
end

local function IsUpgradeBox( entity )
	return IsValid( entity ) and S.UpgradeBoxes and S.UpgradeBoxes[ entity ] == true
end

local function Track( entity )
	if not IsValid( entity ) then return end
	local class = entity:GetClass()
	if S.Firearms[ class ] or MEDICAL[ class ] or ( S.Melee and S.Melee[ class ] ) or IsUpgradeBox( entity ) then items[ entity ] = true end
end
hook.Add( "OnEntityCreated", "Terror.SurvivorItems", function( entity ) timer.Simple( 0, function() Track( entity ) end ) end )
hook.Add( "EntityRemoved", "Terror.SurvivorItems", function( entity ) items[ entity ] = nil end )
local function Rebuild()
	items = {}
	for _, entity in ipairs( ents.GetAll() ) do Track( entity ) end
end
timer.Simple( 0, Rebuild )
hook.Add( "PostCleanupMap", "Terror.SurvivorItems", Rebuild )

local function Unowned( item )
	return IsValid( item ) and not IsValid( item:GetOwner() )
end

local function Rejections( bot )
	if not rejections[ bot ] then rejections[ bot ] = setmetatable( {}, { __mode = "k" } ) end
	return rejections[ bot ]
end

local function Primary( bot )
	local best, tier
	for _, weapon in ipairs( bot:GetWeapons() ) do
		local def = S.Firearms[ weapon:GetClass() ]
		if def and not def.sidearm and ( not tier or def.tier > tier ) then best, tier = weapon, def.tier end
	end
	return best, best and S.Firearms[ best:GetClass() ]
end

local function Favorite( bot, def )
	local who = bot.L4DSurvivorBot.character.who
	if who == "Coach" then return def.kind == "shotgun"
	elseif who == "Biker" then return def.tier == 2 and def.kind == "shotgun"
	elseif who == "Mechanic" or who == "TeenGirl" then return def.tier == 2 and def.kind == "sniper_rifle" end
	return def.tier == 2 and def.kind == "rifle"
end

local function HasMedicalSlot( ply, slot )
	if slot == "kit" then
		for _, weapon in ipairs( ply:GetWeapons() ) do
			if weapon:GetClass() == S.Kit or weapon.L4DKitSlot then return true end
		end
		return false
	end
	return ply:HasWeapon( S.Pills ) or ply:HasWeapon( S.Adrenaline )
end

local function HasMelee( ply )
	for _, weapon in ipairs( ply:GetWeapons() ) do
		if weapon.L4DMelee and not weapon.L4DTemporary then return true end
	end
	return false
end

local function TeamMelee()
	local count = 0
	for _, bot in ipairs( player.GetBots() ) do
		if bot.L4DSurvivorBot and S.IsAlly( bot ) and HasMelee( bot ) then count = count + 1 end
	end
	return count
end

local function SpareForHuman( bot, slot )
	local needed, supply = 0, 0
	for _, human in ipairs( player.GetAll() ) do
		if not human:IsBot() and S.IsAlly( human ) and not Terror.IsIncapacitated( human ) and not HasMedicalSlot( human, slot ) then needed = needed + 1 end
	end
	if needed == 0 then return true end
	local claimed = {}
	for _, other in ipairs( player.GetBots() ) do
		local plan = other ~= bot and other.L4DSurvivorBot and other.L4DSurvivorBot.scavenge
		if plan and other:Alive() then claimed[ plan.target ] = true end
	end
	for item in pairs( items ) do
		if not claimed[ item ] and Unowned( item ) and MEDICAL[ item:GetClass() ] == slot
			and bot:GetPos():DistToSqr( item:GetPos() ) < 1000 ^ 2 then supply = supply + 1 end
	end
	return supply > needed
end

function S.WantsScavengeItem( bot, item )
	if IsUpgradeBox( item ) then
		return useUpgrades:GetBool() and ( Rejections( bot )[ item ] or 0 ) <= CurTime() and item.CanBeUsedBy ~= nil and item:CanBeUsedBy( bot )
	end
	if not Unowned( item ) or ( Rejections( bot )[ item ] or 0 ) > CurTime() then return false end
	local class = item:GetClass()
	local slot = MEDICAL[ class ]
	if slot then return not HasMedicalSlot( bot, slot ) and SpareForHuman( bot, slot ) end
	if S.Melee and S.Melee[ class ] then
		return not HasMelee( bot ) and TeamMelee() < maxMelee:GetInt()
	end
	local def = S.Firearms[ class ]
	if not def then return false end
	if def.sidearm then
		if HasMelee( bot ) then return false end
		if class == S.Pistol then return not bot:HasWeapon( "weapon_l4d2_pistol_dual" ) and not bot:HasWeapon( "weapon_l4d2_pistol_magnum" ) end
		if bot:HasWeapon( class ) then return false end
		local who = bot.L4DSurvivorBot.character.who
		return class ~= "weapon_l4d2_pistol_magnum" or ( who ~= "Coach" and who ~= "Mechanic" )
	end
	local weapon, current = Primary( bot )
	if not current then return true end
	local lowAmmo = current.reserve > 0 and bot:GetAmmoCount( weapon:GetPrimaryAmmoType() ) < current.reserve * 0.25
	if def.tier < current.tier and not lowAmmo then return false end
	if def.tier == current.tier and not lowAmmo and ( not Favorite( bot, def ) or current.kind == def.kind ) then return false end
	return item:Clip1() > 0
end

local function SafeToScavenge( bot, state, now )
	if state.assist or S.GetAction( bot ) or S.IsPatient( bot ) or Terror.IsIncapacitated( bot ) or state.tank or now - S.LastHurt( bot ) < 2 then return false end
	if IsValid( state.target ) and bot:GetPos():DistToSqr( state.target:GetPos() ) < 500 ^ 2 then return false end
	for _, friend in ipairs( player.GetAll() ) do
		if friend ~= bot and S.IsAlly( friend ) and Terror.IsIncapacitated( friend ) then return false end
	end
	return true
end

function S.PlanScavenge( bot, state, now )
	if not SafeToScavenge( bot, state, now ) then state.scavenge = nil return end
	local plan = state.scavenge
	if plan then
		if now >= plan.expires then Rejections( bot )[ plan.target ] = now + 10 state.scavenge = nil
		elseif S.WantsScavengeItem( bot, plan.target ) then return
		else state.scavenge = nil end
	end
	if now < ( state.nextScavenge or 0 ) then return end
	state.nextScavenge = now + 0.5
	local claimed = {}
	for _, other in ipairs( player.GetBots() ) do
		local otherState = other.L4DSurvivorBot
		if other ~= bot and other:Alive() and otherState and otherState.scavenge then claimed[ otherState.scavenge.target ] = true end
	end
	local closest, distance = nil, SCAVENGE_RANGE ^ 2
	local leader = IsValid( state.leader ) and state.leader ~= bot and state.leader
	for item in pairs( items ) do
		if not IsValid( item ) then
			items[ item ] = nil
		elseif not claimed[ item ] then
			local range = bot:GetPos():DistToSqr( item:GetPos() )
			if range < distance and S.WantsScavengeItem( bot, item )
				and not ( leader and leader:GetPos():DistToSqr( item:GetPos() ) > maxSeparation:GetFloat() ^ 2 )
				and ( not MEDICAL[ item:GetClass() ] or ClosestSurvivor( bot, item ) ) then
				local trace = util.TraceLine( { start = bot:GetShootPos(), endpos = item:WorldSpaceCenter(), filter = bot, mask = MASK_SHOT } )
				if not trace.Hit or trace.Entity == item then closest, distance = item, range end
			end
		end
	end
	state.scavenge = closest and { target = closest, expires = now + 10 } or nil
end

function S.CollectItem( bot, state, view )
	local plan = state.scavenge
	local item = plan and plan.target
	if not item or not S.WantsScavengeItem( bot, item ) then return false end
	local offset = item:WorldSpaceCenter() - bot:GetShootPos()
	if math.min( offset:LengthSqr(), bot:GetPos():DistToSqr( item:GetPos() ) ) > 75 ^ 2
		or offset:GetNormalized():Dot( view:Forward() ) <= 0.7 then return false end
	local trace = util.TraceLine( { start = bot:GetShootPos(), endpos = item:WorldSpaceCenter(), filter = bot, mask = MASK_SHOT } )
	if trace.Hit and trace.Entity ~= item then return false end
	local class = item:GetClass()
	local rejected = Rejections( bot )
	if IsUpgradeBox( item ) then
		item:Use( bot, bot, USE_ON, 1 )
		if IsValid( item ) and item:CanBeUsedBy( bot ) then rejected[ item ] = CurTime() + 10 end
		state.scavenge, state.path = nil, nil
		return true
	end
	local responseName, groundClip = item.L4DResponseName, item:Clip1()
	if hook.Run( "PlayerCanPickupWeapon", bot, item ) == false then
		rejected[ item ], state.scavenge = CurTime() + 10, nil
		ErrorNoHalt( "[L4D SurvivorBot] Gamemode disallowed " .. class .. " pickup for " .. bot:Nick() .. "\n" )
		return false
	end
	local old = {}
	local def = S.Firearms[ class ]
	if def and not def.sidearm then
		for _, weapon in ipairs( bot:GetWeapons() ) do
			local candidate = S.Firearms[ weapon:GetClass() ]
			if candidate and not candidate.sidearm then old[ #old + 1 ] = weapon end
		end
	end
	if class == S.Pistol and bot:HasWeapon( S.Pistol ) then
		local dual = bot:Give( "weapon_l4d2_pistol_dual", true )
		if not IsValid( dual ) then
			ErrorNoHalt( "[L4D SurvivorBot] Gamemode refused dual-pistol pickup for " .. bot:Nick() .. "\n" )
			rejected[ item ], state.scavenge = CurTime() + 10, nil
			return false
		end
		item:Remove()
		local pistol = bot:GetWeapon( S.Pistol )
		dual:SetClip1( math.min( dual:GetMaxClip1(), math.max( 0, pistol:Clip1() ) + math.max( 0, groundClip ) ) )
		bot:StripWeapon( S.Pistol )
		bot:SelectWeapon( dual:GetClass() )
	else
		local ammoType = item:GetPrimaryAmmoType()
		local before = bot:GetAmmoCount( ammoType )
		bot:PickupWeapon( item )
		local acquired = IsValid( item ) and item:GetOwner() == bot
		local suppliedAmmo = not IsValid( item ) and bot:HasWeapon( class ) and bot:GetAmmoCount( ammoType ) > before
		if not acquired and not suppliedAmmo then
			ErrorNoHalt( "[L4D SurvivorBot] Could not collect " .. class .. " for " .. bot:Nick() .. "\n" )
			rejected[ item ], state.scavenge = CurTime() + 10, nil
			return false
		end
		if acquired then
			for _, weapon in ipairs( old ) do if IsValid( weapon ) and weapon ~= item then bot:DropWeapon( weapon ) rejected[ weapon ] = CurTime() + 10 end end
		end
	end
	state.scavenge, state.path = nil, nil
	if S.Speak then S.Speak( bot, "PlayerPickup", { ItemPickedUp = responseName or def and def.response or class:gsub( "^weapon_l4d2_", "" ) } ) end
	return true
end

local DOORS = { prop_door_rotating = true, func_door = true, func_door_rotating = true }
function S.IsDoor( entity )
	return IsValid( entity ) and DOORS[ entity:GetClass() ] == true
end

function S.ObstacleButtons( bot, state, direction, now )
	if not direction or direction:IsZero() or S.GetAction( bot ) or Terror.IsIncapacitated( bot ) then
		state.stuckOrigin, state.stuckSince = nil, nil
		return 0
	end
	local origin, forward = bot:WorldSpaceCenter(), direction:GetNormalized()
	local trace = util.TraceHull( { start = origin, endpos = origin + forward * 50,
		mins = Vector( -1, -1, -1 ), maxs = Vector( 1, 1, 1 ), filter = bot, mask = MASK_PLAYERSOLID } )
	local obstacle = trace.Entity
	if IsValid( obstacle ) and DOORS[ obstacle:GetClass() ] and now >= ( state.nextUse or 0 ) then
		state.nextUse = now + 1
		if hook.Run( "PlayerUse", bot, obstacle ) ~= false then obstacle:Use( bot, bot, USE_ON, 0 ) end
	end
	if not state.stuckOrigin or state.stuckOrigin:DistToSqr( bot:GetPos() ) > 16 ^ 2 then
		state.stuckOrigin, state.stuckSince = bot:GetPos(), now
	elseif bot:IsOnGround() and bot:GetMoveType() ~= MOVETYPE_LADDER and now - state.stuckSince >= 1 then
		state.path, state.nextPath = nil, now
		state.stuckSince = now
		if IsValid( obstacle ) and ( obstacle:GetClass() == "func_breakable" or obstacle:GetClass() == "func_breakable_surf" ) then
			return IN_ATTACK2
		end
		local step = util.TraceHull( { start = bot:GetPos() + Vector( 0, 0, 42 ), endpos = bot:GetPos() + forward * 48 + Vector( 0, 0, 42 ),
			mins = Vector( -16, -16, 0 ), maxs = Vector( 16, 16, 30 ), filter = bot, mask = MASK_PLAYERSOLID } )
		if trace.Hit and not step.Hit then return IN_JUMP end
	end
	return 0
end
