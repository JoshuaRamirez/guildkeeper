select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/WatchListFrame.lua" -- stamp
-- WatchListFrame.lua
-- Layer: UI. The "Watch list" page of the options panel (2.5.19).
--
-- Every control for the watch list is here, on its own page (his rule: a mode
-- gets a visible control on the page it affects): add a person, edit one, and
-- take one off. The list and its matching are Data/WatchList.lua; this file
-- only shows it and writes it. One press from a queue row or a Roster
-- Standings row adds someone too (their Watch buttons).

local ADDON, GK = ...
local L = GK.L

local UI = GK.NewModule("WatchListFrame")

local WIDTH, HEIGHT = 620, 620
local ROW_HEIGHT = 44   -- two BODY-sized lines (GK.Style) with room for a 125%+ text size
local FALLBACK_ROWS = 6

local frame, widgets
local rows, offset = {}, 0
local editing           -- the id being edited, or nil for a new entry
local Refresh

--- Gives a button its text, and widens it when the text needs more than it has.
local function Label(b, text)
	b:SetText(text)
	local fs = b.GetFontString and b:GetFontString()
	local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
	b:SetWidth(math.max(b:GetWidth(), math.ceil(sw + 16)))
end

local function Button(parent, text, width)
	local b = GK.CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 22)
	Label(b, text)
	return b
end

local function Text(parent, role, tint)
	local fs = GK.Style.Text(parent, role or "BODY", nil, tint)
	fs:SetWordWrap(true)
	return fs
end

local function Field(parent, label, width)
	local fs = GK.Style.Text(parent, "LABEL", label)
	fs:SetHeight(20)
	fs:SetJustifyH("LEFT")
	fs:SetWordWrap(false)
	local box = GK.CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	box:SetHeight(20)
	GK.Style.Apply(box, "INPUT")
	if width then box:SetWidth(width) end
	box:SetAutoFocus(false)
	if box.SetJustifyH then box:SetJustifyH("LEFT") end
	box:SetScript("OnEscapePressed", box.ClearFocus)
	box:SetScript("OnEnterPressed", box.ClearFocus)
	-- +14px clears InputBoxTemplate's ~6px left border overhang cleanly at any text scale.
	box:SetPoint("LEFT", fs, "RIGHT", 14, 0)
	return fs, box
end

local function CheckBox(parent, label)
	local cb = GK.CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	cb:SetSize(24, 24)
	cb.label = GK.Style.Text(cb, "BODY")
	cb.label:SetPoint("LEFT", cb, "RIGHT", 2, 0)
	cb.label:SetText(label)
	cb.label:SetWordWrap(false)
	local lw = cb.label.GetStringWidth and cb.label:GetStringWidth() or 0
	if cb.SetHitRectInsets then cb:SetHitRectInsets(0, -(lw + 6), 0, 0) end
	return cb
end

--- Friendly display label for a stored canonical `where` value ("game", "discord", "game+discord").
local function WhereText(where)
	local w = type(where) == "string" and where:lower():gsub("%s+", "") or ""
	if w == "game" then return L["WATCH_WHERE_GAME"] end
	if w == "discord" then return L["WATCH_WHERE_DISCORD"] end
	if w == "game+discord" then return L["WATCH_WHERE_BOTH"] end
	return (type(where) == "string" and where ~= "") and where or "?"
end

-- ---------------------------------------------------------------------------
-- Text
-- ---------------------------------------------------------------------------

local function Join(list)
	if type(list) ~= "table" then return "" end
	return table.concat(list, ", ")
end

--- One line for a row: names, Discord names, date and where, then the reason.
function UI.RowText(entry)
	local names = Join(entry.names)
	if names == "" then names = L["WATCH_NO_GAME_NAME"] end
	local discord = Join(entry.discordNames)
	local head = discord ~= "" and format(L["WATCH_ROW_DISCORD"], names, discord) or names
	local reason = (entry.reason and entry.reason ~= "") and entry.reason or L["WATCH_NO_REASON"]
	return format(L["WATCH_ROW"], head, entry.date or "?", WhereText(entry.where)), reason
end

function UI.CountText()
	local n = GK.WatchList.Count()
	return n == 1 and L["WATCH_COUNT_ONE"] or format(L["WATCH_COUNT"], n)
