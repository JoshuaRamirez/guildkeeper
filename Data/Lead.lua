select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Data/Lead.lua" -- stamp
-- Lead.lua
-- Layer: data. The guild lead setting, and what the retired GuildKeeper_GM folder hands over once (2026-12-21).
--
-- The guild lead, 2026-12-21: there is no user-facing need for GuildKeeper_GM; its code goes into GuildKeeper, and
-- "the data oriented information like kick exceptions have to be able to sync and be stored locally in the core
-- addon's persistence mechanism". So the gold ledger, the guild records, the message of the day, the Discord claims
-- and the exact join times are the core's modules of capability "lead" (Core/Core.lua GK.CAPABILITIES), dormant like
-- every other feature, and one account-wide setting switches them on: `lead.on` in GuildKeeperDB, a checkbox on the
-- Interface page. The capability brings recruiting, welcoming, kick, promote, demote and the bank too, so the lead never loses
-- a feature to an unticked plugin box (his requirement of 2026-11-28, which GuildKeeper_GM's Keeper.lua met until
-- now). The setting is read when the store loads, before OnInit (Core/Init.lua Start), so a change applies at the
-- next /reload.
--
-- THE CARRY. GuildKeeper_GM is a data-only stub now ("GuildKeeper GM (moved into GuildKeeper)"). Its three files
-- reach the core through the GuildKeeper global and register nothing: Moved.lua sets GK.GMStub (the mark that this
-- account is the lead's, and the Discord invite), Data/GuildLines.lua the guild's wording and earlier wordings on the
-- schema, Data/KickExceptions.lua the hand-written list GK.KickExceptions. Each is carried into GuildKeeperDB once,
-- with a mark in `lead.moved`, so the stub can be removed after one login:
--
--   the lead mark          -> lead.on = true (once: unticking the box afterwards is respected)
--   the Discord invite     -> lead.discordInvite (the About page; the MOTD's {discord} when motd.discord is empty)
--   the earlier wordings   -> lead.wordings, put back on the schema at every load (Lead.Expose), so the migrations
--                             and the two whisper addons that scan Schema.OLD_TEXTS_* still find them
--   the kick exceptions    -> the in-game exception store (Core/Exceptions.lua), which Core/ExceptionSync.lua shares
--                             with guildmates; once per guild, when the guild's key is known (Lead.ImportExceptions)
--
-- THE STUB MUST LOAD ONCE, AND THE CORE NEVER LOADS IT BY ITSELF (2026-12-22). A folder that is unticked in the AddOns
-- list does not load, so nothing is carried from it. Ticking it for the player (C_AddOns.EnableAddOn, then LoadAddOn)
-- is rejected by the suite's design ("Loading a user-disabled addon behind his back",
-- Forever/Docs/guildkeeper-suite/02-research.md), and has not been observed to work within one session on Forever. So
-- an install that has the folder, unloaded and not carried yet, is told so at login and told what to do
-- (Lead.Waiting); no other install ever sees that line. Without the stub the setting is a checkbox like any other.
--
-- Everything here is idempotent: a second login carries nothing again, and a name the store already holds in any
-- state (live, ended, or removed on purpose) is never written over.

local ADDON, GK = ...
local L = GK.L

-- No capability: it must run for every install, so the stub's data reaches the store whether or not lead is on yet.
local Lead = GK.NewModule("Lead")

--- The schema tables and texts that earlier GuildKeepers named and GuildKeeper_GM's GuildLines.lua still sets:
--- carried into lead.wordings and put back on GK.Schema under the same names.
Lead.WORDINGS = { "OLD_TEXTS_V22", "OLD_TEXTS_V24", "OLD_TEXTS_V26", "INFO_TEXT_V31" }
--- The guild's own defaults the stub sets (the Info whisper, the flyer, the welcome follow-up and the MOTD lines),
--- kept under this name so the whisper addons still recognise a welcome sent with the as-shipped follow-up.
Lead.GUILD_DEFAULTS = "OLD_TEXTS_GUILD_DEFAULTS"
--- How often, and how many times, the kick exceptions' import asks again for the guild's key after login.
Lead.RETRY_SECONDS = 10
Lead.RETRY_TRIES = 60

local function Copy(value)
	if type(value) ~= "table" then return value end
	local out = {}
	for k, v in pairs(value) do out[k] = Copy(v) end
	return out
end

--- The `lead` section of a saved table, made when absent (a fresh file has it from the defaults).
local function Section(db)
	if type(db.lead) ~= "table" then db.lead = {} end
	local s = db.lead
	if type(s.wordings) ~= "table" then s.wordings = {} end
	if type(s.moved) ~= "table" then s.moved = {} end
	if type(s.moved.exceptions) ~= "table" then s.moved.exceptions = {} end
	return s
end

--- The retired folder that hands the data over.
Lead.STUB = "GuildKeeper_GM"

--- What the stub handed over this session (GuildKeeper_GM/Moved.lua), or nil.
function Lead.Stub()
	local stub = rawget(GK, "GMStub")
	return type(stub) == "table" and stub or nil
end

--- Puts the carried wordings back on the schema, from the saved table `saved` as the client loaded it (before
--- Schema.Load, so the migrations that read them see them too). A name the schema already has (the stub set it this
--- session) is left as it is. Returns how many were put back.
function Lead.Expose(saved)
	local wordings = type(saved) == "table" and type(saved.lead) == "table" and saved.lead.wordings
	if type(wordings) ~= "table" then return 0 end
	local Schema, put = GK.Schema, 0
	for name, value in pairs(wordings) do
		if type(name) == "string" and (name:find("^OLD_TEXTS_") or name:find("^INFO_TEXT_"))
			and rawget(Schema, name) == nil and (type(value) == "table" or type(value) == "string") then
			Schema[name] = Copy(value)
			put = put + 1
		end
	end
	return put
end

--- Carries what the stub set into `db`, once each. Returns a table of what moved this time (for the diagnostics and
--- the suite): { lead = bool, invite = bool, wordings = n }.
function Lead.Carry(db, now)
	local moved = { lead = false, invite = false, wordings = 0 }
	if type(db) ~= "table" then return moved end
	local stub = Lead.Stub()
	if not stub then return moved end
	now = now or (GK.Now and GK.Now()) or 0
	local s = Section(db)
	if stub.lead == true and (tonumber(s.moved.lead) or 0) <= 0 then
		s.on = true
		s.moved.lead = now
		moved.lead = true
	end
	local invite = stub.discordInvite
	if type(invite) == "string" and invite ~= "" and (tonumber(s.moved.invite) or 0) <= 0 then
		if type(s.discordInvite) ~= "string" or s.discordInvite == "" then s.discordInvite = invite end
		s.moved.invite = now
		moved.invite = true
	end
	local Schema = GK.Schema
	for _, name in ipairs(Lead.WORDINGS) do
		local value = rawget(Schema, name)
		if value ~= nil and s.wordings[name] == nil then
			s.wordings[name] = Copy(value)
			moved.wordings = moved.wordings + 1
		end
	end
	if s.wordings[Lead.GUILD_DEFAULTS] == nil then
		local p, m = Schema.DEFAULTS.pipeline, Schema.DEFAULTS.motd
		s.wordings[Lead.GUILD_DEFAULTS] = { infoMessage = p.infoMessage, flyerMessage = p.flyerMessage,
			welcomeFollowup = p.welcomeFollowup, motdLines = m.lines }
		moved.wordings = moved.wordings + 1
	end
	if moved.wordings > 0 then s.moved.wordings = now end
	return moved
end

--- The step Core/Init.lua runs when the store has loaded and before OnInit: the carry, then the lead capability when
--- the setting is on. Returns true when lead is on.
function Lead.Start(db)
	Lead.moved = Lead.Carry(db)
	local s = type(db) == "table" and db.lead
	if type(s) == "table" and s.on == true then
		return GK.Activate("lead", GK.FOLDER)
	end
	return false
end

--- Whether this session runs the lead's pages (the setting was on when the store loaded).
function Lead.On()
	return GK.IsActive("lead")
end

--- The guild's Discord invite this install holds, or nil (the About page, the MOTD's {discord}).
function Lead.Invite()
	local v = GK.Config and GK.Config.Get("lead.discordInvite")
	return type(v) == "string" and v ~= "" and v or nil
