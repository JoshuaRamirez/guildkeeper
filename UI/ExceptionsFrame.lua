select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/ExceptionsFrame.lua" -- stamp
-- ExceptionsFrame.lua
-- Layer: UI. The Roster window's Exceptions tab (3.1.0-build.6): the kick exceptions, added in game for a set time.
--
-- The guild lead, 2026-11-30: "i want to be able to add people to the exception list for a certain amount of time if
-- they ask and such." A name, a duration (7, 14, 30, 60 or 90 days, a number of days, or Permanent) and an optional
-- reason; Add (or Extend, when they are on the list already), and Remove. The list shows everyone the kick
-- exceptions protect now -- the ones added in game with their time left and who added them, the hand-written file's
-- (permanent, changed only in the file) and, on a helper's GuildKeeper, the guild lead's -- and the guildmates'
-- GuildKeepers receive every change (Core/ExceptionSync.lua). Only a rank that can remove members can change it;
-- anyone else sees it. The store and its rules are Core/Exceptions.lua; /gk exempt does the same from chat.

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("ExceptionsFrame", "kick")

local WIDTH = 708
local ROW_H = 20
local frame, widgets, view
local chosenDays = 30
local selected = nil
local daysBefore = nil     -- the preset chosen before a listed person was put into the boxes

-- "#" first (2026-12-09): the person's place in the guild by join date, blank for someone not in it.
local COLUMNS = {
	{ key = "place", label = "PLACE_HEADER",      x = 8,   w = 38 },
	{ key = "name",  label = "EXEMPT_COL_NAME",   x = 52,  w = 146 },
	{ key = "left",  label = "EXEMPT_COL_LEFT",   x = 202, w = 100 },
	{ key = "by",    label = "EXEMPT_COL_BY",     x = 306, w = 150 },
	{ key = "added", label = "EXEMPT_COL_ADDED",  x = 460, w = 84 },
	{ key = "why",   label = "EXEMPT_COL_REASON", x = 548, w = 130 },
}

-- The sort (2026-12-09): nil keeps the list's own order, soonest to end first. Every column sorts; a
-- second click on the same column reverses it; a blank always goes last.
local sortKey, sortDesc = nil, false
local SORT_VALUE = {
	place = function(r) return r.place end,
	name = function(r) return r.name:lower() end,
	left = function(r) return r.expiresAt == 0 and math.huge or r.expiresAt end,
	by = function(r) return (r.by or ""):lower() end,
	added = function(r) return r.added ~= "" and r.added or nil end,
	why = function(r) return r.why ~= "" and r.why:lower() or nil end,
}

local ORIGIN_WORDS = { file = "EXEMPT_FROM_FILE", setup = "EXEMPT_FROM_SETUP" }
local TABS = { "people", "rules" }
local tab = "people"
local rulesView

local function Fit(button, minWidth, pad)
	return GK.Widgets.FitButton(button, minWidth or 40, pad or 20)
end

local function Button(parent, text, width)
	local b = GK.CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width or 80, 22)
	b:SetText(text)
	local fs = b.GetFontString and b:GetFontString()
	if fs then GK.Style.Apply(fs, "LABEL") end
	return b
end

local function Box(name, parent, width, hintKey)
	local box = GK.CreateFrame("EditBox", name, parent, "InputBoxTemplate")
	box:SetSize(width, 20)
	box:SetAutoFocus(false)
	box:SetMaxLetters(GK.Exceptions.REASON_MAX)
	box.hint = GK.Style.Text(box, "HINT", L[hintKey], "muted", "ARTWORK")
	box.hint:SetPoint("LEFT", box, "LEFT", 2, 0)
	box.hint:SetPoint("RIGHT", box, "RIGHT", -2, 0)
	if box.hint.SetWordWrap then box.hint:SetWordWrap(false) end
	box:SetScript("OnTextChanged", function(self) self.hint:SetShown((self:GetText() or "") == "") end)
	box:SetScript("OnEscapePressed", box.ClearFocus)
	return box
end

