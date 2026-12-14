--------------------------------------------------------------------------------------------------------------
-- Port of game/client/terror/clientmusic.cpp/.h
-- Client Music: one per player (spectators hear the music of the player they observe). It receives the
-- server CMusic commands (sharedmusic "MusicCmd" -> net "TerrorMusicCmd") and the networked meters (nv_m_*),
-- drives the music master and applies the dynamic mix layers. Only the engaged Music makes sound; the
-- others keep their timing so that switching the spectated player picks the music up.
--------------------------------------------------------------------------------------------------------------
Terror = Terror or {}
Terror.Music = Terror.Music or {}
local M = Terror.Music

local Multi = M.MusicMasterMultiTrack
local SURVIVOR_DEATH_SOUND = "Event.SurvivorDeath"

-- world "startmusictype": 0 plays Event.MissionStart_<mission> in the start area, 1 plays Event.CheckPointIntro_<mission>
M.StartMusicType = M.StartMusicType or 0

local Music = {}
Music.__index = Music
M.ClientMusicClass = Music
M.ClientMusic = M.ClientMusic or {}

function Music.New( index )
	local m = setmetatable( { index = index, nv = {} }, Music )
	m:Init()
	m.multi = Multi.New()
	m.engaged = false
	m.multi:SetAllEngagement( false )
	m.multi:SetAllSplitEngagement( false )
	m.deathTrack = M.GetSoundTrackName( SURVIVOR_DEATH_SOUND )
	return m
end

function Music:Init()
	for _, k in ipairs( M.STATE_FIELDS ) do self.nv[ k ] = 0 end
	self.nv.CIDamageDuck = 1
	self.ambientVolumeLast = 0
	self.beenInCheckpoint = false
	self.gameOver = false
	self.oneUpdate = false
	self.currentCheckPointCue = ""
end

function Music:GetOwner() return Entity( self.index ) end

function Music:IsOwnerAlive()
	local p = self:GetOwner()
	if not IsValid( p ) or not p.Alive then return true end
	return p:Alive()
end

function Music:Reset()
	M.MusicMsg( "RESET: %d", self.index )
	self:StopCommand( "all", 1.0, false )
	-- deleting the multitrack destroys its patches, as in the SDK
	self.multi:Destroy()
	self.multi = Multi.New()
	self.multi:SetAllEngagement( false )
	self.multi:SetAllSplitEngagement( false )
	self.engaged = false
	self:Init()
end

function Music:Destroy()
	self.multi:Destroy()
end

function Music:SetEngagement( engage )
	self.engaged = engage
	self.multi:SetAllEngagement( engage )
end

function Music:SetCurrentCheckPointCue()
	local base = M.StartMusicType == 0 and "Event.MissionStart" or "Event.CheckPointIntro"
	self.currentCheckPointCue = base .. "_" .. M.GetMissionSuffix()
	return true
end

function Music:GeneralCommand( command, argOne, argTwo, argThree )
	if M.stristr( command, "Reset" ) then
		self:Reset()
		return
	end
	if M.stristr( command, "GameOver" ) then
		self.gameOver = true
		return
	end
	if M.stristr( command, "PlayInOut" ) then
		if self.index == M.GetLocalOrSpectatedIndex() then
			local snd = M.IsSkyAbove() and argTwo or argOne
			local ent = Entity( argThree or 0 )
			if not IsValid( ent ) then ent = LocalPlayer() end
			if IsValid( ent ) and snd and snd ~= "" then ent:EmitSound( snd ) end
		end
		return
	end
	if M.stristr( command, "PlayerRestored" ) and argOne and argOne ~= "" then
		self:Reset()
	end
end

function Music:StopCommand( sound, fadeTime, track )
	if track then
		if not self.multi:StopTrack( sound, fadeTime ) then
			M.MusicMsg( "StopTrackCommand: %d : %s unable to find track.", self.index, sound )
		end
		return
	end
	if sound == "all" then
		self.multi:StopAll( fadeTime )
		return
	elseif M.stristr( sound, "Checkpoint" ) then
		self.multi:StopClipTrack( self.currentCheckPointCue, 5.0 )
		return
	end

	local cue = M.GetCue( sound )
	if not cue then return end
	local trackName = "main"
	if cue.hasGameData and cue.track and cue.track ~= "" then trackName = cue.track end
	self.multi:Stop( trackName, sound, fadeTime )
