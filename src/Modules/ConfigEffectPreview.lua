-- Path of Building
--
-- The sources of an effect below each other in its popup. Hovering a source shows the
-- whole item, passive or skill. Only its button changes the active tab.
local effectTooltip = require("Modules.ConfigEffectTooltip")
local charts = require("Modules.ConfigEffectChart")
local M = { }
local colours, text = charts.colours, charts.Text
local highlight = "^x8DE4CC"
local destinations = { Items = "Open Items", Tree = "Show on Tree", Skills = "Open Skills",
	["Custom modifiers"] = "Show modifier", Configuration = "Show this effect" }

local function plain(s)
	return (StripEscapes(s):gsub("%s+", " "))
end

local function skillPreview(tooltip, source)
	tooltip.center, tooltip.maxWidth, tooltip.color, tooltip.tooltipHeader = true, 420, source.colour or colours.source, "GEM"
	tooltip:AddLine(20, "^x9EEAE0" .. plain(source.name), "FONTIN SC")
	local others = { }
	for _, gem in ipairs(source.group.gemList or { }) do
		local name = gem.nameSpec
		if name and name ~= source.name and name ~= "" then
			table.insert(others, plain(name) .. (gem.enabled == false and " (disabled)" or ""))
		end
	end
	if #others > 0 then
		tooltip:AddSeparator(8)
		tooltip:AddLine(15, colours.label .. "Linked with")
		tooltip:AddLine(16, "^7" .. table.concat(others, "  /  "))
	end
end

-- The native tooltip of the source, with the modifier that matters highlighted.
local function fill(tooltip, build, source)
	local item, node = build.itemsTab.items[source.itemId], build.spec.nodes[source.nodeId]
	if not tooltip:CheckForUpdate(source, build.outputRevision) then return end
	if item then
		build.itemsTab:AddItemTooltip(tooltip, item, nil, false, nil, true)
	elseif node then
		build.treeTab.viewer:AddNodeTooltip(tooltip, node, build, true)
		tooltip:SetRecipe(nil)
	elseif source.group then
		skillPreview(tooltip, source)
	end
	for _, line in ipairs(source.detail and (item or node) and tooltip.lines or { }) do
		local mod = line.modLine and line.modLine.line
		if line.text and (mod == source.detail or plain(line.text) == plain(source.detail)) then line.text = highlight .. StripEscapes(line.text) end
	end
end

-- Adds the sources at `y` and returns their height. `room` is the height that is left on
-- the screen; more sources than fit there scroll.
function M.Add(controls, anchor, row, build, x, y, width, room, visit)
	local sources, buttonWidth = row.targets, 116
	-- Every source has the same height, with its modifier in full
	local lines, most = { }, 0
	for index, source in ipairs(sources) do
		local quote = source == row.limit and "Raises the maximum, but gives none." or effectTooltip.Quote(row, source)
		-- WrapString uses the same table every time
		lines[index] = quote and copyTable(main:WrapString(quote, 14, width - 40 - buttonWidth - 32)) or { }
		most = math.max(most, #lines[index])
	end
	local step = math.max(38, 24 + most * 16)
	local visible = math.max(1, math.min(#sources, 6, math.floor((room - 22) / step)))
	local list = new("Control"):Control(anchor, { x, y, width, 22 + visible * step })
	local bar = new("ScrollBarControl"):ScrollBarControl({ "TOPRIGHT", list, "TOPRIGHT" }, { 0, 22, 14, visible * step }, step, "VERTICAL", true)
	bar:SetContentDimension(#sources * step, visible * step)
	local right = bar.enabled and 20 or 0
	controls.preview, controls.scrollBar = list, bar
	list.sources, list.tooltip = sources, new("Tooltip"):Tooltip()
	local function first() return math.floor(bar.offset / step + 0.5) end
	for slot = 1, visible do
		local function source() return sources[first() + slot] end
		local button = new("ButtonControl"):ButtonControl(anchor, { x + width - buttonWidth - right, y + 22 + (slot - 1) * step + 4, buttonWidth, 20 }, function()
			return destinations[source().target]
		end, function() visit(source()) end)
		button.shown = function() return destinations[source().target] ~= nil end
		controls["visit" .. slot] = button
	end
	function list:Draw(viewPort)
		local left, top = self:GetPos()
		charts.Heading(left, top, width, "Where it comes from", "Hover a name to see all of it")
		local textWidth, hover = width - buttonWidth - right - 52, nil
		for slot = 1, visible do
			local index = first() + slot
			local source, lineTop = sources[index], top + 22 + (slot - 1) * step
			effectTooltip.DrawIcon(source, left, lineTop + 1, 32)
			local name = plain(source.name)
			text(left + 40, lineTop, 16, (source.colour or colours.source) .. name .. "   " .. colours.label .. effectTooltip.Where(source), nil, textWidth)
			for i, part in ipairs(lines[index]) do text(left + 40, lineTop + 2 + i * 16, 14, colours.text .. part) end
			if isMouseInRegion({ x = left, y = lineTop, width = textWidth + 40, height = step - 2 }) then hover = { source, lineTop } end
		end
		if hover then
			fill(self.tooltip, build, hover[1])
			if #self.tooltip.lines > 0 then
				SetDrawLayer(nil, 100)
				self.tooltip:Draw(left, hover[2], width, step, viewPort)
				SetDrawLayer(nil, 0)
			end
		end
	end
	return list.height
end

return M
