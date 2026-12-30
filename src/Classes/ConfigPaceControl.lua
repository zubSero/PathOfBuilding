-- Path of Building
--
-- Read-only charts of the combat estimate behind an activity. Every number was
-- stored by the scan; drawing and hovering never start a calculation.
local m_floor, m_max, m_min = math.floor, math.max, math.min
local t_insert = table.insert
local fmt = string.format
local charts = require("Modules.ConfigEffectChart")
local model = require("Modules.ConfigAutoModel")
local PaceControl = newClass("ConfigPaceControl", "Control", "TooltipHost")

-- Chart colours checked for colour blindness and contrast on the popup background.
local fightColour, travelColour, idleColour = charts.counts, "^x3987E5", charts.idle
local title, muted = "^xE9C686", "^xB3BABF"

local function box(colour, x, y, w, h)
	SetDrawColor(colour)
	DrawImage(nil, x, y, w, h)
end
local function text(x, y, size, label, align)
	SetDrawColor(1, 1, 1)
	DrawString(x, y, align or "LEFT", size, "VAR", label)
end
local function seconds(value)
	return fmt(value < 1 and "%.2fs" or "%.1fs", value)
end
local function count(value)
	return formatNumSep(fmt(value < 100 and value % 1 ~= 0 and "%.1f" or "%.0f", value))
end

-- `pace` and `charges` come from the setup summary of the scan. `during` has charts of what
-- comes and goes in a boss fight, on the same time scale as its life.
function PaceControl:ConfigPaceControl(anchor, rect, pace, charges, target, during)
	self:Control(anchor, rect)
	self:TooltipHost()
	self.pace, self.charges, self.target, self.during = pace, charges, target, during
	return self
end

function PaceControl:Zone(x, y, w, h, ...)
	local cursorX, cursorY = GetCursorPos()
	if cursorX >= x and cursorX < x + w and cursorY >= y and cursorY < y + h then
		self.hover = { x = x, y = y, w = w, h = h, lines = { ... } }
		return cursorX
	end
end

-- One cycle: kill the pack, then travel to the next.
function PaceControl:DrawCycle(x, y, w)
	local pace = self.pace
	local total = pace.killTime + pace.travel
	text(x, y, 16, title .. "One pack, then the next")
	local legend = x + w - 150
	box(fightColour, legend, y + 3, 10, 10)
	text(legend + 15, y, 14, "^7Killing")
	box(travelColour, legend + 78, y + 3, 10, 10)
	text(legend + 93, y, 14, "^7Travelling")
	local barY, fight = y + 24, m_max(2, m_floor(w * pace.fighting))
	local function part(px, pw, colour, value, ...)
		box(colour, px, barY, pw, 26)
		local label = seconds(value)
		if DrawStringWidth(16, "VAR", label) + 14 < pw then text(px + 7, barY + 5, 16, "^x000000" .. label) end
		self:Zone(px, barY, m_max(pw, 6), 26, ...)
	end
	part(x, fight, fightColour, pace.killTime, "Killing: " .. seconds(pace.killTime),
		fmt("%s monsters, %s hit at a time%s.", count(pace.packSize), count(pace.perHit), pace.count > 1 and fmt(" by each of your %d attackers", pace.count) or ""),
		fmt("%s times %s to hit the whole pack.", count(pace.volleys), seconds(pace.volleyTime)))
	part(x + fight + 2, m_max(0, w - fight - 2), travelColour, pace.travel, "Travelling: " .. seconds(pace.travel),
		"From your last attack on one pack to the first on the next.")
	text(x, barY + 30, 14, muted .. "0s")
	text(x + w, barY + 30, 14, muted .. seconds(total), "RIGHT_X")
end

