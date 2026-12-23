select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/Settings.lua" -- stamp
-- Settings.lua
-- Layer: UI. The options panel.
--
-- Built on retail's own Settings API rather than AceConfig (REQUIREMENTS P4),
-- so options live where players expect to find them and look like every other
-- addon's.
--
-- The important structural point: this file declares WHICH settings appear and
-- in what order. It does NOT decide what is valid -- Data/Config.lua does, and
-- it refuses bad values regardless of who is writing them. A rule enforced
-- only here would be one a slash command or a migration walks straight past,
-- which is why §11b.1 puts prevention in the store. This panel surfaces the
-- store's refusals; it does not duplicate them.

local ADDON, GK = ...
local L = GK.L

local Panel = GK.NewModule("Settings")

local categoryID

-- ---------------------------------------------------------------------------
-- Binding
-- ---------------------------------------------------------------------------

--- Bridges one Config path to one Settings control.
---
--- The setter deliberately re-reads on refusal. If the store rejects a value
--- -- an invariant violation, say -- the control must snap back to reality
--- rather than displaying a number the addon is not using.
local function Bind(category, path, kind, label, tooltip, options)
	local after = type(options) == "table" and options.after or nil
	local Settings = _G.Settings
	if not Settings or not Settings.RegisterProxySetting then return nil end

	local variable = "GuildKeeper_" .. path:gsub("%.", "_")
	local default = GK.Schema.DEFAULTS
	for segment in path:gmatch("[^.]+") do
		default = default and default[segment]
	end

	local setting = Settings.RegisterProxySetting(
		category, variable, kind, label, default,
		function() return GK.Config.Get(path) end,
		function(value)
			local ok, reason = GK.Config.Set(path, value)
			if not ok and reason then
				GK.Warn(reason)
			end
			if after then after() end
		end)

	return setting
end

--- Attaches a value readout to a slider.
---
--- The CURRENT value only. Blizzard's own sliders do not label their
--- endpoints, and this panel sits directly beneath theirs -- matching the
--- surrounding interface beats adding information to it. The track's ends are
--- also the least useful thing on the control: the number under your hand is
--- what you came to read.
---
--- `formatter` may return any string, which is what lets 0 read as "automatic"
--- rather than as level zero.
local function WithReadout(options, formatter)
	local mixin = _G.MinimalSliderWithSteppersMixin
	local Label = mixin and mixin.Label
	if not options or not options.SetLabelFormatter or not Label or not Label.Right then
		return options
	end

	local ok = pcall(options.SetLabelFormatter, options, Label.Right, formatter)
	if not ok then GK.Debug("slider readout unavailable") end
	return options
end

--- Bridges a Config path whose rule is a `oneOf` to a dropdown.
---
--- The option list is built from the rule itself rather than restated here, so
--- adding a value in Data/Config.lua cannot leave the control offering the old
--- set. Labels are looked up per value; a value with no string shows its raw
--- token rather than a locale key, which is ugly but readable, and readable
--- beats "OPT_ROTATION_HOURLY" in front of a stranger.
---
--- Every widget call is guarded. Dropdown construction is the part of the
--- Settings API most likely to be restructured, and losing the whole panel to
--- it would take every other control with it.
local function BindChoice(category, path, label, tooltip, labelKey, options)
	local Settings = _G.Settings
	if not Settings or not Settings.CreateDropdown then return end

	local rule = GK.Config.RULES[path]
	if not rule or not rule.oneOf then return end

	local setting = Bind(category, path, Settings.VarType.String, label, tooltip, options)
	if not setting then return end

	local function Options()
		local container = Settings.CreateControlTextContainer()
		for i = 1, #rule.oneOf do
			local value = rule.oneOf[i]
			local key = labelKey .. "_" .. value:upper()
			local text = L[key]
			container:Add(value, (text ~= key) and text or value)
		end
		return container:GetData()
	end

	local ok, init = pcall(Settings.CreateDropdown, category, setting, Options, tooltip)
	if not ok then
		GK.Debug("dropdown for %s could not be created", path)
		return nil
	end
	return init
end

--- Greys a native settings row out while the switches it depends on are off, and indents it under its parent,
--- as the game nests its own (core 3.0.1). The guild lead, 2026-11-27: "it seems like if this is unchecked the
--- other ones should be disabled". `child` and `parent` are the initializers Settings.Create* returned;
--- `paths` the Config paths that must all be on (the parent's own, and any above it: a grandchild names
--- both, so it never reads as live under a switch that is off).
---
--- SetParentInitializer is the client's (SettingsListElementInitializer); guarded, because a build without it
--- should lose only the nesting, never the row. True when the client took it.
local nested = { taken = 0, refused = 0 }
--- How many rows the client nested, and how many it could not (the suite and the simulator read it).
function Panel.Nesting() return nested.taken, nested.refused end

local function DependsOn(child, parent, paths)
	if not (child and parent and type(child.SetParentInitializer) == "function") then
		nested.refused = nested.refused + 1
		return false
	end
	local function On()
		for _, path in ipairs(paths) do
			if not GK.Config.Get(path) then return false end
		end
		return true
	end
	local ok = pcall(child.SetParentInitializer, child, parent, On)
	if ok then nested.taken = nested.taken + 1 else nested.refused = nested.refused + 1 end
	return ok and true or false
end


-- ---------------------------------------------------------------------------
-- Contributions (3.0.0)
-- ---------------------------------------------------------------------------
-- Recruiting and Roster load from their own folders and add their sections here; the core adds its
-- own two below. The order slots keep the sidebar as it was when every section lived in this file:
-- templates 10, search 20, tracking 40, roster 50, memory 60, interface 70.
local sections = {}
local overview = {}

--- Adds a section of the panel: `label` is a locale key, `build(category)` makes its controls.
--- `opts` (optional): `{ group = "key", subOrder = N, header = "LOCALE_KEY", capability = "name", addon = "Folder" }`.
--- `capability` or `addon` says whose section it is, so it is listed under that addon's own name (Panel.OwnerOf).
--- Sections sharing a `group` merge into one sidebar subcategory when more than one contributes,
--- ordered by `subOrder` with each contributor's `header` shown above its controls; a solo
--- contributor renders under its own `label` with no redundant header.
function Panel.AddSection(order, label, build, opts)
	if type(build) ~= "function" then return end
	opts = type(opts) == "table" and opts or nil
	local slot = tonumber(order) or 1000
	sections[#sections + 1] = {
		order = slot,
		label = label,
		build = build,
		group = opts and opts.group or nil,
		subOrder = opts and tonumber(opts.subOrder) or slot,
		header = opts and opts.header or nil,
		capability = opts and opts.capability or nil,
		addon = opts and opts.addon or nil,
		seq = #sections + 1,
	}
