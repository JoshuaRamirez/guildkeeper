select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/SyncBoards.lua" -- stamp
-- SyncBoards.lua
-- Layer: infrastructure. The sync's wiring boards, in one place (2026-12-10): which part's output pin goes to which
-- part's input pin, and the gates on each wire. The parts connect themselves FROM these tables (Board.Connect,
-- Board.Out), and the picture is drawn from them (Tests/boards-draw.py), so the picture is the code.
-- Design: docs/design/2026-12-10-guildkeeper-sync-boards.md. The board layer: Core/Board.lua.
--
-- A wire with `call` is not connected through a connector yet: it is a direct call at that place in the code (the
-- file, then the text of the call), and Tests/boards.lua checks the call is still there. Each board moved shrinks them.
--
-- Board A, the courier, moved 10 Dec 2026: every message between two players' couriers goes through the connector,
-- and every one from another player through the standard gates (guild, protocol, rank, combat).

local _, GK = ...
local Board = GK.Board

-- ===========================================================================
-- A. The courier board: how any courier record travels between two players' GuildKeepers
-- ===========================================================================
Board.MAKERS = {
	{ id = "A", make = function(B)
		local A = B.New("A", "A. The courier board: how any courier record travels")

		A.Edge("Game", "game", "WoW client", {}, {
			{ "timer", "login +10 s, every 10 min" },
			{ "busy", "combat / PvP / arena" },
		}, "left")

		A.Part("Runner", "SyncCatalog runner", {
			{ "round", "round" },
			{ "busy", "Sync.Busy" },
		}, {
			{ "hello", "Hello" },
			{ "hold", "hold HELLO / BULK" },
		}, "left")

		A.Part("Courier", "Courier", {
			{ "round", "Hello / Scan" },
			{ "onHello", "C hello" },
			{ "onBuckets", "B buckets" },
			{ "onKeys", "P key page" },
			{ "onDelta", "E records" },
			{ "onVerify", "V verify" },
		}, {
			{ "C", "C count:root:floor" },
			{ "B", "B bucket hashes" },
			{ "P", "P key page" },
			{ "E", "E records" },
			{ "V", "V ask / answer" },
			{ "apply", "believed record" },
			{ "carry", "carried record" },
			{ "drop", "dropped, and why" },
			{ "lost", "my edit replaced" },
		}, "mid")

		-- GKNet1: the addon-message channel (Core/Net.lua). Its input pins send; its output pins hand on what another
		-- player's GuildKeeper sent, named by the message's letter, from a sender in my guild only (Net drops the rest).
		A.Edge("Net", "net", "GKNet1 addon messages", {
			{ "C", "GUILD, HELLO priority" },
			{ "B", "WHISPER, BULK" },
			{ "P", "WHISPER, BULK" },
			{ "E", "GUILD or WHISPER, BULK" },
			{ "V", "WHISPER, NOW" },
			{ "hold", "Net.Hold" },
		}, {
			{ "C", "C from a guildmate" },
			{ "B", "B" },
			{ "P", "P" },
			{ "E", "E" },
			{ "V", "V" },
		}, "right")

		A.Part("Stores", "Topic stores", { { "apply", "spec.apply" } }, {}, "right")
		A.Part("Carried", "Carried store", { { "keep", "kept, never applied" } }, {}, "right")
		A.Part("SyncLog", "SyncLog", { { "drop", "dropped" }, { "lost", "an edit replaced" } }, {}, "right")

		A.Wire("Game:timer", "Runner:round", "round", {}, { call = "Core/SyncCatalog.lua: Round(gen)" })
		A.Wire("Game:busy", "Runner:busy", "busy", {}, { call = "Core/SyncCatalog.lua: busy = Sync.Busy" })
		A.Wire("Runner:hello", "Courier:round", "Hello", {}, { call = "Core/SyncCatalog.lua: live.Hello(\"GUILD\")" })
		A.Wire("Runner:hold", "Net:hold", "hold HELLO / BULK", {}, { call = "Core/SyncCatalog.lua: GK.Net.Hold = Sync.Busy" })

		-- what this courier sends (Board.Out in Courier.New)
		A.Wire("Courier:C", "Net:C", "C hello")
		A.Wire("Courier:B", "Net:B", "B buckets")
		A.Wire("Courier:P", "Net:P", "P key page")
		A.Wire("Courier:E", "Net:E", "E records")
		A.Wire("Courier:V", "Net:V", "V verify")

		-- what another player's courier sent (Board.Connect in Courier.New): the standard gates on each
		local IN = B.INBOUND
		A.Wire("Net:C", "Courier:onHello", "C hello", IN)
		A.Wire("Net:B", "Courier:onBuckets", "B buckets", IN)
		A.Wire("Net:P", "Courier:onKeys", "P key page", IN)
		A.Wire("Net:E", "Courier:onDelta", "E records", IN)
		A.Wire("Net:V", "Courier:onVerify", "V verify", IN)

		A.Wire("Courier:apply", "Stores:apply", "believed record", {}, { call = "Core/Courier.lua: pcall(spec.apply,",
			note = "each record judged by its topic's trust: open, trusted, authority (Courier: Admit, Believed)" })
		A.Wire("Courier:carry", "Carried:keep", "carried", {}, { call = "Core/Courier.lua: Courier.CARRY_RECORDS",
			note = "a topic no addon here holds: kept for others, never applied" })
		A.Wire("Courier:drop", "SyncLog:drop", "forged / untrusted / too large", {}, { call = "Core/Courier.lua: c.ep.log.Drop(" })
		-- 10 Dec 2026 (crack 1): an officer's own edit of a latest-edit-wins topic replaced by a later one, with what it was
		A.Wire("Courier:lost", "SyncLog:lost", "my edit replaced, and what it was", {},
			{ call = "Core/Courier.lua: NoteLoss(id, spec, w.k, mine.h, mine, rec.o, sender)" })
		return A
	end },
	-- =======================================================================
	-- B. Trusted data: believed only from a writer at the trusted rank or above. The courier's trusted topics are
	-- judged per record inside it (board A's apply wire); the kick exceptions and removals have their own sync
	-- (Core/ExceptionSync.lua, one component built twice), whose records are taken only from a trusted sender.
	-- =======================================================================
	{ id = "B", make = function(B)
		local b = B.New("B", "B. Trusted data: the kick exceptions and removals, taken only from the trusted ranks")

		b.Edge("Local", "game", "This player's changes", {}, {
			{ "exc", "a kick exception set or cleared" },
			{ "dep", "a removal or a clear" },
		}, "left")

		local function SyncPart(id, title, h, s, d)
			b.Part(id, title, {
				{ "changed", "a change made here" },
				{ "onHello", h .. " hello: count and hash" },
				{ "onSummary", s .. " summary" },
				{ "onDelta", d .. " records" },
			}, {
				{ h, h .. " hello" },
				{ s, s .. " summary" },
				{ d, d .. " records" },
				{ "merge", "records taken" },
			}, "mid")
		end
		SyncPart("ExceptionSync", "ExceptionSync (kick exceptions)", "H", "S", "D")
		SyncPart("DepartureSync", "DepartureSync (removals)", "K", "J", "X")

		b.Edge("Net", "net", "GKNet1 addon messages", {
			{ "H", "GUILD / WHISPER, HELLO priority" }, { "S", "WHISPER" }, { "D", "GUILD / WHISPER" },
			{ "K", "GUILD / WHISPER, HELLO priority" }, { "J", "WHISPER" }, { "X", "GUILD / WHISPER" },
		}, {
			{ "H", "H" }, { "S", "S" }, { "D", "D" }, { "K", "K" }, { "J", "J" }, { "X", "X" },
		}, "right")

		b.Part("Exceptions", "Exceptions store", { { "merge", "Merge" } }, {}, "right")
		b.Part("Departures", "Departures store", { { "merge", "Merge" } }, {}, "right")

		b.Wire("Local:exc", "ExceptionSync:changed", "exceptions (local)", {},
			{ call = "Core/ExceptionSync.lua: live.Changed(rec)" })
		b.Wire("Local:dep", "DepartureSync:changed", "departures (local)", {},
			{ call = "Core/DepartureSync.lua: live.Changed(" })

		local IN = B.INBOUND
		for _, row in ipairs({ { "ExceptionSync", "H", "S", "D" }, { "DepartureSync", "K", "J", "X" } }) do
			local part, h, s, d = row[1], row[2], row[3], row[4]
			b.Wire(part .. ":" .. h, "Net:" .. h, h .. " hello")
			b.Wire(part .. ":" .. s, "Net:" .. s, s .. " summary")
			b.Wire(part .. ":" .. d, "Net:" .. d, d .. " records")
			b.Wire("Net:" .. h, part .. ":onHello", h .. " hello", IN)
			b.Wire("Net:" .. s, part .. ":onSummary", s .. " summary", IN)
			-- records: only from a sender at the trusted rank or above (roster.trustRank)
			b.Wire("Net:" .. d, part .. ":onDelta", d .. " records", IN, { rank = "trusted" })
		end
		b.Wire("ExceptionSync:merge", "Exceptions:merge", "records taken", {}, { call = "Core/ExceptionSync.lua: o.store.Merge(wire)",
			checks = { { "dated no more than a day ahead (10 Dec 2026, crack 2)",
				"Core/Exceptions.lua: if Exceptions.Future(rec) then return \"future\" end" } } })
		b.Wire("DepartureSync:merge", "Departures:merge", "records taken", {}, { call = "Core/ExceptionSync.lua: o.store.Merge(wire)",
			checks = { { "dated no more than a day ahead", "Data/Departures.lua: if rec.updatedAt > GK.Now() + Departures.FUTURE_SLACK then" },
				{ "a cleared kick kept for good (10 Dec 2026, crack 3)", "Data/Departures.lua: A cleared kick (its tombstone) is kept for good" } } })
		return b
	end },
	-- =======================================================================
	-- C. Claims between recruiters and greeters: who whispered whom (R), and who greets a newcomer (W). Any
	-- guildmate may send them; a greeter's claims are judged further by its rank and the newcomer's join (Welcome:
	-- MayGreet, FreshClaim). Both carry the tag (Net.Tag: gu, pv), with one version of compatibility for an older
	-- GuildKeeper that tags nothing (Net.TagContext).
	-- =======================================================================
	{ id = "C", make = function(B)
		local c = B.New("C", "C. Claims between recruiters and greeters: any guildmate, tagged with guild and version")

		c.Edge("Game", "game", "WoW client", {}, {
			{ "joined", "a newcomer joined (roster)" },
			{ "contact", "a whisper, a hold, a scan" },
		}, "left")

		c.Part("Claims", "Claims (recruiters)", {
			{ "local", "a contact made here" },
			{ "onClaim", "R claim" },
		}, {
			{ "R", "R claim" },
			{ "store", "claims kept" },
		}, "mid")
		c.Part("Welcome", "Welcome (greeters)", {
			{ "joined", "a newcomer joined" },
			{ "onClaim", "W claim / turn / greeted" },
		}, {
			{ "W", "W claim" },
			{ "greet", "greet, or leave it" },
		}, "mid")

		c.Edge("Net", "net", "GKNet1 addon messages", {
			{ "R", "GUILD" }, { "W", "GUILD, URGENT" },
		}, {
			{ "R", "R" }, { "W", "W" },
		}, "right")

		c.Part("ClaimStore", "Claims store", { { "keep", "kept" } }, {}, "right")
		c.Part("Greeting", "Greeting", { { "say", "the welcome" } }, {}, "right")

		c.Wire("Game:contact", "Claims:local", "contact", {}, { call = "Pipeline/Claims.lua: function Claims.Contact(candidate, force)" })
		c.Wire("Game:joined", "Welcome:joined", "joined", {}, { call = "Pipeline/Welcome.lua: GK.Bus.Subscribe(\"joined\", Welcome.OnJoined)" })
		c.Wire("Claims:R", "Net:R", "R claim, tagged")
		c.Wire("Welcome:W", "Net:W", "W claim, tagged")
		c.Wire("Net:R", "Claims:onClaim", "R claim", B.INBOUND)
		c.Wire("Net:W", "Welcome:onClaim", "W claim", B.INBOUND,
			{ note = "a greeter's claim also by its rank and a fresh join (Welcome: MayGreet, FreshClaim)" })
		c.Wire("Claims:store", "ClaimStore:keep", "claims kept", {}, { call = "Pipeline/Claims.lua: store = Store" })
		c.Wire("Welcome:greet", "Greeting:say", "greet", {}, { call = "Pipeline/Welcome.lua: local function OnClaim(" })
		return c
	end },
	-- =======================================================================
	-- D. Settings pushes: a pusher's settings, as courier records (board A's gates on the way in), judged per feature
	-- and written in. The checks on the way are still inside the courier's code (Courier: Resolve).
	-- =======================================================================
	{ id = "D", make = function(B)
		local d = B.New("D", "D. Settings pushes: the best-ranked push above me, judged per feature, written in")
		d.Edge("Saved", "saved", "SavedVariables", {}, { { "pushes", "settings records kept (courier state)" } }, "left")
		d.Part("Courier", "Courier: the settings topic", { { "pushes", "settings records" }, { "sealed", "his seal: good, his key" } },
			{ { "winner", "the winning push" }, { "gone", "a push withdrawn" }, { "seal", "a push in his name" } }, "left")
		-- 10 Dec 2026 (crack 7): the guild master seals his pushes, so any officer passes them on unchanged
		d.Part("Seal", "Seal: the guild master's key (Core/Seal.lua)", { { "check", "seal and key" } },
			{ { "ok", "his, unaltered" } }, "mid")
		d.Part("Resolve", "Courier: Resolve", { { "winner", "winner" }, { "gone", "withdrawn" } },
			{ { "apply", "each setting" }, { "revert", "own values back" } }, "mid")
		d.Part("Feature", "Settings feature (Config, Recruiter / Greeter setup)", { { "apply", "apply(path, value, pusher)" },
			{ "restore", "own value or default" } }, { { "write", "the setting" } }, "right")
		d.Edge("Store", "saved", "SavedVariables: the settings", { { "write", "Config.Set" } }, {}, "right")

		d.Wire("Saved:pushes", "Courier:pushes", "settings records", {}, { call = "Core/Courier.lua: state.topics" })
		d.Wire("Courier:seal", "Seal:check", "a push in the guild master's name", {},
			{ call = "Core/Courier.lua: GK.Seal.Verify(w.K, Courier.SealText(w.k, w), w.g)",
				checks = { { "unsealed, while his key is known: refused", "Core/Courier.lua: if pin and pin.k then return false, \"unsealed\" end" } } })
		d.Wire("Seal:ok", "Courier:sealed", "his, relayed by anyone", {},
			{ call = "Core/Courier.lua: c.SealedRelay(w, sender, senderMember, originMember)",
				checks = {
					{ "his key: from him, else the first trusted relay", "Core/Courier.lua: keys[gmKey] = { k = w.K, how = \"relay\", from = sender, at = o.now() }" },
					{ "a second key: both wait for him", "Core/Courier.lua: c.Unbelieve(gmKey, nil)" },
					{ "his own key replaces a relayed one", "Core/Courier.lua: function c.PinDirect(writer, key)" },
				} })
		d.Wire("Courier:winner", "Resolve:winner", "the winning push", {}, { call = "Core/Courier.lua: local win, why = c.Winner(f.id)",
			checks = { { "a rank above mine", "Core/Courier.lua: why == \"rank\"" },
				{ "same rank: the push taken first stays (10 Dec 2026, crack 5)", "Core/Courier.lua: if recHeld ~= otherHeld then return recHeld end" } } })
		d.Wire("Courier:gone", "Resolve:gone", "withdrawn or demoted", {}, { call = "Core/Courier.lua: local gone = TakenGone(f.id) and not (win and state.applied[f.id] == win.h)",
			checks = { { "undone before another push is taken (11 Dec 2026)", "Core/Courier.lua: if gone then" } } })
		d.Wire("Resolve:apply", "Feature:apply", "each setting taken", {}, { call = "Core/Courier.lua: return f.apply(path, Copy(part[path]), win.o)",
			checks = {
				{ "Take box ticked", "Core/Courier.lua: elseif win and not c.TakeOn(f.id) then" },
				{ "guild master's settings: only from him", "Core/Courier.lua: local kept, gone = WithoutGmOnlyNamed(f, win.v)" },
				{ "not pinned here", "Core/Courier.lua: if PinnedPath(f, path) then" },
				{ "setup: no years of history here", "Core/SyncCatalog.lua: local may = GuildMastersRules(from) or GK.Share.MayTakeSetup(GK.db)" },
			} })
		d.Wire("Resolve:revert", "Feature:restore", "own values back", {}, { call = "Core/Courier.lua: local function Revert(f)",
			checks = { { "still the pushed value", "Core/Courier.lua: local function Revert(f)" } } })
		d.Wire("Feature:write", "Store:write", "written", {}, { call = "Core/SyncCatalog.lua: function Sync.ConfigFeature(" })
		return d
	end },

	-- =======================================================================
	-- E. Screens and diagnostics: what the player reads about the sync. Every wire reads; none writes.
	-- =======================================================================
	{ id = "E", make = function(B)
		local e = B.New("E", "E. Screens and diagnostics: what the player reads about the sync")
		e.Part("Net", "Net endpoint (GKNet1)", {}, { { "stats", "sent, heard, dropped, queued" } }, "left")
		e.Part("Courier", "Sync (courier)", {}, { { "status", "topics, peers, pushes" } }, "left")
		e.Part("ExcSync", "ExceptionSync / DepartureSync", {}, { { "status", "records, rounds, hash" } }, "left")
		e.Part("Log", "SyncLog", {}, { { "entries", "every drop, with who and why" } }, "left")
		e.Part("Diag", "/gk diag", { { "net", "transport" }, { "sync", "courier" }, { "exc", "exceptions" } }, {}, "right")
		e.Part("SyncScreen", "Sync screen", { { "status", "status" } }, {}, "right")
		e.Part("LogScreen", "Sync log page", { { "entries", "entries" } }, {}, "right")

		e.Wire("Net:stats", "Diag:net", "transport stats", {}, { call = "Core/Diagnostics.lua: net, queued = GK.Net.Stats()" })
		e.Wire("Courier:status", "Diag:sync", "courier status", {}, { call = "Core/Diagnostics.lua: local status = Sync and Sync.Status and Sync.Status()" })
		e.Wire("ExcSync:status", "Diag:exc", "exception sync status", {}, { call = "Core/Diagnostics.lua: GK.ExceptionSync.Status()" })
		e.Wire("Courier:status", "SyncScreen:status", "status and push report", {}, { call = "UI/SyncFrame.lua: local status = GK.Sync.Status()" })
		e.Wire("Log:entries", "LogScreen:entries", "entries, filtered", {}, { call = "UI/SyncLogFrame.lua: GK.SyncLog.Text(log, UI.Filters())" })
		return e
	end },
}
