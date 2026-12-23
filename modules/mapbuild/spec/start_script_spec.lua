local StartScript = require("modules/mapbuild/start_script")

local function build(changes)
	local game = { mapName = "Hills 5 1", gameName = "Game $VERSION", playerName = "me", starts = 4 }
	for key, value in pairs(changes or {}) do
		game[key] = value
	end
	return StartScript.build(game)
end

local function count(script, pattern)
	local _, found = script:gsub(pattern, "")
	return found
end

describe("start script", function()
	it("names the map and the game", function()
		local script = build()
		assert.is_truthy(script:find("mapname = Hills 5 1;", 1, true))
		assert.is_truthy(script:find("gametype = Game $VERSION;", 1, true))
	end)

	it("closes every section", function()
		local script = build({ ai = { shortName = "BARb", version = "stable" } })
		assert.are.equal(count(script, "{"), count(script, "}"))
	end)

	it("never ends a game alone on the map", function()
		local script = build()
		assert.is_truthy(script:find("deathmode = neverend;", 1, true))
		assert.is_truthy(script:find("startpostype = 2;", 1, true))
		assert.are.equal(0, count(script, "%[ai%d+%]"))
		assert.are.equal(1, count(script, "%[team%d+%]"))
	end)

	it("gives every start but the player's to an AI", function()
		local script = build({ ai = { shortName = "BARb", version = "stable" } })
		assert.are.equal(4, count(script, "%[team%d+%]"))
		assert.are.equal(3, count(script, "%[ai%d+%]"))
		assert.are.equal(2, count(script, "allyteam = 0;"))
		assert.are.equal(2, count(script, "allyteam = 1;"))
		assert.is_nil(script:find("neverend", 1, true))
		assert.is_truthy(script:find("startpostype = 0;", 1, true))
	end)

	it("gives the AI side the odd start", function()
		local script = build({ starts = 3, ai = { shortName = "BARb", version = "stable" } })
		assert.are.equal(3, count(script, "%[team%d+%]"))
		assert.are.equal(1, count(script, "allyteam = 0;"))
		assert.are.equal(2, count(script, "allyteam = 1;"))
	end)

	it("keeps the clan tag of the player", function()
		local script = build({ playerName = "[teh]Flow er" })
		assert.is_truthy(script:find("myplayername = [teh]Flow_er;", 1, true))
		assert.is_truthy(script:find("\tname = [teh]Flow_er;", 1, true))
	end)

	it("has two sides on a map with a single start", function()
		local script = build({ starts = 1, ai = { shortName = "BARb", version = "stable" } })
		assert.are.equal(2, count(script, "%[team%d+%]"))
		assert.are.equal(1, count(script, "%[ai%d+%]"))
	end)

	it("keeps names from adding settings", function()
		local script = build({ playerName = "a;cheats=1;}[x]" })
		assert.is_nil(script:find("cheats=1", 1, true))
		assert.are.equal(count(script, "{"), count(script, "}"))
	end)
end)
