-- Common Infected NextBot entity (shared)
-- Game logic lives in lua/terror/zombiebot/infected/*.lua (SDK layout); this file is GMod plumbing.

ENT.Base = "base_nextbot"
ENT.Type = "nextbot"
ENT.PrintName = "Common Infected"
ENT.Category = "Left 4 Dead"
ENT.Author = "Valve (port)"
ENT.Spawnable = false
ENT.AdminOnly = false
ENT.AutomaticFrameAdvance = false

list.Set( "NPC", "infected", {
	Name = "Common Infected",
	Class = "infected",
	Category = "Left 4 Dead",
} )
