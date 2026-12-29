-- Path of Building
--
-- One-click build setup backed by ordinary, independently saved PoB config sets.
-- This module owns the setup lifecycle and actions, the inline scan
-- markers beside its options, the Details, scan, preference and Other settings
-- popups, and the lifecycle of generated config sets: creation, regeneration
-- when the build changes, and the override layer for values the player edits
-- in a generated set. Depends on
-- ConfigAutoScan, ConfigAutoInventory, ConfigAutoModel, ConfigAutoRulesBuild,
-- ConfigAutoRulesCombat and ConfigOptions; no other ConfigAuto module requires it.
--
-- Fields this module keeps on the ConfigTab (config):
--   autoSetupCache     weak-keyed: generated set -> { stamp, hash, baseline, summary, generated, failed }
--   autoSavedSettings  saved build preferences while pending or kept
--   autoAskSettings    prompt before the first update with different preferences
--   autoSetupRevision  build.outputRevision the last Refresh saw
--   autoSettleTime     GetTime() of the last rebuild; both debounced jobs wait refreshDelay after it
--   autoSetupPending   { set, stamp } while the active generated set waits to regenerate
--   autoCheckPending   true while a marker check waits for the build to settle or runs
--   autoCheckScan      the unfinished automatic marker scan, resumed each frame
--   autoCheckViewTime  GetTime() since which the Configuration tab has shown the indicators
--   autoSetupError     true after a failed regeneration, until one succeeds
--   autoDetectMarkers  var -> marker control, filled by AddMarker
--   autoFitMarkers     the markers of dropdowns, which are narrowed while their marker is shown
--   markerStatusFrame  per-draw-pass cache of marker statuses, set by ConfigTab:Draw
--
-- Settings on main: showAutoConfigureUI (Options) turns the whole feature off: no
-- overview, no markers and no work per frame; showAutoConfigureMarkers ("Show
-- scan indicators" in All settings) hides only the markers and stops their automatic check.
local t_insert = table.insert
local t_concat = table.concat
local m_min = math.min

local M = { }
local scanner = require("Modules.ConfigAutoScan")
local support = require("Modules.ConfigAutoInventory").Support
local model = require("Modules.ConfigAutoModel")
local preferences, plainText, policy = model.Preferences, model.Text, model.Policy
local optionsByName = model.optionsByName
local guided = require("Modules.ConfigAutoRulesBuild").Guided
local bypassSkills = require("Modules.ConfigAutoRulesBuild").Choices.bypassSkills
local windows = require("Modules.ConfigAutoRulesCombat").Windows
local stuns = require("Modules.ConfigAutoRulesCombat").Stuns
local options = require("Modules.ConfigOptions")

-- Debounce: the active setup regenerates, and a stale marker record is checked
-- again, once the build has gone this many milliseconds without a rebuild, so a
-- run of edits causes one scan and one undo step rather than one per edit.
M.refreshDelay = 400
-- Milliseconds per frame the automatic marker check may spend scanning
M.scanBudget = 8
-- Marks a value the user cleared after the setup had set it
M.CLEARED = { }
local CLEARED = M.CLEARED

function M.IsActivity(value)
	return value == "boss" or value == "maps"
end

-- Whether the feature is shown at all (Options), and whether its markers are
function M.Enabled()
	return main.showAutoConfigureUI ~= false
end
local function markersShown()
	return M.Enabled() and main.showAutoConfigureMarkers ~= false
end

-- Reason shown for a set value whose requirements the build no longer meets
function M.InvalidSettingReason(config, varData)
	return scanner.GetInvalidSettingReason(config, varData)
end

-- ============================================================================
-- Text wrapping shared by markers, popups and Details
-- ============================================================================

-- Splits text into paragraphs on newlines and word-wraps each one to width.
-- An empty paragraph is kept as "" so callers can show a gap between paragraphs.
function M.WrapParagraphs(text, height, width)
	local lines = { }
	for paragraph in (text .. "\n"):gmatch("(.-)\n") do
		if paragraph == "" then
			t_insert(lines, "")
		else
			for _, line in ipairs(main:WrapString(paragraph, height, width)) do t_insert(lines, line) end
		end
	end
	return lines
end

-- Adds wrapped text to a tooltip, one line per wrapped line and a separator per blank paragraph
function M.AddWrappedTooltip(tooltip, text, height, width)
	for _, line in ipairs(M.WrapParagraphs(text, height, width)) do
		if line == "" then tooltip:AddSeparator(5) else tooltip:AddLine(height, "^7" .. line) end
	end
end

-- ============================================================================
-- Markers
-- ============================================================================

-- Adds the inline scan indicator beside a Configuration control: a green check for
-- a value the scan applied, a red cross for a known problem, or an orange question
-- mark (click for details) when the value needs the player's confirmation.
-- Options the scanner does not cover get no indicator. isNativeInvalid is the
-- ConfigTab check for a set value whose requirements the build no longer meets.
function M.AddMarker(config, control, varData, isNativeInvalid)
	if not varData.var or not support.GetAssessment(varData).supported then return end
	local var = varData.var
	local marker = new("TooltipLabelControl"):TooltipLabelControl({ "LEFT", control, "RIGHT" }, { 4, 0, 12, 12 }, "")
	-- The plain status is asked for several times while drawing one frame
	-- (shown, icon, click); ConfigTab:Draw provides markerStatusFrame so it is
	-- computed once per draw pass.
	marker.GetStatus = function(_, details)
		if details then return scanner.GetSettingCheck(config, var, isNativeInvalid(), true) end
		local frame = config.markerStatusFrame
		local cached = frame and frame[var]
		if not cached then
			cached = { scanner.GetSettingCheck(config, var, isNativeInvalid()) }
			if frame then frame[var] = cached end
		end
		return cached[1]
	end
	marker.iconFunc = function(x, y, width, height)
		local status = marker:GetStatus()
		if status == "passed" then
			SetDrawColor(0.42, 0.87, 0.50)
			main:DrawCheckMark(x + width / 2, y + height / 2, m_min(width, height) - 1)
		elseif status then
			SetDrawColor(1, 1, 1)
			-- "CENTER_X" centres on the given x; plain "CENTER" centres on the screen
			DrawString(x + width / 2, y, "CENTER_X", height, "VAR", status == "failed" and colorCodes.UNSUPPORTED .. "x" or colorCodes.WARNING .. "?")
		end
		SetDrawColor(1, 1, 1)
	end
	marker.tooltipFunc = function(tooltip)
		tooltip:Clear()
		local status, title, reason = marker:GetStatus(true)
		if not status then return end
		tooltip:AddLine(14, "^7" .. title)
		tooltip:AddSeparator(5)
		M.AddWrappedTooltip(tooltip, plainText.Plain(reason), 14, 520)
		if status == "review" then tooltip:AddLine(14, colorCodes.WARNING .. "Click to review") end
	end
	marker.canClick = function() return marker:GetStatus() == "review" end
	marker.onClick = function()
		local _, title, reason = marker:GetStatus(true)
		main:OpenMessagePopup(title, t_concat(M.WrapParagraphs(plainText.Plain(reason), 16, 450), "\n"))
	end
	-- Most options are unset and have no status, so that cheap check runs before
	-- the native control's visibility. IsShown skips the generic anchor check,
	-- which would evaluate the same control:IsShown() a second time per frame.
	marker.shown = function()
		return markersShown() and marker:GetStatus() ~= nil and control:IsShown()
	end
	marker.IsShown = marker.shown
	config.autoDetectMarkers[var] = marker
	if control._className == "DropDownControl" then
		-- A dropdown reaches the edge of its section; see M.FitMarkers
		control.autoFullWidth = control.width
		t_insert(config.autoFitMarkers, marker)
		marker.fitControl = control
	end
	t_insert(config.controls, marker)
	return marker
end

-- Pixels a dropdown gives up while its marker is shown
local markerRoom = 10

-- A dropdown fills its row up to the edge of the section, so it keeps PoB's normal
-- width and is only narrowed while its marker is shown beside it. Called by
-- ConfigTab:Draw once per frame, before the controls are drawn.
function M.FitMarkers(config)
	local shown = markersShown()
	for _, marker in ipairs(config.autoFitMarkers) do
		local control = marker.fitControl
		local width = control.autoFullWidth - ((shown and marker:GetStatus() ~= nil) and markerRoom or 0)
		if control.width ~= width then
			control.width = width
			if not control.enableDroppedWidth then control.droppedWidth = width end
		end
	end
end

-- Tooltip line naming the selected value of a dropdown that is narrowed for its
-- marker and cuts the value off; nil otherwise.
function M.ClippedSelection(control)
	if not control.autoFullWidth or control.width >= control.autoFullWidth then return end
	local width, height = control:GetSize()
	local selected = control.list[control.selIndex]
	local label = type(selected) == "table" and selected.label or selected
	if label and DrawStringWidth(height - 4, "VAR", label) > width - height then
		return "^7" .. label
	end
end

-- ============================================================================
-- Generated config sets
-- ============================================================================

-- The manual set a generated set was made from, or nil for a manual set
local function baseFor(config, set)
	local base = set and config.configSets[set.autoBaseId]
	return base and not base.autoActivity and base or nil
end

-- The active config set when it is a generated one
function M.Active(config)
	local set = config.configSets[config.activeConfigSetId]
	return baseFor(config, set) and set or nil
end

-- Deterministic text form of plain data, so two build states compare by string
local function serialize(value, out)
	local kind = type(value)
	if kind == "table" then
		local keys = { }
		for key in pairs(value) do t_insert(keys, key) end
		table.sort(keys, function(a, b)
			if type(a) ~= type(b) then return type(a) < type(b) end
			return a < b
		end)
		t_insert(out, "{")
		for _, key in ipairs(keys) do
			t_insert(out, tostring(key) .. "=")
			serialize(value[key], out)
			t_insert(out, ",")
		end
		t_insert(out, "}")
	elseif kind == "string" then
		t_insert(out, "s" .. #value .. ":" .. value)
	else
		t_insert(out, kind:sub(1, 1) .. tostring(value))
	end
end

local function textOf(value)
	local out = { }
	serialize(value, out)
	return t_concat(out)
end

-- Everything a generated setup is derived from, as one string. Building it is far
-- cheaper than a scan, so it decides whether the active setup needs one at all.
-- Its SHA-1 is saved with the set so a loaded set knows whether it is current.
local function sourceStamp(config, base, set)
	local build = config.build
	local items = { }
	for name, slot in pairs(build.itemsTab.slots) do
		local item = slot.selItemId and build.itemsTab.items[slot.selItemId]
		items[name] = { slot.selItemId or 0, slot.active == true, item and item.raw or "" }
	end
	local groups = scanner.SkillSources(build)
	local spec = build.spec
	local nodes = { }
	if spec then
		for id in pairs(spec.allocNodes) do t_insert(nodes, id) end
		table.sort(nodes)
		-- Tattoos replace the node but keep its id
		for id, node in pairs(spec.hashOverrides) do nodes["tattoo" .. id] = node.dn end
	end
	return textOf({
		base.id, base.input, base.placeholder, base.customModsList or { },
		items, build.itemsTab.activeItemSetId or 0, secondaryWeapons = build.itemsTab.activeItemSet.useSecondWeaponSet or nil,
		groups, build.skillsTab.activeSkillSetId or 0, build.mainSocketGroup or 0,
		nodes, spec and spec.masterySelections or { },
		spec and { spec.treeVersion, spec.curClassId, spec.curAscendClassId, spec.curSecondaryAscendClassId } or { },
		scanner.PartySources(build), build.spectreList or { }, build.autoConfigureQuestEvidence or { }, build.characterLevel or 0,
		preferences.Key(preferences.ForSetup(config, set), true),
	})
end

-- Saved with a generated set so a loaded one knows whether it is still current: the
-- hash of the sources its values were made from, which for a set that has not been
-- regenerated since the build changed (it was not the active one) are not the
-- build's sources at the time of saving.
function M.SourceHash(config, set)
	if not baseFor(config, set) then return nil end
	local state = config.autoSetupCache[set]
	if not state then return set.autoSourceHash end
	-- After a failed regeneration the values are older than the remembered sources
	if state.failed then return nil end
	-- A loaded set observes the current build to detect future changes, but
	-- its values still belong to the saved sources until it is regenerated.
	if state.loaded then return state.hash end
	return state.stamp and common.sha1(state.stamp) or state.hash
end

-- Values the user changed in a generated set since it was last generated. They
-- are re-applied after every regeneration until the set is explicitly refreshed.
function M.CaptureOverrides(config, set)
	local overrides = set.autoOverrides or { }
	local state = config.autoSetupCache[set]
	local baseline = state and state.baseline
	if baseline then
		overrides = copyTable(baseline.overrides or { }, true)
		local vars = { }
		for var in pairs(set.input) do vars[var] = true end
		for var in pairs(baseline.input) do vars[var] = true end
		for var in pairs(vars) do
			local value = set.input[var]
			if not model.SameValue(var, value, baseline.input[var]) then
				overrides[var] = value == nil and CLEARED or value
			end
		end
	end
	set.autoOverrides = next(overrides) and overrides or nil
	return overrides
end

local function applyOverrides(input, overrides)
	for var, value in pairs(overrides) do
		if value == CLEARED then
			input[var] = nil
		else
			input[var] = value
		end
	end
end

local function savedBaseline(set)
	return { input = copyTable(set.input), overrides = copyTable(set.autoOverrides or { }, true) }
end

local function customModsHash(set)
	return common.sha1(textOf(set.customModsList or { }))
end

-- Compare with the last inherited groups so editing the base does not look like a local edit.
local function hasCustomModsOverride(set)
	return set.autoBaseModsHash ~= customModsHash(set)
end

-- Config sets read from a file keep their saved values; nothing is regenerated
-- until the build actually changes.
function M.Loaded(config)
	config.autoSavedSettings, config.autoAskSettings = nil, nil
	local localKey
	for _, id in ipairs(config.configSetOrderList) do
		local set = config.configSets[id]
		local base = baseFor(config, set)
		if base then
			-- Don't infer a preference change from a source hash: gear changes it too.
			if set.autoSettings then
				localKey = localKey or preferences.Key(main.autoConfigureSettings, true)
				if preferences.Key(set.autoSettings, true) ~= localKey then
					config.autoSavedSettings = config.autoSavedSettings or set.autoSettings
					config.autoAskSettings = true
				end
			end
			-- Older saves have no recorded baseline; preserve any existing differences.
			set.autoBaseModsHash = set.autoBaseModsHash or customModsHash(base)
			-- Older generated sets wrote false for native default-on checkboxes; restore
			-- the default unless the player recorded that value as an override.
			local overrides = set.autoOverrides or { }
			-- Save omits inputs equal to their displayed defaults. Restore
			-- explicit edits and cleared inputs before recording the baseline.
			applyOverrides(set.input, overrides)
			for var, value in pairs(set.input) do
				if value == false and config.defaultState[var] == true and overrides[var] == nil and var ~= set.autoNaturalCooldown
					and var ~= "conditionChampionIntimidate" then
					set.input[var] = true
				end
			end
			config.autoSetupCache[set] = { loaded = true, hash = set.autoSourceHash, baseline = savedBaseline(set) }
		end
	end
end

-- Ask once per loaded build, at the first update, never just for opening it.
local function askSettings(config, resume)
	local controls = { }
	local function choose(useMine)
		main:ClosePopup()
		config.autoAskSettings = nil
		if useMine then config.autoSavedSettings = nil end
		resume()
	end
	controls.message = new("LabelControl"):LabelControl(nil, { 0, 26, 0, 16 },
		"This build was saved with other fight settings, such as how")
	controls.question = new("LabelControl"):LabelControl(nil, { 0, 48, 0, 16 },
		"many monsters are in a pack. Which ones should PoB use?")
	controls.keepSaved = new("ButtonControl"):ButtonControl(nil, { -90, 82, 170, 22 }, "Keep build settings", function() choose(false) end)
	controls.useMine = new("ButtonControl"):ButtonControl(nil, { 90, 82, 170, 22 }, "Use my settings", function() choose(true) end)
	main:OpenPopup(460, 122, "Auto-configure settings", controls, nil, nil, "keepSaved")
end

local function setupValues(set)
	return textOf({ set.input, set.placeholder, set.customModsList })
end

-- Custom groups and target edits change the estimates themselves. Feed them
-- to the isolated calculation as well as preserving the player's final values.
local function scanSetup(config, base, set, activity, settings, reset)
	if set and reset ~= true then
		local overrides = M.CaptureOverrides(config, set)
		if hasCustomModsOverride(set) then
			base = setmetatable({ customModsList = set.customModsList }, { __index = base })
		end
		-- An effect can have both an enable switch and an amount. Drop both
		-- from the draft before scanning so a cleared switch no longer vetoes
		-- the automatic amount. Commit the change only if the scan succeeds.
		if reset then
			overrides = copyTable(overrides, true)
			for _, var in ipairs(reset) do overrides[var] = nil end
			set = setmetatable({ autoOverrides = overrides }, { __index = set })
		end
	else
		set = nil
	end
	local draft, summary, report, applied = scanner.BuildSetup(config.build, base, activity == "maps", settings, set)
	return draft, summary, report, applied, set and set.autoOverrides or { }
end

-- Scans the build for the setup and writes it into set (created when nil).
-- Returns the set and whether its values changed.
local function regenerate(config, base, set, activity, stamp, reset)
	local cache = config.autoSetupCache
	local settings = preferences.ForSetup(config, set)
	local ok, draft, summary, report, applied, overrides = pcall(scanSetup, config, base, set, activity, settings, reset)
	if not ok then
		config.autoSetupError = true
		ConPrintf("Auto-configure could not set up this build: %s", tostring(draft))
		-- Remembered per source, so the same failure is not retried every rebuild
		if set then cache[set] = { stamp = stamp, failed = true, baseline = cache[set] and cache[set].baseline } end
		return
	end
	config.autoSetupError = nil
	local created = not set
	if created then
		local name = activity == "maps" and "Mapping" or "Boss fight"
		local baseName = (base.title or ""):gsub("%{[%w,]+%}", ""):match("^%s*(.-)%s*$")
		if baseName ~= "" and baseName ~= "Default" then name = name .. " (" .. baseName .. ")" end
		-- NewConfigSet also adds the set to the order list
		set = config:NewConfigSet(nil, name)
		set.autoActivity, set.autoBaseId = activity, base.id
	end
	local baseline = { input = copyTable(draft.input), overrides = { } }
	for var, value in pairs(overrides) do
		if draft.input[var] == set.input[var] then baseline.overrides[var] = value end
	end
	-- Removing an edit is undoable even when today's estimate happens to
	-- match it. Future gear changes can give a different result.
	local removedEdits = reset and (set.autoOverrides ~= nil or reset == true and hasCustomModsOverride(set))
	set.autoOverrides = next(overrides) and overrides or nil
	applyOverrides(draft.input, overrides)
	set.autoBaseModsHash = customModsHash(base)
	-- Distinguish the natural cooldown from legacy saves which unconditionally
	-- turned off every default-on option. Only the main skill has this policy.
	set.autoNaturalCooldown = nil
	for var in pairs(bypassSkills) do
		if applied[var] and applied[var].value == false then set.autoNaturalCooldown = var end
	end
	local changed = created or removedEdits or not scanner.SameSetupValues(set, draft)
		or set.autoSettings ~= nil and preferences.Key(set.autoSettings, true) ~= preferences.Key(settings, true)
	set.autoSettings = settings
	if changed then
		set.input, set.placeholder, set.customModsList = draft.input, draft.placeholder, draft.customModsList
	end
	scanner.RecordSettingChecks(config, set, report, applied, settings)
	cache[set] = { stamp = stamp, summary = summary, baseline = baseline, inspected = setupValues(set) }
	return set, changed
end

-- Regenerates only when the cached set was not made from the current sources.
-- Force always regenerates. Reset discards all edits (true) or a list of fields.
local function generate(config, base, set, activity, force, reset)
	local stamp = sourceStamp(config, base, set)
	local state = set and config.autoSetupCache[set]
	-- A failed reset must leave the baseline available for the next update.
	if state and not state.failed and not force and not reset then
		if state.loaded and state.hash == common.sha1(stamp) or not state.loaded and state.stamp == stamp then
			state.stamp = stamp
			return set, false
		end
	end
	return regenerate(config, base, set, activity, stamp, reset)
end

-- The generated set for the active set's base and the activity, if it exists
local function findSetup(config, activity)
	local current = config.configSets[config.activeConfigSetId]
	local base = baseFor(config, current) or current
	-- Imported files can contain two sets for the same base and activity.
	-- Update and Reset must address the one the player is viewing.
	if current.autoActivity == activity then return current, base, current end
	for _, id in ipairs(config.configSetOrderList) do
		local set = config.configSets[id]
		if set.autoBaseId == base.id and set.autoActivity == activity then return set, base, current end
	end
	return nil, base, current
end

-- Switches to the generated set for the activity, creating or regenerating it as
-- needed, with one undo step. Returns true when a set was selected.
function M.Select(config, activity, reset, force)
	if not M.IsActivity(activity) then return end
	if config.autoAskSettings then
		askSettings(config, function() M.Select(config, activity, reset, force) end)
		return
	end
	local target, base, current = findSetup(config, activity)
	local chosen, changed = generate(config, base, target, activity, force or current == base, reset)
	if not chosen then return end
	config.autoSetupPending = nil
	if chosen ~= current or changed then
		config:SetActiveConfigSet(chosen.id)
		config:AddUndoState()
	end
	return true
end

-- A changed build marks the active generated setup stale; it regenerates once the
-- build has settled, and never on load. Returns true when its values changed.
local function refreshGenerated(config, rebuilt, settled)
	local set = M.Active(config)
	if not set then
		config.autoSetupPending = nil
		return
	end
	local base = baseFor(config, set)
	local state = config.autoSetupCache[set]
	local pending = config.autoSetupPending
	if pending and pending.set ~= set then pending = nil end
	if rebuilt or not state then
		local stamp = sourceStamp(config, base, set)
		if not state or not state.stamp then
			-- First sight of this setup (loaded from file): its saved values stand
			state = state or { baseline = savedBaseline(set) }
			state.stamp = stamp
			config.autoSetupCache[set] = state
			pending = nil
		elseif stamp ~= state.stamp then
			pending = { set = set, stamp = stamp }
		else
			pending = nil
		end
	end
	config.autoSetupPending = pending
	if pending and settled then
		if config.autoAskSettings then
			if not main.popups[1] then
				askSettings(config, function() config.autoSetupRevision = nil end)
			end
			return
		end
		config.autoSetupPending = nil
		local _, changed = regenerate(config, base, set, set.autoActivity, pending.stamp)
		if changed then
			config.input, config.placeholder = set.input, set.placeholder
			config:UpdateControls()
			config:BuildModList()
			config:AddUndoState()
			return true
		end
	end
end

-- The markers of a generated setup need a scan record even when it was not made
-- in this session (a set loaded from a file has none). This read-only pass records
-- one for an active generated set without a record, or with a stale one, once the
-- build has settled and the Configuration tab has shown the indicators for the same
-- delay, so loading a build or passing through the tab never scans. A manual set is
-- never scanned here: it costs a build that does not use the feature nothing, its
-- record comes from a scan the player asked for (Advanced scan), and its markers ask
-- for a new one once the build has changed.
-- Detect runs isolated from the real tab, so nothing here changes inputs,
-- placeholders or the undo history. The scan is spread over frames (scanBudget
-- milliseconds each); the markers keep the previous record until it finishes, and
-- it is dropped unrecorded when the build, set, activity or view changes first.
local function checkActive(config, settled)
	local build = config.build
	local scan = config.autoCheckScan
	config.autoCheckScan = nil
	local set = M.Active(config)
	if not set or not markersShown() or build.viewMode ~= "CONFIG" then
		config.autoCheckViewTime, config.autoCheckPending = nil, nil
		return
	end
	config.autoCheckViewTime = config.autoCheckViewTime or GetTime()
	-- A generated setup about to regenerate records its own checks
	if config.autoSetupPending then return end
	if scanner.SettingChecksState(config, set) then
		config.autoCheckPending = nil
		return
	end
	config.autoCheckPending = true
	if not settled or build.buildFlag or GetTime() - config.autoCheckViewTime < M.refreshDelay then return end
	if scan and (scan.set ~= set or scan.revision ~= build.outputRevision) then scan = nil end
	if not scan then
		local settings = preferences.ForSetup(config, set)
		scan = { set = set, revision = build.outputRevision, settings = settings, source = scanner.SetupSource(build, set.id, settings),
			detect = scanner.StartDetect(build, set.autoActivity == "maps", nil, nil, settings) }
	end
	local done, ok, suggestions, report = scanner.ResumeDetect(scan.detect, M.scanBudget)
	if not done then
		config.autoCheckScan = scan
		return
	end
	-- Anything else the scan was based on, such as the scan settings, starts it over
	if not scanner.SameSetupSource(scan.source, scanner.SetupSource(build, set.id, preferences.ForSetup(config, set))) then return end
	config.autoCheckPending = nil
	local settings = scan.settings
	if not ok then
		ConPrintf("Auto-configure could not check this configuration: %s", tostring(suggestions))
		-- An empty record keeps the markers at "scan again" until the build changes
		report = { }
	end
	scanner.RecordSettingChecks(config, set, report, nil, settings)
end

-- Called every frame by the build. Returns true when the active generated setup
-- changed and the build must recalculate.
function M.Refresh(config)
	if not M.Enabled() then
		-- Turned off in Options: generated sets stay as they are, like any other config set
		config.autoSetupPending, config.autoCheckScan, config.autoCheckViewTime, config.autoCheckPending = nil, nil, nil, nil
		return
	end
	local rebuilt = config.autoSetupRevision ~= config.build.outputRevision
	if rebuilt then
		config.autoSetupRevision = config.build.outputRevision
		config.autoSettleTime = GetTime()
	end
	-- An edit waiting for its rebuild is not settled: the scan would read the old output
	local settled = not rebuilt and not config.build.buildFlag and GetTime() - config.autoSettleTime >= M.refreshDelay
	local changed = refreshGenerated(config, rebuilt, settled)
	checkActive(config, settled)
	if settled and not changed and not config.autoSetupPending then config.setupView:CheckImpact() end
	return changed
end

-- ============================================================================
-- Controls shared by the setup overview and the complete Configuration form
-- ============================================================================

function M.UseManual(config)
	local set = M.Active(config)
	if set then
		config:SetActiveConfigSet(set.autoBaseId)
		config:AddUndoState()
	end
end

function M.AddControls(config)
	config.autoSetupCache = setmetatable({ }, { __mode = "k" })
	config.autoDetectMarkers = { }
	config.autoFitMarkers = { }
	config.autoSettleTime = -math.huge
	config.setupView = require("Modules.ConfigAutoOverview").New(config, M)
end

function M.SyncControls(config)
	config.autoSetupError = nil
	config.setupView.updated = nil
end

-- ============================================================================
-- Details popup
-- ============================================================================

-- A focused ListControl consumes key events before the dialog sees Escape.
local function closeListOnEscape(_, key)
	if key == "ESCAPE" then main:ClosePopup() end
end

-- A saved setup has no summary. Edits to the enemy or custom modifiers can
-- also invalidate a previous explanation without changing the build's gear.
local function inspectSetup(config, set)
	local state = config.autoSetupCache[set]
	local values = setupValues(set)
	if state and state.summary and state.inspected == values then return state end
	local base = baseFor(config, set)
	local ok, draft, summary = pcall(scanSetup, config, base, set, set.autoActivity, preferences.ForSetup(config, set))
	if not ok then
		ConPrintf("Auto-configure could not check this setup: %s", tostring(draft))
		return
	end
	state = state or { baseline = savedBaseline(set) }
	applyOverrides(draft.input, set.autoOverrides or { })
	state.summary, state.outdated, state.inspected = summary, not scanner.SameSetupValues(set, draft), values
	if state.outdated then
		-- A removed item can make a previously generated option disappear
		-- from the scan entirely. Show what Update would remove as well.
		local listed = { }
		for _, row in ipairs(summary) do listed[row.var] = true end
		for var, value in pairs(set.input) do
			local option = optionsByName[var]
			if option and not listed[var] and value ~= draft.input[var] and support.IsInScope(var) then
				local proposed = scanner.SetupValueLabel(var, draft.input, draft.placeholder)
				if proposed ~= scanner.SetupValueLabel(var, set.input, set.placeholder) then
					t_insert(summary, { var = var, label = StripEscapes(option.label):gsub("[?:]$", ""), value = proposed,
						reason = "The current build no longer calls for this setting." })
				end
			end
		end
	end
	config.autoSetupCache[set] = state
	return state
end

-- Shows how the scan turned the build into kills, enemy hits and charges.
local function paceChart(config, set, summary, y)
	local pace, charges = copyTable(summary.pace), { }
	if pace.tier and summary.damageSkill then
		pace.dps = (config.build.calcsTab.mainOutput.FullDPS or 0) * pace.activity
		pace.bossTime = pace.dps > 0 and pace.life / pace.dps or nil
	elseif pace.tier then pace.bossTime, pace.dps = model.Policy.BossTime(pace, config.build.calcsTab.mainEnv) end
	for _, row in ipairs(summary) do
		local name = row.var:match("^use(%a+)Charges$")
		if name and row.calculation and row.calculation.shares then t_insert(charges, { name = name, calculation = row.calculation }) end
	end
	-- Without kills or charges there is only a short list of numbers to show.
	local width, height = (pace.killTime or #charges > 0) and 700 or 340, pace.killTime and 464 or 210
	return new("ConfigPaceControl"):ConfigPaceControl({ "TOPLEFT", nil, "TOPLEFT" }, { 20, y, width, height }, pace, charges,
		scanner.SetupValueLabel("enemyIsBoss", set.input, set.placeholder)), width, height
end

-- The same charts in their own window, for screens without room beside the settings.
function M.OpenPace(config, set, summary)
	local controls, width, height = { }
	controls.chart, width, height = paceChart(config, set, summary, 24)
	controls.close = new("ButtonControl"):ButtonControl({ "TOPLEFT", nil, "TOPLEFT" }, { width - 80, height + 38, 100, 22 }, "Close", function() main:ClosePopup() end)
	main:OpenPopup(width + 40, height + 74, (set.autoActivity == "maps" and "Mapping" or "Boss fight") .. " calculation", controls, nil, nil, "close")
end

-- Use the name and the short reason from the overview when the effect has a
-- card there.
local function describeRow(config, row)
	-- For a skipped setting, the open question says more than its source.
	local question = row.status == "Left out" and (row.reason .. "\n"):match("([^\n]*%?)\n")
	row.note = question or row.reason and row.reason:match("^[^\n]*"):gsub("^No source found for this setting%.$", row.label and row.label:find("Charges") and "Nothing in your build gives you these." or "Nothing in your build does this.") or ""
	row.note = plainText.Plain(row.note)
	if question then row.note = "PoB can't tell: " .. row.note:gsub("^%u%l", string.lower) end
	for _, effect in ipairs(config.setupView.controls.effects.list) do
		if effect.var == row.var or effect.amountVar == row.var then
			row.name = effect.title
			if row.status == "Left out" and not effect.active then
				row.note = StripEscapes(effect.brief .. " " .. (effect.second or ""))
			elseif row.status ~= "Left out" and effect.active then
				row.note = StripEscapes(effect.first)
			end
			return
		end
	end
	-- The name of a source does not say why the setting is left out
	if row.status == "Left out" and not question and row.reason then
		if row.reason:find("A monster only takes", 1, true) then
			row.note = "Monsters die before it helps. " .. row.note
		elseif row.reason:find("PoB needs", 1, true) then
			row.note = "It happens too rarely to count on. " .. row.note
		elseif row.reason:match("^%a[%a ]*%d*: ") then
			row.note = "PoB can't tell if this is true in your fights. " .. row.note
		end
	end
	row.name = require("Modules.ConfigAutoSources").SettingName(row.label)
end

function M.OpenDetails(config)
	local anchor, controls = { "TOPLEFT", nil, "TOPLEFT" }, { }
	local set = M.Active(config)
	local base = baseFor(config, set)
	local state = set and inspectSetup(config, set)
	local rows = state and state.summary and copyTable(state.summary) or { }
	local overrides = set and M.CaptureOverrides(config, set) or { }
	local listed = { }
	for _, row in ipairs(rows) do listed[row.var] = true end
	for var in pairs(overrides) do
		local option = optionsByName[var]
		if option and not listed[var] then
			t_insert(rows, { var = var, label = StripEscapes(option.label):gsub("[?:]$", "") })
		end
	end
	for _, row in ipairs(rows) do
		local value = scanner.SetupValueLabel(row.var, set.input, set.placeholder)
		if overrides[row.var] ~= nil then
			row.value, row.status = value, "Edited"
			row.reason = "You changed this yourself. PoB keeps your value when your build changes."
		elseif value ~= row.value and state and state.outdated then
			row.reason = "This setup uses " .. value .. ". For your build as it is now, PoB suggests " .. row.value .. ".\n" .. row.reason
			row.value, row.status = value, "Outdated"
		end
		local option = optionsByName[row.var]
		local parent = option.ifOption
		if type(parent) == "string" and overrides[parent] ~= nil and not set.input[parent] then
			row.reason = "This does nothing now, because you turned off the setting it needs.\n" .. row.reason
			if row.status ~= "Edited" then row.status = "Inactive" end
		end
		if option.type == "check" and not set.input[row.var] then
			local calculated = scanner.CalculatedEffect(config.build, row.var)
			if calculated and row.status == "Left out" then
				row.value, row.status = "On from your build", "Calculated"
				row.reason = calculated
			elseif calculated then
				row.value = "On from your build"
				row.reason = row.reason .. "\n" .. calculated
			elseif base.input[row.var] == true then
				row.reason = row.reason .. "\nYou had this on before. This setup leaves it off, and your own setup still has it on."
			end
		end
	end
	-- A scan only reports the settings it looked at. List every other difference
	-- too, so the same two setups always give the same list.
	for var, option in pairs(set and optionsByName or { }) do
		if not listed[var] and overrides[var] == nil and support.IsInScope(var) and (base.input[var] ~= nil or set.input[var] ~= nil) then
			local value = scanner.SetupValueLabel(var, set.input, set.placeholder)
			if value ~= scanner.SetupValueLabel(var, base.input, base.placeholder) then
				t_insert(rows, { var = var, label = StripEscapes(option.label):gsub("[?:]$", ""), value = value, status = "Left out",
					reason = "Not filled in automatically." })
			end
		end
	end
	if set and hasCustomModsOverride(set) then
		t_insert(rows, { var = "customModsList", label = "Custom modifiers", status = "Edited", value = "Local",
			reason = "Update setup keeps the modifier groups you edited in this setup." })
	end
	-- Compare the two sets, including settings without an effect card.
	-- A calculated effect can still be active with its checkbox cleared.
	for _, row in ipairs(rows) do
		if optionsByName[row.var] then
			row.manual = scanner.SetupValueLabel(row.var, base.input, base.placeholder)
			row.changed = row.manual ~= row.value and row.status ~= "Calculated"
			-- PoB hides a setting from the form when nothing in the build uses it.
			local control = config.varControls[row.var]
			row.unused = row.status == "Left out" and control and control.meetsRequirements and not control.meetsRequirements()
		end
		if row.var == "enemyIsBoss" and set.input.enemyIsBoss == "None" then row.value = "Regular enemy" end
		describeRow(config, row)
	end
	local order = { Outdated = 1, Edited = 2, Activity = 3, Estimated = 5, Calculated = 6, ["Left out"] = 8 }
	table.sort(rows, function(a, b)
		local first, second = order[a.status] or 7, order[b.status] or 7
		if a.changed then first = math.min(first, 4) end
		if b.changed then second = math.min(second, 4) end
		if first ~= second then return first < second end
		return a.label < b.label
	end)
	local count = 0
	for _, row in ipairs(rows) do if row.changed then count = count + 1 end end
	-- The calculation sits beside the settings when the screen has room for both.
	local summary = state and state.summary
	local screenW, screenH = main.screenW or 720, main.screenH or 600
	local wide = summary and summary.pace and screenW >= 1240
	local chart, chartWidth, chartHeight
	if wide then
		chart, chartWidth, chartHeight = paceChart(config, set, summary, 24)
	end
	local listWidth = wide and m_min(620, screenW - 784) or m_min(700, screenW - 56)
	local width = listWidth + (wide and chartWidth + 68 or 40)
	controls.title = new("LabelControl"):LabelControl(anchor, { 20, 24, 0, 24 }, not set and "^7No setup yet"
		or "^7" .. (count == 0 and "Auto-configure changed nothing" or "Auto-configure changed " .. count .. (count == 1 and " setting" or " settings")))
	controls.intro = new("LabelControl"):LabelControl(anchor, { 20, 52, 0, 14 }, not set and "Choose Mapping or Boss fight first. Your own settings stay as they are."
		or not summary and colorCodes.WARNING .. "Scan failed. Your saved setup is unchanged. Try Update setup."
		or state.outdated and colorCodes.WARNING .. "Your build changed since this was made. Click Update setup in the Configuration tab. Your edits stay."
		or #rows > 0 and "^xB3BABFLeft is your own value from before, right is the value used now. Your own setup is kept."
		or "Your build needs no other settings than PoB's own.")
	controls.list = new("ConfigDetailsListControl"):ConfigDetailsListControl(anchor, { 20, 82, listWidth, 0 }, rows, function(tooltip, row)
		M.AddWrappedTooltip(tooltip, row.label, 16, 480)
		if row.manual and row.manual ~= row.value then
			M.AddWrappedTooltip(tooltip, "Before: " .. row.manual .. "      Now: " .. row.value, 14, 480)
		end
		tooltip:AddSeparator(6)
		M.AddWrappedTooltip(tooltip, plainText.Plain(row.reason), 14, 480)
	end)
	controls.scrollBar = controls.list.scrollBar
	controls.list.shown = #rows > 0
	local bodyHeight = #rows > 0 and controls.list.contentHeight + 58 or 40
	if wide then
		controls.chart, chart.x = chart, listWidth + 48
		controls.divider = new("Control"):Control(anchor, { listWidth + 33, 26, 1, 0 })
		controls.divider.Draw = function(self)
			local x, y = self:GetPos()
			SetDrawColor("^x45433B")
			DrawImage(nil, x, y, 1, self.height)
		end
		bodyHeight = math.max(bodyHeight, chartHeight)
	end
	bodyHeight = m_min(bodyHeight, math.max(120, screenH - (width < 700 and 140 or 110)))
	controls.list:SetHeight(bodyHeight - 58)
	if wide then controls.divider.height = bodyHeight - 4 end
	local footerY = bodyHeight + 38
	local lastY = width < 700 and footerY + 30 or footerY
	controls.advanced = new("ButtonControl"):ButtonControl(anchor, { 20, footerY, 130, 22 }, "Advanced scan...", function()
		main:ClosePopup()
		M.OpenPopup(config)
	end)
	controls.pace = new("ButtonControl"):ButtonControl(anchor, { 160, footerY, 140, 22 }, "Show calculation...", function()
		M.OpenPace(config, set, summary)
	end)
	controls.pace.shown = not wide and summary ~= nil and summary.pace ~= nil
	controls.retry = new("ButtonControl"):ButtonControl(anchor, { width - 228, lastY, 100, 22 }, "Reset edits", function()
		local name = set.autoActivity == "maps" and "Mapping" or "Boss fight"
		local popup = main:OpenConfirmPopup("Reset " .. name .. " edits?",
			"This removes everything you changed in this setup, also custom modifiers.\nPoB then decides again from your build. Your own setup stays as it is.",
			"Reset edits", function()
				main:ClosePopup()
				M.Select(config, set.autoActivity, true)
			end)
		-- An accidental Enter must not discard edits.
		popup.enterControl = nil
	end)
	controls.retry.tooltipText = "Forget what you changed in this setup and let PoB decide again."
	controls.retry.shown = set ~= nil and (next(overrides) ~= nil or hasCustomModsOverride(set))
	controls.close = new("ButtonControl"):ButtonControl(anchor, { width - 120, lastY, 100, 22 }, "Done", function() main:ClosePopup() end)
	-- An empty scroll function lets the popup pass the mouse wheel to the list.
	main:OpenPopup(width, lastY + 36, "Setup details", controls, nil, nil, "close", function() end)
end

-- ============================================================================
-- Scan popups: Auto-configure, Full configuration scan and the choice dialog
-- ============================================================================

function M.OpenChoice(suggestions, entry)
	if entry.numeric then
		local state = scanner.ScanState(suggestions)
		if not state then return end
		return M.EditGuided(suggestions, entry, state.build.configTab, function() scanner.Preview(suggestions) end)
	end
	local controls, anchor = { }, { "TOPLEFT", nil, "TOPLEFT" }
	controls.intro = new("LabelControl"):LabelControl(anchor, { 12, 16, 0, 16 }, "^7Choose the window or value to model:")
	controls.value = new("DropDownControl"):DropDownControl(anchor, { 12, 46, 476, 20 }, entry.choices)
	if entry.choiceConfirmed then controls.value:SelByValue(entry.value, "val") end
	controls.value.tooltipText = plainText.Reason(entry, entry.assessment or support.GetAssessment(entry.var), optionsByName[entry.var],
		entry.settings or preferences.Get(main))
	controls.save = new("ButtonControl"):ButtonControl(anchor, { 268, 94, 100, 22 }, "Use choice", function()
		scanner.Choose(suggestions, entry, controls.value.list[controls.value.selIndex].val)
		main:ClosePopup()
	end)
	controls.skip = new("ButtonControl"):ButtonControl(anchor, { 12, 94, 100, 22 }, "Skip setting", function()
		if entry.selected then scanner.Toggle(suggestions, entry) end
		main:ClosePopup()
	end)
	controls.close = new("ButtonControl"):ButtonControl(anchor, { 388, 94, 100, 22 }, "Cancel", function() main:ClosePopup() end)
	main:OpenPopup(500, 132, StripEscapes(optionsByName[entry.var].label), controls, nil, nil, "close")
end

local function addReasonTooltip(self, tooltip, index, value)
	tooltip:Clear()
	local option = optionsByName[value.var]
	if option then
		tooltip:AddLine(14, "^7" .. (value.section or "Configuration") .. ": " .. StripEscapes(option.label))
		tooltip:AddSeparator(6)
	end
	local text = value.var and plainText.Reason(value, value.assessment or support.GetAssessment(value.var), option, value.settings or preferences.Get(main))
		or value.reason
	-- Name what PoB found before asking anything
	local evidence = value.var and value.reason and value.status ~= "No source detected" and scanner.Evidence(value)
	if evidence and evidence ~= "" and not text:find(evidence, 1, true) then text = "PoB found: " .. plainText.Plain(evidence) .. "\n" .. text end
	if value.assumption then tooltip:AddLine(14, colorCodes.SHAPER .. "Estimated for your chosen fight.") end
	M.AddWrappedTooltip(tooltip, plainText.Plain(text), 14, math.max(320, m_min(660, (main.screenW or 720) - 60)))
end

-- The dialog is centred in the whole window. Leave room for its title and
-- remove whole list rows on short screens so the footer stays reachable.
local function scanPopupSize(height)
	local width = math.max(600, m_min(760, (main.screenW or 776) - 16))
	local trim = math.max(0, math.ceil((height + 24 - (main.screenH or 600)) / 22))
	return width, math.max(400, height - 22 * trim)
end

function M.OpenReport(report)
	local width, height = scanPopupSize(560)
	local controls = { }
	local anchor = { "TOPLEFT", nil, "TOPLEFT" }
	local counts = { }
	for _, entry in ipairs(report) do counts[entry.section] = (counts[entry.section] or 0) + 1 end
	local sections = { { label = "All sections (" .. #report .. ")" } }
	for _, option in ipairs(options) do
		if option.section and counts[option.section] then
			t_insert(sections, { label = option.section .. " (" .. counts[option.section] .. ")", section = option.section })
		end
	end
	local function filter()
		local section = sections[controls.section.selIndex].section
		controls.list.list = { }
		controls.list.selIndex, controls.list.selValue = nil, nil
		controls.list.controls.scrollBarV:SetOffset(0)
		for _, entry in ipairs(report) do
			if not section or entry.section == section then t_insert(controls.list.list, entry) end
		end
		controls.list:SelectIndex(1)
	end
	controls.intro = new("LabelControl"):LabelControl(anchor, { 12, 16, 0, 16 },
		"^7Every setting PoB looked at, and what it decided.")
	controls.sectionLabel = new("LabelControl"):LabelControl(anchor, { 12, 46, 0, 16 }, "^7Section:")
	controls.section = new("DropDownControl"):DropDownControl(anchor, { 90, 44, 420, 20 }, sections, filter)
	controls.list = new("ListControl"):ListControl(anchor, { 12, 80, width - 24, height - 160 }, 22, "VERTICAL", false, { })
	controls.list.showRowSeparators = true
	controls.list.OnAnyKeyDown = closeListOnEscape
	controls.list.GetRowValue = function(self, column, index, value)
		local status = value.numeric and not value.choiceConfirmed and colorCodes.WARNING .. "[Type a number] "
			or value.unresolved and "^8[Not found] "
			or value.review and colorCodes.WARNING .. "[Your choice] "
			or value.assumption and colorCodes.SHAPER .. "[Estimated] "
			or "^2[Found in your build] "
		local section = controls.section.selIndex == 1 and (value.section .. ": ") or ""
		return status .. "^7" .. section .. value.label
	end
	controls.list.AddValueTooltip = addReasonTooltip
	controls.help = new("LabelControl"):LabelControl(anchor, { 12, height - 70, 0, 14 },
		"^7Hover a row to see what PoB found.")
	controls.close = new("ButtonControl"):ButtonControl(anchor, { width - 112, height - 40, 100, 22 }, "Back", function() main:ClosePopup() end)
	filter()
	main:OpenPopup(width, height, "Full configuration scan", controls, nil, nil, "close")
end

function M.OpenPopup(configTab)
	local active = M.Active(configTab)
	if active and configTab.autoAskSettings then
		askSettings(configTab, function() M.OpenPopup(configTab) end)
		return
	end
	-- Editing the saved assumptions for an advanced scan must not overwrite
	-- the player's global preferences.
	local owner = active and configTab.autoSavedSettings
		and { autoConfigureSettings = preferences.ForSetup(configTab, active) } or main
	local controls = { }
	local manualDirty = false
	local anchor = { "TOPLEFT", nil, "TOPLEFT" }
	local suggestions
	local report
	local pages, page = { ready = { }, review = { } }, "ready"
	local width, height = scanPopupSize(446)
	local narrow = width < 700
	local timeX = width - (narrow and 306 or 402)
	local columns = { ready = { { width = width - 260 }, { width = 216 } }, review = { { } } }
	local samples, sampleInputs = { }, { }
	local function scanSettings()
		local settings = preferences.Get(owner)
		for key, value in pairs(samples) do settings[key] = value end
		return settings
	end
	local function changesSetting(entry)
		if configTab.input[entry.var] ~= entry.value then return true end
		local opposite = entry.value == true and windows.exclusive[entry.var]
		if opposite and (configTab.input[opposite] ~= false or configTab.placeholder[opposite] ~= nil) then return true end
		local placeholder = configTab.placeholder[entry.var]
		if entry.restorePlaceholder ~= nil then return placeholder ~= entry.restorePlaceholder end
		return placeholder ~= nil and (entry.value == 0 or entry.useDefault or entry.clearPlaceholder)
	end
	local function pendingCount()
		local count = 0
		for _, suggestion in ipairs(suggestions) do
			if suggestion.selected and not suggestion.unresolved and changesSetting(suggestion) then count = count + 1 end
		end
		return count
	end
	local function showPage(nextPage, keepSelection)
		local list = controls.list
		local selected = keepSelection and list.selValue
		page = nextPage
		list.list = pages[page]
		list.colList = columns[page]
		list.selIndex, list.selValue = nil, nil
		list.controls.scrollBarV:SetOffset(0)
		if selected then
			for index, entry in ipairs(list.list) do
				if entry == selected then list:SelectIndex(index); return end
			end
		end
		list:SelectIndex(1)
	end
	local function populate(initial)
		pages.ready, pages.review = { }, { }
		sampleInputs = { }
		local mainSkill = configTab.build.calcsTab.mainEnv.player.mainSkill
		local melee = stuns.CanSample(mainSkill)
		for _, entry in ipairs(report) do
			if melee and (entry.var == "conditionStunnedEnemyRecently" or entry.var == "conditionEnemyStunned") then
				sampleInputs.stunSampleThreshold = true
			elseif entry.var == "hoaOverkill" and controls.scenario.selIndex == 2 then
				sampleInputs.overkillHitDamage, sampleInputs.overkillLifeBeforeHit = true, true
			end
		end
		local chargeRows = { }
		for _, suggestion in ipairs(suggestions) do
			local count = suggestion.assumption and suggestion.assumption.chargeCount
			if count and suggestion.var == "use" .. count.kind .. "Charges" then
				chargeRows["override" .. count.kind .. "Charges"] = suggestion
			end
		end
		for _, suggestion in ipairs(suggestions) do
			-- The charge question already names the amount and selects both
			-- settings. Keep the two underlying entries for Apply and Full scan.
			local parent = chargeRows[suggestion.var]
			if suggestion.review and not (parent and parent.review)
				and (suggestion.choices or suggestion.numeric or changesSetting(suggestion) or suggestion.assumption and suggestion.assumption.chargeCount) then
				t_insert(pages.review, suggestion)
			elseif not suggestion.review and changesSetting(suggestion) then
				t_insert(pages.ready, suggestion)
			end
		end
		if initial and #pages.ready == 0 and #pages.review > 0 then page = "review" end
		showPage(page, not initial)
	end
	local firstScan, scanFailed = true, false
	local function refresh()
		local ok, entries, rows = pcall(scanner.Detect, configTab.build, controls.scenario.selIndex == 2, controls.duration.buf, nil, scanSettings())
		scanFailed = not ok
		if not ok then
			ConPrintf("Auto-configure scan failed: %s", tostring(entries))
			main:OpenMessagePopup("Scan failed", "No settings were changed. Try scanning again.")
			return
		end
		suggestions, report = entries, rows
		local set = configTab.configSets[configTab.activeConfigSetId]
		local state = scanner.ScanState(suggestions)
		if not set.autoActivity then scanner.RecordSettingChecks(configTab, set, report, nil, state.settings) end
		manualDirty = false
		controls.duration.scanned = controls.duration.buf
		-- Keep the callback alive with the popup, not with the global scan cache.
		-- Otherwise it closes over suggestions and defeats the cache's weak key.
		controls.list.onScanChange = function(updated) report = updated; populate() end
		local callback = setmetatable({ controls.list.onScanChange }, { __mode = "v" })
		state.onChange = function(updated) local update = callback[1]; if update then update(updated) end end
		populate(firstScan)
		firstScan = false
	end
	controls.sensitivity = new("ButtonControl"):ButtonControl(anchor, { width - 152, 42, 140, 22 }, "Sensitivity...", function()
		M.OpenSensitivity(owner, refresh)
	end)
	controls.sensitivity.tooltipText = "Your own thresholds and combat pace."
	controls.scenarioLabel = new("LabelControl"):LabelControl(anchor, { 12, 16, 0, 16 }, "^7Combat:")
	controls.scenario = new("DropDownControl"):DropDownControl(anchor, { 90, 14, timeX - 108, 20 }, { "Boss fight (no kills)", "Mapping (regular kills)" }, refresh)
	local active = M.Active(configTab)
	if active and active.autoActivity == "maps" then controls.scenario.selIndex = 2 end
	controls.scenario.tooltipText = "Which on-kill effects to detect."
	controls.durationLabel = new("LabelControl"):LabelControl(anchor, { timeX, 16, 0, 16 }, narrow and "^7Time (s):" or "^7Fight time:")
	controls.duration = new("EditControl"):EditControl(anchor, { timeX + 84, 14, 72, 20 }, "4", nil, "%D", 3)
	controls.duration.tooltipText = "Fight time for stacks (1-300 s)."
	controls.durationUnits = new("LabelControl"):LabelControl(anchor, { timeX + 164, 16, 0, 16 }, "^7seconds")
	controls.durationUnits.shown = not narrow
	controls.scan = new("ButtonControl"):ButtonControl(anchor, { width - 112, 14, 100, 20 }, "Scan again", refresh)
	controls.scan.enabled = function() local value = tonumber(controls.duration.buf) return value and value >= 1 and value <= 300 end
	controls.ready = new("ButtonControl"):ButtonControl(anchor, { 12, 42, 120, 22 }, function() return "Ready (" .. #pages.ready .. ")" end, function()
		showPage("ready")
	end)
	controls.ready.locked = function() return page == "ready" end
	controls.ready.tooltipText = "Changes PoB suggests from your build. Ticked ones are applied."
	controls.review = new("ButtonControl"):ButtonControl(anchor, { 140, 42, 120, 22 }, function() return "Review (" .. #pages.review .. ")" end, function()
		showPage("review")
	end)
	controls.review.locked = function() return page == "review" end
	controls.review.tooltipText = "Things your build can do, but PoB can't tell if you do them."
	controls.list = new("ListControl"):ListControl(anchor, { 12, 72, width - 24, height - 156 }, 22, "VERTICAL", false, { })
	controls.list.showRowSeparators = true
	controls.list.OnAnyKeyDown = closeListOnEscape
	controls.list.GetRowValue = function(self, column, index, value)
		local option = optionsByName[value.var]
		if column == 2 then
			local current = configTab.input[value.var]
			if current == nil or current == 0 and option.type == "count" then
				current = configTab.placeholder[value.var]
				if current == nil then current = configTab.defaultState[value.var] end
			end
			if current == nil and option.type == "check" then current = false end
			local before = plainText.ValueLabel(value.var, option, current)
			local after = plainText.ValueLabel(value.var, option, value.value)
			return "^8" .. before .. "  >  ^7" .. after
		end
		local status = value.unresolved and "^8[Not found] "
			or value.numeric and not value.choiceConfirmed and colorCodes.WARNING .. "[Type a number] "
			or value.choices and not value.choiceConfirmed and colorCodes.WARNING .. "[Your choice] "
			or value.selected and "^2[x] " or "^7[ ] "
		if page == "ready" and value.assumption then status = status .. colorCodes.SHAPER .. "[Estimated] " end
		local label = page == "ready" and option and StripEscapes(option.label):gsub(":$", "") or value.label
		if value.choices and not value.choiceConfirmed then label = label:gsub("^Choose ", "") end
		return status .. "^7" .. label
	end
	controls.list.AddValueTooltip = addReasonTooltip
	controls.list.OnSelClick = function(self, index, value)
		if value.choices or value.numeric then M.OpenChoice(suggestions, value) else scanner.Toggle(suggestions, value) end
	end
	controls.list.OnSelKeyDown = function(self, index, value, key)
		if key == "SPACE" then self:OnSelClick(index, value) end
	end
	controls.empty = new("LabelControl"):LabelControl(anchor, { 24, 84, 0, 14 }, function()
		return page == "ready" and "^7No automatic changes for this build." or "^7No settings need your input."
	end)
	controls.empty.shown = function() return #controls.list.list == 0 end
	controls.list.shown = function() return #controls.list.list > 0 end
	controls.help = new("LabelControl"):LabelControl(anchor, { 12, height - 70, 0, 14 }, function()
		if scanFailed then return colorCodes.WARNING .. "Previous results. Scan again before applying." end
		if manualDirty then return colorCodes.WARNING .. "Settings changed. Scan again." end
		local state = scanner.ScanState(suggestions)
		if state and state.previewError then return colorCodes.WARNING .. "Preview failed. Scan again before applying." end
		if not scanner.ScanIsCurrent(state) then return colorCodes.WARNING .. "Your build changed. Scan again." end
		local problem = scanner.SelectionError(configTab, suggestions)
		return problem and (colorCodes.WARNING .. problem)
			or controls.duration.buf ~= controls.duration.scanned and colorCodes.WARNING .. "Fight time changed. Scan again."
			or "^7Click to select, hover for details."
	end)
	local footerY = height - 38
	local closeWidth, saveWidth = narrow and 78 or 100, narrow and 136 or 168
	local saveX = width - 20 - closeWidth - saveWidth
	local buttonWidth = math.floor((saveX - 60) / 3)
	controls.save = new("ButtonControl"):ButtonControl(anchor, { saveX, footerY, saveWidth, 22 }, function()
		return "Apply " .. pendingCount() .. " settings"
	end, function()
		scanner.Apply(configTab, suggestions)
		main:ClosePopup()
	end)
	controls.save.enabled = function()
		local state = scanner.ScanState(suggestions)
		return not scanFailed and not manualDirty and pendingCount() > 0 and controls.duration.buf == controls.duration.scanned
		and not state.previewError and scanner.ScanIsCurrent(state)
		and preferences.Key(state.settings) == preferences.Key(scanSettings()) and not scanner.SelectionError(configTab, suggestions) end
	controls.details = new("ButtonControl"):ButtonControl(anchor, { 12, footerY, buttonWidth, 22 }, "Full scan...", function() M.OpenReport(report) end)
	controls.other = new("ButtonControl"):ButtonControl(anchor, { 20 + buttonWidth, footerY, buttonWidth + 24, 22 }, "Other settings...", function()
		M.OpenGuided(configTab, support.GetInventory(), scanner.Apply, function() manualDirty = true end)
	end)
	controls.samples = new("ButtonControl"):ButtonControl(anchor, { 52 + 2 * buttonWidth, footerY, buttonWidth, 22 }, "Hit samples...", function()
		M.OpenHitSamples(samples, sampleInputs, function(values)
			samples, page = values, "review"
			refresh()
		end)
	end)
	controls.samples.shown = function() return next(sampleInputs) ~= nil end
	controls.samples.tooltipText = "Known numbers for Stun or overkill."
	controls.close = new("ButtonControl"):ButtonControl(anchor, { width - 12 - closeWidth, footerY, closeWidth, 22 }, "Cancel", function() main:ClosePopup() end)
	refresh()
	if scanFailed then return end
	main:OpenPopup(width, height, "Auto-configure", controls, nil, nil, "close")
end

-- ============================================================================
-- Preference popups (sensitivity, combat model, hit samples) and the Other
-- settings popup for Guided choices. The logic modules own their data.
-- ============================================================================

-- Shared "validate, persist on the owner, close, notify" save button.
local function saveButton(controls, anchor, rect, label, read, owner, onSaved)
	controls.save = new("ButtonControl"):ButtonControl(anchor, rect, label, function()
		local values = read()
		if not values then return end
		owner.autoConfigureSettings = values
		if owner.SaveSettings then owner:SaveSettings() end
		main:ClosePopup()
		if onSaved then onSaved(values) end
	end)
	controls.save.enabled = function() return read() ~= nil end
end
function M.OpenSensitivity(owner, onSaved)
	owner = owner or main
	local settings, controls, anchor = preferences.Get(owner), { }, { "TOPLEFT", nil, "TOPLEFT" }
	local page, fieldPages = "confidence", { }
	local function confidenceShown() return page == "confidence" end
	controls.confidence = new("ButtonControl"):ButtonControl(anchor, { 12, 14, 124, 22 }, "Confidence", function() page = "confidence" end)
	controls.confidence.locked = confidenceShown
	controls.pace = new("ButtonControl"):ButtonControl(anchor, { 144, 14, 136, 22 }, "Combat pace", function() page = "pace" end)
	controls.pace.locked = function() return page == "pace" end
	controls.presetLabel = new("LabelControl"):LabelControl(anchor, { 12, 54, 0, 16 }, "Preset:")
	controls.presetLabel.shown = confidenceShown
	local presetList = { preferences.presets[1].label, preferences.presets[2].label, preferences.presets[3].label, "Custom" }
	local function updatePreset()
		controls.preset.selIndex = 4
		for index, preset in ipairs(preferences.presets) do
			local matches = true
			for key, value in pairs(preset.values) do if not controls[key] or tonumber(controls[key].buf) ~= value then matches = false end end
			if matches then controls.preset.selIndex = index end
		end
	end
	controls.preset = new("DropDownControl"):DropDownControl(anchor, { 295, 52, 160, 20 }, presetList, function(index)
		if not controls.blockThreshold or not preferences.presets[index] then return end
		for key, value in pairs(preferences.presets[index].values) do controls[key]:SetText(tostring(value)) end
		updatePreset()
	end)
	controls.preset.shown = confidenceShown
	controls.preset.tooltipText = "Changes thresholds only."
	local nextY = { confidence = 84, pace = 44 }
	for _, field in ipairs(preferences.fields) do
		local group = field.group or "confidence"
		fieldPages[field.key] = group
		local function shown() return page == group end
		local y = nextY[group]
		nextY[group] = y + 27
		controls[field.key .. "Label"] = new("LabelControl"):LabelControl(anchor, { 12, y + 2, 0, 14 }, field.label)
		controls[field.key] = new("EditControl"):EditControl(anchor, { 295, y, 72, 20 }, tostring(settings[field.key]), nil, "^%d%.%-", 7, updatePreset)
		controls[field.key].tooltipText = field.help .. "\nAllowed range: " .. field.min .. " to " .. field.max .. "."
		controls[field.key].borderFunc = function()
			local value = tonumber(controls[field.key].buf)
			if not value or value < field.min or value > field.max then return 1, 0.4, 0.2 end
			return 0.5, 0.5, 0.5
		end
		controls[field.key .. "Unit"] = new("LabelControl"):LabelControl(anchor, { 377, y + 2, 0, 14 }, field.unit)
		controls[field.key .. "Label"].shown = shown
		controls[field.key].shown = shown
		controls[field.key .. "Unit"].shown = shown
	end
	updatePreset()
	controls.askAllAssumptions = new("CheckBoxControl"):CheckBoxControl(anchor, { 12, 226, 16 }, "Ask before using combat assumptions", nil,
		"Leaves estimates unchecked for you.", settings.askAllAssumptions)
	controls.askAllAssumptions.labelRight = true
	controls.askAllAssumptions.shown = confidenceShown
	controls.showDetails = new("CheckBoxControl"):CheckBoxControl(anchor, { 12, 252, 16 }, "Show calculation details", nil,
		"Show calculation rules in tooltips.", settings.showDetails)
	controls.showDetails.labelRight = true
	controls.showDetails.shown = confidenceShown
	local function read()
		local values = preferences.Get(owner)
		values.askAllAssumptions, values.showDetails = controls.askAllAssumptions.state, controls.showDetails.state
		for _, field in ipairs(preferences.fields) do values[field.key] = controls[field.key].buf end
		return preferences.Validate(values)
	end
	controls.help = new("LabelControl"):LabelControl(anchor, { 12, 282, 0, 14 }, function()
		local _, err, invalidField = read()
		if err then
			local tab = fieldPages[invalidField] == "pace" and "Combat pace" or "Confidence"
			return colorCodes.WARNING .. "Check the highlighted fields in " .. tab .. "."
		end
		return owner == main and "^7These settings apply to all builds." or "^7Changes apply to this scan only."
	end)
	saveButton(controls, anchor, { 203, 312, 140, 22 }, "Save settings", read, owner, onSaved)
	controls.close = new("ButtonControl"):ButtonControl(anchor, { 355, 312, 100, 22 }, "Cancel", function() main:ClosePopup() end)
	controls.model = new("ButtonControl"):ButtonControl(anchor, { 12, 312, 172, 22 }, "Combat model...", function() M.OpenCombatModel(owner, onSaved) end)
	main:OpenPopup(470, 350, "Auto-configure sensitivity", controls, nil, nil, "close")
end
function M.OpenCombatModel(owner, onSaved)
	owner = owner or main
	local settings, controls, anchor = preferences.Get(owner), { }, { "TOPLEFT", nil, "TOPLEFT" }
	controls.intro = new("LabelControl"):LabelControl(anchor, { 12, 16, 0, 14 }, "^7Modelling choices for the scan.")
	for index, field in ipairs(preferences.modelChoices) do
		local y = 52 + (index - 1) * 38
		controls[field.key .. "Label"] = new("LabelControl"):LabelControl(anchor, { 12, y + 2, 0, 14 }, field.label)
		controls[field.key] = new("DropDownControl"):DropDownControl(anchor, { 220, y, 288, 20 }, field.list)
		controls[field.key]:SelByValue(settings[field.key], "val")
	end
	for index, field in ipairs(preferences.modelFields) do
		local y = 178 + (index - 1) * 38
		controls[field.key .. "Label"] = new("LabelControl"):LabelControl(anchor, { 12, y + 2, 0, 14 }, field.label)
		controls[field.key] = new("EditControl"):EditControl(anchor, { 320, y, 72, 20 }, tostring(settings[field.key]), nil, "^%d%.%-", 8)
		controls[field.key .. "Unit"] = new("LabelControl"):LabelControl(anchor, { 404, y + 2, 0, 14 }, field.unit)
		controls[field.key].tooltipText = "Distance in metres, for example 1.5."
	end
	controls.solo = new("CheckBoxControl"):CheckBoxControl(anchor, { 12, 264, 16 }, "Solo fight: no other players removing your Hallowing Flames",
		nil, nil, settings.assumeSolo)
	controls.solo.labelRight = true
	local function read()
		local values = preferences.Get(owner)
		values.assumeSolo = controls.solo.state
		for _, field in ipairs(preferences.modelChoices) do values[field.key] = controls[field.key].list[controls[field.key].selIndex].val end
		for _, field in ipairs(preferences.modelFields) do
			values[field.key] = controls[field.key].buf
			local number = tonumber(values[field.key])
			if not number or math.abs(number * 10 - math.floor(number * 10 + 0.5)) > 1e-7 then return nil end
		end
		return preferences.Validate(values)
	end
	controls.help = new("LabelControl"):LabelControl(anchor, { 12, 302, 0, 14 }, function() return read()
		and "^7Bandit and Pantheon come from your character import." or colorCodes.WARNING .. "Enter a valid distance (0.1 m steps)." end)
	saveButton(controls, anchor, { 244, 342, 140, 22 }, "Save model", read, owner, onSaved)
	controls.close = new("ButtonControl"):ButtonControl(anchor, { 408, 342, 100, 22 }, "Cancel", function() main:ClosePopup() end)
	main:OpenPopup(520, 380, "Auto-configure combat model", controls, nil, nil, "close")
end

function M.OpenHitSamples(current, relevant, onConfirm)
	local controls, anchor = { }, { "TOPLEFT", nil, "TOPLEFT" }
	local rowY = 44
	controls.intro = new("LabelControl"):LabelControl(anchor, { 12, 16, 0, 14 }, "^7Optional numbers; blank if unknown.")
	for _, field in ipairs(preferences.sampleFields) do
		if relevant[field.key] then
			local value = current[field.key] or 0
			controls[field.key .. "Label"] = new("LabelControl"):LabelControl(anchor, { 12, rowY + 2, 0, 14 }, field.label)
			controls[field.key] = new("EditControl"):EditControl(anchor, { 306, rowY, 172, 20 }, value > 0 and tostring(value) or "", nil, "%D", 13)
			controls[field.key].tooltipText = field.help
			rowY = rowY + 28
		end
	end
	local function read()
		local values = copyTable(current)
		for _, field in ipairs(preferences.sampleFields) do
			local input = controls[field.key]
			if input then
				local value = input.buf == "" and 0 or tonumber(input.buf)
				if not value or value ~= value or value < 0 or value > field.max then return nil, "Enter a number from 0 to "
					.. string.format("%.0f", field.max) .. "." end
				values[field.key] = value
			end
		end
		local hit, life = values.overkillHitDamage or 0, values.overkillLifeBeforeHit or 0
		if hit > 0 or life > 0 then
			if hit <= 0 or life <= 0 then return nil, "Enter both numbers from the same kill." end
			if hit < life then return nil, "Hit must be at least the Life left." end
		end
		return values
	end
	controls.help = new("LabelControl"):LabelControl(anchor, { 12, rowY + 8, 0, 14 }, function()
		local _, err = read()
		return err and colorCodes.WARNING .. err or "^7You can review the estimates first."
	end)
	controls.save = new("ButtonControl"):ButtonControl(anchor, { 224, rowY + 36, 140, 22 }, "Rescan", function()
		local values = read()
		if values then
			main:ClosePopup()
			onConfirm(values)
		end
	end)
	controls.save.enabled = function() return read() ~= nil end
	controls.close = new("ButtonControl"):ButtonControl(anchor, { 378, rowY + 36, 100, 22 }, "Cancel", function() main:ClosePopup() end)
	main:OpenPopup(490, rowY + 72, "Hit samples", controls, nil, nil, "close")
end
function M.EditGuided(entries, entry, configTab, onConfirmed)
	if not entry.available then return end
	local controls, anchor = { }, { "TOPLEFT", nil, "TOPLEFT" }
	local lines = { }
	for paragraph in (entry.reason .. "\n"):gmatch("(.-)\n") do
		if paragraph == "" then t_insert(lines, "")
		else for _, line in ipairs(main:WrapString(paragraph, 14, 476)) do t_insert(lines, line) end end
	end
	for index, line in ipairs(lines) do
		controls["explain" .. index] = new("LabelControl"):LabelControl(anchor, { 12, 12 + (index - 1) * 18, 0, 14 }, "^7" .. line)
	end
	local y = 28 + #lines * 18
	if entry.choices then
		controls.value = new("DropDownControl"):DropDownControl(anchor, { 12, y, 476, 20 }, entry.choices)
		local current = entry.current; if entry.choiceConfirmed then current = entry.value end
		if current ~= nil then controls.value:SelByValue(current, "val") end
	else
		local _, _, scale = guided.Bounds(entry, entry.valueBuild or configTab.build)
		local current = entry.current; if entry.choiceConfirmed then current = entry.value end
		if current == nil then
			if entry.useDefault then current = entry.restorePlaceholder else current = configTab.placeholder[entry.var] end
		end
		controls.value = new("EditControl"):EditControl(anchor, { 12, y, 160, 20 }, current ~= nil and tostring(current / scale) or "", nil, "^%d%.%-", 14)
		controls.range = new("LabelControl"):LabelControl(anchor, { 184, y + 2, 0, 14 }, scale == 10 and "metres (1 metre = 10 PoB units)"
			or "Enter the amount you actually use")
	end
	controls.help = new("LabelControl"):LabelControl(anchor, { 12, y + 34, 0, 14 }, function()
		if entry.choices then return "^7Nothing changes until you click Use value and then Apply." end
		local _, err = guided.Number(entry, entry.valueBuild or configTab.build, controls.value.buf)
		return err and (colorCodes.WARNING .. err) or "^7Nothing changes until you click Use value and then Apply."
	end)
	controls.save = new("ButtonControl"):ButtonControl(anchor, { 268, y + 70, 100, 22 }, "Use value", function()
		local value = controls.value.buf
		if entry.choices then value = controls.value.list[controls.value.selIndex].val end
		if guided.Set(entry, value, configTab) then main:ClosePopup(); if onConfirmed then onConfirmed() end end
	end)
	controls.save.enabled = function() return entry.choices ~= nil or guided.Number(entry, entry.valueBuild or configTab.build, controls.value.buf) ~= nil end
	controls.default = new("ButtonControl"):ButtonControl(anchor, { 12, y + 70, 172, 22 }, "Use PoB default", function()
		guided.Default(entry, configTab)
		main:ClosePopup()
	end)
	controls.default.shown = not entry.numeric
	controls.close = new("ButtonControl"):ButtonControl(anchor, { 388, y + 70, 100, 22 }, "Cancel", function() main:ClosePopup() end)
	main:OpenPopup(500, y + 108, entry.baseLabel, controls, nil, nil, "close")
end
function M.OpenGuided(configTab, inventory, apply, onApplied)
	local width, height = scanPopupSize(532)
	local entries, retired = guided.Entries(configTab, inventory)
	local controls, anchor = { }, { "TOPLEFT", nil, "TOPLEFT" }
	local function filter()
		controls.list.list = { }
		for _, entry in ipairs(entries) do if entry.available or controls.showAll.state then t_insert(controls.list.list, entry) end end
		controls.list:SelectIndex(1)
	end
	controls.intro = new("LabelControl"):LabelControl(anchor, { 12, 16, 0, 14 },
		"^7PoB can't find these in your build. Tick one to set it yourself.")
	controls.showAll = new("CheckBoxControl"):CheckBoxControl(anchor, { 12, 48, 16 }, "Also show settings not used by this build", filter, nil, false)
	controls.showAll.labelRight = true
	controls.list = new("ListControl"):ListControl(anchor, { 12, 80, width - 24, height - 198 }, 22, "VERTICAL", false, { })
	controls.list.showRowSeparators = true
	controls.list.OnAnyKeyDown = closeListOnEscape
	controls.list.GetRowValue = function(_, _, _, entry)
		return (not entry.available and "^8[Not used] " or entry.selected and "^2[Chosen] " or colorCodes.WARNING .. "[Choose] ") .. "^7" .. entry.section .. ": "
			.. entry.label
	end
	controls.list.OnSelClick = function(_, _, entry)
		if entry.selected then entry.selected = false else M.EditGuided(entries, entry, configTab) end
	end
	controls.list.OnSelKeyDown = function(self, index, entry, key)
		if key == "SPACE" then self:OnSelClick(index, entry) end
	end
	controls.list.AddValueTooltip = function(_, tooltip, _, entry)
		tooltip:Clear()
		for _, line in ipairs(main:WrapString(entry.reason, 14, 600)) do tooltip:AddLine(14, "^7" .. line) end
		if not entry.available then tooltip:AddLine(14, "^8Not used by this build; left alone.") end
	end
	controls.help = new("LabelControl"):LabelControl(anchor, { 12, height - 102, 0, 14 }, "^7No maximums are filled in for you.")
	controls.legacy = new("LabelControl"):LabelControl(anchor, { 12, height - 80, 0, 14 }, "^7" .. retired
		.. " settings for old game versions are not shown.")
	local function pending()
		local count = 0
		for _, entry in ipairs(entries) do
			if entry.selected and (entry.current ~= entry.value or entry.useDefault or entry.clearPlaceholder and configTab.placeholder[entry.var] ~= nil) then
				count = count + 1
			end
		end
		return count
	end
	controls.save = new("ButtonControl"):ButtonControl(anchor, { width - 292, height - 40, 168, 22 }, function() return "Apply " .. pending() .. " settings" end, function()
		if apply(configTab, entries) then main:ClosePopup(); if onApplied then onApplied() end end
	end)
	controls.save.enabled = function() return pending() > 0 end
	controls.close = new("ButtonControl"):ButtonControl(anchor, { width - 112, height - 40, 100, 22 }, "Cancel", function() main:ClosePopup() end)
	filter()
	main:OpenPopup(width, height, "Other settings: your choices", controls, nil, nil, "close")
	return entries
end

return M
