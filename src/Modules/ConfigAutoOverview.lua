-- Path of Building
--
-- Configuration opens on the effects of the current build. The complete
-- form keeps its own focus, input handling, search text and scroll position.
local sources = require("Modules.ConfigAutoSources")
local effectTooltip = require("Modules.ConfigEffectTooltip")
local charts = require("Modules.ConfigEffectChart")
local preview = require("Modules.ConfigEffectPreview")
local model = require("Modules.ConfigAutoModel")
local M = { }
local gold = "^xE9C686"
local muted = "^xB3B3B3"
local amber = "^xEDBE74"

local function openSource(config, source)
	local build = config.build
	if source.target == "Items" then
		local tab = build.itemsTab
		local item = tab.items[source.itemId]
		if not item then return end
		local list = tab.controls.itemList
		list:UpdateList()
		local index = isValueInArray(list.list, item.id)
		if not index then
			list.controls.loadoutFilter.selIndex = 1
			list:UpdateList()
			index = isValueInArray(list.list, item.id)
		end
		if index then list:SelectIndex(index) end
		tab.controls.scrollBarV:SetOffset(0)
		-- Never discard an unfinished craft. The selected item is still
		-- available in the list, including its normal hover tooltip.
		local draft = tab.displayItem
		local saved = draft and tab.items[draft.id]
		if draft and (not saved or draft:BuildRaw() ~= saved:BuildRaw()) then
			tab.snapHScroll = "LEFT"
		else
			local copy = new("Item"):Item(item:BuildRaw())
			copy.id = item.id
			tab:SetDisplayItem(copy)
		end
		build.viewMode = "ITEMS"
	elseif source.target == "Tree" then
		local node = build.spec.nodes[source.nodeId]
		if not node then return end
		local tab = build.treeTab
		tab.jumpToNode, tab.jumpToX, tab.jumpToY = true, node.x, node.y
		tab.viewer.focusNodeId, tab.viewer.focusUntil = node.id, GetTime() + 3500
		build.viewMode = "TREE"
	elseif source.target == "Skills" then
		local list = build.skillsTab.controls.groupList
		local index = isValueInArray(list.list, source.group)
		if index and list:SelectIndex(index) then build.viewMode = "SKILLS" end
	elseif source.custom then
		config.setupView.controls.custom:Click()
		config.setupView.focusCustom = source.blockIndex or true
	elseif source.effect then
		local list = config.setupView.controls.effects
		for i, effect in ipairs(list.list) do
			if effect.var == source.effect then
				if effect.folded and not list.unfolded then list:SetUnfolded(true) end
				list.selIndex = i
				list.scrollBar:ScrollIntoView(effect.y, effect.height)
				list.onSelect(effect)
				return
			end
		end
	end
end

local function actions(row, set, edited)
	local first = row.sources[1]
	local option = model.optionsByName[row.var]
	row.targets = { }
	for _, source in ipairs(row.sources) do
		table.insert(row.targets, source)
	end
	if #row.sources == 1 and first.target then row.link = first end
	if row.limit then table.insert(row.targets, row.limit) end
	-- Only expose the shared assumption for a single direct on-kill
	-- grant. An estimate, a stack count or a separate edit has its own control.
	local spec = model.Conditions[row.var]
	row.killToggle = set.autoActivity == "maps" and not row.configured and not row.edited and not row.amountVar
		and spec and spec.actor == "player" and row.link and first.stat == spec.flag and first.condition == "KilledRecently"
		and (row.active and set.input.conditionKilledRecently
			or not row.active and not set.input.conditionKilledRecently and edited("conditionKilledRecently"))
	row.canEdit = not row.killToggle and option and (row.amountVar ~= nil or (option.type == "check" or row.other) and (row.configured or not row.active))
	row.canRestore = row.edited and set.autoActivity
end

local function status(config, ui)
	local narrow = config.width > 0 and config.width < 465
	if config.autoSetupError then return colorCodes.WARNING .. "Setup failed. Try again." end
	local set = ui.Active(config)
	if config.autoSetupPending then return "Updating..." end
	local state = set and config.autoSetupCache[set]
	if state and state.outdated then return colorCodes.WARNING .. "Your build changed since this was made. Click Update setup." end
	if set and not (state and state.summary) then return amber .. (narrow and "Saved setup. Click to update." or "Saved setup. Update it to check your current build.") end
	local env = config.build.calcsTab.mainEnv
	local skill = env and env.player.mainSkill
	if skill and not model.SkillEnabled(skill) then
		return colorCodes.WARNING .. "Your main skill is turned off, so PoB can't calculate it. Check the Skills tab."
	elseif skill and skill.activeEffect.grantedEffect.id == "Melee" then
		return config.build.skillsTab.socketGroupList[1] and "PoB is calculating your basic attack, not a skill. Pick your skill under Main Skill, top left." or "Add your main skill in Skills to get started."
	end
	if skill and state and state.summary then
		local name = skill.activeEffect.grantedEffect.name
		if state.summary.damageSkill then
			return name .. " does no damage, so this setup counts with " .. state.summary.damageSkill .. ", from your Full DPS."
		elseif state.summary.noDamage then
			return colorCodes.WARNING .. name .. " does no damage. Pick the skill you kill with under Main Skill, top left."
		end
	end
	if not set then return narrow and "Choose what you want to check." or "Choose Mapping or Boss fight. PoB fills in the settings from your gear, passives and skills." end
	local target = ({ None = "regular monster", Boss = "map boss", Pinnacle = "Pinnacle boss", Uber = "Uber Pinnacle boss" })[set.input.enemyIsBoss]
	local count = state and state.updated or 0
	local update = narrow and "Updates by itself." or "Updates by itself when you change your build."
	if count > 0 then update = narrow and "Updated." or string.format("Updated for your current build: %d setting%s changed.", count, count == 1 and "" or "s") end
	-- The boss is in the list next to your damage
	return (target and set.autoActivity == "maps" and set.input.enemyIsBoss ~= "None" and ("Enemy: " .. target .. ". ") or "") .. update
