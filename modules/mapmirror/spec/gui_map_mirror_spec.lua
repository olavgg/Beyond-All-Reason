local SpecEnv = VFS.Include("spec/support/spec_env.lua")

---The open window. `state` is what the two widgets behind it answer.
local function openWindow()
	local state = { answer = { true } }
	local model
	local env = SpecEnv.new({
		widget = {},
		WG = {
			MapTransform = {
				isCanvas = function()
					return true
				end,
				canTakeBack = function()
					return true
				end,
				mirror = function()
					return unpack(state.answer)
				end,
				takeBack = function()
					return unpack(state.answer)
				end,
				progress = function()
					if state.isCopying then
						return 1, 10
					end
				end,
				lastFailure = function()
					return state.failure
				end,
			},
			MapProject = {
				loadProgress = function()
					if state.isPlacing then
						return 1, 10
					end
				end,
				saveProgress = function() end,
				lastLoadProblems = function()
					return state.problems
				end,
			},
		},
		BAR = {
			I18N = function(key)
				return key
			end,
		},
		Game = { mapSizeX = 8192, mapSizeZ = 4096 },
		Spring = { Echo = function() end },
		gl = {},
		math = {
			mix = function(from, to, share)
				return from + (to - from) * share
			end,
		},
		RmlUi = {
			GetContext = function()
				return {
					OpenDataModel = function(_, _, fields)
						model = fields
						return fields
					end,
					LoadDocument = function()
						return { Show = function() end }
					end,
				}
			end,
		},
	})
	SpecEnv.include(env, "modules/mapmirror/rml_widgets/gui_map_mirror/gui_map_mirror.lua")
	env.widget:Initialize()
	env.WG.MapMirrorUI.setOpen(true)
	return {
		state = state,
		model = model,
		WG = env.WG,
		update = function()
			env.widget:Update()
		end,
		pressTwice = function(action)
			model.press(nil, action)
			model.press(nil, action)
		end,
	}
end

describe("mirror window", function()
	it("starts a mirror on the second click only", function()
		local window = openWindow()
		window.state.answer = { false, "no", "size" }
		window.model.press(nil, "mirror")
		assert.are.equal("", window.model.failure)
		window.model.press(nil, "mirror")
		assert.are.equal("ui.mapMirror.failures.size", window.model.failure)
	end)

	it("says why a mirror or a take back did not start", function()
		for _, action in ipairs({ "mirror", "takeBack" }) do
			for key, wanted in pairs({ size = "size", replay = "replay", busy = "busy", [false] = "stopped" }) do
				local window = openWindow()
				window.state.answer = { false, "no", key or nil }
				window.pressTwice(action)
				assert.are.equal("ui.mapMirror.failures." .. wanted, window.model.failure)
				window.state.answer = { true }
				window.pressTwice(action)
				assert.are.equal("", window.model.failure)
			end
		end
	end)

	it("tells a mirror that stopped from a map that did not arrive whole", function()
		local window = openWindow()
		window.state.isCopying = true
		window.update()
		window.state.isCopying, window.state.failure = false, "edited"
		window.update()
		assert.are.equal("ui.mapMirror.failures.stopped", window.model.failure)

		window.model.failure = ""
		window.state.isPlacing = true
		window.update()
		window.state.isPlacing = false
		window.update()
		assert.are.equal("", window.model.failure)

		window.state.isPlacing = true
		window.update()
		window.state.isPlacing, window.state.problems = false, { "features" }
		window.update()
		assert.are.equal("ui.mapMirror.failures.incomplete", window.model.failure)
	end)

	it("closes when a widget it needs is gone, and does not open without it", function()
		local window = openWindow()
		window.state.isCopying = true
		window.update()
		assert.is_true(window.model.busy)
		window.WG.MapTransform = nil
		window.update()
		assert.is_false(window.model.open)
		assert.is_false(window.model.busy)
		window.WG.MapMirrorUI.setOpen(true)
		assert.is_false(window.model.open)
	end)

	it("can be closed without the widgets it needs", function()
		local window = openWindow()
		window.WG.MapProject = nil
		window.pressTwice("mirror")
		window.model.close()
		assert.is_false(window.model.open)
	end)

	it("does not offer the corners of a map that is not square", function()
		local window = openWindow()
		window.model.chooseSide(nil, "n")
		window.model.chooseSide(nil, "ne")
		assert.are.equal("n", window.model.side)
	end)
end)
