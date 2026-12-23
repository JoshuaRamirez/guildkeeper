select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Pipeline/InviteFlow.lua" -- stamp
-- InviteFlow.lua
-- Layer: Pipeline. Inviting the queue one person at a time (2.7.0).
--
-- The guild lead, 2026-11-21: "when there are multiple I have to wait until
-- the guy I've copied pasted into the console joins, then i go to the next
-- one. I want to send them one at a time. Can it detect when I've invited it
-- via the console and highlight the next one? also if they join can it
-- detect that and remove them from the queue?"
--
-- WHAT COUNTS AS "INVITED". On Forever he sends every invite himself, by
-- pasting `/ginvite Name` into Blizzard's chat box (Guides/AddonDevelopment.md
-- §1i). The game's own "You have invited %s to join your guild." line never
-- reached GuildKeeper there: his saved ledger has 362 joins and no invite with
-- a time, and ChatRecorder, which keeps every system line, has fourteen
-- "%s has joined the guild." lines and not one "You have invited". So the
-- invite is seen where it is made: Tracking/Observer.lua hooks
-- C_GuildInfo.Invite with hooksecurefunc, which runs after the game's own call,
-- untainted, and gives the name he typed. The system line is still read, for a
-- client that sends it.
--
-- A ROW STAYS UNTIL THERE IS AN ANSWER. An invited person keeps their row,
-- marked "invited, waiting", until one of:
--   joined     -- "%s has joined the guild." or the roster: the row goes
--   declined   -- "%s declines your guild invitation."   (row stays, marked)
--   guilded    -- "%s is already in a guild."            (row stays, marked)
--   offline    -- "\"%s\" not found."                    (row stays, marked)
--   refusing   -- "%s is declining all guild invitations." (row stays, marked)
--   noanswer   -- nothing within the wait (a setting)    (row stays, marked)
-- A marked row is never what the big button acts on (Queue.Peek skips it),
-- and Inv is offered on every mark, "waiting" too since 3.1.0 (InviteFlow.Rearm),
-- so a second try is one press. Skip takes a marked row away.
--
-- THE MARK LIVES ON THE CANDIDATE (`candidate.invite`), so it leaves the
-- queue with them and a reload starts clean, as the queue always has.

local _, GK = ...

local InviteFlow = GK.NewModule("InviteFlow", "recruiting")

InviteFlow.WAITING  = "waiting"
InviteFlow.JOINED   = "joined"
InviteFlow.DECLINED = "declined"
InviteFlow.GUILDED  = "guilded"
InviteFlow.OFFLINE  = "offline"
InviteFlow.REFUSING = "refusing"
InviteFlow.NOANSWER = "noanswer"

InviteFlow.WAIT_MIN, InviteFlow.WAIT_MAX, InviteFlow.WAIT_DEFAULT = 15, 600, 120

local waitingKey = nil   -- the one invite out now, if any
local waitSeq = 0        -- bumps on every change, so a stale timer does nothing

--- Whether the next /ginvite waits for this one to be answered (the default),
--- or comes up as soon as this one is sent. A switch on the invite bar and in
--- the options panel: his rule, a mode gets a visible control.
function InviteFlow.WaitsForJoin()
	return GK.Config.Get("pipeline.inviteWaitJoin") ~= false
end

--- Seconds to wait for an answer before the row reads "no answer" and the
--- next invite comes up.
function InviteFlow.WaitSeconds()
	local v = tonumber(GK.Config.Get("pipeline.inviteWaitSeconds"))
	if not v then return InviteFlow.WAIT_DEFAULT end
	v = math.floor(v)
	if v < InviteFlow.WAIT_MIN then return InviteFlow.WAIT_MIN end
	if v > InviteFlow.WAIT_MAX then return InviteFlow.WAIT_MAX end
	return v
end

--- The candidate's mark, or nil: { state = ..., at = time }.
function InviteFlow.Mark(candidate)
	return type(candidate) == "table" and candidate.invite or nil
end

--- The key of the invite out now, or nil.
function InviteFlow.WaitingKey()
	return waitingKey
end

