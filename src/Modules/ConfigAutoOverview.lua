-- Path of Building
--
-- Configuration opens on the effects of the current build. The complete
-- form keeps its own focus, input handling, search text and scroll position.
local sources = require("Modules.ConfigAutoSources")
local effectTooltip = require("Modules.ConfigEffectTooltip")
local model = require("Modules.ConfigAutoModel")
local M = { }
local gold = "^xE9C686"
local muted = "^xB3B3B3"

local function sourceText(row)
	local first = row.sources[1]
	if first then
		return StripEscapes(first.name):gsub("%s+", " ") .. (#row.sources > 1 and (" +" .. (#row.sources - 1)) or "")
	end
	if row.previous and not row.active then return "Manual setting" end
	return row.configured and "Configuration" or "Build"
end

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
		if source.target then table.insert(row.targets, source) end
	end
	if #row.sources == 1 and first.target then row.link = first end
	if row.limit and row.limit.target then table.insert(row.targets, row.limit) end
	-- Only expose the shared assumption for a single direct on-kill
	-- grant. An estimate, a stack count or a separate edit has its own control.
	local spec = model.Conditions[row.var]
	row.killToggle = set.autoActivity == "maps" and not row.configured and not row.edited and not row.amountVar
		and spec and spec.actor == "player" and row.link and first.stat == spec.flag and first.condition == "KilledRecently"
		and (row.active and set.input.conditionKilledRecently
			or not row.active and not set.input.conditionKilledRecently and edited("conditionKilledRecently"))
	row.canEdit = not row.killToggle and option and (row.amountVar ~= nil or option.type == "check" and (row.configured or not row.active))
	row.canRestore = row.edited and set.autoActivity
	if not row.canEdit and not row.canRestore and #row.targets == 1 then row.direct = row.targets[1] end
end

local function status(config, ui)
	local narrow = config.width > 0 and config.width < 465
	if config.autoSetupError then return colorCodes.WARNING .. "Setup failed. Try again." end
	local set = ui.Active(config)
	if config.autoSetupPending then return "Updating..." end
	local state = set and config.autoSetupCache[set]
	if state and state.outdated then return colorCodes.WARNING .. "Setup is out of date. Update to refresh it." end
	if set and not (state and state.summary) then return gold .. (narrow and "Saved setup. Click to update." or "Saved setup. Choose an activity to update it.") end
	local env = config.build.calcsTab.mainEnv
	local skill = env and env.player.mainSkill
	if skill and not model.SkillEnabled(skill) then
		return colorCodes.WARNING .. "Main skill disabled. Check Skills and Items."
	elseif skill and skill.activeEffect.grantedEffect.id == "Melee" then
		return config.build.skillsTab.socketGroupList[1] and "Using Default Attack. Check your main skill." or "Add your main skill in Skills to get started."
	end
	if not set then return narrow and "Choose an activity. Manual stays saved." or "Choose an activity. Your manual setup stays saved." end
	local target = ({ None = "Regular enemy", Pinnacle = "Pinnacle boss", Uber = "Uber Pinnacle boss" })[set.input.enemyIsBoss]
	return (target and (target .. ". ") or "") .. (narrow and "Auto-update is on." or "Updates with your gear and skills.")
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
local function drawChoice(self)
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
	local left = x + 14
	if width >= 216 then
		if not self.image then self:SetImage(self.assetPath) end
		local size = math.min(height - 16, 48)
		SetDrawColor(1, 1, 1)
		DrawImage(self.image, left - 2, y + (height - size) / 2, size, size)
		left = left + size + 10
	end
	local top = y + math.floor(height / 2)
	caption(left, top - 24, 21, (selected and gold or "^7") .. self.label, width - (left - x) - 8)
	caption(left, top + 5, 15, muted .. (wide and self.description or self.short), width - (left - x) - 8)
	if selected then
		SetDrawColor(gold)
		DrawImage(nil, x + 1, y + height - 3, width - 2, 2)
		if width > 264 then main:DrawCheckMark(x + width - 28, top, 18) else main:DrawCheckMark(x + width - 16, top - 12, 11) end
	end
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
		if baseline then return baseline.overrides[var] ~= nil or set.input[var] ~= baseline.input[var] end
		return set.autoOverrides and set.autoOverrides[var] ~= nil
	end
	local summary = { }
	for _, entry in ipairs(current or { }) do summary[entry.var] = entry end
	view.custom = config.customModLines
	list.list = sources.Collect(config, edited)
	list.selIndex = nil
	for index, row in ipairs(list.list) do
		row.saved = set.autoActivity and not current
		row.manual = row.configured and not set.autoActivity
		row.source = sourceText(row)
		local first = row.sources[1]
		row.trigger = first and first.trigger or row.active and not row.configured and "Calculated by PoB"
			or row.configured and "Set in Configuration" or "Conditional"
		actions(row, set, edited)
		effectTooltip.Describe(row, set, summary)
		if selection == row.var then list.selIndex = index end
	end
	if view.set ~= set then list.scrollBar:SetOffset(0) end
	view.revision, view.set, view.state, view.summary = build.outputRevision, set, state, current
end

function M.New(config, ui)
	local view = new("ControlHost"):ControlHost()
	local controls = view.controls
	function view:Status()
		if self.updated and self.updated == ui.Active(config) and GetTime() < self.confirmUntil and not config.autoSetupError then
			return "^x87DAC2Setup updated. Your edits are preserved."
		end
		return status(config, ui)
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
	end)
	controls.back.shown = function() return ui.Enabled() and view.settings end
	controls.settings = new("ButtonControl"):ButtonControl(anchor, { 0, 0, 130, 24 }, "All settings", function()
		view:ShowSettings()
	end)
	controls.settings.tooltipText = "Open all settings for this config set. Ctrl+F searches them."
	controls.custom = new("ButtonControl"):ButtonControl(anchor, { 0, 0, 176, 24 }, function()
		return gold .. "Custom modifiers (" .. #(view.custom or { }) .. ")"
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
		local button = new("ButtonControl"):ButtonControl(anchor, { 0, 58, 148, 26 }, label, function()
			selectActivity(key)
		end)
		button.locked = function()
			local set = ui.Active(config)
			return set and set.autoActivity == key
		end
		button.assetPath = "Assets/" .. icon .. ".png"
		button.Draw, button.short, button.description = drawChoice, short, description
		return button
	end
	controls.maps = activity("maps", "Mapping", "memoryicon", "Regular kills", "Regular enemies and kills")
	controls.boss = activity("boss", "Boss fight", "exarchicon", "No kills", "One boss, no kills")
	controls.manual = new("ButtonControl"):ButtonControl(anchor, { 0, 0, 112, 22 }, "Use manual", function() ui.UseManual(config) end)
	controls.manual.shown = function() return ui.Active(config) ~= nil end
	controls.manual.tooltipText = "Your original settings. Switching back keeps both activity setups."
	controls.update = new("ButtonControl"):ButtonControl(anchor, { 0, 70, 134, 22 }, "Update setup", function()
		selectActivity(ui.Active(config).autoActivity)
	end)
	controls.update.shown = function() return ui.Active(config) ~= nil end
	controls.update.tooltipText = "Check your build again and keep your edits."
	controls.details = new("ButtonControl"):ButtonControl(anchor, { 0, 70, 90, 22 }, "Details...", function() ui.OpenDetails(config) end)
	controls.details.tooltipText = "See all setup changes and advanced options."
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
			self:ProcessControlsInput(events, header)
			if self.settings then
				SetDrawLayer(nil, 10)
				SetDrawColor(0.1, 0.1, 0.1)
				DrawImage(nil, vp.x, vp.y, vp.width, header.height)
				caption(vp.x + 164, vp.y + 8, 16, "All settings", vp.width - 172)
				controls.back:Draw(header, true)
				SetDrawLayer(nil, 0)
				return { x = vp.x, y = vp.y + header.height, width = vp.width, height = vp.height - header.height }
			end
		end

		local width = math.min(1020, vp.width - (vp.width < 820 and 24 or 64))
		local short = vp.height < 800
		local x = vp.x + math.floor((vp.width - width) / 2)
		local y = vp.y + (short and 12 or 28)
		panel.x, panel.y, panel.width = x, y, width
		setRows(self, config)
		controls.settings.x = width - controls.settings.width
		local extra = self.custom and width < 482 and 30 or 0
		controls.custom.x, controls.custom.y = extra > 0 and 0 or width - 314, extra > 0 and 56 or 0
		controls.maps.y, controls.boss.y = 58 + extra, 58 + extra
		local choiceWidth = math.floor((width - 12) / 2)
		local choiceHeight = short and 60 or 74
		controls.maps.width, controls.boss.width = choiceWidth, choiceWidth
		controls.maps.height, controls.boss.height = choiceHeight, choiceHeight
		controls.boss.x = choiceWidth + 12
		local barY = choiceHeight + (short and 66 or 78) + extra
		controls.details.x, controls.details.y = width - 90, barY
		controls.update.x, controls.update.y = width - 232, barY
		controls.manual.x, controls.manual.y = width - 352, barY
		if width < 356 then
			controls.manual.x, controls.manual.width = 0, 80
			controls.update.x, controls.update.width, controls.details.x = 86, width - 182, width - 90
		else
			controls.manual.width, controls.update.width = 112, 134
		end
		controls.manual.label = width < 356 and "Manual" or "Use manual"
		list.y = barY + (short and 30 or 42)
		list.shown = #list.list > 0
		list:Layout(width, math.max(48, vp.y + vp.height - y - list.y - 10))
		self:ProcessControlsInput(events, vp)
		if self.settings then return end

		caption(x, y, 24, gold .. "Auto-configure")
		caption(x, y + 32, 16, self:Status(), width)
		local env = config.build.calcsTab.mainEnv
		local skill = env and env.player.mainSkill
		local title = skill and skill.activeEffect.grantedEffect.name or "Effects"
		local space = ui.Active(config) and width - 364 or width - 100
		if space > 130 then caption(x, y + barY + 1, 18, title, space) end
		if not list.shown then
			caption(x, y + list.y + 14, 16, muted .. "No combat effects found for this build yet.", width)
		end
		self:DrawControls(vp)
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

local function sourceButtons(config, row, controls, anchor, width, y)
	local function visit(source)
		main:ClosePopup()
		openSource(config, source)
	end
	local function title(source)
		local name = StripEscapes(source.name):gsub("%s+", " ")
		local slot = source == row.limit and "maximum only" or source.location
		return name .. (slot and slot ~= "" and ("  (" .. slot .. ")") or "")
	end
	-- Keep unusually large sets of sources reachable on short screens.
	if #row.targets > 3 then
		local names = { }
		for i, source in ipairs(row.targets) do names[i] = title(source) end
		controls.sources = new("DropDownControl"):DropDownControl(anchor, { 18, y, width - 122, 22 }, names)
		controls.sources.enableDroppedWidth = true
		controls.show = new("ButtonControl"):ButtonControl(anchor, { width - 96, y, 78, 22 }, "Show", function()
			visit(row.targets[controls.sources.selIndex])
		end)
		return y + 34
	end
	for i, source in ipairs(row.targets) do
		local name = title(source)
		local prefix = source.custom and "Open " or source.target .. "   >   "
		local label = prefix .. name
		if DrawStringWidth(16, "VAR", label) > width - 52 then
			label = label:sub(1, DrawStringCursorIndex(16, "VAR", label, width - 72, 0) - 1) .. "..."
		end
		local button = new("ButtonControl"):ButtonControl(anchor, { 18, y, width - 36, 22 }, label, function() visit(source) end)
		button.tooltipText = source.detail or name
		controls["source" .. i] = button
		y = y + 28
	end
	return y + (#row.targets > 0 and 6 or 0)
end

-- Change the native setting and its dependent count together, in one undo
-- step. A calculated effect cannot be turned off by clearing an empty box.
function M.OpenEffect(config, ui, row, action)
	local set = config.configSets[config.activeConfigSetId]
	if action == "kills" and row.killToggle then
		config.setupView.controls.effects.reveal = row.var
		if row.killed then
			set.input.conditionKilledRecently = nil
			commitEdit(config, ui, set)
		else
			ui.Select(config, set.autoActivity, { "conditionKilledRecently" }, true)
		end
		return
	end
	local target = action == "source" and row.link or row.direct
	if target then return openSource(config, target) end
	local canEdit = row.canEdit
	if not canEdit and not row.canRestore and #row.targets == 0 then return end
	local controls, anchor = { }, { "TOPLEFT", nil, "TOPLEFT" }
	local width = math.min(464, (main.screenW or 504) - 40)
	local y = 26
	local function label(text, colour)
		for _, line in ipairs(ui.WrapParagraphs(text, 16, width - 36)) do
			table.insert(controls, new("LabelControl"):LabelControl(anchor, { 18, y, 0, 16 }, (colour or "^7") .. line))
			y = y + 20
		end
	end
	y = sourceButtons(config, row, controls, anchor, width, y)
	local amount, var = row.amountVar, row.var
	local minimum = row.minimum or 0
	-- An unchecked option can still have an old count in the full form.
	local original = row.configured and set.input[amount] or row.amount
	local function number()
		local value = tonumber(controls.value.buf)
		if value and value % 1 == 0 and value >= minimum and (not row.maximum or value <= row.maximum) then return value end
	end
	local function apply()
		if config.configSets[config.activeConfigSetId] ~= set then return end
		if amount then
			local value = number()
			if not value then return end
			if amount ~= var then set.input[var] = value > 0 or nil end
			set.input[amount] = value > 0 and value or nil
		else
			set.input[var] = controls.value.state or nil
		end
		commitEdit(config, ui, set)
		main:ClosePopup()
	end
	if canEdit and amount then
		if original ~= row.amount then label("Configured as " .. original .. ". PoB uses " .. row.value .. ".", gold) end
		local range = row.maximum and (minimum .. " to " .. row.maximum) or (minimum .. " or more")
		local suffix = row.percent and "% effect" or row.name
		controls.value = new("EditControl"):EditControl(anchor, { 18, y, 76, 22 }, tostring(original), nil, "%D", 10)
		controls.value.enterFunc = function() controls.apply:Click() end
		local onKey = controls.value.OnKeyDown
		function controls.value:OnKeyDown(key, doubleClick)
			if key == "ESCAPE" then main:ClosePopup(); return end
			return onKey(self, key, doubleClick)
		end
		controls.value:SelectAll()
		controls.hint = new("LabelControl"):LabelControl(anchor, { 106, y + 3, 0, 16 }, function()
			return (number() and "^7" or colorCodes.WARNING) .. suffix .. "  (" .. range .. ")"
		end)
		y = y + 38
	elseif canEdit then
		controls.value = new("CheckBoxControl"):CheckBoxControl(anchor, { 18, y, 20 }, "Assume this effect is active", nil, nil, row.configured)
		controls.value.labelRight = true
		y = y + 38
	end
	if canEdit then
		controls.apply = new("ButtonControl"):ButtonControl(anchor, { width - 208, y, 88, 22 }, "Apply", apply)
		controls.apply.enabled = function()
			if amount then
				local value = number()
				return value ~= nil and (value ~= original or value == 0 and row.configured)
			end
			return not not controls.value.state ~= row.configured
		end
	end
	if row.canRestore then
		controls.restore = new("ButtonControl"):ButtonControl(anchor, { 18, y, 140, 22 }, "Use automatic", function()
			main:ClosePopup()
			ui.Select(config, set.autoActivity, { var, amount }, true)
		end)
		controls.restore.tooltipText = "Update this setup and remove only this effect's edit."
	end
	controls.close = new("ButtonControl"):ButtonControl(anchor, { width - 106, y, 88, 22 }, canEdit and "Cancel" or "Close", function() main:ClosePopup() end)
	main:OpenPopup(width, y + 40, row.name .. "   " .. row.value, controls, canEdit and "apply" or "close",
		canEdit and amount and "value", "close")
end

return M
