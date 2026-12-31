-- Path of Building
--
-- Reads any "<chance> to <effect> for <duration> <trigger> <condition>" modifier,
-- so a source does not need a rule of its own to be found. PoB's modifier parser
-- decides whether the condition holds. A source that does not count says why.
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
	{ "elusive", "buffElusive", "Elusive", 4, elsewhere = true }, -- ConfigAutoScan averages its effect
}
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
	{ "when you block attack damage", "blockAttack" },
	{ "when you block spell damage", "blockSpell" },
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
	{ "when you use an? ([%a ]-)skill", "use" },
	{ "when you cast an? ([%a ]-)spell", "cast" },
	-- https://poedb.tw/us/Devastating_Devices
	{ "when your mine is detonated targeting an enemy", "mine" },
	{ "when your trap is triggered by an enemy", "trap" },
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
	["with this weapon"] = "with attacks", ["while you are using pride"] = "while affected by pride" }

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
	-- The Hierophant's passive
	rest = rest:gsub("when you or your totems hit an enemy with a spell", function() grant.proxies = true return "on spell hit" end)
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
		grant.enemy = #grant.effects > 0
		if #grant.effects == 0 then find(selfEffects) end
		if #grant.effects == 0 then return end
		grant.perHit = tonumber(rest:match("^inflicts? [upto ]*(%d+) withered")) or 1
		rest = rest:sub(tail + 1):gsub(", applying .*$", ""):gsub("^ debuffs?", ""):gsub("^ around you", "")
		-- Whom it hits is part of the effect, up to the trigger
		rest = rest:gsub("^ on nearby enemies", ""):gsub("^ on enemies", ""):gsub("^ nearby", ""):gsub("^ enemies", ""):gsub("^ them", ""):gsub("^ within [%d%.]+ metres?", "")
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
				elseif event == "use" or event == "cast" then grant.skills = detail:gsub(" $", "")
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

-- Item and passive text can wrap one modifier over two lines, such as
-- "every second if you've been Hit Recently and" with the rest below it.
local wraps = { ["and"] = true, ["while"] = true, ["if"] = true, ["when"] = true, ["on"] = true, ["during"] = true, critical = true, with = true, to = true,
	["for"] = true, your = true, the = true, a = true, an = true, of = true, per = true, from = true }
function Grants.Lines(context)
	if context.joinedLines then return context.joinedLines end
	local result = { }
	for _, line in ipairs(context.lines) do
		local last = result[#result]
		if last and last.source == line.source and wraps[StripEscapes(last.text):lower():match("(%a+)%s*$") or ""] then
			local mods = { }
			for _, part in ipairs({ last, line }) do for _, mod in ipairs(part.mods or { }) do t_insert(mods, mod) end end
			result[#result] = setmetatable({ text = last.text .. " " .. line.text, mods = mods }, { __index = last })
		else
			t_insert(result, line)
		end
	end
	context.joinedLines = result
	return result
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
		BlockedRecently = policy.BlockRate(context, (context.combatEnv or env).player.output), SuppressedRecently = incoming.suppressionRate,
	}) do
		local known = condition == "KilledRecently" and rate > 0 and policy.KillShare(context.pace, policy.recentWindow)
			or condition == "BlockedRecently" and context.blocks and context.blocks.share or nil
		if policy.Rate(context.settings, rate, nil, known).automatic then result[condition] = true end
	end
	local bleed = context.facts.SelfBleed()
	if bleed and policy.Refresh(context.settings, bleed.rate, bleed.duration, context.seconds).automatic then result.Bleeding = true end
	context.recentConditions = result
	return result
end

