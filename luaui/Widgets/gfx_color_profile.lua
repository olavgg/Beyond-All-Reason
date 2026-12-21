local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "Color Profile",
		desc = "Applies selectable real-time world color grading profiles (Default, Vibrant, Cinematic, Crisp Tactical, Warm Retro).",
		author = "BAR Contributors",
		date = "2026",
		license = "GNU GPL, v2 or later",
		layer = 199900,
		enabled = true,
	}
end

local spEcho = Spring.Echo
local spGetConfigInt = Spring.GetConfigInt
local spSetConfigInt = Spring.SetConfigInt
local spGetViewGeometry = Spring.GetViewGeometry

local glTexture = gl.Texture
local glBlending = gl.Blending
local GL_TRIANGLES = GL.TRIANGLES

---@class ColorProfileParams
---@field name string
---@field exposure number
---@field shadowLift number
---@field gamma number
---@field contrast number
---@field sCurve number
---@field saturation number
---@field vibrance number
---@field colorBalance number[]
---@field shadowTint number[]
---@field highlightTint number[]

---@type ColorProfileParams[]
local PROFILES = {
	[1] = {
		name = "Default",
		exposure = 1.0,
		shadowLift = 0.0,
		gamma = 1.0,
		contrast = 1.0,
		sCurve = 0.0,
		saturation = 1.0,
		vibrance = 0.0,
		colorBalance = { 1.0, 1.0, 1.0 },
		shadowTint = { 1.0, 1.0, 1.0 },
		highlightTint = { 1.0, 1.0, 1.0 },
	},
	[2] = {
		name = "Vibrant",
		exposure = 1.03,
		shadowLift = 0.008,
		gamma = 0.98,
		contrast = 1.06,
		sCurve = 0.10,
		saturation = 1.12,
		vibrance = 0.28,
		colorBalance = { 1.01, 1.00, 1.02 },
		shadowTint = { 0.97, 0.99, 1.04 },
		highlightTint = { 1.03, 1.01, 0.98 },
	},
	[3] = {
		name = "Cinematic",
		exposure = 1.00,
		shadowLift = 0.0,
		gamma = 1.02,
		contrast = 1.08,
		sCurve = 0.26,
		saturation = 0.94,
		vibrance = 0.10,
		colorBalance = { 1.01, 0.99, 0.98 },
		shadowTint = { 0.84, 0.96, 1.14 },
		highlightTint = { 1.10, 1.02, 0.88 },
	},
	[4] = {
		name = "Crisp Tactical",
		exposure = 1.04,
		shadowLift = 0.032,
		gamma = 0.96,
		contrast = 1.10,
		sCurve = 0.06,
		saturation = 1.06,
		vibrance = 0.16,
		colorBalance = { 0.97, 1.01, 1.04 },
		shadowTint = { 0.98, 1.00, 1.04 },
		highlightTint = { 1.00, 1.01, 1.02 },
	},
	[5] = {
		name = "Warm Retro",
		exposure = 1.02,
		shadowLift = 0.022,
		gamma = 1.00,
		contrast = 1.02,
		sCurve = 0.14,
		saturation = 0.88,
		vibrance = 0.08,
		colorBalance = { 1.07, 1.01, 0.89 },
		shadowTint = { 1.02, 0.97, 0.90 },
		highlightTint = { 1.12, 1.03, 0.85 },
	},
}

local activeProfile = 1
local uniformsDirty = true

local vsColorProfile = [[
#version 420
const vec2 vertices[3] = vec2[3](vec2(-1.0, -1.0), vec2(3.0, -1.0), vec2(-1.0, 3.0));

void main() {
	gl_Position = vec4(vertices[gl_VertexID], 0.0, 1.0);
}
]]

