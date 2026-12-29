-- Path of Building
--
-- Reads any "<chance> to <effect> for <duration> <trigger> <condition>" modifier,
-- so a source does not need a rule of its own to be found. PoB's modifier parser
-- decides whether the condition holds. What it cannot confirm becomes a question.
local model = require("Modules.ConfigAutoModel")
local policy = model.Policy
local t_insert = table.insert
local m_min = math.min
local m_max = math.max

local Grants = { }

-- Durations are the game's defaults, for modifiers that do not state their own.
local enemyEffects = {
	{ "unnerved?", "conditionEnemyUnnerved", "Unnerve", 4 },
	{ "intimidated?", "conditionEnemyIntimidated", "Intimidate", 4 },
	{ "taunte?d?s?", "conditionEnemyTaunted", "Taunt", 3 }, -- https://poedb.tw/us/Taunt
	{ "maime?d?", "conditionEnemyMaimed", "Maim", 4 },
	{ "hindere?d?", "conditionEnemyHindered", "Hinder", 4 }, -- https://poedb.tw/us/Hinder
	{ "blinde?d?", "conditionEnemyBlinded", "Blind", 4 }, -- https://poedb.tw/us/Blind
	{ "crushe?d?", "conditionEnemyCrushed", "Crush" },
	{ "debilitated?", "conditionEnemyDebilitated", "Debilitate" },
	{ "withered", "multiplierWitheredStackCount", "Withered", 2, 15 }, -- https://poedb.tw/us/Withered
	{ "fire exposure", "conditionEnemyFireExposure", "Fire Exposure", 4 }, -- https://poedb.tw/us/Exposure
	{ "cold exposure", "conditionEnemyColdExposure", "Cold Exposure", 4 },
	{ "lightning exposure", "conditionEnemyLightningExposure", "Lightning Exposure", 4 },
	{ "in ash", "conditionEnemyCoveredInAsh", "Covered in Ash" },
	{ "in frost", "conditionEnemyCoveredInFrost", "Covered in Frost" },
	{ "consecrated ground", "conditionEnemyOnConsecratedGround", "Consecrated Ground", ground = "conditionOnConsecratedGround" },
	{ "profane ground", "conditionEnemyOnProfaneGround", "Profane Ground", ground = "conditionOnProfaneGround" },
	{ "chilled ground", "conditionEnemyInChillingArea", "Chilled Ground", ground = true },
	{ "shocked ground", "conditionEnemyOnShockedGround", "Shocked Ground", ground = true },
}
local selfEffects = {
	{ "onslaught", "buffOnslaught", "Onslaught", minion = "minionBuffOnslaught" },
	{ "unholy might", "buffUnholyMight", "Unholy Might", 4, minion = "minionbuffUnholyMight" }, -- https://poedb.tw/us/Unholy_Might
	{ "chaotic might", "buffChaoticMight", "Chaotic Might", minion = "minionbuffChaoticMight" },
	{ "arcane surge", "buffArcaneSurge", "Arcane Surge", 4 }, -- https://poedb.tw/us/Arcane_Surge
	{ "adrenaline", "buffAdrenaline", "Adrenaline" },
	{ "phasing", "buffPhasing", "Phasing" },
	{ "tailwind", "buffTailwind", "Tailwind" },
	{ "elusive", "buffElusive", "Elusive", 4 }, -- https://poedb.tw/us/Elusive
}
local fortified = { "fortify", "buffFortification", "Fortification" }
local charges = { power = "Power", frenzy = "Frenzy", endurance = "Endurance" }

-- The same effects as a stat of a skill or Support Gem. The value is the chance.
local hitStats = {
	["global_chance_to_blind_on_hit_%"] = "conditionEnemyBlinded", ["maim_on_hit_%"] = "conditionEnemyMaimed", global_maim_on_hit = "conditionEnemyMaimed",
	["spells_chance_to_hinder_on_hit_%"] = "conditionEnemyHindered", ["chance_to_intimidate_on_hit_%"] = "conditionEnemyIntimidated",
	["chance_to_unnerve_on_hit_%"] = "conditionEnemyUnnerved", ["chance_to_crush_on_hit_%"] = "conditionEnemyCrushed",
	["cover_in_ash_on_hit_%"] = "conditionEnemyCoveredInAsh", ["cover_in_frost_on_hit_%"] = "conditionEnemyCoveredInFrost",
	["base_inflict_fire_exposure_on_hit_%_chance"] = "conditionEnemyFireExposure", ["base_inflict_cold_exposure_on_hit_%_chance"] = "conditionEnemyColdExposure",
	["base_inflict_lightning_exposure_on_hit_%_chance"] = "conditionEnemyLightningExposure",
	["withered_on_hit_chance_%"] = "multiplierWitheredStackCount", ["withered_on_hit_for_2_seconds_%_chance"] = "multiplierWitheredStackCount",
}
-- "Afterwards" is when the cooldown starts. https://poedb.tw/us/Focus
local focusDuration, focusCooldown = 4, 8

