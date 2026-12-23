-- Seeded random numbers and gradient noise for the world generator.
--
-- Every integer stays below 2^24, so the engine's float32 Lua and a stock Lua with doubles
-- draw the same numbers and a seed gives the same world everywhere.

local Noise = {}

local floor = math.floor
local abs = math.abs
local sqrt = math.sqrt
local cos = math.cos
local sin = math.sin

local TWO_PI = 2 * math.pi
local PERIOD = 256
-- Perlin noise of unit gradients stays within 1/sqrt(2)
local GRADIENT_GAIN = 1.4142135

---Wichmann-Hill generator.
---@param seed integer
---@return fun(): number random Numbers in [0, 1).
function Noise.newRandom(seed)
	local a = seed % 30268 + 1
	local b = floor(seed / 7) % 30306 + 1
	local c = floor(seed / 131) % 30322 + 1

	local function random()
		a = (a * 171) % 30269
		b = (b * 172) % 30307
		c = (c * 170) % 30323
		local sum = a / 30269 + b / 30307 + c / 30323
		return sum - floor(sum)
	end

	-- neighbouring seeds start out alike
	for _ = 1, 8 do
		random()
	end
	return random
end

---Gradient noise that repeats after 256 cells.
---@param seed integer
---@return fun(x: number, y: number): number noise Values in about [-1, 1].
function Noise.newNoise(seed)
	local random = Noise.newRandom(seed)
	local permutation, gradientX, gradientY = {}, {}, {}
	for i = 0, PERIOD - 1 do
		permutation[i] = i
		local angle = random() * TWO_PI
		gradientX[i] = cos(angle) * GRADIENT_GAIN
		gradientY[i] = sin(angle) * GRADIENT_GAIN
	end
	for i = PERIOD - 1, 1, -1 do
		local j = floor(random() * (i + 1))
		permutation[i], permutation[j] = permutation[j], permutation[i]
	end
	for i = 0, PERIOD do
		permutation[PERIOD + i] = permutation[i % PERIOD]
	end

	return function(x, y)
		local cellX, cellY = floor(x), floor(y)
		local fx, fy = x - cellX, y - cellY
		cellX, cellY = cellX % PERIOD, cellY % PERIOD
		local left, right = permutation[cellX] + cellY, permutation[cellX + 1] + cellY
		local g00, g01 = permutation[left], permutation[left + 1]
		local g10, g11 = permutation[right], permutation[right + 1]
		local u = fx * fx * fx * (fx * (fx * 6 - 15) + 10)
		local v = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
		local n00 = gradientX[g00] * fx + gradientY[g00] * fy
		local n10 = gradientX[g10] * (fx - 1) + gradientY[g10] * fy
		local n01 = gradientX[g01] * fx + gradientY[g01] * (fy - 1)
		local n11 = gradientX[g11] * (fx - 1) + gradientY[g11] * (fy - 1)
		local low = n00 + (n10 - n00) * u
		local high = n01 + (n11 - n01) * u
		return low + (high - low) * v
	end
end

---Octaves of noise summed up: rolling, cloud-like shapes.
---@param noise fun(x: number, y: number): number
---@param x number
---@param y number
---@param octaves integer
---@param gain number How much weaker each finer octave is.
---@return number value About [-1, 1], most of it within [-0.6, 0.6].
function Noise.fbm(noise, x, y, octaves, gain)
	local sum, amplitude, total = 0, 1, 0 ---@type number, number, number
	for octave = 1, octaves do
		sum = sum + noise(x + octave * 17.3, y - octave * 9.1) * amplitude
		total = total + amplitude
		amplitude = amplitude * gain
		x, y = x * 2.03, y * 2.03
	end
	return sum / total
end

---Octaves of folded noise: sharp crests with smooth flanks between them, like mountain ranges.
---@param noise fun(x: number, y: number): number
---@param x number
---@param y number
---@param octaves integer
---@param gain number
---@return number value [0, 1], 1 on the crests.
function Noise.ridged(noise, x, y, octaves, gain)
	local sum, amplitude, total, weight = 0, 1, 0, 1 ---@type number, number, number, number
	for octave = 1, octaves do
		local crest = 1 - abs(noise(x + octave * 23.7, y + octave * 5.9))
		crest = crest * crest * weight
		sum = sum + crest * amplitude
		total = total + amplitude
		-- detail gathers on the crests, valley floors stay smooth
		weight = crest * 1.6
		if weight > 1 then
			weight = 1
		end
		amplitude = amplitude * gain
		x, y = x * 2.07, y * 2.07
	end
	return sum / total
end

function Noise.clamp(value, low, high)
	if value < low then
		return low
	elseif value > high then
		return high
	end
	return value
end

function Noise.lerp(from, to, t)
	return from + (to - from) * t
end

function Noise.smoothstep(low, high, value)
	local t = (value - low) / (high - low)
	if t <= 0 then
		return 0
	elseif t >= 1 then
		return 1
	end
	return t * t * (3 - 2 * t)
end

function Noise.length(x, y)
	return sqrt(x * x + y * y)
end

return Noise
