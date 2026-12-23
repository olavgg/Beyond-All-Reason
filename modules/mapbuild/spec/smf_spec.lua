local Smf = require("modules/mapbuild/smf")

local function packWith(size)
	return function(values)
		local bytes = {}
		for index, value in ipairs(values) do
			for place = 0, size - 1 do
				bytes[#bytes + 1] = string.char(math.floor(value / 256 ^ place) % 256)
			end
		end
		return table.concat(bytes)
	end
end

-- floats only have to be found again, so they are written as whole numbers
local PACK = { u16 = packWith(2), u32 = packWith(4), f32 = packWith(4) }

local function read(bytes, offset, size)
	local value = 0
	for place = size - 1, 0, -1 do
		value = value * 256 + bytes:byte(offset + place + 1)
	end
	return value
end

local function noPause() end

local function build(changes)
	local map = {
		sizeX = 4,
		sizeZ = 2,
		lowest = 0,
		highest = 1000,
		height = function(x, z)
			return x / 4 + z / 8
		end,
		metal = { { 3, 5, 200 }, { 127, 63, 300 }, { 128, 0, 9 } },
		minimap = ("m"):rep(Smf.MINIMAP_BYTES),
		tileFile = "test_1.smt",
		id = 77,
	}
	for key, value in pairs(changes or {}) do
		map[key] = value
	end
	return table.concat(Smf.map(PACK, map, noPause))
end

describe("smf.map", function()
	local bytes = build()
	local offsets = {}
	for index, name in ipairs({ "heights", "types", "tiles", "minimap", "metal", "features" }) do
		offsets[name] = read(bytes, 52 + (index - 1) * 4, 4)
	end

	it("starts with the header of the engine", function()
		assert.are.equal("spring map file\0", bytes:sub(1, 16))
		assert.are.equal(1, read(bytes, 16, 4))
		assert.are.equal(77, read(bytes, 20, 4))
		assert.are.equal(256, read(bytes, 24, 4))
		assert.are.equal(128, read(bytes, 28, 4))
		assert.are.equal(8, read(bytes, 32, 4))
		assert.are.equal(8, read(bytes, 36, 4))
		assert.are.equal(32, read(bytes, 40, 4))
		assert.are.equal(1000, read(bytes, 48, 4))
		assert.are.equal(80, offsets.types)
	end)

	it("keeps every offset exact in float32 up to 64 x 64", function()
		local fixed = 80 + Smf.MINIMAP_BYTES
		local perUnit = (offsets.heights - fixed) / (4 * 2)
		assert.is_true(fixed + perUnit * 64 * 64 < 2 ^ 24)
	end)

	it("holds one height more than squares along each side", function()
		assert.are.equal(#bytes - offsets.heights, 257 * 129 * 2)
		local function heightAt(x, z)
			return read(bytes, offsets.heights + (z * 257 + x) * 2, 2) / 65535 * 1000
		end
		assert.is_near(0, heightAt(0, 0), 0.01)
		assert.is_near(256 * 8 / 4, heightAt(256, 0), 0.01)
		assert.is_near(100 * 8 / 4 + 128 * 8 / 8, heightAt(100, 128), 0.01)
	end)

	it("keeps heights outside the range at its ends", function()
		local flat = build({
			height = function(x)
				return x > 0 and 5000 or -5000
			end,
		})
		assert.are.equal(0, read(flat, offsets.heights, 2))
		assert.are.equal(65535, read(flat, offsets.heights + 2, 2))
	end)

	it("writes a flat map without a range", function()
		local flat = build({
			lowest = 0,
			highest = 0,
			height = function()
				return 0
			end,
		})
		assert.are.equal(0, read(flat, offsets.heights, 2))
	end)

	it("points every place at the tile of its ground picture", function()
		local start = offsets.tiles
		assert.are.equal(1, read(bytes, start, 4))
		assert.are.equal(2 * 1024, read(bytes, start + 4, 4))
		assert.are.equal("test_1.smt\0", bytes:sub(start + 13, start + 23))
		local function tileAt(x, z)
			return read(bytes, start + 23 + (z * 64 + x) * 4, 4)
		end
		assert.are.equal(0, tileAt(0, 0))
		assert.are.equal(31, tileAt(31, 0))
		assert.are.equal(1024, tileAt(32, 0))
		assert.are.equal(1024 + 3 * 32 + 1, tileAt(33, 3))
		assert.are.equal(offsets.minimap, start + 23 + 64 * 32 * 4)
	end)

	it("puts metal where it belongs and drops what is outside", function()
		assert.are.equal(offsets.metal, offsets.minimap + Smf.MINIMAP_BYTES)
		assert.are.equal(offsets.features, offsets.metal + 128 * 64)
		local sum = 0
		for index = offsets.metal, offsets.features - 1 do
			sum = sum + bytes:byte(index + 1)
		end
		assert.are.equal(200, bytes:byte(offsets.metal + 5 * 128 + 3 + 1))
		assert.are.equal(255, bytes:byte(offsets.features))
		assert.are.equal(455, sum)
	end)

	it("has an empty list of features", function()
		assert.are.equal(offsets.features + 8, offsets.heights)
		assert.are.equal(0, read(bytes, offsets.features, 4))
	end)
end)

describe("smf.tileHeader", function()
	it("counts the tiles of all ground pictures", function()
		local header = Smf.tileHeader(PACK, 3)
		assert.are.equal(32, #header)
		assert.are.equal("spring tilefile\0", header:sub(1, 16))
		assert.are.equal(3 * 1024, read(header, 20, 4))
	end)
end)

describe("smf.pixels", function()
	local function u32(value)
		return string.char(value % 256, math.floor(value / 256) % 256, 0, 0)
	end
	local function bmp(width, height, bits, compression)
		local info = u32(40) .. u32(width) .. u32(height) .. "\1\0" .. string.char(bits, 0) .. u32(compression)
		return "BM" .. u32(0) .. u32(0) .. u32(54) .. info .. ("\0"):rep(20) .. "aaaabbbb"
	end

	it("returns the rows from the top down", function()
		assert.are.equal("bbbbaaaa", Smf.pixels(bmp(1, 2, 32, 0), 1, 2))
		assert.are.equal("aaaabbbb", Smf.pixels(bmp(2, 1, 32, 0), 2, 1))
	end)

	it("refuses other sizes and formats", function()
		assert.is_nil(Smf.pixels(bmp(2, 1, 32, 0), 1, 2))
		assert.is_nil(Smf.pixels(bmp(1, 2, 24, 0), 1, 2))
		assert.is_nil(Smf.pixels(bmp(1, 2, 32, 1), 1, 2))
	end)

	it("refuses cut off pictures", function()
		assert.is_nil(Smf.pixels(bmp(1, 2, 32, 0):sub(1, -2), 1, 2))
		assert.is_nil(Smf.pixels("BM", 1, 2))
		assert.is_nil(Smf.pixels("", 1, 2))
	end)
end)
