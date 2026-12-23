-- Exercise the real widget/API/pump with in-memory files. Only rendering-bound
-- section writers are skipped; prepare, heightmap, manifest and finish stay real.
local function upvalue(fn, wanted)
	for index = 1, 60 do
		local name, value = debug.getupvalue(fn, index)
		if name == wanted then
			return value
		end
	end
	error("missing upvalue " .. wanted)
end

local function fixture(mapSize)
	local f = { files = {}, writes = {}, requests = {}, messages = {}, modOptions = {} }
	local function noop() end
	f.client = {
		state = { online = true, allow_push = true, session = "session", remote = "repo", branch = "main" },
		isBusy = function()
			return f.libraryBusy == true
		end,
		update = noop,
		request = function(operation, source)
			assert(not f.project.isBusy())
			assert(f.files["MapProjects/" .. source .. "/project.lua"])
			f.requests[#f.requests + 1] = operation
			return true, "request"
		end,
	}
	f.codec = {
		encodeGray16 = function()
			return "png-bytes"
		end,
	}
	f.environment = setmetatable({
		widget = {},
		WG = {},
		BAR = {},
		gl = {},
		Game = { mapSizeX = mapSize or 512, mapSizeZ = mapSize or 512, squareSize = 512, mapName = "test" },
		Spring = {
			Echo = noop,
			CreateDir = noop,
			GetMapOptions = function()
				return { blank_map_x = 1, blank_map_y = 1 }
			end,
			GetGroundHeight = function()
				return 0
			end,
			GetModOptions = function()
				return f.modOptions
			end,
			IsCheatingEnabled = function()
				return true
			end,
			GetGameFrame = function()
				return 1
			end,
			SendLuaRulesMsg = function(message)
				f.messages[#f.messages + 1] = message
			end,
		},
		widgetHandler = { AddAction = noop, RegisterGlobal = noop, RemoveAction = noop, DeregisterGlobal = noop },
		os = setmetatable({
			remove = function(path)
				local had = f.files[path] ~= nil
				f.files[path] = nil
				return had or nil
			end,
			-- a disk that moves no folders, so projects are copied
			rename = function() end,
			clock = function()
				return f.now or os.clock()
			end,
		}, { __index = os }),
		VFS = {
			Include = function(path)
				-- The tileset section round-trips the WORLD PATTERN FRAME through the
				-- shared transform math. That module is pure and has no engine calls,
				-- so the real one is loaded rather than stubbed: a stub here could
				-- disagree with the transform about what "no frame at all" means.
				if path == "luaui/Include/map_transform.lua" then
					return _G.VFS.Include(path)
				end
				-- The map export translator is pure Lua too (it also runs without the game).
				if path == "common/map_export.lua" then
					return _G.VFS.Include(path)
				end
				-- edge-exact height reads: spec/common/vertex_height_spec.lua covers the maths
				if path == "common/vertex_height.lua" then
					return function(getHeight)
						return getHeight
					end
				end
				if path == "luaui/Include/map_library.lua" then
					return {
						new = function()
							return f.client
						end,
					}
				end
				assert(path == "luaui/Widgets/cmd_terraform_brush_png.lua")
				return f.codec
			end,
			-- The autosave listing walks its folder; the fixture holds no
			-- folders, so this session's journal is the only source.
			SubDirs = function()
				return {}
			end,
			DirList = function(dir, pattern)
				local ending, found = pattern:sub(2), {}
				for path in pairs(f.files) do
					if path:sub(1, #dir) == dir and (ending == "" or path:sub(-#ending) == ending) then
						found[#found + 1] = path
					end
				end
				return found
			end,
			-- the test map is a blank canvas: no map archive files (the helper's require asks
			-- this for module paths too, so everything else goes to the real check)
			FileExists = function(path, mode)
				if tostring(path):find("^mapconfig/") then
					return false
				end
				return _G.VFS.FileExists(path, mode)
			end,
		},
		io = {
			open = function(path, mode)
				if not mode:find("w", 1, true) then
					if not f.files[path] then
						return nil
					end
					return {
						read = function()
							return f.files[path]
						end,
						close = function()
							return true
						end,
						seek = function()
							return #f.files[path]
						end,
					}
				end
				local fail = path == f.failPath and f.failMode
				if fail == "open" then
					return nil
				end
				return {
					write = function(_, content)
						if fail == "write" then
							return nil
						end
						f.files[path] = content
						f.writes[#f.writes + 1] = path
						return true
					end,
					close = function()
						return fail ~= "close"
					end,
				}
			end,
		},
	}, { __index = _G })
	require("luaui/Widgets/cmd_map_project", f.environment)
	f.widget = f.environment.widget
	f.widget:Initialize()
	f.project = f.environment.WG.MapProject
	assert(f.project)
	f.steps = {}
	for _, step in ipairs(upvalue(f.widget.DrawScreenPost, "STEPS")) do
		f.steps[step.name] = { entry = step, original = step.run }
		if step.name ~= "prepare" and step.name ~= "heightmap" and step.name ~= "manifest" then
			step.run = function()
				return true
			end
		end
	end
	f.pump = function()
		for _ = 1, 100 do
			if not f.project.saveProgress() then
				return
			end
			f.widget:DrawScreenPost()
		end
		error("save did not finish")
	end
	return f
end

describe("map project completion receipts", function()
	it("returns a unique normalized receipt and completes only after the real manifest write", function()
		local f = fixture()
		local accepted, receipt = f.project.save("/campaign/arena/")
		assert(accepted and receipt.slug == "campaign/arena" and not receipt.done)
		assert(f.project.lastSave() == nil)
		f.pump()
		assert(receipt.done and receipt.ok and receipt.uploadReady and f.project.lastSave() == receipt)
		assert(f.files["MapProjects/campaign/arena/project.lua"]:find('kind = "bar-map-project"', 1, true))
		local _, nextReceipt = f.project.save("campaign/arena")
		assert(nextReceipt ~= receipt and not nextReceipt.done and f.project.lastSave() == receipt)
	end)

	it("manifest open, write and close failures cannot report save success", function()
		for _, mode in ipairs({ "open", "write", "close" }) do
			local f = fixture()
			f.project.save("arena")
			f.pump() -- an old successful manifest must not count as this save
			f.failPath, f.failMode = "MapProjects/arena/project.lua", mode
			local _, receipt = f.project.save("arena")
			f.pump()
			assert(receipt.done and not receipt.ok and not receipt.uploadReady)
			assert(f.project.lastSave() == receipt)
		end
	end)

	it("capture exceptions and reported section failures block automatic upload", function()
		local f = fixture()
		f.steps.decals.entry.run = function()
			error("capture failed")
		end
		local _, receipt = f.project.save("arena")
		f.pump()
		assert(receipt.ok and not receipt.uploadReady)
		f = fixture()
		f.environment.WG.DecalPlacer = {
			saveProject = function()
				return nil
			end,
		}
		f.steps.decals.entry.run = f.steps.decals.original
		_, receipt = f.project.save("arena")
		f.pump()
		assert(receipt.ok and not receipt.uploadReady)
	end)

	it("heightmap encoding and write failures never qualify for upload", function()
		for _, mode in ipairs({ "encode", "write", "close" }) do
			local f = fixture()
			if mode == "encode" then
				f.codec.encodeGray16 = function()
					return nil
				end
			else
				f.failPath, f.failMode = "MapProjects/arena/heightmap.png", mode
			end
			local _, receipt = f.project.save("arena")
			f.pump()
			assert(receipt.done and not receipt.uploadReady)
		end
	end)

	it("rejected starts have no receipt and shutdown marks the active receipt failed", function()
		local f = fixture()
		local accepted, receipt = f.project.save("../invalid")
		assert(not accepted and not receipt)
		accepted, receipt = f.project.save("arena")
		assert(accepted)
		local second, other = f.project.save("other")
		assert(not second and not other)
		f.widget:Shutdown()
		assert(receipt.done and not receipt.ok and not receipt.uploadReady)
	end)

	it("chains the real save pump to the UI publication once, only on complete success", function()
		for _, failure in ipairs({ false, "close" }) do
			local f = fixture()
			local model = { projectSaveOpen = true, libraryStage = "Design" }
			-- The widget's seams the controller reads: the team's folders, the
			-- team catalogue (empty, so no confirmation stands in the way), and
			-- the switch the widget would have offered for "Design/".
			local state = {
				dmHandle = model,
				projectTeamDestinations = function()
					return { Design = true }
				end,
				projectTeamBySlug = function()
					return {}
				end,
				projectSyncTarget = function() end,
			}
			local ui = require("luaui/RmlWidgets/gui_terraform_brush/tf_map_library").newSave(state, model, {
				getMapProject = function()
					return f.project
				end,
				translate = function(key)
					return key
				end,
			})
			model.projectSaveUploadAllowed = true
			model.projectSaveSetUpload(nil, true)
			assert(ui.save("Design/arena"))
			if failure then
				f.failPath, f.failMode = "MapProjects/Design/arena/project.lua", failure
			end
			for _ = 1, 100 do
				if not f.project.saveProgress() then
					break
				end
				ui.sync()
				assert(#f.requests == 0)
				f.widget:DrawScreenPost()
			end
			ui.sync()
			ui.sync()
			assert(#f.requests == (failure and 0 or 1))
		end
	end)
end)

describe("map project capture", function()
	it("names the parts of the open map that it does not hold whole", function()
		local f = fixture()
		local decals = 3 ---@type integer?
		f.environment.WG.DecalPlacer = {
			saveProject = function()
				return decals
			end,
		}
		f.steps.decals.entry.run = f.steps.decals.original
		f.steps.assets.entry.run = function()
			error("a texture that is only copied")
		end
		local _, receipt = f.project.save("arena")
		f.pump()
		assert.is_nil(receipt.incomplete)
		assert.is_false(receipt.uploadReady)

		decals = nil
		f.steps.features.entry.run = function()
			error("capture failed")
		end
		_, receipt = f.project.save("arena")
		f.pump()
		assert.are.same({ "features", "decals" }, receipt.incomplete)
	end)

	it("counts the edits made meanwhile, and not what it does itself", function()
		local f = fixture()
		f.steps.features.entry.run = function()
			f.project.markDirty("features")
			return true
		end
		local before = f.project.editCount()
		f.project.save("arena")
		f.pump()
		assert.are.equal(before, f.project.editCount())

		f.project.save("arena")
		f.widget:DrawScreenPost()
		f.project.markDirty("decals")
		f.pump()
		assert.are.equal(before + 1, f.project.editCount())
	end)

	it("counts a change of the ground as soon as it is there, and once", function()
		local f = fixture()
		local terrainVersion = 7
		f.environment.WG.TerraformBrush = {
			getTerrainVersion = function()
				return terrainVersion
			end,
		}
		f.project.save("arena")
		f.widget:DrawScreenPost()
		local before = f.project.editCount()
		terrainVersion = 8
		assert.are.equal(before + 1, f.project.editCount())
		f.project.markDirty("terrain") -- the panel's report, up to half a second late
		assert.are.equal(before + 1, f.project.editCount())
	end)

	it("for a mirror leaves an edit made meanwhile unsaved", function()
		local f = fixture()
		f.project.save("arena")
		f.pump()
		f.now = os.clock() + 100
		assert.is_false(f.project.isDirty())
		f.project.save("_transform/source", { internal = true })
		f.widget:DrawScreenPost()
		f.project.markDirty("features")
		f.pump()
		assert.is_true(f.project.isDirty())
	end)
end)

describe("map project of a compiled map", function()
	it("records what the map declares, and nothing on a blank canvas", function()
		local f = fixture()
		f.project.save("canvas")
		f.pump()
		assert(not f.files["MapProjects/canvas/project.lua"]:find("rules", 1, true))
		f.environment.Spring.GetMapOptions = function()
			return {}
		end
		for key, value in pairs({ tidal = 21, windMin = 2, windMax = 12.5, gravity = 110, mapHardness = 300 }) do
			f.environment.Game[key] = value
		end
		f.project.save("compiled")
		f.pump()
		local manifest = assert(loadstring(f.files["MapProjects/compiled/project.lua"]))()
		assert.are.same(
			{ tidal = 21, wind_min = 2, wind_max = 12.5, gravity = 110, hardness = 300 },
			manifest.map.rules
		)
	end)
end)

describe("map project while another tool works on the map", function()
	it("refuses saves, autosaves and opens until the tool is done", function()
		local f = fixture()
		f.project.save("arena")
		f.pump()
		f.project.hold("world generator")
		assert(f.project.isBusy())
		assert(not f.project.save("arena"))
		assert(not f.project.autosaveNow(true))
		assert(not f.project.open("arena"))
		f.project.release()
		assert(not f.project.isBusy())
		assert(f.project.save("arena"))
	end)

	it("forgets the project when the map is replaced", function()
		local f = fixture()
		f.project.save("arena")
		f.pump()
		assert.are.equal("arena", f.project.current())
		f.project.detach()
		assert.is_nil(f.project.current())
	end)
end)

describe("map project replayed onto the open map", function()
	local MAP_SIZE = 1024

	local function saved(slug)
		local f = fixture(MAP_SIZE)
		assert(f.project.save(slug, { internal = true }))
		f.pump()
		f.messages = {}
		return f
	end

	local function finishLoad(f)
		while f.project.loadProgress() do
			f.widget:DrawScreenPost()
		end
	end

	local function saveScratch(f, slug)
		assert(f.project.save(slug, { internal = true }))
		f.pump()
	end

	---Lets the ground of a project arrive, which nothing in the fixture does by itself.
	local function addGround(f)
		local imports = 0
		f.environment.Spring.GetGameRulesParam = function()
			return imports
		end
		f.environment.WG.TerraformBrush = {
			getImportStatus = function() end,
			importHeightmap = function(path)
				imports = imports + 1
				f.ground = f.files[path]
			end,
		}
	end

	it("clears the map and starts the load, without a restart", function()
		local f = saved("_transform/source")
		assert.is_true((f.project.loadHere("_transform/source")))
		assert.is_not_nil(f.project.loadProgress())
		assert.is_true(table.contains(f.messages, "$metal_clear$"))
		assert.is_true(table.contains(f.messages, "$unit_forget$"))
		assert.is_false((f.project.loadHere("_transform/source")))
	end)

	it("belongs to the project that was open, and no scratch copy becomes the Save target", function()
		local f = fixture(MAP_SIZE)
		f.project.save("arena")
		f.pump()
		saveScratch(f, "_transform/source")
		assert.are.equal("arena", f.project.current())
		assert.is_true((f.project.loadHere("_transform/source")))
		assert.are.equal("arena", f.project.current())
	end)

	it("gives a session without a project none", function()
		local f = fixture(MAP_SIZE)
		f.project.save("arena")
		f.pump()
		saveScratch(f, "_transform/source")
		f.project.detach()
		assert.is_true((f.project.loadHere("_transform/source")))
		finishLoad(f)
		assert.is_nil(f.project.current())
		assert.is_true(f.project.isDirty())
	end)

	it("says what did not arrive, and keeps the copy of the replaced map for another try", function()
		local f = saved("_transform/source")
		saveScratch(f, "_transform/staged")
		f.project.loadHere("_transform/staged", { replacedCopy = "_transform/source" })
		finishLoad(f)
		assert.are.same({ "heightmap" }, f.project.lastLoadProblems())

		assert.is_true((f.project.loadHere("_transform/source")))
		assert.is_nil(f.project.lastLoadProblems())
		finishLoad(f)
		assert.are.equal("_transform/source", f.project.replacedCopy())

		addGround(f)
		assert.is_true((f.project.loadHere("_transform/source")))
		finishLoad(f)
		assert.is_nil(f.project.lastLoadProblems())
		assert.is_nil(f.project.replacedCopy())
	end)

	it("leaves no undo step that would take the new features off", function()
		local f = saved("arena")
		addGround(f)
		f.environment.FeatureDefNames = { tree = { id = 1 } }
		f.environment.WG.FeaturePlacer = {
			load = function()
				f.messages[#f.messages + 1] = "$feature_load$"
			end,
		}
		local manifest = f.files["MapProjects/arena/project.lua"]
		f.files["MapProjects/arena/project.lua"] =
			manifest:gsub("sections = {", 'sections = { features = { file = "features.lua" },', 1)
		f.files["MapProjects/arena/features.lua"] = 'return { { name = "tree", x = 1, z = 1 } }'
		f.project.loadHere("arena")
		finishLoad(f)
		assert.is_nil(f.project.lastLoadProblems())
		local loadedAt = table.getKeyOf(f.messages, "$feature_load$")
		assert.are.equal("$feature_forget$", f.messages[loadedAt + 1])
	end)

	it("takes off surface paint that the new map does not have", function()
		local f = saved("arena")
		local painted = true
		f.environment.WG.SurfacePainter = {
			hasMaskState = function()
				return painted
			end,
			clearAll = function()
				painted = false
			end,
		}
		f.project.loadHere("arena")
		finishLoad(f)
		assert.is_false(painted)
	end)

	---Gives the session a ground painter that holds the squares in `painted`, by file name.
	local function addPaint(f, painted)
		f.environment.WG.DiffusePainter = {
			hasProjectState = function()
				return next(painted) ~= nil
			end,
			saveProject = function(dir)
				for name in pairs(painted) do
					f.files[dir .. name] = "png-bytes"
				end
				return true
			end,
			isProjectSavePending = function()
				return false
			end,
			getProjectSaveResult = function()
				return { squares = table.keys(painted), channels = {} }
			end,
			loadProject = function(squares)
				for name in pairs(painted) do
					painted[name] = nil
				end
				for _, square in ipairs(squares) do
					painted[square.path:match("[^/]+$")] = true
				end
				return true
			end,
			isProjectLoadPending = function()
				return false
			end,
			getProjectLoadResult = function()
				return { loaded = table.count(painted) }
			end,
		}
		f.steps.diffuse.entry.run = f.steps.diffuse.original
	end

	it("lets the next save drop ground paint that the new map does not have", function()
		for _, name in ipairs({ "arena", "renamed" }) do
			local f = fixture(MAP_SIZE)
			saveScratch(f, "_transform/source")
			addPaint(f, { ["sq_0_0.png"] = true })
			f.project.save("arena")
			f.pump()
			assert.is_not_nil(f.files["MapProjects/arena/project.lua"]:find('dir = "diffuse/"', 1, true))
			if name ~= "arena" then
				assert.is_true((f.project.rename("arena", name)))
			end

			f.project.loadHere("_transform/source")
			finishLoad(f)
			f.project.save(name)
			f.pump()
			assert.is_nil(f.files["MapProjects/" .. name .. "/project.lua"]:find('dir = "diffuse/"', 1, true))
		end
	end)

	it("lets the first save after a restart drop paint that the transformed map does not have", function()
		local f = fixture(MAP_SIZE)
		local painted = { ["sq_0_0.png"] = true }
		addPaint(f, painted)
		f.project.save("arena")
		f.pump()
		painted["sq_0_0.png"], painted["sq_1_1.png"] = nil, true
		saveScratch(f, "_transform/staged")

		f.environment.Spring.IsReplay = function()
			return false
		end
		local openProject = upvalue(f.project.openStaged, "openProject")
		upvalue(openProject, "writePointer")({
			path = "MapProjects/_transform/staged/",
			size_x = MAP_SIZE / 512,
			size_z = MAP_SIZE / 512,
			phase = 0,
			phases = 0,
		})
		f.widget:Initialize()
		f.project = f.environment.WG.MapProject
		assert.is_not_nil(f.project.loadProgress())
		finishLoad(f)
		assert.are.equal("arena", f.project.current())
		f.project.save("arena")
		f.pump()
		assert.is_nil(f.files["MapProjects/arena/diffuse/sq_0_0.png"])
		assert.is_not_nil(f.files["MapProjects/arena/diffuse/sq_1_1.png"])
	end)

	it("misses the splat normals only of a map that has them", function()
		for record, wanted in pairs({
			['{ textures = {}, detail = "detail.png" }'] = false,
			['{ textures = { [1] = "normals.png" } }'] = { "dnts" },
		}) do
			local f = saved("arena")
			addGround(f)
			f.environment.gl.TextureInfo = function() end
			local path = "MapProjects/arena/project.lua"
			f.files[path] = f.files[path]:gsub("map = {", "map = { dnts = " .. record .. ",", 1)
			assert.is_true((f.project.loadHere("arena")))
			finishLoad(f)
			assert.are.same(wanted or nil, f.project.lastLoadProblems())
		end
	end)

	it("leaves the grass edit mode as it was", function()
		for _, wasEditing in ipairs({ false, true }) do
			local f = fixture(MAP_SIZE)
			local editing = wasEditing
			f.environment.WG.grassgl4 = {
				hasGrass = function()
					return true
				end,
				isEditMode = function()
					return editing
				end,
				clearGrass = function()
					editing = true
				end,
				disableEditMode = function()
					editing = false
				end,
			}
			f.project.clearLayers()
			assert.are.equal(wasEditing, editing)
		end
	end)

	it("remembers the copy of the replaced map until something else replaces the map", function()
		local f = saved("_transform/source")
		saveScratch(f, "_transform/staged")
		assert.is_nil(f.project.replacedCopy())
		assert.is_true((f.project.loadHere("_transform/staged", { replacedCopy = "_transform/source" })))
		assert.are.equal("_transform/source", f.project.replacedCopy())
		f.project.clearLayers()
		assert.is_nil(f.project.replacedCopy())
	end)

	it("keeps the copy while the map is read for a mirror that does not go through", function()
		local f = fixture(MAP_SIZE)
		addGround(f)
		local function capture(slug, ground)
			f.codec.encodeGray16 = function()
				return ground
			end
			saveScratch(f, slug)
		end
		local function mirror()
			capture("_transform/staged", "mirrored")
			assert.is_true((f.project.loadHere("_transform/staged", { replacedCopy = "_transform/source" })))
			finishLoad(f)
			assert.are.equal("mirrored", f.ground)
		end
		capture("_transform/source", "first")
		mirror()
		capture("_transform/source", "second")
		assert.are.equal("_transform/source", f.project.replacedCopy())
		assert.is_true((f.project.loadHere("_transform/source")))
		finishLoad(f)
		assert.are.equal("first", f.ground)

		capture("_transform/source", "third")
		mirror()
		assert.is_true((f.project.loadHere("_transform/source")))
		finishLoad(f)
		assert.are.equal("third", f.ground)
	end)

	it("leaves the map alone when the copy of it is not there", function()
		local f = saved("_transform/staged")
		assert.is_false((f.project.loadHere("_transform/staged", { replacedCopy = "_transform/source" })))
		assert.are.same({}, f.messages)
		assert.is_nil(f.project.loadProgress())
	end)

	it("refuses a project of another size, and one that is not there", function()
		local f = saved("arena")
		f.environment.Game.mapSizeX = 2048
		assert.is_false((f.project.loadHere("arena")))
		assert.is_false((f.project.loadHere("nowhere")))
		assert.are.same({}, f.messages)
	end)

	it("takes units away only in an editor session, as a normal game would end", function()
		for _, sandbox in ipairs({ "0", "1" }) do
			local f = saved("arena")
			local cleared = false
			f.modOptions.editor_sandbox = sandbox
			f.environment.WG.UnitPlacerTool = {
				clearAll = function()
					cleared = true
				end,
			}
			f.project.clearLayers()
			assert.are.equal(sandbox == "1", cleared)
		end
	end)
end)

describe("map project autosave", function()
	it("prunes old snapshots but spares the newest of each project for longer", function()
		local f = fixture()
		local day = 86400
		local now = 100 * day
		local entries = {
			{ slug = "_autosave/a-1", autosave_base = "a", autosave_stamp = now - 1 * day },
			{ slug = "_autosave/a-2", autosave_base = "a", autosave_stamp = now - 5 * day },
			{ slug = "_autosave/b-1", autosave_base = "b", autosave_stamp = now - 5 * day },
			{ slug = "_autosave/b-2", autosave_base = "b", autosave_stamp = now - 12 * day },
			{ slug = "_autosave/c-1", autosave_base = "c", autosave_stamp = now - 11 * day },
		}
		local doomed = f.project.autosavePrunePlan(entries, now, 3, 10)
		table.sort(doomed)
		-- a-2 is old and not a's newest; b-1 is b's newest and inside 10 days;
		-- b-2 is old; c-1 is c's newest but past 10 days.
		assert(#doomed == 3, "expected 3 doomed, got " .. #doomed)
		assert(doomed[1] == "_autosave/a-2" and doomed[2] == "_autosave/b-2" and doomed[3] == "_autosave/c-1")
	end)

	it("a snapshot records its origin and leaves the Save target and manual receipt alone", function()
		local f = fixture()
		local accepted, receipt = f.project.save("campaign/arena")
		assert(accepted)
		f.pump()
		assert(f.project.current() == "campaign/arena")
		local ok = f.project.autosaveNow(true)
		assert(ok, "autosave refused")
		local step, _, _, kind = f.project.saveProgress()
		assert(step and kind == "autosave")
		f.pump()
		assert(f.project.current() == "campaign/arena", "autosave must not become the Save target")
		assert(f.project.lastSave() == receipt, "autosave must not replace the manual receipt")
		local last = f.project.lastAutosave()
		assert(
			last and last.ok and last.slug:match("^_autosave/arena%-%d%d%d%d%d%d%d%d%d%d%d%d$"),
			tostring(last and last.slug)
		)
		local manifest = f.files["MapProjects/" .. last.slug .. "/project.lua"]
		assert(manifest and manifest:find('autosave_of = "campaign/arena"', 1, true))
		local list = f.project.listAutosaves()
		assert(#list == 1 and list[1].slug == last.slug and list[1].autosave_of == "campaign/arena")
		assert(list[1].folder == "" and list[1].autosave_base == "arena" and list[1].autosave_stamp > 0)
		-- The same minute again is refused rather than overwritten.
		local again, why = f.project.autosaveNow(true)
		assert(again == false, "a second snapshot in the same minute must be refused")
		assert(why == "a snapshot for this minute exists", tostring(why))
	end)
end)

-- The pointer is how a MAP TRANSFORM restart tells the next session to replay
-- the recorded sections onto the new canvas. The heightmap is its only
-- consumer and the only layer not already rewritten on disk, so if the
-- transform goes missing here the masks still turn and the terrain is quietly
-- stretched corner to corner instead, with nothing logged. That is exactly
-- what a dropped `%s` in the format string did (string.format ignores an
-- argument with no specifier), so the block is asserted rather than trusted.
describe("map transform pointer", function()
	local function writePointerOf(f)
		local openProject = upvalue(f.project.openStaged, "openProject")
		return upvalue(openProject, "writePointer")
	end

	it("carries the transform block through to the pointer file", function()
		local f = fixture()
		local ok = writePointerOf(f)({
			path = "MapProjects/_transform/staged/",
			size_x = 10,
			size_z = 8,
			phase = 0,
			phases = 0,
			transform = {
				src_x = 8,
				src_z = 10,
				fill_height = 120.5,
				placements = {
					{ rot = 90, mirrorX = false, mirrorZ = false, fit = "stretch", anchorX = 0, anchorZ = 0 },
				},
			},
		})
		assert(ok, "the pointer was not written")
		local text = f.files["Terraform Brush/pending_project.lua"]
		assert(text, "no pointer file")
		local pointer = assert(loadstring(text))()
		assert.is_not_nil(pointer.transform)
		assert.are.equal(8, pointer.transform.src_x)
		assert.are.equal(10, pointer.transform.src_z)
		assert.are.equal(1, #pointer.transform.placements)
		assert.are.equal(90, pointer.transform.placements[1].rot)
		assert.are.equal("stretch", pointer.transform.placements[1].fit)
		assert.are.equal(120.5, pointer.transform.fill_height)
		assert.is_nil(pointer.transform.placements[1].half)
	end)

	it("says which half of the map a mirror takes", function()
		local f = fixture()
		writePointerOf(f)({
			path = "MapProjects/_transform/staged/",
			size_x = 8,
			size_z = 8,
			phase = 0,
			phases = 0,
			transform = { src_x = 8, src_z = 8, placements = { { half = "nw", evenSeam = true }, { half = "e" } } },
		})
		local pointer = assert(loadstring(f.files["Terraform Brush/pending_project.lua"]))()
		local placements = pointer.transform.placements
		assert.are.same({ "nw", true }, { placements[1].half, placements[1].evenSeam })
		assert.are.same({ "e", false }, { placements[2].half, placements[2].evenSeam })
	end)

	it("writes no transform key for an ordinary load", function()
		local f = fixture()
		writePointerOf(f)({ path = "MapProjects/arena/", size_x = 12, size_z = 12, phase = 0, phases = 0 })
		local pointer = assert(loadstring(f.files["Terraform Brush/pending_project.lua"]))()
		assert.is_nil(pointer.transform)
		assert.are.equal("MapProjects/arena/", pointer.path)
	end)
end)

-- The SURFACE painter is a user widget, which the sandbox keeps to files under
-- LuaUI/, so the mask reaches a project folder through a staging folder.
describe("map project SURFACE mask staging", function()
	local STAGE = "LuaUI/Config/TilesetSurface/project_stage/"

	local function findUpvalue(fn, wanted, seen)
		seen = seen or {}
		if seen[fn] then
			return nil
		end
		seen[fn] = true
		for index = 1, 60 do
			local name, value = debug.getupvalue(fn, index)
			if not name then
				break
			end
			if name == wanted then
				return value
			end
			if type(value) == "function" then
				local found = findUpvalue(value, wanted, seen)
				if found ~= nil then
					return found
				end
			end
		end
	end

	local function surfacePhase(f)
		for _, p in ipairs(findUpvalue(f.widget.DrawScreenPost, "LOAD_PHASES")) do
			if p.name == "surface" then
				return p.run
			end
		end
		error("no surface load phase")
	end

	local function painter(f, v4)
		local api = {
			saved = {},
			hasMaskState = function()
				return true
			end,
			saveMask = nil,
			isSavePending = function()
				return false
			end,
			getPersist = function()
				return { biome = "osemo" }
			end,
		}
		api.saveMask = function(path)
			api.saved[#api.saved + 1] = path
			f.files[path] = "mask"
			if v4 then
				f.files[(path:gsub("%.png$", "_v4.png"))] = "mask4"
			end
			return true
		end
		f.environment.WG.SurfacePainter = api
		return api
	end

	it("saves through the stage into the project, and a stale staged _v4 never rides along", function()
		for _, v4 in ipairs({ false, true }) do
			local f = fixture()
			local api = painter(f, v4)
			f.steps.surface.entry.run = f.steps.surface.original
			f.files[STAGE .. "surface_v4.png"] = "stale"
			local _, receipt = f.project.save("arena")
			f.pump()
			assert(receipt.ok and receipt.uploadReady)
			assert.are.equal(STAGE .. "surface.png", api.saved[1])
			assert.are.equal("mask", f.files["MapProjects/arena/surface.png"])
			assert.are.equal(v4 and "mask4" or nil, f.files["MapProjects/arena/surface_v4.png"])
			assert.is_nil(f.files[STAGE .. "surface.png"])
			assert.is_nil(f.files[STAGE .. "surface_v4.png"])
			assert(f.files["MapProjects/arena/project.lua"]:find('file = "surface.png"', 1, true))
		end
	end)

	it("loads the project mask from the stage, its _v4 sibling with it, and clears the stage", function()
		for _, v4 in ipairs({ false, true }) do
			local f = fixture()
			local api = painter(f, v4)
			local pending
			api.loadMask = function(path)
				pending = path
				return true
			end
			api.isLoadPending = function()
				return false
			end
			api.getLoadResult = function()
				return "ok"
			end
			local seenMain, seenV4
			local phase = surfacePhase(f)
			local loadOk = findUpvalue(phase, "loadOk")
			for index = 1, 60 do
				local name = debug.getupvalue(loadOk, index)
				if name == "loadJob" then
					debug.setupvalue(loadOk, index, {
						dir = "MapProjects/arena/",
						manifest = { sections = { surface = { file = "surface.png", bytes = 4 } } },
						loaded = {},
						skipped = {},
						missingWarned = {},
					})
					break
				end
			end
			f.files["MapProjects/arena/surface.png"] = "mask"
			f.files["MapProjects/arena/surface_v4.png"] = v4 and "mask4" or nil
			f.files[STAGE .. "surface_v4.png"] = "stale"
			local c = {}
			assert.is_false(phase(c))
			assert.are.equal(STAGE .. "surface.png", pending)
			seenMain, seenV4 = f.files[STAGE .. "surface.png"], f.files[STAGE .. "surface_v4.png"]
			assert.are.equal("mask", seenMain)
			assert.are.equal(v4 and "mask4" or nil, seenV4)
			assert.is_true(phase(c))
			assert.is_nil(f.files[STAGE .. "surface.png"])
			assert.is_nil(f.files[STAGE .. "surface_v4.png"])
			assert.are.equal("mask", f.files["MapProjects/arena/surface.png"])
		end
	end)
end)
