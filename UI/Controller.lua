select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/Controller.lua" -- stamp
-- Controller.lua
-- Layer: UI logic. What one press does, and what the button should say.
--
-- Separated from the frames deliberately. Everything here is testable without
-- a running client, and it is where the actual decisions live -- the frames
-- below it only draw what this reports. That split is also why the button can
-- honestly announce its next action: Describe() and Press() consult the same
-- state, so what the label promises is what the press performs.
--
-- Three paths over one queue (§7.1), all of them landing here:
--
--   FAST        one button that does the next right thing
--   CONTROLLED  separate Scan and Act, so the player chooses the balance
--   PRECISE     per-row actions in the list
--
-- EVERY entry point below must be reached from a hardware event. Nothing here
-- may be called from a timer, and nothing here defers.

local _, GK = ...
local L = GK.L

local Controller = GK.NewModule("Controller", "recruiting")

local SCAN, ACT, BLOCKED = "scan", "act", "blocked"
Controller.SCAN, Controller.ACT, Controller.BLOCKED = SCAN, ACT, BLOCKED

-- "Actively recruiting" means a press happened recently enough that an
-- interrupt has something to attach to. Judged by presses rather than by
-- whether a window is open, because that is the actual question §5.0 asks.
local ACTIVE_WINDOW = 120
local lastPressAt = -math.huge

--- Records that the player just did something, so an inbound lead knows
--- whether to interrupt or to alert.
function Controller.NoteActivity()
	lastPressAt = GK.API.GetTime()
end

function Controller.IsActive()
	return (GK.API.GetTime() - lastPressAt) < ACTIVE_WINDOW
end

-- Live totals for §7.2. Session-scoped: the player wants to know how tonight
-- is going, and a lifetime figure answers a different question.
local totals = { scans = 0, whispers = 0, invites = 0, welcomes = 0, found = 0, failures = 0 }

function Controller.Totals()
	return totals
end

--- Records greetings that went out.
---
--- Called from the batcher as well as from a press, because greeting is
--- automatic now and the press-driven path is the fallback. Counting only there
--- meant the number recorded the exception rather than the rule.
function Controller.CountWelcomes(n)
	totals.welcomes = (totals.welcomes or 0) + (n or 1)
	Controller.Notify()
end

-- Surfaces subscribe; they do not chain.
--
-- This was a single `onChanged` callback that each surface was expected to
-- capture and re-invoke. That works only while the load order holds, and it
-- silently loses a surface the moment two of them assign instead of chain --
-- which is exactly what happened: the main window assigned, the ticker chained,
-- and any reordering would have dropped one of them with no error anywhere.
-- (That window is gone; the bug it demonstrated is why this is a list, and the
-- three editor pages each subscribe through it now.)
--
-- A list has no ordering requirement and no way to forget a predecessor. Since
-- 2.10.0 the list is the suite's bus (Core/Bus.lua, topic "changed"): Subscribe and
-- Notify below are the old names for it, kept so a caller that has not moved works.

