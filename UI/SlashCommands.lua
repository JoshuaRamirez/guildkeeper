select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/SlashCommands.lua" -- stamp
-- SlashCommands.lua
-- Layer: UI. Keyboard control.
--
-- REQUIREMENTS §12 asks for full keyboard control of scan, queue, skip and
-- config. That is not a convenience here: a keypress is a hardware event just
-- as a click is, so the slash commands drive the same protected calls the
-- buttons do -- and for a tool pressed hundreds of times a session, the
-- keyboard is the faster loop.

local ADDON, GK = ...
local L = GK.L

local Slash = GK.NewModule("SlashCommands")

local handlers = {}

--- `offered`, when given, is asked each time: a command it turns down is
--- neither run nor listed (2.5.11: "invite", which Forever does not offer).
local function Register(name, help, fn, offered)
	handlers[#handlers + 1] = { name = name, help = help, fn = fn, offered = offered }
end

local function Offered(handler)
	return handler.offered == nil or handler.offered() == true
end

-- THE PARTS' WORDS (3.0.0). Recruiting and Roster load from their own folders and register their words
-- here, so /gkeeper lists and runs only what is installed: a helper with the Roster part has no
-- recruiting words, and the core names neither part. A second registration of a word is refused, so a
-- part cannot take over a core word.
local diagnostics = {}

--- Adds a word to /gkeeper. False when the word is already taken or the arguments are wrong.
function Slash.Register(name, help, fn, offered)
	if type(name) ~= "string" or type(fn) ~= "function" then return false end
	for i = 1, #handlers do
		if handlers[i].name == name then return false end
	end
	Register(name, help, fn, offered)
	return true
end

--- The words /gkeeper answers now, in the order they were added (what its help lists).
function Slash.Words()
	local out = {}
	for i = 1, #handlers do
		if Offered(handlers[i]) then out[#out + 1] = handlers[i].name end
	end
	return out
end

--- Adds lines to /gkeeper diag: `fn` prints them, after the core's own lines.
function Slash.AddDiagnostic(fn)
	if type(fn) == "function" then diagnostics[#diagnostics + 1] = fn end
end

--- Runs a word as if typed after /gkeeper; false when no installed part has it. The old addons'
--- own commands (/demoter, /gdm) call through this, so they answer even when their part is absent.
function Slash.Run(name, rest)
	for i = 1, #handlers do
		if handlers[i].name == name and Offered(handlers[i]) then
			handlers[i].fn(rest or "")
			return true
		end
	end
	return false
end

--- "/gkeeper kicked [clear|add] [First Last]" (2026-12-04, Data/Departures.lua; the word is registered by
--- UI/DeparturesFrame.lua): no argument lists the removed and departed (or opens their page), "clear" lets
--- recruiting approach one again, "add" keeps one out by hand. Returns "list", "cleared", "blocked", or nil.
function Slash.Kicked(rest)
	local D = GK.Departures
	rest = (rest or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local verb, name = rest:match("^(%S+)%s*(.*)$")
	verb = verb and verb:lower() or ""
	if verb == "" then
		if GK.DeparturesFrame and GK.DeparturesFrame.Show() then return "list" end
		local kicks, quits = D.KickedList(), D.QuitList()
		GK.Print(format(L["DEPART_HEADER"], #kicks, #quits))
		for _, line in ipairs(GK.DeparturesFrame.Lines()) do GK.Print("  " .. line) end
		return "list"
	end
	if verb ~= "clear" and verb ~= "add" or (name or "") == "" then
		GK.Warn(L["DEPART_USAGE"])
		return nil
	end
	if verb == "clear" then
		local ok, what = D.Clear(name)
		if not ok then GK.Warn(what) return nil end
		local word = what == "kick" and "DEPART_CLEARED_KICK" or what == "quit" and "DEPART_CLEARED_QUIT"
			or "DEPART_CLEARED_BOTH"
		GK.Print(format(L[word], D.Display(name)))
		return "cleared"
	end
	local result, why = D.Block(name)
	if result == "added" then GK.Print(format(L["DEPART_BLOCKED"], D.Display(name))) return "blocked" end
	if result == "same" then GK.Print(format(L["DEPART_ALREADY"], D.Display(name))) return "blocked" end
	GK.Warn(why == "noguild" and L["DEPART_NO_GUILD"] or L["DEPART_NEED_NAME"])
	return nil
end

Register("", L["CMD_HELP_TOGGLE"], function()
	GK.Settings.Open()
end)

-- The watch list (2.5.19): the page, or "/gkeeper watch First Last" to put
-- someone on it.
Register("watch", L["CMD_HELP_WATCH"], function(rest)
	local name = (rest or ""):gsub("^%s+", ""):gsub("%s+$", "")
	if name == "" then
		if not GK.WatchListFrame.Show() then
			for _, entry in ipairs(GK.WatchList.Entries()) do
				GK.Print(table.concat({ GK.WatchListFrame.RowText(entry) }, " -- "))
			end
		end
		return
	end
	local entry, why = GK.WatchList.Add({ names = { name }, where = "game", reason = "" })
	if entry then GK.Print(format(L["WATCH_ADDED"], name)) elseif why then GK.Warn(why) end
end)

Register("config", L["CMD_HELP_CONFIG"], function()
	GK.Settings.Open()
end)

Register("set", L["CMD_HELP_SET"], function(rest)
	local path, raw = rest:match("^(%S+)%s+(%S+)$")
	if not path then
		GK.Warn(L["CMD_SET_USAGE"])
		return
	end

	-- Typed from the value's shape, then validated by the store. The store is
	-- what actually refuses bad input (Data/Config.lua); this only converts a
	-- string into something worth offering it.
	local value
	if raw == "true" then value = true
	elseif raw == "false" then value = false
	elseif tonumber(raw) then value = tonumber(raw)
	else value = raw end

	local ok, reason = GK.Config.Set(path, value)
	if ok then
		GK.Print(format(L["CMD_SET_OK"], path, tostring(value)))
	else
		GK.Warn(reason or L["CFG_NOT_READY"])
	end
end)

-- The other half of `set`. Config.Reset existed, tested and unreachable --
-- reported by Tests/reach-audit.py as called only by the suite, the same shape
-- as GuildFinder.Decline. A store that can be written by hand should be
-- restorable by hand, or a bad value typed at 2am has to be undone by knowing
-- what the default was.
Register("reset", L["CMD_HELP_RESET"], function(rest)
	local path = rest:match("^(%S+)%s*$")
	if not path then
		GK.Warn(L["CMD_RESET_USAGE"])
		return
	end

	-- Reset can still fail: an unknown path has no default to restore, and the
	-- reason is the store's to give rather than this command's to guess.
	local ok, reason = GK.Config.Reset(path)
	if ok then
		GK.Print(format(L["CMD_SET_OK"], path, tostring(GK.Config.Get(path))))
	else
		GK.Warn(reason or L["CMD_RESET_USAGE"])
	end
end)


Register("diag", L["CMD_HELP_DIAG"], function()
	-- Everything a desync report needs, in one paste. Built because the first
	-- two live bugs each cost a screenshot and a round trip to establish
	-- something the addon already knew.
	GK.Print("|cffffd100" .. tostring(GK.brand or "GuildKeeper") .. " " .. tostring(GK.version) .. "|r")
	-- THE CENSUS, and specifically how much of it is a floor rather than a
	-- date. "No join dates were backfilled" has two causes that need opposite
	-- responses -- an empty guild log and a query that never answered -- and
	-- they are indistinguishable from the grade counts alone, so the harvest
	-- time is printed beside them. §1an.
	do
		local counts, total = GK.Census.GradeCounts()
		local harvest = GK.EventLog.LastHarvest()
		GK.Print(format("  census=%d known=%d logged=%d observed=%d floor=%d log=%s",
			total, counts.known, counts.logged, counts.observed, counts.since,
			harvest and format("%ds ago", time() - harvest) or "never read"))
	end

	-- What is sitting in each macro right now. A loaded macro is a live
	-- weapon and the operator should be able to see it without opening the
	-- macro window, which is also where the slash command text this build
	-- resolved gets reported -- an English literal on a localized client is
	-- silent otherwise (§1bg).
	for act, spec in pairs(GK.Macro.SPEC) do
		local loaded = GK.Macro.Loaded(act)
		local command, fromClient = GK.SlashCommandText(spec.command, spec.fallback)
		if loaded or not fromClient then
			GK.Print(format("  macro %s: %d loaded, command=%s%s",
				act, loaded and #loaded or 0, command,
				fromClient and "" or " |cffff6060(fallback)|r"))
		end
	end

	-- WHETHER THE CLIENT CAN LOWERCASE NON-ASCII, which decides whether chat
	-- keyword matching is really case-insensitive outside English.
	--
	-- ChatWatch lowercases both the keyword and the message so that matching
	-- ignores case. Lua's string.lower calls C tolower, which is LOCALE
	-- DEPENDENT -- under a plain harness it leaves Cyrillic and accented Latin
	-- untouched, so "гильдия" would not match "ГИЛЬДИЯ". Whether the game
	-- client sets a locale where it does fold is not answerable from any source
	-- consulted (Guides/AddonDevelopment.md, G-18), and it is answerable in one
	-- line here.
	--
	-- The same shape as G-12: an open question the addon reports the answer to,
	-- rather than one that stays open because nobody can be asked to test it.
	local folds = ("Я"):lower() ~= "Я" and ("É"):lower() ~= "É"
	GK.Print(format("  case folding beyond ASCII: %s", tostring(folds)))

	-- What each part of the suite contributes (3.0.0): Recruiting's queue, sweep and greeting lines.
	for i = 1, #diagnostics do
		local ok, err = pcall(diagnostics[i])
		if not ok then GK.Warn(L["ERR_HANDLER"], "diag", tostring(err)) end
	end
end)


local function Dispatch(input)
	input = (input or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local command, rest = input:match("^(%S*)%s*(.*)$")
	command = (command or ""):lower()

	for i = 1, #handlers do
		if handlers[i].name == command and Offered(handlers[i]) then
			handlers[i].fn(rest or "")
			return
		end
	end

	GK.Print(L["CMD_UNKNOWN_HEADER"])
	for i = 1, #handlers do
		local handler = handlers[i]
		if Offered(handler) then
			GK.Print(format("  %s %s|cff888888 — %s|r", Slash.Command(),
				handler.name ~= "" and handler.name or "", handler.help))
		end
	end
end

--- The command the help names: /gkeeper.
function Slash.Command()
	return Slash.command or "/gkeeper"
end

--- The dispatcher every command of the suite runs through: /gkeeper, /gk and /bol, so one word means one thing
--- whichever is typed.
Slash.Dispatch = Dispatch

function Slash:OnInit()
	-- Key Bindings UI strings (Bindings.xml is read unconditionally by WoW at startup,
	-- so core OnInit populates localized names after GK.SetBrand regardless of active plugins).
	BINDING_HEADER_GUILDKEEPER = L["ADDON_NAME"]
	BINDING_NAME_GUILDKEEPER_ROSTER = L["BINDING_ROSTER"]
end

function Slash:OnEnable()
	-- /gkeeper and /gk: GuildKeeper's own (the core's since the fat core, 2026-11-28). /bol stays as a third name
	-- for the officers who tried the BoL test builds, which used it. /gc is never taken: it is what a large part of
	-- the playerbase types for GUILD CHAT, and several addons bind it.
	SLASH_GUILDKEEPER1 = "/gkeeper"
	SLASH_GUILDKEEPER2 = "/gk"
	SLASH_GUILDKEEPER3 = "/bol"
	SlashCmdList["GUILDKEEPER"] = Dispatch
end

--- /gold and /goldledger (GoldLedger's own commands, 2.5.14), for the guild lead's gold ledger (capability
--- "lead", UI/KeeperCommands.lua): `fn` runs on either, nil takes them back, so an install without the setting has
--- neither (## X-SlashAliases in the .toc declares the names).
function Slash.BindGold(fn)
	if type(fn) == "function" then
		SLASH_GUILDKEEPER_GOLD1 = "/gold"
		SLASH_GUILDKEEPER_GOLD2 = "/goldledger"
		SlashCmdList["GUILDKEEPER_GOLD"] = fn
	else
		SlashCmdList["GUILDKEEPER_GOLD"] = nil
	end
end