local fsColorProfile = [[
#version 420

uniform sampler2D screenCopyTex;
uniform ivec2 viewPos;
uniform vec4 toneParams; // x = exposure, y = shadowLift, z = gamma, w = contrast
uniform vec4 curveSatParams; // x = sCurve, y = saturation, z = vibrance
uniform vec3 colorBalance;
uniform vec3 shadowTint;
uniform vec3 highlightTint;

out vec4 fragColor;

void main() {
	vec3 col = texelFetch(screenCopyTex, ivec2(gl_FragCoord.xy) - viewPos, 0).rgb;

	col = max(col * toneParams.x + toneParams.y * (1.0 - col), vec3(0.0));
	col = pow(clamp(col, 0.0, 1.0), vec3(toneParams.z));

	vec3 sCurved = col * col * (3.0 - 2.0 * col);
	col = mix(col, sCurved, curveSatParams.x);
	col = clamp((col - 0.5) * toneParams.w + 0.5, 0.0, 1.0);

	float luma = dot(col, vec3(0.2126, 0.7152, 0.0722));
	float shadowWeight = pow(1.0 - clamp(luma, 0.0, 1.0), 2.0);
	float highlightWeight = pow(clamp(luma, 0.0, 1.0), 1.6);
	col *= mix(vec3(1.0), shadowTint, shadowWeight);
	col *= mix(vec3(1.0), highlightTint, highlightWeight);
	col *= colorBalance;

	float maxChan = max(col.r, max(col.g, col.b));
	float minChan = min(col.r, min(col.g, col.b));
	float satMask = 1.0 - clamp(maxChan - minChan, 0.0, 1.0);
	float effSat = curveSatParams.y + curveSatParams.z * satMask;
	float lumaFinal = dot(col, vec3(0.2126, 0.7152, 0.0722));
	col = mix(vec3(lumaFinal), col, effSat);

	fragColor = vec4(clamp(col, 0.0, 1.0), 1.0);
}
]]

local LuaShader = gl.LuaShader
local profileShader ---@type LuaShader?
local fullTexQuad ---@type VAO?
local fullTexQuadBuffers = {}

-- Attach all three VBO kinds so engines without keep-partial VAO reuse do not rebuild every draw.
local function CreateTriangleVAO()
	local vao = gl.GetVAO()
	local vertexVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	local indexVBO = gl.GetVBO(GL.ELEMENT_ARRAY_BUFFER, false)
	local instanceVBO = gl.GetVBO(GL.ARRAY_BUFFER, false)
	if not (vao and vertexVBO and indexVBO and instanceVBO) then
		return nil
	end
	vertexVBO:Define(3, { { id = 0, name = "unused", size = 1 } })
	vertexVBO:Upload({ 0, 0, 0 })
	indexVBO:Define(3)
	indexVBO:Upload({ 0, 1, 2 })
	instanceVBO:Define(1, { { id = 1, name = "unusedInstance", size = 1 } })
	instanceVBO:Upload({ 0 })
	vao:AttachVertexBuffer(vertexVBO)
	vao:AttachIndexBuffer(indexVBO)
	vao:AttachInstanceBuffer(instanceVBO)
	fullTexQuadBuffers = { vertexVBO, indexVBO, instanceVBO }
	return vao
end

local function clampProfile(index)
	local num = tonumber(index) or 1
	num = math.floor(num + 0.5)
	if num < 1 then
		return 1
	elseif num > #PROFILES then
		return #PROFILES
	end
	return num
end

local function UpdateCallInState()
	if activeProfile == 1 then
		widgetHandler:RemoveCallIn("DrawScreenEffects")
	else
		widgetHandler:UpdateCallIn("DrawScreenEffects")
	end
	uniformsDirty = true
end

local function SetProfile(index, persist)
	activeProfile = clampProfile(index)
	if persist then
		spSetConfigInt("ColorProfile", activeProfile)
	end
	UpdateCallInState()
end