end

--- Adds a part's paragraph to the panel's first page, the overview (core 3.0.1): `entry` is
--- `{ order = N, title = "LOCALE_KEY", body = "LOCALE_KEY", commands = { "word", ... } }`.
--- Optional (2026-11-30): `body` may be a function returning the key, and `shown` a function that hides the
--- paragraph while it returns false. The page lists only
--- what has been added, so it names exactly the parts that loaded; a command the part does not offer now
--- (Slash.Words) is left out. The core adds its own; it names no part.
function Panel.AddOverview(entry)
	if type(entry) == "table" and type(entry.title) == "string" then
		entry.seq = #overview + 1
		overview[#overview + 1] = entry
	end
end

--- Adds a section header inside a vertical-layout Settings category.
--- Guarded because `CreateSettingsListSectionHeaderInitializer` is a client helper;
--- a build without it loses only the divider heading, never the controls beneath it.
local function AddHeader(category, text)
	local panel = rawget(_G, "SettingsPanel")
	local layout = panel and panel.GetLayout and panel:GetLayout(category)
	local HeaderInit = rawget(_G, "CreateSettingsListSectionHeaderInitializer")
	if not (layout and layout.AddInitializer and HeaderInit) then return end
	local ok, init = pcall(HeaderInit, text)
	if ok and init then pcall(layout.AddInitializer, layout, init) end
end

-- The helpers a part's sections are built with.
Panel.Bind = Bind
Panel.BindChoice = BindChoice
Panel.WithReadout = WithReadout
Panel.AddHeader = AddHeader
Panel.DependsOn = DependsOn

--- A checkbox row bound to `path`, its words `key` and `key_TIP`; returns the row's initializer (or nil).
local function Check(category, path, key, tipKey)
	local Settings = _G.Settings
	local tip = L[tipKey or (key .. "_TIP")]
	local setting = Bind(category, path, Settings.VarType.Boolean, L[key], tip)
	if not setting then return nil end
	return Settings.CreateCheckbox(category, setting, tip)
end
Panel.Check = Check

--- A slider row bound to `path`; returns the row's initializer (or nil).
local function Slider(category, path, key, low, high, step, formatter, tipKey)
	local Settings = _G.Settings
	local tip = L[tipKey or (key .. "_TIP")]
	local setting = Bind(category, path, Settings.VarType.Number, L[key], tip)
	if not (setting and Settings.CreateSlider) then return nil end
	return Settings.CreateSlider(category, setting,
		WithReadout(Settings.CreateSliderOptions(low, high, step), formatter), tip)
end
Panel.Slider = Slider

local function BuildInterface(category)
	-- The guild lead setting (2026-12-21, Data/Lead.lua): account-wide, read when the store loads, so it applies at the
	-- next /reload (its tooltip and the line printed on a change say so). A visible switch, never only a command.
	AddHeader(category, L["OPT_HEADER_LEAD"])
	Check(category, "lead.on", "OPT_LEAD")
	AddHeader(category, L["OPT_SECTION_INTERFACE"])
	Check(category, "ui.minimapButton", "OPT_MINIMAP")
	-- The search bar's two extras live on it, so they are greyed out under it while it is hidden.
	local ticker = Check(category, "ui.ticker", "OPT_TICKER")
	DependsOn(Check(category, "ui.tickerNext", "OPT_TICKER_NEXT"), ticker, { "ui.ticker" })
	DependsOn(Check(category, "ui.tickerTotals", "OPT_TICKER_TOTALS"), ticker, { "ui.ticker" })
	Check(category, "ui.soundOnReply", "OPT_SOUND")
end

local function BuildLedger(category)
	local Settings = _G.Settings
	local recontact = Check(category, "ledger.recontactEnabled", "OPT_RECONTACT")
	-- "1 days" is the kind of small wrongness that makes an interface feel unfinished.
	DependsOn(Slider(category, "ledger.recontactDays", "OPT_RECONTACT_DAYS", 1, 180, 1, function(value)
		if value == 1 then return L["OPT_ONE_DAY"] end
		return format(L["OPT_DAYS"], value)
	end), recontact, { "ledger.recontactEnabled" })

	local presence = Bind(category, "ledger.presenceAware", Settings.VarType.Boolean,
		L["OPT_PRESENCE"], L["OPT_PRESENCE_TIP"])
	if presence then Settings.CreateCheckbox(category, presence, L["OPT_PRESENCE_TIP"]) end

	-- Removed and departed people (2026-12-04, Data/Departures.lua): the switch, how long a removal keeps
	-- someone out (0 for good), and the wait after someone leaves (0 off). The list is its own page.
	local kickBlock = Check(category, "ledger.kickBlock", "OPT_KICK_BLOCK")
	DependsOn(Slider(category, "ledger.kickBlockDays", "OPT_KICK_BLOCK_DAYS", 0, 365, 5, function(value)
		if value == 0 then return L["EXEMPT_PERMANENT"] end
		if value == 1 then return L["OPT_ONE_DAY"] end
		return format(L["OPT_DAYS"], value)
	end), kickBlock, { "ledger.kickBlock" })
	Slider(category, "ledger.quitCooldownDays", "OPT_QUIT_COOLDOWN", 0, 365, 5, function(value)
		if value == 0 then return L["OPT_COOLDOWN_OFF"] end
		if value == 1 then return L["OPT_ONE_DAY"] end
		return format(L["OPT_DAYS"], value)
	end)

	-- §7.3 asked for a configurable cap with a warning attached. The warning
	-- is the tooltip: past this many people the oldest entries shed their
	-- detail, and past the hard cap they are forgotten entirely -- which means
	-- someone could be whispered a second time.
	local cap = Bind(category, "ledger.maxEntries", Settings.VarType.Number,
		L["OPT_LEDGER_CAP"], L["OPT_LEDGER_CAP_TIP"])
	if cap and Settings.CreateSlider then
		-- The range has to contain the DEFAULT, which is 50000. It was 500 to
		-- 20000, so the control opened showing a value it could not represent
		-- and the first drag would have quietly cut the ledger by more than
		-- half -- silently making people re-contactable who are not.
		-- And it starts at the number kept in full (ledger.detailEntries): below that the store refuses every value.
		-- It ends at the most the game can load again, which holds whatever is set (Data/Ledger.lua, SAFE_MAX).
		local most = GK.Ledger.SAFE_MAX
		local low = math.max(1000, math.ceil((GK.Config.Get("ledger.detailEntries") or 0) / 1000) * 1000)
		Settings.CreateSlider(category, cap,
			WithReadout(Settings.CreateSliderOptions(math.min(low, most - 1000), most, 1000),
				function(value) return format(L["OPT_PEOPLE"], value) end),
			L["OPT_LEDGER_CAP_TIP"])
	end
end

-- The core's own two sections, added when the panel is built (nothing runs at a file's top level).
-- `BuildLedger` joins the "tracking" group at subOrder 20: alone (BoL_Core without any recruiting
-- part) it renders as History with no extra header; with another contributor at an earlier subOrder
-- both merge cleanly into one subcategory with section headers.
local coreSections = false
local function AddCoreSections()
	if coreSections then return end
	coreSections = true
	Panel.AddSection(60, "OPT_SECTION_MEMORY", BuildLedger, {
		group = "tracking",
		subOrder = 20,
		header = "OPT_HEADER_HISTORY",
	})
	Panel.AddSection(70, "OPT_SECTION_INTERFACE", BuildInterface)
