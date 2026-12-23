-- Writes uncompressed TGA pictures, which the engine and RmlUi both load.

local Tga = {}

local char = string.char
local floor = math.floor

---@param width integer
---@param height integer
---@param colorAt fun(index: integer): number, number, number, number? Red, green, blue and alpha from 0 to 1; pixels count from 1, row by row from the top.
---@param pause fun() Called after every row.
---@return string bytes
function Tga.encode(width, height, colorAt, pause)
	local function byte(value)
		return value <= 0 and 0 or value >= 1 and 255 or floor(value * 255 + 0.5)
	end
	local TOP_DOWN, ALPHA_BITS = 32, 8
	local rows = {
		char(0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0)
			.. char(width % 256, floor(width / 256), height % 256, floor(height / 256), 32, TOP_DOWN + ALPHA_BITS),
	}
	local index = 0
	for _ = 1, height do
		local pixels = {}
		for i = 1, width do
			index = index + 1
			local red, green, blue, alpha = colorAt(index)
			pixels[i] = char(byte(blue), byte(green), byte(red), byte(alpha or 1))
		end
		rows[#rows + 1] = table.concat(pixels)
		pause()
	end
	return table.concat(rows)
end

return Tga
