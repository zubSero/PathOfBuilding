-- Path of Building
--
-- Effects in the current calculation. A modifier can explain where to get an
-- effect even while its condition is false. Only the live output determines
-- what is in use. These rows never feed back into the setup rules.
local model = require("Modules.ConfigAutoModel")
local mechanics = require("Modules.ConfigAutoRulesCombat").Mechanics
local scan = require("Modules.ConfigAutoScan")
local grants = require("Modules.ConfigAutoGrants")
local rules = require("Modules.ConfigAutoRulesBuild")
local ailments, guided = rules.Advanced.ailments, rules.Guided
local plainText = model.Text
local t_insert = table.insert
local M = { }

local function words(id)
	return (id:gsub("(%l)(%u)", "%1 %2"))
end

-- What each ailment does to the enemy, so a percentage explains itself.
-- https://poedb.tw/us/Shock  https://poedb.tw/us/Chill  https://poedb.tw/us/Scorch
-- https://poedb.tw/us/Brittle  https://poedb.tw/us/Sap
local ailmentTexts = {
	Shock = { "Enemy Shocked", "Takes +%g%% damage" },
	Chill = { "Enemy Chilled", "%g%% slower" },
	Scorch = { "Enemy Scorched", "-%g%% Resistances" },
	Brittle = { "Enemy Brittle", "+%g%% base crit chance" },
	Sap = { "Enemy Sapped", "Deals %g%% less damage" },
	Elusive = { "Elusive", "%g%% effect" },
	Bleed = { "Enemy Bleeding" }, Poison = { "Enemy Poisoned" }, Ignite = { "Enemy Ignited" }, Freeze = { "Enemy Frozen" },
	["Fire Exposure"] = { "Enemy Fire Exposure" }, ["Cold Exposure"] = { "Enemy Cold Exposure" }, ["Lightning Exposure"] = { "Enemy Lightning Exposure" },
}

-- Settings are phrased as questions. A name without "you" or "enemy" does not
-- say who it is about: "Hit Recently" can be read both ways.
local questions = {
	{ "^Have your [mM]inions been (.+)$", "Your Minions were " }, { "^Impaled (.+)$", "You've Impaled " }, { "^Is Banner (.+)$", "Banner " },
	{ "^Have you been (.+)$", "You've been " }, { "^Have you (.+)$", "You've " }, { "^Have your (.+)$", "Your " },
	{ "^Are you always on (.+)$", "You're on " }, { "^Are you (.+)$", "You're " }, { "^Do you always (.+)$", "You always " },
	{ "^Is the enemy (.+)$", "Enemy " }, { "^Is enemy (.+)$", "Enemy " }, { "^Is (.+) active$" },
	{ "^Are your [mM]inions always on (.+)$", "Minions on " }, { "^Are your [mM]inions (.+)$", "Minions " },
	{ "^Do your [mM]inions have (.+)$", "Minion " }, { "^Do your [mM]inions use (.+)$", "Minion " },
	{ "^Do you use (.+)$" }, { "^Do you have an? (.+)$" }, { "^Do you have (.+)$" }, { "^Have (.+ Shrine)$" },
}
function M.SettingName(label)
	local name = StripEscapes(label):gsub("%s+", " "):gsub("^# of times you have ", "Times you've "):gsub("^# of times ", "Times "):gsub("^# of ", "")
		:gsub("[?: ]+$", ""):gsub(" %(if not maximum%)", "")
	for _, question in ipairs(questions) do
		local rest = name:match(question[1])
		if rest then return ((question[2] or "") .. rest):gsub("^%l", string.upper) .. "", true end
	end
	return (name:gsub("^%l", string.upper))
end

-- "CritRecently" becomes "If you've Crit Recently", in the words of its setting.
local special = { UsingFlask = "While a Flask is active", RareOrUnique = "Against Rare or Unique enemies", ChampionIntimidate = "Your hits on full Life enemies",
	Fortified = "While you have Fortification", CriticalStrike = "On critical strike" }
local function when(condition, negated)
	local affected = condition:match("^AffectedBy(.+)$")
	local option = model.optionsByName["condition" .. condition]
	local label = option and StripEscapes(option.label):gsub("[?: ]+$", "")
	if negated then
		if condition == "UsingFlask" then return "While no Flask is active" end
		return "Not while: " .. (affected and "affected by " .. words(affected) or label and label:gsub("^%a+ you ", "") or words(condition))
	end
	if special[condition] then return special[condition] end
	if affected then return "While affected by " .. words(affected) end
	if label then
		local rest = label:match("^Have you (.+)$")
		if rest then return "If you've " .. rest end
		rest = label:match("^Are you (.+)$")
		if rest then return "While you're " .. rest:gsub("^always ", "") end
		rest = label:match("^Do you have (.+)$")
		if rest then return "While you have " .. rest end
	end
	return (condition:match("Recently$") and "If " or "While ") .. words(condition)
end

local function sourceName(build, source)
	if type(source) ~= "string" or source == "" or source == "Base" or source == "Config" then return end
	local item = build.itemsTab.items[tonumber(source:match("^Item:(%d+)"))]
	local node = build.spec.nodes[tonumber(source:match("^Tree:(%d+)"))]
	if item then return item.name end
	if node then return node.dn end
	local id = source:match("^Skill:(.+)")
	local skill = build.data.skills[id]
	if skill then return skill.name .. (id:match("^Support") and " Support" or "") end
	if not source:match("^Tree:") and not source:match("^Item:") then return (source:gsub("^Skill:", ""):gsub("^Pantheon:", "Pantheon: ")) end
end

local function add(row, name, trigger, condition, location, detail, skill)
	if not name then return end
	for _, source in ipairs(row.sources) do
		if source.name == name and (not trigger or not source.trigger or source.trigger == trigger)
			and (not location or not source.location or source.location == location)
			and (not skill or not source.skill or source.skill.socketGroup == skill.socketGroup) then
			source.skill = skill or source.skill
			source.trigger = trigger or source.trigger
			source.condition = condition or source.condition
			source.location = location or source.location
			source.detail = detail or source.detail
			return source
		end
	end
	local source = { name = name, trigger = trigger, condition = condition, location = location, detail = detail, skill = skill }
	t_insert(row.sources, source)
	return source
end

-- When a modifier works, in the game's own words: "15% chance to Intimidate
-- Enemies for 4 seconds on Hit" becomes "15% chance when you hit".
local events = { " on hit", " on kill", " on critical strike", " on melee hit", " on attack hit", " on spell hit", " on projectile hit", " on block",
	" on non-critical strike", " on melee kill", " on melee critical strike", " when ", " every ", " each second" }
local eventWords = { { "^on [Hh]it", "when you hit" }, { "^on Kill", "when you kill" }, { "^on Critical Strike", "when you crit" }, { "^on Block", "when you block" },
	{ "^on Melee Hit", "when you hit with melee" }, { "^on Attack Hit", "when you hit with attacks" }, { "^on Spell Hit", "when you hit with spells" },
	{ "^on Projectile Hit", "when you hit with projectiles" }, { "^on Non%-Critical Strike", "when you hit without a crit" }, { "^each second", "every second" } }
local hitters = { { "^Melee Hits which Stun ", "when you Stun with a melee hit" }, { "^Melee Hits ", "when you hit with melee" },
	{ "^Melee Weapon Hits ", "when you hit with Melee Weapons" }, { "^Your Hits ", "when you hit" }, { "^Warcries ", "when you Warcry" },
	{ "^Attacks ", "when you hit with attacks" }, { "^Spells ", "when you hit with spells" }, { "^(%a+ Skills) ", "when you hit with %1" },
	{ "^(%a+ Spells) ", "when you hit with %1" },
	{ "^Enemies (within [%d.]+ metres) are ", "%1 of you" }, { "^Enemies (near corpses.-) are ", "%1" }, { "^[Nn]earby [Ee]nemies are ", "near you" } }
