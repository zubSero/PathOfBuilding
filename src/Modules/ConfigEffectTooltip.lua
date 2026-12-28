-- Path of Building
--
-- Explain the current result of an effect and where it comes from.
-- Read the last scan's inputs only when they still describe the current setup.
local M = { }
local fmt = string.format
local gold, teal, amber, muted = "^xE9C686", "^x87DAC2", "^xEDBE74", "^xB3BABF"
local function number(n)
	return tostring(formatRound(n, 2))
end

-- An estimate does not need decimals once it is large.
local function times(n)
	return fmt(n < 10 and n % 1 >= 0.05 and "%.1f" or "%.0f", n)
end
local function often(events)
	local count = times(events.expected)
	return fmt("%s %s in %ss", count, count == "1" and "time" or "times", number(events.seconds))
end

-- What the amount of this effect counts, if its name says so.
local units = { charges = true, stacks = true, stages = true, corpses = true }
local function unitOf(row)
	local unit = row.var == "buffFortification" and "stacks" or (row.title:match("(%a+)$") or ""):lower()
	return units[unit] and unit
end

-- Ask the open question itself when the scan has one that fits on a card.
local function question(row)
	for text in (row.reason or ""):gmatch("[^\n]+") do
		if text:match("%?$") and #text <= 44 then return text end
	end
	if row.amountVar then return unitOf(row) and "PoB can't tell. How many do you keep?" or "PoB can't tell. Enter your number." end
	return "PoB can't tell. Is it active in your fights?"
end

local function omission(row, set)
	local info, calc, events = row.info, row.calculation, row.events
	if row.noImpact then
		return "On, but your results stay the same", "This setting is on, but PoB's results are the same without it. Your build may not use it, or its benefit is already capped."
	end
	if row.killToggle and not row.killed then return "\"You've Killed Recently\" is off", "Killed Recently is off in this setup. This source requires a kill." end
	if row.edited and not row.configured then return "Turned off by you", "You turned this off. Use automatic to let PoB check it again." end
	if row.var == "conditionKilledRecently" and not row.configured and set.autoActivity == "boss" then
		return "A boss fight has no kills", "Boss fight assumes no kills. Turn this on if the boss brings other enemies."
	end
	if row.bonus and not row.configured then
		return question(row), "Your build has a bonus that only works while this is true, but PoB found nothing that makes it true. Turn it on if it is true in your fights."
	end
	local late = calc and calc.monsterHits or tonumber(((row.reason or ""):match("A monster only takes about ([%d.]+) of your hits")))
	if late and not row.configured then
		return "Monsters die before it helps", fmt("A monster only takes about %.1f of your hits, so this effect comes too late to help.", late)
	end
	local rare = events and events.expected < events.threshold
	if row.other and not row.configured and not rare then
		if row.reason and row.reason:match("^Only true for part of the fight") then return "Only true for part of the fight", row.reason end
		if row.reason then return question(row), (row.reason:gsub("Combat assumption: ", "")) end
		return "Only on in your manual setup", "PoB found nothing in your build that causes this, so this setup leaves it out."
	end
	if row.configured then return "On, but PoB can't apply it", "The setting is on, but PoB applies no effect. Check its requirements in All settings." end
	if row.saved then return "Not counted in the saved setup", "The saved setup leaves this out. Update setup checks it against the current build." end
	if row.noKills then return "Needs a kill, a boss fight has none", "Boss fight assumes no kills, so this on-kill effect is off." end
	if info and info.ask then return "You asked to confirm estimates", "Your scan preferences require confirmation before using estimates." end
	if row.var == "buffFortification" and #row.sources > 0 then
		-- https://poedb.tw/us/Fortify  https://poedb.tw/us/Overheat_Support
		if row.spentBy then return "Overheat uses these up. How many do you keep?", fmt("%s uses up your Fortification with Overheat. Enter how much you keep between uses.", row.spentBy) end
		return "PoB can't tell. How many do you keep?", "Harder hits give more Fortification, but the game does not say how much. Enter the number you see on the buff in game."
	end
	if calc and calc.resource then
		if calc.paidByShield then return "Energy Shield may pay the Mana cost", "Energy Shield can pay this cost, so the mana spent is uncertain." end
		if not calc.amount then return "PoB can't tell how often you use it", "PoB cannot tell how often you use this secondary skill." end
		if calc.amount < calc.threshold then return "Costs too little to trigger it", "The estimated spending falls short of the support's threshold." end
	end
	if calc and calc.cooldown and calc.window and calc.cooldown > calc.window then
		return fmt("Its %ss cooldown is too long", number(calc.cooldown)), fmt("The %ss cooldown exceeds the %gs window for regular use.", number(calc.cooldown), calc.window)
	end
	if calc and calc.consumes then return "Your build can use up these charges", "Your build can spend or lose these charges. Confirm the number you keep." end
	if calc and calc.spending then return "Your build can use up this Rage", "Your build can spend Rage. Confirm the amount you keep." end
	if calc and calc.frequent == false then return "Rage runs out between gains", "Gains are too far apart to assume that Rage stays up." end
	if calc and calc.critOnly then return "Only your critical hits give this", "The estimate depends on critical hits. Confirm the effect you maintain." end
	if calc and calc.average and calc.retained < 1 then
		return fmt("Only %.1f on average", calc.average), fmt("You would keep only %.1f %s on average.", calc.average, calc.unit or "charges")
	end
	if rare then
		local unit = calc and calc.crits and "gains" or "applications"
		return fmt("Only %s, needs %g", often(events), events.threshold), fmt("Auto-configure requires %g expected %s.", events.threshold, unit),
			fmt("%s expected %s in %ss. Needs %g.", number(events.expected), unit, number(events.seconds), events.threshold)
	end
	if info and info.missing then return "Possible, but PoB can't confirm it", "A possible source exists, but PoB could not verify it for this build." end
	if row.activity then return row.amountVar and not row.percent and "PoB can't tell how many you keep" or "PoB can't tell how often it is active", "PoB found a source, but can't tell how often it is active in this kind of fight." end
	return "Not checked", "This effect is off. Choose Mapping or Boss fight to check it."
