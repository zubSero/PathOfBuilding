-- Path of Building
--
-- Explain the current result of an effect and where it comes from.
-- Read the last scan's inputs only when they still describe the current setup.
local M = { }
local fmt = string.format
local model = require("Modules.ConfigAutoModel")
local plainText = model.Text
local charts = require("Modules.ConfigEffectChart")
local colours = charts.colours
local gold, amber, muted = colours.source, colours.check, colours.label
local times = charts.Times
local function number(n)
	return tostring(formatRound(n, 2))
end

-- How often it happens, in the same form as the number in the popup
local function often(row)
	local events, calc = row.events, row.calculation
	local rate = not (calc and calc.crits) and events.expected / events.seconds or 0
	if rate >= 1 then return times(rate) == "1" and "once per second" or times(rate) .. " times per second" end
	if rate > 0 then return "every " .. times(1 / rate) .. "s" end
	local count = times(events.expected)
	return fmt("%s %s in %ss", count, count == "1" and "time" or "times", number(events.seconds))
end

-- What the amount of this effect counts, if its name says so.
local units = { charges = true, stacks = true, stages = true, corpses = true }
local function unitOf(row)
	local unit = row.var == "buffFortification" and "stacks" or (row.title:match("(%a+)$") or ""):lower()
	return units[unit] and unit
end

-- These depend on how you play. No item, passive or skill makes them true.
local behaviour = { conditionStationary = true, conditionMoving = true, conditionFullLife = true, conditionLowLife = true,
	conditionAtCloseRange = true, minionsConditionFullLife = true, minionsConditionLowLife = true }

-- Finds the source that the scan names in its reason, with the support gem and the chance that go with it.
local function namedIn(row)
	local shown = row.info and row.info.reason or row.reason or ""
	local result, position = { }, nil
	for _, source in ipairs(row.sources) do
		local at = not source.idle and not source.minimum and shown:find(source.name, 1, true)
		if at and (not position or at < position) then result.source, position = source.name, at end
	end
	local all = shown .. "\n" .. (row.reason or "")
	result.chance = all:match("([%d.]+)%% chance on hit") or all:match("([%d.]+)%% chance per hit")
	function result.support(name)
		local _, last = shown:find(name .. ", supported by ", 1, true)
		if last then return shown:sub(last + 1):match("^([^.\n]+)") end
		_, last = shown:find(name .. " with ", 1, true)
		return last and shown:sub(last + 1):match("^([^\n]-) Support")
	end
	return result
end

-- What the rules said about this setting
local function aboutOf(row)
	local given = row.about and next(row.about) and row.about or row.info and row.info.about or { }
	local about = copyTable(given, true)
	-- Only a short question that starts with a verb has yes or no as its answer
	local function real(text) return text and text:match("%?$") and #text <= 60 and not text:match("^Wh") and not text:match("^How ") and text end
	if not (given.off or given.only) then about.ask = given.ask or real(row.question) or real(row.info and row.info.question) or nil end
	about.off = given.off or row.answer or row.info and row.info.answer or nil
	return about
end

