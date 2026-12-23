select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/KeeperCommands.lua" -- stamp
-- KeeperCommands.lua
-- Layer: UI. GuildKeeper's own commands and pages, contributed to the core's hosts (3.0.0).
--
-- The core owns the one dispatcher (/gkeeper, /gk, /bol) and the words every install has (config, set, reset, watch, diag, the
-- setup-string words); recruiting adds its own when it is on. This file adds what is GuildKeeper's: the commands it has
-- always had -- /gkeeper and /gk, bound to the SAME dispatcher, so a word means one thing whichever is typed --
-- the old addons' own (/gold and /goldledger for the gold ledger; /demoter and /gdm are the Demote page's), the
-- `motd` and `gold` words, and the three settings pages that are his (the message of the day, the gold ledger
-- and the Discord claims) in the slots they had before the split.
--
-- The guild lead's (capability "lead", 2026-12-21; a file of GuildKeeper_GM until then): its module is dormant, and
-- registers nothing, unless the lead setting is on (Data/Lead.lua).
local ADDON, GK = ...
local L = GK.L

local Keeper = GK.NewModule("KeeperCommands", "lead")
local contributed = false

-- "letters" after it lists every letter the mailbox has shown (2.10.0), a word
-- after /gk gold rather than a command of its own: the slash list only
-- shrinks (Tests/boundary-allowlist.txt).
local function Gold(rest)
	local word, more = (rest or ""):match("^%s*(%S*)%s*(.-)%s*$")
	if word and word:lower() == "letters" then
		GK.GoldLedger.PrintLetters(more)
		return
	end
	if word and word:lower() == "bank" then
		GK.GoldLedger.PrintDeposits(more)
		return
	end
	-- the guild records window (2026-12-06): who gave and took what, the bank per tab, the activity timeline
	if word and word:lower() == "records" then
		-- absent until a full restart after the update that added it (a /reload keeps the old .toc's list)
		if GK.RecordsFrame then GK.RecordsFrame.Toggle("given", more) else GK.Print(L["RECORDS_RESTART"]) end
		return
	end
	GK.GoldFrame.Toggle()
end

-- The message of the day (2.5.12). Everything is on its page; "now" is the
-- page's "Set today's now" for a macro.
local function Motd(rest)
	if (rest or ""):lower():match("^%s*now%s*$") then
		GK.Motd.Apply(nil, true)
		return
	end
	if GK.MotdFrame.Show() then return end
	GK.Print(GK.MotdFrame.StatusText())
	local text = GK.Motd.Preview()
	if text then GK.Print(GK.MotdFrame.PreviewText()) end
end

--- Adds GuildKeeper's words and pages to the core's hosts, once (a second boot in the same session must not
--- list them twice). The words go in OnInit, before the dispatcher's help is ever printed.
function Keeper:OnInit()
	if contributed then return end
	contributed = true
	local Slash = GK.SlashCommands
	Slash.Register("motd", L["CMD_HELP_MOTD"], Motd)
	Slash.Register("gold", L["CMD_HELP_GOLD"], Gold)

	local Panel = GK.Settings
	-- Under GuildKeeper's own entry in the AddOns list (2026-12-21; GuildKeeper GM's entry until then).
	Panel.AddPage({ key = "motd",   label = "OPT_SECTION_MOTD",   module = "MotdFrame",   order = 50, capability = "lead" })
	Panel.AddPage({ key = "gold",   label = "OPT_SECTION_GOLD",   module = "GoldFrame",   order = 90, capability = "lead" })
	Panel.AddPage({ key = "records", label = "OPT_SECTION_RECORDS", module = "RecordsFrame", order = 95, capability = "lead" })
	Panel.AddPage({ key = "claims", label = "OPT_SECTION_CLAIMS", module = "ClaimsFrame", order = 110, capability = "lead" })
	-- Its paragraph on the panel's first page (core 3.0.1), where the core lists what is installed.
	if Panel.AddOverview then
		Panel.AddOverview({ order = 30, title = "OVERVIEW_KEEPER_TITLE", body = "OVERVIEW_KEEPER_BODY",
			commands = { "motd", "gold" }, capability = "lead" })
	end
end

function Keeper:OnEnable()
	-- /gkeeper and /gk are the core's (UI/SlashCommands.lua), and /demoter and /gdm Demote's (UI/RosterCommands.lua),
	-- since the fat core, 2026-11-28. GoldLedger's /gold and /goldledger (2.5.14) are the lead's: bound only while the lead setting is on, and they open
	-- the ledger window (the core writes the names, Slash.BindGold). The stub left in GoldLedger's folder registers nothing.
	GK.SlashCommands.BindGold(Gold)

	-- Guild chat is recorded by every GuildKeeper (2026-12-06): said once, at login, when it is switched off here.
	local rec = GK.Recorder and GK.Recorder.db
	if not (rec and rec.settings.record) then GK.Print(L["GM_CHAT_OFF"]) end
end

--- Takes back the commands OnEnable gave the client, so a session without the lead setting answers none of them.
function Keeper:OnDisable()
	GK.SlashCommands.BindGold(nil)
end