end

-- What an effect that is left out would add, for a certain amount if it has one.
function M.Missed(row)
	-- Without an amount PoB uses the maximum
	local amount = type(row.on) == "number" and row.on or row.amountVar and not row.percent and row.maximum
	if not amount then return row.gain .. " if active" end
	local unit = unitOf(row)
	return row.gain .. (unit and fmt(" with %g %s", amount, amount == 1 and unit:sub(1, -2) or unit) or fmt(" at %g", amount))
end

-- What an estimate relies on, by the scan's own explanation. The first match wins.
local assumptions = {
	{ "about ([%d.]+) on average", "About %s on average" }, { "([%d.]+) applications/s", "Applied about %s times per second" },
	{ "([%d.]+) mana/s spent", "You spend about %s Mana per second" }, { "About ([%d.]+ events in [%d.]+) seconds", "Happens about %ss" },
	{ "Calculated spell suppression chance%.\nChance ([%d.]+)%%", "You suppress %s%% of spells" },
	{ "so there are corpses", "Your last kills leave corpses" }, { "Assumes regular use", "Assumes you use it regularly" },
	{ "Buildup from your source", "Builds up during the fight" }, { "You keep hitting", "Assumes you keep hitting" },
	{ "Keep channelling", "Assumes you keep channelling" }, { "enemy your Brand marks", "Assumes you hit the Branded enemy" },
	{ "Stay still", "Assumes you stand still" }, { "The source keeps applying", "Assumes you keep using it" },
	{ "You cast these spells", "Assumes you keep casting" }, { "You use this skill window", "Assumes you use it regularly" },
	{ "Keep using the supported skill", "Assumes you keep using it" },
	{ "Selected friendly spectre", "Your Spectre provides this" }, { "Selected friendly minion", "Your Minion provides this" },
}