-- Why an effect does not count: the reason as a clause, and a full sentence.
local function omission(row, set)
	local info, calc, events, about = row.info, row.calculation, row.events, row.about
	-- What you or this setup decided
	if row.noImpact then
		return "it changes nothing in your results", "This setting is on, but PoB's results are the same without it. Your build may not use it, or its benefit is already capped."
	end
	if row.killToggle and not row.killed then return "You've Killed Recently is off", "This only works after a kill. Turn on You've Killed Recently to count it." end
	if row.configured then return "your build can't use it", "The setting is on, but it gives your build nothing. All settings shows what it needs." end
	if row.edited then return "you turned it off", "You turned this off. Use automatic to let PoB check it again." end
	if row.var == "conditionKilledRecently" and set.autoActivity == "boss" then
		return "a boss fight has no kills", "Boss fight assumes no kills. Turn this on if the boss brings other enemies."
	end
	if row.changed then return "it was " .. row.changed.before .. " before", "" end
	if row.options then
		local names = { }
		for index = 2, math.min(#row.options, 4) do names[index - 1] = row.options[index].name .. " " .. row.options[index].gain end
		return "you get one at random", "The best one for you is " .. row.name .. "." .. (names[1] and " Next best: " .. table.concat(names, ", ") .. "." or "")
	end
	if row.saved then return "the saved setup leaves it out", "Update setup checks it against your current build." end
	-- What the rule for this setting found
	local change = row.amountVar and "Click to enter your own number if your fights are different." or "Turn it on if this is different in your fights."
	if about.off then return about.off, about.offMore or change end
	if about.only then return "it only works while you also use " .. about.only, about.offMore or "PoB calculates your damage while you use your main skill." end
	-- https://poedb.tw/us/Focus
	if about.share then
		return fmt("it is active %sabout %.0f%% of the time", about.share < 50 and "only " or "", about.share), about.offMore or "Turn it on to see your damage while it is active."
	end
	-- What the numbers say
	if row.tooWeak and (not info or info.missing) then
		local verb = row.var == "conditionEnemyFrozen" and "Freeze" or "Shock"
		return fmt("your hits are too small to %s this enemy", verb), fmt("How long a Freeze lasts and how strong a Shock is depends on your damage against the enemy's Life. One hit of yours does too little to %s it.", verb)
	end
	if row.noKills then return "it needs a kill, and a boss fight has none", "Boss fight assumes no kills, so this on-kill effect is off." end
	if info and info.ask then return "you asked to confirm estimates first", "You can change that in Setup details, under Fight settings." end
	if row.var == "buffFortification" and #row.sources > 0 then
		-- https://poedb.tw/us/Fortify  https://poedb.tw/us/Overheat_Support
		if row.spentBy then return "Overheat uses it up", fmt("%s uses up your Fortification with Overheat. Enter how much you keep between uses.", row.spentBy) end
		return "the game does not say how much your hits give", "Harder hits give more Fortification. Enter the number you see on the buff in game."
	end
	if calc then
		if calc.resource then
			if calc.paidByShield then return "your Energy Shield may pay the Mana cost", "Energy Shield can pay this cost, so you may not spend enough Mana." end
			if calc.amount and calc.amount < calc.threshold then return "you spend too little to trigger it", fmt("You spend about %s in %ss. It needs %g.", number(calc.amount), number(calc.window), calc.threshold) end
		end
		if calc.cooldown and calc.window and calc.cooldown > calc.window then
			return fmt("its %ss cooldown is too long", number(calc.cooldown)), fmt("You can use it once every %ss, and the effect needs a use every %gs.", number(calc.cooldown), calc.window)
		end
		if calc.consumes then return "your build can use up these charges", "Your build can spend or lose these charges. Enter the number you keep." end
		if calc.spending then return "your build can use up this Rage", "Your build can spend Rage. Enter the amount you keep." end
		if calc.frequent == false then return "Rage runs out between gains", "You gain it too rarely for Rage to stay up." end
		if calc.critOnly then return "only your critical hits give it", "It depends on how often you crit. Enter the amount you keep." end
		if calc.average and calc.retained and calc.retained < 1 then
			return fmt("you keep only %.1f on average", calc.average), fmt("You would keep only %.1f %s on average.", calc.average, calc.unit or "charges")
		end
	end
	if events and events.rare then
		return fmt("it happens only %s", often(row)), "That is too rare to count."
	end
	-- Only you can answer these
	if about.ask then
		return "PoB can't tell: " .. about.ask:gsub("^%u%l", string.lower), about.offMore or (row.amountVar and "Click to enter your own number." or "Turn it on if the answer is yes.")
	end
	if row.custom then return "only your custom modifier uses this", change end
	if calc and calc.resource and not calc.amount and row.sources[1] and row.sources[1].group then
		return "PoB can't tell: how often do you use " .. row.sources[1].name .. "?", "Turn it on if you use it often."
	end
	-- Nothing known: say what the build has and lacks
	if (#row.sources > 0 or row.reason) and not row.bonus then
		if info and info.missing then return "your skills may not trigger it", "PoB found what can give it, but not that your build makes it happen." end
		if row.amountVar and not row.percent then return "you may not keep it the whole fight", "PoB found what gives it, but not how many you keep. Click to enter your own number." end
		return "it may not be active all the time", "PoB found what gives it, but not how often it works. Turn it on if you keep it active."
	end
	if behaviour[row.var] then return "it depends on how you play", "Your build has a bonus that only works while this is true. Turn it on if it is true in your fights." end
	return row.title:find("Charges$") and "nothing in your build gives you these" or "nothing in your build does this",
		row.bonus and "Your build has a bonus that only works while this is true. Turn it on if something else makes it true in your fights."
			or ""
end

-- What an effect that is left out would add, for a certain amount if it has one.
function M.Missed(row)
	if row.changed then return row.gain .. " with " .. row.changed.before end
	if row.options then return row.gain .. " with " .. row.name end
	if row.with then
		local parts = { }
		for var, value in pairs(row.with) do
			local option = model.optionsByName[var]
			table.insert(parts, StripEscapes(option.label):gsub("[?: ]+$", "") .. " at " .. plainText.ValueLabel(var, option, value))
		end
		table.sort(parts)
		return row.gain .. " with " .. table.concat(parts, ", ")
	end
	-- Without an amount PoB uses the maximum
	local amount = type(row.on) == "number" and row.on or row.amountVar and not row.percent and row.maximum
	if not amount then return row.gain .. " if active" end
	local unit = unitOf(row)
	return row.gain .. (unit and fmt(" with %g %s", amount, amount == 1 and unit:sub(1, -2) or unit) or fmt(" at %g", amount))
end

-- What a counted setting relies on, in the fewest words that prove it. The second result
-- says that a chart or the numbers in the popup show the same.
local function basis(row)
	local about, calc = row.about, row.calculation
	if row.atMinimum then return fmt("You always keep at least %g.", row.minimum) end
	if about.onMore then return about.onMore end
	if about.share and about.share < 99.5 then return fmt("Active about %.0f%% of the time.", about.share), true end
	if row.var == "multiplierRage" and calc and calc.rate and calc.rate > 0 then return fmt("You gain about %s Rage per second.", times(calc.rate)), true end
	local rate = calc and calc.average and (calc.gained or calc.rate) or 0
	if rate > 0 then return rate >= 1 and fmt("You gain about %s per second.", times(rate)) or fmt("You gain one about every %ss.", times(1 / rate)), true end
	if calc and calc.average then return fmt("You keep about %.1f on average.", calc.average), true end
	if row.events and not row.amountVar and row.events.expected >= 5 then return "Active almost all the time." end
	if row.events then return fmt("This happens about %s.", often(row)), true end
	return ""
end

-- Effects that no single item, passive or skill provides.
local origins = { conditionBeenHitRecently = "enemies keep hitting you", conditionBeenHitByAttackRecently = "enemies keep attacking you",
	multiplierBeenHitRecently = "enemies keep hitting you", conditionBlockedRecently = "you block often enough",
	conditionSuppressedRecently = "you suppress spells often enough", conditionKilledRecently = "you keep killing monsters",
	multiplierNearbyCorpse = "you keep killing monsters", multiplierNearbyRareOrUniqueEnemies = "the boss is Unique",
	multiplierNearbyEnemies = "the boss is near you", bannerValour = "your melee hits and kills give you Valour",
	multiplierKilledRecently = "you keep killing monsters", multiplierManaBurnStacks = "your Tincture adds Mana Burn while you use it",
	conditionLeeching = "you leech while you attack", conditionChilledEnemyRecently = "your hits Chill the enemy",
	conditionAtCloseRange = "your main skill is a melee attack", multiplierWarcryPower = "each normal monster in a pack gives 1 Power" }

-- What a source does, as in "Conductivity curses the enemy".
local verbs = { Shocked = "Shock", Chilled = "Chill", Ignited = "Ignite", Frozen = "Freeze", Poisoned = "Poison", Scorched = "Scorch", Sapped = "Sap",
	Blinded = "Blind", Maimed = "Maim", Hindered = "Hinder", Intimidated = "Intimidate", Crushed = "Crush", Unnerved = "Unnerve", Taunted = "Taunt",
	Cursed = "curse" }
local given = { ["Feeding Frenzy"] = true, ["Gale Force"] = true, ["Alchemist's Genius"] = true, Adrenaline = true, Convergence = true }
local function deed(row)
	local title = row.title
	if row.var == "conditionChampionIntimidate" then return "Intimidate", "the enemy", "with your first hit" end
	local exposure = title:match("^Enemy (.+ Exposure)$")
	if exposure then return "give", "the enemy " .. exposure end
	local state = title:match("^Enemy (%a+)$")
	if state == "Bleeding" then return "make", "the enemy Bleed" end
	if state and (verbs[state] or not row.other) then return verbs[state] or "make", "the enemy" .. (verbs[state] and "" or " " .. state) end
	-- https://poedb.tw/us/Feeding_Frenzy_Support
	if title == "Feeding Frenzy" then return "give", "you Feeding Frenzy", "when your minions hit" end
	local minion = title:match("^Minion (.+)$")
	if minion then return "give", "your Minions " .. minion end
	local charge = title:match("^(%a+ Charge)s$")
	if charge then return "give", "you " .. (charge:match("^[AEIOU]") and "an " or "a ") .. charge end
	if title:match("Stacks$") then return "add", title:gsub(" Stacks$", ""):gsub("^.*: ", "") .. " stacks" end
	if not title:match("^You") and not title:match("^Minions") and not title:match("^Enemy") and (not row.other or given[title]) then return "give", "you " .. title end
end

local function article(chance)
	return (chance:match("^8") or chance:match("^1[18]%f[%D]")) and "an " or "a "
end

-- "on kill" and "After a kill" both read "when you kill" inside a sentence.
local moments = { { "^[Oo]n kill", "when you kill" }, { "^After a kill", "when you kill" }, { "^on hit", "when you hit" }, { "^[Oo]n critical strike", "when you crit" },
	{ "^[Oo]n non%-critical strike", "when you hit without a crit" }, { "^on (%a+) hit", "on each %1 hit" }, { "^Your hits on full Life enemies$", "when you hit it on full Life" }, { "^Against", "against" }, { "^Not while: ", "while you're not " },
	{ "^Hits with", "when it hits with" } }
local function moment(text)
	for _, form in ipairs(moments) do
		local result, count = text:gsub(form[1], form[2])
		if count > 0 then return result end
	end
	return (text:gsub("^%u%l", string.lower))
end

local function named(source, with)
	local name = StripEscapes(source.short or source.name):gsub("%s+", " "):gsub("^Spectre:", "your Spectre "):gsub("^Minion:", "your Minion ")
	if source.custom then name = "a custom modifier" end
	return colours.source .. name .. colours.text .. (with or "") .. (source.place and " (" .. source.place .. ")" or "")
end

function M.Where(source)
	local place = source.place or source.location and StripEscapes(source.location):gsub("%s+", " ") or source.target or "Source"
	local level = source.location and source.location:match("Level %d+")
	return (place:gsub("^%l", string.upper)) .. (level and source.place and ", " .. level:lower() or "")
end

-- A skill that makes a question about you relevant, rather than its answer.
local settingDeeds = { conditionFocused = "%s is cast when you Focus", conditionStationary = "you stand still while you use %s",
	conditionTotemsNotSummonedInPastTwoSeconds = "you place Totems with %s" }
-- One sentence that ties a source to the effect. `can` describes an effect
-- that is not counted.
local function relation(row, source, can)
	local who, trigger = named(source), source.trigger
	local verb, object, always = deed(row)
	if source.effect then
		local cause = source.cause.sources[1]
		return (cause and named(cause) .. " Ignites the enemy" or "the enemy is Ignited") .. ", and Ignited enemies also Burn"
	end
	if row.bonus then return who .. " has a bonus that needs this" end
	if trigger and trigger:match("^This %a+ is on the enemy$") then return who .. " curses the enemy" end
	if trigger == "Your maximum Life is 1" then return who .. " sets your maximum Life to 1, so it is always full" end
	local even = trigger and trigger:match("^Even at (.+)$")
	if even then return who .. " lets you leech even at " .. even end
	if trigger == "Sets a minimum amount" then return who .. " raises the minimum you always keep" end
	local amount, kind, on = (trigger or ""):match("^%+(%d+) (%a+) (.+)$")
	if amount then return fmt("%s %s you %s %s %s", who, can and "can give" or "gives", amount, kind, moment(on)) end
	local support = trigger and trigger:match("^Supported by (.+)$")
	if not verb then
		if support then return fmt("%s is linked to %s", who, support) end
		local setting = settingDeeds[row.var]
		if setting and source.group and not (row.about and (row.about.on or row.about.off)) then return fmt(setting, who) end
		if row.var == "conditionFocused" and source.itemId and not row.bonus then return who .. " lets you use Focus" end
		if can then return row.title:find(source.name .. ":", 1, true) == 1 and "This is a setting of " .. who or who .. " can cause it" end
		if not source.group then return "of " .. who end
		-- "Unholy Trinity: Lowest Resonance Count" belongs to the support gem in front
		local gem = row.title:match("^(.-): ")
		if gem and gem ~= source.name then return who .. " is linked to " .. gem end
		local done = row.title:match("^You've (%a+) an enemy Recently$")
		return (row.title == "You're Leeching" and "you leech with " or row.title == "You've Crit Recently" and "you crit with "
			or done and verbs[done] and "you " .. verbs[done] .. " enemies with " or "you use ") .. who
	end
	local third = verb .. (verb:match("[cs]h$") and "es" or "s")
	if trigger == "Regenerates Rage" then return who .. " gives you Rage every second" end
	if support and source.chance then
		return fmt("%s has %s Support, which has %s%s%% chance to %s %s %s", who, support, article(source.chance), source.chance, verb, object,
			source.minion and "when your minions hit" or "when you hit")
	end
	if support then return fmt("%s has %s Support, which %s %s", who, support, can and "can " .. verb or third, object) .. (always and " " .. always or "") end
	if source.name:match(" minion$") and trigger then trigger = trigger:gsub("when you hit$", "when it hits"):gsub("^When you hit$", "when it hits") end
	local chance, rest = (trigger or ""):match("^([%d.<]+)%% chance (.+)$")
	if chance then return fmt("%s has %s%s%% chance to %s %s %s", who, article(chance), chance, verb, object, moment(rest)) end
	return who .. " " .. (can and "can " .. verb or third) .. " " .. object .. ((trigger or always) and " " .. (trigger and moment(trigger) or always) or "")
end

-- Two short sentences for a card: why the effect counts or not, and where it comes from.
-- The third result says which of the two names the source.
local function sentences(row, omitted)
	local first = row.sources[1]
	if row.changed and not row.active then
		return row.changed.now and "This setup uses " .. row.changed.now .. "." or "This setup leaves the number empty.",
			"It was " .. row.changed.before .. " before Auto-configure."
	end
	local about = row.about
	local more = #row.sources > 1 and fmt(" and %d more", #row.sources - 1) or ""
	local function from(can)
		-- What it does is only news when that is not simply giving the effect
		if first.effect or row.bonus or settingDeeds[row.var] then return (relation(row, first, can):gsub("^of ", "Because of ")) .. "." end
		local support = first.trigger and first.trigger:match("^Supported by (.+)$")
		return named(first, support and " with " .. support .. " Support") .. more
	end
	if row.active then
		-- A mode or a distance is a choice, not something your build does
		if row.edited and (row.list or row.scale) then return "You chose " .. row.value .. ".", "" end
		if row.edited or row.manual and row.configured then
			return row.amountVar and row.requested and "You entered this number." or "You turned it on.", first and from(true) or "PoB found nothing in your build that does this.", first and 2
		end
		local how, shown = basis(row)
		row.measured = shown and how or nil
		-- "Often enough" says less than how often, if the source says what causes it
		if first and (first.trigger or first.detail) and how ~= "" and about.on and (about.on:find("often enough$") or about.on:find("keeps? it up$"))
			and not about.on:find("hits you") and not about.on:find("^you block") and not about.on:find("^you suppress") and not about.on:find("^you use") then
			return how, from(), 2
		end
		if about.on then
			-- The number itself is already next to the title
			if how == "" or not about.on:find("^you keep about") then
				return about.on .. ".", how ~= "" and how or first and from() or "", how == "" and first and 2 or nil
			end
			return how, first and from() or "", first and 2
		end
		if not first then
			local origin = origins[row.var]
			if not origin and how ~= "" then return how, "" end
			return (origin or "your build provides it") .. ".", how
		end
		if (row.configured or row.atMinimum) and how ~= "" then return how, from(), 2 end
		return relation(row, first):gsub("^of ", "Because of ") .. ".", first.condition and first.condition ~= "KilledRecently" and first.trigger ~= "Your maximum Life is 1" and not first.effect and "PoB counts that as always true." or how, 1
	end
	local why = (row.configured and "Turned on, but " or "") .. omitted .. (omitted:match("%?$") and "" or ".")
	if row.options and first then return why, named(first) .. " gives one random " .. row.title:gsub("^Random ", "") .. ".", 2 end
	if first then
		-- The first sentence already named it
		if relation(row, first, true):find("can cause it$") and omitted:find(first.name, 1, true) then return why, "" end
		return why, from(true), 2
	end
	return why, row.manualValue and "It was on before Auto-configure." or row.omission or ""
end

-- Put the source that the answer is about first, with the support gem that does the work.
local function nameSource(row)
	local about, named, best = row.about, namedIn(row), 1
	if row.active and not row.edited and not row.atMinimum then
		for index, source in ipairs(row.sources) do
			if not source.idle and (about.minimum and source.minimum or not about.minimum and not source.minimum and source.name == (about.source or named.source)) then best = index break end
		end
	end
	if best > 1 then
		for _, list in ipairs({ row.sources, row.targets }) do table.insert(list, 1, table.remove(list, best)) end
	end
	local first = row.sources[1]
	if not first or not first.group then return end
	first.chance = first.chance or named.chance
	local gem = not first.trigger and named.support(first.name)
	if gem then first.trigger = "Supported by " .. gem end
end

-- How much of a boss fight your flasks cover. PoB counts a flask you turned on as
-- always active, but a boss gives no charges for kills. https://poedb.tw/us/Flasks
local function describeFlasks(row)
	local parts, short = { }, row.flasks[1].share < 0.995
	for index, flask in ipairs(row.flasks) do
		if index > 3 then
			table.insert(parts, fmt("%d more", #row.flasks - 3))
			break
		end
		table.insert(parts, flask.name .. (flask.share >= 0.995 and " all of it" or " about " .. plainText.Seconds(flask.time)))
	end
	row.first = short and "Your stats count these flasks as always active." or "Your flasks last the whole fight."
	row.second = short and fmt("In this %s fight they last: %s.", plainText.Seconds(row.total), table.concat(parts, ", ")) or ""
	row.linkLine, row.badge = short and 2 or 1, ""
	row.omission = "PoB assumes you use each flask as soon as it has enough charges. A boss gives you none for kills."
end

function M.Describe(row, set, summary)
	if row.flasks then return describeFlasks(row) end
	local info = summary[row.var] or summary[row.amountVar]
	-- Champion's Intimidate has a setting of its own for the same effect
	if row.var == "conditionEnemyIntimidated" and not row.active and (not info or info.missing) then
		info = summary.conditionChampionIntimidate or info
	end
	row.info = info
	row.events = info and info.events
	row.calculation = info and info.calculation
	row.activity = set.autoActivity == "maps" and "Mapping" or set.autoActivity == "boss" and "Boss fight" or nil
	row.assumed = info and info.assumed and info.status == "Estimated" and row.configured and not row.atMinimum
	row.estimated = info and not row.assumed and info.status == "Estimated" and row.configured and not row.atMinimum
	row.about = aboutOf(row)
	local most = row.about.data and row.about.data.limit
	if most and not row.maximum and row.amount and not row.percent and row.amount <= most and tonumber(row.value) then
		row.atMost, row.value = most, row.value .. " / " .. number(most)
	end
	-- Another setting can also turn an effect on, such as You've Killed Recently
	local from = set.autoSettings and set.autoSettings.effectUptime
	row.countsFrom = from and row.about.share and not row.edited and (row.active or false) == (row.about.share >= from) and from / 100 or nil
	nameSource(row)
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
	local omitted
	if not row.active then
		omitted, row.omission = omission(row, set)
		if not row.activity and not row.configured then
			omitted, row.omission = "nobody turned it on", "Choose Mapping or Boss fight, and PoB checks it for you."
		end
	end
	row.first, row.second, row.linkLine = sentences(row, omitted)
	local function sentence(text)
		return (text:gsub("^%l", string.upper):gsub("^(%^x%x%x%x%x%x%x)(%l)", function(colour, letter) return colour .. letter:upper() end))
	end
	row.first, row.second = sentence(row.first), sentence(row.second)
	-- Settings that are true part of the time add up, so always say how much
	local share = row.about.share and row.about.share < 99.5 and fmt("%.0f%%", row.about.share)
	row.timeShare = share and not (row.amountVar and not row.percent) and row.about.share / 100 or nil
	row.share = share and not (row.first .. row.second):find(share, 1, true) and share .. " of the time" or nil
	if row.second == row.omission then row.omission = nil end
	row.badge = row.overCap and "Above the maximum" or (row.edited or row.manual and row.configured) and "Set by you" or ""
	-- Reserve the warning colour for something the player should check.
	-- An edit is only information.
	row.attention = row.noImpact and (row.manual or row.edited) or row.overCap or row.custom or row.unknown
end

-- The same sentences for a setting in Setup details that has no card
function M.Brief(entry, option, name, set)
	local row = { var = entry.var, title = name, sources = { }, reason = not entry.missing and entry.reason or nil, answer = entry.answer,
		question = entry.question, about = entry.about, amountVar = option and option.type ~= "check" and option.type ~= "list" and entry.var or nil }
	M.Describe(row, set, { [entry.var] = entry })
	return StripEscapes(row.first) .. (row.second ~= "" and " " .. StripEscapes(row.second) or "")
end

-- The rows and charts of a card for this width, with the amount that a missed gain is for
function M.Charts(row, width, edit)
	row.gainSuffix = row.gain and not row.active and M.Missed(row):sub(#row.gain + 1) or nil
	return charts.Of(row, width, edit)
end

-- What the rows and the sources do not say
local function notes(row, line, shown)
	local first = row.sources[1]
	if row.flasks then
		line(row.omission)
		if row.average and row.average < 0.995 then line(fmt("Averaged over the whole fight, you do about %.0f%% of the damage shown.", row.average * 100)) end
		return
	end
	if row.exposure then
		if row.configExposure and row.baseExposure and row.baseExposure < row.configExposure then
			line(fmt("The strongest Exposure wins. The configured %g%% does not stack with %g%%.", row.configExposure, row.baseExposure))
		end
		local name = row.name:gsub(" Exposure$", " Resistance")
		line(row.resist and fmt("The enemy's %s goes from %.0f%% to %.0f%%.", name, row.resist.before, row.resist.after) or fmt("PoB applies %g%% to the enemy's %s.", row.exposure, name))
	elseif row.active and first and first.condition == "KilledRecently" and row.killed and not row.amountVar and not row.configured then
		line(row.kills and fmt("Mapping assumes about %s kills in %gs, so You've Killed Recently is on.", times(row.kills.expected), row.kills.seconds)
			or "You've Killed Recently is on in this setup.")
		if row.events and row.events.rare then
			line(fmt("It happens only about %s, so it is not always active.", often(row)), amber)
		end
	elseif row.active and row.percent and (row.manual or row.edited) and row.requested then
		line(fmt("The configured effect is %g%%.", row.requested))
		if first and first.trigger and first.trigger:find("chance when you hit", 1, true) then
			line("The chance when you hit controls how often it applies.")
		end
	end
	if row.unmeasured then line(row.unmeasured) end
	if row.active and not row.edited and not row.manual and row.gain and row.gain:match("^%-") then line("This lowers your result, but it happens in your fights.") end
	if row.kept then
		line(fmt("Without the setting your build still keeps %s%s.", number(row.kept), row.percent and "%" or ""), muted)
	elseif row.anyway then
		line("Your build has this anyway. Without the setting it stays on.", muted)
	end
	if (row.minimum or 0) > 0 and not row.atMinimum and row.minimum ~= row.kept then line(fmt("You always have at least %g.", row.minimum), muted) end
	if row.custom then
		line("Check the custom group before comparing builds.", amber)
	elseif row.active and row.unknown then
		line("The setting is on. PoB found no matching source in this build.", amber)
	elseif row.active and (row.manual or row.edited) and row.amountVar and not row.requested then
		line(row.percent and "PoB uses the configured default effect." or "With no amount entered, PoB uses the maximum.")
	end
	if not row.gain and row.active and row.small then line("Changes your damage and Effective Hit Pool by less than 0.5%.", muted) end
	if row.overCap then
		local suffix = row.percent and "%" or ""
		line(fmt("The configured %g%s exceeds the maximum of %g%s.", row.requested or row.amount, suffix, row.maximum, suffix), amber)
	end
	-- https://poedb.tw/us/Recently
	if row.title:find("Recently", 1, true) then line("Recently means in the past 4 seconds.", muted) end
	-- The charts and the sources already show the rest of the reason
	local known = row.about.on or row.events or shown and shown.monsters
	for text in (not (shown and shown.monsters) and row.omission or row.active and row.other and not known and row.reason or ""):gmatch("[^\n]+") do
		line(plainText.Plain((text:gsub("Combat assumption: ", ""))), not row.active and row.configured and amber or nil)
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

-- The line of the item or passive itself, or what the skill does
function M.Quote(row, source)
	if source.detail then return "\"" .. StripEscapes(source.detail):gsub("%s+", " ") .. "\"" end
	local chance, rest = (source.trigger or ""):match("^([%d.<]+%% chance) (.+)$")
	local verb, object = deed(row)
	return chance and verb and fmt("%s to %s %s %s", chance, verb, object, moment(rest)) or source.trigger
end

local function addSource(tooltip, source, width, row)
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
	field(name .. "    " .. muted .. M.Where(source), source.colour or gold)
	local detail = M.Quote(row, source)
	if detail then field(detail, colours.text) end
	if icon then
		local data = tooltip.lines[first]
		if #tooltip.lines == first then tooltip:AddLine(15, " ") end
		data.source = source
	end
end

-- The notes of a card as lines of `width`
function M.Notes(row, width, shown)
	local list = { }
	notes(row, function(text, colour) charts.Lines(list, text, width, colour or colours.text) end, shown)
	return list
end

-- The card already has the name, the value and the reason. This shows if they are right.
function M.Fill(tooltip, row, width, action)
	if not tooltip:CheckForUpdate(row, width, action or false, row.gain or false) then return end
	local function line(text, colour)
		for _, part in ipairs(main:WrapString(text, 15, width)) do tooltip:AddLine(15, (colour or "^7") .. part) end
	end
	if action == "kills" then
		line("You've Killed Recently    " .. row.activity, gold)
		line(row.killed and "Click to stop counting recent kills." or "Click to restore the automatic kill estimate.")
		line("Applies to all on-kill effects in this setup.", muted)
		return
	end
	-- The card itself already says Off
	if row.active then line((row.edited or row.manual and row.configured) and "Set by you" or row.saved and "From your saved setup"
		or (row.estimated or row.flasks) and "Estimated from your build" or row.assumed and "Assumed, the usual situation" or row.configured and "Set by Auto-configure" or "Known from your build", muted) end
	local shown = M.Charts(row, width)
	for _, chart in ipairs(shown) do
		-- Spaces as wide as the text keep room for the chart, which Draw paints over them
		tooltip:AddLine(chart.height, string.rep(" ", math.floor(width / math.max(1, DrawStringWidth(chart.height, "VAR", " ")))))
		tooltip.lines[#tooltip.lines].chart = chart
	end
	for index, part in ipairs(M.Notes(row, width, shown)) do
		if index == 1 and #shown > 0 then tooltip:AddLine(4, " ") end
		tooltip:AddLine(14, part.colour .. part.text)
	end
	if #row.sources > 0 and not row.flasks or row.limit then
		tooltip:AddSeparator(7)
		for index = 1, math.min(2, #row.sources) do addSource(tooltip, row.sources[index], width, row) end
		if row.limit and #row.sources < 2 then addSource(tooltip, row.limit, width, row) end
		local more = #row.sources + (row.limit and 1 or 0) - 2
		if more > 0 then line(fmt("Click to see %d more.", more), muted) end
	end
	if row.edited or row.saved and row.active then
		tooltip:AddSeparator(7)
		line(row.edited and (row.estimate and row.estimate .. " " or "") .. "Your edit stays in this setup. Click to restore the estimate."
			or "Update setup to check this again for your current build.", muted)
	end
end

function M.Draw(tooltip, row, x, y, vp, action)
	M.Fill(tooltip, row, math.min(418, vp.width - 26), action)
	if #tooltip.lines == 0 then return end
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
		elseif data.chart and data.bounds then
			data.chart.draw(data.bounds.x, data.bounds.y, math.min(data.bounds.width, width - 12))
		end
	end
end

return M
