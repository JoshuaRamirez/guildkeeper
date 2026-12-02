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

local COLUMNS = {
	{ key = "name",  label = "EXEMPT_COL_NAME",   x = 8,   w = 190 },
	{ key = "left",  label = "EXEMPT_COL_LEFT",   x = 202, w = 100 },
	{ key = "by",    label = "EXEMPT_COL_BY",     x = 306, w = 150 },
	{ key = "added", label = "EXEMPT_COL_ADDED",  x = 460, w = 84 },
	{ key = "why",   label = "EXEMPT_COL_REASON", x = 548, w = 130 },
}

local ORIGIN_WORDS = { file = "EXEMPT_FROM_FILE", setup = "EXEMPT_FROM_SETUP" }

local function Fit(button, minWidth, pad)
	local fs = button.GetFontString and button:GetFontString()
	local w = fs and (fs.GetUnboundedStringWidth and fs:GetUnboundedStringWidth() or fs:GetStringWidth()) or 0
	local width = math.max(minWidth or 40, math.ceil(w + (pad or 20)))
	button:SetWidth(width)
	return width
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

--- Everyone the exceptions protect now, as rows: { name, left, by, added, why, origin, expiresAt }.
function UI.Rows(now)
	now = now or GK.Now()
	local out = {}
	for _, entry in ipairs(GK.Policy.KickExceptions()) do
		local origin = entry.origin or "file"
		out[#out + 1] = {
			name = entry.name,
			left = entry.expiresAt and GK.Exceptions.LeftText(entry, now) or L["EXEMPT_PERMANENT"],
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
	return out
end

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
	widgets.name:SetText("")
	selected = nil
	UI.Refresh()
	SetStatus(text)
	return true
end

--- Chooses a duration preset (days; 0 = Permanent).
function UI.Choose(days)
	chosenDays = days
	if widgets then widgets.days:SetText("") end
	ShowChoice()
end

local function Build(parent)
	frame = GK.CreateFrame("Frame", "GuildKeeperExceptions", parent or UIParent)
	frame:SetSize(WIDTH, 540)
	widgets = { presets = {} }

	local intro = GK.Style.Text(frame, "HINT", L["EXEMPT_INTRO"])
	intro:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, -10)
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
	name:SetScript("OnTextChanged", function(self)
		self.hint:SetShown((self:GetText() or "") == "")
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
			font = GK.Style.ROLES[col.key == "left" and "LABEL" or "BODY"].font,
			text = function(rec) return rec[col.key] end }
	end
	view = GK.ListView.New(frame, {
		columns = cols,
		rowHeight = GK.Style.LinesHeight(1, "BODY", ROW_H),
		tooltip = function(rec)
			local lines = { { rec.name, 1, 0.82, 0 } }
			if rec.origin ~= "game" then lines[#lines + 1] = { L[ORIGIN_WORDS[rec.origin] or "EXEMPT_FROM_FILE"], 0.7, 0.7, 0.7 } end
			if rec.why ~= "" then lines[#lines + 1] = { rec.why, 1, 1, 1 } end
			return lines
		end,
		onClick = function(rec)
			selected = rec.name
			widgets.name:SetText(rec.name)
		end,
		build = function(row) row:SetWidth(WIDTH - 48) end,
	})
	view.frame:SetPoint("TOPLEFT", add, "BOTTOMLEFT", 0, -12)
	view.frame:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 10)
	widgets.list = view

	frame:SetScript("OnShow", function() UI.Refresh() end)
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
