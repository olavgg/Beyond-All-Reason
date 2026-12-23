-- Trees, rocks and crystals for a generated world. Everything placed for one side is repeated for the
-- others, so nobody gets more to reclaim.

local Noise = require("modules/worldgen/noise")
local Symmetry = require("modules/worldgen/symmetry")
local Themes = require("modules/worldgen/themes")

local Scenery = {}

local floor = math.floor
local max = math.max
local min = math.min
local sqrt = math.sqrt
local clamp = Noise.clamp
local lerp = Noise.lerp
local smoothstep = Noise.smoothstep

local MAX_TREES = 6000
local MAX_ROCKS = 1500
-- elmos
local TREE_SPACING = 46
local ROCK_SPACING = 120
local METAL_CLEARING = 110
local VENT_CLEARING = 150

---@class WorldgenFeature
---@field name string
---@field x number World coordinates.
---@field z number
---@field heading integer

---Marks the ground that has to stay open.
local function newOpenGround(grid, worn, metal, vents)
	local open = {}
	for index = 1, #worn do
		open[index] = 1 - smoothstep(0.08, 0.3, worn[index])
	end
	local function clear(list, radius)
		for _, spot in ipairs(list) do
			local centreI, centreJ = spot.x / grid.cell, spot.z / grid.cell
			local cells = radius / grid.cell
			for j = max(0, floor(centreJ - cells)), min(grid.countZ - 1, floor(centreJ + cells) + 1) do
				for i = max(0, floor(centreI - cells)), min(grid.countX - 1, floor(centreI + cells) + 1) do
					local distance = sqrt((i - centreI) ^ 2 + (j - centreJ) ^ 2) / cells
					local index = j * grid.countX + i + 1
					open[index] = min(open[index], smoothstep(0.7, 1.1, distance))
				end
			end
		end
	end
	clear(metal, METAL_CLEARING)
	clear(vents, VENT_CLEARING)
	return open
end

local function newSlopes(grid, height)
	local slopes = {}
	local countX, countZ = grid.countX, grid.countZ
	for j = 0, countZ - 1 do
		local above, below = max(j - 1, 0) * countX, min(j + 1, countZ - 1) * countX
		for i = 0, countX - 1 do
			local row = j * countX
			local dx = height[row + min(i + 1, countX - 1) + 1] - height[row + max(i - 1, 0) + 1]
			local dz = height[below + i + 1] - height[above + i + 1]
			slopes[row + i + 1] = sqrt(dx * dx + dz * dz) / (2 * grid.cell)
		end
	end
	return slopes
end

---A symmetric noise field.
local function newPatches(grid, weights, noise, size, octaves)
	local field = {}
	local index = 0
	for j = 0, grid.countZ - 1 do
		local z = j * grid.cell - grid.halfZ
		for i = 0, grid.countX - 1 do
			index = index + 1
			field[index] = Noise.fbm(noise, (i * grid.cell - grid.halfX) / size, z / size, octaves, 0.55)
		end
	end
	Symmetry.symmetrize(grid, weights, field, 0)
	return field
end

---Directions turn and flip along with the side.
local function turnHeading(transform, angle)
	local x, z = Symmetry.apply(transform, math.sin(angle), math.cos(angle))
	return floor(math.atan2(x, z) / (2 * math.pi) * 65536) % 65536
end

