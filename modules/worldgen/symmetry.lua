-- Symmetry for generated worlds: every side gets the same ground.
--
-- Points are elmos from the map centre. A symmetry is a group of transforms that starts with the
-- identity. Copying one side onto the other leaves a cliff along the seam, so a raw field is
-- blended into a symmetric one across a band instead.

local Noise = require("modules/worldgen/noise")

local Symmetry = {}

local floor = math.floor
local sqrt = math.sqrt
local min = math.min
local abs = math.abs
local smoothstep = Noise.smoothstep

---A turn or flip about the map centre: x' = xx*x + xz*z, z' = zx*x + zz*z.
---@class WorldgenTransform
---@field xx integer
---@field xz integer
---@field zx integer
---@field zz integer
---@field sign integer 1 keeps a side, -1 swaps it with its opponent.

---@class WorldgenSymmetry
---@field id string
---@field transforms WorldgenTransform[] The identity first.
---@field needsSquare boolean?

local IDENTITY = { xx = 1, xz = 0, zx = 0, zz = 1, sign = 1 }
local HALF_TURN = { xx = -1, xz = 0, zx = 0, zz = -1, sign = -1 }
local FLIP_X = { xx = -1, xz = 0, zx = 0, zz = 1, sign = -1 }
local FLIP_Z = { xx = 1, xz = 0, zx = 0, zz = -1, sign = -1 }

---@type table<string, WorldgenSymmetry>
local SYMMETRIES = {
	none = { id = "none", transforms = { IDENTITY } },
	rot180 = { id = "rot180", transforms = { IDENTITY, HALF_TURN } },
	mirrorx = { id = "mirrorx", transforms = { IDENTITY, FLIP_X } },
	mirrorz = { id = "mirrorz", transforms = { IDENTITY, FLIP_Z } },
	quad = {
		id = "quad",
		transforms = { IDENTITY, FLIP_X, FLIP_Z, { xx = -1, xz = 0, zx = 0, zz = -1, sign = 1 } },
	},
	rot90 = {
		id = "rot90",
		transforms = {
			IDENTITY,
			{ xx = 0, xz = -1, zx = 1, zz = 0, sign = -1 },
			{ xx = -1, xz = 0, zx = 0, zz = -1, sign = 1 },
			{ xx = 0, xz = 1, zx = -1, zz = 0, sign = -1 },
		},
		needsSquare = true,
	},
}

---@param id string?
---@return boolean
function Symmetry.exists(id)
	return SYMMETRIES[id or ""] ~= nil
end

---@param id string?
---@param sizeX number
---@param sizeZ number
---@return WorldgenSymmetry
function Symmetry.get(id, sizeX, sizeZ)
	local symmetry = SYMMETRIES[id or "rot180"] or SYMMETRIES.rot180
	if symmetry.needsSquare and sizeX ~= sizeZ then
		return SYMMETRIES.rot180
	end
	return symmetry
end

---@param transform WorldgenTransform
---@param x number
---@param z number
---@return number x, number z
function Symmetry.apply(transform, x, z)
	return transform.xx * x + transform.xz * z, transform.zx * x + transform.zz * z
end

---The sides a point can belong to, as directions from the centre: a point is in the home sector when its
---dot product with each is positive.
---@param id string
---@return {x: number, z: number}[] normals
local function homeSector(id)
	local diagonal = sqrt(0.5)
	if id == "none" then
		return {}
	elseif id == "mirrorz" then
		return { { x = 0, z = -1 } }
	elseif id == "quad" then
		return { { x = -1, z = 0 }, { x = 0, z = -1 } }
	elseif id == "rot90" then
		return { { x = -diagonal, z = -diagonal }, { x = diagonal, z = -diagonal } }
	elseif id == "rot180" then
		-- not along an axis, so the seam does not line up with the map edges
		return { { x = -0.9284767, z = -0.3713907 } }
	end
	return { { x = -1, z = 0 } }
end

---How far inside the home sector a point is, negative outside.
---@param symmetry WorldgenSymmetry
---@return fun(x: number, z: number): number
function Symmetry.homeDistance(symmetry)
	local normals = homeSector(symmetry.id)
	local first = normals[1]
	local second = normals[2] or first
	if not first or not second then
		return function()
			return math.huge
		end
	end
	return function(x, z)
		return min(first.x * x + first.z * z, second.x * x + second.z * z)
	end
end

---Distance to the line between the sides, with a sign that flips from one side to the next.
---@param symmetry WorldgenSymmetry
---@return fun(x: number, z: number): number
function Symmetry.frontLine(symmetry)
	local id = symmetry.id
	if id == "rot90" then
		return function(x, z)
			return (abs(x) - abs(z)) * 0.70710678
		end
	elseif id == "quad" then
		return function(x, z)
			local distance = min(abs(x), abs(z))
			return x * z < 0 and -distance or distance
		end
	end
	local normal = homeSector(id)[1] or { x = 0.8, z = 0.6 }
	return function(x, z)
		return normal.x * x + normal.z * z
	end
