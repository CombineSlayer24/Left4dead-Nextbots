--------------------------------------------------------------------------------------------------------------
-- Port of game/client/terror/clientmusicmaster.cpp/.h
-- MusicMasterClip / MusicMasterTrack / MusicMasterMultiTrack: the per-player music mixer. Each track plays one
-- clip at a time and queues the next one, which waits for its delay and for a tag on another track. Cues
-- can block, duck or stop other tracks.
-- Playback uses CSoundPatch. Clip timing runs on RealTime() because CSoundPatch has no elapsed-time query.
--------------------------------------------------------------------------------------------------------------
Terror = Terror or {}
Terror.Music = Terror.Music or {}
local M = Terror.Music

local cvTagThreshold = CreateClientConVar( "music_master_tag_threshold", "0.0", false, false, "Window of time to begin a queued clip before its target tag" )
local cvDebug = CreateClientConVar( "music_master_debug", "0", false, false, "Print music master activity to the console" )
M.cvVolume = M.cvVolume or CreateClientConVar( "l4d_music_volume", "1", true, false, "Left 4 Dead 2 music volume", 0, 1 )

local STOPPED, PLAYING = 0, 1
M.CLIP_STOPPED, M.CLIP_PLAYING = STOPPED, PLAYING
M.TRACK_NONE, M.TRACK_QUEUED, M.TRACK_MULTI = 0, 1, 2

local function MusicMsg( fmt, ... )
	if cvDebug:GetBool() then MsgN( "[Music] " .. string.format( fmt, ... ) ) end
end
M.MusicMsg = MusicMsg

local function Now() return RealTime() end

-- PSkipSoundChars
local function SkipSoundChars( s )
	return ( string.gsub( s, "^[%*#@%)%(<>%^%$!?&~}]+", "" ) )
end
M.SkipSoundChars = SkipSoundChars

--------------------------------------------------------------------------------------------------------------
-- Mix groups and layers from scripts/soundmixers.txt. The engine applies these by wave path, so the clip
-- volume is scaled here to approximate them.
--------------------------------------------------------------------------------------------------------------
local MIX_GROUPS = {
	{ "music/terror/mobrules", 0.8, "mobRules" },
	{ "music/zombat/danger/", 1.0, "zombat3" },
	{ "music/zombat/slayer/", 0.6, "zombat2" },
	{ "music/zombat/", 0.56, "zombat" },
	{ "music/witch/witchencroacher", 0.7, "witchRage" },
}

M.MixLayer = M.MixLayer or { mobRules = 1, zombat = 1, zombat2 = 1, zombat3 = 1, witchRage = 1 }

local function GetMixGroup( sndFile )
	local lower = string.lower( sndFile )
	for _, g in ipairs( MIX_GROUPS ) do
		if string.find( lower, g[ 1 ], 1, true ) == 1 then return g end
	end
end

--------------------------------------------------------------------------------------------------------------
-- IEngineSound::IsLoopingSound: a wav loops when it has cue points or sampler loops
--------------------------------------------------------------------------------------------------------------
local loopCache = {}

local function ReadLooping( path )
	local f = file.Open( "sound/" .. path, "rb", "GAME" )
	if not f then return false end
	local loops = false
	if f:Read( 4 ) == "RIFF" then
		f:Skip( 4 )
		if f:Read( 4 ) == "WAVE" then
			local size = f:Size()
			while f:Tell() + 8 <= size do
				local id = f:Read( 4 )
				local len = f:ReadULong()
				if not id or not len then break end
				local start = f:Tell()
				if id == "cue " then
					loops = f:ReadULong() > 0
					break
				elseif id == "smpl" then
					f:Skip( 28 )
					loops = f:ReadULong() > 0
					break
				end
				f:Seek( start + len + len % 2 )
			end
		end
	end
	f:Close()
	return loops
end

function M.IsLoopingSound( path )
	local cached = loopCache[ path ]
	if cached ~= nil then return cached end
	local loops = false
	if string.lower( string.GetExtensionFromFilename( path ) or "" ) == "wav" and file and file.Open then
		local ok, res = pcall( ReadLooping, path )
		loops = ok and res or false
	end
	loopCache[ path ] = loops
	return loops
end

--------------------------------------------------------------------------------------------------------------
-- MusicMasterClip
--------------------------------------------------------------------------------------------------------------
local Clip = {}
Clip.__index = Clip
M.MusicMasterClip = Clip

