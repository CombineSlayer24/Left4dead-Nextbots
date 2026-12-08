-- Shared helpers used across the addon's files

L4D2InfectedMat = L4D2InfectedMat || {}

local Util = {}

local MAX_INT = 2147483648

-- Little endian signed 32 bit int at a 1 based position in a binary string
function Util.ReadInt( data, pos )
	local a, b, c, d = data:byte( pos, pos + 3 )
	local n = a + b * 256 + c * 65536 + d * 16777216

	return n >= MAX_INT && n - 2 * MAX_INT || n

end

-- Null terminated string starting at pos
function Util.ReadCString( data, pos )
	local e = data:find( "\0", pos, true )

	return data:sub( pos, ( e || #data + 1 ) - 1 )

end

-- Lowercase, forward slashes, no doubled or leading slashes
function Util.NormalizePath( path )

	return ( path:lower():gsub( "\\", "/" ):gsub( "/+", "/" ):gsub( "^/", "" ) )

end

L4D2InfectedMat.Util = Util

return Util
