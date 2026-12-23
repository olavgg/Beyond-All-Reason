-- Paints one ground square of a generated world from its heights, the masks of ground.lua and noise.

-- gl.TexRect hands its corners over in gl_Vertex
local vertex = [[
#version 420 compatibility

out vec2 squarePart; // 0 to 1 across the square

void main() {
	gl_Position = gl_ModelViewProjectionMatrix * gl_Vertex;
	squarePart = gl_MultiTexCoord0.xy;
}
]]

local fragment = [[
#version 420

uniform sampler2D heightMap;
uniform sampler2D masks; // water runs, tracks, woods, shores
uniform vec2 squareOrigin; // elmos
uniform vec2 squareSize;
uniform vec2 mapSize;

in vec2 squarePart;

out vec4 fragColor;

//CONSTANTS//

const float HEIGHT_SQUARE = 8.0; // elmos between two heights

float hash(vec2 p) {
	vec3 q = fract(vec3(p.xyx) * 0.1031);
	q += dot(q, q.yzx + 33.33);
	return fract((q.x + q.y) * q.z);
}

float noise(vec2 p) {
	vec2 cell = floor(p);
	vec2 f = p - cell;
	f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	return mix(
		mix(hash(cell), hash(cell + vec2(1.0, 0.0)), f.x),
		mix(hash(cell + vec2(0.0, 1.0)), hash(cell + vec2(1.0, 1.0)), f.x),
		f.y
	);
}

// 0 to 1, mostly between 0.3 and 0.7
float fbm(vec2 p, int octaves) {
	float sum = 0.0, amplitude = 0.5, total = 0.0;
	for (int octave = 0; octave < octaves; octave++) {
		sum += noise(p) * amplitude;
		total += amplitude;
		amplitude *= 0.5;
		p = mat2(1.6, 1.2, -1.2, 1.6) * p + 19.7;
	}
	return sum / total;
}

// brightness of a rock wall, with x along the wall and y up
float rockFace(vec2 p) {
	float body = fbm(vec2(p.x / 13.0, p.y / 34.0), 4);
	float gully = 1.0 - abs(2.0 * fbm(vec2(p.x / 31.0, p.y / 150.0) + 5.3, 3) - 1.0);
	return (0.62 + 0.76 * body) * (1.0 - 0.45 * smoothstep(0.82, 1.0, gully));
}

float heightAt(vec2 position) {
	vec2 size = vec2(textureSize(heightMap, 0));
	return texture(heightMap, (position / HEIGHT_SQUARE + 0.5) / size).x;
}

float averageAround(vec2 position, float radius) {
	return 0.125 * (
		heightAt(position + vec2(radius, 0.0)) + heightAt(position - vec2(radius, 0.0)) +
		heightAt(position + vec2(0.0, radius)) + heightAt(position - vec2(0.0, radius)) +
		heightAt(position + vec2(radius, radius) * 0.7) + heightAt(position - vec2(radius, radius) * 0.7) +
		heightAt(position + vec2(radius, -radius) * 0.7) + heightAt(position - vec2(radius, -radius) * 0.7)
	);
}

void main() {
	vec2 position = squareOrigin + squarePart * squareSize;
	vec2 place = position + SEED * 7.0;

	float h = heightAt(position);
	vec2 gradient = vec2(
		heightAt(position + vec2(8.0, 0.0)) - heightAt(position - vec2(8.0, 0.0)),
		heightAt(position + vec2(0.0, 8.0)) - heightAt(position - vec2(0.0, 8.0))
	) / 16.0;
	float slope = length(gradient);
	// positive in hollows, negative on crests
	float nearHollow = (averageAround(position, 28.0) - h) / 28.0;
	float farHollow = (averageAround(position, 110.0) - h) / 110.0;

	vec2 texels = vec2(textureSize(masks, 0));
	vec4 mask = texture(masks, (position / mapSize * (texels - 1.0) + 0.5) / texels);

	float broad = fbm(place / 820.0, 4);
	float medium = fbm(place / 150.0, 4);
	float fine = fbm(place / 21.0, 4);
	float grain = noise(place / 1.7) * 0.6 + noise(place / 3.9) * 0.4;
	float tufts = fbm(place / 6.5, 3);

	// soil and plants
	vec3 soil = mix(GROUND, GROUND_ALT, smoothstep(0.4, 0.6, broad * 0.5 + medium * 0.35 + fine * 0.15));
	float dryness = smoothstep(0.3, 0.9, h / HIGHEST + (medium - 0.5) * 0.4) * 0.6;
	dryness += clamp(-farHollow * 2.2, 0.0, 0.4) + smoothstep(0.55, 0.72, fine) * 0.25;
	soil = mix(soil, DRY, clamp(dryness, 0.0, 0.85));
	float moisture = smoothstep(0.25, 0.9, mask.r + (fine - 0.5) * 0.3) * 0.75 + clamp(farHollow * 1.6, 0.0, 0.35);
	soil = mix(soil, MOIST, clamp(moisture, 0.0, 0.85));
	soil = mix(soil, FOREST, smoothstep(0.1, 0.8, mask.b + (fine - 0.5) * 0.5) * 0.85);
	soil *= 0.8 + 0.4 * fine;
	soil *= 0.8 + 0.4 * tufts;
	soil *= 0.9 + 0.2 * grain;

	// rock, layered and cut by gullies that run down the slope
	float level = h * 0.055 + (medium - 0.5) * 2.4 + (fine - 0.5) * 0.7;
	float bands = noise(vec2(level, 3.7)) * 0.65 + noise(vec2(level * 3.1, 9.1)) * 0.35;
	float facing = smoothstep(0.35, 0.65, abs(gradient.y) / (abs(gradient.x) + abs(gradient.y) + 0.0001));
	float face = mix(rockFace(vec2(place.y, h)), rockFace(vec2(place.x, h)), facing);
	float blotches = fbm(place / 46.0, 4);
	vec3 rock = mix(ROCK, ROCK_ALT, smoothstep(0.32, 0.68, mix(blotches, bands, LAYERS * 0.75)));
	rock *= mix(0.62 + 0.76 * fine, face, smoothstep(0.35, 0.8, slope));
	rock *= 0.8 + 0.4 * tufts;
	rock *= 0.92 + 0.16 * grain;

	float ragged = (fine - 0.5) * 0.34 + (medium - 0.5) * 0.24;
	float scree = smoothstep(0.24, 0.42, slope + ragged) * (0.35 + 0.65 * smoothstep(0.45, 0.6, noise(place / 5.0)));
	vec3 colour = mix(soil, mix(soil, rock, 0.6), scree);
	float rockiness = smoothstep(0.44, 0.62, slope + ragged);
	colour = mix(colour, rock, rockiness);

	float snow = smoothstep(-45.0, 45.0, h - SNOW_HEIGHT + (medium - 0.5) * 190.0 + (fine - 0.5) * 60.0);
	snow *= 1.0 - smoothstep(0.42, 0.66, slope + ragged * 0.7);
	colour = mix(colour, SNOW * (0.93 + 0.1 * fine), snow * 0.95);

	// tracks and start areas
	float track = smoothstep(0.24, 0.72, mask.g + (fine - 0.5) * 0.5 + (medium - 0.5) * 0.45);
	vec3 dirt = TRACK * (0.78 + 0.34 * fine) * (0.9 + 0.2 * grain);
	dirt *= 1.0 - 0.16 * smoothstep(0.5, 0.75, fbm(place / 60.0, 3));
	colour = mix(colour, dirt, track * (1.0 - rockiness) * 0.86);

	// shore and sea floor
	float shoreHeight = h + (medium - 0.5) * 16.0 + (fine - 0.5) * 5.0;
	vec3 sand = SHORE * (0.9 + 0.14 * fine) * (0.95 + 0.1 * grain);
	sand *= mix(0.74, 1.0, smoothstep(-1.0, 5.0, h + (fine - 0.5) * 3.0));
	float beach = (1.0 - smoothstep(4.0, 17.0, shoreHeight)) * smoothstep(0.35, 0.65, mask.a + (medium - 0.5) * 0.5);
	colour = mix(colour, sand, beach * (1.0 - rockiness * 0.75));
	if (h < 2.0) {
		vec3 bed = mix(SEABED, DEEP, smoothstep(40.0, 230.0, -h));
		bed *= 0.82 + 0.36 * fbm(place / 90.0, 4);
		colour = mix(colour, bed, smoothstep(0.0, 42.0, -h + (medium - 0.5) * 16.0));
	}

	// hollows get less light from the sky
	colour *= clamp(1.0 - max(nearHollow, 0.0) * 0.9 - max(farHollow, 0.0) * 0.55, 0.62, 1.0);
	colour *= 1.0 + clamp(-nearHollow * 0.5, 0.0, 0.14);

	fragColor = vec4(clamp(colour, 0.0, 1.0), 1.0);
}
]]

return { vertex = vertex, fragment = fragment }