-- The life of the boss over time. It stays level in the phases in which you can't hit it.
function PaceControl:DrawBossFight(x, y, w)
	local pace = self.pace
	local parts = pace.phases + 1
	local attack, total = pace.bossTime / parts, pace.bossTime + pace.phases * pace.phaseTime
	text(x, y, 16, title .. "Life of the boss")
	local top, h = y + 26, 60
	local function legend(right, colour, label)
		local size = DrawStringWidth(14, "VAR", label)
		text(right - size, y, 14, "^7" .. label)
		box(colour, right - size - 15, y + 3, 10, 10)
		return right - size - 32
	end
	local next = pace.phases > 0 and legend(x + w, idleColour, "You can't hit it") or x + w
	legend(next, fightColour, "Attacking")
	local function at(time) return m_floor(x + w * time / total) end
	local function level(life) return top + h * (1 - life) end
	for part = 1, parts do
		local start = (part - 1) * (attack + pace.phaseTime)
		local from, to = 1 - (part - 1) / parts, 1 - part / parts
		local x1, x2 = at(start), m_max(at(start) + 1, at(start + attack))
		SetDrawColor(fightColour)
		DrawImageQuad(nil, x1, level(from), x2, level(to), x2, top + h, x1, top + h)
		self:Zone(x1, top, m_max(6, x2 - x1), h, "Attacking: " .. seconds(attack), fmt("From %.0f%% to %.0f%% of its life.", from * 100, to * 100),
			fmt("%s life, and you deal %s damage per second.", count(pace.life), count(pace.dps)))
		if part < parts then
			local x3 = at(start + attack + pace.phaseTime)
			box(idleColour, x2 + 1, level(to), x3 - x2 - 2, h * to)
			local label = seconds(pace.phaseTime)
			if DrawStringWidth(14, "VAR", label) + 8 < x3 - x2 then
				text((x2 + x3) / 2, level(to) - 16, 14, fmt("^7%.0f%%", to * 100), "CENTER_X")
			end
			self:Zone(x2 + 1, top, x3 - x2 - 2, h, "You can't hit it: " .. seconds(pace.phaseTime),
				"The boss leaves or can't be damaged. Charges and buffs can run out here.", "PoB assumes the number and length of these pauses.")
		end
	end
	box(charts.grid, x, top + h, w, 1)
	text(x, top + h + 4, 14, muted .. "0s")
	text(x + w, top + h + 4, 14, muted .. seconds(total), "RIGHT_X")
end

-- Horizontal bars on one scale, with the value that counts highlighted.
function PaceControl:DrawBars(x, y, w, bars)
	local longest = 0.001
	for _, bar in ipairs(bars) do longest = m_max(longest, bar.value) end
	for i, bar in ipairs(bars) do
		local by, size = y + (i - 1) * 40, m_max(2, m_floor((w - 60) * bar.value / longest))
		text(x, by, 14, "^7" .. bar.name)
		box(bar.colour or idleColour, x, by + 18, size, 14)
		text(x + size + 6, by + 18, 14, "^7" .. (bar.value < 0.01 and "<0.01s" or seconds(bar.value)))
		self:Zone(x, by, w, 36, unpack(bar))
	end
end

