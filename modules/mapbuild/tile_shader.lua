-- Compresses a 1024 x 1024 picture with mipmaps to DXT1 on the graphics card. Every pixel drawn is four bytes of the file,
-- in the order of a BMP: blue, green, red, alpha.

local TileShader = {}

---Pixels to draw for one ground picture: 1024 tiles of 680 bytes.
TileShader.TILES = { width = 680, height = 256 }
---Pixels to draw for the minimap. The file ends before the last row does.
TileShader.MINIMAP = { width = 1024, height = 171 }

-- gl.TexRect hands its corners over in gl_Vertex
TileShader.vertex = [[
#version 420 compatibility

void main() {
	gl_Position = gl_Vertex;
}
]]

local fragment = [[
#version 420

uniform sampler2D picture;

out vec4 fragColor;

const int WIDTH = //WIDTH//;
const int AXIS_STEPS = 6;

// where the pixels of a block are in the picture, for the block with this number in the file
ivec2 findBlock(int block, out int level) {
//LAYOUT//
}

vec3 expand(ivec3 colour) {
	return vec3((colour.r << 3) | (colour.r >> 2), (colour.g << 2) | (colour.g >> 4), (colour.b << 3) | (colour.b >> 2));
}

ivec3 reduce(vec3 colour) {
	return ivec3(clamp(colour, 0.0, 255.0) * vec3(31.0, 63.0, 31.0) / 255.0 + 0.5);
}

int pack565(ivec3 colour) {
	return (colour.r << 11) | (colour.g << 5) | colour.b;
}

void main() {
	ivec2 pixel = ivec2(gl_FragCoord.xy);
	int word = pixel.y * WIDTH + pixel.x;
	int level;
	ivec2 origin = findBlock(word / 2, level);

	vec3 colours[16];
	vec3 mean = vec3(0.0);
	for (int i = 0; i < 16; i++) {
		colours[i] = texelFetch(picture, origin + ivec2(i & 3, i >> 2), level).rgb * 255.0;
		mean += colours[i] / 16.0;
	}

	// the line through the colours along which they differ most
	mat3 spread = mat3(0.0);
	for (int i = 0; i < 16; i++) {
		vec3 d = colours[i] - mean;
		spread += mat3(d * d.r, d * d.g, d * d.b);
	}
	vec3 axis = vec3(0.577);
	for (int i = 0; i < AXIS_STEPS; i++) {
		vec3 next = spread * axis;
		float size = length(next);
		axis = size > 1e-4 ? next / size : vec3(0.577);
	}
	float lowest = 1e9, highest = -1e9;
	for (int i = 0; i < 16; i++) {
		float along = dot(colours[i] - mean, axis);
		lowest = min(lowest, along);
		highest = max(highest, along);
	}
	// ends a little inside the range leave smaller errors for the pixels in between
	float inset = (highest - lowest) / 32.0;
	ivec3 end0 = reduce(mean + axis * (highest - inset));
	ivec3 end1 = reduce(mean + axis * (lowest + inset));
	int code0 = pack565(end0), code1 = pack565(end1);
	// the first end has to be the larger number, otherwise the block has only three colours
	if (code0 < code1) {
		int code = code0; code0 = code1; code1 = code;
		ivec3 end = end0; end0 = end1; end1 = end;
	}

	ivec4 bytes;
	if ((word & 1) == 0) {
		bytes = ivec4(code0 & 255, code0 >> 8, code1 & 255, code1 >> 8);
	} else {
		vec3 c0 = expand(end0), c1 = expand(end1);
		vec3 c2 = (2.0 * c0 + c1) / 3.0, c3 = (c0 + 2.0 * c1) / 3.0;
		bytes = ivec4(0);
		for (int i = 0; i < 16 && code0 != code1; i++) {
			vec4 errors = vec4(
				dot(colours[i] - c0, colours[i] - c0), dot(colours[i] - c1, colours[i] - c1),
				dot(colours[i] - c2, colours[i] - c2), dot(colours[i] - c3, colours[i] - c3)
			);
			float best = min(min(errors.x, errors.y), min(errors.z, errors.w));
			int index = errors.x == best ? 0 : errors.y == best ? 1 : errors.z == best ? 2 : 3;
			bytes[i >> 2] |= index << (2 * (i & 3));
		}
	}
	fragColor = vec4(bytes.zyxw) / 255.0;
}
]]

-- 32 x 32 tiles, each with its blocks in the sizes 32, 16, 8 and 4
local TILE_LAYOUT = [[
	int tile = block / 85;
	block -= tile * 85;
	int side = 8;
	level = 0;
	while (block >= side * side) {
		block -= side * side;
		side /= 2;
		level++;
	}
	return ivec2(tile % 32, tile / 32) * (32 >> level) + ivec2(block % side, block / side) * 4;
]]

-- the whole picture in nine sizes, 1024 down to 4
local MINIMAP_LAYOUT = [[
	int side = 256;
	level = 0;
	while (level < 8 && block >= side * side) {
		block -= side * side;
		side /= 2;
		level++;
	}
	return ivec2(block % side, min(block / side, side - 1)) * 4;
]]

---@param target {width: integer, height: integer} `TileShader.TILES` or `TileShader.MINIMAP`.
---@return string fragment
function TileShader.fragment(target)
	local layout = target == TileShader.TILES and TILE_LAYOUT or MINIMAP_LAYOUT
	local parts = { WIDTH = tostring(target.width), LAYOUT = layout }
	return (fragment:gsub("//(%u+)//", parts))
end

return TileShader
