select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Tracking/BankWatch.lua" -- stamp
-- BankWatch.lua
-- Layer: tracking. The guild bank itself, over time (2026-12-06): what each tab
-- holds and how that changes, the bank's gold, the tabs' names, icons, notes
-- and permissions, and each rank's withdraw limits.
--
-- The guild lead, 2026-12-06: "i want to also track bank tab donations and
-- activity etc - i want to literally track everything i can lol". The logs
-- (who put in or took out what) are the gold ledger's (Tracking/GoldLedger.lua);
-- this file keeps what the logs do not say.
--
-- WHAT THE CLIENT GIVES, from the Forever client's own window
-- (Blizzard_GuildBankUI/Mainline/Blizzard_GuildBankUI.lua) and its guild
-- control window (Blizzard_GuildControlUI/Blizzard_GuildControlUI.lua):
--   GetGuildBankTabInfo(tab): name, icon, isViewable, canDeposit, numWithdrawals,
--     remainingWithdrawals -- for HIS rank.
--   QueryGuildBankTab(tab), then GUILDBANKBAGSLOTS_CHANGED; then
--     GetGuildBankItemInfo(tab, slot): texture, count, locked, isFiltered, quality
--     GetGuildBankItemLink(tab, slot), for slots 1..98 (MAX_GUILDBANK_SLOTS_PER_TAB).
--   GetGuildBankMoney(), GUILDBANK_UPDATE_MONEY; GetGuildBankWithdrawMoney() (what
--     he may still take today), GUILDBANK_UPDATE_WITHDRAWMONEY.
--   QueryGuildBankText(tab), then GUILDBANK_UPDATE_TEXT(tab), GetGuildBankText(tab).
--   GetGuildBankTabPermissions(tab) and GetGuildBankWithdrawGoldLimit(): for the
--     rank SELECTED in the guild control window (GuildControlUI.currentRank).
-- All of it answers only while the guild bank is open, except the rank's
-- permissions, which answer while the guild control window shows a rank.
--
-- NOTHING IS ASKED THAT THE DEFAULT WINDOW DOES NOT ASK, though more of it:
-- the window asks for a tab's contents and its note when he clicks the tab;
-- this asks for each tab he can view, ONE AT A TIME (the next only when the server
-- has answered the last, or after WAIT_SECONDS), then each tab's note. The
-- rank permissions are read, never set: GuildControlSetRank is the window's,
-- and calling it would move the window's own selection.
--
-- CONTENTS ARE KEPT PER ITEM, not per slot: { [item id] = { l = link, n = count } }
-- per tab, and each read is compared with the last, so a change is { at, tab,
-- l, d (how many more or fewer), n (how many now) }. A read where a tab that
-- held something (or was never read) reads as empty is believed only the
-- second time running: the client answers empty for a tab whose contents have
-- not arrived. So that tab is asked for once more, at the end of the queue.
--
-- Kept per guild (GuildKeeperDB.bankWatch.guilds[guild]), each list capped:
-- changes CHANGES_MAX, the balance MONEY_MAX, tab and rank changes HISTORY_MAX.

-- The guild lead's (capability "lead", 2026-12-21; a file of GuildKeeper_GM until then): its module is dormant, and
-- registers nothing, unless the lead setting is on (Data/Lead.lua).
local ADDON, GK = ...
local L = GK.L

local BankWatch = GK.NewModule("BankWatch", "lead")

BankWatch.SLOTS = 98            -- MAX_GUILDBANK_SLOTS_PER_TAB, Blizzard_GuildBankUI.lua 1
BankWatch.TABS = 8              -- MAX_GUILDBANK_TABS
BankWatch.WAIT_SECONDS = 3      -- a tab the server has not answered within this long is passed over, and asked once more
BankWatch.RECHECK_SECONDS = 1   -- a tab in view that read empty, or without a link, is read again after this long
BankWatch.TEXT_SPACING = 0.5    -- seconds between asking for one tab's note and the next
BankWatch.CHANGES_MAX = 2000
BankWatch.MONEY_MAX = 1000
BankWatch.HISTORY_MAX = 500