function PaceControl:DrawTravel(x, y, w)
	local pace, mover, blink = self.pace, self.pace.mover, self.pace.blink
	text(x, y, 16, title .. fmt("Reaching the next pack, %s metres away", count(pace.distance)))
	local bars = { { name = "Walking", value = pace.walkTime, fmt("Walking: %.1f metres per second", pace.walkSpeed),
		"How fast you run, with your boots, passives and buffs." } }
	if mover then
		t_insert(bars, { name = mover.name, value = pace.moveTime, fmt("%s: %.1f metres per second", mover.name, mover.range / mover.time),
			fmt("%.1f metres every %s.", mover.range, seconds(mover.time)) })
	end
	if blink then
		t_insert(bars, { name = (mover and mover.name or "Walking") .. " and " .. blink.name, value = pace.travel,
			fmt("%s: %.1f metres", blink.name, blink.range), fmt("Cooldown %s. Used on %.0f%% of the trips.", seconds(blink.cooldown), blink.uses * 100) })
	end
	bars[#bars].colour = travelColour
	self:DrawBars(x, y + 26, w, bars)
end

-- A monster takes one action, or longer when its life outlasts the hit.
function PaceControl:DrawMonsters(x, y, w)
	local pace = self.pace
	local action = pace.speed > 0 and 1 / pace.speed or 0
	text(x, y, 16, title .. "How long monsters live")
	local monsters, dies = model.Policy.Monsters(pace), "Normal monsters survive a hit."
	if action == 0 then
		dies = nil
	elseif monsters[3].time == monsters[1].time then
		monsters, dies = { monsters[3] }, "Even rare monsters die in one hit."
	elseif monsters[2].time == monsters[1].time then
		dies = "Normal and magic monsters die in one hit."
	elseif monsters[1].time <= action then
		dies = "Only normal monsters die in one hit."
	end
	charts.Monsters(monsters, x, y + 26, w, function(zx, zy, zw, zh, monster)
		self:Zone(zx, zy, zw, zh, fmt("%s monster: %s life", monster.name, count(monster.life)),
			fmt("You deal %s damage per second, before extra buffs.", count(pace.dps)), "Modifiers of magic and rare monsters are not counted.")
	end)
	y = y + 34 + #monsters * 18
	text(x, y, 14, muted .. (dies and fmt("You hit once every %s.", seconds(action)) or "Your skill deals damage without hits."))
	if dies then text(x, y + 18, 14, muted .. dies) end
end

-- Share of the fight spent at each number of charges.
function PaceControl:DrawCharges(x, y, w, h)
	local columns = false
	for _, charge in ipairs(self.charges) do columns = columns or charge.calculation.shares end
	text(x, y, 16, title .. "Charges you have" .. muted .. (not columns and "" or self.pace.tier and "  (taller = more of the time you attack)" or "  (taller = more of the time)"))
	if #self.charges == 0 then
		text(x, y + 28, 14, muted .. "Your build gains no Charges here.")
		return
	end
	local slot = m_floor(w / #self.charges)
	local top, bottom = y + 52, y + h - 18
	for index, charge in ipairs(self.charges) do
		local sx = x + (index - 1) * slot
		local calc = charge.calculation
		-- Three kinds of charges leave room for one short title each
		text(sx, y + 20, 14, fmt("^7%s: %d", charge.name, calc.retained))
		text(sx, y + 36, 14, fmt("%saverage %.1f", muted, calc.average))
		if not calc.shares then
			charts.Meter(calc.retained, charge.maximum, sx, top, slot - 14)
		else charts.Columns(calc, 1, sx, top, slot - 14, bottom - top + 18, function(zx, zy, zw, zh, amount, share)
			self:Zone(zx, zy, zw, zh, fmt("%d %s: %.0f%% of the time", amount, charge.name, share * 100),
				fmt("%s Charges last %gs.", calc.rate > 1 and fmt("%.1f gains per second.", calc.rate) or fmt("One gain every %s.", seconds(1 / calc.rate)), calc.duration),
				fmt("You have a different number at each moment. PoB needs one, so it uses the average: %d.", calc.retained))
		end) end
	end
end

function PaceControl:DrawNumbers(x, y, w)
	local pace = self.pace
	text(x, y, 16, title .. "Numbers used")
	local rows = { { "Enemy hits at you", fmt("%.1f/s", pace.incoming), "Assumed" } }
	if pace.tier then
		rows = {
			{ "Average boss life (level " .. pace.enemyLevel .. ")", count(pace.life), "Assumed" },
			{ "Your damage per second", count(pace.dps), "Your build" },
			{ "Time you can't hit the boss", pace.phases .. " x " .. pace.phaseTime .. "s", "Assumed" },
			{ "Enemy hits at you", fmt("%.1f/s", pace.incoming), "Assumed" },
			{ "Boss hits you can't block", fmt("%.0f%%", pace.unblockable * 100), pace.tier == "Boss" and "Assumed" or "Boss skills" },
		}
	elseif pace.killTime then
		rows = {
			{ "Normal monster life (level " .. pace.enemyLevel .. ")", count(pace.life), "Game data" },
			{ "Damage before extra buffs", count(pace.dps), "Your build" },
			{ "Hits per second before them", fmt("%.2f", pace.speed), "Your build" },
			{ "Your movement speed", fmt("%.1f m/s", pace.walkSpeed), "Your build" },
			{ "Monsters in a pack", count(pace.packSize), "Assumed" },
			{ "Monsters hit by each attack", count(pace.perHit), "Assumed" },
			{ "Enemy hits at you", fmt("%.1f/s", pace.incoming), "Assumed" },
		}
	end
	for i, row in ipairs(rows) do
		local ry = y + 6 + i * 18
		text(x, ry, 14, "^7" .. row[1])
		text(x + w - 92, ry, 14, "^7" .. row[2], "RIGHT_X")
		text(x + w, ry, 14, muted .. row[3], "RIGHT_X")
	end
	if pace.killTime then
		self:Zone(x, y + 6 + 7 * 18, w, 18, fmt("%.1f enemy hits per second on average", pace.incoming),
			"Enemies attack while you fight and during the last half of each trip.")
	elseif pace.tier then
		self:Zone(x, y + 6 + 18, w, 18, "Average life of a few bosses of this type",
			pace.tier == "Uber" and "Your damage already counts that Uber bosses take less damage." or nil)
		self:Zone(x, y + 6 + 5 * 18, w, 18, "Hits you can't block or suppress",
			pace.tier == "Boss" and "PoB has no skill list for map bosses." or "Counted from the skills of these bosses, by how often they use each.")
	end
end

function PaceControl:Draw(viewPort)
	local x, y = self:GetPos()
	local w = self:GetSize()
	local pace, half = self.pace, m_floor((w - 30) / 2)
	self.hover = nil
	if pace.killTime then
		text(x, y, 24, fmt("^7%.1f kills per second", pace.killRate))
		text(x, y + 28, 14, muted .. fmt("You attack the next pack %s after the last one dies: %s monsters every %s.", seconds(pace.travel),
			count(pace.packSize), seconds(pace.killTime + pace.travel)))
		self:DrawCycle(x, y + 58, w)
		self:DrawTravel(x, y + 142, half)
		self:DrawMonsters(x + half + 30, y + 142, half)
		y = y + 312
	elseif not pace.tier then
		text(x, y, 24, "^7No kills assumed")
		text(x, y + 28, 14, muted .. (not pace.packSize and "This setup uses a regular enemy instead of a boss, so effects that need a kill are off."
			or pace.packSize == 0 and "Combat pace has no monsters in a pack." or "This setup deals no damage."))
		y = y + 58
	else
		text(x, y, 24, "^7" .. (pace.bossTime and fmt("%s: about %s", self.target, seconds(pace.bossTime + pace.phases * pace.phaseTime)) or self.target))
		local parts = pace.bossTime and fmt("%s of attacking", seconds(pace.bossTime)) .. (pace.phases > 0 and fmt(" and %d phases of %ds.", pace.phases, pace.phaseTime) or ".") or "This setup deals no damage."
		text(x, y + 28, 14, muted .. parts)
		y = y + 58
		if pace.bossTime then
			self:DrawBossFight(x, y, w)
			charts.Draw(self.during, x, y + 116, w)
			y = y + 128 + charts.Height(self.during)
		end
	end
	if pace.killTime or #self.charges > 0 then
		self:DrawCharges(x, y, half, 152)
		self:DrawNumbers(x + half + 30, y, half)
	else
		self:DrawNumbers(x, y, w)
	end
	local hover = self.hover
	if hover then
		self.tooltip:Clear()
		for i, line in ipairs(hover.lines) do self.tooltip:AddLine(i == 1 and 16 or 14, "^7" .. line) end
		SetDrawLayer(nil, 100)
		self.tooltip:Draw(hover.x, hover.y, hover.w, hover.h, viewPort)
		SetDrawLayer(nil, 0)
	end
end