-- Ask PoB's parser and calculation whether the condition holds for this skill:
-- true, false, or nil when it does not know the wording. Of two conditions it also
-- returns the one that fails.
local function holds(context, clause, skill, actor)
	local mods, extra
	for _, line in ipairs({ "1% increased Damage " .. clause, clause .. ", 1% increased Damage" }) do
		mods, extra = modLib.parseMod(line)
		if mods and #mods > 0 and not extra then break end
	end
	if not mods or #mods == 0 or extra then
		local first, second = clause:match("^(.+) and (.+)$")
		if not first then return end
		second = clause:match("^%a+") .. " " .. second
		for _, part in ipairs({ first, second }) do
			local met = holds(context, part, skill, actor)
			if not met then return met, part end
		end
		return true
	end
	actor = actor or (context.combatEnv or context.env).player
	local cfg = copyTable(skill.skillCfg or { }, true)
	cfg.flags = bit.bor(cfg.flags or 0, skill.weapon1Flags or 0)
	local list, base = new("ModList"):ModList(actor.modDB), new("ModList"):ModList(actor.modDB)
	list:AddList(mods)
	for condition in pairs(recentConditions(context)) do list.conditions[condition], base.conditions[condition] = true, true end
	for _, mod in ipairs(mods) do
		if list:Sum(mod.type, cfg, mod.name) == base:Sum(mod.type, cfg, mod.name) then return false end
	end
	return true
end
-- Why a source does not count, in the form of the `about` data of a proposal
local function unmet(context, clause, skill, actor)
	if not clause or clause == "created recently" then return end
	local met, part = holds(context, clause, skill, actor)
	if met == false then return { off = "it only works " .. (part or clause) } end
	if met == nil then return { off = "PoB can't check \"" .. (part or clause) .. "\"" } end
end

-- The condition with the capitals that the modifier itself has
function Grants.Worded(about, text)
	for _, clause in ipairs({ about.off:match("^it only works (.+)$") or about.off:match("^PoB can't check \"(.+)\"$") }) do
		local first, last = StripEscapes(text):lower():find(clause, 1, true)
		if first then
			about = copyTable(about, true)
			about.off = about.off:sub(1, (about.off:find(clause, 1, true)) - 1) .. StripEscapes(text):sub(first, last):gsub("^%u", string.lower) .. (about.off:match("\"$") or "")
		end
	end
	return about
end

-- The skills whose hits can apply an effect: your main skill, the skill that triggers
-- it and the skills that it triggers.
function Grants.Hitters(context)
	if context.hitters then return context.hitters end
	local env, main, result = context.env, context.mainSkill, { }
	local counted = { [main] = true }
	if main.skillFlags.hit and model.SkillEnabled(main) and not main.minion then
		t_insert(result, { skill = main, hits = policy.HitRate(context, env.player.output), output = env.player.output, own = context.selfHit })
	end
	for _, skill in ipairs(model.ActiveSkills(env)) do
		if not counted[skill] and skill.skillFlags.hit and not skill.minion and not skill.skillFlags.totem and not skill.skillFlags.trap and not skill.skillFlags.mine then
			local use = context.facts.Use(skill)
			if use.kind == "linked" and use.hits > 0 then
				local output = use.output
				-- It needs Souls, so most of the time you use the normal version. https://poedb.tw/us/Vaal_Lightning_Strike
				if skill.skillTypes[SkillType.Vaal] then
					local name = skill.activeEffect.grantedEffect.name:gsub("^Vaal ", "")
					for _, normal in ipairs(model.ActiveSkills(env)) do
						local probe = normal.activeEffect.grantedEffect.name == name and context.facts.Probe(normal)
						if probe then skill, output = normal, probe.player.output break end
					end
				end
				if not counted[skill] then t_insert(result, { skill = skill, hits = use.hits, output = output, own = true, link = use.link }) end
				counted[skill] = true
			end
		end
	end
	context.hitters = result
	return result
end

