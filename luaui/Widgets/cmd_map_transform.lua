function widget:GetInfo()
	return {
		name = "Map Transform",
		desc = "Rotates, mirrors and resizes the whole map, carrying every authored layer across and reloading onto the new canvas",
		author = "PtaQ",
		date = "2026",
		license = "GNU GPL, v2 or later",
		layer = 1000001, -- after Map Project: it drives that widget's save/open
		enabled = false,
	}
end

-- Horizontal map manipulation for the Terraformer (SCENE > Dimensions).
--
-- The engine fixes map size and orientation at load (heightmap, metal map,
-- texture squares, minimap), so a turn or resize goes through the project format:
--   1. save the live session into a staging project (_transform/source)
--   2. rewrite every section onto the new canvas (_transform/staged)
--   3. hand the staged project to Map Project, which restarts into a blank map of
--      the new size and replays it
-- The user's project is never touched: it stays the Save target, so FILE > Save
-- commits the transform and closing without saving discards it.
--
-- Section by section:
--   heightmap   not rewritten: the importer resamples it anyway, so the transform
--               rides in the pointer file and is applied while rows stream.
--   masks       splat / surface / surface_v4 / diffuse squares: a GL blit, so a
--               turn is a corner permutation and a resize one bilinear pass.
--   grass       distribution TGA rebuilt in Lua (the loader demands an exact
--               mapSize/patchResolution grid).
--   tables      metal, features, units, decals, lights, labels, start positions,
--               boxes, weather: through the shared math, off-canvas records dropped.
--   environment sun azimuth turns with the map.
--   tileset     knobs copied, plus the world pattern frame composed.
--   the rest    DNTS assets, decal captures: copied verbatim.
--
-- EXPAND uses two placements of the one source: the map keeps its scale on the
-- side it grew from and the new half is empty or a copy. Every layer is replayed
-- once per placement.
--
-- MIRROR also uses two, on a canvas of the same size: one half of the map and its
-- copy on the other side. The open canvas already has the right size, so Map Project
-- replays the staged project onto it without a restart.

local Spring = Spring
local VFS = VFS
local gl = gl
local GL = GL
local BAR = BAR
local Echo = Spring.Echo

-- GL through chunk locals, like the painters: one lookup per call instead of
-- two, and the CI analyzer stops reading the engine stubs' arity.
local glCreateTexture = gl.CreateTexture
local glDeleteTexture = gl.DeleteTexture
local glRenderToTexture = gl.RenderToTexture
local glTexture = gl.Texture
local glTextureInfo = gl.TextureInfo
local glSaveImage = gl.SaveImage
local glBeginEnd = gl.BeginEnd
local glVertex = gl.Vertex
local glTexCoord = gl.TexCoord
local glClear = gl.Clear
local glBlending = gl.Blending
local glCulling = gl.Culling

local MapTransform = VFS.Include("luaui/Include/map_transform.lua")
local PolygonLib = require("common/lib_polygon")
local Spline = require("common/lib_spline")

local PROJECTS_DIR = "MapProjects/"
-- Both live under one folder so a single delete cleans up, and the folder is
-- skipped by the project browser's walk (see cmd_map_project.lua walkProjects).
local TRANSFORM_DIR = "_transform"
local SOURCE_SLUG = TRANSFORM_DIR .. "/source"
local STAGED_SLUG = TRANSFORM_DIR .. "/staged"
local START_FILE = "startpos.lua"
local BOX_FILE = "startboxes.lua"
local ELMOS_PER_UNIT = 512
local MERGE_DISTANCE = 16 -- elmos; what stands closer than this to its own copy is kept once, between the two
local SEAM_REACH = MERGE_DISTANCE / 2 -- elmos from the seam within which a start or a box counts as on it
local OPPONENT_DISTANCE = 1024 -- elmos; no two teams start closer together than this
local DIFFUSE_SQUARE_DEFAULT = 1024

-- Map units the blank-map generator accepts (must be even; see the New Map
-- dialog, which enforces the same range).
local MIN_UNITS = 4
local MAX_UNITS = 32

---@class MapTransformJob
---@field specs MapTransformSpec[]
---@field label string
---@field fillHeight number?
---@field dstW number
---@field dstH number
---@field originSlug string?
---@field here boolean? Goes onto the open canvas instead of restarting onto a new one.
---@field step integer
---@field cursor table per-step state, cleared between steps
---@field srcDir string?
---@field dstDir string?
---@field manifest table?
---@field sections table?
---@field placements MapTransform[]?
---@field T MapTransform? the first placement
---@field tables string[]?
---@field images table[]?
---@field copies string[]?
---@field diffuseSquare number?
---@field diffuseHave table<string, string>?
---@field diffusePx number?
---@field diffuseWritten integer?
---@field dropGrass boolean?
---@field editsBefore number The project's edit count when the capture began.
---@field holdsProject boolean? No save or open can come in between.

--- `|any`: nil while idle, but every step runs only while it exists.
---@type MapTransformJob|any
local job = nil -- nil while idle; every step runs only while it exists
local lastFailure = nil ---@type string?

local function echoT(msg)
	Echo("[Map Transform] " .. msg)
end

----------------------------------------------------------------
-- Small file helpers (raw io: the staging copy is written and read back
-- inside one session, where the VFS view of new files is unreliable)
----------------------------------------------------------------

local function readFileBytes(path)
	local f = io.open(path, "rb")
	if not f then
		return nil
	end
	local data = f:read("*a")
	f:close()
	return data
end

local function writeFileBytes(path, data)
	local f = io.open(path, "wb")
	if not f then
		return false
	end
	local isWritten = f:write(data)
	return f:close() and isWritten and true or false
end

local function copyFile(src, dst)
	local data = readFileBytes(src)
	if not data then
		return false
	end
	return writeFileBytes(dst, data)
end

local function fileExists(path)
	local f = io.open(path, "rb")
	if not f then
		return false
	end
	f:close()
	return true
end

-- Empty a staging folder without caring whether it holds a readable project:
-- a half-written run leaves files that no manifest lists, and a stale diffuse
-- square would be picked up by the loader's glob as if this run had made it.
local function wipeDir(dir)
	for _, p in ipairs(VFS.DirList(dir, "*", VFS.RAW, true) or {}) do
		os.remove(p)
	end
end

local function readLuaFile(path)
	local raw = readFileBytes(path)
	if not raw or raw == "" then
		return nil, "empty"
	end
	raw = raw:gsub("^\239\187\191", "") -- a BOM would kill the 5.1 lexer
	local chunk = loadstring(raw)
	if not chunk then
		return nil, "parse failed"
	end
	local ok, t = pcall(chunk)
	if not ok or type(t) ~= "table" then
		return nil, "not a table"
	end
	return t
end

----------------------------------------------------------------
-- Generic Lua table serialization
--
-- Every section file is a plain `return <table>`, so it can be walked without
-- knowing its format. The staging copy is thrown away after the load and the next
-- FILE > Save uses each tool's own writer, so only parseability matters here, not
-- the byte-stable output the real project files keep for git.
----------------------------------------------------------------

local function fmtNumber(v)
	if v ~= v or v == math.huge or v == -math.huge then
		return "0"
	end
	if v == math.floor(v) and math.abs(v) < 1e15 then
		return string.format("%d", v)
	end
	return string.format("%.4f", v)
end

