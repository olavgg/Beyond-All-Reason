-- Generates a whole world from a recipe: ground, start positions, metal, vents, trees and the masks the
-- ground is painted from. Pure Lua without engine calls, so it runs in unit tests.
--
-- The shape is worked out on a coarse grid (16 elmos on maps up to 16x16) and refined to the
-- heightmap at the end. The work is cut into short steps, so the game keeps running meanwhile.

local Erosion = require("modules/worldgen/erosion")
local Landscapes = require("modules/worldgen/landscapes")
local Layout = require("modules/worldgen/layout")
local Noise = require("modules/worldgen/noise")
local Symmetry = require("modules/worldgen/symmetry")

local Generator = {}

local floor = math.floor
local max = math.max
local min = math.min
local sqrt = math.sqrt
local abs = math.abs
local clamp = Noise.clamp
local lerp = Noise.lerp
local smoothstep = Noise.smoothstep
local fbm = Noise.fbm
local ridged = Noise.ridged

local MAP_UNIT = 1024 -- map sizes are whole multiples of this
local MAX_CELLS = 512 -- of the coarse grid, along the longer side
local DRAFT_CELLS = 128 -- likewise for the grid that starts, lanes and metal are planned on
local COAST_BEND = 42 -- elmos up and down
local COAST_BEND_LENGTH = 520
local SMALLEST_LAKE = 400 * 400 -- square elmos
local PUDDLE_GROUND = 3

---What to generate. Sliders run from 0 to 1.
---@class WorldgenRecipe
---@field sizeX number Map size in elmos.
---@field sizeZ number
---@field landscape string
---@field seed integer
---@field symmetry string?
---@field perSide integer? Start positions per side.
---@field hilliness number?
---@field roughness number?
---@field featureScale number?
---@field jaggedness number?
---@field waterLevel number? Share of the map under water.
---@field islandness number?
---@field erosion number?
---@field metalDensity number?
---@field scenery number? How many trees and rocks.
---@field theme string?

---@class WorldgenWorld
---@field recipe WorldgenRecipe With every setting filled in.
---@field grid WorldgenGrid
---@field height WorldgenField Ground height per cell of the coarse grid, elmos; the sea is at 0.
---@field flow WorldgenField Where water ran, 0 to 1.
---@field worn WorldgenField Tracks and start areas, 0 to 1.
---@field landscape WorldgenLandscape
---@field starts {x: number, z: number, side: integer}[] World coordinates.
---@field metal {x: number, z: number, amount: number}[]
---@field vents {x: number, z: number}[]
---@field highest number
---@field waterShare number
---@field draft WorldgenDraft
---@field forest WorldgenField? Set once the scenery is placed.
---@field features WorldgenFeature[]? Likewise.

---Fills a field on the grid from a function of the position.
local function newField(grid, valueAt, pause)
	local field = {}
	local index = 0
	for j = 0, grid.countZ - 1 do
		local z = j * grid.cell - grid.halfZ
		for i = 0, grid.countX - 1 do
			index = index + 1
			field[index] = valueAt(i * grid.cell - grid.halfX, z)
		end
		if j % 8 == 0 then
			pause()
		end
	end
	return field
end