-- How often you use a skill of this kind yourself. A triggered skill does not count.
-- https://poedb.tw/us/Trigger
local skillWords = { curse = "AppliesCurse", channelling = "Channel" }
local function usesOf(context, words, spells)
	local rate, triggered, only, known = 0, nil, nil, true
	local function matches(skill)
		local types = skill.skillTypes
		if spells and not types[SkillType.Spell] then return false end
		for word in words:gmatch("%a+") do
			local kind = SkillType[skillWords[word] or word:gsub("^%l", string.upper)]
			if word == "elemental" then
				if not (types[SkillType.Fire] or types[SkillType.Cold] or types[SkillType.Lightning]) then return false end
			elseif not kind then known = false return false
			elseif not types[kind] then return false end
		end
		return true
	end
	for _, skill in ipairs(model.ActiveSkills(context.env)) do
		if matches(skill) then
			local use = context.facts.Use(skill)
			if model.IsTriggered(skill) then triggered = triggered or skill.activeEffect.grantedEffect.name
			elseif use.kind == "linked" then rate = rate + model.UseRate(context, skill, use.output)
			elseif use.rate > 0 then rate = rate + use.rate
			else only = only or use.only end
		end
	end
	if not known then return nil, { off = "PoB has no source for how often you do this" } end
	if rate == 0 and triggered then
		return nil, { off = "something else casts " .. triggered .. " for you", offMore = "A triggered skill does not count as one that you use." }
	end
	if rate == 0 and only then
		return nil, { off = "your main skill doesn't do this", offMore = "Only while you also use " .. only .. ".", only = only }
	end
	return rate
end

