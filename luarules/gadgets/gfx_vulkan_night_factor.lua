local gadget = gadget ---@type Gadget

function gadget:GetInfo()
	return {
		name = "Vulkan Night Factor",
		desc = "Tells the Vulkan renderer how much trees and rocks darken at night, as cus_gl4 does for OpenGL",
		author = "Beyond All Reason",
		date = "December 2026",
		license = "GNU GPL, v2 or later",
		layer = 0,
		enabled = true,
	}
end

if gadgetHandler:IsSyncedCode() then
	return
end

local CONFIG_KEY = "VulkanFeatureBrightness"

local lastFactor

local function sendNightFactor(factor)
	if factor ~= lastFactor then
		lastFactor = factor
		Spring.SetConfigFloat(CONFIG_KEY, factor, true)
	end
end

function gadget:Initialize()
	if Spring.GetConfigInt("VulkanRenderer", 0) ~= 1 then
		gadgetHandler:RemoveGadget()
		return
	end
	sendNightFactor(1)
end

function gadget:SunChanged()
	local night = GG.NightFactor
	sendNightFactor(night and (night.red + night.green + night.blue) / 3 or 1)
end

function gadget:Shutdown()
	if lastFactor then
		sendNightFactor(1)
	end
end