end

local function caption(x, y, height, text, width, align)
	if width and DrawStringWidth(height, "VAR", text) > width then
		local last = DrawStringCursorIndex(height, "VAR", text, width - DrawStringWidth(height, "VAR", "..."), 0)
		text = text:sub(1, last - 1) .. "..."
	end
	SetDrawColor(1, 1, 1)
	DrawString(x, y, align or "LEFT", height, "VAR", text)
end

-- The active activity stays explicit even without colour. The embossed
-- backgrounds and icons are from PoB's existing local image set.
local function drawChoice(self, viewPort, noTooltip)
	local x, y = self:GetPos()
	local width, height = self:GetSize()
	local selected, hover = self:GetProperty("locked"), self:IsMouseOver()
	local wide = width >= 294
	SetDrawColor(selected and gold or hover and "^xAA997E" or "^x4B4C4D")
	DrawImage(nil, x, y, width, height)
	SetDrawColor(self.clicked and hover and "^x38332B" or selected and "^x2A241D" or hover and "^x1F2427" or "^x14181B")
	DrawImage(nil, x + 1, y + 1, width - 2, height - 2)
	local tree = main.tree[latestTreeVersion]
	local ornament = tree.assets.PSGroupBackground2
	if wide and ornament then
		SetViewport(x + 1, y + 1, width - 2, height - 2)
		SetDrawColor(1, 1, 1, 0.6)
		DrawImage(ornament.handle, width - 213, -96, 266, 266, unpack(ornament))
		SetViewport()
	end
	-- The choices share the row, so a small window only has room for the name.
	local small = width < 120
	local left = x + (small and 8 or 14)
	if width >= 216 then
		if not self.image then self:SetImage(self.assetPath) end
		local size = math.min(height - 16, 48)
		SetDrawColor(1, 1, 1)
		DrawImage(self.image, left - 2, y + (height - size) / 2, size, size)
		left = left + size + 10
	end
	local top = y + math.floor(height / 2)
	local labelSize = small and 16 or 21
	caption(left, small and top - 8 or top - 24, labelSize, (selected and gold or "^7") .. self.label, width - (left - x) - 6)
	if not small then
		local space = width - (left - x) - (selected and width > 264 and 40 or 8)
		caption(left, top + 5, 15, muted .. (DrawStringWidth(15, "VAR", self.description) <= space and self.description or self.short), space)
	end
	if selected then
		SetDrawColor(gold)
		DrawImage(nil, x + 1, y + height - 3, width - 2, 2)
		if width > 264 then main:DrawCheckMark(x + width - 28, top, 18) elseif not small then main:DrawCheckMark(x + width - 16, top - 12, 11) end
	end
	if hover and not noTooltip then
		SetDrawLayer(nil, 100)
		self:DrawTooltip(x, y, width, height, viewPort)
		SetDrawLayer(nil, 0)
	end
end

-- What PoB would count without your edit. The last scan either ran before the edit, so
-- its own setup has the answer, or it kept the answer apart. Without an answer the
-- build can still have the effect by itself, so say nothing then.
local function estimateFor(row, summary, baseline)
	local function value(var)
		if baseline.overrides[var] ~= nil then return summary.estimates[var] end
		return baseline.input[var] or false
	end
	local on, amount = value(row.var), row.amountVar and value(row.amountVar)
	if not on or on == 0 or amount == 0 then return end
	local label = model.Text.ValueLabel
	if row.list then return "PoB would use " .. label(row.var, model.optionsByName[row.var], on) .. "." end
	return "PoB would count " .. (amount and label(row.amountVar, model.optionsByName[row.amountVar], amount) or row.amountVar and not row.percent and "the maximum" or "it") .. "."
end

