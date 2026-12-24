select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/GoldFrame.lua" -- stamp
-- GoldFrame.lua
-- Layer: UI. The "Gold Ledger" page of the options panel, and the same view in
-- a window beside the mailbox and the trade window (2.5.14; the GoldLedger
-- addon's window until then). The ledger is Tracking/GoldLedger.lua.
--
-- TWO COPIES OF ONE VIEW. The page lives in the options panel, where every
-- GuildKeeper page is. But gold is taken at the mailbox and in a trade, and the
-- options panel is not something to open over a mailbox, so the "Gold ledger"
-- button beside MailFrame and TradeFrame opens a small window with the same
-- view, built by the same function. The three small dialogs (add a gift, edit
-- the goal, the thank-you list) are shared by both.
--
-- /gold and /goldledger still open the window, as they did.

-- The guild lead's (capability "lead", 2026-12-21; a file of GuildKeeper_GM until then): its module is dormant, and
-- registers nothing, unless the lead setting is on (Data/Lead.lua).
local ADDON, GK = ...
local L = GK.L

local UI = GK.NewModule("GoldFrame", "lead")

local WIDTH, HEIGHT = 620, 560
local ROW_H = 22   -- a BODY row (GK.Style), with room for a 125%+ text size

local views = {}
local dialogs = {}

local function Ledger() return GK.GoldLedger end

local function Button(parent, text, width, height)
	local b = GK.CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, height or 22)
	b:SetText(text)
	local fs = b.GetFontString and b:GetFontString()
	local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
	b:SetWidth(math.max(width, math.ceil(sw + 16)))
	return b
end

local function Label(parent, font, text)
	local s = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
	s:SetJustifyH("LEFT")
	if text then s:SetText(text) end
	return s
end

local function Input(parent, width, name)
	local e = GK.CreateFrame("EditBox", name, parent, "InputBoxTemplate")
	e:SetSize(width, 20)
	e:SetAutoFocus(false)
	e:SetScript("OnEscapePressed", e.ClearFocus)
	return e
end

--- One gift as a line: "10g  mail  Nov 16 20:41  "for the bank"".
function UI.GiftLine(e)
	local when = date("%b %d %H:%M", e.at)
	local extra = e.subject or e.note
	local s = format("%s  %s  %s", Ledger().FormatMoney(e.amount), Ledger().HowText(e), when)
	if extra and extra ~= "" then s = s .. '  "' .. extra .. '"' end
	return s
end

-- ---------------------------------------------------------------------------
-- The dialogs, shared by the page and the window
-- ---------------------------------------------------------------------------

local function Dialog(name, w, h, title)
	local f = GK.CreateFrame("Frame", name, nil, "BasicFrameTemplateWithInset")
	f:SetSize(w, h)
	f:SetPoint("CENTER")
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", f.StopMovingOrSizing)
	f:SetClampedToScreen(true)
	f:SetFrameStrata("DIALOG")
	f:SetToplevel(true)
	f:Hide()
	f.titleText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	f.titleText:SetPoint("TOP", f, "TOP", 0, -5)
	f.titleText:SetText(title)
	return f
end

local function RefreshAll()
	for _, v in ipairs(views) do v.Refresh() end
end
UI.RefreshAll = RefreshAll

