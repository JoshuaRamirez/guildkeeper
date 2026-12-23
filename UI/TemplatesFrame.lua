select(2, ...).Loaded[#select(2, ...).Loaded + 1] = "UI/TemplatesFrame.lua" -- stamp
-- TemplatesFrame.lua
-- Layer: UI. Reading and editing the whisper templates.
--
-- These were configurable from the first release and invisible from every
-- surface a player uses: the pool lived in saved variables and could only be
-- reached through slash commands. A feature nobody can find is not a feature,
-- and this one is the addon's actual product -- the words that go to strangers
-- under the guild's name.
--
-- A list with an editor below it rather than an edit box per row. Templates
-- are sentences, not settings: they need room, they get rewritten rather than
-- nudged, and one field with the full width is worth nine cramped ones.
--
-- Per-template counts sit on each row on purpose. "Which should I retire" is
-- REQUIREMENTS §8's first question, and the moment it is worth asking is the moment you are
-- looking at the pitch itself.

local _, GK = ...
local L = GK.L

-- "messages" (2026-11-30): the Messages pages are shared. Each page is built only while the feature that sends
-- its words is on: the Welcomes page with welcoming (GuildKeeper_Welcomer), the Whispers, Info Message and Flyer
-- pages with recruiting (GuildKeeper_Recruiter).
local UI = GK.NewModule("TemplatesFrame", "messages")

-- A box that holds one whisper lives in UI/Widgets.lua since 2.10.0 (suite plan 1.3.2); the name stays
-- here as an alias, and the page's own code below uses the same function.
local OneWhisperBox = GK.Widgets.OneLineBox
UI.OneLineBox = OneWhisperBox

local ROW_HEIGHT = 32
local TAB_HEIGHT = 30
local WIDTH = 620

--- Rows to assume when nothing can be measured.
---
--- The real count comes from the list area's height at draw time. This is the
--- answer for a headless run, where no anchor resolves and every frame reports
--- zero -- without it the suite would assert against an empty list and call
--- that correct.
local FALLBACK_ROWS = 8

-- Vertical layout, and it is anchored FROM THE BOTTOM.
--
-- It used to be a fixed budget measured down from the top, with the arithmetic
-- written out because a headless suite cannot see an overlap (§1l) -- and that
-- was the right instinct with the wrong mechanism. A budget has to be
-- recomputed by hand every time a row count changes, and the two pages here now
-- have different row counts.
--
-- So the parts whose size never varies are pinned to the bottom edge and grow
-- upward, and the lists take what is left:
--
--   BOTTOM +12  .. +34    New / Delete
--          +42  .. +114   editor box
--          +122 .. +142   preview line
--   the rest, from the top, is sections
--
-- The frame height is then DERIVED from the sections rather than asserted, so
-- adding a row or a section cannot push anything through anything else. That is
-- the same failure the old comment warned about, removed instead of documented.
local CHROME_HEIGHT = 154   -- preview + editor + buttons + margins

-- The welcome page's follow-up box, under everything else on that page:
--
--   BOTTOM +12 .. +48    its preview (two lines of the small font, 33.6 px
--                        measured in the simulator)
--          +54 .. +76    the box, and Reset beside it
--          +80 .. +98    its label (one line)
--
-- and the page's usual chrome (New / Delete, editor, preview) sits on top of
-- it, lifted by exactly this much.
local FOLLOWUP_HEIGHT = 104
local FOLLOWUP_MAX_LETTERS = 250   -- under the 1,000-byte rule in either unit (Data/Config.lua)

-- The guild-chat fixed line's box (2.5.5) and greeting words' box (2.5.6),
-- shown together at the foot of the Guild chat tab:
--
--   BOTTOM +14 .. +36   fixed guild line box + Reset; +40 .. +58 label
--   BOTTOM +66 .. +88   greeting words box + Reset;   +92 .. +110 label
--
-- Shown per tab rather than all at once, so Whisper only carries Follow-up,
-- Guild chat carries Fixed line + Greeting words, and Group gets full height.
local GUILDLINE_BOTTOM = 14
local GREETINGS_BOTTOM = 66
local GUILD_TAB_LIFT = 108
local GUILDLINE_MAX_LETTERS = 100  -- under the 200-byte rule in either unit (Data/Config.lua)
local GREETINGS_MAX_LETTERS = 150  -- under the 300-byte rule in either unit (Data/Config.lua)

-- The pages, and the sections within them.
--
-- A SECTION is one list with one heading. A page is a stack of them sharing a
-- single editor below, and that is the only structural difference between the
-- two pages here: the recruitment page has one section, the welcome page has
-- three.
--
-- Written as one shape rather than two builders because the editing is
-- identical -- pick a line, type, it saves. Only the source of the lines
-- differs, and `channel` is what says which.
--
-- Recruitment templates carry ids and statistics; the welcome pools are plain
-- strings, because nothing tracks a greeting's conversion rate -- they are sent
-- to people who already converted.
--
-- THE THREE WELCOME POOLS ARE ONE PAGE. They were three, and three pages for
-- three short lists made the sidebar longer than the lists. Asked for directly.
-- Stacked rather than put behind a selector, because a selector is a mode: the
-- page would look identical in all three states and only the contents would
-- change, and being able to see all three at once is the reason to combine them
-- at all.
local PAGES = {
	{
		key = "pitch", label = "TPL_POOL_PITCH", rows = 8, capability = "recruiting",
		sections = { { channel = nil, label = nil } },
	},
	{
		key = "welcome", label = "TPL_POOL_WELCOME", rows = 3, capability = "welcoming",
		-- Welcome behavior switches and timings live on Tab 1 (Settings) so
		-- everything about welcoming new members sits in one unified page.
		settings = true,
		-- The second message every greeting is followed by. On the Whisper tab
		-- because it is sent privately as a second whisper (2.4.13).
		followup = true,
		-- The one fixed guild-chat line used when random lines are off
		-- (2.5.5). On the Guild chat tab beside the pool it stands in for.
		guildLine = true,
		-- The words that count as a guildmate's greeting, for the skip
		-- (2.5.6). On the Guild chat tab beside the fixed line.
		greetings = true,
		sections = {
			{ settings = true,     label = "OPT_TAB_SETTINGS" },
			{ channel = "WHISPER", label = "TPL_POOL_WELCOME_WHISPER" },
			{ channel = "GUILD",   label = "TPL_POOL_WELCOME_GUILD" },
			{ channel = "GROUP",   label = "TPL_POOL_WELCOME_GROUP" },
		},
	},
}
--- One panel, for one page. Two of them, built independently.
---
--- A page is a STACK OF SECTIONS sharing one editor. The recruitment page has a
--- single eight-row section; the welcome page has three three-row sections, one
--- per channel. That is the only difference between them, so there is one
--- builder rather than two.
---
--- Was three separate welcome pages. Three pages for three short lists made the
--- panel's sidebar longer than the lists it indexed. Combining them was asked
--- for; stacking rather than hiding them behind a selector is the part worth
--- stating, because a selector would be a mode -- identical page, different
--- contents -- and seeing all three at once is the reason to combine them.
---
--- A closure rather than a table of fields, so each panel gets its own widgets
--- and its own selection as upvalues. The alternative was threading a `self`
--- through nine functions that never needed one before.
--- The welcome pools whose lines can be switched off and kept (2.5.2): the
--- guild-chat ones, where the old long lines were retired rather than deleted.
local RETIRES = { GUILD = true, GROUP = true }

local function NewPanel(pageIndex)	local PAGE = PAGES[pageIndex]

	local frame, editor, editorBox, preview, deleteButton, newButton, listBox, listArea
	local counter, editorCap  -- the line's "187 / 255" and its one-whisper cap (2.5.9)
	local followup            -- the welcome page's follow-up box: { editor, preview, label, reset, hit }
	local guildLine           -- the welcome page's fixed guild-chat line: { editor, label, reset, hit }
	local greetings           -- the welcome page's greeting words: { editor, label, reset, hit }
	local settingsUI          -- the welcome page's Settings tab controls
	local censusHealth, censusHealthHit -- Guild chat tab join-number health readout + tooltip hit frame
	local sections = {}       -- one per PAGE.sections entry: { list, rows, slider, offset, fit }
	local active = 1          -- which tab is on screen

	--- Which line is being edited, as (section, key).
	---
	--- ONE selection across the page. Only one list is visible at a time now, so
	--- there is only ever one highlighted row, and the editor below it is
	--- unambiguously about that row.
	--- `text` is a greeting's words as last read or written: a greeting has no id, and its place in the pool changes
	--- when a settings push replaces the pool (Locate).
	local selected = { section = nil, id = nil, index = nil, text = nil }

	local function IsPitchPool() return PAGE.key == "pitch" end

	--- The lines in one section, as { text = ... } regardless of pool, so
	--- everything below draws one shape.
	local function Entries(sectionIndex)
		local spec = PAGE.sections[sectionIndex]
		if not spec or spec.settings then return {} end
		local channel = spec.channel
		if not channel then return GK.Templates.All() end

		local out = {}
		for i, text in ipairs(GK.Templates.Welcome(channel)) do
			out[i] = { text = text, index = i, channel = channel }
		end
		-- Retired lines (2.5.2) after the active ones, greyed and unticked:
		-- kept, never sent, one tick from active again. Guild chat only; the
		-- whisper pool has never retired anything.
		if RETIRES[channel] then
			for i, text in ipairs(GK.Templates.Retired(channel)) do
				out[#out + 1] = { text = text, retired = i, channel = channel, enabled = false }
			end
		end
		return out
	end

	local function SelectedChannel()
		return selected.section and PAGE.sections[selected.section].channel or nil
	end

	--- Keeps the words of the greeting just selected or written.
	local function Remember()
		local channel = SelectedChannel()
		selected.text = channel and selected.index and GK.Templates.Welcome(channel)[selected.index] or nil
	end

	--- Finds the selected greeting again by its words when its place holds another one (a pool pushed by an officer
	--- while a line is being typed): the next keystroke would overwrite whatever line stands there now. A line that is
	--- gone is no longer selected, and nothing is written.
	local function Locate()
		local channel = SelectedChannel()
		if not channel or not selected.index then return end
		local pool = GK.Templates.Welcome(channel)
		if pool[selected.index] == selected.text then return end
		selected.index = nil
		for i = 1, #pool do
			if pool[i] == selected.text then
				selected.index = i
				return
			end
		end
	end

	local function SelectedEntry()
		if not selected.section then return nil end
		if IsPitchPool() then
			return selected.id and GK.Templates.Get(selected.id) or nil
		end
		Locate()
		return selected.index and Entries(selected.section)[selected.index] or nil
	end

	--- Writes the editor's text straight to the template it belongs to.
	---
	--- IMMEDIATE, with no Save step. Every other editor in this panel writes
	--- through as the player types -- that is stated as the reason CanvasPage
	--- defines an empty OnCommit -- and a Save button here made this the one
	--- surface where typing did not mean anything until you found a button.
	---
	--- BLANK IS NOT A WRITE. Selecting all and retyping passes through an empty
	--- box on the way, and both mutators reject empty text with TPL_EMPTY. Left
	--- unguarded that is a warning per keystroke and, worse, it makes clearing
	--- the field look like it did something. The stored text stands until there
	--- is something to replace it with; Delete is how a template goes away.
	---
	--- `committing` stops a write from re-entering through the Refresh it
	--- triggers. In the client the HasFocus guard already covers it, because the
	--- player is by definition focused while typing -- but a headless stub has
	--- no focus, and a test that types would recurse forever.
	local committing = false

	local function Commit(text)
		if committing then return end
		if type(text) ~= "string" or text:match("^%s*$") then return end

		local entry = SelectedEntry()
		if not entry then return end

		committing = true
		local ok, reason
		if IsPitchPool() then
			ok, reason = GK.Templates.SetText(selected.id, text)
		else
			ok, reason = GK.Templates.SetWelcome(SelectedChannel(), selected.index, text)
			Remember()
		end
		committing = false

		if not ok and reason then GK.Warn(reason) end
		return ok
	end

	local COLOUR_ON  = { 0.9, 0.9, 0.9 }
	local COLOUR_OFF = { 0.5, 0.5, 0.5 }

	--- The candidate a preview should be rendered against.
	---
	--- The real next candidate when there is one, so the player sees the message
	--- that is actually about to be sent. A stand-in otherwise, because a preview
	--- full of empty tokens teaches nothing about the wording.
	local function PreviewCandidate()
		local candidate = GK.IsActive("recruiting") and GK.Queue.Peek() or nil
		if candidate then return candidate end
		return { name = L["TPL_SAMPLE_NAME"], level = GK.MaxLevel(),
		         className = L["TPL_SAMPLE_CLASS"], zone = L["TPL_SAMPLE_ZONE"] }
	end

	-- ---------------------------------------------------------------------------
	-- Rows
	-- ---------------------------------------------------------------------------

	local Refresh   -- forward declaration; the row scripts close over it

	local function CreateRow(parent, index)
		local row = CreateFrame("Button", nil, parent)
		row:SetHeight(ROW_HEIGHT)
		row:SetPoint("TOPLEFT", parent, "TOPLEFT", 2, -(index - 1) * ROW_HEIGHT)
		row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -22, -(index - 1) * ROW_HEIGHT)
		row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
		if row.SetClipsChildren then row:SetClipsChildren(true) end

		row.toggle = GK.CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
		row.toggle:SetSize(22, 22)
		row.toggle:SetPoint("LEFT", row, "LEFT", 0, 0)

		row.text = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
		row.text:SetPoint("LEFT", row, "LEFT", 26, 0)
		row.text:SetHeight(ROW_HEIGHT - 6)
		row.text:SetJustifyH("LEFT")
		row.text:SetWordWrap(false)
		if row.text.SetMaxLines then row.text:SetMaxLines(1) end

		row.count = row:CreateFontString(nil, "OVERLAY", "GameFontDisable")
		row.count:SetPoint("RIGHT", row, "RIGHT", -4, 0)
		row.count:SetWidth(1)
		row.count:SetJustifyH("RIGHT")

		-- The value yields to the count rather than overlapping it: a truncated
		-- pitch is still recognisable, a number with a word through it is not.
		row.text:SetPoint("RIGHT", row.count, "LEFT", -8, 0)

		return row
	end

	local Select      -- forward declaration

	--- Grows a section's row pool to `wanted`, reusing what is already there.
	---
	--- LAZY, because the row count is no longer a constant. The list fills
	--- whatever height the settings canvas hands the page, and that is not known
	--- until the frame is on screen -- a fixed eight rows left most of a tall
	--- panel empty, which is what was reported. Rows are cheap to keep and
	--- expensive to guess, so they are made when a size says how many fit.
	local function EnsureRows(section, wanted)
		for i = #section.rows + 1, wanted do
			local row = CreateRow(section.list, i)
			row:SetScript("OnClick", function(self) Select(self) end)
			row.toggle:SetScript("OnClick", function(self)
				local owner = self:GetParent()
				local ok, reason
				if owner.channel and owner.retired then
					ok = GK.Templates.RestoreWelcome(owner.channel, owner.retired)
				elseif owner.channel then
					ok = GK.Templates.RetireWelcome(owner.channel, owner.index)
					selected.section, selected.index = nil, nil
				else
					ok, reason = GK.Templates.SetEnabled(owner.templateId, self:GetChecked())
				end
				if not ok then
					-- Snap back rather than leave the box showing a state the
					-- addon is not in.
					self:SetChecked(not self:GetChecked())
					if reason then GK.Warn(reason) end
				end
				Refresh()
			end)
			section.rows[i] = row
		end
	end

	--- How many rows fit in the list area right now.
	---
	--- Measured, with a fallback. In the client the area is anchored top and
	--- bottom so its height is whatever the panel gives it. A headless stub
	--- resolves no anchors and reports zero, so the fallback keeps the suite
	--- deterministic rather than making it assert against an empty list.
	local function RowsThatFit()
		local height = listArea and listArea:GetHeight() or 0
		if height and height >= ROW_HEIGHT then
			return math.floor(height / ROW_HEIGHT)
		end
		return FALLBACK_ROWS
	end

	local function UpdateCensusHealth(h)
		if not censusHealth then return end
		local spec = PAGE.sections[active]
		local show = (spec ~= nil and not spec.settings and spec.channel == "GUILD")
			and h ~= nil and h.nextNumber ~= nil
		censusHealth:SetShown(show)
		if censusHealthHit then censusHealthHit:SetShown(show) end
		if not show then return end
		local nextOrd = GK.Text.Ordinal(h.nextNumber)
		if h.duplicates > 0 then
			censusHealth:SetText(format(L["TPL_CENSUS_HEALTH_DUP"],
				GK.GroupDigits(h.numbered), GK.GroupDigits(h.gaps), GK.GroupDigits(h.duplicates), nextOrd))
		else
			censusHealth:SetText(format(L["TPL_CENSUS_HEALTH"],
				GK.GroupDigits(h.numbered), GK.GroupDigits(h.gaps), nextOrd))
		end
		local tint = (h.gaps > 0 or h.duplicates > 0) and "warn" or nil
		GK.Style.Apply(censusHealth, "HINT", tint)
	end

	--- The fixed guild-chat line's label lists its placeholders, with the
	--- number the next joiner will get, so {number} shows what it becomes
	--- (2.5.17). Above the box it is typed into; the page has no other row.
	local function RefreshTokens()
		if not guildLine then return end
		local h = GK.Census and GK.Census.JoinNumberHealth and GK.Census.JoinNumberHealth() or nil
		local nextNum = h and h.nextNumber or nil
		guildLine.label:SetText(format(L["TPL_WELCOME_TOKENS"], nextNum and GK.Text.Ordinal(nextNum) or "?"))
		UpdateCensusHealth(h)
	end

	--- Whether every switch in `parents` (Config paths) is on.
	local function ParentsOn(parents)
		for _, path in ipairs(parents) do
			if not GK.Config.Get(path) then return false end
		end
		return true
	end

	local function RefreshSettings()
		if not settingsUI then return end
		if settingsUI.alignLabels then settingsUI.alignLabels() end
		for _, item in ipairs(settingsUI.checks) do
			item.box:SetChecked(GK.Config.Get(item.path) and true or false)
		end
		for _, item in ipairs(settingsUI.numbers) do
			if not item.box:HasFocus() then
				item.box:SetText(tostring(GK.Config.Get(item.path) or 0))
			end
		end
		-- A child is greyed out while a switch above it is off (BuildSettingsTab).
		for _, item in ipairs(settingsUI.governed or {}) do
			local on = ParentsOn(item.parents)
			if item.box then
				if item.box.SetEnabled then item.box:SetEnabled(on) end
				if not on and item.box.HasFocus and item.box:HasFocus() then item.box:ClearFocus() end
				if item.box.SetTextColor and item.box.GetObjectType and item.box:GetObjectType() == "EditBox" then
					local c = on and { 1, 1, 1 } or GK.Style.DISABLED
					item.box:SetTextColor(c[1], c[2], c[3])
				end
			end
			for _, fs in ipairs(item.labels) do GK.Style.SetLabelEnabled(fs, on) end
		end
	end

	local function SetBoxGroupShown(group, shown)
		if not group then return end
		if group.editor then group.editor:SetShown(shown) end
		if group.preview then group.preview:SetShown(shown) end
		if group.label then group.label:SetShown(shown) end
		if group.reset then group.reset:SetShown(shown) end
		if group.hit then group.hit:SetShown(shown) end
	end

	local function LayoutForTab()
		local spec = PAGE.sections[active]
		local isSettings = spec and spec.settings == true
		local channel = spec and spec.channel or nil
		if settingsUI and settingsUI.pane then settingsUI.pane:SetShown(isSettings) end
		if listBox then listBox:SetShown(not isSettings) end
		if listArea then listArea:SetShown(not isSettings) end
		if newButton then newButton:SetShown(not isSettings) end
		if preview then preview:SetShown(not isSettings) end
		if editorBox then editorBox:SetShown(not isSettings) end
		if deleteButton then deleteButton:SetShown(not isSettings) end
		if counter and isSettings then counter:Hide() end

		SetBoxGroupShown(followup, not isSettings and channel == "WHISPER")
		SetBoxGroupShown(guildLine, not isSettings and channel == "GUILD")
		SetBoxGroupShown(greetings, not isSettings and channel == "GUILD")
		if censusHealth then
			if isSettings or channel ~= "GUILD" then
				censusHealth:Hide()
				if censusHealthHit then censusHealthHit:Hide() end
			end
		end

		if not isSettings and deleteButton and editorBox and counter then
			local lift = 0
			if channel == "WHISPER" and followup then
				lift = FOLLOWUP_HEIGHT
			elseif channel == "GUILD" and (guildLine or greetings) then
				lift = GUILD_TAB_LIFT
			end
			if deleteButton.ClearAllPoints then deleteButton:ClearAllPoints() end
			deleteButton:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -12, 12 + lift)
			if editorBox.ClearAllPoints then editorBox:ClearAllPoints() end
			editorBox:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 12, 42 + lift)
			editorBox:SetPoint("BOTTOMRIGHT", deleteButton, "TOPRIGHT", 0, 8)
			if counter.ClearAllPoints then counter:ClearAllPoints() end
			counter:SetPoint("LEFT", frame, "BOTTOMLEFT", 14, 23 + lift)
			counter:SetPoint("RIGHT", deleteButton, "LEFT", -10, 0)
		end
	end

	local function RefreshBottomBoxes()
		for _, box in ipairs({ guildLine or false, greetings or false }) do
			if box and not box.editor:HasFocus() then
				box.editor:SetText(GK.Config.Get(box.path) or "")
				box.editor:SetCursorPosition(0)
			end
		end

		if followup then
			if not followup.editor:HasFocus() then
				followup.editor:SetText(GK.Config.Get("pipeline.welcomeFollowup") or "")
				followup.editor:SetCursorPosition(0)
			end
			followup.Show(followup.editor:GetText())
		end
	end

	local function PaintSectionRow(row, s, template, pitch, stats)
		row:Show()
		row.templateId = template.id
		row.index = template.index
		row.section = s
		row.channel = template.channel
		row.retired = template.retired

		row.text:SetText((template.text or ""):gsub("%s+", " "))

		-- Recruitment templates switch off in place. Of the greeting pools, only
		-- guild chat's can (2.5.2): off moves a line to the retired list, kept
		-- and never sent; on moves it back.
		local on = template.enabled ~= false
		row.toggle:SetShown(pitch or RETIRES[template.channel] == true)
		row.toggle:SetChecked(on)
		row.text:SetTextColor(unpack(on and COLOUR_ON or COLOUR_OFF))

		-- Joins over sends, never a bare rate. Greetings carry no count at all.
		local stat = pitch and stats[template.id] or nil
		local countText = stat and format("%d/%d", stat.joins, stat.sent) or ""
		row.count:SetWidth(countText ~= "" and 48 or 1)
		row.count:SetText(countText)
		local rowWidth = row:GetWidth() or 0
		if rowWidth > 80 then
			row.text:SetWidth(rowWidth - (countText ~= "" and 86 or 38))
		end

		local chosen = (selected.section == s) and (pitch
			and (template.id == selected.id)
			or (not pitch and template.index ~= nil
				and template.index == selected.index))
		if chosen then row:LockHighlight() else row:UnlockHighlight() end
	end

	local function RefreshSection(s, section, pitch, stats, fit)
		if not section.list then return end
		section.list:SetShown(s == active)
		if s ~= active then return end
		EnsureRows(section, fit)
		local list = Entries(s)
		for i = 1, #section.rows do
			local row = section.rows[i]
			local template = (i <= fit) and list[i + section.offset] or nil
			if not template then row:Hide() else PaintSectionRow(row, s, template, pitch, stats) end
		end
		local overflow = math.max(0, #list - fit)
		section.slider:SetMinMaxValues(0, overflow)
		section.slider:SetShown(overflow > 0)
		if section.offset > overflow then section.offset = overflow end
	end

	function Refresh()
		if not frame or not frame:IsVisible() then return end

		RefreshTokens()
		RefreshSettings()
		RefreshBottomBoxes()

		local spec = PAGE.sections[active]
		if spec and spec.settings then
			for s = 1, #sections do
				if sections[s].list then sections[s].list:Hide() end
			end
			return
		end

		local pitch = IsPitchPool()
		local stats = {}
		if pitch and GK.IsActive("recruiting") then
			for _, entry in ipairs(GK.Stats.Templates()) do stats[entry.id] = entry end
		end

		local template = SelectedEntry()   -- before the rows: it settles which one is highlighted
		local fit = RowsThatFit()
		for s = 1, #sections do
			RefreshSection(s, sections[s], pitch, stats, fit)
		end

		if template and not editor:HasFocus() then
			editorCap.Set(template.text or "")
			editor:SetCursorPosition(0)
		elseif not template and not editor:HasFocus() then
			editorCap.Set("")
		end
		counter:SetShown(template ~= nil)

		deleteButton:SetEnabled(template ~= nil)

		preview:SetText(template
			and GK.Templates.Resolve(editor:GetText(), PreviewCandidate())
			or L["TPL_PICK_ONE"])
	end

	UI.Refresh = function() Refresh() end

	function Select(row)
		selected.section = row and row.section or nil
		selected.id = row and row.templateId or nil
		selected.index = row and row.index or nil
		Remember()
		editor:ClearFocus()
		Refresh()
	end

	--- Picks the first line of the section on screen.
	---
	--- The ACTIVE section, not the first one. With tabs, selecting something on
	--- a tab the player cannot see would put the editor on a line they are not
	--- looking at.
	local function SelectFirst()
		selected.section, selected.id, selected.index = nil, nil, nil
		local first = Entries(active)[1]
		if first then
			selected.section = active
			selected.id = first.id
			selected.index = first.index
			Remember()
		end
	end

	--- Adds a line to the visible section's pool and selects it, so the cursor
	--- lands where the player is about to type.
	local function AddTo(sectionIndex)
		local channel = PAGE.sections[sectionIndex].channel
		selected.section = sectionIndex

		if not channel then
			local template = GK.Templates.Add(L["TPL_NEW_TEXT"])
			if template then selected.id = template.id end
		else
			local STARTER = {
				GUILD = "TPL_NEW_WELCOME_GUILD",
				GROUP = "TPL_NEW_WELCOME_GROUP",
			}
			GK.Templates.AddWelcome(channel, L[STARTER[channel] or "TPL_NEW_WELCOME"])
			selected.index = #GK.Templates.Welcome(channel)
			Remember()
		end
	end

	local function ShowSection(index)
		active = index
		selected.section, selected.id, selected.index = nil, nil, nil
		LayoutForTab()
		SelectFirst()
		editor:ClearFocus()
		Refresh()
	end

	-- ---------------------------------------------------------------------------
	-- The follow-up (welcome page only)
	-- ---------------------------------------------------------------------------

	--- The second message every greeting is followed by: the guild's rules and
	--- Discord by default (Core/Schema.lua). One text, not a pool, so one box.
	---
	--- Writes through as the player types, like every editor here -- and here
	--- an EMPTY box IS a write, unlike the template editor and the Info page,
	--- because empty is how the follow-up is turned off. The preview says so
	--- in words rather than going blank. Reset brings the shipped text back.
	local function AttachTip(target, titleFn, bodyFn)
		if not target then return end
		target:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
			GameTooltip:SetText(type(titleFn) == "function" and titleFn() or titleFn)
			GameTooltip:AddLine(type(bodyFn) == "function" and bodyFn() or bodyFn, 1, 1, 1, true)
			GameTooltip:Show()
		end)
		target:SetScript("OnLeave", function() GameTooltip:Hide() end)
	end

	local function AttachLabelTip(label, titleFn, bodyFn, parent)
		local hit = CreateFrame("Frame", nil, parent or frame)
		hit:SetAllPoints(label)
		hit:EnableMouse(true)
		AttachTip(hit, titleFn, bodyFn)
		return hit
	end

	local function BuildFollowup()
		followup = {}
		local writing = false

		local function Show(text)
			local resolved = GK.Templates.Resolve(text, PreviewCandidate())
			if resolved == "" then
				followup.preview:SetText(L["TPL_FOLLOWUP_OFF"])
				return
			end
			local n = #GK.SplitChat(resolved, GK.CHAT_LIMIT)
			local shown = format(L["TPL_FOLLOWUP_PREVIEW"], resolved)
			if n > 1 then shown = shown .. " " .. format(L["TPL_FOLLOWUP_PARTS"], n) end
			followup.preview:SetText(shown)
		end
		followup.Show = Show

		local reset = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
		reset:SetSize(130, 22)
		reset:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -12, 54)
		reset:SetText(L["TPL_INFO_RESET"])
		local fs = reset.GetFontString and reset:GetFontString()
		local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
		reset:SetWidth(math.max(130, math.ceil(sw + 16)))

		local box = GK.CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
		box:SetHeight(22)
		box:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 20, 54)
		box:SetPoint("RIGHT", reset, "LEFT", -10, 0)
		box:SetAutoFocus(false)
		box:SetMaxLetters(FOLLOWUP_MAX_LETTERS)
		if box.SetJustifyH then box:SetJustifyH("LEFT") end
		box:SetScript("OnEscapePressed", box.ClearFocus)
		box:SetScript("OnEnterPressed", box.ClearFocus)
		box:SetScript("OnTextChanged", function(self)
			local text = self:GetText() or ""
			Show(text)
			if writing then return end
			writing = true
			local ok, reason = GK.Config.Set("pipeline.welcomeFollowup", text)
			writing = false
			if not ok and reason then GK.Warn(reason) end
		end)

		local label = GK.Style.Text(frame, "LABEL")
		label:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 80)
		label:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 80)
		label:SetHeight(18)
		label:SetJustifyH("LEFT")
		label:SetWordWrap(false)
		label:SetText(L["TPL_FOLLOWUP_LABEL"])
		AttachTip(box, L["TPL_FOLLOWUP_LABEL"], L["TPL_FOLLOWUP_TIP"])
		local hit = AttachLabelTip(label, L["TPL_FOLLOWUP_LABEL"], L["TPL_FOLLOWUP_TIP"])

		local shown = GK.Style.Text(frame, "HINT")
		shown:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, 12)
		shown:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, 12)
		shown:SetHeight(36)
		shown:SetJustifyH("LEFT")
		shown:SetJustifyV("TOP")
		shown:SetWordWrap(true)
		shown:SetTextColor(0.6, 0.85, 1.0)
		if shown.SetMaxLines then shown:SetMaxLines(2) end

		reset:SetScript("OnClick", function()
			GK.Config.Reset("pipeline.welcomeFollowup")
			box:ClearFocus()
			Refresh()
		end)

		followup.editor, followup.preview, followup.label, followup.reset, followup.hit =
			box, shown, label, reset, hit
	end

	--- One setting's text, in a one-line box with a label and Reset, its bottom
	--- edge `bottom` pixels above the page's. Writes through as the player
	--- types; empty is a write too. Reset brings the shipped text back.
	---
	--- Two of them (2.5.5, 2.5.6): the one guild-chat line used when "a random
	--- line" is off ("Welcome, {name}!" by default, empty = no guild-chat line),
	--- and the words that count as a guildmate's greeting for the skip.
	local function BuildSettingBox(path, labelKey, bottom, maxLetters, tipBody)
		local built = { path = path }
		local writing = false

		local reset = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
		reset:SetSize(130, 22)
		reset:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -12, bottom)
		reset:SetText(L["TPL_INFO_RESET"])
		local fs = reset.GetFontString and reset:GetFontString()
		local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
		reset:SetWidth(math.max(130, math.ceil(sw + 16)))

		local box = GK.CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
		box:SetHeight(22)
		box:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 20, bottom)
		box:SetPoint("RIGHT", reset, "LEFT", -10, 0)
		box:SetAutoFocus(false)
		box:SetMaxLetters(maxLetters)
		if box.SetJustifyH then box:SetJustifyH("LEFT") end
		box:SetScript("OnEscapePressed", box.ClearFocus)
		box:SetScript("OnEnterPressed", box.ClearFocus)
		box:SetScript("OnTextChanged", function(self)
			if writing then return end
			writing = true
			local ok, reason = GK.Config.Set(path, self:GetText() or "")
			writing = false
			if not ok and reason then GK.Warn(reason) end
		end)

		local label = GK.Style.Text(frame, "LABEL")
		label:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 14, bottom + 26)
		label:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -14, bottom + 26)
		label:SetHeight(18)
		label:SetJustifyH("LEFT")
		label:SetWordWrap(false)
		label:SetText(L[labelKey])
		if tipBody then
			local titleFn = function() return label:GetText() or L[labelKey] end
			AttachTip(box, titleFn, tipBody)
			built.hit = AttachLabelTip(label, titleFn, tipBody)
		end

		reset:SetScript("OnClick", function()
			GK.Config.Reset(path)
			box:ClearFocus()
			Refresh()
		end)

		built.editor, built.label, built.reset = box, label, reset
		return built
	end

	--- Tab 1 of the unified Welcomes page: every switch about greeting new members, in one place (core 3.0.1:
	--- "Greet new members" moved here from the panel's first page, so it sits over everything it governs).
	---
	--- A CHILD SITS UNDER ITS PARENT. The guild lead, 2026-11-27: "it seems like if this is unchecked the other
	--- ones should be disabled". Each control names the switches that govern it (`parents`, Config paths); it is
	--- indented GK.Style.INDENT per level under them, and greyed out -- the control disabled, its label in the
	--- disabled grey -- while any of them is off. The parents are what Pipeline/Welcome.lua actually reads:
	---   Greet new members   governs everything here (Welcome.Note returns at once when it is off)
	---   Send whisper        governs Delay (the whisper batch's window)
	---   Post in guild chat  governs every guild-chat control, the re-greet cooldown included: AlreadyGreeted
	---                       is asked whenever a guild-chat welcome is queued, whatever "Skip if greeted" says
	---   Wait before posting governs Shortest wait, Longest wait, Combine joins (grouping is
	---                       Switch("Group") and Switch("Wait")) and Skip if greeted (with no wait the line
	---                       posts at once, so no one else's greeting can be heard before it)
	--- "Greet automatically" is a sibling, not a parent: off, a joiner is queued for a press, and the press
	--- still whispers and posts as the switches below say.
	local function BuildSettingsTab(topOffset)
		local Style = GK.Style
		local INDENT = Style.INDENT
		local pane = CreateFrame("Frame", nil, frame)
		pane:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, topOffset - 6)
		pane:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -10, 10)

		local checks, numbers, numLabels, governed = {}, {}, {}, {}
		local function AlignLabels()
			-- Each number row's box sits a fixed distance past its label's start, whatever its indent, so the
			-- boxes form one column: the widest label plus its indent decides where.
			local column = 116
			for _, item in ipairs(numLabels) do
				local sw = item.label.GetStringWidth and item.label:GetStringWidth() or 0
				column = math.max(column, sw + item.indent)
			end
			column = math.ceil(column + 10)
			for _, item in ipairs(numLabels) do item.label:SetWidth(column - item.indent) end
		end

		-- One row's place: `level` indents under the parent switch; rows follow one another down the pane, each
		-- hung from the one above, so a taller row (a larger text size) pushes the rest down rather than under.
		local last, lastLeft
		local function Place(widget, level, gap, x)
			local left = 4 + level * INDENT + (x or 0)
			widget:ClearAllPoints()
			if last then
				widget:SetPoint("TOPLEFT", last, "BOTTOMLEFT", left - lastLeft, gap or -1)
			else
				widget:SetPoint("TOPLEFT", pane, "TOPLEFT", left, -4)
			end
			last, lastLeft = widget, left
			widget.indentLevel = level
		end

		local function MakeCheck(path, labelKey, tipKey, level, parents, gap)
			local cb = GK.CreateFrame("CheckButton", nil, pane, "UICheckButtonTemplate")
			cb:SetSize(26, 26)
			Place(cb, level, gap)
			cb.label = Style.Text(cb, "LABEL", L[labelKey])
			cb.label:SetPoint("LEFT", cb, "RIGHT", 2, 1)
			local sw = cb.label.GetStringWidth and cb.label:GetStringWidth() or 0
			if cb.SetHitRectInsets then cb:SetHitRectInsets(0, -(sw + 4), 0, 0) end
			cb:SetScript("OnClick", function(self)
				local ok, reason = GK.Config.Set(path, self:GetChecked() and true or false)
				if not ok and reason then GK.Warn(reason) end
				RefreshSettings()
			end)
			AttachTip(cb, function() return cb.label:GetText() or L[labelKey] end, L[tipKey])
			checks[#checks + 1] = { path = path, box = cb }
			governed[#governed + 1] = { parents = parents or {}, box = cb, labels = { cb.label } }
			return cb
		end

		local function MakeHeader(text, level, parents)
			local hdr = Style.SectionHeader(pane, text)
			hdr:SetHeight(math.max(18, math.ceil(hdr.GetStringHeight and hdr:GetStringHeight() or 18)))
			Place(hdr, level, -12, 2)
			governed[#governed + 1] = { parents = parents or {}, labels = { hdr } }
			return hdr
		end

		local function MakeNumberRow(path, labelKey, tipKey, unitKey, minVal, maxVal, level, parents, gap)
			-- The row is a holder as tall as a check row, so number rows and switches step down alike.
			local row = CreateFrame("Frame", nil, pane)
			row:SetHeight(26)
			Place(row, level, gap)
			row:SetPoint("RIGHT", pane, "RIGHT", -8, 0)
			local x = 6

			local label = Style.Text(row, "LABEL", L[labelKey])
			label:SetHeight(20)
			label:SetWordWrap(false)
			label:SetPoint("LEFT", row, "LEFT", x, 0)
			numLabels[#numLabels + 1] = { label = label, indent = level * INDENT }

			local box = GK.CreateFrame("EditBox", nil, row, "InputBoxTemplate")
			box:SetSize(48, 20)
			box:SetPoint("LEFT", label, "RIGHT", 14, 0)
			box:SetAutoFocus(false)
			box:SetNumeric(true)
			box:SetMaxLetters(3)

			local unit = Style.Text(row, "BODY", format(L[unitKey], minVal, maxVal))
			unit:SetPoint("LEFT", box, "RIGHT", 10, 0)

			local cancelling, saving = false, false
			local function CommitNum()
				if cancelling or saving then return end
				saving = true
				local value = tonumber(box:GetText())
				local current = GK.Config.Get(path)
				if value ~= nil and value ~= current then
					local ok, reason = GK.Config.Set(path, value)
					if not ok and reason then GK.Warn(reason) end
				end
				box:SetText(tostring(GK.Config.Get(path) or 0))
				saving = false
				RefreshSettings()
			end
			box:SetScript("OnEnterPressed", function(self)
				CommitNum()
				self:ClearFocus()
			end)
			box:SetScript("OnEditFocusLost", function()
				CommitNum()
			end)
			box:SetScript("OnEscapePressed", function(self)
				cancelling = true
				self:SetText(tostring(GK.Config.Get(path) or 0))
				self:ClearFocus()
				cancelling = false
			end)

			AttachTip(box, L[labelKey], L[tipKey])
			AttachLabelTip(label, L[labelKey], L[tipKey], pane)
			numbers[#numbers + 1] = { path = path, box = box, label = label, unit = unit }
			governed[#governed + 1] = { parents = parents or {}, box = box, labels = { label, unit } }
			return label, box
		end

		local ON = "pipeline.welcomeEnabled"
		local WHISPER, GUILD, WAIT = "pipeline.welcomeWhisper", "pipeline.welcomeGuild", "pipeline.welcomeGuildWait"

		local enabled = MakeCheck(ON, "OPT_WELCOME", "OPT_WELCOME_TIP", 0, nil)
		local auto = MakeCheck("pipeline.welcomeAuto", "OPT_WELCOME_AUTO", "OPT_WELCOME_AUTO_TIP", 1, { ON })
		local whisperHeader = MakeHeader(L["OPT_WELCOME_WHISPER_HEADER"], 1, { ON })
		local whisper = MakeCheck(WHISPER, "OPT_WELCOME_WHISPER", "OPT_WELCOME_WHISPER_TIP", 1, { ON }, -4)
		local _, delayBox = MakeNumberRow("pipeline.welcomeDelay", "OPT_WELCOME_DELAY",
			"OPT_WELCOME_DELAY_TIP", "OPT_UNIT_SEC_RANGE", 1, 60, 2, { ON, WHISPER })

		local guildHeader = MakeHeader(L["OPT_WELCOME_GUILD_HEADER"], 1, { ON })
		local guild = MakeCheck(GUILD, "OPT_WELCOME_GUILD", "OPT_WELCOME_GUILD_TIP", 1, { ON }, -4)
		local random = MakeCheck("pipeline.welcomeGuildRandom", "OPT_WELCOME_GUILD_RANDOM",
			"OPT_WELCOME_GUILD_RANDOM_TIP", 2, { ON, GUILD })
		local wait = MakeCheck(WAIT, "OPT_WELCOME_GUILD_WAIT", "OPT_WELCOME_GUILD_WAIT_TIP", 2, { ON, GUILD })
		local _, minBox = MakeNumberRow("pipeline.welcomeGuildWaitMin", "OPT_WELCOME_GUILD_WAIT_MIN",
			"OPT_WELCOME_GUILD_WAIT_MIN_TIP", "OPT_UNIT_SEC_RANGE", 0, 120, 3, { ON, GUILD, WAIT })
		local _, maxBox = MakeNumberRow("pipeline.welcomeGuildWaitMax", "OPT_WELCOME_GUILD_WAIT_MAX",
			"OPT_WELCOME_GUILD_WAIT_MAX_TIP", "OPT_UNIT_SEC_RANGE", 0, 120, 3, { ON, GUILD, WAIT })
		local group = MakeCheck("pipeline.welcomeGuildGroup", "OPT_WELCOME_GUILD_GROUP",
			"OPT_WELCOME_GUILD_GROUP_TIP", 3, { ON, GUILD, WAIT })
		local skip = MakeCheck("pipeline.welcomeGuildSkip", "OPT_WELCOME_GUILD_SKIP",
			"OPT_WELCOME_GUILD_SKIP_TIP", 3, { ON, GUILD, WAIT })
		local _, greetedBox = MakeNumberRow("pipeline.welcomeGuildGreetedFor", "OPT_WELCOME_GUILD_GREETED_FOR",
			"OPT_WELCOME_GUILD_GREETED_FOR_TIP", "OPT_UNIT_MIN_RANGE", 0, 60, 2, { ON, GUILD })

		AlignLabels()
		settingsUI = {
			pane = pane,
			checks = checks,
			numbers = numbers,
			governed = governed,
			alignLabels = AlignLabels,
			enabled = enabled,
			auto = auto,
			whisperHeader = whisperHeader,
			whisper = whisper,
			delay = delayBox,
			guildHeader = guildHeader,
			guild = guild,
			random = random,
			wait = wait,
			skip = skip,
			group = group,
			waitMin = minBox,
			waitMax = maxBox,
			greetedFor = greetedBox,
		}
		RefreshSettings()
	end

	-- ---------------------------------------------------------------------------
	-- Construction
	-- ---------------------------------------------------------------------------

	local function Build()
		-- An initial size, NOT the final one. The settings canvas stretches a
		-- page to fill its content area, which is how a fixed eight-row list
		-- ended up with a screen's worth of empty space beneath it. Everything
		-- below is anchored rather than placed, and the row count is measured at
		-- draw time, so the page uses whatever height it is actually given.
		local lift = PAGE.followup and FOLLOWUP_HEIGHT or 0
		local startRows = PAGE.settings and 6 or FALLBACK_ROWS
		local height = 20 + TAB_HEIGHT + startRows * ROW_HEIGHT + CHROME_HEIGHT + lift

		-- A readable global name per page. These reach the client's namespace
		-- and show up in /framestack and in error text, so
		-- "GuildKeeperTemplatesWelcome" beats "GuildKeeperTemplateswelcome".
		local name = "GuildKeeperTemplates" .. PAGE.key:gsub("^%l", string.upper)
		frame = GK.CanvasPage(name, WIDTH, height + 50, L[PAGE.label])

		local function FitButtonWidth(button, minWidth, pad)
			return GK.Widgets.FitButton(button, minWidth, pad or 16)
		end

		-- The bottom furniture first, because the list anchors to it.
		deleteButton = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
		deleteButton:SetSize(100, 22)
		deleteButton:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -12, 12 + lift)
		deleteButton:SetText(L["TPL_DELETE"])
		FitButtonWidth(deleteButton, 100, 16)

		editorBox = GK.CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
		editorBox:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 12, 42 + lift)
		editorBox:SetPoint("BOTTOMRIGHT", deleteButton, "TOPRIGHT", 0, 8)
		editorBox:SetHeight(60)

		-- What the words become. The tokens are the part people get wrong, and
		-- seeing {name} resolve is worth more than any amount of documentation.
		preview = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		preview:SetPoint("BOTTOMLEFT", editorBox, "TOPLEFT", 2, 8)
		preview:SetPoint("BOTTOMRIGHT", editorBox, "TOPRIGHT", -2, 8)
		preview:SetHeight(32)
		preview:SetJustifyH("LEFT")
		preview:SetJustifyV("BOTTOM")
		preview:SetWordWrap(true)
		preview:SetTextColor(0.6, 0.85, 1.0)
		if preview.SetMaxLines then preview:SetMaxLines(2) end

		editor = CreateFrame("EditBox", nil, editorBox)
		editor:SetPoint("TOPLEFT", editorBox, "TOPLEFT", 8, -6)
		editor:SetPoint("BOTTOMRIGHT", editorBox, "BOTTOMRIGHT", -8, 6)
		editor:SetMultiLine(true)
		editor:SetAutoFocus(false)
		editor:SetFontObject("ChatFontNormal")
		if editor.SetJustifyH then editor:SetJustifyH("LEFT") end
		editor:SetScript("OnEscapePressed", editor.ClearFocus)

		-- How full the line is, on the bottom row beside Delete (2.5.9): one
		-- whisper is 255 bytes, {name} counted at its longest. Each line here
		-- is one whisper, and the box refuses more (OneWhisperBox, top of
		-- this file); a line goes out as one whisper, never in parts.
		counter = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		counter:SetPoint("LEFT", frame, "BOTTOMLEFT", 14, 23 + lift)
		counter:SetPoint("RIGHT", deleteButton, "LEFT", -10, 0)
		counter:SetJustifyH("LEFT")
		counter:SetWordWrap(false)

		editorCap = OneWhisperBox(editor, counter, L["TPL_BYTES_NAME"], function(text)
			-- SelectedEntry, not `Selected`. There is no `Selected`, so this
			-- raised on EVERY KEYSTROKE and the live preview never once worked.
			-- Nothing reported it because no test fired a widget script -- 764
			-- checks and not one of them typed a character. See §1az.
			local template = SelectedEntry()
			if not template then return end

			preview:SetText(GK.Templates.Resolve(text, PreviewCandidate()))

			-- The write, and then the list, so the row under the cursor shows
			-- the words being typed into it.
			if Commit(text) then Refresh() end
		end)

		-- TABS, when there is more than one pool on the page.
		--
		-- Asked for, and they earn it twice over. Stacked sections split the
		-- height three ways and then wasted what was left; one list at a time
		-- gets all of it. And the tab is a label that is always on screen, which
		-- is where the New button belongs -- an add affordance at the foot of a
		-- ten-entry list is below the fold, which is why the add ROW that was
		-- tried first did not survive the pools growing.
		--
		-- PanelTemplates_* and PanelTopTabButtonTemplate were confirmed present
		-- at 12.1.0 in the client's own shipped UI source
		-- (Blizzard_SharedXML/Mainline/SharedUIPanelTemplates.lua) rather than
		-- assumed -- see Guides/AddonDevelopment.md §1bb. Every call is still
		-- guarded: the contract is frame.Tabs, frame.numTabs and
		-- frame.selectedTab, and the switching itself is ours, so losing the
		-- template costs styling rather than function.
		local top = frame.contentTop
		if #PAGE.sections > 1 then
			local tabs = {}
			for s, spec in ipairs(PAGE.sections) do
				local tab = GK.CreateFrame("Button", name .. "Tab" .. s, frame,
					"PanelTopTabButtonTemplate")
				tab:SetID(s)
				tab:SetText(L[spec.label])
				if type(_G.PanelTemplates_TabResize) == "function" then
					pcall(_G.PanelTemplates_TabResize, tab, 24)
				end
				tab:SetScript("OnClick", function(self)
					if type(_G.PanelTemplates_SetTab) == "function" then
						pcall(_G.PanelTemplates_SetTab, frame, self:GetID())
					end
					ShowSection(self:GetID())
				end)
				if s == 1 then
					tab:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, top)
				else
					tab:SetPoint("TOPLEFT", tabs[s - 1], "TOPRIGHT", 3, 0)
				end
				tabs[s] = tab
			end

			frame.Tabs = tabs
			if type(_G.PanelTemplates_SetNumTabs) == "function" then
				pcall(_G.PanelTemplates_SetNumTabs, frame, #tabs)
			end
			if type(_G.PanelTemplates_SetTab) == "function" then
				pcall(_G.PanelTemplates_SetTab, frame, 1)
			end
			top = top - TAB_HEIGHT
		end

		newButton = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
		newButton:SetSize(90, 22)
		newButton:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -12, top - 2)
		newButton:SetText(L["TPL_NEW"])
		FitButtonWidth(newButton, 90, 16)
		newButton.adder = true
		newButton:SetScript("OnClick", function()
			AddTo(active)
			editor:ClearFocus()
			Refresh()
		end)


		-- The Delete handler. It went missing when the chrome was moved to be
		-- built first: the button was still created, still enabled and disabled
		-- correctly by Refresh, and did nothing at all when pressed.
		--
		-- Nothing caught it. There is no test that deletes a template through
		-- the UI, and a button with no OnClick raises nothing -- it is the §1az
		-- shape again, one level up: the widget existed, so the page built and
		-- every check about it passed. Found by Tests/reach-audit.py, which
		-- noticed that Templates.Remove and Templates.RemoveWelcome had no
		-- callers outside the suite.
		deleteButton:SetScript("OnClick", function()
			if not selected.section then return end
			local channel = SelectedChannel()

			if not channel then
				if not selected.id then return end
				-- The counts survive deletion and still appear in the results
				-- view as a dimmed row: the sends happened, and a leaderboard
				-- that hid them would not add up.
				GK.Templates.Remove(selected.id)
			else
				if not SelectedEntry() then return end
				GK.Templates.RemoveWelcome(channel, selected.index)
			end

			SelectFirst()
			editor:ClearFocus()
			Refresh()
		end)

		-- The list area: everything between the tab row and the preview. Both
		-- edges are anchored, so its height is whatever is left over -- which is
		-- the entire point, and the reason the row count is measured rather than
		-- declared.
		listBox = GK.CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
		listBox:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, top - 26)
		listBox:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, top - 26)
		listBox:SetPoint("BOTTOM", preview, "TOP", 0, 6)

		listArea = CreateFrame("Frame", nil, frame)
		listArea:SetPoint("TOPLEFT", listBox, "TOPLEFT", 4, -4)
		listArea:SetPoint("BOTTOMRIGHT", listBox, "BOTTOMRIGHT", -4, 4)

		for s = 1, #PAGE.sections do
			local spec = PAGE.sections[s]
			local section = { rows = {}, offset = 0 }
			if not spec.settings then
				section.list = CreateFrame("Frame", nil, listArea)
				section.list:SetAllPoints(listArea)

				section.slider = GK.CreateFrame("Slider", nil, section.list,
					"UIPanelScrollBarTemplate")
				-- The template's own OnValueChanged calls GetParent():SetVerticalScroll, which only a ScrollFrame has.
				section.slider:SetScript("OnValueChanged", nil)
				section.slider:SetPoint("TOPRIGHT", section.list, "TOPRIGHT", -2, -16)
				section.slider:SetPoint("BOTTOMRIGHT", section.list, "BOTTOMRIGHT", -2, 16)
				section.slider:SetMinMaxValues(0, 0)
				section.slider:SetValueStep(1)
				section.slider:SetObeyStepOnDrag(true)
				section.slider:SetValue(0)
				section.slider:SetScript("OnValueChanged", function(_, value)
					section.offset = math.floor(value + 0.5)
					Refresh()
				end)
				section.list:EnableMouseWheel(true)
				section.list:SetScript("OnMouseWheel", function(_, delta)
					section.slider:SetValue(section.slider:GetValue() - delta)
				end)
			end
			sections[s] = section
		end

		-- The follow-up, guild-line, greeting-words, and Settings tab boxes are
		-- built LAST so the multiline template editor above stays the first
		-- untemplated edit box on the page.
		if PAGE.followup then BuildFollowup() end
		if PAGE.guildLine then
			guildLine = BuildSettingBox("pipeline.welcomeGuildLine", "TPL_GUILDLINE_LABEL",
				GUILDLINE_BOTTOM, GUILDLINE_MAX_LETTERS, function()
					local h = GK.Census and GK.Census.JoinNumberHealth and GK.Census.JoinNumberHealth()
					local nextNum = h and h.nextNumber or nil
					return format(L["TPL_GUILDLINE_TIP"], nextNum and GK.Text.Ordinal(nextNum) or "?")
				end)
			censusHealth = GK.Style.Text(frame, "HINT")
			censusHealth:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, top - 3)
			censusHealth:SetPoint("RIGHT", newButton, "LEFT", -10, 0)
			censusHealth:SetHeight(GK.Style.LinesHeight(1, "HINT", 18))
			censusHealth:SetJustifyH("LEFT")
			if censusHealth.SetJustifyV then censusHealth:SetJustifyV("MIDDLE") end
			censusHealth:SetWordWrap(false)
			if censusHealth.SetMaxLines then censusHealth:SetMaxLines(1) end
			censusHealthHit = AttachLabelTip(censusHealth, L["TPL_CENSUS_HEALTH_TITLE"], function()
				local h = GK.Census and GK.Census.JoinNumberHealth and GK.Census.JoinNumberHealth()
				if not h or h.nextNumber == nil then return L["TPL_CENSUS_HEALTH_TIP"] end
				local g = h.grades or {}
				local summary = format(L["DIAG_CENSUS_NUMBERS"],
					GK.GroupDigits(h.numbered), GK.GroupDigits(h.total),
					GK.GroupDigits(h.unnumbered), GK.GroupDigits(h.gaps),
					GK.GroupDigits(h.duplicates), GK.Text.Ordinal(h.nextNumber),
					GK.GroupDigits(g.known or 0), GK.GroupDigits(g.logged or 0),
					GK.GroupDigits(g.observed or 0), GK.GroupDigits(g.since or 0)):gsub("^%s+", "")
				return L["TPL_CENSUS_HEALTH_TIP"] .. "\n\n" .. summary
			end)
		end
		if PAGE.greetings then
			greetings = BuildSettingBox("pipeline.welcomeGuildGreetings", "TPL_GREETINGS_LABEL",
				GREETINGS_BOTTOM, GREETINGS_MAX_LETTERS, L["TPL_GREETINGS_TIP"])
		end
		if PAGE.settings then BuildSettingsTab(top) end
		LayoutForTab()

		-- Redraw when the panel resizes, because the row count is a function of
		-- the height. Without this the page keeps whatever count it computed the
		-- first time it was shown.
		frame:SetScript("OnSizeChanged", function() Refresh() end)

		frame:SetScript("OnShow", function()
			LayoutForTab()
			local spec = PAGE.sections[active]
			if not selected.section and not (spec and spec.settings) then SelectFirst() end
			Refresh()
		end)
	end

	Build()
	return { page = frame, Refresh = Refresh, key = PAGE.key, label = PAGE.label,
	         followup = followup, guildLine = guildLine, greetings = greetings,
	         settings = settingsUI,
	         censusHealth = censusHealth, censusHealthHit = censusHealthHit,
	         tokens = function() return guildLine and guildLine.label end,
	         editor = editor, counter = counter }
end

-- ---------------------------------------------------------------------------
-- The Info message page
-- ---------------------------------------------------------------------------

--- The guild description the candidate queue's Info button whispers, ONE BOX
--- PER WHISPER since 2.5.9. The guild lead, 2026-11-19: "this should support
--- multi line template setup that doesn't allow me to type more than one
--- message will fit". Until then it was one free-text box that took any
--- length and said afterwards how many whispers it would make.
---
--- Each box is one line of `pipeline.infoMessage` and one whisper, sent top to
--- bottom (Actions.InfoParts). Each refuses a keystroke that would take it
--- over one whisper, {name} counted at its longest, and says how full it is
--- (OneWhisperBox, top of this file). "Add whisper" puts an empty box at the
--- end, Remove takes one out; a blank box is kept but sends nothing.
---
--- A page of its own rather than a section of the list builder above: there is
--- nothing to pick, rotate or enable, just the words in order. Writes through
--- as the player types, like every editor in the panel; "Reset to default"
--- brings the shipped whispers back.
local INFO_HEIGHT = 470               -- 420, and the page's title (GK.Style.PageHeader)
local INFO_MAX_WHISPERS = 24          -- the rule's own limit (Data/Config.lua)
local INFO_ROW_HEIGHT = 86            -- label 18 + box 60 + gap 8
local INFO_BOX_HEIGHT = 60            -- three lines of the chat font: measured when the page is built
local INFO_FALLBACK_ROWS = 3          -- when nothing can be measured (headless)

local function NewInfoPanel()
	local frame, parts, addButton, resetButton, listArea, slider
	local rows, offset = {}, 0
	local Refresh

	local function Sample()
		local candidate = GK.Queue.Peek()
		if candidate then return candidate end
		return { name = L["TPL_SAMPLE_NAME"], level = GK.MaxLevel(),
		         className = L["TPL_SAMPLE_CLASS"], zone = L["TPL_SAMPLE_ZONE"] }
	end

	--- The saved whispers, one per box, at least one so there is a box to type in.
	local function Lines()
		local lines = GK.Templates.Lines(GK.Config.Get("pipeline.infoMessage") or "")
		if #lines == 0 then lines[1] = "" end
		return lines
	end

	local function Save(lines)
		local ok, reason = GK.Config.Set("pipeline.infoMessage", table.concat(lines, "\n"))
		if not ok and reason then GK.Warn(reason) end
		return ok
	end

	--- How many whispers go, said under the boxes: a blank box sends nothing.
	local function ShowParts()
		local n = #GK.Actions.InfoParts(Sample())
		if n == 0 then
			parts:SetText(L["INFO_EMPTY"])
		elseif n == 1 then
			parts:SetText(L["TPL_INFO_PARTS_ONE"])
		else
			parts:SetText(format(L["TPL_INFO_PARTS"], n))
		end
	end

	--- How many boxes fit, measured; INFO_FALLBACK_ROWS when nothing is.
	local function Fit()
		local height = listArea:GetHeight() or 0
		if height < INFO_ROW_HEIGHT then return INFO_FALLBACK_ROWS end
		return math.max(1, math.floor((height + 8) / INFO_ROW_HEIGHT))
	end

	local function Row(i)
		if rows[i] then return rows[i] end
		local row = CreateFrame("Frame", nil, listArea)
		row:SetHeight(INFO_ROW_HEIGHT - 8)
		row:SetPoint("TOPLEFT", listArea, "TOPLEFT", 0, -(i - 1) * INFO_ROW_HEIGHT)
		row:SetPoint("RIGHT", listArea, "RIGHT", -22, 0)

		row.remove = GK.CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
		row.remove:SetSize(80, 18)
		row.remove:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
		row.remove:SetText(L["TPL_INFO_REMOVE"])
		local fs = row.remove.GetFontString and row.remove:GetFontString()
		local sw = fs and fs.GetStringWidth and fs:GetStringWidth() or 0
		row.remove:SetWidth(math.max(80, math.ceil(sw + 16)))

		row.label = GK.Style.Text(row, "LABEL")
		row.label:SetPoint("TOPLEFT", row, "TOPLEFT", 2, -2)
		row.label:SetHeight(18)
		row.label:SetJustifyH("LEFT")
		row.label:SetWordWrap(false)

		row.counter = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		row.counter:SetPoint("TOPRIGHT", row.remove, "TOPLEFT", -10, -2)
		row.counter:SetHeight(18)
		row.counter:SetJustifyH("RIGHT")
		row.counter:SetWordWrap(false)

		row.box = GK.CreateFrame("Frame", nil, row, "InsetFrameTemplate")
		row.box:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -20)
		row.box:SetPoint("RIGHT", row, "RIGHT", 0, 0)
		row.box:SetHeight(INFO_BOX_HEIGHT - 2)

		row.editor = CreateFrame("EditBox", nil, row.box)
		row.editor:SetPoint("TOPLEFT", row.box, "TOPLEFT", 8, -6)
		row.editor:SetPoint("BOTTOMRIGHT", row.box, "BOTTOMRIGHT", -8, 6)
		row.editor:SetMultiLine(true)
		row.editor:SetAutoFocus(false)
		row.editor:SetFontObject("ChatFontNormal")
		if row.editor.SetJustifyH then row.editor:SetJustifyH("LEFT") end
		row.editor:SetScript("OnEscapePressed", row.editor.ClearFocus)

		row.cap = OneWhisperBox(row.editor, row.counter, L["TPL_BYTES"], function(text)
			local lines = Lines()
			if not row.index or not lines[row.index] or lines[row.index] == text then return end
			lines[row.index] = text
			Save(lines)
			ShowParts()
		end)

		row.remove:SetScript("OnClick", function()
			local lines = Lines()
			if not row.index or not lines[row.index] then return end
			if #lines > 1 then
				table.remove(lines, row.index)
			else
				lines[1] = ""   -- the last box empties rather than goes
			end
			GK.Widgets.LeaveBoxes(rows)
			Save(lines)
			Refresh()
		end)

		rows[i] = row
		return row
	end

	Refresh = function()
		if not frame or not frame:IsVisible() then return end
		local lines = Lines()
		local fit = Fit()
		local overflow = math.max(0, #lines - fit)
		if offset > overflow then offset = overflow end
		slider:SetMinMaxValues(0, overflow)
		slider:SetShown(overflow > 0)

		for i = 1, math.max(fit, #rows) do
			local index = offset + i
			if i <= fit and lines[index] then
				local row = Row(i)
				GK.Widgets.HoldLine(row, index)
				row.label:SetText(format(L["TPL_INFO_WHISPER"], index))
				if not row.editor:HasFocus() then
					row.cap.Set(lines[index])
					row.editor:SetCursorPosition(0)
				end
				row:Show()
			elseif rows[i] then
				rows[i].index = nil
				rows[i]:Hide()
			end
		end

		addButton:SetEnabled(#lines < INFO_MAX_WHISPERS)
		ShowParts()
	end

	-- Three lines of the chat font at the client's text size now (60 at 100%; GK.Style.LinesHeight).
	INFO_BOX_HEIGHT = GK.Style.LinesHeight(3, "INPUT", 60)
	INFO_ROW_HEIGHT = INFO_BOX_HEIGHT + 26
	frame = GK.CanvasPage("GuildKeeperTemplatesInfo", WIDTH, INFO_HEIGHT, L["TPL_POOL_INFO"])

	local function FitButtonWidth(button, minWidth, pad)
		return GK.Widgets.FitButton(button, minWidth, pad or 16)
	end

	local intro = GK.Style.Text(frame, "BODY")
	intro:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, frame.contentTop)
	intro:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, frame.contentTop)
	intro:SetWordWrap(true)
	intro:SetText(format(L["TPL_INFO_INTRO"], GK.CHAT_LIMIT, GK.Templates.WORST_BYTES.name))

	resetButton = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	resetButton:SetSize(130, 22)
	resetButton:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -12, 12)
	resetButton:SetText(L["TPL_INFO_RESET"])
	FitButtonWidth(resetButton, 130, 16)

	addButton = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	addButton:SetSize(120, 22)
	addButton:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 12, 12)
	addButton:SetText(L["TPL_INFO_ADD"])
	FitButtonWidth(addButton, 120, 16)

	parts = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	parts:SetPoint("LEFT", addButton, "RIGHT", 12, 0)
	parts:SetPoint("RIGHT", resetButton, "LEFT", -10, 0)
	parts:SetJustifyH("LEFT")
	parts:SetWordWrap(false)
	parts:SetTextColor(0.6, 0.85, 1.0)

	listArea = CreateFrame("Frame", nil, frame)
	listArea:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", -2, -12)
	listArea:SetPoint("RIGHT", frame, "RIGHT", -12, 0)
	listArea:SetPoint("BOTTOM", resetButton, "TOP", 0, 10)

	slider = GK.CreateFrame("Slider", nil, listArea, "UIPanelScrollBarTemplate")
	-- The template's own OnValueChanged calls GetParent():SetVerticalScroll, which only a ScrollFrame has.
	slider:SetScript("OnValueChanged", nil)
	slider:SetPoint("TOPRIGHT", listArea, "TOPRIGHT", -2, -16)
	slider:SetPoint("BOTTOMRIGHT", listArea, "BOTTOMRIGHT", -2, 16)
	slider:SetMinMaxValues(0, 0)
	slider:SetValueStep(1)
	slider:SetObeyStepOnDrag(true)
	slider:SetValue(0)
	slider:SetScript("OnValueChanged", function(_, value)
		offset = math.floor(value + 0.5)
		Refresh()
	end)
	listArea:EnableMouseWheel(true)
	listArea:SetScript("OnMouseWheel", function(_, delta)
		slider:SetValue(slider:GetValue() - delta)
	end)
	listArea:SetScript("OnSizeChanged", function() Refresh() end)

	addButton:SetScript("OnClick", function()
		local lines = Lines()
		if #lines >= INFO_MAX_WHISPERS then return end
		lines[#lines + 1] = ""
		if not Save(lines) then return end
		-- Scrolled to the end, so the new box is on screen, and focused, so
		-- the next keystroke lands in it.
		offset = math.max(0, #lines - Fit())
		slider:SetValue(offset)
		Refresh()
		for _, row in ipairs(rows) do
			if row.index == #lines then row.editor:SetFocus() end
		end
	end)

	resetButton:SetScript("OnClick", function()
		GK.Config.Reset("pipeline.infoMessage")
		for _, row in ipairs(rows) do row.editor:ClearFocus() end
		offset = 0
		slider:SetValue(0)
		Refresh()
	end)

	frame:SetScript("OnShow", function() Refresh() end)

	-- Built now, so the first box exists before the page is first shown (the
	-- simulator audit types into the first edit box it finds).
	Row(1)

	return { page = frame, Refresh = Refresh, key = "info", label = "TPL_POOL_INFO",
	         rows = rows, add = addButton, reset = resetButton, parts = parts,
	         slider = slider, intro = intro, editor = rows[1].editor }
end

-- ---------------------------------------------------------------------------
-- The flyer (2.8.2)
-- ---------------------------------------------------------------------------
-- The guild lead, 2026-11-21: "there should be a no button ... and then the
-- info changes to a, well since you said no here is my flyer sort of
-- attitude ... and they get a sort of info in the response and it ends in ty,
-- glhf". The words the queue's Flyer button whispers to someone marked No:
-- one whisper, edited here beside the Info message (his rule: settings, not
-- slash commands), {name} counted at its longest, "Reset to default" to get
-- the shipped one back.
local FLYER_HEIGHT = 350              -- 300, and the page's title (GK.Style.PageHeader)

local function NewFlyerPanel()
	local frame = GK.CanvasPage("GuildKeeperTemplatesFlyer", WIDTH, FLYER_HEIGHT, L["TPL_POOL_FLYER"])

	local intro = GK.Style.Text(frame, "BODY")
	intro:SetPoint("TOPLEFT", frame, "TOPLEFT", 14, frame.contentTop)
	intro:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -14, frame.contentTop)
	intro:SetWordWrap(true)
	intro:SetText(format(L["FLYER_INTRO"], GK.CHAT_LIMIT, GK.Templates.WORST_BYTES.name))

	local counter = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	counter:SetPoint("TOPRIGHT", intro, "BOTTOMRIGHT", 0, -12)
	counter:SetHeight(18)
	counter:SetJustifyH("RIGHT")
	counter:SetWordWrap(false)

	local box = GK.CreateFrame("Frame", nil, frame, "InsetFrameTemplate")
	box:SetPoint("TOPLEFT", intro, "BOTTOMLEFT", -2, -32)
	box:SetPoint("RIGHT", frame, "RIGHT", -12, 0)
	box:SetHeight(INFO_BOX_HEIGHT + 20)

	local editor = CreateFrame("EditBox", nil, box)
	editor:SetPoint("TOPLEFT", box, "TOPLEFT", 8, -6)
	editor:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -8, 6)
	editor:SetMultiLine(true)
	editor:SetAutoFocus(false)
	editor:SetFontObject("ChatFontNormal")
	if editor.SetJustifyH then editor:SetJustifyH("LEFT") end
	editor:SetScript("OnEscapePressed", editor.ClearFocus)

	local resetButton = GK.CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	resetButton:SetSize(130, 22)
	resetButton:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -12, 12)
	resetButton:SetText(L["TPL_INFO_RESET"])
	local rfs = resetButton.GetFontString and resetButton:GetFontString()
	local rsw = rfs and rfs.GetStringWidth and rfs:GetStringWidth() or 0
	resetButton:SetWidth(math.max(130, math.ceil(rsw + 16)))

	local preview = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	preview:SetPoint("TOPLEFT", box, "BOTTOMLEFT", 2, -10)
	preview:SetPoint("TOPRIGHT", box, "BOTTOMRIGHT", -2, -10)
	preview:SetPoint("BOTTOM", resetButton, "TOP", 0, 8)
	preview:SetJustifyH("LEFT")
	if preview.SetJustifyV then preview:SetJustifyV("TOP") end
	preview:SetWordWrap(true)
	preview:SetTextColor(0.6, 0.85, 1.0)

	local function ShowPreview(text)
		local sample = { name = L["TPL_SAMPLE_NAME"] }
		preview:SetText(format(L["FLYER_PREVIEW"], GK.Templates.Resolve(text or "", sample) or ""))
	end

	local cap = OneWhisperBox(editor, counter, L["TPL_BYTES_NAME"], function(text)
		local ok, reason = GK.Config.Set("pipeline.flyerMessage", text)
		if not ok and reason then GK.Warn(reason) end
		ShowPreview(text)
	end)

	local function Refresh()
		local text = GK.Config.Get("pipeline.flyerMessage") or ""
		if not editor:HasFocus() then
			cap.Set(text)
			editor:SetCursorPosition(0)
		end
		ShowPreview(text)
	end
	resetButton:SetScript("OnClick", function()
		GK.Config.Reset("pipeline.flyerMessage")
		editor:ClearFocus()
		Refresh()
	end)
	frame:SetScript("OnShow", function() Refresh() end)

	return { page = frame, Refresh = Refresh, key = "flyer", label = "TPL_POOL_FLYER",
	         editor = editor, counter = counter, preview = preview, reset = resetButton, intro = intro }