-- How often the trigger happens, why it does not count, and whether it comes back at a
-- fixed moment instead of at random.
function Grants.Rate(context, grant)
	local env, main, settings = context.env, context.mainSkill, context.settings
	local out, event = env.player.output, grant.event
	local minion, facts = grant.actor == "minion", context.facts
	local rate, why, moving
	-- What your totems and mines apply, or one kind of your minions
	if grant.others then
		if grant.others == "totems" and main.skillFlags.totem or grant.others == "mines" and main.skillFlags.mine then minion = false
		else
			local kind, name = grant.others:match("^%a+ (%a+)$")
			if kind and env.minion and not env.minion.hostile then name = main.activeEffect.grantedEffect.name:lower():find(kind:gsub("s$", ""), 1, true) end
			if not name then return nil, { off = "only your " .. grant.others .. " do this" } end
			minion = true
		end
	end
	if minion and not (env.minion and not env.minion.hostile) then return end
	local source = minion and env.minion.output or out
	-- One minion's own hits and kills, for a buff that each minion needs for itself
	local count = minion and m_max(1, out.ActiveMinionLimit or 1) or 1
	local own = minion and #grant.effects > 0 and grant.effects[1].minion
	if event == "hit" or event == "crit" or event == "nonCrit" then
		local function events(hits, output)
			local crit = m_min(100, output.CritChance or 0) / 100
			return hits * (event == "crit" and crit or event == "nonCrit" and 1 - crit or 1)
		end
		if minion then
			rate = events(policy.HitRate(context, source) * (own and 1 or count), source)
			why = unmet(context, grant.clause, env.minion.mainSkill, env.minion)
			if why then rate = nil end
		else
			-- A mine, trap or totem uses your chance to apply an effect to the enemy. What you
			-- would gain from the hit yourself is lost.
			-- https://poedb.tw/us/Mine  https://poedb.tw/us/Totem  https://poedb.tw/us/Trap
			rate = 0
			for _, hitter in ipairs(Grants.Hitters(context)) do
				local flags = hitter.skill.skillFlags
				local problem = not hitter.own and not grant.enemy and not grant.proxies and not grant.others
					and { off = flags.totem and "your Totems hit, not you" or "your " .. (flags.mine and "mines" or "traps") .. " hit, not you",
						offMore = "You don't gain anything from their hits." } or unmet(context, grant.clause, hitter.skill)
				if problem then why = why or problem else rate = rate + events(hitter.hits, hitter.output) end
			end
			if rate > 0 then why = nil
			elseif not why then why = { off = env.minion and "your minions hit, not you" or "your main skill doesn't hit" } end
			if why then rate = nil end
		end
	else
		if event == "kill" then
			local actor = minion and "minion" or "player"
			rate = policy.KillRate(context, actor) / (own and count or 1)
			if rate == 0 then
				why = { off = context.mapping and "your main skill does no damage, so PoB has no kill rate" or "it needs a kill, and a boss fight has none" }
			elseif policy.MainKillActor(env) ~= actor then
				why = { off = minion and "you get the kills, not your minions" or "your own hits don't get the kills" }
			end
		elseif minion then
			if grant.clause ~= "created recently" then return end
			local created = context.found.minionsConditionCreatedRecently
			if created and not created.review then return 1, nil, true end
			why = { off = "it needs minions that are at most 4 seconds old", share = created and created.about and created.about.share }
		elseif event == "block" or event == "blockAttack" or event == "blockSpell" or event == "suppress" or event == "beenHit" then
			local incoming = policy.Incoming(settings, (context.combatEnv or env).player.output, env.configInput.enemyDamageType)
			if event == "beenHit" then
				rate = 0
				for _, kind in ipairs(incoming.categories) do rate = rate + kind.rate end
			else
				-- `blocks` also knows that your chance can change after a block
				local blocks = context.blocks or incoming
				rate = event == "block" and blocks.blockRate or event == "blockAttack" and blocks.attackBlockRate
					or event == "blockSpell" and blocks.spellBlockRate or incoming.suppressionRate
			end
		elseif event == "time" then
			rate = 1 / grant.interval
			-- Your skill moves you, or in maps you only move between the packs
			local always, travel = context.stance.moves, context.mapping and context.pace.travel or 0
			moving = grant.clause == "while moving" and (always or travel > 0)
			if moving and not always then rate = rate * travel / (context.pace.killTime + travel) end
		elseif event == "warcry" then
			rate = 0
			local silent
			for _, skill in ipairs(model.ActiveSkills(env)) do
				silent = silent or skill.skillData.triggeredByAutoexertion
				local probe = skill.skillTypes[SkillType.Warcry] and model.IsDirect(skill) and facts.Probe(skill)
				local cooldown = probe and probe.player.output.Cooldown or 0
				if cooldown > 0 then rate = m_max(rate, 1 / cooldown) end
			end
			-- https://poedb.tw/us/Autoexertion
			if rate == 0 then return nil, silent and grant.charges and { off = "Autoexertion stops your Warcries from giving you Charges",
				offMore = "Use the Warcry yourself to get them." } or nil end
		elseif event == "mana" or event == "life" then
			rate = (out[event == "mana" and "ManaPerSecondCost" or "LifePerSecondCost"] or 0) * policy.Activity(context, out) / grant.spent
		elseif event == "ailment" then
			local applied = facts.Ailment(grant.ailment)
			rate = applied and applied.rate or 0
		elseif event == "use" or event == "cast" then
			rate, why = usesOf(context, grant.skills, event == "cast")
		elseif event == "mine" or event == "trap" then
			rate = main.skillFlags[event] and model.UseRate(context, main, out) * (out[event == "mine" and "MineThrowCount" or "TrapThrowCount"] or 1) or 0
		end
		why = why or not moving and unmet(context, grant.clause, main) or nil
		if why then rate = nil elseif not rate then why = { off = "PoB has no source for how often this happens" } end
	end
	if not rate then return nil, why end
	if grant.limit then rate = m_min(rate, 1 / grant.limit) end
	local chance = grant.chance
	-- A boss has 20 Power and a normal monster 1
	if grant.perPower then chance = m_min(100, chance * policy.WarcryPower(context, out)) end
	return rate * chance / 100, nil, event == "time" or event == "warcry"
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

