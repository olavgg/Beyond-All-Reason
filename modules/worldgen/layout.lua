-- Makes a generated landscape playable: start positions on level ground, lanes that vehicles can drive
-- from one side to the other, metal spots and geothermal vents. Everything is worked out for one side
-- and repeated for the others.

local Noise = require("modules/worldgen/noise")
local Symmetry = require("modules/worldgen/symmetry")

local Layout = {}

local floor = math.floor
local max = math.max
local min = math.min
local sqrt = math.sqrt
local abs = math.abs
local cos = math.cos
local sin = math.sin
local clamp = Noise.clamp
local lerp = Noise.lerp
local smoothstep = Noise.smoothstep

-- all distances in elmos
local PLAN_CELL = 64
local START_LEVEL_RADIUS = 260
local START_BLEND = 380
local LANE_RADIUS = 95
local LANE_BLEND = 170
local LANE_SAMPLE = 32
local LANE_WANDER = 90
local LANE_WANDER_LENGTH = 620
-- rise over run; the slowest vehicles still climb 0.85
local LANE_SLOPE = 0.3
local STEEP_SLOPE = 0.5
local METAL_SLOPE = 0.28
local METAL_GAP = 110 -- between the spots of neighbouring starts
local NUDGE = 40
local FORD_HEIGHT = -9
local DRY_HEIGHT = 12
local SQUARE_ROOT_2 = 1.41421356
local CLOSEST_STARTS = 420 -- elmos

---Bilinear height at a point given from the map centre.
local function heightAt(grid, height, x, z)
	local countX = grid.countX
	local gx = clamp((x + grid.halfX) / grid.cell, 0, countX - 1)
	local gz = clamp((z + grid.halfZ) / grid.cell, 0, grid.countZ - 1)
	local i, j = min(floor(gx), countX - 2), min(floor(gz), grid.countZ - 2) ---@type number, number
	local fx, fz = gx - i, gz - j
	local index = j * countX + i + 1
	local low = height[index] + (height[index + 1] - height[index]) * fx
	local high = height[index + countX] + (height[index + countX + 1] - height[index + countX]) * fx
	return low + (high - low) * fz
end

local function slopeAt(grid, height, x, z, reach)
	local dx = heightAt(grid, height, x + reach, z) - heightAt(grid, height, x - reach, z)
	local dz = heightAt(grid, height, x, z + reach) - heightAt(grid, height, x, z - reach)
	return sqrt(dx * dx + dz * dz) / (2 * reach)
end

---Runs `visit(index, distance)` for the cells within `radius` of a point.
local function eachCell(grid, x, z, radius, visit)
	local cell, countX = grid.cell, grid.countX
	local gx, gz = (x + grid.halfX) / cell, (z + grid.halfZ) / cell
	local cells = radius / cell
	for j = max(0, floor(gz - cells)), min(grid.countZ - 1, floor(gz + cells) + 1) do
		for i = max(0, floor(gx - cells)), min(countX - 1, floor(gx + cells) + 1) do
			local distance = sqrt((i - gx) ^ 2 + (j - gz) ^ 2) * cell
			if distance <= radius then
				visit(j * countX + i + 1, distance)
			end
		end
	end
end

---The coarse map that start positions and lanes are planned on.
---@class WorldgenPlan
---@field countX integer
---@field countZ integer
---@field height WorldgenField
---@field slope WorldgenField Steepest way out of the cell, rise over run.
local function newPlan(grid, height, pause)
	local countX, countZ = floor(2 * grid.halfX / PLAN_CELL + 0.5) + 1, floor(2 * grid.halfZ / PLAN_CELL + 0.5) + 1
	local plan = { countX = countX, countZ = countZ, height = {}, slope = {} }
	local index = 0
	for j = 0, countZ - 1 do
		for i = 0, countX - 1 do
			index = index + 1
			plan.height[index] = heightAt(grid, height, i * PLAN_CELL - grid.halfX, j * PLAN_CELL - grid.halfZ)
		end
	end
	pause()
	index = 0
	local heights = plan.height ---@type WorldgenField
	for j = 0, countZ - 1 do
		for i = 0, countX - 1 do
			index = index + 1
			local h = heights[index]
			local steepest = 0 ---@type number
			if i > 0 then
				steepest = max(steepest, abs(h - heights[index - 1]))
			end
			if i < countX - 1 then
				steepest = max(steepest, abs(h - heights[index + 1]))
			end
			if j > 0 then
				steepest = max(steepest, abs(h - heights[index - countX]))
			end
			if j < countZ - 1 then
				steepest = max(steepest, abs(h - heights[index + countX]))
			end
			plan.slope[index] = steepest / PLAN_CELL
		end
	end
	return plan
