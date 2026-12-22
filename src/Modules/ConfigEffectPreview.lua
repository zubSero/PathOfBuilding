-- Path of Building
--
-- Inspect the provider in the effect editor. Only the explicit destination
-- button may change the active tab or select anything in the build.
local effectTooltip = require("Modules.ConfigEffectTooltip")
local M = { }
local gold = "^xE9C686"
local highlight = "^x8DE4CC"
local muted = "^xB3B3B3"
local destinations = { Items = "Open Items", Tree = "Show on Tree", Skills = "Open Skills",
	["Custom modifiers"] = "Open group", Configuration = "Inspect effect" }

local function plain(s)
	return (StripEscapes(s):gsub("%s+", " "))
end

local function fit(text, size, width, font)
	font = main.showFlavourText and font or "VAR"
	if DrawStringWidth(size, font, text) <= width then return text end
	local last = DrawStringCursorIndex(size, font, text, width - DrawStringWidth(size, font, "..."), 0)
	return text:sub(1, last - 1) .. "..."
end

local function summary(tooltip, source, width, item, node, build)
	tooltip:Clear()
	tooltip.center, tooltip.maxWidth = true, width
	tooltip.color = source.colour or gold
	if node then
		build.treeTab.viewer:AddNodeName(tooltip, node, build)
		tooltip:SetRecipe(nil)
		tooltip.center = true
	elseif item and item.title and item.baseName then
		tooltip.tooltipHeader = source.viscera and "VISCERA" or item.rarity
		tooltip:AddLine(20, tooltip.color .. fit(plain(item.title), 20, width - 58, "FONTIN SC"), "FONTIN SC")
		tooltip:AddLine(20, tooltip.color .. fit(plain(item.baseName), 20, width - 58, "FONTIN SC"), "FONTIN SC")
	else
		if source.group then tooltip.tooltipHeader = "GEM" end
		local colour = source.group and "^x9EEAE0" or tooltip.color
		tooltip:AddLine(20, colour .. fit(plain(source.name), 20, width - 58, "FONTIN SC"), "FONTIN SC")
	end
	local detail = source.detail or source.trigger
	if detail then
		tooltip:AddSeparator(12)
		tooltip:AddLine(16, highlight .. plain(detail))
	end
end

local function skillPreview(tooltip, source, width)
	summary(tooltip, source, width)
	local others = { }
	for _, gem in ipairs(source.group.gemList or { }) do
		local name = gem.nameSpec
		if name and name ~= source.name and name ~= "" then
			table.insert(others, plain(name) .. (gem.enabled == false and " (disabled)" or ""))
		end
	end
	if #others > 0 then
		tooltip:AddSeparator(8)
		tooltip:AddLine(15, muted .. "Other gems in this group")
		tooltip:AddLine(16, "^7" .. table.concat(others, "  /  "))
	end
end

local function measure(tooltip)
	local w, h = tooltip:GetSize()
	-- Tooltip:Draw reserves space for the two ends of the native header.
	if tooltip.tooltipHeader and tooltip.lines[1] then
		local title = tooltip.lines[1]
		w = math.max(w, DrawStringWidth(title.size, title.font, title.text) + 50)
	end
	return w, h
end

local function makePreview(build, source, width, maxHeight)
	local tooltip = new("Tooltip"):Tooltip()
	local item = build.itemsTab.items[source.itemId]
	local node = build.spec.nodes[source.nodeId]
	if item then
		build.itemsTab:AddItemTooltip(tooltip, item, nil, false, width, true)
	elseif node then
		build.treeTab.viewer:AddNodeTooltip(tooltip, node, build, true)
		tooltip:SetRecipe(nil)
	elseif source.group then
		skillPreview(tooltip, source, width)
	else
		summary(tooltip, source, width)
	end
	-- Match the modifier itself, including all of its wrapped lines.
	if source.detail and (item or node) then
		for _, line in ipairs(tooltip.lines) do
			local mod = line.modLine and line.modLine.line
			if line.text and (mod == source.detail or plain(line.text) == plain(source.detail)) then
				line.text = highlight .. StripEscapes(line.text)
			end
		end
	end
	local w, h = measure(tooltip)
	-- Leave the editor and its buttons reachable on short screens and
	-- for unusually large items or passives.
	if w > width or h > maxHeight then
		summary(tooltip, source, width, item, node, build)
		w, h = measure(tooltip)
	end
	return tooltip, w, h
