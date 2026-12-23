select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Pipeline/Queue.lua" -- stamp
-- Queue.lua
-- Layer: pipeline. Who to approach next.
--
-- Ordering is SIMPLE AND EXPLICIT by decision (REQUIREMENTS §7): source
-- priority, then an order the user controls. No weighted score, no learned
-- ranking. That is a deliberate contrast with the scheduler, which is
-- weighted and learned -- and the distinction is real rather than
-- inconsistent. The scheduler decides *which query to run*, a question with a
-- measurable right answer. This decides *who to talk to next*, where the user
-- can see the list and should not have to argue with a hidden score.
--
-- Source priority needs no data to be correct on day one: someone who typed
-- "lf guild" in Trade outranks a cold /who hit because they asked.

local _, GK = ...
local L = GK.L

local Queue = GK.NewModule("Queue", "recruiting")

-- Lower sorts first. Replies lead because a reply is the strongest signal
-- available -- that person has already responded to an approach.
local PRIORITY = {
	-- A new member greeted late is worse than a recruit approached late: they
	-- are already in the guild, watching to see whether anyone notices.
	welcome     = 0,
	reply       = 1,
	chat        = 2,
	guildfinder = 3,
	manual      = 4,
	who         = 5,
}

Queue.PRIORITY = PRIORITY

--- Sources that arrived because the player came to us. §5.0 gives these
--- distinct chrome and lets them interrupt the sweep.
local INBOUND = { welcome = true, reply = true, chat = true, guildfinder = true }
Queue.INBOUND = INBOUND

--- Sources that answered or applied directly to us and may therefore enter the
--- queue even when already in the ledger. Public-channel sightings (`chat`) get
--- inbound visual priority on first contact, NOT a pass to cold-whisper the
--- same player twice.
local BYPASS_ELIGIBILITY = { welcome = true, reply = true, guildfinder = true }
Queue.BYPASS_ELIGIBILITY = BYPASS_ELIGIBILITY

-- Which watch-list warning a source raises (Data/WatchList.lua CONTEXTS).
Queue.WATCH_CONTEXT = { who = "who", chat = "chat", guildfinder = "apply",
	reply = "whisper", welcome = "roster" }

local items = {}
local index = {}
local sequence = 0
local preferredKey = nil   -- a row he clicked, next under the big button (2.8.1)
local restoring = false    -- the saved queue is being put back (2026-12-02): nothing is said per row

-- ---------------------------------------------------------------------------
-- Ordering
-- ---------------------------------------------------------------------------

-- Saying yes, held (2.5.10). With "When someone says yes, invite them next"
-- OFF, a yes (a `reply` row: only acceptances are queued, questions wait in
-- the queue window) ranks after everyone else, so the big button keeps
-- whispering the queue and reaches the yeses when the rest are done -- or
-- at once when he presses "Invite them" (`invitingYeses`), which stays on
-- until the last yes is out of the queue. A yes already under way (its
-- invite command up, `forceInvite`) is never held back.
local HELD_RANK = 98
local invitingYeses = false
local sortedHeld   -- whether the last sort held the yeses back

local function HoldingYeses()
	if not GK.InvitesOffered() then return false end   -- Forever: see Queue.Peek
	return GK.Config.Get("pipeline.yesInviteNext") == false and not invitingYeses
end

local function Rank(candidate)
	if candidate.forceInvite then return -1 end
	if candidate.source == "reply" and HoldingYeses() then return HELD_RANK end
	return PRIORITY[candidate.source] or 99
end

--- Orders the queue: inbound leads first, then strictly first in, first out.
---
--- FIFO, with no level or recency weighting. Earlier versions reordered by
--- level and by recency, and both were a misreading: wanting the SEARCH to
--- favour high levels is a statement about which /who to send, not about who
--- to invite once found. Applying it here reordered people the operator had
--- already been shown, so the queue no longer matched the order they arrived
--- in -- and a list that reorders itself under the cursor is worse than a
--- suboptimal one.
---
--- The scheduler still concentrates searching where the population is,
--- because it learns yield per group. That is the right place for it: a
--- preference about where to look does not belong in the order you act.
---
--- Source rank survives, and is not an exception to FIFO so much as a
--- different queue: someone who whispered back is answering, not waiting, and
--- making them queue behind a hundred cold hits is how a reply goes stale.
local function Sort()
	sortedHeld = HoldingYeses()
	table.sort(items, function(a, b)
		local ra, rb = Rank(a), Rank(b)
		if ra ~= rb then return ra < rb end
		return a.seq < b.seq
	end)
