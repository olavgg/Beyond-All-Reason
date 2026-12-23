-- Writes the start script of a game on a finished map, alone or against AI players.

local StartScript = {}

local FACTIONS = { "Armada", "Cortex" }
local ON_MAP_POSITIONS, CHOOSE_IN_GAME = 0, 2

---@class MapBuildAi
---@field shortName string
---@field version string

---@class MapBuildGame
---@field mapName string
---@field gameName string With the version.
---@field playerName string
---@field starts integer Start positions of the map.
---@field ai MapBuildAi? Fills the start positions, half of them on the side of the player, rounded down.

---Names from files must not end a line of the script or start a new section.
local function clean(name)
	return (name:gsub("[%c;={}%[%]]", " "))
end

---The engine looks for the player by the name it has after ClientSetup::SanityCheck, which leaves clan tags alone.
local function cleanPlayer(name)
	return (name:gsub("[%c%s;={}]", "_"))
end

local function section(lines, name, values)
	lines[#lines + 1] = "\t[" .. name .. "] {"
	for index = 1, #values, 2 do
		lines[#lines + 1] = string.format("\t\t%s = %s;", values[index], tostring(values[index + 1]))
	end
	lines[#lines + 1] = "\t}"
end

---@param game MapBuildGame
---@return string script
function StartScript.build(game)
	local ai = game.ai
	local teamCount = ai and math.max(2, game.starts) or 1
	local ownTeams = math.max(1, math.floor(teamCount / 2))
	local startType = ai and game.starts > 1 and ON_MAP_POSITIONS or CHOOSE_IN_GAME
	local lines = {
		"[game] {",
		"\tmapname = " .. clean(game.mapName) .. ";",
		"\tgametype = " .. clean(game.gameName) .. ";",
		"\tmyplayername = " .. cleanPlayer(game.playerName) .. ";",
		"\tishost = 1;",
		"\thostip = 127.0.0.1;",
		"\thostport = 0;",
		"\tnumplayers = 1;",
		"\tstartpostype = " .. startType .. ";",
	}
	section(lines, "modoptions", ai and {} or { "deathmode", "neverend" })
	section(lines, "player0", { "name", cleanPlayer(game.playerName), "team", 0, "spectator", 0 })
	for side = 0, ai and 1 or 0 do
		section(lines, "allyteam" .. side, {
			"numallies",
			0,
			"startrectleft",
			0,
			"startrecttop",
			0,
			"startrectright",
			1,
			"startrectbottom",
			1,
		})
		local first, last = 0, ownTeams - 1
		if side == 1 then
			first, last = ownTeams, teamCount - 1
		end
		for team = first, last do
			section(
				lines,
				"team" .. team,
				{ "teamleader", 0, "allyteam", side, "side", FACTIONS[team % 2 + 1], "handicap", 0 }
			)
			if ai and team > 0 then
				section(lines, "ai" .. team - 1, {
					"name",
					"AI " .. team,
					"shortname",
					clean(ai.shortName),
					"version",
					clean(ai.version),
					"team",
					team,
					"host",
					0,
				})
			end
		end
	end
	lines[#lines + 1] = "}"
	return table.concat(lines, "\n") .. "\n"
end

return StartScript
