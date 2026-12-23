-- Every tool of the map editor tells the project when it changes the map.

local SpecEnv = VFS.Include("spec/support/spec_env.lua")

local MAP_SIZE = 1024
local MIDDLE = MAP_SIZE / 2
local LEFT, RIGHT = 1, 3 -- mouse buttons

---A session with one tool in it, whose mouse is over `x, z`. `edits` counts what the project hears about.
local function session(widgetPath, overrides)
	local world = { x = MIDDLE, z = MIDDLE, edits = 0 }
	local env
	env = SpecEnv.new({
		widget = {},
		widgetHandler = { RegisterGlobal = function() end },
		WG = {
			MapProject = {
				markDirty = function()
					world.edits = world.edits + 1
				end,
			},
		},
		GL = {},
		gl = { DeleteList = function() end },
		Game = { mapSizeX = MAP_SIZE, mapSizeZ = MAP_SIZE, squareSize = 8, gameSpeed = 30 },
		Spring = {
			Echo = function() end,
			IsCheatingEnabled = function()
				return true
			end,
			GetGameFrame = function()
				return 1
			end,
			GetGroundHeight = function()
				return 0
			end,
			GetGroundNormal = function()
				return 0, 1, 0, 0
			end,
			GetModOptions = function()
				return { startpos_max_slope = 1 }
			end,
			GetMapOptions = function()
				return { blank_map_x = 1 }
			end,
			GetActiveCommand = function() end,
			SendLuaRulesMsg = function() end,
		},
		includes = {
			["luaui/Include/tf_world_tool.lua"] = {
				cursor = function()
					return world.x, world.z, 1
				end,
			},
			["common/mapinfo_read.lua"] = function()
				return function() end
			end,
		},
	})
	for name, fields in pairs(overrides or {}) do
		for key, value in pairs(fields) do
			env[name][key] = value
		end
	end
	SpecEnv.include(env, widgetPath)
	env.widget:Initialize()
	world.WG = env.WG
	world.click = function(button)
		env.widget:MousePress(0, 0, button)
		env.widget:MouseRelease(0, 0, button)
	end
	---@return integer edits What the project heard about while `change` ran.
	world.editsOf = function(change, ...)
		local before = world.edits
		change(...)
		return world.edits - before
	end
	return world
end

describe("map project hears about", function()
	it("decals that are removed", function()
		local decals = { true, true }
		local world = session("luaui/Widgets/cmd_decal_placer.lua", {
			Spring = {
				GetAllGroundDecals = function()
					return table.keys(decals)
				end,
				GetGroundDecalMiddlePos = function(id)
					return id == 1 and MIDDLE or 0, MIDDLE
				end,
				DestroyGroundDecal = function(id)
					local isThere = decals[id] ~= nil
					decals[id] = nil
					return isThere
				end,
			},
		})
		world.WG.DecalPlacer.setMode("remove")
		assert.are.equal(1, world.editsOf(world.click, RIGHT))
		assert.is_nil(decals[1])
		assert.are.equal(0, world.editsOf(world.click, RIGHT))
		assert.are.equal(1, world.editsOf(world.WG.DecalPlacer.clearAll))
		assert.is_nil(decals[2])
	end)

	it("lights that are taken back and made again", function()
		local world = session("luaui/Widgets/cmd_light_placer.lua")
		world.WG.lightsgl4 = {
			AddPointLight = function()
				return 1
			end,
			RemoveLight = function() end,
		}
		local lights = world.WG.LightPlacer
		lights.addLights({ { x = MIDDLE, z = MIDDLE, def = { type = "point" } } })
		assert.are.equal(1, lights.getPlacedCount())
		assert.are.equal(1, world.editsOf(lights.undo))
		assert.are.equal(0, lights.getPlacedCount())
		assert.are.equal(1, world.editsOf(lights.redo))
		assert.are.equal(1, lights.getPlacedCount())
		lights.undo()
		assert.are.equal(0, world.editsOf(lights.undo))
	end)

	it("start positions and boxes", function()
		local world = session("luaui/Widgets/cmd_startpos_tool.lua")
		local starts = world.WG.StartPosTool
		starts.activate("express")
		assert.are.equal(1, world.editsOf(world.click, LEFT))
		assert.are.equal(1, world.editsOf(starts.cyclePositionRole, 1, 1, { "front" }))
		assert.are.equal(1, world.editsOf(world.click, RIGHT))
		assert.are.equal(0, world.editsOf(world.click, RIGHT))

		starts.setSubMode("startbox")
		for _, corner in ipairs({ { 0, 0 }, { 400, 0 }, { 400, 400 } }) do
			world.x, world.z = corner[1], corner[2]
			assert.are.equal(0, world.editsOf(starts.addStartboxVertex, world.x, world.z))
		end
		assert.are.equal(1, world.editsOf(starts.finishStartbox))
		assert.is_true(world.editsOf(starts.clearAllStartboxes) > 0)
	end)

	it("grass that is painted and undone", function()
		local density = 0
		local world = session("luaui/Widgets/cmd_grass_brush.lua")
		world.WG.grassgl4 = {
			isEditMode = function()
				return true
			end,
			getConfig = function()
				return { patchResolution = 32, mapSizeX = MAP_SIZE, mapSizeZ = MAP_SIZE }
			end,
			getDensityAt = function()
				return density
			end,
			setDensityAt = function(_, _, value)
				density = value
			end,
		}
		local grass = world.WG.GrassBrush
		grass.activate("fill")
		assert.are.equal(1, world.editsOf(world.click, LEFT))
		assert.is_true(density > 0)
		assert.are.equal(0, world.editsOf(world.click, LEFT))
		assert.are.equal(1, world.editsOf(grass.undo))
		assert.are.equal(1, world.editsOf(grass.redo))
	end)

	it("weather that is removed", function()
		local world = session("luaui/Widgets/cmd_weather_brush.lua")
		local weather = world.WG.WeatherBrush
		weather.activate("remove")
		weather.addSpawnerRaw({ cegs = { "rain" }, x = MIDDLE, z = MIDDLE })
		assert.are.equal(1, world.editsOf(world.click, LEFT))
		assert.are.same({}, weather.getPersistentSpawners())
		assert.are.equal(0, world.editsOf(weather.clearAllPersistent))
		weather.addSpawnerRaw({ cegs = { "rain" }, x = MIDDLE, z = MIDDLE })
		assert.are.equal(1, world.editsOf(weather.clearAllPersistent))
	end)

	it("a clone that is pasted", function()
		local spawners = { { x = 64, z = 64 } }
		local world = session("luaui/Widgets/cmd_clone_tool.lua")
		world.WG.WeatherBrush = {
			getPersistentSpawners = function()
				return spawners
			end,
			addSpawnerRaw = function(spawner)
				spawners[#spawners + 1] = spawner
			end,
		}
		local clone = world.WG.CloneTool
		clone.activate()
		for _, layer in ipairs({ "terrain", "metal", "features", "splats", "surface", "grass" }) do
			clone.setLayer(layer, false)
		end
		clone.setLayer("weather", true)
		clone.setSelection(0, 0, 128, 128)
		assert.are.equal(0, world.editsOf(clone.doCopy))
		clone.startPaste()
		assert.are.equal(1, world.editsOf(world.click, LEFT))
		assert.are.equal(MIDDLE, spawners[2].x)
	end)
end)