local function terms(text)
	text = StripEscapes(text):gsub("%s+", " ")
	local chance = text:match("([%d.]+)%% [Cc]hance to ") or text:match("([%d.]+)%% Global chance to ")
	local opening, body = text:match("^(While [^,]+), (.+)$")
	body = " " .. (body or text)
	local lower, first, result = body:lower(), nil, nil
	for _, event in ipairs(events) do
		local position = lower:find(event, 1, true)
		if position and (not first or position < first) then first = position end
	end
	if first then
		result = body:sub(first + 1):gsub("^When ", "when "):gsub(", .*$", ""):gsub(" for %d+ seconds?$", ""):gsub(" and$", "")
		for _, form in ipairs(eventWords) do result = result:gsub(form[1], form[2]) end
	end
	body = body:sub(2)
	for _, form in ipairs(hitters) do
		local who = body:match(form[1])
		if who then
			local by = form[2]:gsub("%%1", who)
			result = (not result or result == "when you hit") and by or result
			-- "Melee Hits Fortify if 6 Warlord Items are Equipped"
			local need = body:match(" (if .+)$") or body:match(" (while .+)$")
			if need and not result:find(need, 1, true) then result = result .. " " .. need end
			break
		end
	end
	if result and opening then result = result .. " " .. opening:gsub("^W", "w") end
	return result, chance ~= "100" and chance or nil
end
local function withChance(trigger, chance)
	return trigger and chance and not trigger:match("%% chance") and chance .. "% chance " .. trigger or trigger
end

-- Match the modifier that supplied this stat, never just a word in the
-- item's description. Config-only modifiers cannot establish a source.
local function sourceIndex(env, lines, customLines)
	local mods, skills = { }, { }
	local function index(line)
		for _, mod in ipairs(line.mods or { }) do
			if mod.source then
				local stats = mods[mod.source] or { }
				mods[mod.source] = stats
				local nested = mod.name == "EnemyModifier" and type(mod.value) == "table" and mod.value.mod
				stats[nested and nested.name or mod.name] = line
			end
		end
	end
	for _, line in ipairs(lines) do index(line) end
	for _, line in ipairs(customLines or { }) do index(line) end
	for _, skill in ipairs(model.ActiveSkills(env)) do
		local effect = skill.activeEffect.grantedEffect
		skills[effect.name], skills[effect.id] = skill, skill
		-- A modifier can name the support gem instead of the skill it supports
		for _, link in ipairs(skill.effectList) do
			if link.grantedEffect.support then skills["Skill:" .. link.grantedEffect.id] = skill end
		end
	end
	return mods, skills
end

-- Reuse the artwork of the allocated passive, and the same slot icons
-- as Items and Skills. No item or skill data is fetched on hover.
local function identify(build, source, mods, skills)
	local id = source.id or ""
	local slotName = model.Text.SlotName
	local line = mods[id] and mods[id][source.stat]
	if line then
		source.location, source.detail = line.location, line.text
		if source.stat == "Condition:CanBeElusive" then
			local text = model.NormalizeLine(line.text)
			if text:match("gain elusive on kill$") then
				source.trigger, source.condition = "After a kill", "KilledRecently"
			elseif text:match("gain elusive on critical strike$") then
				source.trigger = "On critical strike"
			end
		end
		-- The condition of a modifier says less than an event such as "on Hit"
		if not source.fixed and not source.stat:match("Override$") then
			local event, chance = terms(line.text)
			source.trigger = withChance(event or source.trigger, chance)
		end
	elseif source.name == "Arctic Armour" and source.stat == "ChillOverride" then
		-- https://poedb.tw/us/Arctic_Armour
		source.trigger = "when it hits you"
	end
	local item = build.itemsTab.items[source.itemId or tonumber(id:match("^Item:(%d+)"))]
	local node = build.spec.nodes[source.nodeId or tonumber(id:match("^Tree:(%d+)"))]
	local support = id:match("^Skill:") and skills[id]
	local skill = source.skill or skills[source.name] or skills[(source.name:gsub(" minion$", ""))] or support
	source.skill = nil
	if item then
		local slot = source.location
		for name, control in pairs(build.itemsTab.slots) do
			if not slot and control.selItemId == item.id then slot = name end
		end
		source.place = item.type == "Viscera" and "part of your Wickerman" or item.type == "Tincture" and "your tincture"
			or not slot and skills["Animate Guardian"] and "held by your Animate Guardian" or slotName(slot or item.type)
		source.short = item.title
		source.itemId, source.target = item.id, "Items"
		source.icon, source.colour = build.itemsTab:GetItemIcon(item), colorCodes[item.rarity]
		-- The Wickerman's Body slot is separate from equipped Body Armour.
		-- https://poedb.tw/us/Gladiators_Heart
		if item.type == "Viscera" then
			source.viscera, source.colour = true, colorCodes.VISCERA
			source.location = "Wickerman  " .. (source.location == "Body" and "Torso" or source.location or "")
		end
	elseif node then
		if node.x and node.y then source.nodeId, source.target = node.id, "Tree" end
		source.location = node.type
		source.place = node.ascendancyName and (source.count and source.count .. " passives" or "passive") .. " in your ascendancy"
			or source.count and source.count .. " passives on your tree"
			or (node.type == "Keystone" and "keystone" or node.type == "Mastery" and "mastery" or "passive") .. " on your tree"
		source.sprite = node.sprites and node.sprites[node.type:lower() .. "Active"]
	elseif id == "Custom" or id:match("^Custom:") then
		source.target, source.blockIndex = "Custom modifiers", line and line.blockIndex
		source.name, source.location, source.custom = "Custom modifier", id:match("^Custom:(.+)"), true
		source.place = "you added it yourself"
	elseif skill and not source.location and not source.effect then
		local group, level = skill.socketGroup, skill.activeEffect.level
		source.minion = skill.minion ~= nil
		local effect = skill.activeEffect.grantedEffect
		if source.name == effect.id then source.name = effect.name end
		local slot = group and group.slot
		if slot == "" then slot = nil end
		local granted = group and group.source and (slot and slotName(slot) or group.source:match("^Tree") and "your passive tree")
		source.place = granted and "skill from " .. granted
			or (support == skill and "support gem" or "gem") .. " in " .. (slot and slotName(slot) or "your Skills tab")
		source.colour = colorCodes.GEM
		source.location = (slot and slot .. "  " or "") .. (level and support ~= skill and ("Level " .. level) or "")
		if group then
			source.icon = build.skillsTab.controls.groupList:GetRowIcon(1, nil, group)
			if isValueInArray(build.skillsTab.socketGroupList, group) then source.group, source.target = group, "Skills" end
		end
	elseif not source.location and not source.effect then
		-- A gem that another skill triggers is not in the list of active skills
		for _, group in ipairs(build.skillsTab.socketGroupList) do
			for _, gem in ipairs(group.enabled and group.gemList or { }) do
				if gem.enabled and gem.nameSpec == source.name then
					source.place = "gem in " .. (group.slot and slotName(group.slot) or "your Skills tab")
					source.group, source.target, source.colour = group, "Skills", colorCodes.GEM
				end
			end
		end
	end
end

