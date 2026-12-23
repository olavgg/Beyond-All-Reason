local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "Map Builder",
		desc = "Checks the open map, packs it into a map file and starts a game on it",
		author = "olav",
		date = "2026",
		license = "GNU GPL, v2 or later",
		layer = 1000004,
		enabled = false,
	}
end

local Check = require("modules/mapbuild/check")
local MapExport = require("common/map_export")
local Smf = require("modules/mapbuild/smf")
local StartScript = require("modules/mapbuild/start_script")
local TileShader = require("modules/mapbuild/tile_shader")
local Versions = require("modules/mapbuild/versions")
local vertexHeight = require("common/vertex_height")(Spring.GetGroundHeight)

local MAPS_FOLDER = "maps/"
local ARCHIVE_EXTENSION = ".sdz"
local UNFINISHED_EXTENSION, REPLACED_EXTENSION = ".part", ".old" -- the game does not look into such files
local WORK_FOLDER = "Terraform Brush/Map Builder/"
local OWNERS_FILE = WORK_FOLDER .. "built_maps.lua"
local ZIP_END, ZIP_END_BYTES = "PK\5\6", 22
local MAP_SQUARE = 1024 -- elmos per ground texture square
local UNIT = 512 -- elmos per map size unit
local WORK_BUDGET = 0.02 -- seconds of work per frame
local DEFAULT_NAME = "my map"
local AI = { shortName = "BARb", version = "stable" }
local FALLBACK_AI = { shortName = "SimpleAI", version = "" }
local TERRAIN_STEP = 64 -- elmos between the points looked at for ground that slows units

local PACK = { u16 = VFS.PackU16, u32 = VFS.PackU32, f32 = VFS.PackF32 }

---@class MapBuildFailure
---@field id string Its text is ui.mapBuild.failures.<id>.
---@field values table?

---What the builder is doing, for a progress bar.
---@class MapBuildStatus
---@field busy boolean
---@field stage string
---@field progress number 0 to 1.
---@field failure MapBuildFailure?
---@field file string? The finished map file.
local status = { busy = false, stage = "", progress = 0 }

---@class MapBuildRequest
---@field version integer
---@field play "alone"|"ai"|nil Starts a game on the map once it is built.

---What a build leaves behind, to be cleaned up however it ends.
---@class MapBuildScratch
---@field shaders integer[]
---@field textures string[]
---@field file table? A file that is being written.
---@field report table? Of the export.
---@field folder string?
---@field unpainted string? A texture for squares without paint.

local running ---@type thread?
local frameStart = Spring.GetTimer()
local owners = {} ---@type table<string, string> The project that may replace a map file, by the base name of the file.
local scratch = { shaders = {}, textures = {} } ---@type MapBuildScratch
local losesTerrainTypes ---@type boolean?

local function setStage(stage, progress)
	status.stage, status.progress = stage, progress
end

---Comes back in the next frame when this one has had its share.
---@async
local function pause()
	if Spring.DiffTimers(Spring.GetTimer(), frameStart) > WORK_BUDGET then
		coroutine.yield()
	end
end

local function readFile(path)
	local file = io.open(path, "rb")
	if not file then
		return nil
	end
	local bytes = file:read("*a")
	file:close()
	return bytes
end

---Ends the build. The text for the user is in ui.mapBuild.failures.
local function fail(id, values)
	error({ id = id, values = values }, 0)
end

local function write(file, path, bytes)
	if not file:write(bytes) then
		fail("cannotWrite", { path = path })
	end
end

local function openForWriting(path)
	local file = io.open(path, "wb")
	if not file then
		fail("cannotWrite", { path = path })
	end
	return file
end

---Whether the open map has ground that slows units or speeds them up, which a project cannot hold.
local function hasTerrainTypes()
	if (tonumber(Spring.GetMapOptions().blank_map_x) or 0) > 0 then
		return false
	end
	for z = 0, Game.mapSizeZ - 1, TERRAIN_STEP do
		for x = 0, Game.mapSizeX - 1, TERRAIN_STEP do
			local _, _, _, _, _, _, tank, bot, hover, ship = Spring.GetGroundInfo(x, z)
			if tank ~= 1 or bot ~= 1 or hover ~= 1 or ship ~= 1 then
				return true
			end
		end
	end
	return false
end

