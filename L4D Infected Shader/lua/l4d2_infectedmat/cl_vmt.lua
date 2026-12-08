



local pairs = pairs
local ipairs = ipairs
local tonumber = tonumber
local type = type

local VMT = {}

---- KV ----
local function Tokenize( text )
	
	local tokens = {}
	local i, n = 1, #text

	while i <= n do
		local c = text:sub( i, i )

		if c:match( "%s" ) then

			i = i + 1

		elseif c == "/" && text:sub( i + 1, i + 1 ) == "/" then

			local e = text:find( "\n", i, true )
			i = e && e + 1 || n + 1

		elseif c == "{" || c == "}" then

			tokens[ #tokens + 1 ] = { c, false }
			i = i + 1

		elseif c == "\"" then

			local e = text:find( "\"", i + 1, true ) || n + 1
			tokens[ #tokens + 1 ] = { text:sub( i + 1, e - 1 ), true }
			i = e + 1

		else

			local s = i

			while i <= n do
				c = text:sub( i, i )

				if c:match( "%s" ) || c == "\"" || c == "{" || c == "}" then break end
				i = i + 1

			end
			tokens[ #tokens + 1 ] = { text:sub( s, i - 1 ), false }
		end

	end

	return tokens

end

local function IsConditional( tok )
	
	return tok && !tok[ 2 ] && tok[ 1 ]:sub( 1, 1 ) == "["

end

local function ParseBlock( tokens, pos )
	
	local block = {}

	while pos <= #tokens do
		local tok = tokens[ pos ]

		if tok[ 1 ] == "}" && !tok[ 2 ] then

			return block, pos + 1
		end

		local key = tok[ 1 ]:lower()
		local nxt = tokens[ pos + 1 ]

		if !nxt then break end

		if nxt[ 1 ] == "{" && !nxt[ 2 ] then

			local sub
			sub, pos = ParseBlock( tokens, pos + 2 )
			block[ key ] = sub

		else

			block[ key ] = nxt[ 1 ]
			pos = pos + 2
		end

		while IsConditional( tokens[ pos ] ) do pos = pos + 1 end

	end

	return block, pos

end

function VMT.Parse( text )
	
	if !text then return nil end

	local tokens = Tokenize( text )

	if #tokens < 2 || tokens[ 2 ][ 1 ] != "{" then return nil end

	local params = ParseBlock( tokens, 3 )

	return tokens[ 1 ][ 1 ]:lower(), params

end

---- Patch materials ----
local function NormalizeVMTPath( path )
	
	
	path = path:lower():gsub( "\\", "/" )

	if !path:find( "^materials/" ) then path = "materials/" .. path end

	if !path:find( "%.vmt$" ) then path = path .. ".vmt" end

	return path

end

function VMT.Resolve( materialPath, readFile, depth )
	
	depth = depth || 0

	if depth > 8 then return nil end

	local shader, params = VMT.Parse( readFile( NormalizeVMTPath( materialPath ) ) )

	if !shader then return nil end

	if shader == "patch" then

		local include = params.include

		if type( include ) != "string" then return nil end

		local baseShader, baseParams = VMT.Resolve( include, readFile, depth + 1 )

		if !baseShader then return nil end

		for _, section in ipairs( { "insert", "replace" } ) do
			
			local kv = params[ section ]

			if type( kv ) == "table" then

				for k, v in pairs( kv ) do baseParams[ k ] = v end
			end

		end

		return baseShader, baseParams
	end

	return shader, params

end

---- Material values ----
function VMT.Number( value, default )
	
	
	return tonumber( value ) || default

end

function VMT.Vector( value, default )
	
	
	if type( value ) != "string" then

		local n = tonumber( value )

		if !n then return default end

		local out = {}

		for i = 1, #default do out[ i ] = n end

		return out
	end

	local scale = value:find( "{", 1, true ) && ( 1 / 255 ) || 1
	local out = {}

	
	
	for num in value:gmatch( "[-%d%.eE]+" ) do
		local n = tonumber( num )

		if n then out[ #out + 1 ] = n * scale end

	end

	if #out == 1 then

		for i = 2, #default do out[ i ] = out[ 1 ] end
	end

	
	
	for i = 1, #default do
		if out[ i ] == nil then out[ i ] = default[ i ] end

	end

	return out

end

function VMT.TexturePath( value )
	
	if type( value ) != "string" || value == "" then return nil end

	return ( value:lower():gsub( "\\", "/" ):gsub( "^materials/", "" ):gsub( "%.vtf$", "" ) )

end

return VMT