local function modifierSources(build, row, db, stat, trigger)
	for _, mod in ipairs(db.mods[stat] or { }) do
		local text, condition
		local idle = false
		if stat:match("ExposureChance$") and type(mod.value) == "number" and mod.value < 100 then text = mod.value .. "% chance when you hit" end
		for _, tag in ipairs(mod) do
			if tag.type == "Condition" and tag.var and tag.var ~= "Combat" and tag.var ~= "Effective" then
				idle = not db:GetCondition(tag.var) == not tag.neg
				condition = not tag.neg and tag.var
				text = condition == "KilledRecently" and "After a kill" or when(tag.var, tag.neg)
				break
			end
		end
		-- A Nightblade link is shown next to its supported skill below.
		local name = mod.source ~= "Skill:SupportNightblade" and sourceName(build, mod.source)
		local source = add(row, name, text or trigger, condition, mod.sourceSlot)
		if source then
			source.id, source.stat, source.fixed = mod.source, stat, trigger ~= nil and trigger ~= "When you hit" or condition == "ChampionIntimidate"
			-- One modifier that works is enough
			source.idle = idle and source.idle ~= false
			source.minimum = stat:match("^Minimum") or stat:match("ChargesMin$")
			if stat == row.name .. "Override" and mod.type == "BASE" and type(mod.value) == "number" then
				source.detail = string.format("Applies %g%% %s.", mod.value, row.name)
			end
		end
	end
end

-- Read the same modifiers as the scan, including grants excluded by this
-- encounter. A higher maximum is useful context but cannot grant a charge.
-- https://poedb.tw/us/Swagger  https://poedb.tw/us/Savagery  https://poedb.tw/us/Rage
local function stackSources(build, env, rows, lines)
	local function from(source, line)
		-- Several passives can have the same name
		if line.nodeId and source.nodeId and source.nodeId ~= line.nodeId then source.count = (source.count or 1) + 1 end
		source.nodeId, source.itemId = line.nodeId, line.itemId
	end
	local db, output = env.player.modDB, env.player.output
	local rage = rows.multiplierRage
	for _, line in ipairs(lines) do
		local text = model.NormalizeLine(line.text)
		local kind, chance, trigger = mechanics.ChargeSource(text)
		local amount, qualifier = mechanics.RageSource(text)
		local source
		if kind then
			source = add(rows["use" .. kind .. "Charges"], line.name, (chance < 100 and chance .. "% chance " or "") .. trigger,
				trigger:match("^on kill") and "KilledRecently" or nil, line.location, line.text)
		elseif amount then
			source = add(rage, line.name, "+" .. amount .. " Rage on " .. qualifier, nil, line.location, line.text)
		end
		if source then from(source, line) end
	end
	for _, found in ipairs(grants.FortifySources(env, lines)) do
		local line = found.line
		local source = add(rows.buffFortification, line.name, found.kill and "After a kill" or terms(line.text) or "When you hit", found.kill and "KilledRecently" or nil, line.location, line.text)
		from(source, line)
	end
	if #rage.sources == 0 then modifierSources(build, rage, db, "Condition:CanGainRage") end
	-- https://poedb.tw/us/Kingmaker
	modifierSources(build, rows.buffFortification, db, "MinimumFortification")
	modifierSources(build, rage, db, "RageRegen", "Regenerates Rage")
	modifierSources(build, rage, db, "MinimumRage", "Sets a minimum amount")
	for _, kind in ipairs(model.Policy.chargeTypes) do
		local stat = kind .. "Charges"
		local row = rows["use" .. stat]
		modifierSources(build, row, db, stat .. "Min", "Sets a minimum amount")
		if (output[stat .. "Min"] or 0) > 0 then row.minimum = output[stat .. "Min"] end
		for _, mod in ipairs(db.mods[stat .. "Max"] or { }) do
			local name = sourceName(build, mod.source)
			if name and mod.type == "BASE" and type(mod.value) == "number" and mod.value > 0 then
				row.limit = { name = name, id = mod.source, location = mod.sourceSlot, stat = mod.name,
					detail = string.format("+%g to the maximum only.", mod.value) }
				break
			end
		end
	end
end

local function skillSources(env, rows)
	for _, skill in ipairs(model.ActiveSkills(env)) do
		local effect = skill.activeEffect.grantedEffect
		local function grant(row, trigger, detail)
			add(row, effect.name, trigger, nil, nil, detail, skill)
		end
		if model.Personal(skill) then
			if effect.id == "Frenzy" then grant(rows.useFrenzyCharges, "When you hit") end
			-- https://poedb.tw/us/Enduring_Cry
			if effect.id == "EnduringCry" then grant(rows.useEnduranceCharges, "When you use the Warcry") end
			for _, link in ipairs(skill.effectList) do
				local id = link.grantedEffect.id
				if id == "SupportFortify" then
					-- The link identifies a source even when uptime is unknown.
					-- https://poedb.tw/us/Fortify_Support
					grant(rows.buffFortification, "Supported by Fortify",
						"Fortify Support" .. (link.level and ", level " .. link.level or ""))
				elseif id == "VigilantStrike" then
					grant(rows.buffFortification, "When you hit")
				elseif id == "SupportOverheat" then
					rows.buffFortification.spentBy = effect.name
				elseif id == "SupportPowerChargeOnCritical" then
					grant(rows.usePowerCharges, "Supported by Power Charge on Critical")
				elseif id == "SupportArcaneSurge" or id == "SupportLifetap" then
					-- https://poedb.tw/us/Arcane_Surge_Support  https://poedb.tw/us/Lifetap_Support
					local row = id == "SupportArcaneSurge" and rows.buffArcaneSurge or rows.buffLifetap
					grant(row, "Supported by " .. row.name,
						row.name .. " Support" .. (link.level and ", level " .. link.level or ""))
				elseif id == "SupportNightblade" then
					grant(rows.buffElusive, "Supported by Nightblade")
				end
			end
		end
	end
end

local function ailmentSources(build, env, effect, lines)
	local actor = env.minion or env.player
	local output = actor.output
	local main = env.player.mainSkill
	local name = main.activeEffect.grantedEffect.name .. (env.minion and " minion" or "")
	local flags = actor.mainSkill and actor.mainSkill.skillFlags or { }
	local hitting = model.SkillEnabled(main) and flags.hit and model.HasGeneratingHit(output)
	local enemy = env.enemy.modDB
	local function hits(row, ailment, capable)
		-- https://poedb.tw/us/The_Arkhons_Tools
		if ailment == "Scorch" then
			for _, line in ipairs(lines) do
				if line.text:find("Scorching Skitterbot", 1, true) then
					local source = add(row, line.name, "with a Scorching Skitterbot", nil, line.location, line.text)
					source.nodeId, source.itemId = line.nodeId, line.itemId
				end
			end
		end
		-- Chance can include a critical strike contribution even when this
		-- skill deals no damage capable of inflicting the ailment.
		local chance = output[ailment .. "Chance"] or output[ailment .. "ChancePerHit"] or (ailment == "Chill" and 100 or 0)
		if hitting and capable and chance > 0 and not model.AilmentImmune(env, ailment) then
			local trigger = chance < 0.1 and "<0.1% chance when you hit" or string.format("%.1f%% chance when you hit", chance):gsub("%.0%%", "%%")
			add(row, name, chance >= 99.95 and "When you hit" or trigger, nil, nil, nil, main)
		end
	end
	for _, rule in ipairs(ailments) do
		local ailment = rule.name
		local value = env.player.output["Current" .. ailment] or 0
		-- PoB can know how strong it would be while the enemy does not have it
		local condition = rule.condition:match("^conditionEnemy(.+)$")
		local row = effect(rule.condition, ailment, value > 0 and enemy:GetCondition(condition), value, env.player.output["Maximum" .. ailment], rule.magnitude)
		row.percent, row.actor, row.flag = true, "enemy", condition
		hits(row, ailment, flags[ailment:lower()] and (output[ailment .. "Duration"] or 0) > 0)
		modifierSources(build, row, env.player.modDB, ailment .. "Override")
	end
	for _, pair in ipairs({ { "Bleed", "Bleeding" }, { "Poison", "Poisoned" }, { "Ignite", "Ignited" }, { "Freeze", "Frozen" } }) do
		local ailment, condition = unpack(pair)
		local row = effect("conditionEnemy" .. condition, ailment, enemy:GetCondition(condition))
		row.actor, row.flag = "enemy", condition
		hits(row, ailment, (output[ailment .. "DPS"] or 0) > 0 or ailment == "Freeze" and flags.freeze)
		modifierSources(build, row, enemy, "Condition:" .. condition)
	end