function Clip.New( musicName, multi, fadeInTime, emitIndex, playPos )
	local c = setmetatable( {}, Clip )
	c:Reset()
	if playPos then
		c.emitIndex = 0
		c.playFromPos = true
		c.playPos = playPos
	else
		c.emitIndex = emitIndex or 0
	end
	c.fadeInTime = fadeInTime or -1
	c.multi = multi
	c.name = musicName
	c:SetData( musicName )
	return c
end

function Clip:Reset()
	self.name = ""
	self.autoQueue = ""
	self.duckList = ""
	self.stopList = ""
	self.blockList = ""
	self.tagTrack = ""
	self.startTime = 0
	self.duration = 0
	self.loops = false
	self.endTime = -1
	self.hasStarted = false
	self.volume = 1
	self.duckVolume = 1
	self.dynVolume = 1
	self.targetTime = 0
	self.targetTimeSet = false
	self.state = STOPPED
	self.patch = nil
	self.engageEngine = true
	self.dontDisengage = false
	self.dontEngage = false
	self.engageSplit = false
	self.playSplit = false
	self.playToEnd = false
	self.waitForTag = false
	self.priority = M.LOW
	self.fadeOut = 0
	self.fadeInTime = -1
	self.emitIndex = 0
	self.delayed = false
	self.delayEnd = 0
	self.delayInterval = { 0, 0 }
	self.tagDelayInterval = { 0, 0 }
	self.tagDelayMult = 1
	self.tagIndex = -1
	self.tags = {}
	self.level = 0
	self.sndFile = "common/null.wav"
end

