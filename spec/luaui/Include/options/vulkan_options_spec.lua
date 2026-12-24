---@diagnostic disable: undefined-field
local function loadGpuModule(glRenderer, gpuVendor)
	local env = {
		Platform = {
			glRenderer = glRenderer,
			gpuVendor = gpuVendor or "Nvidia",
		},
	}
	setmetatable(env, { __index = _G })
	local chunk = assert(loadfile("luaui/Include/gpu.lua"))
	setfenv(chunk, env)
	return chunk()
end

local function loadGfxRows(opts)
	opts = opts or {}
	local configInts = {}
	for k, v in pairs(opts.configInts or {}) do
		configInts[k] = v
	end
	local restarts = {}
	local luaRulesMsgs = {}
	local widgetCalls = {}
	local gpu = loadGpuModule(opts.glRenderer or "NVIDIA GeForce RTX 3090/PCIe/SSE2", opts.gpuVendor or "Nvidia")
	local env = {
		Platform = {
			glRenderer = opts.glRenderer or "NVIDIA GeForce RTX 3090/PCIe/SSE2",
			gpuVendor = opts.gpuVendor or "Nvidia",
			glHaveGL4 = true,
			osName = "Linux",
		},
		Engine = {
			FeatureSupport = {
				vulkanRenderer = opts.vulkanSupported,
				nanoParticlesGL4 = true,
			},
		},
		BAR = {
			I18N = function(key)
				return key
			end,
		},
		WG = {
			screenMode = {
				GetScreenModes = function()
					return {}
				end,
				GetDisplays = function()
					return {}
				end,
			},
		},
		gl = {
			GetViewSizes = function()
				return 1920, 1080
			end,
			GetSun = function()
				return 1
			end,
			HasExtension = function()
				return false
			end,
		},
		Spring = {
			GetConfigInt = function(key, def)
				if configInts[key] ~= nil then
					return configInts[key]
				end
				return def or 0
			end,
			SetConfigInt = function(key, val)
				configInts[key] = val
			end,
			GetConfigFloat = function(_, def)
				return def or 0
			end,
			GetConfigString = function(_, def)
				return def or ""
			end,
			GetViewGeometry = function()
				return 1920, 1080, 0, 0
			end,
			GetWindowGeometry = function()
				return 1920, 1080, 0, 0, 0, 0, 0, 0
			end,
			GetScreenGeometry = function()
				return 0, 0, 0, 0
			end,
			GetNumDisplays = function()
				return 1
			end,
			GetGameFrame = function()
				return opts.gameFrame or 0
			end,
			GetSpectatingState = function()
				return opts.isSpectating == true
			end,
			GetLocalPlayerID = function()
				return 0
			end,
			GetPlayerInfo = function()
				return opts.localPlayerName or "Commander"
			end,
			SendLuaRulesMsg = function(msg)
				luaRulesMsgs[#luaRulesMsgs + 1] = msg
			end,
			Restart = function(args, script)
				restarts[#restarts + 1] = { args, script }
			end,
			Echo = function() end,
		},
		widgetHandler = {
			configData = {},
			FindWidget = function(_, name)
				return name
			end,
			RemoveWidget = function(_, widget)
				widgetCalls[#widgetCalls + 1] = "remove " .. widget
			end,
			EnableWidget = function(_, name)
				widgetCalls[#widgetCalls + 1] = "enable " .. name
			end,
		},
		Game = {
			mapName = "TestMap",
			gameName = "BAR",
			gameVersion = "1.0",
		},
	}
	setmetatable(env, { __index = _G })
	local chunk = assert(loadfile("luaui/Include/options/rows/gfx.lua"))
	setfenv(chunk, env)
	local factory = chunk()
	local model = {
		types = { basic = 1, advanced = 2 },
		state = { defaultMapFog = {} },
		upkeep = {
			isSinglePlayer = opts.isSinglePlayer ~= false,
			hasLoadedStartScript = opts.hasLoadedStartScript == true,
			rwsRestorePending = opts.rwsRestorePending == true,
			startScript = opts.startScript or "",
		},
		hardware = { gpu = gpu },
		getOption = function()
			return nil
		end,
		applyOptionValue = function() end,
		saveOptionValue = function() end,
		loadWidgetData = function() end,
		GetWidgetToggleValue = function(name)
			return opts.wantedWidgets ~= nil and opts.wantedWidgets[name] or false
		end,
		applyFilter = function() end,
		onListChanged = function() end,
		presets = {},
	}
	local rows = factory(model)
	local byId = {}
	for _, row in ipairs(rows) do
		if row.id then
			byId[row.id] = row
		end
	end
	return {
		rows = rows,
		byId = byId,
		configInts = configInts,
		restarts = restarts,
		luaRulesMsgs = luaRulesMsgs,
		widgetCalls = widgetCalls,
	}
end

describe("Vulkan renderer detection in gpu.lua", function()
	it("detects native Vulkan renderer", function()
		local gpu = loadGpuModule("Vulkan 1.4 (NVIDIA GeForce RTX 3090)", "Nvidia")
		assert.is_true(gpu.isNativeVulkan)
		assert.is_false(gpu.isZink)
	end)

	it("excludes Mesa Zink from native Vulkan detection", function()
		local gpu = loadGpuModule("zink Vulkan 1.3(Apple M3 Max (MESA_KOSMICKRISP))", "Apple")
		assert.is_false(gpu.isNativeVulkan)
		assert.is_true(gpu.isZink)
	end)

	it("returns false for OpenGL renderers", function()
		local gpu = loadGpuModule("NVIDIA GeForce RTX 3090/PCIe/SSE2", "Nvidia")
		assert.is_false(gpu.isNativeVulkan)
		assert.is_false(gpu.isZink)
	end)
end)

describe("Vulkan rows in options/rows/gfx.lua", function()
	it("hides Vulkan rows when engine lacks vulkanRenderer capability", function()
		local ctx = loadGfxRows({ vulkanSupported = false, configInts = { VulkanRenderer = 1 } })
		assert.is_false(ctx.byId.vulkan_renderer.available)
		assert.is_false(ctx.byId.vulkan_renderer_restart.visible())
		assert.is_false(ctx.byId.vulkan_quality.visible())
	end)

	local matchingScript = [[
[game]
{
	mapname=TestMap;
	gametype=BAR 1.0;
	myplayername=Commander;
	ishost=1;
}
]]

	it("requires a matching local single-player start script before showing or running Restart Now", function()
		local noScript = loadGfxRows({
			vulkanSupported = true,
			glRenderer = "NVIDIA GeForce RTX 3090/PCIe/SSE2",
			configInts = { VulkanRenderer = 1 },
			isSinglePlayer = true,
			hasLoadedStartScript = false,
		})
		assert.is_true(noScript.byId.vulkan_renderer.available)
		assert.is_false(noScript.byId.vulkan_renderer_restart.visible())
		noScript.byId.vulkan_renderer_restart.onclick()
		assert.are.equal(0, #noScript.restarts)
		assert.are.equal(0, #noScript.luaRulesMsgs)

		local withScript = loadGfxRows({
			vulkanSupported = true,
			glRenderer = "NVIDIA GeForce RTX 3090/PCIe/SSE2",
			configInts = { VulkanRenderer = 1 },
			isSinglePlayer = true,
			hasLoadedStartScript = true,
			startScript = matchingScript,
		})
		assert.is_true(withScript.byId.vulkan_renderer_restart.visible())
		withScript.byId.vulkan_renderer_restart.onclick()
		assert.are.equal(1, #withScript.restarts)
	end)

	it("hides Restart Now and blocks restart in multiplayer games even when a start script exists", function()
		local mp = loadGfxRows({
			vulkanSupported = true,
			glRenderer = "NVIDIA GeForce RTX 3090/PCIe/SSE2",
			configInts = { VulkanRenderer = 1 },
			isSinglePlayer = false,
			hasLoadedStartScript = true,
			startScript = matchingScript,
		})
		assert.is_false(mp.byId.vulkan_renderer_restart.visible())
		mp.byId.vulkan_renderer_restart.onclick()
		assert.are.equal(0, #mp.restarts)
		assert.are.equal(0, #mp.luaRulesMsgs)
	end)

	it("hides Restart Now and blocks restart when the loaded start script does not match the current session", function()
		local staleScripts = {
			"[game]{ mapname=OtherMap; gametype=BAR 1.0; myplayername=Commander; ishost=1; }",
			"[game]{ mapname=TestMap; gametype=OtherGame 2.0; myplayername=Commander; ishost=1; }",
			"[game]{ mapname=TestMap; gametype=BAR 1.0; myplayername=OtherPlayer; ishost=1; }",
			"[game]{ mapname=TestMap; gametype=BAR 1.0; myplayername=Commander; ishost=0; }",
		}
		for _, stale in ipairs(staleScripts) do
			local ctx = loadGfxRows({
				vulkanSupported = true,
				glRenderer = "NVIDIA GeForce RTX 3090/PCIe/SSE2",
				configInts = { VulkanRenderer = 1 },
				isSinglePlayer = true,
				hasLoadedStartScript = true,
				startScript = stale,
			})
			assert.is_false(ctx.byId.vulkan_renderer_restart.visible())
			ctx.byId.vulkan_renderer_restart.onclick()
			assert.are.equal(0, #ctx.restarts)
			assert.are.equal(0, #ctx.luaRulesMsgs)
		end
	end)

	it("does not misdetect Zink as native Vulkan for restart-pending", function()
		local zinkGl = loadGfxRows({
			vulkanSupported = true,
			glRenderer = "zink Vulkan 1.3(Apple M3 Max (MESA_KOSMICKRISP))",
			gpuVendor = "Apple",
			configInts = { VulkanRenderer = 0 },
			isSinglePlayer = true,
			hasLoadedStartScript = true,
			startScript = matchingScript,
		})
		assert.is_false(zinkGl.byId.vulkan_renderer_restart.visible())
	end)

	it("reloads the wanted deferred widgets only when the mode of path tracing changes", function()
		local ctx = loadGfxRows({
			vulkanSupported = true,
			glRenderer = "Vulkan 1.4 (NVIDIA GeForce RTX 3090)",
			configInts = { VulkanRenderer = 1, VulkanQuality = 3, VulkanRTXPathTracing = 1 },
			wantedWidgets = { ["Bloom Shader Deferred"] = 0.5 },
		})
		local reload = { "remove Bloom Shader Deferred", "enable Bloom Shader Deferred" }
		local pathTracing, quality = ctx.byId.vulkan_rtx_pathtracing, ctx.byId.vulkan_quality

		quality.onchange(quality, 3)
		assert.are.same({}, ctx.widgetCalls)

		pathTracing.onchange(pathTracing, 1)
		assert.are.equal(0, ctx.configInts.VulkanRTXPathTracing)
		assert.are.same(reload, ctx.widgetCalls)

		pathTracing.onchange(pathTracing, 2)
		pathTracing.onchange(pathTracing, 3)
		assert.are.equal(6, #ctx.widgetCalls)

		-- Medium quality is without path tracing
		quality.onchange(quality, 2)
		assert.are.equal(8, #ctx.widgetCalls)
		quality.onchange(quality, 1)
		pathTracing.onchange(pathTracing, 1)
		assert.are.equal(8, #ctx.widgetCalls)
	end)

	it("requires two clicks to confirm and sends restart_with_state during a running match", function()
		local ctx = loadGfxRows({
			vulkanSupported = true,
			glRenderer = "NVIDIA GeForce RTX 3090/PCIe/SSE2",
			configInts = { VulkanRenderer = 1 },
			isSinglePlayer = true,
			hasLoadedStartScript = true,
			startScript = matchingScript,
			gameFrame = 100,
		})
		local row = ctx.byId.vulkan_renderer_restart
		assert.is_true(row.visible())

		-- First click arms confirmation without restarting yet.
		row.onclick(row)
		assert.are.equal(0, #ctx.luaRulesMsgs)
		assert.are.equal(0, #ctx.restarts)
		assert.are.equal("ui.settings.option.vulkan_renderer_restart_confirm_button", row.buttonText)

		-- Second click confirms and triggers stateful restart (not raw Spring.Restart).
		row.onclick(row)
		assert.are.equal(1, #ctx.luaRulesMsgs)
		assert.are.equal("restart_with_state", ctx.luaRulesMsgs[1])
		assert.are.equal(0, #ctx.restarts)
	end)

	it("also requires confirmation when spectating a running match before restarting", function()
		local ctx = loadGfxRows({
			vulkanSupported = true,
			glRenderer = "NVIDIA GeForce RTX 3090/PCIe/SSE2",
			configInts = { VulkanRenderer = 1 },
			isSinglePlayer = true,
			hasLoadedStartScript = true,
			startScript = matchingScript,
			gameFrame = 100,
			isSpectating = true,
		})
		local row = ctx.byId.vulkan_renderer_restart
		row.onclick(row)
		assert.are.equal(0, #ctx.restarts)
		assert.are.equal(0, #ctx.luaRulesMsgs)

		row.onclick(row)
		assert.are.equal(1, #ctx.restarts)
		assert.are.equal(0, #ctx.luaRulesMsgs)
	end)

	it("hides Restart Now and refuses restart while a stateful restore is still pending", function()
		local ctx = loadGfxRows({
			vulkanSupported = true,
			glRenderer = "NVIDIA GeForce RTX 3090/PCIe/SSE2",
			configInts = { VulkanRenderer = 1 },
			isSinglePlayer = true,
			hasLoadedStartScript = true,
			rwsRestorePending = true,
			startScript = matchingScript,
			gameFrame = 0,
		})
		local row = ctx.byId.vulkan_renderer_restart
		assert.is_false(row.visible())
		row.onclick(row)
		assert.are.equal(0, #ctx.restarts)
		assert.are.equal(0, #ctx.luaRulesMsgs)
	end)
end)

describe("option.visible filtering in options/model.lua", function()
	it("excludes rows whose visible() returns false in showOption and search filter", function()
		local searchMod = dofile("luaui/Include/search.lua")
		local env = {
			require = function(mod)
				if mod == "luaui/Include/search" then
					return searchMod
				end
				return require(mod)
			end,
			VFS = {
				Include = function(path)
					if path == "luaui/Include/options/upkeep.lua" then
						return { hardware = {}, state = {} }
					elseif path == "luaui/Include/options/squad.lua" then
						return function()
							return {}, function() end
						end
					elseif path == "luaui/Include/search.lua" then
						return searchMod
					end
					return {}
				end,
			},
			BAR = {
				Utilities = {
					IsDevMode = function()
						return false
					end,
					ShowDevUI = function()
						return false
					end,
				},
				I18N = function(k)
					return k
				end,
			},
			Spring = {
				GetConfigInt = function(_, def)
					return def or 0
				end,
				GetConfigFloat = function(_, def)
					return def or 0
				end,
				GetConfigString = function(_, def)
					return def or ""
				end,
			},
			WG = {},
			table = setmetatable({
				sortStable = function(t, fn)
					table.sort(t, fn)
				end,
			}, { __index = table }),
		}
		setmetatable(env, { __index = _G })
		local chunk = assert(loadfile("luaui/Include/options/model.lua"))
		setfenv(chunk, env)
		local model = chunk()

		local hiddenRow = {
			id = "vulkan_quality",
			name = "Vulkan Rendering Quality",
			type = "select",
			category = model.types.basic,
			visible = function()
				return false
			end,
		}
		local visibleRow = {
			id = "vulkan_visible",
			name = "Vulkan Visible Test",
			type = "bool",
			category = model.types.basic,
			visible = function()
				return true
			end,
		}

		assert.is_false(model.showOption(hiddenRow))
		assert.is_true(model.showOption(visibleRow))

		model.allOptions = { hiddenRow, visibleRow }
		model.searchText = "vulkan"
		model.applyFilter()
		assert.are.equal(1, #model.options)
		assert.are.equal("vulkan_visible", model.options[1].id)
	end)
end)