---@param world WorldgenWorld
---@param theme WorldgenTheme
---@param pause fun()
---@return WorldgenFeature[] features, WorldgenField forest How densely trees stand per cell, 0 to 1.
function Scenery.place(world, theme, pause)
	local grid, height, recipe = world.grid, world.height, world.recipe
	local random = Noise.newRandom(recipe.seed + 211)
	local homeDistance = Symmetry.homeDistance(grid.symmetry)
	local transforms = grid.symmetry.transforms
	local weights = Symmetry.blendWeights(grid, min(grid.halfX, grid.halfZ) * 0.2)
	local open = newOpenGround(grid, world.worn, world.metal, world.vents)
	local slopes = newSlopes(grid, height)
	pause()
	local woods = newPatches(grid, weights, Noise.newNoise(recipe.seed + 223), 1150, 4)
	pause()
	local rubble = newPatches(grid, weights, Noise.newNoise(recipe.seed + 227), 520, 3)
	pause()

	local amount = recipe.scenery or 0.5
	local countX, cell = grid.countX, grid.cell
	local snowHeight = Themes.snowHeight(theme, world.highest)
	local forest, stones = {}, {}
	-- the share of the noise above this level is about the share of the ground that is wooded
	local coverage = clamp(theme.forest * amount * 2, 0, 0.95)
	local level = lerp(0.42, -0.4, coverage)
	for index = 1, #height do
		local h, slope = height[index], slopes[index]
		local dry = smoothstep(6, 26, h) * open[index]
		local tree = 0 ---@type number
		if coverage > 0 then
			tree = smoothstep(level - 0.05, level + 0.16, woods[index] + world.flow[index] * 0.12)
				* (1 - smoothstep(0.42, 0.7, slope))
				* (1 - smoothstep(snowHeight * 0.9, snowHeight * 1.15 + 1, h) * (theme.snowLine < 0.6 and 0.5 or 1))
				* dry
		end
		forest[index] = tree
		-- stones gather below slopes and in patches of rubble
		stones[index] = (
			smoothstep(0.22, 0.45, slope) * (1 - smoothstep(0.6, 0.9, slope)) * 0.7
			+ smoothstep(0.16, 0.42, rubble[index])
		)
			* dry
			* (1 - tree * 0.8)
	end
	pause()

	local features = {}

	---Scatters points over the home side with a chance given by `density`.
	local function scatter(density, spacing, most, choose)
		local columns, rows = floor(grid.halfX * 2 / spacing), floor(grid.halfZ * 2 / spacing)
		local sum = 0
		for index = 1, #density do
			sum = sum + density[index]
		end
		local expected = sum / #density * columns * rows
		local thin = min(1, most / max(1, expected))
		for row = 0, rows - 1 do
			for column = 0, columns - 1 do
				local x = (column + random()) * spacing - grid.halfX
				local z = (row + random()) * spacing - grid.halfZ
				local chance, angle = random(), random() * 2 * math.pi
				if homeDistance(x, z) > 12 then
					local i = floor((x + grid.halfX) / cell + 0.5)
					local j = floor((z + grid.halfZ) / cell + 0.5)
					local index = min(j, grid.countZ - 1) * countX + min(i, countX - 1) + 1
					if chance < density[index] * thin then
						local name = choose(index)
						for t = 1, #transforms do
							local px, pz = Symmetry.apply(transforms[t], x, z)
							features[#features + 1] = {
								name = name,
								x = px + grid.halfX,
								z = pz + grid.halfZ,
								heading = turnHeading(transforms[t], angle),
							}
						end
					end
				end
			end
			if row % 4 == 0 then
				pause()
			end
		end
	end

	if coverage > 0 and #theme.trees > 0 then
		scatter(forest, TREE_SPACING, MAX_TREES, function()
			return theme.trees[floor(random() * #theme.trees) + 1]
		end)
	end

	local stoniness = theme.stones * amount
	if stoniness > 0 then
		for index = 1, #stones do
			stones[index] = min(1, stones[index] * stoniness * 1.6)
		end
		scatter(stones, ROCK_SPACING, MAX_ROCKS, function(index)
			local size = random()
			if theme.crystals and size > 0.93 then
				return theme.crystals[floor(random() * #theme.crystals) + 1]
			end
			local list = theme.rocks.small
			-- boulders lie on slopes, pebbles anywhere
			if size < 0.1 + slopes[index] * 0.35 then
				list = theme.rocks.large
			elseif size < 0.5 then
				list = theme.rocks.medium
			end
			return list[floor(random() * #list) + 1]
		end)
	end

	return features, forest
end

return Scenery