-- One recursive function rather than a mutually recursive pair: a forward
-- declaration would read as possibly-nil at every call site.
local function serializeValue(v, indent, out)
	local tv = type(v)
	if tv == "string" then
		out[#out + 1] = string.format("%q", v)
		return
	elseif tv == "number" then
		out[#out + 1] = fmtNumber(v)
		return
	elseif tv == "boolean" then
		out[#out + 1] = v and "true" or "false"
		return
	elseif tv ~= "table" then
		out[#out + 1] = "nil"
		return
	end
	local pad = string.rep("\t", indent)
	out[#out + 1] = "{\n"
	local n = 0
	for i, item in ipairs(v) do
		out[#out + 1] = pad .. "\t"
		serializeValue(item, indent + 1, out)
		out[#out + 1] = ",\n"
		n = i
	end
	local keys = {}
	for k in pairs(v) do
		if not (type(k) == "number" and k >= 1 and k <= n and k == math.floor(k)) then
			keys[#keys + 1] = k
		end
	end
	table.sort(keys, function(a, b)
		return tostring(a) < tostring(b)
	end)
	for _, k in ipairs(keys) do
		if type(k) == "string" then
			out[#out + 1] = pad .. "\t" .. k .. " = "
		else
			out[#out + 1] = pad .. "\t[" .. fmtNumber(k) .. "] = "
		end
		serializeValue(v[k], indent + 1, out)
		out[#out + 1] = ",\n"
	end
	out[#out + 1] = pad .. "}"
end

local function writeLuaFile(path, t)
	local out = { "return " }
	serializeValue(t, 0, out)
	out[#out + 1] = "\n"
	return writeFileBytes(path, table.concat(out))
end

----------------------------------------------------------------
-- Section rewrite rules
--
-- Each rule names only the fields that carry map-space meaning; everything else
-- is copied through untouched, so a format that grows a field keeps it.
--   list     key holding the array of records (nil = the file IS the array)
--   sub      records hold a nested array under this key (start box anchors)
--   pos      {x,z} world-elmo field pairs
--   grid     {x,z} field pairs in grid squares, with the square size
--   heading  engine heading fields (-32768..32767)
--   rad/deg  angle-about-Y fields in radians / degrees
--   size     {x,z} extent field pairs, scaled with the map
--   radius   isotropic extent fields (scaled by the smaller axis: a circle
--            cannot follow a non-uniform stretch, so keep it inside)
--   tilt     record carries pitch/roll
--   drop     records outside the new canvas are removed
--   reverse  a mirror flips polygon winding, so the anchor order is reversed
--   team     ally-team field, renumbered per copy when a map is duplicated
--   height   absolute height field, which follows the ground a mirror evens out
--   owned    units: the copy of a mirrored half goes to the opponent (0 and 1, 2 and 3, ...)
--   notes    a mirror leaves the file as it is
----------------------------------------------------------------

---@type table<string, table>
local FILE_RULES = {
	["metal.lua"] = {
		list = "spots",
		pos = { { "x", "z" } },
		grid = { { "mx", "mz" } },
		gridSize = "metal",
		drop = true,
	},
	["features.lua"] = {
		list = "objectlist",
		pos = { { "x", "z" } },
		heading = { "rot" },
		tilt = true,
		height = "y",
		drop = true,
	},
	["units.lua"] = {
		list = "units",
		pos = { { "x", "z" } },
		heading = { "rot" },
		owned = true,
		drop = true,
	},
	["decals.lua"] = {
		pos = { { "x", "z" } },
		rad = { "rot" },
		size = { { "sx", "sz" } },
		drop = true,
	},
	["lights.lua"] = {
		list = "lights",
		pos3 = { "pos" },
		deg = { "yaw" },
		radius = { "radius", "beamLength" },
		drop = true,
	},
	["labels.lua"] = {
		list = "labels",
		pos = { { "x", "z" } },
		notes = true,
		drop = true,
	},
	[START_FILE] = {
		pos = { { "x", "z" } },
		team = "allyTeam",
		drop = true,
	},
	[BOX_FILE] = {
		sub = "anchors",
		pos = { { "x", "z" } },
		team = "allyTeam",
		reverse = true,
	},
	["weather.lua"] = {
		list = "spawners",
		pos = { { "x", "z" } },
		deg = { "angleDeg" },
		radius = { "radius" },
		drop = true,
	},
}

-- Transform one record in place. Returns false when it fell off the new canvas.
local function transformRecord(rec, rule, T, gridSquare)
	---@type boolean
	local kept = true
	for _, pair in ipairs(rule.pos or {}) do
		local x, z = tonumber(rec[pair[1]]), tonumber(rec[pair[2]])
		if x and z then
			local dx, dz, inside = T:srcToDst(x, z)
			rec[pair[1]], rec[pair[2]] = dx, dz
			if rule.drop and not inside then
				kept = false
			end
		end
	end
	for _, key in ipairs(rule.pos3 or {}) do
		local p = rec[key]
		if type(p) == "table" and tonumber(p[1]) and tonumber(p[3]) then
			local dx, dz, inside = T:srcToDst(p[1], p[3])
			p[1], p[3] = dx, dz
			if rule.drop and not inside then
				kept = false
			end
		end
	end
	for _, pair in ipairs(rule.grid or {}) do
		local gx, gz = tonumber(rec[pair[1]]), tonumber(rec[pair[2]])
		if gx and gz and gridSquare and gridSquare > 0 then
			-- Square centre through the transform, then back to a square index:
			-- corners land on a boundary and round unpredictably.
			local dx, dz, inside = T:srcToDst((gx + 0.5) * gridSquare, (gz + 0.5) * gridSquare)
			rec[pair[1]] = math.floor(dx / gridSquare)
			rec[pair[2]] = math.floor(dz / gridSquare)
			if rule.drop and not inside then
				kept = false
			end
		end
	end
	for _, key in ipairs(rule.heading or {}) do
		if tonumber(rec[key]) then
			rec[key] = T:heading(rec[key])
		end
	end
	for _, key in ipairs(rule.rad or {}) do
		if tonumber(rec[key]) then
			rec[key] = T:angleRad(rec[key])
		end
	end
	for _, key in ipairs(rule.deg or {}) do
		if tonumber(rec[key]) then
			rec[key] = T:angleDeg(rec[key])
		end
	end
	local sx, sz = T:sizeScale()
	for _, pair in ipairs(rule.size or {}) do
		if tonumber(rec[pair[1]]) then
			rec[pair[1]] = rec[pair[1]] * sx
		end
		if tonumber(rec[pair[2]]) then
			rec[pair[2]] = rec[pair[2]] * sz
		end
	end
	local iso = math.min(sx, sz)
	for _, key in ipairs(rule.radius or {}) do
		if tonumber(rec[key]) then
			rec[key] = rec[key] * iso
		end
	end
	if rule.tilt then
		local p, r = T:tilt(rec.pitch, rec.roll)
		if rec.pitch then
			rec.pitch = p
		end
		if rec.roll then
			rec.roll = r
		end
	end
	return kept
end

-- Highest value a field holds across the records, for the team renumbering
-- below (-1 when the field is absent, so the first copy starts at 0).
local function maxField(list, key)
	---@type number
	local top = -1
	for _, rec in ipairs(list) do
		local v = type(rec) == "table" and tonumber(rec[key]) or nil
		if v and v > top then
			top = v
		end
	end
	return top
end

-- Move the nested array of a record (start box anchors) with the map.
local function transformAnchors(rec, rule, T, gridSquare)
	local anchors = rec[rule.sub]
	for _, a in ipairs(anchors) do
		transformRecord(a, rule, T, gridSquare)
	end
	if rule.reverse and (T.mirrorX or T.mirrorZ) then
		local rev = {}
		for i = #anchors, 1, -1 do
			rev[#rev + 1] = anchors[i]
		end
		rec[rule.sub] = rev
	end
end

-- The table of a record that holds its position, and the keys in it.
local function positionFields(rec, rule)
	if rule.pos3 then
		return rec[rule.pos3[1]], 1, 3
	end
	return rec, rule.pos[1][1], rule.pos[1][2]
end

-- Where a record stands.
---@return number? x, number? z
local function recordPosition(rec, rule)
	local holder, keyX, keyZ = positionFields(rec, rule)
	if type(holder) ~= "table" then
		return nil
	end
	return tonumber(holder[keyX]), tonumber(holder[keyZ])
end

-- Whether something would stand in its own copy: it then stands once, in the middle, for both sides alike.
---@return boolean meets, number middleX, number middleZ
local function meetsCopy(x, z, copy)
	local copyX, copyZ = copy:srcToDst(x, z)
	local meets = math.distance2dSquared(x, z, copyX, copyZ) < MERGE_DISTANCE * MERGE_DISTANCE
	return meets, (x + copyX) / 2, (z + copyZ) / 2
end

-- Of the things on a half turn's seam, the one at its other end that stands where this one gets its copy.
---@param place { x: number, z: number }
---@param others { x: number, z: number }[]
---@param reach number Elmos it may stand away from there.
---@param settled table<table, boolean> Things that have their copy already.
---@return table? opposite, number distanceSquared
local function findOpposite(place, others, copy, reach, settled)
	local copyX, copyZ = copy:srcToDst(place.x, place.z)
	local opposite, least = nil, reach * reach
	for _, other in ipairs(others) do
		local distance = math.distance2dSquared(other.x, other.z, copyX, copyZ)
		local isAcross = distance < math.distance2dSquared(other.x, other.z, place.x, place.z)
		if isAcross and distance < least and not settled[other] then
			opposite, least = other, distance
		end
	end
	return opposite, least
end

-- The two ends of a half turn's seam are each other's copies: of two records at one place the first makes both.
---@return table<table, boolean> twins The second ones, which give way.
local function findSeamTwins(list, rule, own, copy)
	local twins, onSeam, settled = {}, {}, {}
	if not own.evenSeam then
		return twins
	end
	for _, rec in ipairs(list) do
		local x, z = recordPosition(rec, rule)
		if x and z and own:seamSide(x, z) == 0 and not meetsCopy(x, z, copy) then
			onSeam[#onSeam + 1] = { rec = rec, x = x, z = z }
		end
	end
	for _, first in ipairs(onSeam) do
		local second = not settled[first] and findOpposite(first, onSeam, copy, MERGE_DISTANCE, settled)
		if second then
			settled[first], settled[second] = true, true
			twins[second.rec] = true
		end
	end
	return twins
end

-- Keeps the height of a record above the ground when a mirror moves the record or evens out the ground.
local function followGround(rec, rule, T, oldX, oldZ)
	local height = tonumber(rec[rule.height])
	local x, z = recordPosition(rec, rule)
	if height and x and z then
		local ground = Spring.GetGroundHeight
		rec[rule.height] = height - ground(oldX, oldZ) + ground(x, z) + T:seamCorrection(x, z, ground)
	end
end

local function getRival(team)
	return team % 2 == 0 and team + 1 or team - 1
end

-- A mission team is a number of its own: it has a rival also where this game has Gaia.
local function handToRival(unit)
	local gaia = Spring.GetGaiaTeamID()
	local rival = getRival(unit.team)
	if unit.team ~= gaia and rival ~= gaia then
		unit.team = rival
	end
	unit.mission = unit.mission and getRival(unit.mission)
end

-- The records of a half with their copies. What stands on the seam of a mirror image is there once.
---@return table[] records, integer dropped
local function mirrorRecords(list, rule, own, copy, gridSquare)
	local kept, copies = {}, {}
	local twins = findSeamTwins(list, rule, own, copy)
	for _, rec in ipairs(list) do
		local x, z = recordPosition(rec, rule)
		if x and z and own:seamSide(x, z) >= 0 and not twins[rec] then
			local work = table.copy(rec)
			kept[#kept + 1] = work
			local isShared, middleX, middleZ = meetsCopy(x, z, copy)
			if isShared then
				local holder, keyX, keyZ = positionFields(work, rule)
				holder[keyX], holder[keyZ] = middleX, middleZ
			end
			if rule.height then
				followGround(work, rule, own, x, z)
			end
			if not isShared then
				local twin = table.copy(work)
				transformRecord(twin, rule, copy, gridSquare)
				if rule.owned then
					handToRival(twin)
				end
				copies[#copies + 1] = twin
			elseif rule.owned then
				-- a unit both sides share belongs to neither
				work.team, work.mission = Spring.GetGaiaTeamID(), nil
			end
		end
	end
	local dropped = #list - #kept
	for _, twin in ipairs(copies) do
		kept[#kept + 1] = twin
	end
	return kept, dropped
end

----------------------------------------------------------------
-- Start positions and boxes of a mirrored map: one decision per ally team for both files.
-- A team with its box or a start on the seam is there for both sides, other teams get an opponent.
----------------------------------------------------------------

---@class MapTransformTeam
---@field starts table[]
---@field box table?
---@field seamStarts table[]
---@field onSeam { x: number, z: number }[] The starts and the middle of the box, as far as they are on the seam.
---@field rival MapTransformTeam? Who gets the copies; the team itself when both sides share it.

---@return MapTransformTeam
local function newTeam()
	return { starts = {}, seamStarts = {}, onSeam = {} }
end

-- What a box covers: a curve can reach further than its corners.
---@return SplineXY[]
local function getOutline(box)
	local ring = {}
	for index, corner in ipairs(box.anchors) do
		ring[index] = { corner.x, corner.z, corner.strength }
	end
	return Spline.TessellateRing(ring)
end

local function getMiddle(box)
	local sumX, sumZ = 0, 0
	for _, corner in ipairs(box.anchors) do
		sumX, sumZ = sumX + corner.x, sumZ + corner.z
	end
	return sumX / #box.anchors, sumZ / #box.anchors
end

local function hasStartIn(starts, box)
	local outline = getOutline(box)
	for _, start in ipairs(starts) do
		if PolygonLib.PointInPolygon(start.x, start.z, outline) then
			return true
		end
	end
	return false
end

-- A box beside the seam goes no further than there.
local function endAtSeam(box, own)
	local outline, reachesOver = {}, false
	for index, point in ipairs(getOutline(box)) do
		outline[index] = { x = point[1], z = point[2] }
		reachesOver = reachesOver or own:seamSide(point[1], point[2]) < 0
	end
	local corners = reachesOver and own:clip(outline) or {}
	if #corners >= 3 then
		box.anchors, box.kind = corners, "polygon"
	end
end

local function copyBox(box, copy)
	local twin = table.copy(box)
	transformAnchors(twin, FILE_RULES[BOX_FILE], copy)
	return twin
end

-- Whether a box covers the same ground as its copy.
local function coversCopy(box, copy)
	local outline = getOutline(box)
	for _, point in ipairs(outline) do
		local x, z = copy:srcToDst(point[1], point[2])
		local isCovered = false
		for _, other in ipairs(outline) do
			isCovered = isCovered or math.distance2dSquared(x, z, other[1], other[2]) < MERGE_DISTANCE * MERGE_DISTANCE
		end
		if not isCovered then
			return false
		end
	end
	return true
end

local function isSamePlace(corner, other)
	return other ~= nil and math.distance2dSquared(corner.x, corner.z, other.x, other.z) < 1
end

-- Gives a box that both sides share the same shape on either side: its kept part, joined with the copy of that.
local function evenOut(box, own, copy)
	if coversCopy(box, copy) then
		return
	end
	endAtSeam(box, own)
	local corners = box.anchors
	local joint, nearest = 1, math.huge -- the edge at the seam, by its first corner
	for index, corner in ipairs(corners) do
		local nextCorner = corners[index % #corners + 1]
		local distance = own:seamDistance(corner.x, corner.z) + own:seamDistance(nextCorner.x, nextCorner.z)
		if distance < nearest then
			joint, nearest = index, distance
		end
	end
	local part = {}
	for step = 1, #corners do
		part[step] = corners[(joint + step - 1) % #corners + 1]
	end
	box.anchors = part
	local joined = {}
	for _, half in ipairs({ box, copyBox(box, copy) }) do
		for _, corner in ipairs(half.anchors) do
			if not (isSamePlace(corner, joined[#joined]) or isSamePlace(corner, joined[1])) then
				joined[#joined + 1] = corner
			end
		end
	end
	box.anchors, box.kind = joined, "polygon"
end

-- The teams of the kept half, by their numbers. The start position tool numbers the boxes by their order.
---@return MapTransformTeam[] teams
local function collectTeams(starts, boxes, own)
	local byNumber, numbers = {}, {}
	local allStarts = {} -- by team, with those of the other half
	local function getTeam(number)
		if not byNumber[number] then
			byNumber[number] = newTeam()
			numbers[#numbers + 1] = number
		end
		return byNumber[number]
	end
	for index, start in ipairs(starts) do
		local number = tonumber(start.allyTeam) or index
		allStarts[number] = allStarts[number] or {}
		table.insert(allStarts[number], start)
		if own:seamDistance(start.x, start.z) > -SEAM_REACH then
			table.insert(getTeam(number).starts, start)
		end
	end
	for number, box in ipairs(boxes) do
		local team = byNumber[number]
		if own:seamDistance(getMiddle(box)) > -SEAM_REACH or (team and hasStartIn(team.starts, box)) then
			getTeam(number).box = box
		end
	end
	table.sort(numbers)
	-- boxes can be drawn in another order than the starts: one that its team does not use goes to who starts in it
	for _, number in ipairs(numbers) do
		local owner = byNumber[number]
		local isUsed = not owner.box or #owner.starts > 0 or hasStartIn(allStarts[number] or {}, owner.box)
		for _, other in ipairs(isUsed and {} or numbers) do
			local team = byNumber[other]
			if owner.box and not team.box and hasStartIn(team.starts, owner.box) then
				team.box, owner.box = owner.box, nil
			end
		end
	end
	local teams = {}
	for _, number in ipairs(numbers) do
		local team = byNumber[number]
		if team.box or #team.starts > 0 then
			teams[#teams + 1] = team
			table.sort(team.starts, function(a, b)
				return (a.teamSlot or 1) < (b.teamSlot or 1)
			end)
		end
	end
	return teams
end

-- Finds who gets the copies of the teams on the seam.
---@param teams MapTransformTeam[]
local function findRivals(teams, own, copy)
	for _, team in ipairs(teams) do
		local function noteSeam(place)
			local isOnSeam = math.abs(own:seamDistance(place.x, place.z)) < SEAM_REACH
			if isOnSeam then
				team.onSeam[#team.onSeam + 1] = place
				team.rival = meetsCopy(place.x, place.z, copy) and team or team.rival
			end
			return isOnSeam
		end
		for _, start in ipairs(team.starts) do
			if noteSeam(start) then
				team.seamStarts[#team.seamStarts + 1] = start
			end
		end
		if team.box then
			local x, z = getMiddle(team.box)
			noteSeam({ x = x, z = z })
		end
	end
	for index, team in ipairs(teams) do
		local rival, least = nil, math.huge
		for _, place in ipairs(team.rival and {} or team.onSeam) do
			for later = index, #teams do
				local other = teams[later]
				local opposite, distance = findOpposite(place, other.onSeam, copy, OPPONENT_DISTANCE, {})
				if opposite and distance < least and not other.rival then
					rival, least = other, distance
				end
			end
		end
		if rival then
			team.rival, rival.rival = rival, team
		end
	end
end

local function copyStart(start, copy)
	local twin = table.copy(start)
	transformRecord(twin, FILE_RULES[START_FILE], copy)
	return twin
end

-- Gives a team the copies of its rival's starts, and the rival the copies of all that.
---@param team MapTransformTeam
---@param rival MapTransformTeam The team itself when both sides share it.
local function mirrorStarts(team, rival, copy)
	local starts, settled, isGone = {}, {}, {}
	for _, start in ipairs(team.starts) do
		if not isGone[start] then
			starts[#starts + 1] = start
			settled[start] = true
			-- of two starts at the ends of a half turn's seam, the one of the lower team makes both
			local isAtEnd = table.contains(team.seamStarts, start) and not meetsCopy(start.x, start.z, copy)
			local opposite = isAtEnd and findOpposite(start, rival.seamStarts, copy, OPPONENT_DISTANCE, settled)
			if opposite then
				settled[opposite], isGone[opposite] = true, true
			end
		end
	end
	-- those on the seam first: a repeated mirror finds them there already
	for _, list in ipairs({ rival.seamStarts, rival.starts }) do
		for _, start in ipairs(list) do
			local isShared, middleX, middleZ = meetsCopy(start.x, start.z, copy)
			if isShared then
				start.x, start.z = middleX, middleZ
			elseif not isGone[start] then
				starts[#starts + 1] = copyStart(start, copy)
				isGone[start] = true
			end
		end
	end
	team.starts = starts
	if rival ~= team then
		rival.starts = {}
		for index, start in ipairs(starts) do
			rival.starts[index] = copyStart(start, copy)
		end
	end
end

-- The same for the boxes, where the box of a team replaces that of its rival.
local function mirrorBoxes(team, rival, own, copy)
	if team.box and rival == team then
		evenOut(team.box, own, copy)
	elseif team.box then
		if #team.onSeam == 0 then
			endAtSeam(team.box, own)
		end
		rival.box = copyBox(team.box, copy)
	elseif rival.box then
		team.box = copyBox(rival.box, copy)
	end
end

-- The starts and boxes of the kept half with their copies, with the same team numbers in both.
---@return table[] starts, table[] boxes
local function mirrorTeams(starts, boxes, own, copy)
	local teams = collectTeams(starts, boxes, own)
	findRivals(teams, own, copy)
	local mirrored, rivals, isRival = {}, {}, {}
	for _, team in ipairs(teams) do
		if not isRival[team] then
			local rival = team.rival or newTeam()
			mirrorStarts(team, rival, copy)
			mirrorBoxes(team, rival, own, copy)
			mirrored[#mirrored + 1] = team
			if rival ~= team then
				rivals[#rivals + 1] = rival
				isRival[rival] = true
			end
		end
	end
	table.append(mirrored, rivals)
	-- the number of a box is its place in the file, so teams without one come last
	local outStarts, outBoxes, number = {}, {}, 0
	for _, hasBox in ipairs({ true, false }) do
		for _, team in ipairs(mirrored) do
			if (team.box ~= nil) == hasBox then
				number = number + 1
				for slot, start in ipairs(team.starts) do
					start.allyTeam, start.teamSlot = number, slot
					outStarts[#outStarts + 1] = start
				end
				if team.box then
					team.box.allyTeam = number
					outBoxes[number] = team.box
				end
			end
		end
	end
	return outStarts, outBoxes
end

---@return boolean ok, string? reason
local function mirrorTeamFiles(srcDir, dstDir, own, copy)
	local lists = {}
	for _, name in ipairs({ START_FILE, BOX_FILE }) do
		local list, why = {}, nil
		if fileExists(srcDir .. name) then
			list, why = readLuaFile(srcDir .. name)
		end
		if not list then
			return false, name .. " " .. tostring(why)
		end
		lists[name] = list
	end
	local starts, boxes = mirrorTeams(lists[START_FILE], lists[BOX_FILE], own, copy)
	for name, list in pairs({ [START_FILE] = starts, [BOX_FILE] = boxes }) do
		if fileExists(srcDir .. name) and not writeLuaFile(dstDir .. name, list) then
			return false, name .. " write failed"
		end
	end
	return true
end

-- Returns kept, dropped. Every record is replayed once per placement, so an
-- expansion duplicates the layer the same way it duplicates the terrain.
local function transformSectionFile(srcPath, dstPath, name, placements, gridSquare)
	local data, err = readLuaFile(srcPath)
	if not data then
		return nil, err
	end
	local rule = FILE_RULES[name]
	if not rule then
		return nil, "no rule"
	end
	local list = rule.list and data[rule.list] or data
	if type(list) ~= "table" then
		return nil, "no records"
	end
	local kept, dropped = 0, 0
	---@type table[]
	local out = {}
	local isMirror = placements[1].half ~= nil
	if isMirror then
		out, dropped = mirrorRecords(list, rule, placements[1], placements[2], gridSquare)
		kept = #out
	end
	-- Copies of a start position or a box would land on the team the original
	-- belongs to; shift each copy past the highest team in the source so a
	-- doubled map comes out with somewhere for the extra players to stand.
	---@type number
	local teamShift = 0
	if rule.team and #placements > 1 then
		teamShift = maxField(list, rule.team) + 1
	end
	for pass, T in ipairs(isMirror and {} or placements) do
		for _, rec in ipairs(list) do
			if type(rec) ~= "table" then
				if pass == 1 then
					out[#out + 1] = rec
				end
			else
				local work = table.copy(rec)
				if rule.team and pass > 1 and tonumber(work[rule.team]) then
					work[rule.team] = work[rule.team] + teamShift * (pass - 1)
				end
				local keepIt = true
				if rule.sub then
					if type(work[rule.sub]) == "table" then
						transformAnchors(work, rule, T, gridSquare)
					end
				else
					keepIt = transformRecord(work, rule, T, gridSquare)
				end
				if keepIt then
					out[#out + 1] = work
					kept = kept + 1
				else
					dropped = dropped + 1
				end
			end
		end
	end
	if rule.list then
		data[rule.list] = out
	else
		data = out
	end
	if rule.gridSize and gridSquare and gridSquare > 0 and type(data) == "table" then
		-- The metal file carries its own grid header. Nothing reads it back
		-- (the loader replays mx/mz), but a stale one is still a lie. Every
		-- placement shares one destination, so the first one speaks for all.
		data.width = math.floor(placements[1].dstW / gridSquare)
		data.height = math.floor(placements[1].dstH / gridSquare)
		data.squareSize = gridSquare
	end
	if not writeLuaFile(dstPath, data) then
		return nil, "write failed"
	end
	return kept, dropped
end

----------------------------------------------------------------
-- Image transform (GL)
--
-- One polygon: the source image's corners placed where the transform puts them. A
-- quarter turn is a corner permutation, a resize one bilinear pass, a crop is
-- clipped by the viewport, and an extended canvas keeps the cleared background
-- (right for a paint mask; the heightmap clamps instead). A transform of one half
-- cuts the polygon at the seam.
----------------------------------------------------------------

---@class MapTransformPiece
---@field path string? Source image; without one, the ground of that diffuse square as the map came with it.
---@field srcRect number[] {x0,z0,x1,z1} the image covers, in source elmos.
---@field T MapTransform
---@field corners { x: number, z: number }[] The part of it to draw.

-- Adds what a transform shows of a source image; nothing when that lies in the other half.
---@param pieces MapTransformPiece[]
---@param path string? See MapTransformPiece.
---@return boolean added
local function addPiece(pieces, path, srcRect, T)
	local x0, z0, x1, z1 = srcRect[1], srcRect[2], srcRect[3], srcRect[4]
	local corners = T:clip({ { x = x0, z = z0 }, { x = x1, z = z0 }, { x = x1, z = z1 }, { x = x0, z = z1 } })
	if #corners < 3 then
		return false
	end
	pieces[#pieces + 1] = { path = path, srcRect = srcRect, T = T, corners = corners }
	return true
end

---@param piece MapTransformPiece
local function drawPiece(piece, texName, dstRect)
	-- dstRect: {x0,z0,x1,z1} in destination ELMOS. UVs are places in the source
	-- rect, so the caller can blit a whole map or one diffuse square with the
	-- same code.
	local srcRect = piece.srcRect
	local sw = srcRect[3] - srcRect[1]
	local sh = srcRect[4] - srcRect[2]
	local dw = dstRect[3] - dstRect[1]
	local dh = dstRect[4] - dstRect[2]
	if sw <= 0 or sh <= 0 or dw <= 0 or dh <= 0 then
		return
	end
	glTexture(0, texName)
	glBeginEnd(GL.TRIANGLE_FAN, function()
		for _, corner in ipairs(piece.corners) do
			local dx, dz = piece.T:srcToDst(corner.x, corner.z)
			glTexCoord((corner.x - srcRect[1]) / sw, (corner.z - srcRect[2]) / sh)
			glVertex((dx - dstRect[1]) / dw * 2 - 1, (dz - dstRect[2]) / dh * 2 - 1)
		end
	end)
	glTexture(0, false)
end

---@param srcRect number[] One diffuse square, in elmos.
---@return string? texture One texel per elmo, the only size the engine hands out.
local function createGroundTexture(srcRect)
	local size = srcRect[3] - srcRect[1]
	local texture = glCreateTexture(size, size, {
		min_filter = GL.LINEAR,
		mag_filter = GL.LINEAR,
		wrap_s = GL.CLAMP_TO_EDGE,
		wrap_t = GL.CLAMP_TO_EDGE,
	})
	if texture and not Spring.GetMapSquareTexture(srcRect[1] / size, srcRect[2] / size, 0, texture) then
		glDeleteTexture(texture)
		return nil
	end
	return texture
end

-- Blit a list of source images into one destination image and save it. Each piece
-- carries its own placement, so one image can hold both halves of an expansion.
-- dstRect is the destination image's own elmo rect.
---@return boolean saved, boolean isWhole Whether every piece could be drawn.
local function renderImage(pieces, dstRect, dstW, dstH, outPath)
	local fbo = glCreateTexture(dstW, dstH, {
		border = false,
		min_filter = GL.LINEAR,
		mag_filter = GL.LINEAR,
		wrap_s = GL.CLAMP_TO_EDGE,
		wrap_t = GL.CLAMP_TO_EDGE,
		fbo = true,
		format = GL.RGBA8,
	})
	if not fbo then
		return false, false
	end
	---@type boolean, boolean
	local saved, isWhole = false, true
	glRenderToTexture(fbo, function()
		glClear(GL.COLOR_BUFFER_BIT, 0, 0, 0, 0)
		glBlending(false)
		glCulling(false)
		for _, piece in ipairs(pieces) do
			local texName = piece.path and ":l:" .. piece.path or createGroundTexture(piece.srcRect)
			if texName and glTexture(texName) then
				glTexture(false)
				drawPiece(piece, texName, dstRect)
				glDeleteTexture(texName)
			else
				isWhole = false
			end
		end
		glBlending(true)
		saved = glSaveImage(0, 0, dstW, dstH, outPath, { yflip = false, alpha = true }) and true or false
	end)
	glDeleteTexture(fbo)
	return saved, isWhole
end

-- A full-map mask is a grid over the map, in one of two shapes: a texel grid
-- (extent/step, the splat distribution) or a VERTEX grid (extent/step + 1, the
-- tileset variant mask, per heightmap vertex). Scaling the pixel count gets the
-- vertex grid wrong by one (1025 doubled is 2050, the new grid is 2049), so
-- recover the step from the source and lay the destination out on it.
---@return number
local function maskAxis(px, srcExtent, dstExtent)
	if px > 1 and srcExtent > 0 then
		local step = srcExtent / (px - 1)
		if step == math.floor(step) and (dstExtent / step) == math.floor(dstExtent / step) then
			return math.floor(dstExtent / step) + 1
		end
	end
	if px > 0 and srcExtent > 0 then
		local step = srcExtent / px
		if step == math.floor(step) and step > 0 then
			return math.max(1, math.floor(dstExtent / step))
		end
	end
	return math.max(1, math.floor(px * (dstExtent / srcExtent) + 0.5))
end

-- gl.TextureInfo on a file name only answers once the file has been bound
-- (same order the splat painter's loader uses).
local function imageSize(path)
	local texName = ":l:" .. path
	if not glTexture(texName) then
		return nil
	end
	glTexture(false)
	local info = glTextureInfo(texName)
	glDeleteTexture(texName)
	if info and info.xsize and info.xsize > 0 then
		return info.xsize, info.ysize
	end
	return nil
end

----------------------------------------------------------------
-- Grass distribution TGA (8-bit, one byte per patch, row major)
----------------------------------------------------------------

local function transformGrassTGA(srcPath, dstPath, placements, dstW, dstH)
	local tex, err = BAR.Utilities.LoadTGA(srcPath)
	if not tex then
		return nil, tostring(err)
	end
	local sw, sh = tex.width, tex.height
	if not (sw and sh and sw > 0 and sh > 0) then
		return nil, "bad header"
	end
	-- The loader insists on exactly mapSize/patchResolution, so the grid is
	-- rebuilt at the destination's resolution rather than permuted in place.
	local out = BAR.Utilities.NewTGA(dstW, dstH, tex.channels or 1)
	local first = placements[1]
	local elmoPerX = first.dstW / dstW
	local elmoPerZ = first.dstH / dstH
	local chans = tex.channels or 1
	for y = 1, dstH do
		local row = out[y]
		for x = 1, dstW do
			local wx, wz = (x - 0.5) * elmoPerX, (y - 0.5) * elmoPerZ
			local value = 0
			-- Only a patch on the seam is covered twice; in a half turn its northern end makes both.
			local northmost = math.huge
			for _, T in ipairs(placements) do
				local sx, sz, inside = T:dstToSrc(wx, wz)
				if inside and sz < northmost then
					northmost = sz
					local gx = math.floor(sx / T.srcW * sw) + 1
					local gy = math.floor(sz / T.srcH * sh) + 1
					if gx < 1 then
						gx = 1
					elseif gx > sw then
						gx = sw
					end
					if gy < 1 then
						gy = 1
					elseif gy > sh then
						gy = sh
					end
					value = tex[gy][(gx - 1) * chans + 1] or 0
				end
			end
			for k = 1, chans do
				row[(x - 1) * chans + k] = value
			end
		end
	end
	local saveErr = BAR.Utilities.SaveTGA(out, dstPath)
	if saveErr then
		return nil, tostring(saveErr)
	end
	return true
end

----------------------------------------------------------------
-- Steps
----------------------------------------------------------------

local function releaseProject()
	if job.holdsProject and WG.MapProject then
		WG.MapProject.release()
	end
	job.holdsProject = false
end

local function fail(reason)
	echoT("TRANSFORM FAILED: " .. reason)
	lastFailure = reason
	releaseProject()
	job = nil
end

-- A layer that did not get through is gone once the open map is replaced, so that stops here.
---@return boolean goesOn
local function loseLayer(what)
	if job.here then
		fail(what)
		return false
	end
	echoT("WARNING: " .. what)
	return true
end

local function stepSave()
	local c = job.cursor
	---@type table?
	local mp = WG.MapProject
	if not (mp and type(mp.save) == "function") then
		fail("the Map Project widget is not loaded")
		return false
	end
	if not c.started then
		-- Only the capture folder. The staged one still holds the DNTS textures
		-- of a session that itself came out of a transform, and THIS save is
		-- what copies them somewhere that outlives it.
		Spring.CreateDir(PROJECTS_DIR .. TRANSFORM_DIR)
		wipeDir(PROJECTS_DIR .. SOURCE_SLUG .. "/")
		-- internal: this save is scratch, so it must not become the session's
		-- Save target, touch the recent list or clear the unsaved-changes count.
		local ok, receipt = mp.save(SOURCE_SLUG, { internal = true, saveUnits = true })
		if not ok then
			fail("the project save was refused (another save or load running?)")
			return false
		end
		c.started = true
		c.receipt = receipt
		return false
	end
	if not (c.receipt and c.receipt.done) then
		return false
	end
	if not c.receipt.ok then
		fail("the project save did not complete")
		return false
	end
	-- what the capture lacks would be lost: the open map is cleared, and taking back reads the capture
	if job.here and c.receipt.incomplete then
		fail("these parts of the map could not be read: " .. table.concat(c.receipt.incomplete, ", "))
		return false
	end
	mp.hold("map transform")
	job.holdsProject = true
	return true
end

local function stepPrepare()
	local srcDir = PROJECTS_DIR .. SOURCE_SLUG .. "/"
	local dstDir = PROJECTS_DIR .. STAGED_SLUG .. "/"
	local manifest = readLuaFile(srcDir .. "project.lua")
	if not (manifest and type(manifest.map) == "table") then
		fail("the staged copy has no readable project.lua")
		return false
	end
	-- Safe here and not a step earlier: the capture above has already copied the
	-- live DNTS set out of this folder.
	wipeDir(dstDir)
	Spring.CreateDir(dstDir)
	Spring.CreateDir(dstDir .. "assets")
	Spring.CreateDir(dstDir .. "assets/dnts")
	Spring.CreateDir(dstDir .. "assets/decals")

	job.srcDir, job.dstDir = srcDir, dstDir
	job.manifest = manifest
	job.sections = manifest.sections or {}

	local srcW = (tonumber(manifest.map.size_x) or 0) * ELMOS_PER_UNIT
	local srcH = (tonumber(manifest.map.size_z) or 0) * ELMOS_PER_UNIT
	if srcW <= 0 or srcH <= 0 then
		fail("the staged copy records no map size")
		return false
	end
	-- One placement per copy of the map: a plain transform has one, an expansion
	-- with a copied half two. job.T keeps the first as its own value because an
	-- indexed read types as possibly-nil at every use.
	local first = MapTransform.new(job.specs[1], srcW, srcH, job.dstW, job.dstH)
	job.placements = { first }
	for i = 2, #job.specs do
		job.placements[i] = MapTransform.new(job.specs[i], srcW, srcH, job.dstW, job.dstH)
	end
	job.T = first

	-- Work lists live on the job, not the cursor: the pump clears the cursor
	-- between steps, and these are built once for the steps that follow.
	job.tables = {}
	for name in pairs(FILE_RULES) do
		if fileExists(srcDir .. name) then
			job.tables[#job.tables + 1] = name
		end
	end
	table.sort(job.tables)

	job.images = {}
	for _, name in ipairs({ "splat.png", "surface.png", "surface_v4.png" }) do
		if fileExists(srcDir .. name) then
			job.images[#job.images + 1] = { name = name, full = true }
		end
	end
	local diffuse = job.sections.diffuse
	if diffuse and diffuse.dir then
		local sq = tonumber(diffuse.square_size) or DIFFUSE_SQUARE_DEFAULT
		job.diffuseSquare = sq
		Spring.CreateDir(dstDir .. "diffuse")
		-- Source squares present on disk (the glob the loader uses).
		local have = {}
		for _, p in ipairs(VFS.DirList(srcDir .. diffuse.dir, "*.png", VFS.RAW) or {}) do
			local base = p:match("([^/\\]+)$")
			if base then
				-- Matched inside the guard: a pre-declared pair of locals reads
				-- as nil-only to the analyzer, which then calls the test dead.
				local sx, sy = base:match("^sq_(%d+)_(%d+)%.png$")
				if sx and sy then
					have[tonumber(sx) .. ":" .. tonumber(sy)] = diffuse.dir .. base
				elseif base:match("^channel_%w+%.png$") then
					job.images[#job.images + 1] = { name = diffuse.dir .. base, full = true, subdir = "diffuse" }
				end
			end
		end
		job.diffuseHave = have
		if table.count(have) < (tonumber(diffuse.squares) or 0) and not loseLayer("diffuse squares are missing") then
			return false
		end
		-- Destination squares, each pulling from whichever source squares reach
		-- into it.
		local nx = math.floor(job.dstW / sq)
		local nz = math.floor(job.dstH / sq)
		for j = 0, nz - 1 do
			for i = 0, nx - 1 do
				job.images[#job.images + 1] = { square = true, i = i, j = j, sq = sq, dir = diffuse.dir }
			end
		end
	end

	-- Everything else is copied untouched. The list comes from the manifest so a
	-- section unknown here survives (unturned, but present); the named extras are
	-- siblings no section points at (heightmap range sidecar, SURFACE slots, grass
	-- settings).
	job.copies = {}
	---@type table<string, boolean>
	local handled = { ["grass_dist.tga"] = true }
	for _, name in ipairs(job.tables) do
		handled[name] = true
	end
	for _, item in ipairs(job.images) do
		if item.name then
			handled[item.name] = true
		end
	end
	local function addCopy(name)
		if not handled[name] and fileExists(srcDir .. name) then
			handled[name] = true
			job.copies[#job.copies + 1] = name
		end
	end
	-- tileset.lua is NOT a verbatim copy: stepTileset rewrites its pattern frame
	handled["tileset.lua"] = true
	addCopy("heightmap.png")
	addCopy("heightmap.txt")
	addCopy("surface.lua")
	addCopy("grass_config.lua")
	for _, sec in pairs(job.sections) do
		if type(sec) == "table" and type(sec.file) == "string" then
			addCopy(sec.file)
		end
	end
	for _, sub in ipairs({ "assets/dnts", "assets/decals" }) do
		for _, p in ipairs(VFS.DirList(srcDir .. sub .. "/", "*", VFS.RAW) or {}) do
			local base = p:match("([^/\\]+)$")
			if base then
				job.copies[#job.copies + 1] = sub .. "/" .. base
			end
		end
	end
	echoT(
		string.format(
			"%s, %dx%d -> %dx%d units%s",
			job.label or MapTransform.describe(job.specs[1]),
			srcW / ELMOS_PER_UNIT,
			srcH / ELMOS_PER_UNIT,
			job.dstW / ELMOS_PER_UNIT,
			job.dstH / ELMOS_PER_UNIT,
			(#job.placements > 1) and " (both halves)" or ""
		)
	)
	return true
end

local function stepTables()
	local c = job.cursor
	c.i = c.i or 1
	local name = job.tables[c.i]
	if not name then
		return true
	end
	c.i = c.i + 1
	if job.T.half and FILE_RULES[name].notes then
		copyFile(job.srcDir .. name, job.dstDir .. name)
		return false
	end
	if job.T.half and FILE_RULES[name].team then
		local ok, why = true, nil
		if not c.hasTeams then
			ok, why = mirrorTeamFiles(job.srcDir, job.dstDir, job.placements[1], job.placements[2])
			c.hasTeams = true
		end
		if not ok then
			loseLayer("start positions and boxes could not be mirrored (" .. tostring(why) .. ")")
		end
		return false
	end
	local gridSquare = nil
	if FILE_RULES[name].gridSize == "metal" then
		gridSquare = Game.metalMapSquareSize or 16
	end
	local kept, droppedOrErr =
		transformSectionFile(job.srcDir .. name, job.dstDir .. name, name, job.placements, gridSquare)
	if not kept then
		if loseLayer(name .. " could not be transformed (" .. tostring(droppedOrErr) .. ")") then
			copyFile(job.srcDir .. name, job.dstDir .. name)
		end
		return false
	end
	local dropped = tonumber(droppedOrErr) or 0
	if dropped > 0 then
		local where = job.T.half and "replaced by the copy" or "outside the new canvas and dropped"
		echoT(string.format("%s: %d kept, %d %s", name, kept, dropped, where))
	end
	return false
end

local function stepImages()
	local c = job.cursor
	c.i = c.i or 1
	local item = job.images[c.i]
	if not item then
		return true
	end
	c.i = c.i + 1
	local T = job.T
	if item.full then
		local srcPath = job.srcDir .. item.name
		local w, h = imageSize(srcPath)
		if not w then
			loseLayer("could not read " .. item.name)
			return false
		end
		-- A full-map mask keeps its texel density on the destination's own grid.
		-- A quarter turn feeds the source's X axis into the destination's Z, so
		-- the axes are paired accordingly.
		local dw, dh
		if T.rot == 90 or T.rot == 270 then
			dw = maskAxis(h, T.srcH, T.dstW)
			dh = maskAxis(w, T.srcW, T.dstH)
		else
			dw = maskAxis(w, T.srcW, T.dstW)
			dh = maskAxis(h, T.srcH, T.dstH)
		end
		-- One piece per placement: an expansion paints the same mask into both
		-- halves of the new image.
		local pieces = {}
		for _, placement in ipairs(job.placements) do
			addPiece(pieces, srcPath, { 0, 0, T.srcW, T.srcH }, placement)
		end
		local saved, isWhole = renderImage(pieces, { 0, 0, T.dstW, T.dstH }, dw, dh, job.dstDir .. item.name)
		if not (saved and isWhole) then
			loseLayer(item.name .. " could not be written")
		end
		return false
	end
	-- One diffuse square: every source square that reaches into it, through
	-- every placement that puts one there.
	local sq = item.sq
	local dstRect = { item.i * sq, item.j * sq, (item.i + 1) * sq, (item.j + 1) * sq }
	local pieces = {}
	local paintedPath = nil ---@type string?
	for _, placement in ipairs(job.placements) do
		local sx0, sz0 = placement:dstToSrc(dstRect[1], dstRect[2])
		local sx1, sz1 = placement:dstToSrc(dstRect[3], dstRect[4])
		if sx1 < sx0 then
			sx0, sx1 = sx1, sx0
		end
		if sz1 < sz0 then
			sz0, sz1 = sz1, sz0
		end
		local i0 = math.max(0, math.floor(sx0 / sq))
		local i1 = math.min(math.floor(T.srcW / sq) - 1, math.floor((sx1 - 0.001) / sq))
		local j0 = math.max(0, math.floor(sz0 / sq))
		local j1 = math.min(math.floor(T.srcH / sq) - 1, math.floor((sz1 - 0.001) / sq))
		for j = j0, j1 do
			for i = i0, i1 do
				local painted = job.diffuseHave[i .. ":" .. j]
				local path = painted and job.srcDir .. painted
				if addPiece(pieces, path, { i * sq, j * sq, (i + 1) * sq, (j + 1) * sq }, placement) then
					paintedPath = paintedPath or path
				end
			end
		end
	end
	if not paintedPath then
		return false
	end
	local px = job.diffusePx
	if not px then
		local w = imageSize(paintedPath)
		px = w or 512
		job.diffusePx = px
	end
	local outName = string.format("%ssq_%d_%d.png", item.dir, item.i, item.j)
	local saved, isWhole = renderImage(pieces, dstRect, px, px, job.dstDir .. outName)
	if saved then
		job.diffuseWritten = (job.diffuseWritten or 0) + 1
	end
	if not (saved and isWhole) then
		loseLayer("diffuse square " .. item.i .. "," .. item.j .. " could not be written")
	end
	return false
end

local function stepGrass()
	local sec = job.sections.grass
	if not (sec and sec.file and fileExists(job.srcDir .. sec.file)) then
		return true
	end
	local res = tonumber(sec.patch_resolution) or 32
	local dw = math.floor(job.dstW / res)
	local dh = math.floor(job.dstH / res)
	local ok, err = transformGrassTGA(job.srcDir .. sec.file, job.dstDir .. sec.file, job.placements, dw, dh)
	if not ok then
		job.dropGrass = true
		return loseLayer("grass distribution could not be transformed (" .. tostring(err) .. ")")
	end
	return true
end

local function stepCopy()
	local c = job.cursor
	c.i = c.i or 1
	local name = job.copies[c.i]
	if not name then
		return true
	end
	c.i = c.i + 1
	if not copyFile(job.srcDir .. name, job.dstDir .. name) then
		loseLayer("could not copy " .. name)
	end
	return false
end

-- The sun turns with the map so the authored light keeps falling on the terrain
-- the way it was authored. Elevation and colour are untouched.
local function stepEnvironment()
	local srcPath = job.srcDir .. "environment.lua"
	if not fileExists(srcPath) then
		return true
	end
	local dstPath = job.dstDir .. "environment.lua"
	local rot = job.T.rot
	local mirrored = job.T.mirrorX or job.T.mirrorZ
	if rot == 0 and not mirrored then
		return copyFile(srcPath, dstPath) or loseLayer("could not copy environment.lua")
	end
	local raw = readFileBytes(srcPath)
	if not raw then
		return loseLayer("could not read environment.lua")
	end
	-- environment.lua is the panel's own snapshot format, so the direction is
	-- rewritten in the text rather than round-tripped through a table.
	local sx, sy, sz = raw:match("sunDir%s*=%s*{%s*([%-%d%.]+)%s*,%s*([%-%d%.]+)%s*,%s*([%-%d%.]+)")
	if sx and sy and sz then
		local T = job.T
		local x = tonumber(sx) or 0
		local z = tonumber(sz) or 0
		-- A direction, not a position: rotate it about the map centre by putting
		-- it through the transform as an offset from the origin.
		local ox, oz = T:srcToDst(T.srcW * 0.5, T.srcH * 0.5)
		local px, pz = T:srcToDst(T.srcW * 0.5 + x * 100, T.srcH * 0.5 + z * 100)
		local ndx = (px - ox) / 100
		local ndz = (pz - oz) / 100
		-- The stretch scales are not part of a direction; renormalise the
		-- horizontal part back to its original length.
		local oldLen = math.sqrt(x * x + z * z)
		local newLen = math.sqrt(ndx * ndx + ndz * ndz)
		if newLen > 1e-6 and oldLen > 1e-6 then
			ndx = ndx / newLen * oldLen
			ndz = ndz / newLen * oldLen
		end
		local replaced = raw:gsub(
			"sunDir%s*=%s*{%s*[%-%d%.]+%s*,%s*[%-%d%.]+%s*,%s*[%-%d%.]+%s*}",
			string.format("sunDir = { %.4f, %s, %.4f }", ndx, sy, ndz),
			1
		)
		return writeFileBytes(dstPath, replaced) or loseLayer("could not write environment.lua")
	end
	return copyFile(srcPath, dstPath) or loseLayer("could not copy environment.lua")
end

-- Tileset knobs mean the same on a turned map and are copied as they are. The
-- shader's automatic patterns are addressed in world XZ and would slide across
-- the turned terrain, so the world pattern frame (MapTransform:composeFrame,
-- applied by patternXZ in dev_tileset_terrain.lua) carries the turn instead.
local function stepTileset()
	local srcPath = job.srcDir .. "tileset.lua"
	if not fileExists(srcPath) then
		return true
	end
	local dstPath = job.dstDir .. "tileset.lua"
	local data = readLuaFile(srcPath)
	if type(data) ~= "table" then
		-- unreadable knobs are still better carried across than dropped
		copyFile(srcPath, dstPath)
		return loseLayer("tileset.lua did not parse; copied verbatim, its pattern frame is stale")
	end
	-- EXPAND places the source twice; job.T is the placement that KEEPS the map
	-- (see stepPrepare), so the original half's patterns stay exactly where they
	-- were and the new half continues them rather than mirroring them.
	local m00, m01, m10, m11, tx, tz = job.T:composeFrame(data.pattern_frame)
	if MapTransform.isIdentityFrame(m00, m01, m10, m11, tx, tz) then
		data.pattern_frame = nil
	else
		data.pattern_frame = { m00, m01, m10, m11, tx, tz }
	end
	return writeLuaFile(dstPath, data) or loseLayer("could not write tileset.lua")
end

local function stepManifest()
	local m = job.manifest
	m.map.size_x = math.floor(job.dstW / ELMOS_PER_UNIT)
	m.map.size_z = math.floor(job.dstH / ELMOS_PER_UNIT)
	m.name = "transform staging"
	-- Opens as the project it came from: FILE > Save writes the transformed map
	-- back there, and an unsaved canvas still has no Save target.
	m.transform_of = job.originSlug or ""
	m.autosave_of = nil
	-- Sections whose file did not survive the rewrite must not be advertised.
	local sections = m.sections or {}
	if job.dropGrass then
		sections.grass = nil
	end
	for key, sec in pairs(sections) do
		if type(sec) == "table" and sec.file and not fileExists(job.dstDir .. sec.file) then
			if not loseLayer(sec.file .. " is missing") then
				return false
			end
			sections[key] = nil
		end
	end
	if sections.diffuse then
		sections.diffuse.squares = job.diffuseWritten or 0
		if sections.diffuse.squares == 0 and next(sections.diffuse.channels or {}) == nil then
			sections.diffuse = nil
		end
	end
	-- Byte counts were the source's; the loader only warns on a mismatch, but a
	-- stale number is a lie either way.
	for _, sec in pairs(sections) do
		if type(sec) == "table" then
			sec.bytes = nil
		end
	end
	m.sections = sections
	if not writeLuaFile(job.dstDir .. "project.lua", m) then
		fail("could not write the staged project.lua")
		return false
	end
	return true
end

local function stepOpen()
	---@type table?
	local mp = WG.MapProject
	if not (mp and type(mp.openStaged) == "function") then
		fail("this build's Map Project widget cannot open a staged project")
		return false
	end
	-- The capture stays on disk: Map Project sweeps both folders on the next
	-- start that is not a project load.
	-- The importer replays the heightmap through these placements while it
	-- streams. fill_height is the ground outside every placement (the canvas base
	-- for an empty half); absent means "continue the old border", for a nudged edge.
	local list = {}
	for i, spec in ipairs(job.specs) do
		local c = MapTransform.canonical(spec)
		list[i] = {
			rot = c.rot,
			mirrorX = c.mirrorX,
			mirrorZ = c.mirrorZ,
			fit = c.fit,
			anchorX = c.anchorX,
			anchorZ = c.anchorZ,
			half = c.half,
			evenSeam = c.evenSeam,
		}
	end
	local transform = {
		placements = list,
		src_x = job.T.srcW / ELMOS_PER_UNIT,
		src_z = job.T.srcH / ELMOS_PER_UNIT,
		fill_height = job.fillHeight,
	}
	releaseProject()
	local ok, err
	if job.here then
		ok, err = mp.loadHere(STAGED_SLUG, { transform = transform, replacedCopy = SOURCE_SLUG })
	else
		ok, err = mp.openStaged(STAGED_SLUG, { transform = transform })
	end
	if not ok then
		fail(tostring(err or "the staged project could not be opened"))
		return false
	end
	job = nil
	return true
end

local STEPS = {
	{ name = "save", run = stepSave },
	{ name = "prepare", run = stepPrepare },
	{ name = "layers", run = stepTables },
	{ name = "masks", run = stepImages },
	{ name = "grass", run = stepGrass },
	{ name = "assets", run = stepCopy },
	{ name = "environment", run = stepEnvironment },
	{ name = "tileset", run = stepTileset },
	{ name = "manifest", run = stepManifest },
	{ name = "restart", run = stepOpen },
}

----------------------------------------------------------------
-- Entry point
----------------------------------------------------------------

---@return boolean ok, string? reason, string? key For a window's text: "busy" or "replay", from startJob also "size".
local function canTransform()
	---@type table?
	local mp = WG.MapProject
	if not mp then
		return false, "the Map Project widget is not loaded"
	end
	if type(mp.isBusy) == "function" and mp.isBusy() then
		return false, "a project save or load is running", "busy"
	end
	if job then
		return false, "a transform is already running", "busy"
	end
	if Spring.IsReplay() then
		return false, "this is a replay", "replay"
	end
	return true
end

-- Shared by the entry points: check the session, then start the job.
local function startJob(specs, unitsX, unitsZ, label, fillHeight, here)
	local ok, why, key = canTransform()
	if not ok then
		echoT("cannot transform: " .. tostring(why))
		return false, why, key
	end
	if unitsX < MIN_UNITS or unitsX > MAX_UNITS or unitsZ < MIN_UNITS or unitsZ > MAX_UNITS then
		local msg = string.format("map size must be %d..%d units on both axes", MIN_UNITS, MAX_UNITS)
		echoT("cannot transform: " .. msg)
		return false, msg, "size"
	end
	---@type table?
	local mp = WG.MapProject
	lastFailure = nil
	job = {
		specs = specs,
		label = label,
		fillHeight = fillHeight,
		here = here,
		dstW = unitsX * ELMOS_PER_UNIT,
		dstH = unitsZ * ELMOS_PER_UNIT,
		originSlug = (mp and mp.current and mp.current()) or nil,
		editsBefore = WG.MapProject.editCount(),
		step = 1,
		cursor = {},
	}
	echoT(label .. (here and "" or "; the session restarts when the new canvas is ready"))
	return true
end

---@return boolean isCanvas Whether the open map is one the editor made, which a project can be replayed onto.
local function isCanvas()
	return (tonumber(Spring.GetMapOptions().blank_map_x) or 0) > 0
end

-- spec: rot / mirrorX / mirrorZ / fit / anchorX / anchorZ (see map_transform).
-- unitsX, unitsZ: the new map size in 512-elmo map units (even, 4..32).
local function beginTransform(spec, unitsX, unitsZ)
	local ux = math.floor((tonumber(unitsX) or 0) / 2 + 0.5) * 2
	local uz = math.floor((tonumber(unitsZ) or 0) / 2 + 0.5) * 2
	local canonical = MapTransform.canonical(spec or {})
	local probe = MapTransform.new(canonical, Game.mapSizeX, Game.mapSizeZ, ux * ELMOS_PER_UNIT, uz * ELMOS_PER_UNIT)
	if probe:isIdentity() then
		echoT("nothing to do: that is the map you already have")
		return false, "no change"
	end
	return startJob({ canonical }, ux, uz, "transforming the map")
end

-- Double the map along one axis (see MapTransform.expandPlan).
--   dir  "left" | "right" | "up" | "down"
--   copy nil for an empty half, else "none" | "mirror" | "flip" | "both"
local function beginExpand(dir, copy)
	local srcW, srcH = Game.mapSizeX, Game.mapSizeZ
	local plan, dstW, dstH = MapTransform.expandPlan(dir, copy, srcW, srcH)
	local unitsX = math.floor(dstW / ELMOS_PER_UNIT)
	local unitsZ = math.floor(dstH / ELMOS_PER_UNIT)
	if unitsX > MAX_UNITS or unitsZ > MAX_UNITS then
		local msg =
			string.format("doubling would make a %dx%d map and %d units is the limit", unitsX, unitsZ, MAX_UNITS)
		echoT("cannot expand: " .. msg)
		return false, msg
	end
	-- An empty half is an empty CANVAS: flat at the height a New Map starts at,
	-- rather than the old border smeared across it. Read from the session's own
	-- map options, which is where the blank generator put it.
	local fillHeight = nil
	if not copy then
		local mo = Spring.GetMapOptions() or {}
		fillHeight = tonumber(mo.blank_map_height)
		if not fillHeight then
			local lo = Spring.GetGroundExtremes()
			fillHeight = lo or 0
		end
	end
	return startJob(plan, unitsX, unitsZ, MapTransform.describeExpand(dir, copy), fillHeight)
end

-- Replace one half of the map by a copy of the other (see MapTransform.mirrorPlan).
---@param half MapTransformHalf The half to keep.
---@param copy "mirror"|"turn"
---@return boolean accepted, string? reason, string? key See canTransform.
local function beginMirror(half, copy)
	local srcW, srcH = Game.mapSizeX, Game.mapSizeZ
	local plan = MapTransform.mirrorPlan(half, copy, srcW, srcH)
	if not plan then
		return false, "a corner to corner seam needs a square map"
	end
	local unitsX, unitsZ = srcW / ELMOS_PER_UNIT, srcH / ELMOS_PER_UNIT
	return startJob(plan, unitsX, unitsZ, "mirroring the map", nil, isCanvas())
end

---@return boolean canTakeBack Whether the open map comes from a mirror that nothing has replaced since.
local function canTakeBack()
	---@type table?
	local mp = WG.MapProject
	return mp ~= nil and mp.replacedCopy() == SOURCE_SLUG and canTransform()
end

---Brings back the map as it was before the last mirror, without what was done since.
---@return boolean accepted, string? reason, string? key See canTransform.
local function takeBack()
	local ok, why, key = canTransform()
	if not ok then
		return false, why, key
	elseif not canTakeBack() then
		return false, "there is no mirror to take back"
	end
	lastFailure = nil
	return WG.MapProject.loadHere(SOURCE_SLUG)
end

----------------------------------------------------------------
-- Pump
----------------------------------------------------------------

-- DrawScreenPost, like the project save: the image steps need a GL context and
-- the Terraformer's FOCUS MODE hides the interface (which skips DrawScreen).
function widget:DrawScreenPost()
	if not job then
		return
	end
	local step = STEPS[job.step]
	if not step then
		fail("ran out of steps")
		return
	end
	-- The canvas gets what was captured, so work done since would be lost
	if WG.MapProject and WG.MapProject.editCount() ~= job.editsBefore then
		fail("the map was edited in the meantime")
		return
	end
	local ok, done = pcall(step.run)
	if not ok then
		fail(step.name .. " step errored: " .. tostring(done))
		return
	end
	if done and job then
		job.step = job.step + 1
		job.cursor = {}
	end
end

function widget:Initialize()
	WG.MapTransform = {
		-- apply(spec, unitsX, unitsZ) -> accepted, reason
		apply = beginTransform,
		-- expand(dir, copy) -> accepted, reason: double the map one way, with
		-- the new half empty or holding a copy of it
		expand = beginExpand,
		mirror = beginMirror,
		canTakeBack = canTakeBack,
		takeBack = takeBack,
		-- Whether a mirror goes onto the open map or restarts the game onto a canvas
		isCanvas = isCanvas,
		-- can() -> ok, reason: why the APPLY button is greyed out
		can = canTransform,
		-- (step, total, stepName) while running, nil when idle
		progress = function()
			if not job then
				return nil
			end
			local i = math.min(job.step, #STEPS)
			return i, #STEPS, STEPS[i] and STEPS[i].name or ""
		end,
		isBusy = function()
			return job ~= nil
		end,
		-- Why the last job stopped, nil when it did not
		lastFailure = function()
			return lastFailure
		end,
		-- The panel draws its preview from the same math the transform runs on.
		math = MapTransform,
	}
end

function widget:Shutdown()
	if job then
		releaseProject()
	end
	WG.MapTransform = nil
end
