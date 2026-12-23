select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/RosterSettings.lua" -- stamp
-- RosterSettings.lua
-- Layer: UI. Roster's sections of the GuildKeeper settings panel, contributed to the core's panel (3.0.0).
-- They were in UI/Settings.lua until 3.0.0; the core builds the panel from what is installed.

local _, GK = ...
local L = GK.L
local Panel = GK.Settings
local Bind, BindChoice = Panel.Bind, Panel.BindChoice

local Contribution = GK.NewModule("RosterSettings", "roster")
local contributed = false

local MINIMAP_ACTIONS = {
	{ capability = "kick",    countKey = "kick",    label = "OPT_SECTION_REMOVE" },
	{ capability = "promote", countKey = "promote", label = "OPT_SECTION_PROMOTE" },
	{ capability = "demote",  countKey = "demote",  label = "OPT_SECTION_DEMOTE" },
}

--- A Remove / Promote / Demote shortcut's label, shown only while someone is ready for it (2026-11-30): with
--- nobody ready it is "" and the menu leaves it out, since it would only open the same Roster window as the
--- Roster entry above it.
local function CountMenuLabel(labelKey, countKey)
	local counts = GK.Roster and GK.Roster.ReadyCounts and GK.Roster.ReadyCounts()
	local n = counts and counts[countKey] or 0
	if n > 0 then return format("%s (%d)", L[labelKey], n) end
	return ""
end