end

-- ---------------------------------------------------------------------------
-- The editor
-- ---------------------------------------------------------------------------

local function ReadWhere()
	local inGame = widgets.whereGame and widgets.whereGame:GetChecked() and true or false
	local inDiscord = widgets.whereDiscord and widgets.whereDiscord:GetChecked() and true or false
	if inGame and inDiscord then return "game+discord" end
	if inDiscord then return "discord" end
	return "game"
end

local function ApplyWhere(where)
	local w = type(where) == "string" and where:lower() or "game"
	local hasGame = w:find("game", 1, true) ~= nil
	local hasDiscord = w:find("discord", 1, true) ~= nil
	if not hasGame and not hasDiscord then hasGame = true end
	if widgets.whereGame then widgets.whereGame:SetChecked(hasGame) end
	if widgets.whereDiscord then widgets.whereDiscord:SetChecked(hasDiscord) end
end

--- What the editor's boxes hold, as WatchList fields.
function UI.Fields()
	return {
		names = GK.WatchList.SplitNames(widgets.names:GetText()),
		discordNames = GK.WatchList.SplitNames(widgets.discord:GetText()),
		date = widgets.date:GetText() or "",
		where = ReadWhere(),
		reason = widgets.reason:GetText() or "",
	}
end

--- Fills the editor with an entry, or empties it for a new one.
function UI.Edit(id)
	UI.Page()
	local entry = id and GK.WatchList.Get(id)
	editing = entry and entry.id or nil
	widgets.names:SetText(entry and Join(entry.names) or "")
	widgets.discord:SetText(entry and Join(entry.discordNames) or "")
	widgets.date:SetText(entry and entry.date or date("%Y-%m-%d", time()))
	ApplyWhere(entry and entry.where or "game")
	widgets.reason:SetText(entry and entry.reason or "")
	Refresh()
	return editing
end

function UI.Editing() return editing end

--- Saves the editor: a new entry, or the changes to the one being edited.
--- @return table|nil entry, string? why
function UI.Save()
	UI.Page()
	local fields = UI.Fields()
	local entry, why
	if editing then
		entry, why = GK.WatchList.Update(editing, fields)
	else
		entry, why = GK.WatchList.Add(fields)
	end
	if not entry then
		if why then GK.Warn(why) end
		return nil, why
	end
	GK.Print(format(editing and L["WATCH_SAVED"] or L["WATCH_ADDED"], GK.WatchList.Label(entry)))
	UI.Edit(nil)
	return entry
end

--- Takes the person on a row off the list.
function UI.RemoveEntry(id)
	local entry = GK.WatchList.Get(id)
	if not entry or not GK.WatchList.Remove(id) then return false end
	if editing == id then UI.Edit(nil) end
	GK.Print(format(L["WATCH_REMOVED"], GK.WatchList.Label(entry)))
	Refresh()
	return true
end

-- ---------------------------------------------------------------------------
-- The list
-- ---------------------------------------------------------------------------

local function Fit()
	local height = widgets.listArea:GetHeight() or 0
	if height < ROW_HEIGHT then return FALLBACK_ROWS end
	return math.max(1, math.floor(height / ROW_HEIGHT))
end

