-- Path of Building
--
-- The rows and small read-only charts that every Auto-configure screen shares: a name on
-- the left, a bar in the middle and its value on the right. Every number was stored by the
-- scan or by the measurement of the effect; drawing never starts a calculation.
local plainText = require("Modules.ConfigAutoModel").Text
local M = { }
local m_floor, m_max, m_min = math.floor, math.max, math.min
local t_insert = table.insert
local fmt = string.format

-- One meaning for each colour. `counts` is how many or how long, `other` the same thing
-- but not the number that PoB uses, `idle` your result without the effect. The bar colours
-- are checked for colour blindness and contrast.
M.colours = { counts = "^xC98500", other = "^x7D5E22", idle = "^x6B7075", grid = "^x33373A", rule = "^x45433B",
	gain = "^x87DAC2", loss = "^xE08A7A", missed = "^xE9C686", source = "^xE9C686", check = "^xEDBE74", label = "^xB3BABF", text = "^xC4C9CC", hover = "^xFFE1A8" }
local colours = M.colours
local muted, panel = colours.label, "^x0B0B0B"

local function box(colour, x, y, w, h)
	SetDrawColor(colour)
	DrawImage(nil, x, y, w, h)
end
-- Shortens a label that does not fit `width`
function M.Text(x, y, size, label, align, width)
	if width and DrawStringWidth(size, "VAR", label) > width then
		local last = DrawStringCursorIndex(size, "VAR", label, m_max(0, width - DrawStringWidth(size, "VAR", "...")), 0)
		label = label:sub(1, last - 1) .. "..."
	end
	SetDrawColor(1, 1, 1)
	DrawString(x, y, align or "LEFT", size, "VAR", label)
end
local text = M.Text
local function number(n)
	return tostring(formatRound(n, 2))
end
function M.Times(n)
	-- Never call a small number 0
	if n > 0 and n < 0.1 then return number(n) end
	return fmt(n < 10 and n % 1 >= 0.05 and "%.1f" or "%.0f", n)
end
local times = M.Times
local function caption(x, y, w, left, right)
	text(x, y, 14, "^7" .. left)
	text(x + w, y, 14, right, "RIGHT_X")
end

-- The title of a part, with a thin line up to the hint on the right
function M.Heading(x, y, w, label, hint)
	text(x, y, 16, colours.source .. label)
	local left, right = x + DrawStringWidth(16, "VAR", label) + 10, x + w
	if hint then
		text(right, y + 1, 14, muted .. hint, "RIGHT_X")
		right = right - DrawStringWidth(14, "VAR", hint) - 10
	end
	box(colours.rule, left, y + 8, m_max(0, right - left), 1)
end

-- A name, a bar and a value. `paint(x, y, w)` draws a bar 12 high. A note goes below the
-- bar, next to the mark at the share `at` if it has one.
function M.Row(label, value, paint, note, at)
	local row = { height = note and 34 or 16, label = label, value = value, left = 0, right = 0 }
	function row.draw(x, y, w)
		local bar, size = x + row.left, w - row.left - row.right
		text(x, y, 14, muted .. label, nil, row.left - 8)
		text(x + w, y, 14, "^7" .. value, "RIGHT_X")
		paint(bar, y + 1, size)
		if at then box("^7", bar + m_floor(size * at), y - 1, 2, 18) end
		if note then
			local length = DrawStringWidth(14, "VAR", note)
			text(m_max(x, m_min(x + w - length, bar + (at and size * at - length / 2 or 0))), y + 18, 14, muted .. note)
		end
	end
	return row
end
-- Gives all rows of a list the same three columns
function M.Align(list, width, least)
	local left, right = 0, least or 0
	for _, item in ipairs(list) do
		if item.left then
			left = m_max(left, DrawStringWidth(14, "VAR", item.label) + 12)
			right = m_max(right, DrawStringWidth(14, "VAR", item.value) + 12)
		end
	end
	left = m_min(left, m_floor(width * 0.4))
	for _, item in ipairs(list) do if item.left then item.left, item.right = left, right end end
	return left, right
