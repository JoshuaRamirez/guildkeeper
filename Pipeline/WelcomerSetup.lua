select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Pipeline/WelcomerSetup.lua" -- stamp
-- WelcomerSetup.lua
-- Layer: pipeline. What a Welcomer setup carries (2026-11-30, GuildKeeper_Welcomer): the guild lead's greetings --
-- the welcome pools, the lines he retired, the follow-up (the guild's rules and Discord) and every welcome switch and
-- wait -- so a helper running the Welcomer without the Recruiter greets in the guild's own words. The Recruiter's
-- setup carries the same keys as before (Pipeline/RecruiterSetup.lua), so a setup made by either still works.
-- Design: Forever/Docs/GuildKeeper-Welcomer-Thin-Client-Design-2026-11-30.md.

local _, GK = ...
local L = GK.L

local Setup = GK.NewModule("WelcomerSetup", "welcoming")
local contributed = false

local function Copy(v) return GK.Schema.Copy(v) end

-- The greeting pools, kept whole, with the flags that stop the shipped lines being seeded over them.
local POOLS = {
	{ key = "welcomeTemplates", seeded = "welcomeSeeded" },
	{ key = "welcomeGuildTemplates", seeded = "welcomeGuildSeeded" },
	{ key = "welcomeGroupTemplates", seeded = "welcomeGroupSeeded" },
	{ key = "welcomeRetired" },
}

--- The welcome settings: every `pipeline.welcome*` key.
local function IsWelcomeKey(k)
	return type(k) == "string" and k:match("^welcome") ~= nil
end

--- What a Welcomer setup carries, from this GuildKeeper.
function Setup.Collect(db)
	local data = { pipeline = {}, pools = {} }
	for k, v in pairs(db.pipeline or {}) do
		if IsWelcomeKey(k) then data.pipeline[k] = Copy(v) end
	end
	for _, pool in ipairs(POOLS) do
		if type(db[pool.key]) == "table" then data.pools[pool.key] = Copy(db[pool.key]) end
	end
	return data
end

--- Takes a Welcomer setup in: each setting through the settings store (a value its rules refuse is refused here
--- too), each pool whole. Anything that is not a welcome setting is ignored. Returns the lines saying what changed.
function Setup.Apply(db, data)
	local refused, settings = {}, 0
	for k, v in pairs(type(data.pipeline) == "table" and data.pipeline or {}) do
		if IsWelcomeKey(k) and type(v) ~= "table" then
			if GK.Config.Set("pipeline." .. k, v) then settings = settings + 1 else refused[#refused + 1] = "pipeline." .. k end
		end
	end
	local greetings = 0
	for _, pool in ipairs(POOLS) do
		local list = type(data.pools) == "table" and data.pools[pool.key]
		if type(list) == "table" then
			local copy = Copy(list)
			db[pool.key] = copy
			if pool.seeded then
				db[pool.seeded] = true
				greetings = greetings + #copy
			end
		end
	end
	local lines = { format(L["SETUP_WELCOMER_LINES"], greetings, settings) }
	if #refused > 0 then lines[#lines + 1] = format(L["SETUP_RECRUITER_REFUSED"], table.concat(refused, ", ")) end
	return lines
end

function Setup:OnInit()
	if contributed then return end
	contributed = true
	GK.Share.AddRole({
		key = "welcomer", title = "SETUP_WELCOMER_TITLE", needs = {},
		collect = Setup.Collect, apply = Setup.Apply,
	})
end
