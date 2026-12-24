select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Bank/Stock.lua" -- stamp
-- Stock.lua
-- Layer: data. What the guild bank should hold, what is short, what was bought for it and what the bank owes for that
-- (2026-12-23, GuildKeeper_Bank; capability "bank").
--
-- The guild lead, 2026-12-23: "i want an addon for managing the guild bank stocks. i can put lists of stuff in the
-- addon. then it helps me buy them on ah. it keeps track of how much stuff is so i can get gold replenished from guild
-- bank." Design: docs/design/2026-12-23-guildkeeper-bank.md.
--
-- IT READS NOTHING FROM THE GUILD BANK ITSELF. What the bank holds is Tracking/BankWatch.lua's, and who put in or took
-- out what is Tracking/GoldLedger.lua's. This file keeps only what neither knows:
--
--   lists      { name, items = { { id, link, name, want, max } } }: `want` is how many the bank should hold, `max` the
--              most one may cost in copper (nil: no limit).
--   purchases  { id, item, link, n, cost, at, by, left, auto, user }: `left` is how many are not in the bank yet.
--   paybacks   { id, amount, at, by }: gold taken out of the guild bank against the purchases.
--   base       { spent, repaid }: what the records dropped by the caps added up to, so the balance never moves when
--              an old record goes.
--
-- SHORT = want - what the bank holds - what is on its way. A purchase is on its way until the bank's own log shows its
-- buyer putting that item in (the "bankline" topic): without it, a second visit to the auction house before the bank
-- would buy everything twice.
--
-- TWO LISTS MAY WANT THE SAME ITEM. The stock is dealt to the lists in their order, so 20 for the raid and 10 for the
-- levellers is 30, and no item is counted for both.
--
-- OWED = what counted purchases cost - what was taken back. Below nothing it is gold held in advance.
-- A purchase made outside this addon's Buy button (`auto` = "elsewhere") is listed and not counted until its buyer
-- says so: it may have been for themselves.

local _, GK = ...
local L = GK.L

local Stock = GK.NewModule("Stock", "bank")

Stock.PURCHASES_MAX = 600
Stock.PAYBACKS_MAX = 300
Stock.WITHDRAWALS_MAX = 100
Stock.LISTS_MAX = 30
Stock.ITEMS_MAX = 200
Stock.WANT_MAX = 100000
--- A bank log line says "so many hours ago": the same moment may read up to this much apart.
Stock.LOG_SLACK = 3720

local function Records() return GK.Records end
local function Now() return GK.Now() end
local function Money(c) return GK.GoldLedger.FormatMoney(c) end

local function fill(b)
	for _, k in ipairs({ "lists", "purchases", "paybacks", "withdrawals", "base", "mine" }) do
		if type(b[k]) ~= "table" then b[k] = {} end
	end
	b.base.spent, b.base.repaid = tonumber(b.base.spent) or 0, tonumber(b.base.repaid) or 0
	b.nextId = tonumber(b.nextId) or 1
	for i = #b.lists, 1, -1 do
		local list = b.lists[i]
		if type(list) ~= "table" then
			table.remove(b.lists, i)
		elseif type(list.items) ~= "table" then
			list.items = {}
		end
	end
end

function Stock.InitDB(root)
	if type(root) ~= "table" then root = {} end
	if type(root.guilds) ~= "table" then root.guilds = {} end
	Stock.db = root
	return root
end

--- This guild's table, or nil when not in a guild.
function Stock.Bucket()
	if not Stock.db then return nil end
	return Records().Bucket(Stock.db, nil, fill)
end

function Stock.Changed() GK.Bus.Changed() end

local function takeId(b)
	local id = b.nextId
	b.nextId = id + 1
	return id
end

local function nameKey(name)
	local short = Records().ShortName(name)
	return short and GK.Text.Lower(short) or nil
end

local function Me() return (GK.API.UnitName("player")) end

--- Whether a name in the bank's log is one of this account's own characters in this guild.
local function IsMine(b, who)
	local k = nameKey(who)
	return k ~= nil and b.mine[k] == true
