local Landscapes = require("modules/worldgen/landscapes")
local Themes = require("modules/worldgen/themes")

local PRESETS = "luaui/RmlWidgets/gui_terraform_brush/env_presets.lua"
local TEXTS = "language/en/interface.json"

describe("world generator themes", function()
	it("name environments that exist", function()
		local presets = {}
		for _, preset in ipairs(VFS.Include(PRESETS)) do
			presets[preset.name] = true
		end
		for _, theme in ipairs(Themes.list) do
			assert.is_true(presets[theme.environment], theme.environment)
		end
	end)

	it("only use rocks and crystals the game ships", function()
		local shipped = {}
		for _, file in ipairs({ "features/rocks30.lua", "features/pilha_crystal.lua" }) do
			for name in pairs(VFS.Include(file)) do
				shipped[name:lower()] = true
			end
		end
		for _, theme in ipairs(Themes.list) do
			for _, list in ipairs({ theme.rocks.small, theme.rocks.medium, theme.rocks.large, theme.crystals or {} }) do
				for _, name in ipairs(list) do
					assert.is_true(shipped[name], name)
				end
			end
		end
	end)

	it("keep snow off low hills", function()
		assert.is_true(Themes.snowHeight(Themes.get("snow"), 100) >= 450)
	end)

	it("have a name in the window, like the landscapes", function()
		local file = assert(io.open(TEXTS, "r"))
		local texts = Json.decode(file:read("*a")).ui.worldGenerator
		file:close()
		for _, theme in ipairs(Themes.list) do
			assert.is_string(texts.themes[theme.id])
		end
		for _, landscape in ipairs(Landscapes.list) do
			assert.is_string(texts.landscapes[landscape.id])
		end
	end)
end)
