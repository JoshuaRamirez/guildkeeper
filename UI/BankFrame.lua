select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/BankFrame.lua" -- stamp
-- BankFrame.lua
-- Layer: UI. The "Bank Stock" page of the options panel, and the same view in a window beside the auction house and the
-- guild bank (2026-12-23, GuildKeeper_Bank; capability "bank"). The lists and the gold are Bank/Stock.lua's, the
-- auction house Bank/Auctions.lua's; this file draws them and passes on clicks.
--
-- TWO VIEWS. "Stock": one list, or all together, a row an item: what the bank holds of what it should, what is on its
-- way, and at the auction house a Buy button that says what the click costs. "Gold": what the bank owes, every
-- purchase and payback, and the gold taken out by hand that may be one.
--
-- As with the gold ledger, there are two copies of one view: the options panel is not something to open over the
-- auction house (UI/GoldFrame.lua).

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("BankFrame", "bank")

local WIDTH, HEIGHT = 620, 560
local ROW_H = 24
local BUY_W = 150

local views, dialogs = {}, {}

local function Stock() return GK.Stock end
local function Auctions() return GK.Auctions end
local function Money(c) return GK.GoldLedger.FormatMoney(c or 0) end
local function Day(at) return date("%Y-%m-%d %H:%M", at or 0) end

local function RefreshAll()
	for _, v in ipairs(views) do v.Refresh() end
end
UI.RefreshAll = RefreshAll

local function Button(parent, text, width)
	local b = GK.CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 22)
	b:SetText(text)
	GK.Widgets.FitButton(b, width, 16)
	return b
end

local function SetEnabled(b, on)
	if on then b:Enable() else b:Disable() end
end

-- ---------------------------------------------------------------------------
-- What the rows say
-- ---------------------------------------------------------------------------

local function ItemText(r) return r.link or r.name or ("item:" .. tostring(r.item or r.id)) end

--- A stock row's words: "8 of 20", and how many are on their way.
function UI.StockText(r)
	local text = format(L["STOCK_HELD"], r.held, r.want)
	if r.coming > 0 then text = text .. "  " .. format(L["STOCK_COMING"], r.coming) end
	return text
end

--- The Buy button's words for a row, and whether a click does anything.
function UI.BuyText(r)
	if r.need <= 0 then return L["STOCK_ENOUGH"], false end
	if Stock().Unknown() > 0 then return L["STOCK_BANK_FIRST"], false end
	if not Auctions().open then return format(L["STOCK_SHORT"], r.need), false end
	local state, total = Auctions().State(r.id)
	if state == "buying" then return L["STOCK_BUYING"], false end
	if state == "quote" then return L["STOCK_ASKING"], false end
	if state == "confirm" then return format(L["STOCK_CONFIRM"], Money(total)), true end
	if Auctions().IsReading(r.id) then return L["STOCK_READING"], false end
	local plan, why = Auctions().Plan(r)
	if plan then return format(L["STOCK_BUY"], plan.n, Money(plan.cost)), true end
	if why == "none" then return L["STOCK_NONE_LISTED"], false end
	if why == "dear" then return L["STOCK_TOO_DEAR"], false end
	return format(L["STOCK_PRICE"], r.need), true
end

--- The Gold view's rows, newest first: { left, right, at, style, purchase | payback | withdrawal }.
function UI.GoldRows()
	local b = Stock().Bucket()
	local rows = {}
	if not b then return rows end
	for _, p in ipairs(b.purchases) do
		local counted = Stock().IsCounted(p)
		rows[#rows + 1] = { at = p.at, purchase = p, style = counted and "BODY" or "MUTED", right = Money(p.cost),
			left = format(counted and L["STOCK_G_BOUGHT"] or L["STOCK_G_NOT_COUNTED"], Day(p.at), p.n, ItemText(p)) }
	end
	for _, p in ipairs(b.paybacks) do
		rows[#rows + 1] = { at = p.at, payback = p, style = "BODY", right = "-" .. Money(p.amount),
			left = format(L["STOCK_G_PAID"], Day(p.at)) }
	end
	for _, d in ipairs(Stock().OpenWithdrawals()) do
		rows[#rows + 1] = { at = d.at, withdrawal = d, style = "MUTED", right = Money(d.amount),
			left = format(L["STOCK_G_WITHDREW"], date("%Y-%m-%d %H:00", d.at or 0)) }
	end
	return GK.Records.NewestFirst(rows)