end

function Music:PlayCommand( sound, fadeTime, emitIndex, playPos )
	if M.stristr( sound, "Checkpoint" ) then
		if not self:SetCurrentCheckPointCue( sound ) then return end
		sound = self.currentCheckPointCue
	end

	local cue = M.GetCue( sound )
	if not cue then return end

	local trackName, afterDeath, afterMissionEnd = "main", false, false
	if cue.hasGameData then
		afterDeath, afterMissionEnd = cue.afterDeath, cue.afterMissionEnd
		if cue.track and cue.track ~= "" then trackName = cue.track end
	end

	if not self:IsOwnerAlive() and not afterDeath then return end
	if self.gameOver and not afterMissionEnd then return end

	if not self.multi:QueueClipOnTrack( trackName, sound, fadeTime or -1, emitIndex or 0, playPos ) then
		M.MusicMsg( "PlayCommand: %d : %s already queued.", self.index, sound )
	end
end

-- engine->SetMixLayerLevel( layer, 1 - nv ) for the music layers of scripts/soundmixers.txt
function Music:ProcessDynamicMix()
	local nv, layer = self.nv, M.MixLayer
	layer.mobRules = nv.CIDamageMob
	layer.zombat = 1
	layer.zombat2 = nv.zombatMusic2
	layer.zombat3 = nv.zombatMusic3
	layer.witchRage = 1 - 0.5 * ( 1 - nv.witchRage )

	if nv.ambientVolume ~= self.ambientVolumeLast then
		self.multi:SetTrackDynVolume( M.MUSIC_AMBIENT_TRACK, nv.ambientVolume )
	end
	self.ambientVolumeLast = nv.ambientVolume
end

function Music:Update( isCurrent )
	if not self.oneUpdate then
		self.oneUpdate = true
		return
	end

	if isCurrent then self:ProcessDynamicMix() end

	if self.gameOver then self.beenInCheckpoint = false end

	local cp = self.nv.inCheckpoint
	if not self.beenInCheckpoint and cp > 0 then
		self.gameOver = false
		if cp == M.START_CHECKPOINT then
			self:PlayCommand( "Checkpoint_0" )
		elseif cp == M.MID_CHECKPOINT or cp == M.FINALE_CHECKPOINT then
			self:PlayCommand( "Checkpoint_1" )
		elseif cp == M.SURVIVAL then
			self:PlayCommand( "Event.MissionStart_Survival" )
			self:PlayCommand( "Event.LeavingSafety_Survival" )
		end
		self.beenInCheckpoint = true
	end

	self.multi:UpdateAll()
end

function Music:IsPlayingDeathMusic()
	return self.deathTrack ~= nil and self.multi:IsClipPlayingOnTrack( SURVIVOR_DEATH_SOUND, self.deathTrack )
end

--------------------------------------------------------------------------------------------------------------
-- Globals
--------------------------------------------------------------------------------------------------------------
function M.GetClientMusic( index, create )
	local m = M.ClientMusic[ index ]
	if not m and create then
		m = Music.New( index )
		M.ClientMusic[ index ] = m
	end
	return m
end

-- C_TerrorPlayer::GetLocalOrSpectatedTerrorPlayer
function M.GetLocalOrSpectatedIndex()
	local lp = LocalPlayer()
	if not IsValid( lp ) then return 0 end
	if lp.GetObserverTarget then
		local mode = lp.GetObserverMode and lp:GetObserverMode() or 0
		local target = lp:GetObserverTarget()
		if ( mode == OBS_MODE_IN_EYE or mode == OBS_MODE_CHASE ) and IsValid( target ) and target:IsPlayer() then
			return target:EntIndex()
		end
	end
	return lp:EntIndex()
end

-- engine->DSPGetCurrentDASRoomSkyAbove
function M.IsSkyAbove()
	local lp = LocalPlayer()
	if not IsValid( lp ) then return false end
	local pos = lp:EyePos()
	local tr = util.TraceLine( { start = pos, endpos = pos + Vector( 0, 0, 4096 ), mask = MASK_SOLID_BRUSHONLY } )
	return tr.HitSky == true
end

function M.StopAllClientMusic()
	for idx, m in pairs( M.ClientMusic ) do
		m:Destroy()
		M.ClientMusic[ idx ] = nil
	end
end

local wasEnabled = true

