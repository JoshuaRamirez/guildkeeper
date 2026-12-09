select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/WhatsNew.lua" -- stamp
-- WhatsNew.lua
-- Layer: infrastructure. The "what's new" window's rules: which addon's notes are new, when they may show, and the
-- record that they were seen (2026-12-08; the guild lead, with a picture of a "New in ..." window: "i like this for
-- my addons"). The window itself is UI/WhatsNewFrame.lua; GuildKeeper's and its plugins' notes are
-- Data/ReleaseNotes.lua.
--
-- ONE IMPLEMENTATION FOR EVERY ADDON. Any addon feeds it through the suite's one global:
--
--   local GK = rawget(_G, "GuildKeeper")
--   if GK and GK.WhatsNew then
--     GK.WhatsNew.Register("BoL_Whispers", { name = "BoL Whispers", version = "0.3.0", sections = {
--       { heading = "Whispers", items = { "**Shift-click** a name to ..." } } } })
--   end
--
-- and its own slash command can call GK.WhatsNew.Open("BoL_Whispers"). `**word**` is drawn in gold. A section may
-- carry `picture = { texture = "Interface\\AddOns\\<Folder>\\Media\\<file>", width = w, height = h }`, a texture
-- the addon ships; nothing else is accepted, so a picture is never a placeholder.
--
-- THE RULES.
--   * Once per version, PER ACCOUNT: the record is GuildKeeperDB.whatsNew (account-wide saved variables), key ->
--     the version last seen. Ten characters see an update once, not ten times; the notes are about the addon, not
--     the character.
--   * A first install shows nothing: GuildKeeper starting from no saved data (GK.startedEmpty), or an addon that
--     says `fresh = true`, records the current version quietly. An upgrade, or an addon whose notes were never
--     seen, shows them.
--   * Never in combat: the check runs DELAY seconds after login; in combat it waits for PLAYER_REGEN_ENABLED, and a
--     window that is up when combat starts is put away and comes back after it, not counted as seen.
--   * Got it or the X records the version and shows the next addon's notes. Several addons with new notes are
--     QUEUED, one window at a time with "1 of 3" beside the button, so each keeps the "New in <Addon> <version>"
--     title of the picture and each is recorded on its own (a /reload half-way shows only the rest).
--   * /gk new reopens every installed addon's notes; /gk new <addon> one of them.

local _, GK = ...
local L = GK.L

local WhatsNew = GK.NewModule("WhatsNew")

--- Seconds after login before the first check, so the window does not land on top of the loading screen's end.
WhatsNew.DELAY = 6

--- The colour key words are drawn in: the game's gold (NORMAL_FONT_COLOR).
WhatsNew.GOLD = "|cffffd100"

local specs = {}      -- key -> spec
local order = {}      -- keys, in registration order
local queue = {}      -- keys waiting to be shown
local state = { checked = false, waitCombat = false, showing = nil, manual = false, position = 0, total = 0 }

--- `**word**` drawn in gold; everything else as written.
function WhatsNew.Mark(text)
	if type(text) ~= "string" then return "" end
	return (text:gsub("%*%*(.-)%*%*", WhatsNew.GOLD .. "%1|r"))
end

--- Whether `picture` is a texture an addon ships: a path under Interface\AddOns\<Folder>\, with a size.
function WhatsNew.ValidPicture(picture)
	if type(picture) ~= "table" or type(picture.texture) ~= "string" then return false end
	if not picture.texture:lower():match("^interface[\\/]addons[\\/][%w_]+[\\/]") then return false end
	local w, h = tonumber(picture.width), tonumber(picture.height)
	return w ~= nil and h ~= nil and w >= 16 and h >= 16 and w <= 400 and h <= 300
end

--- A copy of `spec` with every field checked, or nil and why.
local function Clean(key, spec)
	if type(key) ~= "string" or key == "" then return nil, "key" end
	if type(spec) ~= "table" then return nil, "spec" end
	if type(spec.version) ~= "string" or spec.version == "" then return nil, "version" end
	if type(spec.sections) ~= "table" or #spec.sections == 0 then return nil, "sections" end
	local out = {
		key = key,
		name = type(spec.name) == "string" and spec.name ~= "" and spec.name or key,
		version = spec.version,
		fresh = spec.fresh == true,
		shown = type(spec.shown) == "function" and spec.shown or nil,
		sections = {},
	}
	for _, section in ipairs(spec.sections) do
		if type(section) ~= "table" or type(section.items) ~= "table" or #section.items == 0 then return nil, "items" end
		local items = {}
		for _, item in ipairs(section.items) do
			if type(item) ~= "string" or item == "" then return nil, "item" end
			items[#items + 1] = item
		end
		local picture = nil
		if section.picture ~= nil then
			if not WhatsNew.ValidPicture(section.picture) then return nil, "picture" end
			picture = { texture = section.picture.texture, width = tonumber(section.picture.width),
				height = tonumber(section.picture.height) }
		end
		out.sections[#out.sections + 1] = {
			heading = type(section.heading) == "string" and section.heading ~= "" and section.heading or nil,
			items = items,
			picture = picture,
		}
	end
	return out
end

--- Adds (or replaces) an addon's notes. True, or false and what was wrong. A registration after the login check
--- is checked at once, so an addon loaded on demand still shows its notes.
function WhatsNew.Register(key, spec)
	local clean, why = Clean(key, spec)
	if not clean then return false, why end
	if not specs[key] then order[#order + 1] = key end
	specs[key] = clean
	if state.checked then WhatsNew.Check() end
	return true
end

--- The notes registered under `key`, or nil.
function WhatsNew.Spec(key)
	return specs[key]
end

--- The registered keys, in registration order.
function WhatsNew.Keys()
	local out = {}
	for i, key in ipairs(order) do out[i] = key end
	return out
end

--- The account's record, key -> the version last seen (GuildKeeperDB.whatsNew); nil before the store loads.
function WhatsNew.Seen()
	local db = GK.db
	if type(db) ~= "table" then return nil end
	if type(db.whatsNew) ~= "table" then db.whatsNew = {} end
	return db.whatsNew
end

--- Whether the addon behind `key` is installed and running (its spec's `shown`, else yes).
local function Installed(spec)
	if not spec.shown then return true end
	local ok, yes = pcall(spec.shown)
	return ok and yes == true
end

--- Whether `key`'s notes are new on this account: installed, and its version is not the one last seen.
function WhatsNew.IsNew(key)
	local spec, seen = specs[key], WhatsNew.Seen()
	if not spec or not seen or not Installed(spec) then return false end
	return seen[key] ~= spec.version
end

--- The keys whose notes are new, in registration order.
function WhatsNew.Pending()
	local out = {}
	for _, key in ipairs(order) do
		if WhatsNew.IsNew(key) then out[#out + 1] = key end
	end
	return out
end

local function Queued(key)
	for _, k in ipairs(queue) do if k == key then return true end end
	return state.showing == key
end

--- The login check: a first install is recorded quietly, then every addon with new notes is queued and the first
--- shown (unless in combat). Returns how many are waiting, the one on screen included.
function WhatsNew.Check()
	state.checked = true
	if GK.inert then return 0 end
	local seen = WhatsNew.Seen()
	if not seen then return 0 end
	for _, key in ipairs(order) do
		local spec = specs[key]
		if seen[key] == nil and (GK.startedEmpty or spec.fresh) and Installed(spec) then
			seen[key] = spec.version
		end
	end
	for _, key in ipairs(WhatsNew.Pending()) do
		if not Queued(key) then
			queue[#queue + 1] = key
			state.total = state.total + 1
		end
	end
	WhatsNew.ShowNext()
	return #queue + (state.showing and 1 or 0)
end

local function InCombat()
	return GK.API and GK.API.InCombatLockdown and GK.API.InCombatLockdown() == true
end

--- Shows the next queued addon's notes. False when one is already up, nothing waits, or (unless the player asked
--- with /gk new) the player is in combat, when it waits for the end of combat.
function WhatsNew.ShowNext()
	if state.showing then return false end
	if #queue == 0 then
		state.position, state.total, state.manual = 0, 0, false
		return false
	end
	if not state.manual and InCombat() then
		state.waitCombat = true
		return false
	end
	local key = table.remove(queue, 1)
	state.showing = key
	state.position = state.position + 1
	if GK.WhatsNewFrame and GK.WhatsNewFrame.Show then
		GK.WhatsNewFrame.Show(specs[key], state.position, state.total)
	end
	return true
end

--- What is on screen: its key, its place in the run and the run's length; nil when nothing is.
function WhatsNew.Showing()
	return state.showing, state.position, state.total
end

--- Got it or the X: records the version on screen as seen and shows the next. `how` is "gotit" or "close" (kept
--- for /gk diag and the tests). Returns the key dismissed, or nil when nothing was up.
function WhatsNew.Dismiss(how)
	local key = state.showing
	if not key then return nil end
	local seen = WhatsNew.Seen()
	if seen and specs[key] then seen[key] = specs[key].version end
	state.showing = nil
	state.lastDismiss = how
	if GK.WhatsNewFrame and GK.WhatsNewFrame.Hide then GK.WhatsNewFrame.Hide() end
	WhatsNew.ShowNext()
	return key
end

--- The key a typed word names: the key itself, its name, or a word of either ("recruiter", "gk", "core").
function WhatsNew.Find(word)
	word = type(word) == "string" and word:lower():gsub("^%s+", ""):gsub("%s+$", "") or ""
	if word == "" then return nil end
	if word == "gk" or word == "core" then word = GK.FOLDER:lower() end
	for _, key in ipairs(order) do
		if key:lower() == word or specs[key].name:lower() == word then return key end
	end
	for _, key in ipairs(order) do
		local name = specs[key].name:lower()
		if key:lower():find(word, 1, true) or name:find(word, 1, true) then return key end
	end
	return nil
end

--- /gk new [addon]: every installed addon's notes again, or one addon's. Shown even in combat (the player asked).
--- Returns how many were put up, or nil and the names known when the word names none.
function WhatsNew.Open(word)
	local keys = {}
	if type(word) == "string" and word:match("%S") then
		local key = WhatsNew.Find(word)
		if not key then return nil end
		keys[1] = key
	else
		for _, key in ipairs(order) do
			if Installed(specs[key]) then keys[#keys + 1] = key end
		end
	end
	local n = #keys
	if n == 0 then return 0 end
	queue = keys   -- ShowNext takes from this table, so the count is read first
	state.showing = nil
	state.manual = true
	state.position, state.total = 0, n
	WhatsNew.ShowNext()
	return n
end

--- Combat began: a window put up by the login check is put away, not counted as seen, and comes back after.
function WhatsNew.CombatStarted()
	if state.showing and not state.manual then
		table.insert(queue, 1, state.showing)
		state.showing = nil
		state.position = state.position - 1
		state.waitCombat = true
		if GK.WhatsNewFrame and GK.WhatsNewFrame.Hide then GK.WhatsNewFrame.Hide() end
	end
end

--- Combat ended: what waited for it is shown.
function WhatsNew.CombatEnded()
	if not state.waitCombat then return end
	state.waitCombat = false
	WhatsNew.ShowNext()
end

--- Whether a window waits for the end of combat.
function WhatsNew.WaitingForCombat()
	return state.waitCombat
end

--- The names known to /gk new, for its help.
function WhatsNew.Names()
	local out = {}
	for _, key in ipairs(order) do
		if Installed(specs[key]) then out[#out + 1] = specs[key].name end
	end
	return out
end

--- Forgets the session's queue (the tests' fresh start; a /reload does this by itself).
function WhatsNew.ResetSession()
	queue = {}
	state = { checked = false, waitCombat = false, showing = nil, manual = false, position = 0, total = 0 }
end

function WhatsNew:OnInit()
	local slash = GK.SlashCommands
	if slash and slash.Register then
		slash.Register("new", L["CMD_HELP_NEW"], function(rest)
			local n = WhatsNew.Open(rest)
			if n == nil then
				GK.Warn(L["WN_UNKNOWN"], tostring(rest), table.concat(WhatsNew.Names(), ", "))
			elseif n == 0 then
				GK.Print(L["WN_NONE"])
			end
		end)
	end
end

function WhatsNew:OnEnable()
	GK.On("PLAYER_REGEN_DISABLED", WhatsNew.CombatStarted)
	GK.On("PLAYER_REGEN_ENABLED", WhatsNew.CombatEnded)
	GK.After(WhatsNew.DELAY, WhatsNew.Check)
end

--- Stops listening for combat and puts the window away (nothing is recorded).
function WhatsNew:OnDisable()
	GK.Off("PLAYER_REGEN_DISABLED", WhatsNew.CombatStarted)
	GK.Off("PLAYER_REGEN_ENABLED", WhatsNew.CombatEnded)
	if GK.WhatsNewFrame and GK.WhatsNewFrame.Hide then GK.WhatsNewFrame.Hide() end
	WhatsNew.ResetSession()
end
