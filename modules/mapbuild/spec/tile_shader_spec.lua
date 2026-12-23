local Smf = require("modules/mapbuild/smf")
local TileShader = require("modules/mapbuild/tile_shader")

describe("tile shader", function()
	it("draws exactly the tiles of one ground picture", function()
		assert.are.equal(Smf.PICTURE_BYTES, TileShader.TILES.width * TileShader.TILES.height * 4)
	end)

	it("draws the whole minimap and less than a row more", function()
		local bytes = TileShader.MINIMAP.width * TileShader.MINIMAP.height * 4
		assert.is_true(bytes >= Smf.MINIMAP_BYTES)
		assert.is_true(bytes - Smf.MINIMAP_BYTES < TileShader.MINIMAP.width * 4)
	end)

	it("keeps the remainder signs of the layout", function()
		assert.is_truthy(TileShader.fragment(TileShader.TILES):find("tile % 32", 1, true))
		assert.is_truthy(TileShader.fragment(TileShader.MINIMAP):find("block % side", 1, true))
	end)

	it("fills in every placeholder", function()
		for _, target in ipairs({ TileShader.TILES, TileShader.MINIMAP }) do
			local fragment = TileShader.fragment(target)
			assert.is_nil(fragment:find("//%u+//"))
			assert.is_truthy(fragment:find("WIDTH = " .. target.width, 1, true))
		end
	end)
end)
