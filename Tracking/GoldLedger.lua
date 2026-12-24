select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Tracking/GoldLedger.lua" -- stamp
-- GoldLedger.lua
-- Layer: tracking. The gold given for the guild bank's first tab: who, how
-- much, when, from mail and trades (2.5.14; GoldLedger 0.1.0 until then).
--
-- The guild lead, 2026-11-20: "see about combining a bunch of the little
-- utility addons for managing the guild into guild keeper". This was the
-- GoldLedger addon (Forever/Addons/GoldLedger, now a stub that carries its old
-- saved data across); its logic is here unchanged, its texts are in the five
-- locales, and its data is GuildKeeperDB.goldLedger.
--
-- Money is kept in copper, as the client gives it (GetMoney, GetInboxHeaderInfo).
--
-- MAIL. Every route that takes a mail's money goes through one of two globals
-- in the Forever client's Blizzard_MailFrame/MailFrame.lua: TakeInboxMoney
-- (the money button in an open letter and "Open All") and AutoLootMailItem
-- (shift-click on a letter). Both are hooked with hooksecurefunc, which runs
-- after the call. At that moment the server has not answered yet, so the mail
-- is only PENDING; it is recorded when PLAYER_MONEY shows the gold arrive. A
-- mail whose money is taken twice before the server answers, or seen again
-- afterwards, is recognised by sender, subject, amount and expiry time and
-- counted once.
--
-- TRADE. Forever's TradeFrame names the other player as unit "NPC". The amount
-- they put up (GetTargetTradeMoney) is read while the window is open, because it
-- is gone after. A trade counts only when PLAYER_MONEY moves by exactly what that
-- trade would move it by (their gold minus yours); a cancelled trade moves
-- nothing, so it records nothing.
--
-- LETTERS (2.10.0). Every letter in the mailbox, gold or not, is recorded
-- with its sender and subject when the mailbox shows it, and since 2026-12-08
-- a player's letter's words once it has been read. See "Letters" below.
--
-- BANK DEPOSITS (2.11.0). Every deposit the guild bank's own logs show, gold
-- and items, with who and roughly when, read while the guild bank is open.
-- See "Bank deposits" below. Since 2026-12-06 every other line of those logs
-- too (withdrawals, moves, repairs, tab purchases), and who gave and took what.
--
-- Guides/AddonDevelopment.md §1n and Guides/GuildBank.md have the sources.

-- Capability "bankrecords" (2026-12-23): on with the guild lead setting and with GuildKeeper_Bank, dormant otherwise.
-- The mailbox and trade half (gifts, letters) is the guild lead's alone: with the bank's addon only, nothing of the
-- mailbox is read (Ledger.GiftsOn).
local ADDON, GK = ...
local L = GK.L

local Ledger = GK.NewModule("GoldLedger", "bankrecords")

-- The client, through GK.API; the suite swaps in a fake (Tests/gold.lua).
GK.BindAPI("GetMoney", { "GetMoney" }, function() return 0 end)
GK.BindAPI("GetInboxHeaderInfo", { "GetInboxHeaderInfo" })
GK.BindAPI("GetInboxInvoiceInfo", { "GetInboxInvoiceInfo" })
GK.BindAPI("GetTargetTradeMoney", { "GetTargetTradeMoney" }, function() return 0 end)
GK.BindAPI("GetPlayerTradeMoney", { "GetPlayerTradeMoney" }, function() return 0 end)
GK.BindAPI("GetGuildBankTabCost", { "GetGuildBankTabCost" })
GK.BindAPI("GetNumGuildBankTabs", { "GetNumGuildBankTabs" }, function() return 0 end)
-- hooksecurefunc is bound in Core/Compat.lua (2.7.0: the invite hook uses it too).
Ledger.API = GK.API

local function api() return Ledger.API end
local function Now()
	local a = api()
	return a.time and a.time() or time()
end
local function Clock()
	return api().GetTime() or 0
end

local COPPER_PER_GOLD = 10000

-- The first guild bank tab's price. Players on the Forever beta reported 100
-- gold; Blizzard has published no price (Guides/GuildBank.md). So it starts as
-- "reported", is editable, and is replaced by the client's own
-- GetGuildBankTabCost() the first time the guild bank is opened.
Ledger.REPORTED_GOAL = 100 * COPPER_PER_GOLD

-- How close two expiry times must be to be the same mail. daysLeft is a
-- fraction the client recomputes, so the same mail read twice gives an expiry
-- that moves by about a second.
Ledger.SAME_MAIL_SECONDS = 5

-- A mail's money is the same mail if it is seen again within this long.
local SEEN_KEEP_SECONDS = 40 * 86400

Ledger.PENDING_SECONDS = 60     -- a take the server never confirms is dropped
Ledger.TRADE_GRACE_SECONDS = 10 -- PLAYER_MONEY may come just after TRADE_CLOSED

Ledger.pending = {}
Ledger.trade = nil
Ledger.lastMoney = nil

--- Why an entry is left out, as a code; each has its words in the locales
--- (GOLD_WHY_<CODE>). GoldLedger 0.1.0 saved the English words themselves;
--- Ledger.Adopt turns them into these.
Ledger.WHY = { gm = "GM", auction = "AUCTION", returned = "RETURNED", system = "SYSTEM", cod = "COD" }

--- The English words GoldLedger 0.1.0 saved, and their codes.
Ledger.OLD_WHY = {
	["from a Game Master"] = "gm",
	["from the auction house"] = "auction",
	["your own mail, returned"] = "returned",
	["system mail (no player sender)"] = "system",
	["COD payment"] = "cod",
}

--- Fills in a ledger table's missing parts and makes it the live one.
function Ledger.InitDB(db)
	if type(db) ~= "table" then db = {} end
	if type(db.entries) ~= "table" then db.entries = {} end
	if type(db.nextId) ~= "number" then db.nextId = 1 end
	for _, e in ipairs(db.entries) do
		if e.id and e.id >= db.nextId then db.nextId = e.id + 1 end
	end
	if type(db.seenMail) ~= "table" then db.seenMail = {} end
	if type(db.letters) ~= "table" then db.letters = {} end
	Ledger.JoinRepeats(db)
	if type(db.bankDeposits) ~= "table" then db.bankDeposits = {} end
	if type(db.bankLog) ~= "table" then db.bankLog = {} end
	Ledger.JoinBankLog(db)
	if type(db.goal) ~= "table" or type(db.goal.copper) ~= "number" then
		db.goal = { copper = Ledger.REPORTED_GOAL, ["source"] = "reported" }
	end
	Ledger.db = db
	return db
end

--- GoldLedger 0.1.0's saved table (GoldLedgerDB) as GuildKeeper's ledger: a
--- COPY, so the old table is never touched, with each saved reason turned into
--- its code. Pure: returns the new table and how many entries came across.
function Ledger.Adopt(old)
	if type(old) ~= "table" or type(old.entries) ~= "table" then return nil, 0 end
	local copy = GK.Schema.Copy(old)
	copy.version = nil
	for _, e in ipairs(copy.entries) do
		if type(e.auto) == "string" and not Ledger.WHY[e.auto] then
			e.auto = Ledger.OLD_WHY[e.auto] or "system"
		end
	end
	copy.adoptedFrom = "GoldLedgerDB"
	return Ledger.InitDB(copy), #copy.entries
end

