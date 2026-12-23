-- The shared math behind SCENE > Dimensions > MAP TRANSFORM. Every layer of a
-- map (terrain, masks, features, metal, start boxes) is moved through this one
-- object, so a sign error here silently tears a map apart in a way that only
-- shows up after a restart. The conventions it commits to are asserted here.

local MapTransform = VFS.Include("luaui/Include/map_transform.lua")

-- Deliberately non-square, so an axis swap cannot pass by accident.
local W, H = 6144, 8192

local function oriented(spec)
	local ow, oh = MapTransform.orientedSize(spec.rot or 0, W, H)
	return MapTransform.new(spec, W, H, ow, oh)
end

describe("map transform geometry", function()
	it("turns a quarter clockwise, as seen on the minimap", function()
		local T = MapTransform.new({ rot = 90 }, W, H, H, W)
		-- north-west corner -> north-east, and the old south edge becomes the
		-- new west edge
		local x, z = T:srcToDst(0, 0)
		assert.are.equal(H, x)
		assert.are.equal(0, z)
		x, z = T:srcToDst(0, H)
		assert.are.equal(0, x)
		assert.are.equal(0, z)
		x, z = T:srcToDst(W, 0)
		assert.are.equal(H, x)
		assert.are.equal(W, z)
	end)

	it("swaps the footprint on a quarter turn only", function()
		local ow, oh = MapTransform.orientedSize(90, W, H)
		assert.are.equal(H, ow)
		assert.are.equal(W, oh)
		ow, oh = MapTransform.orientedSize(180, W, H)
		assert.are.equal(W, ow)
		assert.are.equal(H, oh)
	end)

	it("reads back every position it wrote", function()
		local specs = {
			{ rot = 0 },
			{ rot = 90 },
			{ rot = 180 },
			{ rot = 270 },
			{ rot = 0, mirrorX = true },
			{ rot = 90, mirrorZ = true },
			{ rot = 270, mirrorX = true },
		}
		local points = { { 0, 0 }, { W, 0 }, { 0, H }, { W, H }, { 1234, 5678 } }
		for _, spec in ipairs(specs) do
			local T = oriented(spec)
			for _, p in ipairs(points) do
				local dx, dz = T:srcToDst(p[1], p[2])
				local sx, sz = T:dstToSrc(dx, dz)
				assert.is_true(math.abs(sx - p[1]) < 0.001)
				assert.is_true(math.abs(sz - p[2]) < 0.001)
			end
		end
	end)

	it("folds two mirrors into the half turn they are", function()
		local spec = MapTransform.canonical({ mirrorX = true, mirrorZ = true })
		assert.are.equal(180, spec.rot)
		assert.is_false(spec.mirrorX)
		assert.is_false(spec.mirrorZ)
		local both = MapTransform.new({ mirrorX = true, mirrorZ = true }, W, H, W, H)
		local half = MapTransform.new({ rot = 180 }, W, H, W, H)
		local ax, az = both:srcToDst(1000, 2000)
		local bx, bz = half:srcToDst(1000, 2000)
		assert.are.equal(bx, ax)
		assert.are.equal(bz, az)
	end)

	it("keeps screen-space flips honest on a turned map", function()
		-- mirror is applied BEFORE the rotation, so a horizontal flip of what
		-- the user sees is a mirror in Z once the map is on its side
		local upright = MapTransform.flipScreen({ rot = 0 }, "h")
		assert.is_true(upright.mirrorX)
		assert.is_false(upright.mirrorZ)
		local turned = MapTransform.flipScreen({ rot = 90 }, "h")
		assert.is_true(turned.mirrorZ)
		assert.is_false(turned.mirrorX)
		local twice = MapTransform.flipScreen(MapTransform.flipScreen({ rot = 90 }, "h"), "h")
		assert.is_false(twice.mirrorX)
		assert.is_false(twice.mirrorZ)
		assert.are.equal(90, twice.rot)
	end)
end)