local function starts()
	local tool = WG.StartPosTool
	local list = {} ---@type MapCheckStart[]
	for _, position in ipairs(tool and tool.getState().positions or {}) do
		list[#list + 1] = { x = position.x, z = position.z, side = position.allyTeam or 1 }
	end
	return list
end

---@return MapCheckFinding[]
local function check()
	local finder = WG.resource_spot_finder
	if losesTerrainTypes == nil then
		losesTerrainTypes = hasTerrainTypes()
	end
	return Check.run({
		sizeX = Game.mapSizeX,
		sizeZ = Game.mapSizeZ,
		starts = starts(),
		metal = finder and finder.metalSpotsList or {},
		isMetalMap = finder and finder.isMetalMap,
		losesTerrainTypes = losesTerrainTypes,
		height = Spring.GetGroundHeight,
	})
end

---A new project gets the name of the generated world.
---@return string slug
---@return boolean isNew
local function projectSlug()
	local project = WG.MapProject
	local current = project.current()
	if current then
		return current, false
	end
	local name = WG.WorldGenerator and WG.WorldGenerator.getWorldName() or DEFAULT_NAME
	local slug, number = name, 1
	while project.exists(slug) do
		number = number + 1
		slug = string.format("%s-%d", name, number)
	end
	return slug, true
end

local function mapName(slug)
	local name = slug:match("([^/]+)$"):gsub("[_%-]+", " ")
	return name:sub(1, 1):upper() .. name:sub(2)
end

local function archivePath(name, version)
	return MAPS_FOLDER .. MapExport.fileBase(name, tostring(version)) .. ARCHIVE_EXTENSION
end

---Another project can get the same name once this one is deleted.
local function projectIdentity(slug)
	local entry = WG.MapProject.describe(slug)
	return entry and string.format("%s %s", slug, entry.created)
end

---@class MapBuildPlan
---@field project string
---@field isNew boolean The project does not exist yet.
---@field name string
---@field version integer The lowest one that may be built.
---@field replaces boolean The project has built this version before, and nobody has played it from here.

---What a build would write.
---@return MapBuildPlan
local function plan()
	local slug, isNew = projectSlug()
	local name = mapName(slug)
	local newest = Versions.newest(VFS.DirList(MAPS_FOLDER, "*.sd?", VFS.RAW), MapExport.fileBase(name))
	local owner = owners[MapExport.fileBase(name, tostring(newest))]
	local isOwn = not isNew and owner ~= nil and owner == projectIdentity(slug)
	local version, replaces = Versions.next(newest, isOwn)
	return { project = slug, isNew = isNew, name = name, version = version, replaces = replaces }
end

---@param owner string?
local function setOwner(fileBase, owner)
	owners[fileBase] = owner
	local file = io.open(OWNERS_FILE, "w")
	if file then
		file:write("return " .. MapExport.serialize(owners) .. "\n")
		file:close()
	end
end

----------------------------------------------------------------
-- Steps of a build; each runs in the coroutine and may yield until the next frame
----------------------------------------------------------------

---@async
local function save(slug)
	local project = WG.MapProject
	local ok, receipt = project.save(slug, { saveUnits = project.hasUnitsSection(slug) })
	if not ok then
		fail("notSaved")
	end
	while project.isBusy() do
		local step, steps = project.saveProgress()
		if step then
			setStage("save", 0.4 * step / steps)
		end
		coroutine.yield()
	end
	if not (receipt and receipt.ok) then
		fail("notSaved")
	end
end

---Draws a compressed picture and returns its bytes.
local function compress(target, texture)
	-- the engine cannot save TGA pictures, and a BMP is not compressed either
	local path = scratch.folder .. "compressed.bmp"
	local saved
	gl.RenderToTexture(target.texture, function()
		gl.Blending(false)
		gl.UseShader(target.shader)
		gl.Texture(0, texture)
		gl.TexRect(-1, -1, 1, 1, 0, 0, 1, 1)
		gl.Texture(0, false)
		gl.UseShader(0)
		gl.Blending(true)
		saved = gl.SaveImage(0, 0, target.width, target.height, path, { yflip = false, alpha = true })
	end)
	local bmp = saved and readFile(path)
	os.remove(path)
	local bytes = bmp and Smf.pixels(bmp, target.width, target.height)
	if not bytes then
		fail("noPicture")
	end
	return bytes
end

local function createTarget(layout)
	local shader = gl.CreateShader({
		vertex = TileShader.vertex,
		fragment = TileShader.fragment(layout),
		uniformInt = { picture = 0 },
	})
	if not shader then
		Spring.Echo("[Map Builder] Shader failed: " .. tostring(gl.GetShaderLog()))
		fail("noShader")
	end
	scratch.shaders[#scratch.shaders + 1] = shader
	local texture = gl.CreateTexture(layout.width, layout.height, {
		border = false,
		min_filter = GL.NEAREST,
		mag_filter = GL.NEAREST,
		fbo = true,
		format = GL.RGBA8,
	})
	if not texture then
		fail("noMemory")
	end
	scratch.textures[#scratch.textures + 1] = texture
	return { shader = shader, texture = texture, width = layout.width, height = layout.height }
end

---Ground squares nobody painted come from the map that is open.
local function groundTexture(squareX, squareZ)
	local painted = WG.DiffusePainter and WG.DiffusePainter.getSquareTexture(squareX, squareZ)
	if painted then
		return painted
	end
	if not scratch.unpainted then
		scratch.unpainted = gl.CreateTexture(MAP_SQUARE, MAP_SQUARE, {
			border = false,
			min_filter = GL.LINEAR_MIPMAP_LINEAR,
			mag_filter = GL.LINEAR,
			fbo = true,
			format = GL.RGBA8,
		})
		scratch.textures[#scratch.textures + 1] = scratch.unpainted
	end
	if not (scratch.unpainted and Spring.GetMapSquareTexture(squareX, squareZ, 0, scratch.unpainted, 0)) then
		fail("noGround", { x = squareX, z = squareZ })
	end
	gl.GenerateMipmap(scratch.unpainted)
	return scratch.unpainted
end

---@async
local function writeTiles(path)
	local target = createTarget(TileShader.TILES)
	local countX, countZ = Smf.pictureCount(Game.mapSizeX / UNIT, Game.mapSizeZ / UNIT)
	local file = openForWriting(path)
	scratch.file = file
	write(file, path, Smf.tileHeader(PACK, countX * countZ))
	for squareZ = 0, countZ - 1 do
		for squareX = 0, countX - 1 do
			write(file, path, compress(target, groundTexture(squareX, squareZ)))
			setStage("ground", 0.42 + 0.33 * (squareZ * countX + squareX + 1) / (countX * countZ))
			coroutine.yield()
		end
	end
	scratch.file = nil
	if not file:close() then
		fail("cannotWrite", { path = path })
	end
end

local function minimap()
	local picture = WG.EditorMinimap and WG.EditorMinimap.draw()
	if not picture then
		fail("noMinimap")
	end
	return compress(createTarget(TileShader.MINIMAP), picture):sub(1, Smf.MINIMAP_BYTES)
end

---@async
local function writeMap(path, spec)
	local _, _, lowest, highest = Spring.GetGroundExtremes()
	local pieces = Smf.map(PACK, {
		sizeX = spec.size_x,
		sizeZ = spec.size_z,
		lowest = spec.height and spec.height.min or lowest,
		highest = spec.height and spec.height.max or highest,
		height = vertexHeight,
		metal = spec.metal and spec.metal.cells or {},
		minimap = minimap(),
		tileFile = spec.file_base .. ".smt",
		id = os.time() % 2 ^ 20,
	}, pause)
	local file = openForWriting(path)
	scratch.file = file
	for _, piece in ipairs(pieces) do
		write(file, path, piece)
	end
	scratch.file = nil
	if not file:close() then
		fail("cannotWrite", { path = path })
	end
end

---A zip file that was cut off, on a full disk for example, lacks its end record.
local function isCompleteZip(path)
	local file = io.open(path, "rb")
	if not file then
		return false
	end
	file:seek("end", -ZIP_END_BYTES)
	local mark = file:read(#ZIP_END)
	file:close()
	return mark == ZIP_END
end

---Packs the folder next to the old map file, which is only replaced by a complete one.
local function pack(folder, path)
	Spring.CreateDir(MAPS_FOLDER)
	local unfinished = path .. UNFINISHED_EXTENSION
	os.remove(unfinished)
	VFS.CompressFolder(folder, "zip", unfinished, false)
	if not isCompleteZip(unfinished) then
		os.remove(unfinished)
		fail("cannotWrite", { path = path })
	end
	local replaced = path .. REPLACED_EXTENSION
	os.remove(replaced)
	os.rename(path, replaced)
	if not os.rename(unfinished, path) then
		os.rename(replaced, path)
		os.remove(unfinished)
		fail("cannotWrite", { path = path })
	end
	os.remove(replaced)
end

---Deletes what the export wrote, which is in the map file by then. Its report stays.
local function deleteExport(report)
	for _, path in ipairs(report.files) do
		if not path:find("export_report", 1, true) then
			os.remove(path)
		end
	end
	os.remove(report.path .. "export_files.lua")
end

local function cleanUp()
	if scratch.file then
		scratch.file:close()
	end
	for _, shader in ipairs(scratch.shaders) do
		gl.DeleteShader(shader)
	end
	for _, texture in ipairs(scratch.textures) do
		gl.DeleteTexture(texture)
	end
	if scratch.report then
		deleteExport(scratch.report)
	end
	scratch = { shaders = {}, textures = {} }
end

---@async
local function writeArchive(name, version, slug)
	setStage("export", 0.4)
	coroutine.yield()
	local report, failure = WG.MapProject.export(
		slug,
		{ name = name, version = tostring(version), folder = WORK_FOLDER, ownPictures = true }
	)
	scratch.report = report
	if not report or #report.errors > 0 then
		Spring.Echo("[Map Builder] Export failed: " .. (failure or report and report.errors[1] or "?"))
		fail("notExported")
	end
	scratch.folder = report.path

	local mapsFolder = report.path .. "archive/maps/"
	Spring.CreateDir(mapsFolder)
	local smt, smf = mapsFolder .. report.fileBase .. ".smt", mapsFolder .. report.fileBase .. ".smf"
	report.files[#report.files + 1] = smt
	report.files[#report.files + 1] = smf
	writeTiles(smt)
	setStage("heights", 0.76)
	coroutine.yield()
	writeMap(smf, report.compile)

	setStage("pack", 0.85)
	-- packing takes one long frame, which has to come after the stage is on the screen
	coroutine.yield()
	coroutine.yield()
	local path = archivePath(name, version)
	pack(report.path .. "archive/", path)
	return report.name, path
end

local function play(fullName, opponents)
	VFS.ScanAllDirs()
	local ai
	if opponents == "ai" then
		local folder = string.format("AI/Skirmish/%s/%s/AIInfo.lua", AI.shortName, AI.version)
		ai = VFS.FileExists(folder, VFS.RAW) and AI or FALLBACK_AI
	end
	Spring.Restart(
		"",
		StartScript.build({
			mapName = fullName,
			gameName = Game.gameName .. " " .. Game.gameVersion,
			playerName = (Spring.GetPlayerInfo(Spring.GetMyPlayerID(), false)),
			starts = #starts(),
			ai = ai,
		})
	)
end

---@async
local function build(request)
	local slug = projectSlug()
	setStage("save", 0)
	save(slug)
	WG.MapProject.hold("map builder")

	-- the project may have changed since the window looked at it
	local name, version = mapName(slug), math.max(request.version, plan().version)
	local fullName, path = writeArchive(name, version, slug)
	-- The engine keeps the file of a map open once it was played, so that one is never replaced.
	setOwner(MapExport.fileBase(name, tostring(version)), not request.play and projectIdentity(slug) or nil)

	status.file = path
	setStage("done", 1)
	Spring.Echo(string.format("[Map Builder] %s is in %s", fullName, path))
	if request.play then
		play(fullName, request.play)
	end
end

----------------------------------------------------------------
-- API and callins
----------------------------------------------------------------

local function stop()
	running = nil
	status.busy = false
	cleanUp()
	if WG.MapProject then
		WG.MapProject.release()
	end
end

---@param request MapBuildRequest
---@return boolean started
local function start(request)
	if running or not WG.MapProject or WG.MapProject.isBusy() then
		return false
	end
	status.busy, status.failure, status.file = true, nil, nil
	running = coroutine.create(function()
		build(request)
	end)
	return true
end

function widget:Initialize()
	owners = MapExport.loadTable(readFile(OWNERS_FILE), OWNERS_FILE) or {}
	WG.MapBuild = {
		check = check,
		plan = plan,
		start = start,
		---@return MapBuildStatus
		getStatus = function()
			return status
		end,
	}
end

-- Textures can only be drawn to in a draw callin
function widget:DrawGenesis()
	if not running then
		return
	end
	frameStart = Spring.GetTimer()
	local ok, failure = coroutine.resume(running)
	if not ok then
		if type(failure) ~= "table" then
			Spring.Echo("[Map Builder] Error: " .. tostring(failure))
			failure = { id = "unexpected" }
		end
		status.failure = failure
		Spring.Echo("[Map Builder] Stopped: " .. failure.id)
	end
	if coroutine.status(running) == "dead" then
		stop()
	end
end

function widget:Shutdown()
	if running then
		stop()
	end
	WG.MapBuild = nil
end
