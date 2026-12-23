-- The binary files of a map archive. The .smf holds the heights, the metal, the minimap and which tile lies where, the
-- .smt holds the ground picture in compressed tiles. rts/Map/SMF/SMFFormat.h in the engine describes both.

local Smf = {}

local floor = math.floor
local ceil = math.ceil
local max = math.max
local min = math.min

local UNIT = 64 -- heightmap squares in a map size unit
local SQUARE_SIZE = 8 -- elmos
local TILE = 32 -- texels, one per elmo
local TILES_PER_UNIT = UNIT * SQUARE_SIZE / TILE
local TILE_BYTES = 680 -- DXT1 with the sizes 32, 16, 8 and 4
local HEADER_BYTES = 80
local TILE_HEADER_BYTES = 32
local BMP_HEADER_BYTES = 54

Smf.PICTURE = 1024 -- texels along a ground picture and along the minimap
Smf.PICTURE_TILES = Smf.PICTURE / TILE
Smf.PICTURE_BYTES = Smf.PICTURE_TILES * Smf.PICTURE_TILES * TILE_BYTES
Smf.MINIMAP_BYTES = 699048 -- DXT1 with nine sizes, 1024 down to 4

---Turns numbers into little-endian bytes, as `VFS.PackU16` and its relatives do.
---@class SmfPack
---@field u16 fun(values: integer[]): string
---@field u32 fun(values: integer[]): string
---@field f32 fun(values: number[]): string

---@class SmfMap
---@field sizeX integer Map size units of 512 elmos.
---@field sizeZ integer
---@field lowest number Elmos.
---@field highest number
---@field height fun(x: number, z: number): number Ground height in elmos.
---@field metal [integer, integer, integer][] Column, row and amount (1 to 255) of every metal square that has any.
---@field minimap string
---@field tileFile string Name of the .smt.
---@field id integer

---How many ground pictures lie along each side of a map.
---@return integer countX
---@return integer countZ
function Smf.pictureCount(sizeX, sizeZ)
	return ceil(sizeX * TILES_PER_UNIT / Smf.PICTURE_TILES), ceil(sizeZ * TILES_PER_UNIT / Smf.PICTURE_TILES)
end

---@param pack SmfPack
---@param map SmfMap
---@param pause fun()
---@return string
local function packHeights(pack, map, pause)
	local range = map.highest - map.lowest
	local scale = range > 0 and 65535 / range or 0
	local rows, row = {}, {}
	for z = 0, map.sizeZ * UNIT do
		for x = 0, map.sizeX * UNIT do
			local height = map.height(x * SQUARE_SIZE, z * SQUARE_SIZE)
			row[x + 1] = max(0, min(65535, floor((height - map.lowest) * scale + 0.5)))
		end
		rows[z + 1] = pack.u16(row)
		pause()
	end
	return table.concat(rows)
end

local function packMetal(map)
	local countX, countZ = map.sizeX * UNIT / 2, map.sizeZ * UNIT / 2
	local cells = {} ---@type table<integer, integer[]>
	for _, spot in ipairs(map.metal) do
		local x, z, amount = spot[1], spot[2], spot[3]
		if x >= 0 and x < countX and z >= 0 and z < countZ then
			local row = cells[z]
			if not row then
				row = {}
				for n = 1, countX do
					row[n] = 0
				end
				cells[z] = row
			end
			row[x + 1] = max(0, min(255, floor(amount)))
		end
	end
	local empty = ("\0"):rep(countX)
	local rows = {}
	for z = 0, countZ - 1 do
		rows[z + 1] = cells[z] and string.char(unpack(cells[z])) or empty
	end
	return table.concat(rows)
end

---The tiles of one ground picture lie together in the .smt, row by row.
local function packTileIndices(pack, map)
	local picturesX = Smf.pictureCount(map.sizeX, map.sizeZ)
	local side = Smf.PICTURE_TILES
	local rows, row = {}, {}
	for z = 0, map.sizeZ * TILES_PER_UNIT - 1 do
		local first = floor(z / side) * picturesX
		for x = 0, map.sizeX * TILES_PER_UNIT - 1 do
			row[x + 1] = (first + floor(x / side)) * side * side + z % side * side + x % side
		end
		rows[z + 1] = pack.u32(row)
	end
	return table.concat(rows)
end

---@param pack SmfPack
---@param map SmfMap
---@param pause fun() Called often, so that the work can be spread over frames.
---@return string[] pieces The .smf in order.
function Smf.map(pack, map, pause)
	local picturesX, picturesZ = Smf.pictureCount(map.sizeX, map.sizeZ)
	local tiles = picturesX * picturesZ * Smf.PICTURE_TILES * Smf.PICTURE_TILES
	local squaresX, squaresZ = map.sizeX * UNIT, map.sizeZ * UNIT

	local heights = packHeights(pack, map, pause)
	local types = ("\0"):rep(squaresX * squaresZ / 4)
	local tileList = pack.u32({ 1, tiles, tiles }) .. map.tileFile .. "\0" .. packTileIndices(pack, map)
	pause()
	local features = pack.u32({ 0, 0 }) -- no kinds, no features: the archive lists them in a Lua file
	-- the heights come last: they are the largest piece, and offsets beyond 2^24 bytes are not exact in Lua
	local pieces = { types, tileList, map.minimap, packMetal(map), features, heights }

	local starts, position = {}, HEADER_BYTES
	for index, piece in ipairs(pieces) do
		starts[index] = position
		position = position + #piece
	end
	local extraHeaders = 0
	local offsets = { starts[6], starts[1], starts[2], starts[3], starts[4], starts[5], extraHeaders }
	table.insert(
		pieces,
		1,
		"spring map file\0"
			.. pack.u32({ 1, map.id, squaresX, squaresZ, SQUARE_SIZE, SQUARE_SIZE, TILE })
			.. pack.f32({ map.lowest, map.highest })
			.. pack.u32(offsets)
	)
	return pieces
end

---The start of a .smt, which the ground pictures follow.
---@param pack SmfPack
---@param pictures integer
---@return string
function Smf.tileHeader(pack, pictures)
	local header = "spring tilefile\0" .. pack.u32({ 1, pictures * Smf.PICTURE_TILES * Smf.PICTURE_TILES, TILE, 1 })
	assert(#header == TILE_HEADER_BYTES)
	return header
end

local function littleEndian(bytes, offset, count)
	local value = 0
	for place = count, 1, -1 do
		value = value * 256 + bytes:byte(offset + place)
	end
	return value
end

---The pixels of an uncompressed 32 bit BMP picture, top row first, four bytes each: blue, green, red, alpha.
---@param bmp string
---@param width integer
---@param height integer
---@return string? pixels
function Smf.pixels(bmp, width, height)
	local stride = width * 4
	if bmp:sub(1, 2) ~= "BM" or #bmp < BMP_HEADER_BYTES then
		return nil
	end
	local offset = littleEndian(bmp, 10, 4)
	local bits, compression = littleEndian(bmp, 28, 2), littleEndian(bmp, 30, 4)
	local hasSize = littleEndian(bmp, 18, 4) == width and littleEndian(bmp, 22, 4) == height
	if not hasSize or bits ~= 32 or compression ~= 0 or #bmp < offset + stride * height then
		return nil
	end
	local rows = {}
	for row = 1, height do
		local from = offset + (height - row) * stride
		rows[row] = bmp:sub(from + 1, from + stride)
	end
	return table.concat(rows)
end

return Smf
