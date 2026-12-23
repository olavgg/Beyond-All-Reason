-- Checks, saves and reads the settings a world is generated from.

local Landscapes = require("modules/worldgen/landscapes")
local Symmetry = require("modules/worldgen/symmetry")
local Themes = require("modules/worldgen/themes")

local Recipe = {}

local MAX_PER_SIDE = 8
local MAX_SEED = 999999
local MOST_WATER = 0.85

local SLIDERS = {
	"erosion",
	"featureScale",
	"hilliness",
	"islandness",
	"jaggedness",
	"metalDensity",
	"roughness",
	"scenery",
	"waterLevel",
}
local NUMBERS = { "perSide", "seed", "sizeX", "sizeZ" }
local NAMES = { "landscape", "symmetry", "theme" }

---Copies a recipe, leaving out what is not known and keeping numbers in range.
---@param recipe table<string, any>
---@return WorldgenRecipe
function Recipe.sanitize(recipe)
	local clean = {} ---@type table<string, any>
	for _, key in ipairs(SLIDERS) do
		local value = tonumber(recipe[key])
		if value then
			clean[key] = math.max(0, math.min(key == "waterLevel" and MOST_WATER or 1, value))
		end
	end
	clean.landscape = (Landscapes.byId[recipe.landscape] or Landscapes.list[1]).id
	clean.theme = Themes.get(recipe.theme).id
	clean.symmetry = Symmetry.exists(recipe.symmetry) and recipe.symmetry or "rot180"
	clean.seed = math.max(1, math.floor(tonumber(recipe.seed) or 1) % (MAX_SEED + 1))
	clean.perSide = math.max(1, math.min(MAX_PER_SIDE, math.floor(tonumber(recipe.perSide) or 1)))
	clean.sizeX = tonumber(recipe.sizeX)
	clean.sizeZ = tonumber(recipe.sizeZ)
	return clean ---@as WorldgenRecipe
end

---@param recipe WorldgenRecipe
---@return string text A Lua table.
function Recipe.serialize(recipe)
	local lines = { "return {" }
	for _, keys in ipairs({ NAMES, NUMBERS, SLIDERS }) do
		for _, key in ipairs(keys) do
			local value = recipe[key]
			if type(value) == "number" then
				lines[#lines + 1] = string.format("\t%s = %.4f,", key, value)
			elseif type(value) == "string" then
				lines[#lines + 1] = string.format("\t%s = %q,", key, value)
			end
		end
	end
	lines[#lines + 1] = "}\n"
	return table.concat(lines, "\n")
end

---@param text string
---@return WorldgenRecipe? recipe `nil` when the text is not a recipe.
function Recipe.parse(text)
	-- the empty environment keeps a file from reaching anything
	local chunk = loadstring(text, nil, {}) ---@diagnostic disable-line: redundant-parameter
	if not chunk then
		return nil
	end
	local ok, recipe = pcall(chunk)
	if not ok or type(recipe) ~= "table" then
		return nil
	end
	return Recipe.sanitize(recipe)
end

return Recipe