end

-- ---------------------------------------------------------------------------
-- Visibility
-- ---------------------------------------------------------------------------

local panels

--- The panels, built on first ask.
---
--- Built here rather than in OnEnable because the settings panel registers
--- pages during ITS OnEnable, and module phase order is the .toc's business,
--- not a thing to depend on: whichever runs first, the pages exist when they
--- are asked for.
--- Only the pages whose feature is on (2026-11-30), in the order they always had: Whispers, Welcomes, Info
--- Message, Flyer. A feature switched on after the panels were built adds its page at the next restart, as the
--- core says when it happens (CAPABILITY_LATE).
function UI.Panels()
	if not panels then
		panels = {}
		for i = 1, #PAGES do
			if GK.IsActive(PAGES[i].capability) then panels[#panels + 1] = NewPanel(i) end
		end
		if GK.IsActive("recruiting") then
			panels[#panels + 1] = NewInfoPanel()
			panels[#panels + 1] = NewFlyerPanel()
		end
	end
	return panels
end

--- The page for one pool, by key.
function UI.Page(key)
	for _, panel in ipairs(UI.Panels()) do
		if panel.key == key then return panel.page end
	end
	return nil
end

--- Brings the first of them up in the settings panel.
---
--- Not a window any more, so there is nothing to toggle: opening the panel to a
--- page that is already open is the same page. Kept under the old names because
--- the minimap menu and the slash commands say "show me this", and neither
--- should have to know where it now lives.
function UI.Show()
	local first = UI.Panels()[1]
	return first ~= nil and GK.Settings.OpenTo("templates:" .. first.key) or false
end

--- The Welcomes page (2026-11-30, GuildKeeper_Welcomer's minimap entry and /gk welcome).
function UI.ShowWelcome()
	return GK.Settings.OpenTo("templates:welcome")
end

UI.Toggle = UI.Show

function UI.IsShown()
	for _, panel in ipairs(UI.Panels()) do
		if panel.page:IsShown() then return true end
	end
	return false
end

--- The pages' place in the options panel, contributed once by this shared module (2026-11-30; it was
--- UI/RecruitingSettings.lua's until then), so the order is the same whichever of Recruiter and Welcomer is on.
--- Each page carries its own name -- DISTINCT from every section, since the panel lists sections and pages in one
--- sidebar and a repeated name appears twice with nothing to tell the two apart. That shipped once.
local contributed = false
function UI:OnInit()
	if contributed then return end
	contributed = true
	-- Each page under the entry of the plugin whose feature it is (2026-12-01): the Welcomes page is
	-- GuildKeeper Welcomer's, the recruiting pools (Whispers, Info Message, Flyer) GuildKeeper Recruiter's.
	local owner = {}
	for _, page in ipairs(PAGES) do owner[page.key] = page.capability end
	GK.Settings.AddPages(function()
		local out = {}
		for _, panel in ipairs(UI.Panels()) do
			out[#out + 1] = { key = "templates:" .. panel.key, label = panel.label, page = panel.page,
				capability = owner[panel.key] or "recruiting" }
		end
		return out
	end, { capability = "recruiting" })
end

function UI:OnEnable()
	-- Not gated on a setting any more. These are pages of the options panel,
	-- and a page that exists only when a checkbox is ticked is a page nobody
	-- can find in order to untick it. The gate was `ui.mainWindow`, which went
	-- away with the window it named.
	for _, panel in ipairs(UI.Panels()) do
		GK.Bus.Subscribe("changed", panel.Refresh)
	end
end