local function BuildDialogs()
	if dialogs.add then return dialogs end

	-- Add a gift by hand.
	local add = Dialog("GuildKeeperGoldAdd", 320, 200, L["GOLD_ADD_TITLE"])
	local nameL = Label(add, "GameFontNormalSmall", L["GOLD_ADD_WHO"])
	nameL:SetPoint("TOPLEFT", add, "TOPLEFT", 18, -34)
	add.name = Input(add, 270)
	add.name:SetPoint("TOPLEFT", add, "TOPLEFT", 22, -48)
	local amtL = Label(add, "GameFontNormalSmall", L["GOLD_ADD_HOW_MUCH"])
	amtL:SetPoint("TOPLEFT", add, "TOPLEFT", 18, -74)
	add.amount = Input(add, 120)
	add.amount:SetPoint("TOPLEFT", add, "TOPLEFT", 22, -88)
	local noteL = Label(add, "GameFontNormalSmall", L["GOLD_ADD_NOTE"])
	noteL:SetPoint("TOPLEFT", add, "TOPLEFT", 18, -114)
	add.note = Input(add, 270)
	add.note:SetPoint("TOPLEFT", add, "TOPLEFT", 22, -128)
	add.err = Label(add, "GameFontRedSmall")
	add.err:SetPoint("BOTTOMLEFT", add, "BOTTOMLEFT", 18, 40)
	add.save = Button(add, L["GOLD_SAVE"], 100)
	add.save:SetPoint("BOTTOMLEFT", add, "BOTTOMLEFT", 40, 12)
	add.cancel = Button(add, L["GOLD_CANCEL"], 100)
	add.cancel:SetPoint("BOTTOMRIGHT", add, "BOTTOMRIGHT", -40, 12)
	add.cancel:SetScript("OnClick", function() add:Hide() end)
	add.save:SetScript("OnClick", function()
		local note = add.note:GetText() or ""
		local e, err = Ledger().AddManual(add.name:GetText(), Ledger().ParseMoney(add.amount:GetText()),
			(note ~= "" and note or nil), time())
		if not e then add.err:SetText(err) return end
		add:Hide()
		RefreshAll()
	end)
	dialogs.add = add

	-- Edit the goal.
	local goal = Dialog("GuildKeeperGoldGoal", 320, 136, L["GOLD_GOAL_TITLE"])
	local gL = Label(goal, "GameFontNormalSmall", L["GOLD_GOAL_ASK"])
	gL:SetPoint("TOPLEFT", goal, "TOPLEFT", 18, -34)
	goal.amount = Input(goal, 120)
	goal.amount:SetPoint("TOPLEFT", goal, "TOPLEFT", 22, -50)
	goal.err = Label(goal, "GameFontRedSmall")
	goal.err:SetPoint("TOPLEFT", goal, "TOPLEFT", 18, -76)
	goal.save = Button(goal, L["GOLD_SAVE"], 100)
	goal.save:SetPoint("BOTTOMLEFT", goal, "BOTTOMLEFT", 40, 12)
	goal.cancel = Button(goal, L["GOLD_CANCEL"], 100)
	goal.cancel:SetPoint("BOTTOMRIGHT", goal, "BOTTOMRIGHT", -40, 12)
	goal.cancel:SetScript("OnClick", function() goal:Hide() end)
	goal.save:SetScript("OnClick", function()
		if not Ledger().SetGoal(Ledger().ParseMoney(goal.amount:GetText()), "you") then
			goal.err:SetText(L["GOLD_NEED_GOAL"])
			return
		end
		goal:Hide()
		RefreshAll()
	end)
	dialogs.goal = goal

	-- The thank-you list, to copy.
	local copy = Dialog("GuildKeeperGoldThanks", 440, 260, L["GOLD_THANKS_TITLE"])
	local cHint = Label(copy, "GameFontNormalSmall", format(L["GOLD_THANKS_HINT"], (GK.CopyPasteKeys())))
	cHint:SetPoint("TOPLEFT", copy, "TOPLEFT", 18, -32)
	copy.box = GK.CreateFrame("EditBox", nil, copy, "InputBoxTemplate")
	copy.box:SetPoint("TOPLEFT", copy, "TOPLEFT", 22, -52)
	copy.box:SetPoint("BOTTOMRIGHT", copy, "BOTTOMRIGHT", -18, 44)
	copy.box:SetMultiLine(true)
	copy.box:SetAutoFocus(false)
	copy.box:SetScript("OnEscapePressed", function() copy:Hide() end)
	copy.close = Button(copy, L["GOLD_CLOSE"], 100)
	copy.close:SetPoint("BOTTOM", copy, "BOTTOM", 0, 12)
	copy.close:SetScript("OnClick", function() copy:Hide() end)
	dialogs.copy = copy

	return dialogs
end

-- ---------------------------------------------------------------------------
-- The view
-- ---------------------------------------------------------------------------

