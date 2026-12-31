-- Path of Building
--
-- One-click build setup backed by ordinary, independently saved PoB config sets.
-- This module owns the setup lifecycle and actions, the check marks beside the
-- options, the Setup details and Fight settings popups, and the lifecycle of
-- generated config sets: creation, regeneration when the build changes, and the
-- override layer for values the player edits in a generated set. Depends on
-- ConfigAutoScan, ConfigAutoInventory, ConfigAutoModel and ConfigAutoRulesBuild;
-- no other ConfigAuto module requires it.
--
-- Fields this module keeps on the ConfigTab (config):
--   autoSetupCache     weak-keyed: generated set -> { stamp, hash, baseline, summary, generated, failed, refresh, updated }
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
-- check marks" in All settings) hides only the markers and stops their automatic check.
local t_insert = table.insert
local t_concat = table.concat
local m_min = math.min

local M = { }
local scanner = require("Modules.ConfigAutoScan")
local support = require("Modules.ConfigAutoInventory").Support
local model = require("Modules.ConfigAutoModel")
local preferences, plainText = model.Preferences, model.Text
local optionsByName = model.optionsByName
local effectTooltip = require("Modules.ConfigEffectTooltip")
local charts = require("Modules.ConfigEffectChart")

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

-- Adds the mark beside a Configuration control: a green check for a value that fits
-- the build, a red cross for a known problem, or an orange question mark when PoB
-- can't be sure. The tooltip says why.
-- Options the scanner does not cover get no indicator. isNativeInvalid is the
-- ConfigTab check for a set value whose requirements the build no longer meets.
function M.AddMarker(config, control, varData, isNativeInvalid)
	if not varData.var or not support.GetAssessment(varData).supported then return end
	local var = varData.var
	local marker = new("TooltipLabelControl"):TooltipLabelControl({ "LEFT", control, "RIGHT" }, { 4, 0, 12, 12 }, "")
	-- The plain status is asked for several times while drawing one frame
	-- (shown, icon); ConfigTab:Draw provides markerStatusFrame so it is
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

-- A generated set from a file can come from an older build or older rules, so it is
-- made again when you first use it. Your own edits stay.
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
			-- Save omits inputs equal to their displayed defaults. Restore
			-- explicit edits and cleared inputs before recording the baseline.
			applyOverrides(set.input, set.autoOverrides or { })
			config.autoSetupCache[set] = { loaded = true, refresh = true, hash = set.autoSourceHash, baseline = savedBaseline(set) }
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

-- Settings that only you can fill in have no card. Setup details lists them, so
-- nothing is left out in silence.
local function openChoices(summary, report)
	local listed, open = { }, { }
	for _, row in ipairs(summary) do listed[row.var] = true end
	for _, entry in ipairs(report or { }) do
		if entry.review and (entry.choices or entry.numeric) and not listed[entry.var] and support.IsInScope(entry.var) then
			t_insert(open, { var = entry.var, label = StripEscapes(optionsByName[entry.var].label):gsub("[?:]$", ""), status = "Left out", open = true,
				reason = plainText.Reason(entry, entry.assessment, optionsByName[entry.var], preferences.Get(main), false), about = entry.about })
		end
	end
	return open
end

-- How many settings have another value in the new setup. A number counts together
-- with its own checkbox, and the custom modifiers of the build count as one.
local function countChanges(set, draft)
	local changed, count = { }, textOf(set.customModsList or { }) == textOf(draft.customModsList or { }) and 0 or 1
	for var in pairs(optionsByName) do
		changed[var] = scanner.SetupValueLabel(var, set.input, set.placeholder) ~= scanner.SetupValueLabel(var, draft.input, draft.placeholder)
	end
	for var, different in pairs(changed) do
		local parent = optionsByName[var].ifOption
		if different and not (type(parent) == "string" and changed[parent]) then count = count + 1 end
	end
	return count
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
	local changed = created or removedEdits or not scanner.SameSetupValues(set, draft)
		or set.autoSettings ~= nil and preferences.Key(set.autoSettings, true) ~= preferences.Key(settings, true)
	set.autoSettings = settings
	local updated = changed and cache[set] and cache[set].refresh and countChanges(set, draft) or nil
	if changed then
		set.input, set.placeholder, set.customModsList = draft.input, draft.placeholder, draft.customModsList
	end
	scanner.RecordSettingChecks(config, set, report, applied, settings)
	cache[set] = { stamp = stamp, summary = summary, open = openChoices(summary, report), baseline = baseline, inspected = setupValues(set), updated = updated }
	return set, changed
