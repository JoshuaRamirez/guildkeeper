select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Data/Ledger.lua" -- stamp
-- Ledger.lua
-- Layer: data. Who has been contacted, and what came of it.
--
-- Scoped PER GUILD (REQUIREMENTS §9.1): contacting someone on behalf of one
-- guild should not bar offering them another. The anti-spam guarantee is per
-- offer, not per lifetime.
--
-- The retention design is the load-bearing part. REQUIREMENTS §9 specifies a configurable
-- cap, and the obligation attached to that choice is that pruning a *contact
-- record* is precisely what causes someone to be whispered twice -- the one
-- thing the ledger exists to prevent. So entries decay through tiers rather
-- than being deleted:
--
--   FULL    the whole story: timestamps, template, source, outcomes
--   MARKER  identity plus "contacted, and when" -- a few dozen bytes
--   gone    deleted entirely
--
-- Two thresholds drive that, not one. `ledger.detailEntries` is where the
-- story starts being shed; `ledger.maxEntries` is where identity does. A
-- config invariant keeps the first at or below the second, which is what
-- guarantees anything old enough to be deleted was already demoted -- so
-- deletion never destroys a full record.
--
-- Shedding detail costs analysis. Shedding identity costs the user's
-- reputation. They are not the same loss and the cap must not treat them as
-- one.

local ADDON, GK = ...
local L = GK.L

local Ledger = GK.NewModule("Ledger")

local FULL, MARKER = 1, 2
Ledger.FULL, Ledger.MARKER = FULL, MARKER

-- Forward declaration: RecordContact maintains the full-entry counter, and it
-- appears above the retention section where the helper naturally lives.
local CountFull

-- ---------------------------------------------------------------------------
-- Keys
-- ---------------------------------------------------------------------------

--- A player's stable key.
---
--- GUID is preferred and is what gets stored, because names do not survive a
--- rename or a realm transfer and a ledger keyed on names would quietly
--- re-contact the same person under their new one. `name-realm` is the
--- fallback for /who results, which carry no GUID.
function Ledger.PlayerKey(guid, name, realm)
	if guid and guid ~= "" then return guid end
	if not name or name == "" then return nil end
	local short, embeddedRealm = name:match("^([^-]+)-(.+)$")
	if short then
		local canon = GK.FormatCharacterName(short) or short
		return canon .. "-" .. embeddedRealm
	end
	local canon = GK.FormatCharacterName(name) or name
	if realm and realm ~= "" then
		return canon .. "-" .. realm
	end
	return canon
end

--- The current guild's key, or nil when the player has no guild.
---
--- Guild name plus realm. A guild rename orphans its ledger, which is
--- unfortunate and is still better than the alternative: there is no stable
--- guild identifier available from the roster API that survives one.
function Ledger.GuildKey()
	if not GK.API.IsInGuild() then return nil end
	local name, _, _, realm = GK.API.GetGuildInfo("player")
	if not name or name == "" then return nil end
	if not realm or realm == "" then
		realm = GK.API.GetNormalizedRealmName() or ""
	end
	return name .. "-" .. realm
end

-- ---------------------------------------------------------------------------
-- Storage
-- ---------------------------------------------------------------------------

local db
local indices = setmetatable({}, { __mode = "k" })

local function BareIndexable(entry)
	if GK.IsForever and GK.IsForever() then return true end
	local myRealm = GK.API and GK.API.GetNormalizedRealmName and GK.API.GetNormalizedRealmName()
	return myRealm ~= nil and myRealm ~= "" and entry.realm == myRealm
end

local function IndexEntry(idx, primaryKey, entry)
	if not idx or type(entry) ~= "table" then return end
	local nameKey = Ledger.PlayerKey(nil, entry.name, entry.realm)
	if nameKey then
		idx.byName[nameKey] = primaryKey
	end
	if entry.name and entry.realm and entry.realm ~= "" and BareIndexable(entry) then
		local bareKey = Ledger.PlayerKey(nil, entry.name, nil)
		if bareKey and not idx.byName[bareKey] then
			idx.byName[bareKey] = primaryKey
		end
	end
	if type(entry.guid) == "string" and entry.guid ~= "" then
		idx.byGuid[entry.guid] = primaryKey
	end
end

local function UnindexEntry(idx, primaryKey, entry)
	if not idx or type(entry) ~= "table" then return end
	local nameKey = Ledger.PlayerKey(nil, entry.name, entry.realm)
	if nameKey and idx.byName[nameKey] == primaryKey then
		idx.byName[nameKey] = nil
	end
	local bareKey = Ledger.PlayerKey(nil, entry.name, nil)
	if bareKey and idx.byName[bareKey] == primaryKey then
		idx.byName[bareKey] = nil
	end
	if type(entry.guid) == "string" and idx.byGuid[entry.guid] == primaryKey then
		idx.byGuid[entry.guid] = nil
	end
end

local function BucketIndex(bucket)
	if not bucket then return nil end
	local idx = indices[bucket]
	if not idx then
		idx = { byName = {}, byGuid = {} }
		if type(bucket.entries) == "table" then
			for primaryKey, entry in pairs(bucket.entries) do
				IndexEntry(idx, primaryKey, entry)
			end
		end
		indices[bucket] = idx
	end
	return idx
end

