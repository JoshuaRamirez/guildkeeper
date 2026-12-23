select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/DeparturesFrame.lua" -- stamp
-- DeparturesFrame.lua
-- Layer: UI. The "Removed & Left" page of the options panel (2026-12-04, task:guildkeeper-kick-exclusion).
--
-- Everyone recruiting quietly leaves alone (Data/Departures.lua): the people removed from the guild and the people who
-- left it lately, with when, and one press to let a wrongly blocked character be recruited again (Unblock) or to keep
-- one out by hand (Keep out). A guild that trims its ranks has hundreds here (736 on the guild lead's, 2026-12-22), so
-- the search box narrows the list; it is not the name box, where Enter keeps the typed name out. His rule that a mode gets a visible control on the page it affects: the switch and the
-- two lengths are on the History settings (UI/Settings.lua); this page is the list. "/gkeeper kicked" is the same
-- from chat, and its word is registered here, so the core's slash file keeps its count of top-level registrations.

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("DeparturesFrame")

local WIDTH, HEIGHT = 620, 560
local ROW_HEIGHT = 26
local FALLBACK_ROWS = 8

local frame, widgets
local rows, offset = {}, 0
local entries, search = {}, ""   -- what the list shows, made at a refresh; a scroll only paints it again
local WHEEL_ROWS = 3
local Refresh
local onChanged

local function Button(parent, text, width)
	local b = GK.CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 22)
	b:SetText(text)
	local fs = b.GetFontString and b:GetFontString()
	local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
	b:SetWidth(math.max(width, math.ceil(sw + 16)))
	return b
end

local function Text(parent, role, tint)
	local fs = GK.Style.Text(parent, role or "BODY", nil, tint)
	fs:SetWordWrap(true)
	return fs
end

-- ---------------------------------------------------------------------------
-- Text
-- ---------------------------------------------------------------------------

local function Day(at)
	return type(at) == "number" and date("%Y-%m-%d", at) or "?"
end

--- Everyone on the page, removed first (newest first), then the departures still cooling down: one record each,
--- `{ kind = "kick" | "quit", rec, text }`.
function UI.Entries(now)
	now = now or GK.Now()
	local out = {}
	for _, rec in ipairs(GK.Departures.KickedList(now)) do
		local by = rec.by and format(L["DEPART_BY"], rec.by) or ""
		out[#out + 1] = { kind = "kick", rec = rec,
			text = format(L["DEPART_LINE_KICK"], L["DEPART_MARK_KICKED"] .. " " .. rec.name, Day(rec.at), by) }
	end
	local days = tonumber(GK.Config.Get("ledger.quitCooldownDays")) or 0
	for _, rec in ipairs(GK.Departures.QuitList(now)) do
		local left = math.max(1, math.ceil((rec.at + days * GK.Departures.DAY - now) / GK.Departures.DAY))
		out[#out + 1] = { kind = "quit", rec = rec,
			text = format(L["DEPART_LINE_QUIT"], L["DEPART_MARK_LEFT"] .. " " .. rec.name, Day(rec.at), left) }
	end
	return out
end