end

-- Regenerates only when the cached set was not made from the current sources.
-- Force always regenerates. Reset discards all edits (true) or a list of fields.
local function generate(config, base, set, activity, force, reset)
	local stamp = sourceStamp(config, base, set)
	local state = set and config.autoSetupCache[set]
	-- A failed reset must leave the baseline available for the next update.
	if state and not state.failed and not state.refresh and not force and not reset then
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
-- build has settled, also once after loading. Returns true when its values changed.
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
			-- First sight of this setup. After Undo its values stand
			state = state or { baseline = savedBaseline(set) }
			state.stamp = stamp
			config.autoSetupCache[set] = state
			pending = state.refresh and { set = set, stamp = stamp } or nil
		elseif stamp ~= state.stamp or state.refresh then
			pending = { set = set, stamp = stamp }
		else
			pending = nil
		end
	end
	config.autoSetupPending = pending
	if pending and settled then
		-- Opening a build asks nothing and uses the fight settings it was saved with
		local opened = state.refresh
		if config.autoAskSettings and not opened then
			if not main.popups[1] then
				askSettings(config, function() config.autoSetupRevision = nil end)
			end
			return
		end
		config.autoSetupPending = nil
		local chosen, changed = regenerate(config, base, set, set.autoActivity, pending.stamp)
		if not chosen then return end
		if changed then
			config.input, config.placeholder = set.input, set.placeholder
			config:UpdateControls()
			config:BuildModList()
		end
		if opened and (config.autoSetupCache[set].updated or 0) == 0 then
			-- Nothing to undo. The first undo step continues from this check
			config.undo[1] = config:CreateUndoState()
		elseif changed then
			local modified = config.modFlag
			config:AddUndoState()
			-- Only looking at a build is no reason to ask whether to save it
			if opened then config.modFlag = modified end
		end
		return changed
	end
end

-- The markers of a generated setup need a scan record even when it was not made
-- in this session (a set loaded from a file has none). This read-only pass records
-- one for an active generated set without a record, or with a stale one, once the
-- build has settled and the Configuration tab has shown the indicators for the same
-- delay, so loading a build or passing through the tab never scans. A manual set is
-- never scanned here: it costs a build that does not use the feature nothing.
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

-- A saved setup has no summary. Edits to the enemy or custom modifiers can
-- also invalidate a previous explanation without changing the build's gear.
local function inspectSetup(config, set)
	local state = config.autoSetupCache[set]
	local values = setupValues(set)
	if state and state.summary and state.inspected == values then return state end
	local base = baseFor(config, set)
	local ok, draft, summary, report = pcall(scanSetup, config, base, set, set.autoActivity, preferences.ForSetup(config, set))
	if not ok then
		ConPrintf("Auto-configure could not check this setup: %s", tostring(draft))
		return
	end
	state = state or { baseline = savedBaseline(set) }
	applyOverrides(draft.input, set.autoOverrides or { })
	state.summary, state.open, state.outdated, state.inspected = summary, openChoices(summary, report), not scanner.SameSetupValues(set, draft), values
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

