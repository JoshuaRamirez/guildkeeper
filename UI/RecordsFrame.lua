select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/RecordsFrame.lua" -- stamp
-- RecordsFrame.lua
-- Layer: UI. The "Guild Records" page of the options panel, and the same view
-- in a window beside the guild bank (2026-12-06): who gave what, who took what,
-- the bank's history per tab, and the guild's activity timeline, each with a
-- box to narrow it to one member or word.
--
-- The guild lead, 2026-12-06: "i want to also track bank tab donations and
-- activity etc - i want to literally track everything i can lol".
--
-- What it shows is kept by Tracking/GoldLedger.lua (the bank's logs, the gold
-- given to him), Tracking/BankWatch.lua (the tabs' contents, the bank's gold,
-- the tabs and the ranks' permissions) and Tracking/GuildWatch.lua (the roster's
-- changes, the event log, the message of the day, the ranks). The rows are
-- built by UI.Rows, which builds no frame, so the suite reads them directly.
--
-- Opened by the "Records" button beside the guild bank, by /gk gold records
-- [name or word], and from the options panel.

-- The guild lead's (capability "lead", 2026-12-21; a file of GuildKeeper_GM until then): its module is dormant, and
-- registers nothing, unless the lead setting is on (Data/Lead.lua).
local ADDON, GK = ...
local L = GK.L

local UI = GK.NewModule("RecordsFrame", "lead")

local WIDTH, HEIGHT = 620, 560
local ROW_H = 22
UI.ROWS_MAX = 400 -- a view lists at most this many lines; the box narrows it

UI.VIEWS = { "given", "taken", "bank", "activity" }
local VIEW_LABEL = { given = "RECORDS_VIEW_GIVEN", taken = "RECORDS_VIEW_TAKEN", bank = "RECORDS_VIEW_BANK",
	activity = "RECORDS_VIEW_ACTIVITY" }

local views = {}

local function Ledger() return GK.GoldLedger end
local function Bank() return GK.BankWatch end
local function Guild() return GK.GuildWatch end
local function money(c) return Ledger().FormatMoney(c or 0) end

-- ---------------------------------------------------------------------------
-- Rows: { left, right, style = "LABEL" | "BODY" | "MUTED", tab = the bank tab a click opens }
-- ---------------------------------------------------------------------------

local function header(text) return { left = text, style = "LABEL" } end
local function line(text, right) return { left = text, right = right, style = "BODY" } end
local function muted(text) return { left = text, style = "MUTED" } end

