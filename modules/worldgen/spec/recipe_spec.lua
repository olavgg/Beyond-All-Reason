local Landscapes = require("modules/worldgen/landscapes")
local Recipe = require("modules/worldgen/recipe")
local Themes = require("modules/worldgen/themes")

describe("world generator recipe", function()
	it("survives being written and read", function()
		local recipe = Recipe.sanitize({
			landscape = "canyons",
			theme = "mars",
			symmetry = "quad",
			seed = 4711,
			perSide = 4,
			sizeX = 8192,
			sizeZ = 6144,
			hilliness = 0.25,
			waterLevel = 0,
		})
		assert.are.same(recipe, Recipe.parse(Recipe.serialize(recipe)))
	end)

	it("keeps numbers in range", function()
		local recipe = Recipe.sanitize({ hilliness = 9, erosion = -3, waterLevel = 1, perSide = 99, seed = -5 })
		assert.are.equal(1, recipe.hilliness)
		assert.are.equal(0, recipe.erosion)
		assert.near(0.85, recipe.waterLevel, 1e-5)
		assert.are.equal(8, recipe.perSide)
		assert.is_true(recipe.seed >= 1)
	end)

	it("replaces names it does not know", function()
		local recipe = Recipe.sanitize({ landscape = "moonbase", theme = "candy", symmetry = "rot45", extra = 1 })
		assert.are.equal(Landscapes.list[1].id, recipe.landscape)
		assert.are.equal(Themes.list[1].id, recipe.theme)
		assert.are.equal("rot180", recipe.symmetry)
		assert.is_nil(recipe.extra)
	end)

	it("turns away text that is not a recipe", function()
		assert.is_nil(Recipe.parse("this is not Lua"))
		assert.is_nil(Recipe.parse("return 5"))
		assert.is_nil(Recipe.parse("error('no')"))
	end)
end)
