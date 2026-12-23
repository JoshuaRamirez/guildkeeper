select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/BandsFrame.lua" -- stamp
-- BandsFrame.lua
-- Layer: UI. Unified Searching settings and custom level bands.
--
-- Two tabs matching Welcomes (PanelTopTabButtonTemplate):
--   Tab 1 (Settings): general search settings that apply in every mode —
--     level range (Min level, Max level with 0 = Auto), Unguilded only, search
--     order (go across all classes), and the switch to custom level bands with
--     an explanation of automatic vs custom mode.
--   Tab 2 (Level bands): the custom band list (with an empty-state hint inside
--     the list when empty), multi-row selection, gap warnings when active, and
--     labeled Add band / Pattern / Copy auto layout builders.
--
-- The alternative to the adaptive partition, and a real choice rather than a
-- fallback. Adaptive halves any range that comes back at the server's result
-- limit, until each one fits -- which needs no setup and follows a realm that
-- fills up on a Friday night. But it spends queries discovering what an
-- operator who knows their realm could simply have said.
--
-- In manual mode nothing splits and nothing merges; the bands are exactly what
-- is written here. Gaps are legal -- skipping 20-60 on a realm with nobody
-- there is a sensible thing to do deliberately -- but they are invisible once
-- set, so the page surfaces them whenever manual mode is active.

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("BandsFrame", "recruiting")

local ROW_HEIGHT = 24
local VISIBLE_ROWS = 8
local TAB_HEIGHT = 28
local WIDTH, HEIGHT = 620, 560   -- 504, and the page's title (GK.Style.PageHeader)

-- Vertical budget from the frame's top, per §1l -- a headless suite cannot see
-- an overlap, so the constraint is written where the next change will meet it.
--
--    -12 ..  -40   top tabs: Settings | Level bands (PanelTopTabButtonTemplate)
--
--   Tab 1 (Settings, inside settingsPane at -44..-494):
--     -8 ..  -56   Level range header + Min level / Max level + Auto hint
--    -77 .. -158   Search behavior header + Unguilded only + Go across classes
--   -176 .. -295   Level bands header + Use custom level bands + explanation
--
--   Tab 2 (Level bands, direct children on frame toggled with activeTab == 2):
--    -50 ..  -76   Use custom level bands checkbox + concise status line
--    -80 .. -280   band list (VISIBLE_ROWS * ROW_HEIGHT + 8 = 200) + empty hint
--   -286 .. -308   selection bar: count or hint, All, None, On, Off, Delete
--   -314 .. -350   gap warning (2 lines, shown only when manual mode is on)
--   -358 .. -380   Add band: low – high + Add
--   -390 .. -412   Pattern: from to every levels + Make bands + Undo
--   -424 .. -446   Copy auto layout
--   -446 .. -504   clean bottom margin

local frame, settingsPane, bandWidgets
local rows, emptyText, lowBox, highBox, gapText, modeText, useBands, slider
local selText, selButtons, fromBox, toBox, everyBox, undoButton, fromHere
local minLevelBox, maxLevelBox, maxLevelHint, unguildedBox, across, splitLevels, useBandsSettings
local chatWatch, chatPhrases
local activeTab = 1

-- The selection (2.5.8): band keys ("low-high", Groups.BandKey) that are
-- selected, and the anchor a shift-click extends from. Page state, not saved:
-- a selection is for the next button, not for next week.
local selected = {}
-- What a click does is UI/RowSelect.lua's, shared with the member pages
-- (2.5.20); this is the selection it works on, and the anchor it keeps.
local selection = {
	anchor = nil,
	Get = function(key) return selected[key] == true end,
	Set = function(key, on) selected[key] = on and true or nil end,
	Clear = function() selected = {} end,
}

--- Puts the pattern last used (Groups.BandPattern) in the three pattern
--- boxes. On build, when the page opens, and after bands are made; never on
--- an ordinary redraw, which would wipe what he is typing.
local function FillPattern()
	if not fromBox then return end
	local f, t, e = GK.Groups.BandPattern()
	fromBox:SetText(tostring(f))
	toBox:SetText(tostring(t))
	everyBox:SetText(tostring(e))
end

-- First band shown in the list. The list holds VISIBLE_ROWS rows and scrolls
-- through the rest; it used to stop at the eighth band and draw nothing after
-- it, so a ninth band was saved, used, and invisible (the player, 2026-11-14:
-- "that needs to be scrollable").
local scrollOffset = 0

-- ---------------------------------------------------------------------------
-- Rendering
-- ---------------------------------------------------------------------------