local function RosterTooltipLine(tooltip)
	local counts = GK.Roster and GK.Roster.ReadyCounts and GK.Roster.ReadyCounts()
	if not counts or not counts.inGuild then return end
	local parts = {}
	for i = 1, #MINIMAP_ACTIONS do
		local spec = MINIMAP_ACTIONS[i]
		local n = GK.IsActive(spec.capability) and (counts[spec.countKey] or 0) or 0
		if n > 0 then
			parts[#parts + 1] = format(L["MINIMAP_ROSTER_READY"], L[spec.label], n)
		end
	end
	if #parts > 0 then
		tooltip:AddLine(table.concat(parts, " · "), 1, 0.82, 0)
	else
		tooltip:AddLine(L["MINIMAP_ROSTER_CLEAR"], 0.7, 0.7, 0.7)
	end
end

--- Adds this part's words, sections and pages to the core's hosts, once (a second boot in the
--- same session must not list them twice).
function Contribution:OnInit()
	if contributed then return end
	contributed = true

	--- The rules in force, as one line for the Roster management section:
	--- "Rules in force: 4 promote, 2 remove (the Forever ladder)".
	function Panel.RulesInForce()
		local counts = {}
		for _, action in ipairs({ "promote", "demote", "kick" }) do
			counts[action] = #(GK.Rules.For(action) or {})
		end
		local text = format(L["OPT_RULES_IN_FORCE"], counts.promote, counts.demote, counts.kick)
		if GK.Rules.Ladder() then text = text .. " " .. L["OPT_RULES_LADDER"] end
		return text
	end

	--- Live summary for the Open Roster Window button row in Options -> Roster.
	function Panel.RosterSummary()
		local counts = GK.Roster and GK.Roster.ReadyCounts and GK.Roster.ReadyCounts()
		if not counts or not counts.inGuild then return L["OPT_OPEN_ROSTER"] end
		local parts = {}
		for i = 1, #MINIMAP_ACTIONS do
			local spec = MINIMAP_ACTIONS[i]
			local n = GK.IsActive(spec.capability) and (counts[spec.countKey] or 0) or 0
			if n > 0 then
				parts[#parts + 1] = format("%s (%d)", L[spec.label], n)
			end
		end
		if #parts == 0 then return L["OPT_ROSTER_SUMMARY_CLEAR"] end
		return format(L["OPT_ROSTER_SUMMARY"], table.concat(parts, " · "))
	end

	--- Roster management: configuration switches, floating Roster window launcher, and Rules.
	local function BuildRoster(category)
		local Settings = _G.Settings

		-- THE RULES DECIDE (2.6.0). The three switches, the Roster bar's mode (3.1.0-build.6; the button's before),
		-- a launcher for the floating Roster window, and a button to Roster Rules.
		local function Switch(path, label, tip)
			local setting = Bind(category, path, Settings.VarType.Boolean, L[label], L[tip])
			if setting then Settings.CreateCheckbox(category, setting, L[tip]) end
		end
		-- only the switches of the actions switched on here (GuildKeeper_Kicker / _Promoter / _GM)
		if GK.IsActive("kick") then Switch("roster.kickEnabled", "OPT_KICK_ENABLED", "OPT_KICK_ENABLED_TIP") end
		if GK.IsActive("promote") then Switch("roster.promoteEnabled", "OPT_PROMOTE_ENABLED", "OPT_PROMOTE_ENABLED_TIP") end
		if GK.IsActive("demote") then Switch("roster.demoteEnabled", "OPT_DEMOTE_ENABLED", "OPT_DEMOTE_ENABLED_TIP") end

		BindChoice(category, "ui.rosterButton", L["OPT_ROSTER_BUTTON"], L["OPT_ROSTER_BUTTON_TIP"], "OPT_ROSTER_BUTTON", {
			after = function()
				if GK.RosterBar and GK.RosterBar.Sync then GK.RosterBar.Sync() end
			end,
		})

		-- Button rows: Open Roster Window (before rulesLine so rulesLine remains last added),
		-- then Rules in Force. Both dynamic labels refresh inside the single OnShow hook.
		local panel = rawget(_G, "SettingsPanel")
		local layout = panel and panel.GetLayout and panel:GetLayout(category)
		local ButtonInit = rawget(_G, "CreateSettingsButtonInitializer")
		if layout and layout.AddInitializer and ButtonInit then
			local okRoster, rosterInit = pcall(ButtonInit, Panel.RosterSummary(),
				L["OPT_OPEN_ROSTER_BTN"],
				function() if GK.RosterWindow then GK.RosterWindow.Open() end end,
				L["OPT_OPEN_ROSTER_TIP"], true)
			if okRoster and rosterInit then
				layout:AddInitializer(rosterInit)
				Panel.rosterLine = rosterInit
			end

			local ok, init = pcall(ButtonInit, Panel.RulesInForce(),
				L["OPT_OPEN_RULES"], function() Panel.OpenTo("rules") end, L["OPT_RULES_IN_FORCE_TIP"], true)
			if ok and init then
				layout:AddInitializer(init)
				Panel.rulesLine = init
				if panel.HookScript then
					panel:HookScript("OnShow", function()
						if Panel.rosterLine and type(Panel.rosterLine.data) == "table" then
							Panel.rosterLine.data.name = Panel.RosterSummary()
						end
						if type(init.data) == "table" then init.data.name = Panel.RulesInForce() end
					end)
				end
			end
		end

		local officer = Bind(category, "roster.scanOfficerNotes", Settings.VarType.Boolean,
			L["OPT_SCAN_OFFICER_NOTES"], L["OPT_SCAN_OFFICER_NOTES_TIP"])
		if officer then Settings.CreateCheckbox(category, officer, L["OPT_SCAN_OFFICER_NOTES_TIP"]) end
		-- a letter or whisper asking not to be kicked adds a timed exception (2026-12-08): only where kicking is on
		if GK.IsActive("kick") then Switch("roster.leaveRequests", "OPT_LEAVE_REQUESTS", "OPT_LEAVE_REQUESTS_TIP") end
	end

	-- The roster is Kicker's and Promoter's alike (a shared capability), so its pages stay under GuildKeeper's own
	-- entry in the AddOns list (2026-12-01, Panel.OwnerOf).
	Panel.AddSection(50, "OPT_ROSTER_HEADER", BuildRoster, { capability = "roster" })
	Panel.AddPage({ key = "rules",     label = "OPT_SECTION_RULES",     module = "RulesFrame",     order = 30,
		capability = "roster" })
	-- Its paragraph on the panel's first page (core 3.0.1), where the core lists what is installed: the
	-- words of the actions switched on here only.
	if Panel.AddOverview then
		local commands = { "roster", "standings", "rules" }
		for _, pair in ipairs({ { "kick", "remover" }, { "promote", "promoter" }, { "demote", "demoter" } }) do
			if GK.IsActive(pair[1]) then commands[#commands + 1] = pair[2] end
		end
		Panel.AddOverview({ order = 20, title = "OVERVIEW_ROSTER_TITLE", body = "OVERVIEW_ROSTER_BODY",
			commands = commands, capability = "roster" })
	end

	-- Capability-gated Minimap menu, live tooltip, and left-click fallback (priority 10 < Recruiting's 20).
	local Minimap_ = GK.Minimap
	if Minimap_ and Minimap_.AddMenu then
		-- ONE Roster entry (2026-11-30). A Standings entry beside it opened the same window on the same tab
		-- (RosterWindow's default tab is Standings): the guild lead, "roster and standings are dupes".
		Minimap_.AddMenu(L["MENU_ROSTER_WINDOW"], function()
			if GK.RosterWindow then GK.RosterWindow.Open() end
		end, 50, "roster.window", "windows")
		-- the Roster bar (3.1.0-build.6), shown and hidden like the recruiting bar's own entry
		Minimap_.AddMenu(L["MENU_ROSTER_BAR"], function()
			if GK.RosterBar then GK.RosterBar.Toggle() end
		end, 50.5, "roster.bar", "windows")
		Minimap_.SetLeftClick(function()
			if GK.RosterWindow then GK.RosterWindow.Toggle() end
		end, { priority = 10, hint = "MINIMAP_HINT_ROSTER" })
		Minimap_.AddTooltip(RosterTooltipLine, "roster.counts")
	end
end

-- Each action's Minimap shortcut is gated by its own capability (2026-11-29):
-- GuildKeeper_Kicker adds Remove, GuildKeeper_Promoter adds Promote & Demote, the guild lead setting adds all three.
for _, item in ipairs({
	{ capability = "kick",    key = "remove",  countKey = "kick",    label = "OPT_SECTION_REMOVE",  order = 51 },
	{ capability = "promote", key = "promote", countKey = "promote", label = "OPT_SECTION_PROMOTE", order = 52 },
	{ capability = "demote",  key = "demote",  countKey = "demote",  label = "OPT_SECTION_DEMOTE",  order = 53 },
}) do
	local Menu = GK.NewModule("RosterMenu_" .. item.key, item.capability)
	function Menu:OnInit()
		local Minimap_ = GK.Minimap
		if Minimap_ and Minimap_.AddMenu then
			Minimap_.AddMenu(
				function() return CountMenuLabel(item.label, item.countKey) end,
				function() if GK.RosterWindow then GK.RosterWindow.Open(item.key) end end,
				item.order,
				"roster." .. item.key,
				"windows"
			)
		end
	end
end