end
-- A bar that is filled up to `share`
local function filled(share, colour)
	return function(x, y, w)
		box(colours.grid, x, y, w, 12)
		box(colour or colours.counts, x, y, m_max(share > 0 and 2 or 0, m_floor(w * m_min(1, share))), 12)
	end
end

-- Share of the fight spent at each number of charges, with the number that counts
-- highlighted. A column of the share `highest` fills the height. `zone` gets the area of
-- every column.
function M.Columns(calc, highest, x, y, w, h, zone)
	local bottom, shares = y + h - 18, calc.shares
	local step = w / #shares
	box(colours.grid, x, bottom, w, 1)
	for n, share in ipairs(shares) do
		local amount, size = calc.minimum + n - 1, m_min(24, m_floor(step) - 2)
		local cx, height = x + (n - 0.5) * step, m_floor((bottom - y - 16) * share / highest)
		box(amount == calc.retained and colours.counts or colours.other, m_floor(cx - size / 2), bottom - height, size, height)
		if step >= 34 and share >= 0.005 then text(cx, bottom - height - 16, 14, fmt("%s%.0f%%", muted, share * 100), "CENTER_X") end
		text(cx, bottom + 3, 14, (amount == calc.retained and "^7" or muted) .. amount, "CENTER_X")
		if zone then zone(m_floor(cx - step / 2), y, step, h, amount, share) end
	end
end

-- The number you have out of the maximum, one block each
function M.Meter(amount, maximum, x, y, w)
	local size = m_min(24, m_floor(w / m_max(1, maximum)))
	for i = 1, maximum do box(i <= amount and colours.counts or colours.grid, x + (i - 1) * size, y + 4, size - 3, 14) end
end

-- One block for each of a few, or a bar for many. `amount` can be a function.
function M.Amount(amount, maximum)
	local steps = maximum <= 10 and maximum % 1 == 0 and maximum or 1
	return function(x, y, w)
		local now, size = type(amount) == "function" and amount() or amount, w / steps
		for i = 1, steps do
			local left, right = m_floor(x + (i - 1) * size), m_floor(x + i * size) - (i < steps and 2 or 0)
			box(colours.grid, left, y, right - left, 12)
			box(colours.counts, left, y, (right - left) * m_min(1, m_max(0, now * steps / maximum - i + 1)), 12)
		end
	end
end

-- How long a normal, a magic and a rare monster live, one row each
function M.Monsters(monsters)
	local longest, rows = monsters.helpsFrom or 0.001, { }
	for _, monster in ipairs(monsters) do longest = m_max(longest, monster.time) end
	for index, monster in ipairs(monsters) do
		local hits, helps = monster.hits and times(monster.hits), monsters.helpsFrom
		local value = (monster.time < 0.01 and "<0.01s" or fmt(monster.time < 1 and "%.2fs" or "%.1fs", monster.time))
			.. (hits and fmt(", %s hit%s", hits, hits == "1" and "" or "s") or "")
		-- From which life the effect has time to help
		local note = helps and index == #monsters and fmt(helps < 1 and "It helps from %.2fs" or "It helps from %.1fs", helps)
		t_insert(rows, M.Row(monster.name, value, function(x, y, w)
			box(monster.helps and colours.counts or colours.idle, x, y, m_max(2, m_floor(w * monster.time / longest)), 12)
		end, note or nil, helps and helps / longest))
	end
	return rows
end

-- The part of a Life bar in which Low Life is true
local function lifeBar(life)
	local note = life.free < 99.5 and fmt("Low Life from %g%%, and %.0f%% is reserved", life.low, 100 - life.free) or fmt("Low Life from %g%%", life.low)
	return M.Row(life.enemy and "Enemy Life" or "Your Life", life.enemy and "" or life.held and "Low" or fmt("%.0f%%", life.free), function(x, y, w)
		local low, free = m_floor(w * life.low / 100), m_floor(w * m_min(100, life.held and life.low or life.free) / 100)
		box(colours.grid, x, y, w, 12)
		box(colours.idle, x, y, free, 12)
		box(colours.counts, x, y, m_min(low, free), 12)
	end, note, life.low / 100)
