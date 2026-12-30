-- Path of Building
--
-- Small read-only charts for the tooltip of an effect. Every number was stored by the
-- scan or by the measurement of the effect; drawing never starts a calculation.
local plainText = require("Modules.ConfigAutoModel").Text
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

-- The number you have out of the maximum, one block each
function M.Meter(amount, maximum, x, y, w)
	local size = m_min(24, m_floor(w / m_max(1, maximum)))
	for i = 1, maximum do box(i <= amount and M.counts or M.grid, x + (i - 1) * size, y + 4, size - 3, 14) end
end

-- How long a normal, a magic and a rare monster live. `zone` gets the area of every bar.
function M.Monsters(monsters, x, y, w, zone)
	local longest, right, labels = monsters.helpsFrom or 0.001, 0, { }
	for index, monster in ipairs(monsters) do
		local hits = monster.hits and times(monster.hits)
		labels[index] = "^7" .. (monster.time < 0.01 and "<0.01s" or fmt(monster.time < 1 and "%.2fs" or "%.1fs", monster.time))
			.. (hits and fmt(", %s hit%s", hits, hits == "1" and "" or "s") or "") .. (monster.helps and ": long enough" or "")
		longest, right = m_max(longest, monster.time), m_max(right, DrawStringWidth(14, "VAR", labels[index]))
	end
	for index, monster in ipairs(monsters) do
		local top, size = y + (index - 1) * 18, m_max(2, m_floor((w - right - 60) * monster.time / longest))
		text(x, top, 14, muted .. monster.name)
		box(monster.helps and M.counts or M.idle, x + 50, top + 1, size, 12)
		text(x + size + 56, top, 14, labels[index])
		if zone then zone(x, top, w, 18, monster) end
	end
	-- From which life the effect has time to help
	if monsters.helpsFrom then
		local bottom, size = y + #monsters * 18, (w - right - 60) * monsters.helpsFrom / longest
		local label = fmt("^7It helps from %s", fmt(monsters.helpsFrom < 1 and "%.2fs" or "%.1fs", monsters.helpsFrom))
		box("^7", x + 50 + m_floor(size), y, 2, bottom - y)
		text(m_max(x, m_min(x + w - DrawStringWidth(14, "VAR", label), x + 50 + size - DrawStringWidth(14, "VAR", label) / 2)), bottom + 1, 14, label)
	end
end

-- The part of a Life bar in which Low Life is true
local function lifeBar(life)
	return { height = 50, draw = function(x, y, w)
		caption(x, y, w, life.enemy and "Enemy Life" or "Your Life", fmt("^7Low Life is %g%% or less", life.low))
		local low, free = m_floor(w * life.low / 100), m_floor(w * m_min(100, life.held and life.low or life.free) / 100)
		box(M.grid, x, y + 17, w, 10)
		box(M.idle, x, y + 17, free, 10)
		box(M.counts, x, y + 17, m_min(low, free), 10)
		box("^7", x + low, y + 14, 2, 16)
		text(x, y + 32, 14, muted .. "It counts here")
		if life.free < 99.5 then text(x + w, y + 32, 14, fmt("%s%.0f%% is reserved", muted, 100 - life.free), "RIGHT_X") end
	end }
end

-- Large results in the fewest letters
local function short(n)
	if n == math.huge then return "unlimited" end
	for _, unit in ipairs({ { 1e9, "B" }, { 1e6, "M" }, { 1e4, "K" } }) do
		if n >= unit[1] then return fmt(n / unit[1] < 10 and "%.2f" or n / unit[1] < 100 and "%.1f" or "%.0f", n / (unit[1] == 1e4 and 1e3 or unit[1])) .. unit[2] end
	end
	return formatNumSep(fmt("%.0f", n))
end

-- Your result without and with the effect, one bar for each
local function gainBar(row, gain)
	local colour = gain.change < 0 and red or row.active and teal or gold
	local suffix = not row.active and row.gainSuffix or ""
	-- "Without Shock", but not "Without You're Leeching"
	local name = row.flasks and "flasks" or row.name
	if name:find("^You") or name:find("^Your") or name:find("^Enemy") or name:find("^Minion") or name:find("[:%d]") or #name > 18 then name = "it" end
	local rows = { { row.active and "Without " .. name or "Now", gain.without, M.idle }, { "With " .. name, gain.with, colour } }
	return { height = 56, draw = function(x, y, w)
		local change = colour .. plainText.Change(gain.change, gain.name)
		-- The popup names a long combination in full
		if DrawStringWidth(16, "VAR", change .. suffix) > w then suffix = " if active" end
		text(x, y, 16, change .. suffix)
		if gain.name ~= "Effective Hit Pool" and DrawStringWidth(16, "VAR", change .. suffix) < w - 90 then text(x + w, y + 1, 14, muted .. "per second", "RIGHT_X") end
		local left, right, highest = 0, 0, m_max(gain.with, gain.without)
		for _, bar in ipairs(rows) do
			left = m_max(left, DrawStringWidth(14, "VAR", bar[1]) + 8)
			right = m_max(right, DrawStringWidth(14, "VAR", short(bar[2])) + 8)
		end
		for index, bar in ipairs(rows) do
			local top, size = y + 2 + index * 18, m_max(2, m_floor((w - left - right) * bar[2] / highest))
			text(x, top, 14, muted .. bar[1])
			box(bar[3], x + left, top + 1, size, 12)
			-- Hollow: not in your stats
			if index == 2 and not row.active then box(panel, x + left + 1, top + 2, m_max(0, size - 2), 10) end
			text(x + left + size + 6, top, 14, "^7" .. short(bar[2]))
		end
	end }
