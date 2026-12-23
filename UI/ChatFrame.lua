select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/ChatFrame.lua" -- stamp
-- ChatFrame.lua
-- Layer: UI. The Chat page under Options > AddOns > GuildKeeper (every GuildKeeper, 2026-12-06): record guild chat,
-- record officer chat, keep for N days, at most N lines, "Clear now", the client's own chat and combat logs, and a
-- search over the history by person, channel and words. ChatRecorder 1.0.0's settings page, moved into the core on
-- 2026-11-28 and made the core's own on 2026-12-06 (his rule: a settings page, not slash commands).

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("ChatFrame")
local CR = GK.Recorder

local PAGE_W, PAGE_H = 620, 600
local RESULT_MAX = 200
-- The game's check box is 32 px; the pages draw theirs at 24 so rows 26 apart do not overlap (2026-11-28).
local CHECK_SIZE = 24
-- Under the intro, whatever its wrap in the locale and text size, before the first switch.
local INTRO_GAP = 4

local page, widgets

--- One line of a search result as it reads on the page.
function UI.ResultLine(r)
	local when = date("%m-%d %H:%M", r.t)
	local where = r.chan ~= "" and r.chan or r.ev
	local who = r.who ~= "" and r.who or ""
	if r.out then who = L["CHAT_ME"] .. " > " .. who end
	local text = r.secret and (GK.Style.Hex("muted") .. L["CHAT_SECRET"] .. "|r") or r.text
	local head = who ~= "" and ("[" .. who .. "] ") or ""
	return ("%s%s|r %s%s|r %s%s"):format(GK.Style.Hex("tip"), when, GK.Style.Hex("preview"), where, head, text)
end

--- A switch on the page, anchored below `anchor` (every row chains from the intro, so a longer intro or
--- wrapped label in another language or text size moves the rows down instead of overlapping them).
local function Checkbox(parent, label, tip, anchor, gapY, get, set)
	local b = GK.CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	b:SetSize(CHECK_SIZE, CHECK_SIZE)
	b:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -gapY)
	local text = b.Text
	if text then
		GK.Style.Apply(text, "LABEL")
	else
		text = GK.Style.Text(b, "LABEL", nil, nil, "ARTWORK")
	end
	text:ClearAllPoints()
	text:SetPoint("TOPLEFT", b, "TOPRIGHT", 4, -4)
	text:SetWidth(PAGE_W - 60)
	text:SetJustifyH("LEFT")
	if text.SetWordWrap then text:SetWordWrap(true) end
	text:SetText(label)
	b:SetScript("OnShow", function(self) self:SetChecked(get()) end)
	b:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
	if tip and b.SetScript then
		b:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(label)
			GameTooltip:AddLine(tip, 1, 1, 1, true)
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	end
	b:SetChecked(get())
	b.label = text
	local lh = text.GetStringHeight and text:GetStringHeight() or 0
	b.nextGap = math.max(2, math.ceil(math.max(0, (lh + 4) - CHECK_SIZE)) + 2)
	return b
end

local function EditBox(parent, width, height)
	local e = GK.CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	GK.Style.Apply(e, "INPUT")
	e:SetAutoFocus(false)
	e:SetSize(width, height or 22)
	e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	return e
end