end

--- What the bank owes, in words.
function UI.OwedText()
	local owed = Stock().Owed()
	if owed > 0 then return format(L["STOCK_OWED"], Money(owed)) end
	if owed < 0 then return format(L["STOCK_ADVANCE"], Money(-owed)) end
	return L["STOCK_EVEN"]
end

local TAKE_WHY = { closed = "STOCK_TAKE_CLOSED", limit = "STOCK_TAKE_LIMIT", empty = "STOCK_TAKE_EMPTY", busy = "STOCK_TAKE_BUSY" }

--- When the bank was last read, or that it was not.
function UI.ReadText()
	if not Stock().Bucket() then return L["STOCK_NO_GUILD"] end
	local _, oldest = Stock().Held()
	if not oldest then return L["STOCK_NEVER_READ"] end
	local unread, hidden = Stock().Unknown()
	local text = unread > 0 and format(L["STOCK_UNREAD"], unread) or format(L["STOCK_READ_AT"], Day(oldest))
	if hidden > 0 then text = text .. " " .. format(L["STOCK_HIDDEN"], hidden) end
	return text
end

-- ---------------------------------------------------------------------------
-- The dialogs, shared by the page and the window
-- ---------------------------------------------------------------------------

local function Dialog(name, w, h)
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
	f.cancel = Button(f, L["GOLD_CANCEL"], 100)
	f.cancel:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -18, 12)
	f.cancel:SetScript("OnClick", function() f:Hide() end)
	f.save = Button(f, L["GOLD_SAVE"], 100)
	f.save:SetPoint("RIGHT", f.cancel, "LEFT", -8, 0)
	return f
end

