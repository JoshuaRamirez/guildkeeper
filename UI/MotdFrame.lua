select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/MotdFrame.lua" -- stamp
-- MotdFrame.lua
-- Layer: UI. The "Message of the Day" page of the options panel (2.5.12).
--
-- Every control for the daily message is here, on the page whose message it
-- changes (his rule: a mode gets a visible control on the page it affects,
-- never only a slash command): the switch, In order / At random, the lines
-- with add, remove and reorder, the Discord text, a preview of today's
-- message, "Set today's now", and who set it last. The deciding is in
-- Roster/Motd.lua; this file only shows it and writes the settings.

-- The guild lead's (capability "lead", 2026-12-21; a file of GuildKeeper_GM until then): its module is dormant, and
-- registers nothing, unless the lead setting is on (Data/Lead.lua).
local ADDON, GK = ...
local L = GK.L

local UI = GK.NewModule("MotdFrame", "lead")

local WIDTH, HEIGHT = 620, 620
local ROW_HEIGHT = 66          -- label 18 + box 40 + gap 8
local BOX_HEIGHT = 40          -- two lines of the chat font: measured when the page is built (GK.Style.LinesHeight)
local FALLBACK_ROWS = 3        -- when nothing can be measured (headless)

local frame, widgets
local rows, offset = {}, 0
local Refresh

local function FitButtonWidth(button, minWidth, pad)
	return GK.Widgets.FitButton(button, minWidth, pad or 16)
end

local function Button(parent, text, width)
	local b = GK.CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 22)
	b:SetText(text)
	FitButtonWidth(b, width, 16)
	return b
end

local function Text(parent, role, tint)
	local fs = GK.Style.Text(parent, role or "BODY", nil, tint)
	fs:SetWordWrap(true)
	return fs
end

--- The saved lines, one per box, at least one so there is a box to type in.
local function Lines()
	local lines = GK.Motd.Lines()
	if #lines == 0 then lines[1] = "" end
	return lines
end

--- Writes the lines. `reshaped` (add, remove, move) forgets today's pick, so
--- the preview follows the boxes; typing in a box keeps it.
local function Save(lines, reshaped)
	local ok, reason = GK.Config.Set("motd.lines", table.concat(lines, "\n"))
	if not ok and reason then GK.Warn(reason) end
	if ok and reshaped then
		local state = GK.Motd.State()
		if state then state.planDay, state.planIndex = nil, nil end
	end
	return ok
end

local MEASURE = {
	bytes = function(text) return GK.Motd.Bytes(text) end,
	refuse = function(text, old) return GK.Motd.RefuseTooLong(text, old) end,
	limit = GK.Motd.LIMIT,
}

-- ---------------------------------------------------------------------------
-- What the page says about today
-- ---------------------------------------------------------------------------

local VERDICT_TEXT = {
	off = "MOTD_V_OFF", done = "MOTD_V_DONE", tried = "MOTD_V_TRIED",
	held = "MOTD_V_HELD", changed = "MOTD_V_HELD", blocked = "MOTD_V_BLOCKED",
	waiting = "MOTD_V_WAITING", nolines = "MOTD_V_NOLINES", set = "MOTD_V_SOON", combat = "MOTD_V_COMBAT",
}

--- The status line: can this character set it, then what today holds.
function UI.StatusText()
	local verdict, s = GK.Motd.Status()
	if verdict == "noguild" then return L["MOTD_STATUS_NOGUILD"], verdict end
	if verdict == "norank" then return L["MOTD_STATUS_NORANK"], verdict end
	if verdict == "off" and not s.inGuild then return L["MOTD_STATUS_NOGUILD"], "noguild" end
	if verdict == "off" and not s.canEdit then return L["MOTD_STATUS_NORANK"], "norank" end
	return L["MOTD_STATUS_CAN"] .. " " .. L[VERDICT_TEXT[verdict] or "MOTD_V_SOON"], verdict
end

--- "Last set: 2026-11-20 by John Carterfield", or that it never was.
function UI.LastSetText()
	local state = GK.Motd.State()
	if not state or not state.day then return L["MOTD_LAST_NEVER"] end
	local text = format(L["MOTD_LAST_SET"], state.day, state.by or "?")
	if state.kept then text = text .. " " .. format(L["MOTD_LAST_KEPT"], state.kept) end
	return text
end

--- "Today: ..." with the message as it is or would be set.
function UI.PreviewText()
	local text, index = GK.Motd.Preview()
	if not text then return L["MOTD_TODAY_NONE"] end
	return format(L["MOTD_TODAY"], index or 0, text)