--- Registers a surface to be redrawn on every state change (the bus's "changed" topic).
function Controller.Subscribe(fn)
	return GK.Bus.Subscribe("changed", fn)
end

--- Tells every surface to redraw.
---
--- Every state change goes through here: an action, a scan completing, or the
--- pulse ticking a cooldown down. Each listener is pcall-wrapped so one
--- surface erroring cannot stop the others from updating -- a frozen ticker
--- must not be able to freeze the window too. The bus says a raising surface
--- once, not on every redraw.
function Controller.Notify()
	GK.Bus.Publish("changed")

	-- Retained so an external consumer can still hook a single callback.
	if Controller.onChanged then Controller.onChanged() end
end

--- Exposed for tests.
function Controller.ListenerCount()
	return GK.Bus.Count("changed")
end

--- Whether the addon is waiting on something that will clear by itself.
---
--- This is the only state that changes with no event to announce it, which is
--- why it needs a pulse at all. Everything else in the addon is event-driven.
function Controller.IsWaiting()
	return GK.Who.CooldownRemaining() > 0 or GK.Who.IsBusy()
end

-- ---------------------------------------------------------------------------
-- What happens next
-- ---------------------------------------------------------------------------

--- Describes the next press WITHOUT performing it.
---
--- §7.2 requires the button to announce its action before it is pressed, and
--- that matters most here because whisper and invite fire together and cannot
--- be undone.
---
--- @return table { kind, label, candidate, group, reason }
function Controller.Describe()
	local blocked = GK.Permissions.Explain()
	if GK.Permissions.State() == GK.Permissions.NO_GUILD then
		return { kind = BLOCKED, label = L["BTN_BLOCKED"], reason = blocked }
	end

	-- A realm with the who list switched off cannot be searched at all, and
	-- saying so beats a button that looks ready and finds nobody forever.
	if GK.IsWhoDisabled() and GK.Queue.Count() == 0 then
		return { kind = BLOCKED, label = L["BTN_BLOCKED"], reason = L["WHO_DISABLED"] }
	end

	local cooldown = GK.Who.CooldownRemaining()

	local candidate = GK.Queue.Peek()
	if candidate then
		-- The whisper gate (2.5.7, Pipeline/Actions.lua): a press that would
		-- whisper waits until the last whisper is confirmed sent. Shown, not
		-- swallowed: "Sending..." and greyed, and back by itself when the
		-- gate opens (it notifies).
		if GK.Actions.WhisperBusy() and GK.Actions.WouldWhisper(candidate) then
			return {
				kind = ACT,
				label = L["BTN_WHISPER_WAIT"],
				candidate = candidate,
				inbound = candidate.inbound,
				gated = true,
				ready = false,
			}
		end

		if candidate.source == "welcome" then
			return {
				kind = ACT,
				label = format(L["BTN_WELCOME"], candidate.name),
				candidate = candidate,
				inbound = true,
				ready = true,
			}
		end

		local preview = GK.Actions.Preview(candidate)
		local label
		if preview.willLookup then
			-- The press checks the level first. Waiting on /who like a scan,
			-- because it is one.
			local waiting = cooldown > 0 or GK.Who.IsBusy()
			return {
				kind = ACT,
				label = format(L["BTN_CHECK_LEVEL"], candidate.name),
				candidate = candidate,
				preview = preview,
				inbound = candidate.inbound,
				cooldown = cooldown > 0 and cooldown or nil,
				ready = not waiting,
			}
		elseif preview.willSkip then
			-- §1p, the case that branch was missing. A candidate the plan has
			-- ruled out still sits at the head of the queue -- the press clears
			-- them rather than acting -- and the label used to fall through to
			-- "Whisper", promising a message that could not be sent. Rare until
			-- membership became a skip reason, and then reachable any time a
			-- guildmate said "lf guild" in a channel the addon watches.
			label = format(L["BTN_PASS"], candidate.name)
		elseif preview.willWhisper and preview.willInvite then
			label = format(L["BTN_WHISPER_INVITE"], candidate.name)
		elseif preview.willInvite then
			label = format(L["BTN_INVITE"], candidate.name)
		else
			label = format(L["BTN_WHISPER"], candidate.name)
		end
		return {
			kind = ACT,
			label = label,
			candidate = candidate,
			preview = preview,
			reason = preview.willSkip and preview.skipReason or nil,
			inbound = candidate.inbound,
			ready = true,
		}
	end

	-- Nothing queued, so the next press finds people. Naming the group is what
	-- makes the sweep legible: the player can see it working through the
	-- realm rather than watching an opaque button.
	local group = GK.Scheduler.Peek()
	if not group then
		return { kind = BLOCKED, label = L["BTN_NO_GROUPS"] }
	end

	-- A scan that cannot be sent yet is reported as such rather than offered.
	-- The server silently drops a /who sent too soon, so an enabled button
	-- during the cooldown spends a real click on nothing -- and clicks are the
	-- one resource this addon cannot make more of.
	if cooldown > 0 or GK.Who.IsBusy() then
		return {
			kind = SCAN,
			label = format(L["BTN_SCAN_WAIT"], math.ceil(cooldown)),
			group = group,
			cooldown = cooldown > 0 and cooldown or nil,
			ready = false,
		}
	end

	return {
		kind = SCAN,
		label = format(L["BTN_SCAN"], GK.Groups.Label(group)),
		group = group,
		ready = true,
	}
end

-- ---------------------------------------------------------------------------
-- The press
-- ---------------------------------------------------------------------------

local function AbsorbScan(candidates, info)
	totals.scans = totals.scans + 1

	if info.timedOut then
		-- Not an error the player has to handle. §7.3: fold it into a counter
		-- and keep the rhythm.
		totals.failures = totals.failures + 1
	else
		totals.found = totals.found + (info.freshCount or 0)
		GK.Queue.AddAll(candidates)
	end

	Controller.Notify()
end

--- Scans for more candidates. MUST be called from a hardware event.
function Controller.Scan()
	Controller.NoteActivity()

	local group = GK.Scheduler.Next()
	if not group then return false, L["BTN_NO_GROUPS"] end

	local ok, reason = GK.Who.Query(group, AbsorbScan)
	if not ok then
		-- A refused query has not spent anything, so this is not counted as a
		-- failure. The player still gets told why their click did nothing.
		--
		-- And the sweep is put back where it was: a refused press (cooldown, a
		-- lookup in flight, /who switched off) used to skip its group -- or a
		-- slice of a drain -- for the rest of the lap.
		GK.Scheduler.Rewind()
		return false, reason
	end
	-- The guild hears this recruiter is scanning, so the /who sweep is split among those who are (2026-12-09,
	-- Pipeline/Claims.lua).
	if GK.Claims and GK.Claims.Scanning then GK.Claims.Scanning() end
	return true
end

--- Acts on one candidate. MUST be called from a hardware event.
---
--- Defaults to the head of the queue; a specific candidate may be passed for
--- the per-row path.
function Controller.Act(candidate)
	Controller.NoteActivity()

	candidate = candidate or GK.Queue.Peek()
	if not candidate then return false, L["QUEUE_EMPTY"] end

	-- The whisper gate: refused, never deferred. The candidate stays where
	-- they are; the press is simply not spent (Pipeline/Actions.lua, top).
	if GK.Actions.WhisperBusy() and GK.Actions.WouldWhisper(candidate) then
		return false, L["WHISPER_GATE_WAIT"]
	end

	-- A chat lead whose level is unknown, while the bands exclude something:
	-- this press is spent on a /who by name. Outside the bands, or not found
	-- (offline, or the name changed), and the lead is dropped with a line in
	-- chat saying why. Inside, and the next press contacts them as usual.
	if GK.Actions.Plan(candidate).lookup then
		local ok, reason = GK.Who.Lookup(candidate, function(level, info)
			if not GK.Queue.Contains(candidate.key) then return end
			-- no answer is not "not found": the lead gets one more press before it is dropped
			if info and info.timedOut and not candidate.lookupTimedOut then
				candidate.lookupTimedOut = true
				Controller.Notify()
				return
			end
			if level then candidate.level = level end
			local allowed = GK.Groups.LevelAllowed(level)
			if allowed == false then
				GK.Queue.Remove(candidate.key)
				GK.Print(L["LEVEL_OUTSIDE_BANDS"], candidate.name, level)
			elseif allowed == nil then
				GK.Queue.Remove(candidate.key)
				GK.Print(L["LEVEL_NOT_FOUND"], candidate.name)
			end
			Controller.Notify()
		end)
		if not ok then return false, reason end
		Controller.Notify()
		return true, nil, { lookedUp = true }
	end

	local result = GK.Actions.Process(candidate)

	if result.welcomed then Controller.CountWelcomes(1) end
	if result.whispered then totals.whispers = totals.whispers + 1 end
	if result.invited then totals.invites = totals.invites + 1 end
	if result.skipped or result.reason then totals.failures = totals.failures + 1 end

	if result.pendingInvite then
		-- Forever's C_GuildInfo.Invite is Blizzard-UI-only (Guides/AddonDevelopment.md §1i):
		-- keep the candidate queued in invite-only mode (so any whisper just sent is
		-- never repeated), notify subscribers first so QueueFrame & MelloSkin settle,
		-- and then surface the pre-selected /ginvite copy bar until ERR_GUILD_INVITE_S
		-- confirms the server accepted the invite.
		candidate.forceInvite = true
		Controller.Notify()
		if GK.QueueFrame and GK.QueueFrame.PromptInvite then
			GK.QueueFrame.PromptInvite(candidate.key)
		end
		return true, nil, result
	end

	-- Consumed either way. A candidate who could not be processed will not
	-- become processable by sitting at the head of the queue blocking every
	-- subsequent press -- that is how a click loop wedges.
	GK.Queue.Remove(candidate.key)

	Controller.Notify()
	return true, nil, result
end

--- Skips a candidate without contacting them. Costs no click and no ledger
--- entry: the player simply does not want to approach this person.
function Controller.Skip(candidate)
	candidate = candidate or GK.Queue.Peek()
	if not candidate then return false end
	GK.Queue.Remove(candidate.key)
	Controller.Notify()
	return true
end

--- The fast path: one button that does whatever is most useful right now.
--- MUST be called from a hardware event.
---
--- Deliberately does NOT re-check `ready`. Scan() already refuses on both
--- conditions that clear it -- the cooldown and an in-flight query -- and
--- returns the more specific reason, so a keybind or slash command is covered
--- without a second guard. Mutation testing flagged that guard as dead: it
--- could be removed without any test noticing, because nothing could reach it.
function Controller.Press()
	local action = Controller.Describe()

	if action.kind == BLOCKED then
		return false, action.reason or action.label
	elseif action.kind == ACT then
		return Controller.Act(action.candidate)
	else
		return Controller.Scan()
	end
end

-- ---------------------------------------------------------------------------
-- Inbound leads
-- ---------------------------------------------------------------------------

--- Routes an inbound lead per §5.0: interrupt when actively recruiting, alert
--- when idle.
---
--- "Actively recruiting" means there is a press coming for the interrupt to
--- attach to. Judged by whether anything has been pressed recently, because
--- that is the actual question -- not whether a window happens to be open.
function Controller.Lead(candidate)
	-- The watch list first (2.5.19): a listed person asking to join or talking
	-- in a channel is said, whatever the level bands would have done with them.
	if candidate and GK.WatchList
		and GK.WatchList.Listed(candidate.name, candidate.realm, candidate.guid) then
		GK.WatchList.Notice(GK.Queue.WATCH_CONTEXT[candidate.source] or "queue",
			candidate.name, candidate.realm, candidate.guid)
		return false
	end

	-- Held to the level bands on arrival, when the level is already known:
	-- the Guild Finder reports it, and a chat sender found by an earlier /who
	-- has it in the ledger. An unknown level waits for the press (Act).
	if candidate and GK.Groups.BANDED_SOURCES[candidate.source] then
		local level = candidate.level
		if not level then
			local key = GK.Ledger.ResolveKey(candidate.guid, candidate.name, candidate.realm)
			local entry = key and GK.Ledger.Get(key)
			level = entry and entry.level
		end
		if level then candidate.level = level end
		if GK.Groups.LevelAllowed(level) == false then
			GK.Debug("%s lead %s is level %d, outside the level bands",
				candidate.source, tostring(candidate.name), level)
			return false
		end
	end

	local queued = GK.Queue.Interrupt(candidate)
	if not queued then return false end

	-- A yes held for later (2.5.10, "When someone says yes, invite them next"
	-- off): said in chat, with how many are waiting, because the button does
	-- not change and this line is how he knows. Not for the yeses a reload
	-- brings back; that has its own line.
	-- On Forever (2.5.11, no invites) every yes waits in the Accepted list,
	-- and the line says only that: who, and how many.
	if candidate.source == "reply" and not (GK.Observer and GK.Observer.restoring) then
		if not GK.InvitesOffered() then
			GK.Print(L["YES_LISTED"], candidate.name or "?", GK.Queue.YesCount())
		elseif GK.Queue.HoldingYeses() then
			GK.Print(L["YES_HELD"], candidate.name or "?", GK.Queue.YesCount())
		end
	end

	-- ALWAYS notify, whichever branch follows. A lead changes what the next
	-- press will do, and the surfaces are how anyone finds that out.
	--
	-- The idle branch used to notify only through `onAlert`, which nothing
	-- assigns -- so someone replying while the player was not mid-grind updated
	-- nothing at all: no ticker chrome, no label change, no sign anyone had
	-- answered. The half of "interrupt while recruiting, alert when you are
	-- not" that mattered most was the dead half, because idle is exactly when
	-- the player is not looking.
	Controller.Notify()

	if not Controller.IsActive() then
		-- Idle: there is no press to attach to. The ticker's inbound chrome is
		-- the alert, and Notify above is what draws it. `onAlert` remains as an
		-- extension point for a consumer that wants something louder -- a
		-- sound, a popup -- and is nil by default, like `onChanged`.
		if Controller.onAlert then Controller.onAlert(queued) end
	end

	return true
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

function Controller:OnEnable()
	-- A reply is the strongest inbound signal there is, so it goes to the
	-- front by the same rule as a chat lead.
	GK.Observer.onReply = function(entry, key, text)
		if GK.QueueFrame and GK.QueueFrame.ClearQuestion then
			GK.QueueFrame.ClearQuestion(key)
		end
		Controller.Lead({
			key = key,
			name = entry.name,
			realm = entry.realm,
			fullName = GK.TargetName(entry.name, entry.realm) or entry.name,
			level = entry.level,
			source = "reply",
			reply = text,
			replyAt = tonumber(entry.lastReplyAt or entry.repliedAt) or time(),
		})
	end
end