local function DescribeGaps()
	local gaps = GK.Groups.ManualGaps()
	if #gaps == 0 then return nil end

	local parts = {}
	for i = 1, math.min(#gaps, 4) do
		parts[#parts + 1] = gaps[i].low .. "-" .. gaps[i].high
	end
	if #gaps > 4 then parts[#parts + 1] = "..." end
	return format(L["BAND_GAPS"], table.concat(parts, ", "))
end

-- ---------------------------------------------------------------------------
-- Selection (2.5.8)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-11-18: "i want to shift click if possible and command
-- (mac) or control(pc) click - like for selecting bands of rows or individual
-- ones or deselecting etc." The rules are the ones every file list uses:
--
--   click              selects that band alone (clicking the only selected
--                      band again clears the selection)
--   shift-click        selects every band from the last clicked one to this
--                      one; with Ctrl or Cmd held as well, adds them instead
--   Ctrl- or Cmd-click adds or removes that one band (also a right-click,
--                      because a Mac may report Ctrl-click as one)
--
-- The checkbox and the red X on a row keep their own clicks.

local function SelectedCount()
	local n = 0
	for _ in pairs(selected) do n = n + 1 end
	return n
end
selection.Count = SelectedCount

--- Drops keys whose band is gone (deleted, or replaced by Make bands).
local function Prune(bands)
	local present = {}
	for i = 1, #bands do present[GK.Groups.BandKey(bands[i])] = true end
	for key in pairs(selected) do
		if not present[key] then selected[key] = nil end
	end
	if selection.anchor and not present[selection.anchor] then selection.anchor = nil end
end

--- One click on band `index` of the full list (ManualBands(true), on and off).
--- @param shift boolean extend from the anchor
--- @param toggle boolean Ctrl or Cmd: add or remove rather than replace
function UI.Click(index, shift, toggle)
	local bands = GK.Groups.ManualBands(true)
	Prune(bands)
	local band = bands[index]
	if not band then return false end
	local keys = {}
	for i = 1, #bands do keys[i] = GK.Groups.BandKey(bands[i]) end
	return GK.RowSelect.Click(selection, keys, index, shift, toggle)
end

--- The selected keys, as a set, after dropping any that are gone.
function UI.Selected()
	Prune(GK.Groups.ManualBands(true))
	local copy = {}
	for key in pairs(selected) do copy[key] = true end
	return copy, SelectedCount()
end

function UI.SelectAll()
	selected = {}
	for _, band in ipairs(GK.Groups.ManualBands(true)) do
		selected[GK.Groups.BandKey(band)] = true
	end
end

function UI.SelectNone()
	selected, selection.anchor = {}, nil
end

--- Ticks or unticks every selected band. @return number changed
function UI.SetSelectedEnabled(enabled)
	local keys = UI.Selected()
	return GK.Groups.SetManualBandsEnabled(keys, enabled)
end

--- Deletes every selected band; Undo puts them back. @return number removed
function UI.DeleteSelected()
	local keys, n = UI.Selected()
	if n == 0 then return 0 end
	local removed = GK.Groups.RemoveManualBands(keys)
	if removed > 0 then
		selected, selection.anchor = {}, nil
		GK.Print(format(L["BAND_DELETED"], removed))
	end
	return removed
end

--- Make bands from the pattern boxes (or the numbers given), replacing the
--- list. Says what it did, and that Undo puts the old list back.
function UI.MakeBands(from, to, every)
	local ok, count, replaced = GK.Groups.MakePatternBands(from, to, every)
	if not ok then
		GK.Warn(count)
		return false
	end
	selected, selection.anchor = {}, nil
	FillPattern()
	local f, t, e = GK.Groups.BandPattern()
	if replaced > 0 then
		GK.Print(format(L["BAND_MADE_REPLACED"], count, f, t, e, replaced))
	else
		GK.Print(format(L["BAND_MADE"], count, f, t, e))
	end
	return true, count
end

--- Search from here (2026-12-06): the next search starts at the one selected
--- band. Class by class it stays on the class it is on (Scheduler.MoveToLevel).
--- @return table|nil group
function UI.SearchFromHere()
	local keys, n = UI.Selected()
	if n ~= 1 then return nil end
	local key = next(keys)
	for _, band in ipairs(GK.Groups.ManualBands()) do
		if GK.Groups.BandKey(band) == key then
			local level = math.max(band.low, GK.Config.Get("scan.minLevel") or 1)
			local group, reason = GK.Scheduler.MoveToLevel(level)
			if group then GK.Print(format(L["SWEEP_MOVED"], GK.Groups.Label(group)))
			else GK.Warn(reason) end
			return group
		end
	end
	return nil
end

--- The band the sweep is on, as "low – high", and the group behind it.
function UI.PlaceText()
	local group = GK.Scheduler and GK.Scheduler.Place()
	if not group then return nil, nil end
	return format(L["SWEEP_NEXT"], format("%d – %d", group.low, group.high)), group
end

function UI.Undo()
	local ok, count = GK.Groups.UndoBands()
	if ok then
		selected, selection.anchor = {}, nil
		GK.Print(format(L["BAND_UNDONE"], count))
	end
	return ok
end

--- "1 level" or "N levels" for a band's width (2.5.8: it said "1 levels").
function UI.WidthLabel(width)
	if width == 1 then return L["BAND_LEVEL_ONE"] end
	return format(L["BAND_LEVELS"], width)
end

local function SyncSettingsControls()
	local cap = GK.MaxLevel()
	local minVal = GK.Config.Get("scan.minLevel") or 1
	local maxVal = GK.Config.Get("scan.maxLevel") or 0
	if minLevelBox and not minLevelBox:HasFocus() then
		minLevelBox:SetText(tostring(minVal))
	end
	if maxLevelBox and not maxLevelBox:HasFocus() then
		maxLevelBox:SetText(tostring(maxVal))
	end
	if maxLevelHint then
		if maxVal == 0 then
			maxLevelHint:SetText(format(L["OPT_MAX_LEVEL_AUTO_HINT"], cap))
			maxLevelHint:SetTextColor(0.6, 0.85, 1.0)
		else
			maxLevelHint:SetText(format(L["OPT_MAX_LEVEL_HINT"], cap))
			maxLevelHint:SetTextColor(0.75, 0.75, 0.75)
		end
	end
	if unguildedBox then
		unguildedBox:SetChecked(GK.Config.Get("scan.unguildedOnly") and true or false)
	end
	if across then
		across:SetChecked(GK.Config.Get("scan.order") == "level")
	end
	if splitLevels then
		splitLevels:SetChecked(GK.Config.Get("scan.splitFullLevels") ~= false)
	end
	if chatWatch then
		chatWatch:SetChecked(GK.Config.Get("chatWatchEnabled") and true or false)
		if not chatPhrases:HasFocus() then
			chatPhrases:SetText(GK.ChatWatch.KeywordText())
			chatPhrases:SetCursorPosition(0)
		end
	end
	local manual = not GK.Groups.IsAdaptive()
	if useBandsSettings then useBandsSettings:SetChecked(manual) end
	if useBands then useBands:SetChecked(manual) end
end

local function LayoutForTab()
	local isSettings = (activeTab == 1)
	if settingsPane then settingsPane:SetShown(isSettings) end
	if bandWidgets then
		for i = 1, #bandWidgets do
			bandWidgets[i]:SetShown(not isSettings)
		end
	end
end

local function RefreshBandsList(manual)
	-- Where the sweep is (2026-12-06), after the mode: "Active  ·  Next: 30 – 34".
	local placeText, place = UI.PlaceText()
	local tail = placeText and ("  ·  " .. placeText) or ""
	if manual then
		modeText:SetText(L["BAND_STATUS_ACTIVE"] .. tail)
		modeText:SetTextColor(1, 0.82, 0)
	else
		modeText:SetText(L["BAND_STATUS_AUTO"] .. tail)
		modeText:SetTextColor(0.65, 0.65, 0.65)
	end

	local bands = GK.Groups.ManualBands(true)
	Prune(bands)
	local overflow = math.max(0, #bands - VISIBLE_ROWS)
	if scrollOffset > overflow then scrollOffset = overflow end
	if slider then
		slider:SetMinMaxValues(0, overflow)
		slider:SetValue(scrollOffset)
		slider:SetShown(overflow > 0)
	end
	if emptyText then
		emptyText:SetShown(#bands == 0)
	end
	for i = 1, VISIBLE_ROWS do
		local row, band = rows[i], bands[i + scrollOffset]
		if not band then
			row:Hide()
		else
			row:Show()
			row.low, row.high = band.low, band.high
			row.index = i + scrollOffset
			row.label:SetText(format("%d – %d", band.low, band.high))
			row.width:SetText(band.off and L["BAND_OFF"]
				or UI.WidthLabel(band.high - band.low + 1))
			row.selected = selected[GK.Groups.BandKey(band)] and true or false
			row.select:SetShown(row.selected)
			row.enabled:SetChecked(not band.off)
			-- The marker: the band the next search asks for. Only for searched
			-- bands, and only when this list is what is searched.
			row.isHere = (manual and place and not band.off
				and band.low <= place.low and place.high <= band.high) and true or false
			row.here:SetShown(row.isHere)
			-- An off band stays in the list, greyed, so pausing one is never
			-- mistaken for deleting it.
			if band.off then
				row.label:SetTextColor(0.5, 0.5, 0.5)
			else
				row.label:SetTextColor(1, 1, 1)
			end
		end
	end

	-- The selection bar: how many are selected (or how to select), and the
	-- buttons that act on them, greyed when there is nothing to act on.
	local count = SelectedCount()
	selText:SetText(count > 0 and format(L["BAND_SELECTED"], count) or L["BAND_SELECT_HINT"])
	selButtons.all:SetEnabled(#bands > 0)
	selButtons.none:SetEnabled(count > 0)
	selButtons.on:SetEnabled(count > 0)
	selButtons.off:SetEnabled(count > 0)
	selButtons.delete:SetEnabled(count > 0)
	undoButton:SetEnabled(GK.Groups.CanUndoBands())
	if fromHere then
		local one = count == 1 and next(selected)
		local on = false
		if one then
			for _, band in ipairs(bands) do
				if GK.Groups.BandKey(band) == one and not band.off then on = true end
			end
		end
		fromHere:SetShown(manual and activeTab == 2)
		fromHere:SetEnabled(manual and on)
	end

	-- Gap warning is only shown and colored when manual mode is active on the
	-- Level bands tab; in automatic mode the top status line already says so.
	if manual then
		local gaps = DescribeGaps()
		gapText:SetText(gaps or L["BAND_NO_GAPS"])
		gapText:SetTextColor(unpack(gaps and GK.Style.ROLES.WARN.color or { 0.5, 0.8, 0.5 }))
		gapText:SetShown(activeTab == 2)
	else
		gapText:SetText("")
		gapText:Hide()
	end
end

local function Refresh()
	if not frame or not frame:IsShown() then return end

	SyncSettingsControls()
	LayoutForTab()
	RefreshBandsList(not GK.Groups.IsAdaptive())
end

UI.Refresh = Refresh

-- ---------------------------------------------------------------------------
-- Construction helpers
-- ---------------------------------------------------------------------------

local function TrackBand(widget)
	bandWidgets[#bandWidgets + 1] = widget
	return widget
end

local function FitButtonWidth(button, minWidth, pad)
	return GK.Widgets.FitButton(button, minWidth, pad or 16)
end

local function NumericBox(width, parent)
	local box = GK.CreateFrame("EditBox", nil, parent or frame, "InputBoxTemplate")
	box:SetSize(width or 48, 20)
	box:SetAutoFocus(false)
	box:SetNumeric(true)
	box:SetMaxLetters(3)
	box:SetScript("OnEscapePressed", box.ClearFocus)
	return box
end

local function AttachTip(target, title, body)
	target:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:SetText(title)
		GameTooltip:AddLine(body, 1, 1, 1, true)
		GameTooltip:Show()
	end)
	target:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

local function MakeCheck(parent, name, labelText, onClick, tipTitle, tipBody)
	local cb = GK.CreateFrame("CheckButton", name, parent, "UICheckButtonTemplate")
	cb:SetSize(26, 26)
	cb.label = GK.Style.Text(cb, "LABEL")
	cb.label:SetPoint("LEFT", cb, "RIGHT", 2, 1)
	cb.label:SetText(labelText)
	local sw = cb.label.GetStringWidth and cb.label:GetStringWidth() or 0
	if cb.SetHitRectInsets then cb:SetHitRectInsets(0, -(sw + 4), 0, 0) end
	cb:SetScript("OnClick", onClick)
	if tipTitle and tipBody then AttachTip(cb, tipTitle, tipBody) end
	return cb
end

local function WireScanBox(box, path)
	local cancelling = false
	local committing = false
	local function Commit()
		if cancelling or committing then return end
		committing = true
		local value = tonumber(box:GetText())
		local current = GK.Config.Get(path)
		if value ~= nil then
			local cap = GK.MaxLevel()
			local rule = GK.Config.RULES[path]
			if value > cap and rule and value <= rule.max then value = cap end
			if value ~= current then
				local ok, reason = GK.Config.Set(path, value)
				if not ok and reason then GK.Warn(reason) end
			end
		end
		box:SetText(tostring(GK.Config.Get(path)))
		committing = false
		Refresh()
	end
	box:SetScript("OnEnterPressed", function(self)
		Commit()
		self:ClearFocus()
	end)
	box:SetScript("OnEditFocusLost", function()
		Commit()
	end)
	box:SetScript("OnEscapePressed", function(self)
		cancelling = true
		self:SetText(tostring(GK.Config.Get(path)))
		self:ClearFocus()
		cancelling = false
	end)
end

local function SetBandModeFromCheck(self)
	local ok, reason = GK.Config.Set("scan.bandMode", self:GetChecked() and "manual" or "adaptive")
	if not ok and reason then GK.Warn(reason) end
	Refresh()
end

-- ---------------------------------------------------------------------------
-- Tab 1: Settings
-- ---------------------------------------------------------------------------

--- The public chat watch (22 Dec 2026): on by default, and until now its switch and its phrases could be reached
--- only by typed commands, where a mode belongs on the page it affects. `header` is the section's heading.
local function BuildChatWatch(header)
	chatWatch = MakeCheck(settingsPane, "GuildKeeperBandsChatWatch", L["OPT_CHAT_WATCH"], function(self)
		local ok, reason = GK.Config.Set("chatWatchEnabled", self:GetChecked() and true or false)
		if not ok and reason then GK.Warn(reason) end
		Refresh()
	end, L["OPT_CHAT_WATCH"], L["OPT_CHAT_WATCH_TIP"])
	chatWatch:SetPoint("TOPLEFT", header, "BOTTOMLEFT", -4, -6)

	local label = GK.Style.Text(settingsPane, "LABEL", L["OPT_CHAT_PHRASES"])
	label:SetPoint("TOPLEFT", chatWatch, "BOTTOMLEFT", 28, -8)

	chatPhrases = GK.CreateFrame("EditBox", nil, settingsPane, "InputBoxTemplate")
	chatPhrases:SetHeight(20)
	chatPhrases:SetPoint("LEFT", label, "RIGHT", 14, 0)
	chatPhrases:SetPoint("RIGHT", settingsPane, "RIGHT", -12, 0)
	chatPhrases:SetAutoFocus(false)
	chatPhrases:SetJustifyH("LEFT")
	AttachTip(chatPhrases, L["OPT_CHAT_PHRASES"], L["OPT_CHAT_PHRASES_TIP"])
	local function Show() chatPhrases:SetText(GK.ChatWatch.KeywordText()) end
	chatPhrases:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	chatPhrases:SetScript("OnEscapePressed", function(self)
		Show()
		self:ClearFocus()
	end)
	-- saved only when something was typed, so opening the box changes nothing
	chatPhrases:SetScript("OnEditFocusLost", function(self)
		if self:GetText() ~= GK.ChatWatch.KeywordText() then GK.ChatWatch.SetKeywordText(self:GetText()) end
		Show()
		self:SetCursorPosition(0)
	end)
end

local function BuildSettingsTab(topOffset)
	settingsPane = CreateFrame("Frame", nil, frame)
	settingsPane:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, topOffset - 4)
	settingsPane:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -10, 10)

	-- A section heading as the game's Tracking page heads its sections (GK.Style SECTION_HEADER): the
	-- heading's own text, with no rule under it. Returned as the anchor the section's first row hangs from.
	local function MakeHeader(text, anchorTo, xOff, yOff)
		local hdr = GK.Style.SectionHeader(settingsPane, text)
		if anchorTo then
			hdr:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", xOff or 0, yOff or -18)
		else
			hdr:SetPoint("TOPLEFT", settingsPane, "TOPLEFT", xOff or 6, yOff or -8)
		end
		return hdr
	end

	-- 1. Level range
	local rangeLine = MakeHeader(L["BAND_HEADER_RANGE"], nil, 6, -8)

	local minLabel = GK.Style.Text(settingsPane, "LABEL", L["OPT_MIN_LEVEL"])
	minLabel:SetPoint("TOPLEFT", rangeLine, "BOTTOMLEFT", 0, -12)

	minLevelBox = NumericBox(48, settingsPane)
	minLevelBox:SetPoint("LEFT", minLabel, "RIGHT", 14, 0)
	WireScanBox(minLevelBox, "scan.minLevel")
	AttachTip(minLevelBox, L["OPT_MIN_LEVEL"], L["OPT_MIN_LEVEL_TIP"])

	local maxLabel = GK.Style.Text(settingsPane, "LABEL", L["OPT_MAX_LEVEL"])
	maxLabel:SetPoint("LEFT", minLevelBox, "RIGHT", 22, 0)

	maxLevelBox = NumericBox(48, settingsPane)
	maxLevelBox:SetPoint("LEFT", maxLabel, "RIGHT", 14, 0)
	WireScanBox(maxLevelBox, "scan.maxLevel")
	AttachTip(maxLevelBox, L["OPT_MAX_LEVEL"], L["OPT_MAX_LEVEL_TIP"])

	maxLevelHint = GK.Style.Text(settingsPane, "HINT", nil, "tip")
	maxLevelHint:SetPoint("LEFT", maxLevelBox, "RIGHT", 10, 0)
	maxLevelHint:SetPoint("RIGHT", settingsPane, "RIGHT", -6, 0)
	maxLevelHint:SetJustifyH("LEFT")
	maxLevelHint:SetWordWrap(false)

	-- 2. Search behavior
	local behaviorLine = MakeHeader(L["BAND_HEADER_BEHAVIOR"], minLabel, 0, -24)

	unguildedBox = MakeCheck(settingsPane, "GuildKeeperBandsUnguilded", L["OPT_UNGUILDED"],
		function(self)
			local ok, reason = GK.Config.Set("scan.unguildedOnly", self:GetChecked() and true or false)
			if not ok and reason then GK.Warn(reason) end
			Refresh()
		end, L["OPT_UNGUILDED"], L["OPT_UNGUILDED_TIP"])
	unguildedBox:SetPoint("TOPLEFT", behaviorLine, "BOTTOMLEFT", -4, -6)

	across = MakeCheck(settingsPane, "GuildKeeperBandsAcross", L["BAND_ORDER_ACROSS"],
		function(self)
			local ok, reason = GK.Config.Set("scan.order", self:GetChecked() and "level" or "class")
			if not ok and reason then GK.Warn(reason) end
			Refresh()
		end, L["OPT_SCAN_ORDER"], L["OPT_SCAN_ORDER_TIP"])
	across:SetPoint("TOPLEFT", unguildedBox, "BOTTOMLEFT", 0, -4)

	-- Race and zone inside a full level (2026-11-30). The guild lead: "now the searching uses zone and stuff
	-- inside a level and i want that optional. an option i can turn on and off." His standing rule for this
	-- addon puts a mode he can switch on the page it affects, so it is a box here, under the search behaviour
	-- it changes; /gk set scan.splitFullLevels reaches it too. Scheduler.SplitsFullLevels reads it.
	splitLevels = MakeCheck(settingsPane, "GuildKeeperBandsSplitLevels", L["OPT_SPLIT_FULL_LEVELS"],
		function(self)
			local ok, reason = GK.Config.Set("scan.splitFullLevels", self:GetChecked() and true or false)
			if not ok and reason then GK.Warn(reason) end
			Refresh()
		end, L["OPT_SPLIT_FULL_LEVELS"], L["OPT_SPLIT_FULL_LEVELS_TIP"])
	splitLevels:SetPoint("TOPLEFT", across, "BOTTOMLEFT", 0, -4)

	-- 3. Level bands mode
	local bandsLine = MakeHeader(L["BAND_HEADER_BANDS"], splitLevels, 4, -18)

	useBandsSettings = MakeCheck(settingsPane, "GuildKeeperBandsUseListSettings", L["OPT_BAND_MODE_MANUAL"],
		SetBandModeFromCheck, L["OPT_BAND_MODE"], L["OPT_BAND_MODE_TIP"])
	useBandsSettings:SetPoint("TOPLEFT", bandsLine, "BOTTOMLEFT", -4, -6)

	local explain = GK.Style.Text(settingsPane, "HINT", nil, "tip")
	explain:SetPoint("TOPLEFT", useBandsSettings, "BOTTOMLEFT", 28, -4)
	explain:SetPoint("RIGHT", settingsPane, "RIGHT", -12, 0)
	explain:SetHeight(64)
	explain:SetJustifyH("LEFT")
	explain:SetJustifyV("TOP")
	explain:SetWordWrap(true)
	explain:SetText(L["BAND_SETTINGS_EXPLAIN"])

	BuildChatWatch(MakeHeader(L["BAND_HEADER_CHAT"], explain, -24, -10))
end

-- ---------------------------------------------------------------------------
-- Tab 2: Level bands
-- ---------------------------------------------------------------------------

--- Where the Level bands tab's rows sit: under the page's title (GK.Style.PageHeader), and everything under
--- the list from the list's bottom edge, so the list's height is said once.
local function ListTop() return (frame.contentTop or 0) + 12 - 80 end
local function ListBottom() return ListTop() - (VISIBLE_ROWS * ROW_HEIGHT + 8) end

local function BuildListArea()
	useBands = TrackBand(MakeCheck(frame, "GuildKeeperBandsUseList", L["OPT_BAND_MODE_MANUAL"],
		SetBandModeFromCheck, L["OPT_BAND_MODE"], L["OPT_BAND_MODE_TIP"]))
	useBands:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, ListTop() + 30)

	-- Search from here (2026-12-06), at the row's right end: select one band, press it.
	fromHere = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	fromHere:SetSize(120, 22)
	fromHere:SetPoint("RIGHT", frame, "TOPRIGHT", -12, ListTop() + 17)
	fromHere:SetText(L["BAND_FROM_HERE"])
	FitButtonWidth(fromHere, 120, 16)
	fromHere:SetScript("OnClick", function() UI.SearchFromHere(); Refresh() end)
	AttachTip(fromHere, L["BAND_FROM_HERE"], L["BAND_FROM_HERE_TIP"])

	modeText = TrackBand(GK.Style.Text(frame, "HINT"))
	modeText:SetPoint("LEFT", useBands.label, "RIGHT", 12, 0)
	modeText:SetPoint("RIGHT", fromHere, "LEFT", -8, 0)
	modeText:SetJustifyH("LEFT")
	modeText:SetWordWrap(false)
	if modeText.SetMaxLines then modeText:SetMaxLines(1) end

	local list = TrackBand(GK.CreateFrame("Frame", nil, frame, "InsetFrameTemplate"))
	list:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, ListTop())
	list:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, ListTop())
	list:SetHeight(VISIBLE_ROWS * ROW_HEIGHT + 8)

	emptyText = GK.Style.Text(list, "MUTED")
	emptyText:SetPoint("LEFT", list, "LEFT", 20, 0)
	emptyText:SetPoint("RIGHT", list, "RIGHT", -20, 0)
	emptyText:SetHeight(48)
	emptyText:SetJustifyH("CENTER")
	emptyText:SetJustifyV("MIDDLE")
	emptyText:SetWordWrap(true)
	emptyText:SetText(L["BAND_EMPTY_HINT"])

	rows = {}
	for i = 1, VISIBLE_ROWS do
		-- A button, so the row itself takes the click that selects it (2.5.8).
		-- Its checkbox and X are buttons on top of it and keep their own.
		local row = GK.CreateFrame("Button", nil, list)
		row:SetHeight(ROW_HEIGHT)
		row:SetPoint("TOPLEFT", list, "TOPLEFT", 6, -(4 + (i - 1) * ROW_HEIGHT))
		row:SetPoint("TOPRIGHT", list, "TOPRIGHT", -26, -(4 + (i - 1) * ROW_HEIGHT))
		if row.SetHighlightTexture then
			row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
		end
		if row.RegisterForClicks then row:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
		row.select = row:CreateTexture(nil, "BACKGROUND")
		row.select:SetAllPoints()
		row.select:SetColorTexture(0.25, 0.45, 0.85, 0.35)
		row.select:Hide()
		row:SetScript("OnClick", function(self, mouseButton)
			if not self.index then return end
			local toggle = GK.API.IsControlKeyDown() or GK.API.IsMetaKeyDown()
				or mouseButton == "RightButton"
			UI.Click(self.index, GK.API.IsShiftKeyDown(), toggle and true or false)
			Refresh()
		end)

		-- On/off for this band. Unticked, the band is kept but not searched.
		row.enabled = GK.CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
		row.enabled:SetSize(24, 24)
		row.enabled:SetPoint("LEFT", row, "LEFT", 0, 0)
		row.enabled:SetScript("OnClick", function(self)
			local parent = self:GetParent()
			GK.Groups.SetManualBandEnabled(parent.low, parent.high, self:GetChecked() and true or false)
			Refresh()
		end)
		AttachTip(row.enabled, L["OPT_BAND_MODE_MANUAL"], L["BAND_TOGGLE_TIP"])

		row.label = GK.Style.Text(row, "BODY")
		row.label:SetPoint("LEFT", row.enabled, "RIGHT", 4, 0)

		row.width = GK.Style.Text(row, "MUTED")
		row.width:SetPoint("LEFT", row.label, "RIGHT", 12, 0)

		-- The sweep is here (2026-12-06): a gold arrow after the band's width.
		row.here = row:CreateTexture(nil, "OVERLAY")
		row.here:SetSize(16, 16)
		row.here:SetPoint("LEFT", row.width, "RIGHT", 10, 0)
		row.here:SetTexture("Interface\\ChatFrame\\ChatFrameExpandArrow")
		row.here:Hide()

		row.remove = GK.CreateFrame("Button", nil, row, "UIPanelCloseButton")
		row.remove:SetSize(22, 22)
		row.remove:SetPoint("RIGHT", row, "RIGHT", 0, 0)
		row.remove:SetScript("OnClick", function(self)
			local parent = self:GetParent()
			GK.Groups.RemoveManualBand(parent.low, parent.high)
			Refresh()
		end)

		rows[i] = row
	end

	-- Same pattern as StatsFrame: a scroll bar in a plain frame, with the
	-- template's own OnValueChanged removed because it calls SetVerticalScroll,
	-- which only a ScrollFrame has.
	slider = GK.CreateFrame("Slider", nil, list, "UIPanelScrollBarTemplate")
	slider:SetScript("OnValueChanged", nil)
	slider:SetPoint("TOPRIGHT", list, "TOPRIGHT", -3, -18)
	slider:SetPoint("BOTTOMRIGHT", list, "BOTTOMRIGHT", -3, 18)
	slider:SetMinMaxValues(0, 0)
	slider:SetValueStep(1)
	slider:SetObeyStepOnDrag(true)
	slider:SetValue(0)
	slider:SetScript("OnValueChanged", function(_, value)
		local v = math.floor(value + 0.5)
		if v ~= scrollOffset then
			scrollOffset = v
			Refresh()
		end
	end)
	slider:Hide()

	list:EnableMouseWheel(true)
	list:SetScript("OnMouseWheel", function(_, delta)
		slider:SetValue(slider:GetValue() - delta)
	end)
