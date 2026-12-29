-- Path of Building
--
-- Small read-only charts for the tooltip of an effect. Every number was stored by the
-- scan or by the measurement of the effect; drawing never starts a calculation.
local M = { }
local m_floor, m_max, m_min = math.floor, math.max, math.min
local t_insert = table.insert
local fmt = string.format

-- The colours of ConfigPaceControl, checked for colour blindness and contrast
M.counts, M.idle, M.grid = "^xC98500", "^x6B7075", "^x33373A"
local teal, gold, red, muted, panel = "^x87DAC2", "^xE9C686", "^xE08A7A", "^xB3BABF", "^x0B0B0B"

local function box(colour, x, y, w, h)
	SetDrawColor(colour)
	DrawImage(nil, x, y, w, h)
end
local function text(x, y, size, label, align)
	SetDrawColor(1, 1, 1)
	DrawString(x, y, align or "LEFT", size, "VAR", label)
end
local function number(n)
	return tostring(formatRound(n, 2))
end
local function times(n)
	-- Never call a small number 0
	if n > 0 and n < 0.1 then return number(n) end
	return fmt(n < 10 and n % 1 >= 0.05 and "%.1f" or "%.0f", n)
end
local function caption(x, y, w, left, right)
	text(x, y, 14, "^7" .. left)
	text(x + w, y, 14, right, "RIGHT_X")
end

-- Share of the fight spent at each number of charges, with the number that counts
-- highlighted. A column of the share `highest` fills the height. `zone` gets the area of
-- every column.
function M.Columns(calc, highest, x, y, w, h, zone)
	local bottom, shares = y + h - 18, calc.shares
	local step = w / #shares
	box(M.grid, x, bottom, w, 1)
	for n, share in ipairs(shares) do
		local amount, size = calc.minimum + n - 1, m_min(24, m_floor(step) - 2)
		local cx, height = x + (n - 0.5) * step, m_floor((bottom - y - 16) * share / highest)
		box(amount == calc.retained and M.counts or M.idle, m_floor(cx - size / 2), bottom - height, size, height)
		if step >= 34 and share >= 0.005 then text(cx, bottom - height - 16, 14, fmt("%s%.0f%%", muted, share * 100), "CENTER_X") end
		text(cx, bottom + 3, 14, (amount == calc.retained and "^7" or muted) .. amount, "CENTER_X")
		if zone then zone(m_floor(cx - step / 2), y, step, h, amount, share) end
	end
end

-- Your result without the effect, and the part that the effect adds or costs
local function gainBar(row, gain)
	local with = 1 + gain.change / 100
	local name = gain.name == "damage" and "Your damage" or "Your " .. gain.name
	local colour, them = gain.change < 0 and red or row.active and teal or gold, row.flasks and "them" or "it"
	local suffix = not row.active and row.gainSuffix or ""
	return { height = 38, draw = function(x, y, w)
		local change = fmt("%s%+.0f%%", colour, gain.change)
		-- The popup names a long combination in full
		if DrawStringWidth(14, "VAR", name .. change .. suffix) > w - 12 then suffix = " if active" end
		caption(x, y, w, name, change .. suffix)
		local top, base = y + 17, m_max(2, m_floor(w * m_min(1, with) / m_max(1, with)))
		box(M.idle, x, top, base, 16)
		if base > 90 then text(x + 6, top + 1, 14, "^7" .. (gain.change < 0 and "with " or "without ") .. them) end
		local left, rest = x + base + 2, m_max(2, w - base - 2)
		box(colour, left, top, rest, 16)
		-- Hollow: not in your stats, or taken away from them
		if not row.active or gain.change < 0 then box(panel, left + 1, top + 1, m_max(0, rest - 2), 14) end
	end }
end

local function shareBar(name, share, right)
	return { height = 32, draw = function(x, y, w)
		caption(x, y, w, name, right)
		box(M.grid, x, y + 17, w, 10)
		box(M.counts, x, y + 17, m_max(share > 0 and 2 or 0, m_floor(w * share)), 10)
	end }
end

local function amountBar(row)
	local steps = row.maximum <= 10 and row.maximum % 1 == 0 and row.maximum or 1
	return { height = 32, draw = function(x, y, w)
		caption(x, y, w, row.percent and "How strong" or "How many",
			fmt("%s%s^7 of %s%s", teal, number(row.amount), number(row.maximum), row.percent and "%" or ""))
		local size = w / steps
		for i = 1, steps do
			local left, right = m_floor(x + (i - 1) * size), m_floor(x + i * size) - (i < steps and 2 or 0)
			box(M.grid, left, y + 17, right - left, 10)
			box(teal, left, y + 17, (right - left) * m_min(1, m_max(0, row.amount * steps / row.maximum - i + 1)), 10)
		end
	end }