-- The chance that a hit of this skill Fortifies you, from one modifier
local function fortifyChance(context, text, skill)
	local rest, count, kind = text:match("^(.-) if (%d+) (%a+) items are equipped$")
	if rest then
		if (context.env.player.modDB.multipliers[kind:gsub("^%l", string.upper) .. "Item"] or 0) < tonumber(count) then return 0 end
		text = rest
	end
	if text == "melee hits fortify" then return 100 end
	if text == "melee hits from strike skills fortify" then return skill.skillTypes[SkillType.MeleeSingleTarget] and 100 or 0 end
	local named = text:match("in radius, hits with (.-) fortify$")
	if named then return named == skill.activeEffect.grantedEffect.name:lower() and 100 or 0 end
	return tonumber(text:match("^melee hits have ([%d%.]+)%% chance to fortify$")) or 0
end
-- All chances of one skill together, with their sources
local function fortifies(context, lines, skill)
	local chance, reasons, spent = 0, { }, false
	local name = skill.activeEffect.grantedEffect.name
	for _, line in ipairs(lines) do
		local found = fortifyChance(context, model.NormalizeLine(line.text), skill)
		if found > 0 then chance = chance + found; t_insert(reasons, line.source .. "\n" .. line.text) end
	end
	for _, effect in ipairs(skill.effectList) do
		local id = effect.grantedEffect.id
		-- https://poedb.tw/us/Overheat_Support
		spent = spent or id == "SupportOverheat"
		-- https://poedb.tw/us/Fortify_Support  https://poedb.tw/us/Vigilant_Strike
		if id == "VigilantStrike" or id == "SupportFortify" and not model.IsTriggered(skill) then
			chance = 100
			t_insert(reasons, name .. (id == "SupportFortify" and " is linked to Fortify Support." or " grants Fortification."))
		end
	end
	return m_min(100, chance), reasons, spent