end

local function sourceLabel(source, limit)
	local name = plain(source.name)
	if limit then return name .. "  (maximum only)" end
	local location = source.location and plain(source.location)
	return name .. (location and location ~= "" and ("  (" .. location .. ")") or "")
end

function M.Add(controls, anchor, row, build, width, y, editorHeight, visit)
	local sources = row.targets
	if #sources == 0 then return editorHeight end
	local preview = new("Control"):Control(anchor, { 18, y, width - 36, 0 })
	-- The editor is already laid out. Let it follow the bottom of the card
	-- so only the controls this effect needs take space away from the item.
	for _, control in pairs(controls) do
		control:SetAnchor("TOPLEFT", preview, "BOTTOMLEFT", control.x - preview.x, control.y - y)
	end
	controls.preview = preview
	local header, gap, margin = 34, 20, 14
	local multiple = #sources > 1
	local initialY
	local function selectSource(index)
		local source = sources[index]
		preview.source = source
		local availableHeight = (main.screenH or 720) - editorHeight - header - gap - 2 * margin
		preview.tip, preview.tipWidth, preview.tipHeight = makePreview(build, source, preview.width, availableHeight)
		preview.height = header + preview.tipHeight + gap
		local popup = preview.anchor.other
		if popup then
			-- Resize in place so changing the source preserves an unfinished edit.
			popup.height = editorHeight + preview.height
			-- Keep the source buttons under the pointer when the new card fits.
			initialY = initialY or popup.y
			popup.y = function() return math.max(margin, math.min(initialY(), main.screenH - popup.height - margin)) end
		end
	end
	selectSource(1)
	local available = width - 202
	local function shortName(index)
		local source = sources[index]
		return plain(source.name) .. (source == row.limit and " (max)" or "")
	end
	if #sources == 2 and shortName(1) ~= shortName(2)
		and DrawStringWidth(18, "VAR", shortName(1) .. shortName(2)) + 44 <= available then
		local firstWidth = math.floor((available + DrawStringWidth(18, "VAR", shortName(1)) - DrawStringWidth(18, "VAR", shortName(2))) / 2)
		for index, source in ipairs(sources) do
			local left = index == 1 and 54 or 60 + firstWidth
			local size = index == 1 and firstWidth or available - firstWidth - 6
			local button = new("ButtonControl"):ButtonControl(anchor, { left, y, size, 22 }, function()
				return (preview.source == source and gold or "^7") .. shortName(index)
			end, function() selectSource(index) end)
			button.locked = function() return preview.source == source end
			button.tooltipText = sourceLabel(source, source == row.limit)
			controls["source" .. index] = button
		end
	elseif multiple then
		local labels = { }
		for i, source in ipairs(sources) do labels[i] = sourceLabel(source, source == row.limit) end
		controls.sources = new("DropDownControl"):DropDownControl(anchor, { 54, y, available, 24 }, labels, selectSource)
		controls.sources.enableDroppedWidth = true
	end
	controls.visit = new("ButtonControl"):ButtonControl(anchor, { width - 140, y, 122, 24 }, function()
		return destinations[preview.source.target]
	end, function()
		visit(preview.source)
	end)
	controls.visit.shown = function() return destinations[preview.source.target] ~= nil end
	function preview:Draw(viewPort)
		local x, top = self:GetPos()
		local source = self.source
		local hasIcon = effectTooltip.DrawIcon(source, x, top - 3, 30)
		if not multiple then
			local location = source.location and plain(source.location) or source.target or "Source"
			local offset = hasIcon and 38 or 0
			SetDrawColor(1, 1, 1)
			DrawString(x + offset, top + 3, "LEFT", 17, "VAR", gold .. fit(location, 17, self.width - offset - 130))
		end
		self.tip:Draw(x + math.floor((self.width - self.tipWidth) / 2), top + header, nil, nil, viewPort)
	end
	return editorHeight + preview.height
end

return M
