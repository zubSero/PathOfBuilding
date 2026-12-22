-- Path of Building
--
-- Configuration opens on the effects of the current build. The complete
-- form keeps its own focus, input handling, search text and scroll position.
local sources = require("Modules.ConfigAutoSources")
local model = require("Modules.ConfigAutoModel")
local M = { }
local gold = "^xE9C686"
local muted = "^xB3B3B3"

local function sourceText(row)
	local first = row.sources[1]
	if first then
		return first.name .. (#row.sources > 1 and (" +" .. (#row.sources - 1)) or "")
	end
	return row.configured and "No source identified" or "Build"
end

local function explanation(row)
	local lines = { }
	for _, source in ipairs(row.sources) do
		table.insert(lines, source.name .. (source.trigger and ("  -  " .. source.trigger) or ""))
	end
	if row.limitSource then table.insert(lines, "Maximum raised by " .. row.limitSource .. ".") end
	if row.minimum then table.insert(lines, "This build has a minimum of " .. row.minimum .. ".") end
	if row.gains and not row.active and not row.edited then
		table.insert(lines, string.format("PoB expects %.1f charge gains in %gs.", row.gains.expected, row.gains.seconds))
	end
	if row.exposure then table.insert(lines, row.value .. " to the enemy's " .. row.name:gsub(" Exposure$", " Resistance.")) end
	if row.edited and row.active and not row.configured then
		table.insert(lines, "PoB still includes the effect with this setting off.")
	elseif row.edited then
		table.insert(lines, "Update setup keeps your edit.")
	elseif row.saved and not row.active then
		table.insert(lines, "This saved setup leaves it out. Update to check your build.")
	elseif row.var == "buffFortification" and not row.active then
		table.insert(lines, "Enter the number of stacks you can maintain.")
	elseif row.noKills then
		table.insert(lines, "Boss fights assume no kills.")
	elseif row.percent and row.estimated then
		table.insert(lines, row.value .. " is the estimated strength of " .. row.name .. " on this enemy.")
	elseif row.active and not row.configured then
		local source = row.sources[1]
		if source and source.condition == "KilledRecently" then
			table.insert(lines, "Killed Recently activates this in PoB.")
		else
			table.insert(lines, "PoB includes this without a manual setting.")
		end
	elseif row.configured and not row.active then
		table.insert(lines, "The setting is on, but the calculation does not include it.")
	elseif not row.active then
		table.insert(lines, "Only include it if you can keep it up.")
	end
	if #lines == 0 then table.insert(lines, "This effect is set in Configuration.") end
	return table.concat(lines, "\n")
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
	if view.revision == build.outputRevision and view.set == set and view.state == state and view.summary == (state and state.summary) then return end
	local selection = list.list[list.selIndex] and list.list[list.selIndex].var
	local baseline = state and state.baseline
	local function edited(var)
		if not var then return false end
		if baseline then return baseline.overrides[var] ~= nil or set.input[var] ~= baseline.input[var] end
		return set.autoOverrides and set.autoOverrides[var] ~= nil
	end
	local summary = { }
	for _, entry in ipairs(state and not state.outdated and state.summary or { }) do summary[entry.var] = entry end
	list.list = sources.Collect(config, edited)
	list.selIndex = nil
	for index, row in ipairs(list.list) do
		local info = summary[row.var] or summary[row.amountVar]
		row.estimated = info and info.status == "Estimated" and row.configured
		row.gains = info and info.gains
		row.saved = state and state.loaded and not state.summary
		row.manual = row.configured and not set.autoActivity
		row.source = sourceText(row)
		local first = row.sources[1]
		row.noKills = not row.active and set.autoActivity == "boss" and #row.sources == 1 and first.condition == "KilledRecently"
		row.trigger = row.noKills and "Needs a kill" or first and first.trigger or row.active and not row.configured and "Calculated by PoB"
			or row.configured and "Set in Configuration" or "Conditional"
		if selection == row.var then list.selIndex = index end
	end
	if view.set ~= set then list.scrollBar:SetOffset(0) end
	view.revision, view.set, view.state, view.summary = build.outputRevision, set, state, state and state.summary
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
	local list = new("ConfigEffectListControl"):ConfigEffectListControl(anchor, function(row)
		if not config.build.buildFlag and not config.autoSetupPending then M.OpenEffect(config, ui, row) end
	end)
	controls.effects, controls.scrollBar = list, list.scrollBar
	list.tooltipFunc = function(tooltip, row)
		tooltip:Clear()
		tooltip:AddLine(16, gold .. row.name .. "   " .. row.value)
		ui.AddWrappedTooltip(tooltip, explanation(row), 14, 380)
	end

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
		controls.settings.x = width - controls.settings.width
		local choiceWidth = math.floor((width - 12) / 2)
		local choiceHeight = short and 60 or 74
		controls.maps.width, controls.boss.width = choiceWidth, choiceWidth
		controls.maps.height, controls.boss.height = choiceHeight, choiceHeight
		controls.boss.x = choiceWidth + 12
		local barY = choiceHeight + (short and 66 or 78)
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
		setRows(self, config)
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

-- Change the native setting and its dependent count together, in one undo
-- step. A calculated effect cannot be turned off by clearing an empty box.
function M.OpenEffect(config, ui, row)
	local set = config.configSets[config.activeConfigSetId]
	local controls, anchor = { }, { "TOPLEFT", nil, "TOPLEFT" }
	local width = math.min(464, (main.screenW or 504) - 40)
	local y = 26
	local function label(text, colour)
		for _, line in ipairs(ui.WrapParagraphs(text, 16, width - 36)) do
			table.insert(controls, new("LabelControl"):LabelControl(anchor, { 18, y, 0, 16 }, (colour or "^7") .. line))
			y = y + 20
		end
	end
	label(explanation(row))
	local amount, var = row.amountVar, row.var
	local minimum = row.minimum or 0
	local option = model.optionsByName[var]
	local canEdit = option and (amount or option.type == "check" and (row.configured or not row.active))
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
		if ui.Active(config) then ui.CaptureOverrides(config, set) end
		config:AddUndoState()
		config:UpdateControls()
		config:BuildModList()
		config.build.buildFlag = true
		main:ClosePopup()
	end
	y = y + 12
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
	if row.edited and ui.Active(config) then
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