end

--- An item link's id as a number, or nil.
function Stock.IdOf(link)
	return type(link) == "string" and tonumber(link:match("item:(%d+)")) or nil
end

-- ---------------------------------------------------------------------------
-- Lists
-- ---------------------------------------------------------------------------

function Stock.Lists()
	local b = Stock.Bucket()
	return b and b.lists or {}
end

local function cleanName(name)
	name = tostring(name or ""):gsub("[%c|]", " "):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
	return name ~= "" and name or nil
end

--- A new, empty list. Returns its place, or nil (no guild, no name, or too many lists).
function Stock.NewList(name)
	local b = Stock.Bucket()
	name = cleanName(name)
	if not (b and name) or #b.lists >= Stock.LISTS_MAX then return nil end
	b.lists[#b.lists + 1] = { name = name, items = {} }
	Stock.Changed()
	return #b.lists
end

function Stock.RenameList(index, name)
	local list = Stock.Lists()[index]
	name = cleanName(name)
	if not (list and name) then return false end
	list.name = name
	Stock.Changed()
	return true
end

function Stock.DeleteList(index)
	if not Stock.Lists()[index] then return false end
	table.remove(Stock.Lists(), index)
	Stock.Changed()
	return true
end

--- Puts an item on a list, or changes the one that is there. `max` nil: no price limit.
function Stock.SetItem(index, item)
	local list = Stock.Lists()[index]
	local want = math.floor(tonumber(item.want) or 0)
	if not (list and item.id) or want < 1 then return false end
	want = math.min(want, Stock.WANT_MAX)
	for _, it in ipairs(list.items) do
		if it.id == item.id then
			it.want, it.max = want, item.max
			it.link, it.name = item.link or it.link, item.name or it.name
			return true
		end
	end
	if #list.items >= Stock.ITEMS_MAX then return false end
	list.items[#list.items + 1] = { id = item.id, link = item.link, name = item.name, want = want, max = item.max }
	return true
end

function Stock.RemoveItem(index, id)
	local list = Stock.Lists()[index]
	for i, it in ipairs(list and list.items or {}) do
		if it.id == id then
			table.remove(list.items, i)
			Stock.Changed()
			return true
		end
	end
	return false
end

--- Whether any list has the item.
function Stock.IsListed(id)
	for _, list in ipairs(Stock.Lists()) do
		for _, it in ipairs(list.items) do if it.id == id then return true end end
	end
	return false
end

--- An item by its name: one the bank has held (whether or not the client has it loaded), else one the client knows.
local function ByName(name)
	local wanted = GK.Text.Lower(name)
	local bank = GK.BankWatch.Bucket()
	for _, c in pairs(bank and bank.contents or {}) do
		for _, it in pairs(c.items or {}) do
			if GK.Text.Lower(Records().ItemName(it.l)) == wanted then return Stock.IdOf(it.l), it.l end
		end
	end
	local info = GK.API.GetItemInfo
	if not info then return nil end
	local _, link = info(name)
	return Stock.IdOf(link), link
end

--- One line of the Add box: how many, the item (a link, "item:123" or a name) and "@ price", in that order; "x20" after
--- the item also says how many. Returns { id, link, name, want, max }, or nil and why ("empty", "price", "item").
function Stock.ParseLine(line)
	line = tostring(line or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if line == "" then return nil, "empty" end
	-- the link goes first: its text holds digits and may hold an "@" or an "x"
	local link = line:match("|c.-|Hitem:.-|h%[.-%]|h|r") or line:match("|Hitem:.-|h%[.-%]|h")
	if link then
		local from, to = line:find(link, 1, true)
		line = line:sub(1, from - 1) .. " \1 " .. line:sub(to + 1)
	end
	local max
	local before, price = line:match("^(.-)%s*@%s*(.-)$")
	if before then
		max = GK.GoldLedger.ParseMoney(price)
		if not max then return nil, "price" end
		line = before
	end
	local want
	local n, rest = line:match("^(%d+)%s*[xX]?%s+(.+)$")
	if n then want, line = tonumber(n), rest end
	if not want then
		rest, n = line:match("^(.-)%s+[xX]%s*(%d+)$")
		if n then want, line = tonumber(n), rest end
	end
	line = line:gsub("^%s+", ""):gsub("%s+$", "")
	local id
	if link then
		id = Stock.IdOf(link)
	else
		id = tonumber(line:match("^item:(%d+)"))
		if not id and line ~= "" then id, link = ByName(line) end
	end
	if not id then return nil, "item" end
	want = want or 1
	if want < 1 then return nil, "item" end
	local name = link and Records().ItemName(link) or nil
	if not name and GK.API.GetItemInfo then
		name, link = GK.API.GetItemInfo(id)
	end
	return { id = id, link = link, name = name, want = want, max = max }
end

--- Puts every line of the Add box on a list. Returns how many went on and the lines that did not, as they were typed.
function Stock.AddText(index, text)
	local added, left = 0, {}
	for line in (tostring(text or "") .. "\n"):gmatch("(.-)\r?\n") do
		local item, why = Stock.ParseLine(line)
		if item and Stock.SetItem(index, item) then
			added = added + 1
		elseif why ~= "empty" then
			left[#left + 1] = line
		end
	end
	if added > 0 then Stock.Changed() end
	return added, left
end

--- An item as a line of the Add box, so a list can be edited or copied as text.
function Stock.LineOf(it)
	local text = it.want .. " " .. (it.link or ("item:" .. it.id))
	if it.max then text = text .. " @ " .. Money(it.max) end
	return text
end

--- What the bank holds now as lines of the Add box, by name: a list to start from.
function Stock.BankAsText()
	local held, out = {}, {}
	local bank = GK.BankWatch.Bucket()
	for _, c in pairs(bank and bank.contents or {}) do
		for _, it in pairs(c.items or {}) do
			local id = Stock.IdOf(it.l)
			if id then
				held[id] = held[id] or { id = id, link = it.l, want = 0 }
				held[id].want = held[id].want + (it.n or 0)
			end
		end
	end
	for _, it in pairs(held) do out[#out + 1] = it end
	table.sort(out, function(x, y)
		local a, b = Records().ItemName(x.link), Records().ItemName(y.link)
		if a ~= b then return a < b end
		return x.id < y.id
	end)
	for i, it in ipairs(out) do out[i] = Stock.LineOf(it) end
	return table.concat(out, "\n")
end

-- ---------------------------------------------------------------------------
-- What is short
-- ---------------------------------------------------------------------------

--- How many of each item every tab together held at its last read: { [item id] = n }, and the oldest of those reads
--- (nil when the bank was never read).
function Stock.Held()
	local held, oldest = {}, nil
	local bank = GK.BankWatch.Bucket()
	for _, c in pairs(bank and bank.contents or {}) do
		if c.at and (oldest == nil or c.at < oldest) then oldest = c.at end
		for _, it in pairs(c.items or {}) do
			local id = Stock.IdOf(it.l)
			if id then held[id] = (held[id] or 0) + (it.n or 0) end
		end
	end
	return held, oldest
end

--- What is not known of the bank: how many tabs he can see that were never read (one, when the bank was never opened),
--- and how many his rank cannot see. While a tab is unread nothing is offered for sale: it may hold what looks short.
function Stock.Unknown()
	local bank = GK.BankWatch.Bucket()
	if not bank then return 0, 0 end
	local unread, hidden = 0, 0
	for tab, t in pairs(bank.tabs) do
		if t.view == false then
			hidden = hidden + 1
		elseif t.view and not bank.contents[tab] then
			unread = unread + 1
		end
	end
	if not bank.tabsSeen and next(bank.contents) == nil then unread = math.max(unread, 1) end
	return unread, hidden
end

function Stock.IsCounted(p)
	if p.user then return p.user == "counted" end
	return p.auto == nil
end

--- How many of each item were bought for the bank and are not in it yet.
function Stock.Coming()
	local coming = {}
	local b = Stock.Bucket()
	for _, p in ipairs(b and b.purchases or {}) do
		if Stock.IsCounted(p) and (p.left or 0) > 0 then coming[p.item] = (coming[p.item] or 0) + p.left end
	end
	return coming
end

--- The rows of one list, or with `index` nil of every list together (an item once, its wants added up, the lowest of
--- its price limits): { id, link, name, want, held, coming, need, max }, in the lists' order.
function Stock.Rows(index)
	local held, coming = Stock.Held(), Stock.Coming()
	local spare, rows, byId = {}, {}, {}
	for i, list in ipairs(Stock.Lists()) do
		for _, it in ipairs(list.items) do
			local have = spare[it.id] or (held[it.id] or 0) + (coming[it.id] or 0)
			local got = math.min(have, it.want)
			spare[it.id] = have - got
			if index == nil or index == i then
				local r = byId[it.id]
				if not r then
					r = { id = it.id, link = it.link, name = it.name, want = 0, need = 0, held = held[it.id] or 0,
						coming = coming[it.id] or 0 }
					byId[it.id] = r
					rows[#rows + 1] = r
				end
				r.want, r.need = r.want + it.want, r.need + it.want - got
				if it.max then r.max = math.min(r.max or it.max, it.max) end
			end
		end
	end
	return rows
end

-- ---------------------------------------------------------------------------
-- Purchases, and the gold for them
-- ---------------------------------------------------------------------------

--- Drops the oldest record of a full list into `base`, so what is owed stays the same. A purchase that is still on its
--- way goes last.
local function capped(b, listKey, max, baseKey, amountOf)
	local list = b[listKey]
	while #list > max do
		local drop = 1
		for i, r in ipairs(list) do
			if (r.left or 0) == 0 then drop = i break end
		end
		b.base[baseKey] = b.base[baseKey] + amountOf(list[drop])
		table.remove(list, drop)
	end
end

local function costOf(p) return Stock.IsCounted(p) and (p.cost or 0) or 0 end
local function amountOf(p) return p.amount or 0 end

--- Records a purchase: { item, link, n, cost, auto }. Returns it, or nil when not in a guild.
function Stock.AddPurchase(p)
	local b = Stock.Bucket()
	if not (b and p.item and (p.n or 0) > 0) then return nil end
	local r = { id = takeId(b), item = p.item, link = p.link, n = p.n, left = p.n, cost = math.floor(p.cost or 0),
		at = p.at or Now(), by = Me(), auto = p.auto }
	b.purchases[#b.purchases + 1] = r
	capped(b, "purchases", Stock.PURCHASES_MAX, "spent", costOf)
	Stock.Changed()
	return r
end

--- Counts a purchase for the bank, or stops counting it.
function Stock.ToggleCounted(id)
	local b = Stock.Bucket()
	for _, p in ipairs(b and b.purchases or {}) do
		if p.id == id then
			p.user = Stock.IsCounted(p) and "excluded" or "counted"
			Stock.Changed()
			return true
		end
	end
	return false
end

--- Says that a purchase is in the bank: somebody else put it in, or the log line was gone before it was read. What it
--- cost is still owed.
function Stock.MarkArrived(id)
	local b = Stock.Bucket()
	for _, p in ipairs(b and b.purchases or {}) do
		if p.id == id and (p.left or 0) > 0 then
			p.left = 0
			Stock.Changed()
			return true
		end
	end
	return false
end

--- What the guild bank owes for the purchases, in copper; below nothing, what was taken in advance.
function Stock.Owed()
	local b = Stock.Bucket()
	if not b then return 0 end
	local owed = b.base.spent - b.base.repaid
	for _, p in ipairs(b.purchases) do owed = owed + costOf(p) end
	for _, p in ipairs(b.paybacks) do owed = owed - amountOf(p) end
	return owed
end

function Stock.AddPayback(amount, at)
	local b = Stock.Bucket()
	if not b or (amount or 0) <= 0 then return nil end
	local r = { id = takeId(b), amount = amount, at = at or Now(), by = Me() }
	b.paybacks[#b.paybacks + 1] = r
	capped(b, "paybacks", Stock.PAYBACKS_MAX, "repaid", amountOf)
	Stock.Changed()
	return r
end

function Stock.RemovePayback(id)
	local b = Stock.Bucket()
	if not b then return false end
	for i, p in ipairs(b.paybacks) do
		if p.id == id then
			table.remove(b.paybacks, i)
			Stock.Changed()
			return true
		end
	end
	return false
end

--- This account's gold withdrawals from this guild's bank that no payback stands for, newest first: gold taken out by
--- hand, which its taker can count as a payback. Each payback stands for one line of its amount and time. They are kept
--- here from the log (OnBankLine), because the ledger's own log does not say which guild a line is from.
function Stock.OpenWithdrawals()
	local b = Stock.Bucket()
	local out, used = {}, {}
	if not b then return out end
	local first = b.purchases[1] and b.purchases[1].at
	if not first then return out end
	for _, d in ipairs(b.withdrawals) do
		if d.at + Stock.LOG_SLACK >= first then
			local taken = false
			for _, p in ipairs(b.paybacks) do
				if not used[p] and p.amount == d.amount and math.abs(p.at - d.at) <= Stock.LOG_SLACK then
					used[p], taken = true, true
					break
				end
			end
			if not taken then out[#out + 1] = d end
		end
	end
	return Records().NewestFirst(out)
end

--- A line of the bank's log seen for the first time (Tracking/GoldLedger.lua, topic "bankline"): an item put in by one
--- of this account's characters is taken off what is on its way, oldest purchase first; those counted for the bank come
--- before those that are not, which are followed too, so that one counted later is not on its way for ever. Gold one of
--- them took out is kept, and settles a Take whose gold was not recognised when it came.
function Stock.OnBankLine(d)
	local b = Stock.Bucket()
	if not (b and IsMine(b, d.who)) then return end
	local at = d.at or Now()
	if d.kind == "gold" then
		if d.type ~= "withdraw" or (d.amount or 0) <= 0 then return end
		Records().Push(b.withdrawals, { at = at, amount = d.amount }, Stock.WITHDRAWALS_MAX)
		local t = b.taking
		if t and t.amount == d.amount and at + Stock.LOG_SLACK >= t.at then Stock.Took(t) end
		return
	end
	if (d.type or "deposit") ~= "deposit" then return end
	local id, n = Stock.IdOf(d.item), d.count or 1
	for _, counted in ipairs({ true, false }) do
		for _, p in ipairs(b.purchases) do
			if n <= 0 then return end
			-- a line from before the purchase is not about it
			if p.item == id and (p.left or 0) > 0 and Stock.IsCounted(p) == counted and at + Stock.LOG_SLACK >= p.at then
				local used = math.min(n, p.left)
				p.left, n = p.left - used, n - used
			end
		end
	end
end

-- ---------------------------------------------------------------------------
-- Taking the gold back: one click, one withdrawal
-- ---------------------------------------------------------------------------

-- THE SAME GOLD IS NEVER TAKEN TWICE (the review of 2026-12-23). A Take is kept in the saved data until its gold is
-- seen: on him, by the exact amount, or in the bank's log, when it came together with other money or after the window
-- had closed. Until then, and for a moment after the bank is opened again (its log is read then), nothing more is taken.
Stock.TAKE_SECONDS = 20
Stock.ARRIVE_SECONDS = 60
Stock.LOG_SECONDS = 5

--- Whether a withdrawal may still be on its way.
function Stock.IsTaking()
	local b = Stock.Bucket()
	local t = b and b.taking
	if not t then return false end
	local now = Now()
	return now - t.at < Stock.TAKE_SECONDS or now - (Stock.openedAt or 0) < Stock.LOG_SECONDS
end

--- The withdrawal `t` is known to have happened.
function Stock.Took(t)
	Stock.Bucket().taking = nil
	Stock.AddPayback(t.amount, t.at)
	GK.Print(L["STOCK_TOOK"], Money(t.amount), Money(math.max(0, Stock.Owed())))
end

--- What one click would take now: what is owed, within the bank's gold and what this rank may still take today.
--- Returns the amount, or 0 and why: "closed", "busy", "even", "limit" or "empty".
function Stock.TakeAmount()
	local a = GK.API
	if not (GK.BankWatch.open and a.WithdrawGuildBankMoney and a.GetGuildBankMoney) then return 0, "closed" end
	if Stock.IsTaking() then return 0, "busy" end
	local owed = Stock.Owed()
	if owed <= 0 then return 0, "even" end
	-- a rank may be allowed gold for repairs only; the client's own window asks this too
	if a.CanWithdrawGuildBankMoney and not a.CanWithdrawGuildBankMoney() then return 0, "limit" end
	local amount = math.min(owed, a.GetGuildBankMoney() or 0)
	if amount <= 0 then return 0, "empty" end
	-- below nothing is "no limit" (the guild master), as the client's own window reads it
	local limit = a.GetGuildBankWithdrawMoney and a.GetGuildBankWithdrawMoney()
	if type(limit) == "number" and limit >= 0 then amount = math.min(amount, limit) end
	if amount <= 0 then return 0, "limit" end
	return amount
end

--- The Take button. Called from a click only. It is recorded when the gold is seen (OnMoney, OnBankLine).
function Stock.Take()
	local amount, why = Stock.TakeAmount()
	if amount <= 0 then return false, why end
	Stock.Bucket().taking = { amount = amount, at = Now() }
	GK.API.WithdrawGuildBankMoney(amount)
	GK.After(Stock.TAKE_SECONDS, Stock.Changed)
	return true, amount
end

--- PLAYER_MONEY: the gold asked for has arrived.
function Stock.OnMoney()
	local money = GK.API.GetMoney()
	local delta = money - (Stock.lastMoney or money)
	Stock.lastMoney = money
	if delta <= 0 then return end
	local b = Stock.Bucket()
	local t = b and b.taking
	if t and delta == t.amount and Now() - t.at <= Stock.ARRIVE_SECONDS then Stock.Took(t) end
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Stock:OnInit(db)
	Records().BindIfPresent("WithdrawGuildBankMoney", { "WithdrawGuildBankMoney" })
	Records().BindIfPresent("CanWithdrawGuildBankMoney", { "CanWithdrawGuildBankMoney" })
	Records().BindIfPresent("GetItemInfo", { "C_Item.GetItemInfo", "GetItemInfo" })
	db.bankStock = Stock.InitDB(db.bankStock)
end

--- Remembers this character as one of the account's own in this guild. The guild is not known for a few seconds after
--- login, so it is asked again when the bank or the auction house opens.
function Stock.NoteMe()
	local b = Stock.Bucket()
	if not b then return end
	local k = nameKey(Me())
	if k then b.mine[k] = true end
end

--- The bank opens: his gold before any withdrawal, so the one asked for is known by its amount when it arrives.
function Stock.OnBankOpen()
	Stock.lastMoney = GK.API.GetMoney()
	Stock.openedAt = Now()
	Stock.NoteMe()
	local b = Stock.Bucket()
	if b and b.taking then GK.After(Stock.LOG_SECONDS, Stock.Changed) end
end

function Stock:OnEnable()
	Stock.onLine = GK.Bus.Subscribe("bankline", Stock.OnBankLine)
	GK.On("PLAYER_MONEY", Stock.OnMoney)
	Stock.stopBank = GK.OnWindow("GuildBanker", Stock.OnBankOpen)
	Stock.NoteMe()
end

function Stock:OnDisable()
	GK.Bus.Unsubscribe("bankline", Stock.onLine)
	GK.Off("PLAYER_MONEY", Stock.OnMoney)
	if Stock.stopBank then Stock.stopBank() end
	Stock.stopBank = nil
end
