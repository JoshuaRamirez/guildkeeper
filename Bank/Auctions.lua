select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Bank/Auctions.lua" -- stamp
-- Auctions.lua
-- Layer: data. Buying what the guild bank is short of on the auction house (2026-12-23, GuildKeeper_Bank; capability
-- "bank"). Design: docs/design/2026-12-23-guildkeeper-bank.md.
--
-- IT NEVER BUYS ON ITS OWN. Auctions.Click is the only way to a purchase, its only caller is a Buy button's OnClick,
-- and one click makes at most one of the client's purchase calls (PlaceBid and StartCommoditiesPurchase take a real
-- click only: AuctionHouseDocumentation.lua, HasRestrictions). No event and no timer calls it.
--
--   a commodity  the first click asks the house for its price (StartCommoditiesPurchase buys nothing), the second,
--                "Confirm", buys at that price (ConfirmCommoditiesPurchase), refused when it is over the expected cost
--                by more than QUOTE_TOLERANCE.
--   an item      one click buys one auction at its buyout (PlaceBid).
--
-- Only listings at or under the item's price limit are planned, cheapest first, and never more than is short.
--
-- A PURCHASE IS RECORDED WHEN THE GOLD HAS LEFT, or the house says it is done, whichever comes first; a refused one is
-- not. One made in another window (the house's own, Auctionator, Auction Deals) for an item on a list is recorded as
-- "elsewhere", which does not count until its buyer says so (Bank/Stock.lua).
--
-- Forever's auction house is the modern one: Auction Deals' adapter (Forever/Addons/AuctionDeals/Adapters/
-- AuctionHouse.lua) found out how it answers, and the facts here are from there. That addon stands alone and is
-- installed without GuildKeeper, so neither can call the other's.

local _, GK = ...

local Auctions = GK.NewModule("Auctions", "bank")

Auctions.BOOK_SECONDS = 8      -- a search not answered within this long is given up
Auctions.QUOTE_SECONDS = 30    -- a price the house gave is good for this long
Auctions.PENDING_SECONDS = 20  -- a purchase not heard of within this long is given up (settle)
Auctions.ELSEWHERE_SECONDS = 5 -- a purchase in another window and the gold for it come within this long
Auctions.QUOTE_TOLERANCE = 0.02
Auctions.QUOTE_LOW = 0.1       -- a price this much under the listings is not believed: it may be another purchase's

Auctions.open = false
Auctions.queue, Auctions.books, Auctions.spent = {}, {}, {}

local API = GK.API
local function Clock() return API.GetTime() end
local function Changed() GK.Bus.Changed() end

local function sortByPrice()
	local e = _G.Enum and _G.Enum["AuctionHouseSortOrder"]
	return { { sortOrder = e and e.Price or 0, reverseSort = false } }
end

-- ---------------------------------------------------------------------------
-- Searches: one at a time, as the house allows
-- ---------------------------------------------------------------------------

local function giveUp()
	Auctions.current, Auctions.sentAt = nil, nil
end

--- Sends the next search when none is waiting for its answer and the house is ready.
function Auctions.Pump()
	if Auctions.current and Clock() - Auctions.sentAt > Auctions.BOOK_SECONDS then
		giveUp()
		Changed()
	end
	if not Auctions.open or Auctions.current or #Auctions.queue == 0 then return end
	if API.AuctionsReady and not API.AuctionsReady() then return end
	local id = table.remove(Auctions.queue, 1)
	Auctions.current, Auctions.sentAt = id, Clock()
	API.SendSearchQuery(API.MakeItemKey(id), sortByPrice(), true)
	-- no answer may ever come: looked at again once the wait is over
	GK.After(Auctions.BOOK_SECONDS + 1, Auctions.Pump)
end

--- Asks for the listings of these items (ids); one already waiting is not asked for twice. Returns false when the house
--- is closed or cannot be searched.
function Auctions.Search(ids)
	if not (Auctions.open and API.SendSearchQuery and API.MakeItemKey) then return false end
	local waiting = {}
	for _, id in ipairs(Auctions.queue) do waiting[id] = true end
	for _, id in ipairs(ids) do
		if not waiting[id] and id ~= Auctions.current then
			waiting[id] = true
			Auctions.queue[#Auctions.queue + 1] = id
		end
	end
	Auctions.Pump()
	Changed()
	return true
end

--- Whether an item's listings are being read, or wait to be.
function Auctions.IsReading(id)
	if Auctions.current == id then return true end
	for _, q in ipairs(Auctions.queue) do if q == id then return true end end
	return false
end

local function keep(id, commodity, listings)
	table.sort(listings, function(a, b)
		if a.unit ~= b.unit then return a.unit < b.unit end
		return (a.auction or 0) < (b.auction or 0)
	end)
	Auctions.books[id] = { at = Clock(), commodity = commodity, listings = listings }
	giveUp()
	Changed()
	Auctions.Pump()
end

--- COMMODITY_SEARCH_RESULTS_UPDATED(itemID). An answer to somebody else's search is left alone.
function Auctions.OnCommodity(id)
	if id ~= Auctions.current then return end
	local listings = {}
	for i = 1, API.GetNumCommoditySearchResults(id) or 0 do
		local r = API.GetCommoditySearchResultInfo(id, i)
		local n = r and (r.quantity or 0) - (r.numOwnerItems or 0) or 0
		if n > 0 and (r.unitPrice or 0) > 0 then listings[#listings + 1] = { unit = r.unitPrice, n = n } end
	end
	keep(id, true, listings)
end

--- ITEM_SEARCH_RESULTS_UPDATED(itemKey). Equal auctions of one seller are one row: `quantity` is how many there are and
--- the buyout is for ONE of them.
function Auctions.OnItems(itemKey)
	local id = type(itemKey) == "table" and itemKey.itemID or nil
	if id == nil or id ~= Auctions.current then return end
	local listings = {}
	for i = 1, API.GetNumItemSearchResults(itemKey) or 0 do
		local r = API.GetItemSearchResultInfo(itemKey, i)
		if r and (r.buyoutAmount or 0) > 0 and r.auctionID and not r.containsOwnerItem then
			listings[#listings + 1] = { unit = r.buyoutAmount, n = math.max(1, r.quantity or 1), auction = r.auctionID }
		end
	end
	keep(id, false, listings)
end

-- ---------------------------------------------------------------------------
-- What a click would buy
-- ---------------------------------------------------------------------------

--- What the next click on a row (Stock.Rows) buys: { n, cost, unit, commodity, auction, listing }, or nil and why:
--- "enough" (nothing is short), "unread" (its listings are not read), "none" (nothing listed) or "dear" (all of it is
--- over the price limit).
function Auctions.Plan(row)
	if row.need <= 0 then return nil, "enough" end
	local book = Auctions.books[row.id]
	if not book then return nil, "unread" end
	local first = book.listings[1]
	if not first then return nil, "none" end
	if row.max and first.unit > row.max then return nil, "dear" end
	if not book.commodity then
		return { n = 1, cost = first.unit, unit = first.unit, auction = first.auction, listing = first }
	end
	local n, cost = 0, 0
	for _, l in ipairs(book.listings) do
		if n >= row.need or (row.max and l.unit > row.max) then break end
		local take = math.min(l.n, row.need - n)
		n, cost = n + take, cost + take * l.unit
	end
	return { n = n, cost = cost, unit = first.unit, commodity = true }
end

--- "quote" while the house works out a price, "confirm" when the next click buys, "buying" until the gold has left.
function Auctions.State(id)
	local q, p = Auctions.quote, Auctions.pending
	if p and p.id == id and Clock() - p.at <= Auctions.PENDING_SECONDS then return "buying" end
	if q and q.id == id and Clock() - q.at <= Auctions.QUOTE_SECONDS then return q.total and "confirm" or "quote", q.total end
	return nil
end

-- ---------------------------------------------------------------------------
-- The click
-- ---------------------------------------------------------------------------

local function dropQuote()
	if not Auctions.quote then return end
	Auctions.quote = nil
	if API.CancelCommoditiesPurchase then API.CancelCommoditiesPurchase() end
end

--- A purchase the house never answered. Money that left meanwhile in another amount may have been its price together with
--- something else: it is listed then, not counted, for him to judge.
local function settle(p)
	if Auctions.pending ~= p then return end
	Auctions.pending = nil
	if p.odd then GK.Stock.AddPurchase({ item = p.id, link = p.link, n = p.n, cost = p.cost, auto = "elsewhere" }) end
	Auctions.Search({ p.id })
	Changed()
end

local function wait(p)
	Auctions.pending = p
	GK.After(Auctions.PENDING_SECONDS, function() settle(p) end)
end

local function confirm(q)
	Auctions.quote = nil
	if q.total > math.floor(q.cost * (1 + Auctions.QUOTE_TOLERANCE)) or (q.max and q.total > q.max * q.n)
		or q.total < q.cost * (1 - Auctions.QUOTE_LOW) then
		if API.CancelCommoditiesPurchase then API.CancelCommoditiesPurchase() end
		Auctions.Search({ q.id })
		return "moved"
	end
	if API.GetMoney() < q.total then
		if API.CancelCommoditiesPurchase then API.CancelCommoditiesPurchase() end
		return "poor"
	end
	wait({ id = q.id, link = q.link, n = q.n, cost = q.total, at = Clock() })
	API.ConfirmCommoditiesPurchase(q.id, q.n)
	return "buying"
end

--- One click on a row's Buy button. Returns what came of it: "closed", "busy", "reading", "enough", "none", "dear",
--- "poor", "unknown" (a tab of the bank was never read), "quote" (asked for a price), "moved" (the price is another now:
--- nothing bought) or "buying".
function Auctions.Click(row)
	if not Auctions.open then return "closed" end
	if GK.Stock.Unknown() > 0 then return "unknown" end
	local now = Clock()
	local q = Auctions.quote
	if Auctions.pending then return "busy" end
	if q and now - q.at > Auctions.QUOTE_SECONDS then dropQuote() q = nil end
	if q and q.id == row.id then
		if not q.total then return "quote" end
		return confirm(q)
	end
	dropQuote()
	local plan, why = Auctions.Plan(row)
	if not plan then
		if why == "unread" then
			Auctions.Search({ row.id })
			return "reading"
		end
		return why
	end
	if API.GetMoney() < plan.cost then return "poor" end
	if plan.commodity then
		Auctions.quote = { id = row.id, link = row.link, n = plan.n, cost = plan.cost, max = row.max, at = now }
		API.StartCommoditiesPurchase(row.id, plan.n)
		return "quote"
	end
	wait({ id = row.id, link = row.link, n = 1, cost = plan.cost, at = now, listing = plan.listing, auction = plan.auction })
	API.PlaceBid(plan.auction, plan.cost)
	return "buying"
end

-- ---------------------------------------------------------------------------
-- What came of it
-- ---------------------------------------------------------------------------

local function commit(p)
	Auctions.pending = nil
	Auctions.last = { id = p.id, cost = p.cost, at = Clock() }
	local book = Auctions.books[p.id]
	if p.listing and book then
		-- the auction is gone: the next click takes the next one, without waiting for a new search
		p.listing.n = p.listing.n - 1
		if p.listing.n <= 0 then
			for i, l in ipairs(book.listings) do if l == p.listing then table.remove(book.listings, i) break end end
		end
	else
		Auctions.books[p.id] = nil
	end
	GK.Stock.AddPurchase({ item = p.id, link = p.link, n = p.n, cost = p.cost })
	Auctions.Search({ p.id })
end

--- COMMODITY_PURCHASE_SUCCEEDED.
function Auctions.OnDone()
	local p = Auctions.pending
	if p and not p.auction then commit(p) end
end

--- AUCTION_HOUSE_PURCHASE_COMPLETED(auctionID): only the auction bid on is ours.
function Auctions.OnAuctionDone(auction)
	local p = Auctions.pending
	if p and p.auction and p.auction == auction then commit(p) end
end

--- The house refused it.
function Auctions.OnFailed()
	local p = Auctions.pending
	Auctions.pending = nil
	if p then Auctions.Search({ p.id }) end
	Changed()
end

--- PLAYER_MONEY: the pending purchase's gold has left.
function Auctions.OnMoney()
	local money = API.GetMoney()
	local spent = (Auctions.lastMoney or money) - money
	Auctions.lastMoney = money
	if spent <= 0 then return end
	local p = Auctions.pending
	if p and spent == p.cost then return commit(p) end
	if p then p.odd = true end
	if Auctions.open and not (Auctions.last and Auctions.last.cost == spent
		and Clock() - Auctions.last.at <= Auctions.ELSEWHERE_SECONDS) then -- not the gold of the one just recorded
		Auctions.spent[#Auctions.spent + 1] = { cost = spent, at = Clock() }
	end
end

--- COMMODITY_PURCHASED(itemID, quantity), ITEM_PURCHASED(itemID): something was bought, here or in another window.
function Auctions.OnBought(id, n)
	local p, last = Auctions.pending, Auctions.last
	if p and p.id == id then return commit(p) end
	if last and last.id == id and Clock() - last.at <= Auctions.PENDING_SECONDS then
		Auctions.last = nil -- this is the purchase just recorded; the next one is another
		return
	end
	if not GK.Stock.IsListed(id) then return end
	-- the gold may leave a moment before this event or a moment after it
	GK.After(1, function()
		local s = table.remove(Auctions.spent, 1) -- the oldest: purchases and their gold come in the same order
		while s and Clock() - s.at > Auctions.ELSEWHERE_SECONDS do s = table.remove(Auctions.spent, 1) end
		if not s then return end
		local _, link
		if API.GetItemInfo then _, link = API.GetItemInfo(id) end
		GK.Stock.AddPurchase({ item = id, link = link, n = n or 1, cost = s.cost, auto = "elsewhere" })
	end)
end

--- COMMODITY_PRICE_UPDATED(unit, total). It does not say for which item: one asked for by another window comes here too,
--- and `confirm` refuses a price that is not about what the listings say.
function Auctions.OnQuote(_, total)
	if Auctions.quote then
		Auctions.quote.total = total
		Changed()
	end
end

function Auctions.OnNoQuote()
	Auctions.quote = nil
	Changed()
end

function Auctions.OnOpen()
	Auctions.open = true
	Auctions.lastMoney = API.GetMoney()
	GK.Stock.NoteMe()
	Changed()
end

function Auctions.OnClose()
	dropQuote()
	Auctions.open = false
	-- a purchase whose gold is still on its way out is kept: OnMoney records it
	Auctions.queue, Auctions.books, Auctions.spent = {}, {}, {}
	giveUp()
	Changed()
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

local CALLS = {
	AuctionsReady = "IsThrottledMessageSystemReady", MakeItemKey = "MakeItemKey", SendSearchQuery = "SendSearchQuery",
	GetNumCommoditySearchResults = "GetNumCommoditySearchResults",
	GetCommoditySearchResultInfo = "GetCommoditySearchResultInfo",
	GetNumItemSearchResults = "GetNumItemSearchResults", GetItemSearchResultInfo = "GetItemSearchResultInfo",
	PlaceBid = "PlaceBid", StartCommoditiesPurchase = "StartCommoditiesPurchase",
	ConfirmCommoditiesPurchase = "ConfirmCommoditiesPurchase", CancelCommoditiesPurchase = "CancelCommoditiesPurchase",
}

Auctions.EVENTS = {
	COMMODITY_SEARCH_RESULTS_UPDATED = "OnCommodity", ITEM_SEARCH_RESULTS_UPDATED = "OnItems",
	AUCTION_HOUSE_THROTTLED_SYSTEM_READY = "Pump",
	COMMODITY_PRICE_UPDATED = "OnQuote", COMMODITY_PRICE_UNAVAILABLE = "OnNoQuote",
	COMMODITY_PURCHASE_SUCCEEDED = "OnDone", AUCTION_HOUSE_PURCHASE_COMPLETED = "OnAuctionDone",
	COMMODITY_PURCHASE_FAILED = "OnFailed", AUCTION_HOUSE_SHOW_ERROR = "OnFailed",
	COMMODITY_PURCHASED = "OnBought", ITEM_PURCHASED = "OnBought", PLAYER_MONEY = "OnMoney",
}

local handlers, stopWaiting = {}, nil

function Auctions:OnInit()
	for name, call in pairs(CALLS) do GK.Records.BindIfPresent(name, { "C_AuctionHouse." .. call }) end
end

function Auctions:OnEnable()
	for event, name in pairs(Auctions.EVENTS) do
		local fn = function(...) Auctions[name](...) end
		handlers[event] = fn
		GK.OnIfPresent(event, fn)
	end
	stopWaiting = GK.OnWindow("Auctioneer", Auctions.OnOpen, Auctions.OnClose)
end

function Auctions:OnDisable()
	for event, fn in pairs(handlers) do GK.Off(event, fn) end
	handlers = {}
	if stopWaiting then stopWaiting() end
	stopWaiting = nil
	Auctions.OnClose()
	Auctions.pending = nil
end
