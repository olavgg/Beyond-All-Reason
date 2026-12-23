-- Erosion for generated worlds: rain cuts branching valleys, steep slopes crumble.
--
-- The rain model is the stream power law: a cell is worn down towards the cell it drains into, faster
-- the more land drains through it. Solving it from the outlets upwards stays stable at any strength,
-- so a handful of passes is enough where droplet simulations need hundreds of thousands of drops.

local Noise = require("modules/worldgen/noise")
local Symmetry = require("modules/worldgen/symmetry")

local Erosion = {}

local floor = math.floor
local max = math.max
local sqrt = math.sqrt
local log = math.log

local DIAGONAL = 1.41421356
local LEVELS = 6000

-- Water can only run in eight directions, which draws straight lines down a smooth slope. Judging the
-- diagonals by a random length between 1 and 2 instead of 1.41 breaks the lines up.
local SPREAD_COUNT = 4093
local DIAGONAL_SPREAD = {}
do
	local random = Noise.newRandom(1)
	for n = 0, SPREAD_COUNT - 1 do
		DIAGONAL_SPREAD[n] = 1 / (2 - random())
	end
end

---Working arrays that every pass reuses.
---@class WorldgenDrainage
---@field order WorldgenCells Cells from the outlets upwards.
---@field receiver WorldgenCells The cell each cell drains into; itself at an outlet.
---@field distance WorldgenField Distance to the receiver, in cells.
---@field area WorldgenField How many cells drain through each cell.
---@field level WorldgenField
---@field nextInLevel WorldgenCells

local function newDrainage(count)
	local drainage = { order = {}, receiver = {}, distance = {}, area = {}, nextInLevel = {}, level = {} }
	for index = 1, count do
		drainage.order[index] = 0
		drainage.receiver[index] = 0
		drainage.distance[index] = 1
		drainage.area[index] = 1
		drainage.nextInLevel[index] = 0
		drainage.level[index] = 0
	end
	return drainage
end

---Finds where every cell drains to, and an order in which outlets come before what drains into them. A flood from
---the map edge and the sea gives that order; it always continues from the lowest cell reached so far. Water that
---runs into a hollow stays there, so craters and closed valleys keep their shape.
---@param grid WorldgenGrid
---@param height WorldgenField
---@param seaLevel number
---@param drainage WorldgenDrainage
---@param pause fun()
local function findDrainage(grid, height, seaLevel, drainage, pause)
	local countX, countZ = grid.countX, grid.countZ
	local count = countX * countZ
	local receiver, distance, order = drainage.receiver, drainage.distance, drainage.order
	local nextInLevel, level = drainage.nextInLevel, drainage.level

	local low, high = math.huge, -math.huge
	for index = 1, count do
		local h = height[index]
		if h < low then
			low = h
		end
		if h > high then
			high = h
		end
		receiver[index] = 0
	end
	local scale = (LEVELS - 1) / max(high - low, 1e-3)

	-- one list of waiting cells per height level
	local first = {}
	for l = 0, LEVELS do
		first[l] = 0
	end

	for index = 1, count do
		local column = (index - 1) % countX
		if
			index <= countX
			or index > count - countX
			or column == 0
			or column == countX - 1
			or height[index] < seaLevel
		then
			receiver[index] = index
			local l = floor((height[index] - low) * scale)
			level[index] = l
			nextInLevel[index] = first[l]
			first[l] = index
		end
	end
	pause()

	---@type WorldgenCells
	local offsets = { -1, 1, -countX, countX, -countX - 1, -countX + 1, countX - 1, countX + 1 }
	local done = 0
	local current = 0
	while current < LEVELS do
		local index = first[current]
		if index == 0 then
			current = current + 1
		else
			first[current] = nextInLevel[index]
			done = done + 1
			order[done] = index
			for n = 1, 8 do
				local other = index + offsets[n]
				-- edge cells are outlets, so the neighbours of any other cell exist
				if other > 0 and other <= count and receiver[other] == 0 then
					receiver[other] = index
					distance[other] = n > 4 and DIAGONAL or 1
					local l = floor((height[other] - low) * scale)
					if l < current then
						l = current
					end
					nextInLevel[other] = first[l]
					first[l] = other
				end
			end
			if done % 8192 == 0 then
				pause()
			end
		end
	end

	-- the flood reaches a cell from the side of its outlet; water takes the steepest way down
	local spread = 0
	for index = 1, count do
		local target = receiver[index]
		if target ~= index then
			local h = height[index]
			local steepest = (h - height[target]) / distance[index] ---@type number
			for n = 1, 8 do
				local other = index + offsets[n]
				local slope = h - height[other]
				if n > 4 then
					spread = (spread + 1) % SPREAD_COUNT
					slope = slope * DIAGONAL_SPREAD[spread]
				end
				if slope > steepest then
					steepest = slope
					receiver[index] = other
					distance[index] = n > 4 and DIAGONAL or 1
				end
			end
		end
	end
	pause()
