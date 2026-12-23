if not RmlUi then
	return
end

local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "Map Mirror UI",
		desc = "Window that makes one side of the open map from the other",
		author = "olav",
		date = "2026",
		license = "GNU GPL, v2 or later",
		layer = 1000006,
		enabled = false,
	}
end

local MapTransform = VFS.Include("luaui/Include/map_transform.lua")

local MODEL_NAME = "map_mirror_model"
local RML_PATH = "modules/mapmirror/rml_widgets/gui_map_mirror/gui_map_mirror.rml"

-- in rows, as on the minimap; the middle of the pad stays empty
local SIDES = { "nw", "n", "ne", "w", "", "e", "sw", "s", "se" }
local CORNERS = { nw = true, ne = true, sw = true, se = true }
local COPIES = { "mirror", "turn" }
local TEXTS = { "copies", "keep", "restarts", "squareOnly", "stripes", "takeBackNote", "title", "wait" }

local IS_SQUARE = Game.mapSizeX == Game.mapSizeZ
local STRIPES = 24 -- lines across the longer side of the map
local STRIPE_STEP = 32 -- elmos between two points of a line
local STRIPE_LIFT = 4 -- elmos above the ground
local STRIPE_INTERVAL = 1 -- seconds until the lines follow the ground again

local context, document ---@type table?, table?
local dm ---@type table
local stripeList ---@type integer?
local stripesAt = 0 ---@type number
local runningStage ---@type string?

local function text(key)
	return BAR.I18N("ui.mapMirror." .. key)
end

local function setField(key, value)
	if dm[key] ~= value then
		dm[key] = value
	end
end

----------------------------------------------------------------
-- Stripes over the side that is replaced
----------------------------------------------------------------

local function dropStripes()
	if stripeList then
		gl.DeleteList(stripeList)
		stripeList = nil
	end
end

local function groundLine(x0, z0, x1, z1)
	local steps = math.ceil(math.distance2d(x0, z0, x1, z1) / STRIPE_STEP)
	for step = 0, steps do
		local x, z = math.mix(x0, x1, step / steps), math.mix(z0, z1, step / steps)
		gl.Vertex(x, math.max(Spring.GetGroundHeight(x, z), 0) + STRIPE_LIFT, z)
	end
end

local function drawStripes(side)
	local sizeX, sizeZ = Game.mapSizeX, Game.mapSizeZ
	local spacing = math.max(sizeX, sizeZ) / STRIPES
	for index = 0, STRIPES do
		local x0, z0, x1, z1 = MapTransform.lineInReplaced(side, index * spacing, sizeX, sizeZ)
		if x0 then
			gl.LineWidth(index == 0 and 4 or 1.5)
			gl.Color(0.99, 0.75, 0.3, index == 0 and 1 or 0.5)
			gl.BeginEnd(GL.LINE_STRIP, groundLine, x0, z0, x1, z1)
		end
	end
	gl.LineWidth(1)
	gl.Color(1, 1, 1, 1)
end

----------------------------------------------------------------
-- Window
----------------------------------------------------------------

local function showArmed(armed)
	dm.armed = armed
	setField("applyText", text(armed == "mirror" and "confirm" or "apply"))
	setField("takeBackText", text(armed == "takeBack" and "confirmTakeBack" or "takeBack"))
end

local function canWork()
	return WG.MapTransform ~= nil and WG.MapProject ~= nil
end

local function setOpen(open)
	if not dm then
		return
	end
	if open and not canWork() then
		Spring.Echo("[Map Mirror] Needs the widgets Map Transform and Map Project. Switch them on in the widget list.")
		return
	end
	dm.open = open
	dropStripes()
	if open then
		dm.failure = ""
		dm.restarts = not WG.MapTransform.isCanvas()
		showArmed("")
	end
end

local function chooseSide(_, id)
	if id == "" or (CORNERS[id] and not IS_SQUARE) then
		return
	end
	dm.side = id
	showArmed("")
	dropStripes()
end

local function chooseCopy(_, id)
	dm.copy = id
	dm.copyNote = text("copyNote." .. id)
	showArmed("")
end

-- Both buttons replace ground that undo cannot bring back, so they take a second click.
local function press(_, action)
	if dm.armed ~= action then
		showArmed(action)
		return
	end
	showArmed("")
	if not canWork() then
		return
	end
	local accepted, reason, key
	if action == "mirror" then
		accepted, reason, key = WG.MapTransform.mirror(dm.side, dm.copy)
	else
		accepted, reason, key = WG.MapTransform.takeBack()
	end
	if accepted then
		dm.failure = ""
		return
	end
	Spring.Echo("[Map Mirror] Not started: " .. tostring(reason))
	dm.failure = text("failures." .. (key or "stopped"))