describe("map transform orientations", function()
	it("turns headings with the map", function()
		-- engine heading: 0 = +z = south, 16384 = +x = east. Turning the map a
		-- quarter clockwise leaves a thing that faced south facing west.
		local T = MapTransform.new({ rot = 90 }, W, H, H, W)
		assert.are.equal(-16384, T:heading(0))
		assert.are.equal(0, T:heading(16384))
	end)

	it("mirrors headings by silhouette", function()
		local mx = MapTransform.new({ mirrorX = true }, W, H, W, H)
		assert.are.equal(-16384, mx:heading(16384)) -- east becomes west
		assert.are.equal(0, mx:heading(0)) -- south is on the mirror axis
		local mz = MapTransform.new({ mirrorZ = true }, W, H, W, H)
		assert.are.equal(-32768, mz:heading(0)) -- south becomes north
		assert.are.equal(24576, mz:heading(8192)) -- south-east becomes north-east
	end)

	it("leaves tilt alone on a turn and flips only roll on a mirror", function()
		local turn = MapTransform.new({ rot = 90 }, W, H, H, W)
		local pitch, roll = turn:tilt(0.2, 0.3)
		assert.are.equal(0.2, pitch)
		assert.are.equal(0.3, roll)
		local mirror = MapTransform.new({ mirrorZ = true }, W, H, W, H)
		pitch, roll = mirror:tilt(0.2, 0.3)
		assert.are.equal(0.2, pitch)
		assert.are.equal(-0.3, roll)
	end)
end)

describe("map transform fitting", function()
	it("stretches onto the new canvas", function()
		local T = MapTransform.new({ fit = "stretch" }, 4096, 4096, 8192, 4096)
		local x, z = T:srcToDst(2048, 2048)
		assert.are.equal(4096, x)
		assert.are.equal(2048, z)
		local sx, sz = T:sizeScale()
		assert.are.equal(2, sx)
		assert.are.equal(1, sz)
	end)

	it("places the map by its anchor at true scale", function()
		local centred = MapTransform.new({ fit = "keep" }, 4096, 4096, 8192, 8192)
		local x, z = centred:srcToDst(0, 0)
		assert.are.equal(2048, x)
		assert.are.equal(2048, z)
		local corner = MapTransform.new({ fit = "keep", anchorX = -1, anchorZ = 1 }, 4096, 4096, 8192, 8192)
		x, z = corner:srcToDst(0, 0)
		assert.are.equal(0, x)
		assert.are.equal(4096, z)
		local sx, sz = centred:sizeScale()
		assert.are.equal(1, sx)
		assert.are.equal(1, sz)
	end)

	it("reports what a crop leaves behind", function()
		local crop = MapTransform.new({ fit = "keep" }, 8192, 8192, 4096, 4096)
		local _, _, insideCorner = crop:srcToDst(100, 100)
		assert.is_false(insideCorner)
		local _, _, insideCentre = crop:srcToDst(4096, 4096)
		assert.is_true(insideCentre)
	end)

	it("knows when there is nothing to do", function()
		assert.is_true(MapTransform.new({}, W, H, W, H):isIdentity())
		assert.is_false(MapTransform.new({ rot = 180 }, W, H, W, H):isIdentity())
		assert.is_false(MapTransform.new({}, W, H, W, H + 1024):isIdentity())
	end)
end)

