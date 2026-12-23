select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Pipeline/RecruiterSetup.lua" -- stamp
-- RecruiterSetup.lua
-- Layer: pipeline. The recruiter setup a guild helper is given (3.0.0): what Recruiting contributes to the
-- core's setup strings (Core/Share.lua).
--
-- The guild lead, 2026-11-27: "a recruiter addon ... i want something so i can give someone something
-- to paste and the configuration is overwritten/imported." The setup carries his whisper lines (the
-- pitches, the Info and flyer whispers, the welcome lines and their pools), how they rotate, every
-- recruiting switch and number (whisper, invite, welcome, the whisper gate), who is looked for (the
-- level range, unguilded only, the level bands, the search order, the chat keywords) and who may be
-- whispered again (the recontact rules). With the watch list the core adds, a helper recruits the way
-- he does. It carries no counts, no learned search state and nobody he has contacted.
-- The level bands go in a setup STRING only: a push drops them (2026-12-09, Core/SyncCatalog.lua Sync.LOCAL_SCAN),
-- since each player's bands are their own and a fresh install has the standard ones (Groups.SettleBands).

local _, GK = ...
local L = GK.L

local Setup = GK.NewModule("RecruiterSetup", "recruiting")
local contributed = false

local function Copy(v) return GK.Schema.Copy(v) end

-- Who is looked for: the search settings a person chooses, not what the search has learned.
local SCAN_KEYS = { "minLevel", "maxLevel", "unguildedOnly", "bandMode", "bandPattern", "manualBands", "order" }
-- Who may be whispered again.
local LEDGER_KEYS = { "recontactEnabled", "recontactDays", "presenceAware",
	-- the removal block and the departure cooldown (2026-12-04): a helper keeps the guild lead's rule
	"kickBlock", "kickBlockDays", "quitCooldownDays" }
-- The message pools, kept whole, with the flags that stop the shipped lines being seeded over them.
local POOLS = {
	{ key = "templates", seeded = "templatesSeeded" },
	{ key = "welcomeTemplates", seeded = "welcomeSeeded" },
	{ key = "welcomeGuildTemplates", seeded = "welcomeGuildSeeded" },
	{ key = "welcomeGroupTemplates", seeded = "welcomeGroupSeeded" },
	{ key = "welcomeRetired" },
}

--- A pitch as a setup carries it: its words and switches, never its counts.
local function Pitch(t)
	if type(t) ~= "table" then return t end
	return { id = t.id, text = t.text, enabled = t.enabled, guilds = Copy(t.guilds) }
end

--- What Recruiting's setup carries, from this GuildKeeper.
function Setup.Collect(db)
	local data = { pipeline = Copy(db.pipeline or {}), scan = {}, ledger = {}, pools = {} }
	for _, k in ipairs(SCAN_KEYS) do data.scan[k] = Copy((db.scan or {})[k]) end
	for _, k in ipairs(LEDGER_KEYS) do data.ledger[k] = (db.ledger or {})[k] end
	for _, pool in ipairs(POOLS) do
		local list = db[pool.key]
		if type(list) == "table" then
			local out = {}
			for i, v in ipairs(list) do out[i] = pool.key == "templates" and Pitch(v) or Copy(v) end
			data.pools[pool.key] = out
		end
	end
	data.chatKeywords = Copy(db.chatKeywords or {})
	data.chatWatchEnabled = db.chatWatchEnabled
	return data
end

--- One setting written through the settings store, so a value the rules refuse is refused here too.
--- A table setting the store does not check (the level bands) is copied in when the shapes agree.
local function SetOne(db, path, value, refused)
	if value == nil then return end
	if type(value) == "table" then
		local section, key = path:match("^(%w+)%.(%w+)$")
		if section and type(db[section]) == "table" and type(db[section][key]) == "table" then
			db[section][key] = Copy(value)
		end
		return
	end
	local ok = GK.Config.Set(path, value)
	if not ok then refused[#refused + 1] = { path = path, value = value } end
end

--- Takes a recruiter setup in. Returns the lines saying what changed.
function Setup.Apply(db, data)
	local refused = {}
	local settings = 0
	for k, v in pairs(type(data.pipeline) == "table" and data.pipeline or {}) do
		if type(k) == "string" then SetOne(db, "pipeline." .. k, v, refused); settings = settings + 1 end
	end
	for _, k in ipairs(SCAN_KEYS) do
		if type(data.scan) == "table" then SetOne(db, "scan." .. k, data.scan[k], refused); settings = settings + 1 end
	end
	for _, k in ipairs(LEDGER_KEYS) do
		if type(data.ledger) == "table" then SetOne(db, "ledger." .. k, data.ledger[k], refused); settings = settings + 1 end
	end
	-- a pair (lowest and highest) can be refused only because its other half was still the old one: once more
	local again = refused
	refused = {}
	for _, r in ipairs(again) do
		if not GK.Config.Set(r.path, r.value) then refused[#refused + 1] = r.path end
	end
	local pitches = 0
	for _, pool in ipairs(POOLS) do
		local list = type(data.pools) == "table" and data.pools[pool.key]
		if type(list) == "table" then
			local copy = {}
			for i, v in ipairs(list) do copy[i] = pool.key == "templates" and Pitch(v) or Copy(v) end
			db[pool.key] = copy
			if pool.seeded then db[pool.seeded] = true end
			if pool.key == "templates" then pitches = #copy end
		end
	end
	db.templateRotationCursor = 0
	if type(data.chatKeywords) == "table" then
		db.chatKeywords = Copy(data.chatKeywords)
		db.chatKeywordsSeeded = true
	end
	if type(data.chatWatchEnabled) == "boolean" then db.chatWatchEnabled = data.chatWatchEnabled end
	local lines = { format(L["SETUP_RECRUITER_LINES"], pitches, settings - #refused) }
	if #refused > 0 then lines[#lines + 1] = format(L["SETUP_RECRUITER_REFUSED"], table.concat(refused, ", ")) end
	return lines
end

function Setup:OnInit()
	if contributed then return end
	contributed = true
	GK.Share.AddRole({
		key = "recruiter", title = "SETUP_RECRUITER_TITLE", needs = { "invite" },
		collect = Setup.Collect, apply = Setup.Apply,
	})
end
