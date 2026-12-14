Terror.Survivor = Terror.Survivor or {}
local S = Terror.Survivor

-- terror_gamemovement: survivor run (default) / walk (IN_SPEED) / crouch top speeds
S.RUN_SPEED, S.WALK_SPEED, S.CROUCH_SPEED = 220, 85, 75

S.Characters = {
	{ name = "Nick",     who = "Gambler",  model = "gambler",   arms = "gambler_new",  cast = 2 },
	{ name = "Rochelle", who = "Producer", model = "producer",  arms = "producer_new", cast = 2 },
	{ name = "Coach",    who = "Coach",    model = "coach",     arms = "coach_new",    cast = 2 },
	{ name = "Ellis",    who = "Mechanic", model = "mechanic",  arms = "mechanic_new", cast = 2 },
	{ name = "Bill",     who = "NamVet",   model = "namvet",    arms = "bill",         cast = 1 },
	{ name = "Zoey",     who = "TeenGirl", model = "teenangst", arms = "zoey",         cast = 1 },
	{ name = "Francis",  who = "Biker",    model = "biker",     arms = "francis",      cast = 1 },
	{ name = "Louis",    who = "Manager",  model = "manager",   arms = "louis",        cast = 1 },
}

local models = {}
for _, character in ipairs( S.Characters ) do
	character.model = "models/survivors/survivor_" .. character.model .. ".mdl"
	character.arms = "models/weapons/arms/v_arms_" .. character.arms .. ".mdl"
	models[ character.model ] = character
end

function S.GetModelCharacter( ply )
	return models[ string.lower( ply:GetModel() or "" ) ]
end

function S.UsesAnimations( ply )
	return S.GetModelCharacter( ply ) ~= nil and not ply:GetNW2Bool( "TerrorTank", false )
end
