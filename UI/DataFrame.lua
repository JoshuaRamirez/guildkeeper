select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/DataFrame.lua" -- stamp
-- DataFrame.lua
-- Layer: UI. The Data page under Options > AddOns > GuildKeeper (2026-12-06): every store GuildKeeper saves, its
-- size, how long it is kept and how many entries at most, the guild lead's recommended limits, "Trim now", and the
-- stores kept as they are with the reason. Built like the Chat page (UI/ChatFrame.lua); the guild chat's two limits
-- here are the Chat page's own settings, not a second copy. The trims themselves are Data/Trim.lua's.

local _, GK = ...
local L = GK.L

local UI = GK.NewModule("DataFrame")
local Trim = GK.Trim

local PAGE_W, PAGE_H = 620, 600
local BOX_W = 70

local page, widgets

--- A size in the saved file, in words: "820 KB", "5.4 MB".
function UI.Size(bytes)
	bytes = tonumber(bytes) or 0
	if bytes >= 1024 * 1024 then return L["DATA_MB"]:format(("%.1f"):format(bytes / (1024 * 1024))) end
	return L["DATA_KB"]:format(GK.GroupDigits(math.max(0, math.floor(bytes / 1024 + 0.5))))
end

--- A store's title line: its name, how many entries and about how big.
function UI.TitleText(store)
	local ok, count, bytes = pcall(store.measure)
	if not ok then count, bytes = 0, 0 end
	return L["DATA_SIZE"]:format(L[store.label], GK.GroupDigits(count or 0), UI.Size(bytes))
end

