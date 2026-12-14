local S = Terror.Survivor
local Responses = {}
Responses.__index = Responses
S.ResponseSystem = Responses

local ROOT = { response = true, criterion = true, criteria = true, rule = true, enumeration = true, [ "#include" ] = true }
local TYPES = { scene = true, speak = true, sentence = true, response = true, print = true, entityio = true }
local VALUES = { weight = true, predelay = true, delay = true, odds = true, respeakdelay = true, weapondelay = true, soundlevel = true }
local FLAGS = { speakonce = true, noscene = true, stop_on_nonidle = true, displayfirst = true, displaylast = true,
	sequential = true, norepeat = true, permitrepeats = true, nodelay = true, defaultdelay = true }

local function Lower( value ) return string.lower( value ) end

local function Tokens( text )
	-- Valve's terror_player.txt closes some strings with a Windows-1252 curly quote (0x93/0x94); outside UTF-8 sequences
	-- drop it when a real quote follows, otherwise treat it as '"'
	text = ( "\n" .. text ):gsub( "([%z\1-\127])[\147\148]\"", "%1\"" ):gsub( "([%z\1-\127])[\147\148]", "%1\"" ):sub( 2 )
	local out, i, line, length = {}, 1, 1, #text
	while i <= length do
		local c = text:sub( i, i )
		if c == "\n" then
			line, i = line + 1, i + 1
		elseif c:match( "%s" ) then
			i = i + 1
		elseif text:sub( i, i + 1 ) == "//" then
			i = text:find( "\n", i, true ) or length + 1
		elseif text:sub( i, i + 1 ) == "/*" then
			local finish = text:find( "*/", i + 2, true )
			finish = finish and finish + 2 or length + 1
			local _, count = text:sub( i, finish - 1 ):gsub( "\n", "" )
			line, i = line + count, finish
		elseif c == "{" or c == "}" then
			out[ #out + 1 ] = { c, line }
			i = i + 1
		elseif c == "\"" then
			local first, finish = i + 1, i + 1
			while finish <= length do
				if text:sub( finish, finish ) == "\"" and text:sub( finish - 1, finish - 1 ) ~= "\\" then break end
				finish = finish + 1
			end
			out[ #out + 1 ] = { text:sub( first, finish - 1 ):gsub( "\\\"", "\"" ), line }
			i = finish + 1
		else
			local finish = text:find( "[%s{}\"]", i ) or length + 1
			out[ #out + 1 ] = { text:sub( i, finish - 1 ), line }
			i = finish
		end
	end
	return out
end

function Responses.New()
	return setmetatable( { criteria = {}, groups = {}, rules = {}, enums = {}, files = {}, warnings = {},
		byConcept = {}, unpartitioned = {}, ruleStates = {}, groupStates = {}, count = 0 }, Responses )
end

function Responses:Warn( text )
	if self.warnings[ text ] then return end
	self.warnings[ text ] = true
	ErrorNoHalt( "[L4D Survivor responses] " .. text .. "\n" )
end

local function Interval( value, random )
	local a, b = tostring( value or "0" ):match( "^%s*([%d%.%-]+)%s*,%s*([%d%.%-]+)" )
	if a then
		a, b = tonumber( a ), tonumber( b )
		return random and math.Rand( math.min( a, b ), math.max( a, b ) ) or a
	end
	return tonumber( value ) or 0
end
Responses.Interval = Interval

function Responses:Parse( text, filename, read )
	local tokens, pos = Tokens( text ), 1
	local function Peek() return tokens[ pos ] and tokens[ pos ][ 1 ] end
	local function Pop()
		local token = tokens[ pos ]
		pos = pos + 1
		return token and token[ 1 ] or ""
	end
	local function Line()
		local values = {}
		local line = tokens[ pos ] and tokens[ pos ][ 2 ]
		while tokens[ pos ] and tokens[ pos ][ 2 ] == line and Peek() ~= "}" do
			values[ #values + 1 ] = Pop()
		end
		return values
	end
	local function Options( destination, values, start )
		local i = start or 1
		while i <= #values do
			local key = Lower( values[ i ] )
			if VALUES[ key ] then
				destination[ key ] = values[ i + 1 ]
				i = i + 2
			elseif FLAGS[ key ] then
				destination[ key ] = true
				if key == "nodelay" then destination.delay = "0"
				elseif key == "defaultdelay" then destination.delay = "2.8,3.2" end
				i = i + 1
			elseif key == "then" then
				destination.followup = { target = values[ i + 1 ], concept = values[ i + 2 ],
					context = table.concat( values, "", i + 3, #values - 1 ), delay = tonumber( values[ #values ] ) or 0 }
				break
			elseif key == "fire" then
				destination.fire = { target = values[ i + 1 ], input = values[ i + 2 ], delay = tonumber( values[ i + 3 ] ) or 0 }
				i = i + 4
			else
				self:Warn( filename .. ": unknown response option " .. key )
				i = i + 1
			end
		end
	end

	while Peek() do
		local command, name = Lower( Pop() ), Pop()
		if command == "#include" then
			if read then self:Load( name, read ) end
		elseif command == "criterion" or command == "criteria" then
			local criterion = { weight = 1 }
			if Peek() == "{" then
				Pop()
				criterion.children = {}
				while Peek() and Peek() ~= "}" do criterion.children[ #criterion.children + 1 ] = Lower( Pop() ) end
				Pop()
			else
				criterion.key, criterion.value = Lower( Pop() ), Pop()
			end
			local previous = tokens[ pos - 1 ] and tokens[ pos - 1 ][ 2 ]
			while tokens[ pos ] and tokens[ pos ][ 2 ] == previous do
				local flag = Lower( Peek() )
				if flag == "required" then criterion.required = true Pop()
				elseif flag == "weight" then Pop() criterion.weight = tonumber( Pop() ) or 1
				else break end
			end
			-- The SDK retains the first criterion when a DLC includes it again.
			if not self.criteria[ Lower( name ) ] then self.criteria[ Lower( name ) ] = criterion end
		elseif command == "enumeration" then
			if Pop() ~= "{" then self:Warn( filename .. ": expected enumeration block" ) return end
			while Peek() and Peek() ~= "}" do
				local key, value = Pop(), Pop()
				self.enums[ Lower( "[" .. name .. "::" .. key .. "]" ) ] = tonumber( value )
			end
			Pop()
		elseif command == "response" then
			local group = { name = name, entries = {} }
			local block = Peek() == "{"
			if block then Pop() end
			while Peek() and ( block and Peek() ~= "}" or not block and not ROOT[ Lower( Peek() ) ] ) do
				local values = Line()
				local typeIndex
				for i, value in ipairs( values ) do if TYPES[ Lower( value ) ] then typeIndex = i break end end
				if typeIndex then
					local defaults = {}
					for i = 1, typeIndex - 1 do defaults[ i ] = values[ i ] end
					Options( group, defaults )
					local entry = { kind = Lower( values[ typeIndex ] ), value = values[ typeIndex + 1 ], weight = 1 }
					Options( entry, values, typeIndex + 2 )
					group.entries[ #group.entries + 1 ] = entry
				else
					Options( group, values )
				end
			end
			if block then Pop() end
			self.groups[ Lower( name ) ] = group
		elseif command == "rule" then
			if Pop() ~= "{" then self:Warn( filename .. ": expected rule block for " .. name ) return end
			local rule = { name = name, criteria = {}, responses = {} }
			while Peek() and Peek() ~= "}" do
				local values = Line()
				local key = Lower( values[ 1 ] or "" )
				if key == "criteria" or key == "criterion" or key == "response" then
					local into = key == "response" and rule.responses or rule.criteria
					for i = 2, #values do into[ #into + 1 ] = Lower( values[ i ] ) end
				elseif key == "forceweight" then rule.forceweight = tonumber( values[ 2 ] )
				elseif key == "applycontext" then
					rule.context = rule.context and rule.context .. "," .. values[ 2 ] or values[ 2 ]
				elseif key == "applycontexttoworld" then rule.world = true
				elseif key == "matchonce" then rule.matchonce = true
				else self:Warn( filename .. ": unknown rule option " .. key ) end
			end
			Pop()
			self.rules[ Lower( name ) ] = rule
		else
			self:Warn( filename .. ": unexpected root command " .. command )
			Line()
		end
	end
end

function Responses:Load( path, read )
	path = Lower( path:gsub( "\\", "/" ) )
	if not path:match( "^scripts/" ) then path = "scripts/" .. path end
	if path:find( "..", 1, true ) or not path:match( "^scripts/talker/[%w_/%-]+%.txt$" ) then
		self:Warn( "Invalid talker include: " .. path )
		return false
	end
	if self.files[ path ] then return self.files[ path ] == "loaded" end
	self.files[ path ] = "loading"
	local text = read( path )
	if not text then
		self.files[ path ] = "missing"
		self:Warn( "Mounted talker file not found: " .. path )
		return false
	end
	self:Parse( text, path, read )
	self.files[ path ] = "loaded"
	return true
end

function Responses:BuildIndex()
	self.byConcept, self.unpartitioned, self.count = {}, {}, 0
	local function Concepts( name, seen, out )
		if seen[ name ] then return end
		seen[ name ] = true
		local c = self.criteria[ name ]
		if not c then return end
		if c.children then
			for _, child in ipairs( c.children ) do Concepts( child, seen, out ) end
		elseif c.key == "concept" and not c.value:find( "[!<>=]" ) then
			out[ Lower( c.value ) ] = true
		end
	end
	local skipped = 0
	for _, rule in pairs( self.rules ) do
		local concepts, valid = {}, true
		for _, name in ipairs( rule.criteria ) do
			if not self.criteria[ name ] then
				valid = false
				if self.verbose then self:Warn( "Unknown criterion " .. name .. " in " .. rule.name ) end
			else Concepts( name, {}, concepts ) end
		end
		for _, name in ipairs( rule.responses ) do
			if not self.groups[ name ] then
				valid = false
				if self.verbose then self:Warn( "Unknown response " .. name .. " in " .. rule.name ) end
			end
		end
		if not valid then skipped = skipped + 1 end
		if valid then
			self.count = self.count + 1
			if next( concepts ) then
				for concept in pairs( concepts ) do
					self.byConcept[ concept ] = self.byConcept[ concept ] or {}
					table.insert( self.byConcept[ concept ], rule )
				end
			else
				self.unpartitioned[ #self.unpartitioned + 1 ] = rule
			end
		end
	end
	if skipped > 0 and not self.verbose then
		self:Warn( "Skipped " .. skipped .. " talker rules that reference criteria/responses missing from mounted content"
			.. " (set l4d_survivorbot_voice_debug 1 before the map loads to list them)" )
	end
end

function Responses:Matches( actual, match )
	local missing = actual == nil or actual == ""
	actual = missing and "" or tostring( actual )
	local enum = self.enums[ Lower( match ) ]
	if enum then match = tostring( enum ) end
	local number = self.enums[ Lower( actual ) ] or tonumber( actual ) or 0
	if match:find( ",", 1, true ) then
		for condition in match:gmatch( "[^,]+" ) do if not self:Matches( actual, string.Trim( condition ) ) then return false end end
		return true
	end
	local op, value = match:match( "^([<>!=]+)%s*(.*)$" )
	local bound
	if value then bound = self.enums[ Lower( value ) ] or tonumber( value ) end
	if op == "<" then return number < ( bound or 0 )
	elseif op == "<=" then return number <= ( bound or 0 )
	elseif op == ">" then return number > ( bound or 0 )
	elseif op == ">=" then return number >= ( bound or 0 )
	elseif op == "!=" or op == "!" then
		if bound then return number ~= bound end
		return Lower( actual ) ~= Lower( value )
	end
	if op == "=" or op == "==" then return self:Matches( actual, value ) end
	if tonumber( match ) then return not missing and number == tonumber( match ) end
	return Lower( actual ) == Lower( match )
end

function Responses:ScoreCriterion( name, facts, seen )
	if seen[ name ] then return 0, true end
	local c = self.criteria[ name ]
	if not c then return 0, true end
	if c.children then
		seen[ name ] = true
		local total = 0
		for _, child in ipairs( c.children ) do
			local score = self:ScoreCriterion( child, facts, seen )
			total = total + score
		end
		seen[ name ] = nil
		return total * c.weight, c.required and total == 0
	end
	local matched = self:Matches( facts[ c.key ], c.value )
	return matched and c.weight * ( c.key == "concept" and 5 or 1 ) or 0, c.required and not matched
end

function Responses:FindRule( facts )
	local best, score, ties = nil, 0, 0
	local function Consider( rule )
		if rule.matchonce and self.ruleStates[ rule ] then return end
		local total = 0
		for _, name in ipairs( rule.criteria ) do
			local weight, excluded = self:ScoreCriterion( name, facts, {} )
			if excluded then return end
			total = total + weight
		end
		if rule.forceweight and rule.forceweight > 0 and total > 0 then total = rule.forceweight end
		if total > score then
			best, score, ties = rule, total, 1
		elseif total > 0 and total == score then
			ties = ties + 1
			if math.random( ties ) == 1 then best = rule end
		end
	end
	for _, rule in ipairs( self.byConcept[ Lower( tostring( facts.concept or "" ) ) ] or {} ) do Consider( rule ) end
	for _, rule in ipairs( self.unpartitioned ) do Consider( rule ) end
	return best, score
end

function Responses:Choose( name, available, depth, chain )
	depth, chain = depth or 0, chain or {}
	if depth > 16 or chain[ name ] then self:Warn( "Recursive response group: " .. name ) return end
	local group = self.groups[ name ]
	if not group then self:Warn( "Unknown nested response group: " .. name ) return end
	local state = self.groupStates[ group ]
	if not state then state = { used = {}, cursor = 0 } self.groupStates[ group ] = state end
	if state.exhausted then return end
	chain[ name ] = true
	local candidates, total, last = {}, 0, {}
	local function Gather()
		candidates, total, last = {}, 0, {}
		for i, entry in ipairs( group.entries ) do
			if ( not state.used[ i ] or group.permitrepeats )
				and ( entry.kind == "response" or not available or available( entry ) ) then
				local choice = { entry = entry, index = i, weight = tonumber( entry.weight ) or 1 }
				if entry.displayfirst and not group.permitrepeats then candidates = { choice } total = choice.weight return end
				if entry.displaylast and not group.permitrepeats then last[ #last + 1 ] = choice
				else candidates[ #candidates + 1 ] = choice total = total + choice.weight end
			end
		end
		if #candidates == 0 then
			candidates = last
			for _, choice in ipairs( last ) do total = total + choice.weight end
		end
	end
	Gather()
	if #candidates == 0 then
		local allUsed = #group.entries > 0
		for i, entry in ipairs( group.entries ) do
			if not state.used[ i ] and ( entry.kind == "response" or not available or available( entry ) ) then allUsed = false break end
		end
		if allUsed and not group.norepeat then state.used = {} Gather()
		elseif allUsed then state.exhausted = true end
	end
	if #candidates == 0 then chain[ name ] = nil return end
	local selected
	if group.sequential then
		for _, choice in ipairs( candidates ) do if choice.index > state.cursor then selected = choice break end end
		selected = selected or candidates[ 1 ]
	else
		local roll = math.Rand( 0, total )
		for _, choice in ipairs( candidates ) do
			roll = roll - choice.weight
			if roll <= 0 then selected = choice break end
		end
		selected = selected or candidates[ #candidates ]
	end
	local entry, index = selected.entry, selected.index
	local params = {}
	for key, value in pairs( group ) do if key ~= "entries" then params[ key ] = value end end
	for key, value in pairs( entry ) do params[ key ] = value end
	if math.Rand( 0, 100 ) > ( tonumber( params.odds ) or 100 ) then chain[ name ] = nil return end
	state.used[ index ], state.cursor = true, index
	if entry.kind == "response" then
		local nested = self:Choose( Lower( entry.value ), available, depth + 1, chain )
		chain[ name ] = nil
		if nested then
			for key, value in pairs( params ) do if nested[ key ] == nil then nested[ key ] = value end end
		end
		return nested
	end
	chain[ name ] = nil
	return params
end

function Responses:Find( facts, available )
	local rule = self:FindRule( facts )
	if not rule or #rule.responses == 0 then return end
	local response = self:Choose( rule.responses[ math.random( #rule.responses ) ], available )
	if not response then return end
	if rule.matchonce then self.ruleStates[ rule ] = true end
	response.rule, response.context, response.world = rule.name, rule.context, rule.world
	return response
end