-- UpdateMusic
function M.UpdateClientMusic()
	if not M.IsEnabled() then
		if wasEnabled then
			M.StopAllClientMusic()
			wasEnabled = false
		end
		return
	end
	wasEnabled = true
	if next( M.ClientMusic ) == nil then return end

	local lp = LocalPlayer()
	local cur = M.GetLocalOrSpectatedIndex()
	if IsValid( lp ) and not lp:Alive() then
		local own = M.ClientMusic[ lp:EntIndex() ]
		if own and own:IsPlayingDeathMusic() then cur = lp:EntIndex() end
	end

	-- disengage first so only one Music is ever audible
	for idx, m in pairs( M.ClientMusic ) do
		if idx ~= cur and m.engaged then m:SetEngagement( false ) end
	end
	for idx, m in pairs( M.ClientMusic ) do
		local isCurrent = idx == cur
		if isCurrent and not m.engaged then m:SetEngagement( true ) end
		m:Update( isCurrent )
	end
end

hook.Add( "Think", "Terror.Music.Client", M.UpdateClientMusic )

hook.Add( "EntityRemoved", "Terror.Music.Client", function( ent )
	if ent:IsPlayer() then
		local m = M.ClientMusic[ ent:EntIndex() ]
		-- EntityRemoved also fires on a full update, so only drop the Music of players that are gone
		if m then
			timer.Simple( 0, function()
				if not IsValid( Entity( m.index ) ) and M.ClientMusic[ m.index ] == m then
					m:Destroy()
					M.ClientMusic[ m.index ] = nil
				end
			end )
		end
	end
end )

net.Receive( M.NET_CMD, function()
	local cmd = net.ReadUInt( 3 )
	local owner = net.ReadUInt( 16 )
	local sound, fadeTime, emitIndex, playPos = "", -1, 0, nil
	local cmdStr, argOne, argTwo, argThree

	if cmd == M.MUSIC_PLAY or cmd == M.MUSIC_PLAYPOS then
		sound = net.ReadString()
		fadeTime = net.ReadFloat()
		emitIndex = net.ReadInt( 16 )
		if cmd == M.MUSIC_PLAYPOS then playPos = net.ReadVector() end
	elseif cmd == M.MUSIC_STOP or cmd == M.MUSIC_STOPTRACK then
		sound = net.ReadString()
		fadeTime = net.ReadFloat()
	elseif cmd == M.MUSIC_CMD then
		cmdStr = net.ReadString()
		argOne = net.ReadString()
		argTwo = net.ReadString()
		argThree = net.ReadInt( 16 )
	else
		return
	end

	if not M.IsEnabled() then return end
	local m = M.GetClientMusic( owner, true )

	if cmd == M.MUSIC_PLAY then
		m:PlayCommand( sound, fadeTime, emitIndex )
	elseif cmd == M.MUSIC_PLAYPOS then
		m:PlayCommand( sound, fadeTime, emitIndex, playPos )
	elseif cmd == M.MUSIC_STOP then
		m:StopCommand( sound, fadeTime, false )
	elseif cmd == M.MUSIC_STOPTRACK then
		m:StopCommand( sound, fadeTime, true )
	else
		m:GeneralCommand( cmdStr, argOne, argTwo, argThree )
	end
end )

net.Receive( M.NET_STATE, function()
	local owner = net.ReadUInt( 16 )
	local m = M.GetClientMusic( owner, M.IsEnabled() )
	for _, k in ipairs( M.STATE_FIELDS ) do
		local v = net.ReadFloat()
		if m then m.nv[ k ] = v end
	end
end )

local function LocalMusic()
	local lp = LocalPlayer()
	if not IsValid( lp ) then return end
	return M.GetClientMusic( lp:EntIndex(), true )
end

concommand.Add( "music_dynamic_play", function( _, _, args )
	local m = LocalMusic()
	if m and args[ 1 ] then m:PlayCommand( args[ 1 ] ) end
end )

concommand.Add( "music_dynamic_stop_playing", function( _, _, args )
	local m = LocalMusic()
	if m and args[ 1 ] then m:StopCommand( args[ 1 ], -1, false ) end
end )

concommand.Add( "music_print", function()
	local m = M.ClientMusic[ M.GetLocalOrSpectatedIndex() ]
	if m then m.multi:Print() else MsgN( "No music for the local player" ) end
end )
