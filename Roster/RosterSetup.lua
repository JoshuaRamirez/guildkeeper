select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/RosterSetup.lua" -- stamp
-- RosterSetup.lua
-- Layer: roster. The roster setup a guild helper is given (3.0.0): what Roster contributes to the core's
-- setup strings (Core/Share.lua), and Roster's side of helper mode (Core/Helper.lua).
--
-- The guild lead, 2026-11-27: "a roster addon (kicking, promoting, demoting)". He exports this setup and
-- a helper pastes it. It carries:
--   * the rank ladder and rules (this guild's `rules`) and the roster settings, so the helper's pages and
--     standings read the guild the way his do;
--   * his lists as they stand when he exports: who to remove (his kick list and the people his rules
--     propose), who to promote and to what, who to demote. On the helper's GuildKeeper the Remove,
--     Promote and Demote pages work from these lists alone: he decides, they press, one press per person
--     as always;
--   * his kick exceptions, names only, so a helper never removes anyone on them.
-- It never carries a reason he wrote for a mark or an exception, his notes or his history.

local _, GK = ...
local L = GK.L

local Setup = GK.NewModule("RosterSetup", "roster")
local contributed = false

local function Copy(v) return GK.Schema.Copy(v) end

--- His lists now: { kick = {...}, promote = {...}, demote = {...} }, each { name, to } with `to` the rank
--- a promotion or demotion goes to, when the rules say.
function Setup.Lists(now)
	local plan = GK.Policy.Pass(nil, now)
	local lists, seen = { kick = {}, promote = {}, demote = {} }, { kick = {}, promote = {}, demote = {} }
	local function Add(action, name, to)
		local key = GK.Helper.Key(name)
		if not key or seen[action][key] then return end
		seen[action][key] = true
		lists[action][#lists[action] + 1] = { name = name, to = to }
	end
	for _, action in ipairs({ "kick", "promote", "demote" }) do
		for _, entry in ipairs(plan[action] or {}) do
			local to = entry.verdict and entry.verdict.toRank and GK.Rules.RankName(entry.verdict.toRank) or nil
			Add(action, GK.Demote.ShortName(entry.record.fullName or entry.record.name), to)
		end
	end
	for _, mark in ipairs(GK.Demote.MarkedList() or {}) do
		if not GK.Policy.KickException(mark.name) then Add("kick", mark.name) end
	end
	for _, list in pairs(lists) do
		table.sort(list, function(a, b) return a.name:lower() < b.name:lower() end)
	end
	return lists
end

--- What Roster's setup carries, from this GuildKeeper.
function Setup.Collect(db)
	local _, store = GK.Rules.All()
	local exceptions, exceptionsUntil = {}, {}
	for _, row in ipairs(GK.Policy.KickExceptions()) do
		exceptions[#exceptions + 1] = row.name
		-- a timed one carries its end (3.1.0-build.6), never its reason; a GuildKeeper before 3.1.0-build.6 reads only the names
		if row.expiresAt then exceptionsUntil[row.name] = row.expiresAt end
	end
	return {
		roster = Copy(db.roster or {}),
		rules = Copy(store or {}),
		lists = Setup.Lists(),
		exceptions = exceptions,
		exceptionsUntil = next(exceptionsUntil) and exceptionsUntil or nil,
	}
end

--- Takes a roster setup in: the settings and the rules replaced, his lists and exceptions kept for the
--- pages. Returns the lines saying what changed.
function Setup.Apply(db, data, merge)
	local lines = {}
	if type(data.roster) == "table" then
		-- a push from below the guild master carries no trusted ranks (Core/SyncCatalog.lua, Sync.GM_ONLY): this
		-- GuildKeeper's own stay, never reset to the default
		local trustRank = type(db.roster) == "table" and db.roster.trustRank or nil
		db.roster = Copy(data.roster)
		if db.roster.trustRank == nil then db.roster.trustRank = trustRank end
	end
	local bucket = GK.Ledger.Bucket(GK.Ledger.GuildKey())
	if bucket and type(data.rules) == "table" then
		bucket.rules = Copy(data.rules)
		local list = GK.Rules.All()
		lines[#lines + 1] = format(L["SETUP_ROSTER_RULES"], #(list or {}))
		-- the same change as a rule written here (9 Dec 2026): a macro packed under the old rules is disarmed, and
		-- the pages, tabs and standings show the new ones with no /reload
		GK.Rules.Replaced()
	end
	-- a setup pushed by the courier sync carries no lists and no exceptions (Core/SyncCatalog.lua, SETUP_PRIVATE):
	-- the helper's lists are then left as they are, and helper mode is not switched on
	if type(data.lists) == "table" or type(data.exceptions) == "table" then
		local lists = type(data.lists) == "table" and data.lists or {}
		GK.Helper.SetLists(lists, data.exceptions, merge, data.exceptionsUntil)
		-- the lists this setup carries, in the words of the pages that use them (a kicker or promoter setup carries some)
		if lists.kick and not (lists.promote or lists.demote) then
			lines[#lines + 1] = format(L["SETUP_KICKER_LISTS"], #lists.kick)
		elseif (lists.promote or lists.demote) and not lists.kick then
			lines[#lines + 1] = format(L["SETUP_PROMOTER_LISTS"], #(lists.promote or {}), #(lists.demote or {}))
		else
			lines[#lines + 1] = format(L["SETUP_ROSTER_LISTS"], #(lists.kick or {}), #(lists.promote or {}), #(lists.demote or {}))
		end
	end
	if type(data.exceptions) == "table" and #data.exceptions > 0 then
		lines[#lines + 1] = format(L["SETUP_ROSTER_EXCEPTIONS"], #data.exceptions)
	end
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
	if GK.DemoteFrame and GK.DemoteFrame.Update then GK.DemoteFrame.Update() end
	return lines
end

--- A helper removed, promoted or demoted someone his lists named (results taken in on his side): a
--- removal comes off his kick list.
local function OnHelped(act, name)
	if act == "removed" then GK.Demote.Unmark(name) end
	if GK.Roster and GK.Roster.InvalidateReadyCounts then GK.Roster.InvalidateReadyCounts() end
end

--- The part of a roster setup a kicker or promoter setup carries (2026-11-28): the same rules and settings, and
--- only that role's lists (the kicker's also the exceptions, names only).
local function Only(actions, withExceptions)
	return function(db)
		local data = Setup.Collect(db)
		local lists = {}
		for _, action in ipairs(actions) do lists[action] = data.lists[action] end
		data.lists = lists
		if not withExceptions then data.exceptions, data.exceptionsUntil = nil, nil end
		return data
	end
end

--- Takes a kicker or promoter setup in: as Apply, with only the lists it carries replaced (Helper.SetLists merge).
function Setup.ApplyPart(db, data)
	return Setup.Apply(db, data, true)
end

function Setup:OnInit()
	if contributed then return end
	contributed = true
	-- The combined role, as before, where both kicking and promoting are switched on (the guild lead setting, or the
	-- Kicker and Promoter plugins together).
	if GK.IsActive("kick") and (GK.IsActive("promote") or GK.IsActive("demote")) then
		GK.Share.AddRole({
			key = "roster", title = "SETUP_ROSTER_TITLE", needs = { "remove", "promote", "demote" },
			collect = Setup.Collect, apply = Setup.Apply,
		})
	end
	GK.Bus.Subscribe("helped", OnHelped)
end

-- A role per plugin (2026-11-28): a helper given only GuildKeeper Kicker takes a kicker setup, one given only
-- GuildKeeper Promoter a promoter setup.
local KickerRole = GK.NewModule("KickerSetup", "kick")
function KickerRole:OnInit()
	GK.Share.AddRole({
		key = "kicker", title = "SETUP_KICKER_TITLE", needs = { "remove" },
		collect = Only({ "kick" }, true), apply = Setup.ApplyPart,
	})
end

local PromoterRole = GK.NewModule("PromoterSetup", "promote")
function PromoterRole:OnInit()
	GK.Share.AddRole({
		key = "promoter", title = "SETUP_PROMOTER_TITLE", needs = { "promote", "demote" },
		collect = Only({ "promote", "demote" }, false), apply = Setup.ApplyPart,
	})
end