end

---@param drainage WorldgenDrainage
---@param count integer
local function gatherArea(drainage, count)
	local order, receiver, area = drainage.order, drainage.receiver, drainage.area
	for index = 1, count do
		area[index] = 1
	end
	for position = count, 1, -1 do
		local index = order[position]
		local target = receiver[index]
		if target ~= index then
			area[target] = area[target] + area[index]
		end
	end
end

---Lets slopes steeper than `talus` crumble.
---@param grid WorldgenGrid
---@param height WorldgenField
---@param talus number Steepest slope that holds, as rise over run.
---@param passes integer
---@param pause fun()
function Erosion.crumble(grid, height, talus, passes, pause)
	local countX, countZ, cell = grid.countX, grid.countZ, grid.cell
	local offsets = { 1, countX, countX + 1, countX - 1 } ---@type WorldgenCells
	---@type WorldgenField
	local limits = { talus * cell, talus * cell, talus * cell * DIAGONAL, talus * cell * DIAGONAL }
	for _ = 1, passes do
		for n = 1, 4 do
			local offset, limit = offsets[n], limits[n]
			local firstColumn, lastColumn = n == 4 and 1 or 0, (n == 1 or n == 3) and countX - 2 or countX - 1
			local lastRow = n == 1 and countZ - 1 or countZ - 2
			for j = 0, lastRow do
				local row = j * countX + 1
				for index = row + firstColumn, row + lastColumn do
					local difference = height[index] - height[index + offset]
					if difference > limit then
						local moved = (difference - limit) * 0.25
						height[index] = height[index] - moved
						height[index + offset] = height[index + offset] + moved
					elseif difference < -limit then
						local moved = (-difference - limit) * 0.25
						height[index] = height[index] + moved
						height[index + offset] = height[index + offset] - moved
					end
				end
			end
			pause()
		end
	end
	Symmetry.enforce(grid, height)
end

---Rain: carves valleys, silts up the bottom of hollows and returns where the water ran.
---@param grid WorldgenGrid
---@param height WorldgenField Changed in place.
---@param options {strength: number, passes: integer, seaLevel: number, talus: number}
---@param pause fun(progress: number?)
---@return WorldgenField flow How much water passes each cell, 0 to 1.
function Erosion.rain(grid, height, options, pause)
	local count = grid.countX * grid.countZ
	local drainage = newDrainage(count)
	local order, receiver = drainage.order, drainage.receiver
	local distance, area = drainage.distance, drainage.area
	-- areas are counted in cells of 16 elmos, so the grid resolution does not change the valleys
	local areaScale = (grid.cell / 16) ^ 2
	local rate = options.strength / (grid.cell / 16)

	for pass = 1, options.passes do
		findDrainage(grid, height, options.seaLevel, drainage, pause)
		gatherArea(drainage, count)
		for position = 1, count do
			local index = order[position]
			local target = receiver[index]
			if target ~= index then
				local h, below = height[index], height[target] ---@type number, number
				if h > below then
					local power = rate * sqrt(area[index] * areaScale) / distance[index]
					height[index] = (h + power * below) / (1 + power)
				else
					-- the bottom of a hollow silts up
					height[index] = h + (below - h) * 0.35
				end
			end
		end
		Symmetry.enforce(grid, height)
		Erosion.crumble(grid, height, options.talus, 1, pause)
		pause(pass / options.passes)
	end

	local flow = {}
	local top = log(count * areaScale / 40)
	for index = 1, count do
		local value = log(area[index] * areaScale / 12) / top
		flow[index] = value < 0 and 0 or value > 1 and 1 or value
	end
	Symmetry.enforce(grid, flow)
	return flow
end

return Erosion
