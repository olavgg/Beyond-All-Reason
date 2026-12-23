-- Colours a generated world: a small preview picture, the masks for the ground shader, and the shader
-- that paints the ground squares.

local Noise = require("modules/worldgen/noise")
local Tga = require("modules/worldgen/tga")
local Themes = require("modules/worldgen/themes")
local shaderSource = require("modules/worldgen/ground_shader")

local Ground = {}

local floor = math.floor
local max = math.max
local min = math.min
local sqrt = math.sqrt
local clamp = Noise.clamp
local lerp = Noise.lerp
local smoothstep = Noise.smoothstep

local SHORE_REACH = 200 -- elmos
local PREVIEW_START_RADIUS = 2.6 -- pixels
local PREVIEW_METAL_RADIUS = 0.8

local function mix(from, to, t)
	return { lerp(from[1], to[1], t), lerp(from[2], to[2], t), lerp(from[3], to[3], t) }
end

---How close the sea is: 1 in the water, 0 beyond SHORE_REACH.
local function newShore(grid, height)
	local countX, countZ = grid.countX, grid.countZ
	local step = grid.cell / SHORE_REACH
	local diagonal = step * 1.41421356
	local shore = {} ---@type WorldgenField
	for index = 1, #height do
		shore[index] = height[index] < 0 and 1 or 0
	end
	local function spread(first, last, direction)
		for j = first, last, direction do
			local from = j - direction
			for i = 0, countX - 1 do
				local index = j * countX + i + 1
				local above = from * countX + i + 1
				local best = max(shore[index], shore[above] - step)
				if i > 0 then
					best = max(best, shore[above - 1] - diagonal)
				end
				if i < countX - 1 then
					best = max(best, shore[above + 1] - diagonal)
				end
				shore[index] = best
			end
			local row = j * countX + 1
			for i = 1, countX - 1 do
				shore[row + i] = max(shore[row + i], shore[row + i - 1] - step)
			end
			for i = countX - 2, 0, -1 do
				shore[row + i] = max(shore[row + i], shore[row + i + 1] - step)
			end
		end
	end
	spread(1, countZ - 1, 1)
	spread(countZ - 2, 0, -1)
	return shore
end

---The ground seen from above, lit from the upper left, with metal spots and start positions.
---@param world WorldgenWorld
---@param theme WorldgenTheme
---@param pause fun()
---@return string bytes A TGA picture with one pixel per cell.
function Ground.preview(world, theme, pause)
	local grid, height = world.grid, world.height
	local countX, countZ, cell = grid.countX, grid.countZ, grid.cell
	local palette = theme.palette
	local patches = Noise.newNoise(world.recipe.seed + 251)
	local snowHeight = Themes.snowHeight(theme, world.highest)
	local shore = newShore(grid, height)

	local marks = {} ---@type table<integer, number[]>
	local function mark(list, radius, colour)
		for _, spot in ipairs(list) do
			local centreI, centreJ = spot.x / cell, spot.z / cell
			for j = max(0, floor(centreJ - radius)), min(countZ - 1, floor(centreJ + radius) + 1) do
				for i = max(0, floor(centreI - radius)), min(countX - 1, floor(centreI + radius) + 1) do
					if (i - centreI) ^ 2 + (j - centreJ) ^ 2 <= radius * radius then
						marks[j * countX + i + 1] = colour
					end
				end
			end
		end
	end
	mark(world.metal, PREVIEW_METAL_RADIUS, { 0.95, 0.95, 0.6 })
	mark(world.starts, PREVIEW_START_RADIUS + 1, { 0.05, 0.05, 0.05 })
	mark(world.starts, PREVIEW_START_RADIUS, { 1, 0.35, 0.2 })

	return Tga.encode(countX, countZ, function(index)
		local marked = marks[index]
		if marked then
			return unpack(marked)
		end
		local i, j = (index - 1) % countX, floor((index - 1) / countX)
		local row = j * countX
		local dx = height[row + min(i + 1, countX - 1) + 1] - height[row + max(i - 1, 0) + 1]
		local dz = height[min(j + 1, countZ - 1) * countX + i + 1] - height[max(j - 1, 0) * countX + i + 1]
		dx, dz = dx / (2 * cell), dz / (2 * cell)
		local h, slope = height[index], sqrt(dx * dx + dz * dz)

		local patch = Noise.fbm(patches, i * cell / 900, j * cell / 900, 3, 0.5)
		local colour = mix(palette.ground, palette.groundAlt, smoothstep(-0.2, 0.2, patch))
		colour = mix(colour, palette.dry, smoothstep(0.25, 0.85, h / max(1, world.highest)) * 0.6)
		colour = mix(colour, palette.moist, clamp(world.flow[index], 0, 1) * 0.6)
		if world.forest then
			colour = mix(colour, mix(palette.forest, { 0.08, 0.15, 0.08 }, 0.5), world.forest[index] * 0.85)
		end
		colour = mix(colour, palette.rock, smoothstep(0.4, 0.7, slope))
		colour = mix(
			colour,
			palette.snow,
			smoothstep(snowHeight - 40, snowHeight + 40, h) * (1 - smoothstep(0.45, 0.75, slope))
		)
		colour = mix(colour, palette.track, world.worn[index] * 0.7)
		colour = mix(colour, palette.shore, (1 - smoothstep(4, 18, h)) * smoothstep(0.3, 0.7, shore[index]) * 0.9)

		local light = clamp((0.62 + dx * 0.55 + dz * 0.55) / sqrt(1 + slope * slope) * 1.15 + 0.38, 0.42, 1.5)
		if h < 0 then
			local depth = smoothstep(0, -160, h)
			colour = mix(colour, mix({ 0.2, 0.42, 0.46 }, { 0.05, 0.14, 0.25 }, depth), 0.55 + 0.4 * depth)
			light = lerp(light, 1, 0.7)
		end
		return colour[1] * light, colour[2] * light, colour[3] * light
	end, pause)
end

---What the ground shader needs to know besides the heights: water runs, tracks, woods and shores.
---@param world WorldgenWorld
---@param pause fun()
---@return string bytes A TGA picture with one pixel per cell.
function Ground.masks(world, pause)
	local flow, worn, forest = world.flow, world.worn, world.forest
	local shore = newShore(world.grid, world.height)
	return Tga.encode(world.grid.countX, world.grid.countZ, function(index)
		return flow[index], worn[index], forest and forest[index] or 0, shore[index]
	end, pause)
end

---@param world WorldgenWorld
---@param theme WorldgenTheme
---@return string vertex, string fragment
function Ground.shader(world, theme)
	local constants = {}
	local names = {}
	for name in pairs(theme.palette) do
		names[#names + 1] = name
	end
	table.sort(names)
	for _, name in ipairs(names) do
		local colour = theme.palette[name] ---@type number[]
		local constant = name:gsub("(%u)", "_%1"):upper()
		constants[#constants + 1] =
			string.format("const vec3 %s = vec3(%.4f, %.4f, %.4f);", constant, colour[1], colour[2], colour[3])
	end
	local function number(name, value)
		constants[#constants + 1] = string.format("const float %s = %.4f;", name, value)
	end
	number("HIGHEST", max(1, world.highest))
	number("SNOW_HEIGHT", Themes.snowHeight(theme, world.highest))
	number("LAYERS", theme.layers)
	number("SEED", world.recipe.seed % 1000)
	local fragment = shaderSource.fragment:gsub("//CONSTANTS//", function()
		return table.concat(constants, "\n")
	end)
	return shaderSource.vertex, fragment
end

return Ground