end

-- ---------------------------------------------------------------------------
-- The list of lines
-- ---------------------------------------------------------------------------

local function Fit()
	local height = widgets.listArea:GetHeight() or 0
	if height < ROW_HEIGHT then return FALLBACK_ROWS end
	return math.max(1, math.floor((height + 8) / ROW_HEIGHT))
end

local function Move(index, by)
	local lines = Lines()
	local to = index + by
	if not lines[index] or not lines[to] then return end
	lines[index], lines[to] = lines[to], lines[index]
	GK.Widgets.LeaveBoxes(rows)
	Save(lines, true)
	Refresh()
end

local function Row(i)
	if rows[i] then return rows[i] end
	local listArea = widgets.listArea
	---@type table
	local row = CreateFrame("Frame", nil, listArea)
	row:SetHeight(ROW_HEIGHT - 8)
	row:SetPoint("TOPLEFT", listArea, "TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
	row:SetPoint("RIGHT", listArea, "RIGHT", -22, 0)

	row.remove = Button(row, L["TPL_INFO_REMOVE"], 70)
	row.remove:SetHeight(18)
	row.remove:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
	row.moveDown = Button(row, L["MOTD_DOWN"], 56)
	row.moveDown:SetHeight(18)
	row.moveDown:SetPoint("RIGHT", row.remove, "LEFT", -4, 0)
	row.moveUp = Button(row, L["MOTD_UP"], 44)
	row.moveUp:SetHeight(18)
	row.moveUp:SetPoint("RIGHT", row.moveDown, "LEFT", -4, 0)

	row.label = GK.Style.Text(row, "LABEL")
	row.label:SetPoint("TOPLEFT", row, "TOPLEFT", 2, -2)
	row.label:SetHeight(18)
	row.label:SetJustifyH("LEFT")
	row.label:SetWordWrap(false)

	row.counter = GK.Style.Text(row, "HINT")
	row.counter:SetPoint("RIGHT", row.moveUp, "LEFT", -10, 0)
	row.counter:SetHeight(18)
	row.counter:SetJustifyH("RIGHT")
	row.counter:SetWordWrap(false)

	row.box = GK.CreateFrame("Frame", nil, row, "InsetFrameTemplate")
	row.box:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -20)
	row.box:SetPoint("RIGHT", row, "RIGHT", 0, 0)
	row.box:SetHeight(BOX_HEIGHT - 2)

	row.editor = CreateFrame("EditBox", nil, row.box)
	row.editor:SetPoint("TOPLEFT", row.box, "TOPLEFT", 8, -5)
	row.editor:SetPoint("BOTTOMRIGHT", row.box, "BOTTOMRIGHT", -8, 5)
	row.editor:SetMultiLine(true)
	row.editor:SetAutoFocus(false)
	GK.Style.Apply(row.editor, "INPUT")
	if row.editor.SetJustifyH then row.editor:SetJustifyH("LEFT") end
	row.editor:SetScript("OnEscapePressed", row.editor.ClearFocus)

	row.cap = GK.Widgets.OneLineBox(row.editor, row.counter, L["TPL_BYTES"], function(text)
		local lines = Lines()
		if not row.index or not lines[row.index] or lines[row.index] == text then return end
		lines[row.index] = text
		Save(lines, false)
		widgets.preview:SetText(UI.PreviewText())
	end, MEASURE)

	row.moveUp:SetScript("OnClick", function() if row.index then Move(row.index, -1) end end)
	row.moveDown:SetScript("OnClick", function() if row.index then Move(row.index, 1) end end)
	row.remove:SetScript("OnClick", function()
		local lines = Lines()
		if not row.index or not lines[row.index] then return end
		if #lines > 1 then
			table.remove(lines, row.index)
		else
			lines[1] = ""   -- the last box empties rather than goes
		end
		GK.Widgets.LeaveBoxes(rows)
		Save(lines, true)
		Refresh()
	end)

	rows[i] = row
	return row
end

