select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Roster/Motd.lua" -- stamp
-- Motd.lua
-- Layer: roster. The guild's message of the day, changed once a day from the
-- guild lead's own lines (2.5.12).
--
-- The guild lead, 2026-11-20: "i need a motd that will update every day
-- somehow, so a guild keeper extension".
--
-- WHAT "EVERY DAY" CAN MEAN TO AN ADDON. An addon runs only while the game
-- does, so nothing changes the message while nobody is logged in. What this
-- module does instead: on the first login of a new day by a character whose
-- rank may edit the message, and at midnight while one is online, it sets that
-- day's line. A day nobody with the right logs in keeps yesterday's message.
--
-- ONCE A DAY, AND NEVER A FIGHT.
--   * One automatic try per guild per day, confirmed or not. A refusal or a
--     silence is said once and not retried until tomorrow; "Set today's now"
--     on the page is the player's own retry.
--   * A change made by someone else is left for the day. Seen live (a
--     GUILD_MOTD that is not ours), it holds the rest of today. Made while we
--     were offline, it is seen at the next login as a message that is neither
--     what we last set nor what we last saw; that day is held too, and the day
--     after it is replaced. The page says which.
--
-- THE CLIENT. `C_GuildInfo.SetMOTD` is what Blizzard's own editor and the
-- /gmotd command call (Guides/AddonDevelopment.md §1t). Its documentation
-- flags it HasRestrictions, as it does SendChatMessage, which addons call
-- freely; whether Forever lets an addon call it is not yet observed (G-F14).
-- So a refusal is watched for (ADDON_ACTION_FORBIDDEN / _BLOCKED naming this
-- addon), and every set is confirmed against what the server echoes back
-- (GUILD_MOTD) rather than assumed. A refused call switches the automatic set
-- off and the page offers the line as a /gmotd command to paste instead.
--
-- NEVER IN COMBAT. The client's taint.log, 2026-11-21: "An action was blocked
-- in combat because of taint from GuildKeeper - pcall() Core/Compat.lua:71
-- GetMOTD() / Roster/Motd.lua:302 Inputs() / Motd.lua:389 Check()". The minute
-- tick looked at the message in the middle of a fight. Nothing here reads or
-- sets the message while InCombatLockdown() is true: the look answers
-- "combat" and runs again on PLAYER_REGEN_ENABLED (or the next tick after the
-- fight), and a confirming read due in combat waits for the fight to end. A
-- refused READ is not a refused set, so it never switches the daily set off.

-- The guild lead's (capability "lead", 2026-12-21; a file of GuildKeeper_GM until then): its module is dormant, and
-- registers nothing, unless the lead setting is on (Data/Lead.lua).
local ADDON, GK = ...
local L = GK.L

local Motd = GK.NewModule("Motd", "lead")

-- ---------------------------------------------------------------------------
-- Client calls
-- ---------------------------------------------------------------------------

GK.BindAPI("SetMOTD", { "C_GuildInfo.SetMOTD", "GuildSetMOTD" })
GK.BindAPI("GetMOTD", { "C_GuildInfo.GetMOTD", "GetGuildRosterMOTD" }, function() return "" end)
-- The rank flag. Absent means not allowed, as for every permission flag
-- (Core/Compat.lua, "Rank permissions").
GK.BindAPI("CanEditMOTD", { "CanEditMOTD" }, function() return false end)

-- ---------------------------------------------------------------------------
-- Constants
-- ---------------------------------------------------------------------------

--- The most one message of the day holds, in BYTES. Blizzard's own editor
--- caps the box at 255 LETTERS (Blizzard_Communities/GuildInfo.lua,
--- CommunitiesGuildTextEditFrame_SetType); 255 bytes is never more than that
--- in either unit. What the server itself keeps is checked on every set
--- (the echo is compared with what was sent) and shown if it is less.
Motd.LIMIT = 255

--- At most this many lines, the Info message's own cap (Data/Config.lua).
Motd.MAX_LINES = 24

--- A wait for the server's echo before the set is called unconfirmed.
Motd.CONFIRM_WAIT = 5

--- After login, the first check waits for the message itself (GUILD_MOTD) or
--- this long, so a message not yet sent to the client is not mistaken for a
--- blank one somebody chose.
Motd.READY_WAIT = 20