-- SetData + GetDataFromFile
function Clip:SetData( musicName )
	local cue = M.GetCue( musicName )
	if not cue or #cue.waves == 0 then return end

	self.wave = cue.waves[ math.random( #cue.waves ) ]
	self.sndFile = SkipSoundChars( self.wave )
	self.duration = ( SoundDuration and SoundDuration( self.sndFile ) ) or 0
	self.loops = M.IsLoopingSound( self.sndFile )
	self.dryMix = string.find( string.match( self.wave, "^[%*#@%)%(<>%^%$!?&~}]*" ), "#", 1, true ) ~= nil
	self.level = cue.level or 0

	local mix = GetMixGroup( self.sndFile )
	self.mixVolume = mix and mix[ 2 ] or 1
	self.mixLayer = mix and mix[ 3 ]

	for i, t in ipairs( cue.tags ) do self.tags[ i ] = t end

	if cue.hasGameData then
		self.priority = cue.priority
		self.playToEnd = cue.playToEnd
		self.playSplit = cue.playSplit
		self.dontDisengage = cue.dontDisengage
		self.dontEngage = cue.dontEngage
		self.fadeOut = cue.fadeOut
		self.delayInterval = cue.delayInterval
		self.tagDelayInterval = cue.tagDelayInterval
		self.tagIndex = cue.tagIndex
		self.tagDelayMult = cue.tagDelayMult
		if cue.tagTrack then
			self.waitForTag = true
			self.tagTrack = cue.tagTrack
		end
		self.autoQueue = cue.autoQueue
		self.duckList = cue.duckList
		self.stopList = cue.stopList
		self.blockList = cue.blockList
		if cue.divTags then self:SetTagListFromDenom( cue.divTags ) end
	end

	local v = cue.volume
	if istable( v ) then v = v[ 1 ] + math.random() * ( v[ 2 ] - v[ 1 ] ) end
	self.volume = v or 1

	MusicMsg( "set data: %s, %f, loop %s", musicName, self.duration, tostring( self.loops ) )
end

function Clip:SetTagListFromDenom( denom )
	if not denom or denom <= 0 then return end
	local slice = self.duration / denom
	for i = 1, math.floor( denom ) do
		self.tags[ #self.tags + 1 ] = i * slice
	end
end

function Clip:SetPatch()
	if self.patch or not CreateSound then return end
	local lp = LocalPlayer and LocalPlayer()
	if not IsValid( lp ) then return end
	local ent, level = lp, 0
	-- positional cues (e.g. the death "hit" stinger) emit from their entity when it exists on this client
	if self.level > 0 and self.emitIndex > 0 and not self.playFromPos then
		local e = Entity( self.emitIndex )
		if IsValid( e ) and e ~= lp then ent, level = e, self.level end
	end
	local patch = CreateSound( ent, self.wave )
	if not patch then return end
	if patch.SetSoundLevel then patch:SetSoundLevel( level ) end
	self.patch = patch
end

function Clip:DeletePatch()
	if not self.patch then return end
	self.patch:Stop()
	self.patch = nil
end
Clip.Destroy = Clip.DeletePatch

function Clip:SetDynVolume( v ) self.dynVolume = v end

function Clip:CalculateVolume()
	local v = self.volume * self.duckVolume * self.dynVolume * self.mixVolume * M.cvVolume:GetFloat()
	if self.mixLayer then v = v * ( M.MixLayer[ self.mixLayer ] or 1 ) end
	-- '#' (DRYMIX) waves already get snd_musicvolume from the engine
	if not self.dryMix then
		local mv = GetConVar( "snd_musicvolume" )
		if mv then v = v * mv:GetFloat() end
	end
	return math.Clamp( v, 0, 1 )
end

function Clip:UpdateVolume()
	if not self.patch or not self:EngineIsEngaged() then return end
	local v = self:CalculateVolume()
	if v ~= self.lastVolume and self.state == PLAYING then
		self.patch:ChangeVolume( v, 0 )
		self.lastVolume = v
	end
end

function Clip:IsNullWave() return self.sndFile == "common/null.wav" end

function Clip:EngineIsEngaged() return self.engageEngine or ( self.engageSplit and self.playSplit ) end

function Clip:IsAtTargetTime( targetTime )
	return self:GetElapsedGlobal() >= targetTime - cvTagThreshold:GetFloat()
end

function Clip:GetElapsed() return Now() - self.startTime end
function Clip:GetElapsedGlobal() return self.startTime + self:GetElapsed() end
function Clip:GetRemaining() return self.duration - self:GetElapsed() end
function Clip:HasElapsed() return self:GetElapsed() > self.duration end
function Clip:Loops() return self.loops end

function Clip:SetStartAndEndTimes()
	if self.hasStarted then return end
	self.startTime = Now()
	self.endTime = self.loops and -1 or self.startTime + self.duration
	self.hasStarted = true
end

function Clip:StartPatch()
	self:SetPatch()
	if not self.patch then return end
	local v = self:CalculateVolume()
	self.patch:PlayEx( v, 100 )
	self.lastVolume = v
end

function Clip:Play()
	self.state = PLAYING
	self:SetStartAndEndTimes()
	self.multi:DoStopTrackList( self.stopList )
	if self:EngineIsEngaged() then self:StartPatch() end
end

-- returns true while the clip still needs to fade or play out
function Clip:Stop( fadeOutTime, forceStop )
	fadeOutTime = fadeOutTime or -1
	MusicMsg( "Stop: %s : %f : %f", self.name, fadeOutTime, self.duration )
	self.state = STOPPED

	local now = self:GetElapsedGlobal()
	local fadeOut = fadeOutTime >= 0 and fadeOutTime or self.fadeOut

	if self.playToEnd and not forceStop and not self.loops and fadeOutTime < 0 then return true end

	if fadeOut > 0 and not forceStop then
		if not self.loops then
			local remaining = self:GetRemaining()
			if remaining < fadeOut then fadeOut = remaining end
		end
		if self.patch and self:EngineIsEngaged() then
			if fadeOut > 0 then self.patch:FadeOut( fadeOut ) else self.patch:Stop() end
		end
		self.endTime = now + fadeOut
		return true
	end

	self.endTime = now
	return false
end

function Clip:GetCurrentTimeInClip()
	local elapsed = self:GetElapsed()
	if elapsed <= self.duration or self.duration <= 0 then return elapsed end
	return math.fmod( elapsed, self.duration )
end

function Clip:GetClipStartTimeInTrack()
	local elapsed = self:GetElapsed()
	if elapsed <= self.duration or self.duration <= 0 then return 0 end
	return self.duration * math.floor( elapsed / self.duration )
end

function Clip:GetClipStartTimeInGlobal()
	return self.startTime + self:GetClipStartTimeInTrack()
end

local function TagAt( tags, duration, i )
	local n = #tags
	if i >= n then
		return tags[ i % n + 1 ] + math.floor( i / n ) * duration
	end
	return tags[ i + 1 ]
end

function Clip:GetNearestTag( offset, tagDelay )
	local tags = self.tags
	if #tags < 1 then return self.duration * ( tagDelay + 1 ) end

	local clipTime = self:GetCurrentTimeInClip() + offset
	local closest, closestDelta = 0, -1
	for i = 1, #tags do
		if clipTime < tags[ i ] then
			local delta = tags[ i ] - clipTime
			if closestDelta < 0 or delta < closestDelta then
				closestDelta = delta
				closest = i - 1
			end
		end
	end

	if tagDelay > 0 then return TagAt( tags, self.duration, closest + tagDelay ) end
	return tags[ closest + 1 ]
end

function Clip:GetNextTargetTime( offset, tagDelay, tagIndex )
	if not self.hasStarted then return -1 end
	local nextTag
	if tagIndex and tagIndex >= 0 then
		if #self.tags == 0 then
			nextTag = self.duration
		else
			nextTag = self.tags[ math.min( tagIndex, #self.tags - 1 ) + 1 ]
		end
	else
		nextTag = self:GetNearestTag( offset, tagDelay )
	end
	local globalClipStart = self:GetClipStartTimeInGlobal()
	if nextTag < self:GetCurrentTimeInClip() then globalClipStart = globalClipStart + self.duration end
	return globalClipStart + nextTag
end

function Clip:IsFinished()
	if self.endTime < 0 or not self.hasStarted then return false end
	if self.patch and self:EngineIsEngaged() and self.state == PLAYING and not self.patch:IsPlaying() then return true end
	return self.endTime <= self:GetElapsedGlobal()
end

--------------------------------------------------------------------------------------------------------------
-- MusicMasterTrack
--------------------------------------------------------------------------------------------------------------
local Track = {}
Track.__index = Track
M.MusicMasterTrack = Track

function Track.New( name, multi )
	return setmetatable( {
		name = name,
		multi = multi,
		activeClip = nil,
		queue = {},
		deleteQue = {},
		engageEngine = multi.engageEngine,
		engageSplit = multi.engageSplit,
		trackType = M.TRACK_NONE,
		dynVolume = 1,
	}, Track )
end

function Track:ResetActiveClip()
	if self.activeClip then self.activeClip:Destroy() end
	self.activeClip = nil
end

function Track:ResetQueued()
	for _, c in ipairs( self.queue ) do c:Destroy() end
	self.queue = {}
end

function Track:DeleteDeleteQueue()
	for _, c in ipairs( self.deleteQue ) do c:Destroy() end
	self.deleteQue = {}
end

function Track:Destroy()
	self:ResetActiveClip()
	self:ResetQueued()
	self:DeleteDeleteQueue()
end

function Track:DeleteFinished()
	if self:ActiveClipFinished() then self:ResetActiveClip() end
	for i = #self.deleteQue, 1, -1 do
		local c = self.deleteQue[ i ]
		if c:IsFinished() then
			c:Destroy()
			table.remove( self.deleteQue, i )
		end
	end
end

function Track:SetEngagement( engage )
	if self.engageEngine ~= engage then
		local c = self.activeClip
		if engage then
			MusicMsg( "Engaging Track: %s", self.name )
			if c and not c.engageEngine then
				c.engageEngine = true
				-- CSoundPatch cannot seek, so the clip restarts and its timing is rebased like the SDK does
				if c.state == PLAYING then
					c.hasStarted = false
					c:SetStartAndEndTimes()
					c:StartPatch()
				end
			end
		else
			MusicMsg( "DisEngaging Track: %s", self.name )
			if c then
				if c.patch and c.engageEngine and not c.dontDisengage then c:DeletePatch() end
				c.engageEngine = false
			end
		end
		for _, q in ipairs( self.queue ) do q.engageEngine = engage end
	end
	self.engageEngine = engage
end

function Track:SetSplitEngagement( engage )
	if self.engageSplit ~= engage then
		local c = self.activeClip
		if c then c.engageSplit = engage end
		for _, q in ipairs( self.queue ) do q.engageSplit = engage end
	end
	self.engageSplit = engage
end

function Track:StopActiveClip( fadeOutTime, forceStop )
	local c = self.activeClip
	if not c then return end
	c.engageEngine = self.engageEngine
	c.engageSplit = self.engageSplit
	if c.state ~= STOPPED and not forceStop then
		if not c:Stop( fadeOutTime or -1, forceStop ) then
			self:ResetActiveClip()
		else
			self.deleteQue[ #self.deleteQue + 1 ] = c
			self.activeClip = nil
		end
	end
end

function Track:StopTrack( fadeOutTime, forceStop )
	self:StopActiveClip( fadeOutTime, forceStop )
	self:ResetQueued()
end

function Track:ActiveClipFinished()
	if not self.activeClip then return true end
	return self.activeClip:IsFinished()
end

function Track:NumClipsQueued() return #self.queue end
function Track:ClipsQueued() return #self.queue > 0 end

function Track:GetClipQueIndex( name )
	for i, c in ipairs( self.queue ) do
		if c.name == name then return i end
	end
end

function Track:IsClipQueued( name ) return self:GetClipQueIndex( name ) ~= nil end
function Track:IsClipPlaying( name ) return self.activeClip ~= nil and self.activeClip.name == name end
function Track:HasClip( name ) return self:IsClipQueued( name ) or self:IsClipPlaying( name ) end

function Track:SetDynVolume( v )
	self.dynVolume = v
	if self.activeClip then self.activeClip:SetDynVolume( v ) end
end

function Track:GetElapsedGlobal()
	return self.activeClip and self.activeClip:GetElapsedGlobal() or -1
end

function Track:GetNextTargetTime( offset, tagDelay, tagIndex )
	return self.activeClip and self.activeClip:GetNextTargetTime( offset, tagDelay, tagIndex ) or -1
end

function Track:IsAtTargetTime( t )
	if self.activeClip then return self.activeClip:IsAtTargetTime( t ) end
	return true
end

function Track:QueueClipObject( clip )
	if clip:IsNullWave() then return false end
	clip.engageEngine = self.engageEngine
	clip.engageSplit = self.engageSplit
	-- lower priority clips are refused unless they wait for a tag
	if self.activeClip and self.activeClip.priority > clip.priority and not clip.waitForTag then return false end
	self.queue[ #self.queue + 1 ] = clip
	self:Update()
	return true
end

function Track:QueueClip( name, fadeInTime, emitIndex, playPos )
	local clip = Clip.New( name, self.multi, fadeInTime, emitIndex, playPos )
	if not self:QueueClipObject( clip ) then clip:Destroy() end
end

function Track:RemoveClipFromQueue( name )
	local i = self:GetClipQueIndex( name )
	if not i then return end
	self.queue[ i ]:Destroy()
	table.remove( self.queue, i )
end

function Track:PlayQueuedAsMaster()
	if not self:ClipsQueued() then return end

	local oldEmitIndex, oldPos = 0, nil
	local old = self.activeClip
	if old then
		oldEmitIndex = old.emitIndex
		oldPos = old.playPos
		old.engageEngine = self.engageEngine
		old.engageSplit = self.engageSplit
		self:StopActiveClip()
		-- a clip that never played stays active in the SDK and leaks; drop it here
		if self.activeClip == old then self:ResetActiveClip() end
	end

	local c = table.remove( self.queue, 1 )
	self.activeClip = c
	c.engageEngine = self.engageEngine
	c.engageSplit = self.engageSplit
	c.dynVolume = self.dynVolume
	c:Play()

	if c.autoQueue ~= "" then
		if oldEmitIndex > 0 then
			self.multi:QueueClip( c.autoQueue, -1, oldEmitIndex, nil )
		else
			self.multi:QueueClip( c.autoQueue, -1, oldEmitIndex, oldPos )
		end
		MusicMsg( "MusicMasterClip: Queued m_autoQueue %s", c.autoQueue )
	end
end

function Track:PlayQueuedIfAtTag()
	if not self:ClipsQueued() then return end
	local q = self.queue[ 1 ]

	local delayTime = M.RandomInterval( q.delayInterval )
	if q.delayed and Now() < q.delayEnd then
		return
	elseif delayTime > 0 and not q.delayed then
		MusicMsg( "DelayTime: %f", delayTime )
		q.delayEnd = Now() + delayTime
		q.delayed = true
		return
	end

	if q.tagTrack ~= "" then
		if not q.targetTimeSet then
			local tagDelay = math.floor( M.RandomInterval( q.tagDelayInterval ) ) * q.tagDelayMult
			local t = self.multi:GetNextTargetTime( q.tagTrack, 0, tagDelay, q.tagIndex )
			if t < 0 then return end
			q.targetTime = t
			q.targetTimeSet = true
			MusicMsg( "TargetTime: %f", t )
		end
		if not self.multi:IsAtTargetTime( q.tagTrack, q.targetTime ) then return end
	end

	self:PlayQueuedAsMaster()
end

function Track:Update()
	self:DeleteFinished()
	if self.activeClip then
		self.activeClip:SetStartAndEndTimes()
		self.activeClip:UpdateVolume()
	end
	if self:ClipsQueued() then self:PlayQueuedIfAtTag() end
end

function Track:GetBlockListStatus( trackName )
	local c = self.activeClip
	if not c then return false end
	return c.blockList == "all" or M.stristr( c.blockList, trackName )
end

function Track:GetStopListStatus( stopList )
	return self.activeClip ~= nil and M.stristr( stopList, self.name )
end

function Track:GetDuckListStatus( trackName )
	local c = self.activeClip
	if not c then return false end
	return c.duckList == "all" or M.stristr( c.duckList, trackName )
end

--------------------------------------------------------------------------------------------------------------
-- MusicMasterMultiTrack
--------------------------------------------------------------------------------------------------------------
local Multi = {}
Multi.__index = Multi
M.MusicMasterMultiTrack = Multi

function Multi.New()
	return setmetatable( { tracks = {}, order = {}, engageEngine = true, engageSplit = false }, Multi )
end

-- returns the cue's track name and track type, or nil when the cue doesn't exist
function M.GetSoundTrackName( soundName )
	local cue = M.GetCue( soundName )
	if not cue then return nil end
	local track, trackType = "", M.TRACK_NONE
	if cue.hasGameData then
		track = cue.gameData.musictrack or "default"
		trackType = M.stristr( cue.gameData.musictracktype or "QUEUED", "MULTI" ) and M.TRACK_MULTI or M.TRACK_QUEUED
	end
	return track, trackType
end
Multi.GetSoundTrackName = function( _, s ) return M.GetSoundTrackName( s ) end

function Multi:AddTrack( name )
	local t = Track.New( name, self )
	self.tracks[ name ] = t
	self.order[ #self.order + 1 ] = t
	MusicMsg( "ADDED TRACK: %s", name )
	return t
end

function Multi:GetTrack( name ) return self.tracks[ name ] or self:AddTrack( name ) end
function Multi:FindTrack( name ) return self.tracks[ name ] end

function Multi:IsAtTargetTime( trackName, t )
	local tr = self.tracks[ trackName ]
	if tr then return tr:IsAtTargetTime( t ) end
	return true
end

function Multi:GetNextTargetTime( trackName, offset, tagDelay, tagIndex )
	local tr = self.tracks[ trackName ]
	return tr and tr:GetNextTargetTime( offset, tagDelay, tagIndex ) or -1
end

function Multi:GetElapsedGlobal( trackName )
	local tr = self.tracks[ trackName ]
	return tr and tr:GetElapsedGlobal() or -1
end

function Multi:GetCurrentClipTime( trackName )
	local tr = self.tracks[ trackName ]
	if tr and tr.activeClip then return tr.activeClip:GetCurrentTimeInClip() end
	return 0
end

function Multi:ResetAllActiveClips() for _, t in ipairs( self.order ) do t:ResetActiveClip() end end
function Multi:ResetAllQueued() for _, t in ipairs( self.order ) do t:ResetQueued() end end
function Multi:Destroy() for _, t in ipairs( self.order ) do t:Destroy() end end

function Multi:GetDuckListStatus( trackName )
	for _, t in ipairs( self.order ) do
		if t:GetDuckListStatus( trackName ) then return true end
	end
	return false
end

function Multi:DoStopTrackList( stopList )
	if not stopList or stopList == "" then return end
	local all = stopList == "all"
	for _, t in ipairs( self.order ) do
		if all or t:GetStopListStatus( stopList ) then t:StopTrack() end
	end
end

function Multi:GetBlockListStatus( trackName )
	for _, t in ipairs( self.order ) do
		if t:GetBlockListStatus( trackName ) then return true end
	end
	return false
end

function Multi:UpdateDuckListStatus()
	for _, t in ipairs( self.order ) do
		local c = t.activeClip
		-- a clip ducking "all" is never ducked itself; ducking stops at .05 so sample buffers don't halt
		if c and c.duckList ~= "all" then
			c.duckVolume = self:GetDuckListStatus( t.name ) and 0.05 or 1.0
		end
	end
end

function Multi:SetAllEngagement( engage )
	self.engageEngine = engage
	for _, t in ipairs( self.order ) do t:SetEngagement( engage ) end
end

function Multi:SetAllSplitEngagement( engage )
	self.engageSplit = engage
	for _, t in ipairs( self.order ) do t:SetSplitEngagement( engage ) end
end

function Multi:UpdateAll()
	self:UpdateDuckListStatus()
	-- tracks may be added while updating (autoqueue), so iterate by index
	local order = self.order
	for i = 1, #order do order[ i ]:Update() end
end

function Multi:StopAll( fadeOutTime, forceStop )
	for _, t in ipairs( self.order ) do t:StopTrack( fadeOutTime, forceStop ) end
end

function Multi:Stop( trackName, soundName, fadeOutTime, forceStop )
	local tr = self.tracks[ trackName ]
	if not tr then return false end
	if tr:IsClipPlaying( soundName ) then
		tr:StopActiveClip( fadeOutTime, forceStop )
		return true
	elseif tr:IsClipQueued( soundName ) then
		tr:RemoveClipFromQueue( soundName )
		return true
	end
	return false
end

function Multi:StopTrack( trackName, fadeOutTime, forceStop )
	local tr = self.tracks[ trackName ]
	if not tr then return false end
	tr:StopTrack( fadeOutTime, forceStop )
	return true
end

function Multi:StopClipTrack( soundName, fadeOutTime, forceStop )
	local track = M.GetSoundTrackName( soundName )
	if not track then return false end
	return self:StopTrack( track, fadeOutTime, forceStop )
end

function Multi:SetTrackDynVolume( trackName, v )
	local tr = self.tracks[ trackName ]
	if tr then tr:SetDynVolume( v ) end
end

function Multi:SetClipTrackDynVolume( soundName, v )
	local track = M.GetSoundTrackName( soundName )
	if track then self:SetTrackDynVolume( track, v ) end
end

function Multi:IsClipPlaying( soundName )
	local track = M.GetSoundTrackName( soundName )
	if not track then return false end
	local tr = self.tracks[ track ]
	return tr ~= nil and tr:IsClipPlaying( soundName )
end

function Multi:IsClipPlayingOnTrack( clipName, trackName )
	local tr = self.tracks[ trackName ]
	return tr ~= nil and tr:IsClipPlaying( clipName )
end

function Multi:QueueClipOnTrack( trackName, soundName, fadeInTime, emitIndex, playPos )
	local tr = self:GetTrack( trackName )
	if self:GetBlockListStatus( trackName ) then
		MusicMsg( "BLOCKED: %s", trackName )
		return false
	end
	if not tr:HasClip( soundName ) then
		tr:QueueClip( soundName, fadeInTime, emitIndex, playPos )
		return true
	end
	return false
end

function Multi:QueueClip( soundName, fadeInTime, emitIndex, playPos )
	local track, trackType = M.GetSoundTrackName( soundName )
	if not track then return false end
	local tr = self:GetTrack( track )
	if self:GetBlockListStatus( track ) then
		MusicMsg( "BLOCKED: %s", track )
		return false
	end
	if tr.trackType == M.TRACK_NONE then tr.trackType = trackType end
	if not tr:HasClip( soundName ) then
		tr:QueueClip( soundName, fadeInTime, emitIndex, playPos )
		return true
	end
	return false
end

function Multi:Print()
	MsgN( "MusicMasterMultiTrack:" )
	for _, t in ipairs( self.order ) do
		local c = t.activeClip
		MsgN( string.format( "  track %s: %s%s", t.name, c and c.name or "-", c and string.format( " (%s, %.1f/%.1fs, vol %.2f, duck %.2f)", c.sndFile, c:GetElapsed(), c.duration, c:CalculateVolume(), c.duckVolume ) or "" ) )
		for _, q in ipairs( t.queue ) do MsgN( "    queued: " .. q.name ) end
		for _, d in ipairs( t.deleteQue ) do MsgN( "    fading: " .. d.name ) end
	end
end
