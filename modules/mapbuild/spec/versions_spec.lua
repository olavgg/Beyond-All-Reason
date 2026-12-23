local Versions = require("modules/mapbuild/versions")

describe("map versions", function()
	it("finds the newest file of a map, also behind a gap", function()
		local files =
			{ "maps/my_map_1.sdz", "maps/My_Map_4.sd7", "maps/my_map_v2_9.sdz", "maps/other_7.sdz", "maps/my_map.sdz" }
		assert.are.equal(4, Versions.newest(files, "my_map"))
		assert.are.equal(9, Versions.newest(files, "my_map_v2"))
		assert.are.equal(0, Versions.newest(files, "map"))
	end)

	it("does not take a date for a version", function()
		assert.are.equal(2, Versions.newest({ "maps/my_map_20261223.sdz", "maps/my_map_2.sdz" }, "my_map"))
	end)

	it("replaces only a file of the same project", function()
		assert.are.same({ 1, false }, { Versions.next(0, false) })
		assert.are.same({ 3, true }, { Versions.next(3, true) })
		assert.are.same({ 4, false }, { Versions.next(3, false) })
	end)
end)