end

-- `from` is the share from which the fight settings count an effect
function M.ShareBar(name, share, right, from)
	return { height = from and 50 or 32, draw = function(x, y, w)
		caption(x, y, w, name, right)
		box(M.grid, x, y + 17, w, 10)
		box(M.counts, x, y + 17, m_max(share > 0 and 2 or 0, m_floor(w * share)), 10)
		if not from then return end
		local mark = x + m_floor(w * from)
		box("^7", mark, y + 14, 2, 18)
		local label = fmt("%sFrom %.0f%% PoB counts it as always active", muted, from * 100)
		local size = DrawStringWidth(14, "VAR", label)
		text(m_max(x, m_min(x + w - size, mark - size / 2)), y + 33, 14, label)
	end }
end

local function amountBar(row, maximum)
	local steps = maximum <= 10 and maximum % 1 == 0 and maximum or 1
	return { height = 32, draw = function(x, y, w)
		caption(x, y, w, row.percent and row.name .. " strength" or "How many",
			row.percent and fmt("%s%s%%^7, maximum %s%%", teal, number(row.amount), number(maximum))
				or fmt("%s%s^7 of %s", teal, number(row.amount), number(maximum)))
		local size = w / steps
		for i = 1, steps do
			local left, right = m_floor(x + (i - 1) * size), m_floor(x + i * size) - (i < steps and 2 or 0)
			box(M.grid, left, y + 17, right - left, 10)
			box(teal, left, y + 17, (right - left) * m_min(1, m_max(0, row.amount * steps / maximum - i + 1)), 10)
		end
	end }
end

-- When a flask is active during the fight, from the start on the left to the end
function M.FlaskBar(source, flask, total)
	-- Without its icon the bar has the full width, on the same scale as the fight above it
	local indent, top, thick = source and 40 or 0, source and 2 or 0, source and 10 or 6
	return { height = source and 38 or 22, source = source, draw = function(x, y, w)
		local left = x + indent
		caption(left, y + top, w - indent, flask.name, flask.share >= 0.995 and "^7the whole fight" or fmt("^7%.0fs of %.0fs", flask.time, total))
		-- In a very long fight the uses are too close together to draw apart
		if #flask.active > 40 then return end
		top = y + top + (source and 18 or 15)
		box(M.grid, left, top, w - indent, thick)
		for _, part in ipairs(flask.active) do
			local from = m_floor((w - indent) * part[1] / total)
			box(M.counts, left + from, top, m_max(1, m_floor((w - indent) * part[2] / total) - from), thick)
		end
	end }
end

