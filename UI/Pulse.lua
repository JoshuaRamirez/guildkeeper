select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/Pulse.lua" -- stamp
-- Pulse.lua
-- Layer: UI. The one thing that changes without an event.
--
-- Every other state in GuildKeeper is announced: a press, a whisper landing, a
-- roster update, a reply. The /who cooldown is the exception -- it drains on
-- its own, silently, and when it reaches zero nothing tells anybody.
--
-- This file exists because that was originally handled inside the main window,
-- with an OnUpdate that called only that window's own Refresh -- so the ticker
-- got nothing. (That window has since been deleted, which is the strongest
-- argument for this file: the surface the timer used to live inside is gone and
-- the timer is unaffected.) So
-- after a press the ticker's countdown froze and its button stayed disabled
-- forever, since the only thing that would have re-enabled it was an action --
-- and the disabled button was the way to take one. With the window closed,
-- which is exactly when the ticker is the point, one press killed it.
--
-- The lesson is in the shape rather than the symptom: a timer that refreshes
-- one surface is a bug waiting for a second surface. The pulse notifies
-- everything through Controller.Notify, so a future surface is correct by
-- default instead of correct only if someone remembers it.
--
-- Loaded after every surface, so the chain is complete before it starts.

local _, GK = ...
local L = GK.L

local Pulse = GK.NewModule("Pulse", "recruiting")

-- Four times a second. Fast enough that a countdown reads as counting rather
-- than stepping, slow enough to be free -- and it only runs at all while
-- something is actually pending.
local INTERVAL = 0.25

local wasWaiting = false

-- What the surfaces would DRAW for the wait: the whole seconds left, and
-- whether a query is in flight. Every surface rounds the countdown up to a
-- whole second (BTN_SCAN_WAIT), so a notify that does not change this value
-- redraws every shown window to put the same pixels back.
--
-- That was four full redraws a second for the whole /who cooldown, which is
-- most of a recruiting session: Tests/bench.lua measured the pulse as the
-- largest steady cost in the addon (Guides/AddonDevelopment.md, Forever,
-- 2026-11-14). Now a second of cooldown is one redraw.
local lastShown = nil

local function Shown()
	local remaining = GK.Who.CooldownRemaining()
	return (GK.Who.IsBusy() and "busy:" or "wait:") .. math.ceil(remaining)
end

--- One tick: notify on the clearing edge, and while waiting only when what the
--- surfaces show has changed.
local function Step()
	local waiting = GK.Controller.IsWaiting()

	-- `wasWaiting` is the clearing edge, and the important one. Without a
	-- notify there the surfaces keep the last frame drawn while waiting --
	-- a stale countdown and a button that is ready but still greyed out.
	if waiting then
		local shown = Shown()
		if shown ~= lastShown then
			lastShown = shown
			GK.Controller.Notify()
		end
	elseif wasWaiting then
		lastShown = nil
		GK.Controller.Notify()
	end

	wasWaiting = waiting
	return waiting
end

local running = false

function Pulse:OnEnable()
	-- A timer, not an OnUpdate script (0.15.10): the client calls a script for every frame it draws, 60 to 144 times a
	-- second, and this one ran a step only four times a second. Timed by /gk perf (0.15.2) like the events and timers.
	if running then return end
	running = true
	local TimedStep = GK.PerfWrap and GK.PerfWrap("Pulse step", Step) or Step
	local function Loop()
		-- armed again before the step, so a raise inside it cannot end the pulse
		GK.After(INTERVAL, Loop)
		TimedStep()
	end
	GK.After(INTERVAL, Loop)
end

--- Exposed for tests, which have no frames and no OnUpdate.
---
--- Tests/reach-audit.py reports this as called only by the suite. That is
--- correct: a wrapper like this and an accidentally-orphaned function look
--- identical from outside, and this sentence is the difference.
function Pulse.Tick()
	return Step()
end

function Pulse.Reset()
	wasWaiting = false
	lastShown = nil
end