local function LookupKey(bucket, playerKey)
	if not bucket or not playerKey then return nil end
	if bucket.entries[playerKey] ~= nil then return playerKey end
	local idx = BucketIndex(bucket)
	local mapped = idx and (idx.byName[playerKey] or idx.byGuid[playerKey]) or nil
	if mapped and bucket.entries[mapped] ~= nil then return mapped end
	return nil
end

--- Returns the per-guild bucket, creating it on first use.
local function Bucket(guildKey)
	if not db or not guildKey then return nil end
	local guilds = db.guilds
	local bucket = guilds[guildKey]
	if not bucket then
		bucket = { entries = {}, count = 0, notes = {} }
		guilds[guildKey] = bucket
	end
	-- Repair fills missing sub-tables, but a bucket created by an older build
	-- may predate a field. Cheaper to check here than to version the bucket.
	bucket.entries = bucket.entries or {}
	bucket.notes = bucket.notes or {}
	bucket.count = bucket.count or 0
	return bucket
end

Ledger.Bucket = Bucket

--- Resolves an existing primary ledger key across GUID and canonical Name-Realm
--- in the guild's bucket before falling back to `Ledger.PlayerKey`. Prevents
--- splitting one player across two entries when GuildFinder supplies `guid`
--- while /who, ChatWatch, Manual, and Observer supply `Name-Realm`.
function Ledger.ResolveKey(guid, name, realm, guildKey)
	local bucket = Bucket(guildKey or Ledger.GuildKey())
	if bucket then
		if guid and guid ~= "" then
			local found = LookupKey(bucket, guid)
			if found then return found end
		end
		local nameKey = Ledger.PlayerKey(nil, name, realm)
		if nameKey then
			local found = LookupKey(bucket, nameKey)
			if found then return found end
		end
		if name and realm and realm ~= "" and BareIndexable({ realm = realm }) then
			local bareKey = Ledger.PlayerKey(nil, name, nil)
			if bareKey then
				local found = LookupKey(bucket, bareKey)
				if found then return found end
			end
		end
	end
	return Ledger.PlayerKey(guid, name, realm)
end

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

--- The entry for a player in the current guild's ledger, or nil.
function Ledger.Get(playerKey, guildKey)
	if not playerKey then return nil end
	local bucket = Bucket(guildKey or Ledger.GuildKey())
	if not bucket then return nil end
	local resolved = LookupKey(bucket, playerKey)
	return resolved and bucket.entries[resolved] or nil
end

--- Whether this player may be contacted right now.
---
--- Returns false plus a reason, because the caller -- and eventually the UI --
--- needs to distinguish "already spoken to recently" from "told us no", and
--- the scheduler needs the distinction to compute fresh yield honestly.
function Ledger.IsEligible(playerKey, now, guildKey)
	local entry = Ledger.Get(playerKey, guildKey)

	-- Removed from the guild, or left it lately (2026-12-04, Data/Departures.lua): asked BEFORE "no entry
	-- means yes", because a helper's ledger is empty and knows nobody, and asked by name, because that is
	-- what the guild's event log gives. A GUID key with no entry has no name to ask with.
	local departures = GK.Departures
	if departures then
		local name = entry and entry.name
		if not name and type(playerKey) == "string" and not playerKey:find("^Player%-") then name = playerKey end
		local why = name and departures.Blocks(name, now, guildKey)
		if why == "kicked" then return false, "kicked" end
		if why == "quit" then return false, "left" end
	end

	-- Another recruiter has them (2026-12-06, Pipeline/Claims.lua): whispered or invited within the recontact window,
	-- or holding them in their queue right now. Asked by every key the person is known by, as below.
	local claims = GK.Claims
	local function Claimed()
		if not (claims and claims.Blocks) then return nil end
		local name, realm, guid = entry and entry.name, entry and entry.realm, entry and entry.guid
		if not entry and type(playerKey) == "string" then
			if playerKey:find("^Player%-") then guid = playerKey else name = playerKey end
		end
		return claims.Blocks(name, realm, guid)
	end

	if not entry then
		if Claimed() then return false, "claimed" end
		return true
	end

	if entry.joined then return false, "joined" end
	if entry.declined then return false, "declined" end

	-- Observed to be in a guild, by the server, at invite time. Unlike a
	-- decline this is not a judgement about the pitch and not about us at all;
	-- it just means the scan data was stale. Re-approaching them would spend a
	-- click to be told the same thing again.
	--
	-- Not permanent in principle -- people leave guilds -- but the addon has no
	-- way to observe that, so the honest position is to stop rather than to
	-- retry on a timer and hope.
	if entry.guilded then return false, "guilded" end

	if Claimed() then return false, "claimed" end

	if not GK.Config.Get("ledger.recontactEnabled") then
		return false, "contacted"
	end

	local window = GK.Config.Get("ledger.recontactDays") * 86400
	local elapsed = (now or time()) - (entry.lastContact or 0)
	if elapsed < window then return false, "cooldown" end

	-- Presence-aware refinement, REQUIREMENTS §9. Someone who stayed online after being
	-- whispered and said nothing has answered; someone who vanished probably
	-- never read it. Only the latter is worth a second attempt.
	if GK.Config.Get("ledger.presenceAware") and entry.seenOnlineAfter then
		return false, "ignored"
	end

	return true
end

-- ---------------------------------------------------------------------------
-- Writing
-- ---------------------------------------------------------------------------