BankWatch.open = false
BankWatch.queue = {}
BankWatch.waiting = nil
BankWatch.loaded = {}
BankWatch.pendingEmpty = {}
BankWatch.retried = {}
local rechecking = {}
local token = 0
local watchingControl = false

local function Records() return GK.Records end
local function api() return BankWatch.API or GK.API end
local function Now()
	local a = api()
	return a.time and a.time() or time()
end
local function readable(v) return Records().Readable(v) end

local function fill(b)
	if type(b.tabs) ~= "table" then b.tabs = {} end
	if type(b.contents) ~= "table" then b.contents = {} end
	if type(b.changes) ~= "table" then b.changes = {} end
	if type(b.money) ~= "table" then b.money = {} end
	if type(b.history) ~= "table" then b.history = {} end
	if type(b.ranks) ~= "table" then b.ranks = {} end
end

--- Fills in the saved table's missing parts and makes it the live one.
function BankWatch.InitDB(root)
	if type(root) ~= "table" then root = {} end
	if type(root.guilds) ~= "table" then root.guilds = {} end
	for _, b in pairs(root.guilds) do if type(b) == "table" then fill(b) end end
	BankWatch.db = root
	return root
end

--- This guild's bucket, or nil when not in a guild (or before OnInit).
function BankWatch.Bucket(guildKey)
	if not BankWatch.db then return nil end
	return Records().Bucket(BankWatch.db, guildKey, fill)
end

local function history(b, record)
	return Records().Push(b.history, record, BankWatch.HISTORY_MAX)
end

local function numTabs()
	local a = api()
	return math.min(a.GetNumGuildBankTabs and a.GetNumGuildBankTabs() or 0, BankWatch.TABS)
end

-- ---------------------------------------------------------------------------
-- Reads
-- ---------------------------------------------------------------------------

--- The tabs as his rank sees them; logs a renamed tab, a new icon, a change to
--- his own rank's view, deposit or withdrawal count, and a tab that is new.
--- Returns how many changes were logged.
function BankWatch.ReadTabs(now)
	local b = BankWatch.Bucket()
	local a = api()
	if not (b and a.GetGuildBankTabInfo) then return 0 end
	now = now or Now()
	local n, logged = numTabs(), 0
	for tab = 1, n do
		local name, icon, view, deposit, withdrawals, remaining = a.GetGuildBankTabInfo(tab)
		if name ~= nil and readable(name) then
			local prev = b.tabs[tab]
			local note = prev and prev.text
			-- a record made only by a note read (ReadText) is not a tab read before; its note is kept
			if prev and prev.name == nil then prev = nil end
			local cur = { name = name, icon = icon, view = view and true or false, deposit = deposit and true or false,
				withdrawals = withdrawals, remaining = remaining, text = note }
			if prev then
				for _, field in ipairs({ "name", "icon", "view", "deposit", "withdrawals" }) do
					if prev[field] ~= cur[field] then
						history(b, { at = now, k = field, tab = tab, from = prev[field], to = cur[field] })
						logged = logged + 1
					end
				end
			elseif b.tabsSeen and not b.tabs[tab] then
				history(b, { at = now, k = "newtab", tab = tab, to = name })
				logged = logged + 1
			end
			b.tabs[tab] = cur
		end
	end
	if n > 0 then b.tabsSeen = true end
	return logged
end