-- Why a setting that the scan filled in is on, in the fewest words that prove it.
local function basis(row)
	local reason = (row.info and row.info.reason or "") .. "\n" .. (row.reason or "")
	local attack, spell = reason:match("Incoming attack block: ([%d.]+)%%, spell block: ([%d.]+)%%")
	if attack then return fmt("You block %s%% of attacks, %s%% of spells", attack, spell) end
	local fact = reason:match("Active about [%d.]+%% of the time") or reason:match("Your lowest count stays around %d+")
	if fact then return fact end
	-- How often you hit does not say why these two are on
	if reason:find("Your first hit on an enemy is on full Life", 1, true) then return "Your first hit on each enemy does this" end
	local pool = reason:match("leeches ([%a ]+)%.\n") or reason:match("Your ([%a ]+) isn't full while")
	if pool then return "Your " .. pool .. " isn't full" end
	if row.atMinimum then return fmt("Your minimum is %g", row.minimum) end
	local calc = row.calculation
	local average = calc and calc.average
	if row.var == "multiplierRage" and calc and calc.rate and calc.rate > 0 then return fmt("Gains %s Rage per second", times(calc.rate)) end
	if average then return fmt("About %.1f on average", average) end
	if row.events then return "Happens about " .. often(row.events) end
	for _, assumption in ipairs(assumptions) do
		local value = reason:match(assumption[1])
		if value then return (fmt(assumption[2], (value:gsub(" events", " times")))) end
	end
	return "Set by Auto-configure"
end

-- An effect that no single item, passive or skill provides.
local origins = { conditionBeenHitRecently = "enemy hits", conditionBeenHitByAttackRecently = "enemy hits", multiplierBeenHitRecently = "enemy hits",
	conditionBlockedRecently = "your block chance", conditionSuppressedRecently = "your spell suppression", conditionKilledRecently = "your kills",
	multiplierNearbyCorpse = "your kills" }
function M.Source(row)
	local first = row.sources[1]
	if first then
		local more = #row.sources > 1 and " and " .. (#row.sources - 1) .. " more" or ""
		return (row.bonus and not row.active and "Used by " or "From ") .. StripEscapes(first.name):gsub("%s+", " "), more
	end
	local ally = (row.reason or ""):match("Selected friendly %a+: ([^\n]+)%.")
	if ally then return "From " .. ally, "" end
	if row.unknown or not row.active and not row.reason then return "No source found in your build", "" end
	return row.active and "From " .. (origins[row.var] or "your build") or "Depends on your fight", ""
end

function M.Describe(row, set, summary)
	local info = summary[row.var] or summary[row.amountVar]
	-- Champion's Intimidate has a setting of its own for the same effect
	if row.var == "conditionEnemyIntimidated" and not row.active and (not info or info.missing) then
		info = summary.conditionChampionIntimidate or info
	end
	row.info = info
	row.events = info and info.events
	row.calculation = info and info.calculation
	row.activity = set.autoActivity == "maps" and "Mapping" or set.autoActivity == "boss" and "Boss fight" or nil
	row.estimated = info and info.status == "Estimated" and row.configured and not row.atMinimum
	local first = row.sources[1]
	if first and first.condition == "KilledRecently" then
		row.noKills = not row.active and set.autoActivity == "boss"
		for _, source in ipairs(row.sources) do
			if source.condition ~= "KilledRecently" then row.noKills = false break end
		end
		row.killed = set.input.conditionKilledRecently
		if row.killToggle and not row.killed then row.events, row.calculation = nil, nil end
		row.kills = summary.conditionKilledRecently and summary.conditionKilledRecently.events
	end
	row.overCap = row.maximum and ((row.requested or 0) > row.maximum or (row.amount or 0) > row.maximum)
	row.unknown = row.configured and #row.sources == 0 and not row.reason and not row.calculation and (row.amountVar or row.var:match("^buff") or info and info.missing)
	if not row.active then
		local reason, why, comparison = omission(row, set)
		row.why, row.omission = why, comparison or why
		if row.activity or row.configured then row.trigger = reason end
	end
	if not row.trigger then
		row.trigger = not row.active and "Not always active" or not row.configured and "PoB knows this from your build"
			or row.activity and not row.edited and basis(row) or ""
	end
	row.trigger = row.trigger:gsub("^%l", string.upper)
	row.badge = row.overCap and "Above the maximum" or row.edited and "Set by you" or row.estimated and "Estimated" or row.manual and row.configured and "Set by you" or ""
	-- Reserve the warning colour for something the player should check.
	-- An edit is only information.
	row.attention = row.noImpact and (row.manual or row.edited) or row.overCap or row.custom or row.unknown
end

