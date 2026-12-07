-- Lambda-style pool editor; Lambda Players itself is optional.

local IsValid = IsValid
local ipairs = ipairs
local pairs = pairs
local table_Count = table.Count
local vgui_Create = vgui.Create
local Models = Terror.InfectedModels
local frame, poolList, catalogList, status, saveButton, automaticButton
local revision, loaded, pending = 0, false, false
local catalog = {}

local function Notify( message, error )
	notification.AddLegacy( message, error and NOTIFY_ERROR or NOTIFY_GENERIC, 5 )
	if error then surface.PlaySound( "buttons/button10.wav" ) end

end

local function PoolRows()
	local rows = {}
	for _, line in pairs( poolList:GetLines() ) do
		rows[ #rows + 1 ] = { model = line.model, weight = line.weight }
	end

	return rows

end

local function UpdateChances()
	local eligible, total = Models.BuildChoices( PoolRows() )
	local chances = {}
	for _, row in ipairs( eligible ) do chances[ row.model ] = row.weight / total * 100 end

	for _, line in pairs( poolList:GetLines() ) do
		line:SetColumnText( 3, string.format( "%.1f%%", chances[ line.model ] or 0 ) )
	end

end

local function AddPoolRow( model, weight )
	for _, line in pairs( poolList:GetLines() ) do
		if line.model == model then poolList:SelectItem( line ) return end

	end

	if table_Count( poolList:GetLines() ) >= Models.MaxPoolSize then Notify( "The pool is limited to " .. Models.MaxPoolSize .. " models.", true ) return end

	local line = poolList:AddLine( model, weight, "" )
	line.model, line.weight = model, weight
	UpdateChances()
	poolList:SelectItem( line )

end

local function RequestPool( rescan )
	if pending then return end

	pending = true
	saveButton:SetEnabled( false )
	automaticButton:SetEnabled( false )
	net.Start( "l4d_infected_modelpool_request" )
	net.WriteBool( rescan )
	net.SendToServer()

end

local function SavePool( automatic )
	if not IsValid( frame ) or not loaded or pending then return end

	local rows = automatic and {} or PoolRows()
	local eligible = Models.BuildChoices( rows )
	if not automatic and #eligible == 0 then Notify( "Enable at least one model.", true ) return end

	pending = true
	saveButton:SetEnabled( false )
	automaticButton:SetEnabled( false )
	net.Start( "l4d_infected_modelpool_save" )
	net.WriteUInt( revision, 32 )
	net.WriteBool( automatic )
	net.WriteUInt( #rows, 8 )
	for _, row in ipairs( rows ) do
		net.WriteString( row.model )
		net.WriteUInt( row.weight, 7 )
	end
	net.SendToServer()

end

function Terror.OpenInfectedModelPanel()
	if not LocalPlayer():IsAdmin() then Notify( "Only admins can edit the server's infected model pool.", true ) return end
	if IsValid( frame ) then frame:MakePopup() return end

	loaded, pending = false, false
	frame = vgui_Create( "DFrame" )
	frame:SetSize( math.min( 1000, ScrW() - 40 ), math.min( 700, ScrH() - 40 ) )
	frame:SetTitle( "Common Infected - Model Pool" )
	frame:SetSizable( true )
	frame:SetMinWidth( 700 )
	frame:SetMinHeight( 500 )
	frame:Center()
	frame:MakePopup()

	local help = vgui_Create( "DLabel", frame )
	help:Dock( TOP )
	help:SetTall( 44 )
	help:SetText( "Double-click a discovered model to add it. Right-click a pool row to remove it.\n0 disables a model. Any 100s exclude lower weights; otherwise chances are relative weights." )

	status = vgui_Create( "DLabel", frame )
	status:Dock( BOTTOM )
	status:SetTall( 26 )
	status:SetText( "Loading the server pool..." )

	local buttons = vgui_Create( "DPanel", frame )
	buttons:Dock( BOTTOM )
	buttons:SetTall( 32 )
	saveButton = vgui_Create( "DButton", buttons )
	saveButton:Dock( RIGHT )
	saveButton:SetWide( 150 )
	saveButton:SetText( "Save Server Pool" )
	saveButton.DoClick = function() SavePool( false ) end

	automaticButton = vgui_Create( "DButton", buttons )
	automaticButton:Dock( RIGHT )
	automaticButton:SetWide( 160 )
	automaticButton:SetText( "Use Automatic Models" )
	automaticButton.DoClick = function()
		Derma_Query( "Replace the saved pool with automatic model selection?", "Common Infected",
			"Use Automatic", function() SavePool( true ) end, "Cancel" )
	end

	local reload = vgui_Create( "DButton", buttons )
	reload:Dock( LEFT )
	reload:SetWide( 130 )
	reload:SetText( "Reload Server Pool" )
	reload.DoClick = function()
		Derma_Query( "Discard unsaved edits and reload the server pool?", "Common Infected",
			"Reload", function() if IsValid( frame ) then RequestPool( false ) end end, "Cancel" )
	end

	local rescan = vgui_Create( "DButton", buttons )
	rescan:Dock( LEFT )
	rescan:SetWide( 150 )
	rescan:SetText( "Rescan Installed Models" )
	rescan.DoClick = function()
		Derma_Query( "Rescan models and reload the server pool? Unsaved edits will be discarded.", "Common Infected",
			"Rescan", function() if IsValid( frame ) then RequestPool( true ) end end, "Cancel" )
	end

	local left = vgui_Create( "DPanel", frame )
	left:Dock( LEFT )
	left:SetWide( math.floor( frame:GetWide() * 0.48 ) )
	local search = vgui_Create( "DTextEntry", left )
	search:Dock( TOP )
	search:SetTall( 26 )
	search:SetPlaceholderText( "Search animation-compatible models..." )

	catalogList = vgui_Create( "DListView", left )
	catalogList:Dock( FILL )
	catalogList:SetMultiSelect( false )
	catalogList:AddColumn( "Discovered Models" )
	catalogList.DoDoubleClick = function( _, _, line ) AddPoolRow( line:GetColumnText( 1 ), 33 ) end

	local right = vgui_Create( "DPanel", frame )
	right:Dock( FILL )
	right:DockMargin( 8, 0, 0, 0 )
	local preview = vgui_Create( "DModelPanel", right )
	preview:Dock( BOTTOM )
	preview:SetTall( 210 )
	preview.LayoutEntity = function() end

	local weightPanel = vgui_Create( "DPanel", right )
	weightPanel:Dock( BOTTOM )
	weightPanel:SetTall( 30 )
	local weightLabel = vgui_Create( "DLabel", weightPanel )
	weightLabel:Dock( LEFT )
	weightLabel:SetWide( 110 )
	weightLabel:SetText( "Spawn Chance:" )
	local weight = vgui_Create( "DNumberWang", weightPanel )
	weight:Dock( FILL )
	weight:SetMinMax( 0, 100 )
	weight:SetDecimals( 0 )
	weight:SetEnabled( false )

	poolList = vgui_Create( "DListView", right )
	poolList:Dock( FILL )
	poolList:SetMultiSelect( false )
	poolList:AddColumn( "Server Model Pool" )
	poolList:AddColumn( "Weight" ):SetFixedWidth( 55 )
	poolList:AddColumn( "Actual %" ):SetFixedWidth( 65 )

	local function ShowModel( model )
		preview:SetModel( model )
		local ent = preview.Entity
		if not IsValid( ent ) then return end

		local mins, maxs = ent:GetRenderBounds()
		local center = ( mins + maxs ) * 0.5
		local size = math.max( maxs.x - mins.x, maxs.y - mins.y, maxs.z - mins.z, 1 )
		preview:SetLookAt( center )
		preview:SetCamPos( center + Vector( size, size, size * 0.3 ) )

	end

	catalogList.OnRowSelected = function( _, _, line ) ShowModel( line:GetColumnText( 1 ) ) end
	poolList.OnRowSelected = function( _, _, line )
		weight:SetEnabled( true )
		weight:SetValue( line.weight )
		ShowModel( line.model )
	end
	weight.OnValueChanged = function( _, value )
		local line = poolList:GetSelectedLine()
		line = line and poolList:GetLine( line )
		if not IsValid( line ) then return end

		line.weight = math.Clamp( math.Round( tonumber( value ) or 0 ), 0, 100 )
		line:SetColumnText( 2, line.weight )
		UpdateChances()

	end
	poolList.OnRowRightClick = function( _, id )
		poolList:RemoveLine( id )
		weight:SetEnabled( false )
		UpdateChances()
	end

	search.OnChange = function()
		local filter = search:GetValue():lower()
		catalogList:Clear()
		for _, model in ipairs( catalog ) do
			if model:find( filter, 1, true ) then catalogList:AddLine( model ) end
		end
	end
	frame.modelSearch = search
	RequestPool( false )

end

net.Receive( "l4d_infected_modelpool_data", function()
	local ok, message, serverRevision = net.ReadBool(), net.ReadString(), net.ReadUInt( 32 )
	if not IsValid( frame ) then return end

	pending = false
	if not ok then
		if revision ~= serverRevision then loaded = false end
		saveButton:SetEnabled( loaded )
		automaticButton:SetEnabled( loaded )
		Notify( message, true )
		return
	end

	local automatic, count = net.ReadBool(), net.ReadUInt( 8 )
	revision, loaded = serverRevision, true
	poolList:Clear()
	for i = 1, count do AddPoolRow( net.ReadString(), net.ReadUInt( 7 ) ) end
	saveButton:SetEnabled( true )
	automaticButton:SetEnabled( true )
	status:SetText( automatic and "Server pool: automatic models" or "Server pool: custom weights" )
	if message ~= "" then Notify( message, false ) end

end )

net.Receive( "l4d_infected_modelpool_catalog", function()
	local reset, done, inspected, count = net.ReadBool(), net.ReadBool(), net.ReadUInt( 32 ), net.ReadUInt( 6 )
	if not IsValid( frame ) then return end

	if reset then catalog = {} catalogList:Clear() end
	local filter = frame.modelSearch:GetValue():lower()
	for i = 1, count do
		local model = net.ReadString()
		catalog[ #catalog + 1 ] = model
		if model:find( filter, 1, true ) then catalogList:AddLine( model ) end
	end

	status:SetText( string.format( "%s: %d compatible models; %d inspected",
		done and "Discovery complete" or "Scanning installed models", #catalog, inspected ) )

end )

concommand.Add( "l4d_infected_models", Terror.OpenInfectedModelPanel )

hook.Add( "AddToolMenuCategories", "L4DInfected_ModelPool", function()
	spawnmenu.AddToolCategory( "Options", "Left 4 Dead", "Left 4 Dead" )
end )

hook.Add( "PopulateToolMenu", "L4DInfected_ModelPool", function()
	spawnmenu.AddToolMenuOption( "Options", "Left 4 Dead", "L4DInfected_ModelPool", "Infected Model Pool", "", "", function( panel )
		panel:Help( "Admin-only, server-wide model selection. Compatibility is checked by animations, not filenames." )
		panel:Button( "Open Model Pool Editor", "l4d_infected_models" )
	end )
end )

-- Lambda's autorun loads after ours (alphabetical), and its spawnmenu settings get built before
-- InitPostEntity, so register on Initialize.
hook.Add( "Initialize", "L4DInfected_LambdaPanel", function()
	if RegisterLambdaPanel then
		RegisterLambdaPanel( "Infected Model Pool", "Edit the server's Common Infected model pool.", Terror.OpenInfectedModelPanel )
	end
end )
