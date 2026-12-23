local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "World Generator",
		desc = "Generates a playable world on the open map: ground, start positions, metal, trees, rocks and painted ground",
		author = "olav",
		date = "2026",
		license = "GNU GPL, v2 or later",
		layer = 1000002,
		enabled = false,
	}
end

local Generator = require("modules/worldgen/generator")
local Ground = require("modules/worldgen/ground")
local Landscapes = require("modules/worldgen/landscapes")
local Recipe = require("modules/worldgen/recipe")
local Refine = require("modules/worldgen/refine")
local Scenery = require("modules/worldgen/scenery")
local Themes = require("modules/worldgen/themes")

local FOLDER = "Terraform Brush/World Generator/"
local PENDING_FILE = FOLDER .. "pending_world.lua"
local PRESETS_FILE = "luaui/RmlWidgets/gui_terraform_brush/env_presets.lua"
-- The presets are for maps with a specular texture, without one their value makes all of the ground shine like metal
local GROUND_SPECULAR = { 0.04, 0.04, 0.04 }

local SQUARE_SIZE = Game.squareSize
local MAP_SQUARE = 1024 -- elmos per ground texture square

-- seconds of work per frame
local PREVIEW_BUDGET = 0.008
local GENERATE_BUDGET = 0.03

local START_DELAY = 45 -- draw frames for a fresh session to settle
local SETTLE_FRAMES = 30 -- draw frames until the new heights reach every part of the game
local CHEAT_TIMEOUT = 20 -- seconds
local IMPORT_TIMEOUT = 60 -- seconds
local FEATURE_BATCH = 40
local METAL_RADIUS = 32 -- covers enough metal squares for the richest spot, which has their limit each
local VENT_FEATURE = "editor_geocrack"

---@class WorldgenFailure
---@field id string Its text is ui.worldGenerator.failures.<id>.
---@field values table?

---What the generator is doing, for a progress bar.
---@class WorldgenStatus
---@field busy boolean
---@field stage string
---@field progress number 0 to 1.
---@field failure WorldgenFailure?
local status = { busy = false, stage = "", progress = 0 }

local running ---@type thread?
local preview ---@type {job: WorldgenJob, theme: WorldgenTheme, done: fun(path: string, world: WorldgenWorld), path: string?}?
local pendingRecipe ---@type WorldgenRecipe?
local continuedRecipe ---@type WorldgenRecipe?
local worldName ---@type string?
local pictureNumber = 0
-- the UI keeps pictures by their path, also when this widget is loaded again
local pictureName = string.format("%spreview_%d_%%d.tga", FOLDER, math.floor(os.clock() * 10))
local lastPicture ---@type string?

local function setStage(stage, progress)
	status.stage, status.progress = stage, progress
end

---Ends the generation. The text for the user is in ui.worldGenerator.failures.
local function fail(id, values)
	error({ id = id, values = values }, 0)
end

local function writeFile(path, bytes)
	Spring.CreateDir(FOLDER)
	local file = io.open(path, "wb")
	if not file then
		return false
	end
	file:write(bytes)
	file:close()
	return true
end

----------------------------------------------------------------
-- Steps of a generation; each runs in the coroutine and may yield until the next frame
----------------------------------------------------------------

---@async
local function waitFrames(count)
	local finish = Spring.GetDrawFrame() + count
	while Spring.GetDrawFrame() < finish do
		coroutine.yield()
	end
end

---The editor's gadgets only take orders with cheats on.
---@async
local function waitForCheats()
	local giveUp = os.clock() + CHEAT_TIMEOUT
	while not Spring.IsCheatingEnabled() do
		if WG.TerraformEnsureCheat then
			WG.TerraformEnsureCheat()
		end
		if os.clock() > giveUp then
			fail("noCheats")
		end
		coroutine.yield()
	end
end

---@async
local function makeWorld(recipe, theme)
	local columns, masks
	local job = Generator.start(recipe, {
		clock = os.clock,
		after = function(world, pause)
			setStage("scenery", 0.5)
			world.features, world.forest = Scenery.place(world, theme, pause)
			masks = Ground.masks(world, pause)
			setStage("heights", 0.55)
			columns = Refine.heights(world, SQUARE_SIZE, pause)
		end,
	})
	while not job:step(GENERATE_BUDGET) do
		if job.progress < 1 then
			setStage(job.stage, job.progress * 0.5)
		end
		coroutine.yield()
	end
	if job.failure then
		error(job.failure, 0)
	end
	return job.world, columns, masks