end

-- Counters that describe the effect itself instead of what it does.
local function counters(row)
	local kind = row.var:match("^use(%a+)Charges$") or row.var:match("^minionsUse(%a+)Charges$")
	if kind then
		return { [kind .. "Charges"] = true, ["Removable" .. kind .. "Charges"] = true, TotalCharges = true, RemovableTotalCharges = true }
	end
	if row.var == "buffElusive" then return { ElusiveEffectMod = true } end
	return { [row.var == "multiplierRage" and "Rage" or row.var == "buffFortification" and "FortificationStacks" or "Current" .. row.name] = true }
end

local function sameResults(before, after, ignored)
	local function same(first, second)
		for key, value in pairs(first) do
			local other = second[key]
			-- Full DPS is only added to the base output. It is compared separately.
			if type(value) ~= "table" and value ~= other and not ignored[key] and not key:match("^Full") then
				if type(value) ~= "number" or type(other) ~= "number" or math.abs(value - other) > 1e-9 * math.max(math.abs(value), math.abs(other)) then
					return false
				end
			end
		end
		return true
	end
	if not (same(before, after) and same(after, before)) then return false end
	for _, part in ipairs({ "MainHand", "OffHand", "Minion" }) do
		local first, second = before[part] or { }, after[part] or { }
		if not (same(first, second) and same(second, first)) then return false end
	end
	return true
end

local function amountOf(row, env, name)
	local actor = env[row.actor == "minion" and "minion" or "player"]
	return actor and actor.output[name]
end
local function isActive(row, env)
	if row.other then return false end
	if row.stat then return (amountOf(row, env, row.stat) or 0) > 0 end
	if row.multiplier then return env.player.modDB:Sum("BASE", nil, row.multiplier) > 0 end
	-- Without a known state, assume the effect does not depend on the setting.
	if not row.flag or not env[row.actor] then return true end
	local db = env[row.actor].modDB
	-- The engine takes either of the two
	return db:GetCondition(row.flag) or row.flag == "ArcaneSurge" and db.conditions.AffectedByArcaneSurge
end

-- Damage of the main skill and of its minions. Absolution does both.
function M.Damage(output)
	return (output.CombinedDPS or 0) + (output.Minion and output.Minion.CombinedDPS or 0)
end

-- What an effect adds on top of everything else: damage first, unless it does far
-- more for your survival. Returns the text, the change in damage, the change in the
-- text, and the other half when that also matters.
-- The last result has every change apart, for the charts.
local function gain(before, after)
	local function change(with, without)
		return without > 0 and without < math.huge and with < math.huge and (with / without - 1) * 100 or 0
	end
	local function label(size, name) return math.abs(size) >= 0.5 and plainText.Change(size, name) or nil end
	local damage = change(M.Damage(before), M.Damage(after))
	local with, without = before.TotalEHP or 0, after.TotalEHP or 0
	local life = change(with, without)
	local damageText, lifeText = label(damage, "damage"), label(life, "Effective Hit Pool")
	if (with == math.huge) ~= (without == math.huge) then
		life = with == math.huge and math.huge or -100
		lifeText = with == math.huge and "unlimited Effective Hit Pool" or "no more unlimited Effective Hit Pool"
	end
	-- To or from unlimited is not a percentage
	local limited = (with == math.huge) == (without == math.huge)
	local gains = { { name = "damage", change = damage, text = damageText, with = M.Damage(before), without = M.Damage(after) },
		{ name = "Effective Hit Pool", change = limited and life or nil, text = lifeText, with = with, without = without } }
	if damageText and not (lifeText and math.abs(life) >= 3 * math.abs(damage)) then return damageText, damage, damage, lifeText, gains end
	return lifeText, damageText and damage or 0, life, lifeText and damageText, { gains[2], gains[1] }
end

-- Make a calculation act as if the build did not have an effect. Lookups of the hidden
-- names find nothing, and what the calculation adds to them is dropped.
local function hide(db, names)
	while db do
		for _, store in ipairs({ db.mods, db.conditions, db.multipliers }) do
			for name in pairs(names) do store[name] = nil end
			setmetatable(store, { __newindex = function(self, name, value)
				if not names[name] then rawset(self, name, value) end
			end, __index = store == db.mods and function(_, name) return names[name] and { } or nil end or nil })
		end
		db = db.parent
	end
end

local function dropCurses(skills)
	for _, skill in ipairs(skills) do
		for index = #(skill.buffList or { }), 1, -1 do
			local kind = skill.buffList[index].type
			if kind == "Curse" or kind == "CurseBuff" then table.remove(skill.buffList, index) end
		end
	end
end

-- Everything that gives this effect or shows that you have it
local function namesOf(row)
	if row.var == "conditionEnemyCursed" then return { ExtraCurse = true } end
	local names = { }
	if row.flag then
		-- "Condition:Adrenaline" turns on the flag "Adrenaline"
		names[row.flag], names["Condition:" .. row.flag], names["AffectedBy" .. row.flag] = true, true, true
	end
	if row.percent then names["Multiplier:" .. row.name .. "Effect"] = true end
	if row.exposure then names[row.name:gsub(" ", "")] = true end
	-- What the build always keeps
	local kind = row.var:match("^use(%a+)Charges$") or row.var:match("^minionsUse(%a+)Charges$")
	if kind then
		names[kind .. "ChargesMin"], names[row.stat .. "Min"], names["HaveMaximum" .. kind .. "Charges"] = true, true, true
		names["Minimum" .. kind .. "ChargesIsMaximum" .. kind .. "Charges"] = true
	end
	if row.stat == "Rage" then names.MinimumRage = true end
	if row.var == "buffFortification" then names.MinimumFortification = true end
	return names
end

-- Run a function while every calculation leaves this effect out, also the ones that a
-- calculation starts by itself for a triggered skill.
local function without(calcs, row, run)
	local names, curses = namesOf(row), row.var == "conditionEnemyCursed"
	local initEnv, createMinionSkills = calcs.initEnv, calcs.createMinionSkills
	function calcs.initEnv(...)
		local result = { initEnv(...) }
		local env = result[1]
		if curses then dropCurses(env.player.activeSkillList) end
		if row.actor ~= "minion" then hide(curses and env.player.modDB or env[row.actor or "player"].modDB, names) end
		return unpack(result, 1, 4)
	end
	function calcs.createMinionSkills(env, skill)
		if row.actor == "minion" then hide(skill.minion.modDB, names) end
		createMinionSkills(env, skill)
		if curses then dropCurses(skill.minion.activeSkillList) end
	end
	local ok, result = pcall(run)
	calcs.initEnv, calcs.createMinionSkills = initEnv, createMinionSkills
	if not ok then error(result, 0) end
	return result
end