end

local function BuildSelectionBar()
	local function SmallButton(text, onClick, tip)
		local b = TrackBand(GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate"))
		b:SetSize(44, 22)
		b:SetText(text)
		FitButtonWidth(b, 44, 16)
		b:SetScript("OnClick", function() onClick(); Refresh() end)
		if tip then AttachTip(b, text, tip) end
		return b
	end

	selButtons = {
		delete = SmallButton(L["BAND_SEL_DELETE"], UI.DeleteSelected, L["BAND_SEL_DELETE_TIP"]),
		off = SmallButton(L["BAND_SEL_OFF"], function() UI.SetSelectedEnabled(false) end, L["BAND_SEL_OFF_TIP"]),
		on = SmallButton(L["BAND_SEL_ON"], function() UI.SetSelectedEnabled(true) end, L["BAND_SEL_ON_TIP"]),
		none = SmallButton(L["BAND_SEL_NONE"], UI.SelectNone),
		all = SmallButton(L["BAND_SEL_ALL"], UI.SelectAll),
	}
	local LB = ListBottom()
	selButtons.delete:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -12, LB - 6)
	selButtons.off:SetPoint("RIGHT", selButtons.delete, "LEFT", -4, 0)
	selButtons.on:SetPoint("RIGHT", selButtons.off, "LEFT", -4, 0)
	selButtons.none:SetPoint("RIGHT", selButtons.on, "LEFT", -12, 0)
	selButtons.all:SetPoint("RIGHT", selButtons.none, "LEFT", -4, 0)

	selText = TrackBand(GK.Style.Text(frame, "HINT"))
	selText:SetPoint("LEFT", frame, "TOPLEFT", 14, LB - 17)
	selText:SetPoint("RIGHT", selButtons.all, "LEFT", -8, 0)
	selText:SetJustifyH("LEFT")
	if selText.SetMaxLines then selText:SetMaxLines(1) end

	gapText = TrackBand(GK.Style.Text(frame, "WARN"))
	gapText:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, LB - 34)
	gapText:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, LB - 34)
	gapText:SetHeight(36)
	gapText:SetJustifyH("LEFT")
	gapText:SetJustifyV("TOP")
	if gapText.SetMaxLines then gapText:SetMaxLines(2) end
