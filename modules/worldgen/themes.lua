-- The looks a generated world can have: ground colours, trees, rocks and a matching environment.
--
-- Colours are red, green, blue from 0 to 1, as they appear on the ground texture.

local function rocks(biome)
	local small, medium, large = {}, {}, {}
	for i = 1, 30 do
		table.insert(i <= 9 and small or i <= 20 and medium or large, string.format("rocks30_%s_%02d", biome, i))
	end
	return { small = small, medium = medium, large = large }
end

local function crystals(colour)
	local name = "pilha_crystal" .. colour
	return { name .. 1, name .. 2, name .. 3 }
end

local FIRS = { "treetype0", "treetype1", "treetype2", "treetype3" }

---@class WorldgenPalette
---@field ground number[]
---@field groundAlt number[] Patches in the ground.
---@field dry number[] Higher and sunnier ground.
---@field rock number[]
---@field rockAlt number[] Layers in the rock.
---@field shore number[]
---@field seabed number[]
---@field deep number[]
---@field track number[]
---@field moist number[] Where water runs.
---@field forest number[] Ground under trees.
---@field snow number[]

---@class WorldgenTheme
---@field id string
---@field environment string Name of a preset in env_presets.lua.
---@field water string? Name of the preset with the water, when it is another one.
---@field palette WorldgenPalette
---@field snowLine number Share of the highest ground above which snow lies; above 1 for none.
---@field layers number How strongly rock shows layers, 0 to 1.
---@field trees string[] Feature names; the game itself only ships firs.
---@field forest number Share of the suitable ground that trees cover, 0 to 1.
---@field rocks {small: string[], medium: string[], large: string[]}
---@field stones number How many rocks, 0 to 1.
---@field crystals string[]?

local Themes = {}

local LOWEST_SNOW = 450 -- elmos, so gentle hills stay green