local function setRows(view, config)
	local list = view.controls.effects
	local build, set = config.build, config.configSets[config.activeConfigSetId]
	local state = config.autoSetupCache[set]
	if build.buildFlag then return end
	local current = state and not state.outdated and not state.failed and not config.autoSetupPending and state.summary
	if view.revision == build.outputRevision and view.set == set and view.state == state and view.summary == current then return end
	local selection = list.list[list.selIndex] and list.list[list.selIndex].var
	local baseline = state and state.baseline
	local function edited(var)
		if not var then return false end
		if baseline then return baseline.overrides[var] ~= nil or not model.SameValue(var, set.input[var], baseline.input[var]) end
		return set.autoOverrides and set.autoOverrides[var] ~= nil
	end
	local summary = { }
	for _, entry in ipairs(current or { }) do summary[entry.var] = entry end
	view.custom = config.customModLines
	list.list = sources.Collect(config, edited, summary)
	list.selIndex = nil
	local fight = current and current.pace and sources.Fight(config, current)
	-- Keep the last result while a changed build is being checked again, so
	-- a card does not jump back and forth after every edit.
	local results = view.impact.set == set and view.impact.results or { }
	-- Fold away what makes no difference, once every setting is measured. What you
	-- turned on yourself stays in sight.
	local measured = view.impact.set == set and view.impact.complete
	local function fold(row, result)
		local yours = row.edited or row.configured and not set.autoActivity
		-- A failed measurement has no `off`
		row.folded = measured and not yours and result.off ~= nil and not result.text or nil
		row.changesNothing = result.none
	end
	for _, row in ipairs(list.list) do
		local result = results[row.var]
		if result and (result.off or false) == not (row.configured or row.active) then
			row.anyway, row.kept = result.anyway, result.kept
			if not result.none then
				row.gain, row.also, row.small, row.gains = result.text, result.also, result.small, result.gains
			elseif row.configured and row.active then
				row.active, row.noImpact = false, true
			end
			-- A counted effect that does a little stays in sight
			if not row.active then fold(row, result) end
		end
	end
	-- Any other setting gets a card once it is known to matter for this build.
	view.others = sources.Others(config, edited, current or { }, list.list)
	local random = { }
	for _, row in ipairs(view.others) do
		local result = results[row.var]
		if row.always then table.insert(list.list, row)
		elseif result and (result.off or false) == not row.configured then
			row.gain, row.also, row.small, row.gains = result.text, result.also, result.small, result.gains
			-- A choice that only costs damage is not something you miss.
			local worse = not row.configured and row.choice and (result.change or 0) < 0
			if row.random and not row.configured and not row.edited then
				random[row.random] = random[row.random] or { }
				if row.gain and result.change > 0 then table.insert(random[row.random], row) end
			elseif not worse or row.edited then
				if result.none and row.configured then row.active, row.noImpact = false, true end
				fold(row, result)
				if row.gain or row.edited or row.folded then table.insert(list.list, row) end
			end
		elseif row.edited then
			-- Your own change stays in sight while PoB measures it
			table.insert(list.list, row)
		end
	end
	-- You get only one of these buffs at a time, so they share a card
	for _, row in ipairs(view.others) do if row.random and row.configured then random[row.random] = nil end end
	for family, options in pairs(random) do
		table.sort(options, function(a, b)
			local first, second = results[a.var], results[b.var]
			if first.damage ~= second.damage then return first.damage > second.damage end
			return first.change > second.change
		end)
		local best = options[1]
		if best then
			best.options, best.title = options, "Random " .. (family == "regular" and "" or family:gsub("^%l", string.upper) .. " ") .. "Shrine Buff"
			table.insert(list.list, best)
		end
	end
	local flasks = current and sources.Flasks(config, current)
	view.average = nil
	if flasks then
		local result = results.flasks or { }
		flasks.gain, flasks.small, flasks.average, flasks.gains = result.text, result.small, result.average, result.gains
		view.average = flasks
		table.insert(list.list, flasks)
	end
	sources.Sort(list.list, view.impact.set == set and view.impact.changes)
	for index, row in ipairs(list.list) do
		row.saved = set.autoActivity and not current
		row.tooWeak = current and current.tooWeak[row.var]
		row.estimate = current and baseline and row.edited and estimateFor(row, current, baseline) or nil
		local result = results[row.var]
		if row.active and not row.flasks and not row.always and not row.gain and not row.small then
			row.measuring = not result
			row.unmeasured = result and "PoB can't calculate your build without this, so it can't say how much it adds." or nil
		end
		row.manual = row.configured and not set.autoActivity
		row.life = sources.Life(config, row)
		actions(row, set, edited)
		effectTooltip.Describe(row, set, summary)
		-- The line follows the length of the fight with your current damage
		if row.calculation and row.calculation.rise and fight.bossTime then
			local average, curve = model.Policy.RageFight(row.calculation.rise, fight.bossTime / (fight.phases + 1), fight)
			row.calculation = setmetatable({ average = average, curve = curve }, { __index = row.calculation })
		end
		if selection == row.var then list.selIndex = index end
	end
	if view.set ~= set then list.scrollBar:SetOffset(0) end
	view.revision, view.set, view.state, view.summary = build.outputRevision, set, state, current
