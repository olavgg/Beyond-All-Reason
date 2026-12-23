local Check = require("modules/mapbuild/check")

local SIZE = 4096

local function flat()
	return 100
end

---Rows of metal spots, each given as its left end, z and number of spots.
local function spots(...)
	local list = {}
	for _, row in ipairs({ ... }) do
		for index = 1, row[3] do
			list[#list + 1] = { x = row[1] + index * 100, z = row[2], worth = 2 }
		end
	end
	return list
end

---A flat map with two starts and four metal spots at each.
local function map(changes)
	local open = {
		sizeX = SIZE,
		sizeZ = SIZE,
		starts = { { x = 600, z = 2000, side = 1 }, { x = 3400, z = 2000, side = 2 } },
		metal = spots({ 300, 2000, 4 }, { 3100, 2000, 4 }),
		height = flat,
	}
	for key, value in pairs(changes or {}) do
		open[key] = value
	end
	return open
end

---Heights with a strip across the middle of the map between the starts.
local function strip(width, height)
	return function(x)
		return math.abs(x - SIZE / 2) < width / 2 and height or 100
	end
end

local function idsOf(findings)
	local ids = {}
	for index, finding in ipairs(findings) do
		ids[index] = finding.id
	end
	return ids
end

describe("map check", function()
	it("finds nothing on a good map", function()
		assert.are.same({}, Check.run(map()))
	end)

	it("asks for start positions", function()
		assert.are.same({ "noStarts" }, idsOf(Check.run(map({ starts = {} }))))
		assert.are.same({ "oneStart" }, idsOf(Check.run(map({ starts = { { x = 600, z = 2000, side = 1 } } }))))
	end)

	it("notices starts under water", function()
		local findings = Check.run(map({
			height = function(x)
				return x < 1000 and -10 or 10
			end,
		}))
		assert.are.same({ { id = "startWater", count = 1 } }, findings)
	end)

	it("notices starts on a slope", function()
		local findings = Check.run(map({
			height = function(x)
				return x < 1500 and x * 0.5 or 750
			end,
		}))
		assert.are.same({ { id = "startSteep", count = 1 } }, findings)
	end)

	it("notices missing and unfair metal", function()
		assert.are.same({ "noMetal" }, idsOf(Check.run(map({ metal = {} }))))
		local findings = Check.run(map({ metal = spots({ 300, 2000, 4 }, { 3100, 2000, 2 }) }))
		assert.are.same({ { id = "startMetal", count = 1 }, { id = "unevenMetal", percent = 50 } }, findings)
	end)

	it("shares the metal on the line between two sides", function()
		local metal = spots({ 300, 2000, 4 }, { 3100, 2000, 4 }, { 1905, 500, 1 }, { 1895, 3500, 1 }, { 1900, 1000, 1 })
		assert.are.same({}, Check.run(map({ metal = metal })))
	end)

	it("does not look for spots on a metal map", function()
		assert.are.same({}, Check.run(map({ metal = {}, isMetalMap = true })))
	end)

	it("tells when the ground of a compiled map gets lost", function()
		assert.are.same({ { id = "terrainTypes" } }, Check.run(map({ losesTerrainTypes = true })))
	end)

	it("knows what a tank can cross", function()
		assert.are.same({ "unreachable" }, idsOf(Check.run(map({ height = strip(400, 400) }))))
		assert.are.same({ "unreachable" }, idsOf(Check.run(map({ height = strip(400, -50) }))))
		assert.are.same({}, Check.run(map({ height = strip(400, 120) })))
	end)

	it("lets a tank drive around an obstacle", function()
		local wall = strip(400, 400)
		local findings = Check.run(map({
			height = function(x, z)
				return z > 500 and wall(x) or 100
			end,
		}))
		assert.are.same({}, findings)
	end)

	it("counts starts at the very edge of the map", function()
		local starts = { { x = 600, z = 2000, side = 1 }, { x = SIZE, z = SIZE, side = 2 } }
		local metal = spots({ 300, 2000, 4 }, { 3500, SIZE, 4 })
		assert.are.same({}, Check.run(map({ starts = starts, metal = metal })))
	end)
end)
