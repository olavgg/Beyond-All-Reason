-- The landscape types of the world generator.
--
-- A landscape turns a few symmetric noise fields into a ground height for every cell. Heights are
-- elmos above an arbitrary level: the sea level is chosen afterwards from the requested water cover.
--
-- Fields (all cover the grid, about [-1, 1] unless noted):
--   broad    large rolling shapes
--   medium   shapes a base would cover
--   ridges   mountain crests, [0, 1]
--   regions  very large areas, to tell highlands from lowlands
--   front    distance in elmos to the line between the sides, with wandering bends

local Noise = require("modules/worldgen/noise")

local abs = math.abs
local floor = math.floor
local max = math.max
local min = math.min
local sqrt = math.sqrt
local clamp = Noise.clamp
local lerp = Noise.lerp
local smoothstep = Noise.smoothstep

---Slider values (0 to 1) a landscape starts with.
---@class WorldgenDefaults
---@field hilliness number
---@field roughness number
---@field featureScale number
---@field jaggedness number
---@field waterLevel number
---@field islandness number
---@field erosion number

---What a landscape gets to see.
---@class WorldgenShapeInput
---@field fields table<string, WorldgenField>
---@field relief number Height scale, 1 at the middle of the hilliness slider.
---@field steepness number Jaggedness slider, 0 to 1.
---@field halfX number
---@field halfZ number
---@field wavelength number Size of the broad shapes in elmos.

---@class WorldgenLandscape
---@field id string
---@field defaults WorldgenDefaults
---@field fields string[]
---@field needsLand boolean? Start positions get an island of their own.
---@field craters boolean? Covers the ground with craters.
---@field newShape fun(input: WorldgenShapeInput): fun(index: integer, x: number, z: number): number

---Turns a slope into flat steps with cliffs between them. The cliffs become slopes where `sharpness`
---is low, which gives vehicles a way up.
---@param value number Height in steps.
---@param sharpness number 0 leaves the slope as it is, 1 gives near vertical cliffs.
local function terrace(value, sharpness)
	local step = floor(value)
	local rise = value - step
	local half = lerp(0.5, 0.05, sharpness)
	local cliff = smoothstep(0.5 - half, 0.5 + half, rise)
	return step + lerp(rise, cliff, min(1, sharpness * 2.5))
end

---How far out a point is: 0 in the centre, 1 at the middle of each map edge.
local function edgeDistance(input)
	local halfX, halfZ = input.halfX, input.halfZ
	return function(x, z)
		local nx, nz = x / halfX, z / halfZ
		return sqrt(nx * nx + nz * nz)
	end
end

-- height of a volcano's rim, as a share of the cone it was cut from
local RIM = 0.6

