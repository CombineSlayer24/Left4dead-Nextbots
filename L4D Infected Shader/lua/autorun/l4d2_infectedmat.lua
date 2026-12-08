-- autorun files that will load automatically
AddCSLuaFile( "l4d2_infectedmat/sh_util.lua" )
AddCSLuaFile( "l4d2_infectedmat/sh_appearance.lua" )
AddCSLuaFile( "l4d2_infectedmat/sh_wound.lua" )
AddCSLuaFile( "l4d2_infectedmat/cl_vmt.lua" )
AddCSLuaFile( "l4d2_infectedmat/cl_bsp.lua" )
AddCSLuaFile( "l4d2_infectedmat/cl_init.lua" )
AddCSLuaFile( "l4d2_infectedmat/cl_wound.lua" )
AddCSLuaFile( "l4d2_infectedmat/cl_gore.lua" )

include( "l4d2_infectedmat/sh_util.lua" )
include( "l4d2_infectedmat/sh_appearance.lua" )
include( "l4d2_infectedmat/sh_wound.lua" )

if CLIENT then

	include( "l4d2_infectedmat/cl_init.lua" )
	include( "l4d2_infectedmat/cl_wound.lua" )
	
end
