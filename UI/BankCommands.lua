select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/BankCommands.lua" -- stamp
-- BankCommands.lua
-- Layer: UI. The bank stock's place in the core's hosts (2026-12-23, GuildKeeper_Bank; capability "bank"): its page, its
-- paragraph on the options overview, and /gkeeper bank. Design: docs/design/2026-12-23-guildkeeper-bank.md.

local _, GK = ...
local L = GK.L

local Contribution = GK.NewModule("BankCommands", "bank")
local contributed = false

--- Adds them once (a second boot in the same session must not list them twice).
function Contribution:OnInit()
	if contributed then return end
	contributed = true
	GK.SlashCommands.Register("bank", L["CMD_HELP_STOCK"], function() GK.BankFrame.Toggle() end)
	GK.Settings.AddPage({ key = "stock", label = "OPT_SECTION_STOCK", module = "BankFrame", order = 92, capability = "bank" })
	GK.Settings.AddOverview({ order = 32, title = "OVERVIEW_STOCK_TITLE", body = "OVERVIEW_STOCK_BODY",
		commands = { "bank" }, capability = "bank" })
end