--- The hint under a store's boxes: what it keeps whatever the limits, and the guild lead's limits when pushed.
function UI.HintText(store)
	local parts = { L[store.hint] }
	local pushed = Trim.Pushed()
	for _, which in ipairs({ "days", "max" }) do
		local path = store.limits[which]
		local v = path and tonumber(pushed[path])
		if v and v > 0 then
			parts[#parts + 1] = L[which == "days" and "DATA_PUSHED_DAYS" or "DATA_PUSHED_MAX"]:format(GK.GroupDigits(v))
		end
	end
	if store.key == "contacts" and Trim.ContactDays() > 0 then
		parts[#parts + 1] = L["DATA_CONTACTS_FLOOR"]:format(GK.GroupDigits(Trim.ContactDays()))
	end
	return table.concat(parts, " ")
end

--- The line beside "Trim now": what the last trim did, or that it is running.
function UI.StatusText()
	if Trim.Running() then return L["DATA_TRIMMING"] end
	local last = Trim.Last()
	if type(last) ~= "table" or not last.at then return L["DATA_LAST_NEVER"] end
	local why = L["DATA_WHY_" .. tostring(last.why):upper()] or tostring(last.why)
	return L["DATA_LAST"]:format(date("%m-%d %H:%M", last.at), why, GK.GroupDigits(last.total or 0))
end

--- The stores kept as they are, one line each with the reason.
function UI.ExemptText()
	local lines = {}
	for _, store in ipairs(Trim.STORES) do
		if store.exempt then
			local ok, count, bytes = pcall(store.measure)
			if not ok then count, bytes = 0, 0 end
			lines[#lines + 1] = L["DATA_EXEMPT_LINE"]:format(L[store.label], GK.GroupDigits(count or 0), UI.Size(bytes),
				L[store.exempt])
			-- the sync's copy also loses every shared contact past its window by itself (2026-12-09): how many so far
			if store.key == "courier" then
				local expired, at = Trim.ContactsExpired()
				if expired > 0 and at then
					lines[#lines + 1] = L["DATA_CONTACTS_EXPIRED"]:format(GK.GroupDigits(expired), date("%m-%d %H:%M", at))
				end
			end
		end
	end
	return table.concat(lines, "\n")
end

--- The limit in force, unless he has typed another in the box and not yet pressed Enter.
local function ShowLimit(box, limit)
	if box and not box.typing then box:SetText(tostring(limit.own() or 0)) end
end

function UI.Refresh()
	if not page then return end
	for _, row in ipairs(page.rows) do
		row.title:SetText(UI.TitleText(row.store))
		row.hint:SetText(UI.HintText(row.store))
		ShowLimit(row.days, row.daysLimit)
		ShowLimit(row.max, row.maxLimit)
	end
	page.status:SetText(UI.StatusText())
	page.exempt:SetText(UI.ExemptText())
	local height = page.exempt.GetStringHeight and page.exempt:GetStringHeight() or 0
	page.body:SetHeight(math.max(10, height + 4))
end

--- "Trim now": a trim in small steps, then the page says what went.
function UI.TrimPressed()
	if Trim.InCombat() then
		GK.Print(L["DATA_COMBAT"])
		return false
	end
	local started = Trim.Start("now", function(total)
		GK.Print(L["DATA_TRIMMED"], GK.GroupDigits(total))
		UI.Refresh()
	end)
	UI.Refresh()
	return started
end

local function LimitFor(path)
	for _, lim in ipairs(Trim.LIMITS) do
		if lim.path == path then return lim end
	end
	return nil
end

local function Build()
	page = GK.CanvasPage("GuildKeeperDataPage", PAGE_W, PAGE_H, L["OPT_SECTION_DATA"])
	local top = page.contentTop or 0
	local boxH = GK.Style.LinesHeight(1, "INPUT", 22)
	widgets = {}

	local intro = GK.Style.Text(page, "BODY", L["DATA_INTRO"], nil, "ARTWORK")
	intro:SetPoint("TOPLEFT", page, "TOPLEFT", 16, top)
	intro:SetWidth(PAGE_W - 32)
	intro:SetJustifyH("LEFT")
	if intro.SetWordWrap then intro:SetWordWrap(true) end
	page.intro = intro

	--- A number box after `anchor` on the same line, set through Trim.SetOwn.
	local function Box(lim, anchor)
		local box = GK.CreateFrame("EditBox", nil, page, "InputBoxTemplate")
		GK.Style.Apply(box, "INPUT")
		box:SetAutoFocus(false)
		box:SetSize(BOX_W, boxH)
		box:SetNumeric(true)
		box:SetPoint("LEFT", anchor, "RIGHT", 12, 0)
		box:SetScript("OnTextChanged", function(self, byUser) if byUser then self.typing = true end end)
		box:SetScript("OnEscapePressed", function(self)
			self.typing = nil
			ShowLimit(self, lim)
			self:ClearFocus()
		end)
		box:SetScript("OnHide", function(self) self.typing = nil end)   -- a closed page keeps no unsaved number
		box:SetScript("OnEnterPressed", function(self)
			if not Trim.SetOwn(lim.path, tonumber(self:GetText())) then GK.Print(L["DATA_REFUSED"]) end
			self.typing = nil
			ShowLimit(self, lim)
			self:ClearFocus()
			UI.Refresh()
		end)
		box:SetText(tostring(lim.own() or 0))
		return box
	end

	page.rows = {}
	local anchor, gap = intro, 8
	for _, store in ipairs(Trim.STORES) do
		if store.limits then
			local row = { store = store }
			row.title = GK.Style.Text(page, "LABEL", nil, nil, "ARTWORK")
			row.title:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -gap)
			row.title:SetWidth(PAGE_W - 32)
			row.title:SetJustifyH("LEFT")
			row.title:SetText(UI.TitleText(store))
			local last = nil
			if store.limits.days then
				row.daysLimit = LimitFor(store.limits.days)
				row.daysLabel = GK.Style.Text(page, "LABEL", L["DATA_DAYS"], "tip", "ARTWORK")
				row.daysLabel:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 8, -8)
				row.days = Box(row.daysLimit, row.daysLabel)
				last = row.days
			end
			if store.limits.max then
				row.maxLimit = LimitFor(store.limits.max)
				row.maxLabel = GK.Style.Text(page, "LABEL", L["DATA_MAX"], "tip", "ARTWORK")
				if last then
					row.maxLabel:SetPoint("LEFT", last, "RIGHT", 18, 0)
				else
					row.maxLabel:SetPoint("TOPLEFT", row.title, "BOTTOMLEFT", 8, -8)
				end
				row.max = Box(row.maxLimit, row.maxLabel)
			end
			local first = row.daysLabel or row.maxLabel
			row.hint = GK.Style.Text(page, "HINT", nil, "tip", "ARTWORK")
			row.hint:SetPoint("TOPLEFT", first, "BOTTOMLEFT", 0, -(boxH / 2 + 2))
			row.hint:SetWidth(PAGE_W - 48)
			row.hint:SetJustifyH("LEFT")
			if row.hint.SetWordWrap then row.hint:SetWordWrap(true) end
			row.hint:SetText(UI.HintText(store))
			page.rows[#page.rows + 1] = row
			gap = 10
			-- the next title lines up with this one, not with the indented hint
			local spacer = GK.CreateFrame("Frame", nil, page)
			spacer:SetSize(1, 1)
			spacer:SetPoint("TOPLEFT", row.hint, "BOTTOMLEFT", -8, 0)
			anchor = spacer
		end
	end

	local trim = GK.CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
	trim:SetHeight(boxH)
	trim:SetText(L["DATA_TRIM"])
	local fs = trim.GetFontString and trim:GetFontString()
	local trimW = math.max(100, math.ceil((fs and fs.GetStringWidth and fs:GetStringWidth() or 0) + 22))
	trim:SetWidth(trimW)
	trim:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 4, -12)
	trim:SetScript("OnClick", function() UI.TrimPressed() end)
	page.trim = trim

	local status = GK.Style.Text(page, "HINT", nil, nil, "ARTWORK")
	status:SetPoint("TOPLEFT", trim, "TOPRIGHT", 12, -2)
	status:SetWidth(PAGE_W - 40 - trimW - 12)
	status:SetJustifyH("LEFT")
	if status.SetWordWrap then status:SetWordWrap(true) end
	page.status = status

	local below = GK.CreateFrame("Frame", nil, page)
	below:SetSize(1, 1)
	below:SetPoint("TOPLEFT", trim, "BOTTOMLEFT", 0, -6)
	local head = GK.Style.SectionHeader(page, L["DATA_EXEMPT_HEAD"])
	head:SetPoint("TOPLEFT", below, "BOTTOMLEFT", -4, -4)
	page.head = head

	local scroll = GK.CreateFrame("ScrollFrame", nil, page, "UIPanelScrollFrameTemplate")
	scroll:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, -6)
	scroll:SetPoint("BOTTOMRIGHT", page, "BOTTOMRIGHT", -36, 12)
	local body = CreateFrame("Frame", nil, scroll)
	body:SetSize(PAGE_W - 60, 10)
	scroll:SetScrollChild(body)
	local exempt = GK.Style.Text(body, "HINT", nil, "tip", "ARTWORK")
	exempt:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
	exempt:SetWidth(PAGE_W - 60)
	exempt:SetJustifyH("LEFT")
	exempt:SetJustifyV("TOP")
	if exempt.SetWordWrap then exempt:SetWordWrap(true) end
	page.exempt, page.body, page.scroll = exempt, body, scroll

	page:SetScript("OnShow", function() UI.Refresh() end)
	UI.Refresh()
	for _, key in ipairs({ "intro", "trim", "status", "head", "exempt" }) do widgets[key] = page[key] end
	for _, row in ipairs(page.rows) do
		widgets[row.store.key .. "Days"] = row.days
		widgets[row.store.key .. "Max"] = row.max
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

--- Opens the page (the settings panel, at Data).
function UI.Show()
	return GK.Settings.OpenTo("data")
end