--- How often the day is looked at while online, for midnight.
Motd.TICK = 60

--- Each placeholder at its longest, in bytes, for the box counters.
--- {weekday} is the longest weekday name in the client's language and
--- {discord} is the Discord text as it is now (Motd.TokenBytes).
Motd.WORST_BYTES = { date = 10, members = 4, joined = 4 }

-- ---------------------------------------------------------------------------
-- Lines and placeholders
-- ---------------------------------------------------------------------------

--- The saved lines, in order, blank ones included (one line to a message).
function Motd.Lines(text)
	return GK.Text.Lines(text == nil and GK.Config.Get("motd.lines") or text)
end

--- The lines that would be used: the non-blank ones, with their box numbers.
function Motd.Usable(lines)
	local out = {}
	for i = 1, #lines do
		if lines[i]:find("%S") then out[#out + 1] = i end
	end
	return out
end

local function WeekdayBytes()
	local most = 0
	for d = 0, 6 do
		local name = L["MOTD_WEEKDAY_" .. d]
		if type(name) == "string" and #name > most then most = #name end
	end
	return most
end

--- The text {discord} becomes: the page's own Discord text, or, while that is empty, the guild's invite the install holds
--- (lead.discordInvite, carried from the retired GuildKeeper_GM, 2026-12-21; Data/Lead.lua). `discord` stands in for
--- the page's text (a box being typed in).
function Motd.DiscordText(discord)
	if discord == nil then discord = GK.Config.Get("motd.discord") end
	if type(discord) ~= "string" or discord == "" then
		discord = GK.Lead and GK.Lead.Invite() or ""
	end
	return discord
end

--- What one placeholder can add at most, in bytes; 0 for an unknown one.
function Motd.TokenBytes(token, discord)
	token = token:lower()
	if token == "weekday" then return WeekdayBytes() end
	if token == "discord" then
		return #Motd.DiscordText(discord)
	end
	return Motd.WORST_BYTES[token] or 0
end

--- The most bytes `line` can be once its placeholders are filled in.
--- `discord` stands in for the saved Discord text (a box being typed in).
function Motd.Bytes(line, discord)
	if type(line) ~= "string" then return 0 end
	local bytes = #line
	for token in line:gmatch("{(%w+)}") do
		bytes = bytes - (#token + 2) + Motd.TokenBytes(token, discord)
	end
	return bytes
end

function Motd.Fits(line, discord)
	return Motd.Bytes(line, discord) <= Motd.LIMIT
end

--- A refusal for a box: nil when `text` may stand, else why not. A line that
--- is already over (saved by hand) may be shortened, never lengthened.
function Motd.RefuseTooLong(text, old)
	local bytes = Motd.Bytes(text)
	if bytes <= Motd.LIMIT or bytes <= Motd.Bytes(old) then return nil end
	return format(L["MOTD_TOO_LONG"], bytes, Motd.LIMIT)
end

--- The first line of `lines` (a list) that would not fit with `discord`, or nil.
function Motd.FirstTooLong(lines, discord)
	for i = 1, #lines do
		if not Motd.Fits(lines[i], discord) then return i end
	end
	return nil
end

--- Members who joined in the last 7 days, by the census. A `since` date is a
--- floor ("in the guild at least since"), not a join, so it is never counted.
function Motd.JoinedThisWeek(now)
	now = now or GK.Now()
	local current = GK.Census and GK.Census.Current() or {}
	local n = 0
	for _, record in ipairs(current) do
		if record.joinedAt and record.tenureFrom ~= GK.Census.SINCE
			and record.joinedAt >= now - 7 * 86400 and record.joinedAt <= now then
			n = n + 1
		end
	end
	return n
end

local function MemberCount()
	local total = GK.API.GetNumGuildMembers()
	if type(total) == "number" and total > 0 then return total end
	return #(GK.Census and GK.Census.Current() or {})
end

--- The values the placeholders take now.
function Motd.Values(now)
	now = now or GK.Now()
	return {
		date = date("%Y-%m-%d", now),
		weekday = L["MOTD_WEEKDAY_" .. tonumber(date("%w", now))],
		members = tostring(MemberCount()),
		joined = tostring(Motd.JoinedThisWeek(now)),
		discord = Motd.DiscordText(),
	}
end

--- `line` with its placeholders filled in. An unknown placeholder becomes
--- nothing, as in the whisper templates, and the spaces around it close up.
function Motd.Resolve(line, values)
	values = values or Motd.Values()
	local text = (line or ""):gsub("{(%w+)}", function(token)
		return values[token:lower()] or ""
	end)
	text = text:gsub("  +", " "):gsub("^%s+", ""):gsub("%s+$", "")
	text = text:gsub(" ([,.!?:;])", "%1")
	return text
end

-- ---------------------------------------------------------------------------
-- The day's state, kept per guild
-- ---------------------------------------------------------------------------

--- Today, as the local calendar has it ("2026-11-20").
function Motd.Today(now)
	return date("%Y-%m-%d", now or GK.Now())
end

--- This guild's record, or nil outside a guild. Kept in the guild's bucket so
--- an alt in another guild never takes this guild's day.
function Motd.State()
	local key = GK.Ledger.GuildKey()
	local bucket = key and GK.Ledger.Bucket(key)
	if not bucket then return nil end
	if type(bucket.motd) ~= "table" then bucket.motd = {} end
	return bucket.motd
end

--- Which box today's message comes from: chosen once a day and kept, so the
--- preview is what will be set. In order, the next usable line after the
--- last one set; at random, any usable line but the last one set.
function Motd.Pick(state, today, lines)
	lines = lines or Motd.Lines()
	local usable = Motd.Usable(lines)
	if #usable == 0 then return nil end
	if state and state.planDay == today and state.planIndex
		and lines[state.planIndex] and lines[state.planIndex]:find("%S") then
		return state.planIndex
	end
	local last = state and state.lastIndex or 0
	local index
	if GK.Config.Get("motd.order") == "random" then
		local choices = {}
		for _, i in ipairs(usable) do
			if i ~= last or #usable == 1 then choices[#choices + 1] = i end
		end
		index = choices[math.random(#choices)]
	else
		index = usable[1]
		for _, i in ipairs(usable) do
			if i > last then index = i break end
		end
	end
	if state then state.planDay, state.planIndex = today, index end
	return index
end

--- Today's message as it would be set now, and its box number.
function Motd.Preview(now)
	local state = Motd.State()
	local today = Motd.Today(now)
	if state and state.day == today and state.text then
		return state.text, state.lastIndex
	end
	local lines = Motd.Lines()
	local index = Motd.Pick(state, today, lines)
	if not index then return nil end
	return Motd.Resolve(lines[index], Motd.Values(now)), index
end

-- ---------------------------------------------------------------------------
-- Deciding
-- ---------------------------------------------------------------------------

--- Why today's message would or would not be set automatically now. Pure:
--- everything it reads is in `s`, so every branch is testable.
---
--- s = { enabled, inGuild, canEdit, ready, today, current, state }
--- @return string verdict  "set", or the reason not to
function Motd.Decide(s)
	if not s.enabled then return "off" end
	if not s.inGuild then return "noguild" end
	if not s.canEdit then return "norank" end
	local st = s.state or {}
	if st.blocked then return "blocked" end
	if st.day == s.today then return "done" end
	if st.triedDay == s.today then return "tried" end
	if st.heldDay == s.today then return "held" end
	if s.combat then return "combat" end
	if not s.ready then return "waiting" end
	if not s.hasLine then return "nolines" end
	-- Changed by someone else since we last looked: theirs for today. A read
	-- that came back nil or empty is not knowing the message, never a change:
	-- taken as one, it held the day and skipped that day's line.
	local known = type(s.current) == "string" and s.current ~= ""
	if known and st.seen ~= nil and s.current ~= st.seen and s.current ~= st.text then
		return "changed"
	end
	return "set"
end

-- ---------------------------------------------------------------------------
-- Setting
-- ---------------------------------------------------------------------------

local session = { motdSeen = false, enabledAt = nil, pending = nil, checking = false, deferred = false }
Motd.session = session

local function Notify()
	GK.Bus.Changed()
end

--- True while the client is in combat lockdown: no read and no set of the
--- message then (taint.log, 2026-11-21).
local function InCombat()
	return GK.API.InCombatLockdown() == true
end
Motd.InCombat = InCombat

--- The message as the client has it, or nil when it cannot be read now (in
--- combat, or a value the client will not let an addon read).
local function ReadMOTD()
	if InCombat() then return nil end
	local text = GK.API.GetMOTD()
	if GK.API.IsSecret(text) or type(text) ~= "string" then return nil end
	return text
end

local function Inputs(now)
	local state = Motd.State()
	local today = Motd.Today(now)
	local lines = Motd.Lines()
	local combat = InCombat()
	return {
		combat = combat,
		enabled = GK.Config.Get("motd.enabled") == true,
		inGuild = GK.API.IsInGuild() and state ~= nil,
		canEdit = GK.API.CanEditMOTD() == true,
		ready = session.motdSeen or (session.enabledAt ~= nil
			and ((GK.API.GetTime() or 0) - session.enabledAt) >= Motd.READY_WAIT),
		today = today,
		-- nil when it is not known (in combat, or nothing came back)
		current = ReadMOTD(),
		state = state,
		hasLine = #Motd.Usable(lines) > 0,
	}
end

--- What the page shows about today: the verdict and what goes with it.
function Motd.Status(now)
	local s = Inputs(now)
	return Motd.Decide(s), s
end

--- Whether `got`, read back after a set, is the message that was set: all of it, or the start of it where the server
--- cut it. A message that was there before the set and happens to begin the new one is not: the set was refused.
local function IsOurs(got, pending)
	if got == pending.text then return true end
	return got ~= "" and got ~= pending.before and pending.text:sub(1, #got) == got
end

local function Finish(state, got, how)
	local p = session.pending
	session.pending = nil
	if not p then return end
	state.day = p.day
	state.text = got
	state.by = p.by
	state.at = GK.Now()
	state.lastIndex = p.index
	state.seen = got
	state.kept = (#got < #p.text) and #got or nil
	if state.kept then
		GK.Warn(L["MOTD_SET_CUT"], #got, #p.text)
	else
		GK.Print(L["MOTD_SET"], got)
	end
	Notify()
	return how
end

--- Asks the client to set today's message. `manual` is the page's button:
--- it sets whatever the day's state, and clears a refusal to try once more.
--- @return boolean asked
function Motd.Apply(now, manual)
	local state = Motd.State()
	if not state or not GK.API.IsInGuild() then return false end
	if not GK.API.CanEditMOTD() then
		if manual then GK.Warn(L["MOTD_NO_RANK"]) end
		return false
	end
	if InCombat() then
		if manual then GK.Warn(L["MOTD_IN_COMBAT"]) end
		session.deferred = true
		return false
	end
	local today = Motd.Today(now)
	local lines = Motd.Lines()
	local index = Motd.Pick(state, today, lines)
	if not index then
		if manual then GK.Warn(L["MOTD_NO_LINES"]) end
		return false
	end
	local text = Motd.Resolve(lines[index], Motd.Values(now))
	if #text > Motd.LIMIT then text = GK.Lib.Chat.Split(text, Motd.LIMIT)[1] or "" end
	if manual then state.blocked = nil end
	state.triedDay = today

	local before = ReadMOTD()
	if before == text then
		-- Already says it: nothing to send, the day is done.
		session.pending = { text = text, day = today, index = index,
		                    by = GK.API.UnitName("player") or "?" }
		Finish(state, text, "same")
		return true
	end

	session.pending = { text = text, day = today, index = index,
	                    by = GK.API.UnitName("player") or "?", at = (GK.API.GetTime() or 0), before = before }
	local mine = session.pending
	GK.API.SetMOTD(text)
	local function Confirm()
		if session.pending ~= mine then return end
		-- a fight began after the set: the confirming read waits it out
		if InCombat() then GK.After(Motd.CONFIRM_WAIT, Confirm) return end
		local got = ReadMOTD() or ""
		if IsOurs(got, mine) then
			Finish(state, got, "read")
		else
			session.pending = nil
			GK.Warn(L["MOTD_UNCONFIRMED"], (GK.SlashCommandText("GUILD_MOTD", "/gmotd")))
			Notify()
		end
	end
	GK.After(Motd.CONFIRM_WAIT, Confirm)
	Notify()
	return true
end

local function Look(now)
	local verdict, s = Motd.Status(now)
	-- in combat nothing is read: look again when the fight ends
	session.deferred = verdict == "combat"
	if verdict == "changed" then
		s.state.heldDay = s.today
		s.state.seen = s.current
		GK.Print(L["MOTD_HELD"])
		Notify()
	elseif verdict == "set" then
		Motd.Apply(now, false)
	end
	return verdict
end

--- Looks at the day and sets it if today calls for it. Idempotent: called at
--- login, on every message the server sends, at midnight and on roster
--- updates, and does something at most once a day.
---
--- The look runs under pcall, so `checking` is cleared whatever happens: one
--- raise in Status, Values or Apply used to leave it set, and every later
--- look returned at once for the rest of the session. A raise is said once
--- per session in the core's own words (ERR_HANDLER), not every minute.
function Motd.Check(now)
	if GK.inert or session.checking or session.pending then return end
	session.checking = true
	local ok, verdict = pcall(Look, now)
	session.checking = false
	if ok then return verdict end
	local err = tostring(verdict)
	session.reported = session.reported or {}
	if not session.reported[err] then
		session.reported[err] = true
		GK.Warn(L["ERR_HANDLER"], ADDON .. " Motd.Check", err)
	end
	return nil
end

--- The server's message, at login and on every change (GUILD_MOTD).
function Motd.OnMotd(text)
	if GK.API.IsSecret(text) then return end
	text = type(text) == "string" and text or ""
	local first = not session.motdSeen
	session.motdSeen = true
	local state = Motd.State()
	if not state then return end
	local p = session.pending
	if p and IsOurs(text, p) then
		Finish(state, text, "echo")
		return
	end
	-- Not ours. At login it is simply the message as it stands; later in the
	-- session it is somebody changing it, which holds the rest of today.
	if not first and not p and text ~= state.text and state.day ~= Motd.Today() then
		state.heldDay = Motd.Today()
	end
	if not first then state.seen = text end
	Notify()
	if first then Motd.Check() end
end

--- The client's refusal, if it is ours and about this. Only a refused SET
--- switches the daily set off: a refused READ (GetMOTD in combat, the
--- taint.log of 2026-11-21) is not the game refusing the change, and taking it
--- for one switched the feature off for good after a single fight. While a set
--- is waiting, a refusal that names no function is taken as that set's.
function Motd.OnForbidden(addon, func)
	-- the game names the folder whose code made the call: GuildKeeper's (this file is the core's since 2026-12-21)
	if addon ~= ADDON and addon ~= GK.FOLDER then return end
	local name = type(func) == "string" and func:upper() or ""
	local isSet = name:find("SETMOTD", 1, true) ~= nil
	if not isSet and not (session.pending and name == "") then return end
	local state = Motd.State()
	session.pending = nil
	if state then state.blocked = true end
	GK.Warn(L["MOTD_BLOCKED"], (GK.SlashCommandText("GUILD_MOTD", "/gmotd")))
	Notify()
end

--- The line as a command to paste into chat, for when the client refuses us.
function Motd.CommandText(now)
	local text = Motd.Preview(now)
	if not text then return nil end
	return GK.SlashCommandText("GUILD_MOTD", "/gmotd") .. " " .. text
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

-- The next tick is scheduled before the look, so nothing the look does can
-- stop the minute chain.
local function Tick()
	GK.After(Motd.TICK, Tick)
	Motd.Check()
end

function Motd:OnEnable()
	session.enabledAt = (GK.API.GetTime() or 0)
	GK.On("GUILD_MOTD", Motd.OnMotd)
	GK.On("ADDON_ACTION_FORBIDDEN", Motd.OnForbidden)
	GK.On("ADDON_ACTION_BLOCKED", Motd.OnForbidden)
	-- a look that came in combat runs once the fight is over
	GK.On("PLAYER_REGEN_ENABLED", function()
		if session.deferred then Motd.Check() end
	end)
	-- The first look, for a client that never sends the message at login.
	GK.After(Motd.READY_WAIT, Tick)
end