---The noise fields a landscape is made of, see landscapes.lua.
local function buildFields(grid, landscape, recipe, input, pause)
	local seed = recipe.seed
	local octaves = floor(lerp(3, 6, recipe.roughness) + 0.5)
	local gain = lerp(0.36, 0.54, recipe.roughness)
	local wavelength = input.wavelength

	local warpNoise = Noise.newNoise(seed + 11)
	local warpFrequency = 1 / (wavelength * 0.8)
	local warpReach = wavelength * 0.22
	-- bending the coordinates turns round noise blobs into winding valleys and coasts
	local function warped(x, z)
		local wx, wz = x * warpFrequency, z * warpFrequency
		return x + fbm(warpNoise, wx, wz, 3, 0.5) * warpReach,
			z + fbm(warpNoise, wx + 71.3, wz - 38.9, 3, 0.5) * warpReach
	end

	local broadNoise = Noise.newNoise(seed + 23)
	local ridgeNoise = Noise.newNoise(seed + 37)
	local mediumNoise = Noise.newNoise(seed + 41)
	local regionNoise = Noise.newNoise(seed + 59)
	local frontNoise = Noise.newNoise(seed + 67)
	local frontLine = Symmetry.frontLine(grid.symmetry)

	local builders = {
		broad = function(x, z)
			x, z = warped(x, z)
			return fbm(broadNoise, x / wavelength, z / wavelength, octaves, gain) * 1.6
		end,
		medium = function(x, z)
			local size = wavelength * 0.2
			return fbm(mediumNoise, x / size, z / size, 3, gain) * 1.6
		end,
		ridges = function(x, z)
			x, z = warped(x, z)
			local size = wavelength * 0.62
			return ridged(ridgeNoise, x / size, z / size, octaves, gain + 0.04)
		end,
		regions = function(x, z)
			local size = wavelength * 1.9
			return fbm(regionNoise, x / size, z / size, 2, 0.5) * 1.6
		end,
		front = function(x, z)
			return fbm(frontNoise, x / (wavelength * 0.9), z / (wavelength * 0.9), 3, 0.5) * 1.6
		end,
	}

	local band = min(grid.halfX, grid.halfZ) * 0.34
	local weights = Symmetry.blendWeights(grid, band)
	local fields = {}
	for _, name in ipairs(landscape.fields) do
		local field = newField(grid, builders[name], pause)
		if name == "front" then
			Symmetry.symmetrize(grid, weights, field, 0, true)
			local bend = min(grid.halfX, grid.halfZ) * 0.3
			local straight = newField(grid, frontLine, pause)
			for index = 1, #field do
				field[index] = straight[index] + field[index] * bend
			end
		else
			Symmetry.symmetrize(grid, weights, field, name == "ridges" and 0.35 or 0)
			if name == "ridges" then
				-- the stretching can push it out of range, and landscapes take powers of it
				for index = 1, #field do
					field[index] = clamp(field[index], 0, 1)
				end
			end
		end
		fields[name] = field
		pause()
	end
	return fields
end

