-- Exercise the real transform pump with in-memory files. The GL blits only record
-- which images they draw; what is under test is the part that can lose a map
-- quietly — the section rewrites, the staged manifest, and what is handed to
-- the restart.

local PolygonLib = require("common/lib_polygon")

local function fixture(files, mapSize)
	local f = { files = files or {}, dirs = {}, opened = nil, edits = 0, drawn = {}, grounds = {} }
	local function noop() end
	f.receipt = { done = false, ok = false }
	f.project = {
		save = function(slug, opts)
			f.savedSlug = slug
			f.savedOpts = opts
			-- the real save is a pump of its own; land it immediately
			f.receipt.done = true
			f.receipt.ok = true
			f.receipt.incomplete = f.incomplete
			return true, f.receipt
		end,
		current = function()
			return f.originSlug
		end,
		openStaged = function(slug, opts)
			assert(not f.heldBy)
			f.opened = { slug = slug, opts = opts }
			return true
		end,
		loadHere = function(slug, opts)
			assert(not f.heldBy)
			f.loadedHere = { slug = slug, opts = opts }
			f.replacedCopy = opts and opts.replacedCopy
			return true
		end,
		replacedCopy = function()
			return f.replacedCopy
		end,
		isBusy = function()
			return f.heldBy ~= nil
		end,
		hold = function(who)
			f.heldBy = who
		end,
		release = function()
			f.heldBy = nil
		end,
		editCount = function()
			return f.edits
		end,
	}
	f.gl = {
		CreateTexture = function()
			return "created"
		end,
		DeleteTexture = noop,
		RenderToTexture = function(_, draw)
			draw()
		end,
		Texture = function(unit, name)
			if unit == f.unreadable then
				return false
			end
			if unit == 0 and name then
				f.drawn[#f.drawn + 1] = name == "created" and table.remove(f.grounds) or name
			end
			return true
		end,
		TextureInfo = function()
			return { xsize = 1024, ysize = 1024 }
		end,
		SaveImage = function(_, _, _, _, path)
			local drawn = f.drawn
			f.drawn = {}
			if path == f.unwritable then
				return false
			end
			f.files[path] = drawn
			return true
		end,
		BeginEnd = noop,
		Clear = noop,
		Blending = noop,
		Culling = noop,
	}
	f.environment = setmetatable({
		widget = {},
		WG = { MapProject = f.project },
		gl = f.gl,
		GL = {},
		BAR = {
			Utilities = {
				LoadTGA = function(path)
					return f.files[path]
				end,
				NewTGA = function(width, height, channels)
					local image = { width = width, height = height, channels = channels }
					for row = 1, height do
						image[row] = {}
					end
					return image
				end,
				SaveTGA = function(image, path)
					f.files[path] = image
				end,
			},
		},
		Game = {
			mapSizeX = (mapSize and mapSize[1]) or 4096,
			mapSizeZ = (mapSize and mapSize[2]) or 2048,
			metalMapSquareSize = 16,
		},
		Spring = {
			Echo = noop,
			CreateDir = function(path)
				f.dirs[path] = true
			end,
			IsReplay = function()
				return f.isReplay or false
			end,
			GetMapOptions = function()
				return { blank_map_height = 120, blank_map_x = f.isCanvas and 16 or nil }
			end,
			GetGaiaTeamID = function()
				return 2
			end,
			GetGroundExtremes = function()
				return 0, 100
			end,
			GetGroundHeight = function(_, z)
				return z / 10
			end,
			GetMapSquareTexture = function(i, j)
				f.grounds[#f.grounds + 1] = "ground " .. i .. ":" .. j
				return true
			end,
		},
		VFS = {
			Include = function(path)
				return VFS.Include(path)
			end,
			DirList = function(dir)
				local list = {}
				for path in pairs(f.files) do
					if path:sub(1, #dir) == dir and not path:find("/", #dir + 1, true) then
						list[#list + 1] = path
					end
				end
				return list
			end,
			RAW = 1,
		},
		io = {
			open = function(path, mode)
				if path == f.unwritable then
					return nil
				end
				if not mode:find("w", 1, true) then
					if not f.files[path] then
						return nil
					end
					return {
						read = function()
							return f.files[path]
						end,
						close = noop,
					}
				end
				return {
					write = function(_, content)
						f.files[path] = content
						return true
					end,
					close = function()
						return true
					end,
				}
			end,
		},
		os = { remove = noop, clock = os.clock, date = os.date, time = os.time },
	}, { __index = _G })
	VFS.Include("luaui/Widgets/cmd_map_transform.lua", f.environment)
	f.widget = f.environment.widget
	f.widget:Initialize()
	f.transform = f.environment.WG.MapTransform
	f.pump = function()
		for _ = 1, 200 do
			if not f.transform.isBusy() then
				return
			end
			f.widget:DrawScreenPost()
		end
		error("transform did not finish")
	end
	return f
end

local SRC = "MapProjects/_transform/source/"
local DST = "MapProjects/_transform/staged/"

local function manifest(sections)
	local list = {}
	for name in pairs(sections) do
		list[#list + 1] = string.format("\t\t%s = { file = %q },", name, name .. ".lua")
	end
	return 'return {\n\tkind = "bar-map-project",\n\tmap = { size_x = 8, size_z = 4 },\n\tsections = {\n'
		.. table.concat(list, "\n")
		.. "\n\t},\n}\n"
end

local function baseFiles(extra)
	local files = {
		[SRC .. "project.lua"] = manifest(extra or {}),
	}
	for name, body in pairs(extra or {}) do
		files[SRC .. name .. ".lua"] = body
	end
	return files
end

local function staged(f, name)
	local chunk = assert(loadstring(assert(f.files[DST .. name], name .. " was not written")))
	return chunk()
end

describe("map transform section rewrites", function()
	it("turns feature positions and headings with the map", function()
		local f = fixture(baseFiles({
			features = "return { unitlist = {}, buildinglist = {}, objectlist = {"
				.. '{ name = "treeA", x = 100, z = 200, rot = 0 },'
				.. '{ name = "treeB", x = 100, z = 200, rot = 0, pitch = 0.1, roll = 0.2, y = 50 },'
				.. "} }",
		}))
		-- a quarter turn of a 8x4 map onto a 4x8 canvas
		assert.is_true(f.transform.apply({ rot = 90 }, 4, 8))
		f.pump()
		local out = staged(f, "features.lua")
		assert.are.equal(2, #out.objectlist)
		local a = out.objectlist[1]
		-- (100, 200) on a 4096x2048 map -> (2048 - 200, 100)
		assert.are.equal(1848, a.x)
		assert.are.equal(100, a.z)
		assert.are.equal(-16384, a.rot) -- facing south becomes facing west
		local b = out.objectlist[2]
		assert.are.equal(0.1, b.pitch) -- a turn leaves the lean alone
		assert.are.equal(0.2, b.roll)
		assert.are.equal(50, b.y)
	end)

	it("moves metal spots on the metal grid, not just in the world", function()
		local f = fixture(baseFiles({
			metal = "return { squareSize = 16, width = 256, height = 128, spots = {"
				.. "{ x = 24, z = 24, mx = 1, mz = 1, amount = 1.5 },"
				.. "} }",
		}))
		assert.is_true(f.transform.apply({ rot = 90 }, 4, 8))
		f.pump()
		local out = staged(f, "metal.lua")
		local spot = out.spots[1]
		-- the square's centre goes through the transform, then back to a square
		assert.are.equal(126, spot.mx)
		assert.are.equal(1, spot.mz)
		assert.are.equal(1.5, spot.amount)
		-- and the grid header describes the NEW metal map
		assert.are.equal(128, out.width)
		assert.are.equal(256, out.height)
	end)

	it("drops what falls off a cropped canvas and keeps the rest", function()
		local f = fixture(baseFiles({
			startpos = "return { { x = 100, z = 100, allyTeam = 0, teamSlot = 1 },"
				.. "{ x = 2048, z = 1024, allyTeam = 1, teamSlot = 1 } }",
		}))
		-- half the width, true scale, centred: the corner position is cut away
		assert.is_true(f.transform.apply({ fit = "keep" }, 4, 4))
		f.pump()
		local out = staged(f, "startpos.lua")
		assert.are.equal(1, #out)
		assert.are.equal(1024, out[1].x)
		assert.are.equal(1024, out[1].z)
	end)

	it("reverses start box winding on a mirror", function()
		local f = fixture(baseFiles({
			startboxes = 'return { { allyTeam = 0, kind = "polygon", anchors = {'
				.. "{ x = 0, z = 0 }, { x = 100, z = 0 }, { x = 100, z = 100 } } } }",
		}))
		assert.is_true(f.transform.apply({ mirrorX = true }, 8, 4))
		f.pump()
		local out = staged(f, "startboxes.lua")
		local anchors = out[1].anchors
		assert.are.equal(3, #anchors)
		-- mirrored in x and walked the other way round
		assert.are.equal(3996, anchors[1].x)
		assert.are.equal(100, anchors[1].z)
		assert.are.equal(4096, anchors[3].x)
		assert.are.equal(0, anchors[3].z)
	end)
end)

describe("map transform staging", function()
	it("writes a staged manifest at the new size that opens as the origin project", function()
		local f = fixture(baseFiles({}))
		f.originSlug = "campaign/arena"
		assert.is_true(f.transform.apply({ rot = 90 }, 4, 8))
		f.pump()
		local m = staged(f, "project.lua")
		assert.are.equal(4, m.map.size_x)
		assert.are.equal(8, m.map.size_z)
		assert.are.equal("campaign/arena", m.transform_of)
		-- the capture is a scratch save: not the session's Save target
		assert.are.equal("_transform/source", f.savedSlug)
		assert.is_true(f.savedOpts.internal)
	end)

	it("hands the restart the transform the heightmap import has to replay", function()
		local f = fixture(baseFiles({}))
		assert.is_true(f.transform.apply({ rot = 270, mirrorX = true }, 4, 8))
		f.pump()
		assert.are.equal("_transform/staged", f.opened.slug)
		local x = f.opened.opts.transform
		assert.are.equal(1, #x.placements)
		assert.are.equal(270, x.placements[1].rot)
		assert.is_true(x.placements[1].mirrorX)
		assert.are.equal(8, x.src_x) -- the map it came from, in map units
		assert.are.equal(4, x.src_z)
	end)

	it("refuses a transform that changes nothing", function()
		local f = fixture(baseFiles({}))
		local ok = f.transform.apply({ rot = 0 }, 8, 4)
		assert.is_false(ok)
		assert.is_false(f.transform.isBusy())
	end)

	it("refuses a canvas the blank map generator cannot build", function()
		local f = fixture(baseFiles({}))
		assert.is_false(f.transform.apply({ rot = 90 }, 2, 8))
		assert.is_false(f.transform.apply({ rot = 90 }, 4, 64))
	end)
end)

describe("map expansion", function()
	it("doubles the map and lays a mirrored copy in the new half", function()
		local f = fixture(baseFiles({
			features = "return { unitlist = {}, buildinglist = {}, objectlist = {"
				.. '{ name = "treeA", x = 100, z = 200, rot = 16384 },'
				.. "} }",
		}))
		-- 8x4 units (4096x2048 elmos) grows east into 16x4
		assert.is_true(f.transform.expand("right", "mirror"))
		f.pump()
		local m = staged(f, "project.lua")
		assert.are.equal(16, m.map.size_x)
		assert.are.equal(4, m.map.size_z)
		local out = staged(f, "features.lua")
		assert.are.equal(2, #out.objectlist)
		-- the original keeps its place, anchored away from the growth
		assert.are.equal(100, out.objectlist[1].x)
		assert.are.equal(200, out.objectlist[1].z)
		assert.are.equal(16384, out.objectlist[1].rot)
		-- the copy is mirrored across the seam: 2*4096 - 100
		assert.are.equal(8092, out.objectlist[2].x)
		assert.are.equal(200, out.objectlist[2].z)
		assert.are.equal(-16384, out.objectlist[2].rot) -- east becomes west
	end)

	it("leaves the new half empty when asked, and flattens it to the canvas base", function()
		local f = fixture(baseFiles({
			features = "return { unitlist = {}, buildinglist = {}, objectlist = {"
				.. '{ name = "treeA", x = 100, z = 200, rot = 0 },'
				.. "} }",
		}))
		assert.is_true(f.transform.expand("down"))
		f.pump()
		local m = staged(f, "project.lua")
		assert.are.equal(8, m.map.size_x)
		assert.are.equal(8, m.map.size_z)
		local out = staged(f, "features.lua")
		assert.are.equal(1, #out.objectlist) -- nothing duplicated
		local x = f.opened.opts.transform
		assert.are.equal(1, #x.placements)
		assert.are.equal(120, x.fill_height) -- blank_map_height from the session
	end)

	it("gives the duplicated start positions somewhere of their own to stand", function()
		local f = fixture(baseFiles({
			startpos = "return { { x = 100, z = 100, allyTeam = 0, teamSlot = 1 },"
				.. "{ x = 200, z = 200, allyTeam = 1, teamSlot = 1 } }",
		}))
		assert.is_true(f.transform.expand("right", "mirror"))
		f.pump()
		local out = staged(f, "startpos.lua")
		assert.are.equal(4, #out)
		assert.are.equal(0, out[1].allyTeam)
		assert.are.equal(1, out[2].allyTeam)
		-- the copies land past the highest ally team in the original
		assert.are.equal(2, out[3].allyTeam)
		assert.are.equal(3, out[4].allyTeam)
		assert.are.equal(8092, out[3].x)
	end)

	it("refuses to double past the blank map generator's limit", function()
		-- already 32 units wide, which is the generator's ceiling
		local f = fixture(baseFiles({}), { 16384, 2048 })
		assert.is_false(f.transform.expand("right", "mirror"))
		assert.is_false(f.transform.isBusy())
	end)
end)

describe("map expansion toward west and north", function()
	it("copies as it does toward east and south", function()
		for _, dir in ipairs({ "left", "up" }) do
			local f = fixture(baseFiles({
				features = 'return { objectlist = { { name = "treeA", x = 100, z = 200, rot = 0 } } }',
				lights = "return { { pos = { 100, 50, 200 }, radius = 300 } }",
			}))
			assert.is_true(f.transform.expand(dir, "mirror"))
			f.pump()
			local objects = staged(f, "features.lua").objectlist
			assert.are.equal(2, #objects)
			local across = dir == "left" and "x" or "z"
			local size = dir == "left" and 4096 or 2048
			assert.are.equal(2 * size, objects[1][across] + objects[2][across])
			assert.is_true(objects[1][across] > size and objects[2][across] < size)
		end
	end)
end)

describe("mirroring one half of the map", function()
	local SIZE = { 4096, 4096 }

	local function mirrored(half, copy, sections, options)
		local files = baseFiles(sections)
		options = options or {}
		files[SRC .. "project.lua"] = files[SRC .. "project.lua"]
			:gsub("size_z = 4", "size_z = 8")
			:gsub("sections = {", "sections = {\n" .. (options.manifest or ""))
		for name, content in pairs(options.files or {}) do
			files[SRC .. name] = content
		end
		local f = fixture(files, SIZE)
		f.isCanvas = not options.compiled
		assert.is_true(f.transform.mirror(half, copy))
		f.pump()
		assert.is_nil(f.transform.lastFailure())
		return f
	end

	local function startList(...)
		local lines = {}
		for index, start in ipairs({ ... }) do
			lines[index] = string.format("{ x = %d, z = %d, allyTeam = %d, teamSlot = %d }", unpack(start))
		end
		return "return { " .. table.concat(lines, ", ") .. " }"
	end

	local function boxList(...)
		local lines = {}
		for index, box in ipairs({ ... }) do
			local x0, z0, x1, z1 = unpack(box)
			lines[index] = string.format(
				'{ allyTeam = %d, kind = "box", anchors = { { x = %d, z = %d }, { x = %d, z = %d }, { x = %d, z = %d }, { x = %d, z = %d } } }',
				index,
				x0,
				z0,
				x1,
				z0,
				x1,
				z1,
				x0,
				z1
			)
		end
		return "return { " .. table.concat(lines, ", ") .. " }"
	end

	-- The starts of each team by their slots, and the x and z range of its box.
	local function teamsOf(f)
		local teams = {}
		for _, start in ipairs(staged(f, "startpos.lua")) do
			local team = teams[start.allyTeam] or {}
			teams[start.allyTeam] = team
			assert.are.equal(#team + 1, start.teamSlot)
			team[#team + 1] = { start.x, start.z }
		end
		for number, box in ipairs(staged(f, "startboxes.lua")) do
			assert.are.equal(number, box.allyTeam)
			local range, ring = { math.huge, math.huge, -math.huge, -math.huge }, {}
			for index, anchor in ipairs(box.anchors) do
				range[1], range[2] = math.min(range[1], anchor.x), math.min(range[2], anchor.z)
				range[3], range[4] = math.max(range[3], anchor.x), math.max(range[4], anchor.z)
				ring[index] = { anchor.x, anchor.z }
			end
			for _, start in ipairs(teams[number]) do
				assert.is_true(PolygonLib.PointInPolygon(start[1], start[2], ring), "start outside its box")
			end
			teams[number].box = range
		end
		return teams
	end

	-- What a mirror makes of starts and boxes; the same mirror must make the same of its own result.
	local function mirroredTeams(half, copy, starts, boxes)
		local first = mirrored(half, copy, { startpos = starts, startboxes = boxes })
		local second = mirrored(half, copy, {
			startpos = first.files[DST .. "startpos.lua"],
			startboxes = first.files[DST .. "startboxes.lua"],
		})
		local teams = teamsOf(first)
		assert.are.same(teams, teamsOf(second))
		return teams
	end

	local function positions(records)
		local list = {}
		for index, record in ipairs(records) do
			list[index] = { record.x, record.z }
		end
		return list
	end

	it("keeps one half and lays its copy over the other", function()
		local features = 'return { objectlist = { { name = "a", x = 100, z = 200, rot = 0 },'
			.. ' { name = "b", x = 4000, z = 200, rot = 0 } } }'
		local out = staged(mirrored("w", "mirror", { features = features }), "features.lua").objectlist
		assert.are.same({ { 100, 200 }, { 3996, 200 } }, positions(out))
		assert.are.equal("a", out[2].name)
		out = staged(mirrored("e", "turn", { features = features }), "features.lua").objectlist
		assert.are.same({ { 4000, 200 }, { 96, 3896 } }, positions(out))
		out = staged(
			mirrored("sw", "mirror", {
				features = 'return { objectlist = { { name = "a", x = 100, z = 700, rot = 0 }, { name = "b", x = 700, z = 100, rot = 0 } } }',
			}),
			"features.lua"
		).objectlist
		assert.are.same({ { 100, 700 }, { 700, 100 } }, positions(out))
		assert.are.equal("a", out[2].name)
	end)

	it("keeps what stands on the seam once, in the middle", function()
		local f = mirrored("w", "mirror", {
			features = 'return { objectlist = { { name = "a", x = 2048, z = 200, rot = 0 },'
				.. ' { name = "b", x = 2042, z = 900, rot = 0 }, { name = "c", x = 2000, z = 1500, rot = 0 } } }',
		})
		assert.are.same(
			{ { 2048, 200 }, { 2048, 900 }, { 2000, 1500 }, { 2096, 1500 } },
			positions(staged(f, "features.lua").objectlist)
		)
	end)

	it("moves metal from corner to corner on the metal grid", function()
		local f = mirrored("nw", "mirror", {
			metal = "return { squareSize = 16, width = 256, height = 256, spots = {"
				.. "{ x = 24, z = 168, mx = 1, mz = 10, amount = 1.5 },"
				.. "{ x = 4024, z = 4024, mx = 251, mz = 251, amount = 9 } } }",
		})
		local spots = staged(f, "metal.lua").spots
		assert.are.equal(2, #spots)
		assert.are.same({ 1, 10, 1.5 }, { spots[1].mx, spots[1].mz, spots[1].amount })
		assert.are.same({ 245, 254, 1.5 }, { spots[2].mx, spots[2].mz, spots[2].amount })
	end)

	it("gives the opponent starts and boxes of their own, numbered from 1", function()
		assert.are.same(
			{
				{ { 500, 100 }, box = { 0, 0, 1000, 1000 } },
				{ { 1500, 100 }, { 1600, 100 }, box = { 1000, 0, 4096, 1000 } },
				{ { 3596, 3996 }, box = { 3096, 3096, 4096, 4096 } },
				{ { 2596, 3996 }, { 2496, 3996 }, box = { 0, 3096, 3096, 4096 } },
			},
			mirroredTeams(
				"n",
				"turn",
				startList({ 900, 3500, 1, 1 }, { 500, 100, 2, 1 }, { 1600, 100, 3, 2 }, { 1500, 100, 3, 1 }),
				boxList({ 0, 3000, 4096, 4096 }, { 0, 0, 1000, 1000 }, { 1000, 0, 4096, 1000 })
			)
		)
	end)

	it("keeps two teams when both have starts and a box on either side of the seam", function()
		local starts = startList({ 1000, 350, 1, 1 }, { 3050, 350, 1, 2 }, { 1050, 3700, 2, 1 }, { 3100, 3700, 2, 2 })
		local boxes = boxList({ 0, 0, 4096, 750 }, { 0, 3300, 4096, 4096 })
		assert.are.same({
			{ { 1000, 350 }, { 3096, 350 }, box = { 0, 0, 4096, 750 } },
			{ { 1050, 3700 }, { 3046, 3700 }, box = { 0, 3300, 4096, 4096 } },
		}, mirroredTeams("w", "mirror", starts, boxes))
		assert.are.same({
			{ { 1000, 350 }, { 3046, 396 }, box = { 0, 0, 4096, 750 } },
			{ { 3096, 3746 }, { 1050, 3700 }, box = { 0, 3346, 4096, 4096 } },
		}, mirroredTeams("w", "turn", starts, boxes))
	end)

	it("keeps a team with a start on the seam in one piece", function()
		-- the box reaches further over the seam than a box of both sides may
		assert.are.same(
			{
				{ { 300, 2048 }, { 400, 1500 }, { 400, 2596 }, box = { 0, 1400, 600, 2696 } },
				{ { 3500, 500 }, box = { 3000, 0, 4096, 1000 } },
				{ { 3500, 3596 }, box = { 3000, 3096, 4096, 4096 } },
			},
			mirroredTeams(
				"n",
				"mirror",
				startList({ 300, 2045, 1, 1 }, { 400, 1500, 1, 2 }, { 3500, 500, 2, 1 }),
				boxList({ 0, 1400, 600, 2300 }, { 3000, 0, 4096, 1000 })
			)
		)
		-- without boxes, for the teams at both ends
		assert.are.same(
			{
				{ { 300, 2048 }, { 400, 1500 }, { 400, 2596 } },
				{ { 3796, 2048 }, { 3696, 1500 }, { 3696, 2596 } },
			},
			mirroredTeams(
				"n",
				"mirror",
				startList({ 300, 2048, 1, 1 }, { 400, 1500, 1, 2 }, { 3796, 2048, 2, 1 }, { 3696, 1500, 2, 2 }),
				boxList()
			)
		)
	end)

	it("keeps every start on the seam of a mirror image", function()
		assert.are.same(
			{ { { 300, 2048 }, { 500, 2048 }, { 700, 2048 } } },
			mirroredTeams(
				"n",
				"mirror",
				startList({ 300, 2045, 1, 1 }, { 500, 2050, 1, 2 }, { 700, 2048, 1, 3 }),
				boxList()
			)
		)
	end)

	it("keeps a team with its box on the seam in one piece", function()
		assert.are.same(
			{
				{ { 300, 1950 }, { 300, 2146 }, box = { 0, 1400, 600, 2696 } },
				{ { 3700, 1950 }, { 3700, 2146 }, box = { 3400, 1400, 4096, 2696 } },
			},
			mirroredTeams(
				"n",
				"mirror",
				startList({ 300, 1950, 1, 1 }, { 3700, 1950, 2, 1 }),
				boxList({ 0, 1400, 600, 2696 }, { 3400, 1400, 4096, 2696 })
			)
		)
	end)

	it("makes both ends of a half turn's seam from the team with the lower number", function()
		assert.are.same(
			{
				{ { 300, 2050 }, box = { 0, 1400, 600, 2700 } },
				{ { 3796, 2046 }, box = { 3496, 1396, 4096, 2696 } },
			},
			mirroredTeams(
				"n",
				"turn",
				startList({ 3700, 2044, 2, 1 }, { 300, 2050, 1, 1 }),
				boxList({ 0, 1400, 600, 2700 }, { 3400, 1400, 4096, 2600 })
			)
		)
		-- one of the two teams has something beside the seam as well
		assert.are.same(
			{ { { 300, 2048 }, { 500, 2596 } }, { { 3796, 2048 }, { 3596, 1500 } } },
			mirroredTeams(
				"n",
				"turn",
				startList({ 300, 2048, 1, 1 }, { 3700, 2048, 2, 1 }, { 3596, 1500, 2, 2 }),
				boxList()
			)
		)
		-- nobody is at the other end yet
		assert.are.same(
			{ { { 300, 2048 } }, { { 3796, 2048 } } },
			mirroredTeams("n", "turn", startList({ 300, 2048, 1, 1 }), boxList())
		)
	end)

	it("matches boxes that were drawn in another order than the starts", function()
		assert.are.same(
			{
				{ { 2000, 500 }, box = { 1500, 0, 2500, 1000 } },
				{ { 2000, 3596 }, box = { 1500, 3096, 2500, 4096 } },
			},
			mirroredTeams(
				"n",
				"mirror",
				startList({ 2000, 500, 1, 1 }, { 2000, 3600, 2, 1 }),
				boxList({ 1500, 3000, 2500, 4096 }, { 1500, 0, 2500, 1000 })
			)
		)
	end)

	it("numbers teams without a box last, as the number of a box is its place", function()
		local teams = mirroredTeams(
			"n",
			"mirror",
			startList({ 500, 500, 3, 1 }, { 3500, 500, 1, 1 }),
			boxList({ 3000, 0, 4000, 1000 })
		)
		assert.are.same({ { { 3500, 500 } }, { { 3500, 3596 } }, { { 500, 500 } }, { { 500, 3596 } } }, {
			{ teams[1][1] },
			{ teams[2][1] },
			{ teams[3][1] },
			{ teams[4][1] },
		})
		assert.is_not_nil(teams[2].box)
		assert.is_nil(teams[3].box)
	end)

	it("ends a box that reaches over the seam there", function()
		local f = mirrored("w", "mirror", {
			startboxes = 'return { { allyTeam = 1, kind = "rect", anchors = {'
				.. "{ x = 1000, z = 0 }, { x = 2500, z = 0 }, { x = 2500, z = 800 }, { x = 1000, z = 800 } } } }",
		})
		local boxes = staged(f, "startboxes.lua")
		assert.are.equal(2, #boxes)
		for index, box in ipairs(boxes) do
			assert.are.equal("polygon", box.kind)
			local least, most = math.huge, -math.huge
			for _, anchor in ipairs(box.anchors) do
				least, most = math.min(least, anchor.x), math.max(most, anchor.x)
			end
			assert.are.same(index == 1 and { 1000, 2048 } or { 2048, 3096 }, { least, most })
		end
	end)

	it("ends a curved box at the seam by its outline, and leaves other curves alone", function()
		local corners = "anchors = { { x = 1000, z = %d, strength = 1 }, { x = %d, z = %d, strength = 1 },"
			.. " { x = %d, z = %d, strength = 1 }, { x = 1000, z = %d, strength = 1 } } },"
		local f = mirrored("w", "mirror", {
			startboxes = "return { { allyTeam = 1, kind = 'spline', "
				.. corners:format(500, 2040, 500, 2040, 1500, 1500)
				.. "{ allyTeam = 2, kind = 'spline', "
				.. corners:format(2500, 1700, 2500, 1700, 3200, 3200)
				.. "}",
		})
		local boxes = staged(f, "startboxes.lua")
		assert.are.equal(4, #boxes)
		local most = -math.huge
		for _, anchor in ipairs(boxes[1].anchors) do
			most = math.max(most, anchor.x)
			assert.is_nil(anchor.strength)
		end
		assert.are.equal(2048, most)
		assert.are.equal(4, #boxes[2].anchors)
		assert.are.equal(1, boxes[2].anchors[1].strength)
	end)

	it("changes nothing when the same half turn is repeated", function()
		local sections = {
			-- at both ends of the seam, at one end only, beside it, and away from it
			features = 'return { objectlist = { { name = "a", x = 2048, z = 500, rot = 0 },'
				.. ' { name = "b", x = 2048, z = 3596, rot = 0 }, { name = "c", x = 2048, z = 3000, rot = 0 },'
				.. ' { name = "d", x = 2043, z = 900, rot = 0 }, { name = "e", x = 100, z = 200, rot = 0 } } }',
			units = "return { units = { { name = 'armcom', x = 2048, z = 100, rot = 0, team = 0 } } }",
		}
		local counts = { features = 8, units = 2 }
		local first = mirrored("w", "turn", sections)
		local again = {}
		for name in pairs(sections) do
			again[name] = first.files[DST .. name .. ".lua"]
			local records = staged(first, name .. ".lua")
			assert.are.equal(counts[name], #(records.objectlist or records.units), name)
		end
		local second = mirrored("w", "turn", again)
		for name in pairs(sections) do
			assert.are.equal(again[name], second.files[DST .. name .. ".lua"], name)
		end
	end)

	it("gives both ends of a corner to corner seam the same metal and grass", function()
		local grass = { width = 8, height = 8, channels = 1 }
		for row = 1, 8 do
			grass[row] = {}
			for column = 1, 8 do
				grass[row][column] = row * 10 + column
			end
		end
		local f = mirrored("ne", "turn", {
			metal = "return { spots = { { x = 168, z = 168, mx = 10, mz = 10, amount = 2 },"
				.. "{ x = 968, z = 968, mx = 60, mz = 60, amount = 3 },"
				.. "{ x = 3128, z = 3128, mx = 195, mz = 195, amount = 1 } } }",
		}, {
			manifest = 'grass = { file = "grass_dist.tga", patch_resolution = 512 },',
			files = { ["grass_dist.tga"] = grass },
		})
		local spots = {}
		for index, spot in ipairs(staged(f, "metal.lua").spots) do
			assert.are.equal(spot.mx, spot.mz)
			spots[index] = { spot.mx, spot.amount }
		end
		assert.are.same({ { 10, 2 }, { 60, 3 }, { 245, 2 }, { 195, 3 } }, spots)
		local out = f.files[DST .. "grass_dist.tga"]
		for patch = 1, 4 do
			assert.are.equal(patch * 11, out[patch][patch])
			assert.are.equal(patch * 11, out[9 - patch][9 - patch])
		end
	end)

	it("keeps lifted features as high above the ground it evens out", function()
		-- the ground is 100 high at one end of the seam and 309.6 at the other
		local feature = 'return { objectlist = { { name = "a", x = 2048, z = 1000, rot = 0, pitch = 0.1, y = 150 } } }'
		local out = staged(mirrored("w", "turn", { features = feature }), "features.lua").objectlist
		assert.are.equal(2, #out)
		assert.near(254.8, out[1].y, 1e-3)
		assert.near(254.8, out[2].y, 1e-3)
		out = staged(mirrored("w", "mirror", { features = feature }), "features.lua").objectlist
		assert.near(150, out[1].y, 1e-3)
	end)

	it("fills a half painted ground square with the ground of the map", function()
		local f = mirrored("ne", "turn", {}, {
			manifest = 'diffuse = { dir = "diffuse/", square_size = 1024 },',
			files = { ["diffuse/sq_0_0.png"] = "", ["diffuse/sq_3_1.png"] = "" },
		})
		local images = {}
		for path, drawn in pairs(f.files) do
			local square = path:match("staged/diffuse/sq_(.+)%.png")
			if square then
				images[square] = drawn
			end
		end
		local painted = ":l:" .. SRC .. "diffuse/sq_"
		assert.are.same({
			["0_0"] = { painted .. "0_0.png", "ground 3:3" },
			["3_3"] = { "ground 3:3", painted .. "0_0.png" },
			["3_1"] = { painted .. "3_1.png" },
			["0_2"] = { painted .. "3_1.png" },
		}, images)
	end)

	it("hands the copied units to the opponent", function()
		local f = mirrored("w", "mirror", {
			units = "return { units = { { name = 'armcom', x = 100, z = 100, rot = 0, team = 0 },"
				.. "{ name = 'corcom', x = 300, z = 100, rot = 0, team = 1 },"
				.. "{ name = 'critter', x = 500, z = 100, rot = 0, team = 2 } } }",
		})
		local teams = {}
		for index, unit in ipairs(staged(f, "units.lua").units) do
			teams[index] = unit.team
		end
		assert.are.same({ 0, 1, 2, 1, 0, 2 }, teams)
	end)

	it("swaps mission teams whatever number Gaia has, and gives a unit on the seam to Gaia", function()
		local f = mirrored("w", "mirror", {
			units = "return { units = { { name = 'a', x = 100, z = 100, rot = 0, team = 2, mission = 2 },"
				.. "{ name = 'b', x = 300, z = 100, rot = 0, team = 2, mission = 3 },"
				.. "{ name = 'c', x = 2042, z = 100, rot = 0, team = 0 },"
				.. "{ name = 'd', x = 2048, z = 900, rot = 0, team = 2, mission = 1 } } }",
		})
		local owners = {}
		for index, unit in ipairs(staged(f, "units.lua").units) do
			owners[index] = { unit.name, unit.team, unit.mission }
		end
		assert.are.same({ { "a", 2, 2 }, { "b", 2, 3 }, { "c", 2 }, { "d", 2 }, { "a", 2, 3 }, { "b", 2, 2 } }, owners)
	end)

	it("leaves map comments as they are", function()
		local labels = "return { labels = { { text = 'todo', x = 4000, z = 100 } } }"
		local f = mirrored("w", "mirror", { labels = labels })
		assert.are.equal(labels, f.files[DST .. "labels.lua"])
	end)

	it("goes onto an open canvas without a restart, and keeps the way back", function()
		local f = mirrored("w", "turn", {})
		assert.is_nil(f.opened)
		assert.are.equal("_transform/staged", f.loadedHere.slug)
		assert.are.equal("_transform/source", f.loadedHere.opts.replacedCopy)
		local transform = f.loadedHere.opts.transform
		assert.are.equal(8, transform.src_x)
		assert.is_nil(transform.fill_height)
		for _, placement in ipairs(transform.placements) do
			assert.are.same({ "w", true }, { placement.half, placement.evenSeam })
		end
		assert.is_true(f.transform.canTakeBack())
		assert.is_true(f.transform.takeBack())
		assert.are.equal("_transform/source", f.loadedHere.slug)
		assert.is_false(f.transform.canTakeBack())
		assert.is_false((f.transform.takeBack()))
	end)

	it("restarts onto a canvas from a finished map", function()
		local f = mirrored("w", "mirror", {}, { compiled = true })
		assert.is_nil(f.loadedHere)
		assert.are.equal("w", f.opened.opts.transform.placements[2].half)
		assert.is_false(f.transform.canTakeBack())
	end)

	it("refuses a corner of a map that is not square", function()
		local f = fixture(baseFiles({}))
		assert.is_false((f.transform.mirror("nw", "mirror")))
		assert.is_false(f.transform.isBusy())
	end)

	it("says what kind of refusal it is", function()
		local function refusal(f, action, ...)
			local accepted, reason, key = f.transform[action](...)
			assert.is_false(accepted)
			assert.is_string(reason)
			return key
		end
		assert.are.equal("size", refusal(fixture({}, { 20480, 20480 }), "mirror", "w", "turn"))
		local f = fixture({}, SIZE)
		assert.is_nil(refusal(f, "takeBack"))
		f.heldBy = "generator"
		assert.are.equal("busy", refusal(f, "mirror", "w", "turn"))
		assert.are.equal("busy", refusal(f, "takeBack"))
		f.heldBy, f.isReplay = nil, true
		assert.are.equal("replay", refusal(f, "mirror", "w", "turn"))
	end)

	it("keeps saves away once the map is read, until it opens the result", function()
		local f = fixture(baseFiles({}), SIZE)
		f.isCanvas = true
		assert.is_true(f.transform.mirror("w", "turn"))
		f.widget:DrawScreenPost()
		assert.is_nil(f.heldBy)
		f.widget:DrawScreenPost()
		assert.is_not_nil(f.heldBy)
		f.widget:Shutdown()
		assert.is_nil(f.heldBy)
	end)

	it("replaces nothing when the map was edited meanwhile, or could not be read completely", function()
		local f = fixture(baseFiles({}), SIZE)
		f.isCanvas = true
		assert.is_true(f.transform.mirror("w", "turn"))
		f.widget:DrawScreenPost()
		f.widget:DrawScreenPost()
		f.edits = 1
		f.pump()
		assert.is_string(f.transform.lastFailure())
		assert.is_nil(f.loadedHere)
		assert.is_nil(f.heldBy)

		f.incomplete = { "units", "diffuse" }
		assert.is_true(f.transform.mirror("w", "turn"))
		f.pump()
		assert.is_truthy(f.transform.lastFailure():find("units, diffuse", 1, true))
		assert.is_nil(f.loadedHere)
	end)

	it("replaces nothing when a layer does not get through", function()
		local files = baseFiles({
			environment = "sunDir = { 0.5, 0.7, 0.2 }",
			heightmap = "",
			startpos = startList({ 100, 100, 1, 1 }),
			startboxes = boxList(),
			surface = "",
			tileset = "return {}",
		})
		files[SRC .. "project.lua"] = files[SRC .. "project.lua"]
			:gsub("size_z = 4", "size_z = 8")
			:gsub("sections = {", 'sections = { diffuse = { dir = "diffuse/", square_size = 1024, squares = 1 },')
			:gsub("heightmap.lua", "heightmap.png")
		files[SRC .. "heightmap.png"] = ""
		files[SRC .. "splat.png"] = ""
		files[SRC .. "diffuse/sq_0_0.png"] = ""
		local function lose(field, path)
			local copy = {}
			for name, content in pairs(files) do
				copy[name] = content
			end
			local f = fixture(copy, SIZE)
			f.isCanvas = true
			f[field] = path
			assert.is_true(f.transform.mirror("w", "mirror"))
			f.pump()
			return f
		end
		local whole = lose("unwritable", nil)
		assert.is_nil(whole.transform.lastFailure())
		assert.is_not_nil(whole.loadedHere)
		for _, name in ipairs({
			"diffuse/sq_3_0.png",
			"environment.lua",
			"heightmap.png",
			"splat.png",
			"startboxes.lua",
			"startpos.lua",
			"surface.lua",
			"tileset.lua",
		}) do
			local f = lose("unwritable", DST .. name)
			assert.is_string(f.transform.lastFailure(), name)
			assert.is_nil(f.loadedHere, name)
			assert.is_nil(f.heldBy, name)
		end
		local f = lose("unreadable", ":l:" .. SRC .. "diffuse/sq_0_0.png")
		assert.is_string(f.transform.lastFailure())
		assert.is_nil(f.loadedHere)
		files[SRC .. "diffuse/sq_0_0.png"] = nil
		f = lose("unwritable", nil)
		assert.is_string(f.transform.lastFailure())
		files[SRC .. "diffuse/sq_0_0.png"] = ""
		files[SRC .. "startpos.lua"] = "return {"
		f = lose("unwritable", nil)
		assert.is_truthy(f.transform.lastFailure():find("startpos.lua", 1, true))
		assert.is_nil(f.loadedHere)
	end)

	it("carries shading channels of a map without painted squares", function()
		local f = mirrored("w", "mirror", {}, {
			manifest = 'diffuse = { dir = "diffuse/", square_size = 1024, channels = { "normals" } },',
			files = { ["diffuse/channel_normals.png"] = "" },
		})
		assert.is_not_nil(f.files[DST .. "diffuse/channel_normals.png"])
		assert.are.equal("diffuse/", staged(f, "project.lua").sections.diffuse.dir)
	end)

	it("says why it stopped", function()
		local f = fixture({}, SIZE)
		f.isCanvas = true
		assert.is_nil(f.transform.lastFailure())
		assert.is_true(f.transform.mirror("w", "mirror"))
		f.pump()
		assert.is_string(f.transform.lastFailure())
		assert.is_nil(f.loadedHere)
	end)
end)
