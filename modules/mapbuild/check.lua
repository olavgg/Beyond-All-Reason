-- Looks for what would spoil a game on the open map.

local Check = {}

local abs = math.abs
local floor = math.floor

local STEP = 64 -- elmos between the points that are looked at
local DEEPEST = 20 -- elmos of water a land unit can cross
local STEEPEST = 0.85 -- the steepest ground of the slowest climbers, tan(27 * 1.5 degrees)
local BASE_RADIUS = 192 -- elmos around a start where the first buildings go
local BASE_STEEPEST = 0.35
local METAL_REACH = 1200 -- elmos
local FEW_SPOTS = 3
local UNEVEN = 0.15 -- share of its metal by which the poorest side may be behind the richest
local SAME_DISTANCE = 32 -- elmos by which spots on the line between two sides may be closer to one of them

---@class MapCheckStart
---@field x number
---@field z number
---@field side integer

---@class MapCheckMap
---@field sizeX number Elmos.
---@field sizeZ number
---@field starts MapCheckStart[]
---@field metal {x: number, z: number, worth: number}[]
---@field isMetalMap boolean? There is metal everywhere, and no spots.
---@field losesTerrainTypes boolean? The open map has ground that slows units, which the built one will not have.
---@field height fun(x: number, z: number): number

---@class MapCheckFinding
---@field id "noStarts"|"oneStart"|"startWater"|"startSteep"|"startMetal"|"noMetal"|"unevenMetal"|"unreachable"|"terrainTypes"
---@field count integer? Start positions it is about.
---@field percent integer?

local function isSteep(map, start)
	for x = start.x - BASE_RADIUS, start.x + BASE_RADIUS, STEP do
		for z = start.z - BASE_RADIUS, start.z + BASE_RADIUS, STEP do
			if x >= 0 and z >= 0 and x + STEP <= map.sizeX and z + STEP <= map.sizeZ then
				local here = map.height(x, z)
				local rise = math.max(abs(map.height(x + STEP, z) - here), abs(map.height(x, z + STEP) - here))
				if rise > BASE_STEEPEST * STEP then
					return true
				end
			end
		end
	end
	return false
end

local function spotsNear(map, start)
	local count = 0
	for _, spot in ipairs(map.metal) do
		if math.distance2dSquared(spot.x, spot.z, start.x, start.z) < METAL_REACH * METAL_REACH then
			count = count + 1
		end
	end
	return count
end

---Every spot counts for the side that starts closest to it, or for each of the sides that are equally close.
---@return number behind Share by which the poorest side is behind the richest, 0 to 1.
local function metalGap(map)
	local worth = {} ---@type table<integer, number>
	for _, start in ipairs(map.starts) do
		worth[start.side] = 0
	end
	for _, spot in ipairs(map.metal) do
		local distances, closest = {}, math.huge ---@type table<integer, number>, number
		for _, start in ipairs(map.starts) do
			local distance = math.sqrt(math.distance2dSquared(spot.x, spot.z, start.x, start.z))
			distances[start.side] = math.min(distance, distances[start.side] or distance)
			closest = math.min(closest, distance)
		end
		local owners = {} ---@type integer[]
		for side, distance in pairs(distances) do
			if distance <= closest + SAME_DISTANCE then
				owners[#owners + 1] = side
			end
		end
		for _, side in ipairs(owners) do
			worth[side] = worth[side] + spot.worth / #owners
		end
	end
	local least, most = math.huge, 0
	for _, sum in pairs(worth) do
		least, most = math.min(least, sum), math.max(most, sum)
	end
	return most > 0 and 1 - least / most or 0
end

---How many starts a tank from the first start cannot drive to.
local function countCutOff(map)
	local countX, countZ = floor(map.sizeX / STEP), floor(map.sizeZ / STEP)
	local heights, reached = {}, {} ---@type number[], table<integer, true>
	for cellZ = 0, countZ - 1 do
		for cellX = 0, countX - 1 do
			heights[cellZ * countX + cellX] = map.height((cellX + 0.5) * STEP, (cellZ + 0.5) * STEP)
		end
	end
	local function cellOf(start)
		local cellX = math.max(0, math.min(countX - 1, floor(start.x / STEP)))
		local cellZ = math.max(0, math.min(countZ - 1, floor(start.z / STEP)))
		return cellZ * countX + cellX
	end

	local first = cellOf(map.starts[1])
	local open, last = { first }, 1
	reached[first] = true
	local function visit(from, cell)
		local height = heights[cell]
		if not reached[cell] and height > -DEEPEST and abs(height - heights[from]) <= STEEPEST * STEP then
			reached[cell] = true
			last = last + 1
			open[last] = cell
		end
	end
	local index = 1
	while index <= last do
		local cell = open[index]
		local cellX = cell % countX
		if cellX > 0 then
			visit(cell, cell - 1)
		end
		if cellX < countX - 1 then
			visit(cell, cell + 1)
		end
		if cell >= countX then
			visit(cell, cell - countX)
		end
		if cell < countX * (countZ - 1) then
			visit(cell, cell + countX)
		end
		index = index + 1
	end

	local count = 0
	for _, start in ipairs(map.starts) do
		if not reached[cellOf(start)] then
			count = count + 1
		end
	end
	return count
end

---@param map MapCheckMap
---@return MapCheckFinding[] findings Empty when nothing is wrong.
function Check.run(map)
	local findings = {} ---@type MapCheckFinding[]
	local starts = map.starts
	if #starts == 0 then
		findings[1] = { id = "noStarts" }
	elseif #starts == 1 then
		findings[1] = { id = "oneStart" }
	end

	local wet, steep, poor = 0, 0, 0
	for _, start in ipairs(starts) do
		if map.height(start.x, start.z) < 0 then
			wet = wet + 1
		elseif isSteep(map, start) then
			steep = steep + 1
		end
		if not map.isMetalMap and spotsNear(map, start) < FEW_SPOTS then
			poor = poor + 1
		end
	end
	if wet > 0 then
		findings[#findings + 1] = { id = "startWater", count = wet }
	end
	if steep > 0 then
		findings[#findings + 1] = { id = "startSteep", count = steep }
	end
	if #map.metal == 0 and not map.isMetalMap then
		findings[#findings + 1] = { id = "noMetal" }
	else
		if poor > 0 then
			findings[#findings + 1] = { id = "startMetal", count = poor }
		end
		local gap = #starts > 1 and not map.isMetalMap and metalGap(map) or 0
		if gap > UNEVEN then
			findings[#findings + 1] = { id = "unevenMetal", percent = floor(gap * 100 + 0.5) }
		end
	end
	local cutOff = #starts > 1 and countCutOff(map) or 0
	if cutOff > 0 then
		findings[#findings + 1] = { id = "unreachable", count = cutOff }
	end
	if map.losesTerrainTypes then
		findings[#findings + 1] = { id = "terrainTypes" }
	end
	return findings
end

return Check
