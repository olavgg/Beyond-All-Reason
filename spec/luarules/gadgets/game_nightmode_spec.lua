---@diagnostic disable: undefined-field
local function loadNightModeGadget(modOptions, opts)
	opts = opts or {}
	local cheatingEnabled = opts.cheatingEnabled
	if cheatingEnabled == nil then
		cheatingEnabled = true
	end
	local calls = {}
	local chatActions = {}
	local removedCallIns = {}
	local echoed = {}
	local env = {
		_G = {
			permissions = opts.permissions,
		},
		BAR = opts.bar,
		gadget = {},
		gadgetHandler = {
			IsSyncedCode = function()
				return true
			end,
			AddChatAction = function(_, name, fn)
				chatActions[name] = fn
			end,
			RemoveChatAction = function(_, name)
				chatActions[name] = nil
			end,
			RemoveCallIn = function(_, name)
				removedCallIns[#removedCallIns + 1] = name
			end,
		},
		GG = {
			MapLighting = {
				SetTimeOfDay = function(hour, duration, dayLength)
					calls[#calls + 1] = { "SetTimeOfDay", hour, duration, dayLength }
				end,
				SetLighting = function(values, duration)
					calls[#calls + 1] = { "SetLighting", values, duration }
				end,
				Reset = function(duration)
					calls[#calls + 1] = { "Reset", duration }
				end,
			},
		},
		Spring = {
			GetModOptions = function()
				return modOptions or {}
			end,
			IsCheatingEnabled = function()
				return cheatingEnabled
			end,
			Echo = function(msg)
				echoed[#echoed + 1] = msg
			end,
		},
	}
	setmetatable(env, { __index = _G })
	local chunk = assert(loadfile("luarules/gadgets/game_nightmode.lua"))
	setfenv(chunk, env)
	chunk()
	env.gadget:Initialize()
	return {
		gadget = env.gadget,
		calls = calls,
		chatActions = chatActions,
		removedCallIns = removedCallIns,
		echoed = echoed,
	}
end

describe("game_nightmode gadget", function()
	it("does nothing when map_nightmode is off or unset and removes GameFrame", function()
		local ctx = loadNightModeGadget({})
		assert.are.same({}, ctx.calls)
		assert.are.same({ "GameFrame" }, ctx.removedCallIns)
		assert.is_function(ctx.chatActions.nightmode)

		ctx.gadget:GamePreload()
		assert.are.same({}, ctx.calls)

		ctx.chatActions.nightmode("nightmode", "off", { "off" }, 0)
		assert.are.same({ { "Reset", 0 } }, ctx.calls)
	end)

	it("defers initial night mode from Initialize to GamePreload and runs once", function()
		local ctx = loadNightModeGadget({ map_nightmode = "night" })
		assert.are.same({}, ctx.calls)
		assert.are.same({}, ctx.removedCallIns)

		ctx.gadget:GamePreload()
		assert.are.same({ { "SetTimeOfDay", 0, 0, nil } }, ctx.calls)
		assert.are.same({ "GameFrame" }, ctx.removedCallIns)

		ctx.gadget:GameFrame()
		assert.are.equal(1, #ctx.calls)
	end)

	it("falls back to GameFrame when GamePreload does not run", function()
		local ctx = loadNightModeGadget({ map_nightmode = "twilight" })
		assert.are.same({}, ctx.calls)

		ctx.gadget:GameFrame()
		assert.are.same({ { "SetTimeOfDay", 18, 0, nil } }, ctx.calls)
		assert.are.same({ "GameFrame" }, ctx.removedCallIns)

		ctx.gadget:GamePreload()
		assert.are.equal(1, #ctx.calls)
	end)

	it("applies deepnight with darker lighting override and resets it when switching away", function()
		local ctx = loadNightModeGadget({ map_nightmode = "deepnight" })
		ctx.gadget:GamePreload()
		assert.are.equal(2, #ctx.calls)
		assert.are.same({ "SetTimeOfDay", 0, 0, nil }, ctx.calls[1])
		assert.are.equal("SetLighting", ctx.calls[2][1])
		assert.are.equal(0.48, ctx.calls[2][2].brightness)
		assert.are.equal(0.55, ctx.calls[2][2].groundShadowDensity)
		assert.are.equal(0.55, ctx.calls[2][2].unitShadowDensity)
		assert.are.equal(0, ctx.calls[2][3])

		ctx.chatActions.nightmode("nightmode", "twilight", { "twilight" }, 0)
		assert.are.same({ "Reset", 0 }, ctx.calls[3])
		assert.are.same({ "SetTimeOfDay", 18, 0, nil }, ctx.calls[4])
	end)

	it("rejects chat command from unauthorized players when cheats are disabled", function()
		local ctx = loadNightModeGadget({}, { cheatingEnabled = false })
		ctx.chatActions.nightmode("nightmode", "deepnight", { "deepnight" }, 1)
		assert.are.same({}, ctx.calls)
		assert.are.equal(1, #ctx.echoed)
	end)

	it("allows permitted accounts with cheats disabled and rejects others", function()
		local ctx = loadNightModeGadget({}, {
			cheatingEnabled = false,
			permissions = { nightmode = { [42] = true } },
			bar = {
				Utilities = {
					GetAccountID = function(playerID)
						return playerID == 7 and 42 or 99
					end,
				},
			},
		})
		ctx.chatActions.nightmode("nightmode", "night", { "night" }, 1)
		assert.are.same({}, ctx.calls)
		ctx.chatActions.nightmode("nightmode", "night", { "night" }, 7)
		assert.are.same({ { "SetTimeOfDay", 0, 0, nil } }, ctx.calls)

		ctx.gadget:Shutdown()
		assert.are.same({ "Reset", 0 }, ctx.calls[2])
		assert.is_nil(ctx.chatActions.nightmode)
	end)

	it("applies cycle mode with clamped cycle length in seconds", function()
		local ctx = loadNightModeGadget({ map_nightmode = "cycle", map_nightmode_cycle = "1" })
		ctx.gadget:GamePreload()
		assert.are.same({ { "SetTimeOfDay", 12, 0, 120 } }, ctx.calls)

		ctx.chatActions.nightmode("nightmode", "cycle 90", { "cycle", "90" })
		assert.are.same({ "SetTimeOfDay", 12, 0, 3600 }, ctx.calls[2])
	end)

	it("resets lighting when switching back to off and rejects invalid modes", function()
		local ctx = loadNightModeGadget({ map_nightmode = "night" })
		ctx.gadget:GamePreload()
		ctx.chatActions.nightmode("nightmode", "bogus", { "bogus" })
		assert.are.equal(1, #ctx.calls)
		assert.are.equal(1, #ctx.echoed)

		ctx.chatActions.nightmode("nightmode", "off", { "off" })
		assert.are.same({ "Reset", 0 }, ctx.calls[2])

		ctx.gadget:Shutdown()
		assert.is_nil(ctx.chatActions.nightmode)
	end)
end)