local function UploadUniforms()
	uniformsDirty = false
	local _, _, vpx, vpy = spGetViewGeometry()
	local profile = PROFILES[activeProfile] or PROFILES[1]

	profileShader:SetUniformInt("viewPos", vpx, vpy)
	profileShader:SetUniform("toneParams", profile.exposure, profile.shadowLift, profile.gamma, profile.contrast)
	profileShader:SetUniform("curveSatParams", profile.sCurve, profile.saturation, profile.vibrance, 0.0)
	profileShader:SetUniform("colorBalance", profile.colorBalance[1], profile.colorBalance[2], profile.colorBalance[3])
	profileShader:SetUniform("shadowTint", profile.shadowTint[1], profile.shadowTint[2], profile.shadowTint[3])
	profileShader:SetUniform(
		"highlightTint",
		profile.highlightTint[1],
		profile.highlightTint[2],
		profile.highlightTint[3]
	)
end

local function colorProfileCmd(_, line)
	local arg = tonumber(line)
	if arg then
		SetProfile(arg, true)
		spEcho("Color Profile set to " .. tostring(activeProfile) .. " (" .. PROFILES[activeProfile].name .. ")")
		return true
	end
	spEcho("Usage: /luaui colorprofile <1-" .. tostring(#PROFILES) .. ">")
	return true
end

function widget:Initialize()
	if gl.CreateShader == nil or LuaShader == nil then
		widgetHandler:RemoveWidget()
		return
	end

	profileShader = LuaShader({
		vertex = vsColorProfile,
		fragment = fsColorProfile,
		uniformInt = {
			screenCopyTex = 0,
		},
	}, ": Color Profile")

	if not profileShader:Initialize() then
		spEcho("Color Profile: failed to compile shader, removing widget")
		widgetHandler:RemoveWidget()
		return
	end

	local vao = CreateTriangleVAO()
	if vao == nil then
		widgetHandler:RemoveWidget()
		return
	end
	fullTexQuad = vao

	local cfg = spGetConfigInt("ColorProfile", 0)
	if cfg > 0 then
		activeProfile = clampProfile(cfg)
	else
		activeProfile = clampProfile(activeProfile)
	end
	widgetHandler:AddAction("colorprofile", colorProfileCmd, nil, "t")
	UpdateCallInState()

	WG.colorProfile = {
		setProfile = function(index)
			SetProfile(index, true)
		end,
		getProfile = function()
			return activeProfile
		end,
		getProfileCount = function()
			return #PROFILES
		end,
	}
end

function widget:Shutdown()
	widgetHandler:RemoveAction("colorprofile", "t")
	WG.colorProfile = nil
	if profileShader then
		profileShader:Finalize()
		profileShader = nil
	end
	if fullTexQuad then
		fullTexQuad:Delete()
		fullTexQuad = nil
	end
	for _, vbo in ipairs(fullTexQuadBuffers) do
		vbo:Delete()
	end
	fullTexQuadBuffers = {}
end

function widget:ViewResize()
	uniformsDirty = true
end

function widget:DrawScreenEffects()
	if activeProfile == 1 then
		return
	end
	local screenCopyManager = WG.screencopymanager ---@type table?
	if not screenCopyManager then
		return
	end
	local screenCopyTex = screenCopyManager.GetScreenCopy()
	if screenCopyTex == nil then
		return
	end
	glTexture(0, screenCopyTex)
	glBlending(false)
	profileShader:Activate()
	if uniformsDirty then
		UploadUniforms()
	end
	fullTexQuad:DrawArrays(GL_TRIANGLES, 3)
	profileShader:Deactivate()
	glBlending("alpha")
	glTexture(0, false)
	screenCopyManager.InvalidateScreenCopy()
end

function widget:GetConfigData()
	return { profile = activeProfile }
end

function widget:SetConfigData(data)
	if type(data) == "table" and data.profile ~= nil then
		-- Prefer Spring config if explicitly configured, otherwise restore saved widget config.
		local cfg = spGetConfigInt("ColorProfile", 0)
		activeProfile = clampProfile(cfg > 0 and cfg or data.profile)
	end
end