local function Row(i)
	if rows[i] then return rows[i] end
	local listArea = widgets.listArea
	---@type table
	local row = CreateFrame("Frame", nil, listArea)
	row:SetHeight(ROW_HEIGHT - 4)
	row:SetPoint("TOPLEFT", listArea, "TOPLEFT", 0, -(i - 1) * ROW_HEIGHT)
	row:SetPoint("RIGHT", listArea, "RIGHT", -22, 0)

	row.remove = Button(row, L["WATCH_REMOVE"], 70)
	row.remove:SetHeight(18)
	row.remove:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
	row.edit = Button(row, L["WATCH_EDIT"], 50)
	row.edit:SetHeight(18)
	row.edit:SetPoint("RIGHT", row.remove, "LEFT", -4, 0)

	row.title = GK.Style.Text(row, "LABEL")
	row.title:SetPoint("TOPLEFT", row, "TOPLEFT", 2, -2)
	row.title:SetPoint("RIGHT", row.edit, "LEFT", -8, 0)
	row.title:SetJustifyH("LEFT")
	row.title:SetWordWrap(false)

	row.reason = GK.Style.Text(row, "BODY")
	row.reason:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 0, -3)
	row.reason:SetPoint("RIGHT", row, "RIGHT", 0, 0)
	row.reason:SetJustifyH("LEFT")
	row.reason:SetWordWrap(false)

	-- A reason longer than the row is cut short on it (one line, as every row is), so the whole reason, and the
	-- names, are in the row's tooltip: what a guild lead wrote down about someone must be readable somewhere.
	row:EnableMouse(true)
	row:SetScript("OnEnter", function(self)
		if not self.fullTitle then return end
		GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
		GameTooltip:AddLine(self.fullTitle, 1.0, 0.45, 0.35, true)
		GameTooltip:AddLine(self.fullReason or "", 1, 1, 1, true)
		GameTooltip:Show()
	end)
	row:SetScript("OnLeave", function() GameTooltip:Hide() end)

	row.edit:SetScript("OnClick", function() if row.id then UI.Edit(row.id) end end)
	row.remove:SetScript("OnClick", function() if row.id then UI.RemoveEntry(row.id) end end)

	rows[i] = row
	return row
end