--- Records that a player was contacted. Creates or updates the entry and
--- returns it.
function Ledger.RecordContact(candidate, templateId, now)
	local guildKey = Ledger.GuildKey()
	local bucket = Bucket(guildKey)
	if not bucket then return nil end

	local key = Ledger.ResolveKey(candidate.guid, candidate.name, candidate.realm, guildKey)
	if not key then return nil end

	now = now or time()
	local entry = bucket.entries[key]

	if not entry then
		entry = {
			tier = FULL,
			name = candidate.name,
			realm = candidate.realm,
			guid = candidate.guid,
			level = candidate.level,
			-- The TOKEN, not the display name. Candidates carry classToken and
			-- className; an earlier version read `candidate.class`, which no
			-- source has ever set, so the class was silently never recorded --
			-- zero values across a whole session of live data. Falls back
			-- through the other spellings rather than assuming one.
			class = candidate.classToken or candidate.class or candidate.className,
			race = candidate.race,
			source = candidate.source,
			group = candidate.group,
			firstContact = now,
			contacts = 0,
		}
		bucket.entries[key] = entry
		bucket.count = bucket.count + 1
		bucket.fullCount = (bucket.fullCount or CountFull(bucket)) + 1
	else
		entry.name = entry.name or candidate.name
		entry.realm = entry.realm or candidate.realm
		if (not entry.guid or entry.guid == "") and candidate.guid and candidate.guid ~= "" then
			entry.guid = candidate.guid
		end
	end
	IndexEntry(BucketIndex(bucket), key, entry)

	-- Re-contacting a demoted entry promotes it back to full, so the counter
	-- has to follow. Missing this would let fullCount drift below reality and
	-- silently stop the demotion pass from ever running again.
	if (entry.tier or FULL) ~= FULL then
		bucket.fullCount = (bucket.fullCount or CountFull(bucket)) + 1
	end

	entry.tier = FULL
	entry.lastContact = now
	entry.contacts = (entry.contacts or 0) + 1
	entry.templateId = templateId
	entry.seenOnlineAfter = nil

	Ledger.EnforceCap(bucket)
	-- a helper's GuildKeeper keeps a line for the guild lead's results (3.0.0); nothing otherwise
	if GK.Helper then GK.Helper.Note("whispered", entry.name, { realm = entry.realm }) end
	return entry
end

-- ---------------------------------------------------------------------------
-- Open reply leads (2.4.12)
-- ---------------------------------------------------------------------------
-- The candidate queue is deliberately not saved (Pipeline/Queue.lua says why),
-- and until 2.4.12 nothing else held a reply that was still waiting for an
-- answer either. So every /reload deleted every open [QUESTION] and [ACCEPTED]
-- row, and because the ledger already said `replied`, nothing brought them
-- back: on 2026-11-14, 1,120 of 1,121 people who whispered back were detected,
-- and 461 of them sat at replied-but-unresolved after the reloads the player
-- had been told to use (Forever/Guides/AddonDevelopment.md §1m).
--
-- A lead is now an explicit state on its ledger entry:
--
--   replyState   "open" while it waits for the player; "closed" once resolved
--   replyKind    "question" or "accepted" -- which row it was
--   replyText    the last thing they said, as the queue shows it
--   replyFollowUp  an [ACCEPTED] row that then asked something
--   lastReplyAt  when they last whispered
--
-- OTHER PEOPLE'S WORDS, so the least that rebuilds the row: one message (the
-- one the row shows), clipped to a whisper's 255 bytes, gone the moment the
-- lead closes, gone when the restore window passes, gone when the entry is
-- demoted.

local REPLY_TEXT_MAX = 255
Ledger.REPLY_TEXT_MAX = REPLY_TEXT_MAX

--- Trimmed and cut to at most 255 bytes, never inside a UTF-8 character.
--- nil for anything that is not readable text.
local function ClipReply(text)
	if type(text) ~= "string" then return nil end
	if GK.API and GK.API.IsSecret and GK.API.IsSecret(text) then return nil end
	text = text:gsub("^%s+", ""):gsub("%s+$", "")
	if text == "" then return nil end
	return GK.Text.Cut(text, REPLY_TEXT_MAX)
end

Ledger.ClipReply = ClipReply

--- Closes one entry's lead and drops the words with it.
local function CloseEntryReply(entry)
	if type(entry) ~= "table" or entry.replyState ~= "open" then return false end
	entry.replyState = "closed"
	-- When (2.6.1): the rebuild from ChatRecorder after a reload must tell a
	-- reply he dealt with from one that arrived after it.
	entry.replyClosedAt = time()
	entry.replyKind = nil
	entry.replyText = nil
	entry.replyFollowUp = nil
	entry.replyAnswered = nil
	entry.lastReplyAt = nil
	return true
end

--- Records that this person's reply is waiting for the player.
---
--- @param kind string "accepted" or "question"
--- @param text string|nil what they said; kept only if readable
function Ledger.OpenReply(playerKey, kind, text, now)
	local entry = Ledger.Get(playerKey)
	if not entry then return nil end
	entry.replyState = "open"
	entry.replyKind = (kind == "accepted") and "accepted" or "question"
	entry.lastReplyAt = now or time()
	local clipped = ClipReply(text)
	if clipped then entry.replyText = clipped end
	if entry.replyKind ~= "accepted" then entry.replyFollowUp = nil end
	-- Something new from them is waiting again (2.8.1: answered rows stay).
	entry.replyAnswered = nil
	return entry
