-- What a project keeps of the decals it holds.

local SpecEnv = VFS.Include("spec/support/spec_env.lua")

---A session with the decal placer in it. `decals` holds what the engine draws, `files` what was written.
local function session()
	local decals, files = {}, {}
	local env = SpecEnv.new({
		widget = {},
		WG = {},
		gl = {},
		Spring = {
			Echo = function() end,
			CreateGroundDecal = function()
				decals[#decals + 1] = {}
				return #decals
			end,
			DestroyGroundDecal = function(id)
				decals[id] = nil
				return true
			end,
			GetAllGroundDecals = function()
				return table.keys(decals)
			end,
			SetGroundDecalTexture = function(id, texture)
				decals[id].texture = texture
			end,
			GetGroundDecalTexture = function(id)
				return decals[id].texture
			end,
			SetGroundDecalPosAndDims = function(id, x, z, sizeX, sizeZ)
				decals[id].place = { x, z, sizeX, sizeZ }
			end,
			GetGroundDecalMiddlePos = function(id)
				return decals[id].place[1], decals[id].place[2]
			end,
			GetGroundDecalSizeAndHeight = function(id)
				return decals[id].place[3], decals[id].place[4]
			end,
			SetGroundDecalRotation = function(id, rotation)
				decals[id].rotation = rotation
			end,
			GetGroundDecalRotation = function(id)
				return decals[id].rotation
			end,
			SetGroundDecalAlpha = function(id, alpha)
				decals[id].alpha = alpha
			end,
			SetGroundDecalTint = function(id, ...)
				decals[id].tint = { ... }
			end,
			SetGroundDecalNormal = function(id)
				decals[id].isAligned = true
			end,
		},
		io = {
			open = function(path)
				files[path] = ""
				return {
					write = function(_, content)
						files[path] = files[path] .. content
					end,
					close = function() end,
				}
			end,
		},
		loadfile = function(path)
			return loadstring(files[path])
		end,
	})
	SpecEnv.include(env, "luaui/Widgets/cmd_decal_placer.lua")
	env.widget:Initialize()
	return { decals = decals, files = files, placer = env.WG.DecalPlacer }
end

describe("decals of a project", function()
	local FADED =
		'return { { tex = "crater", x = 64, z = 32, alpha = 0.25, tint = { 0.1, 0.2, 0.3, 0.4 }, align = false } }'

	it("keep their look, whatever the brush is set to", function()
		local first = session()
		first.files["faded.lua"] = FADED
		first.placer.load("faded.lua")
		assert.are.equal(1, first.placer.saveProject("decals.lua"))

		local second = session()
		second.files["decals.lua"] = first.files["decals.lua"]
		second.placer.setAlpha(0.9)
		second.placer.load("decals.lua")
		local decal = second.decals[1]
		assert.is_near(0.25, decal.alpha, 1e-5)
		for index, wanted in ipairs({ 0.1, 0.2, 0.3, 0.4 }) do
			assert.is_near(wanted, decal.tint[index], 1e-5)
		end
		assert.is_nil(decal.isAligned)
	end)

	it("take the look of the brush when the file has none", function()
		local world = session()
		world.files["old.lua"] = 'return { { tex = "crater", x = 64, z = 32, sx = 64, sz = 64, rot = 0 } }'
		world.placer.setAlpha(0.4)
		world.placer.load("old.lua")
		assert.is_near(0.4, world.decals[1].alpha, 1e-5)
		assert.is_true(world.decals[1].isAligned)
	end)

	it("are not undone once their history is forgotten", function()
		local world = session()
		world.files["faded.lua"] = FADED
		world.placer.load("faded.lua")
		world.placer.forgetHistory()
		world.placer.undo()
		assert.is_not_nil(world.decals[1])
	end)
end)