end

---@async
local function sendHeights(columns)
	local importsDone = Spring.GetGameRulesParam("tfb_import_done") or 0
	WG.TerraformBrush.importHeights(columns)
	local busy, sent, total
	repeat
		coroutine.yield()
		busy, sent, total = WG.TerraformBrush.getImportStatus()
		if total > 0 then
			setStage("heights", 0.6 + 0.2 * sent / total)
		end
	until not busy
	-- the columns are on their way; the gadget counts up once the last one is in
	local giveUp = os.clock() + IMPORT_TIMEOUT
	while (Spring.GetGameRulesParam("tfb_import_done") or 0) == importsDone do
		if os.clock() > giveUp then
			fail("noHeights")
		end
		coroutine.yield()
	end
	waitFrames(SETTLE_FRAMES)
end

---@async
local function placeMetal(metal)
	for index, spot in ipairs(metal) do
		Spring.SendLuaRulesMsg(
			string.format("$metal_stamp$%d %d %d %.2f circle 0 1", spot.x, spot.z, METAL_RADIUS, spot.amount)
		)
		if index % FEATURE_BATCH == 0 then
			coroutine.yield()
		end
	end
end

local function placeStarts(starts)
	local tool = WG.StartPosTool
	if not (tool and tool.addPosition) then
		return
	end
	local perSide = {}
	for _, start in ipairs(starts) do
		perSide[start.side] = (perSide[start.side] or 0) + 1
	end
	tool.clearAllPositions()
	if #perSide > 1 then
		tool.setNumAllyTeams(#perSide)
		tool.setNumTeamsPerAlly(perSide[1])
	end
	local slots = {}
	for _, start in ipairs(starts) do
		-- a map without symmetry has one side, so there every start is a side of its own
		local side, slot = #slots + 1, 1
		if #perSide > 1 then
			side = start.side
			slot = (slots[side] or 0) + 1
			slots[side] = slot
		else
			slots[side] = 1
		end
		if not tool.addPosition(start.x, start.z, side, slot) then
			Spring.Echo(string.format("[World Generator] No room for a start at %d, %d", start.x, start.z))
		end
	end
end

---@async
local function placeFeatures(features, vents)
	local entries = {}
	for _, vent in ipairs(vents) do
		entries[#entries + 1] = string.format("%s %d %d 0", VENT_FEATURE, vent.x, vent.z)
	end
	for _, feature in ipairs(features) do
		entries[#entries + 1] = string.format("%s %d %d %d", feature.name, feature.x, feature.z, feature.heading)
	end
	-- one stroke, so one undo takes everything back
	local stroke = string.format("worldgen%d", math.floor(os.clock() * 100) % 65536)
	for first = 1, #entries, FEATURE_BATCH do
		local last = math.min(#entries, first + FEATURE_BATCH - 1)
		Spring.SendLuaRulesMsg("$feature_load$" .. stroke .. "|" .. table.concat(entries, "|", first, last))
		setStage("scenery", 0.85 + 0.07 * last / #entries)
		coroutine.yield()
	end
end

---@async
local function waitForPainter(painter)
	while painter.isProjectLoadPending() do
		if WG.DiffusePainter ~= painter then
			fail("noPainter")
		end
		coroutine.yield()
	end
end

---Hands the ground squares to the diffuse painter, which saves and exports them like painted ones.
---@async
local function paintGround(world, theme, masks)
	local painter = WG.DiffusePainter
	if not (painter and painter.loadProject) then
		fail("noPainter")
	end
	local vertex, fragment = Ground.shader(world, theme)
	local shader = gl.CreateShader({
		vertex = vertex,
		fragment = fragment,
		uniformInt = { heightMap = 0, masks = 1 },
	})
	if not shader then
		Spring.Echo("[World Generator] Ground shader failed: " .. tostring(gl.GetShaderLog()))
		fail("noShader")
	end
	local uniforms = {
		origin = gl.GetUniformLocation(shader, "squareOrigin"),
		size = gl.GetUniformLocation(shader, "squareSize"),
		map = gl.GetUniformLocation(shader, "mapSize"),
	}
	local masksPath = FOLDER .. "masks.tga"
	if not writeFile(masksPath, masks) then
		fail("cannotWrite", { path = FOLDER })
	end
	local masksTexture = ":l:" .. masksPath
	gl.DeleteTexture(masksTexture) -- what a stopped generation has left under this name

	local function draw(squareX, squareZ)
		gl.UseShader(shader)
		gl.Texture(0, "$heightmap")
		gl.Texture(1, masksTexture)
		gl.Uniform(uniforms.origin, squareX * MAP_SQUARE, squareZ * MAP_SQUARE)
		gl.Uniform(uniforms.size, MAP_SQUARE, MAP_SQUARE)
		gl.Uniform(uniforms.map, Game.mapSizeX, Game.mapSizeZ)
		gl.TexRect(-1, -1, 1, 1, 0, 0, 1, 1)
		gl.Texture(1, false)
		gl.Texture(0, false)
		gl.UseShader(0)
	end

	local squares = {}
	for squareZ = 0, Game.mapSizeZ / MAP_SQUARE - 1 do
		for squareX = 0, Game.mapSizeX / MAP_SQUARE - 1 do
			squares[#squares + 1] = {
				sx = squareX,
				sy = squareZ,
				draw = function()
					draw(squareX, squareZ)
				end,
			}
		end
	end
	repeat
		waitForPainter(painter)
	until painter.loadProject(squares)
	waitForPainter(painter)
	gl.DeleteShader(shader)
	gl.DeleteTexture(masksTexture)
	os.remove(masksPath)
	local result = painter.getProjectLoadResult() or {}
	if result.error or (result.failed or 0) > 0 then
		Spring.Echo("[World Generator] Painting failed: " .. tostring(result.error or result.failed))
		fail("notPainted")
	end
end

local function applyEnvironment(theme)
	local panel = WG.TerraformBrushUI
	if not (panel and panel.applyEnvConfig) then
		return
	end
	local presets = {} ---@type table<string, table>
	for _, preset in ipairs(VFS.Include(PRESETS_FILE)) do
		presets[preset.name] = preset
	end
	local environment, water = presets[theme.environment], presets[theme.water]
	if not environment then
		return
	end
	environment.groundSpecularColor = GROUND_SPECULAR
	if water then
		for key, value in pairs(water) do
			if key:sub(1, 5) == "water" then
				environment[key] = value
			end
		end
	end
	panel.applyEnvConfig(environment)
end

---@async
local function generate(recipe)
	local theme = Themes.get(recipe.theme)
	recipe.sizeX, recipe.sizeZ = Game.mapSizeX, Game.mapSizeZ

	setStage("ground", 0)
	local world, columns, masks = makeWorld(recipe, theme)

	setStage("heights", 0.6)
	waitForCheats()
	if WG.MapProject then
		WG.MapProject.clearLayers()
		WG.MapProject.detach()
	end
	if WG.DiffusePainter then
		WG.DiffusePainter.resetAll()
	end
	sendHeights(columns)
	columns = nil

	setStage("resources", 0.82)
	placeMetal(world.metal)
	placeStarts(world.starts)
	setStage("scenery", 0.85)
	placeFeatures(world.features, world.vents)

	setStage("painting", 0.92)
	applyEnvironment(theme)
	paintGround(world, theme, masks)
	worldName = string.format("%s %d", world.landscape.id, recipe.seed)
	if WG.MapProject then
		WG.MapProject.markDirty("worldGenerator")
	end
	setStage("done", 1)

	Spring.Echo(
		string.format(
			"[World Generator] %s, seed %d: %d starts, %d metal spots, %d vents, %d trees and rocks.",
			world.landscape.id,
			recipe.seed,
			#world.starts,
			#world.metal,
			#world.vents,
			#world.features
		)
	)
end

----------------------------------------------------------------
-- API
----------------------------------------------------------------

---Replaces the open map with a new world.
---@param recipe WorldgenRecipe The size is taken from the open map.
---@return boolean started Not while the project is being saved, opened or built.
local function start(recipe)
	local project = WG.MapProject
	if running or not (WG.TerraformBrush and WG.TerraformBrush.importHeights) or (project and project.isBusy()) then
		return false
	end
	if project then
		project.hold("world generator")
	end
	local own = Recipe.sanitize(recipe)
	status.busy, status.failure = true, nil
	running = coroutine.create(function()
		generate(own)
	end)
	return true
end

local function stop()
	running = nil
	status.busy = false
	if WG.MapProject then
		WG.MapProject.release()
	end
end

---Works out a small picture of a world. A newer request replaces an unfinished one.
---@param recipe WorldgenRecipe
---@param done fun(path: string, world: WorldgenWorld)
local function startPreview(recipe, done)
	local theme = Themes.get(recipe.theme)
	local request = { theme = theme, done = done }
	request.job = Generator.start(Recipe.sanitize(recipe), {
		clock = os.clock,
		draft = true,
		after = function(world, pause)
			local _
			_, world.forest = Scenery.place(world, theme, pause)
			pictureNumber = pictureNumber + 1
			local path = string.format(pictureName, pictureNumber)
			if writeFile(path, Ground.preview(world, theme, pause)) then
				request.path = path
			end
		end,
	})
	preview = request
end

local function cancelPreview()
	preview = nil
end

---Leaves the recipe for the session that opens after a restart onto a new map.
---@param recipe WorldgenRecipe
---@return boolean written
local function saveForRestart(recipe)
	return writeFile(PENDING_FILE, Recipe.serialize(recipe))
end

---Whether this session was started for a new world of this size, and not for any other map.
local function isCanvasFor(recipe)
	local isCanvas = (tonumber(Spring.GetMapOptions().blank_map_x) or 0) > 0
	return isCanvas and recipe.sizeX == Game.mapSizeX and recipe.sizeZ == Game.mapSizeZ and not Spring.IsReplay()
end

---@return WorldgenRecipe?
local function takePendingRecipe()
	local file = io.open(PENDING_FILE, "r")
	if not file then
		return nil
	end
	local text = file:read("*a")
	file:close()
	os.remove(PENDING_FILE)
	local recipe = Recipe.parse(text)
	if recipe and isCanvasFor(recipe) then
		return recipe
	end
	Spring.Echo("[World Generator] Dropped a world that was meant for another session")
	return nil
end

----------------------------------------------------------------
-- Callins
----------------------------------------------------------------

function widget:Initialize()
	WG.WorldGenerator = {
		landscapes = Landscapes.list,
		themes = Themes.list,
		start = start,
		startPreview = startPreview,
		cancelPreview = cancelPreview,
		saveForRestart = saveForRestart,
		---@return WorldgenRecipe? recipe The one this session was started to generate.
		getContinuedRecipe = function()
			return continuedRecipe
		end,
		---@return string? name Of the world generated in this session.
		getWorldName = function()
			return worldName
		end,
		---@return WorldgenStatus
		getStatus = function()
			return status
		end,
	}
	pendingRecipe = takePendingRecipe()
	continuedRecipe = pendingRecipe
end

function widget:Update()
	if pendingRecipe and Spring.GetDrawFrame() > START_DELAY and start(pendingRecipe) then
		pendingRecipe = nil
	end

	if running then
		local ok, failure = coroutine.resume(running)
		if not ok then
			if type(failure) ~= "table" then
				Spring.Echo("[World Generator] Error: " .. tostring(failure))
				failure = { id = "unexpected" }
			end
			status.failure = failure
			Spring.Echo("[World Generator] Stopped: " .. failure.id)
		end
		if coroutine.status(running) == "dead" then
			stop()
		end
	elseif preview and preview.job:step(PREVIEW_BUDGET) then
		local request = preview
		preview = nil
		local world = request.job.world
		if request.path and world then
			request.done(request.path, world)
			if lastPicture then
				os.remove(lastPicture)
			end
			lastPicture = request.path
		elseif request.job.failure then
			Spring.Echo("[World Generator] Preview failed: " .. request.job.failure)
		end
	end
end

function widget:Shutdown()
	if running then
		stop()
	end
	if lastPicture then
		os.remove(lastPicture)
	end
	WG.WorldGenerator = nil
end