end

--- He answered their question (2.8.1): the row stays, no longer waiting, and
--- after a reload it comes back answered, not as a new question.
function Ledger.NoteReplyAnswered(playerKey)
	local entry = Ledger.Get(playerKey)
	if not entry or entry.replyState ~= "open" then return false end
	entry.replyAnswered = true
	return true
end

--- An [ACCEPTED] row that asked a follow-up question: kept as accepted (they
--- still said yes), with the question flagged as waiting.
function Ledger.NoteReplyFollowUp(playerKey, waiting)
	local entry = Ledger.Get(playerKey)
	if not entry or entry.replyState ~= "open" then return false end
	entry.replyFollowUp = waiting and true or nil
	return true
end

--- Closes this person's lead: they were answered, invited, skipped, refused,
--- joined. Returns whether there was an open one.
function Ledger.CloseReply(playerKey)
	return CloseEntryReply(Ledger.Get(playerKey))
end

--- Marks an outcome. Kept as one entry point so that a new outcome cannot be
--- added without deciding how it affects eligibility.
---
--- And how it affects a waiting reply: an invite sent, a join, a refusal, a
--- declined invite and a server "already in a guild" each resolve one, so
--- each closes it here rather than at every caller.
local RESOLVES_REPLY = {
	invited = true, joined = true, declined = true, refused = true, guilded = true,
}

function Ledger.RecordOutcome(playerKey, outcome, now)
	local entry = Ledger.Get(playerKey)
	if not entry then return nil end
	now = now or time()

	if RESOLVES_REPLY[outcome] then CloseEntryReply(entry) end

	if outcome == "replied" then
		entry.replied = true
		entry.repliedAt = entry.repliedAt or now
	elseif outcome == "invited" then
		entry.invited = true
		entry.invitedAt = now
	elseif outcome == "joined" then
		entry.joined = true
		entry.joinedAt = now
	elseif outcome == "left" then
		entry.left = true
		entry.leftAt = now
	elseif outcome == "declined" then
		entry.declined = true
		entry.declinedAt = now
	elseif outcome == "refused" then
		-- Said no in their own words, which is a stronger and earlier signal
		-- than declining an invite dialog. Kept as its own field rather than
		-- folded into `declined`, because the two are reached differently and
		-- only this one should stop the addon proposing an invite: someone who
		-- clicked decline and then opened a conversation may have changed
		-- their mind, and someone who typed "no thanks" has not.
		entry.refused = true
		entry.refusedAt = now
		entry.declined = true
		entry.declinedAt = now
	elseif outcome == "guilded" then
		-- The server refused an invite because they are already in a guild.
		-- This is the only first-hand evidence of guild membership the client
		-- ever gets: /who reported them unguilded when they were scanned, and
		-- nothing rechecks between the scan and the press.
		entry.guilded = true
		entry.guildedAt = now
	elseif outcome == "seenOnline" then
		entry.seenOnlineAfter = true
	end

	-- a helper's GuildKeeper keeps a line for the guild lead's results (3.0.0)
	if GK.Helper and (outcome == "invited" or outcome == "joined" or outcome == "declined" or outcome == "refused") then
		GK.Helper.Note(outcome, entry.name, { realm = entry.realm })
	end
	return entry
end