end

-- ---------------------------------------------------------------------------
-- Membership
-- ---------------------------------------------------------------------------

local function CopyReplyAt(into, from)
	if type(from.replyAt) == "number" then into.replyAt = from.replyAt end
end

--- Why this person may not be queued at all, or nil: on the watch list, or removed from the guild or left it.
--- Anyone already queued who is now refused goes.
local function KeptOut(candidate, key)
	-- THE WATCH LIST (2.5.19), before everything else: a person the guild lead
	-- removed for cause never enters the queue, whatever the source, so nothing
	-- here can whisper or invite them. He is told where they turned up. A near
	-- match ("maybe") is only a hint: queued as usual, with a mark on the row.
	local WL = GK.WatchList
	if WL then
		local how = WL.Match(candidate.name, candidate.realm, candidate.guid)
		if how == "exact" then
			if restoring then return "watch-listed" end   -- said once, when they first turned up
			WL.Notice(Queue.WATCH_CONTEXT[candidate.source] or "queue",
				candidate.name, candidate.realm, candidate.guid)
			if index[key] then Queue.Remove(key) end
			return "watch-listed"
		elseif how == "maybe" then
			candidate.watchMaybe = true
			if not restoring then WL.Notice(Queue.WATCH_CONTEXT[candidate.source] or "queue",
				candidate.name, candidate.realm, candidate.guid) end
		end
	end

	-- REMOVED OR LEFT (2026-12-04, Data/Departures.lua), quietly: no line in chat, no sound, no watch list.
	-- A cold source (a /who, a chat sighting, a name typed in) is simply not queued, and anyone already
	-- queued who is now blocked goes. Someone removed who answers or applies (welcome, reply, Guild
	-- Finder) is queued so the officer sees them, marked [KICKED], and the plan offers no whisper and no
	-- invite (Pipeline/Actions.lua Plan); clearing them (/gkeeper kicked clear) lifts it. Someone who
	-- left and answers or applies is let in: the cooldown governs who to approach, not who to answer.
	local departed = GK.Departures and GK.Departures.Blocks(candidate.name, nil, nil,
		(not restoring) and "admit" or "restore")
	if departed then
		-- an invite he typed for someone who left is his say-so; for someone removed, clearing them is
		if not BYPASS_ELIGIBILITY[candidate.source] and not (departed == "quit" and candidate.forceInvite) then
			if index[key] then Queue.Remove(key) end
			return departed == "kicked" and "kicked" or "left"
		end
	end
	return nil
end

--- The person is queued already: what this sighting adds to their row. Returns as Admit does.
local function Merge(existing, candidate, defer)
	-- A better source found someone already queued: promote rather than
	-- duplicate. Someone who whispered back should not stay behind a
	-- hundred cold hits just because /who saw them first.
	if Rank(candidate) < Rank(existing) or candidate.forceInvite then
		existing.source = candidate.source
		existing.inbound = (INBOUND[candidate.source] or candidate.inbound or candidate.forceInvite) and true or existing.inbound
		if candidate.forceInvite then
			sequence = sequence + 1
			existing.forceInvite = true
			existing.seq = -sequence
		end
		if candidate.reply then
			existing.reply = candidate.reply
			existing.hasFollowUp = nil
		end
		CopyReplyAt(existing, candidate)
		existing.heardSaying = candidate.heardSaying or existing.heardSaying
		existing.message = candidate.message or existing.message
		if not defer then Sort() end
		return existing, "already-queued", true
	end
	if candidate.reply and candidate.reply ~= existing.reply then
		existing.reply = candidate.reply
		existing.hasFollowUp = nil
	end
	CopyReplyAt(existing, candidate)
	return existing, "already-queued", false
end