--- Those of `list` whose name, or the name of who removed them, holds every word of `words` (case ignored).
function UI.Matching(list, words)
	if (words or ""):find("%S") == nil then return list end
	local out = {}
	for _, entry in ipairs(list) do
		if GK.Records.Matches(entry.rec.name .. " " .. (entry.rec.by or ""), words) then out[#out + 1] = entry end
	end
	return out
end

--- The page's lines as text, for chat when the page cannot open.
function UI.Lines(now)
	local out = {}
	for i, entry in ipairs(UI.Entries(now)) do out[i] = entry.text end
	if #out == 0 then out[1] = L["DEPART_EMPTY"] end
	return out
end

function UI.CountText(now)
	return format(L["DEPART_COUNT"], #GK.Departures.KickedList(now), #GK.Departures.QuitList(now))
end

-- ---------------------------------------------------------------------------
-- Actions
-- ---------------------------------------------------------------------------

--- Keeps the typed name out of recruiting. Returns the slash command's result ("blocked" or nil).
function UI.Add()
	UI.Page()
	local name = widgets.name:GetText() or ""
	local result = GK.SlashCommands.Kicked("add " .. name)
	if result then widgets.name:SetText("") end
	if Refresh then Refresh() end
	return result
end

--- Lets recruiting approach the character on a row again.
function UI.Unblock(name)
	local result = GK.SlashCommands.Kicked("clear " .. tostring(name or ""))
	if Refresh then Refresh() end
	return result == "cleared"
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

	row.clear = Button(row, L["DEPART_CLEAR"], 80)
	row.clear:SetHeight(18)
	row.clear:SetPoint("RIGHT", row, "RIGHT", 0, 0)

	row.title = GK.Style.Text(row, "BODY")
	row.title:SetPoint("LEFT", row, "LEFT", 2, 0)
	row.title:SetPoint("RIGHT", row.clear, "LEFT", -8, 0)
	row.title:SetJustifyH("LEFT")
	row.title:SetWordWrap(false)

	row.clear:SetScript("OnClick", function() if row.name then UI.Unblock(row.name) end end)
	rows[i] = row
	return row
end

local function PaintRows()
	local fit = Fit()
	offset = math.max(0, math.min(offset, #entries - fit))
	for i = 1, math.max(fit, #rows) do
		local entry = entries[offset + i]
		if i <= fit and entry then
			local row = Row(i)
			row.name = entry.rec.name
			row.title:SetText(entry.text)
			row:Show()
		elseif rows[i] then
			rows[i].name = nil
			rows[i]:Hide()
		end
	end
end

local function RefreshList()
	local all = UI.Entries()
	entries = UI.Matching(all, search)
	local searching = entries ~= all
	local fit = Fit()
	local overflow = math.max(0, #entries - fit)
	widgets.slider:SetMinMaxValues(0, overflow)
	widgets.slider:SetShown(overflow > 0)
	widgets.empty:SetText(searching and L["DEPART_NO_MATCH"] or L["DEPART_EMPTY"])
	widgets.empty:SetShown(#entries == 0)
	widgets.found:SetText(searching and format(L["DEPART_FOUND"], #entries, #all) or "")
	PaintRows()
end

--- Narrows the list to the words typed in the search box, from its top.
function UI.SetSearch(words)
	words = words or ""
	if words == search then return end
	search, offset = words, 0
	if widgets then widgets.slider:SetValue(0) end
	Refresh()
end

Refresh = function()
	if not frame or not frame:IsVisible() then return end
	widgets.count:SetText(UI.CountText())
	RefreshList()
end

UI.Refresh = function() if Refresh then Refresh() end end

-- ---------------------------------------------------------------------------
-- Building
-- ---------------------------------------------------------------------------

local function Build()
	frame = GK.CanvasPage("GuildKeeperDepartures", WIDTH, HEIGHT, L["OPT_SECTION_DEPARTED"])
	widgets = { frame = frame, rows = rows }

	local intro = Text(frame)
	intro:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, frame.contentTop)
	intro:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, frame.contentTop)
	intro:SetText(L["DEPART_INTRO"])
	widgets.intro = intro

	local label = GK.Style.Text(frame, "LABEL", L["DEPART_FIELD_NAME"])
	label:SetHeight(20)
	label:SetJustifyH("LEFT")
	label:SetWordWrap(false)
	label:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", 0, -14)
	widgets.label = label

	local name = GK.CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
	name:SetHeight(20)
	GK.Style.Apply(name, "INPUT")
	name:SetWidth(220)
	name:SetAutoFocus(false)
	if name.SetJustifyH then name:SetJustifyH("LEFT") end
	name:SetScript("OnEscapePressed", name.ClearFocus)
	name:SetScript("OnEnterPressed", function() UI.Add() end)
	name:SetPoint("LEFT", label, "RIGHT", 14, 0)
	widgets.name = name

	local add = Button(frame, L["DEPART_ADD"], 100)
	add:SetPoint("LEFT", name, "RIGHT", 10, 0)
	add:SetScript("OnClick", function() UI.Add() end)
	widgets.add = add

	local count = GK.Style.Text(frame, "HINT")
	count:SetPoint("LEFT", add, "RIGHT", 12, 0)
	count:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	count:SetWordWrap(false)
	widgets.count = count

	local hint = Text(frame, "HINT", "tip")
	hint:SetPoint("TOPLEFT", label, "BOTTOMLEFT", 0, -10)
	GK.Style.FillWidth(hint, frame, 14)
	hint:SetText(L["DEPART_HINT"])
	widgets.hint = hint

	local searchBox = GK.CreateFrame("EditBox", nil, frame, "SearchBoxTemplate")
	searchBox:SetSize(220, GK.Style.LinesHeight(1, "INPUT", 20))
	searchBox:SetPoint("TOPLEFT", hint, "BOTTOMLEFT", 6, -10)
	searchBox:SetAutoFocus(false)
	searchBox:HookScript("OnEscapePressed", searchBox.ClearFocus)
	searchBox:HookScript("OnEnterPressed", searchBox.ClearFocus)
	searchBox:HookScript("OnTextChanged", function(self) UI.SetSearch(self:GetText()) end)
	widgets.search = searchBox

	local found = GK.Style.Text(frame, "HINT")
	found:SetPoint("LEFT", searchBox, "RIGHT", 12, 0)
	found:SetPoint("RIGHT", frame, "RIGHT", -14, 0)
	found:SetJustifyH("LEFT")
	found:SetWordWrap(false)
	widgets.found = found

	local listArea = CreateFrame("Frame", nil, frame)
	listArea:SetPoint("TOPLEFT", searchBox, "BOTTOMLEFT", -6, -8)
	listArea:SetPoint("RIGHT", frame, "RIGHT", -12, 0)
	listArea:SetPoint("BOTTOM", frame, "BOTTOM", 0, 12)
	widgets.listArea = listArea

	local empty = Text(listArea, "MUTED")
	empty:SetPoint("TOPLEFT", listArea, "TOPLEFT", 2, -2)
	empty:SetPoint("RIGHT", listArea, "RIGHT", -24, 0)
	empty:SetText(L["DEPART_EMPTY"])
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
		PaintRows()
	end)
	listArea:EnableMouseWheel(true)
	listArea:SetScript("OnMouseWheel", function(_, delta)
		slider:SetValue(slider:GetValue() - delta * WHEEL_ROWS)
	end)
	listArea:SetScript("OnSizeChanged", function() Refresh() end)
	widgets.slider = slider

	frame:SetScript("OnShow", function() Refresh() end)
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
	if GK.DepartureSync and not GK.DepartureSync.Wanted() then return false end
	return GK.Settings.OpenTo("departed")
end

local registered = false

function UI:OnInit()
	if registered then return end
	registered = true
	-- offered only where recruiting or the roster is on: the core alone keeps its own words
	GK.SlashCommands.Register("kicked", L["CMD_HELP_KICKED"], function(rest)
		GK.SlashCommands.Kicked(rest)
	end, function() return GK.DepartureSync ~= nil and GK.DepartureSync.Wanted() end)
end

function UI:OnEnable()
	onChanged = onChanged or function() Refresh() end
	GK.Bus.Subscribe("changed", onChanged)
end

function UI:OnDisable()
	if onChanged then GK.Bus.Unsubscribe("changed", onChanged) end
end