end
-- The game does not tell how much Fortification a hit gives. But every hit adds its own
-- amount, at most once per 0.1 seconds, and keeps it for the full duration. So PoB can
-- tell how much each hit needs to give, and assumes that a hit on a boss gives at least 1.
-- The amount depends on the share of the enemy's life that you deal. A hit that kills a
-- monster gives a lot more, so in maps the hits only have to come often enough: 3 of
-- them, or as many more as a monster needs hits, still last when you reach the next pack.
-- The skill that triggers your main skill counts as well, and one use of a travel skill
-- on the way to the next pack.
-- https://poedb.tw/us/Fortify  https://poedb.tw/us/Version_3.16.0
-- https://www.poewiki.net/wiki/Fortification
local function fortification(context, lines)
	local env, main, db, pace = context.env, context.mainSkill, context.env.player.modDB, context.pace
	if context.derived.buffFortification then return end
	local hits, perPack, reasons, seen, best, only, spender = 0, 0, { }, { }, 0, nil, nil
	for _, skill in ipairs(model.ActiveSkills(env)) do
		if skill.skillTypes[SkillType.Melee] and not skill.minion and not skill.skillFlags.totem and not skill.skillFlags.trap and not skill.skillFlags.mine then
			local chance, sources, spent = fortifies(context, lines, skill)
			if chance > 0 then
				local use, name = context.facts.Use(skill), skill.activeEffect.grantedEffect.name
				local rate = (skill == main and context.selfHit and policy.HitRate(context, env.player.output) or use.kind == "linked" and use.hits or 0) * chance / 100
				local arrivals = use.kind == "movement" and pace.killTime and use.rate * (pace.killTime + pace.travel) * chance / 100 or 0
				if rate > 0 or arrivals > 0 then
					hits, perPack = hits + rate, perPack + arrivals
					if rate > best then best, spender = rate, spent and name or nil end
					for _, source in ipairs(sources) do if not seen[source] then seen[source] = true; t_insert(reasons, source) end end
				else
					only = only or { name = name, reason = table.concat(sources, "\n") }
				end
			end
		end
	end
	hits = m_min(10, hits)
	if hits + perPack <= 0 then
		if only then
			context.decline("buffFortification", "your main skill doesn't Fortify you", "Only while you also use " .. only.name .. ".", only.reason, { only = only.name })
		end
		for _, source in ipairs(Grants.FortifySources(env, lines)) do
			if source.kill then
				context.decline("buffFortification", context.mapping and "you only get it from killing a rare or unique enemy" or "it needs a kill, and a boss fight has none", nil,
					source.line.source .. "\n" .. source.line.text)
			end
		end
		return
	end
	local reason = table.concat(reasons, "\n")
	if spender then
		context.decline("buffFortification", spender .. " spends it with every use", "Overheat Support consumes all Fortification.", reason)
		return
	end
	local mods, cfg = main.skillModList, main.skillCfg
	local cap = db:Override(nil, "MaximumFortification") or mods:Sum("BASE", cfg, "MaximumFortification")
	local duration = (mods:Override(nil, "FortifyDuration") or data.misc.FortifyBaseDuration) * (1 + mods:Sum("INC", nil, "FortifyDuration") / 100)
	local gains = hits * duration
	local enough, assumption, off
	if context.mapping and pace.killTime then
		local fighting, left, packs = 0, duration, 0
		while left > pace.travel do
			fighting, left, packs = fighting + m_min(left - pace.travel, pace.killTime), left - pace.travel - pace.killTime, packs + 1
		end
		gains = hits * fighting + perPack * m_max(1, packs)
		enough = gains >= m_min(cap, 3 * m_max(1, pace.volleyTime * pace.speed))
		assumption = policy.Scenario("Hits on normal monsters give a lot of Fortification.", "PoB assumes hits on normal monsters give a lot of it.")
		off = string.format("only %.1f hits give it before you reach the next pack", gains)
	else
		enough = gains >= cap
		assumption = policy.Scenario("Each hit gives at least 1 Fortification.", "PoB assumes each hit gives at least 1. Very weak hits can give none.")
		off = string.format("each hit has to give about %.0f to stay at %g", math.ceil(cap / gains), cap)
	end
	context.suggest("buffFortification", string.format("%s\nAbout %.1f hits that Fortify still last out of %gs, for a maximum of %g.", reason, gains, duration, cap), not enough,
		"Fortification", nil, nil, assumption, nil, nil, { off = not enough and off or nil, on = enough and "your hits give it often enough" or nil,
			onMore = enough and string.format("About %.0f of your hits still count at any moment.", gains) or nil, data = { hits = gains, duration = duration, limit = cap } })
end

-- Focus is yours to use, and nothing in a build tells how often you do.
local function focus(context, lines)
	local reason
	for _, line in ipairs(lines) do
		if not reason and model.NormalizeLine(line.text):find("while focused", 1, true) then reason = line.source .. "\n" .. line.text end
	end
	for _, skill in ipairs(model.ActiveSkills(context.env)) do
		local name = skill.activeEffect.grantedEffect.name
		if name == "Focus" then reason = reason or "Your Focus skill." end
		for _, effect in ipairs(skill.effectList) do
			if effect.grantedEffect.id == "SupportTriggerSpellFromHelmet" then reason = reason or "Focus triggers your " .. name .. "." end
		end
	end
	if not reason then return end
	local share = 100 * focusDuration / (focusDuration + focusCooldown)
	context.suggest("conditionFocused", string.format("%s\nFocus lasts %d seconds and is ready again %d seconds later, so about %.0f%% of the time.",
		reason, focusDuration, focusCooldown, share), true, "Focused", nil, nil, nil, nil, nil, { ask = "Do you use Focus whenever it is ready?", share = share,
		offMore = string.format("Even then it is active only about %.0f%% of the time.", share), data = { duration = focusDuration, share = share } })
end