local function RefreshList()
	local lines = Lines()
	local fit = Fit()
	local overflow = math.max(0, #lines - fit)
	if offset > overflow then offset = overflow end
	widgets.slider:SetMinMaxValues(0, overflow)
	widgets.slider:SetShown(overflow > 0)

	for i = 1, math.max(fit, #rows) do
		local index = offset + i
		if i <= fit and lines[index] then
			local row = Row(i)
			GK.Widgets.HoldLine(row, index)
			row.label:SetText(format(L["MOTD_LINE"], index))
			if not row.editor:HasFocus() then
				row.cap.Set(lines[index])
				row.editor:SetCursorPosition(0)
			else
				row.cap.Show()   -- the Discord text may have changed what it counts
			end
			row.moveUp:SetEnabled(index > 1)
			row.moveDown:SetEnabled(index < #lines)
			row:Show()
		elseif rows[i] then
			rows[i].index = nil
			rows[i]:Hide()
		end
	end

	widgets.add:SetEnabled(#lines < GK.Motd.MAX_LINES)
	local usable = #GK.Motd.Usable(lines)
	widgets.parts:SetText(usable == 1 and L["MOTD_PARTS_ONE"] or format(L["MOTD_PARTS"], usable))
end

-- ---------------------------------------------------------------------------
-- Refresh
-- ---------------------------------------------------------------------------

Refresh = function()
	if not frame or not frame:IsVisible() then return end
	widgets.enabled:SetChecked(GK.Config.Get("motd.enabled") == true)
	local random = GK.Config.Get("motd.order") == "random"
	widgets.inOrder:SetChecked(not random)
	widgets.atRandom:SetChecked(random)

	local status, verdict = UI.StatusText()
	widgets.status:SetText(status)
	if verdict == "norank" or verdict == "noguild" or verdict == "blocked" then
		widgets.status:SetTextColor(1.0, 0.45, 0.35)
	else
		widgets.status:SetTextColor(0.6, 0.85, 1.0)
	end
	widgets.last:SetText(UI.LastSetText())
	widgets.preview:SetText(UI.PreviewText())

	local _, s = GK.Motd.Status()
	widgets.setNow:SetEnabled(s.inGuild and s.canEdit and s.hasLine
		and GK.Motd.session.pending == nil)

	local blocked = s.state and s.state.blocked
	widgets.copy:SetShown(blocked and true or false)
	widgets.copyLabel:SetShown(blocked and true or false)
	-- The copy row takes room only while it is shown (core 3.0.1: the page has the game's title over it now,
	-- and the line boxes need the height).
	widgets.discordLabel:ClearAllPoints()
	if blocked then
		widgets.discordLabel:SetPoint("TOPLEFT", widgets.copyLabel, "BOTTOMLEFT", 0, -12)
	else
		widgets.discordLabel:SetPoint("TOPLEFT", widgets.preview, "BOTTOMLEFT", 0, -10)
	end
	if blocked and not widgets.copy:HasFocus() then
		widgets.copy.command = GK.Motd.CommandText() or ""
		widgets.copy:SetText(widgets.copy.command)
	end

	if not widgets.discord:HasFocus() then
		widgets.discordGood = GK.Config.Get("motd.discord") or ""
		widgets.discord:SetText(widgets.discordGood)
	end

	RefreshList()
end

UI.Refresh = function() if Refresh then Refresh() end end

-- ---------------------------------------------------------------------------
-- Building
-- ---------------------------------------------------------------------------

local function Build()
	-- Two lines of the chat font at the client's text size now (40 at 100%), so a larger text size gets a taller box.
	BOX_HEIGHT = GK.Style.LinesHeight(2, "INPUT", 40)
	ROW_HEIGHT = BOX_HEIGHT + 26
	frame = GK.CanvasPage("GuildKeeperMotd", WIDTH, HEIGHT, L["OPT_SECTION_MOTD"])
	widgets = { frame = frame, rows = rows }

	local intro = Text(frame)
	intro:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, frame.contentTop)
	intro:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, frame.contentTop)
	intro:SetText(format(L["MOTD_INTRO"], GK.Motd.LIMIT))
	widgets.intro = intro

	-- The switch, on the page it switches.
	local enabled = GK.CreateFrame("CheckButton", "GuildKeeperMotdEnabled", frame, "UICheckButtonTemplate")
	enabled:SetSize(26, 26)
	enabled:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", -4, -8)
	enabled.label = GK.Style.Text(enabled, "LABEL")
	enabled.label:SetPoint("LEFT", enabled, "RIGHT", 2, 1)
	enabled.label:SetText(L["MOTD_ENABLED"])
	local labelWidth = enabled.label.GetStringWidth and enabled.label:GetStringWidth() or 0
	if enabled.SetHitRectInsets then enabled:SetHitRectInsets(0, -(labelWidth + 4), 0, 0) end
	enabled:SetScript("OnClick", function(self)
		local ok, reason = GK.Config.Set("motd.enabled", self:GetChecked() and true or false)
		if not ok and reason then GK.Warn(reason) end
		if ok and self:GetChecked() then GK.Motd.Check() end
		Refresh()
	end)
	widgets.enabled = enabled

	-- In order / At random.
	local orderLabel = GK.Style.Text(frame, "LABEL", L["MOTD_ORDER"])
	orderLabel:SetPoint("TOPLEFT", enabled, "BOTTOMLEFT", 6, -6)
	local function Radio(text, value)
		local box = GK.CreateFrame("CheckButton", nil, frame, "UIRadioButtonTemplate")
		box:SetSize(18, 18)
		box.label = GK.Style.Text(box, "BODY")
		box.label:SetPoint("LEFT", box, "RIGHT", 2, 0)
		box.label:SetText(text)
		box:SetScript("OnClick", function()
			local ok, reason = GK.Config.Set("motd.order", value)
			if not ok and reason then GK.Warn(reason) end
			local state = GK.Motd.State()
			if ok and state then state.planDay, state.planIndex = nil, nil end
			Refresh()
		end)
		return box
	end
	widgets.inOrder = Radio(L["MOTD_ORDER_SEQUENTIAL"], "sequential")
	widgets.inOrder:SetPoint("LEFT", orderLabel, "RIGHT", 8, 0)
	widgets.atRandom = Radio(L["MOTD_ORDER_RANDOM"], "random")
	local inOrderWidth = widgets.inOrder.label.GetStringWidth and widgets.inOrder.label:GetStringWidth() or 60
	widgets.atRandom:SetPoint("LEFT", widgets.inOrder, "RIGHT", math.max(60, inOrderWidth) + 16, 0)

	-- What this character can do, and what today holds.
	local status = Text(frame, "HINT", "tip")
	status:SetPoint("TOPLEFT", orderLabel, "BOTTOMLEFT", 0, -10)
	status:SetWidth(WIDTH - 28)
	widgets.status = status

	local last = Text(frame, "HINT", "tip")
	last:SetPoint("TOPLEFT", status, "BOTTOMLEFT", 0, -4)
	last:SetWidth(WIDTH - 28)
	widgets.last = last

	local preview = Text(frame, "HINT")
	preview:SetPoint("TOPLEFT", last, "BOTTOMLEFT", 0, -8)
	preview:SetWidth(WIDTH - 28)
	widgets.preview = preview

	-- Beside the switch, at the page's right (core 3.0.1), so it costs no row of its own.
	local setNow = Button(frame, L["MOTD_SET_NOW"], 150)
	setNow:SetPoint("TOPRIGHT", intro, "BOTTOMRIGHT", 0, -10)
	setNow:SetScript("OnClick", function()
		GK.Motd.Apply(nil, true)
		Refresh()
	end)
	widgets.setNow = setNow

	-- Shown only when the game refused GuildKeeper: the line as a command.
	local copyLabel = Text(frame, "HINT", "tip")
	copyLabel:SetPoint("TOPLEFT", preview, "BOTTOMLEFT", 0, -10)
	copyLabel:SetText(format(L["MOTD_COPY_HINT"], GK.CopyPasteKeys()))
	copyLabel:SetWordWrap(false)
	copyLabel:SetHeight(20)
	widgets.copyLabel = copyLabel
	local copy = GK.CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
	copy:SetHeight(20)
	copy:SetPoint("LEFT", copyLabel, "RIGHT", 12, 0)
	copy:SetPoint("RIGHT", frame, "RIGHT", -16, 0)
	copy:SetAutoFocus(false)
	copy.command = ""
	copy:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
	copy:SetScript("OnEscapePressed", copy.ClearFocus)
	copy:SetScript("OnEnterPressed", copy.ClearFocus)
	-- Read-only: a typed change is put back.
	copy:SetScript("OnTextChanged", function(self)
		if self:GetText() ~= self.command then self:SetText(self.command) end
	end)
	widgets.copy = copy

	-- The Discord text {discord} puts in.
	local discordLabel = GK.Style.Text(frame, "LABEL", L["MOTD_DISCORD"])
	discordLabel:SetPoint("TOPLEFT", preview, "BOTTOMLEFT", 0, -10)
	widgets.discordLabel = discordLabel
	local discord = GK.CreateFrame("EditBox", "GuildKeeperMotdDiscord", frame, "InputBoxTemplate")
	discord:SetHeight(20)
	discord:SetPoint("LEFT", discordLabel, "RIGHT", 12, 0)
	discord:SetPoint("RIGHT", frame, "RIGHT", -16, 0)
	discord:SetAutoFocus(false)
	if discord.SetMaxBytes then discord:SetMaxBytes(121) end
	widgets.discordGood = GK.Config.Get("motd.discord") or ""
	discord:SetScript("OnTextChanged", function(self)
		local text = (self:GetText() or ""):gsub("[\r\n]+", " ")
		if text == widgets.discordGood then return end
		local ok, reason = GK.Config.Set("motd.discord", text)
		if not ok then
			if reason then GK.Warn(reason) end
			self:SetText(widgets.discordGood)
			return
		end
		widgets.discordGood = text
		RefreshList()
		widgets.preview:SetText(UI.PreviewText())
	end)
	discord:SetScript("OnEscapePressed", discord.ClearFocus)
	discord:SetScript("OnEnterPressed", discord.ClearFocus)
	widgets.discord = discord

	-- The placeholders, in the Discord label's tooltip and the box's (core 3.0.1): a paragraph on the page
	-- took the room of a line box, and the line boxes are what the page is for.
	local tokens = discordLabel
	local function TokensTip(owner)
		owner:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
			GameTooltip:SetText(L["MOTD_DISCORD"])
			GameTooltip:AddLine(L["MOTD_TOKENS"], 1, 1, 1, true)
			GameTooltip:Show()
		end)
		owner:SetScript("OnLeave", function() GameTooltip:Hide() end)
	end
	local tokensHit = CreateFrame("Frame", nil, frame)
	tokensHit:SetAllPoints(discordLabel)
	tokensHit:EnableMouse(true)
	TokensTip(tokensHit)
	TokensTip(widgets.discord)
	widgets.tokens = tokensHit

	-- The lines, and the buttons under them.
	local reset = Button(frame, L["TPL_INFO_RESET"], 130)
	reset:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -12, 12)
	reset:SetScript("OnClick", function()
		GK.Config.Reset("motd.lines")
		local state = GK.Motd.State()
		if state then state.planDay, state.planIndex = nil, nil end
		GK.Widgets.LeaveBoxes(rows)
		offset = 0
		widgets.slider:SetValue(0)
		Refresh()
	end)
	widgets.reset = reset

	local add = Button(frame, L["MOTD_ADD"], 120)
	add:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 12, 12)
	widgets.add = add

	local parts = GK.Style.Text(frame, "HINT")
	parts:SetPoint("LEFT", add, "RIGHT", 12, 0)
	parts:SetPoint("RIGHT", reset, "LEFT", -10, 0)
	parts:SetWordWrap(false)
	widgets.parts = parts

	local listArea = CreateFrame("Frame", nil, frame)
	listArea:SetPoint("TOPLEFT", tokens, "BOTTOMLEFT", -2, -14)
	listArea:SetPoint("RIGHT", frame, "RIGHT", -12, 0)
	listArea:SetPoint("BOTTOM", reset, "TOP", 0, 10)
	widgets.listArea = listArea

	local slider = GK.CreateFrame("Slider", nil, listArea, "UIPanelScrollBarTemplate")
	slider:SetScript("OnValueChanged", nil)
	slider:SetPoint("TOPRIGHT", listArea, "TOPRIGHT", -2, -16)
	slider:SetPoint("BOTTOMRIGHT", listArea, "BOTTOMRIGHT", -2, 16)
	slider:SetMinMaxValues(0, 0)
	slider:SetValueStep(1)
	slider:SetObeyStepOnDrag(true)
	slider:SetValue(0)
	slider:SetScript("OnValueChanged", function(_, value)
		offset = math.floor(value + 0.5)
		Refresh()
	end)
	listArea:EnableMouseWheel(true)
	listArea:SetScript("OnMouseWheel", function(_, delta)
		slider:SetValue(slider:GetValue() - delta)
	end)
	listArea:SetScript("OnSizeChanged", function() Refresh() end)
	widgets.slider = slider

	add:SetScript("OnClick", function()
		local lines = Lines()
		if #lines >= GK.Motd.MAX_LINES then return end
		lines[#lines + 1] = ""
		if not Save(lines, true) then return end
		offset = math.max(0, #lines - Fit())
		slider:SetValue(offset)
		Refresh()
		for _, row in ipairs(rows) do
			if row.index == #lines then row.editor:SetFocus() end
		end
	end)

	frame:SetScript("OnShow", function() Refresh() end)

	-- Built now, so the first box exists before the page is first shown.
	Row(1)
	widgets.editor = rows[1].editor
end

--- The page, built on first ask (the settings panel registers it).
function UI.Page()
	if not frame then Build() end
	return frame
end

function UI.Widgets()
	UI.Page()
	return widgets
end

function UI.Show()
	return GK.Settings.OpenTo("motd")
end

function UI:OnEnable()
	GK.Bus.Subscribe("changed", function() Refresh() end)
end
