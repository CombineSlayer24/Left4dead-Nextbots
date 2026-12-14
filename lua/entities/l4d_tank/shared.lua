-- Tank NextBot entity (shared). The authentic Tank is a FakeClient player (z_spawn tank, terror/tank/tankbot.lua);
-- this NPC runs the same brain (terror/tank/tankbrain.lua) and abilities for singleplayer and the spawn menu.

ENT.Base = "base_nextbot"
ENT.Type = "nextbot"
ENT.PrintName = "Tank"
ENT.Category = "Left 4 Dead"
ENT.Author = "Valve (port)"
ENT.Spawnable = false
ENT.AdminOnly = false
ENT.AutomaticFrameAdvance = false

list.Set( "NPC", "l4d_tank", {
	Name = "Tank",
	Class = "l4d_tank",
	Category = "Left 4 Dead",
} )