---@type WorldgenTheme[]
Themes.list = {
	{
		id = "grassland",
		environment = "Clear Daylight",
		palette = {
			ground = { 0.27, 0.34, 0.16 },
			groundAlt = { 0.36, 0.39, 0.2 },
			dry = { 0.45, 0.43, 0.27 },
			rock = { 0.5, 0.475, 0.44 },
			rockAlt = { 0.36, 0.34, 0.32 },
			shore = { 0.58, 0.52, 0.38 },
			seabed = { 0.34, 0.36, 0.27 },
			deep = { 0.13, 0.19, 0.2 },
			track = { 0.43, 0.36, 0.26 },
			moist = { 0.2, 0.27, 0.12 },
			forest = { 0.2, 0.22, 0.12 },
			snow = { 0.86, 0.89, 0.94 },
		},
		snowLine = 0.86,
		layers = 0.35,
		trees = FIRS,
		forest = 0.42,
		rocks = rocks("moss"),
		stones = 0.4,
	},
	{
		id = "desert",
		environment = "Golden Dusk",
		water = "Clear Daylight",
		palette = {
			ground = { 0.68, 0.54, 0.36 },
			groundAlt = { 0.6, 0.45, 0.29 },
			dry = { 0.74, 0.61, 0.43 },
			rock = { 0.58, 0.39, 0.26 },
			rockAlt = { 0.42, 0.26, 0.18 },
			shore = { 0.74, 0.65, 0.48 },
			seabed = { 0.5, 0.46, 0.33 },
			deep = { 0.17, 0.25, 0.25 },
			track = { 0.76, 0.65, 0.49 },
			moist = { 0.5, 0.42, 0.27 },
			forest = { 0.45, 0.4, 0.24 },
			snow = { 0.9, 0.9, 0.9 },
		},
		snowLine = 2,
		layers = 1,
		trees = {},
		forest = 0,
		rocks = rocks("desert"),
		stones = 0.6,
	},
	{
		id = "tropical",
		environment = "Tropical Lagoon",
		palette = {
			ground = { 0.24, 0.38, 0.13 },
			groundAlt = { 0.33, 0.45, 0.17 },
			dry = { 0.46, 0.46, 0.24 },
			rock = { 0.36, 0.34, 0.31 },
			rockAlt = { 0.23, 0.23, 0.21 },
			shore = { 0.83, 0.76, 0.58 },
			seabed = { 0.62, 0.62, 0.48 },
			deep = { 0.1, 0.25, 0.29 },
			track = { 0.61, 0.52, 0.36 },
			moist = { 0.16, 0.29, 0.09 },
			forest = { 0.15, 0.23, 0.08 },
			snow = { 0.9, 0.9, 0.9 },
		},
		snowLine = 2,
		layers = 0.25,
		trees = {},
		forest = 0,
		rocks = rocks("moss"),
		stones = 0.5,
	},
	{
		id = "snow",
		environment = "Blue Twilight",
		palette = {
			ground = { 0.79, 0.83, 0.88 },
			groundAlt = { 0.68, 0.73, 0.8 },
			dry = { 0.86, 0.88, 0.92 },
			rock = { 0.36, 0.37, 0.41 },
			rockAlt = { 0.25, 0.26, 0.3 },
			shore = { 0.6, 0.65, 0.7 },
			seabed = { 0.32, 0.4, 0.46 },
			deep = { 0.11, 0.17, 0.24 },
			track = { 0.54, 0.54, 0.55 },
			moist = { 0.6, 0.68, 0.77 },
			forest = { 0.58, 0.62, 0.65 },
			snow = { 0.9, 0.93, 0.97 },
		},
		snowLine = 0.45,
		layers = 0.3,
		trees = FIRS,
		forest = 0.3,
		rocks = rocks("snow"),
		stones = 0.45,
	},
	{
		id = "moon",
		environment = "Clear Daylight",
		palette = {
			ground = { 0.46, 0.46, 0.47 },
			groundAlt = { 0.38, 0.38, 0.4 },
			dry = { 0.56, 0.56, 0.56 },
			rock = { 0.42, 0.42, 0.43 },
			rockAlt = { 0.31, 0.31, 0.33 },
			shore = { 0.42, 0.42, 0.43 },
			seabed = { 0.32, 0.32, 0.34 },
			deep = { 0.16, 0.16, 0.18 },
			track = { 0.53, 0.52, 0.51 },
			moist = { 0.37, 0.37, 0.39 },
			forest = { 0.4, 0.4, 0.4 },
			snow = { 0.8, 0.8, 0.82 },
		},
		snowLine = 2,
		layers = 0.1,
		trees = {},
		forest = 0,
		rocks = rocks("def"),
		stones = 0.7,
		crystals = crystals("_quartz"),
	},
	{
		id = "volcanic",
		environment = "Volcanic",
		palette = {
			ground = { 0.21, 0.19, 0.185 },
			groundAlt = { 0.28, 0.245, 0.225 },
			dry = { 0.34, 0.28, 0.25 },
			rock = { 0.17, 0.155, 0.155 },
			rockAlt = { 0.27, 0.19, 0.16 },
			shore = { 0.16, 0.15, 0.15 },
			seabed = { 0.13, 0.13, 0.14 },
			deep = { 0.06, 0.07, 0.09 },
			track = { 0.36, 0.31, 0.28 },
			moist = { 0.14, 0.13, 0.13 },
			forest = { 0.18, 0.18, 0.14 },
			snow = { 0.75, 0.75, 0.78 },
		},
		snowLine = 2,
		layers = 0.55,
		trees = {},
		forest = 0,
		rocks = rocks("def"),
		stones = 0.8,
		crystals = crystals("_obsidian"),
	},
	{
		id = "mars",
		environment = "Crimson Sunset",
		palette = {
			ground = { 0.55, 0.32, 0.2 },
			groundAlt = { 0.46, 0.25, 0.16 },
			dry = { 0.64, 0.41, 0.27 },
			rock = { 0.41, 0.24, 0.17 },
			rockAlt = { 0.29, 0.16, 0.12 },
			shore = { 0.52, 0.34, 0.24 },
			seabed = { 0.36, 0.23, 0.17 },
			deep = { 0.17, 0.12, 0.11 },
			track = { 0.66, 0.46, 0.33 },
			moist = { 0.4, 0.23, 0.15 },
			forest = { 0.4, 0.25, 0.17 },
			snow = { 0.86, 0.8, 0.76 },
		},
		snowLine = 2,
		layers = 0.8,
		trees = {},
		forest = 0,
		rocks = rocks("desert"),
		stones = 0.75,
	},
	{
		id = "alien",
		environment = "Toxic Wastes",
		palette = {
			ground = { 0.27, 0.22, 0.34 },
			groundAlt = { 0.2, 0.28, 0.33 },
			dry = { 0.4, 0.33, 0.43 },
			rock = { 0.24, 0.2, 0.28 },
			rockAlt = { 0.33, 0.23, 0.36 },
			shore = { 0.47, 0.44, 0.36 },
			seabed = { 0.28, 0.3, 0.24 },
			deep = { 0.12, 0.13, 0.12 },
			track = { 0.44, 0.38, 0.46 },
			moist = { 0.16, 0.27, 0.27 },
			forest = { 0.2, 0.2, 0.26 },
			snow = { 0.8, 0.78, 0.86 },
		},
		snowLine = 2,
		layers = 0.6,
		trees = {},
		forest = 0,
		rocks = rocks("def"),
		stones = 0.5,
		crystals = crystals("_violet"),
	},
}

---@type table<string, WorldgenTheme>
Themes.byId = {}
for _, theme in ipairs(Themes.list) do
	Themes.byId[theme.id] = theme
end

---@param theme WorldgenTheme
---@param highest number The highest ground of the world.
---@return number height Snow lies above it.
function Themes.snowHeight(theme, highest)
	return math.max(theme.snowLine * highest, LOWEST_SNOW)
end

---@param id string?
---@return WorldgenTheme
function Themes.get(id)
	return Themes.byId[id or ""] or Themes.list[1]
end

return Themes