-- Mirages reuse skills from earlier calculations, so a measurement starts without any and
-- leaves none behind.
local function isolated(run, ...)
	local cached = GlobalCache.cachedData
	local saved = cached.CALCULATOR
	cached.CALCULATOR = { }
	local ok, result = pcall(run, ...)
	cached.CALCULATOR = saved
	if not ok then error(result, 0) end
	return result
end

local function calculate(build)
	local env = build.calcsTab.calcs.initEnv(build, "CALCULATOR")
	build.calcsTab.calcs.perform(env)
	return env
end

-- The build as it is now, calculated in the same way as the measurements and once for
-- every change of the build. `full` includes Full DPS.
local bases = setmetatable({ }, { __mode = "k" })
local function baseOutput(build, measured, full)
	local current = build.calcsTab.miscCalculator
	bases[current] = bases[current] or { }
	local key = full and "full" or measured.mainSocketGroup
	bases[current][key] = bases[current][key] or (full and isolated(current[1]) or isolated(calculate, measured).player.output)
	return bases[current][key]
end

-- Calculate the build without one effect, or with one that is left out. An effect that
-- the build provides by itself is hidden from the calculation. Returns nothing when it
-- is still in use then. `none` means that every other result stays the same.
-- `group` is the socket group that does your damage when the main skill does none.
function M.Impact(config, row, group)
	local build, input = config.build, config.input
	local calcFunc, fullBase = build.calcsTab:GetMiscCalculator()
	local measured = group and setmetatable({ mainSocketGroup = group }, { __index = build }) or build
	local calcBase = baseOutput(build, measured)
	if (fullBase.FullDPS or 0) > 0 then fullBase = baseOutput(build, build, true) end
	local option = model.optionsByName[row.var]
	local buildFlag, saved = build.buildFlag, { }
	local function change(var, value)
		if saved[var] == nil then saved[var] = { value = input[var] } end
		input[var] = value
	end
	-- The build has it without a setting
	local own = row.active and not row.configured
	local off = not row.configured and not own
	if off then
		change(row.var, row.on == nil and true or row.on)
		for _, parent in ipairs(row.requires or { }) do
			if not input[parent] and model.optionsByName[parent].type == "check" then change(parent, true) end
		end
		for var, value in pairs(row.with or { }) do
			if input[var] == nil then change(var, value) end
		end
	elseif not own then
		if row.amountVar then change(row.amountVar, nil) end
		change(row.var, nil)
		if option and option.defaultState then input[row.var] = false end
		if option and option.type == "list" then input[row.var] = option.list[option.defaultIndex or 1].val end
	end
	local ok, result = pcall(function()
		config:BuildModList()
		local calcs = build.calcsTab.calcs
		local function measure() return isolated(calculate, measured) end
		local env = own and without(calcs, row, measure) or measure()
		local kept
		if not off and not own and isActive(row, env) then
			-- The build can keep a smaller number by itself, such as its minimum charges
			local name = row.stat or row.percent and "Current" .. row.name
			local amount = name and amountOf(row, env, name)
			local before = row.actor == "minion" and calcBase.Minion or calcBase
			kept = amount and amount < (before[name] or 0) and amount or nil
			own, env = true, without(calcs, row, measure)
		end
		if not off and isActive(row, env) then return end
		local same = sameResults(calcBase, env.player.output, counters(row))
		local text, damage, change, also, gains
		if not same then
			if off then text, damage, change, also, gains = gain(env.player.output, calcBase) else text, damage, change, also, gains = gain(calcBase, env.player.output) end
		end
		-- The effect can matter to another skill in Full DPS, or do the opposite there
		if (fullBase.FullDPS or 0) > 0 and (not text or row.manualValue) then
			local function measureFull() return isolated(calcFunc) end
			local full = own and without(calcs, row, measureFull) or measureFull()
			local with, base = off and full.FullDPS or fullBase.FullDPS, off and fullBase.FullDPS or full.FullDPS
			local fullChange = base > 0 and (with / base - 1) * 100 or 0
			if math.abs(fullChange) >= 0.5 and (not text or damage * fullChange < 0) then
				text, damage, change, also = plainText.Change(fullChange, "Full DPS"), fullChange, fullChange, text
				gains = gains or { }
				t_insert(gains, 1, { name = "Full DPS", change = fullChange, text = text, with = with, without = base })
			end
			same = same and full.FullDPS == fullBase.FullDPS and full.FullDotDPS == fullBase.FullDotDPS
		end
		return { text = text, also = also, gains = gains, damage = damage, change = change, off = off, own = own, anyway = own and row.configured, kept = kept, none = same and not own, small = not off and (own or not same) and not text }
	end)
	for var, entry in pairs(saved) do input[var] = entry.value end
	config:BuildModList()
	build.buildFlag = buildFlag
	if not ok then ConPrintf("Could not check the impact of %s: %s", row.name, tostring(result)) end
	return ok and result or nil
end

-- The boss fight of a setup with its current damage, including the boss time.
function M.Fight(config, summary)
	local pace = copyTable(summary.pace)
	if pace.tier and summary.damageSkill then
		pace.dps = (config.build.calcsTab.mainOutput.FullDPS or 0) * pace.activity
		pace.bossTime = pace.dps > 0 and pace.life / pace.dps or nil
	elseif pace.tier then pace.bossTime, pace.dps = model.Policy.BossTime(pace, config.build.calcsTab.mainEnv) end
	return pace
end

-- The Life bar for a card about Low Life: from which part it counts, and how much is not reserved
function M.Life(config, row)
	if row.var == "conditionEnemyLowLife" then return { enemy = true, low = data.misc.LowPoolThreshold * 100, free = 100 } end
	local env = config.build.calcsTab.mainEnv
	local out = env and env.player.output
	if row.var ~= "conditionLowLife" or not out or (out.Life or 0) <= 1 then return end
	local low, free = out.LowLifePercentage or data.misc.LowPoolThreshold * 100, 100 * (out.LifeUnreserved or 0) / out.Life
	return { low = low, free = free, held = row.active and free > low }
end

-- One card for the flasks you use in a boss fight, the one that covers least first.
function M.Flasks(config, summary)
	local pace = #(summary.flasks or { }) > 0 and M.Fight(config, summary)
	if not pace or not pace.bossTime then return end
	local row = { var = "flasks", name = "Flasks", title = "Flasks", value = "On", active = true, flasks = { }, sources = { } }
	for _, flask in ipairs(summary.flasks) do
		-- You can delete a flask before the next scan
		if config.build.itemsTab.items[flask.id] then
			local time, total, active = model.Policy.FlaskTime(flask, pace)
			t_insert(row.flasks, { name = flask.name, id = flask.id, time = time, share = time / total, active = active })
			row.total = total
		end
	end
	if not row.total then return end
	table.sort(row.flasks, function(a, b)
		if a.share ~= b.share then return a.share < b.share end
		return a.id < b.id
	end)
	for _, flask in ipairs(row.flasks) do
		local source = { name = flask.name, itemId = flask.id }
		identify(config.build, source, { }, { })
		t_insert(row.sources, source)
	end
	return row
end