-- One proposal per effect, from all of its sources together.
function Grants.Detect(context)
	local found, order, native = { }, { }, { }
	local facts = context.facts
	local function add(var, effect, source, rate, duration, why, steady)
		if effect.elsewhere or not context.options[var] or context.derived and context.derived[var] then return end
		local entry = found[var]
		if not entry then
			entry = { effect = effect, sources = { }, declined = { }, rate = 0, expected = 0, steady = 0 }
			found[var] = entry
			t_insert(order, var)
		end
		-- Some bosses can't be Taunted, or only once every 8 seconds: https://poedb.tw/us/Taunt
		if var == "conditionEnemyTaunted" and not context.mapping then why = why or { off = "some bosses can't be Taunted, or only every 8s" } end
		if why or not rate or not duration then
			t_insert(entry.declined, { source = source, about = Grants.Worded(why or { off = "PoB has no source for how long it lasts" }, source) })
		elseif rate > 0 then
			t_insert(entry.sources, source)
			entry.rate, entry.expected = entry.rate + rate, entry.expected + rate * duration
			if steady then entry.steady = m_max(entry.steady, m_min(1, rate * duration)) end
		end
	end
	local lines = { }
	for _, line in ipairs(Grants.Lines(context)) do t_insert(lines, line) end
	for _, line in ipairs(context.flaskLines or { }) do t_insert(lines, line) end
	for _, line in ipairs(lines) do
		for part in (StripEscapes(line.text) .. "\n"):gmatch("([^\n]+)\n") do
			local grant = Grants.Parse(model.NormalizeLine(part))
			if grant and grant.effects[1] and (not grant.slot or grant.slot == line.location) then
				local rate, why, steady = Grants.Rate(context, grant)
				if rate or why then
					for _, effect in ipairs(grant.effects) do
						local source = line.source .. "\n" .. part
						for _, mod in ipairs(line.mods or { }) do
							if mod.name:match("^Condition:") and not (mod[1] and mod[1].var == "CriticalStrike") then native[effect[2]] = true end
						end
						-- "Minions created Recently" keep the effect for as long as they count as recent
						local duration = grant.duration or effect[4] or grant.clause == "created recently" and policy.recentWindow
							or grant.event == "hit" and effect[2]:match("^conditionEnemy") and 1
						if effect.ground then
							add(effect[2], effect, source, nil, duration, why or { off = "it needs the enemy on your " .. effect[3] })
							if type(effect.ground) == "string" then
								add(effect.ground, effect, source, nil, duration, why or { off = "you have to stand on your " .. effect[3] })
							end
						else
							add(grant.actor == "minion" and effect.minion or effect[2], effect, source, rate and rate * grant.perHit, duration, why, steady)
						end
					end
				end
			end
		end
	end
	fortification(context, lines)
	focus(context, lines)
	for _, skill in ipairs(model.ActiveSkills(context.env)) do
		for _, link in ipairs(skill.effectList) do
			local stats = calcLib.buildSkillInstanceStats(link, link.grantedEffect)
			for stat, var in pairs(hitStats) do
				if (stats[stat] or 0) > 0 then
					local effect
					for _, candidate in ipairs(enemyEffects) do if candidate[2] == var then effect = candidate end end
					local name = skill.activeEffect.grantedEffect.name
					local chance = m_min(100, stat == "global_maim_on_hit" and 100 or stats[stat])
					local source = string.format("%s%s\n%g%% chance on hit", name, link ~= skill.activeEffect and " with " .. link.grantedEffect.name .. " Support" or "", chance)
					local use = facts.Use(skill)
					local rate, why
					if skill.activeEffect.grantedEffect.id == "AnimateGuardiansWeapon" and not context.mapping then
						-- https://poedb.tw/us/Animate_Guardians_Weapon
						why = { off = "your Animated Guardian only gets these weapons from kills" }
					elseif skill.minion then
						local probe = facts.Probe(skill)
						if probe and probe.minion then
							rate = facts.MinionHitRate(skill) * (use.kind == "main" and policy.Activity(context, probe.minion.output, "hit") or 1)
								* m_max(1, probe.player.output.ActiveMinionLimit or 1) * chance / 100
						end
					elseif use.kind == "main" or use.kind == "linked" then
						rate = use.hits * chance / 100
					elseif skill.skillFlags.hit and skill.skillFlags.totem then
						-- https://poedb.tw/us/Totem
						local probe = facts.Probe(skill)
						rate = probe and policy.RawHitRate(probe.player.output) * chance / 100
					elseif skill.skillFlags.hit then
						why = use.only and { off = "your main skill doesn't do this", offMore = "Only while you also use " .. use.only .. ".", only = use.only }
							or { off = "PoB has no source for how often " .. name .. " is triggered" }
					end
					if rate or why then add(var, effect, source, rate, effect[4] or 1, why) end
				end
			end
		end
	end
	for _, var in ipairs(order) do
		local entry = found[var]
		local effect, cap = entry.effect, entry.effect[5]
		local duration = entry.rate > 0 and entry.expected / entry.rate
		if entry.rate > 0 and cap then
			-- Every application has its own duration, so the average number is rate times duration
			local hits = context.mapping and select(2, policy.MonsterShare(context.pace, entry.rate))
			-- Each monster starts without any, and gains them evenly until it dies
			local kept, speed = entry.expected, context.pace.speed
			local function reached(count) return m_min(kept, entry.rate / speed * (count - 1) / 2) end
			local monsters = hits and policy.Monsters(context.pace, nil, function(time) return reached(m_max(1, time * speed)) >= 0.5 end)
			if hits then entry.expected = reached(hits) end
			local amount = m_min(cap, math.floor(entry.expected + 0.5))
			local about = { data = { rate = entry.rate, duration = duration, limit = cap, monsters = monsters } }
			if amount >= 1 then
				about.on = string.format("you keep about %d on the enemy", amount)
				local rare = monsters and m_min(cap, math.floor(reached(m_max(1, monsters[3].time * speed)) + 0.5)) or amount
				if rare > amount then about.onMore = string.format("Rare monsters live longer: about %d there.", rare) end
			else
				about.off = hits and "monsters die before it helps" or "you keep less than one on average"
				about.offMore = hits and policy.TooFast(monsters) or nil
			end
			local assumption = policy.Scenario("You keep hitting the enemy.", "PoB assumes you keep hitting.")
			assumption.automatic = amount >= 1
			context.suggest(var, table.concat(entry.sources, "\n") .. string.format("\n%.2f applications per second, about %.1f on average, maximum %d.",
				entry.rate, m_min(cap, entry.expected), cap), amount < 1, effect[3] .. ": " .. m_max(1, amount), m_max(1, amount), nil, assumption, nil, nil, about)
		elseif entry.rate > 0 then
			local assumption = policy.Refresh(context.settings, entry.rate, duration, context.seconds, m_max(entry.steady, policy.Share(entry.rate, duration)))
			-- PoB turns some of these on by itself, such as Onslaught after a kill
			if native[var] then
				assumption.answer = assumption.automatic and "PoB already turns it on when you gain it" or nil
				assumption.automatic = assumption.uptime >= 0.95
			end
			local share = 100 * assumption.uptime
			context.suggest(var, table.concat(entry.sources, "\n") .. string.format(context.mapping and var:match("^conditionEnemy")
				and "\nAn enemy that stays alive has it about %.0f%% of the time." or "\nActive about %.0f%% of the time.", share), not assumption.automatic, effect[3], nil, nil,
				assumption, nil, nil, { on = assumption.automatic and (var:match("^conditionEnemy") and "the enemy gets it often enough" or
					var:match("^minion") and "your minions gain it often enough" or "you gain it often enough") or nil, share = share, data = { rate = entry.rate, duration = duration, share = share } })
		end
		for _, declined in ipairs(entry.declined) do
			local about = declined.about
			context.decline(var, about.off, about.offMore, declined.source, about)
		end
	end
end

return Grants
