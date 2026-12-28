-- Path of Building
--
-- What an activity setup changed compared with the manual setup, grouped by
-- reason. The rows are plain data; drawing never starts a scan or calculation.
local m_floor, m_max = math.floor, math.max
local t_insert = table.insert
local DetailsList = newClass("ConfigDetailsListControl", "Control", "TooltipHost")

local gold, green, amber, muted = "^xE9C686", "^x87DAC2", "^xEDBE74", "^xB3BABF"
-- Compact rows without a note share two columns.
local groups = {
	{ key = "outdated", label = "Out of date", colour = amber },
	{ key = "edited", label = "Your edits", colour = gold, compact = true, hint = "Kept when the setup updates" },
	{ key = "changed", label = "Set by Auto-configure", colour = green, hint = "Your manual setup  >  this setup" },
	{ key = "omitted", label = "Not counted in your stats", colour = muted, compact = true, note = true, hint = "Your manual setup  >  this setup" },
	{ key = "unused", label = "Your build does not use these", colour = muted, compact = true, folded = true },
	{ key = "same", label = "Same as your manual setup", colour = muted, compact = true, folded = true },
}
local headerHeight, compactHeight, rowHeight = 30, 24, 44

local function groupOf(row)
	return row.status == "Outdated" and "outdated" or row.status == "Edited" and "edited"
		or not row.changed and "same" or row.unused and "unused" or (row.status == "Left out" or row.status == "Inactive") and "omitted" or "changed"
end

local function text(x, y, size, label, width, align)
	if width and DrawStringWidth(size, "VAR", label) > width then
		local last = DrawStringCursorIndex(size, "VAR", label, m_max(0, width - DrawStringWidth(size, "VAR", "...")), 0)
		label = label:sub(1, last - 1) .. "..."
	end
	SetDrawColor(1, 1, 1)
	DrawString(x, y, align or "LEFT", size, "VAR", label)
end

function DetailsList:ConfigDetailsListControl(anchor, rect, rows, addTooltip)
	self:Control(anchor, rect)
	self:TooltipHost()
	self.list, self.addTooltip, self.unfolded = rows, addTooltip, { }
	self.scrollBar = new("ScrollBarControl"):ScrollBarControl({ "TOPRIGHT", self, "TOPRIGHT" }, { 0, 0, 16, 0 }, 72, "VERTICAL", true)
	self:Layout()
	return self
end

-- Places headers and rows; coordinates are relative to the scrolled content.
function DetailsList:Layout()
	self.items, self.contentHeight = { }, 0
	local width = self.width - 24
	local y = 0
	for _, group in ipairs(groups) do
		local rows = { }
		for _, row in ipairs(self.list) do
			if groupOf(row) == group.key then t_insert(rows, row) end
		end
		if #rows > 0 then
			local open = not group.folded or self.unfolded[group.key]
			t_insert(self.items, { group = group, count = #rows, x = 0, y = y, width = width, height = headerHeight - 4 })
			y = y + headerHeight
			local columns = group.compact and not group.note and width >= 480 and 2 or 1
			local height, cell = group.compact and compactHeight or rowHeight, m_floor((width + 16) / columns)
			for i, row in ipairs(open and rows or { }) do
				local column = (i - 1) % columns
				t_insert(self.items, { row = row, compact = group.compact, note = group.note, x = column * cell, y = y, width = cell - 16, height = height })
				if column == columns - 1 or i == #rows then y = y + height end
			end
			y = y + 10
		end
	end
	self.contentHeight = y
	self:SetHeight(self.height)
end

function DetailsList:SetHeight(height)
	self.height, self.scrollBar.height = height, height
	self.scrollBar:SetContentDimension(self.contentHeight, height)
end

function DetailsList:IsMouseOver()
	return self:IsShown() and self:IsMouseInBounds() and not self.scrollBar:IsMouseOver()
end

function DetailsList:GetHoverItem()
	if not self:IsMouseOver() then return end
	local cursorX, cursorY = GetCursorPos()
	local x, y = self:GetPos()
	cursorX, cursorY = cursorX - x, cursorY - y + self.scrollBar.offset
	for _, item in ipairs(self.items) do
		if cursorX >= item.x and cursorX < item.x + item.width and cursorY >= item.y and cursorY < item.y + item.height then return item end
	end
end

local function drawHeader(item, y, hover, unfolded)
	local group = item.group
	local label = (hover and group.folded and "^7" or group.colour) .. group.label .. "   " .. item.count
	text(item.x, y + 3, 16, label)
	local left, right = item.x + DrawStringWidth(16, "VAR", label) + 12, item.x + item.width
	local hint = group.folded and (unfolded and "Hide" or "Show") or group.hint
	if hint then
		text(right, y + 4, 14, (group.folded and (hover and "^xFFE1A8" or gold) or muted) .. hint, nil, "RIGHT_X")
		right = right - DrawStringWidth(14, "VAR", hint) - 12
	end
	SetDrawColor("^x45433B")
	DrawImage(nil, left, y + 12, m_max(0, right - left), 1)
end

local function drawRow(item, y, hover)
	local row = item.row
	if hover then
		SetDrawColor("^x262B2E")
		DrawImage(nil, item.x - 6, y, item.width + 12, item.height - 2)
	end
	local right = item.x + item.width
	local value = (row.changed and row.manual and (muted .. row.manual .. "  >  ") or "") .. (row.changed and "^7" or muted) .. row.value
	text(right, y + 3, 16, value, nil, "RIGHT_X")
	text(item.x, y + 3, 16, (item.compact and "^xD0D3D5" or "^7") .. row.name, item.note and item.width * 0.36 - 10 or item.width - DrawStringWidth(16, "VAR", value) - 12)
	if item.note then
		local left = item.x + m_floor(item.width * 0.36)
		text(left, y + 4, 14, muted .. row.note, right - left - DrawStringWidth(16, "VAR", value) - 12)
	elseif not item.compact then
		local basis = row.status == "Estimated" and "Estimated" or ""
		text(right, y + 23, 14, "^xB6C5CE" .. basis, nil, "RIGHT_X")
		text(item.x, y + 23, 14, muted .. row.note, item.width - DrawStringWidth(14, "VAR", basis) - 12)
	end
end

function DetailsList:Draw(viewPort, noTooltip)
	local x, y = self:GetPos()
	local offset, hover = self.scrollBar.offset, self:GetHoverItem()
	SetViewport(x - 6, y, self.width + 6, self.height)
	for _, item in ipairs(self.items) do
		if item.y + item.height > offset and item.y < offset + self.height then
			local place = setmetatable({ x = item.x + 6 }, { __index = item })
			if item.group then
				drawHeader(place, item.y - offset, hover == item, self.unfolded[item.group.key])
			else
				drawRow(place, item.y - offset, hover == item)
			end
		end
	end
	SetViewport()
	if hover and hover.row and not noTooltip and not self.scrollBar.dragging then
		self.tooltip:Clear()
		self.addTooltip(self.tooltip, hover.row)
		SetDrawLayer(nil, 100)
		self.tooltip:Draw(x + hover.x, y + hover.y - offset, hover.width, hover.height, viewPort)
		SetDrawLayer(nil, 0)
	end
end

-- Focus is never kept, so Escape and Page Down still reach the popup.
function DetailsList:OnKeyDown(key)
	local item = key == "LEFTBUTTON" and self:GetHoverItem()
	if item and item.group and item.group.folded then
		local group = item.group.key
		self.unfolded[group] = not self.unfolded[group]
		self:Layout()
		if self.unfolded[group] then self.scrollBar:SetOffset(item.y) end
	end
end
