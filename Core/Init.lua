select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "Core/Init.lua" -- stamp
-- Init.lua
-- Layer: infrastructure. Bootstrap. Loaded last; nothing depends on it.
--
-- Two phases, and they are separate because the client makes them separate:
--
--   ADDON_LOADED   saved variables exist. Data may be read and repaired, but
--                  guild and player state are not reliable yet.
--   PLAYER_LOGIN   the world exists. Guild membership, rank and permissions
--                  can be asked about and believed.
--
-- Reading guild state during ADDON_LOADED is the classic way to conclude the
-- player has no guild when they simply have not been told about it yet, which
-- would trip the §11b degraded state on every single login.

local ADDON, GK = ...
local L = GK.L

local initialised = false

--- The files the baked .toc list names that did not run this session (optional files excepted), in the
--- list's order. Empty when the session holds every file of this release.
function GK.Stale()
	local missing = {}
	if not GK.Manifest then return missing end
	local ran = {}
	for _, path in ipairs(GK.Loaded) do ran[path] = true end
	for _, path in ipairs(GK.Manifest.files) do
		if not ran[path] and not GK.Manifest.optional[path] then missing[#missing + 1] = path end
	end
	return missing
end

-- ---------------------------------------------------------------------------
-- Adoption
-- ---------------------------------------------------------------------------
-- The addon was called GuildCrier until 2026-08-31 and saved to `GuildCrierDB`.
-- A rename that declared only the new name would present an existing user with
-- a factory-fresh addon: every template they had edited gone, every ledger
-- entry gone, and -- worst of the three -- every join date in the census gone,
-- which is the one thing in this addon that cannot be rebuilt from the client.
-- Roster/Census.lua can only regrade those members as `since` floors dated to
-- the day of the rename, so a silent reset would quietly restate years of
-- tenure as zero.
--
-- BOTH NAMES ARE DECLARED IN THE .toc, and they have to be: the client only
-- loads saved variables it was told about, so a file that names just
-- `GuildKeeperDB` never even sees the old table -- it is on disk, unread, and
-- indistinguishable from absent.
--
-- The old global is cleared only AFTER the adoption succeeds, so the client
-- stops writing it at logout. Clearing it any earlier would destroy the data on
-- exactly the path that exists to protect it: Schema.Load refuses data from a
-- future version and returns nil, and an eager clear would have thrown away
-- what the refusal was preserving.
--
-- The declaration of `GuildCrierDB` can be dropped from the .toc once no
-- installation is still carrying one. It costs nothing to leave.

-- ---------------------------------------------------------------------------
-- The store (3.0.0; the fat core, 2026-11-28)
-- ---------------------------------------------------------------------------
-- The store is GuildKeeperDB, declared in this folder's .toc: the table every GuildKeeper before this one loaded,
-- in WTF/.../SavedVariables/GuildKeeper.lua (a saved variable lives in the file of the folder that declares it,
-- and this folder is GuildKeeper again). It is not read at this folder's ADDON_LOADED. A folder built on the
-- core can ask for the store to wait for it, in its .toc: GuildKeeper_GM says `## X-GuildKeeper-Store: GuildKeeperDB`,
-- because its guild's lines (GuildKeeper_GM/Data/GuildLines.lua) change the defaults the migrations read:
--
--   a folder naming the store finishes loading  -> the store is loaded, now (his characters)
--   PLAYER_LOGIN with no such folder loaded     -> the store is loaded, then (an officer's install)
--
-- Everything that reads the store (Schema.Load, OnInit, the members) runs at that moment, never before.

--- The store a folder names in its .toc (`## X-GuildKeeper-Store`), or nil.
local function StoreOf(folder)
	local store = GK.Lib.Addon.Metadata(folder, "X-GuildKeeper-Store")
	if type(store) == "string" and store:match("^[%a_][%w_]*$") then return store end
	return nil
end

--- The client's identifier for the current character (GUID where present, else name), for per-character
--- C_AddOns queries. Read through rawget so Init.lua touches no game global directly.
local function CurrentCharacter()
	for _, globalName in ipairs({ "UnitGUID", "UnitName" }) do
		local fn = rawget(_G, globalName)
		if type(fn) == "function" then
			local ok, value = pcall(fn, "player")
			if ok and type(value) == "string" and value ~= "" then return value end
		end
	end
	return nil
end

--- A folder that names a store, is switched on, and did not load (a missing dependency, an out-of-date
--- interface): its name and the client's reason, or nil. Asked only at PLAYER_LOGIN with no store chosen.
--- Starting without it then would run the migrations without his guild's lines, so the core stays off
--- instead and says why. A folder switched OFF is a choice (trying GuildKeeper alone on a character): the
--- store then starts at PLAYER_LOGIN. Every client call is guarded; a client without them answers nil.
local function HostThatFailed()
	local api = rawget(_G, "C_AddOns")
	if type(api) ~= "table" or type(api.GetNumAddOns) ~= "function" or type(api.GetAddOnInfo) ~= "function" then
		return nil
	end
	local okCount, count = pcall(api.GetNumAddOns)
	if not okCount or type(count) ~= "number" then return nil end
	local character = CurrentCharacter()
	for i = 1, count do
		local ok, folder, _, _, loadable, reason = pcall(api.GetAddOnInfo, i)
		if ok and type(folder) == "string" and StoreOf(folder) then
			local loaded = type(api.IsAddOnLoaded) == "function" and select(2, pcall(api.IsAddOnLoaded, folder))
			local disabled = false
			if loaded ~= true and type(api.GetAddOnEnableState) == "function" then
				local okState, state = pcall(api.GetAddOnEnableState, folder, character)
				if okState and state == 0 then disabled = true end
			end
			if loaded ~= true and not disabled then
				if type(api.IsAddOnLoadable) == "function" then
					local okLoad, canLoad, loadReason = pcall(api.IsAddOnLoadable, folder, character)
					if okLoad then loadable, reason = canLoad, loadReason end
				end
				if not loadable and type(reason) == "string" and reason ~= ""
					and reason ~= "DISABLED" and reason ~= "DEMAND_LOADED" then
					return folder, reason
				end
			end
		end
	end
	return nil
end

--- The pre-rename table, if there is one worth taking and nothing already here.
---
--- An EXISTING GuildKeeperDB always wins, however empty the old one looks. The
--- alternative -- preferring the older table -- would mean a player who ran the
--- renamed addon once, then briefly reinstalled the old one, would have the new
--- data overwritten by the stale copy on the next login.
---
--- Only when the store is GuildKeeperDB (GuildKeeper's folder named it): GuildCrierDB is declared in
--- GuildKeeper's .toc, beside it, and was always the full addon's.
local function Inherited(store)
	if store ~= "GuildKeeperDB" then return nil end
	if type(GuildCrierDB) ~= "table" or next(GuildCrierDB) == nil then return nil end
	if type(GuildKeeperDB) == "table" and next(GuildKeeperDB) ~= nil then return nil end
	return GuildCrierDB
end

local coreLoaded = false   -- this folder's own ADDON_LOADED has passed (and the restart proof held)
local started = false      -- a store was chosen and loaded (or refused): once per session


--- Loads `store` and starts the modules: the body every GuildKeeper ran at its own ADDON_LOADED.
--- `host` is the folder that named the store (nil when the store starts at PLAYER_LOGIN).
local function Start(store, host)
	if started then return end
	started = true
	GK.store = store
	GK.host = host
	-- Every install is GuildKeeper (the fat core, 2026-11-28): the words and the chat prefix say so.
	GK.SetBrand("GuildKeeper")

	local inherited = Inherited(store)

	-- WAS THERE ANYTHING AT ALL? Recorded before the load, because Schema.Load
	-- returns a usable database either way and there is no telling afterwards
	-- whether it was built from something or from nothing.
	--
	-- This exists because of a near-miss. Saved variables live in a file named
	-- after the ADDON FOLDER -- WTF/Account/<acc>/SavedVariables/<AddOn>.lua --
	-- not after the variable, so renaming the addon orphans the file outright:
	-- the client looks for GuildKeeper.lua, does not find it, and GuildCrierDB
	-- is never even defined. Declaring the old variable in the .toc is
	-- necessary and NOT sufficient, and the failure is completely silent -- a
	-- factory-fresh addon that looks like a clean install.
	--
	-- The addon cannot read the filesystem and so cannot detect that. What it
	-- can do is refuse to start from nothing quietly, which turns an invisible
	-- reset into a line the player can question.
	local saved = rawget(_G, store)
	local fromNothing = (inherited == nil) and (type(saved) ~= "table" or next(saved) == nil)

	local db = GK.Schema.Load(inherited or saved)

	if not db then
		-- Schema.Load refused: the saved data comes from a newer GuildKeeper
		-- and was deliberately left untouched. Running against defaults would
		-- write this session's shape over that data at logout and destroy
		-- exactly what the refusal was protecting, so the addon stays inert.
		--
		-- GuildCrierDB is deliberately NOT cleared here. See above.
		GK.inert = true
		-- The members are told so they can say why they did not start (2.9.0). `GK.Members` is
		-- nil only under a stale .toc that lacks its file, which needs a full restart anyway.
		if GK.Members then GK.Members.Ready() end
		return
	end

	rawset(_G, store, db)   -- the store's own saved variable, declared in its folder's .toc
	GK.db = db

	if inherited then
		-- Only now. The data is in the new global and has survived migration.
		GuildCrierDB = nil
		GK.inheritedFrom = "GuildCrierDB"
	else
		GK.startedEmpty = fromNothing
	end

	GK.RunPhase("OnInit", db)

	-- The suite's members start now, on their own ADDON_LOADED or, for a member whose files
	-- load with the core's, here, after the core's own modules (2.9.0).
	if GK.Members then GK.Members.Ready() end
end

GK.Lifecycle.ADDON_LOADED = function(name)
	if name ~= ADDON then
		-- A folder built on the core that names a store (GuildKeeper): its files have run, so the store loads now.
		if coreLoaded and not started and not GK.inert then
			local store = StoreOf(name)
			if store then Start(store, name) end
		end
		-- A part in its own folder (Recruiter, Roster: 3.0.0) declared its modules with GK.NewModule after
		-- the core's OnInit had run; they start now, on their own folder's load, before its members do.
		if GK.db and not GK.inert then GK.CatchUp() end
		-- another folder's load is the registry's business: a member's folder finishing starts its members
		if GK.Members then GK.Members.AddonLoaded(name) end
		return
	end
	if initialised then return end
	initialised = true

	-- A STALE .toc (suite plan 1.2.9, enforced from 2.10.0). The client reads a .toc's file list at game
	-- start and /reload does not re-read it, so after an update that added a file the session can hold the
	-- new files and not the new list. Core/Manifest.lua is the baked list: without it GK.Manifest is nil,
	-- and with it a file the list names that never ran (each stamps its own path into GK.Loaded) is a
	-- session that did not load this release. Either way the addon stays inert, says a full restart is
	-- needed, and touches nothing: this runs before Schema.Load and OnInit.
	-- The 2.9.0 probe (meta.tocProbe) was meant to learn whether a /reload re-reads the list; no probe
	-- answer has been recorded, so the safe reading is kept: every mismatch asks for a full restart.
	if not GK.Manifest or #GK.Stale() > 0 then
		GK.inert = true
		GK.Warn(L["STALE_TOC"])
		if GK.Members then GK.Members.Ready() end
		return
	end

	coreLoaded = true
	-- The store loads when a folder that names one has loaded, or at PLAYER_LOGIN (above).
end

--- THE LOGIN RECORD (2.9.0, suite plan 1.2.9): when this login happened and which stamped files ran.
--- Recorded, not enforced; the saved file is what the release's count check reads.
local function RecordLogin(db)
	if type(db.meta) ~= "table" then db.meta = {} end
	local ran = {}
	for i, path in ipairs(GK.Loaded) do ran[i] = path end
	db.meta.loginAt = GK.Now()
	db.meta.loadedManifest = ran
end

--- THE RELOAD PROBE (record only): the first PLAYER_ENTERING_WORLD of a session notes whether it was a
--- /reload and which of the baked manifest's required files did not run. After an update that added a file,
--- a reload that still lists it as missing shows the client does not re-read the .toc file list there.
local probed = false
GK.Lifecycle.PLAYER_ENTERING_WORLD = function(isInitialLogin, isReloadingUi)
	-- A rank macro left loaded by the session before is emptied on a first login or a /reload, inert
	-- core or not (plan 1.3.5); a zone change does nothing. A failure here must not stop the probe.
	if GK.Macro and GK.Macro.LoginCheck then
		local ok, err = pcall(GK.Macro.LoginCheck, isInitialLogin, isReloadingUi)
		if not ok then GK.Warn(L["ERR_MODULE"], "Macro", "LoginCheck", tostring(err)) end
	end
	if probed or GK.inert or not GK.db or not GK.Manifest then return end
	probed = true
	local missing = GK.Stale()
	if type(GK.db.meta) ~= "table" then GK.db.meta = {} end
	GK.db.meta.tocProbe = {
		at = GK.Now(),
		reload = isReloadingUi == true,
		baked = #GK.Manifest.files,
		ran = #GK.Loaded,
		missing = missing,
	}
end

GK.Lifecycle.PLAYER_LOGIN = function()
	-- No folder named the store: it starts now (an officer's install), unless a folder that names it is switched
	-- on and failed to load, when the core stays off rather than start on data that is not his.
	if coreLoaded and not started and not GK.inert then
		local failed, reason = HostThatFailed()
		if failed then
			GK.inert = true
			GK.Warn(L["HOST_DID_NOT_LOAD"], failed, reason, failed)
			if GK.Members then GK.Members.Ready() end
		else
			Start(GK.SAVED or "GuildKeeperDB", nil)
		end
	end
	if GK.inert or not GK.db then return end

	RecordLogin(GK.db)

	GK.CatchUp()   -- a module declared after OnInit whose folder sent no ADDON_LOADED of its own
	GK.RunPhase("OnEnable")
	if GK.Members then GK.Members.Enable() end

	GK.Print(L["LOADED"], GK.version)

	-- Said out loud, once, on the login it happens. A rename that moves a
	-- player's data silently is indistinguishable from one that lost it, and
	-- the player has no way to check: the old file is still on disk and still
	-- looks intact. Naming the old variable is what makes it verifiable.
	if GK.inheritedFrom then
		GK.Print(L["ADOPTED"], GK.inheritedFrom)
	elseif GK.startedEmpty then
		-- Correct and unremarkable on a genuine first run. On an upgrade it is
		-- the alarm: it means the saved-variables file was not carried over and
		-- the player still has one chance to put it back before logout writes
		-- an empty database over the old one.
		GK.Print(L["STARTED_EMPTY"])
	end

	if GK.IsLocaleUnreviewed() then
		GK.Print(L["LOCALE_UNREVIEWED"], GK.clientLocale)
	end
end