end

-- Called by the background refresh once the build has settled. Checks one
-- configured effect per frame, and each effect once per calculated build.
local function checkImpact(view, config)
	local build, impact = config.build, view.impact
	if view.settings or build.viewMode ~= "CONFIG" or main.popups[1] or view.revision ~= build.outputRevision
		or view.set ~= config.configSets[config.activeConfigSetId] then return end
	if impact.set ~= view.set then
		impact.set, impact.results, impact.changes, impact.revision, impact.complete = view.set, { }, { }, nil, nil
	end
	if impact.revision ~= build.outputRevision then
		impact.revision, impact.queue = build.outputRevision, { }
		local function queue(row)
			-- A setting without an earlier result comes first.
			table.insert(impact.queue, impact.results[row.var] == nil and 1 or #impact.queue + 1, row)
		end
		for _, row in ipairs(view.controls.effects.list) do
			local option = model.optionsByName[row.var]
			if row.flasks or not row.other and option and (row.active or row.configured and row.noImpact
				or not row.configured and (option.type == "check" or row.on)) then queue(row) end
		end
		for _, row in ipairs(view.others) do if not row.always then queue(row) end end
	end
	local row = table.remove(impact.queue, 1)
	if not row then return end
	local previous = impact.results[row.var]
	if row.flasks then
		local result = sources.FlaskImpact(config, row, view.summary)
		-- One flask per frame
		if not result then table.insert(impact.queue, 1, row) return end
		impact.results[row.var], row.gain, row.gains, view.revision = result, result.text, result.gains, nil
		if #impact.queue > 0 then return end
	end
	local result = row.flasks and impact.results[row.var] or sources.Impact(config, row, view.summary and view.summary.damageGroup) or { }
	if not row.other and row.configured and (result.none or false) ~= (previous and previous.none or false) then view.revision = nil end
	impact.results[row.var] = result
	row.gain, row.also, row.gains = result.text, result.also, result.gains
	-- Order the cards once, after the last effect, so they do not keep moving.
	if #impact.queue == 0 then
		impact.changes, impact.complete = { }, true
		for var, entry in pairs(impact.results) do impact.changes[var] = entry.change end
		view.revision = nil
	end
end

function M.New(config, ui)
	local view = new("ControlHost"):ControlHost()
	view.impact = { results = { }, changes = { } }
	local controls = view.controls
	function view:Status()
		if self.updated and self.updated == ui.Active(config) and GetTime() < self.confirmUntil and not config.autoSetupError then
			return "^x87DAC2Setup updated. Your edits are preserved."
		end
		return status(config, ui)
	end
	-- Reopen the view the player last chose. Shortcuts into the full form,
	-- such as Ctrl+F, do not change that preference.
	view.settings = main.autoConfigureFullForm == true
	local function chooseView(fullForm)
		main.autoConfigureFullForm = fullForm
		main:SaveSettings()
	end
	local panel = new("Control"):Control()
	panel.shown = function() return ui.Enabled() and not view.settings end
	local anchor = { "TOPLEFT", panel, "TOPLEFT" }
	function view:ShowSettings()
		self:SelectControl(nil)
		self.settings = true
		config.controls.scrollBar:SetOffset(0)
	end
	controls.back = new("ButtonControl"):ButtonControl(nil, { 0, 0, 142, 22 }, "< Back to setup", function()
		config:SelectControl(nil)
		view.settings = false
		chooseView(false)
	end)
	controls.back.shown = function() return ui.Enabled() and view.settings end
	-- Only for players who know what each setting does, so it stays in the full form.
	controls.manual = new("ButtonControl"):ButtonControl(nil, { 0, 0, 142, 22 }, "Use manual setup", function()
		config:SelectControl(nil)
		ui.UseManual(config)
	end)
	controls.manual.shown = function() return ui.Enabled() and view.settings and ui.Active(config) ~= nil end
	controls.manual.tooltipText = "Turn Auto-configure off and set everything yourself.\nMapping and Boss fight keep their own setup."
	controls.markers = new("CheckBoxControl"):CheckBoxControl(nil, { 0, 0, 16 }, "Show check marks", function(state)
		main.showAutoConfigureMarkers = state
		main:SaveSettings()
	end, "Beside each setting. Green check: fits your build. Red x: does not fit. Orange ?: PoB can't be sure.", main.showAutoConfigureMarkers ~= false)
	controls.markers.labelRight = true
	controls.markers.shown = controls.back.shown
	controls.settings = new("ButtonControl"):ButtonControl(anchor, { 0, 0, 130, 24 }, "All settings", function()
		view:ShowSettings()
		chooseView(true)
	end)
	controls.settings.tooltipText = "Open all settings for this config set. Ctrl+F searches them.\nConfiguration reopens on the view you used last."
	controls.custom = new("ButtonControl"):ButtonControl(anchor, { 0, 0, 176, 24 }, function()
		return "Custom modifiers (" .. #(view.custom or { }) .. ")"
	end, function()
		view:ShowSettings()
		config.customSection.collapsed = false
		view.focusCustom = true
	end)
	controls.custom.shown = function() return view.custom ~= nil end
	controls.custom.tooltipFunc = function(tooltip)
		if not tooltip:CheckForUpdate(view.custom, config.width) then return end
		local width = math.min(418, config.width - 26)
		tooltip:AddLine(16, gold .. "Custom modifiers")
		ui.AddWrappedTooltip(tooltip, "Auto-configure keeps these entries. Check them when comparing builds.", 15, width)
		tooltip:AddSeparator(7)
		for i, line in ipairs(view.custom) do
			if i > 3 then tooltip:AddLine(15, muted .. "Click to review all entries.") break end
			ui.AddWrappedTooltip(tooltip, line.text, 15, width)
		end
	end
	local function selectActivity(key)
		local set = ui.Active(config)
		local update = set and set.autoActivity == key
		if ui.Select(config, key, false, update) and update then
			view.updated = set
			view.confirmUntil = GetTime() + 2000
		end
	end
	local function activity(key, label, icon, short, description)
		local button = new("ButtonControl"):ButtonControl(anchor, { 0, 58, 148, 26 }, label, function() selectActivity(key) end)
		button.locked = function()
			local set = ui.Active(config)
			return (set and set.autoActivity) == key
		end
		button.tooltipText = function()
			return button.locked() and "Click to check your build again. Your edits are kept."
				or "PoB fills in the settings for this activity from your build."
		end
		button.assetPath = "Assets/" .. icon .. ".png"
		button.Draw, button.short, button.description = drawChoice, short, description
		return button
	end
	controls.maps = activity("maps", "Mapping", "memoryicon", "Bonuses from kills count", "Many monsters. Bonuses you get from kills count.")
	controls.boss = activity("boss", "Boss fight", "exarchicon", "No bonuses from kills", "One boss, no kills. Bonuses from kills don't count.")
	controls.update = new("ButtonControl"):ButtonControl(anchor, { 0, 70, 134, 22 }, "Update setup", function()
		selectActivity(ui.Active(config).autoActivity)
	end)
	-- A current setup follows the build by itself.
	controls.update.shown = function()
		local set = ui.Active(config)
		if not set or config.autoSetupPending then return false end
		local state = config.autoSetupCache[set]
		return config.autoSetupError ~= nil or not (state and state.summary) or not not state.outdated
	end
	controls.update.tooltipText = "Check your build again and keep your edits."
	controls.details = new("ButtonControl"):ButtonControl(anchor, { 0, 70, 90, 22 }, "Details...", function() ui.OpenDetails(config) end)
	controls.details.tooltipText = "See every setting Auto-configure changed, and how PoB estimates your fights."
	controls.details.shown = function() return ui.Active(config) ~= nil end
	-- The window keeps its rows, so wait until the setup matches the build.
	controls.details.enabled = function() return not config.build.buildFlag and not config.autoSetupPending end
	-- The same boss types as in All settings. The choice stays with this setup.
	local bosses, regular = { }, { }
	for _, option in ipairs(require("Modules.ConfigOptions")) do
		if option.var == "enemyIsBoss" then
			for _, boss in ipairs(option.list) do
				if boss.val ~= "None" then
					table.insert(bosses, { label = boss.label, val = boss.val })
					table.insert(regular, bosses[#bosses])
				end
			end
		end
	end
	-- Only an edit in All settings can choose this for a boss fight
	table.insert(regular, { label = "Regular enemy", val = "None" })
	controls.tier = new("DropDownControl"):DropDownControl(anchor, { 0, 70, 180, 22 }, bosses, function(_, boss)
		local set = ui.Active(config)
		if not set or set.input.enemyIsBoss == boss.val then return end
		local previous = set.input.enemyIsBoss
		set.input.enemyIsBoss = boss.val
		-- Keep the old boss when the scan fails, but not while the player is asked about settings
		if not ui.Select(config, set.autoActivity, false, true) and not config.autoAskSettings then set.input.enemyIsBoss = previous end
	end)
	controls.tier.shown = function()
		local set = ui.Active(config)
		return set ~= nil and set.autoActivity == "boss"
	end
	controls.tier.tooltipText = "PoB calculates your damage and defences against this type of boss."
	local list = new("ConfigEffectListControl"):ConfigEffectListControl(anchor, function(row, action)
		if not config.build.buildFlag and not config.autoSetupPending then M.OpenEffect(config, ui, row, action) end
	end)
	controls.effects, controls.scrollBar = list, list.scrollBar

	-- Only the effect list scrolls. In All settings, reserve a separate strip
	-- for the way back so a scrolled form cannot intercept its clicks.
	function view:Draw(vp, events)
		if self.settings then
			local header = { x = vp.x, y = vp.y, width = vp.width, height = 34 }
			controls.back.x, controls.back.y = vp.x + 8, vp.y + 6
			local right = vp.x + vp.width - (ui.Active(config) and 166 or 8)
			controls.markers.x, controls.markers.y = right - controls.markers.width - controls.markers.labelWidth - 8, vp.y + 9
			self:ProcessControlsInput(events, header)
			if self.settings then
				SetDrawLayer(nil, 10)
				SetDrawColor(0.1, 0.1, 0.1)
				DrawImage(nil, vp.x, vp.y, vp.width, header.height)
				local set = ui.Active(config)
				controls.manual.x, controls.manual.y = vp.x + vp.width - 158, vp.y + 6
				caption(vp.x + 164, vp.y + 8, 16, "All settings" .. muted .. "   "
					.. (not set and "Manual setup" or set.autoActivity == "maps" and "Mapping" or "Boss fight"), controls.markers.x - vp.x - 172)
				controls.back:Draw(header, true)
				controls.markers:Draw(vp)
				if set then controls.manual:Draw(vp) end
				SetDrawLayer(nil, 0)
				return { x = vp.x, y = vp.y + header.height, width = vp.width, height = vp.height - header.height }
			end
		end

		local width = math.min(1240, vp.width - (vp.width < 820 and 24 or 64))
		local short = vp.height < 800
		local x = vp.x + math.floor((vp.width - width) / 2)
		local y = vp.y + (short and 12 or 28)
		panel.x, panel.y, panel.width = x, y, width
		setRows(self, config)
		controls.settings.x = width - controls.settings.width
		local extra = self.custom and width < 482 and 30 or 0
		controls.custom.x, controls.custom.y = extra > 0 and 0 or width - 314, extra > 0 and 56 or 0
		local gap = width < 482 and 6 or 12
		local choiceWidth = math.floor((width - gap) / 2)
		local choiceHeight = short and 60 or 74
		for i, name in ipairs({ "maps", "boss" }) do
			local choice = controls[name]
			choice.x, choice.y = (i - 1) * (choiceWidth + gap), 58 + extra
			choice.width, choice.height = choiceWidth, choiceHeight
		end
		local barY = choiceHeight + (short and 66 or 78) + extra
		controls.details.x, controls.details.y = width - 90, barY
		controls.update.x, controls.update.y = width - 232, barY
		local right = controls.update:IsShown() and 244 or 100
		controls.tier.width = math.min(210, width - right)
		controls.tier.x, controls.tier.y = width - right - controls.tier.width, barY
		if controls.tier:IsShown() and not controls.tier.dropped then
			local boss = ui.Active(config).input.enemyIsBoss
			controls.tier.list = boss == "None" and regular or bosses
			controls.tier:SelByValue(boss, "val")
		end
		local env = config.build.calcsTab.mainEnv
		local skill = env and env.player.mainSkill
		local damage = skill and not skill.skillData.showAverage and sources.Damage(env.player.output) or 0
		if self.summary and self.summary.damageSkill then damage = config.build.calcsTab.mainOutput.FullDPS or 0 end
		-- Your flasks can run out before the boss dies
		local average = damage > 0 and self.average and (self.average.average or 1) < 0.995 and self.average
		list.y = barY + (short and 30 or 42) + (average and (short and 16 or 8) or 0)
		list.shown = #list.list > 0
		list:Layout(width, math.max(48, vp.y + vp.height - y - list.y - 10))
		self:ProcessControlsInput(events, vp)
		if self.settings then return end

		caption(x, y, 24, gold .. "Auto-configure")
		caption(x, y + 32, 16, self:Status(), width)
		local title = skill and skill.activeEffect.grantedEffect.name or "Effects"
		local space = width - right - (controls.tier:IsShown() and controls.tier.width + 12 or 0)
		if self.summary and self.summary.damageSkill then title = "your Full DPS skills" end
		local function amountOf(value) return value >= 1e6 and string.format("%.1f million", value / 1e6) or formatNumSep(string.format("%.0f", value)) end
		if average then
			local seconds = "of this " .. model.Text.Seconds(average.total) .. " fight"
			local text = "About " .. amountOf(damage * average.average) .. " on average, because your flasks cover only part " .. seconds .. "."
			if DrawStringWidth(16, "VAR", text) > width then text = "About " .. amountOf(damage * average.average) .. " on average with flask downtime." end
			caption(x, y + barY + 24, 16, muted .. text, width)
		end
		if damage > 0 and space > 130 then
			local amount = "^7" .. amountOf(damage)
			caption(x, y + barY - 3, 26, amount, space)
			local used = DrawStringWidth(26, "VAR", amount) + 10
			local label = "damage per second with " .. title
			local life = env.player.output.TotalEHP or 0
			local pool = life > 0 and life < math.huge and formatNumSep(string.format("%.0f", life))
			-- The skill name makes way for the second total
			local second = pool and DrawStringWidth(26, "VAR", pool) + DrawStringWidth(16, "VAR", "Effective Hit Pool") + 34 or 0
			local need = DrawStringWidth(16, "VAR", "damage per second") + second
			if DrawStringWidth(16, "VAR", label) + (need <= space - used and second or 0) > space - used then label = "damage per second" end
			local wide = used + DrawStringWidth(16, "VAR", label) + 24
			if space > used + 60 then caption(x + used, y + barY + 5, 16, muted .. label, space - used) end
			-- The cards compare with both totals
			if pool and space > wide + DrawStringWidth(26, "VAR", pool) + 10 + DrawStringWidth(16, "VAR", "Effective Hit Pool") then
				caption(x + wide, y + barY - 3, 26, "^7" .. pool)
				caption(x + wide + DrawStringWidth(26, "VAR", pool) + 10, y + barY + 5, 16, muted .. "Effective Hit Pool")
			end
		elseif space > 130 then
			caption(x, y + barY + 1, 18, title, space)
		end
		if not list.shown then
			caption(x, y + list.y + 14, 16, muted .. "No combat effects found for this build yet.", width)
		end
		self:DrawControls(vp)
	end
	function view:CheckImpact()
		checkImpact(self, config)
	end
	return view
end

local function commitEdit(config, ui, set)
	if ui.Active(config) then ui.CaptureOverrides(config, set) end
	config:AddUndoState()
	config:UpdateControls()
	config:BuildModList()
	config.build.buildFlag = true
end

local function toggleKills(config, ui, set, row)
	config.setupView.controls.effects.reveal = row.var
	if row.killed then
		set.input.conditionKilledRecently = nil
		commitEdit(config, ui, set)
	else
		ui.Select(config, set.autoActivity, { "conditionKilledRecently" }, true)
	end
end

-- Change the native setting and its dependent count together, in one undo
-- step. A calculated effect cannot be turned off by clearing an empty box.
function M.OpenEffect(config, ui, row, action)
	local set = config.configSets[config.activeConfigSetId]
	if action == "kills" and row.killToggle then
		return toggleKills(config, ui, set, row)
	end
	local canEdit = row.canEdit or row.killToggle
	if not canEdit and not row.canRestore and #row.targets == 0 then return end
	local controls, anchor = { }, { "TOPLEFT", nil, "TOPLEFT" }
	local width = math.min(560, (main.screenW or 600) - 32)
	local left, inner = 18, width - 36
	local colours = charts.colours
	local amount, var = canEdit and row.amountVar, row.var
	local minimum = row.minimum or 0
	local checked = not not (row.killToggle and row.killed or row.configured)
	-- An unchecked option can still have an old count in the full form.
	-- PoB stores a distance in tenths of a metre
	local scale = row.scale or 1
	local original = row.configured and set.input[amount] or row.amount
	local function number()
		local value = tonumber(controls.value.buf)
		if value and row.scale then value = round(value * scale) end
		if value and (row.percent or value % 1 == 0) and value >= minimum and (not row.maximum or value <= row.maximum) then return value end
	end
	local function changed()
		if not canEdit then return false end
		if amount then
			local value = number()
			return value ~= nil and (value ~= original or value == 0 and row.configured)
		end
		return not not controls.value.state ~= checked
	end

	-- The reason, the result, your own choice, the calculation and the sources, always in
	-- this order. A part without anything to say is not there.
	local list = { }
	local function line(text, colour, size) charts.Lines(list, text, inner, colour, size) end
	local shown = effectTooltip.Charts(row, inner, amount and {
		amount = function() return controls.value and number() or row.amount or 0 end, stale = changed,
		least = 84 + (row.maximum and 60 or 48) })
	local tiles, notes = charts.Sum(row)
	-- How long monsters live is the whole answer
	if shown.monsters then tiles, notes = { }, { } end
	shown.recently = notes.recently
	-- A chart, the calculation or the source itself says the same below
	local quoted = row.active and row.linkLine == 1 and #row.targets > 0 and effectTooltip.Quote(row, row.sources[1])
	if not quoted and row.first ~= row.measured or #shown + #tiles + #notes == 0 then line(StripEscapes(row.first), "^7", 16) end
	if row.linkLine ~= 2 and row.second and row.second ~= "" and row.second ~= row.measured then line(StripEscapes(row.second), muted) end
	if #list > 0 then table.insert(list, charts.Space(4)) end
	local field = shown.field and #list + shown.field
	for _, item in ipairs(shown) do table.insert(list, item) end
	if amount and original ~= row.amount then
		line("You entered " .. original .. (row.overCap and ", but your build can only have " .. row.maximum .. "." or ". PoB counts " .. row.amount .. "."), amber)
	end
	if row.estimate then line(row.estimate, muted) end
	if canEdit and not amount then
		if #shown > 0 then table.insert(list, charts.Space(2)) end
		table.insert(list, charts.Space(20))
		field = #list
		if row.killToggle then line("This counts for every bonus in this setup that needs a kill.", muted)
		elseif row.list and checked then line("Untick it to go back to PoB's own choice.", muted)
		elseif row.changed then line("Tick it to use what you had before Auto-configure.", muted) end
	end
	local extra = effectTooltip.Notes(row, inner, shown)
	if #tiles + #notes + #extra > 0 then
		table.insert(list, charts.Space(4))
		if #tiles + #notes > 0 then
			table.insert(list, { height = 20, draw = function(x, y, w) charts.Heading(x, y, w, "How PoB counts it") end })
			charts.Tiles(list, tiles, inner)
		end
		if notes[1] then line(table.concat(notes, " "), colours.text) end
		for _, item in ipairs(extra) do table.insert(list, item) end
	end
	local top = 24
	local height = charts.Height(list)
	controls.body = new("Control"):Control(anchor, { left, top, inner, height })
	function controls.body:Draw()
		local x, y = self:GetPos()
		charts.Draw(list, x, y, inner)
	end
	local fieldY = top
	for index = 1, (field or 1) - 1 do fieldY = fieldY + charts.Height({ list[index] }) end

	local function apply()
		if config.configSets[config.activeConfigSetId] ~= set then return end
		if row.killToggle then
			main:ClosePopup()
			return toggleKills(config, ui, set, row)
		elseif amount then
			local value = number()
			if not value then return end
			if amount ~= var then set.input[var] = value > 0 or nil end
			set.input[amount] = value > 0 and value or nil
		else
			-- A list has no on or off, so use the choice the card describes
			set.input[var] = controls.value.state and (row.on or true) or nil
		end
		-- Count what the card promised, such as your own Shock effect
		for child, value in pairs(set.input[var] and not row.configured and row.with or { }) do
			if set.input[child] == nil then set.input[child] = value end
		end
		commitEdit(config, ui, set)
		main:ClosePopup()
	end
	if amount then
		local suffix = row.scale and "metres" or (row.percent and "% " or "") .. (row.maximum and "of " .. row.maximum / scale or "")
		local x = left + inner - 84 - (row.maximum and 60 or 48) + 12
		controls.value = new("EditControl"):EditControl(anchor, { x, fieldY - 3, 76, 20 }, tostring(original and original / scale), nil, (row.percent or row.scale) and "^%d%." or "%D", 10)
		controls.value.enterFunc = function() controls.apply:Click() end
		controls.value.tooltipText = row.maximum and "From " .. minimum / scale .. " to " .. row.maximum / scale .. "." or "At least " .. minimum / scale .. "."
		local onKey = controls.value.OnKeyDown
		function controls.value:OnKeyDown(key, doubleClick)
			if key == "ESCAPE" then main:ClosePopup(); return end
			return onKey(self, key, doubleClick)
		end
		-- The field has the focus, but the wheel is for the sources unless you point at the field
		local onKeyUp = controls.value.OnKeyUp
		function controls.value:OnKeyUp(key)
			if key:match("^WHEEL") and not self:IsMouseOver() then
				if controls.scrollBar then controls.scrollBar:Scroll(key == "WHEELUP" and -1 or 1) end
				return self
			end
			return onKeyUp(self, key)
		end
		controls.value:SelectAll()
		controls.hint = new("LabelControl"):LabelControl(anchor, { x + 82, fieldY, 0, 14 }, function()
			return (number() and "^7" or colorCodes.WARNING) .. suffix
		end)
	elseif canEdit then
		controls.value = new("CheckBoxControl"):CheckBoxControl(anchor, { left, fieldY - 1, 20 }, row.killToggle and "You've Killed Recently" or row.options and "Count " .. row.name
			or row.changed and "Use " .. row.changed.before or row.list and "Use " .. row.value or "Count this in my fights", nil, nil, checked)
		controls.value.labelRight = true
	end
	local y = top + height + 8
	if #row.targets > 0 then
		y = y + preview.Add(controls, anchor, row, config.build, left, y, inner, (main.screenH or 720) - y - 80, function(source)
			main:ClosePopup()
			openSource(config, source)
		end) + 6
	end
	if canEdit then
		controls.apply = new("ButtonControl"):ButtonControl(anchor, { width - 208, y, 88, 22 }, "Apply", apply)
		controls.apply.shown, controls.apply.enabled = changed, changed
	end
	if row.canRestore then
		controls.restore = new("ButtonControl"):ButtonControl(anchor, { left, y, 140, 22 }, "Use automatic", function()
			main:ClosePopup()
			local reset = { var, row.amountVar }
			for child in pairs(row.with or { }) do table.insert(reset, child) end
			ui.Select(config, set.autoActivity, reset, true)
		end)
		controls.restore.tooltipText = "Forget your own choice for this effect and let PoB decide again. Your other changes stay."
	end
	controls.close = new("ButtonControl"):ButtonControl(anchor, { width - 106, y, 88, 22 }, function() return changed() and "Cancel" or "Close" end, function() main:ClosePopup() end)
	main:OpenPopup(width, y + 36, row.title .. "   " .. row.value, controls, canEdit and "apply" or "close",
		amount and "value", "close", controls.scrollBar and function() end)
end

return M