end

-- Large results in the fewest letters
local function short(n)
	if n == math.huge then return "unlimited" end
	for _, unit in ipairs({ { 1e9, "B" }, { 1e6, "M" }, { 1e4, "K" } }) do
		if n >= unit[1] then return fmt(n / unit[1] < 10 and "%.2f" or n / unit[1] < 100 and "%.1f" or "%.0f", n / (unit[1] == 1e4 and 1e3 or unit[1])) .. unit[2] end
	end
	return formatNumSep(fmt("%.0f", n))
end

local function line(label, colour, size)
	size = size or 14
	return { height = size + 2, text = label, colour = colour or "^7", draw = function(x, y, w) text(x, y, size, (colour or "^7") .. label, nil, w) end }
end
-- Text over as many lines as it needs
function M.Lines(list, label, width, colour, size)
	for _, part in ipairs(main:WrapString(label, size or 14, width)) do t_insert(list, line(part, colour, size)) end
end
local function space(height)
	return { height = height, draw = function() end }
end
M.Space = space

-- Your result without and with the effect. `stale` says that another amount is filled in,
-- for which the result is not known yet.
local function gainRows(list, row, gain, stale, first)
	local colour = gain.change < 0 and colours.loss or row.active and colours.gain or colours.missed
	local label = plainText.Change(gain.change, gain.name) .. (gain.name == "damage" and " per second" or "")
	local suffix = not row.active and row.gainSuffix or ""
	if not first then t_insert(list, space(2)) end
	t_insert(list, { height = 21, draw = function(x, y, w)
		if not (stale and stale()) then text(x, y, 18, colour .. label .. suffix, nil, w)
		elseif first then text(x, y + 1, 16, muted .. "Apply to see your new result", nil, w) end
	end })
	-- Two bars that look the same show nothing
	if math.abs(gain.change) < 5 then return end
	local highest = m_max(gain.with, gain.without)
	for index, bar in ipairs({ { row.active and "Without" or "Now", gain.without, colours.idle }, { "With", gain.with, colour } }) do
		local share = bar[2] >= highest and 1 or bar[2] / highest
		t_insert(list, M.Row(bar[1], short(bar[2]), function(x, y, w)
			local size = m_max(2, m_floor(w * share))
			box(index == 2 and stale and stale() and colours.grid or bar[3], x, y, size, 12)
			-- Hollow: not in your stats
			if index == 2 and not row.active then box(panel, x + 1, y + 1, m_max(0, size - 2), 10) end
		end))
	end
end

-- When a flask is active during the fight, from the start on the left to the end
local function flaskPaint(flask, total, height)
	return function(x, y, w)
		box(colours.grid, x, y, w, height)
		-- In a very long fight the uses are too close together to draw apart
		if #flask.active > 40 then return box(colours.counts, x, y, m_floor(w * flask.share), height) end
		for _, part in ipairs(flask.active) do
			local from = m_floor(w * part[1] / total)
			box(colours.counts, x + from, y, m_max(1, m_floor(w * part[2] / total) - from), height)
		end
	end
end
-- The same over the full width, on the scale of the fight above it
function M.FlaskBar(flask, total)
	local paint = flaskPaint(flask, total, 6)
	return { height = 22, draw = function(x, y, w)
		caption(x, y, w, flask.name, fmt("^7%.0fs of %.0fs", flask.time, total))
		paint(x, y + 15, w)
	end }
end