end

local function flaskBar(source, flask, total)
	return { height = 38, source = source, draw = function(x, y, w)
		local left = x + 40
		caption(left, y + 2, w - 40, flask.name, flask.share >= 0.995 and "^7the whole fight" or fmt("^7%.0fs of %.0fs", flask.time, total))
		box(M.grid, left, y + 20, w - 40, 10)
		box(M.counts, left, y + 20, m_max(2, m_floor((w - 40) * m_min(1, flask.share))), 10)
	end }
end

-- The numbers behind it, large with a word below
local function tiles(row)
	-- What your build gives by itself, or your minimum, does not follow from these numbers
	if row.atMinimum or row.active and not row.configured then return end
	local data, calc, events, list = row.about and row.about.data or { }, row.calculation or { }, row.events, { }
	local function add(value, label) t_insert(list, { value, label }) end
	if (data.rate or 0) > 0 then
		-- `unit` is what the rate counts, when that is not how often it happens
		if calc.spent then
			add(times(calc.gained), "gained per second")
			add(times(calc.spent), "spent per second")
		elseif data.unit or data.rate >= 1 then add(times(data.rate), (data.unit or "times") .. " per second")
		else add("every " .. times(1 / data.rate) .. "s", row.amountVar and "one, on average" or "on average") end
	elseif events then
		add(times(events.expected), fmt("times in %ss", number(events.seconds)))
	end
	if data.hits then add(times(data.hits), "hits still count") end
	if data.duration and not calc.spent then add(number(data.duration) .. "s", row.amountVar and not row.percent and "each lasts" or "it lasts") end
	if calc.average and not calc.shares then add(fmt("%.1f", calc.average), "on average") end
	if calc.burst then add(number(calc.burst), "per Warcry") end
	local hits = calc.monsterHits or data.monsterHits
	if hits then add(times(hits), "hits per monster") end
	if data.needs then add(number(data.needs), data.unit .. " needed") end
	if data.limit and not row.maximum then add(number(data.limit), "at most") end
	if #list == 0 then return end
	return { height = 38, draw = function(x, y, w)
		local left = x
		for _, tile in ipairs(list) do
			local size = m_max(DrawStringWidth(18, "VAR", tile[1]), DrawStringWidth(14, "VAR", tile[2]))
			if left + size > x + w then break end
			text(left, y, 18, "^7" .. tile[1])
			text(left, y + 19, 14, muted .. tile[2])
			left = left + size + 24
		end
	end }
end

-- Draws a list of charts below each other
function M.Draw(list, x, y, w)
	for _, chart in ipairs(list) do
		chart.draw(x, y, w)
		y = y + chart.height + 4
	end
end
function M.Height(list)
	local height = 0
	for _, chart in ipairs(list) do height = height + chart.height + 4 end
	return height
end

-- The charts for a card, each with its height and a function to draw it. `texts` has the
-- gains without a bar.
function M.Of(row)
	local charts, calc = { texts = { } }, row.calculation
	for _, gain in ipairs(row.gains or { }) do
		-- A larger change leaves nothing of the bar for the build itself
		if gain.change and gain.change <= 300 then
			if math.abs(gain.change) >= 0.5 then t_insert(charts, gainBar(row, gain)) end
		else
			t_insert(charts.texts, gain.text)
		end
	end
	if row.flasks then
		for index, flask in ipairs(row.flasks) do t_insert(charts, flaskBar(row.sources[index], flask, row.total)) end
		return charts
	end
	-- How much of the time you have it, if the rule worked that out
	local share = row.about and row.about.share and row.about.share / 100
	local edited = row.edited or row.manual
	-- With the same number nearly all of the time there is nothing to compare
	local spread = calc and calc.shares and calc.retained and calc.retained == row.amount and not edited and m_max(unpack(calc.shares)) < 0.95
	if spread then
		t_insert(charts, { height = 106, draw = function(x, y, w)
			caption(x, y, w, "Time at each number", fmt("^7PoB counts %g, your average is %.1f", calc.retained, calc.average))
			M.Columns(calc, m_max(0.01, unpack(calc.shares)), x, y + 16, w, 86)
		end })
	else
		if row.amount and row.amount > 0 and row.maximum and row.maximum > 0 then t_insert(charts, amountBar(row)) end
		if share and not edited and (row.percent or not row.amountVar) then
			t_insert(charts, shareBar("How much of the time", share, fmt("^7about %.0f%%", share * 100)))
			charts.time = share < 0.995
		end
	end
	local facts = not edited and tiles(row)
	if facts then t_insert(charts, facts) end
	return charts
end

return M