local function explainEstimate(row, line)
	local calc, events = row.calculation, row.events
	if not calc then
		if events and not row.active then
			line(fmt("About %s applications in %ss.", number(events.expected), number(events.seconds)))
		end
		return
	end
	if calc.crits and events then
		line(fmt("%s crits in %gs x %g%% = %s expected gains.", number(calc.crits), events.seconds, calc.chance, number(events.expected)))
	elseif calc.resource then
		if calc.amount then
			line(fmt("About %s %s spent in %gs. Needs %g.", number(calc.amount), calc.resource, calc.window, calc.threshold))
		else
			line(fmt("Spend %g %s on %s to gain the buff.", calc.threshold, calc.resource, calc.skill))
		end
	elseif row.var == "multiplierRage" then
		if calc.perHit > 0 then
			line(fmt("%s eligible hits/s, up to one gain every %gs.", number(calc.hits), calc.interval))
		end
		if calc.regen > 0 then line(fmt("Includes %s Rage/s from regeneration.", number(calc.regen))) end
		local total = calc.minimum + calc.rate * calc.seconds
		local start = calc.minimum > 0 and (number(calc.minimum) .. " + ") or ""
		if calc.fullAfter then
			line(fmt("Gains %s Rage/s. Full after about %gs of attacking.", number(calc.rate), calc.fullAfter))
			return
		elseif calc.average then
			line(fmt("Gains %s Rage/s. About %s on average while you attack.", number(calc.rate), number(calc.average)))
			return
		elseif calc.regen == 0 and calc.perHit > 0 then
			line(fmt("%s%s Rage x %s gains/s x %gs = %s Rage.", start, number(calc.perHit), number(math.min(calc.hits, 1 / calc.interval)), calc.seconds, number(total)))
		else
			line(fmt("%s%s Rage/s x %gs = %s Rage.", start, number(calc.rate), calc.seconds, number(total)))
		end
		if row.maximum and total > row.maximum then
			line(fmt("Capped at %g Rage.", row.maximum))
		elseif total % 1 ~= 0 and total >= 1 then
			line(fmt("Rounded down to %g Rage.", math.floor(total + 1e-8)))
		end
	elseif calc.unit then
		line(fmt(calc.rate >= 1 and "About %s gains per second." or "About one gain every %ss.", number(calc.rate >= 1 and calc.rate or 1 / calc.rate)))
		line(fmt("About %.1f %s on average.", calc.average, calc.unit))
	elseif calc.retained then
		if calc.onBlock and calc.blocks and calc.rate == calc.blocks * calc.onBlock then
			line(fmt("%s blocks/s x %g%% chance.", number(calc.blocks), calc.onBlock * 100))
		end
		if calc.rate > 0 then
			local gain = calc.rate > 1 and fmt("About %s gains per second.", number(calc.rate)) or fmt("About one gain every %.1fs.", 1 / calc.rate)
			line(fmt("%s Charges last %gs.", gain, calc.duration))
		end
		if calc.burst then line(fmt("The warcry grants %g per use.", calc.burst)) end
		if calc.loseAtMax then line("Reaching the maximum removes these charges.") end
		if row.active and row.estimated and not row.edited then
			line(calc.average and fmt("About %.1f charges on average.", calc.average) or fmt("PoB expects to keep %g charges.", calc.retained))
		end
	elseif calc.effect then
		if calc.damage and calc.threshold then
			line(fmt("%s damage against an ailment threshold of %s.", formatNumSep(fmt("%.0f", calc.damage)), formatNumSep(fmt("%.0f", calc.threshold))))
		end
		local raw = calc.unclamped
		if row.maximum and raw and raw > row.maximum and calc.effect == row.maximum then
			line(fmt("%s%% %s effect, capped at %g%%.", number(raw), row.name, calc.effect))
		elseif raw and raw > calc.effect and number(raw) ~= number(calc.effect) then
			line(fmt("%s%% %s effect, rounded down to %g%%.", number(raw), row.name, calc.effect))
		elseif raw and raw < calc.effect then
			line(fmt("The minimum raises %s to %g%%.", row.name, calc.effect))
		else
			line(fmt("Estimated %s effect is %g%%.", row.name, calc.effect))
		end
		if events then line(fmt("About %s applications in %ss.", number(events.expected), number(events.seconds))) end
	end
