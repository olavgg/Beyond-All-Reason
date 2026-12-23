-- What the editor's gadgets do with their undo history when the World Generator or a project replaces the whole map.

local MAP_SIZE = 512
local SQUARE = 8

---An editor session with the gadgets at these paths. The world holds what they change.
local function session(...)
	local world = { heights = {}, metal = {}, features = {}, units = {}, rules = {}, nextFeature = 1, nextUnit = 1 }
	world.sent = {}
	-- the engine takes destroyed objects off its lists in the next sim frame, so not while paused
	local function destroy(objects, id)
		if world.paused then
			objects[id].isDead = true
		else
			objects[id] = nil
		end
	end
	local function key(x, z)
		return x .. ":" .. z
	end
	local function noop() end
	local calls = {
		IsCheatingEnabled = function()
			return true
		end,
		GetGlobalLos = function()
			return true
		end,
		GetPlayerInfo = function()
			return "me", true, false, 0, 0
		end,
		GetModOptions = function()
			return {}
		end,
		GetGameFrame = function()
			return 0
		end,
		GetGameRulesParam = function(name)
			return world.rules[name]
		end,
		SetGameRulesParam = function(name, value)
			world.rules[name] = value
		end,
		GetGroundHeight = function(x, z)
			return world.heights[key(x, z)] or 0
		end,
		GetGroundOrigHeight = function()
			return 0
		end,
		SetHeightMap = function(x, z, height)
			world.heights[key(x, z)] = height
		end,
		SetHeightMapFunc = function(change)
			change()
		end,
		GetMetalAmount = function(x, z)
			return world.metal[key(x, z)] or 0
		end,
		SetMetalAmount = function(x, z, amount)
			world.metal[key(x, z)] = math.min(amount, 255)
		end,
		GetTeamInfo = function(team)
			return team
		end,
		GetAllUnits = function()
			local ids = {}
			for id in pairs(world.units) do
				ids[#ids + 1] = id
			end
			return ids
		end,
		CreateUnit = function(def, x, y, z)
			local id = world.nextUnit
			world.nextUnit = id + 1
			world.units[id] = { def = def, x = x, y = y, z = z }
			return id
		end,
		DestroyUnit = function(id)
			destroy(world.units, id)
		end,
		GetUnitIsDead = function(id)
			return world.units[id] and world.units[id].isDead or false
		end,
		ValidUnitID = function(id)
			return world.units[id] ~= nil
		end,
		GetUnitDefID = function(id)
			return world.units[id].def
		end,
		GetUnitPosition = function(id)
			local unit = assert(world.units[id])
			return unit.x, unit.y, unit.z
		end,
		GetUnitsInRectangle = function()
			return {}
		end,
		GetAllFeatures = function()
			local ids = {}
			for id in pairs(world.features) do
				ids[#ids + 1] = id
			end
			return ids
		end,
		CreateFeature = function(name, x, y, z)
			local id = world.nextFeature
			world.nextFeature = id + 1
			world.features[id] = { name = name, x = x, y = y, z = z }
			return id
		end,
		DestroyFeature = function(id)
			destroy(world.features, id)
		end,
		GetFeaturesInRectangle = function()
			return table.keys(world.features)
		end,
		GetFeaturePosition = function(id)
			local feature = assert(world.features[id])
			return feature.x, feature.y, feature.z
		end,
		GetFeatureDefID = function()
			return 1
		end,
		GetFeatureHeading = function()
			return 0
		end,
		GetFeatureRotation = function()
			return 0, 0, 0
		end,
	}
	local environment = setmetatable({
		gadget = {},
		GG = {},
		BAR = {
			Utilities = {
				Gametype = {
					IsSinglePlayer = function()
						return true
					end,
				},
			},
		},
		gadgetHandler = {
			IsSyncedCode = function()
				return true
			end,
			UpdateCallIn = noop,
			RemoveCallIn = noop,
		},
		SendToUnsynced = function(name, value)
			world.sent[name] = value
		end,
		UnitDefs = { { name = "tank", customParams = {} } },
		UnitDefNames = { tank = { id = 1 } },
		FeatureDefs = { { name = "tree", customParams = {} } },
		FeatureDefNames = { tree = { id = 1 } },
		Game = {
			mapSizeX = MAP_SIZE,
			mapSizeZ = MAP_SIZE,
			squareSize = SQUARE,
			metalMapSquareSize = 16,
			extractorRadius = 90,
		},
		Spring = setmetatable(calls, {
			__index = function()
				return noop
			end,
		}),
	}, { __index = _G })
	environment.VFS = {
		Include = function(path)
			return VFS.Include(path, environment)
		end,
	}
	local gadgets = {}
	for index, path in ipairs({ ... }) do
		environment.gadget = {}
		require(path, environment)
		gadgets[index] = environment.gadget
	end
	world.send = function(message)
		for _, gadget in ipairs(gadgets) do
			gadget:RecvLuaMsg(message, 0)
		end
	end
	---@return number
	world.heightAt = function(x, z)
		return world.heights[key(x, z)]
	end
	---@param objects table<integer, { isDead: boolean? }>
	---@return integer
	world.countAlive = function(objects)
		return table.count(table.filterTable(objects, function(object)
			return not object.isDead
		end))
	end
	world.metalSum = function()
		local sum = 0
		for _, amount in pairs(world.metal) do
			sum = sum + amount
		end
		return sum
	end
	return world
end

---Sends a whole map of one height, without the message that ends an import.
local function importFlat(world, height)
	local column = (" " .. height):rep(MAP_SIZE / SQUARE + 1)
	for x = 0, MAP_SIZE, SQUARE do
		world.send("$terraform_import$" .. x .. column)
	end
end

describe("editor objects destroyed in a paused game", function()
	it("are no features any more for a save, and for one undo of two clearings", function()
		local world = session("luarules/gadgets/cmd_feature_placer")
		world.send("$feature_load$one|tree 100 100 0")
		world.send("$feature_save$")
		assert.are.equal(1, world.sent.feature_save_end)

		world.paused = true
		world.send("$feature_clearall$")
		world.send("$feature_save$")
		assert.are.equal(0, world.sent.feature_save_end)
		world.send("$feature_clearall$")
		world.send("$feature_undo$")
		world.send("$feature_undo$")
		assert.are.equal(1, world.countAlive(world.features))
	end)

	it("are no features any more for a save when a pasted clone took their place", function()
		local world = session("luarules/gadgets/cmd_clone_tool", "luarules/gadgets/cmd_feature_placer")
		world.send("$feature_load$one|tree 100 100 0")
		world.paused = true
		world.send("$clone_features_clear$0 0 512 512")
		world.send("$clone_features$1 tree 200 0 200 0")
		world.send("$feature_save$")
		assert.are.equal(1, world.sent.feature_save_end)
	end)

	it("are no units any more for the undo of a second clearing", function()
		local world = session("luarules/gadgets/cmd_unit_placer")
		world.send("$unit_place$one|0|tank,100,100,0")
		world.paused = true
		world.send("$unit_clearall$two")
		world.send("$unit_forget$")
		world.send("$unit_clearall$three")
		world.send("$unit_place_undo$")
		assert.are.equal(0, world.countAlive(world.units))
	end)

	it("are no units any more for a save", function()
		local world = session("luarules/gadgets/cmd_map_project_units")
		world.units = { { def = 1, x = 100, y = 0, z = 100 }, { def = 1, x = 200, y = 0, z = 200, isDead = true } }
		world.send("$mpunits_export$")
		assert.are.equal(1, world.sent.mpunits_save_end)
	end)
end)

describe("editor history after the map is replaced", function()
	it("does not bring back older ground", function()
		local world = session("luarules/gadgets/cmd_terraform_brush")
		importFlat(world, 50)
		world.send("$terraform_full_restore$")
		world.send("$terraform_undo$")
		assert.is_near(50, world.heightAt(64, 64), 0.01)

		world.send("$terraform_full_restore$")
		importFlat(world, 70)
		world.send("$terraform_import_end$")
		world.send("$terraform_undo$")
		assert.is_near(70, world.heightAt(64, 64), 0.01)
		assert.are.equal(1, world.rules.tfb_import_done)
	end)

	it("does not bring back older metal", function()
		local world = session("luarules/gadgets/cmd_metal_brush")
		world.send("$metal_stamp$256 256 32 2.0 circle 0 1")
		assert.is_true(world.metalSum() > 0)
		world.send("$metal_undo$")
		assert.are.equal(0, world.metalSum())
		world.send("$metal_redo$")
		assert.is_true(world.metalSum() > 0)

		world.send("$metal_clear$")
		world.send("$metal_undo$")
		assert.are.equal(0, world.metalSum())
	end)

	it("does not bring back older features", function()
		local world = session("luarules/gadgets/cmd_feature_placer")
		world.send("$feature_load$one|tree 100 100 0")
		assert.is_not_nil(next(world.features))
		world.send("$feature_clearall$")
		world.send("$feature_undo$")
		assert.is_not_nil(next(world.features))

		world.send("$feature_clearall$")
		world.send("$feature_forget$")
		world.send("$feature_undo$")
		assert.is_nil(next(world.features))
	end)

	it("does not bring back older units", function()
		local world = session("luarules/gadgets/cmd_unit_placer")
		world.send("$unit_place$one|0|tank,100,100,0")
		assert.is_not_nil(next(world.units))
		world.send("$unit_clearall$two")
		assert.is_nil(next(world.units))
		world.send("$unit_place_undo$")
		assert.is_not_nil(next(world.units))

		world.send("$unit_clearall$three")
		world.send("$unit_forget$")
		world.send("$unit_place_undo$")
		assert.is_nil(next(world.units))
	end)

	it("does not bring back the ground under a pasted clone", function()
		local world = session("luarules/gadgets/cmd_clone_tool")
		local function paste(height)
			world.send("$clone_tbegin$64 64 8 8 2 2")
			world.send(("$clone_tgrid$0 2 %d %d %d %d"):format(height, height, height, height))
			world.send("$clone_tend$")
		end
		paste(90)
		assert.is_near(90, world.heightAt(64, 64), 0.01)
		world.send("$clone_undo$")
		assert.is_near(0, world.heightAt(64, 64), 0.01)

		paste(90)
		world.send("$clone_forget$")
		world.send("$clone_undo$")
		assert.is_near(90, world.heightAt(64, 64), 0.01)
	end)
end)