-- The first match wins, so the longer wordings come first. A second value
-- replaces the matched text, to leave the condition that it contained.
local triggers = {
	{ "on non%-critical strike", "nonCrit" },
	{ "on melee critical strike", "crit", "with melee attacks" },
	{ "for each enemy you hit with a critical strike", "crit" },
	{ "on critical strike", "crit" },
	{ "when you deal a critical strike", "crit" },
	{ "when you [%a ]-kill an enemy", "kill" },
	{ "when you kill a rare or unique enemy", "kill", "against rare or unique enemies" },
	{ "on melee kill", "kill", "with melee attacks" },
	{ "on killing an enemy (affected by .*)", "kill", "%1" },
	{ "on killing an enemy", "kill" },
	{ "on killing a (%a+) enemy", "kill", "against %1 enemies" },
	{ "on killing (%a+) enemies", "kill", "against %1 enemies" },
	{ "on kill", "kill" },
	{ "on attack hit", "hit", "with attacks" },
	{ "on spell hit", "hit", "with spells" },
	{ "on melee weapon hit", "hit", "with melee attacks" },
	{ "on melee hit", "hit", "with melee attacks" },
	{ "on projectile hit", "hit", "with projectiles" },
	{ "with (%a+) hand hits", "hit", "with %1 hand attacks" },
	{ "with hits", "hit" },
	{ "on hitting an enemy (affected by .*)", "hit", "%1" },
	{ "on hitting an enemy", "hit" },
	{ "when you hit an enemy", "hit" },
	{ "when you hit a unique enemy", "hit", "against unique enemies" },
	{ "when you hit a rare or unique enemy", "hit", "against rare or unique enemies" },
	{ "when you hit your marked enemy", "hit", "against marked enemy" },
	{ "when you hit a (%a+) enemy", "hit", "against %1 enemies" },
	{ "on hit", "hit" },
	{ "on block", "block" },
	{ "when you block", "block" },
	{ "when you suppress t?h?e?i?r? ?spell damage", "suppress" },
	{ "when you are hit", "beenHit" },
	{ "when they hit you", "beenHit" },
	{ "which hit you", "beenHit" },
	{ "when hit by an enemy", "beenHit" },
	{ "when hit", "beenHit" },
	{ "when you (ignite) an enemy", "ailment" },
	{ "when you (ignite) them", "ailment" },
	{ "when you (freeze) an enemy", "ailment" },
	{ "when you (freeze) them", "ailment" },
	{ "when you (shock) an enemy", "ailment" },
	{ "when you warcry", "warcry" },
	{ "after spending a total of (%d+) mana", "mana" },
	{ "after spending a total of (%d+) life", "life" },
	{ "every ([%d%.]+) seconds?", "time" },
	{ "every second", "time" },
	{ "each second", "time" },
	{ "once per second", "time" },
}
local clauseWords = { ["while"] = true, ["if"] = true, ["during"] = true, against = true, when = true, with = true, on = true, after = true,
	["for"] = true, as = true, at = true, to = true, than = true, per = true, ["from"] = true,
	affected = true }
-- The same condition in the words that PoB's parser knows
local clauseAliases = { ["against rare or unique enemies"] = "against rare and unique enemies",
	["with this weapon"] = "with attacks" }

