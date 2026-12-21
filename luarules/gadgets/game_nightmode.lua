local gadget = gadget ---@type Gadget

if not gadgetHandler:IsSyncedCode() then
	return
end

function gadget:GetInfo()
	return {
		name = "Map Night Mode",
		desc = "Applies modoption night/twilight/day-night cycle lighting via GG.MapLighting",
		author = "Beyond All Reason",
		date = "2026-12",
		license = "GNU GPL, v2 or later",
		layer = 10,
		enabled = true,
	}
end

local DEFAULT_CYCLE_MINUTES = 10
local MIN_CYCLE_MINUTES = 2
local MAX_CYCLE_MINUTES = 60
local TRANSITION_SECONDS = 0

local DEEP_NIGHT_LIGHTING = {
	brightness = 0.48,
	groundShadowDensity = 0.55,
	unitShadowDensity = 0.55,
}

local VALID_MODES = {
	off = true,
	night = true,
	deepnight = true,
	twilight = true,
	cycle = true,
}

local activeMode = "off"
local deepLightingApplied = false
local initialMode = "off"
local initialCycle = nil
local appliedInitial = false

local function normalizeMode(value)
	if type(value) ~= "string" then
		return nil
	end
	local mode = value:lower():match("^%s*(.-)%s*$")
	if VALID_MODES[mode] then
		return mode
	end
	return nil
end

local function clampCycleMinutes(value)
	local minutes = tonumber(value) or DEFAULT_CYCLE_MINUTES
	if minutes < MIN_CYCLE_MINUTES then
		return MIN_CYCLE_MINUTES
	elseif minutes > MAX_CYCLE_MINUTES then
		return MAX_CYCLE_MINUTES
	end
	return minutes
end

local function applyMode(mode, cycleMinutes, duration, forceReset)
	local mapLighting = GG.MapLighting
	if not mapLighting then
		return false
	end
	local blendSeconds = duration or TRANSITION_SECONDS
	if mode == "off" then
		if forceReset or activeMode ~= "off" or deepLightingApplied then
			mapLighting.Reset(blendSeconds)
			activeMode = "off"
			deepLightingApplied = false
		end
		appliedInitial = true
		return true
	end
	if deepLightingApplied and mode ~= "deepnight" then
		mapLighting.Reset(0)
		deepLightingApplied = false
	end
	if mode == "night" then
		mapLighting.SetTimeOfDay(0, blendSeconds)
	elseif mode == "deepnight" then
		mapLighting.SetTimeOfDay(0, blendSeconds)
		mapLighting.SetLighting(DEEP_NIGHT_LIGHTING, blendSeconds)
		deepLightingApplied = true
	elseif mode == "twilight" then
		mapLighting.SetTimeOfDay(18, blendSeconds)
	elseif mode == "cycle" then
		mapLighting.SetTimeOfDay(12, blendSeconds, clampCycleMinutes(cycleMinutes) * 60)
	else
		return false
	end
	activeMode = mode
	appliedInitial = true
	return true
end

local function applyInitialMode()
	if appliedInitial or initialMode == "off" then
		return
	end
	if applyMode(initialMode, initialCycle, 0) then
		gadgetHandler:RemoveCallIn("GameFrame")
	end
end

local function isAuthorized(playerID)
	if Spring.IsCheatingEnabled and Spring.IsCheatingEnabled() then
		return true
	end
	local perms = _G.permissions and _G.permissions.nightmode
	if perms and playerID ~= nil and BAR and BAR.Utilities and BAR.Utilities.GetAccountID then
		return perms[BAR.Utilities.GetAccountID(playerID)] == true
	end
	return false
end

local function onNightModeCommand(_, _, words, playerID)
	if not isAuthorized(playerID) then
		Spring.Echo("Night Mode command requires cheats enabled.")
		return
	end
	local mode = normalizeMode(words and words[1])
	if not mode then
		Spring.Echo("Usage: /luarules nightmode <off|night|deepnight|twilight|cycle> [cycleMinutes]")
		return
	end
	local modOptions = Spring.GetModOptions and Spring.GetModOptions() or {}
	local cycleMinutes = (words and words[2]) or modOptions.map_nightmode_cycle
	applyMode(mode, cycleMinutes, 0, mode == "off")
end

function gadget:Initialize()
	gadgetHandler:AddChatAction("nightmode", onNightModeCommand)
	local modOptions = Spring.GetModOptions and Spring.GetModOptions() or {}
	initialMode = normalizeMode(modOptions.map_nightmode) or "off"
	initialCycle = modOptions.map_nightmode_cycle
	appliedInitial = false
	if initialMode == "off" then
		gadgetHandler:RemoveCallIn("GameFrame")
	end
end

function gadget:GamePreload()
	applyInitialMode()
end

function gadget:GameFrame()
	if not appliedInitial then
		applyInitialMode()
		if not appliedInitial then
			gadgetHandler:RemoveCallIn("GameFrame")
		end
	end
end

function gadget:Shutdown()
	gadgetHandler:RemoveChatAction("nightmode")
	if GG.MapLighting and (activeMode ~= "off" or deepLightingApplied) then
		GG.MapLighting.Reset(0)
		activeMode = "off"
		deepLightingApplied = false
	end
end