-- Rage during a boss fight: it drops in the phases in which you can't hit the boss.
-- `plain` leaves out the legend, below a chart that already has it.
function M.RageLine(calc, cap, plain)
	local curve = calc.curve
	return { height = 92, draw = function(x, y, w)
		caption(x, y, w, "Rage during the fight", fmt("^7PoB counts your average, %d", calc.retained))
		local top, h = y + 20, 50
		local function at(time) return x + m_floor(w * time / curve.total) end
		for phase = 1, curve.phases do
			local from = at(phase * curve.attack + (phase - 1) * curve.phaseTime)
			box(colours.grid, from, top, at(phase * (curve.attack + curve.phaseTime)) - from, h)
		end
		local before, cycle = curve.line[1], curve.attack + curve.phaseTime
		for index = 2, #curve.line do
			local point = curve.line[index]
			local x1, x2 = at(before[1]), at(point[1])
			SetDrawColor((before[1] + point[1]) / 2 % cycle > curve.attack and colours.idle or colours.counts)
			DrawImageQuad(nil, x1, top + h * (1 - before[2] / cap), x2, top + h * (1 - point[2] / cap), x2, top + h, x1, top + h)
			before = point
		end
		box("^7", x, top + m_floor(h * (1 - calc.average / cap)), w, 1)
		box(colours.idle, x, top + h, w, 1)
		text(x, top + h + 4, 14, muted .. "0s")
		if curve.phases > 0 and not plain then
			box(colours.idle, x + w / 2 - 62, top + h + 6, 10, 10)
			text(x + w / 2 - 47, top + h + 4, 14, muted .. "You can't hit it")
		end
		text(x + w, top + h + 4, 14, fmt("%s%.0fs", muted, curve.total), "RIGHT_X")
	end }
end

-- How often something happens, for the cards and the popup
function M.Often(rate)
	if rate < 1 then return "every " .. times(1 / rate) .. "s" end
	return times(rate) == "1" and "once per second" or times(rate) .. " times per second"
end