-- Rage during a boss fight: it drops in the phases in which you can't hit the boss
function M.RageLine(calc, cap)
	local curve = calc.curve
	return { height = 92, draw = function(x, y, w)
		caption(x, y, w, "Rage during the fight", fmt("^7PoB counts %d, your average is %s", calc.retained, times(calc.average)))
		local top, h = y + 20, 50
		local function at(time) return x + m_floor(w * time / curve.total) end
		for phase = 1, curve.phases do
			local from = at(phase * curve.attack + (phase - 1) * curve.phaseTime)
			box(M.grid, from, top, at(phase * (curve.attack + curve.phaseTime)) - from, h)
		end
		local before, cycle = curve.line[1], curve.attack + curve.phaseTime
		for index = 2, #curve.line do
			local point = curve.line[index]
			local x1, x2 = at(before[1]), at(point[1])
			SetDrawColor((before[1] + point[1]) / 2 % cycle > curve.attack and M.idle or M.counts)
			DrawImageQuad(nil, x1, top + h * (1 - before[2] / cap), x2, top + h * (1 - point[2] / cap), x2, top + h, x1, top + h)
			before = point
		end
		box("^7", x, top + m_floor(h * (1 - calc.average / cap)), w, 1)
		box(M.idle, x, top + h, w, 1)
		text(x, top + h + 4, 14, muted .. "0s")
		if curve.phases > 0 then
			box(M.idle, x + w / 2 - 62, top + h + 6, 10, 10)
			text(x + w / 2 - 47, top + h + 4, 14, muted .. "You can't hit it")
		end
		text(x + w, top + h + 4, 14, fmt("%s%.0fs", muted, curve.total), "RIGHT_X")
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
		-- You can't gain some effects again while you have them
		elseif data.share and data.duration and math.abs(data.share / 100 - data.duration / (data.duration + 1 / data.rate)) < 0.02 then
			add(times(1 / data.rate) .. "s", "until you gain it again")
		else add("every " .. times(1 / data.rate) .. "s", row.amountVar and "one, on average" or "on average") end
	elseif events then
		add(times(events.expected), fmt("times in %ss", number(events.seconds)))
	end
	if data.hits then add(times(data.hits), "hits still count") end
	if data.duration and not calc.spent then add(number(data.duration) .. "s", row.amountVar and not row.percent and "each lasts" or "it lasts") end
	if calc.fullAfter then add(fmt("%gs", calc.fullAfter), "of attacking until full") end
	if calc.average and not calc.shares and not calc.curve then add(fmt("%.1f", calc.average), "on average") end
	if calc.burst then add(number(calc.burst), "per Warcry") end
	if data.needs then add(number(data.needs), data.unit .. " needed") end
	if data.limit and not row.maximum and not row.atMost then add(number(data.limit), "at most") end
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

-- How many attacks a pack takes when each hit kills
function M.Pack(size, perHit, x, y, w)
	size, perHit = m_floor(size or 0), m_max(1, m_floor(perHit or 1))
	if size < 1 then return text(x, y, 14, muted .. "No packs, so PoB counts no kills.") end
	local attacks = math.ceil(size / perHit)
	caption(x, y, w, "One pack", fmt("^7%d monster%s, %d per attack: %d attack%s", size, size == 1 and "" or "s", perHit, attacks, attacks == 1 and "" or "s"))
end

-- From which share of the time an effect counts
function M.Limit(percent, x, y, w)
	percent = m_max(0, m_min(100, percent or 100))
	local mark = m_floor(w * percent / 100)
	caption(x, y, w, "How much of the time an effect is active", "")
	box(M.grid, x, y + 18, mark, 14)
	box(M.counts, x + mark, y + 18, w - mark, 14)
	box("^7", m_min(x + w - 2, x + mark), y + 15, 2, 20)
	local label = fmt("^7%g%%", percent)
	local size = DrawStringWidth(14, "VAR", label)
	local left = m_max(x, m_min(x + w - size, x + mark - size / 2))
	text(left, y + 35, 14, label)
	if left > x + 80 then text(x, y + 35, 14, muted .. "left out") end
	if left + size < x + w - 60 then text(x + w, y + 35, 14, muted .. "counted", "RIGHT_X") end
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
-- gains without bars.
function M.Of(row)
	local charts, calc = { texts = { } }, row.calculation
	for _, gain in ipairs(row.gains or { }) do
		-- Two bars that look the same show nothing
		if gain.change and math.abs(gain.change) >= 5 then t_insert(charts, gainBar(row, gain))
		else
			t_insert(charts.texts, gain.text)
		end
	end
	if row.flasks then
		-- Full bars show nothing
		local whole = { }
		for index, flask in ipairs(row.flasks) do
			if flask.share < 0.995 then t_insert(charts, M.FlaskBar(row.sources[index], flask, row.total)) else t_insert(whole, flask.name) end
		end
		if whole[1] then t_insert(charts.texts, "The whole fight: " .. table.concat(whole, ", ")) end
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
		-- A full bar shows nothing
		local maximum = row.maximum or row.atMost
		if row.amount and row.amount > 0 and maximum and row.amount < maximum and not (calc and calc.curve) then t_insert(charts, amountBar(row, maximum)) end
		if share and not edited and (row.percent or not row.amountVar) then
			if share < 0.995 then t_insert(charts, M.ShareBar("How much of the time", share, fmt("^7about %.0f%%", share * 100), row.countsFrom)) end
			charts.time = share < 0.995 and not row.countsFrom
		end
	end
	if calc and calc.curve and row.maximum and not edited then t_insert(charts, M.RageLine(calc, row.maximum)) end
	local monsters = not row.active and not edited and (calc and calc.monsters or row.about and row.about.data and row.about.data.monsters)
	-- Three equal bars show nothing. The reason already says that they all die in one hit
	local slow = monsters and (monsters.helpsFrom or monsters[3].time > monsters[1].time)
	if slow then
		t_insert(charts, { height = monsters.helpsFrom and 90 or 74, draw = function(x, y, w)
			text(x, y, 14, "^7How long monsters live")
			M.Monsters(monsters, x, y + 18, w)
		end })
	end
	if row.life then t_insert(charts, lifeBar(row.life)) end
	local facts = not edited and not slow and tiles(row)
	if facts then t_insert(charts, facts) end
	return charts
end

return M