describe("map expansion plan", function()
	it("doubles along the growth axis and anchors the map away from it", function()
		local plan, dstW, dstH = MapTransform.expandPlan("right", "mirror", W, H)
		assert.are.equal(W * 2, dstW)
		assert.are.equal(H, dstH)
		assert.are.equal(2, #plan)
		assert.are.equal(-1, plan[1].anchorX) -- the map keeps the west side
		assert.are.equal(1, plan[2].anchorX) -- the copy takes the new east side
		assert.is_true(plan[2].mirrorX)
		assert.is_false(plan[2].mirrorZ)
	end)

	it("mirrors across the seam and flips along it, per axis", function()
		-- growing down: across the seam is a Z mirror, along it is an X one
		local plan = MapTransform.expandPlan("down", "mirror", W, H)
		assert.is_true(plan[2].mirrorZ)
		assert.is_false(plan[2].mirrorX)
		plan = MapTransform.expandPlan("down", "flip", W, H)
		assert.is_true(plan[2].mirrorX)
		assert.is_false(plan[2].mirrorZ)
		-- and both is a half turn, which canonical() says out loud
		plan = MapTransform.expandPlan("down", "both", W, H)
		local spec = MapTransform.canonical(plan[2])
		assert.are.equal(180, spec.rot)
		assert.is_false(spec.mirrorX)
		assert.is_false(spec.mirrorZ)
	end)

	it("leaves no seam: the mirrored copy meets the map exactly", function()
		local plan, dstW, dstH = MapTransform.expandPlan("right", "mirror", W, H)
		local a = MapTransform.new(plan[1], W, H, dstW, dstH)
		local b = MapTransform.new(plan[2], W, H, dstW, dstH)
		-- the map's east edge is where both halves meet
		local ax, az = a:srcToDst(W, 1234)
		local bx, bz = b:srcToDst(W, 1234)
		assert.are.equal(ax, bx)
		assert.are.equal(az, bz)
		assert.are.equal(W, ax)
		-- and the copy's far corner is the new east edge
		local fx = b:srcToDst(0, 0)
		assert.are.equal(dstW, fx)
	end)

	it("plans one placement when the new half stays empty", function()
		local plan, dstW, dstH = MapTransform.expandPlan("up", nil, W, H)
		assert.are.equal(1, #plan)
		assert.are.equal(W, dstW)
		assert.are.equal(H * 2, dstH)
		assert.are.equal(1, plan[1].anchorZ) -- the map keeps the south side
	end)
end)

-- The WORLD PATTERN FRAME: the affine a turned map hands the tileset shader so
-- its world-anchored placement patterns (the stagger mask, the fbm fields, the
-- anti-tile warp) turn with it instead of staying locked to the world axes. A
-- sign error here leaves a map's paint right and everything between it re-rolled,
-- which is exactly the bug it was written for.
describe("world pattern frame", function()
	local function apply(f, x, z)
		return f[1] * x + f[2] * z + f[5], f[3] * x + f[4] * z + f[6]
	end

	-- Six returns into a table literal: `{ T:affine() }` has unknown arity, so the
	-- analyzer knows only [1] and reads every other index as an undefined field.
	local function pack6(m00, m01, m10, m11, tx, tz)
		return { m00, m01, m10, m11, tx, tz }
	end

	local function frameOf(T)
		return pack6(T:composeFrame(nil))
	end

	it("reproduces dstToSrc exactly, for every turn and mirror", function()
		for _, rot in ipairs({ 0, 90, 180, 270 }) do
			for _, mir in ipairs({ { false, false }, { true, false }, { false, true } }) do
				local ow, oh = MapTransform.orientedSize(rot, W, H)
				local spec = { rot = rot, mirrorX = mir[1], mirrorZ = mir[2], fit = "keep" }
				local T = MapTransform.new(spec, W, H, ow, oh)
				local f = pack6(T:affine())
				for _, p in ipairs({ { 0, 0 }, { ow, oh }, { 731, 2049 }, { 3001, 17 } }) do
					local sx, sz = T:dstToSrc(p[1], p[2])
					local ax, az = apply(f, p[1], p[2])
					assert.are.equal(sx, ax)
					assert.are.equal(sz, az)
				end
			end
		end
	end)

	it("undoes the turn: a point of ground reads the pattern it was authored under", function()
		local T = MapTransform.new({ rot = 90, fit = "keep" }, W, H, H, W)
		local f = frameOf(T)
		for _, p in ipairs({ { 0, 0 }, { W, H }, { 100, 4000 }, { 2048, 2560 } }) do
			local dx, dz = T:srcToDst(p[1], p[2])
			local px, pz = apply(f, dx, dz)
			assert.are.equal(p[1], px)
			assert.are.equal(p[2], pz)
		end
	end)

	it("composes: a quarter turn twice is the half turn's frame", function()
		local a = MapTransform.new({ rot = 90, fit = "keep" }, W, H, H, W)
		local b = MapTransform.new({ rot = 90, fit = "keep" }, H, W, W, H)
		local twice = pack6(b:composeFrame(frameOf(a)))
		local half = pack6(MapTransform.new({ rot = 180, fit = "keep" }, W, H, W, H):affine())
		for i = 1, 6 do
			assert.are.equal(half[i], twice[i])
		end
	end)

	it("comes back to identity after four quarter turns, and says so", function()
		local f, w, h = nil, W, H
		for _ = 1, 4 do
			f = pack6(MapTransform.new({ rot = 90, fit = "keep" }, w, h, h, w):composeFrame(f))
			w, h = h, w
		end
		assert.is_true(MapTransform.isIdentityFrame(f[1], f[2], f[3], f[4], f[5], f[6]))
		assert.is_true(MapTransform.isIdentityFrame(nil))
		assert.is_false(MapTransform.isIdentityFrame(0, 1, -1, 0, 0, 0))
	end)

	it("carries a mirror, and a stretch scales the pattern with the map", function()
		local m = frameOf(MapTransform.new({ rot = 0, mirrorX = true, fit = "keep" }, W, H, W, H))
		assert.are.equal(-1, m[1] * m[4] - m[2] * m[3]) -- a reflection, not a turn
		assert.is_false(MapTransform.isIdentityFrame(m[1], m[2], m[3], m[4], m[5], m[6]))
		local s = frameOf(MapTransform.new({ rot = 0, fit = "stretch" }, W, H, W * 2, H * 2))
		assert.are.equal(0.5, s[1])
		assert.are.equal(0.5, s[4])
	end)

	it("leaves the kept half's patterns put when the map is doubled", function()
		local plan, dstW, dstH = MapTransform.expandPlan("right", "mirror", W, H)
		local f = frameOf(MapTransform.new(plan[1], W, H, dstW, dstH))
		assert.is_true(MapTransform.isIdentityFrame(f[1], f[2], f[3], f[4], f[5], f[6]))
	end)
end)

describe("mirroring one half", function()
	local SIZE = 8192
	local HALVES = { "w", "e", "n", "s", "nw", "ne", "sw", "se" }
	-- a place well inside each half
	local INSIDE = {
		w = { 1000, 3000 },
		e = { 7000, 3000 },
		n = { 3000, 1000 },
		s = { 3000, 7000 },
		nw = { 1000, 3000 },
		ne = { 7000, 3000 },
		sw = { 1000, 5000 },
		se = { 7000, 5000 },
	}

	local function placements(half, copy)
		local plan = assert(MapTransform.mirrorPlan(half, copy, SIZE, SIZE))
		return MapTransform.new(plan[1], SIZE, SIZE, SIZE, SIZE), MapTransform.new(plan[2], SIZE, SIZE, SIZE, SIZE)
	end

	-- across the seam, written out per half
	local MIRRORED = {
		w = function(x, z)
			return SIZE - x, z
		end,
		n = function(x, z)
			return x, SIZE - z
		end,
		nw = function(x, z)
			return SIZE - z, SIZE - x
		end,
		ne = function(x, z)
			return z, x
		end,
	}
	MIRRORED.e, MIRRORED.s, MIRRORED.se, MIRRORED.sw = MIRRORED.w, MIRRORED.n, MIRRORED.nw, MIRRORED.ne

	it("reflects every half across its seam", function()
		for _, half in ipairs(HALVES) do
			local own, copy = placements(half, "mirror")
			local x, z = INSIDE[half][1], INSIDE[half][2]
			local ownX, ownZ, ownInside = own:srcToDst(x, z)
			assert.are.same({ x, z, true }, { ownX, ownZ, ownInside }, half)
			local copyX, copyZ, copyInside = copy:srcToDst(x, z)
			local wantedX, wantedZ = MIRRORED[half](x, z)
			assert.are.same({ wantedX, wantedZ, true }, { copyX, copyZ, copyInside }, half)
		end
	end)

	it("turns every half round the middle of the map", function()
		for _, half in ipairs(HALVES) do
			local _, copy = placements(half, "turn")
			local x, z = INSIDE[half][1], INSIDE[half][2]
			assert.are.same({ SIZE - x, SIZE - z, true }, { copy:srcToDst(x, z) }, half)
		end
	end)

	it("takes nothing from the replaced half", function()
		for _, half in ipairs(HALVES) do
			for _, kind in ipairs({ "mirror", "turn" }) do
				local own, copy = placements(half, kind)
				local x, z = SIZE - INSIDE[half][1], SIZE - INSIDE[half][2]
				local _, _, ownInside = own:srcToDst(x, z)
				local _, _, copyInside = copy:srcToDst(x, z)
				assert.is_false(ownInside or copyInside, half)
			end
		end
	end)

	it("covers every place of the new map, those on the seam from both sides", function()
		for _, half in ipairs(HALVES) do
			for _, kind in ipairs({ "mirror", "turn" }) do
				local own, copy = placements(half, kind)
				for x = 0, SIZE, 512 do
					for z = 0, SIZE, 512 do
						local _, _, fromOwn = own:dstToSrc(x, z)
						local _, _, fromCopy = copy:dstToSrc(x, z)
						assert.is_true(fromOwn or fromCopy, half)
						assert.are.equal(own:seamDistance(x, z) == 0, fromOwn and fromCopy, half)
					end
				end
			end
		end
	end)

	it("needs a square map for a seam from corner to corner", function()
		assert.is_nil(MapTransform.mirrorPlan("nw", "mirror", W, H))
		assert.is_nil(MapTransform.mirrorPlan("se", "turn", W, H))
		assert.is_not_nil(MapTransform.mirrorPlan("w", "mirror", W, H))
		assert.is_nil(MapTransform.mirrorPlan("middle", "mirror", SIZE, SIZE))
	end)

	it("knows the sides of the seam, with room for saved positions that lost their fraction", function()
		for _, half in ipairs(HALVES) do
			local own = placements(half, "turn")
			local x0, z0, x1, z1 = MapTransform.lineInReplaced(half, 0, SIZE, SIZE)
			local x, z = math.floor(x0 * 0.3 + x1 * 0.7), math.floor(z0 * 0.3 + z1 * 0.7)
			assert.are.equal(0, own:seamSide(x, z), half)
			assert.are.equal(1, own:seamSide(INSIDE[half][1], INSIDE[half][2]), half)
			assert.are.equal(-1, own:seamSide(SIZE - INSIDE[half][1], SIZE - INSIDE[half][2]), half)
		end
	end)

	it("is no identity although the half keeps its place", function()
		local own = placements("w", "mirror")
		assert.is_false(own:isIdentity())
	end)

	it("cuts an area at the seam", function()
		local own = placements("w", "mirror")
		local corners = { { x = 3000, z = 0 }, { x = 5000, z = 0 }, { x = 5000, z = 400 }, { x = 3000, z = 400 } }
		assert.are.same(
			{ { x = 3000, z = 0 }, { x = 4096, z = 0 }, { x = 4096, z = 400 }, { x = 3000, z = 400 } },
			own:clip(corners)
		)
		assert.are.equal(0, #own:clip({ { x = 5000, z = 0 }, { x = 6000, z = 0 }, { x = 6000, z = 400 } }))
		local whole = MapTransform.new({}, SIZE, SIZE, SIZE, SIZE)
		assert.are.same(corners, whole:clip(corners))
	end)

	it("lets the ground of a half turn meet at the seam", function()
		local function heightAt(x, z)
			return 0.02 * x + 0.05 * z
		end
		for _, half in ipairs(HALVES) do
			local own, copy = placements(half, "turn")
			local x0, z0, x1, z1 = MapTransform.lineInReplaced(half, 0, SIZE, SIZE)
			local x, z = x0 + (x1 - x0) * 0.25, z0 + (z1 - z0) * 0.25
			local otherX, otherZ = copy:dstToSrc(x, z)
			local here = heightAt(x, z) + own:seamCorrection(x, z, heightAt)
			local there = heightAt(otherX, otherZ) + copy:seamCorrection(otherX, otherZ, heightAt)
			assert.is_true(math.abs(here - there) < 0.01, half)
			assert.is_true(math.abs(heightAt(x, z) - heightAt(otherX, otherZ)) > 50, half)
		end
	end)

	it("leaves the ground alone away from the seam, and wherever it already fits", function()
		local own = placements("w", "turn")
		local function slope(_, z)
			return z
		end
		assert.are.equal(0, own:seamCorrection(4096 - 512, 1000, slope))
		assert.are_not.equal(0, own:seamCorrection(4096 - 256, 1000, slope))
		assert.are.equal(
			0,
			own:seamCorrection(4096, 1000, function()
				return 70
			end)
		)
		local mirrored = placements("w", "mirror")
		assert.are.equal(0, mirrored:seamCorrection(4096, 1000, slope))
	end)

	it("draws its lines on the half that is replaced", function()
		assert.are.same({ 5096, 6144, 5096, 0 }, { MapTransform.lineInReplaced("w", 1000, 8192, 6144) })
		for _, half in ipairs(HALVES) do
			local own = placements(half, "mirror")
			for _, distance in ipairs({ 0, 1000, 3000 }) do
				local x0, z0, x1, z1 = MapTransform.lineInReplaced(half, distance, SIZE, SIZE)
				assert.is_true(math.abs(own:seamDistance(x0, z0) + distance) < 0.01, half)
				assert.is_true(math.abs(own:seamDistance(x1, z1) + distance) < 0.01, half)
				assert.is_true(math.min(x0, z0, x1, z1) > -0.01 and math.max(x0, z0, x1, z1) < SIZE + 0.01, half)
			end
		end
		assert.is_nil(MapTransform.lineInReplaced("w", 5000, SIZE, SIZE))
		assert.is_nil(MapTransform.lineInReplaced("nw", 6000, SIZE, SIZE))
	end)
end)
