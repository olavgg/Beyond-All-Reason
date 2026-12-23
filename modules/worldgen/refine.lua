-- Turns the coarse grid of a generated world into the heights of the full heightmap: a smooth curve
-- through the cells, plus small bumps that make rock rough and leave tracks and start areas level.

local Noise = require("modules/worldgen/noise")

local Refine = {}

local floor = math.floor
local min = math.min
local max = math.max
local lerp = Noise.lerp
local smoothstep = Noise.smoothstep

local TILE = 256 -- samples along one side of the table of bumps
local BUMP_SAMPLES = 9 -- heightmap squares per bump
local GRASS_BUMPS = 0.7 -- elmos
local ROCK_BUMPS = 7

---Bumps for one tile. Looking noise up is several times faster than computing it for every square.
local function newBumps(seed)
	local noise = Noise.newNoise(seed)
	local bumps = {}
	for a = 0, TILE - 1 do
		for b = 0, TILE - 1 do
			bumps[a * TILE + b] = Noise.fbm(noise, a / BUMP_SAMPLES, b / BUMP_SAMPLES, 3, 0.55)
		end
	end
	return bumps
end

---Repeats the tile back and forth, so it has no edges.
local function fold(index)
	local folded = index % (2 * TILE - 2)
	return folded < TILE and folded or 2 * TILE - 2 - folded
end

---Splits the place of each transformed square in the table into a part per column and a part per row.
local function bumpLookup(grid, countX, countZ)
	local columns, rows = {}, {}
	for t, transform in ipairs(grid.symmetry.transforms) do
		local column, row = {}, {}
		for i = 0, countX - 1 do
			local along = 2 * i - (countX - 1)
			if transform.xx ~= 0 then
				column[i] = fold((transform.xx * along + countX - 1) / 2 + 61) * TILE
			else
				column[i] = fold((transform.zx * along + countZ - 1) / 2 + 23)
			end
		end
		for k = 0, countZ - 1 do
			local along = 2 * k - (countZ - 1)
			if transform.zz ~= 0 then
				row[k] = fold((transform.zz * along + countZ - 1) / 2 + 23)
			else
				row[k] = fold((transform.xz * along + countX - 1) / 2 + 61) * TILE
			end
		end
		columns[t], rows[t] = column, row
	end
	return columns, rows
end

---The cells around each square along one axis, with Catmull-Rom weights.
local function newSpline(count, squareSize, cells, cell)
	local first, second, third, fourth = {}, {}, {}, {} ---@type WorldgenCells, WorldgenCells, WorldgenCells, WorldgenCells
	local wa, wb, wc, wd, fractions = {}, {}, {}, {}, {} ---@type WorldgenField, WorldgenField, WorldgenField, WorldgenField, WorldgenField
	for i = 0, count - 1 do
		local position = i * squareSize / cell
		local base = min(floor(position + 1e-3), cells - 2) ---@type integer
		local t = min(1, max(0, position - base))
		first[i], second[i], third[i], fourth[i] = max(base - 1, 0), base, base + 1, min(base + 2, cells - 1)
		wa[i] = ((-t + 2) * t - 1) * t * 0.5
		wb[i] = ((3 * t - 5) * t * t + 2) * 0.5
		wc[i] = ((-3 * t + 4) * t + 1) * t * 0.5
		wd[i] = (t - 1) * t * t * 0.5
		fractions[i] = t
	end
	return first, second, third, fourth, wa, wb, wc, wd, fractions
end

---How rough the ground is per cell, in elmos.
local function newRoughness(world)
	local grid, height, worn = world.grid, world.height, world.worn
	local countX, countZ, cell = grid.countX, grid.countZ, grid.cell
	local strength = lerp(0.3, 1.4, world.recipe.roughness) / math.sqrt(#grid.symmetry.transforms)
	local rough = {}
	for j = 0, countZ - 1 do
		local above, below = max(j - 1, 0) * countX, min(j + 1, countZ - 1) * countX
		for i = 0, countX - 1 do
			local index = j * countX + i + 1
			local left, right = max(i - 1, 0), min(i + 1, countX - 1)
			local dx = height[j * countX + right + 1] - height[j * countX + left + 1]
			local dz = height[below + i + 1] - height[above + i + 1]
			local slope = math.sqrt(dx * dx + dz * dz) / (2 * cell)
			local bumps = lerp(GRASS_BUMPS, ROCK_BUMPS, smoothstep(0.35, 0.95, slope))
			-- nobody sees the sea floor well, and the water line should stay clean
			local dry = 0.25 + 0.75 * smoothstep(-6, 24, height[index])
			rough[index] = bumps * strength * dry * (1 - worn[index])
		end
	end
	return rough
end

---@param world WorldgenWorld
---@param squareSize number Elmos between two heights.
---@param pause fun()
---@return WorldgenField[] columns columns[i][k] is the height at x = (i - 1) * squareSize, z = (k - 1) * squareSize.
function Refine.heights(world, squareSize, pause)
	local grid, height = world.grid, world.height
	local cellsX, cellsZ = grid.countX, grid.countZ
	local countX = floor(grid.halfX * 2 / squareSize + 0.5) + 1
	local countZ = floor(grid.halfZ * 2 / squareSize + 0.5) + 1
	local rough = newRoughness(world)
	pause()
	local bumps = newBumps(world.recipe.seed + 173)
	pause()

	local bumpColumns, bumpRows = bumpLookup(grid, countX, countZ)
	local transforms = #grid.symmetry.transforms
	local xa, xb, xc, xd, xwa, xwb, xwc, xwd, xf = newSpline(countX, squareSize, cellsX, grid.cell)
	local za, zb, zc, zd, zwa, zwb, zwc, zwd, zf = newSpline(countZ, squareSize, cellsZ, grid.cell)

	local columns = {}
	local line, roughLine, bumpLine = {}, {}, {}
	for i = 0, countX - 1 do
		local a, b, c, d = xa[i] + 1, xb[i] + 1, xc[i] + 1, xd[i] + 1
		local wa, wb, wc, wd, fraction = xwa[i], xwb[i], xwc[i], xwd[i], xf[i]
		for j = 0, cellsZ - 1 do
			local row = j * cellsX
			line[j] = height[row + a] * wa + height[row + b] * wb + height[row + c] * wc + height[row + d] * wd
			roughLine[j] = rough[row + b] + (rough[row + c] - rough[row + b]) * fraction
		end

		local column, rows = bumpColumns[1][i], bumpRows[1]
		for k = 0, countZ - 1 do
			bumpLine[k] = bumps[column + rows[k]]
		end
		for t = 2, transforms do
			column, rows = bumpColumns[t][i], bumpRows[t]
			for k = 0, countZ - 1 do
				bumpLine[k] = bumpLine[k] + bumps[column + rows[k]]
			end
		end

		local heights = {}
		for k = 0, countZ - 1 do
			local low, high = zb[k], zc[k]
			local roughness = roughLine[low] + (roughLine[high] - roughLine[low]) * zf[k]
			heights[k + 1] = line[za[k]] * zwa[k]
				+ line[low] * zwb[k]
				+ line[high] * zwc[k]
				+ line[zd[k]] * zwd[k]
				+ bumpLine[k] * roughness
		end
		columns[i + 1] = heights
		pause()
	end
	return columns
end

return Refine
