local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "Map Editor Minimap",
		desc = "Keeps the picture of the minimap in step with the painted ground",
		author = "olav",
		date = "2026",
		license = "GNU GPL, v2 or later",
		layer = 1000001,
		enabled = false,
	}
end

local SIZE = 1024 -- pixels along each side, as in a map file
local MAP_SQUARE = 1024 -- elmos per ground texture square
local CALM = 0.4 -- seconds without a change before the picture is drawn again

local picture ---@type string? What the minimap shows.
local original ---@type string? What it showed before anything was painted.
local shownVersion = 0
local seenVersion = 0
local changedAt ---@type number?

local function createPicture()
	return gl.CreateTexture(SIZE, SIZE, {
		border = false,
		min_filter = GL.LINEAR_MIPMAP_LINEAR,
		mag_filter = GL.LINEAR,
		wrap_s = GL.CLAMP_TO_EDGE,
		wrap_t = GL.CLAMP_TO_EDGE,
		fbo = true,
		format = GL.RGBA8,
	})
end

local function drawTexture(texture, left, top, right, bottom)
	if gl.Texture(0, texture) then
		gl.TexRect(left, top, right, bottom, 0, 0, 1, 1)
	end
	gl.Texture(0, false)
end

---Draws the ground as it is, for the minimap and for a map file. Only for draw callins.
---@return string? texture
local function draw()
	if not picture then
		original, picture = createPicture(), createPicture()
		if not (original and picture) then
			return nil
		end
		gl.RenderToTexture(original, function()
			gl.Blending(false)
			drawTexture("$minimap", -1, -1, 1, 1)
			gl.Blending(true)
		end)
	end

	local painter = WG.DiffusePainter
	gl.RenderToTexture(picture, function()
		gl.Blending(false)
		gl.Color(1, 1, 1, 1)
		drawTexture(original, -1, -1, 1, 1)
		local width, height = 2 * MAP_SQUARE / Game.mapSizeX, 2 * MAP_SQUARE / Game.mapSizeZ
		for squareZ = 0, Game.mapSizeZ / MAP_SQUARE - 1 do
			for squareX = 0, Game.mapSizeX / MAP_SQUARE - 1 do
				local texture = painter and painter.getSquareTexture(squareX, squareZ)
				if texture then
					local left, top = squareX * width - 1, squareZ * height - 1
					drawTexture(texture, left, top, left + width, top + height)
				end
			end
		end
		gl.Blending(true)
	end)
	gl.GenerateMipmap(picture)
	shownVersion = painter and painter.getGroundVersion() or 0
	return picture
end

function widget:Initialize()
	WG.EditorMinimap = { draw = draw }
end

function widget:DrawGenesis()
	local version = WG.DiffusePainter and WG.DiffusePainter.getGroundVersion() or 0
	if version ~= seenVersion then
		seenVersion, changedAt = version, os.clock()
	elseif changedAt and os.clock() - changedAt > CALM then
		changedAt = nil
		if version ~= shownVersion and draw() then
			Spring.SetMapShadingTexture("$minimap", picture)
		end
	end
end

function widget:Shutdown()
	WG.EditorMinimap = nil
	if picture then
		Spring.SetMapShadingTexture("$minimap", "")
		gl.DeleteTexture(picture)
	end
	if original then
		gl.DeleteTexture(original)
	end
end