-- Shows how the build turns into kills, enemy hits and charges.
local function paceChart(config, set, summary, y)
	local pace, charges = require("Modules.ConfigAutoSources").Fight(config, summary), { }
	for _, row in ipairs(summary) do
		local name = row.var:match("^use(%a+)Charges$")
		local calc = row.calculation
		if name and calc and calc.average and calc.retained then
			-- One full column shows nothing
			local always = calc.shares and math.max(unpack(calc.shares)) >= 0.95
			t_insert(charges, { name = name, maximum = row.about and row.about.data and row.about.data.limit or calc.retained,
				calculation = always and setmetatable({ shares = false }, { __index = calc }) or calc })
		end
	end
	local flasks, during = { }, { }
	for _, row in ipairs(pace.bossTime and config.setupView.controls.effects.list or { }) do
		if row.flasks then
			for _, flask in ipairs(row.flasks) do if flask.share < 0.995 then t_insert(flasks, charts.FlaskBar(flask, row.total)) end end
		elseif row.var == "multiplierRage" and row.calculation and row.calculation.curve and row.maximum and not row.edited then
			t_insert(during, charts.RageLine(row.calculation, row.maximum, true))
		end
	end
	-- On a low screen the flasks are only on their own card
	if 338 + charts.Height(during) + charts.Height(flasks) <= (main.screenH or 600) - 140 then
		for _, flask in ipairs(flasks) do t_insert(during, flask) end
	end
	-- Without kills or charges there is only a short list of numbers to show.
	local width, height = (pace.killTime or pace.bossTime or #charges > 0) and 700 or 340, pace.killTime and 464 or pace.bossTime and 338 + charts.Height(during) or 210
	return new("ConfigPaceControl"):ConfigPaceControl({ "TOPLEFT", nil, "TOPLEFT" }, { 20, y, width, height }, pace, charges,
		scanner.SetupValueLabel("enemyIsBoss", set.input, set.placeholder), during), width, height
end

-- The name and the short reason of a setting, the same as on its card.
local function describeRow(config, set, row)
	local out = row.status == "Left out"
	row.name = require("Modules.ConfigAutoSources").SettingName(row.label)
	for _, effect in ipairs(config.setupView.controls.effects.list) do
		if effect.var == row.var or effect.amountVar == row.var then
			row.name = effect.title
			if out and not effect.active then
				row.note, row.card = StripEscapes(effect.first .. " " .. (effect.second or "")), true
				return
			elseif not out and effect.active then
				row.note, row.card = StripEscapes(effect.first .. " " .. (effect.second or "")), true
				return
			end
		end
	end
	local option = optionsByName[row.var]
	if row.open or out and option and option.type == "list" then
		row.note = "Only you can choose this. You find it in All settings."
	elseif out then
		row.note = effectTooltip.Brief(row, option, row.name, set)
	else
		row.note = plainText.Plain(row.about and row.about.evidence or row.reason and row.reason:match("^[^\n]*") or "")
	end
end

function M.OpenDetails(config)
	local anchor, controls = { "TOPLEFT", nil, "TOPLEFT" }, { }
	local set = M.Active(config)
	if not set then return end
	local base = baseFor(config, set)
	local state = inspectSetup(config, set)
	local rows = state and state.summary and copyTable(state.summary) or { }
	for _, row in ipairs(state and state.open or { }) do
		t_insert(rows, copyTable(row))
		rows[#rows].value = scanner.SetupValueLabel(row.var, set.input, set.placeholder)
	end
	local overrides = M.CaptureOverrides(config, set)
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
	for var, option in pairs(optionsByName) do
		if not listed[var] and overrides[var] == nil and support.IsInScope(var) and (base.input[var] ~= nil or set.input[var] ~= nil) then
			local value = scanner.SetupValueLabel(var, set.input, set.placeholder)
			if value ~= scanner.SetupValueLabel(var, base.input, base.placeholder) then
				t_insert(rows, { var = var, label = StripEscapes(option.label):gsub("[?:]$", ""), value = value, status = "Left out",
					reason = "Not filled in automatically." })
			end
		end
	end
	if hasCustomModsOverride(set) then
		t_insert(rows, { var = "customModsList", label = "Custom modifiers", status = "Edited", value = "Local",
			reason = "Update setup keeps the modifier groups you edited in this setup." })
	end
	-- Compare the two sets, including settings without an effect card.
	-- A calculated effect can still be active with its checkbox cleared.
	for _, row in ipairs(rows) do
		local option = optionsByName[row.var]
		if option then
			-- The build can give an effect that this setup leaves alone. Its card shows what PoB counts.
			for _, effect in ipairs(row.status == "Left out" and config.setupView.controls.effects.list or { }) do
				if effect.active and (effect.var == row.var or effect.amountVar == row.var) then
					row.status, row.reason = "Calculated", "This setup leaves the number to PoB."
					if option.type == "check" then
						row.value, row.reason = "On from your build", "PoB already counts this because of your build, even with its box off."
						-- Without the box you only have your minimum charges
						if effect.atMinimum then row.value, row.fewer = effect.amount .. " from your build", base.input[row.var] == true end
					elseif effect.amount and base.input[row.var] ~= nil then
						row.value = plainText.ValueLabel(row.var, option, effect.amount)
					end
					break
				end
			end
			row.manual = scanner.SetupValueLabel(row.var, base.input, base.placeholder)
			row.changed = row.manual ~= row.value and (row.status ~= "Calculated" or option.type ~= "check" or row.fewer)
			-- PoB hides a setting from the form when nothing in the build uses it.
			local control = config.varControls[row.var]
			row.unused = row.status == "Left out" and control and control.meetsRequirements and not control.meetsRequirements()
		end
		if row.var == "enemyIsBoss" and set.input.enemyIsBoss == "None" then row.value = "Regular enemy" end
		describeRow(config, set, row)
	end
	-- A checkbox and its own number are one setting to you
	local byVar = { }
	for _, row in ipairs(rows) do byVar[row.var] = row end
	for _, row in ipairs(rows) do
		local parent = optionsByName[row.var] and byVar[optionsByName[row.var].ifOption]
		if parent and parent ~= row and parent.name == row.name and parent.changed and row.changed and parent.status == row.status then
			parent.merged = true
			-- Without the checkbox its number does nothing
			if parent.manual == "Off" then row.manual = "Off" end
			if parent.value == "Off" then row.value = "Off" end
		end
	end
	for index = #rows, 1, -1 do if rows[index].merged then table.remove(rows, index) end end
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
	-- A small screen shows either the settings or the calculation.
	local showChart = false
	local function listShown() return wide or not showChart end
	controls.title = new("LabelControl"):LabelControl(anchor, { 20, 24, 0, 24 }, "^7" .. (count == 0 and "Auto-configure changed nothing" or "Auto-configure changed " .. count .. (count == 1 and " setting" or " settings")))
	controls.title.shown = listShown
	controls.intro = new("LabelControl"):LabelControl(anchor, { 20, 52, 0, 14 }, not summary and colorCodes.WARNING .. "PoB couldn't check your build. Your saved setup is unchanged. Try Update setup."
		or state.outdated and colorCodes.WARNING .. "Your build changed since this was made. Click Update setup in the Configuration tab. Your edits stay."
		or #rows > 0 and "^xB3BABFLeft is your own value from before, right is the value used now. Hover a setting to see why."
		or "Your build needs no other settings than PoB's own.")
	controls.list = new("ConfigDetailsListControl"):ConfigDetailsListControl(anchor, { 20, 82, listWidth, 0 }, rows, function(tooltip, row)
		M.AddWrappedTooltip(tooltip, row.label, 16, 480)
		if row.manual and row.manual ~= row.value then
			M.AddWrappedTooltip(tooltip, "Before: " .. row.manual .. "      Now: " .. row.value, 14, 480)
		end
		tooltip:AddSeparator(6)
		local card = row.card and row.status ~= "Edited" and row.status ~= "Outdated"
		if card then M.AddWrappedTooltip(tooltip, row.note, 14, 480) end
		if not card or preferences.ForSetup(config, set).showDetails then M.AddWrappedTooltip(tooltip, plainText.Plain(row.reason), 14, 480) end
	end)
	controls.intro.shown = listShown
	controls.scrollBar = controls.list.scrollBar
	controls.list.shown = function() return #rows > 0 and listShown() end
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
	local popup
	local footerY = bodyHeight + 38
	local lastY = width < 700 and footerY + 30 or footerY
	controls.settings = new("ButtonControl"):ButtonControl(anchor, { 20, footerY, 130, 22 }, "Fight settings...", function()
		main:ClosePopup()
		M.OpenSettings(config)
	end)
	controls.settings.tooltipText = "How big packs are, how often enemies hit you, and how careful PoB is."
	if not wide and summary and summary.pace then
		local chart, _, height = paceChart(config, set, summary, 24)
		controls.chart, chart.shown = chart, function() return showChart end
		controls.pace = new("ButtonControl"):ButtonControl(anchor, { 160, footerY, 140, 22 }, function() return showChart and "Show settings" or "Show calculation" end, function()
			showChart = not showChart
			-- The calculation can need more room than the list
			local extra = showChart and math.max(0, m_min(height - bodyHeight, screenH - lastY - 60)) or 0
			for _, name in ipairs({ "settings", "pace", "retry", "close" }) do
				local control = controls[name]
				control.restY = control.restY or control.y
				control.y = control.restY + extra
			end
			popup.height = lastY + 36 + extra
			popup.y = math.floor((screenH - popup.height) / 2)
		end)
	end
	controls.retry = new("ButtonControl"):ButtonControl(anchor, { width - 228, lastY, 100, 22 }, "Reset edits", function()
		local name = set.autoActivity == "maps" and "Mapping" or "Boss fight"
		local confirm = main:OpenConfirmPopup("Reset " .. name .. " edits?",
			"This removes everything you changed in this setup, also custom modifiers.\nPoB then decides again from your build. Your own setup stays as it is.",
			"Reset edits", function()
				main:ClosePopup()
				M.Select(config, set.autoActivity, true)
			end)
		-- An accidental Enter must not discard edits.
		confirm.enterControl = nil
	end)
	controls.retry.tooltipText = "Forget what you changed in this setup and let PoB decide again."
	controls.retry.shown = next(overrides) ~= nil or hasCustomModsOverride(set)
	controls.close = new("ButtonControl"):ButtonControl(anchor, { width - 120, lastY, 100, 22 }, "Done", function() main:ClosePopup() end)
	-- An empty scroll function lets the popup pass the mouse wheel to the list.
	popup = main:OpenPopup(width, lastY + 36, "Setup details", controls, nil, nil, "close", function() end)
end

-- ============================================================================
-- Fight settings: how your fights go, for every estimate at once
-- ============================================================================

-- Save for every build, or only for this build when it keeps settings of its own.
local function saveSettings(config, values)
	if config.autoSavedSettings then
		config.autoSavedSettings = values
		for _, set in pairs(config.configSets) do if set.autoSettings then set.autoSettings = values end end
	else
		main.autoConfigureSettings = values
		main:SaveSettings()
	end
end

function M.OpenSettings(config)
	if config.autoAskSettings then
		askSettings(config, function() M.OpenSettings(config) end)
		return
	end
	local set = M.Active(config)
	local settings, own = preferences.ForSetup(config, set), config.autoSavedSettings ~= nil
	local controls, anchor, fields = { }, { "TOPLEFT", nil, "TOPLEFT" }, { }
	local advanced, popup = false, nil
	local rowHeight, fieldX, width = 25, 256, 500
	local function simple() return not advanced end
	local function expert() return advanced end
	local function label(key, y, text, shown)
		controls[key .. "Label"] = new("LabelControl"):LabelControl(anchor, { 16, y + 3, 0, 14 }, "^7" .. text)
		controls[key .. "Label"].shown = shown
	end
	local function heading(y, text, shown, hint)
		local control = new("Control"):Control(anchor, { 16, y, width - 32, 18 })
		control.shown = shown
		function control:Draw()
			local x, top = self:GetPos()
			charts.Heading(x, top, self.width, text, hint and hint())
		end
		controls[text] = control
	end
	local updatePreset
	local function number(field, x, y, shown, name)
		if name then label(field.key, y, name, shown) end
		local edit = new("EditControl"):EditControl(anchor, { x, y, 72, 20 }, tostring(settings[field.key]), nil, "^%d%.%-", 8, function() updatePreset() end)
		edit.tooltipText = (field.help and field.help .. "\n" or "") .. "From " .. field.min .. " to " .. field.max .. "."
		edit.borderFunc = function()
			local value = tonumber(edit.buf)
			if not value or value < field.min or value > field.max then return 1, 0.4, 0.2 end
			return 0.5, 0.5, 0.5
		end
		edit.shown = shown
		local unit = new("LabelControl"):LabelControl(anchor, { x + 80, y + 3, 0, 14 }, charts.colours.label .. (field.key == "effectUptime" and "% of the time" or field.unit))
		unit.shown = shown
		controls[field.key], controls[field.key .. "Unit"] = edit, unit
		t_insert(fields, field)
	end
	controls.intro = new("LabelControl"):LabelControl(anchor, { 16, 18, 0, 14 },
		own and "^7How your fights go. PoB uses this for this build only." or "^7How your fights go. PoB uses this for all your builds.")
	local byKey = { }
	for _, list in ipairs({ preferences.fields, preferences.modelFields, preferences.modelChoices }) do
		for _, field in ipairs(list) do byKey[field.key] = field end
	end

	-- One choice for how careful PoB is, the number behind it and what that means
	heading(44, "When does an effect count?", simple)
	controls.preset = new("DropDownControl"):DropDownControl(anchor, { 16, 68, 224, 20 }, { }, function(index)
		local preset = preferences.presets[index]
		for key, value in pairs(preset and preset.values or { }) do controls[key]:SetText(tostring(value)) end
	end)
	for _, preset in ipairs(preferences.presets) do t_insert(controls.preset.list, preset.label) end
	t_insert(controls.preset.list, "My own number")
	controls.preset.shown = simple
	controls.preset.tooltipText = "Careful counts fewer effects, Optimistic counts more."
	number(byKey.effectUptime, fieldX, 68, simple)
	updatePreset = function()
		controls.preset.selIndex = #controls.preset.list
		for index, preset in ipairs(preferences.presets) do
			local matches = true
			for key, value in pairs(preset.values) do matches = matches and controls[key] and tonumber(controls[key].buf) == value end
			if matches then controls.preset.selIndex = index end
		end
	end
	controls.picture = new("Control"):Control(anchor, { 16, 100, width - 32, 34 })
	controls.picture.shown = simple
	function controls.picture:Draw()
		local x, y = self:GetPos()
		charts.Limit(tonumber(controls.effectUptime.buf), x, y, self.width)
	end
	heading(150, "A pack", simple, function() return charts.Pack(tonumber(controls.mappingPackSize.buf), tonumber(controls.mappingMonstersPerHit.buf)) end)
	number(byKey.mappingPackSize, fieldX, 174, simple, "Monsters in it")
	number(byKey.mappingMonstersPerHit, fieldX, 174 + rowHeight, simple, "Monsters each attack hits")
	heading(236, "Enemy hits at you", simple)
	number(byKey.mappingHitRate, fieldX, 260, simple, "In a pack")
	number(byKey.bossHitsPerSecond, fieldX, 260 + rowHeight, simple, "In a boss fight")
	local footerY = 336

	-- The rest, in the same columns
	local y = 44
	local checks = { { key = "assumeSolo", label = "I fight alone, so nobody removes my Hallowing Flames" },
		{ key = "askAllAssumptions", label = "Leave estimates off until I turn them on" },
		{ key = "showDetails", label = "Show the full calculation in Setup details" } }
	local function ownDistances()
		return advanced and controls.distanceProfile.list[controls.distanceProfile.selIndex].val == "PROFILE"
	end
	for _, part in ipairs({
		{ "Packs and hits", "mappingPackDistance", "incomingAttackShare", "incomingDamageEventRate" },
		{ "Your skill", "mainSkillActivity", "calculationProfile", "overlapProfile" },
		{ "Distance to the enemy", "distanceProfile", "meleeDistanceMetres", "projectileDistanceMetres" },
	}) do
		heading(y, part[1], expert)
		y = y + 24
		for index = 2, #part do
			local field = byKey[part[index]]
			if field.list then
				label(field.key, y, field.label, expert)
				controls[field.key] = new("DropDownControl"):DropDownControl(anchor, { fieldX, y, 228, 20 }, field.list)
				controls[field.key]:SelByValue(settings[field.key], "val")
				controls[field.key].shown = expert
			else
				number(field, fieldX, y, field.key:find("DistanceMetres$") and ownDistances or expert, field.label)
			end
			y = y + rowHeight
		end
		y = y + 8
	end
	heading(y, "Other", expert)
	y = y + 24
	for _, check in ipairs(checks) do
		controls[check.key] = new("CheckBoxControl"):CheckBoxControl(anchor, { 16, y, 16 }, check.label, nil, nil, settings[check.key])
		controls[check.key].labelRight = true
		controls[check.key].shown = expert
		y = y + 22
	end
	updatePreset()

	local function read()
		local values = copyTable(settings)
		for _, field in ipairs(fields) do values[field.key] = controls[field.key].buf end
		for _, field in ipairs(preferences.modelChoices) do values[field.key] = controls[field.key].list[controls[field.key].selIndex].val end
		for _, check in ipairs(checks) do values[check.key] = controls[check.key].state end
		for _, field in ipairs(preferences.modelFields) do
			-- PoB stores a distance in tenths of a metre
			local value = tonumber(values[field.key])
			if value and math.abs(value * 10 - round(value * 10)) > 1e-7 then return nil, field.label .. ": use tenths of a metre, such as 1.5." end
		end
		return preferences.Validate(values)
	end
	controls.help = new("LabelControl"):LabelControl(anchor, { 16, 0, 0, 14 }, function()
		local _, err = read()
		return err and colorCodes.WARNING .. err or ""
	end)
	controls.more = new("ButtonControl"):ButtonControl(anchor, { 16, 0, 110, 22 }, function() return advanced and "< Back" or "Advanced..." end)
	controls.save = new("ButtonControl"):ButtonControl(anchor, { width - 224, 0, 100, 22 }, "Save", function()
		local values = read()
		if not values then return end
		main:ClosePopup()
		saveSettings(config, values)
		if set and M.Active(config) == set then M.Select(config, set.autoActivity, false, true) end
	end)
	controls.save.enabled = function() return read() ~= nil end
	controls.close = new("ButtonControl"):ButtonControl(anchor, { width - 116, 0, 100, 22 }, "Cancel", function() main:ClosePopup() end)
	local function place()
		local footer = advanced and y + 30 or footerY
		controls.help.y = footer - 24
		for _, name in ipairs({ "more", "save", "close" }) do controls[name].y = footer end
		if popup then
			popup.height = footer + 36
			popup.y = math.floor((main.screenH - popup.height) / 2)
		end
	end
	controls.more.onClick = function()
		advanced = not advanced
		place()
	end
	place()
	popup = main:OpenPopup(width, footerY + 36, "Fight settings", controls, nil, nil, "close")
end

return M
