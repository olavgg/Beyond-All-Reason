local Generator = require("modules/worldgen/generator")
local Landscapes = require("modules/worldgen/landscapes")
local Noise = require("modules/worldgen/noise")
local Refine = require("modules/worldgen/refine")
local Scenery = require("modules/worldgen/scenery")
local Symmetry = require("modules/worldgen/symmetry")
local Themes = require("modules/worldgen/themes")

local SIZE = 4096 -- elmos
local CELLS = 64
local FINE_CELLS = 136 -- more than a draft has, so the world repeats a draft as in the game
local CELL = SIZE / CELLS
local SYMMETRIES = { "none", "rot180", "mirrorx", "mirrorz", "quad", "rot90" }
-- what tanks manage: rise over run, and the depth they still wade through
local TANK_SLOPE = 0.6
local TANK_DEPTH = 22
local BUMPS = 30 -- elmos the fine ground adds to the coarse one at most

local function pause() end

local function stoppedClock()
	return 0
end

---@return WorldgenWorld
local function newWorld(settings, options)
	local recipe = { sizeX = SIZE, sizeZ = SIZE, landscape = "hills", seed = 7 }
	for key, value in pairs(settings or {}) do
		recipe[key] = value
	end
	options = options or { cells = CELLS }
	options.clock = stoppedClock
	local job = Generator.start(recipe, options)
	assert.is_true(job:step(1), job.failure)
	assert.is_nil(job.failure)
	return job.world ---@as WorldgenWorld
end

---The largest difference between a cell and the cells it is copied to.
local function asymmetry(world, field)
	local largest = 0
	for t = 2, #world.grid.symmetry.transforms do
		local partners = world.grid.partners[t]
		for index = 1, #field do
			largest = math.max(largest, math.abs(field[index] - field[partners[index]]))
		end
	end
	return largest
end

local function distanceTo(list, x, z, except)
	local nearest = math.huge
	for _, entry in ipairs(list) do
		if entry ~= except then
			nearest = math.min(nearest, math.sqrt((entry.x - x) ^ 2 + (entry.z - z) ^ 2))
		end
	end
	return nearest
end

---How far the worst entry of a list is from having a counterpart on every other side.
local function lopsidedness(world, list)
	local grid = world.grid
	local worst = 0
	for _, transform in ipairs(grid.symmetry.transforms) do
		for _, entry in ipairs(list) do
			local x, z = Symmetry.apply(transform, entry.x - grid.halfX, entry.z - grid.halfZ)
			worst = math.max(worst, distanceTo(list, x + grid.halfX, z + grid.halfZ))
		end
	end
	return worst
end

local function cellAt(grid, x, z)
	return math.floor(z / grid.cell + 0.5) * grid.countX + math.floor(x / grid.cell + 0.5) + 1
end