end

---@return string? stage `nil` when nothing is running.
---@return number? done 0 to 1, over all stages.
local function getProgress()
	local phase, phases = WG.MapProject.loadProgress()
	if phase then
		return "place", math.mix(0.5, 1, phase / phases)
	end
	local step, steps = WG.MapTransform.progress()
	if not step then
		return nil
	end
	local saved, saves = WG.MapProject.saveProgress()
	if saved then
		return "save", 0.3 * saved / saves
	end
	return "copy", math.mix(0.3, 0.5, step / steps)
end

---@param lastStage string?
---@return string failure Empty when all went well.
local function getOutcome(lastStage)
	-- while the map is rebuilt, a failure on record is from an earlier mirror
	if lastStage ~= "place" and WG.MapTransform.lastFailure() then
		return text("failures.stopped")
	end
	return WG.MapProject.lastLoadProblems() and text("failures.incomplete") or ""
end

----------------------------------------------------------------
-- Callins
----------------------------------------------------------------

local function buildTexts()
	local texts = {}
	for _, key in ipairs(TEXTS) do
		texts[key] = text(key)
	end
	return texts
end

local function namedItems(ids, key)
	local items = {}
	for index, id in ipairs(ids) do
		items[index] = {
			id = id,
			name = id ~= "" and text(key .. "." .. id) or "",
			off = id == "" or (CORNERS[id] and not IS_SQUARE) or false,
		}
	end
	return items
end

function widget:Initialize()
	context = RmlUi.GetContext("shared")
	dm = context
		and context:OpenDataModel(MODEL_NAME, {
			open = false,
			text = buildTexts(),
			sides = namedItems(SIDES, "side"),
			side = "w",
			copies = namedItems(COPIES, "copy"),
			copy = COPIES[1],
			copyNote = text("copyNote." .. COPIES[1]),
			isSquare = IS_SQUARE,
			restarts = false,
			armed = "",
			applyText = text("apply"),
			takeBackText = text("takeBack"),
			canTakeBack = false,
			busy = false,
			progress = 0,
			stage = "",
			failure = "",
			close = function()
				setOpen(false)
			end,
			chooseSide = chooseSide,
			chooseCopy = chooseCopy,
			press = press,
		}, self)
	document = dm and context:LoadDocument(RML_PATH, widget)
	if not document then
		widgetHandler:RemoveWidget()
		return
	end
	document:Show()
	WG.MapMirrorUI = { setOpen = setOpen }
end

function widget:Update()
	if not dm.open then
		return
	end
	if not canWork() then
		setField("busy", false)
		setOpen(false)
		return
	end
	local stage, done = getProgress()
	if dm.busy and not stage then
		dm.failure = getOutcome(runningStage)
	end
	runningStage = stage
	setField("busy", stage ~= nil)
	if stage then
		setField("stage", text("stages." .. stage))
		setField("progress", math.floor(done * 100))
	end
	setField("canTakeBack", WG.MapTransform.canTakeBack())
end

function widget:DrawWorldPreUnit()
	if not dm.open or dm.busy then
		return
	end
	if os.clock() > stripesAt then
		dropStripes()
	end
	if not stripeList then
		stripeList = gl.CreateList(drawStripes, dm.side)
		stripesAt = os.clock() + STRIPE_INTERVAL
	end
	gl.DepthTest(true)
	gl.CallList(stripeList)
	gl.DepthTest(false)
end

function widget:RecvLuaMsg(message)
	if not document then
		return
	end
	if message:sub(1, 19) == "LobbyOverlayActive0" then
		document:Show()
	elseif message:sub(1, 19) == "LobbyOverlayActive1" then
		document:Hide()
	end
end

function widget:LanguageChanged()
	dm.text = buildTexts()
	dm.sides = namedItems(SIDES, "side")
	dm.copies = namedItems(COPIES, "copy")
	dm.copyNote = text("copyNote." .. dm.copy)
	showArmed("")
end

function widget:Shutdown()
	dropStripes()
	if document then
		document:Close()
		document = nil
	end
	if context and dm then
		context:RemoveDataModel(MODEL_NAME)
	end
	WG.MapMirrorUI = nil
end