---@type WorldgenLandscape[]
local LANDSCAPES = {
	{
		id = "hills",
		defaults = {
			hilliness = 0.45,
			roughness = 0.4,
			featureScale = 0.5,
			jaggedness = 0.25,
			waterLevel = 0.04,
			islandness = 0,
			erosion = 0.45,
		},
		fields = { "broad", "medium", "regions" },
		newShape = function(input)
			local broad, medium, regions = input.fields.broad, input.fields.medium, input.fields.regions
			local relief = input.relief
			return function(index)
				local height = broad[index] * 1.5
				-- wide, nearly flat lowlands leave room for bases
				if height < 0 then
					height = height * 0.35
				end
				local upland = smoothstep(-0.3, 0.5, regions[index])
				return relief * (height * 230 * (0.55 + 0.6 * upland) + medium[index] * (18 + 55 * max(0, height)))
			end
		end,
	},
	{
		id = "mountains",
		defaults = {
			hilliness = 0.6,
			roughness = 0.6,
			featureScale = 0.5,
			jaggedness = 0.5,
			waterLevel = 0.03,
			islandness = 0,
			erosion = 0.75,
		},
		fields = { "broad", "medium", "ridges", "regions" },
		newShape = function(input)
			local fields = input.fields
			local broad, medium, ridges, regions = fields.broad, fields.medium, fields.ridges, fields.regions
			local relief = input.relief
			local sharpness = lerp(1.5, 2.3, input.steepness)
			return function(index)
				local range = smoothstep(-0.12, 0.42, regions[index] + broad[index] * 0.55)
				local crest = ridges[index] ^ sharpness
				local plain = broad[index] * 45 + medium[index] * 14
				return relief * (plain + range * (90 + crest * 780 + medium[index] * 50))
			end
		end,
	},
	{
		id = "canyons",
		defaults = {
			hilliness = 0.55,
			roughness = 0.45,
			featureScale = 0.4,
			jaggedness = 0.7,
			waterLevel = 0,
			islandness = 0,
			erosion = 0.35,
		},
		fields = { "broad", "medium", "regions" },
		newShape = function(input)
			local fields = input.fields
			local broad, medium, regions = fields.broad, fields.medium, fields.regions
			local relief = input.relief
			local sharpness = lerp(0.35, 0.95, input.steepness)
			return function(index)
				-- the gorges follow the lines where the broad noise crosses zero
				local depth = abs(broad[index] + medium[index] * 0.16)
				local width = 0.1 + 0.05 * regions[index]
				local wall = smoothstep(width, width + 0.17, depth)
				local mesa = terrace(wall * 2.6 + regions[index] * 0.5 * wall, sharpness)
				return relief * (mesa * 105 + medium[index] * 12 + wall * max(0, regions[index]) * 90)
			end
		end,
	},
	{
		id = "highlands",
		defaults = {
			hilliness = 0.5,
			roughness = 0.2,
			featureScale = 0.5,
			jaggedness = 0.65,
			waterLevel = 0.03,
			islandness = 0,
			erosion = 0.3,
		},
		fields = { "broad", "medium", "regions" },
		newShape = function(input)
			local broad, medium, regions = input.fields.broad, input.fields.medium, input.fields.regions
			local relief = input.relief
			local steepness = input.steepness
			return function(index)
				local level = (broad[index] * 1.25 + regions[index] * 0.6 + 1) * 1.9
				-- cliffs give way to ramps where the medium noise is low
				local sharpness = steepness * smoothstep(-0.32, -0.02, medium[index])
				return relief * (terrace(level, sharpness) * 105 + medium[index] * 9)
			end
		end,
	},
	{
		id = "river",
		defaults = {
			hilliness = 0.45,
			roughness = 0.4,
			featureScale = 0.5,
			jaggedness = 0.35,
			waterLevel = 0.1,
			islandness = 0,
			erosion = 0.45,
		},
		fields = { "broad", "medium", "ridges", "regions", "front" },
		newShape = function(input)
			local fields = input.fields
			local broad, medium, ridges, regions = fields.broad, fields.medium, fields.ridges, fields.regions
			local front = fields.front
			local relief = input.relief
			local reach = min(input.halfX, input.halfZ)
			return function(index)
				local distance = abs(front[index])
				local width = reach * (0.075 + 0.03 * regions[index])
				local bank = smoothstep(width * 0.45, width * 1.7, distance)
				local valley = smoothstep(width * 1.4, reach * 0.62, distance)
				local hills = max(0, broad[index] * 1.4 + 0.15) * 200 + ridges[index] ^ 2 * 190 * valley
				local floor_ = medium[index] * 10 + 14
				return relief * (valley * hills) + bank * (62 + floor_) - 62
			end
		end,
	},
	{
		id = "islands",
		defaults = {
			hilliness = 0.5,
			roughness = 0.5,
			featureScale = 0.4,
			jaggedness = 0.35,
			waterLevel = 0.55,
			islandness = 0.45,
			erosion = 0.55,
		},
		fields = { "broad", "medium", "ridges" },
		needsLand = true,
		newShape = function(input)
			local broad, medium, ridges = input.fields.broad, input.fields.medium, input.fields.ridges
			local relief = input.relief
			return function(index)
				local mass = broad[index] * 1.5 + medium[index] * 0.2
				local inland = smoothstep(0.12, 0.75, mass)
				return mass * 170 + relief * inland * (ridges[index] ^ 1.7 * 420 + 30)
			end
		end,
	},
	{
		id = "atoll",
		defaults = {
			hilliness = 0.4,
			roughness = 0.45,
			featureScale = 0.45,
			jaggedness = 0.3,
			waterLevel = 0.5,
			islandness = 0.3,
			erosion = 0.45,
		},
		fields = { "broad", "medium", "ridges" },
		needsLand = true,
		newShape = function(input)
			local broad, medium, ridges = input.fields.broad, input.fields.medium, input.fields.ridges
			local relief = input.relief
			local distanceAt = edgeDistance(input)
			return function(index, x, z)
				local distance = distanceAt(x, z) + broad[index] * 0.2
				local ring = 1 - abs(distance - 0.64) / 0.3
				local islet = 1 - distance / 0.2
				local mass = max(ring, islet * 0.8) + medium[index] * 0.22
				local inland = smoothstep(0.35, 0.95, mass)
				return max(mass, -0.7) * 150 + relief * inland * (ridges[index] ^ 1.6 * 300 + 20)
			end
		end,
	},
	{
		id = "craters",
		defaults = {
			hilliness = 0.5,
			roughness = 0.5,
			featureScale = 0.45,
			jaggedness = 0.4,
			waterLevel = 0,
			islandness = 0,
			erosion = 0.2,
		},
		fields = { "broad", "medium", "regions" },
		craters = true,
		newShape = function(input)
			local broad, medium, regions = input.fields.broad, input.fields.medium, input.fields.regions
			local relief = input.relief
			return function(index)
				return relief * (broad[index] * 110 + regions[index] * 60 + medium[index] * 16)
			end
		end,
	},
	{
		id = "volcano",
		defaults = {
			hilliness = 0.6,
			roughness = 0.6,
			featureScale = 0.45,
			jaggedness = 0.5,
			waterLevel = 0.08,
			islandness = 0,
			erosion = 0.6,
		},
		fields = { "broad", "medium", "ridges", "regions" },
		newShape = function(input)
			local fields = input.fields
			local broad, medium, ridges, regions = fields.broad, fields.medium, fields.ridges, fields.regions
			local relief = input.relief
			local radius = min(input.halfX, input.halfZ) * 0.52
			local peak = min(900, radius * 0.4)
			return function(index, x, z)
				local centre = sqrt(x * x + z * z) / radius
				local distance = centre + (broad[index] * 0.3 + medium[index] * 0.06) * smoothstep(0, 0.6, centre)
				local flank = clamp(1.1 - distance, 0, 1)
				local cone = flank ^ 1.9
				-- everything above the rim falls into the crater
				if cone > RIM then
					cone = max(RIM - (cone - RIM) * 2.2, RIM * 0.42 + medium[index] * 0.012)
				end
				local ribs = ridges[index] * 130 * smoothstep(0.02, 0.25, cone)
				local plain = broad[index] * 60 + max(0, regions[index]) * 60 + medium[index] * 14
				return relief * (cone * peak * 1.45 + ribs + plain * (1 - flank))
			end
		end,
	},
}

local Landscapes = { list = LANDSCAPES, byId = {} }
for _, landscape in ipairs(LANDSCAPES) do
	Landscapes.byId[landscape.id] = landscape
end

return Landscapes
