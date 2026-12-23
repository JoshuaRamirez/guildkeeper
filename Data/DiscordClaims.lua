select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Data/DiscordClaims.lua" -- stamp
-- DiscordClaims.lua
-- Layer: data. Which characters members have said are theirs in the guild's
-- Discord, and whether they are still in the Discord (2.6.0).
--
-- The guild lead, 2026-11-21: "promoted to acolyte only after 10 days in the
-- guild and only if they are also in discord, and only if they have said who
-- their char is in the discord. if they havent told anyone about their char in
-- discord no promotion. goes for mains or alts."
--
-- WHERE IT COMES FROM. MechaBot keeps, per Discord member, the main they gave
-- (#welcome, the join form, /iam) and the alts they list (/characters add, or
-- "my alt is X" in #welcome). An addon cannot read a file while the game runs,
-- so `mechabot characters.py sync` writes the list into
-- Data/DiscordClaimsSeed.lua (gitignored: it names real people), on a schedule
-- and after each change, the same way the watch list reaches the game
-- (Data/WatchList.lua). A /reload reads the newest copy.
--
-- MATCHING is the watch list's: the character's GUID when the claim carries
-- one, otherwise the full Forever name, case and realm ignored
-- (WatchList.Norm). No near misses: a claim is the member's own word, and a
-- promotion on a near miss would be a promotion on somebody else's word.
--
-- WHAT "IN THE DISCORD" CAN MEAN. Discord does not know game characters, so a
-- character nobody has claimed cannot be placed in the Discord or out of it.
-- A claim says which Discord account it belongs to, and the sync says whether
-- that account is in the server now. So: not claimed is "hasn't said in
-- Discord which character this is"; claimed by somebody who has since left
-- is "not in the Discord".

-- The guild lead's (capability "lead", 2026-12-21; a file of GuildKeeper_GM until then): its module is dormant, and
-- registers nothing, unless the lead setting is on (Data/Lead.lua).
local ADDON, GK = ...
local L = GK.L

local Claims = GK.NewModule("DiscordClaims", "lead")

-- A file older than this is said to be stale on every page that uses it. It is
-- still used: an old claim is still the member's word, and the sync runs every
-- fifteen minutes while MechaBot runs, so an old file means MechaBot was not.
Claims.STALE_SECONDS = 2 * 86400

local indexed, byName, byGuid = nil, {}, {}

local function Norm(name)
	return GK.WatchList and GK.WatchList.Norm and GK.WatchList.Norm(name) or nil
end

--- The generated table, or nil when there is no file.
function Claims.Seed()
	local seed = GK.DiscordClaimsSeed
	if type(seed) ~= "table" or type(seed.claims) ~= "table" then return nil end
	return seed
end

local function Index()
	local seed = Claims.Seed()
	if indexed == seed then return seed end
	indexed, byName, byGuid = seed, {}, {}
	if not seed then return nil end
	-- One character, two claimants: neither is the member's own word any more. Kept as a dispute, which matches as
	-- unclaimed.
	local function Put(map, key, claim)
		local had = map[key]
		if not had then
			map[key] = claim
		elseif had.discordId ~= claim.discordId then
			map[key] = { disputed = true, name = claim.name }
		end
	end
	for _, claim in ipairs(seed.claims) do
		if type(claim) == "table" then
			local key = Norm(claim.name)
			if key then Put(byName, key, claim) end
			if type(claim.guid) == "string" and claim.guid ~= "" then Put(byGuid, claim.guid, claim) end
		end
	end
	return seed
end

--- Whether a claims file was loaded at all.
function Claims.Loaded()
	return Claims.Seed() ~= nil
end

--- Forgets the index; the suite swaps seeds.
function Claims.Reset()
	indexed, byName, byGuid = nil, {}, {}
end

--- The claim on one roster record, or nil. A disputed character is nil, whether two accounts named it or gave its GUID.
function Claims.For(record)
	if type(record) ~= "table" then return nil end
	if not Index() then return nil end
	local named = byName[Norm(record.fullName or record.name) or ""]
	local claim = (record.guid and byGuid[record.guid]) or named
	if not claim or claim.disputed or (named and named.disputed) then return nil end
	return claim
end

--- Seconds since the file was written, or nil without one.
function Claims.Age(now)
	local seed = Claims.Seed()
	if not seed or type(seed.generatedAt) ~= "number" then return nil end
	return math.max(0, (now or time()) - seed.generatedAt)
end

--- "2 h old", "3 days old", or "no file yet". Stale is said in so many words.
function Claims.AgeText(now)
	local age = Claims.Age(now)
	if not age then return L["CLAIMS_NO_FILE"] end
	local text
	if age < 3600 then text = format(L["CLAIMS_AGE_MIN"], math.floor(age / 60))
	elseif age < 86400 then text = format(L["CLAIMS_AGE_HOURS"], math.floor(age / 3600))
	else text = format(L["CLAIMS_AGE_DAYS"], math.floor(age / 86400)) end
	if age >= Claims.STALE_SECONDS then text = format(L["CLAIMS_STALE"], text) end
	return text
end

--- Every current member with their claim, for the Discord claims page:
--- { rows = { { record, claim } }, claimed, unclaimed, left }.
function Claims.Summary(guildKey)
	local out = { rows = {}, claimed = 0, unclaimed = 0, left = 0 }
	local members = GK.Census and GK.Census.Current and GK.Census.Current(guildKey) or {}
	for _, record in ipairs(members) do
		local claim = Claims.For(record)
		out.rows[#out.rows + 1] = { record = record, claim = claim }
		if not claim then out.unclaimed = out.unclaimed + 1
		elseif claim.inServer == false then out.left = out.left + 1
		else out.claimed = out.claimed + 1 end
	end
	return out
end

--- One line for a page: the counts and how old the file is.
function Claims.Line(guildKey, now)
	if not Claims.Loaded() then return L["CLAIMS_LINE_NONE"] end
	local s = Claims.Summary(guildKey)
	return format(L["CLAIMS_LINE"], s.claimed, s.unclaimed, s.left, Claims.AgeText(now))
end