-- Calculates one step of what your flasks add, and returns the result after the last
-- one. You use them together, so the flask that covers least runs out first. Every
-- step turns off one more, with the settings that only that flask provides.
function M.FlaskImpact(config, row, summary)
	local build, input, slots = config.build, config.input, config.build.itemsTab.slots
	local calcFunc = build.calcsTab:GetMiscCalculator()
	local calcBase = baseOutput(build, build, summary.damageSkill ~= nil)
	local function damage(output) return summary.damageSkill and (output.FullDPS or 0) or M.Damage(output) end
	local with = damage(calcBase)
	row.step = (row.step or 0) + 1
	row.sum = row.sum or with * row.flasks[1].share
	local buildFlag, saved, active = build.buildFlag, { }, { }
	for index = 1, row.step do
		local item = build.itemsTab.items[row.flasks[index].id]
		for slot, control in pairs(slots) do
			if control.selItemId == item.id and slot:match("^Flask") then active[control], control.active = control.active or false, false end
		end
		for _, entry in ipairs(summary) do
			if entry.about and entry.about.flask == item.name and input[entry.var] and saved[entry.var] == nil then
				saved[entry.var], input[entry.var] = input[entry.var], nil
			end
		end
	end
	local ok, output = pcall(function()
		config:BuildModList()
		return isolated(calcFunc, nil, summary.damageSkill ~= nil)
	end)
	for control, value in pairs(active) do control.active = value end
	for var, value in pairs(saved) do input[var] = value end
	config:BuildModList()
	build.buildFlag = buildFlag
	if not ok then
		ConPrintf("Could not check the flasks: %s", tostring(output))
		return { }
	end
	local following = row.flasks[row.step + 1]
	row.sum = row.sum + damage(output) * ((following and following.share or 1) - row.flasks[row.step].share)
	if following then return end
	local text, _, change, _, gains = gain(calcBase, output)
	if summary.damageSkill then
		local without = damage(output)
		change = without > 0 and (with / without - 1) * 100 or 0
		text = math.abs(change) >= 0.5 and plainText.Change(change, "Full DPS") or nil
		gains = { { name = "Full DPS", change = change, text = text, with = with, without = without } }
	end
	return { text = text, gains = gains, damage = change, change = change, small = not text, average = with > 0 and row.sum / with or nil }
end

-- Effects in use first, the ones that change nothing last. Both groups start with the
-- largest change, after the settings that need a check.
function M.Sort(list, changes)
	changes = changes or { }
	local function size(row)
		local change = changes[row.var] or 0
		return row.active and math.abs(change) or change
	end
	table.sort(list, function(a, b)
		if a.folded ~= b.folded then return not a.folded end
		if a.active ~= b.active then return a.active end
		if a.noImpact ~= b.noImpact then return a.noImpact == true end
		local first, second = size(a), size(b)
		if first ~= second then return first > second end
		return a.title < b.title
	end)
	return list
end

-- The setting's own name, or a short one for the conditions PoB knows.
local function settingName(option, env)
	local spec = model.Conditions[option.var]
	local condition = spec and spec.flag:match("^Condition:(.+)$")
	local name, question = M.SettingName(option.label)
	if condition and not question then
		return (spec.actor == "minion" and "Minion " or spec.actor == "enemy" and "Enemy " or "") .. words(condition)
	end
	-- "Enable buffs" and the like only make sense together with their skill.
	for _, skill in ipairs(type(option.ifSkill) == "table" and option.ifSkill or { option.ifSkill }) do
		if env.skillsUsed[skill] and not name:find(skill, 1, true) then return skill .. ": " .. name end
	end
	return name
end

-- Modifiers in your build that only work while this setting is on. PoB shows
-- some settings by the name of a modifier alone, so look for the exact condition.
local used = { ifCond = "conditionsUsed", ifMinionCond = "minionConditionsUsed", ifEnemyCond = "enemyConditionsUsed",
	ifMult = "multipliersUsed", ifEnemyMult = "enemyMultipliersUsed" }
local function bonuses(env, option)
	local found = { }
	for key, list in pairs(used) do
		for _, var in ipairs(type(option[key]) == "table" and option[key] or { option[key] }) do
			for _, mod in ipairs(env[list][var] or { }) do
				if mod.source and mod.source ~= "Config" and mod.source ~= "Base" then
					for _, tag in ipairs(mod) do
						if not tag.neg and (tag.var == var or tag.varList and isValueInArray(tag.varList, var)) then t_insert(found, mod) break end
					end
				end
			end
		end
	end
	table.sort(found, function(a, b) return a.source .. a.name < b.source .. b.name end)
	return found
end

local function supportedBy(skill, name)
	for _, link in ipairs(skill.effectList) do
		if link.grantedEffect.support and link.grantedEffect.name == name then return true end
	end
	return false
end

-- The modifier that grants this effect, read in the same way as the scan does.
local function grantSource(row, lines, evidence)
	local kind, found = row.var:match("^use(%a+)Charges$"), false
	for _, line in ipairs(lines) do
		if not evidence or evidence:find(line.source, 1, true) == 1 or line.itemId and evidence:find(line.name, 1, true) then
			for part in (StripEscapes(line.text) .. "\n"):gmatch("([^\n]+)\n") do
				local grant = grants.Parse(model.NormalizeLine(part))
				local match = grant and kind and grant.charges and isValueInArray(grant.charges, kind)
				-- "Warcries have 5% Chance to grant an Endurance, Frenzy or Power Charge per Power" https://poedb.tw/us/Mob_Mentality
				if kind and not evidence and part:match("^Warcries .- to grant an? [%a, ]*" .. kind .. "[%a, ]* Charge") then grant, match = grant or { }, true end
				for _, entry in ipairs(grant and grant.actor == "player" and not grant.others and grant.effects or { }) do match = match or entry[2] == row.var end
				if match then
					local event, chance = terms(part)
					local source = add(row, line.name, withChance(event, chance), grant.event == "kill" and "KilledRecently" or nil, line.location, part)
					source.nodeId, source.itemId = line.nodeId, line.itemId
					found = true
				end
			end
		end
	end
	return found
end

-- What the rule of a setting names as its source
local function namedSource(entry)
	return entry.about and entry.about.evidence or entry.reason:match("^[^\n]*")
end