-- How PoB got to a value. Only a real sum gets large numbers, with the sign between them.
-- Numbers that do not add up to anything say what they mean in a sentence.
function M.Sum(row)
	local tiles, notes = { }, { }
	-- What your build gives by itself, or your minimum, does not follow from these numbers
	if row.edited or row.atMinimum or row.active and not row.configured then return tiles, notes end
	local data, calc, events = row.about and row.about.data or { }, row.calculation or { }, row.events
	local function add(value, label, sign)
		if value == "1" then label = label:gsub("^(%a+)s per ", "%1 per ") end
		t_insert(tiles, { value, label, sign })
	end
	local function note(...) t_insert(notes, fmt(...)) end
	local rate = data.rate or events and events.expected / events.seconds or 0
	if row.var == "multiplierRage" and calc.perHit then
		local gains = calc.perHit > 0 and m_min(calc.hits, 1 / calc.interval) or 0
		-- Another skill can give a part of it
		local whole = math.abs(calc.perHit * gains + calc.regen - calc.rate) <= 0.02 * calc.rate
		if not whole or calc.perHit == 0 then
			if calc.fullAfter or calc.average then note("You gain about %s Rage per second.", times(calc.rate)) else add(times(calc.rate), "Rage per second") end
			if calc.regen > 0 and calc.regen < calc.rate then note("%s of that is regenerated.", times(calc.regen)) end
		elseif calc.perHit > 0 then
			add(number(calc.perHit), "Rage per hit")
			add(times(gains), "hits per second", "x")
			if calc.hits > gains * 1.01 then note("You hit %s times per second, but gain Rage at most once every %gs.", times(calc.hits), calc.interval) end
		end
		if #tiles > 1 and calc.regen > 0 then add(times(calc.regen), "regenerated", "+") end
		if #tiles > 1 and (calc.fullAfter or calc.average) then add(times(calc.rate), "per second", "=") end
		if calc.fullAfter then note("Your Rage is full after about %gs.", calc.fullAfter)
		elseif calc.average then
			-- Rounded down, as on the card
			note(calc.spends and "Your build also spends Rage, so you keep about %s on average." or "You keep about %s on average.",
				calc.average >= 10 and fmt("%d", calc.average + 1e-8) or times(calc.average))
		else
			local total = calc.minimum + calc.rate * calc.seconds
			add(fmt("%gs", calc.seconds), "of attacking", "x")
			if calc.minimum > 0 then add(number(calc.minimum), "you always have", "+") end
			add(fmt("%d", total + 1e-8), "Rage", "=")
			if row.maximum and total > row.maximum then note("You can have at most %g Rage.", row.maximum) end
		end
		return tiles, notes
	elseif calc.crits and events then
		add(times(calc.crits), fmt("crits in %gs", events.seconds))
		add(fmt("%g%%", calc.chance), "chance", "x")
		add(times(events.expected), "times", "=")
		rate = 0
	elseif calc.resource and calc.amount then
		note("You spend about %s %s in %gs. The buff needs %s.", times(calc.amount), calc.resource, calc.window, number(calc.threshold))
		return tiles, notes
	elseif calc.resource then
		note("Spend %g %s on %s to gain the buff.", calc.threshold, calc.resource, calc.skill)
	elseif calc.onBlock and calc.blocks and calc.rate == calc.blocks * calc.onBlock and rate > 0 then
		add(times(calc.blocks), "blocks per second")
		add(fmt("%g%%", calc.onBlock * 100), "chance", "x")
		add(times(calc.rate), "per second", "=")
		rate = 0
	elseif calc.effect then
		if calc.damage and calc.threshold then
			note("About %s damage of each hit counts for %s. Compared with the enemy's ailment threshold of %s, that decides how strong it is.", short(calc.damage), (row.name:gsub("^Enemy (%a+)ed$", "%1")), short(calc.threshold))
		end
		local raw = calc.unclamped
		if row.maximum and raw and raw > row.maximum and calc.effect == row.maximum then
			note("That gives %s%% %s, but the maximum is %g%%.", number(raw), row.name, calc.effect)
		elseif raw and raw < calc.effect then
			note("The minimum raises %s to %g%%.", row.name, calc.effect)
		end
	end
	local count, recently, charges = row.amountVar and not row.percent, row.title:find("Recently", 1, true), row.title:find("Charges$")
	local said = (row.first or "") .. (row.second or "")
	-- The sentence of the card can already say how long it lasts
	local lasts = data.duration and not calc.spent and not said:find("It lasts", 1, true) and formatRound(data.duration, data.duration < 1 and 2 or 1) .. "s"
	-- What happened in the past 4 seconds adds up to the amount. https://poedb.tw/us/Recently
	local total = recently and count and row.active and tonumber(row.amount)
	if total and math.abs(total - rate * 4) > m_max(1, total * 0.1) then total = nil end
	if data.needs then
		local every = rate > 0 and data.needs / rate or 0
		if every > 0 and every < 1 then note("You gain it after you spend %s %s, which takes you less than a second.", number(data.needs), data.unit)
		else note("You gain it each time you have spent %s %s%s.", number(data.needs), data.unit, every > 0 and fmt(", about every %ss", times(every)) or "") end
	elseif calc.spent then
		note("You gain about %s per second and spend about %s.", times(calc.gained), times(calc.spent))
	elseif rate > 0 and data.unit then
		note(({ corpses = "You consume about %s corpses per second.", kills = "Monsters die at about %s per second.", hits = "It hits about %s times per second." })[data.unit]
			or "You spend about %s " .. data.unit .. " per second.", times(rate))
		if total then note("Over the past 4 seconds that is about %s.", number(total)) end
		notes.recently = total ~= nil
	elseif rate > 0 and count and not recently then
		note(rate >= 1 and "%s about %s per second%s." or "%s one about every %ss%s.", charges and "You gain" or "PoB counts", times(rate >= 1 and rate or 1 / rate),
			lasts and ", and each lasts " .. lasts or "")
		lasts = nil
	elseif rate > 0 and data.once then
		note("It lasts %s. %s", lasts, rate >= 1 and "You gain it again almost at once after it ends." or fmt("You gain it again about %ss after it ends.", times(1 / rate)))
		lasts = nil
	elseif rate > 0 then
		local often = "This happens about " .. M.Often(rate)
		if recently then
			-- The events come at random moments, so an average of one in 4 seconds is not enough
			local always = row.active and not count and (data.share or 100 * (1 - math.exp(-4 * rate))) >= 95
			note(always and "%s. Once every 4 seconds is enough." or total and "%s. Each time counts for 4 seconds, so that is about %s." or "%s, and it counts for 4 seconds each time.",
				often, total and number(total))
			notes.recently = true
		elseif lasts then note("%s and lasts %s each time.", often, lasts)
		else note("%s.", often) end
		lasts = nil
	end
	if data.life and row.active then note(data.boss and "The fight takes about %ss." or "Monsters die in about %ss.", times(data.life)) end
	if data.hits and not said:find("still count", 1, true) then note("About %s of your hits still count at any moment.", times(data.hits)) end
	if lasts and not recently then
		note(data.hits and "Each hit counts for %s." or charges and "Each charge lasts %s." or count and "Each lasts %s."
			or row.var == "conditionConsumedCorpseInPast2Sec" and "It counts for %s each time." or "It lasts %s.", lasts)
	end
	if calc.fullAfter then note("It is full after about %gs of attacking.", calc.fullAfter) end
	if calc.average and not calc.shares and not calc.curve and not said:find("on average", 1, true) then note("You keep about %s on average.", times(calc.average)) end
	if calc.burst then note("Each Warcry gives %s.", number(calc.burst)) end
	if calc.loseAtMax then note("Reaching the maximum removes these charges.") end
	return tiles, notes