--- The whole admission decision, in ONE place.
---
--- `defer` suppresses the re-sort so a batch can sort once at the end; it
--- changes nothing about who gets in. It returns whether a sort is owed, since
--- the promotion branch needs one even though it added nothing.
---
--- This used to be written twice -- here and inline in AddAll -- and the two
--- copies had already drifted apart on BOTH policy questions below. AddAll
--- neither promoted on a duplicate nor let inbound sources past eligibility, so
--- the comment three lines down calling that "the single most valuable event the
--- addon can observe" was true of one insert path and false of the other.
---
--- It was latent rather than live: AddAll is reached only from AbsorbScan, which
--- passes /who rows, and those are never inbound and rank last so there is
--- nothing to promote them over. That is the reason to merge the paths rather
--- than patch the copy -- nothing was broken, and nothing would have reported it
--- if the first inbound batch had ever arrived.
---
--- @return table|nil item
--- @return string|nil reason
--- @return boolean needsSort
local function Admit(candidate, defer)
	if not candidate then return nil, "no-candidate", false end

	local key = candidate.key
		or GK.Ledger.ResolveKey(candidate.guid, candidate.name, candidate.realm)
	if not key then return nil, "no-key", false end

	local why = KeptOut(candidate, key)
	if why then return nil, why, false end

	local existing = index[key]
	if existing then return Merge(existing, candidate, defer) end

	-- Direct inbound responses (`welcome`, `reply`, `guildfinder`) bypass
	-- eligibility, and this is not a loophole -- it is the point. Someone who
	-- whispered back is by definition already contacted, so the ledger says
	-- "not eligible"; refusing them here would silently drop every reply, which
	-- is the single most valuable event the addon can observe. Eligibility
	-- governs who to APPROACH, not who to answer. Public-channel `chat`
	-- sightings are cold approaches, so they still answer to the ledger.
	if not BYPASS_ELIGIBILITY[candidate.source] and not candidate.forceInvite
		and not GK.Ledger.IsEligible(key) then
		return nil, "not-eligible", false
	end

	sequence = sequence + 1
	candidate.key = key
	candidate.seq = candidate.forceInvite and -sequence or sequence
	-- When they first came in (2026-12-02): the saved queue's window counts from
	-- here, and a restored row keeps its own, so a reload every day cannot keep
	-- a week-old /who hit alive.
	if type(candidate.queuedAt) ~= "number" then candidate.queuedAt = time() end
	candidate.inbound = (INBOUND[candidate.source] or candidate.inbound or candidate.forceInvite) and true or nil

	items[#items + 1] = candidate
	index[key] = candidate
	if not defer then Sort() end
	-- A cold lead is claimed the moment it is queued (2026-12-06, Pipeline/Claims.lua): every other recruiter's copy
	-- drops them, so the claims cross while the row waits for a press, not after two whispers. Guild-finder applicants
	-- and names typed in by hand are held too (2026-12-09, Claims.HELD): several officers may have the same one, and
	-- the others' press then refuses them. A typed invite never is.
	if GK.Claims and GK.Claims.HELD[candidate.source] and not candidate.forceInvite then GK.Claims.Hold(candidate) end

	return candidate, nil, true
end

--- Adds a candidate.
---
--- @return table|nil item -- the queued entry, or nil when it was refused
--- @return string? reason -- present whenever nothing was NEWLY added
---
--- Note the contract carefully: on a duplicate this returns the EXISTING entry
--- together with "already-queued", so the item is truthy even though nothing
--- was added. Callers that only test the first return value will report
--- success for a duplicate -- Sources/Manual.lua did exactly that. **Check the
--- reason, not the truthiness.**
---
--- It is shaped this way because the duplicate path is useful: a better source
--- finding someone already queued promotes them rather than being discarded.
function Queue.Add(candidate)
	local item, reason = Admit(candidate, false)
	return item, reason
end

--- Adds many at once, sorting only after the last. Sorting per insertion
--- would be O(n^2 log n) across a full /who result set.
function Queue.AddAll(candidates)
	local added, dirty = 0, false
	for i = 1, #candidates do
		local item, reason, changed = Admit(candidates[i], true)
		if item and not reason then added = added + 1 end
		if changed then dirty = true end
	end
	if dirty then Sort() end
	return added
end

--- Takes someone out of the queue.
---
--- Every caller removes a candidate because they were dealt with -- pressed,
--- invited, skipped, refused, joined, dropped by the level bands -- so a reply
--- lead saved on their ledger entry closes here too (2.4.12). Without that the
--- next login would put a resolved lead back. `Clear` does NOT close anything:
--- it empties the working set at load, which is not an answer to anybody.
---
--- `keepReply` (2.5.10) leaves the saved reply open: a yes skipped because
--- they are offline is put aside for this session, not answered, and comes
--- back after a reload like any waiting reply.
function Queue.Remove(key, keepReply)
	if not index[key] then return false end
	if preferredKey == key then preferredKey = nil end
	if not keepReply then GK.Ledger.CloseReply(key) end
	index[key] = nil
	for i = 1, #items do
		if items[i].key == key then
			table.remove(items, i)
			return true
		end
	end
	return false
end

--- Takes out every row `test(item)` says yes to. From the back: a removal closes the gap, and a walk from the front
--- then passed over the row behind each one it took out.
local function RemoveWhere(test)
	for i = #items, 1, -1 do
		local item = items[i]
		if item and test(item) then Queue.Remove(item.key) end
	end
end

function Queue.Clear()
	items, index = {}, {}
	preferredKey = nil
	invitingYeses = false
end

-- ---------------------------------------------------------------------------
-- Reading
-- ---------------------------------------------------------------------------

--- The candidate the next press would act on, without consuming them.
---
--- Re-sorts first when the held-yes rule has changed since the last sort --
--- the setting flipped (on the queue window, the options panel or by slash
--- command), or "Invite them" finished -- so the order is never one the
--- current setting would not make.
function Queue.Peek()
	Queue.InvitingYeses()
	if sortedHeld ~= HoldingYeses() then Sort() end
	-- A row he clicked comes first (2.8.1), while it is one the button can act
	-- on: what the row's Msg button did, whisper one chosen row out of order.
	local chosen = preferredKey and index[preferredKey]
	if chosen and not chosen.invite and not chosen.saidNo and chosen.source ~= "reply" then return chosen end
	-- An invited row (2.7.0, Pipeline/InviteFlow.lua) waits for its answer,
	-- or shows the answer it got, until he deals with it: never pressed again.
	if not GK.InvitesOffered() then
		-- Forever (2.5.11): the only thing a press could do for a yes is
		-- invite, and Forever offers no invite. A yes stays in the queue
		-- window's Accepted list, to answer or skip, and the button goes on
		-- with the rest.
		for i = 1, #items do
			if items[i].source ~= "reply" and not items[i].invite and not items[i].saidNo then return items[i] end
		end
		return nil
	end
	for i = 1, #items do
		-- Nor one marked No (2.8.2).
		if not items[i].invite and not items[i].saidNo then return items[i] end
	end
	return nil
end

--- How many people in the queue have said yes and are waiting for an invite.
function Queue.YesCount()
	local count = 0
	for i = 1, #items do
		if items[i].source == "reply" and not items[i].invite and not items[i].saidNo then count = count + 1 end
	end
	return count
end

--- True while the yeses wait behind the rest of the queue (the setting off,
--- and "Invite them" not pressed).
function Queue.HoldingYeses()
	return HoldingYeses()
end

--- "Invite them" (true) puts the yeses at the front, in the order they said
--- yes, until the last is out of the queue; false puts them back behind it.
--- Every invite is still one press of the big button.
function Queue.InviteYeses(on)
	invitingYeses = on and GK.InvitesOffered() and Queue.YesCount() > 0 or false
	Sort()
	return invitingYeses
end

--- True while "Invite yeses" is on. It ends by itself with the last yes out
--- of the queue, whoever asks first.
function Queue.InvitingYeses()
	if invitingYeses and Queue.YesCount() == 0 then invitingYeses = false end
	return invitingYeses
end

--- Puts a queued row next under the big button (2.8.1), until it is acted on,
--- skipped, or another row is chosen. The guild lead took the row's Msg button
--- away ("i dont need this row of buttons"); a click on the row does this.
function Queue.Prefer(key)
	if not key or not index[key] then return false end
	preferredKey = key
	return true
end

-- reach-audit: queried by unit tests.
function Queue.Preferred()
	return preferredKey
end

function Queue.Count()
	return #items
end

function Queue.All()
	return items
end

function Queue.Contains(key)
	return index[key] ~= nil
end

--- The queued candidate under this key, or nil.
function Queue.Get(key)
	return index[key]
end

--- How many inbound leads are waiting. The UI uses this for the distinct
--- chrome of §5.0 and the ticker's interrupt state.
function Queue.InboundCount()
	local count = 0
	for i = 1, #items do
		if items[i].inbound then count = count + 1 end
	end
	return count
end

-- ---------------------------------------------------------------------------
-- Interruption
-- ---------------------------------------------------------------------------

--- Places an inbound lead at the head of the queue.
---
--- §5.0: when actively recruiting this interrupts, so the very next press
--- handles someone who just asked. It does NOT alert -- there is a press
--- coming to attach to, and a dialog mid-grind is worse than useless.
function Queue.Interrupt(candidate)
	local queued = Queue.Add(candidate)
	if not queued then return nil end
	queued.inbound = true
	queued.source = candidate.source
	if candidate.forceInvite then
		queued.forceInvite = true
	end
	Sort()
	return queued
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- The saved queue (2026-12-02)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-12-02: "Persist the working queue across /reload &
-- logins (scoped by guild/character so characters/guilds don't mix, with an
-- optional toggle and optional TTL so e.g. /reload restores everything
-- immediately without keeping week-old offline hits unless you want them kept
-- indefinitely)."
--
-- Until 2026-12-02 the queue was deliberately a working set for one sitting, and
-- only waiting replies came back (Tracking/Observer.lua, RestoreReplies). The
-- freshness argument still holds, which is why it is a window rather than
-- "forever": `pipeline.persistQueueHours` (24 by default; 0 keeps a row until
-- it is acted on or skipped), counted from when the row FIRST came in, not
-- from the last reload.
--
-- WHERE. `db.savedQueues[guildKey][characterKey]`, apart from the ledger's
-- guild buckets: a bucket is the guild's shared record (setup strings and the
-- officers' sync carry it), and a queue is one character's working set. Both
-- keys are needed: an alt in the same guild has its own queue, and the same
-- character in another guild (after a /gquit) another again.
--
-- WHEN. Written at PLAYER_LOGOUT, which fires before the client writes the
-- saved variables on a /reload, a logout and a quit. Put back at the first
-- roster of the session (Observer's OnRosterUpdate, just before the replies),
-- the first moment the guild is known AND the roster can rule out anyone who
-- joined meanwhile. A logout before that moment leaves the saved queue as it
-- was: the empty queue of a session that never got its roster is not his
-- queue.
--
-- WHAT. Rows he has not dealt with, from /who, chat, the Guild Finder and his
-- own adds (`manual`, the /gk invite rows included). Not `reply` rows: the
-- ledger already keeps those, and RestoreReplies puts them back -- two copies
-- would race. Not `welcome` rows: they are members by then. Not a row with an
-- invite mark: the invite went out, and its answer belongs to that session.

--- The sources whose rows are saved.
Queue.SAVED_SOURCES = { who = true, chat = true, guildfinder = true, manual = true }

-- Fields never saved: worked out again on the way back in, or the session's own.
-- `order` is the save's own: the row's place in the queue when it was saved.
local UNSAVED = { seq = true, inbound = true, watchMaybe = true, invite = true,
	reply = true, hasFollowUp = true, order = true }

-- The fields the queue reads with a type in mind. A saved field of another type
-- (a hand edit) is dropped rather than restored: `level = "abc"` would break
-- every queue refresh (UI/QueueFrame.lua compares it with 0). A flag is only
-- ever `true`. Anything not named here is kept only as a string.
local FIELD_TYPES = {
	level = "number", itemLevel = "number", queuedAt = "number",
	forceInvite = "flag", saidNo = "flag", flyerSent = "flag", answered = "flag", online = "flag",
}

--- The most rows saved for one character in one guild, the front of the queue
--- first: about 400 KB at the worst, and more than a sitting ever works through.
Queue.SAVE_CAP = 1000

--- What the save and the restore did, for /gk diag.
Queue.saved = { restored = 0, expired = 0, watch = 0, contacted = 0, replied = 0, member = 0, damaged = 0,
	tried = false, rows = 0, bytes = 0, ms = 0, at = 0 }

local restoreTried = false
local restoredGuild, restoredChar   -- where this session's queue came from, and so where it goes back

--- This character's key: "Name-Realm" (a Forever two-part name keeps its space), or nil.
function Queue.CharacterKey()
	local name = GK.API.UnitName("player")
	if type(name) ~= "string" or name == "" then return nil end
	local realm = GK.API.GetNormalizedRealmName()
	if type(realm) ~= "string" or realm == "" then return nil end
	return name .. "-" .. realm
end

--- The saved-queue table for this guild and character, or nil (and the two keys).
local function Slot(create)
	local db = GK.db
	if type(db) ~= "table" then return nil end
	local guildKey, charKey = GK.Ledger.GuildKey(), Queue.CharacterKey()
	if not (guildKey and charKey) then return nil end
	if type(db.savedQueues) ~= "table" then
		if not create then return nil, guildKey, charKey end
		db.savedQueues = {}
	end
	local guild = db.savedQueues[guildKey]
	if type(guild) ~= "table" then
		if not create then return nil, guildKey, charKey end
		guild = {}
		db.savedQueues[guildKey] = guild
	end
	return guild, guildKey, charKey
end

local function Forget(guild, guildKey, charKey)
	if not guild then return end
	guild[charKey] = nil
	if next(guild) == nil and type(GK.db.savedQueues) == "table" then GK.db.savedQueues[guildKey] = nil end
end

local function Window()
	local hours = tonumber(GK.Config.Get("pipeline.persistQueueHours")) or 24
	return hours > 0 and hours * 3600 or nil
end

--- About how many bytes a row takes in the saved file, for /gk diag.
local function Bytes(row)
	local n = 4
	for k, v in pairs(row) do n = n + #tostring(k) + #tostring(v) + 8 end
	return n
end

--- Writes this character's queue for this guild, or forgets it when the setting is off.
--- @return number|nil rows saved (nil: nothing was written)
function Queue.Save(now)
	if not restoreTried then return nil end   -- this session never had the queue it would overwrite
	local started = GK.ClockMs()
	local guild, guildKey, charKey = Slot(false)
	if not charKey then return nil end
	-- Another guild than the one the queue came back in (a /gquit and a new
	-- guild this session): these rows were found for the first, and are not
	-- written into the second's save. Both saves are left as they were.
	if guildKey ~= restoredGuild or charKey ~= restoredChar then return nil end
	if GK.Config.Get("pipeline.persistQueue") ~= false then guild = Slot(true) end
	if GK.Config.Get("pipeline.persistQueue") == false then
		Forget(guild, guildKey, charKey)
		return nil
	end
	now = now or time()
	local window = Window()
	local rows, bytes = {}, 0
	for i = 1, #items do
		local item = items[i]
		if #rows >= Queue.SAVE_CAP then break end
		if Queue.SAVED_SOURCES[item.source] and not item.invite
			and not (window and now - (item.queuedAt or now) > window) then
			local row = {}
			for k, v in pairs(item) do
				local t = type(v)
				if not UNSAVED[k] and type(k) == "string" and (t == "string" or t == "number" or t == "boolean") then
					row[k] = v
				end
			end
			row.order = #rows + 1
			rows[#rows + 1] = row
			bytes = bytes + Bytes(row)
		end
	end
	if #rows == 0 then
		Forget(guild, guildKey, charKey)
	else
		guild[charKey] = { savedAt = now, rows = rows,
			preferred = preferredKey and index[preferredKey] and Queue.SAVED_SOURCES[index[preferredKey].source]
				and preferredKey or nil }
	end
	local s = Queue.saved
	s.rows, s.bytes, s.at, s.ms = #rows, bytes, now, GK.ClockMs() - started
	if GK.Diagnostics then GK.Diagnostics.Note("queue save", s.ms) end
	return #rows
end

--- Whether this person is on the roster read this session, by key or by name.
local function OnRoster(row)
	local member = GK.Observer and GK.Observer.IsGuildMember
	if not member then return false end
	if member(row.key) then return true end
	local nameKey = GK.Ledger.PlayerKey(nil, row.name, row.realm)
	if nameKey and member(nameKey) then return true end
	local bareKey = GK.Ledger.PlayerKey(nil, row.name, nil)
	return bareKey ~= nil and member(bareKey) == true
end

--- Why a saved row does not come back, or nil when it does.
local function Refused(row, now, window)
	if type(row) ~= "table" or type(row.key) ~= "string" or row.key == ""
		or type(row.name) ~= "string" or row.name == "" or not Queue.SAVED_SOURCES[row.source]
		or type(row.queuedAt) ~= "number" or row.queuedAt ~= row.queuedAt
		or row.queuedAt == math.huge or row.queuedAt == -math.huge
		or (row.realm ~= nil and type(row.realm) ~= "string") then
		return "damaged"
	end
	-- A time ahead of now (a hand edit, a clock put back) would never expire: read as now.
	if row.queuedAt > now then row.queuedAt = now end
	if window and now - row.queuedAt > window then return "expired" end
	if GK.WatchList and GK.WatchList.Match(row.name, row.realm, row.guid) == "exact" then return "watch" end
	if OnRoster(row) then return "member" end
	-- removed or left since it was saved (2026-12-04): a cold row stays out, counted with the contacted
	local departed = not BYPASS_ELIGIBILITY[row.source] and GK.Departures
		and GK.Departures.Blocks(row.name, now, nil, "restore") or nil
	if departed and not (departed == "quit" and row.forceInvite) then return "contacted" end
	local entry = GK.Ledger.Get(row.key)
	if entry and GK.Ledger.Settled(entry) then
		return "contacted"   -- dealt with since
	end
	-- A waiting reply is the ledger's to put back (RestoreReplies), never this copy's.
	if entry and entry.replyState == "open" then return "replied" end
	-- A reply he has answered is not reopened by a cold row; an invite he asked
	-- for himself (/gk invite) still stands.
	if entry and entry.replyState == "closed" and not row.forceInvite then return "contacted" end
	if not BYPASS_ELIGIBILITY[row.source] and not row.forceInvite and not GK.Ledger.IsEligible(row.key, now) then
		return "contacted"
	end
	return nil
end

--- Puts this character's saved queue back, once per session. Every row is read
--- again under today's rules: the window, the watch list, the roster, the ledger.
--- @return number restored
function Queue.Restore(now)
	if restoreTried then return 0 end
	local guild, guildKey, charKey = Slot(false)
	if not charKey then return 0 end    -- no guild or no name yet: asked again at the next roster
	restoreTried = true
	restoredGuild, restoredChar = guildKey, charKey
	local s = Queue.saved
	s.tried = true
	local saved = guild and guild[charKey]
	if saved == nil then return 0 end
	if GK.Config.Get("pipeline.persistQueue") == false then
		Forget(guild, guildKey, charKey)
		return 0
	end
	if type(saved) ~= "table" or type(saved.rows) ~= "table" then
		s.damaged = s.damaged + 1
		Forget(guild, guildKey, charKey)
		return 0
	end
	now = now or time()
	local window = Window()
	local list = {}
	for _, row in pairs(saved.rows) do
		local judged, why = pcall(Refused, row, now, window)
		if not judged then
			GK.Debug("saved queue: a row could not be read: %s", tostring(why))
			why = "damaged"
		end
		if why then
			s[why] = s[why] + 1
		else
			list[#list + 1] = row
		end
	end
	-- The order they were in when saved (a /who batch shares one second, so
	-- arrival time alone would put it back alphabetically). A save without
	-- `order` falls back to invites asked for first, then arrival time.
	local function Order(row) return type(row.order) == "number" and row.order == row.order and row.order or math.huge end
	table.sort(list, function(a, b)
		local oa, ob = Order(a), Order(b)
		if oa ~= ob then return oa < ob end
		if (a.forceInvite == true) ~= (b.forceInvite == true) then return a.forceInvite == true end
		if a.queuedAt ~= b.queuedAt then return a.queuedAt < b.queuedAt end
		return a.key < b.key
	end)
	local restored = 0
	restoring = true
	-- Guarded: whatever one row holds, the rest of the login (the replies after
	-- this) goes on, and `restoring` is never left on.
	-- Invites he asked for take a more negative seq the later they are admitted
	-- (Admit), and so sort first: they go in last-to-first, so they come out in
	-- the order they were saved in. Every other row goes in first-to-last.
	local forced, rest = {}, {}
	for i = 1, #list do
		if list[i].forceInvite == true then forced[#forced + 1] = list[i] else rest[#rest + 1] = list[i] end
	end
	local ordered = {}
	for i = #forced, 1, -1 do ordered[#ordered + 1] = forced[i] end
	for i = 1, #rest do ordered[#ordered + 1] = rest[i] end
	-- Each row guarded on its own: whatever one row holds, the rows after it
	-- still come back, and `restoring` is never left on.
	for i = 1, #ordered do
		local ok, err = pcall(function()
			local candidate = {}
			for k, v in pairs(ordered[i]) do
				local want = FIELD_TYPES[k]
				local keep = type(k) == "string" and not UNSAVED[k] and (
					(want == "flag" and v == true)
					or (want ~= nil and want ~= "flag" and type(v) == want and v == v)
					or (want == nil and type(v) == "string"))
				if keep then candidate[k] = v end
			end
			local item, reason = Admit(candidate, true)
			if item and not reason then
				restored = restored + 1
			elseif reason == "watch-listed" then
				s.watch = s.watch + 1
			elseif reason == "not-eligible" or reason == "kicked" or reason == "left" then
				s.contacted = s.contacted + 1
			end
		end)
		if not ok then
			s.damaged = s.damaged + 1
			GK.Debug("saved queue: a row was not put back: %s", tostring(err))
		end
	end
	restoring = false
	Sort()
	if type(saved.preferred) == "string" and index[saved.preferred] then preferredKey = saved.preferred end
	s.restored = s.restored + restored
	if restored == 1 then
		GK.Print(L["QUEUE_RESTORED_ONE"])
	elseif restored > 1 then
		GK.Print(L["QUEUE_RESTORED"], restored)
	end
	return restored
end

--- The queue starts empty at load; what comes back after a /reload or a login
--- comes back at the first roster: the saved queue (Queue.Restore, 2026-12-02) and
--- the waiting replies (Tracking/Observer.lua, RestoreReplies; 2.4.12).
function Queue:OnInit()
	Queue.Clear()
	-- A person newly put on the watch list (Data/WatchList.lua shares the listing on the bus) is out of the
	-- queue at once: whoever was waiting here is not whispered.
	GK.Bus.Subscribe("listing", function()
		RemoveWhere(function(item) return GK.WatchList.Match(item.name, item.realm, item.guid) == "exact" end)
	end)
	-- Someone just removed from the guild, or who just left it (2026-12-04, Data/Departures.lua), comes out of
	-- the queue as a cold row would not have gone in; a row that answered or applied stays, marked.
	GK.Bus.Subscribe("departures", function()
		RemoveWhere(function(item)
			return not BYPASS_ELIGIBILITY[item.source] and not item.forceInvite
				and GK.Departures.Blocks(item.name) ~= nil
		end)
	end)
end

local logoutHandler

function Queue:OnEnable()
	logoutHandler = logoutHandler or function() Queue.Save() end
	GK.On("PLAYER_LOGOUT", logoutHandler)
end

--- The module's stop (the boundary rule: every start has one). Nothing in the
--- core switches recruiting off mid-session today; if something ever does, the
--- queue as it is then is saved, and the logout handler goes.
function Queue:OnDisable()
	Queue.Save()
	if logoutHandler then GK.Off("PLAYER_LOGOUT", logoutHandler) end
end