-- Several sources into one list, newest first: each item { at, text }. `unlisted`: lines that match and that a source
-- left out, for the count under the list.
local function merged(lists, max, unlisted)
	local all = {}
	for _, l in ipairs(lists) do
		for _, x in ipairs(l) do all[#all + 1] = x end
	end
	GK.Records.NewestFirst(all, "at", true)
	local rows = {}
	for i, x in ipairs(all) do
		if i > max then
			rows[#rows + 1] = muted(format(L["RECORDS_MORE"], #all - max + (unlisted or 0)))
			break
		end
		rows[#rows + 1] = line(x.text)
	end
	return rows
end

local function wrap(list, textOf)
	local out = {}
	for _, r in ipairs(list) do out[#out + 1] = { at = r.at, text = textOf(r) } end
	return out
end

local function bankLines(words, tab)
	return wrap(Ledger().BankLines(words, tab), Ledger().BankLogText)
end

local function contentChanges(tab, words)
	return wrap(Bank().Changes(tab, words), Bank().ChangeText)
end

local function tabHistory(tab, words)
	local list = {}
	for _, h in ipairs(Bank().History(words)) do
		if tab == nil or h.tab == tab or (h.k == "rank" and tab == "rank") then list[#list + 1] = h end
	end
	return wrap(list, Bank().HistoryText)
end

local function gifts(words)
	local out = {}
	for _, e in ipairs(Ledger().db.entries) do
		if Ledger().IsCounted(e) and GK.Records.Matches(e.from, words) then
			out[#out + 1] = { at = e.at, text = format(L["RECORDS_GIFT_LINE"], date("%Y-%m-%d %H:%M", e.at or 0),
				e.from or "?", money(e.amount), Ledger().HowText(e)) }
		end
	end
	return out
end

local function balanceRow()
	local list = Bank().Money()
	local last = list[1]
	if not last then return muted(L["RECORDS_BALANCE_NONE"]) end
	return header(format(L["RECORDS_BALANCE"], money(last.c), date("%Y-%m-%d %H:%M", last.at or 0)))
end

local function balanceLines()
	local out = {}
	for _, m in ipairs(Bank().Money()) do
		out[#out + 1] = { at = m.at, text = format(L["RECORDS_BALANCE_LINE"], date("%Y-%m-%d %H:%M", m.at or 0), money(m.c)) }
	end
	return out
end

local BUILD = {}

function BUILD.given(words, _)
	local rows, list = {}, {}
	for _, m in ipairs(Ledger().MemberTotals(words)) do
		if m.goldIn + m.giftsIn > 0 or m.itemsIn > 0 then list[#list + 1] = m end
	end
	rows[#rows + 1] = header(format(L["RECORDS_GIVEN_HEAD"], #list))
	for _, m in ipairs(list) do
		rows[#rows + 1] = line(m.name, format(L["RECORDS_GIVEN_RIGHT"], money(m.goldIn + m.giftsIn), m.itemsIn))
	end
	if words ~= "" then
		local mine = {}
		for _, d in ipairs(Ledger().BankLines(words)) do
			if (d.type or "deposit") == "deposit" then mine[#mine + 1] = d end
		end
		rows[#rows + 1] = header(L["RECORDS_LINES_HEAD"])
		for _, r in ipairs(merged({ wrap(mine, Ledger().BankLogText), gifts(words) }, UI.ROWS_MAX)) do rows[#rows + 1] = r end
	end
	return rows
end

function BUILD.taken(words, _)
	local rows, list = {}, {}
	for _, m in ipairs(Ledger().MemberTotals(words)) do
		if m.goldOut + m.repairs > 0 or m.itemsOut > 0 then list[#list + 1] = m end
	end
	table.sort(list, function(a, b)
		local ta, tb = a.goldOut + a.repairs, b.goldOut + b.repairs
		if ta ~= tb then return ta > tb end
		if a.itemsOut ~= b.itemsOut then return a.itemsOut > b.itemsOut end
		return a.name < b.name
	end)
	rows[#rows + 1] = header(format(L["RECORDS_TAKEN_HEAD"], #list))
	for _, m in ipairs(list) do
		rows[#rows + 1] = line(m.name, format(L["RECORDS_TAKEN_RIGHT"], money(m.goldOut), money(m.repairs), m.itemsOut))
	end
	if words ~= "" then
		local mine = {}
		for _, d in ipairs(Ledger().BankLines(words)) do
			if d.type and d.type ~= "deposit" then mine[#mine + 1] = d end
		end
		rows[#rows + 1] = header(L["RECORDS_LINES_HEAD"])
		for _, r in ipairs(merged({ wrap(mine, Ledger().BankLogText) }, UI.ROWS_MAX)) do rows[#rows + 1] = r end
	end
	return rows
end

--- Every tab together: without words, one line a tab that a click opens; with them, each matching item and its tab.
local function addTabs(rows, words)
	local list, total = {}, 0
	for _, tab in ipairs(UI.TabChoices()) do
		local items, at = {}, nil
		if type(tab) == "number" then items, at = Bank().Contents(tab, words) end
		local n = 0
		for _, it in ipairs(items) do
			n = n + (it.n or 0)
			if words ~= "" then
				list[#list + 1] = line(it.l or "?", format(L["RECORDS_FOUND_RIGHT"], it.n or 0, Bank().TabName(tab)))
			end
		end
		total = total + n
		if words == "" and at then
			local row = line(Bank().TabName(tab), format(L["RECORDS_TAB_HOLDS"], n, date("%Y-%m-%d %H:%M", at)))
			row.tab = tab
			list[#list + 1] = row
		end
	end
	if #list == 0 then return end
	rows[#rows + 1] = header(words == "" and L["RECORDS_TABS_HEAD"] or format(L["RECORDS_FOUND_HEAD"], total))
	for _, r in ipairs(list) do rows[#rows + 1] = r end
end

function BUILD.bank(words, tab)
	local rows = { balanceRow() }
	if tab == "money" then
		rows[#rows + 1] = header(L["RECORDS_HISTORY_HEAD"])
		for _, r in ipairs(merged({ bankLines(words, "money"), words == "" and balanceLines() or {} }, UI.ROWS_MAX)) do
			rows[#rows + 1] = r
		end
	elseif type(tab) == "number" then
		local items, at = Bank().Contents(tab, words)
		if at then
			rows[#rows + 1] = header(format(L["RECORDS_CONTENTS_HEAD"], Bank().TabName(tab), date("%Y-%m-%d %H:%M", at)))
			for _, it in ipairs(items) do rows[#rows + 1] = line(it.l or "?", "x" .. (it.n or 0)) end
		else
			rows[#rows + 1] = muted(format(L["RECORDS_CONTENTS_NONE"], Bank().TabName(tab)))
		end
		rows[#rows + 1] = header(L["RECORDS_HISTORY_HEAD"])
		for _, r in ipairs(merged({ bankLines(words, tab), contentChanges(tab, words), tabHistory(tab, words) },
			UI.ROWS_MAX)) do
			rows[#rows + 1] = r
		end
	else
		addTabs(rows, words)
		rows[#rows + 1] = header(L["RECORDS_HISTORY_HEAD"])
		for _, r in ipairs(merged({ bankLines(words), contentChanges(nil, words), tabHistory(nil, words) }, UI.ROWS_MAX)) do
			rows[#rows + 1] = r
		end
	end
	return rows
end

function BUILD.activity(words, _)
	local list, all = Guild().Timeline(words, nil, UI.ROWS_MAX + 1)
	local guild = wrap(list, Guild().LineText)
	local rows = { header(L["RECORDS_ACTIVITY_HEAD"]) }
	for _, r in ipairs(merged({ guild, bankLines(words) }, UI.ROWS_MAX, all - #list)) do rows[#rows + 1] = r end
	return rows
end

--- The rows of one view: `view` one of UI.VIEWS, `words` the box's text, `tab` (bank view)
--- nil for every tab, "money" for the gold, or a tab number.
function UI.Rows(view, words, tab)
	words = (words or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if not (Ledger() and Ledger().db and Bank() and Guild()) then return { muted(L["RECORDS_NOTHING"]) } end
	local rows = (BUILD[view] or BUILD.given)(words, tab)
	local any = false
	for _, r in ipairs(rows) do if r.style ~= "LABEL" then any = true break end end
	if not any then
		rows[#rows + 1] = muted(words == "" and L["RECORDS_NOTHING"] or format(L["RECORDS_NO_MATCH"], words))
	end
	return rows
end

--- The bank view's choices, in the order the button steps through them: all, gold, each tab known.
---@return (boolean|string|number)[]
function UI.TabChoices()
	---@type (boolean|string|number)[]
	local out = { false, "money" }
	local b = Bank() and Bank().Bucket()
	local n = 0
	if b then
		for tab in pairs(b.tabs) do if type(tab) == "number" and tab > n then n = tab end end
		for tab in pairs(b.contents) do if type(tab) == "number" and tab > n then n = tab end end
	end
	for tab = 1, n do out[#out + 1] = tab end
	return out
end

function UI.TabLabel(tab)
	if not tab then return L["RECORDS_TAB_ALL"] end
	if tab == "money" then return L["RECORDS_TAB_MONEY"] end
	return Bank().TabName(tab)
end

--- How many of a view's rows are lines, for the status line: not its headings, nor a line that says there is nothing.
function UI.LineCount(rows)
	local n = 0
	for _, r in ipairs(rows) do if r.style == "BODY" then n = n + 1 end end
	return n
end

--- A line's tooltip: the item's own when the line is about one, and the whole line, since a long one is cut at the edge.
local function ShowLine(owner, item)
	local left = item.left or ""
	local link = left:match("|H(item:[^|]+)|h")
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	if link then
		GameTooltip:SetHyperlink(link)
		GameTooltip:AddLine(" ")
	else
		GameTooltip:SetText(L["OPT_SECTION_RECORDS"])
	end
	GameTooltip:AddLine(left, 1, 1, 1, true)
	if item.right then GameTooltip:AddLine(item.right, 0.8, 0.8, 0.8, true) end
	GameTooltip:Show()
end

--- How much is kept, for the status line.
function UI.StatusText(shown)
	local lg = Ledger().db
	local b = Bank().Bucket()
	local g = Guild().Bucket()
	local activity = 0
	if g then
		for _, list in pairs(g.log) do activity = activity + #list end
		activity = activity + #g.events
	end
	return format(L["RECORDS_STATUS"], shown, #lg.bankDeposits + #lg.bankLog, b and #b.changes or 0, activity)
end

-- ---------------------------------------------------------------------------
-- The view
-- ---------------------------------------------------------------------------

local function FitButton(b, text, minWidth)
	b:SetText(text)
	local fs = b.GetFontString and b:GetFontString()
	local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
	local w = math.max(minWidth, math.ceil(sw + 16))
	b:SetWidth(w)
	return w
end

local function Button(parent, text, width, height)
	local b = GK.CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, height or 22)
	FitButton(b, text, width)
	return b
end

local function BuildView(host, width, isShown, top)
	local v = { host = host, rows = {}, view = "given", tab = false, words = "", offset = 0 }
	local listW = width - 40
	top = tonumber(top) or 0
	local Style = GK.Style

	--- Another list: from its first row. The scroll bar goes with it, or the next turn of the wheel would jump back to
	--- where the last list stood.
	local function FromTheTop()
		v.offset = 0
		if v.slider then v.slider:SetValue(0) end
		v.Refresh()
	end

	v.buttons = {}
	local prev
	for _, key in ipairs(UI.VIEWS) do
		local b = Button(host, L[VIEW_LABEL[key]], 96, 22)
		if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("TOPLEFT", host, "TOPLEFT", 14, top - 12) end
		b:SetScript("OnClick", function()
			v.view = key
			FromTheTop()
		end)
		v.buttons[key] = b
		prev = b
	end

	v.findLabel = Style.Text(host, "BODY")
	v.findLabel:SetPoint("TOPLEFT", host, "TOPLEFT", 16, top - 46)
	v.findLabel:SetText(L["RECORDS_FIND"])
	v.find = GK.CreateFrame("EditBox", nil, host, "InputBoxTemplate")
	v.find:SetSize(180, 20)
	v.find:SetAutoFocus(false)
	v.find:SetPoint("LEFT", v.findLabel, "RIGHT", 10, 0)
	v.find:SetScript("OnEscapePressed", v.find.ClearFocus)
	v.find:SetScript("OnTextChanged", function(self)
		v.words = self:GetText() or ""
		FromTheTop()
	end)
	v.tabButton = Button(host, L["RECORDS_TAB_ALL"], 150, 22)
	v.tabButton:SetPoint("TOPRIGHT", host, "TOPRIGHT", -14, top - 42)
	v.tabButton:SetScript("OnClick", function()
		local choices = UI.TabChoices()
		local at = 1
		for i, c in ipairs(choices) do if c == v.tab then at = i end end
		v.tab = choices[at % #choices + 1]
		FromTheTop()
	end)

	v.status = Style.Text(host, "HINT")
	v.status:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", 16, 14)
	v.status:SetWidth(width - 32)

	v.listArea = CreateFrame("Frame", nil, host)
	v.listArea:SetPoint("TOPLEFT", host, "TOPLEFT", 12, top - 72)
	v.listArea:SetPoint("RIGHT", host, "RIGHT", -12, 0)
	v.listArea:SetPoint("BOTTOM", v.status, "TOP", 0, 8)

	v.slider = GK.CreateFrame("Slider", nil, v.listArea, "UIPanelScrollBarTemplate")
	v.slider:SetScript("OnValueChanged", nil)
	v.slider:SetPoint("TOPRIGHT", v.listArea, "TOPRIGHT", -2, -16)
	v.slider:SetPoint("BOTTOMRIGHT", v.listArea, "BOTTOMRIGHT", -2, 16)
	v.slider:SetMinMaxValues(0, 0)
	v.slider:SetValueStep(1)
	v.slider:SetObeyStepOnDrag(true)
	v.slider:SetValue(0)
	v.slider:SetScript("OnValueChanged", function(_, value)
		v.offset = math.floor(value + 0.5)
		v.Paint()
	end)
	v.listArea:EnableMouseWheel(true)
	v.listArea:SetScript("OnMouseWheel", function(_, delta) v.slider:SetValue(v.slider:GetValue() - delta) end)
	v.listArea:SetScript("OnSizeChanged", function() v.Paint() end)

	local function Fit()
		local h = v.listArea:GetHeight() or 0
		if h < ROW_H then return 16 end
		return math.max(1, math.floor(h / ROW_H))
	end

	local function Row(i)
		if v.rows[i] then return v.rows[i] end
		---@type table
		local r = CreateFrame("Button", nil, v.listArea)
		r:SetSize(listW, ROW_H)
		r:SetPoint("TOPLEFT", v.listArea, "TOPLEFT", 0, -(i - 1) * ROW_H)
		r.glow = r:CreateTexture(nil, "HIGHLIGHT")   -- drawn only under the pointer
		r.glow:SetAllPoints()
		r.glow:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
		r.glow:SetBlendMode("ADD")
		r.left = Style.Text(r, "BODY")
		r.left:SetPoint("LEFT", r, "LEFT", 4, 0)
		r.left:SetWordWrap(false)
		r.right = Style.Text(r, "BODY")
		r.right:SetPoint("RIGHT", r, "RIGHT", -4, 0)
		r.right:SetJustifyH("RIGHT")
		r:SetScript("OnEnter", function(self) if self.item then ShowLine(self, self.item) end end)
		r:SetScript("OnClick", function(self)
			if not (self.item and self.item.tab) then return end
			v.tab = self.item.tab
			GameTooltip:Hide()
			FromTheTop()
		end)
		r:SetScript("OnLeave", function() GameTooltip:Hide() end)
		v.rows[i] = r
		return r
	end

	--- Draws the lines of v.list that are in view. Scrolling does only this: gathering the lines anew at every turn of the
	--- wheel went through every saved record (2026-12-23).
	function v.Paint()
		local list = v.list
		if not (list and isShown()) then return end
		local fit = Fit()
		local overflow = math.max(0, #list - fit)
		if v.offset > overflow then v.offset = overflow end
		v.slider:SetMinMaxValues(0, overflow)
		v.slider:SetShown(overflow > 0)
		for i = 1, math.max(fit, #v.rows) do
			local item = i <= fit and list[v.offset + i] or nil
			if item then
				local r = Row(i)
				r.item = item
				r.glow:SetShown(item.tab ~= nil) -- only a line that a click opens lights up
				r.left:SetText(item.left or "")
				Style.Apply(r.left, item.style or "BODY")
				r.left:SetWidth(item.right and (listW - 190) or (listW - 24))
				r.right:SetText(item.right or "")
				r.left:SetJustifyH("LEFT")
				r:Show()
			elseif v.rows[i] then
				v.rows[i].item = nil
				v.rows[i]:Hide()
			end
		end
		GK.Widgets.RenewTip(v.rows)
	end

	--- Gathers the lines and draws them.
	function v.Refresh()
		if not isShown() then return end
		for key, b in pairs(v.buttons) do
			if key == v.view then b:Disable() else b:Enable() end
		end
		v.tabButton:SetShown(v.view == "bank")
		local tabW = FitButton(v.tabButton, format(L["RECORDS_SHOWING"], UI.TabLabel(v.tab or nil)), 150)
		local labelW = v.findLabel.GetStringWidth and v.findLabel:GetStringWidth() or 0
		local maxFindW = (v.view == "bank") and math.max(96, math.floor(width - 50 - labelW - tabW)) or 180
		v.find:SetWidth(math.min(180, maxFindW))
		v.list = UI.Rows(v.view, v.words, v.tab or nil)
		v.Paint()
		v.status:SetText(UI.StatusText(UI.LineCount(v.list)))
	end

	views[#views + 1] = v
	return v
end

local function RefreshAll()
	for _, v in ipairs(views) do v.Refresh() end
end
UI.RefreshAll = RefreshAll

-- ---------------------------------------------------------------------------
-- The page and the window
-- ---------------------------------------------------------------------------

local page, pageView, window, windowView

function UI.Page()
	if not page then
		page = GK.CanvasPage("GuildKeeperRecords", WIDTH, HEIGHT, L["OPT_SECTION_RECORDS"])
		pageView = BuildView(page, WIDTH, function() return page:IsVisible() end, page.contentTop + 14)
		page:SetScript("OnShow", function() pageView.Refresh() end)
	end
	return page
end

function UI.PageView() UI.Page() return pageView end

function UI.Window()
	if not window then
		window = GK.CreateFrame("Frame", "GuildKeeperRecordsWindow", nil, "BasicFrameTemplateWithInset")
		window:SetSize(640, 520)
		window:SetPoint("CENTER")
		window:SetMovable(true)
		window:EnableMouse(true)
		window:RegisterForDrag("LeftButton")
		window:SetScript("OnDragStart", window.StartMoving)
		window:SetScript("OnDragStop", window.StopMovingOrSizing)
		window:SetClampedToScreen(true)
		window:SetFrameStrata("HIGH")
		window:Hide()
		GK.CloseOnEscape("GuildKeeperRecordsWindow")
		window.titleText = window:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		window.titleText:SetPoint("TOP", window, "TOP", 0, -5)
		window.titleText:SetText(L["RECORDS_WINDOW_TITLE"])
		local body = CreateFrame("Frame", nil, window)
		body:SetPoint("TOPLEFT", window, "TOPLEFT", 4, -24)
		body:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -4, 4)
		windowView = BuildView(body, 632, function() return window:IsVisible() end)
		window:SetScript("OnShow", function() windowView.Refresh() end)
	end
	return window
end

function UI.WindowView() UI.Window() return windowView end

--- Opens the window (a view and words optional); a second call with nothing closes it.
function UI.Toggle(view, words)
	local w = UI.Window()
	if w:IsShown() and not view and not words then
		w:Hide()
		return
	end
	if view then windowView.view = view end
	if words then
		windowView.find:SetText(words)
		windowView.words = words
	end
	w:Show()
	windowView.Refresh()
end

--- The "Records" button under the guild bank, right of its own tabs, made once, when its window exists (the client loads
--- it at the first opening). Beside the window it would cover the first of the bank's tabs.
local launcher, stopWaiting
function UI.AttachLauncher()
	local host = GK.GlobalFrame("GuildBankFrame")
	if host and not launcher then
		launcher = GK.CreateFrame("Button", "GuildKeeperRecordsBankButton", host, "UIPanelButtonTemplate")
		launcher:SetSize(96, 22)
		launcher:SetPoint("TOPRIGHT", host, "BOTTOMRIGHT", -4, 0)
		launcher:SetText(L["RECORDS_LAUNCHER"])
		launcher:SetScript("OnClick", function() UI.Toggle("bank") end)
	end
	return launcher
end

-- The next frame: this may hear of the opening before the client has made the window.
local function onBankOpen() GK.After(0, UI.AttachLauncher) end

function UI:OnEnable()
	GK.Bus.Subscribe("changed", RefreshAll)
	stopWaiting = GK.OnWindow("GuildBanker", onBankOpen)
end

function UI:OnDisable()
	if stopWaiting then stopWaiting() end
	if window then window:Hide() end
end
