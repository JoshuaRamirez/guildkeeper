select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/WelcomingSettings.lua" -- stamp
-- WelcomingSettings.lua
-- Layer: UI. Welcoming's place in the core's hosts (2026-11-30, GuildKeeper_Welcomer): its paragraph on the
-- options overview, the minimap's "Welcome messages" entry, /gkeeper welcome, and its /gkeeper diag lines. The
-- Welcomes page itself is UI/TemplatesFrame.lua's (shared with recruiting, capability "messages"); the greeting
-- is Pipeline/Welcome.lua. Design: Forever/Docs/GuildKeeper-Welcomer-Thin-Client-Design-2026-11-30.md.

local _, GK = ...
local L = GK.L

local Contribution = GK.NewModule("WelcomingSettings", "welcoming")
local contributed = false

--- The lines /gkeeper diag prints for welcoming: what was heard and sent since login, what was skipped and why,
--- what is still waiting, and the slowest send.
function Contribution.Lines()
	local s = GK.Welcome.Status()
	local skips = {}
	for _, reason in ipairs(GK.Welcome.SKIP_REASONS) do
		local n = s.skipped[reason] or 0
		if n > 0 then skips[#skips + 1] = reason .. " " .. n end
	end
	return {
		format(L["DIAG_WELCOME"], s.heard, s.fromObserver, s.fromCensus, s.whispered, s.guildLines,
			s.pendingWhispers, s.pendingGuild),
		format(L["DIAG_WELCOME_SKIPS"], #skips > 0 and table.concat(skips, ", ") or "-", s.hidden, s.slowestMs),
	}
end

--- Adds welcoming's words, entry and lines to the core's hosts, once (a second boot in the same session must not
--- list them twice).
function Contribution:OnInit()
	if contributed then return end
	contributed = true

	local Panel = GK.Settings
	if Panel and Panel.AddOverview then
		-- Under GuildKeeper Welcomer's own entry (2026-12-01). Hidden only where recruiting is on and listed under the
		-- same entry: there Recruiting's paragraph speaks for both (UI/RecruitingSettings.lua).
		Panel.AddOverview({ order = 15, title = "OVERVIEW_WELCOMING_TITLE", body = "OVERVIEW_WELCOMING_BODY",
			commands = { "welcome" }, capability = "welcoming", shown = function()
				return not (GK.IsActive("recruiting") and Panel.SameOwner("recruiting", "welcoming"))
			end })
	end

	local Minimap_ = GK.Minimap
	if Minimap_ and Minimap_.AddMenu then
		Minimap_.AddMenu(L["MENU_WELCOMES"], function() GK.TemplatesFrame.ShowWelcome() end, 15,
			"welcoming.messages", "options")
	end

	local Slash = GK.SlashCommands
	if Slash and Slash.Register then
		Slash.Register("welcome", L["CMD_HELP_WELCOME"], function()
			if GK.TemplatesFrame.ShowWelcome() then return end
			-- No options panel to open: say where greeting stands instead.
			for _, line in ipairs(Contribution.Lines()) do GK.Print(line) end
		end)
	end
	if Slash and Slash.AddDiagnostic then
		Slash.AddDiagnostic(function()
			for _, line in ipairs(Contribution.Lines()) do GK.Print(line) end
		end)
	end
end