local function RefreshList()
	local entries = GK.WatchList.Entries()
	local fit = Fit()
	local overflow = math.max(0, #entries - fit)
	if offset > overflow then offset = overflow end
	widgets.slider:SetMinMaxValues(0, overflow)
	widgets.slider:SetShown(overflow > 0)
	widgets.empty:SetShown(#entries == 0)

	for i = 1, math.max(fit, #rows) do
		local entry = entries[offset + i]
		if i <= fit and entry then
			local row = Row(i)
			row.id = entry.id
			local title, reason = UI.RowText(entry)
			row.title:SetText(title)
			row.reason:SetText(reason)
			row.fullTitle, row.fullReason = title, reason
			if entry.id == editing then
				row.title:SetTextColor(1.0, 0.82, 0.0)
			else
				row.title:SetTextColor(1.0, 0.45, 0.35)
			end
			row:Show()
		elseif rows[i] then
			rows[i].id = nil
			rows[i].fullTitle, rows[i].fullReason = nil, nil
			rows[i]:Hide()
		end
	end
	GK.Widgets.RenewTip(rows)
end

local function AlignLabels()
	if not widgets or not widgets.labels then return end
	local maxW = 104
	for _, lbl in ipairs(widgets.labels) do
		local sw = lbl.GetStringWidth and lbl:GetStringWidth() or 0
		if sw > maxW then maxW = sw end
	end
	local colW = math.ceil(maxW + 10)
	for _, lbl in ipairs(widgets.labels) do
		lbl:SetWidth(colW)
	end
end

Refresh = function()
	if not frame or not frame:IsVisible() then return end
	AlignLabels()
	widgets.count:SetText(UI.CountText())
	widgets.save:SetText(editing and L["WATCH_SAVE"] or L["WATCH_ADD"])
	widgets.new:SetShown(editing ~= nil)
	RefreshList()
end

UI.Refresh = function() if Refresh then Refresh() end end

-- ---------------------------------------------------------------------------
-- Building
-- ---------------------------------------------------------------------------

local function Build()
	frame = GK.CanvasPage("GuildKeeperWatchList", WIDTH, HEIGHT, L["OPT_SECTION_WATCH"])
	widgets = { frame = frame, rows = rows }

	local intro = Text(frame)
	intro:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, frame.contentTop)
	intro:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, frame.contentTop)
	local introText = L["WATCH_INTRO"]
	local introSync = rawget(L, "WATCH_INTRO_SYNC")
	if type(introSync) == "string" and introSync ~= "" then
		introText = introText .. " " .. introSync
	end
	intro:SetText(introText)
	widgets.intro = intro

	local namesLabel, names = Field(frame, L["WATCH_FIELD_NAMES"])
	namesLabel:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", 0, -14)
	names:SetPoint("RIGHT", frame, "RIGHT", -16, 0)
	widgets.names = names

	local discordLabel, discord = Field(frame, L["WATCH_FIELD_DISCORD"])
	discordLabel:SetPoint("TOPLEFT", namesLabel, "BOTTOMLEFT", 0, -8)
	discord:SetPoint("RIGHT", frame, "RIGHT", -16, 0)
	widgets.discord = discord

	local dateLabel, dateBox = Field(frame, L["WATCH_FIELD_DATE"], 105)
	dateLabel:SetPoint("TOPLEFT", discordLabel, "BOTTOMLEFT", 0, -8)
	widgets.date = dateBox

	local whereLabel = GK.Style.Text(frame, "LABEL", L["WATCH_FIELD_WHERE"])
	whereLabel:SetHeight(20)
	whereLabel:SetJustifyH("LEFT")
	whereLabel:SetWordWrap(false)
	whereLabel:SetPoint("LEFT", dateBox, "RIGHT", 22, 0)

	local whereGame = CheckBox(frame, L["WATCH_WHERE_GAME"])
	whereGame:SetPoint("LEFT", whereLabel, "RIGHT", 8, 0)
	widgets.whereGame = whereGame

	local whereDiscord = CheckBox(frame, L["WATCH_WHERE_DISCORD"])
	whereDiscord:SetPoint("LEFT", whereGame.label, "RIGHT", 16, 0)
	widgets.whereDiscord = whereDiscord

	-- At least one place stays checked: unchecking the only checked box switches to the other.
	whereGame:SetScript("OnClick", function(self)
		if not self:GetChecked() and not whereDiscord:GetChecked() then
			whereDiscord:SetChecked(true)
		end
	end)
	whereDiscord:SetScript("OnClick", function(self)
		if not self:GetChecked() and not whereGame:GetChecked() then
			whereGame:SetChecked(true)
		end
	end)

	local reasonLabel, reason = Field(frame, L["WATCH_FIELD_REASON"])
	reasonLabel:SetPoint("TOPLEFT", dateLabel, "BOTTOMLEFT", 0, -8)
	reason:SetPoint("RIGHT", frame, "RIGHT", -16, 0)
	widgets.reason = reason

	widgets.labels = { namesLabel, discordLabel, dateLabel, reasonLabel }
	AlignLabels()

	-- one button, two labels: as wide as the longer of them needs
	local save = Button(frame, L["WATCH_SAVE"], 120)
	Label(save, L["WATCH_ADD"])
	save:SetPoint("TOPLEFT", reasonLabel, "BOTTOMLEFT", 0, -12)
	save:SetScript("OnClick", function() UI.Save() end)
	widgets.save = save

	local new = Button(frame, L["WATCH_NEW"], 100)
	new:SetPoint("LEFT", save, "RIGHT", 8, 0)
	new:SetScript("OnClick", function() UI.Edit(nil) end)
	widgets.new = new

	local count = GK.Style.Text(frame, "HINT")
	count:SetPoint("LEFT", new, "RIGHT", 12, 0)
	count:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	count:SetWordWrap(false)
	widgets.count = count

	local hint = Text(frame, "HINT", "tip")
	hint:SetPoint("TOPLEFT", save, "BOTTOMLEFT", 0, -8)
	GK.Style.FillWidth(hint, frame, 14)
	local hintText = L["WATCH_HINT"]
	local hintSync = rawget(L, "WATCH_HINT_SYNC")
	if type(hintSync) == "string" and hintSync ~= "" then
		hintText = hintText .. " " .. hintSync
	end
	hint:SetText(hintText)
	widgets.hint = hint

	local listArea = CreateFrame("Frame", nil, frame)
	listArea:SetPoint("TOPLEFT", hint, "BOTTOMLEFT", 0, -10)
	listArea:SetPoint("RIGHT", frame, "RIGHT", -12, 0)
	listArea:SetPoint("BOTTOM", frame, "BOTTOM", 0, 12)
	widgets.listArea = listArea

	local empty = Text(listArea, "MUTED")
	empty:SetPoint("TOPLEFT", listArea, "TOPLEFT", 2, -2)
	empty:SetText(L["WATCH_EMPTY"])
	widgets.empty = empty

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

	frame:SetScript("OnShow", function() Refresh() end)
	dateBox:SetText(date("%Y-%m-%d", time()))
	ApplyWhere("game")
	Row(1)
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
	return GK.Settings.OpenTo("watch")
end

function UI:OnEnable()
	GK.Bus.Subscribe("changed", function() Refresh() end)
end
