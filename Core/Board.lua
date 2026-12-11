select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Board.lua" -- stamp
-- Board.lua
-- Layer: infrastructure. The sync's wiring boards (2026-12-10): the code is the diagram.
--
-- Why. The guild lead, 9 Dec 23:38: "yes: fix the eight wiring faults, then rewire the sync board by board so the code
-- is the diagram". The diagram (Ted Faison's event-based components) drew five boards of components with input and
-- output pins, wires between them, and gates sitting on the wires. Here the same five boards are the code's own table,
-- and the sync is connected FROM that table, so the picture made from it (Tests/boards-draw.py) cannot drift.
-- Design: docs/design/2026-12-10-guildkeeper-sync-boards.md.
--
-- THE PARTS.
--   a component  a part with named input pins (functions it is called on) and output pins (events it raises)
--   an edge      a connector to the outside: the game (events, timers), GKNet1 (addon messages to and from other
--                players' GuildKeepers), SavedVariables (the saved file)
--   a gate       a part on a wire: one input, one output, and a reason it may stop what passes
--   a board      parts and the wires between them, in one place; boards nest (b.Nest)
--
-- A WIRE runs from "Part:pin" to "Part:pin". A wire from the GKNet1 edge carries what another player sent; it is
-- INBOUND, and must carry the standard gate chain, in this order (Board.INBOUND):
--   guild     the message is for my guild
--   protocol  it speaks my protocol
--   rank      its sender's rank may say it (a board says which ranks; the courier's records are judged per topic further on)
--   combat    not while I am busy (combat, a battleground, an arena): held, and handed on when I am free
-- Tests/boards.lua fails on an inbound wire without that chain.
--
-- COST. A wire is built once (Board.Connect): its gates are closures wrapped around the input pin, so a message pays
-- a few function calls and no table, string or closure is made per message (measured in Tests/boards.lua).

local _, GK = ...

local Board = {}
GK.Board = Board

Board.INBOUND = { "guild", "protocol", "rank", "combat" }
Board.EDGES = { game = "the game", net = "GKNet1", saved = "SavedVariables" }

--- Every board, by id, in the order they were made: the wiring table the picture and the tests read.
Board.all = {}
Board.order = {}

local function Split(ref)
	local part, pin = ref:match("^([%w_]+):([%w_]+)$")
	if not part then error("Board: a wire end is Part:pin, not " .. tostring(ref), 3) end
	return part, pin
end

local function PinList(list)
	local pins, names = {}, {}
	for i, p in ipairs(list or {}) do
		local name, title = p, p
		if type(p) == "table" then name, title = p[1], p[2] or p[1] end
		pins[name] = title
		names[i] = name
	end
	return pins, names
end