--- The bank's gold, kept when it moved; and what he may still take today. Returns true when a balance was kept.
--- At the opening a balance of nothing may only mean that the server has not said it yet: it is read again later.
function BankWatch.ReadMoney(now, opening)
	local b = BankWatch.Bucket()
	local a = api()
	if not b then return false end
	now = now or Now()
	if a.GetGuildBankWithdrawMoney then
		local w = a.GetGuildBankWithdrawMoney()
		if type(w) == "number" then b.withdraw = { at = now, c = w } end
	end
	local c = a.GetGuildBankMoney and a.GetGuildBankMoney()
	if type(c) ~= "number" then return false end
	if opening and c == 0 then
		GK.After(BankWatch.WAIT_SECONDS, function()
			if BankWatch.open and BankWatch.ReadMoney() then BankWatch.Changed() end
		end)
		return false
	end
	local last = b.money[#b.money]
	if last and last.c == c then return false end
	Records().Push(b.money, { at = now, c = c }, BankWatch.MONEY_MAX)
	return true
end

--- One tab's contents, compared with the last read. Returns how many item changes were logged,
--- or nil when the read was not believed (empty where the tab held something, first time, or an item without its link).
function BankWatch.ReadContents(tab, now)
	local b = BankWatch.Bucket()
	local a = api()
	if not (b and a.GetGuildBankItemInfo and a.GetGuildBankItemLink) then return 0 end
	now = now or Now()
	local items, any = {}, false
	for slot = 1, BankWatch.SLOTS do
		local texture, count = a.GetGuildBankItemInfo(tab, slot)
		if texture then
			local link = a.GetGuildBankItemLink(tab, slot)
			-- An item whose link has not arrived: the read is not whole, and would say the item was taken out.
			if not readable(link) then return nil end
			local k = Records().ItemKey(link)
			local it = items[k] or { l = link, n = 0 }
			it.n = it.n + (count or 1)
			items[k] = it
			any = true
		end
	end
	local prev = b.contents[tab]
	if not any and (prev == nil or next(prev.items or {}) ~= nil) and not BankWatch.pendingEmpty[tab] then
		BankWatch.pendingEmpty[tab] = true
		return nil
	end
	BankWatch.pendingEmpty[tab] = nil
	local logged = 0
	if prev then
		local old = prev.items or {}
		for k, it in pairs(items) do
			local was = old[k] and old[k].n or 0
			if it.n ~= was then
				Records().Push(b.changes, { at = now, tab = tab, l = it.l, d = it.n - was, n = it.n }, BankWatch.CHANGES_MAX)
				logged = logged + 1
			end
		end
		for k, it in pairs(old) do
			if not items[k] then
				Records().Push(b.changes, { at = now, tab = tab, l = it.l, d = -(it.n or 0), n = 0 }, BankWatch.CHANGES_MAX)
				logged = logged + 1
			end
		end
	end
	b.contents[tab] = { at = now, items = items }
	return logged
end

--- GUILDBANK_UPDATE_TEXT(tab): a tab's note; a changed one is logged with what it was.
function BankWatch.ReadText(tab, now)
	local b = BankWatch.Bucket()
	local a = api()
	if not (b and type(tab) == "number" and a.GetGuildBankText) then return false end
	local text = a.GetGuildBankText(tab)
	if text == nil or not readable(text) then return false end
	b.tabs[tab] = b.tabs[tab] or {}
	local prev = b.tabs[tab].text
	if prev == text then return false end
	if prev ~= nil then history(b, { at = now or Now(), k = "text", tab = tab, from = prev, to = text }) end
	b.tabs[tab].text = text
	return prev ~= nil
end

local function controlFrame()
	local f = GK.GlobalFrame and GK.GlobalFrame("GuildControlUI")
	if f and f.IsShown and f:IsShown() and type(f.currentRank) == "number" then return f end
	return nil
end

--- The rank the guild control window shows: its gold limit and each tab's view, deposit and
--- withdrawal count. A change from the last read is logged. Returns how many were logged, or nil.
function BankWatch.ReadRankPermissions(now)
	local b = BankWatch.Bucket()
	local a = api()
	local f = controlFrame()
	-- no tabs known (the bank not opened this session): nothing to read the rights of
	if not (b and f and a.GetGuildBankTabPermissions) or numTabs() == 0 then return nil end
	now = now or Now()
	local rank = f.currentRank
	local cur = { at = now, name = a.GuildControlGetRankName and a.GuildControlGetRankName(rank) or nil, tabs = {},
		gold = a.GetGuildBankWithdrawGoldLimit and a.GetGuildBankWithdrawGoldLimit() or nil }
	for tab = 1, numTabs() do
		local view, deposit, _, withdrawals = a.GetGuildBankTabPermissions(tab)
		cur.tabs[tab] = { v = view and true or false, d = deposit and true or false, w = withdrawals }
	end
	local prev, logged = b.ranks[rank], 0
	if prev then
		local function note(what, from, to)
			if from ~= to then
				history(b, { at = now, k = "rank", rank = rank, rankName = cur.name, what = what, from = from, to = to })
				logged = logged + 1
			end
		end
		note("gold", prev.gold, cur.gold)
		for tab, t in pairs(cur.tabs) do
			local p = prev.tabs and prev.tabs[tab]
			if p then -- a tab not read for this rank before is its baseline
				note("view" .. tab, p.v, t.v)
				note("deposit" .. tab, p.d, t.d)
				note("withdrawals" .. tab, p.w, t.w)
			end
		end
	end
	b.ranks[rank] = cur
	return logged
end

-- ---------------------------------------------------------------------------
-- The bank opening: each tab in turn, then the notes
-- ---------------------------------------------------------------------------

local function queryTexts(tabs)
	local a = api()
	if not a.QueryGuildBankText then return end
	local function nextText(i)
		if not BankWatch.open or i > #tabs then return end
		a.QueryGuildBankText(tabs[i])
		if i < #tabs then GK.After(BankWatch.TEXT_SPACING, function() nextText(i + 1) end) end
	end
	nextText(1)
end

--- Puts a tab at the end of the queue, once a visit: one that read empty where it should not be, or that was not
--- answered in time (a slow answer was lost for the whole visit until 2026-12-23).
local function askAgain(tab)
	if BankWatch.retried[tab] then return end
	BankWatch.retried[tab] = true
	BankWatch.queue[#BankWatch.queue + 1] = tab
end

--- Asks for the next tab in the queue; when none is left, for the notes.
function BankWatch.Next()
	if not BankWatch.open then return end
	local a = api()
	local tab = table.remove(BankWatch.queue, 1)
	if not tab then
		queryTexts(BankWatch.viewable or {})
		return
	end
	if not a.QueryGuildBankTab then return end
	BankWatch.waiting = tab
	token = token + 1
	local mine = token
	a.QueryGuildBankTab(tab)
	GK.After(BankWatch.WAIT_SECONDS, function()
		if BankWatch.waiting == tab and token == mine then
			BankWatch.waiting = nil
			askAgain(tab)
			BankWatch.Next()
		end
	end)
end

function BankWatch.Open()
	local b = BankWatch.Bucket()
	if not b then return end
	BankWatch.open = true
	local now = Now()
	BankWatch.ReadTabs(now)
	BankWatch.ReadMoney(now, true)
	BankWatch.queue, BankWatch.viewable, BankWatch.loaded, BankWatch.retried = {}, {}, {}, {}
	BankWatch.pendingEmpty = {}
	for tab = 1, numTabs() do
		local t = b.tabs[tab]
		if t and t.view then
			BankWatch.queue[#BankWatch.queue + 1] = tab
			BankWatch.viewable[#BankWatch.viewable + 1] = tab
		end
	end
	BankWatch.Next()
	BankWatch.Changed()
end

function BankWatch.Close()
	BankWatch.open = false
	BankWatch.queue, BankWatch.waiting, BankWatch.loaded = {}, nil, {}
	rechecking = {}
	token = token + 1
end

--- Reads a tab whose contents are here already. A read not believed (the last item taken out, or a link that has not
--- arrived) is made again a moment later: no further event need come, and the change waited for the next visit.
local function readLoaded(tab)
	local logged = BankWatch.ReadContents(tab)
	if logged == nil and not rechecking[tab] then
		local mine = {}
		rechecking[tab] = mine
		GK.After(BankWatch.RECHECK_SECONDS, function()
			if rechecking[tab] ~= mine then return end -- the bank closed since
			rechecking[tab] = nil
			if (BankWatch.ReadContents(tab) or 0) > 0 then BankWatch.Changed() end
		end)
	end
	if (logged or 0) > 0 then BankWatch.Changed() end
end

--- GUILDBANKBAGSLOTS_CHANGED: the tab asked for has answered, or an item moved in a tab already read.
function BankWatch.OnSlots()
	if not BankWatch.open then return end
	local tab = BankWatch.waiting
	if tab then
		BankWatch.waiting = nil
		BankWatch.loaded[tab] = true
		if BankWatch.ReadContents(tab) == nil then askAgain(tab) end
		BankWatch.Changed()
		BankWatch.Next()
		return
	end
	local a = api()
	local cur = a.GetCurrentGuildBankTab and a.GetCurrentGuildBankTab()
	if cur and BankWatch.loaded[cur] then readLoaded(cur) end
end

--- While the guild control window shows a rank: read its permissions every second until it closes.
function BankWatch.WatchControl()
	if watchingControl or not controlFrame() then return false end
	watchingControl = true
	local function tick()
		if not controlFrame() then watchingControl = false return end
		if (BankWatch.ReadRankPermissions() or 0) > 0 then BankWatch.Changed() end
		GK.After(1, tick)
	end
	tick()
	return true
end

-- ---------------------------------------------------------------------------
-- Views
-- ---------------------------------------------------------------------------

--- A tab's name as kept, or "Tab N".
function BankWatch.TabName(tab)
	local b = BankWatch.Bucket()
	local t = b and b.tabs[tab]
	if t and t.name and t.name ~= "" then return t.name end
	return format(L["RECORDS_TAB_N"], tab)
end

--- What a tab held at its last read: { l, n } most first, and when it was read (nil: never).
function BankWatch.Contents(tab, words)
	local b = BankWatch.Bucket()
	local c = b and b.contents[tab]
	if not c then return {}, nil end
	local list = {}
	for _, it in pairs(c.items or {}) do
		if Records().Matches(Records().ItemName(it.l), words) then list[#list + 1] = it end
	end
	table.sort(list, function(x, y)
		if x.n ~= y.n then return x.n > y.n end
		return Records().ItemName(x.l) < Records().ItemName(y.l)
	end)
	return list, c.at
end

--- Item changes, newest first; `tab` nil for all.
function BankWatch.Changes(tab, words)
	local b = BankWatch.Bucket()
	local list = {}
	if not b then return list end
	for _, c in ipairs(b.changes) do
		if (tab == nil or c.tab == tab) and Records().Matches(Records().ItemName(c.l), words) then
			list[#list + 1] = c
		end
	end
	return Records().NewestFirst(list)
end

function BankWatch.ChangeText(c)
	local key = (c.d or 0) > 0 and "RECORDS_CONTENT_UP" or "RECORDS_CONTENT_DOWN"
	return format(L[key], date("%Y-%m-%d %H:%M", c.at or 0), BankWatch.TabName(c.tab), c.l or "?",
		math.abs(c.d or 0), c.n or 0)
end

--- What changed on a tab or for a rank, in words; a rank's right to one tab ("view3") names the tab.
local FIELDS = { name = "RECORDS_FIELD_NAME", icon = "RECORDS_FIELD_ICON", view = "RECORDS_FIELD_VIEW",
	deposit = "RECORDS_FIELD_DEPOSIT", withdrawals = "RECORDS_FIELD_WITHDRAWALS", text = "RECORDS_FIELD_NOTE",
	gold = "RECORDS_FIELD_GOLD" }
local function fieldText(field)
	local word, tab = tostring(field or "?"):match("^(%a+)(%d*)$")
	local text = FIELDS[word] and L[FIELDS[word]] or tostring(field or "?")
	if tab and tab ~= "" then text = text .. " " .. format(L["BANK_TAB"], tonumber(tab)) end
	return text
end

local function show(v)
	if v == nil then return "-" end
	if v == true then return L["RECORDS_YES"] end
	if v == false then return L["RECORDS_NO"] end
	return tostring(v)
end

--- Tab and rank changes, newest first.
function BankWatch.History(words)
	local b = BankWatch.Bucket()
	local list = {}
	if not b then return list end
	for _, h in ipairs(b.history) do
		if Records().Matches(BankWatch.HistoryText(h), words) then list[#list + 1] = h end
	end
	return Records().NewestFirst(list)
end

function BankWatch.HistoryText(h)
	local when = date("%Y-%m-%d %H:%M", h.at or 0)
	if h.k == "rank" then
		return format(L["RECORDS_RANK_CHANGE"], when, h.rankName or tostring(h.rank), fieldText(h.what), show(h.from), show(h.to))
	elseif h.k == "newtab" then
		return format(L["RECORDS_TAB_NEW"], when, h.tab or 0, show(h.to))
	end
	return format(L["RECORDS_TAB_CHANGE"], when, BankWatch.TabName(h.tab), fieldText(h.k), show(h.from), show(h.to))
end

--- The bank's gold over time, newest first.
function BankWatch.Money()
	local b = BankWatch.Bucket()
	local list = {}
	if not b then return list end
	for i = #b.money, 1, -1 do list[#list + 1] = b.money[i] end
	return list
end

-- ---------------------------------------------------------------------------
-- Events
-- ---------------------------------------------------------------------------

function BankWatch.Changed()
	if GK.Bus and GK.Bus.Changed then GK.Bus.Changed() end
end

BankWatch.EVENTS = {
	"GUILDBANKBAGSLOTS_CHANGED", "GUILDBANK_UPDATE_MONEY",
	"GUILDBANK_UPDATE_WITHDRAWMONEY", "GUILDBANK_UPDATE_TABS", "GUILDBANK_UPDATE_TEXT", "GUILD_RANKS_UPDATE",
	"GUILD_ROSTER_UPDATE",
}

function BankWatch.HandleEvent(event, ...)
	if not BankWatch.db then return end
	if event == "GUILDBANKFRAME_OPENED" then
		BankWatch.Open()
	elseif event == "GUILDBANKFRAME_CLOSED" then
		BankWatch.Close()
	elseif event == "GUILDBANKBAGSLOTS_CHANGED" then
		BankWatch.OnSlots()
	elseif event == "GUILDBANK_UPDATE_MONEY" or event == "GUILDBANK_UPDATE_WITHDRAWMONEY" then
		if BankWatch.open and BankWatch.ReadMoney() then BankWatch.Changed() end
		BankWatch.WatchControl()
	elseif event == "GUILDBANK_UPDATE_TABS" then
		if BankWatch.open and #(BankWatch.viewable or {}) == 0 then
			-- the tabs were not known when the bank opened (its first opening of the session)
			BankWatch.Open()
		elseif BankWatch.open and BankWatch.ReadTabs() > 0 then
			BankWatch.Changed()
		end
		BankWatch.WatchControl()
	elseif event == "GUILDBANK_UPDATE_TEXT" then
		if BankWatch.ReadText(tonumber((...))) then BankWatch.Changed() end
	else
		BankWatch.WatchControl()
	end
end

local handlers, stopWaiting = {}, nil

function BankWatch:OnInit(db)
	Records().BindIfPresent("GetGuildBankMoney", { "GetGuildBankMoney" })
	Records().BindIfPresent("GetGuildBankWithdrawMoney", { "GetGuildBankWithdrawMoney" })
	Records().BindIfPresent("GetGuildBankTabInfo", { "GetGuildBankTabInfo" })
	Records().BindIfPresent("GetGuildBankItemInfo", { "GetGuildBankItemInfo" })
	Records().BindIfPresent("GetGuildBankItemLink", { "GetGuildBankItemLink" })
	Records().BindIfPresent("QueryGuildBankTab", { "QueryGuildBankTab" })
	Records().BindIfPresent("QueryGuildBankText", { "QueryGuildBankText" })
	Records().BindIfPresent("GetGuildBankText", { "GetGuildBankText" })
	Records().BindIfPresent("GetCurrentGuildBankTab", { "GetCurrentGuildBankTab" })
	Records().BindIfPresent("GetGuildBankTabPermissions", { "GetGuildBankTabPermissions" })
	Records().BindIfPresent("GetGuildBankWithdrawGoldLimit", { "GetGuildBankWithdrawGoldLimit" })
	BankWatch.API = BankWatch.API or GK.API
	db.bankWatch = BankWatch.InitDB(db.bankWatch)
end

function BankWatch:OnEnable()
	for _, event in ipairs(BankWatch.EVENTS) do
		local fn = function(...) BankWatch.HandleEvent(event, ...) end
		handlers[event] = fn
		GK.On(event, fn)
	end
	stopWaiting = GK.OnWindow("GuildBanker", function() BankWatch.HandleEvent("GUILDBANKFRAME_OPENED") end,
		function() BankWatch.HandleEvent("GUILDBANKFRAME_CLOSED") end)
end

function BankWatch:OnDisable()
	for event, fn in pairs(handlers) do GK.Off(event, fn) end
	handlers = {}
	if stopWaiting then stopWaiting() end
	BankWatch.Close()
end