end

local function planIndex(grid, plan, x, z)
	local i = clamp(floor((x + grid.halfX) / PLAN_CELL + 0.5), 0, plan.countX - 1)
	local j = clamp(floor((z + grid.halfZ) / PLAN_CELL + 0.5), 0, plan.countZ - 1)
	return j * plan.countX + i + 1
end

local function planPosition(grid, plan, index)
	local i = (index - 1) % plan.countX
	return i * PLAN_CELL - grid.halfX, (index - 1 - i) / plan.countX * PLAN_CELL - grid.halfZ
end

---How far from the front the home side reaches.
local function frontReach(homeDistance, reachX, reachZ)
	local farthest = 0
	for x = -reachX, reachX, reachX do
		for z = -reachZ, reachZ, reachZ do
			farthest = max(farthest, homeDistance(x, z))
		end
	end
	return farthest
end

---Picks the start positions of the home side: level, dry, away from the front and from each other. A small
---map may have room for fewer than asked for.
local function chooseStarts(grid, plan, recipe, landscape, homeDistance, random, pause)
	local perSide = clamp(floor(recipe.perSide + 0.5), 1, 16)
	local shorter = 2 * min(grid.halfX, grid.halfZ)
	local margin = clamp(shorter * 0.07, 380, 800)
	local alone = #grid.symmetry.transforms == 1
	local wanted = alone and perSide * 2 or perSide
	local sideArea = 4 * grid.halfX * grid.halfZ / #grid.symmetry.transforms
	local spacing = alone and max(sqrt(sideArea / wanted) * 0.9, 500)
		or clamp(sqrt(sideArea / wanted) * 0.62, 500, 3600)
	local reachX, reachZ = grid.halfX - margin, grid.halfZ - margin
	-- a long map has its bases further from the front than a square one of the same width
	local extent = shorter
	if not alone then
		local reachSquare = min(reachX, reachZ)
		extent = shorter * frontReach(homeDistance, reachX, reachZ) / frontReach(homeDistance, reachSquare, reachSquare)
	end
	local depth = extent * (#grid.symmetry.transforms == 4 and 0.2 or 0.26)

	local candidates = {}
	local reach = floor(START_BLEND / PLAN_CELL * 0.8)
	for index = 1, plan.countX * plan.countZ do
		local x, z = planPosition(grid, plan, index)
		local home = homeDistance(x, z)
		if abs(x) < reachX and abs(z) < reachZ and home > depth * 0.55 then
			-- how much earth has to move to make a base here
			local own = plan.height[index]
			local rough, wet, samples = 0, 0, 0 ---@type number, number, integer
			for dj = -reach, reach, 2 do
				for di = -reach, reach, 2 do
					local other = index + dj * plan.countX + di
					local h = plan.height[other]
					if h then
						rough = rough + min(abs(h - own), 160)
						if h < DRY_HEIGHT then
							wet = wet + 1
						end
						samples = samples + 1
					end
				end
			end
			rough, wet = rough / samples, wet / samples
			local dryness = wet * 260
			-- without sides, starts belong near the edge of the map, where they are far from each other
			local placement = alone and 90 * (1 - max(abs(x) / reachX, abs(z) / reachZ))
				or abs(home - depth * 1.25) / extent * (landscape.needsLand and 60 or 170)
			candidates[#candidates + 1] = {
				x = x,
				z = z,
				score = rough + dryness + placement + random() * 14,
			}
		end
		if index % 512 == 0 then
			pause()
		end
	end

	local starts = {}
	while #starts < wanted and #candidates > 0 do
		local best = candidates[1]
		local bestScore, bestDistance = math.huge, 0
		for _, candidate in ipairs(candidates) do
			local crowding, nearest = 0, math.huge ---@type number, number
			for s = 1, #starts do
				local distance = Noise.length(candidate.x - starts[s].x, candidate.z - starts[s].z)
				crowding = crowding + 260 * (1 - smoothstep(spacing * 0.4, spacing, distance))
				nearest = min(nearest, distance)
			end
			if nearest < CLOSEST_STARTS then
				crowding = crowding + 2000
			end
			local score = candidate.score + crowding
			if score < bestScore then
				best, bestScore, bestDistance = candidate, score, nearest
			end
		end
		if bestDistance < CLOSEST_STARTS then
			break
		end
		starts[#starts + 1] = { x = best.x, z = best.z }
		pause()
	end
	return starts
end

---Gives every start an island if it lies in the sea.
---@param coast WorldgenField Noise that bends the shoreline.
local function raiseIslands(grid, height, starts, coast)
	for _, start in ipairs(starts) do
		eachCell(grid, start.x, start.z, 1300, function(index, distance)
			local bent = distance * (1 + coast[index] * 0.65)
			local wanted = 80 - 150 * smoothstep(330, 1000, bent) - 280 * smoothstep(800, 1300, distance)
			if height[index] < wanted then
				height[index] = wanted
			end
		end)
	end
end

---How much higher or lower a lane may be at a point than a start nearby.
local function roomBeside(start, x, z)
	return LANE_SLOPE * max(0, Noise.length(x - start.x, z - start.z) - START_LEVEL_RADIUS - LANE_RADIUS)
end

---Brings the levels of neighbouring starts so close together that a lane fits between them.
local function matchLevels(starts)
	for _ = 1, 12 do
		for n, start in ipairs(starts) do
			for m = n + 1, #starts do
				local other = starts[m]
				local room =
					max(0, roomBeside(start, other.x, other.z) - LANE_SLOPE * (START_LEVEL_RADIUS + LANE_RADIUS))
				local excess = abs(start.height - other.height) - room
				if excess > 0 then
					local change = (start.height > other.height and -0.5 or 0.5) * excess
					start.height, other.height = start.height + change, other.height - change
				end
			end
		end
	end
end

---Levels the ground of a base and eases it into the surroundings.
local function levelStarts(grid, height, worn, starts, wetMap)
	for _, start in ipairs(starts) do
		local sum, samples = 0, 0
		eachCell(grid, start.x, start.z, START_LEVEL_RADIUS * 1.3, function(index)
			sum = sum + height[index]
			samples = samples + 1
		end)
		start.height = max(sum / samples, wetMap and 34 or -math.huge)
	end
	matchLevels(starts)
	for _, start in ipairs(starts) do
		local level = start.height
		eachCell(grid, start.x, start.z, START_LEVEL_RADIUS + START_BLEND, function(index, distance)
			local weight = 1 - smoothstep(START_LEVEL_RADIUS, START_LEVEL_RADIUS + START_BLEND, distance)
			height[index] = lerp(height[index], level, weight)
			worn[index] = max(worn[index], 0.55 * (1 - smoothstep(60, START_LEVEL_RADIUS * 1.15, distance)))
		end)
	end
end

---Cheapest way from one point to every plan cell; steep and wet cells are expensive.
---@return WorldgenCells previous The cell before each cell on its way.
---@return WorldgenField cost
local function spreadFrom(grid, plan, x, z, busy, pause)
	local countX, count = plan.countX, plan.countX * plan.countZ
	local cost, previous, enter = {}, {}, {} ---@type number[], WorldgenCells, WorldgenField
	for index = 1, count do
		cost[index] = math.huge
		local steep = max(0, plan.slope[index] - LANE_SLOPE)
		local deep = plan.height[index] < FORD_HEIGHT and 3 + min(8, -plan.height[index] * 0.05) or 0
		local border = 0
		local column, row = (index - 1) % countX, floor((index - 1) / countX)
		if column < 3 or row < 3 or column > countX - 4 or row > plan.countZ - 4 then
			border = 4
		end
		enter[index] = 1 + min(12, steep * 9 + steep * steep * 14) + deep + border + (busy[index] or 0)
	end

	-- binary heap of cells by cost
	local heapCell, heapCost, size = {}, {}, 0
	local function push(cell, value)
		size = size + 1
		local place = size
		while place > 1 do
			local parent = floor(place / 2)
			if heapCost[parent] <= value then
				break
			end
			heapCell[place], heapCost[place] = heapCell[parent], heapCost[parent]
			place = parent
		end
		heapCell[place], heapCost[place] = cell, value
	end
	local function pop()
		local cell, value = heapCell[1], heapCost[1]
		local lastCell, lastCost = heapCell[size], heapCost[size]
		size = size - 1
		local place = 1
		while true do
			local child = place * 2
			if child > size then
				break
			end
			if child < size and heapCost[child + 1] < heapCost[child] then
				child = child + 1
			end
			if heapCost[child] >= lastCost then
				break
			end
			heapCell[place], heapCost[place] = heapCell[child], heapCost[child]
			place = child
		end
		heapCell[place], heapCost[place] = lastCell, lastCost
		return cell, value
	end

	local offsets = { -1, 1, -countX, countX, -countX - 1, -countX + 1, countX - 1, countX + 1 }
	local first = planIndex(grid, plan, x, z)
	cost[first] = 0
	push(first, 0)
	local steps = 0
	while size > 0 do
		local cell, value = pop()
		if value <= cost[cell] then
			local column = (cell - 1) % countX
			for n = 1, 8 do
				local other = cell + offsets[n]
				if other >= 1 and other <= count and abs((other - 1) % countX - column) <= 1 then
					local total = value + enter[other] * (n > 4 and SQUARE_ROOT_2 or 1)
					if total < cost[other] then
						cost[other] = total
						previous[other] = cell
						push(other, total)
					end
				end
			end
		end
		steps = steps + 1
		if steps % 2048 == 0 then
			pause()
		end
	end
	return previous, cost
end

---The way back from a plan cell as a smooth, slightly winding line of points.
local function tracePath(grid, plan, previous, target, wander)
	local cells = {} ---@type table<integer, {x: number, z: number}>
	local index = target ---@type integer?
	while index do
		local x, z = planPosition(grid, plan, index)
		table.insert(cells, 1, { x = x, z = z })
		index = previous[index]
	end
	-- the grid only knows eight directions; averaging rounds the corners
	for _ = 1, 24 do
		local smooth = {} ---@type table<integer, {x: number, z: number}>
		for n = 1, #cells do
			local before, after = cells[max(1, n - 1)], cells[min(#cells, n + 1)]
			if n == 1 or n == #cells then
				smooth[n] = cells[n]
			else
				smooth[n] = {
					x = (before.x + cells[n].x * 2 + after.x) / 4,
					z = (before.z + cells[n].z * 2 + after.z) / 4,
				}
			end
		end
		cells = smooth
	end
	for n = 2, #cells - 1 do
		local cell = cells[n]
		-- the ends stay put, so lanes meet
		local loose = smoothstep(0, 7, min(n - 1, #cells - n)) * LANE_WANDER
		local x, z = cell.x / LANE_WANDER_LENGTH, cell.z / LANE_WANDER_LENGTH
		cell.x, cell.z = cell.x + wander(x, z) * loose, cell.z + wander(x + 37.4, z - 11.8) * loose
	end
	local points = { cells[1] }
	for n = 2, #cells do
		local from, to = cells[n - 1], cells[n]
		local length = Noise.length(to.x - from.x, to.z - from.z)
		local parts = max(1, floor(length / LANE_SAMPLE + 0.5))
		for part = 1, parts do
			points[#points + 1] = { x = lerp(from.x, to.x, part / parts), z = lerp(from.z, to.z, part / parts) }
		end
	end
	return points
end

---Gives a lane a height profile no steeper than LANE_SLOPE, halfway between digging and filling. Inside a base
---it keeps to the levelled ground.
local function gradeLane(grid, height, points, allStarts)
	local count = #points
	local cut, fill, along = {}, {}, { 0 } ---@type WorldgenField, WorldgenField, WorldgenField
	for n = 1, count do
		local h = heightAt(grid, height, points[n].x, points[n].z)
		cut[n] = max(h, FORD_HEIGHT)
		fill[n] = cut[n]
		if n > 1 then
			along[n] = along[n - 1] + Noise.length(points[n].x - points[n - 1].x, points[n].z - points[n - 1].z)
		end
	end
	for n = 2, count do
		local rise = LANE_SLOPE * (along[n] - along[n - 1])
		cut[n] = min(cut[n], cut[n - 1] + rise)
		fill[n] = max(fill[n], fill[n - 1] - rise)
	end
	for n = count - 1, 1, -1 do
		local rise = LANE_SLOPE * (along[n + 1] - along[n])
		cut[n] = min(cut[n], cut[n + 1] + rise)
		fill[n] = max(fill[n], fill[n + 1] - rise)
	end
	for n = 1, count do
		local point = points[n]
		point.height = (cut[n] + fill[n]) / 2
		for _, start in ipairs(allStarts) do
			local room = roomBeside(start, point.x, point.z)
			point.height = clamp(point.height, start.height - room, start.height + room)
		end
	end
end

---Presses the lanes into the ground.
local function digLanes(grid, height, worn, lanes, pause)
	local weights, sums, strongest = {}, {}, {}
	local touched = {}
	local reach = LANE_RADIUS + LANE_BLEND
	local transforms = grid.symmetry.transforms
	for _, points in ipairs(lanes) do
		for n = 1, #points do
			local point = points[n]
			for t = 1, #transforms do
				local x, z = Symmetry.apply(transforms[t], point.x, point.z)
				eachCell(grid, x, z, reach, function(index, distance)
					local weight = 1 - smoothstep(LANE_RADIUS, reach, distance)
					if weight > 0 then
						if not weights[index] then
							weights[index], sums[index], strongest[index] = 0, 0, 0
							touched[#touched + 1] = index
						end
						-- cubed, so the nearest part of the lane decides
						local share = weight * weight * weight
						weights[index] = weights[index] + share
						sums[index] = sums[index] + share * point.height
						if weight > strongest[index] then
							strongest[index] = weight
						end
					end
				end)
			end
			if n % 8 == 0 then
				pause()
			end
		end
	end
	for n = 1, #touched do
		local index = touched[n]
		if weights[index] > 1e-6 then
			height[index] = lerp(height[index], sums[index] / weights[index], strongest[index])
			worn[index] = max(worn[index], smoothstep(0.86, 1, strongest[index]) * 0.8)
		end
	end
end

---Lanes from the home side to the front: straight through the middle and around both flanks. The images
---on the other sides complete them.
local function planLanes(grid, plan, starts, homeDistance, wander, pause)
	local transforms = grid.symmetry.transforms
	local lanes = {}
	if #transforms == 1 then
		local previous = spreadFrom(grid, plan, starts[1].x, starts[1].z, {}, pause)
		for s = 2, #starts do
			lanes[#lanes + 1] = tracePath(grid, plan, previous, planIndex(grid, plan, starts[s].x, starts[s].z), wander)
		end
	else
		-- front cells, sorted by where along the front they lie
		local front = {}
		for index = 1, plan.countX * plan.countZ do
			local x, z = planPosition(grid, plan, index)
			if abs(homeDistance(x, z)) < PLAN_CELL * 0.75 then
				if abs(x) < grid.halfX * 0.86 and abs(z) < grid.halfZ * 0.86 then
					front[#front + 1] = { index = index, x = x, z = z, reach = Noise.length(x, z) }
				end
			end
		end
		local farthest = 0
		for n = 1, #front do
			farthest = max(farthest, front[n].reach)
		end

		local home = starts[1]
		for s = 2, #starts do
			if homeDistance(starts[s].x, starts[s].z) < homeDistance(home.x, home.z) then
				home = starts[s]
			end
		end
		local previous, cost = spreadFrom(grid, plan, home.x, home.z, {}, pause)
		for s = 1, #starts do
			if starts[s] ~= home then
				lanes[#lanes + 1] =
					tracePath(grid, plan, previous, planIndex(grid, plan, starts[s].x, starts[s].z), wander)
			end
		end

		-- A turned side reaches the crossing by the way that starts at the turned crossing on the home
		-- front, so that way is needed too. Mirrored sides share the crossing itself.
		local function waysTo(cell)
			local targets, total, seen = {}, 0, {}
			for t = 1, #transforms do
				local x, z = Symmetry.apply(transforms[t], cell.x, cell.z)
				local index = planIndex(grid, plan, x, z)
				if abs(homeDistance(x, z)) < PLAN_CELL * 0.75 and not seen[index] then
					seen[index] = true
					targets[#targets + 1] = index
					total = total + (cost[index] or math.huge)
				end
			end
			return targets, total / #targets
		end

		-- the cheapest crossing of each third of the front
		local cheapest, ways = {}, {}
		for _, cell in ipairs(front) do
			local targets, total = waysTo(cell)
			local part = "middle"
			if cell.reach > farthest * 0.42 then
				local right = cell.x + cell.z * 0.37 > 0
				if grid.symmetry.id == "quad" then
					-- a quarter has two borders, and each needs a crossing
					right = abs(cell.x) > abs(cell.z)
				end
				part = right and "right" or "left"
			end
			if not ways[part] or total < cheapest[part] then
				cheapest[part], ways[part] = total, targets
			end
		end
		local laid = {}
		for _, part in ipairs({ "middle", "left", "right" }) do
			for _, target in ipairs(ways[part] or {}) do
				if not laid[target] then
					laid[target] = true
					lanes[#lanes + 1] = tracePath(grid, plan, previous, target, wander)
				end
			end
		end
	end
	return lanes
end

---Adds a point and its images on the other sides; an image that falls on the point itself is left out.
local function addForAll(grid, list, x, z, amount, nearest)
	local images = {}
	for t, transform in ipairs(grid.symmetry.transforms) do
		local ix, iz = Symmetry.apply(transform, x, z)
		local fresh = true
		for n = 1, #images do
			local distance = Noise.length(ix - images[n].x, iz - images[n].z)
			if distance < 24 then
				fresh = false
			elseif distance < nearest then
				return false
			end
		end
		if fresh then
			images[#images + 1] = { x = ix, z = iz, amount = amount, side = t }
		end
	end
	for n = 1, #images do
		list[#list + 1] = images[n]
	end
	return true
end

---How far a point is from its own images on the other sides.
local function distanceToImages(grid, x, z)
	local nearest = math.huge
	for t = 2, #grid.symmetry.transforms do
		local ix, iz = Symmetry.apply(grid.symmetry.transforms[t], x, z)
		nearest = min(nearest, Noise.length(ix - x, iz - z))
	end
	return nearest
end

local function distanceToNearest(list, x, z)
	local nearest = math.huge
	for n = 1, #list do
		local distance = Noise.length(x - list[n].x, z - list[n].z)
		if distance < nearest then
			nearest = distance
		end
	end
	return nearest
end

---Three spots around each start, then one to fight over in the middle, then spots spread over the map.
---@return table[] metal The spots of all sides.
---@return table[] places The spots of the home side.
local function placeMetal(grid, height, recipe, landscape, starts, homeDistance, random, pause)
	local metal, places = {}, {}
	local alone = #grid.symmetry.transforms == 1

	local function place(x, z, amount, nearest)
		if addForAll(grid, metal, x, z, amount, nearest) then
			places[#places + 1] = { x = x, z = z, amount = amount, dry = heightAt(grid, height, x, z) > 0 }
		end
	end

	for _, start in ipairs(starts) do
		local turn = random() * 6.2831853
		for spot = 0, 2 do
			local bestX, bestZ, bestScore
			for try = 0, 19 do
				local angle = turn + (spot + (try % 4) * 0.2 - 0.3) * 2.0943951
				local distance = 250 + floor(try / 4) * 85
				local x, z = start.x + cos(angle) * distance, start.z + sin(angle) * distance
				local dry = heightAt(grid, height, x, z) > 4 and 0 or 5
				local gap = min(distanceToNearest(metal, x, z), distanceToImages(grid, x, z))
				local score = slopeAt(grid, height, x, z, 40) + dry + try * 0.004 + (gap < METAL_GAP and 5 or 0)
				if abs(x) < grid.halfX - 80 and abs(z) < grid.halfZ - 80 and (not bestScore or score < bestScore) then
					bestX, bestZ, bestScore = x, z, score
				end
			end
			if bestX then
				place(bestX, bestZ, 2.0, 60)
			end
		end
	end

	if heightAt(grid, height, 0, 0) > 4 and slopeAt(grid, height, 0, 0, 48) < STEEP_SLOPE then
		place(0, 0, 3.0, 0)
	end

	local spacing = lerp(1500, 620, recipe.metalDensity)
	local tries = floor(16 * grid.halfX * grid.halfZ / (spacing * spacing)) + 40
	for try = 1, tries do
		local x = (random() * 2 - 1) * (grid.halfX - 160)
		local z = (random() * 2 - 1) * (grid.halfZ - 160)
		if alone or homeDistance(x, z) > 0 then
			local h = heightAt(grid, height, x, z)
			local fits = h > 4 or (landscape.needsLand and h < -30 and random() < 0.35)
			if
				fits
				and slopeAt(grid, height, x, z, 48) < METAL_SLOPE
				and distanceToNearest(metal, x, z) > spacing * (0.72 + 0.3 * random())
			then
				place(x, z, 1.5, spacing * 0.6)
			end
		end
		if try % 64 == 0 then
			pause()
		end
	end
	return metal, places
end

---Puts the metal spots or vents of a draft on the finer ground, a little aside where that turned out steep or has
---another coast.
local function placeDraft(grid, height, places)
	local list = {}
	for _, spot in ipairs(places) do
		local bestX, bestZ, bestScore = spot.x, spot.z, math.huge
		for ring = 0, spot.x == 0 and spot.z == 0 and 0 or 2 do
			for step = 0, ring == 0 and 0 or 7 do
				local angle = step * 0.7853982
				local x, z = spot.x + cos(angle) * ring * NUDGE, spot.z + sin(angle) * ring * NUDGE
				local steep = max(0, slopeAt(grid, height, x, z, 40) - METAL_SLOPE)
				local fits = (heightAt(grid, height, x, z) > 0) == spot.dry
				local score = steep + ring * 0.01 + (fits and 0 or 5)
				if score < bestScore then
					bestX, bestZ, bestScore = x, z, score
				end
			end
		end
		addForAll(grid, list, bestX, bestZ, spot.amount, 0)
	end
	return list
end

---@return table[] vents The vents of all sides.
---@return table[] places The vents of the home side.
local function placeVents(grid, height, starts, metal, homeDistance, random)
	local vents, places = {}, {}
	local alone = #grid.symmetry.transforms == 1
	local wanted = clamp(floor(grid.halfX * grid.halfZ / 9e6 + 0.5), 1, 4)
	local allStarts = {}
	for _, start in ipairs(starts) do
		addForAll(grid, allStarts, start.x, start.z, 0, 0)
	end
	for _ = 1, 600 do
		if #places >= wanted then
			break
		end
		local x = (random() * 2 - 1) * (grid.halfX - 260)
		local z = (random() * 2 - 1) * (grid.halfZ - 260)
		if
			(alone or homeDistance(x, z) > 120)
			and heightAt(grid, height, x, z) > 12
			and slopeAt(grid, height, x, z, 64) < 0.16
			and distanceToNearest(metal, x, z) > 190
			and distanceToNearest(allStarts, x, z) > 620
			and distanceToNearest(vents, x, z) > 1300
		then
			if addForAll(grid, vents, x, z, 0, 500) then
				places[#places + 1] = { x = x, z = z, amount = 0, dry = true }
			end
		end
	end
	return vents, places
end

---Where everything goes, worked out on a coarse grid. A finer one repeats it, so that a world looks like its
---preview.
---@class WorldgenDraft
---@field starts {x: number, z: number}[] On the home side, from the map centre.
---@field lanes {x: number, z: number}[][]
---@field metal WorldgenPlace[]
---@field vents WorldgenPlace[]

---@class WorldgenPlace
---@field x number From the map centre.
---@field z number
---@field amount number
---@field dry boolean Above the sea.

---@param grid WorldgenGrid
---@param height WorldgenField Changed in place.
---@param fields table<string, WorldgenField>
---@param recipe WorldgenRecipe
---@param landscape WorldgenLandscape
---@param draft WorldgenDraft?
---@param pause fun()
---@return {worn: WorldgenField, starts: table[], metal: table[], vents: table[], draft: WorldgenDraft}
function Layout.build(grid, height, fields, recipe, landscape, draft, pause)
	local random = Noise.newRandom(recipe.seed + 5)
	local homeDistance = Symmetry.homeDistance(grid.symmetry)
	local worn = {}
	for index = 1, #height do
		worn[index] = 0
	end

	local starts = draft and draft.starts
		or chooseStarts(grid, newPlan(grid, height, pause), recipe, landscape, homeDistance, random, pause)
	local allStarts = {}
	for _, start in ipairs(starts) do
		addForAll(grid, allStarts, start.x, start.z, 0, 0)
	end
	if landscape.needsLand then
		raiseIslands(grid, height, allStarts, fields.medium)
	end
	levelStarts(grid, height, worn, allStarts, recipe.waterLevel > 0)
	pause()

	local lanes = {}
	if draft then
		lanes = draft.lanes
	elseif not landscape.needsLand and #starts > 0 then
		local plan = newPlan(grid, height, pause)
		lanes = planLanes(grid, plan, starts, homeDistance, Noise.newNoise(recipe.seed + 71), pause)
	end
	for _, points in ipairs(lanes) do
		gradeLane(grid, height, points, allStarts)
	end
	digLanes(grid, height, worn, lanes, pause)
	Symmetry.enforce(grid, height)
	Symmetry.enforce(grid, worn)
	pause()

	local metal, metalPlaces, vents, ventPlaces
	if draft then
		metal, metalPlaces = placeDraft(grid, height, draft.metal), draft.metal
		vents, ventPlaces = placeDraft(grid, height, draft.vents), draft.vents
	else
		metal, metalPlaces = placeMetal(grid, height, recipe, landscape, starts, homeDistance, random, pause)
		vents, ventPlaces = placeVents(grid, height, starts, metal, homeDistance, random)
	end

	local function toWorld(list)
		for _, entry in ipairs(list) do
			entry.x, entry.z = entry.x + grid.halfX, entry.z + grid.halfZ
		end
		return list
	end
	return {
		worn = worn,
		starts = toWorld(allStarts),
		metal = toWorld(metal),
		vents = toWorld(vents),
		draft = { starts = starts, lanes = lanes, metal = metalPlaces, vents = ventPlaces },
	}
end

return Layout