-- "John Carterfield-Normal" -> "John Carterfield". Forever names never hold a
-- hyphen; a suffix is a ruleset (Guides/AddonDevelopment.md §1f).
function Ledger.ShortName(full)
	if type(full) ~= "string" then return nil end
	local s = full:gsub("%-[^%-]*$", ""):gsub("^%s+", ""):gsub("%s+$", "")
	if s == "" then return nil end
	return s
end

local function key(name) return (name or ""):lower() end

-- ---------------------------------------------------------------------------
-- Money text
-- ---------------------------------------------------------------------------

function Ledger.FormatMoney(copper)
	copper = math.floor(tonumber(copper) or 0)
	local neg = copper < 0
	if neg then copper = -copper end
	local g = math.floor(copper / COPPER_PER_GOLD)
	local s = math.floor((copper % COPPER_PER_GOLD) / 100)
	local c = copper % 100
	local parts = {}
	if g > 0 then parts[#parts + 1] = g .. "g" end
	if s > 0 then parts[#parts + 1] = s .. "s" end
	if c > 0 or #parts == 0 then parts[#parts + 1] = c .. "c" end
	return (neg and "-" or "") .. table.concat(parts, " ")
end

-- "12g 50s", "12g", "50s 3c", "12.5" (gold), "12" (gold). Returns copper or nil.
function Ledger.ParseMoney(text)
	if type(text) ~= "string" then return nil end
	local t = text:lower():gsub(",", ""):gsub("^%s+", ""):gsub("%s+$", "")
	if t == "" then return nil end
	local plain = tonumber(t)
	if plain then
		if plain <= 0 then return nil end
		return math.floor(plain * COPPER_PER_GOLD + 0.5)
	end
	local total, matched = 0, false
	for num, unit in t:gmatch("(%d+)%s*([gsc])") do
		matched = true
		local n = tonumber(num)
		if unit == "g" then total = total + n * COPPER_PER_GOLD
		elseif unit == "s" then total = total + n * 100
		else total = total + n end
	end
	local rest = t:gsub("%d+%s*[gsc]", ""):gsub("%s+", "")
	if not matched or rest ~= "" or total <= 0 then return nil end
	return total
end

-- ---------------------------------------------------------------------------
-- Entries
-- ---------------------------------------------------------------------------
-- An entry: { id, kind = "mail"|"trade"|"manual"|"cod", from, amount, at,
--   subject, note, auto = <code: why the addon left it out, or nil>,
--   user = nil | "excluded" | "counted" }

function Ledger.IsCounted(e)
	if e.user == "excluded" then return false end
	if e.user == "counted" then return true end
	return e.auto == nil
end

-- Why an entry is left out, in words, or nil when it counts.
function Ledger.WhyExcluded(e)
	if Ledger.IsCounted(e) then return nil end
	if e.user == "excluded" then return L["GOLD_WHY_MARKED"] end
	return L["GOLD_WHY_" .. (Ledger.WHY[e.auto] or "SYSTEM")]
end

function Ledger.AddEntry(fields)
	local db = Ledger.db
	local e = {
		id = db.nextId,
		kind = fields.kind or "manual",
		from = Ledger.ShortName(fields.from) or L["GOLD_UNKNOWN"],
		amount = math.floor(fields.amount or 0),
		at = fields.at or 0,
		subject = fields.subject,
		note = fields.note,
		auto = fields.auto,
	}
	db.nextId = db.nextId + 1
	db.entries[#db.entries + 1] = e
	return e
end

function Ledger.FindEntry(id)
	for _, e in ipairs(Ledger.db.entries) do
		if e.id == id then return e end
	end
	return nil
end

-- The "Not a donation" button: flips an entry between counted and not.
function Ledger.ToggleExcluded(id)
	local e = Ledger.FindEntry(id)
	if not e then return nil end
	if Ledger.IsCounted(e) then
		e.user = "excluded"
	elseif e.auto then
		e.user = "counted"
	else
		e.user = nil
	end
	return e
end

function Ledger.AddManual(name, amount, note, now)
	local who = Ledger.ShortName(name)
	if not who then return nil, L["GOLD_NEED_NAME"] end
	if type(amount) ~= "number" or amount <= 0 then return nil, L["GOLD_NEED_AMOUNT"] end
	return Ledger.AddEntry({ kind = "manual", from = who, amount = amount, at = now, note = note })
end

-- ---------------------------------------------------------------------------
-- Totals and donors
-- ---------------------------------------------------------------------------

function Ledger.Totals()
	local counted, excluded, n = 0, 0, 0
	for _, e in ipairs(Ledger.db.entries) do
		if Ledger.IsCounted(e) then
			counted = counted + e.amount
			n = n + 1
		else
			excluded = excluded + e.amount
		end
	end
	return counted, excluded, n
end

local function newestFirst(a, b)
	if a.at ~= b.at then return a.at > b.at end
	return a.id > b.id
end

-- Donors, most recent gift first; each with total and gifts newest first.
function Ledger.Donors()
	local byKey, list = {}, {}
	for _, e in ipairs(Ledger.db.entries) do
		if Ledger.IsCounted(e) then
			local k = key(e.from)
			local d = byKey[k]
			if not d then
				d = { name = e.from, total = 0, gifts = {} }
				byKey[k] = d
				list[#list + 1] = d
			end
			d.total = d.total + e.amount
			d.gifts[#d.gifts + 1] = e
		end
	end
	for _, d in ipairs(list) do
		table.sort(d.gifts, newestFirst)
		d.last = d.gifts[1]
	end
	table.sort(list, function(a, b) return newestFirst(a.last, b.last) end)
	return list
end

function Ledger.Excluded()
	local list = {}
	for _, e in ipairs(Ledger.db.entries) do
		if not Ledger.IsCounted(e) then list[#list + 1] = e end
	end
	table.sort(list, newestFirst)
	return list
end

-- What the page lists, top to bottom: each donor with their gifts under them,
-- then everything left out, so nothing taken is dropped silently.
function Ledger.ViewRows()
	local rows = {}
	local donors = Ledger.Donors()
	if #donors == 0 then
		rows[#rows + 1] = { kind = "empty", text = L["GOLD_EMPTY"] }
	end
	for _, d in ipairs(donors) do
		rows[#rows + 1] = { kind = "donor", name = d.name, total = d.total, count = #d.gifts }
		for _, e in ipairs(d.gifts) do rows[#rows + 1] = { kind = "gift", entry = e } end
	end
	local out = Ledger.Excluded()
	if #out > 0 then
		local _, excluded = Ledger.Totals()
		rows[#rows + 1] = { kind = "header", text = format(L["GOLD_NOT_COUNTED"], #out, Ledger.FormatMoney(excluded)) }
		for _, e in ipairs(out) do rows[#rows + 1] = { kind = "excluded", entry = e } end
	end
	return rows
end

local HOW = { mail = "GOLD_HOW_MAIL", trade = "GOLD_HOW_TRADE", manual = "GOLD_HOW_MANUAL", cod = "GOLD_HOW_COD" }
function Ledger.HowText(e) return HOW[e.kind] and L[HOW[e.kind]] or e.kind end

-- ---------------------------------------------------------------------------
-- The goal
-- ---------------------------------------------------------------------------

function Ledger.SetGoal(copper, source)
	if type(copper) ~= "number" or copper <= 0 then return false end
	Ledger.db.goal = { copper = math.floor(copper), source = source or "you" }
	return true
end

-- Called with the client's GetGuildBankTabCost() when no tab is bought yet.
-- The client's own price replaces the reported one, but not one he typed.
function Ledger.AdoptClientTabCost(cost, numTabs)
	if type(cost) ~= "number" or cost <= 0 then return false end
	if (numTabs or 0) ~= 0 then return false end
	if Ledger.db.goal.source == "you" then return false end
	Ledger.db.goal = { copper = cost, ["source"] = "client" }
	return true
end

-- received, goal, fraction 0..1, still needed (0 when met)
function Ledger.Progress()
	local received = Ledger.Totals()
	local goal = Ledger.db.goal.copper
	local frac = received / goal
	if frac > 1 then frac = 1 end
	local need = goal - received
	if need < 0 then need = 0 end
	return received, goal, frac, need
end

function Ledger.GoalNote()
	local src = Ledger.db.goal.source
	if src == "client" then return L["GOLD_GOAL_CLIENT"] end
	if src == "you" then return L["GOLD_GOAL_YOU"] end
	return L["GOLD_GOAL_REPORTED"]
end

-- ---------------------------------------------------------------------------
-- The thank-you list
-- ---------------------------------------------------------------------------
-- Lines of at most 250 bytes, so each can be pasted into guild chat as one
-- message (the chat box takes 255).

Ledger.CHAT_LIMIT = 250

function Ledger.ThankYouLines()
	local donors = Ledger.Donors()
	if #donors == 0 then return {} end
	local received, goal = Ledger.Progress()
	local parts = {}
	for _, d in ipairs(donors) do
		parts[#parts + 1] = format("%s (%s)", d.name, Ledger.FormatMoney(d.total))
	end
	local lines = {}
	local cur = L["GOLD_THANKS_HEAD"]
	for i, p in ipairs(parts) do
		local piece = p .. (i < #parts and ", " or ".")
		if #cur + #piece > Ledger.CHAT_LIMIT then
			lines[#lines + 1] = cur
			cur = piece
		else
			cur = cur .. piece
		end
	end
	lines[#lines + 1] = cur
	lines[#lines + 1] = format(L["GOLD_THANKS_TOTAL"], Ledger.FormatMoney(received), Ledger.FormatMoney(goal))
	return lines
end

-- ---------------------------------------------------------------------------
-- Mail
-- ---------------------------------------------------------------------------

-- The COD payment subject. The global's name is not in the cached client
-- source (G-F6), so the English text is the fallback.
local function codPrefix()
	local fmt = GK.GlobalString("COD_PAYMENT") or "COD Payment: %s"
	return (fmt:match("^(.-)%%s") or fmt)
end

-- h is a table of GetInboxHeaderInfo's returns; invoiceType is
-- GetInboxInvoiceInfo's first return. Returns kind, reason-code-or-nil.
function Ledger.ClassifyMail(h, invoiceType)
	if h.isGM then return "mail", "gm" end
	if invoiceType then return "mail", "auction" end
	if h.wasReturned then return "mail", "returned" end
	if not h.canReply or not Ledger.ShortName(h.sender) then return "mail", "system" end
	local subject = h.subject or ""
	local prefix = codPrefix()
	if prefix ~= "" and subject:sub(1, #prefix) == prefix then return "cod", "cod" end
	return "mail", nil
end

local function mailSig(h) return format("%s|%s|%d", key(Ledger.ShortName(h.sender) or h.sender), h.subject or "", h.money or 0) end

function Ledger.MailExpiry(h, now) return now + (h.daysLeft or 0) * 86400 end

-- Has this mail's money already been counted?
function Ledger.SeenMail(h, now)
	local list = Ledger.db.seenMail[mailSig(h)]
	if not list then return false end
	local exp = Ledger.MailExpiry(h, now)
	for _, t in ipairs(list) do
		if math.abs(t - exp) <= Ledger.SAME_MAIL_SECONDS then return true end
	end
	return false
end

function Ledger.MarkMailSeen(h, now)
	local sig = mailSig(h)
	local list = Ledger.db.seenMail[sig] or {}
	list[#list + 1] = Ledger.MailExpiry(h, now)
	Ledger.db.seenMail[sig] = list
end

-- Drops seen-mail keys whose mail has long expired.
function Ledger.PruneSeen(now)
	for sig, list in pairs(Ledger.db.seenMail) do
		for i = #list, 1, -1 do
			if list[i] + SEEN_KEEP_SECONDS < now then table.remove(list, i) end
		end
		if #list == 0 then Ledger.db.seenMail[sig] = nil end
	end
end

-- ---------------------------------------------------------------------------
-- Letters
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-11-24, said yes to "GuildKeeper: record every letter's
-- sender and subject". Someone had mailed him asking not to be kicked, and the
-- letter was gone: GuildKeeper kept only mail with gold in it, so nothing
-- could say who sent it.
--
-- So every letter the mailbox shows is recorded once: { from, subject, seen
-- (when first seen here), expires, money, items, auto (the same reason codes
-- as a gold entry: gm, auction, returned, system, cod; nil for a player's
-- letter) }. Read from the headers (GetInboxHeaderInfo) on MAIL_SHOW and
-- MAIL_INBOX_UPDATE.
--
-- THE WORDS (2026-12-08). Two letters asked that members not be kicked ("To
-- boot or not to boot", and a sister's for her brother in the hospital), and
-- nothing could act on them: the body was never kept. Now a player's letter
-- keeps its body (`body`, cleaned: no control characters or chat escapes, one
-- space between words, at most BODY_MAX bytes), and a body that asks not to be
-- kicked becomes a timed kick exception (Roster/LeaveRequests.lua in the core;
-- `leave` on the letter records that it was checked, so it is acted on and said
-- once, never again on a later look or a reload).
--
-- THE TRADE-OFF, and the choice. GetInboxText (MailFrame.lua 781) marks an
-- UNREAD letter as read, which the player would see and might not want. So a
-- body is read only from a letter the header already says was read
-- (`wasRead`): opening it in the mailbox reads it, and the next
-- MAIL_INBOX_UPDATE or MAIL_SHOW picks its words up. An unread letter is never
-- touched; its sender and subject are recorded as before.
--
-- A letter has no id. The same letter is known by its sender and subject, its
-- words where both are known, and an expiry no later than the one recorded
-- (a letter whose time left is cut short is still the same letter) or later by
-- the client's own staleness: the days left it gives are those of its last
-- refresh, not counted down, so one letter read twice seemed to expire later
-- each time. On 22 December 2026 the guild lead's file held 83 records of 19
-- letters, up to an hour apart, and each repeat asked again for its kick
-- exception. LETTER_DRIFT allows two hours, for the same gold or none left. A
-- second letter with the same sender and subject sent later than that is
-- recorded as its own. In one look at the mailbox a record stands for one
-- letter only, so two alike letters side by side are two records.
--
-- Kept: the newest LETTERS_MAX. Past that, the oldest letter that is not a
-- player's (auction house, system, GM, returned, COD) goes first, then the
-- oldest player's letter.

Ledger.LETTERS_MAX = 3000
--- Bytes of a letter's body kept (a player's letter only); a mailbox letter is at most 500 characters.
Ledger.BODY_MAX = 1000

local function letterKey(from, subject) return key(from) .. "|" .. (subject or "") end

Ledger.LETTER_DRIFT = 2 * 3600

--- Whether what the mailbox shows now (`x`: expires, body, money) is the letter recorded as `l`.
local function SameLetter(l, x)
	if l.body and x.body and l.body ~= x.body then return false end
	-- gold is taken whole, and never added
	if (x.money or 0) ~= 0 and x.money ~= l.money then return false end
	return x.expires - (l.expires or 0) <= Ledger.LETTER_DRIFT
end

--- The record of `list` that `x` is, not in `taken`: the closest expiry of those it can be, or nil.
local function LetterOf(list, x, taken)
	local best, bestGap
	for _, l in ipairs(list or {}) do
		if not taken[l] and SameLetter(l, x) then
			local gap = math.abs(x.expires - (l.expires or 0))
			if best == nil or gap < bestGap then best, bestGap = l, gap end
		end
	end
	return best
end

--- Joins the repeats of players' letters recorded before LETTER_DRIFT, once for a saved file: the first record stays,
--- with its words, and with the names its request added. Two recorded in one look were two letters, and stay two.
function Ledger.JoinRepeats(db)
	if db.lettersJoined then return 0 end
	db.lettersJoined = true
	local kept, byKey, look, joined = {}, {}, {}, 0
	for _, l in ipairs(db.letters) do
		local k = letterKey(l.from, l.subject)
		local list = byKey[k] or {}
		byKey[k] = list
		local taken = {}
		for _, r in ipairs(list) do taken[r] = look[r] == l.seen or nil end
		local first = l.auto == nil and l.expires and LetterOf(list, l, taken)
		if first then
			first.body = first.body or l.body
			if type(l.leave) == "table" or first.leave == nil then first.leave = l.leave end
			look[first] = l.seen
			joined = joined + 1
		else
			kept[#kept + 1] = l
			if l.auto == nil then list[#list + 1] = l end
			look[l] = l.seen
		end
	end
	db.letters = kept
	return joined
end

local function letterFrom(sender)
	if type(sender) ~= "string" or sender == "" then return L["GOLD_UNKNOWN"] end
	return Ledger.ShortName(sender) or sender
end

-- Drops the oldest letters past LETTERS_MAX, others' before players'.
function Ledger.TrimLetters()
	local list = Ledger.db.letters
	while #list > Ledger.LETTERS_MAX do
		local drop = 1
		for i, l in ipairs(list) do
			if l.auto ~= nil then drop = i break end
		end
		table.remove(list, drop)
	end
end

--- A letter's body as kept: no control characters or "|" (the chat escape),
--- one space between words, at most BODY_MAX bytes and never half a
--- character; nil when nothing is left.
function Ledger.CleanBody(text)
	if type(text) ~= "string" then return nil end
	text = GK.Text.Clean(text, Ledger.BODY_MAX)
	return text ~= "" and text or nil
end

-- headers: a list of { h = <header table>, invoiceType = ..., body = <text
-- or nil> }, as the mailbox shows them now. Records each letter not recorded
-- yet, and a player's letter's body the first time it is known; returns how
-- many were new.
function Ledger.RecordLetters(headers, now)
	local db = Ledger.db
	local byKey = {}
	for _, l in ipairs(db.letters) do
		local k = letterKey(l.from, l.subject)
		local list = byKey[k] or {}
		list[#list + 1] = l
		byKey[k] = list
	end
	local seen = {}
	for _, x in ipairs(headers) do
		seen[#seen + 1] = { h = x.h, invoiceType = x.invoiceType, from = letterFrom(x.h.sender),
			expires = Ledger.MailExpiry(x.h, now), money = x.h.money, body = Ledger.CleanBody(x.body) }
	end
	-- Earliest expiry first, each taking the closest record not yet taken.
	table.sort(seen, function(a, b) return a.expires < b.expires end)
	local taken, added = {}, 0
	for _, x in ipairs(seen) do
		local best = LetterOf(byKey[letterKey(x.from, x.h.subject)], x, taken)
		if best then
			taken[best] = true
			-- read since it was first seen: its words now (a player's letter only)
			if x.body and best.body == nil and best.auto == nil then best.body = x.body end
		else
			local _, why = Ledger.ClassifyMail(x.h, x.invoiceType)
			local l = { from = x.from, subject = x.h.subject, seen = now, expires = x.expires,
				money = x.h.money, items = x.h.itemCount, auto = why, body = why == nil and x.body or nil }
			db.letters[#db.letters + 1] = l
			taken[l] = true
			added = added + 1
		end
	end
	if added > 0 then Ledger.TrimLetters() end
	return added
end

--- Each player's letter whose words are known and not yet checked, through the
--- core's check for a request not to be kicked (Roster/LeaveRequests.lua).
--- Marked `leave` (the names it added, or false) only once checked, so a
--- letter is acted on and said once; with the check switched off nothing is
--- marked. Returns how many were checked.
function Ledger.CheckLeaveLetters()
	local leave = GK.LeaveRequests
	if not (leave and leave.Enabled and leave.Enabled() and leave.FromLetter) then return 0 end
	local checked = 0
	for _, l in ipairs(Ledger.db.letters) do
		if l.leave == nil and l.auto == nil and l.body then
			local _, added = leave.FromLetter(l)
			local names = {}
			for _, rec in ipairs(added or {}) do names[#names + 1] = rec.name end
			l.leave = #names > 0 and names or false
			checked = checked + 1
		end
	end
	return checked
end

-- Letters newest first; with words, only those whose sender, subject or words
-- hold every word (case ignored).
function Ledger.FindLetters(words)
	local list = {}
	for _, l in ipairs(Ledger.db.letters) do
		local hay = (l.from or "") .. " " .. (l.subject or "") .. " " .. (l.body or "")
		if GK.Records.Matches(hay, words) then list[#list + 1] = l end
	end
	return GK.Records.NewestFirst(list, "seen")
end

-- One letter as a line of chat: the day first seen, sender, subject, and
-- what came with it.
function Ledger.LetterText(l)
	local extra = {}
	if (l.money or 0) > 0 then extra[#extra + 1] = Ledger.FormatMoney(l.money) end
	if l.items == 1 then extra[#extra + 1] = L["LETTERS_ONE_ITEM"]
	elseif (l.items or 0) > 1 then extra[#extra + 1] = format(L["LETTERS_ITEMS"], l.items) end
	if l.auto then extra[#extra + 1] = L["GOLD_WHY_" .. (Ledger.WHY[l.auto] or "SYSTEM")] end
	local subject = (l.subject and l.subject ~= "") and l.subject or L["LETTERS_NO_SUBJECT"]
	local text = format(L["LETTERS_LINE"], date("%Y-%m-%d", l.seen or 0), l.from or L["GOLD_UNKNOWN"], subject)
	if #extra > 0 then text = text .. " (" .. table.concat(extra, ", ") .. ")" end
	return text
end

Ledger.LETTERS_SHOWN = 30

-- "/gk gold letters [words]": the letters in chat, newest first.
function Ledger.PrintLetters(words)
	words = (words or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local total = #Ledger.db.letters
	if total == 0 then GK.Print(L["LETTERS_NONE"]) return end
	local list = Ledger.FindLetters(words)
	if #list == 0 then GK.Print(format(L["LETTERS_NO_MATCH"], words)) return end
	local shown = math.min(#list, Ledger.LETTERS_SHOWN)
	if words == "" then
		GK.Print(format(L["LETTERS_HEADER"], shown, total))
	else
		GK.Print(format(L["LETTERS_MATCHING"], words, shown, #list))
	end
	for i = 1, shown do GK.Print("  " .. Ledger.LetterText(list[i])) end
end

-- ---------------------------------------------------------------------------
-- Bank deposits
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-11-25: "try and track guild bank deposits too".
--
-- Forever has a guild bank, and its window reads two logs from the server
-- (Blizzard_GuildBankUI/Mainline/Blizzard_GuildBankUI.lua 595-641, 750-820):
--   QueryGuildBankLog(tab) for a tab's item log, QueryGuildBankLog(MAX_GUILDBANK_TABS + 1)
--   for the money log; the answer comes as GUILDBANKLOG_UPDATE.
--   GetGuildBankTransaction(tab, i): type, name, itemLink, count, tab1, tab2, years, months, days, hours
--   GetGuildBankMoneyTransaction(i): type, name, amount, years, months, days, hours
-- The logs answer only while the guild bank is open, and say how long ago,
-- not when: whole hours, then days, months, years. No event names who put
-- something in; GUILDBANK_UPDATE_MONEY only says the balance moved. So the
-- logs are read when the bank opens, and the money log again when the
-- balance moves while it is open.
--
-- Deposits are kept in bankDeposits: { kind = "gold"|"item", who, amount
-- (copper) or item (link) and count, tab, at (when, worked out from how long
-- ago), seen (when first read) }. Since 2026-12-06 every other line is kept
-- too, in bankLog, with its `type` (see "The rest of the bank's logs" below).
--
-- A log line has no id. The same line is known by what it says, with an "at"
-- within an hour or so of the one recorded (Tracking/Records.lua). Each line
-- takes the closest record not yet taken, like letters, so two alike deposits
-- are two records.
--
-- Kept: the newest BANK_MAX, oldest dropped first. bankFloor remembers the
-- newest "at" dropped, so a dropped line still in the log is not read back in.

Ledger.BANK_MAX = 3000
Ledger.BANK_TABS = 8 -- MAX_GUILDBANK_TABS, Blizzard_FrameXMLBase/Constants.lua 293
Ledger.BANK_QUERY_SECONDS = 10 -- the money log is asked for again at most this often
Ledger.bankOpen = false
Ledger.lastBankQuery = nil

local function Records() return GK.Records end

-- How long ago, in seconds, and how far off that can be.
function Ledger.LogAge(years, months, days, hours)
	return Records().LogAge(years, months, days, hours)
end

local function depositKey(d)
	return table.concat({ d.kind, key(d.who), tostring(d.amount or 0), Records().LinkKey(d.item), tostring(d.count or 0),
		tostring(d.tab or 0) }, "|")
end

local function readable(v) return Records().Readable(v) end

--- Runs `record`, which hands each record it makes to the function it is given, then publishes each on the bus
--- ("bankline"): after the whole read, when every record has its time.
local function announced(record)
	local made = {}
	local added = record(function(r)
		made[#made + 1] = r
		return r
	end)
	for _, r in ipairs(made) do GK.Bus.Publish("bankline", r) end
	return added
end

-- lines: a list of log lines read now, each { kind, who, amount | item, count,
-- tab, age, slack }. Records each deposit not recorded yet; returns how many
-- were new. Lines of any other type are left to RecordBankLog.
function Ledger.RecordDeposits(lines, now)
	local deposits = {}
	for _, x in ipairs(lines) do
		if (x.type or "deposit") == "deposit" then deposits[#deposits + 1] = x end
	end
	return announced(function(new)
		return Records().RecordLog(Ledger.db, "bankDeposits", "bankFloor", Ledger.BANK_MAX, deposits, now, depositKey,
			function(x)
				return new({ kind = x.kind, who = x.who, amount = x.amount, item = x.item, count = x.count, tab = x.tab })
			end)
	end)
end

-- ---------------------------------------------------------------------------
-- The rest of the bank's logs (2026-12-06)
-- ---------------------------------------------------------------------------
-- Every line the guild bank's two logs can hold, as the Forever client's own
-- window writes them (Blizzard_GuildBankUI/Mainline/Blizzard_GuildBankUI.lua,
-- GuildBankFrame_UpdateLog and GuildBankFrame_UpdateMoneyLog):
--   items: deposit, withdraw, move (count from tab1 to tab2)
--   money: deposit, withdraw, repair, withdrawForTab, buyTab (amount 0: a tab
--          unlocked), depositSummary (no name: the guild's share of looted
--          gold), buyRename, refundRename
-- Deposits stay in bankDeposits, as since 2.11.0; every other type is kept in
-- bankLog: { type, kind = "gold"|"item", who, amount | item, count, tab, tab2,
-- at, seen }, its own cap (BANK_LOG_MAX) and floor (bankLogFloor).

Ledger.BANK_LOG_MAX = 2500

--- Money line types, then item line types; anything else in a log is not kept.
Ledger.MONEY_TYPES = { withdraw = true, repair = true, withdrawForTab = true, buyTab = true,
	depositSummary = true, buyRename = true, refundRename = true, deposit = true }
Ledger.ITEM_TYPES = { deposit = true, withdraw = true, move = true }

--- Money that left the bank, by type (what a member "took"); repairs are their own column.
Ledger.TAKEN_TYPES = { withdraw = true, withdrawForTab = true, buyTab = true, buyRename = true }

local LOG_NAMES = { "who" }

local function logKey(d, bare)
	return table.concat({ d.type or "", d.kind, bare and "" or key(d.who), tostring(d.amount or 0), Records().LinkKey(d.item),
		tostring(d.count or 0), tostring(d.tab or 0), tostring(d.tab2 or 0) }, "|")
end

--- The bank log's lines recorded twice, once without a name (Records.JoinNameless).
function Ledger.JoinBankLog(db)
	return Records() and Records().JoinNameless(db, "bankLog", logKey, LOG_NAMES) or 0
end

--- Records each line that is not a deposit and not recorded yet; returns how many were new.
function Ledger.RecordBankLog(lines, now)
	local rest = {}
	for _, x in ipairs(lines) do
		if x.type and x.type ~= "deposit" then rest[#rest + 1] = x end
	end
	return announced(function(new)
		return Records().RecordLog(Ledger.db, "bankLog", "bankLogFloor", Ledger.BANK_LOG_MAX, rest, now, logKey,
			function(x)
				return new({ type = x.type, kind = x.kind, who = x.who, amount = x.amount, item = x.item, count = x.count,
					tab = x.tab, tab2 = x.tab2 })
			end, LOG_NAMES)
	end)
end

-- Every line the logs hold now. A log the server has not sent reads as empty.
-- A deposit needs a readable name; the other lines keep a missing one as nil
-- (depositSummary has none), and drop a secret one.
function Ledger.ReadBankLogs()
	local a = api()
	local lines = {}
	local function who(name)
		if name == nil then return nil, true end
		if not readable(name) then return nil, false end
		return Ledger.ShortName(name) or name, true
	end
	if a.GetNumGuildBankMoneyTransactions and a.GetGuildBankMoneyTransaction then
		for i = 1, a.GetNumGuildBankMoneyTransactions() or 0 do
			local kind, name, amount, years, months, days, hours = a.GetGuildBankMoneyTransaction(i)
			local w, okName = who(name)
			local deposit = kind == "deposit"
			if Ledger.MONEY_TYPES[kind] and okName and (w or not deposit)
				and (not deposit or (amount or 0) > 0) then
				local age, slack = Ledger.LogAge(years, months, days, hours)
				lines[#lines + 1] = { type = kind, kind = "gold", who = w, amount = amount or 0,
					age = age, slack = slack }
			end
		end
	end
	Records().OldestFirst(lines)
	if a.GetNumGuildBankTransactions and a.GetGuildBankTransaction then
		local tabs = math.min(a.GetNumGuildBankTabs and a.GetNumGuildBankTabs() or 0, Ledger.BANK_TABS)
		-- A move may be listed in both tabs' logs: the same move read from two logs in one scan is one line.
		local moves = {}
		for tab = 1, tabs do
			local from = #lines + 1
			for i = 1, a.GetNumGuildBankTransactions(tab) or 0 do
				local kind, name, link, count, tab1, tab2, years, months, days, hours = a.GetGuildBankTransaction(tab, i)
				local w, okName = who(name)
				if Ledger.ITEM_TYPES[kind] and okName and readable(link) and (w or kind ~= "deposit") then
					local age, slack = Ledger.LogAge(years, months, days, hours)
					local line = { type = kind, kind = "item", who = w, item = link, count = count or 1, tab = tab,
						age = age, slack = slack }
					local dup = false
					if kind == "move" then
						line.tab, line.tab2 = tab1 or tab, tab2
						local k = table.concat({ tostring(w), Records().LinkKey(link), tostring(count), tostring(line.tab),
							tostring(tab2), tostring(age) }, "|")
						-- tabs are read in order: a move first listed in an earlier tab's log is a copy here
						moves[k] = moves[k] or tab
						dup = moves[k] ~= tab
					end
					if not dup then lines[#lines + 1] = line end
				end
			end
			Records().OldestFirst(lines, from)
		end
	end
	return lines
end

-- GUILDBANKLOG_UPDATE: the server answered; record what the logs show. Not before Tracking/Records.lua has
-- run: after a /reload that follows the update adding it, the client still holds the old .toc's file list
-- (Core/Init.lua, "A STALE .toc"), and the logs wait for the full restart rather than raise.
function Ledger.ScanBankLogs()
	if not (Ledger.db and GK.Records) then return 0 end
	local lines, now = Ledger.ReadBankLogs(), Now()
	local added = Ledger.RecordDeposits(lines, now) + Ledger.RecordBankLog(lines, now)
	if added > 0 then Ledger.Changed() end
	return added
end

local askLater -- { items }: what is asked for once BANK_QUERY_SECONDS are over, or nil
local tabsAsked = 0 -- how many tabs' logs this visit has asked for

--- A change inside BANK_QUERY_SECONDS is asked for when they are over: a log keeps only its newest lines, and the
--- last thing done in a visit used to wait for the next.
local function queryLater(moneyOnly, wait)
	if askLater then
		askLater.items = askLater.items or not moneyOnly
		return
	end
	local mine = { items = not moneyOnly }
	askLater = mine
	GK.After(wait, function()
		if askLater == mine then Ledger.QueryBankLogs(not mine.items, true) end
	end)
end

-- Asks the server for the logs: every tab's and the money log, or the money
-- log alone. Not more often than BANK_QUERY_SECONDS unless the bank just opened.
function Ledger.QueryBankLogs(moneyOnly, force)
	local a = api()
	if not (Ledger.bankOpen and a.QueryGuildBankLog) then return false end
	local now = Clock()
	if not force and Ledger.lastBankQuery and now - Ledger.lastBankQuery < Ledger.BANK_QUERY_SECONDS then
		queryLater(moneyOnly, Ledger.BANK_QUERY_SECONDS - (now - Ledger.lastBankQuery))
		return false
	end
	Ledger.lastBankQuery = now
	if askLater and not (moneyOnly and askLater.items) then askLater = nil end
	if not moneyOnly then
		local tabs = math.min(a.GetNumGuildBankTabs and a.GetNumGuildBankTabs() or 0, Ledger.BANK_TABS)
		for tab = 1, tabs do a.QueryGuildBankLog(tab) end
		tabsAsked = tabs
	end
	a.QueryGuildBankLog(Ledger.BANK_TABS + 1)
	return true
end

local function itemName(link)
	return link and (link:match("%[(.-)%]") or link) or ""
end

-- Deposits newest first; with words, only those whose who or item name holds
-- every word (case ignored).
function Ledger.FindDeposits(words)
	local list = {}
	for _, d in ipairs(Ledger.db.bankDeposits) do
		if GK.Records.Matches((d.who or "") .. " " .. itemName(d.item), words) then list[#list + 1] = d end
	end
	return GK.Records.NewestFirst(list)
end

-- One deposit as a line of chat: about when, who, and what.
function Ledger.DepositText(d)
	local what
	if d.kind == "gold" then
		what = Ledger.FormatMoney(d.amount or 0)
	else
		what = (d.item or "?") .. ((d.count or 1) > 1 and (" x" .. d.count) or "")
		what = what .. " " .. format(L["BANK_TAB"], d.tab or 0)
	end
	return format(L["BANK_LINE"], date("%Y-%m-%d %H:00", d.at or 0), d.who or L["GOLD_UNKNOWN"], what)
end

Ledger.BANK_SHOWN = 30

-- "/gk gold bank [words]": the deposits in chat, newest first.
function Ledger.PrintDeposits(words)
	words = (words or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local total = #Ledger.db.bankDeposits
	if total == 0 then GK.Print(L["BANK_NONE"]) return end
	local list = Ledger.FindDeposits(words)
	if #list == 0 then GK.Print(format(L["BANK_NO_MATCH"], words)) return end
	local shown = math.min(#list, Ledger.BANK_SHOWN)
	if words == "" then
		GK.Print(format(L["BANK_HEADER"], shown, total))
	else
		GK.Print(format(L["BANK_MATCHING"], words, shown, #list))
	end
	for i = 1, shown do GK.Print("  " .. Ledger.DepositText(list[i])) end
end

-- ---------------------------------------------------------------------------
-- Who gave what, who took what (2026-12-06)
-- ---------------------------------------------------------------------------

--- One bank log line (any type) as a line of text: about when, who, what. `plain`: an item by its name alone, for a
--- search, without the codes of its link.
function Ledger.BankLogText(d, plain)
	local who = d.who or L["GOLD_UNKNOWN"]
	local what
	if d.kind == "gold" then
		what = Ledger.FormatMoney(d.amount or 0)
	else
		what = (plain and itemName(d.item) or d.item or "?") .. ((d.count or 1) > 1 and (" x" .. d.count) or "")
	end
	local t = d.type or "deposit"
	local text
	if t == "move" then
		text = format(L["BANKLOG_MOVE"], who, what, d.tab or 0, d.tab2 or 0)
	elseif t == "buyTab" and (d.amount or 0) == 0 then
		text = format(L["BANKLOG_UNLOCKTAB"], who)
	elseif t == "depositSummary" then
		text = format(L["BANKLOG_DEPOSITSUMMARY"], what)
	else
		text = format(L["BANKLOG_" .. t:upper()] or "%s %s", who, what)
		if d.kind == "item" then text = text .. " " .. format(L["BANK_TAB"], d.tab or 0) end
	end
	return format(L["BANKLOG_LINE"], date("%Y-%m-%d %H:00", d.at or 0), text)
end

--- Every bank line, deposits and the rest, newest first; `tab` (a number, or
--- "money") keeps one tab's lines or the money log's; `words` must all be in
--- who, the item or the type.
function Ledger.BankLines(words, tab)
	local list = {}
	local function consider(d, t)
		if tab == "money" and d.kind ~= "gold" then return end
		if type(tab) == "number" and not (d.kind == "item" and (d.tab == tab or d.tab2 == tab)) then return end
		if not words or words == "" or GK.Records.Matches(Ledger.BankLogText(d, true) .. " " .. t, words) then
			list[#list + 1] = d
		end
	end
	for _, d in ipairs(Ledger.db.bankDeposits) do consider(d, "deposit") end
	for _, d in ipairs(Ledger.db.bankLog) do consider(d, d.type or "") end
	return GK.Records.NewestFirst(list)
end

--- Per member: what they gave and what they took, from every record kept:
--- gold mailed or traded to him (the ledger's counted gifts), gold and items
--- put in the guild bank, and gold and items taken out of it (withdrawals,
--- repairs, tab purchases). { name, goldIn, giftsIn, itemsIn, goldOut, repairs,
--- itemsOut, last }, most given first; `words` must be in the name.
function Ledger.MemberTotals(words)
	local byKey, list = {}, {}
	local function get(name)
		if not name then return nil end
		local k = key(name)
		local m = byKey[k]
		if not m then
			m = { name = name, goldIn = 0, giftsIn = 0, itemsIn = 0, goldOut = 0, repairs = 0, itemsOut = 0, last = 0 }
			byKey[k] = m
			list[#list + 1] = m
		end
		return m
	end
	local function seen(m, at) if (at or 0) > m.last then m.last = at end end
	for _, e in ipairs(Ledger.db.entries) do
		local m = Ledger.IsCounted(e) and get(e.from)
		if m then
			m.giftsIn = m.giftsIn + (e.amount or 0)
			seen(m, e.at)
		end
	end
	for _, d in ipairs(Ledger.db.bankDeposits) do
		local m = get(d.who)
		if m then
			if d.kind == "gold" then m.goldIn = m.goldIn + (d.amount or 0) else m.itemsIn = m.itemsIn + (d.count or 1) end
			seen(m, d.at)
		end
	end
	for _, d in ipairs(Ledger.db.bankLog) do
		local m = get(d.who)
		if m then
			if d.kind == "gold" and d.type == "repair" then
				m.repairs = m.repairs + (d.amount or 0)
			elseif d.kind == "gold" and Ledger.TAKEN_TYPES[d.type] then
				m.goldOut = m.goldOut + (d.amount or 0)
			elseif d.kind == "item" and d.type == "withdraw" then
				m.itemsOut = m.itemsOut + (d.count or 1)
			end
			seen(m, d.at)
		end
	end
	local out = {}
	for _, m in ipairs(list) do
		if GK.Records.Matches(m.name, words) then out[#out + 1] = m end
	end
	table.sort(out, function(a, b)
		local ga, gb = a.goldIn + a.giftsIn, b.goldIn + b.giftsIn
		if ga ~= gb then return ga > gb end
		if a.itemsIn ~= b.itemsIn then return a.itemsIn > b.itemsIn end
		return a.name < b.name
	end)
	return out
end

-- ---------------------------------------------------------------------------
-- Capture
-- ---------------------------------------------------------------------------

function Ledger.Changed()
	GK.Bus.Changed()
end

local function header(index)
	local a = api()
	local _, _, sender, subject, money, cod, daysLeft, itemCount, wasRead, wasReturned, _, canReply, isGM =
		a.GetInboxHeaderInfo(index)
	if sender == nil and money == nil then return nil end
	return { sender = sender, subject = subject, money = money or 0, cod = cod or 0, daysLeft = daysLeft or 0,
		itemCount = itemCount, wasRead = wasRead, wasReturned = wasReturned, canReply = canReply, isGM = isGM }
end

local function samePending(h, now)
	for _, p in ipairs(Ledger.pending) do
		if p.h and p.h.sender == h.sender and p.h.subject == h.subject and p.h.money == h.money
			and math.abs(Ledger.MailExpiry(p.h, p.now) - Ledger.MailExpiry(h, now)) <= Ledger.SAME_MAIL_SECONDS then
			return true
		end
	end
	return false
end

-- MAIL_SHOW, MAIL_INBOX_UPDATE: every letter the mailbox shows now.
function Ledger.ScanInbox()
	if not Ledger.db then return 0 end
	local a = api()
	local n = a.GetInboxNumItems and a.GetInboxNumItems() or 0
	local headers = {}
	for i = 1, n do
		local h = header(i)
		if h then
			-- the words of a letter already read only: GetInboxText marks an unread one read (see "Letters")
			local body = h.wasRead and a.GetInboxText and a.GetInboxText(i) or nil
			headers[#headers + 1] = { h = h, invoiceType = a.GetInboxInvoiceInfo and a.GetInboxInvoiceInfo(i),
				body = body }
		end
	end
	local added = Ledger.RecordLetters(headers, Now())
	Ledger.CheckLeaveLetters()
	return added
end

function Ledger.SyncMoney()
	Ledger.lastMoney = api().GetMoney()
end

-- Runs after TakeInboxMoney(index) or AutoLootMailItem(index).
function Ledger.OnTakeMoney(index)
	if not Ledger.db then return end
	local a = api()
	local h = header(index)
	if not h or h.money <= 0 then return end
	local now = Now()
	if Ledger.SeenMail(h, now) or samePending(h, now) then return end
	local invoiceType = a.GetInboxInvoiceInfo and a.GetInboxInvoiceInfo(index)
	local kind, why = Ledger.ClassifyMail(h, invoiceType)
	if Ledger.lastMoney == nil then Ledger.SyncMoney() end
	Ledger.pending[#Ledger.pending + 1] = {
		h = h, now = now, amount = h.money, expires = Clock() + Ledger.PENDING_SECONDS,
		fields = { kind = kind, from = h.sender, amount = h.money, at = now, subject = h.subject, auto = why },
	}
end

local function tradeName()
	local name, surname = api().UnitName("NPC")
	if not name then return nil end
	if surname and surname ~= "" then return name .. " " .. surname end
	return name
end

local function refreshTrade()
	local t = Ledger.trade
	if not t or t.closedAt then return end
	local a = api()
	t.who = tradeName() or t.who
	t.target = a.GetTargetTradeMoney() or 0
	t.player = a.GetPlayerTradeMoney() or 0
end

local function expire()
	local now = Clock()
	for i = #Ledger.pending, 1, -1 do
		if Ledger.pending[i].expires < now then table.remove(Ledger.pending, i) end
	end
	local t = Ledger.trade
	if t and t.closedAt and now > t.closedAt + Ledger.TRADE_GRACE_SECONDS then Ledger.trade = nil end
end

local function commitMail(p)
	local e = Ledger.AddEntry(p.fields)
	Ledger.MarkMailSeen(p.h, p.now)
	if Ledger.IsCounted(e) then
		local received, goal = Ledger.Progress()
		GK.Print(L["GOLD_GOT_MAIL"], Ledger.FormatMoney(e.amount), e.from,
			Ledger.FormatMoney(received), Ledger.FormatMoney(goal))
	else
		GK.Print(L["GOLD_MAIL_LEFT_OUT"], Ledger.FormatMoney(e.amount), Ledger.WhyExcluded(e))
	end
end

-- PLAYER_MONEY: match the change against what is waiting for it.
function Ledger.OnMoney()
	if not Ledger.db then return end
	local money = api().GetMoney()
	local delta = money - (Ledger.lastMoney or money)
	Ledger.lastMoney = money
	expire()
	if delta == 0 then return end
	local t = Ledger.trade
	if t and t.target > 0 and delta == t.target - t.player then
		Ledger.trade = nil
		local e = Ledger.AddEntry({ kind = "trade", from = t.who, amount = t.target, at = Now() })
		local received, goal = Ledger.Progress()
		GK.Print(L["GOLD_GOT_TRADE"], Ledger.FormatMoney(e.amount), e.from,
			Ledger.FormatMoney(received), Ledger.FormatMoney(goal))
		Ledger.Changed()
		return
	end
	local changed = false
	local i = 1
	while i <= #Ledger.pending do
		local p = Ledger.pending[i]
		if delta >= p.amount then
			table.remove(Ledger.pending, i)
			delta = delta - p.amount
			commitMail(p)
			changed = true
		else
			i = i + 1
		end
	end
	if changed then Ledger.Changed() end
end

function Ledger.CheckTabCost()
	local a = api()
	if not (Ledger.GiftsOn() and a.GetGuildBankTabCost and a.GetNumGuildBankTabs) then return end
	local cost, n = a.GetGuildBankTabCost(), a.GetNumGuildBankTabs()
	if Ledger.AdoptClientTabCost(cost, n) then
		GK.Print(L["GOLD_GOAL_FROM_BANK"], Ledger.FormatMoney(cost))
		Ledger.Changed()
	end
end

--- The mailbox and the trade window: the guild lead's only.
Ledger.GIFT_EVENTS = {
	"PLAYER_ENTERING_WORLD", "PLAYER_MONEY", "MAIL_INBOX_UPDATE",
	"TRADE_SHOW", "TRADE_UPDATE", "TRADE_MONEY_CHANGED", "TRADE_ACCEPT_UPDATE", "TRADE_CLOSED",
}
Ledger.EVENTS = {
	"GUILDBANK_UPDATE_TABS", "GUILDBANKLOG_UPDATE", "GUILDBANK_UPDATE_MONEY", "GUILDBANKBAGSLOTS_CHANGED",
}

function Ledger.HandleEvent(event)
	if not Ledger.db then return end
	if event == "PLAYER_ENTERING_WORLD" or event == "MAIL_SHOW" then
		if #Ledger.pending == 0 then Ledger.SyncMoney() end
		if event == "MAIL_SHOW" then Ledger.ScanInbox() end
	elseif event == "MAIL_INBOX_UPDATE" then
		Ledger.ScanInbox()
	elseif event == "PLAYER_MONEY" then
		Ledger.OnMoney()
	elseif event == "TRADE_SHOW" then
		Ledger.SyncMoney()
		Ledger.trade = { who = tradeName(), target = 0, player = 0 }
		refreshTrade()
	elseif event == "TRADE_UPDATE" or event == "TRADE_MONEY_CHANGED" or event == "TRADE_ACCEPT_UPDATE" then
		refreshTrade()
	elseif event == "TRADE_CLOSED" then
		if Ledger.trade and not Ledger.trade.closedAt then Ledger.trade.closedAt = Clock() end
	elseif event == "GUILDBANKFRAME_OPENED" then
		Ledger.CheckTabCost()
		Ledger.bankOpen, tabsAsked = true, 0
		Ledger.QueryBankLogs(false, true)
	elseif event == "GUILDBANK_UPDATE_TABS" then
		Ledger.CheckTabCost()
		-- at the first opening of a session the tabs are not known yet, and only the money log was asked for
		if Ledger.bankOpen and (api().GetNumGuildBankTabs() or 0) > tabsAsked then Ledger.QueryBankLogs(false, true) end
	elseif event == "GUILDBANKFRAME_CLOSED" then
		Ledger.bankOpen = false
	elseif event == "GUILDBANKLOG_UPDATE" then
		Ledger.ScanBankLogs()
	elseif event == "GUILDBANK_UPDATE_MONEY" then
		Ledger.QueryBankLogs(true, false)
	elseif event == "GUILDBANKBAGSLOTS_CHANGED" then
		-- an item moved while the bank is open: the item logs too (2026-12-06), at most every BANK_QUERY_SECONDS
		Ledger.QueryBankLogs(false, false)
	end
end

--- Whether the gifts and letters are kept: the guild lead's install, not one with the bank's addon alone.
function Ledger.GiftsOn() return GK.IsActive("lead") end

function Ledger.InstallHooks()
	local a = api()
	a.hooksecurefunc("TakeInboxMoney", Ledger.OnTakeMoney)
	a.hooksecurefunc("AutoLootMailItem", Ledger.OnTakeMoney)
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Ledger:OnInit(db)
	-- Bound here, not at the top of the file: the top-level count is held
	-- (Tests/boundary-allowlist.txt). Nothing calls it before OnEnable.
	GK.BindAPI("GetInboxNumItems", { "GetInboxNumItems" }, function() return 0 end)
	-- a read letter's words (2026-12-08, "Letters"); MailFrame.lua 781: bodyText first
	GK.BindAPI("GetInboxText", { "GetInboxText" })
	GK.BindAPI("QueryGuildBankLog", { "QueryGuildBankLog" })
	GK.BindAPI("GetNumGuildBankMoneyTransactions", { "GetNumGuildBankMoneyTransactions" }, function() return 0 end)
	GK.BindAPI("GetGuildBankMoneyTransaction", { "GetGuildBankMoneyTransaction" })
	GK.BindAPI("GetNumGuildBankTransactions", { "GetNumGuildBankTransactions" }, function() return 0 end)
	GK.BindAPI("GetGuildBankTransaction", { "GetGuildBankTransaction" })
	Ledger.AdoptOld(db)
	db.goldLedger = Ledger.InitDB(db.goldLedger)
	Ledger.PruneSeen(Now())
end

-- THE GOLD LEDGER'S OLD DATA (2.5.14; here from 3.0.0, out of the core's Core/Init.lua). GoldLedger was its own
-- addon until 2.5.14 and saved to `GoldLedgerDB`, in a file named after ITS folder, so the table only exists while
-- an addon named GoldLedger still loads it: the stub left in that folder declares it and nothing else, and
-- GuildKeeper's .toc OptionalDeps loads the stub first. It is COPIED in once, the first time a GuildKeeper with no
-- ledger of its own sees it; the old table is left as it is. An existing GuildKeeper ledger always wins, as with
-- GuildCrierDB. Runs first in this module's OnInit, which is where the core's Init.lua ran it: after Schema.Load and
-- before any module's OnInit reads db.goldLedger (no other module does).
function Ledger.AdoptOld(db)
	local oldGold = rawget(_G, "GoldLedgerDB")
	local mine = db.goldLedger
	local mineEmpty = type(mine) ~= "table" or type(mine.entries) ~= "table" or #mine.entries == 0
	if type(oldGold) == "table" and mineEmpty and not (type(mine) == "table" and mine.adoptedFrom) then
		local adopted, count = Ledger.Adopt(oldGold)
		if adopted then
			db.goldLedger = adopted
			GK.goldAdopted = count
		end
	end
end

function Ledger:OnEnable()
	-- said once, on the login it happens (it was the core's PLAYER_LOGIN line before 3.0.0)
	if GK.goldAdopted then
		GK.Print(L["GOLD_ADOPTED"], GK.goldAdopted)
	end
	for _, event in ipairs(Ledger.EVENTS) do
		GK.On(event, function() Ledger.HandleEvent(event) end)
	end
	GK.OnWindow("GuildBanker", function() Ledger.HandleEvent("GUILDBANKFRAME_OPENED") end,
		function() Ledger.HandleEvent("GUILDBANKFRAME_CLOSED") end)
	if not Ledger.GiftsOn() then return end
	for _, event in ipairs(Ledger.GIFT_EVENTS) do
		GK.On(event, function() Ledger.HandleEvent(event) end)
	end
	GK.OnWindow("MailInfo", function() Ledger.HandleEvent("MAIL_SHOW") end)
	Ledger.InstallHooks()
end