end
-- Puts the numbers next to each other, on as many lines as they need
function M.Tiles(list, tiles, width)
	local placed, left = { }, 0
	local function finish()
		local shown = placed
		if #shown > 0 then t_insert(list, { height = 38, draw = function(x, y)
			for _, tile in ipairs(shown) do
				if tile.sign then text(x + tile.x - 18, y + 1, 18, muted .. tile.sign) end
				text(x + tile.x, y, 18, "^7" .. tile[1])
				text(x + tile.x, y + 19, 14, muted .. tile[2])
			end
		end }) end
		placed, left = { }, 0
	end
	for _, tile in ipairs(tiles) do
		local size = m_max(DrawStringWidth(18, "VAR", tile[1]), DrawStringWidth(14, "VAR", tile[2]))
		local gap = #placed == 0 and not tile[3] and 0 or tile[3] and 30 or 26
		if left + gap + size > width then finish(); gap = tile[3] and 18 or 0 end
		t_insert(placed, { tile[1], tile[2], sign = tile[3], x = left + gap })
		left = left + gap + size
	end
	finish()
end

-- How many attacks a pack takes when each hit kills
function M.Pack(size, perHit)
	size, perHit = m_floor(size or 0), m_max(1, m_floor(perHit or 1))
	if size < 1 then return "No packs, so PoB counts no kills" end
	local attacks = math.ceil(size / perHit)
	return fmt("%d attack%s for one pack", attacks, attacks == 1 and "" or "s")
end

-- From which share of the time an effect counts
function M.Limit(percent, x, y, w)
	percent = m_max(0, m_min(100, percent or 100))
	local mark = m_floor(w * percent / 100)
	box(colours.grid, x, y, mark, 12)
	box(colours.counts, x + mark, y, w - mark, 12)
	box("^7", m_min(x + w - 2, x + mark), y - 2, 2, 18)
	local label = fmt("%g%%", percent)
	local size = DrawStringWidth(14, "VAR", label)
	local left = m_max(x, m_min(x + w - size, x + mark - size / 2))
	text(left, y + 18, 14, "^7" .. label)
	if left > x + 60 then text(x, y + 18, 14, muted .. "Left out") end
	if left + size < x + w - 60 then text(x + w, y + 18, 14, muted .. "Counted", "RIGHT_X") end
end