end

-- ---------------------------------------------------------------------------
-- The kick exceptions
-- ---------------------------------------------------------------------------

--- Stops the stub's hand-written list from being read beside the store once its rows are in the store: the store
--- is then the one copy (with its end dates and its removals), and Policy.KickExceptions lists nobody twice.
local function Retire()
	if rawget(GK, "KickExceptions") ~= nil then
		GK.KickExceptions = nil
		if GK.Policy and GK.Policy.InvalidateExceptions then GK.Policy.InvalidateExceptions() end
	end
end

--- Imports the stub's kick exceptions (GK.KickExceptions, `{ name, added, why[, endsAt] }` rows) into the in-game
--- store of `guildKey`, once per guild. A row whose end has passed is skipped, and so is a name the store holds in
--- any state: a live record already says what is wanted, an ended one was let end, and a removal was deliberate.
--- Returns "done" with how many were added and skipped, "already" when this guild was carried before, "noguild"
--- while the guild's key is not known, "otherguild" on a character in another guild than the one the stub names (the
--- list is one guild's, and its reasons would be shared with the other guild's officers), or "nothing" without a list.
function Lead.ImportExceptions(guildKey, now)
	local list = rawget(GK, "KickExceptions")
	local stub = Lead.Stub()
	if type(list) ~= "table" or not stub then return "nothing", 0, 0 end
	local db = GK.db
	if type(db) ~= "table" then return "nothing", 0, 0 end
	guildKey = guildKey or (GK.Ledger and GK.Ledger.GuildKey and GK.Ledger.GuildKey())
	if not guildKey then return "noguild", 0, 0 end
	local guild = stub.guild
	if type(guild) == "string" and guildKey:sub(1, #guild + 1) ~= guild .. "-" then return "otherguild", 0, 0 end
	local s = Section(db)
	if (tonumber(s.moved.exceptions[guildKey]) or 0) > 0 then
		Retire()
		return "already", 0, 0
	end
	local Ex = GK.Exceptions
	if not (Ex and Ex.Put and Ex.Store(guildKey, true)) then return "noguild", 0, 0 end
	now = now or GK.Now()
	local added, skipped = 0, 0
	for _, row in ipairs(list) do
		local name = type(row) == "table" and row[1]
		if type(name) == "string" and name:match("%S") then
			local ends = tonumber(row[4]) or 0
			if Ex.Get(name, guildKey) ~= nil then
				skipped = skipped + 1
			else
				local reason = type(row[3]) == "string" and row[3] or nil
				-- an end that has passed is refused by the store itself (Exceptions.Put), and counts as skipped
				local ok = Ex.Put(name, 0, reason, { force = true, now = now, guildKey = guildKey,
					expiresAt = ends > 0 and ends or nil })
				if ok then added = added + 1 else skipped = skipped + 1 end
			end
		end
	end
	s.moved.exceptions[guildKey] = now
	Lead.imported = { guildKey = guildKey, added = added, skipped = skipped, at = now }
	Retire()
	if added > 0 then GK.Print(L["LEAD_EXCEPTIONS_CARRIED"], added) end
	return "done", added, skipped
end

--- Whether this install has the stub's folder, did not load it this session, and has not carried its data yet: the
--- player is then told to tick it for one login. Reads the client's AddOns list and changes nothing in it.
function Lead.Waiting()
	if Lead.Stub() then return false end
	local s = GK.db and GK.db.lead
	if type(s) == "table" and type(s.moved) == "table" and (tonumber(s.moved.lead) or 0) > 0 then return false end
	local api = rawget(_G, "C_AddOns")
	if type(api) ~= "table" or type(api.GetNumAddOns) ~= "function" or type(api.GetAddOnInfo) ~= "function" then
		return false
	end
	local okCount, count = pcall(api.GetNumAddOns)
	if not okCount or type(count) ~= "number" then return false end
	for i = 1, count do
		local ok, folder = pcall(api.GetAddOnInfo, i)
		if ok and folder == Lead.STUB then return true end
	end
	return false
end

local generation = 0

local function SaySetting(value)
	GK.Print(value and L["LEAD_ON_RELOAD"] or L["LEAD_OFF_RELOAD"])
end

function Lead:OnEnable()
	generation = generation + 1
	local mine, tries = generation, 0
	-- The guild's key is not known for a few seconds after login (Ledger.GuildKey): asked again until it is.
	local function attempt()
		if mine ~= generation then return end
		tries = tries + 1
		if Lead.ImportExceptions() == "noguild" and tries < Lead.RETRY_TRIES and GK.After then
			GK.After(Lead.RETRY_SECONDS, attempt)
		end
	end
	attempt()
	if Lead.Waiting() then GK.Print(L["LEAD_STUB_WAITING"]) end
	-- the checkbox applies at the next load: said when it changes, whoever changed it
	if GK.Config and GK.Config.Watch then
		GK.Config.Watch("lead.on", SaySetting)
	end
end

function Lead:OnDisable()
	generation = generation + 1
end