--- A new board: `id` (one capital letter for the five, "A".."E"), `title` as the picture writes it.
function Board.New(id, title, parent)
	if Board.all[id] then error("Board: " .. id .. " is made twice", 2) end
	local b = { id = id, title = title, parent = parent, parts = {}, partOrder = {}, wires = {}, children = {} }
	Board.all[id] = b
	Board.order[#Board.order + 1] = id

	local function Add(kind, pid, ptitle, ins, outs, extra)
		if b.parts[pid] then error("Board " .. id .. ": part " .. pid .. " is placed twice", 3) end
		local p = { id = pid, kind = kind, title = ptitle }
		p.ins, p.inOrder = PinList(ins)
		p.outs, p.outOrder = PinList(outs)
		if extra then for k, v in pairs(extra) do p[k] = v end end
		b.parts[pid] = p
		b.partOrder[#b.partOrder + 1] = pid
		return p
	end

	--- A component: ins and outs are lists of pin names, or { name, "what it carries" }.
	function b.Part(pid, ptitle, ins, outs, side) return Add("component", pid, ptitle, ins, outs, { side = side }) end

	--- An edge connector: `edge` is one of Board.EDGES' keys.
	function b.Edge(pid, edge, ptitle, ins, outs, side)
		if not Board.EDGES[edge] then error("Board " .. id .. ": no edge kind " .. tostring(edge), 2) end
		return Add("edge", pid, ptitle or Board.EDGES[edge], ins, outs, { edge = edge, side = side })
	end

	--- A wire from an output pin to an input pin, `label` what it carries, `gates` the gate ids on it in order
	--- (Board.gates names them). `opts.inbound` marks a wire from another player (set for a wire from the net edge).
	function b.Wire(from, to, label, gates, opts)
		local fp, fpin = Split(from)
		local tp, tpin = Split(to)
		local src, dst = b.parts[fp], b.parts[tp]
		if not src then error("Board " .. id .. ": no part " .. fp, 2) end
		if not dst then error("Board " .. id .. ": no part " .. tp, 2) end
		if not src.outs[fpin] then error("Board " .. id .. ": " .. fp .. " has no output pin " .. fpin, 2) end
		if not dst.ins[tpin] then error("Board " .. id .. ": " .. tp .. " has no input pin " .. tpin, 2) end
		for _, g in ipairs(gates or {}) do
			if not Board.gates[g] then error("Board " .. id .. ": no gate " .. tostring(g), 2) end
		end
		local w = { from = from, to = to, fromPart = fp, fromPin = fpin, toPart = tp, toPin = tpin, label = label,
			gates = gates or {}, inbound = (opts and opts.inbound) or (src.kind == "edge" and src.edge == "net"),
			opts = opts or {} }
		b.wires[#b.wires + 1] = w
		return w
	end

	--- A board inside this one (the diagram's nesting: a player's GuildKeeper holds the sync).
	function b.Nest(child)
		child.parent = b.id
		b.children[#b.children + 1] = child.id
		return child
	end

	--- The wires into one part's input pin.
	function b.Into(pid, pin)
		local out = {}
		for _, w in ipairs(b.wires) do
			if w.toPart == pid and (pin == nil or w.toPin == pin) then out[#out + 1] = w end
		end
		return out
	end

	return b
end

-- ---------------------------------------------------------------------------
-- Gates: each is a factory, called once per wire when it is connected, that wraps the next function on the wire.
-- `ctx` is what the board was connected with (Board.Connect). A gate that has nothing to check in this connection
-- (no `busy` in a simulated player: no combat) returns `next` itself, so it costs nothing.
-- Inbound gates see what GKNet1 hands a subscriber: (payload, sender, channel, member).
-- ---------------------------------------------------------------------------

Board.gates = {
	--- guild: the payload names my guild (GKNet1 hands on only senders in my guild; this is the payload's own claim).
	guild = { id = "guild", title = "for my guild", make = function(next, ctx)
		local field, guildKey, drop = ctx.guildField or "g", ctx.guildKey, ctx.drop
		local untagged, tagged, pf = ctx.untagged, ctx.tagged, ctx.protocolField or "v"
		if untagged then
			-- one version of compatibility (Net.TagContext): a message with neither tag is an older GuildKeeper's,
			-- judged by ctx.untagged, and anything not a table goes on for its subscriber to judge
			return function(payload, sender, channel, member)
				if type(payload) ~= "table" then return next(payload, sender, channel, member) end
				if payload[field] == nil and payload[pf] == nil then
					local ok, why = untagged(sender)
					if not ok then return drop(why) end
					return next(payload, sender, channel, member)
				end
				if tagged then tagged(sender) end
				if payload[field] ~= guildKey() then return drop("wrong-guild") end
				return next(payload, sender, channel, member)
			end
		end
		return function(payload, sender, channel, member)
			if type(payload) ~= "table" or payload[field] == nil or payload[field] ~= guildKey() then
				return drop("wrong-guild")
			end
			return next(payload, sender, channel, member)
		end
	end },

	--- protocol: the payload speaks my protocol.
	protocol = { id = "protocol", title = "my protocol", make = function(next, ctx)
		local field, protocol, drop = ctx.protocolField or "v", ctx.protocol, ctx.drop
		local untagged, gf, wrong = ctx.untagged, ctx.guildField or "g", ctx.wrongProtocol
		return function(payload, sender, channel, member)
			-- an untagged message the guild gate let by (one version of compatibility) has no protocol to check
			if untagged and (type(payload) ~= "table" or (payload[field] == nil and payload[gf] == nil)) then
				return next(payload, sender, channel, member)
			end
			if tonumber(payload[field]) ~= protocol then
				if wrong then wrong(payload) end
				return drop("protocol")
			end
			return next(payload, sender, channel, member)
		end
	end },

	--- rank: the sender's rank may say this. ctx.rank(member) answers; with none, any guildmate may (the courier:
	--- each record is judged by its topic's trust further on, Courier's Admit and Believed).
	--- A wire may name its own rule (opts.rank = "trusted"): ctx.ranks[that] answers for it.
	rank = { id = "rank", title = "sender's rank", make = function(next, ctx, w)
		local named = w and w.opts and w.opts.rank
		local rank, drop = (named and ctx.ranks and ctx.ranks[named]) or ctx.rank, ctx.drop
		if named and not rank then error("Board: the wire " .. w.from .. " -> " .. w.to .. " needs rank rule " .. named, 3) end
		-- no rule: any guildmate (GKNet1 hands on only senders in my guild), and the gate is the pin itself
		if not rank then return next end
		return function(payload, sender, channel, member)
			if not rank(member, payload) then return drop("untrusted-rank") end
			return next(payload, sender, channel, member)
		end
	end },

	--- combat: held while busy (combat, a battleground, an arena) and handed on after; ctx.hold(fn) makes the holder.
	combat = { id = "combat", title = "not while busy", make = function(next, ctx)
		if not ctx.hold then return next end
		return ctx.hold(next)
	end },
}

-- ---------------------------------------------------------------------------
-- Making the boards. A file does no work when it loads (the boundary checks), so each board is a maker in
-- Board.MAKERS (Core/SyncBoards.lua), run the first time the board is asked for.
-- ---------------------------------------------------------------------------

--- The board `id`, made on first ask.
function Board.Get(id)
	local b = Board.all[id]
	if b then return b end
	for _, m in ipairs(Board.MAKERS or {}) do
		if m.id == id then return m.make(Board) end
	end
	return nil
end

--- Every board, made.
function Board.Load()
	for _, m in ipairs(Board.MAKERS or {}) do Board.Get(m.id) end
	return Board.all
end

-- A CHECK is a condition on a wire that is still inside a part's code (opts.checks = { { "title", "<file>: <text>" } }):
-- drawn on the wire like a gate, dashed, and Tests/boards.lua checks its text is still at that place. Moving a check
-- into a gate (Board.gates) turns it into a part of its own.

--- Connects a board's inbound wires into one part: for each wire into `pid` from the net edge, the gates wrapped
--- around `pins[toPin]`, and `subscribe(kind, fn)` called with the wire's source pin as the message kind (a GKNet1
--- output pin is named by its letter). Returns the connected functions by kind (the pin tests call them).
function Board.Connect(b, pid, pins, ctx, subscribe)
	local out = {}
	for _, w in ipairs(b.Into(pid)) do
		if not w.opts.call then   -- a wire still a direct call in the code is not this connector's
			local fn = pins[w.toPin]
			if not fn then error("Board " .. b.id .. ": " .. pid .. " gives no function for pin " .. w.toPin, 2) end
			for i = #w.gates, 1, -1 do fn = Board.gates[w.gates[i]].make(fn, ctx, w) end
			if w.inbound then
				out[w.fromPin] = fn
				if subscribe then subscribe(w.fromPin, fn) end
			end
		end
	end
	return out
end

--- Connects a part's output pins: each wire out of `pid` into a part that `targets` gives functions for raises
--- targets[toPart][toPin], through the wire's gates. Returns { [outPin] = fn }, built once.
function Board.Out(b, pid, targets, ctx)
	local out = {}
	for _, w in ipairs(b.wires) do
		local into = w.fromPart == pid and not w.opts.call and targets[w.toPart]
		if into then
			local fn = into[w.toPin]
			if not fn then error("Board " .. b.id .. ": " .. w.toPart .. " gives no function for pin " .. w.toPin, 2) end
			for i = #w.gates, 1, -1 do fn = Board.gates[w.gates[i]].make(fn, ctx or {}, w) end
			if out[w.fromPin] then error("Board " .. b.id .. ": " .. pid .. ":" .. w.fromPin .. " is wired twice", 2) end
			out[w.fromPin] = fn
		end
	end
	return out
end

--- The whole table as plain data (Tests/boards-dump.lua writes it for the picture).
function Board.Table()
	Board.Load()
	local t = {}
	for _, id in ipairs(Board.order) do
		local b = Board.all[id]
		local parts = {}
		for _, pid in ipairs(b.partOrder) do
			local p = b.parts[pid]
			local ins, outs = {}, {}
			for _, n in ipairs(p.inOrder) do ins[#ins + 1] = { n, p.ins[n] } end
			for _, n in ipairs(p.outOrder) do outs[#outs + 1] = { n, p.outs[n] } end
			parts[#parts + 1] = { id = pid, kind = p.kind, edge = p.edge, title = p.title, side = p.side, ins = ins, outs = outs }
		end
		local wires = {}
		for _, w in ipairs(b.wires) do
			local gates = {}
			for i, g in ipairs(w.gates) do gates[i] = { g, Board.gates[g].title } end
			wires[#wires + 1] = { from = w.from, to = w.to, label = w.label, gates = gates, inbound = w.inbound,
				note = w.opts.note, call = w.opts.call, rank = w.opts.rank, checks = w.opts.checks }
		end
		t[#t + 1] = { id = id, title = b.title, parent = b.parent, parts = parts, wires = wires }
	end
	return t
end

--- The inbound wires that lack the standard chain, in order: { "A: GKNet1:C -> Courier:hello", ... }.
function Board.Ungated()
	Board.Load()
	local bad = {}
	for _, id in ipairs(Board.order) do
		for _, w in ipairs(Board.all[id].wires) do
			if w.inbound then
				local ok = #w.gates >= #Board.INBOUND
				for i, g in ipairs(Board.INBOUND) do if w.gates[i] ~= g then ok = false end end
				if not ok then bad[#bad + 1] = id .. ": " .. w.from .. " -> " .. w.to end
			end
		end
	end
	return bad
end