--- Everyone the exceptions protect now, as rows: { name, left, until, by, added, why, origin, expiresAt }. `left` is
--- the Until column: the day it ends (2026-12-08: who, until when and why, for every line, the file's timed ones
--- included); `until` adds the time left, for the tooltip.
function UI.Rows(now)
	now = now or GK.Now()
	local out = {}
	local places = GK.Census and GK.Census.JoinPlaces and GK.Census.JoinPlaces(nil, now) or {}
	for _, entry in ipairs(GK.Policy.KickExceptions()) do
		local origin = entry.origin or "file"
		local census = GK.Census and GK.Census.Find and GK.Census.Find(entry.name)
		out[#out + 1] = {
			place = census and places[census.fullName] or nil,
			name = entry.name,
			left = GK.Exceptions.EndDate(entry),
			["until"] = GK.Exceptions.UntilText(entry, now),
			by = entry.addedBy or L[ORIGIN_WORDS[origin] or "EXEMPT_FROM_FILE"],
			added = entry.added or "",
			why = entry.reason or "",
			origin = origin,
			expiresAt = entry.expiresAt or 0,
		}
	end
	table.sort(out, function(a, b)
		local ea, eb = a.expiresAt == 0 and math.huge or a.expiresAt, b.expiresAt == 0 and math.huge or b.expiresAt
		if ea ~= eb then return ea < eb end
		return a.name:lower() < b.name:lower()
	end)
	local value = sortKey and SORT_VALUE[sortKey]
	if value then
		for i = 1, #out do out[i].order = i end
		table.sort(out, function(a, b)
			local x, y = value(a), value(b)
			if x ~= y then
				if x == nil then return false end
				if y == nil then return true end
				if sortDesc then return x > y end
				return x < y
			end
			return a.order < b.order
		end)
	end
	return out
end

--- Sorts the list by a column (nil for its own order).
function UI.SetSort(key, descending)
	if key ~= nil and not SORT_VALUE[key] then key = nil end
	sortKey, sortDesc = key, key ~= nil and descending == true
	if view then view:SetSort(sortKey, sortDesc) end
	if frame then UI.Refresh() end
end

function UI.SortedBy() return sortKey, sortDesc end

local function SetStatus(text)
	if widgets and widgets.status then widgets.status:SetText(text or "") end
end

--- Draws the preset buttons with the chosen one lit.
local function ShowChoice()
	if not widgets then return end
	for _, b in ipairs(widgets.presets) do
		if b.days == chosenDays then b:LockHighlight() else b:UnlockHighlight() end
	end
end