-- Draws a list of rows and charts below each other
local gap = 4
function M.Draw(list, x, y, w)
	for _, chart in ipairs(list) do
		chart.draw(x, y, w)
		y = y + chart.height + gap
	end
end
function M.Height(list)
	local height = 0
	for _, chart in ipairs(list) do height = height + chart.height + gap end
	return height
end

-- The rows and charts of a card for this width. `edit` is only there when you can change
-- the amount: `amount` gives the number that is filled in, `stale` if it is another one, and
-- `least` keeps room for the field on the right.
function M.Of(row, width, edit)
	local list, calc = { }, row.calculation
	edit = edit or { }
	for index, gain in ipairs(row.gains or { }) do
		if gain.change and gain.text then gainRows(list, row, gain, edit.stale, index == 1)
		-- An unlimited result has no bars
		elseif gain.text then t_insert(list, line(gain.text .. (not row.active and row.gainSuffix or ""), row.active and colours.gain or colours.missed, 18)) end
	end
	if #list > 0 then t_insert(list, space(2)) end
	if row.flasks then
		-- Full bars show nothing
		local whole = { }
		for _, flask in ipairs(row.flasks) do
			if flask.share < 0.995 then t_insert(list, M.Row(flask.name, fmt("%.0fs of %.0fs", flask.time, row.total), flaskPaint(flask, row.total, 12))) else t_insert(whole, flask.name) end
		end
		-- When all of them do, the first sentence already says so
		if whole[1] and #whole < #row.flasks then M.Lines(list, "The whole fight: " .. table.concat(whole, ", "), width, muted) end
		if list[#list] and list[#list].height == 2 then table.remove(list) end
		M.Align(list, width)
		return list
	end
	-- How much of the time you have it, if the rule worked that out
	local share = row.about and row.about.share and row.about.share / 100
	local edited, maximum = row.edited or row.manual, row.maximum or row.atMost
	if edit.amount then
		list.field = #list + 1
		t_insert(list, M.Row("In your fights", "", maximum and M.Amount(edit.amount, maximum) or function() end))
	elseif row.percent and row.amount and row.amount > 0 and maximum then
		t_insert(list, M.Row("Strength", fmt("%s%% of %s%%", number(row.amount), number(maximum)), M.Amount(row.amount, maximum)))
	end
	-- With the same number nearly all of the time there is nothing to compare
	if calc and calc.shares and calc.retained and calc.retained == row.amount and not edited and m_max(unpack(calc.shares)) < 0.95 then
		t_insert(list, { height = 106, draw = function(x, y, w)
			caption(x, y, w, "Time at each number", fmt("^7PoB counts %g, your average is %.1f", calc.retained, calc.average))
			M.Columns(calc, m_max(0.01, unpack(calc.shares)), x, y + 16, w, 86)
		end })
	elseif share and share < 0.995 and not edited and (row.percent or not row.amountVar) then
		local from = row.countsFrom
		t_insert(list, M.Row("Active", fmt("%.0f%%", share * 100), filled(share), from and fmt(row.about.averaged and "From %.0f%% PoB counts it" or "From %.0f%% PoB counts it all the time", from * 100)
			or row.active and not row.about.averaged and "PoB counts it all the time" or nil, from))
	end
	if calc and calc.curve and row.maximum and not edited then t_insert(list, M.RageLine(calc, row.maximum)) end
	local monsters = not row.active and not edited and (calc and calc.monsters or row.about and row.about.data and row.about.data.monsters)
	-- Three equal bars show nothing. The reason already says that they all die in one hit
	if monsters and (monsters.helpsFrom or monsters[3].time > monsters[1].time) then
		list.monsters = true
		for _, monster in ipairs(M.Monsters(monsters)) do t_insert(list, monster) end
	end
	if row.life then t_insert(list, lifeBar(row.life)) end
	if list[#list] and list[#list].height == 2 then table.remove(list) end
	M.Align(list, width, edit.amount and edit.least)
	return list
end

return M