end

---One value for each cell of a grid.
---@alias WorldgenField table<number, number>
---One other cell for each cell of a grid.
---@alias WorldgenCells table<number, integer>

---A grid of cells over the map, with the cells each transform moves them to.
---@class WorldgenGrid
---@field countX integer
---@field countZ integer
---@field cell number Elmos between two cells.
---@field halfX number
---@field halfZ number
---@field symmetry WorldgenSymmetry
---@field partners table<integer, WorldgenCells> partners[t][index] = the cell transform t moves the cell to; t starts at 2.

---Cells are numbered row by row from 1, the first at the map's upper left corner.
---@param sizeX number
---@param sizeZ number
---@param cell number
---@param symmetry WorldgenSymmetry
---@return WorldgenGrid
function Symmetry.newGrid(sizeX, sizeZ, cell, symmetry)
	local countX, countZ = floor(sizeX / cell + 0.5) + 1, floor(sizeZ / cell + 0.5) + 1
	local grid = {
		countX = countX,
		countZ = countZ,
		cell = cell,
		halfX = sizeX / 2,
		halfZ = sizeZ / 2,
		symmetry = symmetry,
		partners = {},
	}
	for t = 2, #symmetry.transforms do
		local transform = symmetry.transforms[t]
		local partner = {}
		local index = 0
		-- doubled coordinates keep the centre whole when a side has an even number of cells
		for j = 0, countZ - 1 do
			local z = 2 * j - (countZ - 1)
			for i = 0, countX - 1 do
				local x = 2 * i - (countX - 1)
				local px = transform.xx * x + transform.xz * z
				local pz = transform.zx * x + transform.zz * z
				index = index + 1
				partner[index] = (pz + countZ - 1) / 2 * countX + (px + countX - 1) / 2 + 1
			end
		end
		grid.partners[t] = partner
	end
	return grid
end

---Blend weights that make any field on the grid symmetric without a seam.
---@param grid WorldgenGrid
---@param band number Half the width of the blend, in elmos.
---@return WorldgenField weights
function Symmetry.blendWeights(grid, band)
	local normals = homeSector(grid.symmetry.id)
	local weights = {}
	local index = 0
	for j = 0, grid.countZ - 1 do
		local z = j * grid.cell - grid.halfZ
		for i = 0, grid.countX - 1 do
			local x = i * grid.cell - grid.halfX
			local weight = 1 ---@type number
			for _, normal in ipairs(normals) do
				weight = weight * smoothstep(-band, band, normal.x * x + normal.z * z)
			end
			index = index + 1
			weights[index] = weight
		end
	end
	return weights
end

---Makes a field symmetric. Averaging two unrelated values halves their spread, which would leave a flat
---strip along the seam, so the result is stretched back about `middle`.
---@param grid WorldgenGrid
---@param weights WorldgenField
---@param field WorldgenField Changed in place.
---@param middle number The field's average value.
---@param alternating boolean? Make the field flip its sign between opponents instead.
function Symmetry.symmetrize(grid, weights, field, middle, alternating)
	local partners, transforms = grid.partners, grid.symmetry.transforms
	if #transforms == 1 then
		return
	end
	local result = {}
	for index = 1, #field do
		local own = weights[index]
		local sum, squares = own * (field[index] - middle), own * own
		for t = 2, #transforms do
			local partner = partners[t][index]
			local weight = weights[partner]
			if weight > 0 then
				local value = field[partner] - middle
				if alternating and transforms[t].sign < 0 then
					value = -value
				end
				sum = sum + weight * value
				squares = squares + weight * weight
			end
		end
		result[index] = sum / sqrt(squares) + (alternating and 0 or middle)
	end
	for index = 1, #field do
		field[index] = result[index]
	end
end

---Gives every cell the average of its partners, for a field that is already nearly symmetric.
---@param grid WorldgenGrid
---@param field WorldgenField Changed in place.
function Symmetry.average(grid, field)
	local partners, count = grid.partners, #grid.symmetry.transforms
	local result = {}
	for index = 1, #field do
		local sum = field[index]
		for t = 2, count do
			sum = sum + field[partners[t][index]]
		end
		result[index] = sum / count
	end
	for index = 1, #field do
		field[index] = result[index]
	end
	Symmetry.enforce(grid, field)
end

---Copies one side onto the others, so rounding differences do not add up.
---@param grid WorldgenGrid
---@param field WorldgenField
function Symmetry.enforce(grid, field)
	local partners, count = grid.partners, #grid.symmetry.transforms
	for index = 1, #field do
		local first = index
		for t = 2, count do
			local other = partners[t][index]
			if other < first then
				first = other
			end
		end
		field[index] = field[first]
	end
end

return Symmetry