--- The status line: how many lines are kept, how many the game hid, and the client's logs.
function UI.StatusText()
	local db = CR.db
	local chat, combat = CR.IsLogging()
	return L["CHAT_STATUS"]:format(GK.GroupDigits(#db.lines), GK.GroupDigits(db.hidden),
		chat and L["CHAT_ON"] or L["CHAT_OFF"], combat and L["CHAT_ON"] or L["CHAT_OFF"])
end

local CLEAR_ARMED_FOR = 10

--- "Clear now" asks once: the first press arms it and says so, a second press within ten seconds clears.
function UI.ClearPressed(now)
	now = now or time()
	if page and page.clearArmed and now - page.clearArmed <= CLEAR_ARMED_FOR then
		page.clearArmed = nil
		local n = CR.Clear(CR.db)
		page.clear:SetText(L["CHAT_CLEAR"])
		GK.Print(L["CHAT_CLEARED"], GK.GroupDigits(n))
		UI.Refresh()
		UI.RunSearch()
		return n
	end
	if page then
		page.clearArmed = now
		page.clear:SetText(L["CHAT_CLEAR_CONFIRM"])
		-- the button stops asking when a press would no longer clear
		GK.After(CLEAR_ARMED_FOR + 1, function()
			if page.clearArmed ~= now then return end
			page.clearArmed = nil
			page.clear:SetText(L["CHAT_CLEAR"])
		end)
	end
	return nil
end

local function AnchorStatusBelow()
	local clearH = page.clear:GetHeight()
	local statusH = math.ceil((page.status.GetStringHeight and page.status:GetStringHeight() or 0) + 2)
	page.statusBelow:ClearAllPoints()
	page.statusBelow:SetPoint("TOPLEFT", page.clear, "BOTTOMLEFT", 0, -(4 + math.max(0, statusH - clearH)))
end

function UI.Refresh()
	if page then
		page.status:SetText(UI.StatusText())
		AnchorStatusBelow()
	end
end

--- Runs the search the boxes hold and shows the newest RESULT_MAX matches.
function UI.RunSearch()
	if not page then return {} end
	local found, matched = CR.API.Search({
		person = page.person:GetText(), channel = page.channel:GetText(), text = page.text:GetText(),
		limit = RESULT_MAX,
	})
	if #found == 0 then
		page.count:SetText(L["CHAT_NO_RESULTS"])
		page.results:SetText("")
	else
		page.count:SetText(L["CHAT_RESULTS"]:format(GK.GroupDigits(matched), GK.GroupDigits(#found)))
		local lines = {}
		for i = 1, #found do lines[i] = UI.ResultLine(found[i]) end
		page.results:SetText(table.concat(lines, "\n"))
	end
	local height = page.results.GetStringHeight and page.results:GetStringHeight() or 0
	page.body:SetHeight(math.max(10, height + 4))
	return found
end

local function Build()
	local db = CR.db
	local s = db.settings
	page = GK.CanvasPage("GuildKeeperChatRecorder", PAGE_W, PAGE_H, L["OPT_SECTION_CHAT"])
	-- contentTop is already the (negative) offset under the title's divider: used as it is. Negating it put the
	-- intro over the settings panel's own title bar and the first switches on the page title (2026-11-28).
	local top = page.contentTop or 0
	local boxH = GK.Style.LinesHeight(1, "INPUT", 22)
	widgets = {}

	local intro = GK.Style.Text(page, "BODY", L["CHAT_INTRO"], nil, "ARTWORK")
	intro:SetPoint("TOPLEFT", page, "TOPLEFT", 16, top)
	intro:SetWidth(PAGE_W - 32)
	intro:SetJustifyH("LEFT")
	if intro.SetWordWrap then intro:SetWordWrap(true) end
	page.intro = intro

	page.record = Checkbox(page, L["CHAT_RECORD"], L["CHAT_RECORD_TIP"], intro, INTRO_GAP,
		function() return s.record end, function(v) s.record = v UI.Refresh() end)
	page.officer = Checkbox(page, L["CHAT_OFFICER"], L["CHAT_OFFICER_TIP"], page.record, page.record.nextGap,
		function() return s.officer end, function(v) s.officer = v UI.Refresh() end)

	--- A number box with its label before it and its hint after it, below `anchor`.
	local function NumberRow(labelKey, hintText, anchor, gap, get, set)
		local label = GK.Style.Text(page, "LABEL", L[labelKey], nil, "ARTWORK")
		label:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 4, -(4 + gap))
		local box = EditBox(page, 80, boxH)
		box:SetPoint("LEFT", label, "RIGHT", 14, 0)
		box:SetNumeric(true)
		box:SetScript("OnShow", function(self) self:SetText(tostring(get())) end)
		box:SetScript("OnEnterPressed", function(self)
			local typed = tonumber(self:GetText())   -- an emptied box changes nothing: a default would delete lines
			if typed then set(typed) end
			self:SetText(tostring(get()))
			self:ClearFocus()
			UI.Refresh()
		end)
		box:SetText(tostring(get()))
		local labelW = math.ceil(label.GetStringWidth and label:GetStringWidth() or 110)
		local hint = GK.Style.Text(page, "HINT", nil, "tip", "ARTWORK")
		hint:SetPoint("TOPLEFT", box, "TOPRIGHT", 12, -2)
		hint:SetWidth(math.max(120, PAGE_W - 16 - (20 + labelW + 14 + 80 + 12)))
		hint:SetJustifyH("LEFT")
		if hint.SetWordWrap then hint:SetWordWrap(true) end
		hint:SetText(hintText)
		local hintH = math.ceil((hint.GetStringHeight and hint:GetStringHeight() or 0) + 2)
		-- the next row anchors to the label; the extra is what a wrapped hint adds below the box
		label.nextGap = math.max(0, hintH - boxH) + 2
		return label, box, hint
	end

	page.daysLabel, page.days, page.daysHint = NumberRow("CHAT_DAYS",
		L["CHAT_DAYS_HINT"]:format(CR.DAYS_MAX), page.officer, page.officer.nextGap,
		function() return s.days end,
		function(v) s.days = CR.ClampDays(v) CR.Trim(db) end)
	page.capLabel, page.cap, page.capHint = NumberRow("CHAT_CAP",
		L["CHAT_CAP_HINT"]:format(GK.GroupDigits(CR.CAP_MIN), GK.GroupDigits(CR.CAP_MAX)), page.daysLabel,
		page.daysLabel.nextGap + 2, function() return s.cap end,
		function(v) s.cap = CR.ClampCap(v) CR.Trim(db) end)

	local logAnchor = GK.CreateFrame("Frame", nil, page)
	logAnchor:SetSize(1, 1)
	logAnchor:SetPoint("TOPLEFT", page.capLabel, "BOTTOMLEFT", -4, -(page.capLabel.nextGap + 2))
	page.chatLog = Checkbox(page, L["CHAT_LOG"], L["CHAT_LOG_TIP"], logAnchor, 2, function() return s.chatLog end,
		function(v) s.chatLog = v CR.ApplyLogging(db) UI.Refresh() end)
	page.combatLog = Checkbox(page, L["CHAT_COMBAT_LOG"], nil, page.chatLog, page.chatLog.nextGap,
		function() return s.combatLog end, function(v) s.combatLog = v CR.ApplyLogging(db) UI.Refresh() end)

	local clear = GK.CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
	clear:SetHeight(boxH)
	clear:SetText(L["CHAT_CLEAR_CONFIRM"])
	local clearFs = clear.GetFontString and clear:GetFontString()
	local clearW = math.max(100, math.ceil((clearFs and clearFs.GetStringWidth and clearFs:GetStringWidth() or 0) + 22))
	clear:SetWidth(clearW)
	clear:SetText(L["CHAT_CLEAR"])
	clear:SetPoint("TOPLEFT", page.combatLog, "BOTTOMLEFT", 4, -(page.combatLog.nextGap + 2))
	clear:SetScript("OnClick", function() UI.ClearPressed() end)
	page.clear = clear

	local status = GK.Style.Text(page, "HINT", nil, nil, "ARTWORK")
	status:SetPoint("TOPLEFT", clear, "TOPRIGHT", 12, -2)
	status:SetWidth(PAGE_W - 40 - clearW - 12)
	status:SetJustifyH("LEFT")
	if status.SetWordWrap then status:SetWordWrap(true) end
	page.status = status
	local statusBelow = GK.CreateFrame("Frame", nil, page)
	statusBelow:SetSize(1, 1)
	statusBelow:SetPoint("TOPLEFT", clear, "BOTTOMLEFT", 0, -4)
	page.statusBelow = statusBelow
	status:SetText(UI.StatusText())
	AnchorStatusBelow()

	local head = GK.Style.SectionHeader(page, L["CHAT_SEARCH"])
	head:SetPoint("TOPLEFT", statusBelow, "BOTTOMLEFT", -4, -4)
	page.head = head

	local find = GK.CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
	find:SetHeight(boxH)
	find:SetText(L["CHAT_FIND"])
	local findFs = find.GetFontString and find:GetFontString()
	local findSw = findFs and findFs.GetStringWidth and findFs:GetStringWidth() or 0
	local findW = math.max(80, math.ceil(findSw + 22))
	find:SetWidth(findW)
	find:SetScript("OnClick", function() UI.RunSearch() end)
	page.find = find

	local boxW = math.max(96, math.floor((PAGE_W - 16 - 68 - findW) / 3))
	local fields, searchLabels, x = {}, {}, 20
	for _, key in ipairs({ "CHAT_PERSON", "CHAT_CHANNEL", "CHAT_TEXT" }) do
		local label = GK.Style.Text(page, "LABEL", L[key], nil, "ARTWORK")
		label:SetPoint("TOPLEFT", head, "BOTTOMLEFT", x - 16, -4)
		label:SetWidth(boxW)
		if label.SetWordWrap then label:SetWordWrap(false) end
		searchLabels[#searchLabels + 1] = label
		local box = EditBox(page, boxW, boxH)
		box:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 4, -3)
		box:SetScript("OnEnterPressed", function(self) self:ClearFocus() UI.RunSearch() end)
		fields[key] = box
		x = x + boxW + 16
	end
	page.searchLabels = searchLabels
	page.person, page.channel, page.text = fields.CHAT_PERSON, fields.CHAT_CHANNEL, fields.CHAT_TEXT
	find:SetPoint("LEFT", fields.CHAT_TEXT, "RIGHT", 12, 0)

	local count = GK.Style.Text(page, "HINT", nil, nil, "ARTWORK")
	count:SetPoint("TOPLEFT", page.person, "BOTTOMLEFT", -4, -4)
	count:SetWidth(PAGE_W - 40)
	count:SetJustifyH("LEFT")
	page.count = count

	local scroll = GK.CreateFrame("ScrollFrame", nil, page, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", count, "BOTTOMLEFT", -4, -4)
	scroll:SetPoint("BOTTOMRIGHT", page, "BOTTOMRIGHT", -36, 12)
	local body = CreateFrame("Frame", nil, scroll)
	body:SetSize(PAGE_W - 60, 10)
	scroll:SetScrollChild(body)
	local results = GK.Style.Text(body, "HINT", nil, "tip", "ARTWORK")
	results:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
	results:SetWidth(PAGE_W - 60)
	results:SetJustifyH("LEFT")
	results:SetJustifyV("TOP")
	if results.SetWordWrap then results:SetWordWrap(true) end
	page.results, page.body, page.scroll = results, body, scroll

	page:SetScript("OnShow", function() UI.Refresh() UI.RunSearch() end)
	UI.Refresh()
	for _, key in ipairs({ "record", "officer", "days", "cap", "chatLog", "combatLog", "clear", "find",
		"person", "channel", "text", "status", "count", "results" }) do
		widgets[key] = page[key]
	end
end

function UI.Page()
	if not page then Build() end
	return page
end

function UI.Widgets()
	UI.Page()
	return widgets
end

--- Opens the page (the settings panel, at Chat Recorder).
function UI.Show()
	return GK.Settings.OpenTo("chat")
end
