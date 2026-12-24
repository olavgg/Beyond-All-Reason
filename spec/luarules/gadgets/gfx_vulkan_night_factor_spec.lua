---@diagnostic disable: undefined-field
local GADGET_PATH = "luarules/gadgets/gfx_vulkan_night_factor.lua"

local function loadNightFactorGadget(vulkanRenderer)
	local sent, removed = {}, 0
	local env = setmetatable({
		gadget = {},
		GG = {},
		gadgetHandler = {
			IsSyncedCode = function()
				return false
			end,
			RemoveGadget = function()
				removed = removed + 1
			end,
		},
		Spring = {
			GetConfigInt = function(key, default)
				return key == "VulkanRenderer" and vulkanRenderer or default
			end,
			SetConfigFloat = function(key, value, useOverlay)
				sent[#sent + 1] = { key = key, value = value, useOverlay = useOverlay }
			end,
		},
	}, { __index = _G })
	local chunk = assert(loadfile(GADGET_PATH))
	setfenv(chunk, env)
	chunk()
	env.gadget:Initialize()
	return env, sent, function()
		return removed
	end
end

describe("gfx_vulkan_night_factor", function()
	it("removes itself with OpenGL", function()
		local _, sent, removed = loadNightFactorGadget(0)
		assert.are.equal(1, removed())
		assert.are.equal(0, #sent)
	end)

	it("sends the mean of the night factor, without saving it as a setting", function()
		local env, sent = loadNightFactorGadget(1)
		env.GG.NightFactor = { red = 0.2, green = 0.3, blue = 0.7, shadow = 1, altitude = 1 }
		env.gadget:SunChanged()
		local last = sent[#sent]
		assert.are.equal("VulkanFeatureBrightness", last.key)
		assert.is_true(math.abs(last.value - 0.4) < 1e-5)
		assert.is_true(last.useOverlay)
	end)

	it("sends a factor only once", function()
		local env, sent = loadNightFactorGadget(1)
		env.GG.NightFactor = { red = 0.5, green = 0.5, blue = 0.5 }
		env.gadget:SunChanged()
		local count = #sent
		env.gadget:SunChanged()
		assert.are.equal(count, #sent)
	end)

	it("returns to full brightness when it ends", function()
		local env, sent = loadNightFactorGadget(1)
		env.GG.NightFactor = { red = 0.5, green = 0.5, blue = 0.5 }
		env.gadget:SunChanged()
		env.gadget:Shutdown()
		assert.are.equal(1, sent[#sent].value)
	end)

	it("keeps full brightness without a night factor", function()
		local env, sent = loadNightFactorGadget(1)
		env.gadget:SunChanged()
		assert.are.equal(1, #sent)
		assert.are.equal(1, sent[1].value)
	end)
end)
