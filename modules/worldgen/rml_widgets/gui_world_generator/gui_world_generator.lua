if not RmlUi then
	return
end

local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "World Generator UI",
		desc = "Window of the world generator, with a live picture of the world being set up",
		author = "olav",
		date = "2026",
		license = "GNU GPL, v2 or later",
		layer = 1000003,
		enabled = false,
	}
end

local MODEL_NAME = "world_generator_model"
local RML_PATH = "modules/worldgen/rml_widgets/gui_world_generator/gui_world_generator.rml"

local UNIT = 512 -- elmos per map size unit
local SMALLEST, LARGEST, SIZE_STEP = 4, 32, 2 -- map size units
local MOST_PER_SIDE = 8
local PICTURE_SIZE = 310 -- dp
local PREVIEW_DELAY = 0.12 -- seconds without a change before the picture is redrawn
local CONFIRM_TIME = 4 -- seconds
local FLAT_GROUND = 1 -- elmos between the lowest and the highest point

local SLIDERS = {
	"hilliness",
	"featureScale",
	"roughness",
	"jaggedness",
	"erosion",
	"waterLevel",
	"islandness",
	"metalDensity",
	"scenery",
}
local SYMMETRIES = { "rot180", "mirrorx", "mirrorz", "rot90", "quad", "none" }
local TEXTS = {
	"landscape",
	"newSeed",
	"perSide",
	"seed",
	"shape",
	"sides",
	"size",
	"surprise",
	"theme",
	"title",
}

local context, document ---@type table?, table?
local dm ---@type table
local sliders = {} ---@type {key: string, name: string, value: integer}[]
---@type table<string, any>
local recipe = { landscape = "hills", theme = "grassland", symmetry = "rot180", perSide = 1, seed = 1 }
local previewAt ---@type number?
local confirmUntil = 0 ---@type number
local shownStage, shownProgress

local function text(key, values)
	return BAR.I18N("ui.worldGenerator." .. key, values)
end

local function setField(key, value)
	if dm[key] ~= value then
		dm[key] = value
	end
end

local function fitsOpenMap()
	return recipe.sizeX * UNIT == Game.mapSizeX and recipe.sizeZ * UNIT == Game.mapSizeZ
end