--- Builds the ledger view inside `host`, `width` wide. Returns the view with
--- its own Refresh; the page and the window each have one.
--- `top` (0 or less) moves the view down: the page's title sits above it, the window's does not.
local function BuildView(host, width, isShown, top)
	local v = { host = host, rows = {}, selectedId = nil }
	local listW = width - 40
	top = tonumber(top) or 0
	local Style = GK.Style

	v.received = Style.Text(host, "SECTION_HEADER")
	v.received:SetPoint("TOPLEFT", host, "TOPLEFT", 16, top - 14)

	v.editGoal = Button(host, L["GOLD_EDIT_GOAL"], 90, 20)
	v.editGoal:SetPoint("TOPRIGHT", host, "TOPRIGHT", -14, top - 12)
	v.goalText = Style.Text(host, "BODY")
	v.goalText:SetPoint("RIGHT", v.editGoal, "LEFT", -8, 0)

	-- The progress bar: a dark track and a green fill sized to the share given.
	---@type table
	local bar = CreateFrame("Frame", nil, host)
	v.bar = bar
	v.bar:SetSize(width - 32, 18)
	v.bar:SetPoint("TOPLEFT", host, "TOPLEFT", 16, top - 42)
	v.bar.track = v.bar:CreateTexture(nil, "BACKGROUND")
	v.bar.track:SetAllPoints()
	v.bar.track:SetColorTexture(0, 0, 0, 0.5)
	v.bar.fill = v.bar:CreateTexture(nil, "ARTWORK")
	v.bar.fill:SetPoint("TOPLEFT", v.bar, "TOPLEFT", 0, 0)
	v.bar.fill:SetPoint("BOTTOMLEFT", v.bar, "BOTTOMLEFT", 0, 0)
	v.bar.fill:SetColorTexture(0.1, 0.5, 0.1, 1)
	v.bar.fill:SetWidth(1)
	v.bar.text = Style.Text(v.bar, "BODY")
	v.bar.text:SetPoint("CENTER", v.bar, "CENTER", 0, 0)

	v.goalNote = Style.Text(host, "HINT", nil, "tip")
	v.goalNote:SetPoint("TOPLEFT", host, "TOPLEFT", 16, top - 66)
	v.goalNote:SetWidth(width - 32)
	v.goalNote:SetWordWrap(true)

	v.add = Button(host, L["GOLD_ADD"], 130)
	v.add:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", 14, 12)
	v.toggle = Button(host, L["GOLD_NOT_DONATION"], 130)
	v.toggle:SetPoint("BOTTOM", host, "BOTTOM", 0, 12)
	v.thanks = Button(host, L["GOLD_THANKS"], 130)
	v.thanks:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", -14, 12)

	v.status = Style.Text(host, "HINT")
	v.status:SetPoint("BOTTOMLEFT", v.add, "TOPLEFT", 2, 8)
	v.status:SetWidth(width - 32)

	v.listArea = CreateFrame("Frame", nil, host)
	v.listArea:SetPoint("TOPLEFT", host, "TOPLEFT", 12, top - 96)
	v.listArea:SetPoint("RIGHT", host, "RIGHT", -12, 0)
	v.listArea:SetPoint("BOTTOM", v.status, "TOP", 0, 8)
	v.offset = 0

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
		v.Refresh()
	end)
	v.listArea:EnableMouseWheel(true)
	v.listArea:SetScript("OnMouseWheel", function(_, delta) v.slider:SetValue(v.slider:GetValue() - delta) end)
	v.listArea:SetScript("OnSizeChanged", function() v.Refresh() end)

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
		r.left = Style.Text(r, "BODY")
		r.left:SetPoint("LEFT", r, "LEFT", 4, 0)
		r.left:SetWordWrap(false)
		r.right = Style.Text(r, "BODY")
		r.right:SetPoint("RIGHT", r, "RIGHT", -4, 0)
		r.right:SetJustifyH("RIGHT")
		r.sel = r:CreateTexture(nil, "BACKGROUND")
		r.sel:SetAllPoints()
		r.sel:SetColorTexture(1, 0.82, 0, 0.18)
		r:SetScript("OnClick", function(self)
			if self.entry then
				v.selectedId = (v.selectedId ~= self.entry.id) and self.entry.id or nil
				v.Refresh()
			end
		end)
		r:SetScript("OnEnter", function(self)
			if not self.entry then return end
			GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
			GameTooltip:SetText(self.entry.from)
			GameTooltip:AddLine(UI.GiftLine(self.entry), 1, 1, 1, true)
			local why = Ledger().WhyExcluded(self.entry)
			if why then GameTooltip:AddLine(format(L["GOLD_TIP_NOT_COUNTED"], why), 1, 0.5, 0.5, true) end
			GameTooltip:AddLine(L["GOLD_TIP_SELECT"], 0.6, 0.6, 0.6, true)
			GameTooltip:Show()
		end)
		r:SetScript("OnLeave", function() GameTooltip:Hide() end)
		v.rows[i] = r
		return r
	end

	function v.Refresh()
		if not isShown() or not Ledger().db then return end
		local got, goal, frac, need = Ledger().Progress()
		v.received:SetText(format(L["GOLD_RECEIVED"], Ledger().FormatMoney(got)))
		v.goalText:SetText(format(Ledger().db.goal.source == "reported" and L["GOLD_GOAL_UNCONFIRMED"]
			or L["GOLD_GOAL"], Ledger().FormatMoney(goal)))
		v.fraction = frac
		v.bar.fill:SetWidth(math.max(1, (width - 32) * frac))
		if need > 0 then
			v.bar.text:SetText(format(L["GOLD_TO_GO"], math.floor(frac * 100), Ledger().FormatMoney(need)))
		else
			v.bar.text:SetText(L["GOLD_REACHED"])
		end
		v.goalNote:SetText(Ledger().GoalNote())

		local list = Ledger().ViewRows()
		local selected = v.selectedId and Ledger().FindEntry(v.selectedId)
		if not selected then v.selectedId = nil end
		local fit = Fit()
		local overflow = math.max(0, #list - fit)
		if v.offset > overflow then v.offset = overflow end
		v.slider:SetMinMaxValues(0, overflow)
		v.slider:SetShown(overflow > 0)
		for i = 1, math.max(fit, #v.rows) do
			local item = i <= fit and list[v.offset + i] or nil
			if item then
				local r = Row(i)
				r.entry = item.entry
				r.kind = item.kind
				r.sel:SetShown(item.entry ~= nil and item.entry.id == v.selectedId)
				r.left:SetPoint("LEFT", r, "LEFT", (item.kind == "gift" or item.kind == "excluded") and 18 or 4, 0)
				r.left:SetWidth(item.kind == "donor" and (listW - 140) or (listW - 24))
				if item.kind == "donor" then
					r.left:SetText(item.name)
					Style.Apply(r.left, "LABEL")
					r.right:SetText(format("%s  (%d)", Ledger().FormatMoney(item.total), item.count))
				elseif item.kind == "gift" then
					r.left:SetText(UI.GiftLine(item.entry))
					Style.Apply(r.left, "BODY")
					r.right:SetText("")
				elseif item.kind == "header" then
					r.left:SetText(item.text)
					Style.Apply(r.left, "LABEL")
					r.right:SetText("")
				elseif item.kind == "excluded" then
					r.left:SetText(format("%s: %s, %s", item.entry.from, Ledger().FormatMoney(item.entry.amount),
						Ledger().WhyExcluded(item.entry)))
					Style.Apply(r.left, "MUTED")
					r.right:SetText("")
				else
					r.left:SetText(item.text)
					Style.Apply(r.left, "MUTED")
					r.right:SetText("")
				end
				-- A font change resets the alignment (seen in the simulator): set it last.
				r.left:SetJustifyH("LEFT")
				r:Show()
			elseif v.rows[i] then
				v.rows[i].entry = nil
				v.rows[i]:Hide()
			end
		end
		GK.Widgets.RenewTip(v.rows)

		if selected then
			v.toggle:Enable()
			v.toggle:SetText(Ledger().IsCounted(selected) and L["GOLD_NOT_DONATION"] or L["GOLD_COUNT_IT"])
			v.status:SetText(format(L["GOLD_SELECTED"], selected.from, Ledger().FormatMoney(selected.amount)))
		else
			v.toggle:Disable()
			v.toggle:SetText(L["GOLD_NOT_DONATION"])
			local _, _, n = Ledger().Totals()
			v.status:SetText(format(L["GOLD_STATUS"], n))
		end
	end

	v.toggle:SetScript("OnClick", function()
		if v.selectedId then Ledger().ToggleExcluded(v.selectedId) end
		RefreshAll()
	end)
	v.add:SetScript("OnClick", function()
		local d = BuildDialogs().add
		d.name:SetText(""); d.amount:SetText(""); d.note:SetText(""); d.err:SetText("")
		d:Show()
		d.name:SetFocus()
	end)
	v.editGoal:SetScript("OnClick", function()
		local d = BuildDialogs().goal
		d.amount:SetText(Ledger().FormatMoney(Ledger().db.goal.copper)); d.err:SetText("")
		d:Show()
	end)
	v.thanks:SetScript("OnClick", function()
		local d = BuildDialogs().copy
		local lines = Ledger().ThankYouLines()
		d.box:SetText(#lines > 0 and table.concat(lines, "\n") or L["GOLD_NO_DONORS"])
		d:Show()
		d.box:SetFocus()
		d.box:HighlightText()
	end)

	views[#views + 1] = v
	return v
end

-- ---------------------------------------------------------------------------
-- The page and the window
-- ---------------------------------------------------------------------------

local page, pageView, window, windowView

function UI.Page()
	if not page then
		page = GK.CanvasPage("GuildKeeperGold", WIDTH, HEIGHT, L["OPT_SECTION_GOLD"])
		pageView = BuildView(page, WIDTH, function() return page:IsVisible() end, page.contentTop + 14)
		page:SetScript("OnShow", function() pageView.Refresh() end)
	end
	return page
end

function UI.PageView() UI.Page() return pageView end

--- The window: the same view, for the mailbox and the trade window.
function UI.Window()
	if not window then
		window = GK.CreateFrame("Frame", "GuildKeeperGoldWindow", nil, "BasicFrameTemplateWithInset")
		window:SetSize(460, 520)
		window:SetPoint("CENTER")
		window:SetMovable(true)
		window:EnableMouse(true)
		window:RegisterForDrag("LeftButton")
		window:SetScript("OnDragStart", window.StartMoving)
		window:SetScript("OnDragStop", window.StopMovingOrSizing)
		window:SetClampedToScreen(true)
		window:SetFrameStrata("HIGH")
		window:Hide()
		GK.CloseOnEscape("GuildKeeperGoldWindow")
		window.titleText = window:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		window.titleText:SetPoint("TOP", window, "TOP", 0, -5)
		window.titleText:SetText(L["GOLD_WINDOW_TITLE"])
		local body = CreateFrame("Frame", nil, window)
		body:SetPoint("TOPLEFT", window, "TOPLEFT", 4, -24)
		body:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -4, 4)
		windowView = BuildView(body, 452, function() return window:IsVisible() end)
		window:SetScript("OnShow", function() windowView.Refresh() end)
	end
	return window
end

function UI.WindowView() UI.Window() return windowView end

function UI.Toggle()
	local w = UI.Window()
	w:SetShown(not w:IsShown())
end

--- The "Gold ledger" buttons beside the mailbox and the trade window, made
--- once each, when their window exists (MAIL_SHOW, TRADE_SHOW).
local launchers = {}
function UI.AttachLaunchers()
	-- Under the mailbox, right of its two tabs: an open letter is drawn beside the mailbox, where the button covered its
	-- edge (2026-12-22). Beside the trade window, which has nothing there.
	for _, spec in ipairs({
		{ "GuildKeeperGoldMailButton", "MailFrame", "TOPRIGHT", "BOTTOMRIGHT", -4, 0 },
		{ "GuildKeeperGoldTradeButton", "TradeFrame", "TOPLEFT", "TOPRIGHT", 2, -28 },
	}) do
		local host = GK.GlobalFrame(spec[2])
		if host and not launchers[spec[2]] then
			local b = GK.CreateFrame("Button", spec[1], host, "UIPanelButtonTemplate")
			b:SetSize(96, 22)
			b:SetPoint(spec[3], host, spec[4], spec[5], spec[6])
			b:SetText(L["GOLD_LAUNCHER"])
			b:SetScript("OnClick", UI.Toggle)
			launchers[spec[2]] = b
		end
	end
	return launchers
end

function UI.Dialogs() return BuildDialogs() end

function UI:OnEnable()
	GK.Bus.Subscribe("changed", RefreshAll)
	UI.AttachLaunchers()
	GK.OnWindow("MailInfo", UI.AttachLaunchers)
	GK.On("TRADE_SHOW", UI.AttachLaunchers)
end
