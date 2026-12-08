-- this whole file is a hack for something stupid
-- kill me, i hate this shit 

local math_floor = math.floor
local math_min = math.min
local pcall = pcall
local string_char = string.char
local file_Open = file.Open
local util_Decompress = util.Decompress
local ReadInt = L4D2InfectedMat.Util.ReadInt
local ReadCString = L4D2InfectedMat.Util.ReadCString
local NormalizePath = L4D2InfectedMat.Util.NormalizePath

local BSP = {}

local LUMP_GAME = 35
local HEADER_SIZE = 8 + 64 * 16
local SPRP_ID = 1936749168

local function ReadGameLump( f, ofs, len )
	f:Seek( ofs )

	local data = f:Read( math_min( len, 17 ) )

	-- 
	if !data || data:sub( 1, 4 ) != "LZMA" then

		f:Seek( ofs )

		return f:Read( len )
	end

	
	local size, packedSize = ReadInt( data, 5 ), ReadInt( data, 9 )
	local sizeBytes = string_char( size % 256, math_floor( size / 256 ) % 256, math_floor( size / 65536 ) % 256, math_floor( size / 16777216 ) % 256 )

	return util_Decompress( data:sub( 13, 17 ) .. sizeBytes .. "\0\0\0\0" .. ( f:Read( packedSize ) || "" ) )

end

local function ParseStaticProps( data, props )
	local numNames = ReadInt( data, 1 )

	if numNames <= 0 || 4 + numNames * 128 > #data then return end

	local names = {}

	for i = 0, numNames - 1 do
		local raw = data:sub( 5 + i * 128, 4 + ( i + 1 ) * 128 )
		names[ i ] = NormalizePath( ReadCString( raw, 1 ) )

	end

	local pos = 5 + numNames * 128
	pos = pos + 4 + ReadInt( data, pos ) * 2	-- skip leaf indices

	local count = ReadInt( data, pos )
	pos = pos + 4

	if count <= 0 then return end

	local size = math_floor( ( #data - pos + 1 ) / count )

	if size < 36 then return end

	for i = 0, count - 1 do
		local e = pos + i * size
		local lo, hi = data:byte( e + 24, e + 25 )
		local name = names[ lo + hi * 256 ]

		if name then

			props[ name ] = props[ name ] || {}
			props[ name ][ ReadInt( data, e + 32 ) ] = true
		end

	end

end

-- because map props don't want to cooperate
-- we are going to bust bsp's nuts to get it
function BSP.StaticProps( map )
	local props = {}
	local f = file_Open( "maps/" .. map .. ".bsp", "rb", "GAME" )

	if !f then return props end

	-- try to read static props from the BSP, because lua doesn't want to, 
	-- or i can't figure out a better way to get them
	-- there's got to be a better way than this dogshit
	-- but oh well, if it works, it works
	pcall( function()
		
		local header = f:Read( HEADER_SIZE )

		if !header || #header < HEADER_SIZE || header:sub( 1, 4 ) != "VBSP" then return end

		local pos = 9 + LUMP_GAME * 16
		local a, b, c = ReadInt( header, pos ), ReadInt( header, pos + 4 ), ReadInt( header, pos + 8 )
		local ofs, len = a, b

		if a < HEADER_SIZE then ofs, len = b, c end

		if len < 4 then return end

		f:Seek( ofs )

		local numLumps = f:ReadLong() || 0

		for i = 0, math_min( numLumps, 128 ) - 1 do
			
			f:Seek( ofs + 4 + i * 16 )

			local id = f:ReadLong()
			f:Skip( 4 )

			local lumpOfs, lumpLen = f:ReadLong(), f:ReadLong()

			-- check if valid
			if id == SPRP_ID then

				local data = ReadGameLump( f, lumpOfs, lumpLen )

				if data then ParseStaticProps( data, props ) end

				break -- found it!

			end

		end

	end )

	f:Close()

	return props

end

return BSP
