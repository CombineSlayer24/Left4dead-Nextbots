local IsValid = IsValid
local tostring = tostring
local tonumber = tonumber
local bit_band = bit.band
local bit_bor = bit.bor
local bit_lshift = bit.lshift
local bit_rshift = bit.rshift
local hook_Add = hook.Add
local math_Clamp = math.Clamp
local math_floor = math.floor
local math_random = math.random
local math_Round = math.Round
local util_CRC = util.CRC

L4D2InfectedMat = L4D2InfectedMat || {}

local NW_KEY = "l4d2_infectedmat_appearance"
local NW_SEED = "l4d2_infectedmat_seed"

L4D2InfectedMat.NW_KEY = NW_KEY
L4D2InfectedMat.NW_SEED = NW_SEED
L4D2InfectedMat.BURN_LEVELS = 7
L4D2InfectedMat.SKIN_ROWS = 8
L4D2InfectedMat.TINT_ROWS = 8

---- Appearance packing ----
function L4D2InfectedMat.Pack( app )
	
	return bit_bor(
		bit_band( app.skin, 31 ),
		bit_lshift( bit_band( app.tint, 31 ), 5 ),
		bit_lshift( bit_band( app.sheet, 3 ), 10 ),
		bit_lshift( bit_band( app.burn, 7 ), 12 )
	)

end

function L4D2InfectedMat.Unpack( n )
	
	return {
		skin = bit_band( n, 31 ),
		tint = bit_band( bit_rshift( n, 5 ), 31 ),
		sheet = bit_band( bit_rshift( n, 10 ), 3 ),
		burn = bit_band( bit_rshift( n, 12 ), 7 ),
	}

end

function L4D2InfectedMat.FromSeed( seed )
	
	local h = tonumber( util_CRC( "l4di" .. tostring( seed ) ) ) || 0

	return {
		skin = h % L4D2InfectedMat.SKIN_ROWS,
		tint = L4D2InfectedMat.SKIN_ROWS + math_floor( h / 8 ) % L4D2InfectedMat.TINT_ROWS,
		sheet = math_floor( h / 64 ) % 4,
		burn = 0,
	}

end

function L4D2InfectedMat.Random()
	
	return {
		skin = math_random( 0, L4D2InfectedMat.SKIN_ROWS - 1 ),
		tint = L4D2InfectedMat.SKIN_ROWS + math_random( 0, L4D2InfectedMat.TINT_ROWS - 1 ),
		sheet = math_random( 0, 3 ),
		burn = 0,
	}

end

function L4D2InfectedMat.GetAppearance( ent )
	
	-- cache the appearance on the entity if it exists to avoid repeated network lookups
	
	if ent.l4d2im_Appearance then return ent.l4d2im_Appearance end

	local packed = ent:GetNW2Int( NW_KEY, -1 )

	if packed >= 0 then return L4D2InfectedMat.Unpack( packed ) end

	return L4D2InfectedMat.FromSeed( ent:GetNW2Int( NW_SEED, ent:EntIndex() ) )

end

---- Appearance changes / ragdolls ----
if SERVER then

	function L4D2InfectedMat.SetAppearance( ent, app )
		
		if !IsValid( ent ) then return end

		local cur = L4D2InfectedMat.GetAppearance( ent )
		
		
		local burn = app.burn && math_Round( math_Clamp( app.burn, 0, 1 ) * L4D2InfectedMat.BURN_LEVELS ) || cur.burn


		
		-- get ready to set updated appearance info to the clients
		ent:SetNW2Int( NW_KEY, L4D2InfectedMat.Pack( {
			skin = app.skin || cur.skin,
			tint = app.tint || cur.tint,
			sheet = app.sheet || cur.sheet,
			burn = burn,
		} ) )

	end

	function L4D2InfectedMat.Randomize( ent )
		
		if !IsValid( ent ) then return end
		
		
		ent:SetNW2Int( NW_KEY, L4D2InfectedMat.Pack( L4D2InfectedMat.Random() ) )

	end

	function L4D2InfectedMat.SetBurn( ent, fraction )
		
		-- burn burn
		L4D2InfectedMat.SetAppearance( ent, { burn = fraction } )

	end

	-- no arguments = randomize
	concommand.Add( "l4d2_infectedmat_set", function( ply, _, args )
		
		if IsValid( ply ) && !ply:IsAdmin() then return end

		local ent = IsValid( ply ) && ply:GetEyeTrace().Entity

		if !IsValid( ent ) then return end

		if #args == 0 then

			L4D2InfectedMat.Randomize( ent )

		else

			L4D2InfectedMat.SetAppearance( ent, {
				skin = tonumber( args[ 1 ] ), tint = tonumber( args[ 2 ] ),
				sheet = tonumber( args[ 3 ] ), burn = tonumber( args[ 4 ] ),
			} )

		end

	end )

	-- keep appearance on ragdolls
	hook_Add( "CreateEntityRagdoll", "L4D2InfectedMat_Ragdoll", function( owner, ragdoll )
		local packed = owner:GetNW2Int( NW_KEY, -1 )

		if packed >= 0 then

			ragdoll:SetNW2Int( NW_KEY, packed )

		else -- fallback to seed number

			ragdoll:SetNW2Int( NW_SEED, owner:GetNW2Int( NW_SEED, owner:EntIndex() ) )


		end

	end )

else

	hook_Add( "CreateClientsideRagdoll", "L4D2InfectedMat_Ragdoll", function( owner, ragdoll )
		
		if IsValid( owner ) && IsValid( ragdoll ) then

			ragdoll.l4d2im_Appearance = L4D2InfectedMat.GetAppearance( owner )
		end

	end )
end
