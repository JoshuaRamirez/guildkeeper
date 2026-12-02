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

	-- THE WATCH LIST (2.5.19), before everything else: a person the guild lead
	-- removed for cause never enters the queue, whatever the source, so nothing
	-- here can whisper or invite them. He is told where they turned up. A near
	-- match ("maybe") is only a hint: queued as usual, with a mark on the row.
	local WL = GK.WatchList
	if WL then
		local how = WL.Match(candidate.name, candidate.realm, candidate.guid)
		if how == "exact" then
			WL.Notice(Queue.WATCH_CONTEXT[candidate.source] or "queue",
				candidate.name, candidate.realm, candidate.guid)
			if index[key] then Queue.Remove(key) end
			return nil, "watch-listed", false
		elseif how == "maybe" then
			candidate.watchMaybe = true
			WL.Notice(Queue.WATCH_CONTEXT[candidate.source] or "queue",
				candidate.name, candidate.realm, candidate.guid)
		end
	end

	local existing = index[key]
	if existing then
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
			existing.heardSaying = candidate.heardSaying or existing.heardSaying
			existing.message = candidate.message or existing.message
			if not defer then Sort() end
			return existing, "already-queued", true
		end
		if candidate.reply and candidate.reply ~= existing.reply then
			existing.reply = candidate.reply
			existing.hasFollowUp = nil
		end
		return existing, "already-queued", false
	end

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
	candidate.inbound = (INBOUND[candidate.source] or candidate.inbound or candidate.forceInvite) and true or nil

	items[#items + 1] = candidate
	index[key] = candidate
	if not defer then Sort() end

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

--- Deliberately NOT persisted. A queue is a working set for one sitting:
--- candidates go offline, join other guilds, and stop being fresh. Restoring
--- yesterday's queue would spend today's clicks on stale names, which is the
--- opposite of the freshness the whole design is chasing.
---
--- The one exception is not kept here: a REPLY still waiting for an answer is
--- not stale, and it is saved on its ledger entry and put back after the
--- roster arrives (Tracking/Observer.lua, RestoreReplies; 2.4.12).
function Queue:OnInit()
	Queue.Clear()
	-- A person newly put on the watch list (Data/WatchList.lua shares the listing on the bus) is out of the
	-- queue at once: whoever was waiting here is not whispered.
	GK.Bus.Subscribe("listing", function()
		for _, item in ipairs(Queue.All()) do
			if GK.WatchList.Match(item.name, item.realm, item.guid) == "exact" then
				Queue.Remove(item.key)
			end
		end
	end)
end
