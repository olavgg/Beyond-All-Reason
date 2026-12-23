local Generator = require("modules/worldgen/generator")
local Ground = require("modules/worldgen/ground")
local Scenery = require("modules/worldgen/scenery")
local Tga = require("modules/worldgen/tga")
local Themes = require("modules/worldgen/themes")

local HEADER = 18 -- bytes
local PIXEL = 4 -- bytes

local function pause() end

---Blue, green, red and alpha of a pixel, as bytes.
local function pixel(bytes, width, column, row)
	return bytes:byte(HEADER + (row * width + column) * PIXEL + 1, HEADER + (row * width + column + 1) * PIXEL)
end

describe("world generator pictures", function()
	describe("tga", function()
		it("writes rows from the top, with full alpha unless told otherwise", function()
			local colours = { { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 }, { 0, 0, 0, 0.5 } }
			local bytes = Tga.encode(2, 2, function(index)
				return unpack(colours[index], 1, 4)
			end, pause)

			assert.are.equal(HEADER + 4 * PIXEL, #bytes)
			assert.are.same({ 0, 0, 255, 255 }, { pixel(bytes, 2, 0, 0) })
			assert.are.same({ 0, 255, 0, 255 }, { pixel(bytes, 2, 1, 0) })
			assert.are.same({ 255, 0, 0, 255 }, { pixel(bytes, 2, 0, 1) })
			assert.near(128, (select(4, pixel(bytes, 2, 1, 1))), 1)
			-- bit 5 of the last header byte says that the first row is the top one
			assert.are.equal(0x28, bytes:byte(HEADER))
		end)

		it("holds colours that are out of range", function()
			local bytes = Tga.encode(1, 1, function()
				return 7, -2, 0
			end, pause)
			assert.are.same({ 0, 0, 255, 255 }, { pixel(bytes, 1, 0, 0) })
		end)
	end)

	describe("of a world", function()
		local world ---@type WorldgenWorld
		local width, height ---@type integer, integer
		local theme = Themes.get("grassland")

		setup(function()
			local job = Generator.start({ sizeX = 6144, sizeZ = 4096, landscape = "river", seed = 5 }, {
				cells = 64,
				clock = function()
					return 0
				end,
			})
			job:step(1)
			world = job.world
			width, height = world.grid.countX, world.grid.countZ
			world.features, world.forest = Scenery.place(world, theme, pause)
		end)

		it("have a pixel for every cell", function()
			assert.are.equal(HEADER + width * height * PIXEL, #Ground.preview(world, theme, pause))
			assert.are.equal(HEADER + width * height * PIXEL, #Ground.masks(world, pause))
		end)

		it("mask the shore around the sea and the tracks between the starts", function()
			local masks = Ground.masks(world, pause)
			for index = 1, #world.height, 7 do
				local column = (index - 1) % width
				local _, worn, _, shore = pixel(masks, width, column, (index - 1 - column) / width)
				if world.height[index] < 0 then
					assert.are.equal(255, shore)
				end
				assert.near(world.worn[index] * 255, worn, 1)
			end
		end)

		it("get every colour of every theme into the ground shader", function()
			for _, other in ipairs(Themes.list) do
				local _, fragment = Ground.shader(world, other)
				assert.is_nil(fragment:find("//CONSTANTS//", 1, true))
				for name in pairs(other.palette) do
					local constant = name:gsub("(%u)", "_%1"):upper()
					assert.is_truthy(fragment:find("const vec3 " .. constant .. " =", 1, true))
				end
			end
		end)
	end)
end)