end

local function explainResult(row, line)
	local first = row.sources[1]
	if row.exposure then
		if row.configExposure and row.baseExposure and row.baseExposure < row.configExposure then
			line(fmt("The strongest Exposure wins. The configured %g%% does not stack with %g%%.", row.configExposure, row.baseExposure))
		end
		line(fmt("PoB applies %g%% to the enemy's %s.", row.exposure, row.name:gsub(" Exposure$", " Resistance")))
	elseif row.active and first and first.condition == "KilledRecently" and row.killed and not row.amountVar and not row.configured then
		if row.kills then
			line(fmt("Mapping assumes %s kills in %gs.", number(row.kills.expected), row.kills.seconds))
		end
		line("Killed Recently activates this effect in PoB.")
		if row.events and row.events.expected < row.events.threshold then
			line(fmt("About %s activations in %gs. Uptime can vary.", number(row.events.expected), row.events.seconds), amber)
		end
	elseif row.active and not row.configured then
		line("PoB counts this on its own, even with its setting off. It can't show how much this effect adds.")
	elseif row.active and row.percent and (row.manual or row.edited) and row.requested then
		line(fmt("The configured effect is %g%%.", row.requested))
		if first and first.trigger and first.trigger:find("chance when you hit", 1, true) then
			line("The chance when you hit controls how often it applies.")
		end
	end
	if row.unmeasured and row.configured then line(row.unmeasured) end
	if row.custom then
		line("Check the custom group before comparing builds.", amber)
	elseif row.active and row.unknown then
		line("The setting is on. PoB found no matching source in this build.", amber)
	elseif row.active and (row.manual or row.edited) and row.amountVar and not row.requested then
		line(row.percent and "PoB uses the configured default effect." or "With no amount entered, PoB uses the maximum.")
	end
	for text in (row.why or row.active and row.other and row.reason or ""):gmatch("[^\n]+") do
		line((text:gsub("Combat assumption: ", "")), not row.active and row.configured and amber or nil)
	end
end

-- Use the same source artwork for the small label and the expanded tip.
local visceraLeft, visceraRight
function M.DrawIcon(source, x, y, size)
	SetDrawColor(1, 1, 1)
	if source.sprite then
		DrawImage(source.sprite.handle, x, y, size, size, unpack(source.sprite))
	elseif source.icon then
		DrawImage(source.icon, x, y, size, size)
	elseif source.viscera then
		-- Viscera have no slot silhouette. Use both ends of PoB's Viscera frame.
		if not visceraLeft then
			visceraLeft, visceraRight = NewImageHandle(), NewImageHandle()
			visceraLeft:Load("Assets/itemsheadervisceraleft.png")
			visceraRight:Load("Assets/itemsheadervisceraright.png")
		end
		DrawImage(visceraLeft, x, y, size / 2, size, 0, 0, 0.5, 1)
		DrawImage(visceraRight, x + size / 2, y, size / 2, size, 0.5, 0, 1, 1)
	else
		return false
	end
	return true
end

local function addSource(tooltip, source, width)
	-- Reserve two lines alongside the icon, using the native tooltip's
	-- measured line bounds for the final position after wrapping.
	local icon = source.sprite or source.icon or source.viscera
	local prefix = icon and string.rep(" ", math.ceil(40 / math.max(1, DrawStringWidth(15, "VAR", " ")))) or ""
	local textWidth = width - DrawStringWidth(15, "VAR", prefix)
	local function field(text, colour)
		for _, part in ipairs(main:WrapString(text, 15, textWidth)) do
			-- A group title or item name can contain a single very long word.
			if DrawStringWidth(15, "VAR", part) > textWidth then
				local last = DrawStringCursorIndex(15, "VAR", part, textWidth - DrawStringWidth(15, "VAR", "..."), 0)
				part = part:sub(1, last - 1) .. "..."
			end
			tooltip:AddLine(15, prefix .. colour .. part)
		end
	end
	local first = #tooltip.lines + 1
	local name = StripEscapes(source.name):gsub("%s+", " ")
	local location = source.location and StripEscapes(source.location):gsub("%s+", " ")
	local detail = source.detail or source.trigger
	if detail and location then name = name .. "    " .. muted .. location end
	field(name, source.colour or gold)
	if detail or location then field(StripEscapes(detail or location), detail and "^xC7D5E4" or muted) end
	if icon then
		local data = tooltip.lines[first]
		if #tooltip.lines == first then tooltip:AddLine(15, " ") end
		data.source = source
	end
