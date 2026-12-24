select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Clock.lua" -- stamp
-- Clock.lua
-- Layer: infrastructure. The courier sync's clock (3.2.0): a hybrid logical clock, so every change any guildmate's
-- GuildKeeper makes has a stamp that orders it the same way on every computer, whoever relays it and however late.
-- Design: docs/design/2026-12-04-wow-core-p2p-courier-sync.md, section 3.
--
-- THE STAMP is three parts, compared in this order:
--   t  seconds on the realm server's clock (GK.Now: GetServerTime, so a player whose own computer is an hour wrong
--      writes the same seconds as everyone else)
--   c  a counter: the changes made within one second, and the second a stamp heard from a guildmate was ahead of
--      this one's clock, count up here instead of being equal
--   w  the writer: the character's name key, so two changes made in the same second by two people still have an order,
--      the same order on every computer
-- Written as one string "t.c.w" (Clock.Encode), at most about 30 bytes.
--
-- WHY A HYBRID. The server's seconds alone tie whenever two changes land in one second, and a counter alone has no
-- meaning across sessions. Together: a stamp never goes backwards on one writer (the counter carries the order when
-- the seconds do not), a stamp heard from a guildmate moves this clock forward to it (so my next change comes after
-- the one I just took), and a stamp from too far in the future is not adopted (Clock.MAX_AHEAD: a forged or broken
-- stamp cannot drag every clock in the guild a day ahead and win every merge after it).

local _, GK = ...

local Clock = {}
GK.Clock = Clock

Clock.MAX_AHEAD = 600   -- seconds a heard stamp may be ahead of my clock and still move it (the sync drops beyond that)

-- The most digits a stamp's seconds and counter may have. A counter of twenty digits is past what a number holds
-- exactly: one more is the same number, so every change made after hearing it would have had the same stamp.
Clock.SECONDS_DIGITS = 11
Clock.COUNTER_DIGITS = 9
Clock.COUNTER_MAX = 10 ^ Clock.COUNTER_DIGITS - 1

--- A counter past its longest goes on in the next second, which is later still: what this clock writes is always a
--- stamp that every other clock takes.
local function Carry(state)
	if state.c > Clock.COUNTER_MAX then state.l, state.c = state.l + 1, 0 end
end

--- Orders two stamps: -1 when `a` is earlier, 1 when later, 0 when the same. A missing stamp is earliest.
function Clock.Compare(a, b)
	if a == nil and b == nil then return 0 end
	if a == nil then return -1 end
	if b == nil then return 1 end
	if a.t ~= b.t then return a.t < b.t and -1 or 1 end
	if a.c ~= b.c then return a.c < b.c and -1 or 1 end
	if a.w ~= b.w then return a.w < b.w and -1 or 1 end
	return 0
end

--- The stamp as the wire carries it: "t.c.w".
function Clock.Encode(s)
	if type(s) ~= "table" then return nil end
	return string.format("%d.%d.%s", s.t, s.c, s.w)
end

--- A stamp read from its wire form, or nil when it is not one.
function Clock.Decode(text)
	if type(text) ~= "string" or #text > 64 then return nil end
	local t, c, w = text:match("^(%d+)%.(%d+)%.([^%.]+)$")
	if not t or #t > Clock.SECONDS_DIGITS or #c > Clock.COUNTER_DIGITS then return nil end
	return { t = tonumber(t), c = tonumber(c), w = w }
end

--- Compares two wire stamps (strings) the same way.
function Clock.CompareText(a, b)
	return Clock.Compare(Clock.Decode(a), Clock.Decode(b))
end

--- One writer's clock.
---   o.now     fn() -> seconds (GK.Now)
---   o.writer  this writer's name key
---   o.state   optional table kept between sessions ({ l, c, seq }): the clock never goes back after a /reload
function Clock.New(o)
	local state = o.state or {}
	state.l = tonumber(state.l) or 0
	state.c = tonumber(state.c) or 0
	state.seq = tonumber(state.seq) or 0
	local clock = { writer = o.writer, state = state, skew = { heard = 0, ahead = 0, refused = 0, maxAhead = 0 } }

	--- A new stamp for a change made here, and the writer's own sequence number (one more each change, ever).
	function clock.Tick()
		local pt = o.now()
		if pt > state.l then
			state.l, state.c = pt, 0
		else
			state.c = state.c + 1
			Carry(state)
		end
		state.seq = state.seq + 1
		return { t = state.l, c = state.c, w = clock.writer }, state.seq
	end

	--- Takes in a stamp heard from a guildmate. Returns false when it is more than MAX_AHEAD ahead of my clock (it is
	--- not adopted: the caller drops the record it came with), true otherwise.
	function clock.Observe(s)
		if type(s) ~= "table" then return false end
		local pt = o.now()
		clock.skew.heard = clock.skew.heard + 1
		local ahead = s.t - pt
		if ahead > 0 then
			clock.skew.ahead = clock.skew.ahead + 1
			if ahead > clock.skew.maxAhead then clock.skew.maxAhead = ahead end
		end
		if ahead > Clock.MAX_AHEAD then
			clock.skew.refused = clock.skew.refused + 1
			return false
		end
		local l = math.max(state.l, s.t, pt)
		if l == state.l and l == s.t then
			state.c = math.max(state.c, s.c) + 1
		elseif l == state.l then
			state.c = state.c + 1
		elseif l == s.t then
			state.c = s.c + 1
		else
			state.c = 0
		end
		state.l = l
		Carry(state)
		return true
	end

	return clock
end