local function tankReaches(world, from, to)
	local grid, height = world.grid, world.height
	local countX = grid.countX
	local target = cellAt(grid, to.x, to.z)
	local waiting = { cellAt(grid, from.x, from.z) }
	local seen = { [waiting[1]] = true }
	local visited = 0
	while visited < #waiting do
		visited = visited + 1
		local index = waiting[visited]
		if index == target then
			return true
		end
		local column = (index - 1) % countX
		for _, offset in ipairs({ -1, 1, -countX, countX }) do
			local other = index + offset
			local sameRow = math.abs((other - 1) % countX - column) <= 1
			if
				height[other]
				and sameRow
				and not seen[other]
				and height[other] > -TANK_DEPTH
				and math.abs(height[other] - height[index]) < TANK_SLOPE * grid.cell
			then
				seen[other] = true
				waiting[#waiting + 1] = other
			end
		end
	end
	return false
end

describe("world generator", function()
	for _, landscape in ipairs(Landscapes.list) do
		describe(landscape.id, function()
			local world ---@type WorldgenWorld

			setup(function()
				world = newWorld({ landscape = landscape.id })
			end)

			it("has a finite height everywhere", function()
				assert.are.equal(world.grid.countX * world.grid.countZ, #world.height)
				for index = 1, #world.height do
					local height = world.height[index]
					assert.is_true(height == height and math.abs(height) < 5000)
				end
			end)

			it("puts as much of the map under water as asked", function()
				-- raised starts, tracks and drained puddles shift the shore a little
				assert.near(landscape.defaults.waterLevel, world.waterShare, 0.12)
				assert.near(0.45, newWorld({ landscape = landscape.id, waterLevel = 0.45 }).waterShare, 0.15)
				assert.are.equal(0, newWorld({ landscape = landscape.id, waterLevel = 0 }).waterShare)
			end)

			it("gives both sides a level, dry start", function()
				assert.are.equal(2, #world.starts)
				for _, start in ipairs(world.starts) do
					assert.is_true(start.x > 0 and start.x < SIZE and start.z > 0 and start.z < SIZE)
					local own = world.height[cellAt(world.grid, start.x, start.z)]
					assert.is_true(own > 0)
					for _, offset in ipairs({ { CELL, 0 }, { -CELL, 0 }, { 0, CELL }, { 0, -CELL } }) do
						local other = world.height[cellAt(world.grid, start.x + offset[1], start.z + offset[2])]
						assert.near(own, other, 0.15 * CELL)
					end
				end
			end)

			if not landscape.needsLand then
				it("lets tanks drive from start to start", function()
					assert.is_true(tankReaches(world, world.starts[1], world.starts[2]))
					local fine = newWorld({ landscape = landscape.id }, { cells = FINE_CELLS })
					assert.is_true(tankReaches(fine, fine.starts[1], fine.starts[2]))
				end)
			end

			it("puts the same metal on both sides", function()
				local balance = 0
				for _, spot in ipairs(world.metal) do
					local side = (spot.x - SIZE / 2) + (spot.z - SIZE / 2) * 0.4
					balance = balance + (math.abs(side) < 1 and 0 or side < 0 and 1 or -1)
				end
				assert.is_true(#world.metal >= 6)
				assert.are.equal(0, balance)
			end)
		end)
	end

	it("makes the same world again from the same recipe", function()
		assert.are.same(newWorld({ seed = 11 }).height, newWorld({ seed = 11 }).height)
	end)

	it("makes another world from another seed", function()
		assert.are_not.same(newWorld({ seed = 11 }).height, newWorld({ seed = 12 }).height)
	end)

	for _, symmetry in ipairs(SYMMETRIES) do
		it("gives every side the same ground with " .. symmetry, function()
			local world = newWorld({ symmetry = symmetry, landscape = "mountains" })
			assert.are.equal(symmetry, world.grid.symmetry.id)
			assert.are.equal(0, asymmetry(world, world.height))
			assert.are.equal(0, asymmetry(world, world.worn))
		end)

		it("gives every side the same starts, metal, vents and trees with " .. symmetry, function()
			local world = newWorld({ symmetry = symmetry, landscape = "river", perSide = 2, scenery = 0.2 })
			local features = Scenery.place(world, Themes.get("grassland"), pause)
			local sides = #world.grid.symmetry.transforms
			assert.are.equal(symmetry == "none" and 4 or 2 * sides, #world.starts)
			assert.is_true(#world.vents >= sides)
			assert.near(0, lopsidedness(world, world.starts), 0.1)
			-- one spot stands for all images of a place next to the border
			assert.is_true(lopsidedness(world, world.metal) < 24)
			assert.near(0, lopsidedness(world, world.vents), 0.1)
			assert.is_true(#features > 10)
			assert.near(0, lopsidedness(world, features), 1.5)
		end)
	end

	it("keeps lanes from cutting through the bases", function()
		for _, settings in ipairs({
			{ landscape = "canyons", symmetry = "quad", perSide = 2, seed = 1 },
			{ landscape = "mountains", symmetry = "quad", sizeZ = 6144, seed = 1 },
			{ landscape = "mountains", symmetry = "quad", sizeZ = 6144, seed = 5 },
		}) do
			for _, cells in ipairs({ 96, FINE_CELLS }) do
				local world = newWorld(settings, { cells = cells })
				local grid = world.grid
				for _, start in ipairs(world.starts) do
					local lowest, highest = math.huge, -math.huge
					for offsetX = -128, 128, 64 do
						for offsetZ = -128, 128, 64 do
							local height = world.height[cellAt(grid, start.x + offsetX, start.z + offsetZ)]
							lowest, highest = math.min(lowest, height), math.max(highest, height)
						end
					end
					assert.is_true(highest - lowest < 25)
				end
			end
		end
	end)

	it("uses the length of a map that is not square", function()
		for _, symmetry in ipairs({ "rot180", "mirrorx" }) do
			local world = newWorld({ symmetry = symmetry, sizeX = 4 * SIZE })
			assert.is_true(math.abs(world.starts[1].x - world.starts[2].x) > 2 * SIZE)
		end
	end)

	it("keeps the two starts of a map without sides apart", function()
		for seed = 1, 6 do
			local world = newWorld({ symmetry = "none", seed = seed })
			assert.are.equal(2, #world.starts)
			local first, second = assert(world.starts[1]), assert(world.starts[2])
			assert.is_true(math.sqrt((first.x - second.x) ^ 2 + (first.z - second.z) ^ 2) > SIZE / 2)
		end
	end)

	it("gives each start on a crowded map metal of its own", function()
		for _, settings in ipairs({
			{ landscape = "islands", symmetry = "quad", sizeZ = 6144, seed = 3 },
			{ landscape = "islands", symmetry = "quad", sizeZ = 6144, seed = 5 },
			{ landscape = "mountains", symmetry = "none", sizeX = 2048, sizeZ = 2048, seed = 3 },
		}) do
			settings.perSide = 8
			local world = newWorld(settings)
			for _, spot in ipairs(world.metal) do
				assert.is_true(distanceTo(world.metal, spot.x, spot.z, spot) > 100)
			end
		end
	end)

	it("puts everything where the preview showed it", function()
		for _, landscape in ipairs({ "canyons", "islands" }) do
			local settings = { landscape = landscape, perSide = 2, seed = 1 }
			local preview = newWorld(settings, { draft = true })
			local world = newWorld(settings, { cells = 192 })
			for _, kind in ipairs({ "starts", "metal", "vents" }) do
				assert.are.equal(#preview[kind], #world[kind])
				for _, entry in ipairs(preview[kind]) do
					assert.is_true(distanceTo(world[kind], entry.x, entry.z) < 90)
				end
			end
		end
	end)

	it("turns a map that is not square by half a turn when a quarter turn was asked for", function()
		local world = newWorld({ symmetry = "rot90", sizeZ = SIZE / 2 })
		assert.are.equal("rot180", world.grid.symmetry.id)
	end)

	for _, symmetry in ipairs({ "rot180", "mirrorx", "quad", "rot90" }) do
		it("blends the sides of " .. symmetry .. " into each other without a step", function()
			local grid = Symmetry.newGrid(SIZE, SIZE, CELL, Symmetry.get(symmetry, SIZE, SIZE))
			local noise = Noise.newNoise(3)
			local field = {}
			for index = 1, grid.countX * grid.countZ do
				local column = (index - 1) % grid.countX
				field[index] = Noise.fbm(noise, column / 40, (index - 1 - column) / grid.countX / 40, 1, 0.5)
			end
			Symmetry.symmetrize(grid, Symmetry.blendWeights(grid, 700), field, 0)
			local largest = 0
			for index = 1, #field - grid.countX do
				if index % grid.countX ~= 0 then
					largest = math.max(largest, math.abs(field[index] - field[index + 1]))
				end
				largest = math.max(largest, math.abs(field[index] - field[index + grid.countX]))
			end
			-- the raw noise changes by 0.05 per cell, two unrelated sides differ by up to 1
			assert.is_true(largest < 0.2)
		end)
	end

	it("evens out what differs between the sides", function()
		local grid = Symmetry.newGrid(SIZE, SIZE, CELL, Symmetry.get("rot180", SIZE, SIZE))
		local field = {}
		for index = 1, grid.countX * grid.countZ do
			field[index] = index <= grid.countX * CELLS / 2 and 10 or 20
		end
		Symmetry.average(grid, field)
		assert.near(15, field[1], 0.01)
		assert.near(15, field[#field], 0.01)
	end)

	it("places as many starts per side as asked", function()
		local world = newWorld({ perSide = 3 })
		local perSide = {}
		for _, start in ipairs(world.starts) do
			perSide[start.side] = (perSide[start.side] or 0) + 1
		end
		assert.are.same({ 3, 3 }, perSide)
	end)

	it("leaves out starts that a small map has no room for", function()
		local world = newWorld({ sizeX = 2048, sizeZ = 2048, perSide = 8 })
		assert.is_true(#world.starts >= 2 and #world.starts < 16)
		for n, start in ipairs(world.starts) do
			for other = n + 1, #world.starts do
				local apart = math.sqrt((start.x - world.starts[other].x) ^ 2 + (start.z - world.starts[other].z) ^ 2)
				assert.is_true(apart > 400)
			end
		end
	end)

	it("connects every quarter of a mirrored map to its neighbours", function()
		for seed = 1, 4 do
			local world = newWorld({ symmetry = "quad", landscape = "mountains", seed = seed })
			for n = 2, 4 do
				assert.is_true(tankReaches(world, world.starts[1], world.starts[n]))
			end
		end
	end)

	it("reports a failure instead of raising it", function()
		local job = Generator.start({ sizeX = SIZE, sizeZ = SIZE, landscape = "hills", seed = 7 }, {
			cells = CELLS,
			clock = stoppedClock,
			after = function()
				error("no room")
			end,
		})
		assert.is_true(job:step(1))
		assert.is_nil(job.world)
		assert.is_truthy(job.failure:find("no room", 1, true))
	end)
end)

describe("world generator heights", function()
	local world ---@type WorldgenWorld
	local columns ---@type number[][]

	setup(function()
		world = newWorld({ landscape = "mountains" })
		columns = Refine.heights(world, 32, pause)
	end)

	it("covers the map including its far edges", function()
		assert.are.equal(SIZE / 32 + 1, #columns)
		for _, column in ipairs(columns) do
			assert.are.equal(SIZE / 32 + 1, #column)
		end
	end)

	it("follows the coarse ground", function()
		local grid = world.grid
		for column = 1, #columns, CELL / 32 do
			for row = 1, #columns, CELL / 32 do
				local coarse = world.height[cellAt(grid, (column - 1) * 32, (row - 1) * 32)]
				assert.near(coarse, columns[column][row], BUMPS)
			end
		end
	end)

	it("keeps the sides equal", function()
		local count = #columns
		for column = 1, count, 5 do
			for row = 1, count, 5 do
				assert.near(columns[column][row], columns[count + 1 - column][count + 1 - row], 0.01)
			end
		end
	end)
end)

describe("world generator scenery", function()
	local world ---@type WorldgenWorld
	local features ---@type WorldgenFeature[]
	local forest ---@type WorldgenField

	setup(function()
		world = newWorld({ landscape = "river", scenery = 1 })
		features, forest = Scenery.place(world, Themes.get("grassland"), pause)
	end)

	it("grows trees and rocks inside the map", function()
		assert.is_true(#features > 100)
		for _, feature in ipairs(features) do
			assert.is_true(feature.x >= 0 and feature.x <= SIZE and feature.z >= 0 and feature.z <= SIZE)
			assert.is_true(feature.heading >= 0 and feature.heading < 65536)
		end
	end)

	it("keeps out of the water and off the tracks", function()
		for index = 1, #forest do
			if world.height[index] <= 6 or world.worn[index] >= 0.3 then
				assert.are.equal(0, forest[index])
			end
		end
	end)

	it("places everything once per side", function()
		local names = {}
		for _, feature in ipairs(features) do
			names[feature.name] = (names[feature.name] or 0) + 1
		end
		for _, count in pairs(names) do
			assert.are.equal(0, count % 2)
		end
	end)

	it("leaves the ground bare when asked", function()
		local bare = newWorld({ scenery = 0 })
		assert.are.same({}, (Scenery.place(bare, Themes.get("grassland"), pause)))
	end)
end)