end

function M.Fill(tooltip, row, width, action)
	if not tooltip:CheckForUpdate(row, width, action or false) then return end
	local function line(text, colour)
		for _, part in ipairs(main:WrapString(text, 15, width)) do tooltip:AddLine(15, (colour or "^7") .. part) end
	end
	if action == "kills" then
		line("You've Killed Recently    " .. row.activity, gold)
		line(row.killed and "Click to stop counting recent kills." or "Click to restore the automatic kill estimate.")
		line("Applies to all on-kill effects in this setup.", muted)
		return
	end
	local basis = not row.active and "Not counted in your stats" or (row.edited or row.manual and row.configured) and "Set by you" or row.saved and "Saved"
		or row.estimated and "Estimated" or row.configured and "Set by Auto-configure" or "Known from your build"
	line(row.title .. "   " .. (row.active and teal or muted) .. row.value .. "    " .. muted .. basis, gold)
	if row.gain and not row.active then
		line(M.Missed(row) .. ".", gold)
	elseif row.gain then
		line(row.gain .. " compared with this build without it.", teal)
		line("Effects strengthen each other, so these numbers do not add up.", muted)
	elseif row.active and row.small then
		line("Changes your damage and Effective Hit Pool by less than 0.5%.", muted)
	end
	if row.overCap then
		local suffix = row.percent and "%" or ""
		line(fmt("The configured %g%s exceeds the maximum of %g%s.", row.requested or row.amount, suffix, row.maximum, suffix), amber)
	end
	if #row.sources > 0 or row.limit then
		for i, source in ipairs(row.sources) do
			if i > 3 then
				line(fmt("Click to see all %d sources.", #row.sources), muted)
				break
			end
			tooltip:AddSeparator(7)
			addSource(tooltip, source, width)
		end
		if row.limit then
			tooltip:AddSeparator(7)
			addSource(tooltip, row.limit, width)
		end
		if row.minimum then line(fmt("This build has a minimum of %g.", row.minimum), muted) end
	end
	tooltip:AddSeparator(7)
	if row.edited and row.calculation then line("Automatic estimate", muted) end
	explainEstimate(row, line)
	explainResult(row, line)
	if action == "source" or row.targets and #row.targets > 0 and not row.canEdit then
		line(#row.targets > 1 and "Click to compare sources." or "Click to inspect the source.", gold)
	elseif row.edited then
		line("Your edit stays in this setup. Click to restore the estimate.", muted)
	elseif row.saved and row.active then
		line("Update setup to check the saved value against this build.", muted)
	elseif row.manual and row.active and row.var == "buffFortification" then
		line("Check how many stacks you keep in combat.", muted)
	elseif row.canEdit then
		line(row.percent and "Click to enter how strong it is in your fights." or row.amountVar and "Click to enter how many you keep in fights." or row.active and "Click to turn this off." or "Click to turn this on.", muted)
	end
end

function M.Draw(tooltip, row, x, y, vp, action)
	M.Fill(tooltip, row, math.min(418, vp.width - 26), action)
	local width, height = tooltip:GetSize()
	local right, bottom = vp.x + vp.width, vp.y + vp.height
	local tx, ty = x + row.width + 6, y
	if tx + width > right then tx = x - width - 6 end
	-- Prefer the adjacent column. In one column leave the hovered
	-- card visible by placing the tip above or below it.
	if tx < vp.x then
		tx = math.max(vp.x, math.min(right - width, x))
		ty = y + row.height + 5 + height <= bottom and y + row.height + 5 or y - height - 5
	end
	ty = math.max(vp.y, math.min(bottom - height, ty))
	SetDrawColor(0.06, 0.06, 0.06)
	DrawImage(nil, tx, ty, width, height)
	tooltip:Draw(tx, ty, nil, nil, vp)
	for _, data in ipairs(tooltip.lines) do
		if data.source and data.bounds then
			M.DrawIcon(data.source, data.bounds.x, data.bounds.y + 1, 32)
		end
	end
end

return M
