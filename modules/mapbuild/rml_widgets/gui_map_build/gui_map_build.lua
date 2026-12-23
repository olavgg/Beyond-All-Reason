if not RmlUi then
	return
end

local widget = widget ---@type Widget

function widget:GetInfo()
	return {
		name = "Map Builder UI",
		desc = "Window that checks the open map and starts a game on it",
		author = "olav",
		date = "2026",
		license = "GNU GPL, v2 or later",
		layer = 1000005,
		enabled = false,
	}
end

local MODEL_NAME = "map_build_model"
local RML_PATH = "modules/mapbuild/rml_widgets/gui_map_build/gui_map_build.rml"

local CHECK_INTERVAL = 5 -- seconds
local OPPONENTS = { "alone", "ai" }
local TEXTS = { "check", "onlyBuild", "opponents", "play", "replaces", "title", "version" }

local context, document ---@type table?, table?
local dm ---@type table
local plan = { version = 1 } ---@type table
local checkAt = 0 ---@type number
local shownStage, shownProgress

local function text(key, values)
	return BAR.I18N("ui.mapBuild." .. key, values)
end

local function setField(key, value)
	if dm[key] ~= value then
		dm[key] = value
	end
end

local function showFindings()
	local lines = {}
	for index, finding in ipairs(WG.MapBuild.check()) do
		lines[index] = { good = false, sentence = text("findings." .. finding.id, finding) }
	end
	if #lines == 0 then
		lines[1] = { good = true, sentence = text("findings.none") }
	end
	dm.findings = lines
end

local function showPlan()
	plan = WG.MapBuild.plan()
	setField("name", plan.name)
	setField("version", math.max(dm.version, plan.version))
	setField("replaces", plan.replaces and dm.version == plan.version)
	setField("projectNote", text(plan.isNew and "newProject" or "openProject", { project = plan.project }))
end

local function refresh()
	showPlan()
	showFindings()
	checkAt = os.clock() + CHECK_INTERVAL
end

local function setOpen(open)
	if not (dm and WG.MapBuild and WG.MapProject) then
		return
	end
	dm.open = open
	if open then
		dm.version = 1
		dm.result, dm.failure = "", ""
		refresh()
	end
end

local function choose(_, id)
	dm.opponent = id
end

local function changeVersion(_, change)
	setField("version", dm.version + change)
	showPlan()
end

local function build(_, play)
	dm.result, dm.failure = "", ""
	if not WG.MapBuild.start({ version = dm.version, play = play and dm.opponent or nil }) then
		dm.failure = text("failures.busy")
	end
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

local function namedOpponents()
	local items = {}
	for index, id in ipairs(OPPONENTS) do
		items[index] = { id = id, name = text("opponent." .. id) }
	end
	return items
end

function widget:Initialize()
	context = RmlUi.GetContext("shared")
	dm = context
		and context:OpenDataModel(MODEL_NAME, {
			open = false,
			text = buildTexts(),
			opponents = namedOpponents(),
			opponent = OPPONENTS[1],
			findings = {},
			name = "",
			version = 1,
			replaces = false,
			projectNote = "",
			busy = false,
			progress = 0,
			stage = "",
			result = "",
			failure = "",
			close = function()
				setOpen(false)
			end,
			choose = choose,
			changeVersion = changeVersion,
			build = build,
		}, self)
	document = dm and context:LoadDocument(RML_PATH, widget)
	if not document then
		widgetHandler:RemoveWidget()
		return
	end
	document:Show()
	WG.MapBuildUI = { setOpen = setOpen }
end

function widget:Update()
	local status = WG.MapBuild and WG.MapBuild.getStatus()
	if not status or not dm.open then
		return
	end
	if dm.busy and not status.busy then
		showPlan()
		setField("result", status.file and text("built", { file = status.file }) or "")
		local failure = status.failure
		setField("failure", failure and text("failures." .. failure.id, failure.values) or "")
	end
	setField("busy", status.busy)
	if status.busy and (status.stage ~= shownStage or status.progress ~= shownProgress) then
		shownStage, shownProgress = status.stage, status.progress
		setField("stage", text("stages." .. status.stage))
		setField("progress", math.floor(status.progress * 100))
	elseif not status.busy and os.clock() > checkAt then
		refresh()
	end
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
	dm.opponents = namedOpponents()
	checkAt = 0
end

function widget:Shutdown()
	if document then
		document:Close()
		document = nil
	end
	if context and dm then
		context:RemoveDataModel(MODEL_NAME)
	end
	WG.MapBuildUI = nil
end