-- Find that source in the build.
local function scanSource(row, evidence, lines, skills)
	if grantSource(row, lines, evidence) then return end
	for _, line in ipairs(lines) do
		if evidence:find(line.source, 1, true) == 1 or line.itemId and evidence:find(line.name, 1, true) then
			local source = add(row, line.name, nil, nil, line.location)
			source.nodeId, source.itemId = line.nodeId, line.itemId
			return
		end
	end
	local best
	for name, skill in pairs(skills) do
		if evidence:find(name, 1, true) and (not best or #name > #best or #name == #best and name < best) and skill.activeEffect.grantedEffect.name == name then best = name end
	end
	if best then add(row, best, nil, nil, nil, nil, skills[best]) end
end

-- Settings that have no card of their own. The overview measures each one, shows it
-- when it changes your damage or survivability, and folds it away when it does not.
function M.Others(config, edited, summary, rows)
	local build, env = config.build, config.build.calcsTab.mainEnv
	local list, present = { }, { }
	if not env or not env.player.output or not summary.checked then return list end
	local flags = env.player.mainSkill.skillFlags or { }
	local hitter = flags.totem and "Totems" or flags.mine and "mines" or flags.trap and "traps" or env.minion and "minions"
	local was = summary.was or { }
	for _, row in ipairs(rows) do
		present[row.var] = row
		row.was = not row.edited and was[row.amountVar or row.var]
		if row.amountVar and row.amountVar ~= row.var then
			present[row.amountVar] = { sources = { true } }
			-- The rule can answer for the number instead of the checkbox
			local switch, number = summary.checked[row.var], summary.checked[row.amountVar]
			if number and number.about and next(number.about) and not (switch and switch.about and next(switch.about)) then row.about = number.about end
		end
	end
	local lines = scan.SourceLines(env)
	local mods, skills = sourceIndex(env, lines, config.customModLines)
	local function identifyAll(row)
		for _, source in ipairs(row.sources) do
			identify(build, source, mods, skills)
			if source.custom then row.custom = true end
		end
	end
	for _, line in ipairs(scan.FlaskLines(env)) do t_insert(lines, line) end
	for _, option in ipairs(require("Modules.ConfigOptions")) do
		local var = option.var
		local checked = var and (summary.checked[var] or edited(var) and config.input[var] and option.type ~= "list" and option.type ~= "text" and { })
		local changed = checked and not edited(var) and checked.changed
		if checked and present[var] and checked.changed then
			checked = nil
		elseif checked and present[var] then
			local row = present[var]
			row.with = checked.with
			-- Show what the full amount would add
			row.answer, row.question, row.about = checked.answer, checked.question, row.about or checked.about
			row.on, row.requires, row.reason = row.amountVar == var and row.maximum or checked.on, checked.requires, checked.reason
			row.hitter = hitter
			local known = #row.sources
			local main = row.stat and row.active and checked.reason and namedSource(checked)
			for _, source in ipairs(row.sources) do
				-- The scan names the main source of your charges first
				if source == true or not source.minimum and (not main or main:find(source.name, 1, true)) then known = nil end
			end
			if known and checked.reason then
				scanSource(row, namedSource(checked), lines, skills)
				for index = known + 1, #row.sources do identify(build, row.sources[index], mods, skills) end
			end
		elseif checked then
			local value = config.input[var]
			local on = value ~= nil and value ~= false and value ~= 0
			if option.type == "list" and not checked.changed then on = value == checked.on end
			if changed then on = false end
			local name = settingName(option, env)
			local row = { var = var, name = name, title = name, other = true, active = on, configured = on, edited = edited(var), sources = { },
				on = checked.on, with = checked.with, requires = checked.requires, choice = checked.choice, manualValue = checked.manual,
				random = checked.random, list = option.type == "list", hitter = hitter }
			if option.type ~= "check" and option.type ~= "list" then
				row.amountVar, row.amount, row.requested = var, on and value or changed and changed.amount or 0, on and value or nil
				local _, _, scale = guided.Bounds(row, build)
				row.scale = scale ~= 1 and scale or nil
			end
			-- https://poedb.tw/us/Trinity_Support  https://poedb.tw/us/Unholy_Trinity_Support
			row.maximum = var:match("ResonanceCount$") and 50 or nil
			row.value = row.amount and row.amount .. (row.maximum and " / " .. row.maximum or "") or on and "On" or "Off"
			if on and (option.type == "list" or row.scale) then row.value = model.Text.ValueLabel(var, option, value) end
			row.reason, row.changed = checked.reason, changed or nil
			row.answer, row.question, row.about = checked.answer, checked.question, checked.about
			if changed then
				row.value = changed.now or "Not set"
				-- Without a number PoB counts all your Totems, so nothing is left out
				if var == "TotemsSummoned" and not changed.now and (env.player.output.TotemsSummoned or 0) > 0 then
					row.always, row.active, row.changed, row.amount = true, true, nil, env.player.output.TotemsSummoned
					row.maximum, row.value = row.amount, row.amount .. " / " .. row.amount
					row.about = { on = "PoB counts all the Totems you can have", onMore = "You had " .. changed.before .. " before. Enter a lower number if you don't keep them all up." }
				end
			end
			if row.reason then
				scanSource(row, namedSource(checked), lines, skills)
			else
				for _, mod in ipairs(bonuses(env, option)) do
					local source = add(row, sourceName(build, mod.source), nil, nil, mod.sourceSlot)
					if source then source.id, source.stat, row.bonus, source.fixed = mod.source, mod.name, true, true end
				end
				-- The scan can leave out a source without a reason, such as one that needs your own hits
				if not row.bonus and not grantSource(row, lines) then
					for _, name in ipairs(type(option.ifSkill) == "table" and option.ifSkill or { option.ifSkill }) do
						if skills[name] then add(row, name, nil, nil, nil, nil, skills[name]) break end
						for _, skill in ipairs(#row.sources == 0 and model.ActiveSkills(env) or { }) do
							if model.Personal(skill) and supportedBy(skill, name) then add(row, skill.activeEffect.grantedEffect.name, nil, nil, nil, nil, skill) break end
						end
					end
				end
			end
			row.was = not row.edited and was[var]
			-- A setting of a support gem belongs to the skill it is linked to
			for _, source in ipairs(row.sources) do
				local gem = source.skill and not source.trigger and row.title:match("^(.-): ")
				if gem and supportedBy(source.skill, gem) then source.trigger = "Supported by " .. gem end
			end
			if on or not checked.missing or row.bonus or row.manualValue then
				identifyAll(row)
				t_insert(list, row)
			end
		end
	end
	return list
end

function M.Collect(config, edited, summary)
	local build = config.build
	local env = build.calcsTab.mainEnv
	if not env or not env.player.output then return { } end
	local db, enemy, out = env.player.modDB, env.enemy.modDB, env.player.output
	local rows, order = { }, { }
	local function effect(var, name, on, number, maximum, amountVar)
		local row = { var = var, name = name, active = not not on, amount = number, maximum = maximum, amountVar = amountVar, sources = { } }
		rows[var] = row
		t_insert(order, row)
		return row
	end
	for _, kind in ipairs(model.Policy.chargeTypes) do
		-- Some items turn these into Absorption, Affliction or Brutal Charges
		local count, resolved = model.Policy.EffectiveCharges(env, kind)
		count = count or 0
		effect("use" .. kind .. "Charges", resolved .. " Charges", count > 0, count, out[resolved .. "ChargesMax"], "override" .. kind .. "Charges").stat = resolved .. "Charges"
	end
	for _, kind in ipairs({ "Siphoning", "Challenger", "Blitz" }) do
		local stat = kind .. "Charges"
		effect("use" .. stat, kind .. " Charges", (out[stat] or 0) > 0, out[stat] or 0, out[stat .. "Max"], "override" .. stat).stat = stat
	end
	for _, kind in ipairs(env.minion and model.Policy.chargeTypes or { }) do
		local stat, minion = kind .. "Charges", env.minion.output
		local row = effect("minionsUse" .. stat, "Minion " .. kind .. " Charges", (minion[stat] or 0) > 0, minion[stat] or 0, minion[stat .. "Max"], "minionsOverride" .. stat)
		row.stat, row.actor = stat, "minion"
	end
	effect("multiplierRage", "Rage", (out.Rage or 0) > 0, out.Rage or 0, out.MaximumRage, "multiplierRage").stat = "Rage"
	effect("buffFortification", "Fortification", db:GetCondition("Fortified"), out.FortificationStacks or 0,
		out.MaximumFortification or db:Override(nil, "MaximumFortification") or db:Sum("BASE", nil, "MaximumFortification"), "overrideFortification")
	local lines = scan.SourceLines(env)
	local mods, skills = sourceIndex(env, lines, config.customModLines)
	stackSources(build, env, rows, lines)
	ailmentSources(build, env, effect, lines)
	local skill = env.player.mainSkill
	local mainName = model.SkillEnabled(skill) and skill.activeEffect.grantedEffect.name
	if mainName and skill.skillTypes[SkillType.GainsIntensity] then
		local function intensity(var, name, maximum, trigger)
			local count = db:Sum("BASE", nil, "Multiplier:" .. name)
			local row = effect(var, words(name), count > 0, count, maximum, var)
			row.multiplier = "Multiplier:" .. name
			add(row, mainName, trigger, nil, nil, nil, skill)
		end
		intensity("intensifyIntensity", "Intensity", skill.skillModList:Sum("BASE", skill.skillCfg, "Multiplier:IntensityLimit"), "+1 Intensity per cast")
		for _, link in ipairs(skill.effectList) do
			if link.grantedEffect.id == "SupportOverloadedIntensity" then
				intensity("OverloadedIntensity", "OverloadedIntensity", 3, "After losing 6 Intensity")
			end
		end
	end
	for _, element in ipairs({ "Fire", "Cold", "Lightning" }) do
		local stat = element .. "Exposure"
		local row = effect("conditionEnemy" .. stat, element .. " Exposure", enemy:GetCondition("Has" .. stat))
		row.exposure, row.actor, row.flag = env.enemy.output[stat], "enemy", "Has" .. stat
		if row.exposure then
			-- With curses and other effects on the enemy, before Penetration
			local resist, names = element .. "Resist", { element .. "Resist", "ElementalResist" }
			if not enemy:Override(nil, resist) and not db:Flag(nil, "Enemy" .. resist .. "EqualToYours") then
				local total, scale = enemy:Sum("BASE", nil, unpack(names)), math.max(calcLib.mod(enemy, nil, unpack(names)), 0)
				local function limit(value) return math.max(math.min(value * scale, data.misc.EnemyMaxResist), data.misc.ResistFloor) end
				row.resist = { before = limit(total - row.exposure), after = limit(total) }
			end
			for _, entry in ipairs(enemy:Tabulate("BASE", nil, stat)) do
				if entry.mod.source == "Config" then row.configExposure = entry.value end
				if entry.mod.source == env.enemy.output[stat .. "Source"] then
					row.baseExposure = math.min(row.baseExposure or math.huge, entry.value)
				end
			end
		end
		add(row, sourceName(build, env.enemy.output[stat .. "Source"]))
		modifierSources(build, row, enemy, stat)
		modifierSources(build, row, db, stat .. "Chance", "When you hit")
		if #row.sources == 0 and mainName and skill.skillFlags["apply" .. stat] then add(row, mainName, "When you hit", nil, nil, nil, skill) end
	end
	local elusive = effect("buffElusive", "Elusive", db:GetCondition("Elusive"), round(out.ElusiveEffectMod or 0), nil, "overrideBuffElusive")
	elusive.percent = true
	for var, spec in pairs(model.Conditions) do
		if env[spec.actor] and (var:match("^buff") or spec.actor ~= "player" or var == "conditionFullLife" or var == "conditionLeeching") then
			local actorDB = env[spec.actor].modDB
			local condition = spec.flag:match("^Condition:(.+)$") or spec.flag
			local prefix = spec.actor == "minion" and "Minion " or spec.actor == "enemy" and "Enemy " or ""
			local name = prefix .. words(condition)
			if not var:match("^buff") and model.optionsByName[var] then name = settingName(model.optionsByName[var], env) end
			local row = rows[var] or effect(var, name, actorDB:GetCondition(condition))
			row.actor, row.flag = spec.actor, condition
			modifierSources(build, row, actorDB, spec.flag)
		end
	end
	local lifetap = effect("buffLifetap", "Lifetap", db:GetCondition("Lifetap"))
	lifetap.actor, lifetap.flag = "player", "Lifetap"
	modifierSources(build, lifetap, db, "Condition:Lifetap")
	-- An available Elusive trigger is distinct from the active buff.
	-- https://poedb.tw/us/Elusive
	modifierSources(build, rows.buffElusive, db, "Condition:CanBeElusive")
	-- CalcOffence sets these enemy conditions when evaluating Elemental Equilibrium.
	-- https://poedb.tw/us/Elemental_Equilibrium
	if mainName and not env.configInput.EEIgnoreHitDamage and skill.skillModList:Flag(skill.skillCfg, "ElementalEquilibrium") then
		for _, element in ipairs({ "Fire", "Cold", "Lightning" }) do
			local row = rows["enemyConditionHitBy" .. element .. "Damage"]
			if row.active and (out[element .. "HitAverage"] or 0) > 0 then
				add(row, mainName, "Hits with " .. element .. " damage", nil, nil, nil, skill)
				modifierSources(build, row, db, "ElementalEquilibrium")
			end
		end
	end
	-- CalcPerform sets these conditions directly rather than adding a
	-- Condition modifier. Follow the same provider as the active calculation.
	-- https://poedb.tw/us/Chaos_Inoculation  https://poedb.tw/us/Essentia_Sanguis
	if out.ChaosInoculation then
		modifierSources(build, rows.conditionFullLife, db, "ChaosInoculation", "Your maximum Life is 1")
	end
	if db:Flag(nil, "CanLeechEnergyShieldOnFullEnergyShield") then
		modifierSources(build, rows.conditionLeeching, db, "CanLeechEnergyShieldOnFullEnergyShield", "Even at full Energy Shield")
	end
	if db:Flag(nil, "CanLeechLifeOnFullLife") and not db:Flag(nil, "GhostReaver") then
		modifierSources(build, rows.conditionLeeching, db, "CanLeechLifeOnFullLife", "Even at full Life")
	end
	-- CalcSetup also derives Burning from Ignite. https://poedb.tw/us/Ignite
	if rows.conditionEnemyIgnited.active and rows.conditionEnemyBurning.active then
		local source = add(rows.conditionEnemyBurning, "Ignite", "Enemy is ignited")
		source.target, source.effect, source.cause = "Configuration", "conditionEnemyIgnited", rows.conditionEnemyIgnited
	end
	for _, curse in ipairs(env.curseSlots or { }) do
		add(rows.conditionEnemyCursed, curse.name, curse.isMark and "This Mark is on the enemy" or "This Curse is on the enemy")
	end
	skillSources(env, rows)
	local list = { }
	for _, row in ipairs(order) do
		local var = row.var
		row.configured = not not (config.input[var] and config.input[var] ~= 0)
		row.edited = edited and (edited(var) or edited(row.amountVar))
		-- A skill that works together with your main skill can be the one that applies it
		local about = summary and summary[var] and summary[var].about
		if about and about.hitter and skills[about.hitter] then add(row, about.hitter, "When you hit", nil, nil, nil, skills[about.hitter]) end
		row.requested = row.configured and config.input[row.amountVar] or nil
		if row.requested == 0 then row.requested = nil end
		if row.active or row.configured or row.edited or #row.sources > 0 then
			for _, source in ipairs(row.sources) do
				identify(build, source, mods, skills)
				if source.custom then row.custom = true end
			end
			-- Name the source that provides the effect now. A boss gives no kills.
			local boss, sources = config.configSets[config.activeConfigSetId].autoActivity == "boss", { }
			row.atMinimum = row.active and row.minimum and row.amount == row.minimum
			local function rank(source)
				return boss and source.condition == "KilledRecently" and 4 or row.active and source.idle and 3
					or source.minimum and (row.atMinimum and 0 or 2) or 1
			end
			for place = 0, 4 do
				for _, source in ipairs(row.sources) do
					if rank(source) == place then t_insert(sources, source) end
				end
			end
			row.sources = sources
			if row.limit then
				identify(build, row.limit, mods, skills)
				row.limit.location = (row.limit.location or "") .. "  Maximum only"
			end
			if row.exposure then
				row.value = string.format("%g%% Resistance", row.exposure)
			elseif row.percent then
				row.value = row.active and string.format(ailmentTexts[row.name][2], row.amount) or "Off"
			elseif row.amount then
				row.value = row.amount .. (row.maximum and (" / " .. row.maximum) or "")
			else
				row.value = row.active and "On" or "Off"
			end
			-- The short name also finds the matching modifiers and results
			row.title = ailmentTexts[row.name] and ailmentTexts[row.name][1] or row.name
			t_insert(list, row)
		end
	end
	return M.Sort(list)
end

return M