--- Files an outcome that happened at `at`, learnt only now (a helper's results). A reply that came after it and still
--- waits stands: the older outcome is not filed, or the reply would be closed, now or at the next /reload. A join is
--- always filed. A date already later stays. Returns the entry, or nil for an unknown person.
function Ledger.RecordPast(playerKey, outcome, at)
	local entry = Ledger.Get(playerKey)
	if not entry then return nil end
	if outcome ~= "joined" and entry.replyState == "open" and (tonumber(entry.lastReplyAt) or 0) > at then return entry end
	local had = { invitedAt = entry.invitedAt, joinedAt = entry.joinedAt, declinedAt = entry.declinedAt,
		refusedAt = entry.refusedAt }
	Ledger.RecordOutcome(playerKey, outcome, at)
	for field, when in pairs(had) do
		if (tonumber(when) or 0) > at then entry[field] = when end
	end
	return entry
end

-- ---------------------------------------------------------------------------
-- Retention
-- ---------------------------------------------------------------------------

-- Fields that carry the story rather than the fact of contact. Demotion drops
-- exactly these and nothing else.
local DETAIL_FIELDS = {
	"level", "class", "race", "source", "group", "templateId",
	"firstContact", "repliedAt", "invitedAt", "joinedAt", "leftAt",
	"declinedAt", "contacts", "seenOnlineAfter",
	-- A waiting reply, and the words in it. A marker is an entry old enough
	-- to have shed its story; somebody else's sentence is the first thing to go.
	"replyState", "replyKind", "replyText", "replyFollowUp", "lastReplyAt",
}

-- Kept for somebody who joined (round 36). How long recruits stay is known only when they leave, which is mostly
-- after their story is shed; without these only the departures of the first days were ever counted.
local MEMBERSHIP_FIELDS = { joinedAt = true, leftAt = true, templateId = true, source = true }

--- Counts FULL-tier entries. Used to seed the denormalised counter; never in
--- the hot path.
function CountFull(bucket)
	local n = 0
	for _, entry in pairs(bucket.entries) do
		if (entry.tier or FULL) == FULL then n = n + 1 end
	end
	return n
end

--- Reduces an entry to a marker: who, when last contacted, and whether the
--- door is closed. Everything else goes.
local function Demote(entry)
	local member = entry.joined and entry.joinedAt
	for i = 1, #DETAIL_FIELDS do
		local field = DETAIL_FIELDS[i]
		if not (member and MEMBERSHIP_FIELDS[field]) then entry[field] = nil end
	end
	entry.tier = MARKER
end

Ledger.Demote = Demote

--- When this person last left the guild, if nothing shows them back in it since: by their own record, or by the
--- guild's event log (Data/Departures.lua), which also knows who left while this computer was off. Nil otherwise.
local function DepartedAt(entry)
	if entry.left then return entry.leftAt or math.huge end
	return Ledger.LoggedDeparture(entry)
end

--- When the guild's event log says that this person left, if that is after they joined or came back. Nil otherwise.
function Ledger.LoggedDeparture(entry)
	local D = GK.Departures
	local key = D and D.Key(entry.name)
	if not key then return nil end
	local since, last = math.max(entry.joinedAt or 0, entry.backAt or 0), nil
	for _, store in ipairs({ D.Quits() or false, D.Kicks() or false }) do
		local rec = store and store[key]
		local at = type(rec) == "table" and tonumber(rec.at) or nil
		if at and at > since and at > (last or 0) then last = at end
	end
	return last
end

--- Whether their record says they are in the guild now: `joined` stays when somebody leaves, since the counts need
--- it, so it does not say so by itself. The roster is the caller's to ask as well.
function Ledger.InGuild(entry)
	return entry and entry.joined and DepartedAt(entry) == nil or false
end

--- Whether nothing of theirs waits for an answer: they are in the guild, have an invite out, said no, declined, or
--- are in another guild. The invite of a membership that has ended is not one that is out.
function Ledger.Settled(entry)
	if entry.refused or entry.declined or entry.guilded or Ledger.InGuild(entry) then return true end
	return entry.invited and (entry.invitedAt or 0) >= (DepartedAt(entry) or 0) or false
end

--- Whether forgetting this person would let Recruiting ask somebody who has answered already: they joined, declined,
--- are in a guild, or wait for a reply. (A reply closed before 2.6.1 has no `replyClosedAt`; it is closed all the same.)
function Ledger.DoorClosed(entry)
	return entry.joined or entry.declined or entry.guilded or Ledger.ReplyWaits(entry) or false
end

--- Whether a reply of theirs still waits for the player.
function Ledger.ReplyWaits(entry)
	return entry.replyState ~= nil and entry.replyState ~= "closed" and not entry.replyClosedAt
end

--- Removes one entry, keeping the count, the full count and the lookups right. Returns 1, or 0 when it is not there.
--- The trim's (Data/Trim.lua): the caller decides who may go.
function Ledger.Remove(bucket, key)
	local entry = bucket and bucket.entries[key]
	if entry == nil then return 0 end
	if type(entry) == "table" and (entry.tier or FULL) == FULL and bucket.fullCount then
		bucket.fullCount = math.max(0, bucket.fullCount - 1)
	end
	UnindexEntry(indices[bucket], key, entry)
	bucket.entries[key] = nil
	bucket.count = math.max(0, (bucket.count or 1) - 1)
	return 1
end

--- Sheds one entry's story, keeping who and whether the door is closed (a marker). Returns 1 when it shed any.
function Ledger.Shed(bucket, key)
	local entry = bucket and bucket.entries[key]
	if type(entry) ~= "table" or (entry.tier or FULL) ~= FULL then return 0 end
	Demote(entry)
	if bucket.fullCount then bucket.fullCount = math.max(0, bucket.fullCount - 1) end
	return 1
end

--- Brings a bucket back within its two thresholds.
---
--- `detailEntries` is where the *story* starts being shed; `maxEntries` is
--- where *identity* does. Because an invariant guarantees the first is never
--- greater than the second, anything old enough to be deleted has already
--- been demoted -- so deletion never destroys a full record.
---
--- **Amortised, because this runs on a hardware event.** The first version
--- sorted the whole ledger on every single contact once the threshold was
--- crossed: measured at 1.6 ms per press against 5,000 entries, versus 0.001 ms
--- below it -- and it would keep growing with the ledger. A press is a frame,
--- and a frame is 16 ms.
---
--- So the count of FULL entries is tracked rather than recomputed, the sort
--- happens only when that count exceeds the threshold, and it then demotes
--- down to a margin below it so the next several hundred presses do no work at
--- all. Deletion has a margin for the same reason, a small one: at the cap, every new contact sorted the whole
--- history and wrote its warning in chat.
local MARGIN = 0.9
-- The most contacts kept, whatever `ledger.maxEntries` says. The saved file no longer sets this (Ledger.PackSaved
-- below): it bounds the memory the running game needs for them.
Ledger.SAFE_MAX = 120000
local DELETE_MARGIN = 0.99

function Ledger.EnforceCap(bucket)
	local detailLimit = GK.Config.Get("ledger.detailEntries")
	local hardLimit = math.min(GK.Config.Get("ledger.maxEntries"), Ledger.SAFE_MAX)

	bucket.fullCount = bucket.fullCount or CountFull(bucket)

	local needsDemote = bucket.fullCount > detailLimit
	local needsDelete = bucket.count > hardLimit
	if not needsDemote and not needsDelete then return end
	-- People who may be asked again anyway are forgotten first: losing one who declined, or one whispered last week,
	-- is what gets somebody whispered twice.
	local freeBefore = GK.Config.Get("ledger.recontactEnabled")
		and time() - GK.Config.Get("ledger.recontactDays") * 86400 or -math.huge

	local ordered = {}
	for key, entry in pairs(bucket.entries) do
		ordered[#ordered + 1] = { key = key, at = entry.lastContact or 0 }
	end
	table.sort(ordered, function(a, b) return a.at < b.at end)

	if needsDemote then
		-- Demote past the threshold with room to spare, so this does not fire
		-- again on the very next contact.
		local target = math.floor(detailLimit * MARGIN)
		local toDemote = bucket.fullCount - target
		local demoted = 0
		for i = 1, #ordered do
			if demoted >= toDemote then break end
			local entry = bucket.entries[ordered[i].key]
			if entry and (entry.tier or FULL) == FULL then
				Demote(entry)
				demoted = demoted + 1
			end
		end
		bucket.fullCount = bucket.fullCount - demoted
	end

	if needsDelete then
		for i = 1, #ordered do
			local row = ordered[i]
			row.held = (row.at >= freeBefore or Ledger.DoorClosed(bucket.entries[row.key])) and 1 or 0
		end
		table.sort(ordered, function(a, b)
			if a.held ~= b.held then return a.held < b.held end
			return a.at < b.at
		end)
		local deleteCount = bucket.count - math.ceil(hardLimit * DELETE_MARGIN)
		local deleted = 0
		local idx = indices[bucket]
		for i = 1, #ordered do
			if deleted >= deleteCount then break end
			local entry = bucket.entries[ordered[i].key]
			if entry then
				if (entry.tier or FULL) == FULL then
					bucket.fullCount = math.max(0, (bucket.fullCount or 1) - 1)
				end
				UnindexEntry(idx, ordered[i].key, entry)
				bucket.entries[ordered[i].key] = nil
				bucket.count = bucket.count - 1
				deleted = deleted + 1
			end
		end
		if deleted > 0 then
			GK.Warn(L["LEDGER_PRUNED"], deleted)
		end
	end
end

-- ---------------------------------------------------------------------------
-- The saved form: older contacts are packed (2026-12-23)
-- ---------------------------------------------------------------------------
-- A contact is about 2.6 different values in the saved file, and the game cannot load a file of more than 262,143
-- (Core/SyncCatalog.lua, PackSaved). So the older ones are saved as text, PACK_SIZE people to a string. Only the
-- file differs: at login every one of them is a contact again, and nothing that reads the ledger knows of this.
Ledger.PACK_DAYS = 60       -- last contacted longer ago than this
Ledger.PACK_KEEP = 50000    -- and whatever is past the newest this many: with the rest of the file, always loadable
Ledger.PACK_FROM = 500      -- fewer than this many are not worth it
Ledger.PACK_SIZE = 50

--- The keys of the contacts to pack, in a fixed order.
local function OlderKeys(entries, now)
	local cutoff, rows, old = now - Ledger.PACK_DAYS * 86400, {}, {}
	for key, entry in pairs(entries) do
		if type(entry) == "table" then rows[#rows + 1] = { key = key, at = tonumber(entry.lastContact) or 0 } end
	end
	table.sort(rows, function(a, b)
		if a.at ~= b.at then return a.at > b.at end
		return tostring(a.key) < tostring(b.key)
	end)
	for i, row in ipairs(rows) do
		if i > Ledger.PACK_KEEP or row.at < cutoff then old[#old + 1] = row.key end
	end
	return old
end

--- A guild's bucket as it is saved: a copy whose older contacts are strings. The running ledger keeps its own.
local function PackBucket(bucket, now)
	if type(bucket) ~= "table" or type(bucket.entries) ~= "table" then return bucket end
	local old = OlderKeys(bucket.entries, now)
	if #old < Ledger.PACK_FROM then return bucket end
	local entries, packed = {}, {}
	for key, entry in pairs(bucket.entries) do entries[key] = entry end
	-- strings that could not be read at login are kept: a later version may read them
	for i, text in ipairs(type(bucket.packed) == "table" and bucket.packed or {}) do packed[i] = text end
	for from = 1, #old, Ledger.PACK_SIZE do
		local part = {}
		for i = from, math.min(from + Ledger.PACK_SIZE - 1, #old) do
			part[old[i]] = entries[old[i]]
			entries[old[i]] = nil
		end
		local text = GK.Share.Encode(part)
		if not text then return bucket end
		packed[#packed + 1] = text
	end
	local copy = {}
	for k, v in pairs(bucket) do copy[k] = v end
	copy.entries, copy.packed, copy.packedCount = entries, packed, #old
	return copy
end

--- The guilds' records as they are saved.
function Ledger.PackSaved(guilds, now)
	if type(guilds) ~= "table" then return guilds end
	local copy = {}
	for guildKey, bucket in pairs(guilds) do copy[guildKey] = PackBucket(bucket, now or time()) end
	return copy
end

--- Makes every packed contact of a saved database a contact again, where it stands. One that is there already is
--- kept, and what only the packed one knew is added: an older GuildKeeper does not see the packed ones, so a person
--- who declined can have a new record beside them. A string that cannot be read stays as it is.
function Ledger.UnpackSaved(saved)
	for _, bucket in pairs(type(saved) == "table" and type(saved.guilds) == "table" and saved.guilds or {}) do
		if type(bucket) == "table" and type(bucket.packed) == "table" then
			local entries, unread = type(bucket.entries) == "table" and bucket.entries or {}, {}
			for _, text in ipairs(bucket.packed) do
				local part = GK.Share.Decode(text)
				if type(part) ~= "table" then unread[#unread + 1] = text end
				for key, old in pairs(type(part) == "table" and part or {}) do
					local entry = entries[key]
					if type(entry) ~= "table" then
						entries[key] = old
					else
						for k, v in pairs(old) do if entry[k] == nil then entry[k] = v end end
					end
				end
			end
			bucket.entries, bucket.packed, bucket.packedCount = entries, unread[1] and unread or nil, nil
		end
	end
	return saved
end

--- Packs the running database for the file. Core/Init.lua calls it at logout, after every other logout handler.
function Ledger.Save()
	if GK.db then GK.db.guilds = Ledger.PackSaved(GK.db.guilds) end
end

-- ---------------------------------------------------------------------------
-- Notes
-- ---------------------------------------------------------------------------
-- Addon-local, per §10: C_GuildInfo.SetNote carries HasRestrictions and is the
-- single entry point for BOTH public and officer notes, so both are closed to
-- addons. See Guides/AddonDevelopment.md §1c. These notes are visible only to
-- this installation.

function Ledger.GetNote(playerKey, guildKey)
	local bucket = Bucket(guildKey or Ledger.GuildKey())
	return bucket and bucket.notes[playerKey] or nil
end

--- Attaches a note, or removes it.
---
--- WHITESPACE-ONLY CLEARS, and the trimming belongs here rather than in a
--- caller. Stored as " ", a note renders as empty and cannot be got rid of --
--- the box looks blank, so the player deletes nothing and saves nothing. The
--- rule lived in Controller.SetNote, which was written for the note box in the
--- main window and became unreachable when that window was deleted, so the one
--- surviving caller -- the slash command, going straight to the ledger -- did
--- not get it. Moved to the store, which is where a rule about what may be
--- stored belongs (§1aw).
function Ledger.SetNote(playerKey, text, guildKey)
	local bucket = Bucket(guildKey or Ledger.GuildKey())
	if not bucket then return false end

	text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
	bucket.notes[playerKey] = (text ~= "" and text) or nil
	return true
end

-- ---------------------------------------------------------------------------
-- Info and the Flyer, remembered (3.1.0)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-11-30: "i click info and then click skip often enough to want a feature to wit if they msg
-- me back info is greyed out b/c i've already send them the thing." Until 3.1.0 nothing remembered an Info: a skip,
-- a new whisper or a reload offered it again. Now each one is kept here, per guild, beside the notes:
--
--   bucket.infoSent[Name-Realm]  = { at = time, v = version }   the guild description (Info)
--   bucket.flyerSent[Name-Realm] = { at = time, v = version }   the flyer (Info on a row marked No)
--
-- KEYED BY NAME, not by the ledger's key: Info is often an answer to someone the ledger has no entry for (it records
-- no contact, Pipeline/Actions.lua SendInfo says why), and one who has an entry may have it under a GUID the next
-- whisper does not carry. Looked up by Name-Realm and, where that realm is the player's own (any realm on Forever,
-- which has one), by the bare name too; a bare name is looked up as the player's own realm.
-- Made only when first written, so a bucket that never sent Info has no such table. Dropped after a year.

local INFO_KINDS = { info = "infoSent", flyer = "flyerSent" }
Ledger.INFO_KEEP_SECONDS = 365 * 24 * 3600

local function InfoKeys(name, realm)
	local nameKey = Ledger.PlayerKey(nil, name, realm)
	local other
	if realm and realm ~= "" then
		if BareIndexable({ realm = realm }) then other = Ledger.PlayerKey(nil, name, nil) end
	else
		local mine = GK.API and GK.API.GetNormalizedRealmName and GK.API.GetNormalizedRealmName()
		if mine and mine ~= "" then other = Ledger.PlayerKey(nil, name, mine) end
	end
	if other == nameKey then other = nil end
	return nameKey, other
end

--- Records that Info (`kind` "info", the default) or the Flyer (`kind` "flyer") went to this person.
--- @return table|nil the record
function Ledger.NoteInfoSent(candidate, kind, now)
	if type(candidate) ~= "table" then return nil end
	local field = INFO_KINDS[kind or "info"]
	local bucket = field and Bucket(Ledger.GuildKey())
	if not bucket then return nil end
	local nameKey = InfoKeys(candidate.name, candidate.realm)
	if not nameKey then return nil end
	local sent = bucket[field]
	if not sent then
		sent = {}
		bucket[field] = sent
	end
	-- The one it replaces is kept on it (3.1.0, second review): if this one turns out not to have arrived
	-- (ForgetInfoSent), the earlier, delivered one comes back rather than nothing.
	local prior = sent[nameKey]
	local record = { at = now or time(), v = GK.version, prior = type(prior) == "table" and { at = prior.at, v = prior.v } or nil }
	sent[nameKey] = record
	return record
end

--- When Info (or the Flyer, `kind` "flyer") last went to this person in this guild, or nil.
function Ledger.InfoSentAt(candidate, kind)
	if type(candidate) ~= "table" then return nil end
	local field = INFO_KINDS[kind or "info"]
	local bucket = field and Bucket(Ledger.GuildKey())
	local sent = bucket and bucket[field]
	if not sent then return nil end
	local nameKey, bareKey = InfoKeys(candidate.name, candidate.realm)
	local record = (nameKey and sent[nameKey]) or (bareKey and sent[bareKey]) or nil
	return type(record) == "table" and tonumber(record.at) or nil
end

--- Forgets a record made at or after `since` (review of 2026-11-30): the Info never reached them (the server
--- said they are not online), so it must not stay greyed. Both kinds. Returns how many went.
function Ledger.ForgetInfoSent(candidate, since)
	if type(candidate) ~= "table" then return 0 end
	local bucket = Bucket(Ledger.GuildKey())
	if not bucket then return 0 end
	local dropped = 0
	for _, field in pairs(INFO_KINDS) do
		local sent = bucket[field]
		if sent then
			for _, key in ipairs({ InfoKeys(candidate.name, candidate.realm) }) do
				local record = sent[key]
				if type(record) == "table" and (tonumber(record.at) or 0) >= (since or 0) then
					sent[key] = record.prior   -- an earlier one that did arrive, or nothing
					dropped = dropped + 1
				end
			end
		end
	end
	return dropped
end

--- Drops records older than `keep` seconds (INFO_KEEP_SECONDS when not given, the trim's own days when it is)
--- from one bucket. Returns how many went.
function Ledger.PruneInfoSent(bucket, now, keep)
	local dropped = 0
	local cutoff = (now or time()) - math.min(tonumber(keep) or Ledger.INFO_KEEP_SECONDS, Ledger.INFO_KEEP_SECONDS)
	for _, field in pairs(INFO_KINDS) do
		local sent = type(bucket) == "table" and bucket[field]
		if type(sent) == "table" then
			for key, record in pairs(sent) do
				if type(record) ~= "table" or (tonumber(record.at) or 0) < cutoff then
					sent[key] = nil
					dropped = dropped + 1
				end
			end
		end
	end
	return dropped
end

-- ---------------------------------------------------------------------------
-- Statistics
-- ---------------------------------------------------------------------------

--- Counts for the exhaustion display of REQUIREMENTS §5.5 and its stats view,
--- REQUIREMENTS §8.
function Ledger.Summary(guildKey)
	local bucket = Bucket(guildKey or Ledger.GuildKey())
	if not bucket then return nil end

	local summary = {
		total = 0, full = 0, markers = 0,
		replied = 0, invited = 0, joined = 0, left = 0,
		declined = 0,
		-- Everyone on the ledger who is in the guild, however they got there.
		-- Kept apart from `joined` rather than folded in, because the two
		-- answer different questions and one of them is about this addon.
		inGuild = 0,
	}

	for _, entry in pairs(bucket.entries) do
		summary.total = summary.total + 1
		if (entry.tier or FULL) == FULL then
			summary.full = summary.full + 1
		else
			summary.markers = summary.markers + 1
		end
		if entry.replied then summary.replied = summary.replied + 1 end
		if entry.invited then summary.invited = summary.invited + 1 end

		-- A JOIN THIS ADDON RECORDED, not merely someone in the guild who is
		-- also in the ledger. `joinedAt` is stamped only on the path that
		-- watches the roster and finds a person it had contacted; an entry
		-- flagged `joined` without one was in the guild before the addon met
		-- them.
		--
		-- Live saved variables: 234 entries flagged, 59 with a timestamp. The
		-- 175 are members recorded so they would not be whispered again, and
		-- counting them made a display headed "who have I talked to" report
		-- people it had never talked to. The same conflation, from the same
		-- field, produced a wrong figure in the guide before it was noticed
		-- here.
		if entry.joined then
			if Ledger.InGuild(entry) then summary.inGuild = summary.inGuild + 1 end
			if entry.joinedAt then summary.joined = summary.joined + 1 end
		end

		-- Departures follow the same rule, and for the stronger reason: a
		-- departure is only meaningful against a join, which is exactly what
		-- Stats.RecordDeparture already requires before it will record one.
		-- Counting them differently here would put two numbers on screen that
		-- describe different populations.
		if entry.left and entry.joinedAt then
			summary.left = summary.left + 1
		end
		if entry.declined then summary.declined = summary.declined + 1 end
	end

	return summary
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Ledger:OnInit(saved)
	db = saved
	indices = setmetatable({}, { __mode = "k" })

	-- bucket.count is denormalised so the cap check does not walk the whole
	-- ledger on every press. Denormalised counters drift, so it is rebuilt
	-- once at load rather than trusted from disk, alongside the secondary
	-- Name-Realm <-> GUID lookup.
	for _, bucket in pairs(db.guilds) do
		local n = 0
		local idx = { byName = {}, byGuid = {} }
		if type(bucket.entries) == "table" then
			for primaryKey, entry in pairs(bucket.entries) do
				n = n + 1
				IndexEntry(idx, primaryKey, entry)
			end
		end
		indices[bucket] = idx
		bucket.count = n
		bucket.fullCount = nil   -- recomputed lazily on first use
		Ledger.PruneInfoSent(bucket)
	end
end