---Punches craters into the ground, the oldest and biggest first.
local function addCraters(grid, height, recipe, relief, pause)
	local random = Noise.newRandom(recipe.seed + 97)
	local area = grid.halfX * grid.halfZ * 4 / (1024 * 1024)
	local transforms = grid.symmetry.transforms
	local count = floor(area * lerp(1.4, 5.2, recipe.roughness) / #transforms)
	local largest = lerp(500, 1100, recipe.featureScale)
	local cell = grid.cell

	local craters = {}
	for n = 1, count do
		-- many small ones, few large ones
		local size = 110 + (largest - 110) * random() ^ 3.2
		craters[n] = {
			x = (random() * 2 - 1) * grid.halfX,
			z = (random() * 2 - 1) * grid.halfZ,
			radius = size,
			depth = size * lerp(0.2, 0.32, random()) * relief,
		}
	end
	table.sort(craters, function(a, b)
		return a.radius > b.radius
	end)

	for n, crater in ipairs(craters) do
		local reach = crater.radius * 1.9
		for t = 1, #transforms do
			local x, z = Symmetry.apply(transforms[t], crater.x, crater.z)
			local centreI, centreJ = (x + grid.halfX) / cell, (z + grid.halfZ) / cell
			local cells = reach / cell
			local firstJ, lastJ = max(0, floor(centreJ - cells)), min(grid.countZ - 1, floor(centreJ + cells) + 1)
			local firstI, lastI = max(0, floor(centreI - cells)), min(grid.countX - 1, floor(centreI + cells) + 1)

			-- the floor of a crater is level, so it needs the average ground it hit
			local sum, samples = 0, 0
			for j = firstJ, lastJ, 3 do
				for i = firstI, lastI, 3 do
					sum = sum + height[j * grid.countX + i + 1]
					samples = samples + 1
				end
			end
			local ground = sum / max(1, samples)

			for j = firstJ, lastJ do
				for i = firstI, lastI do
					local distance = sqrt((i - centreI) ^ 2 + (j - centreJ) ^ 2) * cell / crater.radius
					if distance < 1.9 then
						local index = j * grid.countX + i + 1
						local h = height[index]
						if distance < 1 then
							local bowl = -crater.depth + crater.depth * 1.28 * smoothstep(0.42, 1, distance)
							if crater.radius > 520 and distance < 0.2 then
								bowl = bowl + crater.depth * 0.45 * (1 - smoothstep(0, 0.2, distance))
							end
							height[index] = lerp(ground, h, smoothstep(0.55, 1.05, distance)) + bowl
						else
							local rim = 1 - (distance - 1) / 0.9
							height[index] = h + crater.depth * 0.28 * rim * rim * rim
						end
					end
				end
			end
		end
		if n % 8 == 0 then
			pause()
		end
	end
	-- images punched one after the other hit slightly different ground where they overlap
	Symmetry.average(grid, height)
end

---The height below which `share` of the cells lie.
local function heightAtShare(height, share)
	local low, high = math.huge, -math.huge
	for index = 1, #height do
		low, high = min(low, height[index]), max(high, height[index])
	end
	local BINS = 2048
	local bins = {}
	for bin = 0, BINS do
		bins[bin] = 0
	end
	local scale = BINS / max(high - low, 1e-3)
	for index = 1, #height do
		local bin = min(BINS, floor((height[index] - low) * scale))
		bins[bin] = bins[bin] + 1
	end
	local wanted, seen = share * #height, 0
	for bin = 0, BINS do
		seen = seen + bins[bin]
		if seen >= wanted then
			return low + bin / scale, low, high
		end
	end
	return high, low, high
end

---Bends coasts that would otherwise follow the straight edges of the noise.
local function raggedCoast(grid, height, seed, pause)
	local noise = Noise.newNoise(seed + 83)
	local bend = newField(grid, function(x, z)
		return fbm(noise, x / COAST_BEND_LENGTH, z / COAST_BEND_LENGTH, 4, 0.55)
	end, pause)
	Symmetry.symmetrize(grid, Symmetry.blendWeights(grid, COAST_BEND_LENGTH), bend, 0)
	for index = 1, #height do
		local near = 1 - smoothstep(10, 110, abs(height[index]))
		height[index] = height[index] + bend[index] * COAST_BEND * near
	end
end

---Lifts puddles that are too small for anything but getting in the way.
local function fillPuddles(grid, height)
	local countX, count = grid.countX, #height
	local smallest = SMALLEST_LAKE / (grid.cell * grid.cell)
	local seen, lake = {}, {} ---@type table<integer, boolean>, WorldgenCells
	for start = 1, count do
		if height[start] < 0 and not seen[start] then
			seen[start] = true
			lake[1] = start
			local size, visited = 1, 0
			while visited < size do
				visited = visited + 1
				local index = lake[visited]
				local column = (index - 1) % countX
				local left = column > 0 and index - 1 or index
				local right = column < countX - 1 and index + 1 or index
				local above = index > countX and index - countX or index
				local below = index + countX <= count and index + countX or index
				for n = 1, 4 do
					local neighbour = n == 1 and left or n == 2 and right or n == 3 and above or below
					if height[neighbour] < 0 and not seen[neighbour] then
						seen[neighbour] = true
						size = size + 1
						lake[size] = neighbour
					end
				end
			end
			if size < smallest then
				for n = 1, size do
					height[lake[n]] = PUDDLE_GROUND - height[lake[n]] * 0.02
				end
			end
		end
	end
end

---Gives coasts a shallow shelf and a beach, and the deep sea a floor.
local function shapeCoast(height)
	for index = 1, #height do
		local h = height[index]
		if h > 0 and h < 70 then
			height[index] = h * lerp(0.35, 1, smoothstep(0, 70, h))
		elseif h < 0 then
			-- unlimited depth looks the same as 300 and costs terraform range
			height[index] = -300 * (1 - 1 / (1 - h * 0.0045))
		end
	end
end

---Pulls the ground under the sea towards the map edges.
local function lowerEdges(grid, height, amount, drop)
	local index = 0
	for j = 0, grid.countZ - 1 do
		local nz = abs(j * grid.cell / grid.halfZ - 1)
		for i = 0, grid.countX - 1 do
			local nx = abs(i * grid.cell / grid.halfX - 1)
			index = index + 1
			-- a rounded square, so the corners of the map are used too
			local edge = (nx ^ 4 + nz ^ 4) ^ 0.25
			height[index] = height[index] - amount * drop * smoothstep(0.62, 1.02, edge)
		end
	end
end

---@param recipe WorldgenRecipe
---@return WorldgenRecipe full, WorldgenLandscape landscape
local function fillDefaults(recipe)
	local landscape = Landscapes.byId[recipe.landscape] or Landscapes.list[1] ---@as WorldgenLandscape
	local full = {}
	for key, value in pairs(landscape.defaults) do
		full[key] = value
	end
	full.metalDensity = 0.5
	full.scenery = 0.5
	full.perSide = 1
	full.symmetry = "rot180"
	for key, value in pairs(recipe) do
		full[key] = value
	end
	full.landscape = landscape.id
	full.seed = floor(full.seed or 1) % 1000000
	return full, landscape
end

---@param recipe WorldgenRecipe
---@param cells integer
---@param report fun(stage: string, progress: number)
---@param pause fun()
---@param draft WorldgenDraft?
---@return WorldgenWorld
local function generate(recipe, cells, report, pause, draft)
	local landscape
	recipe, landscape = fillDefaults(recipe)
	local symmetry = Symmetry.get(recipe.symmetry, recipe.sizeX, recipe.sizeZ)
	local longer = max(recipe.sizeX, recipe.sizeZ)
	local perUnit = clamp(floor(cells * MAP_UNIT / longer), 4, 64)
	local grid = Symmetry.newGrid(recipe.sizeX, recipe.sizeZ, MAP_UNIT / perUnit, symmetry)

	report("ground", 0)
	local relief = lerp(0.12, 1.75, recipe.hilliness)
	---@type WorldgenShapeInput
	local input = {
		fields = {},
		relief = relief,
		steepness = recipe.jaggedness,
		halfX = grid.halfX,
		halfZ = grid.halfZ,
		-- larger maps get larger shapes, but also more of them
		wavelength = lerp(1500, 4600, recipe.featureScale) * sqrt(longer / 8192),
	}
	input.fields = buildFields(grid, landscape, recipe, input, pause)
	local shape = landscape.newShape(input)
	local index = 0
	local height = newField(grid, function(x, z)
		index = index + 1
		return shape(index, x, z)
	end, pause)
	Symmetry.enforce(grid, height)
	if landscape.craters then
		addCraters(grid, height, recipe, relief, pause)
	end
	if recipe.islandness > 0 then
		lowerEdges(grid, height, recipe.islandness, 420)
	end

	report("erosion", 0.25)
	local seaLevel = heightAtShare(height, recipe.waterLevel)
	local flow
	do
		local talus = lerp(0.85, 1.9, recipe.jaggedness)
		local strength = recipe.erosion ^ 1.5 * 0.09
		flow = Erosion.rain(grid, height, {
			strength = strength,
			passes = recipe.erosion > 0.02 and 5 or 1,
			seaLevel = recipe.waterLevel > 0 and seaLevel or -math.huge,
			talus = talus,
		}, function(progress)
			if progress then
				report("erosion", 0.25 + progress * 0.4)
			end
			pause()
		end)
	end

	report("layout", 0.68)
	do
		local lowest
		seaLevel, lowest = heightAtShare(height, recipe.waterLevel)
		if recipe.waterLevel <= 0 then
			seaLevel = lowest - 24
		end
		for cellIndex = 1, #height do
			height[cellIndex] = height[cellIndex] - seaLevel
		end
		if recipe.waterLevel > 0 then
			raggedCoast(grid, height, recipe.seed, pause)
			fillPuddles(grid, height)
			pause()
		end
		shapeCoast(height)
	end
	local layout = Layout.build(grid, height, input.fields, recipe, landscape, draft, pause)
	Symmetry.enforce(grid, height)

	local _, _, highest = heightAtShare(height, 0.5)
	local wet = 0
	for cellIndex = 1, #height do
		if height[cellIndex] < 0 then
			wet = wet + 1
		end
	end
	report("done", 1)
	return {
		recipe = recipe,
		grid = grid,
		height = height,
		flow = flow,
		worn = layout.worn,
		landscape = landscape,
		starts = layout.starts,
		metal = layout.metal,
		vents = layout.vents,
		draft = layout.draft,
		highest = highest,
		waterShare = wet / #height,
	}
end

---A generation in progress.
---@class WorldgenJob
---@field stage string
---@field progress number 0 to 1.
---@field world WorldgenWorld? The result, once done.
---@field failure string? Why it stopped.
---@field step fun(self: WorldgenJob, seconds: number): boolean Works for about that long; `true` when finished.

---@param recipe WorldgenRecipe
---@param options {draft: boolean?, cells: integer?, clock: (fun(): number), after: (fun(world: WorldgenWorld, pause: fun()))?}
---@return WorldgenJob
function Generator.start(recipe, options)
	local clock = options.clock
	local deadline = 0
	---@type WorldgenJob
	local job = { stage = "ground", progress = 0 } ---@diagnostic disable-line: missing-fields

	local function pause()
		if clock() > deadline then
			coroutine.yield()
		end
	end
	local function report(stage, progress)
		job.stage, job.progress = stage, progress
	end

	local thread = coroutine.create(function()
		local cells = options.draft and DRAFT_CELLS or options.cells or MAX_CELLS
		local draft
		if cells > DRAFT_CELLS then
			draft = generate(recipe, DRAFT_CELLS, function() end, pause).draft
		end
		local world = generate(recipe, cells, report, pause, draft)
		if options.after then
			options.after(world, pause)
		end
		job.world = world
	end)

	function job:step(seconds)
		if coroutine.status(thread) == "dead" then
			return true
		end
		deadline = clock() + seconds
		local ok, failure = coroutine.resume(thread)
		if not ok then
			self.failure = tostring(failure)
		end
		return coroutine.status(thread) == "dead"
	end

	return job
end

return Generator