--- The row for `key`: a queued row, or (2.7.1) a [QUESTION] row, through the
--- queue window's own lookup when it is loaded.
local function Queued(key)
	for _, item in ipairs(GK.Queue.All()) do
		if item.key == key then return item end
	end
	local find = GK.Observer and GK.Observer.findCandidate
	local row = find and find(key) or nil
	if row and row.key == key and row.isQuestion then return row end
	return nil
end

--- How long the invite out now has been waiting, in whole seconds, or nil.
function InviteFlow.WaitingFor(now)
	if not waitingKey then return nil end
	local c = Queued(waitingKey)
	local mark = c and c.invite
	if not mark then return nil end
	return math.max(0, math.floor((now or time()) - (mark.at or 0)))
end

--- An invite to this queued candidate has gone out. Marks the row waiting
--- and starts the wait. A second report of the same invite (the hook, then
--- the system line) changes nothing.
--- @return boolean whether this was news
function InviteFlow.Sent(candidate, now)
	if type(candidate) ~= "table" or not candidate.key then return false end
	local mark = candidate.invite
	if mark and mark.state == InviteFlow.WAITING and not mark.rearm then return false end
	now = now or time()
	local attempts = ((mark and mark.attempts) or (mark and 1) or 0) + 1
	if mark and mark.rearm then InviteFlow.counts.resent = InviteFlow.counts.resent + 1 end
	local out = { state = InviteFlow.WAITING, at = now, attempts = attempts }
	candidate.invite = out
	waitingKey = candidate.key
	waitSeq = waitSeq + 1
	local seq, key = waitSeq, candidate.key
	GK.After(InviteFlow.WaitSeconds(), function()
		-- The row's own wait: it ends although another invite has gone out since ("Next now", or the switch off), or
		-- that row would count for ever. An answer, or an invite sent again, has put another mark in its place.
		local item = Queued(key)
		if item and item.invite == out then
			InviteFlow.Settle(item, InviteFlow.NOANSWER)
		elseif waitSeq == seq and waitingKey == key then
			InviteFlow.Drop(key)
		else
			return
		end
		GK.Controller.Notify()
	end)
	if InviteFlow.onSent then InviteFlow.onSent(key) end
	return true
end

--- The answer to an invite. `joined` clears the mark (the caller takes the
--- row away); every other answer marks the row with it.
--- @return boolean whether it was the invite out now
function InviteFlow.Settle(candidate, state, now)
	if type(candidate) ~= "table" or not candidate.key then return false end
	if state == InviteFlow.JOINED then
		candidate.invite = nil
	else
		local old = candidate.invite
		candidate.invite = { state = state, at = now or time(), attempts = old and old.attempts or nil }
	end
	local wasWaiting = (waitingKey == candidate.key)
	if wasWaiting then
		waitingKey = nil
		waitSeq = waitSeq + 1
	end
	if InviteFlow.onSettled then InviteFlow.onSettled(candidate.key, state, wasWaiting) end
	return wasWaiting
end

--- He pressed Inv again on a row an invite already went to (3.1.0). The guild lead, 2026-11-30: "i want the invite
--- button to stay available in case i need to invite them again for whatever reason like it didn't go through".
--- The next report of an invite to this row is then a new invite, not the same one heard twice: the wait starts
--- over and `attempts` counts it. Without a press, the hook and then the system line for one invite still count once.
--- @return boolean whether the row had an invite mark to re-arm
function InviteFlow.Rearm(candidate)
	local mark = type(candidate) == "table" and candidate.invite or nil
	if not mark then return false end
	mark.rearm = true
	InviteFlow.counts.rearmed = InviteFlow.counts.rearmed + 1
	return true
end

--- What the diagnostics count (3.1.0): re-invite presses (`rearmed`) and re-invites seen going out (`resent`).
InviteFlow.counts = { rearmed = 0, resent = 0 }

--- Forgets the invite out now without an answer (its row was skipped).
function InviteFlow.Drop(key)
	if key and waitingKey == key then
		waitingKey = nil
		waitSeq = waitSeq + 1
		return true
	end
	return false
end

-- reach-audit: queried by unit tests.
function InviteFlow.Reset()
	waitingKey = nil
	waitSeq = waitSeq + 1
end
