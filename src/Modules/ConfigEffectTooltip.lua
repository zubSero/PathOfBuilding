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

local function omission(row, set)
	local info, calc, events = row.info, row.calculation, row.events
	if row.noImpact then
		return "Changes no results", "This setting is on, but PoB's results are the same without it. Your build may not use it, or its benefit is already capped."
	end
	if row.killToggle and not row.killed then return "Killed Recently is off", "Killed Recently is off in this setup. This source requires a kill." end
	if row.edited and not row.configured then return "Turned off by edit", "An edit turns this off. Use automatic to check it again." end
	if row.var == "conditionKilledRecently" and not row.configured and set.autoActivity == "boss" then
		return "Needs a kill", "Boss fight assumes no kills. Turn this on if the boss brings other enemies."
	end
	if row.bonus and not row.configured then
		return "Your build has a bonus for this", "PoB found nothing in your build that causes this. Turn it on if you do it yourself."
	end
	if row.other and not row.configured then
		if row.reason then return "Needs your answer", (row.reason:gsub("Combat assumption: ", "")) end
		return "On in your manual setup", "PoB found nothing in your build that causes this, so this setup leaves it out."
	end
	if row.configured then return "Inactive setting", "The setting is on, but PoB applies no effect. Check its requirements in All settings." end
	if row.saved then return "Saved setup", "The saved setup leaves this out. Update setup checks it against the current build." end
	if row.noKills then return "Needs a kill", "Boss fight assumes no kills, so this on-kill effect is off." end
	if info and info.ask then return "Needs confirmation", "Your scan preferences require confirmation before using estimates." end
	if row.var == "buffFortification" and #row.sources > 0 then
		-- https://poedb.tw/us/Fortify  https://poedb.tw/us/Overheat_Support
		if row.spentBy then return "Spent by Overheat", fmt("%s uses up your Fortification with Overheat. Enter how much you keep between uses.", row.spentBy) end
		return "How much do you keep?", "Harder hits give more Fortification, but the game does not say how much. Enter the number you see on the buff in game."
	end
	if calc and calc.resource then
		if calc.paidByShield then return "Mana cost uncertain", "Energy Shield can pay this cost, so the mana spent is uncertain." end
		if not calc.amount then return "Usage unknown", "PoB cannot tell how often you use this secondary skill." end
		if calc.amount < calc.threshold then return "Cost too low", "The estimated spending falls short of the support's threshold." end
	end
	if calc and calc.cooldown and calc.window and calc.cooldown > calc.window then
		return "Long cooldown", fmt("The %ss cooldown exceeds the %gs window for regular use.", number(calc.cooldown), calc.window)
	end
	if calc and calc.monsterHits then
		return "Monsters die too fast", fmt("A monster only takes about %.1f of your hits, so this effect comes too late to help.", calc.monsterHits)
	end
	if calc and calc.consumes then return "Charges can be spent", "Your build can spend or lose these charges. Confirm the number you keep." end
	if calc and calc.spending then return "Rage can be spent", "Your build can spend Rage. Confirm the amount you keep." end
	if calc and calc.frequent == false then return "Rage can decay", "Gains are too far apart to assume that Rage stays up." end
	if calc and calc.critOnly then return "Critical hits only", "The estimate depends on critical hits. Confirm the effect you maintain." end
	if calc and calc.average and calc.retained < 1 then
		return "Too infrequent", fmt("You would keep only %.1f %s on average.", calc.average, calc.unit or "charges")
	end
	if events and events.expected < events.threshold then
		local unit = calc and calc.crits and "gains" or "applications"
		return "Too infrequent", fmt("Auto-configure requires %g expected %s.", events.threshold, unit),
			fmt("%s expected %s in %gs. Needs %g.", number(events.expected), unit, events.seconds, events.threshold)
	end
	if info and info.missing then return "PoB can't confirm it", "A possible source exists, but PoB could not verify it for this build." end
	if row.activity then return "Uptime unknown", "PoB could not establish reliable uptime for this activity." end
	return "Not checked", "This effect is off. Choose Mapping or Boss fight to check it."
end

-- What an effect that is left out would add, for a certain amount if it has one.
function M.Missed(row)
	if type(row.on) == "number" then return row.gain .. " at " .. row.on end
	return (row.gain:match("^%-") and "" or "up to ") .. row.gain
end

function M.Describe(row, set, summary)
	local info = summary[row.var] or summary[row.amountVar]
	row.info = info
	row.events = info and info.events
	row.calculation = info and info.calculation
	row.activity = set.autoActivity == "maps" and "Mapping" or set.autoActivity == "boss" and "Boss fight" or nil
	row.estimated = info and info.status == "Estimated" and row.configured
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
	row.badge = row.noImpact and "No effect" or row.overCap and "Above cap" or row.custom and "Custom" or row.unknown and "Check source"
		or row.edited and "Edited" or row.estimated and "Estimated" or ""
	-- Reserve the warning colour for something the player should check.
	-- An edit is only information.
	row.attention = row.noImpact and (row.manual or row.edited) or row.overCap or row.custom or row.unknown
end

local function explainEstimate(row, line)
	local calc, events = row.calculation, row.events
	if not calc then
		if events and not row.active then
			line(fmt("About %s applications in %gs.", number(events.expected), events.seconds))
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
		if events then line(fmt("About %s applications in %gs.", number(events.expected), events.seconds)) end
	end
end

local function explainResult(row, line)
	local first = row.sources[1]
	if row.exposure then
		if row.configExposure and row.baseExposure and row.baseExposure < row.configExposure then
			line(fmt("The strongest Exposure wins. The configured %g%% does not stack with %g%%.", row.configExposure, row.baseExposure))
		end
		line(fmt("PoB applies %s to the enemy's %s.", row.value, row.name:gsub(" Exposure$", " Resistance")))
	elseif row.active and first and first.condition == "KilledRecently" and row.killed and not row.amountVar and not row.configured then
		if row.kills then
			line(fmt("Mapping assumes %s kills in %gs.", number(row.kills.expected), row.kills.seconds))
		end
		line("Killed Recently activates this effect in PoB.")
		if row.events and row.events.expected < row.events.threshold then
			line(fmt("About %s activations in %gs. Uptime can vary.", number(row.events.expected), row.events.seconds), amber)
		end
	elseif row.active and not row.configured then
		line("PoB counts this directly, even with its setting off.")
	elseif row.active and row.percent and (row.manual or row.edited) and row.requested then
		line(fmt("The configured effect is %g%%.", row.requested))
		if first and first.trigger and first.trigger:find("chance on hit", 1, true) then
			line("The chance on hit controls how often it applies.")
		end
	end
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
		line("Killed Recently    " .. row.activity, gold)
		line(row.killed and "Click to turn off recent kills." or "Click to restore the automatic kill estimate.")
		line("Applies to all on-kill effects in this setup.", muted)
		return
	end
	local basis = row.edited and "Edited" or row.manual and "Your setting" or row.saved and "Saved"
		or not row.active and "Not counted" or row.estimated and "Estimated" or "Calculated by PoB"
	line(row.name .. "   " .. (row.active and teal or muted) .. row.value .. (row.percent and " effect" or "") .. "    " .. muted .. basis, gold)
	if row.gain and not row.active then
		line(M.Missed(row):gsub("^%l", string.upper) .. (type(row.on) == "number" and "." or " while this is active."), gold)
	elseif row.gain then
		line(row.gain .. " compared with this build without it.", teal)
		line("Effects strengthen each other, so these numbers do not add up.", muted)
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
		line(row.amountVar and "Click to enter the amount you can maintain." or "Click to change this assumption.", muted)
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