-- Splits one normalised modifier line, or returns nothing when it does not grant an effect.
local parsed = { }
local function parse(text)
	local grant = { chance = 100, effects = { }, actor = "player" }
	local rest, clauses = text, { }
	local function take(pattern)
		local first, last, a, b = rest:find("%f[%w]" .. pattern .. "%f[^%w]")
		if not first then return end
		rest = rest:sub(1, first - 1) .. " " .. rest:sub(last + 1)
		return a or true, b
	end
	-- "While a Unique Enemy is in your Presence, 20% chance to ..."
	local opening, body = rest:match("^(%a+ [^,]-), (.+)$")
	if opening and (clauseWords[opening:match("^%a+")] or opening:match("^every ")) and not opening:match("^for ") then
		clauses[1], rest = opening, body
	end
	opening = text:match("^%a+ ring slot: ")
	if opening then
		grant.slot, rest = opening:match("^left") and "Ring 1" or "Ring 2", text:sub(#opening + 1)
	end
	rest = rest:gsub("^also ", ""):gsub("^permanently ", function() grant.duration = math.huge return "" end)
		:gsub("enemies you hit that are on full life", "enemies on hit against enemies that are on full life")
		:gsub("^blind (%a+) enemies on hit", "blind enemies on hit against %1 enemies"):gsub("^attacks with this weapon ", "attacks ")
	local others = rest:match("^raised %a+ ") or rest:match("^summoned %a+ ") or rest:match("^totems ") or rest:match("^mines ")
	if others then
		-- Only some of your allies do this
		grant.others, rest = others:gsub(" $", ""), rest:sub(#others + 1)
	elseif rest:match("^minions ") then
		grant.actor, rest = "minion", rest:gsub("^minions ", "")
		if rest:match("^created recently ") then t_insert(clauses, "created recently"); rest = rest:gsub("^created recently ", "") end
	end
	for _, subject in ipairs({ { "^your hits " }, { "^your warcries ", nil, "warcry" }, { "^warcries ", nil, "warcry" }, { "^projectiles from attacks ", "with attacks" },
		{ "^melee hits ", "with melee attacks" }, { "^melee weapon hits ", "with melee attacks" },
		{ "^attack hits ", "with attacks" }, { "^attacks ", "with attacks" }, { "^spells ", "with spells" }, { "^hits " },
		{ "^(%a+) spells ", "with %1 skills" }, { "^(%a+) skills ", "with %1 skills" }, { "^critical strikes with spells ", "with spells", "crit" },
		{ "^critical strikes ", nil, "crit" } }) do
		local pattern, clause, event = unpack(subject, 1, 3)
		local first, last, word = rest:find(pattern)
		if first then
			if clause then t_insert(clauses, (clause:gsub("%%1", word or ""))) end
			grant.event, rest = event or "hit", rest:sub(last + 1)
			break
		end
	end
	if grant.event == "warcry" then rest = rest:gsub(" chance to grant ", " chance to gain ") end
	local target = rest:match("^(against [%a ]-) have ")
	if target then t_insert(clauses, target); rest = rest:sub(#target + 2) end
	rest = rest:gsub("^always ", ""):gsub("^have an? ", ""):gsub("^have ", ""):gsub("^you and nearby allies ", ""):gsub("^you ", ""):gsub("^have ", "")
	local chance = rest:match("^([%d%.]+)%% g?l?o?b?a?l? ?chance to ")
	if chance then
		grant.chance, rest = tonumber(chance), rest:gsub("^[%d%.]+%% g?l?o?b?a?l? ?chance to ", "")
	end
	if grant.chance <= 0 then return end

	-- The effect has to follow its verb. "Onslaught" further on is a condition.
	local rage = rest:match("^gain (%d+) rage%f[^%w]") or rest:match("^grant (%d+) rage%f[^%w]")
	-- "Gain an Endurance Charge, Frenzy Charge, and Power Charge" and "up to your maximum number of"
	local full = rest:match("^gain up to .-maximum ") ~= nil
	rest = rest:gsub("^gain up to .-maximum number of ", "gain 1 "):gsub("^gain up to maximum ", "gain 1 ")
		:gsub("^(gain an? %a+) charge, (%a+) charge, and (%a+) charge", "%1, %2 and %3 charge")
	local amount, names = rest:match("^gain (%w+) ([%a, ]-) charges?%f[^%w]")
	if rage then
		grant.rage, rest = tonumber(rage), rest:gsub("^%a+ %d+ rage", "", 1)
	elseif amount and (tonumber(amount) or amount == "a" or amount == "an") then
		local kinds = { }
		for name in names:gmatch("%a+") do
			if charges[name] then t_insert(kinds, charges[name]) elseif name ~= "or" and name ~= "and" then return end
		end
		if #kinds == 0 then return end
		grant.charges, grant.amount, grant.full = kinds, tonumber(amount) or 1, full
		grant.all = names:find(" and ", 1, true) ~= nil
		rest = rest:gsub("^gain %w+ [%a, ]- charges?", "", 1)
	else
		if rest:match("^grants? .* to ") then return end
		local tail
		local function find(list)
			for _, effect in ipairs(list) do
				-- "Fire, Cold and Lightning Exposure" names the word once
				local element = effect[1]:match("^(%a+) exposure$")
				local lead, last
				if element then
					local kinds = rest:match("^inflicts? ([%a, ]-) exposure%f[^%w]") or rest:match("^apply ([%a, ]-) exposure%f[^%w]")
					if kinds and kinds:find(element, 1, true) then lead, last = "", select(2, rest:find(" exposure", 1, true)) end
				else
					local first
					first, last = rest:find("%f[%w]" .. effect[1] .. "%f[^%w]")
					lead = first and rest:sub(1, first - 1)
				end
				if lead and (lead == "" or lead:match("^inflicts? [upto ]*%d* ?$") or lead:match("^creates? $")
					or lead:match("^covers? [%a ]-enemies $") or lead:match("^gains? $") or lead == "grant ") then
					t_insert(grant.effects, effect)
					-- "Cover Full Life Enemies in Ash" only works on some enemies
					local who = lead:match("^covers? (.+) enemies $")
					if who then t_insert(clauses, who == "full life" and "against enemies that are on full life" or "against " .. who .. " enemies") end
					tail = m_max(tail or 0, last)
				end
			end
		end
		find(enemyEffects)
		if #grant.effects == 0 then find(selfEffects) end
		if #grant.effects == 0 then return end
		grant.perHit = tonumber(rest:match("^inflicts? [upto ]*(%d+) withered")) or 1
		rest = rest:sub(tail + 1):gsub(", applying .*$", ""):gsub("^ debuffs?", ""):gsub("^ around you", "")
		-- Whom it hits is part of the effect, up to the trigger
		rest = rest:gsub("^ on enemies", ""):gsub("^ nearby", ""):gsub("^ enemies", ""):gsub("^ them", ""):gsub("^ within [%d%.]+ metres?", "")
	end
	-- https://poedb.tw/us/Mob_Mentality
	rest = rest:gsub("^ per power$", function() grant.perPower = true return "" end)
	local duration = take("for ([%d%.]+) seconds?") or take("lasting ([%d%.]+) seconds?")
	grant.duration = tonumber(duration) or grant.duration
	table.insert(clauses, rest)
	rest = table.concat(clauses, " ")
	if not grant.event or grant.event == "hit" then
		for _, trigger in ipairs(triggers) do
			local pattern, event, clause = unpack(trigger, 1, 3)
			local first, last, detail = rest:find("%f[%w]" .. pattern .. "%f[^%w]")
			if first then
				grant.event = event
				if event == "time" then grant.interval = tonumber(detail) or 1
				elseif event == "mana" or event == "life" then grant.spent = tonumber(detail)
				elseif event == "ailment" then grant.ailment = detail:gsub("^%l", string.upper) end
				rest = rest:sub(1, first - 1) .. " " .. (clause or ""):gsub("%%1", detail or "") .. rest:sub(last + 1)
				break
			end
		end
	end
	rest = rest:gsub(",", " "):gsub("no more than once every ([%d%.]+) seconds?", function(seconds) grant.limit = tonumber(seconds) return "" end)
	rest = rest:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""):gsub("^enemies ", "against enemies ")
	-- Leftover text that is not a condition belongs to another kind of modifier
	if rest ~= "" and not clauseWords[rest:match("^%a+")] and rest ~= "created recently" then return end
	grant.clause = rest ~= "" and (clauseAliases[rest] or rest) or nil
	return grant
end
function Grants.Parse(text)
	if parsed[text] == nil then parsed[text] = parse(text) or false end
	return parsed[text] or nil
end

-- Conditions about recent combat are off in the scan's neutral build. Use the
-- same rates and threshold as the scan does for their own checkboxes.
local function recentConditions(context)
	if context.recentConditions then return context.recentConditions end
	local env, out = context.env, context.env.player.output
	local incoming = policy.Incoming(context.settings, (context.combatEnv or env).player.output, env.configInput.enemyDamageType)
	local hits = context.selfHit and policy.HitRate(context, out) or 0
	local taken = 0
	for _, kind in ipairs(incoming.categories) do taken = taken + kind.rate end
	local result = { }
	for condition, rate in pairs({
		BeenHitRecently = taken, HitRecently = hits, CritRecently = hits * m_min(100, out.CritChance or 0) / 100,
		KilledRecently = policy.MainKillActor(env) == "player" and policy.KillRate(context, "player") or 0,
		BlockedRecently = incoming.blockRate, SuppressedRecently = incoming.suppressionRate,
	}) do
		if policy.Rate(context.settings, rate).automatic then result[condition] = true end
	end
	context.recentConditions = result
	return result
end

-- Ask PoB's parser and calculation whether the condition holds: true, false,
-- or nil when it does not know the wording.
local function holds(context, clause)
	local mods, extra
	for _, line in ipairs({ "1% increased Damage " .. clause, clause .. ", 1% increased Damage" }) do
		mods, extra = modLib.parseMod(line)
		if mods and #mods > 0 and not extra then break end
	end
	if not mods or #mods == 0 or extra then return end
	local actor, main = (context.combatEnv or context.env).player, context.mainSkill
	local cfg = copyTable(main.skillCfg or { }, true)
	cfg.flags = bit.bor(cfg.flags or 0, main.weapon1Flags or 0)
	local list, base = new("ModList"):ModList(actor.modDB), new("ModList"):ModList(actor.modDB)
	list:AddList(mods)
	for condition in pairs(recentConditions(context)) do list.conditions[condition], base.conditions[condition] = true, true end
	for _, mod in ipairs(mods) do
		if list:Sum(mod.type, cfg, mod.name) == base:Sum(mod.type, cfg, mod.name) then return false end
	end
	return true
end

-- How often the trigger happens, and what PoB cannot confirm about it.
function Grants.Rate(context, grant)
	local env, main, settings = context.env, context.mainSkill, context.settings
	local out, event = env.player.output, grant.event
	local minion = grant.actor == "minion"
	local rate, ask
	if grant.others then return nil, "Only your " .. grant.others .. " do this." end
	if minion and not (env.minion and not env.minion.hostile) then return end
	local source = minion and env.minion.output or out
	-- One minion's own hits and kills, for a buff that each minion needs for itself
	local share = minion and #grant.effects > 0 and grant.effects[1].minion and m_max(1, out.ActiveMinionLimit or 1) or 1
	if event == "hit" or event == "crit" or event == "nonCrit" then
		local hits = minion and policy.HitRate(context, source) * m_max(1, out.ActiveMinionLimit or 1) / share
			or main.skillFlags.hit and model.SkillEnabled(main) and policy.HitRate(context, out) or 0
		local crit = m_min(100, source.CritChance or 0) / 100
		rate = hits * (event == "crit" and crit or event == "nonCrit" and 1 - crit or 1)
		if not minion and not context.selfHit then
			if env.minion then return end
			ask = "These hits are not your own. PoB can't confirm that they count."
		end
	elseif event == "kill" then
		rate = policy.KillRate(context, minion and "minion" or "player") / share
		if rate == 0 then return nil, context.mapping and "PoB can't tell how fast you kill." or "Needs a kill, and a boss may have nothing else to kill." end
		if policy.MainKillActor(env) ~= grant.actor then ask = "Your " .. (minion and "minions do" or "own hits do") .. " not make most of the kills." end
	elseif minion then
		if grant.clause == "created recently" then
			local created = context.found.minionsConditionCreatedRecently
			if created and not created.review then return 1, nil, true end
			return nil, "Only minions created in the last 4 seconds."
		end
		return
	elseif event == "block" or event == "suppress" or event == "beenHit" then
		local incoming = policy.Incoming(settings, (context.combatEnv or env).player.output, env.configInput.enemyDamageType)
		if event == "beenHit" then
			rate = 0
			for _, kind in ipairs(incoming.categories) do rate = rate + kind.rate end
		else
			rate = event == "block" and incoming.blockRate or incoming.suppressionRate
		end
	elseif event == "time" then rate = 1 / grant.interval
	elseif event == "warcry" then
		rate = 0
		local silent
		for _, skill in ipairs(model.ActiveSkills(env)) do
			silent = silent or skill.skillData.triggeredByAutoexertion
			local probe = skill.skillTypes[SkillType.Warcry] and model.IsDirect(skill) and (skill == main and env or context.probeSkill(skill))
			local cooldown = probe and probe.player.output.Cooldown or 0
			if cooldown > 0 then rate = m_max(rate, 1 / cooldown) end
		end
		-- https://poedb.tw/us/Autoexertion
		if rate == 0 then return nil, silent and grant.charges and "Autoexertion stops your Warcries from giving you Charges." or nil end
	elseif event == "mana" or event == "life" then
		rate = (out[event == "mana" and "ManaPerSecondCost" or "LifePerSecondCost"] or 0) * policy.Activity(context, out) / grant.spent
	elseif event == "ailment" then
		local applied = context.facts and context.facts.Ailment(grant.ailment)
		rate = applied and applied.rate or 0
	end
	if grant.limit and rate then rate = m_min(rate, 1 / grant.limit) end
	if grant.clause and grant.clause ~= "created recently" then
		local met = holds(context, grant.clause)
		if met == false then ask = "Only " .. grant.clause .. "."
		elseif met == nil then ask = "PoB can't check \"" .. grant.clause .. "\"." end
	end
	if not rate then ask = ask or "PoB can't tell how often this happens." end
	local chance = grant.chance
	if grant.perPower then
		-- A boss has 20 Power and a normal monster 1
		local power = policy.WarcryPower(context, out)
		chance = m_min(100, chance * power)
	end
	-- A timer or Warcry comes back at a fixed moment instead of at random
	return rate and rate * chance / 100, ask, event == "time" or event == "warcry"
end

-- https://poedb.tw/us/Fortify
function Grants.FortifySources(env, lines)
	local melee, using, sources = false, { }, { }
	for _, skill in ipairs(model.ActiveSkills(env)) do
		if model.Personal(skill) then
			using[skill.activeEffect.grantedEffect.name:lower()] = true
			melee = melee or skill.skillTypes[SkillType.Melee] or false
		end
	end
	for _, line in ipairs(lines) do
		local text = model.NormalizeLine(line.text)
		-- "Hits with Cleave Fortify" names the skill it needs
		local named = text:match("in radius, hits with (.-) fortify")
		if named and using[named] or not named and melee and text:find("%f[%w]fortify%f[^%w]") and not text:find("supported by", 1, true)
			or text:find("gain %d+ fortification") then
			t_insert(sources, { line = line, kill = text:find(" kill", 1, true) ~= nil })
		end
	end
	return sources
end

-- The chance that a hit of your main skill Fortifies you, from one modifier
local function fortifyChance(context, text)
	local main, multipliers = context.mainSkill, context.env.player.modDB.multipliers
	local rest, count, kind = text:match("^(.-) if (%d+) (%a+) items are equipped$")
	if rest then
		if (multipliers[kind:gsub("^%l", string.upper) .. "Item"] or 0) < tonumber(count) then return 0 end
		text = rest
	end
	if text == "melee hits fortify" then return 100 end
	if text == "melee hits from strike skills fortify" then return main.skillTypes[SkillType.MeleeSingleTarget] and 100 or 0 end
	local named = text:match("in radius, hits with (.-) fortify$")
	if named then return named == main.activeEffect.grantedEffect.name:lower() and 100 or 0 end
	return tonumber(text:match("^melee hits have ([%d%.]+)%% chance to fortify$")) or 0
end
-- The game does not tell how much Fortification a hit gives. But every hit adds its own
-- amount, at most once per 0.1 seconds, and keeps it for the full duration. So PoB can
-- tell how much each hit needs to give, and assumes that a hit on a boss gives at least 1.
-- The amount depends on the share of the enemy's life that you deal. A hit that kills a
-- monster gives a lot more, so in maps the hits only have to come often enough: 3 of
-- them, or as many more as a monster needs hits, still last when you reach the next pack.
-- https://poedb.tw/us/Fortify  https://poedb.tw/us/Version_3.16.0
-- https://www.poewiki.net/wiki/Fortification
local function fortification(context, lines)
	local env, main, db = context.env, context.mainSkill, context.env.player.modDB
	if context.derived.buffFortification or not context.selfHit or not main.skillTypes[SkillType.Melee] then return end
	local chance, reasons, spent = 0, { }, false
	for _, line in ipairs(lines) do
		local found = fortifyChance(context, model.NormalizeLine(line.text))
		if found > 0 then chance = chance + found; t_insert(reasons, line.source .. "\n" .. line.text) end
	end
	local name = main.activeEffect.grantedEffect.name
	for _, effect in ipairs(main.effectList) do
		local id = effect.grantedEffect.id
		-- https://poedb.tw/us/Overheat_Support
		spent = spent or id == "SupportOverheat"
		-- https://poedb.tw/us/Fortify_Support  https://poedb.tw/us/Vigilant_Strike
		if id == "VigilantStrike" or id == "SupportFortify" and not model.IsTriggered(main) then
			chance = 100
			t_insert(reasons, name .. (id == "SupportFortify" and " is linked to Fortify Support." or " grants Fortification."))
		end
	end
	local question = "Do you keep maximum Fortification with " .. name .. "?"
	if spent and reasons[1] then
		context.suggest("buffFortification", table.concat(reasons, "\n"), true, question)
		return true
	end
	local pace = context.pace
	local hits = m_min(10, policy.HitRate(context, env.player.output) * m_min(100, chance) / 100)
	if hits <= 0 then return end
	local mods, cfg = main.skillModList, main.skillCfg
	local cap = db:Override(nil, "MaximumFortification") or mods:Sum("BASE", cfg, "MaximumFortification")
	local duration = (mods:Override(nil, "FortifyDuration") or data.misc.FortifyBaseDuration) * (1 + mods:Sum("INC", nil, "FortifyDuration") / 100)
	local gains, enough = hits * duration * pace.fighting
	local assumption
	if context.mapping and pace.killTime then
		local fighting, left = 0, duration
		while left > pace.travel do
			fighting, left = fighting + m_min(left - pace.travel, pace.killTime), left - pace.travel - pace.killTime
		end
		gains = hits * fighting
		enough = gains >= m_min(cap, 3 * m_max(1, pace.volleyTime * pace.speed))
		assumption = policy.Scenario("Hits on normal monsters give a lot of Fortification.")
	else
		enough = gains >= cap
		assumption = policy.Scenario("Each hit gives at least 1 Fortification.")
	end
	if not enough and context.mapping then
		assumption.answer = string.format("only %.1f hits give it before you reach the next pack", gains)
	elseif not enough then
		assumption.answer = string.format("each hit has to give about %.0f to stay at %g", math.ceil(cap / gains), cap)
	end
	context.suggest("buffFortification", string.format("%s\nAbout %.1f hits that Fortify still last out of %gs, for a maximum of %g.", table.concat(reasons, "\n"), gains,
		duration, cap), not enough, question, nil, nil, assumption)
	return true
end

-- One proposal per effect, from all of its sources together.
function Grants.Detect(context)
	local found, order, native = { }, { }, { }
	local function add(var, effect, source, rate, duration, ask, steady)
		if not context.options[var] or context.derived and context.derived[var] then return end
		local entry = found[var]
		if not entry then
			entry = { effect = effect, sources = { }, questions = { }, rate = 0, expected = 0, steady = 0 }
			found[var] = entry
			t_insert(order, var)
		end
		if ask or not rate or not duration then
			t_insert(entry.questions, source .. "\n" .. (ask or "PoB can't tell how long this lasts."))
		elseif rate > 0 then
			t_insert(entry.sources, source)
			entry.rate, entry.expected = entry.rate + rate, entry.expected + rate * duration
			if steady then entry.steady = m_max(entry.steady, m_min(1, rate * duration)) end
		end
	end
	local lines = { }
	for _, line in ipairs(context.lines) do t_insert(lines, line) end
	for _, line in ipairs(context.flaskLines or { }) do t_insert(lines, line) end
	for _, line in ipairs(lines) do
		for part in (StripEscapes(line.text) .. "\n"):gmatch("([^\n]+)\n") do
			local grant = Grants.Parse(model.NormalizeLine(part))
			if grant and grant.effects[1] and (not grant.slot or grant.slot == line.location) then
				local rate, ask, steady = Grants.Rate(context, grant)
				if rate or ask then
					for _, effect in ipairs(grant.effects) do
						local source = line.source .. "\n" .. part
						-- PoB turns some of these on by itself, such as Onslaught after a kill
						for _, mod in ipairs(line.mods or { }) do if mod.name:match("^Condition:") then native[effect[2]] = true end end
						-- "Minions created Recently" keep the effect for as long as they count as recent
						local duration = grant.duration or effect[4] or grant.clause == "created recently" and policy.recentWindow
							or grant.event == "hit" and effect[2]:match("^conditionEnemy") and 1
						if effect.ground then
							add(effect[2], effect, source, nil, duration, ask or "The enemy has to stand on it.")
							if type(effect.ground) == "string" then add(effect.ground, effect, source, nil, duration, ask or "You have to stand on it.") end
						else
							add(grant.actor == "minion" and effect.minion or effect[2], effect, source, rate and rate * grant.perHit, duration, ask, steady)
						end
					end
				end
			end
		end
	end
	for _, source in ipairs(fortification(context, lines) and { } or Grants.FortifySources(context.env, lines)) do
		add("buffFortification", fortified, source.line.source .. "\n" .. source.line.text, nil, nil, source.kill and not context.mapping
			and "Needs a kill, and a boss may have nothing else to kill." or "How much Fortification do you keep?")
	end
	for _, line in ipairs(lines) do
		local text = model.NormalizeLine(line.text)
		if text:find("while focused", 1, true) then
			context.suggest("conditionFocused", string.format("%s\n%s\nFocus lasts %d seconds and is ready again %d seconds later, so about %d%% of the time.",
				line.source, line.text, focusDuration, focusCooldown, 100 * focusDuration / (focusDuration + focusCooldown)), true, "Focused")
			break
		end
	end
	for _, skill in ipairs(model.ActiveSkills(context.env)) do
		for _, link in ipairs(skill.effectList) do
			local stats = calcLib.buildSkillInstanceStats(link, link.grantedEffect)
			for stat, var in pairs(hitStats) do
				if (stats[stat] or 0) > 0 then
					local effect
					for _, candidate in ipairs(enemyEffects) do if candidate[2] == var then effect = candidate end end
					local name = skill.activeEffect.grantedEffect.name
					local chance = stat == "global_maim_on_hit" and 100 or stats[stat]
					local source = string.format("%s%s\n%g%% chance on hit", name, link ~= skill.activeEffect and " with " .. link.grantedEffect.name .. " Support" or "", chance)
					local rate, ask
					if skill == context.mainSkill then
						rate, ask = Grants.Rate(context, { event = "hit", chance = chance, effects = { }, actor = skill.minion and "minion" or "player" })
					else
						local probe = context.probeSkill(skill)
						if skill.activeEffect.grantedEffect.id == "AnimateGuardiansWeapon" and not context.mapping then
							-- https://poedb.tw/us/Animate_Guardians_Weapon
							ask = "Your Animated Guardian only gets these weapons from kills."
						elseif probe and skill.minion and probe.minion then
							rate = policy.RawHitRate(probe.minion.output) * m_max(1, probe.player.output.ActiveMinionLimit or 1) * m_min(100, chance) / 100
						else
							ask = "Only while " .. name .. " keeps hitting the enemy."
						end
					end
					if rate or ask then add(var, effect, source, rate, effect[4] or 1, ask) end
				end
			end
		end
	end
	for _, var in ipairs(order) do
		local entry = found[var]
		local effect, cap = entry.effect, entry.effect[5]
		if entry.rate > 0 and cap then
			-- Every application has its own duration, so the average number is rate times duration
			local hits = context.mapping and select(2, policy.MonsterShare(context.pace, entry.rate))
			-- Each monster starts without any, and gains them evenly until it dies
			if hits then entry.expected = m_min(entry.expected, entry.rate / context.pace.speed * (hits - 1) / 2) end
			local amount = m_min(cap, math.floor(entry.expected + 0.5))
			local assumption = policy.Scenario("You keep hitting the enemy.")
			assumption.automatic = amount >= 1
			if hits and amount < 1 then assumption.calculation = { monsterHits = hits } end
			context.suggest(var, table.concat(entry.sources, "\n") .. string.format("\n%.2f applications per second, about %.1f on average, maximum %d.",
				entry.rate, m_min(cap, entry.expected), cap), amount < 1, effect[3] .. ": " .. m_max(1, amount), m_max(1, amount), nil, assumption)
		elseif entry.rate > 0 then
			local assumption = policy.Refresh(context.settings, entry.rate, entry.expected / entry.rate, context.seconds)
			assumption.uptime = m_max(entry.steady, 1 - math.exp(-entry.expected))
			assumption.automatic = assumption.automatic or not native[var] and assumption.uptime >= 0.8
			context.suggest(var, table.concat(entry.sources, "\n") .. string.format("\nActive about %.0f%% of the time.", assumption.uptime * 100),
				not assumption.automatic, effect[3], nil, nil, assumption)
		end
		if entry.questions[1] then
			context.suggest(var, table.concat(entry.questions, "\n"), true, effect[3], cap and 1 or nil)
		end
	end
end

return Grants