end

local function BuildBuilderRows()
	-- InputBoxTemplate's left border overhangs ~5-6px past LEFT, so every box is
	-- anchored relative to the widget before it with generous clearance (+14px
	-- after a label) rather than hardcoded X offsets. That keeps labels clear at
	-- 125%-150% text scale and in every locale.
	local LB = ListBottom()
	local addLabel = TrackBand(GK.Style.Text(frame, "LABEL", L["BAND_ADD_LABEL"]))
	addLabel:SetPoint("LEFT", frame, "TOPLEFT", 16, LB - 89)

	lowBox = TrackBand(NumericBox(48))
	lowBox:SetPoint("LEFT", addLabel, "RIGHT", 14, 0)

	local dash = TrackBand(GK.Style.Text(frame, "LABEL", "–"))
	dash:SetPoint("LEFT", lowBox, "RIGHT", 8, 0)

	highBox = TrackBand(NumericBox(48))
	highBox:SetPoint("LEFT", dash, "RIGHT", 14, 0)

	local function AddFromBoxes()
		local ok, reason = GK.Groups.AddManualBand(lowBox:GetText(), highBox:GetText())
		if not ok and reason then GK.Warn(reason) end
		if ok then
			lowBox:SetText("")
			highBox:SetText("")
		end
		lowBox:ClearFocus()
		highBox:ClearFocus()
		Refresh()
	end

	lowBox:SetScript("OnEnterPressed", function() highBox:SetFocus() end)
	highBox:SetScript("OnEnterPressed", AddFromBoxes)

	local addButton = TrackBand(GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate"))
	addButton:SetSize(70, 22)
	addButton:SetPoint("LEFT", highBox, "RIGHT", 12, 0)
	addButton:SetText(L["BAND_ADD"])
	FitButtonWidth(addButton, 70, 16)
	addButton:SetScript("OnClick", AddFromBoxes)

	-- Bands from a pattern (2.5.8): from, to, every N levels, then Make bands.
	local patternLabel = TrackBand(GK.Style.Text(frame, "LABEL", L["BAND_PATTERN"]))
	patternLabel:SetPoint("LEFT", frame, "TOPLEFT", 16, LB - 121)

	fromBox = TrackBand(NumericBox(44))
	fromBox:SetPoint("LEFT", patternLabel, "RIGHT", 14, 0)
	local toLabel = TrackBand(GK.Style.Text(frame, "LABEL", L["BAND_PATTERN_TO"]))
	toLabel:SetPoint("LEFT", fromBox, "RIGHT", 8, 0)
	toBox = TrackBand(NumericBox(44))
	toBox:SetPoint("LEFT", toLabel, "RIGHT", 14, 0)
	local everyLabel = TrackBand(GK.Style.Text(frame, "LABEL", L["BAND_PATTERN_EVERY_LABEL"]))
	everyLabel:SetPoint("LEFT", toBox, "RIGHT", 8, 0)
	everyBox = TrackBand(NumericBox(36))
	everyBox:SetPoint("LEFT", everyLabel, "RIGHT", 14, 0)
	local levelsLabel = TrackBand(GK.Style.Text(frame, "BODY", L["BAND_PATTERN_LEVELS"]))
	levelsLabel:SetPoint("LEFT", everyBox, "RIGHT", 8, 0)

	local function MakeFromBoxes()
		fromBox:ClearFocus(); toBox:ClearFocus(); everyBox:ClearFocus()
		UI.MakeBands(fromBox:GetText(), toBox:GetText(), everyBox:GetText())
	end
	fromBox:SetScript("OnEnterPressed", function() toBox:SetFocus() end)
	toBox:SetScript("OnEnterPressed", function() everyBox:SetFocus() end)
	everyBox:SetScript("OnEnterPressed", function() MakeFromBoxes(); Refresh() end)

	local make = TrackBand(GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate"))
	make:SetSize(90, 22)
	make:SetPoint("LEFT", levelsLabel, "RIGHT", 12, 0)
	make:SetText(L["BAND_MAKE"])
	FitButtonWidth(make, 90, 16)
	make:SetScript("OnClick", function() MakeFromBoxes(); Refresh() end)
	AttachTip(make, L["BAND_MAKE"], L["BAND_MAKE_TIP"])

	undoButton = TrackBand(GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate"))
	undoButton:SetSize(60, 22)
	undoButton:SetPoint("LEFT", make, "RIGHT", 6, 0)
	undoButton:SetText(L["BAND_UNDO"])
	FitButtonWidth(undoButton, 60, 16)
	undoButton:SetScript("OnClick", function() UI.Undo(); Refresh() end)
	AttachTip(undoButton, L["BAND_UNDO"], L["BAND_UNDO_TIP"])
	FillPattern()

	local adopt = TrackBand(GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate"))
	adopt:SetSize(160, 22)
	adopt:SetPoint("TOPLEFT", frame, "TOPLEFT", 16, LB - 144)
	adopt:SetText(L["BAND_ADOPT"])
	FitButtonWidth(adopt, 160, 20)
	adopt:SetScript("OnClick", function()
		local ok, count = GK.Groups.AdoptDiscoveredBands()
		if ok then GK.Print(format(L["BAND_ADOPTED"], count or 0)) end
		Refresh()
	end)
end

local function SelectTab(index)
	activeTab = (index == 2) and 2 or 1
	if frame and type(_G.PanelTemplates_SetTab) == "function" then
		pcall(_G.PanelTemplates_SetTab, frame, activeTab)
	end
	LayoutForTab()
	Refresh()
end

local function Build()
	frame = GK.CanvasPage("GuildKeeperBandsFrame", WIDTH, HEIGHT, L["OPT_SECTION_SEARCH"])
	bandWidgets = {}
	activeTab = 1

	local top = frame.contentTop
	local tabSpecs = { L["OPT_TAB_SETTINGS"], L["BAND_TAB_LIST"] }
	local tabs = {}
	for i, text in ipairs(tabSpecs) do
		local tab = GK.CreateFrame("Button", "GuildKeeperBandsFrameTab" .. i, frame,
			"PanelTopTabButtonTemplate")
		tab:SetID(i)
		tab:SetText(text)
		if type(_G.PanelTemplates_TabResize) == "function" then
			pcall(_G.PanelTemplates_TabResize, tab, 24)
		end
		tab:SetScript("OnClick", function(self)
			SelectTab(self:GetID())
		end)
		if i == 1 then
			tab:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, top)
		else
			tab:SetPoint("TOPLEFT", tabs[i - 1], "TOPRIGHT", 3, 0)
		end
		tabs[i] = tab
	end
	frame.Tabs = tabs
	if type(_G.PanelTemplates_SetNumTabs) == "function" then
		pcall(_G.PanelTemplates_SetNumTabs, frame, #tabs)
	end
	if type(_G.PanelTemplates_SetTab) == "function" then
		pcall(_G.PanelTemplates_SetTab, frame, 1)
	end
	top = top - TAB_HEIGHT

	BuildSettingsTab(top)
	BuildListArea()
	BuildSelectionBar()
	BuildBuilderRows()

	SyncSettingsControls()
	LayoutForTab()
	frame:SetScript("OnShow", function() FillPattern(); Refresh() end)
end

--- The frame the settings panel hosts, built on first ask.
---
--- Built here rather than in OnEnable because the panel registers pages during
--- ITS OnEnable, and module phase order is the .toc's business, not a thing to
--- depend on: whichever runs first, the page exists when it is asked for.
function UI.Page()
	if not frame then Build() end
	return frame
end

-- reach-audit: queried by tests and simulator audit.
function UI.Widgets()
	if not frame then Build() end
	return {
		frame = frame,
		tabs = frame.Tabs,
		settingsPane = settingsPane,
		minLevel = minLevelBox,
		maxLevel = maxLevelBox,
		maxHint = maxLevelHint,
		unguilded = unguildedBox,
		across = across,
		splitLevels = splitLevels,
		useBandsSettings = useBandsSettings,
		chatWatch = chatWatch,
		chatPhrases = chatPhrases,
		useBands = useBands,
		modeText = modeText,
		fromHere = fromHere,
		rows = rows,
		emptyText = emptyText,
		gapText = gapText,
		low = lowBox,
		high = highBox,
	}
end

--- Brings this page up in the settings panel.
---
--- It is not a window any more, so there is nothing to toggle: opening the
--- panel to a page that is already open is the same page. Kept under the old
--- names because the minimap button, the slash commands and the buttons in the
--- other sections all say "show me this", and none of them should have to know
--- where it now lives.
function UI.Show()
	return GK.Settings.OpenTo("bands")
end

UI.Toggle = UI.Show

function UI:OnEnable()
	-- Not gated on a setting any more. These are pages of the options panel,
	-- and a page that exists only when a checkbox is ticked is a page nobody
	-- can find in order to untick it. The gate was `ui.mainWindow`, which went
	-- away with the window it named.
	-- The page is built when the panel first shows it (round 19), not at login.
	GK.Bus.Subscribe("changed", Refresh)
end