---Whether nothing would be lost by replacing the open map.
local function mapIsEmpty()
	local _, _, lowest, highest = Spring.GetGroundExtremes()
	if highest - lowest > FLAT_GROUND or #Spring.GetAllFeatures() > 0 then
		return false
	end
	local project = WG.MapProject
	if project and (project.isDirty() or project.current()) then
		return false
	end
	-- these tools do not tell the project about their changes
	local starts, weather, grass, labels = WG.StartPosTool, WG.WeatherBrush, WG.grassgl4, WG.MapLabels
	local placed = starts and starts.getState()
	return not (placed and (#placed.positions > 0 or #placed.startboxes > 0))
		and not (weather and weather.getState().persistentCount > 0)
		and not (grass and grass.hasGrass and grass.hasGrass())
		and not (labels and labels.getLabelCount() > 0)
end

local function refreshAction()
	local size = { width = recipe.sizeX, height = recipe.sizeZ }
	local confirming = os.clock() < confirmUntil
	setField("confirming", confirming)
	setField("sizeNote", text(fitsOpenMap() and "sizeOpen" or "sizeOther"))
	if confirming then
		setField("action", text("confirm"))
	else
		setField("action", text(fitsOpenMap() and "generate" or "createMap", size))
	end
end

---Puts the recipe into the window and asks for a new picture.
local function refresh()
	for _, slider in ipairs(sliders) do
		slider.value = math.floor((recipe[slider.key] or 0) * 100 + 0.5)
	end
	dm.sliders = sliders
	for _, key in ipairs({ "landscape", "theme", "symmetry", "perSide", "seed", "sizeX", "sizeZ" }) do
		setField(key, recipe[key])
	end
	confirmUntil = 0
	refreshAction()
	previewAt = os.clock() + PREVIEW_DELAY
end

---@return WorldgenRecipe
local function recipeForGenerator()
	local full = table.copy(recipe)
	full.sizeX, full.sizeZ = recipe.sizeX * UNIT, recipe.sizeZ * UNIT
	return full ---@as WorldgenRecipe
end

local function showPicture(path, world)
	if not dm then
		return
	end
	local longer = math.max(recipe.sizeX, recipe.sizeZ)
	dm.pictureWidth = PICTURE_SIZE * recipe.sizeX / longer
	dm.pictureHeight = PICTURE_SIZE * recipe.sizeZ / longer
	dm.picture = "/" .. path
	dm.facts = text("facts", {
		starts = #world.starts,
		metal = #world.metal,
		vents = #world.vents,
		water = math.floor(world.waterShare * 100 + 0.5),
	})
end

local function loadLandscapeDefaults()
	for _, landscape in ipairs(WG.WorldGenerator.landscapes) do
		if landscape.id == recipe.landscape then
			for key, value in pairs(landscape.defaults) do
				recipe[key] = value
			end
		end
	end
end

----------------------------------------------------------------
-- Model functions
----------------------------------------------------------------

local function choose(_, key, id)
	recipe[key] = id
	if key == "landscape" then
		loadLandscapeDefaults()
	end
	refresh()
end

local function slide(event, key)
	local value = tonumber(event.parameters.value)
	for _, slider in ipairs(sliders) do
		if slider.key == key and value and slider.value ~= math.floor(value + 0.5) then
			recipe[key] = value / 100
			refresh()
		end
	end
end

local function resize(_, key, direction)
	recipe[key] = math.clamp(recipe[key] + direction * SIZE_STEP, SMALLEST, LARGEST)
	refresh()
end

local function changePerSide(_, change)
	recipe.perSide = math.clamp(recipe.perSide + change, 1, MOST_PER_SIDE)
	refresh()
end

local function newSeed()
	recipe.seed = math.random(1, 999999)
	refresh()
end

local function surprise()
	local landscapes, themes = WG.WorldGenerator.landscapes, WG.WorldGenerator.themes
	recipe.landscape = landscapes[math.random(#landscapes)].id
	recipe.theme = themes[math.random(#themes)].id
	loadLandscapeDefaults()
	for _, key in ipairs(SLIDERS) do
		local value = recipe[key] or 0.5
		-- a landscape without water or islands stays that way
		if value > 0 then
			recipe[key] = math.clamp(value + (math.random() - 0.5) * 0.3, 0.02, 1)
		end
	end
	newSeed()
end

local function setOpen(open)
	if not dm then
		return
	end
	dm.open = open
	if open then
		refresh()
	elseif WG.WorldGenerator then
		previewAt = nil
		WG.WorldGenerator.cancelPreview()
	end
end

---The editor opens by itself in a session with this option.
local function asEditorSession(script)
	local marked, count = script:gsub("(%[[Mm][Oo][Dd][Oo][Pp][Tt][Ii][Oo][Nn][Ss]%]%s*{)", "%1\nmapeditor=1;", 1)
	return (count > 0 and not Spring.GetModOptions().mapeditor) and marked or script
end

local function createOtherMap()
	local panel = WG.TerraformBrushUI
	if not (panel and panel.buildProjectStartScript) then
		return
	end
	local script, failure =
		panel.buildProjectStartScript({ map = { size_x = recipe.sizeX, size_z = recipe.sizeZ } }, "")
	if not script then
		Spring.Echo("[World Generator] No start script: " .. tostring(failure))
		dm.failure = text("failures.noRestart")
		return
	end
	-- the question about unsaved changes would open behind this window
	setOpen(false)
	panel.guardRestart(function()
		if WG.WorldGenerator.saveForRestart(recipeForGenerator()) then
			Spring.Restart("", asEditorSession(script))
		end
	end)
end

local function create()
	dm.failure = ""
	if not fitsOpenMap() then
		createOtherMap()
	elseif mapIsEmpty() or os.clock() < confirmUntil then
		confirmUntil = 0
		WG.WorldGenerator.cancelPreview()
		if not WG.WorldGenerator.start(recipeForGenerator()) then
			dm.failure = text("failures.busy")
		end
		refreshAction()
	else
		confirmUntil = os.clock() + CONFIRM_TIME
		refreshAction()
	end
end

----------------------------------------------------------------
-- Callins
----------------------------------------------------------------

local function named(ids, group)
	local items = {}
	for index, id in ipairs(ids) do
		items[index] = { id = id, name = text(group .. "." .. id) }
	end
	return items
end

local function idsOf(list)
	local ids = {}
	for index, entry in ipairs(list) do
		ids[index] = entry.id
	end
	return ids
end

local function buildTexts()
	local texts = { play = BAR.I18N("ui.mapBuild.menu") }
	for _, key in ipairs(TEXTS) do
		texts[key] = text(key)
	end
	return texts
end

local function buildSliders()
	sliders = {}
	for index, key in ipairs(SLIDERS) do
		sliders[index] = { key = key, name = text("sliders." .. key), value = 0 }
	end
	return sliders
end

local function openWindow()
	context = RmlUi.GetContext("shared")
	if not context then
		return false
	end
	local continued = WG.WorldGenerator.getContinuedRecipe()
	if continued then
		recipe = table.copy(continued)
		recipe.sizeX, recipe.sizeZ = nil, nil
	end
	recipe.sizeX = recipe.sizeX or Game.mapSizeX / UNIT
	recipe.sizeZ = recipe.sizeZ or Game.mapSizeZ / UNIT
	if not recipe.hilliness then
		loadLandscapeDefaults()
		recipe.metalDensity, recipe.scenery = 0.5, 0.5
	end
	dm = context:OpenDataModel(MODEL_NAME, {
		open = false,
		text = buildTexts(),
		landscapes = named(idsOf(WG.WorldGenerator.landscapes), "landscapes"),
		themes = named(idsOf(WG.WorldGenerator.themes), "themes"),
		symmetries = named(SYMMETRIES, "symmetries"),
		sliders = buildSliders(),
		landscape = recipe.landscape,
		theme = recipe.theme,
		symmetry = recipe.symmetry,
		perSide = recipe.perSide,
		seed = recipe.seed,
		sizeX = recipe.sizeX,
		sizeZ = recipe.sizeZ,
		sizeNote = "",
		picture = "",
		pictureWidth = PICTURE_SIZE,
		pictureHeight = PICTURE_SIZE,
		facts = "",
		action = "",
		confirming = false,
		canPlay = false,
		busy = false,
		progress = 0,
		stage = "",
		failure = "",
		close = function()
			setOpen(false)
		end,
		choose = choose,
		slide = slide,
		resize = resize,
		changePerSide = changePerSide,
		newSeed = newSeed,
		surprise = surprise,
		create = create,
		play = function()
			setOpen(false)
			WG.MapBuildUI.setOpen(true)
		end,
	}, self)
	document = dm and context:LoadDocument(RML_PATH, widget)
	if not document then
		return false
	end
	document:Show()
	if continued then
		setOpen(true)
	end
	return true
end

function widget:Initialize()
	recipe.seed = math.random(1, 999999)
	WG.WorldGeneratorUI = {
		setOpen = setOpen,
	}
end

function widget:Update()
	-- the generator loads after this window when the suite starts
	if not dm then
		if not WG.WorldGenerator then
			return
		elseif not openWindow() then
			widgetHandler:RemoveWidget()
			return
		end
	end

	local status = WG.WorldGenerator and WG.WorldGenerator.getStatus()
	if not status or not dm.open then
		return
	end
	setField("busy", status.busy)
	setField("canPlay", WG.MapBuildUI ~= nil and WG.WorldGenerator.getWorldName() ~= nil)
	if status.busy and (status.stage ~= shownStage or status.progress ~= shownProgress) then
		shownStage, shownProgress = status.stage, status.progress
		setField("stage", text("stages." .. status.stage))
		setField("progress", math.floor(status.progress * 100))
	elseif not status.busy and status.failure then
		setField("failure", text("failures." .. status.failure.id, status.failure.values))
	end
	if confirmUntil > 0 and os.clock() > confirmUntil then
		confirmUntil = 0
		refreshAction()
	end
	if previewAt and os.clock() > previewAt and not status.busy then
		previewAt = nil
		WG.WorldGenerator.startPreview(recipeForGenerator(), showPicture)
	end
end

function widget:RecvLuaMsg(message)
	if not document then
		return
	end
	if message:sub(1, 19) == "LobbyOverlayActive0" then
		document:Show()
	elseif message:sub(1, 19) == "LobbyOverlayActive1" then
		document:Hide()
	end
end

function widget:LanguageChanged()
	if not dm then
		return
	end
	dm.text = buildTexts()
	dm.landscapes = named(idsOf(WG.WorldGenerator.landscapes), "landscapes")
	dm.themes = named(idsOf(WG.WorldGenerator.themes), "themes")
	dm.symmetries = named(SYMMETRIES, "symmetries")
	buildSliders()
	refresh()
end

function widget:Shutdown()
	if document then
		document:Close()
		document = nil
	end
	if context and dm then
		context:RemoveDataModel(MODEL_NAME)
		dm = nil
	end
	WG.WorldGeneratorUI = nil
end