local function BuildDialogs()
	if dialogs.name then return dialogs end

	local name = Dialog("GuildKeeperStockName", 320, 110)
	name.box = GK.CreateFrame("EditBox", nil, name, "InputBoxTemplate")
	name.box:SetSize(270, 20)
	name.box:SetPoint("TOPLEFT", name, "TOPLEFT", 24, -38)
	name.box:SetAutoFocus(false)
	name.box:SetMaxLetters(40)
	name.box:SetScript("OnEscapePressed", function() name:Hide() end)
	local function saveName()
		if name.done and name.done(name.box:GetText()) then name:Hide() end
		RefreshAll()
	end
	name.save:SetScript("OnClick", saveName)
	name.box:SetScript("OnEnterPressed", saveName)

	local add = Dialog("GuildKeeperStockAdd", 480, 370)
	add.titleText:SetText(L["STOCK_ADD_TITLE"])
	add.hint = GK.Style.Text(add, "HINT", L["STOCK_ADD_HINT"])
	add.hint:SetPoint("TOPLEFT", add, "TOPLEFT", 18, -32)
	add.hint:SetWidth(444)
	add.hint:SetJustifyH("LEFT")
	add.hint:SetWordWrap(true)
	-- the plain scroll box of the Setup page; the client's InputScrollFrameTemplate never settled its size in the simulator
	local inset = GK.CreateFrame("Frame", nil, add, "InsetFrameTemplate")
	inset:SetPoint("TOPLEFT", add, "TOPLEFT", 14, -92)
	inset:SetPoint("BOTTOMRIGHT", add, "BOTTOMRIGHT", -14, 86)
	add.scroll = GK.CreateFrame("ScrollFrame", nil, inset, "UIPanelScrollFrameTemplate")
	add.scroll:SetPoint("TOPLEFT", inset, "TOPLEFT", 8, -6)
	add.scroll:SetPoint("BOTTOMRIGHT", inset, "BOTTOMRIGHT", -28, 6)
	add.box = CreateFrame("EditBox", nil, add.scroll)
	add.box:SetSize(416, 170)
	add.box:SetMultiLine(true)
	add.box:SetMaxLetters(0)
	add.box:SetAutoFocus(false)
	GK.Style.Apply(add.box, "INPUT")
	if add.box.SetJustifyH then add.box:SetJustifyH("LEFT") end
	if add.box.SetJustifyV then add.box:SetJustifyV("TOP") end
	add.box:SetScript("OnTextChanged", function()
		if add.scroll.UpdateScrollChildRect then add.scroll:UpdateScrollChildRect() end
	end)
	add.scroll:SetScrollChild(add.box)
	inset:EnableMouse(true)
	inset:SetScript("OnMouseDown", function() add.box:SetFocus() end)
	add.box:SetScript("OnEscapePressed", function() add:Hide() end)
	--- An item dropped on the box becomes a line of it.
	local function drop()
		if not (GK.API.GetCursorInfo and GK.API.ClearCursor) then return end
		local kind, _, link = GK.API.GetCursorInfo()
		if kind ~= "item" or not link then return end
		GK.API.ClearCursor()
		local text = add.box:GetText() or ""
		if text ~= "" and text:sub(-1) ~= "\n" then text = text .. "\n" end
		add.box:SetText(text .. "20 " .. link .. "\n")
	end
	add.box:SetScript("OnReceiveDrag", drop)
	add.box:SetScript("OnMouseUp", drop)
	inset:SetScript("OnReceiveDrag", drop)
	inset:SetScript("OnMouseUp", drop)
	add.err = GK.Style.Text(add, "WARN")
	add.err:SetPoint("BOTTOMLEFT", add, "BOTTOMLEFT", 18, 42)
	add.err:SetWidth(444)
	add.err:SetJustifyH("LEFT")
	add.fromBank = Button(add, L["STOCK_ADD_FROM_BANK"], 140)
	add.fromBank:SetPoint("BOTTOMLEFT", add, "BOTTOMLEFT", 18, 12)
	add.fromBank:SetScript("OnClick", function()
		local text = Stock().BankAsText()
		if text == "" then add.err:SetText(L["STOCK_NEVER_READ"]) else add.box:SetText(text) end
	end)
	add.save:SetScript("OnClick", function()
		local added, left = Stock().AddText(add.list, add.box:GetText())
		if #left == 0 then
			add:Hide()
		else
			-- what was not understood stays in the box, to be put right
			add.box:SetText(table.concat(left, "\n"))
			add.err:SetText(format(L["STOCK_ADD_LEFT"], added, #left))
		end
		RefreshAll()
	end)

	dialogs.name, dialogs.add = name, add
	return dialogs
end
function UI.Dialogs() return BuildDialogs() end

local function AskName(title, text, done)
	local d = BuildDialogs().name
	d.titleText:SetText(title)
	d.box:SetText(text or "")
	d.done = done
	d:Show()
	d.box:SetFocus()
end

local function AskItems(list, text)
	local d = BuildDialogs().add
	d.list = list
	d.box:SetText(text or "")
	d.err:SetText("")
	d:Show()
	d.box:SetFocus()
end

-- ---------------------------------------------------------------------------
-- The view
-- ---------------------------------------------------------------------------

local CLICK_SAYS = { poor = "STOCK_SAY_POOR", moved = "STOCK_SAY_MOVED", busy = "STOCK_SAY_BUSY" }

local function ShowTip(row)
	local r, g = row.item, row.gold
	if not (r or g) then return end
	local link = (r and r.link) or (g and g.purchase and g.purchase.link)
	GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
	if link then GameTooltip:SetHyperlink(link) else GameTooltip:SetText(r and ItemText(r) or L["OPT_SECTION_STOCK"]) end
	if r then
		GameTooltip:AddLine(format(L["STOCK_TIP"], r.want, r.held, r.coming, r.need), 1, 1, 1, true)
		if r.max then GameTooltip:AddLine(format(L["STOCK_TIP_MAX"], Money(r.max)), 1, 1, 1, true) end
		local plan = Auctions().open and Auctions().Plan(r)
		if plan then GameTooltip:AddLine(format(L["STOCK_TIP_CHEAPEST"], Money(plan.unit)), 1, 1, 1, true) end
	else
		GameTooltip:AddLine(g.left, 1, 1, 1, true)
	end
	GameTooltip:Show()
end

local function BuildView(host, width, isShown, top)
	---@type table<string, any>
	local v = { host = host, rows = {}, view = "stock", list = nil, offset = 0, selected = nil }
	local listW = width - 40
	local Style = GK.Style

	local function FromTheTop()
		v.offset, v.selected, v.sure, v.data = 0, nil, nil, nil -- no rows: the slider paints as it moves
		v.slider:SetValue(0)
		v.Refresh()
	end

	v.pick = Button(host, L["STOCK_ALL_LISTS"], 170)
	v.pick:SetPoint("TOPLEFT", host, "TOPLEFT", 14, top - 12)
	v.pick:SetScript("OnClick", function()
		local n = #Stock().Lists()
		v.list = (v.list or 0) + 1
		if v.list > n then v.list = nil end
		FromTheTop()
	end)
	v.new = Button(host, L["STOCK_NEW_LIST"], 70)
	v.new:SetPoint("LEFT", v.pick, "RIGHT", 4, 0)
	v.new:SetScript("OnClick", function()
		AskName(L["STOCK_NEW_LIST"], "", function(text)
			local at = Stock().NewList(text)
			if at then v.list = at end
			return at ~= nil
		end)
	end)
	v.rename = Button(host, L["STOCK_RENAME"], 70)
	v.rename:SetPoint("LEFT", v.new, "RIGHT", 4, 0)
	v.rename:SetScript("OnClick", function()
		local at = v.list
		local list = Stock().Lists()[at]
		if list then AskName(L["STOCK_RENAME"], list.name, function(text) return Stock().RenameList(at, text) end) end
	end)
	v.delete = Button(host, L["STOCK_DELETE"], 70)
	v.delete:SetPoint("LEFT", v.rename, "RIGHT", 4, 0)
	v.delete:SetScript("OnClick", function()
		-- sure of THIS list: another one shown since is asked about again
		local list = Stock().Lists()[v.list]
		if not list or v.sure ~= list then
			v.sure = list
			v.Refresh()
			return
		end
		Stock().DeleteList(v.list)
		v.list = nil
		FromTheTop()
	end)
	v.switch = Button(host, L["STOCK_VIEW_GOLD"], 70)
	v.switch:SetPoint("TOPRIGHT", host, "TOPRIGHT", -14, top - 12)
	v.switch:SetScript("OnClick", function()
		v.view = v.view == "stock" and "gold" or "stock"
		FromTheTop()
	end)

	v.owed = Style.Text(host, "LABEL")
	v.owed:SetPoint("TOPLEFT", host, "TOPLEFT", 16, top - 44)
	v.owed:SetJustifyH("LEFT")
	v.take = Button(host, L["STOCK_TAKE_NONE"], 130)
	v.take:SetPoint("TOPRIGHT", host, "TOPRIGHT", -14, top - 40)
	v.take:SetScript("OnClick", function()
		Stock().Take()
		v.Refresh()
	end)
	v.owed:SetPoint("RIGHT", v.take, "LEFT", -8, 0)

	v.add = Button(host, L["STOCK_ADD"], 110)
	v.add:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", 14, 12)
	v.add:SetScript("OnClick", function() AskItems(v.list) end)
	v.edit = Button(host, L["STOCK_EDIT"], 90)
	v.edit:SetPoint("LEFT", v.add, "RIGHT", 4, 0)
	v.edit:SetScript("OnClick", function()
		for _, it in ipairs(Stock().Lists()[v.list].items) do
			if it.id == v.selected then AskItems(v.list, Stock().LineOf(it)) end
		end
	end)
	v.remove = Button(host, L["STOCK_REMOVE"], 90)
	v.remove:SetPoint("LEFT", v.edit, "RIGHT", 4, 0)
	v.remove:SetScript("OnClick", function()
		local id = v.selected
		v.selected = nil
		Stock().RemoveItem(v.list, id)
		v.Refresh()
	end)
	v.prices = Button(host, L["STOCK_CHECK_PRICES"], 130)
	v.prices:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", -14, 12)
	v.prices:SetScript("OnClick", function()
		local ids = {}
		for _, r in ipairs(Stock().Rows(v.list)) do if r.need > 0 then ids[#ids + 1] = r.id end end
		Auctions().Search(ids)
	end)
	--- The Gold view's one button: what it does depends on the row selected.
	v.count = Button(host, L["STOCK_COUNT"], 170)
	v.count:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", 14, 12)
	v.count:SetScript("OnClick", function()
		local g = v.selected
		if type(g) ~= "table" then return end
		v.selected = nil
		if g.purchase then
			Stock().ToggleCounted(g.purchase.id)
		elseif g.payback then
			Stock().RemovePayback(g.payback.id)
		else
			Stock().AddPayback(g.withdrawal.amount, g.withdrawal.at)
		end
		v.Refresh()
	end)

	v.arrived = Button(host, L["STOCK_ARRIVED"], 150)
	v.arrived:SetPoint("LEFT", v.count, "RIGHT", 4, 0)
	v.arrived:SetScript("OnClick", function()
		local g = v.selected
		if type(g) == "table" and g.purchase then Stock().MarkArrived(g.purchase.id) end
		v.Refresh()
	end)

	v.status = Style.Text(host, "HINT")
	v.status:SetPoint("BOTTOMLEFT", host, "BOTTOMLEFT", 16, 42)
	v.status:SetWidth(width - 32)
	v.status:SetJustifyH("LEFT")

	v.area = CreateFrame("Frame", nil, host)
	v.area:SetPoint("TOPLEFT", host, "TOPLEFT", 12, top - 70)
	v.area:SetPoint("RIGHT", host, "RIGHT", -12, 0)
	v.area:SetPoint("BOTTOM", v.status, "TOP", 0, 8)
	v.slider = GK.CreateFrame("Slider", nil, v.area, "UIPanelScrollBarTemplate")
	v.slider:SetScript("OnValueChanged", nil)
	v.slider:SetPoint("TOPRIGHT", v.area, "TOPRIGHT", -2, -16)
	v.slider:SetPoint("BOTTOMRIGHT", v.area, "BOTTOMRIGHT", -2, 16)
	v.slider:SetMinMaxValues(0, 0)
	v.slider:SetValueStep(1)
	v.slider:SetObeyStepOnDrag(true)
	v.slider:SetValue(0)
	v.slider:SetScript("OnValueChanged", function(_, value)
		v.offset = math.floor(value + 0.5)
		v.Paint()
	end)
	v.area:EnableMouseWheel(true)
	v.area:SetScript("OnMouseWheel", function(_, delta) v.slider:SetValue(v.slider:GetValue() - delta) end)
	v.area:SetScript("OnSizeChanged", function() v.Paint() end)

	local function Row(i)
		if v.rows[i] then return v.rows[i] end
		---@type table
		local r = CreateFrame("Button", nil, v.area)
		r:SetSize(listW, ROW_H)
		r:SetPoint("TOPLEFT", v.area, "TOPLEFT", 0, -(i - 1) * ROW_H)
		r.sel = r:CreateTexture(nil, "BACKGROUND")
		r.sel:SetAllPoints()
		r.sel:SetColorTexture(1, 0.82, 0, 0.18)
		r.left = Style.Text(r, "BODY")
		r.left:SetPoint("LEFT", r, "LEFT", 4, 0)
		r.left:SetWordWrap(false)
		r.right = Style.Text(r, "BODY")
		r.right:SetWordWrap(false)
		r.buy = Button(r, "", BUY_W)
		r.buy:SetPoint("RIGHT", r, "RIGHT", 0, 0)
		r.buy:SetScript("OnClick", function()
			local says = CLICK_SAYS[Auctions().Click(r.item)]
			v.said = says and L[says] or nil
			RefreshAll()
		end)
		r:SetScript("OnClick", function()
			local key = r.item and r.item.id or r.gold
			v.selected = v.selected ~= key and key or nil
			v.Paint()
		end)
		r:SetScript("OnEnter", ShowTip)
		r:SetScript("OnLeave", function() GameTooltip:Hide() end)
		v.rows[i] = r
		return r
	end

	--- The buttons under the list, for the row selected.
	local function PaintButtons()
		local stock = v.view == "stock"
		for _, b in ipairs({ v.add, v.edit, v.remove, v.prices, v.pick, v.new, v.rename, v.delete }) do b:SetShown(stock) end
		v.count:SetShown(not stock)
		local bought = not stock and v.selected and v.selected.purchase
		v.arrived:SetShown(bought and Stock().IsCounted(bought) and (bought.left or 0) > 0 or false)
		if stock then
			SetEnabled(v.add, v.list ~= nil)
			SetEnabled(v.edit, v.list ~= nil and v.selected ~= nil)
			SetEnabled(v.remove, v.list ~= nil and v.selected ~= nil)
			SetEnabled(v.rename, v.list ~= nil)
			SetEnabled(v.delete, v.list ~= nil)
			SetEnabled(v.prices, Auctions().open)
			SetEnabled(v.new, Stock().Bucket() ~= nil)
		else
			local g = v.selected
			local text = L["STOCK_COUNT"]
			if g and g.purchase then
				if Stock().IsCounted(g.purchase) then text = L["STOCK_DO_NOT_COUNT"] end
			elseif g and g.payback then
				text = L["STOCK_NOT_PAYBACK"]
			elseif g then
				text = L["STOCK_IS_PAYBACK"]
			end
			v.count:SetText(text)
			GK.Widgets.FitButton(v.count, 170, 16)
			SetEnabled(v.count, g ~= nil)
		end
	end

	--- Draws the rows in view; scrolling does only this.
	function v.Paint()
		local data = v.data
		if not (data and isShown()) then return end
		local h = v.area:GetHeight() or 0
		local fit = h < ROW_H and 16 or math.floor(h / ROW_H)
		local overflow = math.max(0, #data - fit)
		if v.offset > overflow then v.offset = overflow end
		v.slider:SetMinMaxValues(0, overflow)
		v.slider:SetShown(overflow > 0)
		for i = 1, math.max(fit, #v.rows) do
			local d = i <= fit and data[v.offset + i] or nil
			if d then
				local r = Row(i)
				local stock = v.view == "stock"
				r.item, r.gold = stock and d or nil, not stock and d or nil
				r.sel:SetShown(v.selected ~= nil and v.selected == (stock and d.id or d))
				r.buy:SetShown(stock)
				r.right:ClearAllPoints()
				if stock then
					r.right:SetPoint("RIGHT", r.buy, "LEFT", -8, 0)
					r.right:SetText(UI.StockText(d))
					r.left:SetText(ItemText(d))
					r.left:SetWidth(listW - BUY_W - 200)
					Style.Apply(r.left, "BODY")
					local text, live = UI.BuyText(d)
					r.buy:SetText(text)
					SetEnabled(r.buy, live)
				else
					r.right:SetPoint("RIGHT", r, "RIGHT", -4, 0)
					r.right:SetText(d.right)
					r.left:SetText(d.left)
					r.left:SetWidth(listW - 130)
					Style.Apply(r.left, d.style)
				end
				r.left:SetJustifyH("LEFT")
				r.right:SetJustifyH("RIGHT")
				r:Show()
			elseif v.rows[i] then
				v.rows[i].item, v.rows[i].gold = nil, nil
				v.rows[i]:Hide()
			end
		end
		GK.Widgets.RenewTip(v.rows)
		PaintButtons()
	end

	function v.Refresh()
		if not (isShown() and Stock().db) then return end
		local lists = Stock().Lists()
		if v.list and not lists[v.list] then v.list = nil end
		v.pick:SetText(v.list and lists[v.list].name or L["STOCK_ALL_LISTS"])
		v.delete:SetText(v.sure and v.sure == lists[v.list] and L["STOCK_DELETE_SURE"] or L["STOCK_DELETE"])
		v.switch:SetText(v.view == "stock" and L["STOCK_VIEW_GOLD"] or L["STOCK_VIEW_STOCK"])
		v.owed:SetText(UI.OwedText())
		local amount, why = Stock().TakeAmount()
		v.take:SetText(amount > 0 and format(L["STOCK_TAKE"], Money(amount)) or L["STOCK_TAKE_NONE"])
		GK.Widgets.FitButton(v.take, 130, 16)
		SetEnabled(v.take, amount > 0)
		if v.view == "stock" then
			v.data = Stock().Rows(v.list)
			if #lists == 0 then
				v.status:SetText(Stock().Bucket() and L["STOCK_NO_LISTS"] or L["STOCK_NO_GUILD"])
			else
				v.status:SetText(v.said or UI.ReadText())
			end
		else
			local picked = v.selected and (v.selected.purchase or v.selected.payback or v.selected.withdrawal)
			v.data, v.selected = UI.GoldRows(), nil
			-- the rows are made anew: the one selected is the one about the same record
			for _, g in ipairs(v.data) do
				if picked and (g.purchase or g.payback or g.withdrawal) == picked then v.selected = g end
			end
			v.status:SetText(#v.data == 0 and L["STOCK_G_NONE"] or L[TAKE_WHY[why] or "STOCK_G_HINT"])
		end
		v.Paint()
	end

	views[#views + 1] = v
	return v
end

-- ---------------------------------------------------------------------------
-- The page and the window
-- ---------------------------------------------------------------------------

local page, pageView, window, windowView

function UI.Page()
	if not page then
		page = GK.CanvasPage("GuildKeeperStock", WIDTH, HEIGHT, L["OPT_SECTION_STOCK"])
		pageView = BuildView(page, WIDTH, function() return page:IsVisible() end, page.contentTop + 14)
		page:SetScript("OnShow", function() pageView.Refresh() end)
	end
	return page
end

function UI.PageView() UI.Page() return pageView end

function UI.Window()
	if not window then
		window = GK.CreateFrame("Frame", "GuildKeeperStockWindow", nil, "BasicFrameTemplateWithInset")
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
		GK.CloseOnEscape("GuildKeeperStockWindow")
		window.titleText = window:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		window.titleText:SetPoint("TOP", window, "TOP", 0, -5)
		window.titleText:SetText(L["OPT_SECTION_STOCK"])
		local body = CreateFrame("Frame", nil, window)
		body:SetPoint("TOPLEFT", window, "TOPLEFT", 4, -24)
		body:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -4, 4)
		windowView = BuildView(body, 632, function() return window:IsVisible() end, 0)
		window:SetScript("OnShow", function() windowView.Refresh() end)
	end
	return window
end

function UI.WindowView() UI.Window() return windowView end

function UI.Toggle()
	local w = UI.Window()
	w:SetShown(not w:IsShown())
end

--- The "Bank stock" buttons on the auction house and the guild bank, made once each when their window exists. The guild
--- bank's own corner has the Records button (UI/RecordsFrame.lua), so this one stands left of it.
local launchers = {}
function UI.AttachLaunchers()
	for _, spec in ipairs({
		{ "GuildKeeperStockAuctionButton", "AuctionHouseFrame", -4 },
		{ "GuildKeeperStockBankButton", "GuildBankFrame", -110 },
	}) do
		local host = GK.GlobalFrame(spec[2])
		if host and not launchers[spec[2]] then
			local b = GK.CreateFrame("Button", spec[1], host, "UIPanelButtonTemplate")
			b:SetSize(100, 22)
			b:SetPoint("TOPRIGHT", host, "BOTTOMRIGHT", spec[3], 0)
			b:SetText(L["STOCK_LAUNCHER"])
			GK.Widgets.FitButton(b, 100, 16)
			b:SetScript("OnClick", UI.Toggle)
			launchers[spec[2]] = b
		end
	end
	return launchers
end

local stops = {}

function UI:OnInit()
	GK.Records.BindIfPresent("GetCursorInfo", { "GetCursorInfo" })
	GK.Records.BindIfPresent("ClearCursor", { "ClearCursor" })
end

function UI:OnEnable()
	UI.onChanged = GK.Bus.Subscribe("changed", RefreshAll)
	-- the client builds these windows when they first open: a moment later they exist
	local function attach() GK.After(0, UI.AttachLaunchers) end
	stops = { GK.OnWindow("Auctioneer", attach), GK.OnWindow("GuildBanker", attach) }
end

function UI:OnDisable()
	GK.Bus.Unsubscribe("changed", UI.onChanged)
	for _, stop in ipairs(stops) do stop() end
	stops = {}
end