end

-- ---------------------------------------------------------------------------
-- Owners: every page under the name of the addon that brings it (2026-12-01)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-12-01, looking at seventeen pages under one GuildKeeper entry: "can these be grouped by
-- addon name where core is just "GuildKeeper"." The game's AddOns list is two levels deep (an addon's entry and
-- the pages under it), so each plugin gets an entry of its own, named as its .toc names it, and holds the pages of
-- the features it switches on. GuildKeeper keeps its own pages and the ones two plugins share (a capability another
-- one brings with it: the roster's rules and settings are Kicker's and Promoter's alike). A plugin that is not
-- loaded switched nothing on, so it has no entry; one with no page of its own (Kicker, Promoter) has none either.
-- The core names no plugin (the boundary rule core-never-names-a-member): who owns what is read from who switched
-- what on (GK.CapabilityState), and which plugin is private from its .toc (## X-GuildKeeper-Private).

local function CoreFolder() return GK.FOLDER or "GuildKeeper" end

--- Capabilities another capability brings with it (messages, roster): shared, so GuildKeeper's. Not counted: what the
--- guild lead setting brings (lead brings every feature, and each keeps the entry of the plugin that switches it on).
local function Shared(capability)
	for name, brings in pairs(GK.CAPABILITIES or {}) do
		if name == "lead" then brings = {} end
		for _, other in ipairs(brings) do
			if other == capability then return true end
		end
	end
	return false
end

--- folder -> how many capabilities it switched on (its own and the ones they brought), this session.
local function Activations()
	local count = {}
	for _, state in pairs(GK.CapabilityState and GK.CapabilityState() or {}) do
		for _, who in ipairs(state.by or {}) do count[who.folder] = (count[who.folder] or 0) + 1 end
	end
	count[CoreFolder()] = nil
	return count
end

local function Metadata(folder, field)
	local Addon = GK.Lib and GK.Lib.Addon
	if not (Addon and Addon.Metadata) then return nil end
	local ok, value = pcall(Addon.Metadata, folder, field)
	return ok and value or nil
end

local function Private(folder) return tonumber(Metadata(folder, "X-GuildKeeper-Private")) == 1 end

--- The folder whose entry a contribution is listed under: its `addon` when it names one; for a `capability`, the
--- most particular plugin that switched it on (the one that switched on the fewest capabilities; ties by name); GuildKeeper for a shared capability, for one nobody else
--- switched on, and for a contribution that names neither.
function Panel.OwnerOf(record)
	local core = CoreFolder()
	if type(record) ~= "table" then return core end
	if type(record.addon) == "string" and record.addon ~= "" then return record.addon end
	local capability = record.capability
	if type(capability) ~= "string" or Shared(capability) then return core end
	local state = GK.CapabilityState and GK.CapabilityState()[capability]
	local count = Activations()
	local best
	for _, who in ipairs(state and state.by or {}) do
		local folder = who.folder
		if count[folder] then   -- Activations() never counts the core
			if not best or count[folder] < count[best] or (count[folder] == count[best] and folder < best) then
				best = folder
			end
		end
	end
	return best or core
end

--- The name an addon's entry has in the sidebar: GuildKeeper's is the addon's name, a plugin's its .toc ## Title
--- (GuildKeeper_Recruiter's is "GuildKeeper Recruiter"), or its folder's name with spaces where there is none.
function Panel.GroupTitle(folder)
	if folder == nil or folder == CoreFolder() then return L["ADDON_NAME"] end
	local title = Metadata(folder, "Title")
	if type(title) == "string" and title ~= "" and not title:find("|", 1, true) then return title end
	return (tostring(folder):gsub("_", " "))
end

--- Whether two features' pages are listed under the same addon's entry now.
function Panel.SameOwner(a, b)
	return Panel.OwnerOf({ capability = a }) == Panel.OwnerOf({ capability = b })
end

--- The order the plugins' entries are registered and listed in: by name, a private plugin (the guild lead's own)
--- last.
local function PartOrder(a, b)
	local pa, pb = Private(a), Private(b)
	if pa ~= pb then return pb end
	return a < b
end

--- The plugins loaded this session, in order: { folder, title } each.
function Panel.Parts()
	local folders = {}
	for folder in pairs(Activations()) do folders[#folders + 1] = folder end
	table.sort(folders, PartOrder)
	local out = {}
	for i, folder in ipairs(folders) do out[i] = { folder = folder, title = Panel.GroupTitle(folder) } end
	return out
end

--- The GuildKeeper plugins installed but not loaded (switched off, or out of date), by title: every folder the
--- client lists with this core's ## X-GuildKeeper-Core and no feature switched on, a private one never.
function Panel.NotLoaded()
	local api = rawget(_G, "C_AddOns")
	if type(api) ~= "table" or type(api.GetNumAddOns) ~= "function" or type(api.GetAddOnInfo) ~= "function" then
		return {}
	end
	local okCount, n = pcall(api.GetNumAddOns)
	if not okCount or type(n) ~= "number" then return {} end
	local on, core, folders = Activations(), CoreFolder(), {}
	for i = 1, n do
		local ok, folder = pcall(api.GetAddOnInfo, i)
		if ok and type(folder) == "string" and folder ~= core and not on[folder]
			and Metadata(folder, "X-GuildKeeper-Core") ~= nil and not Private(folder) then
			folders[#folders + 1] = folder
		end
	end
	table.sort(folders)
	local out = {}
	for i, folder in ipairs(folders) do out[i] = Panel.GroupTitle(folder) end
	return out
end

-- ---------------------------------------------------------------------------
-- The About page: GuildKeeper's own entry (core 3.0.1, Blades of Law 2026-12-01)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-11-27, clicking the panel's own entry: "when i click the main settings header i see this
-- screen i didnt realize exists. can you make this screen information only - and whatever these settings are
-- need their own tab". So the entry is a page that says what is installed and how to start; its switches are a
-- section of their own. And on 2026-12-01: "I need BoL branding somewhere in GuildKeeper too. Maybe an about
-- section. And the logo ... our discord link should be in there too to copy." So GuildKeeper's entry is also its
-- About page: the guild's crest, who made it, and the Discord invite in a box that selects itself for copying.
-- That box and its button are the page's only controls, and neither changes a setting. Each plugin's entry is a
-- page of the same kind with that plugin's own paragraph (Panel.PartPage).

local OVERVIEW_WIDTH, OVERVIEW_HEIGHT = 620, 560
local LOGO_SIZE = 96
local SCROLL_BAR = 22   -- the room beside the About page's paragraphs for their scroll bar
local LOGO_TEXTURE = "Interface\\AddOns\\GuildKeeper\\Media\\BoLLogo"
-- The guild's Discord invite is NOT written in the core: the core ships to everyone, and the packager refuses a public
-- zip holding a Discord invite (the guild lead's own, Tests/cs/Checks/Package.cs). It is a saved setting,
-- lead.discordInvite, carried once from the retired GuildKeeper_GM (Data/Lead.lua); without one the About page has the
-- crest and the credits and no invite box.
--- The invite this install holds, or nil.
local function Invite()
	return GK.Lead and GK.Lead.Invite() or nil
end
Panel.Invite = Invite
local overviewPage, overviewWidgets
local partPages = {}   -- folder -> { page, widgets }

--- The core's own paragraph: what every install has.
local coreOverview = false
local function AddCoreOverview()
	if coreOverview then return end
	coreOverview = true
	Panel.AddOverview({ order = 100, title = "OVERVIEW_CORE_TITLE", body = "OVERVIEW_CORE_BODY",
		commands = { "config", "watch", "kicked", "share", "diag" } })
end

--- The paragraphs under `folder`'s entry (GuildKeeper's when nil), in order, each with only the commands offered
--- now. `all` lists every paragraph, whoever's entry it is under.
function Panel.OverviewEntries(folder, all)
	AddCoreOverview()
	folder = folder or CoreFolder()
	local offered = {}
	local Slash = GK.SlashCommands
	for _, word in ipairs(Slash and Slash.Words and Slash.Words() or {}) do offered[word] = true end
	local list = {}
	for _, e in ipairs(overview) do
		if all or Panel.OwnerOf(e) == folder then list[#list + 1] = e end
	end
	table.sort(list, function(a, b)
		if (a.order or 1000) ~= (b.order or 1000) then return (a.order or 1000) < (b.order or 1000) end
		return a.seq < b.seq
	end)
	local out = {}
	for _, e in ipairs(list) do
		-- `shown` and a `body` that is a function (2026-11-30): a part's paragraph can depend on what else is on,
		-- asked when the page is drawn, so a feature switched on later in the load still reads right.
		if e.shown == nil or e.shown() then
			local words = {}
			for _, word in ipairs(e.commands or {}) do
				if offered[word] then words[#words + 1] = word end
			end
			local body = e.body
			if type(body) == "function" then body = body() end
			out[#out + 1] = { title = L[e.title], body = body and L[body] or nil, commands = words }
		end
	end
	return out
end

--- "/bol queue · /bol stats", in the command this install answers to.
local function CommandLine(words)
	local Slash = GK.SlashCommands
	local command = Slash and Slash.Command and Slash.Command() or "/gkeeper"
	local out = {}
	for _, word in ipairs(words) do out[#out + 1] = command .. " " .. word end
	return table.concat(out, "  ·  ")
end

local function SlashCommand()
	return (GK.SlashCommands and GK.SlashCommands.Command and GK.SlashCommands.Command()) or "/gkeeper"
end

--- The line under the crest: the version and the addons that loaded, by their entries' names.
function Panel.OverviewSummary()
	local names = { Panel.GroupTitle(CoreFolder()) }
	for _, part in ipairs(Panel.Parts()) do names[#names + 1] = part.title end
	return format(L["OVERVIEW_VERSION"], tostring(GK.version or "?"), table.concat(names, ", "))
end

--- The plugins that are not loaded, by name ("" when every one is).
function Panel.NotLoadedLine()
	local names = Panel.NotLoaded()
	return #names > 0 and format(L["ABOUT_NOT_LOADED"], table.concat(names, ", ")) or ""
end

local function PageWidth(page)
	local pw = page.GetWidth and page:GetWidth() or 0
	return math.max(300, (type(pw) == "number" and pw > 0 and pw or OVERVIEW_WIDTH) - 28)
end

--- Lays the paragraphs out under `anchor`, reusing the page's blocks. Returns the height they take.
local function FillBlocks(page, w, entries, anchor, width)
	local Style = GK.Style
	local height = 0
	local function Tall(fs) return tonumber(fs.GetStringHeight and fs:GetStringHeight()) or 0 end
	for i, e in ipairs(entries) do
		local block = w.blocks[i]
		if not block then
			block = {
				title = Style.SectionHeader(page, ""),
				body = Style.Text(page, "BODY"),
				commands = Style.Text(page, "HINT"),
			}
			block.body:SetWordWrap(true)
			block.commands:SetWordWrap(true)
			w.blocks[i] = block
		end
		block.title:ClearAllPoints()
		block.title:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -8)
		block.title:SetWidth(width)
		block.title:SetText(e.title)
		block.body:SetWidth(width)
		block.commands:SetWidth(width)
		block.body:ClearAllPoints()
		block.body:SetPoint("TOPLEFT", block.title, "BOTTOMLEFT", 0, -3)
		block.body:SetText(e.body or "")
		block.commands:ClearAllPoints()
		block.commands:SetPoint("TOPLEFT", block.body, "BOTTOMLEFT", 0, -2)
		block.commands:SetText(#e.commands > 0 and CommandLine(e.commands) or "")
		for _, fs in pairs(block) do fs:Show() end
		height = height + 8 + Tall(block.title) + 3 + Tall(block.body) + 2 + Tall(block.commands)
		anchor = block.commands
	end
	for i = #entries + 1, #w.blocks do
		for _, fs in pairs(w.blocks[i]) do fs:Hide() end
	end
	return height
end

--- Draws the About page's text again: built once, filled on every show (what loaded is read when it is drawn).
local function FillOverview()
	local w = overviewWidgets
	if not w then return end
	local width = PageWidth(overviewPage)
	local beside = math.max(200, width - LOGO_SIZE - 14)
	w.crest:SetWidth(beside)
	w.crafted:SetWidth(beside)
	w.summary:SetWidth(beside)
	w.notLoaded:SetWidth(beside)
	w.start:SetWidth(width)
	w.crest:SetText(L["ABOUT_GUILD"])
	w.crafted:SetText(L["ABOUT_CRAFTED"])
	w.summary:SetText(Panel.OverviewSummary())
	w.notLoaded:SetText(Panel.NotLoadedLine())
	-- the invite's four widgets only where this install was given one; the start line moves up under the crest
	local invite = Invite()
	for _, x in ipairs({ w.discordLabel, w.discord, w.copy, w.copyHint }) do
		if invite then x:Show() else x:Hide() end
	end
	w.start:ClearAllPoints()
	if invite then
		w.discordLabel:SetText(L["ABOUT_DISCORD"])
		if not (w.discord.HasFocus and w.discord:HasFocus()) then w.discord:SetText(invite) end
		w.start:SetPoint("TOPLEFT", w.copyHint, "BOTTOMLEFT", 0, -10)
	else
		w.start:SetPoint("TOPLEFT", w.logo, "BOTTOMLEFT", 0, -12)
	end
	w.start:SetText(format(L["OVERVIEW_START"], SlashCommand()))
	-- the paragraphs scroll: in guild lead mode every feature without its own plugin is described on this page
	width = width - SCROLL_BAR
	w.body:SetWidth(width)
	w.body:SetHeight(math.max(1, FillBlocks(w.body, w, Panel.OverviewEntries(CoreFolder()), w.top, width) + 4))
	if w.scroll.UpdateScrollChildRect then w.scroll:UpdateScrollChildRect() end
end

--- Selects the whole invite in its box, focused, so one Cmd+C or Ctrl+C copies it. The game gives an addon no way
--- to write the clipboard itself, so the button says which keys finish the copy rather than claiming it copied.
function Panel.SelectDiscord()
	local w = overviewWidgets
	local invite = Invite()
	if not (w and invite) then return false end
	local box = w.discord
	box:SetText(invite)
	box:SetFocus()
	box:HighlightText()
	w.copyHint:SetText(format(L["ABOUT_COPY_HINT"], (GK.CopyPasteKeys())))
	return true
end

--- The invite's box: one line, the link only, selected whenever it is focused. Typing cannot change it (a change
--- the player made puts the link back, selected), and Escape or Enter lets go of the keyboard.
local function DiscordBox(page)
	local box = GK.CreateFrame("EditBox", "GuildKeeperOverviewDiscord", page, "InputBoxTemplate")
	box:SetSize(250, 22)
	box:SetAutoFocus(false)
	if box.SetMultiLine then box:SetMultiLine(false) end
	if box.SetMaxLetters then box:SetMaxLetters(0) end
	GK.Style.Apply(box, "INPUT")
	box:SetText(Invite() or "")
	if box.SetCursorPosition then box:SetCursorPosition(0) end
	box:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
	-- A click focuses the box and THEN puts the cursor where the mouse landed, which clears the selection the focus
	-- made: selected again when the button comes up, so a click on the link leaves all of it selected.
	box:SetScript("OnMouseUp", function(self)
		if self:HasFocus() then self:HighlightText() end
	end)
	box:SetScript("OnEditFocusLost", function(self)
		self:HighlightText(0, 0)
		if self.SetCursorPosition then self:SetCursorPosition(0) end
	end)
	box:SetScript("OnTextChanged", function(self, userInput)
		local invite = Invite() or ""
		if userInput and self:GetText() ~= invite then
			self:SetText(invite)
			self:HighlightText()
		end
	end)
	box:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
	box:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	return box
end

--- GuildKeeper's own entry: the About page, built on first ask.
function Panel.OverviewPage()
	if overviewPage then return overviewPage end
	local Style = GK.Style
	overviewPage = GK.CanvasPage("GuildKeeperOverview", OVERVIEW_WIDTH, OVERVIEW_HEIGHT, L["ADDON_NAME"])
	local top = overviewPage.contentTop

	local logo = overviewPage:CreateTexture(nil, "ARTWORK")
	logo:SetSize(LOGO_SIZE, LOGO_SIZE)
	logo:SetPoint("TOPLEFT", overviewPage, "TOPLEFT", 14, top)
	logo:SetTexture(LOGO_TEXTURE)

	local crest = Style.SectionHeader(overviewPage, "")
	crest:SetPoint("TOPLEFT", logo, "TOPRIGHT", 14, -2)
	local crafted = Style.Text(overviewPage, "BODY")
	crafted:SetPoint("TOPLEFT", crest, "BOTTOMLEFT", 0, -4)
	crafted:SetWordWrap(true)
	local summary = Style.Text(overviewPage, "HINT")
	summary:SetPoint("TOPLEFT", crafted, "BOTTOMLEFT", 0, -6)
	summary:SetWordWrap(true)
	local notLoaded = Style.Text(overviewPage, "HINT")
	notLoaded:SetPoint("TOPLEFT", summary, "BOTTOMLEFT", 0, -2)
	notLoaded:SetWordWrap(true)

	local discordLabel = Style.Text(overviewPage, "LABEL")
	discordLabel:SetPoint("TOPLEFT", logo, "BOTTOMLEFT", 0, -12)
	local discord = DiscordBox(overviewPage)
	-- InputBoxTemplate draws its left cap 5 pixels outside the box: indented so the cap lines up with the text above
	discord:SetPoint("TOPLEFT", discordLabel, "BOTTOMLEFT", 6, -4)
	local copy = GK.CreateFrame("Button", "GuildKeeperOverviewDiscordCopy", overviewPage, "UIPanelButtonTemplate")
	copy:SetSize(120, 22)
	copy:SetText(L["ABOUT_COPY"])
	local fs = copy.GetFontString and copy:GetFontString()
	local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
	copy:SetWidth(math.max(120, math.ceil((tonumber(sw) or 0) + 20)))
	copy:SetPoint("LEFT", discord, "RIGHT", 8, 0)
	copy:SetScript("OnClick", function() Panel.SelectDiscord() end)
	local copyHint = Style.Text(overviewPage, "HINT")
	copyHint:SetPoint("TOPLEFT", discord, "BOTTOMLEFT", -6, -4)
	copyHint:SetPoint("RIGHT", overviewPage, "RIGHT", -14, 0)
	copyHint:SetWordWrap(true)
	copyHint:SetText(format(L["ABOUT_COPY_TIP"], (GK.CopyPasteKeys())))

	local start = Style.Text(overviewPage, "BODY")
	start:SetWordWrap(true)   -- placed by FillOverview: under the invite, or under the crest without one
	local scroll = GK.CreateFrame("ScrollFrame", nil, overviewPage, "UIPanelScrollFrameTemplate")
	scroll.scrollBarHideable = true   -- the template hides its bar while everything fits
	scroll:SetPoint("TOPLEFT", start, "BOTTOMLEFT", 0, -2)
	scroll:SetPoint("BOTTOMRIGHT", overviewPage, "BOTTOMRIGHT", -36, 12)
	local body = CreateFrame("Frame", nil, scroll)
	body:SetSize(OVERVIEW_WIDTH - 28 - SCROLL_BAR, 10)
	scroll:SetScrollChild(body)
	local bodyTop = CreateFrame("Frame", nil, body)
	bodyTop:SetSize(1, 1)
	bodyTop:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
	overviewWidgets = { page = overviewPage, scroll = scroll, body = body, top = bodyTop, logo = logo, crest = crest, crafted = crafted, summary = summary,
		notLoaded = notLoaded, discordLabel = discordLabel, discord = discord, copy = copy, copyHint = copyHint,
		start = start, blocks = {} }
	overviewPage:SetScript("OnShow", FillOverview)
	overviewPage:SetScript("OnSizeChanged", FillOverview)
	FillOverview()
	return overviewPage
end

--- The About page's widgets, for the suite and the simulator.
function Panel.OverviewWidgets()
	Panel.OverviewPage()
	FillOverview()
	return overviewWidgets
end

--- Draws a plugin's entry page again.
local function FillPart(folder)
	local rec = partPages[folder]
	if not rec then return end
	local page, w = rec.page, rec.widgets
	local width = PageWidth(page)
	w.summary:SetWidth(width)
	w.start:SetWidth(width)
	w.summary:SetText(format(L["ABOUT_PART_OF"], tostring(GK.version or "?")))
	w.start:SetText(format(L["OVERVIEW_PART_START"], SlashCommand()))
	FillBlocks(page, w, Panel.OverviewEntries(folder), w.start, width)
end

--- A plugin's own entry: its name, that it is part of GuildKeeper, and its paragraph. Information only.
function Panel.PartPage(folder)
	local rec = partPages[folder]
	if rec then return rec.page end
	local Style = GK.Style
	local page = GK.CanvasPage("GuildKeeperPart" .. tostring(folder):gsub("^GuildKeeper_?", ""), OVERVIEW_WIDTH,
		OVERVIEW_HEIGHT, Panel.GroupTitle(folder))
	local summary = Style.Text(page, "HINT")
	summary:SetPoint("TOPLEFT", page, "TOPLEFT", 14, page.contentTop)
	summary:SetWordWrap(true)
	local start = Style.Text(page, "BODY")
	start:SetPoint("TOPLEFT", summary, "BOTTOMLEFT", 0, -10)
	start:SetWordWrap(true)
	rec = { page = page, widgets = { page = page, summary = summary, start = start, blocks = {} } }
	partPages[folder] = rec
	page:SetScript("OnShow", function() FillPart(folder) end)
	page:SetScript("OnSizeChanged", function() FillPart(folder) end)
	FillPart(folder)
	return page
end

--- A plugin's entry page's widgets, for the suite and the simulator.
function Panel.PartWidgets(folder)
	Panel.PartPage(folder)
	FillPart(folder)
	return partPages[folder].widgets
end

-- ---------------------------------------------------------------------------
-- Registration
-- ---------------------------------------------------------------------------

--- True, and said, while in combat: the options window is not opened in a fight (GuildPolls' CANT_OPEN_COMBAT, the
--- Info editor's own guard). Nothing is called; he types it again after the fight.
local function RefusedInCombat()
	if not GK.API.InCombatLockdown() then return false end
	GK.Warn(L["INFO_EDIT_COMBAT"])
	return true
end

function Panel.Open()
	if RefusedInCombat() then return end
	local Settings = _G.Settings
	if Settings and Settings.OpenToCategory and categoryID then
		Settings.OpenToCategory(categoryID)
	else
		GK.Warn(L["OPT_UNAVAILABLE"])
	end
end

--- The editors, as pages of the panel rather than windows over the world.
---
--- A canvas subcategory hands a frame to the settings system and lets it own
--- placement entirely, which is the whole point: three movable windows all
--- anchored near the screen centre opened as a pile, and a third addon's
--- buttons drew through them, because frames at the same strata interleave.
--- Arranging the pile better was never the fix.
---
--- Signature confirmed against Warcraft Wiki's Settings API page:
--- `Settings.RegisterCanvasLayoutSubcategory(parentCategory, frame, name)`.
--- Guarded, because it is not in the set verified against the client source
--- (Guides/AddonDevelopment.md §1g) -- an older or restructured build that
--- lacks it should cost the player those pages, not the whole panel.
-- Each page has an order slot, so the sidebar reads as it did before the parts were split (3.0.0); a
-- part's pages are contributed with Panel.AddPage and the core lists only its own here.
-- GuildKeeper's own pages (the message of the day at 50, the gold ledger at 90, the Discord claims at 110) are
-- added by GuildKeeper/UI/KeeperCommands.lua, in the same slots.
local PAGES = {
	{ key = "watch",     label = "OPT_SECTION_WATCH",     module = "WatchListFrame", order = 100 },
	-- only where recruiting or the roster is on (2026-12-04): the core alone keeps its two pages
	{ key = "departed",  label = "OPT_SECTION_DEPARTED",  module = "DeparturesFrame", order = 101,
		wanted = function() return GK.DepartureSync ~= nil and GK.DepartureSync.Wanted() end },
}

--- Pages a part builds itself, as a function returning { key, label, page } records (Recruiting's message
--- pools: one page each, built from the panels its editor made). Asked when the panel is built.
local pageSources = {}

--- Adds a page of the panel: { key, label (a locale key), module (the module with .Page()), order }, and
--- optionally `capability` or `addon`, whose entry it is listed under (Panel.OwnerOf; GuildKeeper's when neither).
function Panel.AddPage(page)
	if type(page) == "table" and type(page.key) == "string" then PAGES[#PAGES + 1] = page end
end

--- Adds a source of pages, listed before the ordered pages, in the order sources were added. A page it returns may
--- carry its own `capability` or `addon`; `opts` (optional, `{ capability, addon }`) is the default for the rest.
function Panel.AddPages(fn, opts)
	if type(fn) ~= "function" then return end
	opts = type(opts) == "table" and opts or {}
	pageSources[#pageSources + 1] = { fn = fn, capability = opts.capability, addon = opts.addon }
end

local pageIDs = {}

--- What the panel was given, for /gk diag: sections, ordered pages (their keys), page sources and overview
--- paragraphs.
function Panel.Counts()
	local keys = {}
	for i, page in ipairs(PAGES) do keys[i] = page.key end
	return { sections = #sections, pages = #PAGES, keys = keys, sources = #pageSources, overview = #overview }
end

--- Opens the panel to one of the pages above, by key. An addon's own entry opens as "addon:<folder>"
--- ("addon:GuildKeeper_Recruiter"); GuildKeeper's is "overview".
---
--- On `Panel`, the module table. Written as `function Settings.OpenTo` first,
--- which at file scope is not this module at all -- `Settings` is the client's
--- own global, and that would have hung an addon function off Blizzard's table
--- where no leak check would ever see it, because the table already exists.
function Panel.OpenTo(key)
	local api = _G.Settings
	local id = pageIDs[key]
	if not api or not api.OpenToCategory or not id then return false end
	if RefusedInCombat() then return false, "combat" end
	api.OpenToCategory(id)
	return true
end

local function RegisterPage(category, key, label, content, aliases)
	local api = _G.Settings
	if not api or not api.RegisterCanvasLayoutSubcategory or not content then return end
	local ok, sub = pcall(api.RegisterCanvasLayoutSubcategory,
		category, content, label)
	if ok and sub then
		local id = sub.GetID and sub:GetID() or nil
		pageIDs[key] = id
		if type(aliases) == "table" then
			for i = 1, #aliases do pageIDs[aliases[i]] = id end
		end
	end
end

local function CollectSections()
	local groups, list = {}, {}
	for _, section in ipairs(sections) do
		if section.group then
			local g = groups[section.group]
			if not g then
				g = { items = {}, order = section.order, seq = section.seq }
				groups[section.group] = g
				list[#list + 1] = g
			end
			g.items[#g.items + 1] = section
			if section.order < g.order then g.order = section.order end
		else
			list[#list + 1] = { items = { section }, order = section.order, seq = section.seq }
		end
	end
	for _, entry in ipairs(list) do
		table.sort(entry.items, function(a, b)
			if a.subOrder ~= b.subOrder then return a.subOrder < b.subOrder end
			if a.order ~= b.order then return a.order < b.order end
			return a.seq < b.seq
		end)
		entry.label = entry.items[1].label
		-- A merged section is listed under its first contributor's entry: Tracking is Recruiter's with the core's
		-- History under it, and History alone (no recruiting) is GuildKeeper's.
		entry.owner = entry.items[1]
		entry.build = function(target)
			local multi = #entry.items > 1
			for _, item in ipairs(entry.items) do
				if multi and item.header then AddHeader(target, L[item.header]) end
				item.build(target)
			end
		end
	end
	table.sort(list, function(a, b)
		if a.order ~= b.order then return a.order < b.order end
		return a.seq < b.seq
	end)
	return list
end

--- The page a module builds, built when the panel first shows it (round 19, 0.15.22).
---
--- Enabling the addon used to ask every module for its page, which built every page's frames at login (436 frames,
--- 7 to 11 ms in the replay, with their memory), though a member opens one page or two a session or none. The panel is
--- given a plain frame to place instead, and the first time that frame is shown the module is asked for its page,
--- which is hosted in it: the page fills the frame, shows and hides with it, and keeps its own refresh on show. A page
--- its module built earlier (the watch list's editor) is the same page, since a module builds its page once.
--- The settings system's hooks on a canvas are forwarded to the page once there is one.
local function LazyPage(module, label)
	---@type table
	local host = CreateFrame("Frame", nil, nil)
	host.name = label
	host.contentTop = 0
	local page
	local function Build()
		if page then return page end
		local ok, content = pcall(module.Page)
		if not ok then
			GK.Warn(L["ERR_MODULE"], tostring(label), "Page", tostring(content))
			return nil
		end
		if not content then return nil end
		page = content
		page:SetParent(host)
		page:ClearAllPoints()
		page:SetAllPoints(host)
		return page
	end
	-- shown and hidden with the host as the settings system shows and hides the canvas it was given, so the page's own
	-- refresh on show runs each time the player comes back to it, once
	host:SetScript("OnShow", function()
		local built = Build()
		if built then built:Show() end
	end)
	host:SetScript("OnHide", function()
		if page then page:Hide() end
	end)
	local function Forward(hook)
		return function(_, ...)
			local target = page and page[hook]
			if type(target) == "function" then return target(page, ...) end
		end
	end
	host.OnRefresh = Forward("OnRefresh")
	host.OnCommit = Forward("OnCommit")
	host.OnDefault = Forward("OnDefault")
	host:Hide()
	return host
end

--- The canvas pages: each source's, then the ordered ones. `Into(owner)` is the category a page owned by `owner`
--- goes in (a record with `capability` or `addon`).
local function BuildPages(Into)
	local api = _G.Settings
	if not api or not api.RegisterCanvasLayoutSubcategory then return end

	for _, source in ipairs(pageSources) do
		local ok, pages = pcall(source.fn)
		for _, page in ipairs(ok and type(pages) == "table" and pages or {}) do
			local owner = (page.capability or page.addon) and page or source
			if page.page then RegisterPage(Into(owner), page.key, L[page.label], page.page, page.aliases) end
		end
	end

	local ordered = {}
	for _, page in ipairs(PAGES) do
		if not page.sectionOrder then ordered[#ordered + 1] = page end
	end
	table.sort(ordered, function(a, b)
		if (a.order or 0) ~= (b.order or 0) then return (a.order or 0) < (b.order or 0) end
		return a.key < b.key
	end)
	for _, page in ipairs(ordered) do
		local module = (page.wanted == nil or page.wanted()) and GK[page.module] or nil
		if module and module.Page then
			RegisterPage(Into(page), page.key, L[page.label], LazyPage(module, L[page.label]), page.aliases)
		end
	end
end

--- The addons' entries the panel registered, in order: { folder, title, id } each, GuildKeeper's first. For the
--- suite, the simulator and /gk diag.
local entries = {}
function Panel.Entries()
	local out = {}
	for i, e in ipairs(entries) do out[i] = { folder = e.folder, title = e.title, id = e.id } end
	return out
end

function Panel:OnEnable()
	local Settings = _G.Settings
	if not Settings or not Settings.RegisterVerticalLayoutCategory then
		-- Named rather than silently absent. A missing options panel with no
		-- explanation reads as a broken addon; /gkeeper set still works.
		GK.Debug("Settings API unavailable; use /gkeeper set")
		return
	end

	-- THE PANEL'S OWN ENTRY IS THE ABOUT PAGE (core 3.0.1, Blades of Law 2026-12-01): a canvas page whose only
	-- controls are the Discord invite's box and button, and every setting in a section under it. Only where the
	-- client can nest sections under a canvas entry; a build without subcategories keeps the old single vertical
	-- page, with every section's controls on it, because losing the grouping is cosmetic and losing the controls
	-- is not.
	local Sub = Settings.RegisterVerticalLayoutSubcategory
	local canvasRoots = Sub and Settings.RegisterCanvasLayoutCategory
	local category
	if canvasRoots then
		local ok, root = pcall(Settings.RegisterCanvasLayoutCategory, Panel.OverviewPage(), L["ADDON_NAME"])
		if ok and root then category = root else canvasRoots = nil end
	end
	if not category then
		category = Settings.RegisterVerticalLayoutCategory(L["ADDON_NAME"])   -- GuildKeeper, or BoL Recruiter alone (GK.SetBrand)
	end

	-- Sections, grouped by what the player is trying to do rather than by
	-- which table the setting happens to live in. Eighteen controls in one
	-- scrolling column is a list to be got through; named pages are a place to
	-- look something up, which is what every neighbouring addon in this panel
	-- already does.
	AddCoreSections()
	AddCoreOverview()

	-- Each addon's entry (2026-12-01): GuildKeeper's is `category`; a plugin's is made the first time one of its
	-- pages is listed, so a plugin with no page has no entry. Without subcategories there is one flat page and
	-- every section goes on it, as before.
	local core = CoreFolder()
	local groups = { [core] = category }
	local order = {}
	local function Into(owner)
		if not Sub then return category end
		local folder = Panel.OwnerOf(owner)
		local group = groups[folder]
		if group then return group end
		local title = Panel.GroupTitle(folder)
		if canvasRoots then
			local ok, root = pcall(Settings.RegisterCanvasLayoutCategory, Panel.PartPage(folder), title)
			if ok and root then group = root end
		end
		if not group then
			local ok, root = pcall(Settings.RegisterVerticalLayoutCategory, title)
			if ok and root then group = root end
		end
		if not group then return category end   -- the core's entry rather than losing the page
		groups[folder] = group
		order[#order + 1] = folder
		return group
	end

	-- The sections (merged by group when more than one part contributes) and any
	-- canvas pages pinned into a section slot (such as Searching), in slot order.
	local items = {}
	for _, entry in ipairs(CollectSections()) do
		items[#items + 1] = { kind = "section", order = entry.order, seq = entry.seq, entry = entry }
	end
	for i, page in ipairs(PAGES) do
		if page.sectionOrder then
			items[#items + 1] = { kind = "page", order = page.sectionOrder, seq = 10000 + i, page = page }
		end
	end
	table.sort(items, function(a, b)
		if a.order ~= b.order then return a.order < b.order end
		return a.seq < b.seq
	end)

	-- A section opens by its label's key too (OpenTo("OPT_SECTION_RECRUITING")), as a page opens by its own.
	local function Section(parent, name, build, key)
		local ok, sub = pcall(Sub, parent, name)
		if ok and sub then
			if key and sub.GetID then pageIDs[key] = sub:GetID() end
			build(sub)
		else
			build(parent)
		end
	end
	for _, item in ipairs(items) do
		if item.kind == "page" then
			local page = item.page
			local module = GK[page.module]
			-- the entry only for a page there is: an addon's entry is never registered empty
			if module and module.Page and Settings.RegisterCanvasLayoutSubcategory then
				RegisterPage(Into(page), page.key, L[page.label], LazyPage(module, L[page.label]), page.aliases)
			end
		elseif not Sub then
			-- Older builds without subcategories get the flat list rather than
			-- nothing. Kept in the same order as the sections below, and the
			-- suite asserts the two branches bind the same set of paths.
			-- Each section headed by its own name, so the one long page still reads as its parts.
			AddHeader(category, L[item.entry.label])
			item.entry.build(category)
		else
			Section(Into(item.entry.owner), L[item.entry.label], item.entry.build, item.entry.label)
		end
	end

	BuildPages(Into)

	-- GuildKeeper's entry first, then the plugins' by name, the guild lead's own last.
	table.sort(order, PartOrder)
	entries = {}
	Settings.RegisterAddOnCategory(category)
	categoryID = category:GetID()
	pageIDs.overview = categoryID
	entries[1] = { folder = core, title = L["ADDON_NAME"], id = categoryID }
	for _, folder in ipairs(order) do
		local group = groups[folder]
		local ok = pcall(Settings.RegisterAddOnCategory, group)
		if ok then
			local id = group.GetID and group:GetID() or nil
			pageIDs["addon:" .. folder] = id
			entries[#entries + 1] = { folder = folder, title = Panel.GroupTitle(folder), id = id }
		end
	end

	-- §13.1: tell the player their language has not had a native pass, and
	-- invite them to fix it. Shown here rather than in chat so it is
	-- discoverable without nagging on every login.
	if GK.IsLocaleUnreviewed() then
		GK.Debug(format(L["LOCALE_UNREVIEWED"], GK.clientLocale))
	end
end