--- Redraws the list and the buttons (who may change it, whether the name is on it).
function UI.Refresh()
	if not frame then return end
	if UI.RefreshRules then UI.RefreshRules() end
	local rows = UI.Rows()
	view:SetData(rows)
	local can = GK.Exceptions.CanEdit()
	local name = widgets.name:GetText() or ""
	local listed = name ~= "" and GK.Exceptions.Find(name) ~= nil
	widgets.add:SetText(listed and L["EXEMPT_EXTEND"] or L["EXEMPT_ADD"])
	Fit(widgets.add, 90)
	widgets.add:SetEnabled(can)
	widgets.remove:SetEnabled(can and listed)
	ShowChoice()
	if not can then
		SetStatus(L["EXEMPT_READ_ONLY"])
	elseif #rows == 0 then
		SetStatus(L["EXEMPT_NONE_YET"])
	else
		SetStatus(format(L["EXEMPT_COUNT"], #rows))
	end
end
UI.Update = UI.Refresh

--- The duration chosen: a preset, or the days typed in the box.
local function Days()
	local typed = widgets.days:GetText() or ""
	if typed ~= "" then return GK.Exceptions.ParseDays(typed) end
	return chosenDays
end

--- Puts a listed person into the boxes with the time they have left, as the Rules tab does: Extend then never cuts a
--- permanent or a longer exception down to the preset that happened to be chosen.
function UI.LoadPerson(name)
	UI.UnloadPerson()
	local rec = GK.Exceptions.Find(name)
	selected = name
	widgets.name:SetText(name)
	if not rec then return false end
	daysBefore = chosenDays
	local ends = rec.expiresAt or 0
	if ends > 0 then
		widgets.days:SetText(tostring(math.max(1, math.ceil((ends - GK.Now()) / GK.Exceptions.DAY))))
	else
		chosenDays = 0
	end
	ShowChoice()
	return true
end

--- Gives the time back to the preset chosen before: that person's time is not the next one's.
function UI.UnloadPerson()
	if daysBefore == nil then return end
	chosenDays, daysBefore = daysBefore, nil
	widgets.days:SetText("")
	ShowChoice()
end

--- Add or Extend from the boxes. Returns what Exceptions.Put returned.
function UI.Add()
	local name = (widgets.name:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local days = Days()
	if not days then
		GK.Warn(L["EXEMPT_BAD_DAYS"], GK.Exceptions.MAX_DAYS)
		return false
	end
	local ok, what, rec = GK.Exceptions.Put(name, days, widgets.reason:GetText())
	if not ok then
		GK.Warn(what)
		SetStatus(what)
		return false
	end
	local text = format(L[what == "updated" and "EXEMPT_EXTENDED" or "EXEMPT_ADDED"], rec.name,
		GK.Exceptions.LeftText(rec, GK.Now()))
	-- a rank below the sync's trust rank: say it stays here, so nobody thinks the guild has it
	local note = GK.Exceptions.LocalOnlyNote()
	if note then text = text .. " " .. note end
	GK.Print(text)
	UI.UnloadPerson()
	widgets.reason:SetText("")
	widgets.days:SetText("")
	UI.Refresh()
	SetStatus(text)
	return true, what, rec
end

--- Remove the named (or selected) person from the in-game list.
function UI.Remove()
	local name = (widgets.name:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if name == "" and selected then name = selected end
	local ok, rec = GK.Exceptions.Remove(name)
	if not ok then
		GK.Warn(rec)
		SetStatus(rec)
		return false
	end
	local text = format(L["EXEMPT_REMOVED"], rec.name)
	local note = GK.Exceptions.LocalOnlyNote()
	if note then text = text .. " " .. note end
	GK.Print(text)
	UI.UnloadPerson()
	widgets.name:SetText("")
	selected = nil
	UI.Refresh()
	SetStatus(text)
	return true
end

--- Chooses a duration preset (days; 0 = Permanent).
function UI.Choose(days)
	chosenDays, daysBefore = days, nil
	if widgets then widgets.days:SetText("") end
	ShowChoice()
end

local BuildRules

local function Build(parent)
	frame = GK.CreateFrame("Frame", "GuildKeeperExceptions", parent or UIParent)
	frame:SetSize(WIDTH, 540)
	widgets = { presets = {}, tabs = {} }
	local root = frame

	-- Two tabs (3.2.1): the people, one by one, and the rules that spare everyone matching them.
	local prevTab
	for _, key in ipairs(TABS) do
		local b = Button(root, L[key == "people" and "EXRULE_TAB_PEOPLE" or "EXRULE_TAB_RULES"], 80)
		Fit(b, 80, 24)
		b.key = key
		if prevTab then b:SetPoint("LEFT", prevTab, "RIGHT", 4, 0) else b:SetPoint("TOPLEFT", root, "TOPLEFT", 14, -8) end
		b:SetScript("OnClick", function() UI.SelectTab(key) end)
		widgets.tabs[key] = b
		prevTab = b
	end
	local pane = GK.CreateFrame("Frame", nil, root)
	pane:SetPoint("TOPLEFT", root, "TOPLEFT", 0, -32)
	pane:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", 0, 0)
	widgets.people = pane
	frame = pane

	local intro = GK.Style.Text(frame, "HINT", L["EXEMPT_INTRO"])
	intro:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -6)
	intro:SetWidth(WIDTH - 28)
	intro:SetJustifyH("LEFT")
	intro:SetWordWrap(true)
	widgets.intro = intro

	-- The name and the reason.
	local nameLabel = GK.Style.Text(frame, "LABEL", L["EXEMPT_NAME_LABEL"])
	nameLabel:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", 0, -12)
	local nameW = math.ceil(nameLabel.GetStringWidth and nameLabel:GetStringWidth() or 60)
	local name = Box("GuildKeeperExceptionsName", frame, 200, "EXEMPT_NAME_HINT")
	name:SetPoint("LEFT", nameLabel, "LEFT", nameW + 10, 0)
	name:SetScript("OnTextChanged", function(self, byUser)
		self.hint:SetShown((self:GetText() or "") == "")
		if byUser then UI.UnloadPerson() end   -- somebody else is meant now
		if widgets.add then UI.Refresh() end
	end)
	local reasonLabel = GK.Style.Text(frame, "LABEL", L["EXEMPT_REASON_LABEL"])
	reasonLabel:SetPoint("LEFT", name, "RIGHT", 16, 0)
	local reasonLabelW = math.ceil(reasonLabel.GetStringWidth and reasonLabel:GetStringWidth() or 60)
	local reasonW = math.max(120, (WIDTH - 28) - nameW - 10 - 200 - 16 - reasonLabelW - 10)
	local reason = Box("GuildKeeperExceptionsReason", frame, reasonW, "EXEMPT_REASON_HINT")
	reason:SetPoint("LEFT", reasonLabel, "LEFT", reasonLabelW + 10, 0)
	widgets.name, widgets.reason = name, reason

	-- How long: the presets, or a number of days.
	local forLabel = GK.Style.Text(frame, "LABEL", L["EXEMPT_FOR_LABEL"])
	forLabel:SetPoint("TOPLEFT", nameLabel, "BOTTOMLEFT", 0, -18)
	local prev = forLabel
	for _, days in ipairs(GK.Exceptions.PRESETS) do
		local b = Button(frame, days == 0 and L["EXEMPT_PERMANENT"] or format(L["EXEMPT_DAYS_BUTTON"], days), 44)
		Fit(b, 40, 16)
		b.days = days
		b:SetPoint("LEFT", prev, "RIGHT", prev == forLabel and 10 or 4, 0)
		b:SetScript("OnClick", function() UI.Choose(days) end)
		widgets.presets[#widgets.presets + 1] = b
		prev = b
	end
	local days = Box("GuildKeeperExceptionsDays", frame, 52, "EXEMPT_DAYS_HINT")
	days:SetMaxLetters(4)
	days:SetPoint("LEFT", prev, "RIGHT", 12, 0)
	days:SetScript("OnEnterPressed", function() UI.Add() end)
	widgets.days = days

	-- Add / Extend and Remove, on their own row so the longest words fit in every language.
	local add = Button(frame, L["EXEMPT_ADD"], 90)
	add:SetPoint("TOPLEFT", forLabel, "BOTTOMLEFT", 0, -14)
	add:SetScript("OnClick", function() UI.Add() end)
	local remove = Button(frame, L["EXEMPT_REMOVE"], 90)
	Fit(remove, 90)
	remove:SetPoint("LEFT", add, "RIGHT", 6, 0)
	remove:SetScript("OnClick", function() UI.Remove() end)
	widgets.add, widgets.remove = add, remove
	name:SetScript("OnEnterPressed", function() UI.Add() end)
	reason:SetScript("OnEnterPressed", function() UI.Add() end)

	local status = GK.Style.Text(frame, "HINT")
	status:SetPoint("LEFT", remove, "RIGHT", 12, 0)
	status:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	status:SetJustifyH("LEFT")
	if status.SetWordWrap then status:SetWordWrap(false) end
	widgets.status = status

	-- The list.
	local cols = {}
	for _, col in ipairs(COLUMNS) do
		cols[#cols + 1] = { key = col.key, label = L[col.label], x = col.x, w = col.w,
			font = GK.Style.ROLES[(col.key == "left" or col.key == "place") and "LABEL" or "BODY"].font,
			text = col.key == "place" and function(rec) return rec.place and GK.Demote.PlaceText(rec.place) or "" end
				or function(rec) return rec[col.key] end }
	end
	view = GK.ListView.New(frame, {
		columns = cols,
		rowHeight = GK.Style.LinesHeight(1, "BODY", ROW_H),
		sort = {
			key = sortKey, desc = sortDesc, tip = L["SORT_TIP"],
			onChange = function(key, desc) UI.SetSort(key, desc) end,
		},
		tooltip = function(rec)
			local lines = { { rec.name, 1, 0.82, 0 } }
			-- Their number in the guild (2026-12-09), the line the game's own roster shows on hover.
			local placeLine, how
			if rec.place and GK.JoinTip then placeLine, how = GK.JoinTip.For(rec.name) end
			if placeLine then lines[#lines + 1] = { placeLine, 1, 0.82, 0 } end
			if how then lines[#lines + 1] = { L["PLACE_HOW_" .. how:upper()], 0.7, 0.7, 0.7 } end
			lines[#lines + 1] = { rec["until"], 1, 1, 1 }
			lines[#lines + 1] = { format(L["EXEMPT_TIP_ADDED"], rec.added ~= "" and rec.added or "?", rec.by), 0.7, 0.7, 0.7 }
			if rec.why ~= "" then lines[#lines + 1] = { rec.why, 1, 1, 1 } end
			return lines
		end,
		onClick = function(rec)
			UI.LoadPerson(rec.name)
		end,
		build = function(row) row:SetWidth(WIDTH - 48) end,
	})
	view.frame:SetPoint("TOPLEFT", add, "BOTTOMLEFT", 0, -12)
	view.frame:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 10)
	widgets.list = view

	frame = root
	BuildRules(root)
	frame:SetScript("OnShow", function() UI.Refresh() end)
	UI.SelectTab(tab)
end

-- ---------------------------------------------------------------------------
-- The Rules tab (3.2.1): kick exceptions by rule, guild-wide (Roster/ExceptionRules.lua)
-- ---------------------------------------------------------------------------

local RULE_COLUMNS = {
	{ key = "name",   label = "EXRULE_COL_NAME",   x = 8,   w = 150 },
	{ key = "state",  label = "EXRULE_COL_ON",     x = 162, w = 44 },
	{ key = "when",   label = "EXRULE_COL_WHEN",   x = 210, w = 300 },
	{ key = "spares", label = "EXRULE_COL_SPARES", x = 514, w = 60 },
	{ key = "ends",   label = "EXRULE_COL_ENDS",   x = 578, w = 100 },
}

--- Shows one tab ("people" or "rules").
function UI.SelectTab(key)
	tab = key == "rules" and "rules" or "people"
	if not widgets then return tab end
	widgets.people:SetShown(tab == "people")
	widgets.rules:SetShown(tab == "rules")
	for k, b in pairs(widgets.tabs) do
		if k == tab then b:LockHighlight() else b:UnlockHighlight() end
	end
	UI.Refresh()
	return tab
end

function UI.Tab() return tab end

--- Every exception rule as a row: { name, state, when, spares, ends, rule }.
function UI.RuleRows(now)
	now = now or GK.Now()
	local out = {}
	local rules = GK.ExceptionRules
	for _, rule in ipairs(rules and rules.All() or {}) do
		local live = rules.IsLive(rule, now)
		out[#out + 1] = {
			name = rule.name,
			state = live and L["EXRULE_ON"] or (rule.on == false and L["EXRULE_OFF"] or L["EXEMPT_ENDED"]),
			when = rules.Render(rule.when, true),
			spares = tostring(rules.Preview(rule, nil, now).spares),
			ends = rules.EndsText(rule, now),
			why = rule.reason or "",
			by = rule.by,
			rule = rule,
		}
	end
	return out
end

local function RuleStatus(text)
	if widgets and widgets.ruleStatus then widgets.ruleStatus:SetText(text or "") end
end

-- The rule the boxes were filled from: { key, days, touched }. The Days box shows whole days left, so saving it back
-- unread moved the end: a rule already over came back for a day, and any other gained up to a day on every save.
local loaded = nil

local function Remember(rule)
	loaded = { key = GK.ExceptionRules.Key(rule.name), days = widgets.ruleEnds:GetText() or "", touched = false }
end

--- The end `old` keeps when its Days box was not touched since it was loaded, or nil when the boxes decide.
local function KeptEnd(old, days)
	if not (loaded and old and (old.ends or 0) > 0) then return nil end
	if loaded.touched or loaded.key ~= GK.ExceptionRules.Key(old.name) or loaded.days ~= days then return nil end
	return old.ends
end

--- Whether a rule or a draft has an end that has passed.
local function Over(rule)
	return (rule.ends or 0) > 0 and rule.ends <= GK.Now()
end

--- The rule the boxes describe: `{ name, when, reason, on, ends }` (ends as a time), or nil and why.
function UI.RuleDraft(now)
	if not widgets then return nil, "" end
	local rules = GK.ExceptionRules
	local parsed, why = rules.Parse(widgets.ruleWhen:GetText() or "", GK.RuleGrammar.RankLookup())
	if not parsed then return nil, why end
	local name = (widgets.ruleName:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local endsText = widgets.ruleEnds:GetText() or ""
	local ends = parsed.ends or 0
	if endsText ~= "" then
		ends = GK.Exceptions.ParseDays(endsText)
		if not ends then return nil, format(L["EXRULE_BAD_DAYS"], rules.DAYS_MAX) end
	end
	local reason = widgets.ruleReason:GetText() or ""
	if reason == "" then reason = parsed.reason end
	local old = rules.Get(name)
	local on = parsed.on
	if old then on = old.on ~= false end
	-- an "ends 10d" written in the conditions was typed, so it counts over an untouched box
	local kept = (parsed.ends or 0) == 0 and KeptEnd(old, endsText) or nil
	return {
		name = name, when = parsed.when, reason = reason,
		on = on,
		ends = kept or (ends > 0 and (now or GK.Now()) + ends * GK.Exceptions.DAY or 0),
	}
end

--- The preview line: what the rule in the boxes would spare now, before it is saved.
function UI.PreviewRule()
	if not widgets then return nil end
	if (widgets.ruleWhen:GetText() or "") == "" then
		RuleStatus(L["EXRULE_HINT_EMPTY"])
		return nil
	end
	local draft, why = UI.RuleDraft()
	if not draft then
		RuleStatus(why)
		return nil
	end
	local p = GK.ExceptionRules.Preview(draft)
	if Over(draft) then
		RuleStatus(L["EXRULE_OVER"])
		return p
	end
	RuleStatus(format(L["EXRULE_PREVIEW"], p.spares, p.kept))
	return p
end

--- Redraws the rules list and the buttons.
function UI.RefreshRules()
	if not (widgets and widgets.rules and rulesView) then return end
	local rows = UI.RuleRows()
	rulesView:SetData(rows)
	local can = GK.Exceptions.CanEdit()
	local name = widgets.ruleName:GetText() or ""
	local rule = name ~= "" and GK.ExceptionRules.Get(name) or nil
	widgets.ruleSave:SetEnabled(can)
	widgets.ruleDelete:SetEnabled(can and rule ~= nil)
	widgets.ruleToggle:SetEnabled(can and rule ~= nil)
	widgets.ruleToggle:SetText(rule and rule.on == false and L["EXRULE_SWITCH_ON"] or L["EXRULE_SWITCH_OFF"])
	Fit(widgets.ruleToggle, 90)
	if not can then
		RuleStatus(L["EXEMPT_READ_ONLY"])
	elseif (widgets.ruleWhen:GetText() or "") ~= "" then
		UI.PreviewRule()
	elseif #rows == 0 then
		RuleStatus(L["EXRULE_NONE_YET"])
	else
		RuleStatus(format(L["EXRULE_COUNT"], #rows))
	end
end

local function Said(text)
	local note = GK.Exceptions.LocalOnlyNote()
	if note then text = text .. " " .. note end
	GK.Print(text)
	return text
end

--- Saves the rule in the boxes (a new one, or the one of that name replaced).
function UI.SaveRule()
	local draft, why = UI.RuleDraft()
	if not draft then
		GK.Warn(why)
		RuleStatus(why)
		return false
	end
	local ok, what, rule = GK.ExceptionRules.Put(draft)
	if not ok then
		GK.Warn(what)
		RuleStatus(what)
		return false
	end
	local text = Said(format(L["EXRULE_SAVED"], rule.name, GK.ExceptionRules.Preview(rule).spares))
	if Over(rule) then text = L["EXRULE_OVER"] end
	Remember(rule)
	UI.RefreshRules()
	RuleStatus(text)
	return true, what, rule
end

--- Switches the rule named in the box on or off.
function UI.ToggleRule()
	local name = widgets.ruleName:GetText() or ""
	local rule = GK.ExceptionRules.Get(name)
	if not rule then return false end
	local ok, what, saved = GK.ExceptionRules.SetOn(name, rule.on == false)
	if not ok then
		GK.Warn(what)
		RuleStatus(what)
		return false
	end
	local text = Said(format(L[saved.on and "EXRULE_SWITCHED_ON" or "EXRULE_SWITCHED_OFF"], saved.name))
	UI.RefreshRules()
	RuleStatus(text)
	return true
end

--- Deletes the rule named in the box.
function UI.DeleteRule()
	local name = widgets.ruleName:GetText() or ""
	local ok, rule = GK.ExceptionRules.Remove(name)
	if not ok then
		GK.Warn(rule)
		RuleStatus(rule)
		return false
	end
	local text = Said(format(L["EXRULE_REMOVED"], rule.name))
	UI.ClearRule()
	RuleStatus(text)
	return true
end

--- Empties the boxes for a new rule.
function UI.ClearRule()
	for _, key in ipairs({ "ruleName", "ruleReason", "ruleWhen", "ruleEnds" }) do widgets[key]:SetText("") end
	loaded = nil
	UI.RefreshRules()
end

--- Puts a saved rule into the boxes to change it.
function UI.LoadRule(name)
	local rule = GK.ExceptionRules.Get(name)
	if not rule then return false end
	widgets.ruleName:SetText(rule.name)
	widgets.ruleReason:SetText(rule.reason or "")
	widgets.ruleWhen:SetText(GK.ExceptionRules.Render(rule.when, true))
	local left = (rule.ends or 0) > GK.Now() and math.ceil((rule.ends - GK.Now()) / GK.Exceptions.DAY) or nil
	widgets.ruleEnds:SetText(left and tostring(left) or "")
	Remember(rule)
	UI.RefreshRules()
	return true
end

function BuildRules(root)
	local pane = GK.CreateFrame("Frame", nil, root)
	pane:SetPoint("TOPLEFT", root, "TOPLEFT", 0, -32)
	pane:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", 0, 0)
	widgets.rules = pane

	local intro = GK.Style.Text(pane, "HINT", L["EXRULE_INTRO"])
	intro:SetPoint("TOPLEFT", pane, "TOPLEFT", 14, -6)
	intro:SetWidth(WIDTH - 28)
	intro:SetJustifyH("LEFT")
	intro:SetWordWrap(true)
	widgets.ruleIntro = intro

	local nameLabel = GK.Style.Text(pane, "LABEL", L["EXRULE_NAME_LABEL"])
	nameLabel:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", 0, -12)
	local nameW = math.ceil(nameLabel.GetStringWidth and nameLabel:GetStringWidth() or 60)
	local name = Box("GuildKeeperExceptionRuleName", pane, 180, "EXRULE_NAME_HINT")
	name:SetMaxLetters(GK.ExceptionRules.NAME_MAX)
	name:SetPoint("LEFT", nameLabel, "LEFT", nameW + 10, 0)
	name:SetScript("OnTextChanged", function(self)
		self.hint:SetShown((self:GetText() or "") == "")
		if widgets.ruleSave then UI.RefreshRules() end
	end)
	local reasonLabel = GK.Style.Text(pane, "LABEL", L["EXEMPT_REASON_LABEL"])
	reasonLabel:SetPoint("LEFT", name, "RIGHT", 16, 0)
	local reasonLabelW = math.ceil(reasonLabel.GetStringWidth and reasonLabel:GetStringWidth() or 60)
	local reasonW = math.max(120, (WIDTH - 28) - nameW - 10 - 180 - 16 - reasonLabelW - 10)
	local reason = Box("GuildKeeperExceptionRuleReason", pane, reasonW, "EXRULE_REASON_HINT")
	reason:SetPoint("LEFT", reasonLabel, "LEFT", reasonLabelW + 10, 0)

	local whenLabel = GK.Style.Text(pane, "LABEL", L["EXRULE_WHEN_LABEL"])
	whenLabel:SetPoint("TOPLEFT", nameLabel, "BOTTOMLEFT", 0, -18)
	local whenW = math.ceil(whenLabel.GetStringWidth and whenLabel:GetStringWidth() or 60)
	local when = Box("GuildKeeperExceptionRuleWhen", pane, (WIDTH - 28) - whenW - 10, "EXRULE_WHEN_HINT")
	when:SetMaxLetters(240)
	when:SetPoint("LEFT", whenLabel, "LEFT", whenW + 10, 0)
	when:SetScript("OnTextChanged", function(self)
		self.hint:SetShown((self:GetText() or "") == "")
		if widgets.ruleSave then UI.PreviewRule() end
	end)
	local keys = GK.Style.Text(pane, "HINT", L["EXRULE_KEYWORDS"], "muted")
	keys:SetPoint("TOPLEFT", whenLabel, "BOTTOMLEFT", 0, -10)
	keys:SetWidth(WIDTH - 28)
	keys:SetJustifyH("LEFT")
	keys:SetWordWrap(true)

	local endsLabel = GK.Style.Text(pane, "LABEL", L["EXRULE_ENDS_LABEL"])
	endsLabel:SetPoint("TOPLEFT", keys, "BOTTOMLEFT", 0, -14)
	local endsW = math.ceil(endsLabel.GetStringWidth and endsLabel:GetStringWidth() or 40)
	local ends = Box("GuildKeeperExceptionRuleEnds", pane, 70, "EXRULE_ENDS_HINT")
	ends:SetMaxLetters(5)
	ends:SetScript("OnTextChanged", function(self, typed)
		self.hint:SetShown((self:GetText() or "") == "")
		if not typed then return end
		if loaded then loaded.touched = true end
		if widgets.ruleSave then UI.PreviewRule() end
	end)
	ends:SetPoint("LEFT", endsLabel, "LEFT", endsW + 10, 0)
	widgets.ruleName, widgets.ruleReason, widgets.ruleWhen, widgets.ruleEnds = name, reason, when, ends

	local save = Button(pane, L["EXRULE_SAVE"], 80)
	Fit(save, 80)
	save:SetPoint("LEFT", ends, "RIGHT", 14, 0)
	save:SetScript("OnClick", function() UI.SaveRule() end)
	local toggle = Button(pane, L["EXRULE_SWITCH_OFF"], 90)
	Fit(toggle, 90)
	toggle:SetPoint("LEFT", save, "RIGHT", 6, 0)
	toggle:SetScript("OnClick", function() UI.ToggleRule() end)
	local delete = Button(pane, L["EXRULE_DELETE"], 80)
	Fit(delete, 80)
	delete:SetPoint("LEFT", toggle, "RIGHT", 6, 0)
	delete:SetScript("OnClick", function() UI.DeleteRule() end)
	local new = Button(pane, L["EXRULE_NEW"], 70)
	Fit(new, 70)
	new:SetPoint("LEFT", delete, "RIGHT", 6, 0)
	new:SetScript("OnClick", function() UI.ClearRule() end)
	widgets.ruleSave, widgets.ruleToggle, widgets.ruleDelete, widgets.ruleNew = save, toggle, delete, new
	for _, box in ipairs({ name, reason, when, ends }) do box:SetScript("OnEnterPressed", function() UI.SaveRule() end) end

	local status = GK.Style.Text(pane, "HINT")
	status:SetPoint("TOPLEFT", endsLabel, "BOTTOMLEFT", 0, -14)
	status:SetPoint("RIGHT", pane, "RIGHT", -14, 0)
	status:SetJustifyH("LEFT")
	if status.SetWordWrap then status:SetWordWrap(false) end
	widgets.ruleStatus = status

	local cols = {}
	for _, col in ipairs(RULE_COLUMNS) do
		cols[#cols + 1] = { key = col.key, label = L[col.label], x = col.x, w = col.w,
			font = GK.Style.ROLES[(col.key == "state" or col.key == "spares") and "LABEL" or "BODY"].font,
			text = function(rec) return rec[col.key] end }
	end
	rulesView = GK.ListView.New(pane, {
		columns = cols,
		rowHeight = GK.Style.LinesHeight(1, "BODY", ROW_H),
		tooltip = function(rec)
			local lines = { { rec.name, 1, 0.82, 0 }, { rec.when, 1, 1, 1 } }
			if rec.why ~= "" then lines[#lines + 1] = { rec.why, 0.8, 0.8, 0.8 } end
			if rec.by then lines[#lines + 1] = { format(L["EXRULE_BY"], rec.by), 0.7, 0.7, 0.7 } end
			return lines
		end,
		onClick = function(rec) UI.LoadRule(rec.name) end,
		build = function(row) row:SetWidth(WIDTH - 48) end,
	})
	rulesView.frame:SetPoint("TOPLEFT", status, "BOTTOMLEFT", 0, -10)
	rulesView.frame:SetPoint("BOTTOMRIGHT", pane, "BOTTOMRIGHT", -14, 10)
	widgets.ruleList = rulesView
	pane:Hide()
end

--- The pane the Roster window mounts on its Exceptions tab.
function UI.Page(parent)
	if not frame then Build(parent) end
	return frame
end

-- reach-audit: queried by unit tests and the layout audits.
function UI.Widgets()
	return widgets
end

--- Opens the Exceptions tab.
function UI.Show()
	return GK.RosterWindow and GK.RosterWindow.Open and GK.RosterWindow.Open("exceptions") or false
end

local busHandler
function UI:OnEnable()
	if busHandler then return end
	busHandler = function() if frame and frame:IsVisible() then UI.Refresh() end end
	GK.Bus.Subscribe("exceptions", busHandler)
end

function UI:OnDisable()
	if busHandler then GK.Bus.Unsubscribe("exceptions", busHandler) end
	busHandler = nil
end
