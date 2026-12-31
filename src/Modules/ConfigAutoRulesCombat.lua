-- Path of Building
--
-- Combat-event rules for Auto-configure. One table per rule family, all
-- derived from the neutral calculation: recent events, charge and stack
-- mechanics, cast timelines, timed buildup, skill windows, Stuns, resource
-- snapshots, source-backed history and whole-event stacks. Every value is an
-- explicit combat assumption, never a recording of live combat. Depends on
-- ConfigAutoModel.
local t_insert = table.insert

local M = { }
local model = require("Modules.ConfigAutoModel")
local grants = require("Modules.ConfigAutoGrants")
local policy = model.Policy
local canActivate, isDirect, useRate, personal = model.CanActivate, model.IsDirect, model.UseRate, model.Personal

local Events = { capabilities = { }, neutralInputs = { } }
local Mechanics = { capabilities = { }, neutralInputs = { } }
local Timeline = { capabilities = { }, neutralInputs = { } }
local Buildup = { capabilities = { }, neutralInputs = { } }
local Windows = { capabilities = { }, neutralInputs = { }, exclusive = { } }
local Stuns, Resources, History, Stacks = model.Registry(), model.Registry(), model.Registry(), model.Registry()
M.Events, M.Mechanics, M.Timeline, M.Buildup, M.Windows = Events, Mechanics, Timeline, Buildup, Windows
M.Stuns, M.Resources, M.History, M.Stacks = Stuns, Resources, History, Stacks

-- Rule text lives at the end of the file: capability methods and split
-- condition/confirmation rules.
local rules

-- Registry rules are declared next to their evaluators and registered with
-- their text at the end of the file, in declaration order.
local pending = { }
local function define(registry, var, mode, kind, evaluate)
	t_insert(pending, { registry = registry, var = var, model = mode, kind = kind, evaluate = evaluate })
end

-- Shared adapters. Rules that receive facts use facts.Active(), facts.Probe()
-- and facts.Stats() instead; these serve the Detect(context) families.
-- The scanner's probeSkill caches one probe per skill.
local function probeEnv(context, skill)
	if skill == context.mainSkill then return context.env end
	return context.probeSkill(skill) or nil
end
local function probeOutput(context, skill)
	local env = probeEnv(context, skill)
	return env and env.player.output
end
local function skillStats(skill) return calcLib.buildSkillInstanceStats(skill.activeEffect, skill.activeEffect.grantedEffect) end
local function effectStats(effect) return calcLib.buildSkillInstanceStats(effect, effect.grantedEffect) end
local function countLabel(context, var, amount) return StripEscapes(context.options[var].label):gsub(":$", "") .. ": " .. amount end
-- Activation time of a skill at the player's action speed.
local function activationTime(castTime, actionSpeedMod) return (castTime or 0) / math.min(1, math.max(0.01, actionSpeedMod or 1)) end
-- Call of Steel's native constant stats and activation time. PoB ignores the
-- 'Grants Call of Steel' line and never creates the hidden actor; its skill
-- definition still proves availability and timing.
local function callOfSteel(actionSpeedMod)
	local stats = { }
	for _, stat in ipairs(data.skills.CallOfSteel.constantStats) do stats[stat[1]] = stat[2] end
	return stats, activationTime(data.skills.CallOfSteel.castTime, actionSpeedMod)
end

-- Why a gain that depends on another skill does not count, as `about` data
local function notUsed(use, name)
	if use.only then return { off = "your main skill doesn't give it", offMore = "Only while you also use " .. use.only .. ".", only = use.only } end
	return { off = "PoB has no source for how often " .. name .. " hits" }
end
-- How often per second a skill next to your main skill hits, travel time included, and
-- otherwise why PoB does not count it. In maps a travel skill hits once at every pack.
-- The last result leaves the travel time out.
local function linkedHits(facts, skill)
	local use = facts.Use(skill)
	if use.kind == "linked" and use.hits > 0 then return use.hits * facts.context.pace.fighting, use.output, use.link, nil, use.hits end
	local probe = use.kind == "movement" and use.rate > 0 and facts.Probe(skill)
	local output = probe and probe.player.output
	if output then
		local rate = use.rate * math.min(100, output.HitChance or 100) / 100
		return rate, output, "You use it on the way to the next pack.", nil, rate
	end
	return 0, nil, nil, notUsed(use, skill.activeEffect.grantedEffect.name)
end
-- The best explanation when nothing gives an effect: the source that comes closest
local function nearest(missing)
	local best, texts = missing[1].why, { }
	for _, entry in ipairs(missing) do
		if (entry.why.share or 0) > (best.share or 0) then best = entry.why end
		t_insert(texts, entry.text)
	end
	return best, table.concat(texts, "\n")
end
-- Something at fixed moments counts when it covers at least half of the time
local function half(share) return share >= 49.5 end
local function regular(context, var, interval, reason, label, on, window, amount)
	window = window or policy.recentWindow
	local share = 100 * math.min(1, window / math.max(0.01, interval))
	local often = string.format("That covers about %.0f%% of the time.", share)
	if half(share) then
		context.suggest(var, reason, false, label, amount, nil, policy.Scenario("You keep doing this in combat."), nil, nil,
			{ on = on, onMore = often, share = share, data = { duration = window } })
	else
		context.decline(var, string.format("you only do it every %.0fs", interval), often, reason, { share = share, data = { duration = window } })
	end
end
local function warcryAbout(use)
	return use.cooldown and not use.automatic and { off = string.format("you can only use it every %.0fs", use.cooldown),
		share = 100 * math.min(1, use.window / use.cooldown) } or nil
end
-- Average of something that rises from zero by `rate` per second, up to `cap`
local function rising(rate, time, cap)
	if rate * time <= cap then return rate * time / 2 end
	return cap * (1 - cap / rate / time / 2)
end
-- How long you have been fighting the same enemies at most. In maps it starts over with
-- every pack.
local function enemyTime(context) return context.mapping and context.pace.killTime or math.huge end

-- How much of the time you used this skill "recently", from 0 to 1, and otherwise why not:
-- "stays", "only", "ask" or "triggered". A triggered skill does not count as one that you
-- use. https://poedb.tw/us/Trigger
-- You don't use Convocation or Withering Step all the time: one pulls your minions away
-- from the enemy, and the other ends when you attack. https://poedb.tw/us/Withering_Step
local specialMoments = { Convocation = true, ["Withering Step"] = true }
local function recentShare(facts, skill, window)
	local context, types, pace = facts.context, skill.skillTypes, facts.context.pace
	window = window or policy.recentWindow
	if skill.skillFlags.permanentMinion then return 0, "stays" end
	if model.IsTriggered(skill) then return 0, "triggered" end
	if types[SkillType.HasReservation] or specialMoments[skill.activeEffect.grantedEffect.name] then return 0 end
	if not isDirect(skill) then return 0, skill.skillFlags.totem and skill == context.mainSkill and "stays" or "only" end
	local use = facts.Use(skill)
	if use.kind == "main" then
		if types[SkillType.Channel] then return enemyTime(context) <= window and 1 or 0, "stays" end
		return types[SkillType.Vaal] and 1 or math.min(1, use.rate * window)
	end
	if types[SkillType.Vaal] then return 0, "only" end
	if use.kind == "support" and use.interval then
		-- Every pack needs its own curse, and you mark the boss instead of a pack
		if context.mapping and types[SkillType.Mark] then return 0 end
		local interval = context.mapping and types[SkillType.AppliesCurse] and pace.killTime and pace.killTime + pace.travel or use.interval
		return math.min(1, window / interval)
	end
	if use.kind == "linked" then return math.min(1, use.hits * window) end
	if use.kind == "movement" and context.mapping then
		-- You arrive at the pack with it
		return pace.killTime and math.min(1, use.rate * (pace.killTime + pace.travel)) * math.min(1, window / math.max(0.01, pace.killTime)) or 0
	end
	return 0, use.kind == "movement" and "ask" or "only"
end
local function usedRecently(facts, var, label, test)
	local context, missed, names, why = facts.context, 1, { }, { }
	if context.derived and context.derived[var] or not context.options[var] then return end
	for _, skill in ipairs(facts.Active()) do
		if skill ~= context.mainSkill and test(skill) then
			local share, problem = recentShare(facts, skill)
			local name = skill.activeEffect.grantedEffect.name
			if share > 0 then missed = missed * (1 - share); t_insert(names, name) elseif problem then why[problem] = why[problem] or name end
		end
	end
	local share, used = 100 * (1 - missed), table.concat(names, ", ")
	local often = string.format("That covers about %.0f%% of the time.", share)
	if half(share) then
		context.suggest(var, "Skills you use: " .. used .. ".", false, label, nil, nil, policy.Scenario("You keep using these skills."), nil, nil,
			{ on = "you use " .. used, onMore = often, share = share })
	elseif why.ask then
		context.suggest(var, "Skill: " .. why.ask .. ".", true, label, nil, nil, nil, nil, nil,
			{ ask = "Do you keep using " .. why.ask .. " on bosses?", only = why.ask, share = share })
	elseif share > 0 then
		context.decline(var, "you don't use " .. used .. " often enough", often, nil, { share = share })
	elseif why.only then
		context.decline(var, "your main skill doesn't do this", "Only while you also use " .. why.only .. ".", nil, { only = why.only })
	elseif why.triggered then
		context.decline(var, "something else casts " .. why.triggered .. " for you", "A triggered skill does not count as one that you use.")
	elseif why.stays then
		context.decline(var, "your " .. why.stays .. " stays, so you don't keep using it")
	end
end

-- ============================================================================
-- Events: estimates of recent combat events
-- ============================================================================
-- The activation adapters live on the shared model; keep the historical names.
Events.CanActivate, Events.IsDirect, Events.UseRate = canActivate, isDirect, useRate

local countNames = {
	multiplierSkillUsedRecently = "Main-skill activations", multiplierCritRecently = "Attack critical strikes",
	multiplierIgniteAppliedRecently = "Ignites applied", multiplierPoisonAppliedRecently = "Poisons applied",
	multiplierMineDetonatedRecently = "Mines detonated", multiplierTrapTriggeredRecently = "Traps triggered",
	multiplierWarcryUsedRecently = "Warcries used", multiplierCorpseConsumedRecently = "Corpses consumed",
	BlockedPast10Sec = "Blocks in the past ten seconds", multiplierHitsSuppressedRecently = "Spell hits suppressed recently",
}

-- Corpses that you make and use. A boss leaves none of its own. In maps your kills leave
-- them, unless a whole pack dies at once.
local function proposeCorpses(facts)
	local context, main, pace = facts.context, facts.context.mainSkill, facts.context.pace
	local noNeed = false
	for _, line in ipairs(facts.Lines()) do noNeed = noNeed or line.text == "your offering skills do not require a corpse" end
	local creators, consumers, other = { }, { }, nil
	for _, skill in ipairs(facts.Active()) do
		local types, id = skill.skillTypes, skill.activeEffect.grantedEffect.id
		local use, name = facts.Use(skill), skill.activeEffect.grantedEffect.name
		local yours = isDirect(skill) or use.kind == "linked"
		if yours and types[SkillType.CreatesCorpse] then
			local out = probeOutput(context, skill)
			local rate = use.kind == "linked" and use.hits or out and useRate(context, skill, out) or 0
			local amount = (facts.Stats(skill).desecrate_number_of_corpses_to_create or 1) * math.max(1, out and out.Repeats or 1)
			if rate > 0 then t_insert(creators, { name = name, rate = rate, amount = amount, kind = use.kind, main = skill == main or use.kind == "linked" }) end
		end
		if yours and (types[SkillType.DestroysCorpse] or types[SkillType.Offering] or id:match("^DetonateDead") or id:match("^VolatileDead")
			or id:match("^Cremation")) then
			local out = probeOutput(context, skill)
			local rate = (use.kind == "main" or use.kind == "support") and use.rate or use.kind == "linked" and use.hits or 0
			local amount = (facts.Stats(skill).volatile_dead_base_number_of_corpses_to_consume or 1) * math.max(1, out and out.Repeats or 1)
			if rate > 0 then
				t_insert(consumers, { name = name, rate = rate, amount = amount, kind = use.kind, main = use.kind ~= "support",
					free = noNeed and types[SkillType.Offering] })
			else other = other or name end
		end
	end
	-- You use a skill such as Desecrate when another skill of yours needs the corpses
	local fromKills = context.mapping and (pace.volleys or 0) >= 2
	local spawned, spawnedReason, used, usedReason = 0, nil, 0, nil
	for _, creator in ipairs(creators) do
		if creator.main and creator.rate > spawned then spawned, spawnedReason = creator.rate, creator.name .. " creates corpses." end
	end
	for _, consumer in ipairs(consumers) do
		local best, reason = 0, nil
		for _, creator in ipairs(creators) do
			-- Your main skill takes turns with a skill that you cast to feed it
			local rate = consumer.kind == "main" and creator.kind ~= "linked" and creator.kind ~= "main"
				and 1 / (1 / consumer.rate + consumer.amount / creator.amount / creator.rate)
				or math.min(consumer.rate, creator.rate * creator.amount / consumer.amount)
			if rate > best then
				best, reason = rate, string.format("%s creates %g corpses; %s consumes %g.", creator.name, creator.amount, consumer.name, consumer.amount)
			end
			if not creator.main then
				local casts = rate * consumer.amount / creator.amount
				if casts > spawned then spawned, spawnedReason = casts, creator.name .. " makes the corpses for " .. consumer.name .. "." end
			end
		end
		if fromKills and best < consumer.rate then
			local rate = math.min(consumer.rate * (consumer.main and pace.fighting or 1), pace.killRate / consumer.amount)
			if rate > best then best, reason = rate, consumer.name .. " consumes the corpses of the monsters that you kill." end
		end
		if best > 0 and not consumer.free and best * consumer.amount > used then used, usedReason = best * consumer.amount, reason end
	end
	if spawned > 0 then
		regular(context, "conditionSpawnedCorpseRecently", 1 / spawned, spawnedReason, "Recently created corpses", "you keep making corpses")
	end
	local none = { off = "a boss fight has no corpses", offMore = "Nothing that you use creates them." }
	if context.mapping then none = { off = "the whole pack dies at once, before there are corpses" } end
	if used > 0 then
		regular(context, "conditionConsumedCorpseRecently", 1 / used, usedReason, "Recently consumed corpses", "you keep consuming corpses")
		regular(context, "conditionConsumedCorpseInPast2Sec", 1 / used, usedReason, "Consumed corpses in the past two seconds", "you keep consuming corpses", 2)
		local amount = math.floor(used * policy.recentWindow + 0.5)
		if amount > 0 then
			context.suggest("multiplierCorpseConsumedRecently", usedReason, false, "Corpses consumed: " .. amount, amount, nil,
				policy.Scenario("You keep using your corpse skills."), nil, nil,
				{ on = "you consume about " .. amount, data = { rate = used, unit = "corpses" } })
		else
			context.decline("multiplierCorpseConsumedRecently", string.format("you only consume one every %.0fs", 1 / used), nil, usedReason)
		end
	elseif consumers[1] or other then
		if not consumers[1] then
			none = { off = "your main skill doesn't consume corpses", offMore = "Only while you also use " .. other .. ".", only = other }
		elseif consumers[1].free then none = { off = "your Offerings don't need a corpse" } end
		for _, var in ipairs({ "conditionConsumedCorpseRecently", "conditionConsumedCorpseInPast2Sec", "multiplierCorpseConsumedRecently" }) do
			context.decline(var, none.off, none.offMore, nil, none)
		end
	end
	if not creators[1] and not fromKills then context.decline("multiplierNearbyCorpse", none.off, none.offMore, nil, none) end
end

-- What your main skill's minions are like while they fight: how old they are and how much
-- Life they have. PoB takes one average minion for all of them.
local function proposeMinionStates(facts)
	local context, env, main = facts.context, facts.env, facts.context.mainSkill
	local actor, pace = env.minion, context.pace
	if not main.minion or not actor or actor.hostile or not model.SkillEnabled(main) then return end
	local out, life = env.player.output, actor.output.Life or 0
	local name = main.activeEffect.grantedEffect.name
	local permanent, stats = main.skillFlags.permanentMinion, facts.Stats(main)
	local age, rate = math.huge, 0
	if permanent then
		context.decline("minionsConditionCreatedRecently", "your minions stay, so you don't keep summoning them")
	elseif main.activeEffect.grantedEffect.id == "AnimateGuardiansWeapon" then
		-- https://poedb.tw/us/Animate_Guardians_Weapon
		age = out.Duration or age
		context.decline("minionsConditionCreatedRecently", context.mapping and "PoB has no source for how often a kill gives you a weapon"
			or "your Animated Guardian only gets these weapons from kills")
	else
		-- One use can make several, and the limit replaces a minion with every new one. That
		-- a new minion replaces the oldest at the limit is an assumption: PoeDb does not tell.
		local limit = out.ActiveMinionLimit or stats.base_number_of_blink_mirror_arrow_rain_of_arrows_clones
			or stats.base_number_of_blink_mirror_arrow_elemental_hit_clones
		local perUse = 0
		for stat, amount in pairs(stats) do if stat:match("^number_of_.*_to_summon$") then perUse = perUse + amount end end
		rate = useRate(context, main, out)
		if rate <= 0 then rate = (out.TriggerRate or out.Speed or 0) * policy.Activity(context, out) end
		perUse = math.max(1, perUse)
		age = out.Duration or age
		-- Some skills refresh a minion at the limit instead: https://poedb.tw/us/Minion
		local refreshes = rate > 0 and limit and age * rate * perUse >= limit
			and (main.activeEffect.grantedEffect.description or ""):find("refresh", 1, true)
		if refreshes then
			context.decline("minionsConditionCreatedRecently", "at the limit, " .. name .. " refreshes a minion instead of making a new one")
		elseif rate > 0 and limit then age = math.min(age, limit / (rate * perUse)) end
		if rate > 0 and age < math.huge and not refreshes then
			local reason = string.format("%s: %.2f uses per second, %g minion%s each%s. A minion is replaced after about %.1fs.", name, rate, perUse,
				perUse == 1 and "" or "s", limit and string.format(", at most %g", limit) or "", age)
			local share = 100 * math.min(1, policy.recentWindow / age)
			if half(share) then
				context.suggest("minionsConditionCreatedRecently", reason, false, "Recently created minions", nil, nil,
					policy.Scenario("You keep using your minion skill."), nil, nil, { on = string.format("a minion is only about %.1fs old when a new one replaces it", age), share = share })
			else
				context.decline("minionsConditionCreatedRecently", string.format("only about %.0f%% of your minions are that new", share),
					string.format("Each stays about %.0fs.", age), reason, { share = share })
			end
			if out.Duration and age >= out.Duration then
				regular(context, "conditionMinionsDiedRecently", 1 / rate / perUse, reason, "Recent deaths from minions that run out", "your minions keep running out")
			end
		end
	end
	if life <= 0 then return end

	local safe = main.skillTypes[SkillType.MinionsAreUndamagable] or actor.modDB:Flag(nil, "Condition:CannotBeDamaged")
	local regen = actor.output.NetLifeRegen or actor.output.LifeRegenRecovery or 0
	local low = (actor.output.LowLifePercentage or data.misc.LowPoolThreshold * 100) / 100
	local explodes, lingers = false, nil
	for _, skill in ipairs(env.player.modDB:List(nil, "ExtraMinionSkill")) do explodes = explodes or skill.skillId == "MinionInstability" end
	-- https://poedb.tw/us/Prolonged_Servitude
	for _, line in ipairs(facts.Lines()) do
		lingers = lingers or tonumber(line.text:match("^minions cannot be killed, but die ([%d%.]+) seconds after being reduced to 1 life$"))
	end
	local lowShare = 0
	if regen < 0 and not safe then
		local fighting = math.min(age, enemyTime(context))
		local lifetime = math.min(fighting, life / -regen + (lingers or 0))
		lowShare = 100 * math.max(0, 1 - life * (1 - low) / -regen / lifetime)
	end
	local lowReason = string.format("Your %s has %.0f Life and loses %.0f per second.", actor.minionData.name, life, -regen)
	if explodes then
		-- https://poedb.tw/us/Minion_Instability
		context.decline("minionsConditionLowLife", "your minions explode when they reach low Life")
	elseif half(lowShare) then
		context.suggest("minionsConditionLowLife", lowReason, false, "Minions on low Life", nil, nil, policy.Scenario("Nothing else heals your minions."),
			nil, nil, { on = string.format("they are on low Life about %.0f%% of the time", lowShare), onMore = "They lose more Life than they recover.", share = lowShare })
	elseif lowShare > 0 then
		context.decline("minionsConditionLowLife", string.format("they are on low Life only about %.0f%% of the time", lowShare), nil, lowReason,
			{ share = lowShare })
	else
		context.decline("minionsConditionLowLife", regen < 0 and "your minions don't live long enough to get there" or "nothing in your build keeps your minions on low Life")
	end

	local hit = not safe and facts.SingleHit(env, actor)
	local loss = hit and hit.lifeLost * context.settings.incomingHitRate or 0
	if regen < 0 and not safe then
		context.decline("minionsConditionFullLife", "your minions keep losing Life", nil, lowReason)
	elseif loss <= regen then
		context.suggest("minionsConditionFullLife", safe and "Nothing can damage your minions."
			or string.format("Hits take %.0f Life per second from your %s, and it recovers %.0f.", loss, actor.minionData.name, regen), false,
			"Minions on full Life", nil, nil, policy.Scenario("Enemies hit one minion as often as they would hit you."), nil, nil,
			{ on = safe and "nothing can damage them" or loss > 0 and "they recover more Life than hits take" or "hits don't reach their Life" })
	else
		context.decline("minionsConditionFullLife", "hits take more Life than they recover",
			string.format("About %.0f against %.0f per second.", loss, regen))
	end
end

function Events.Detect(context)
	local env, emit, facts = context.env, context.suggest, context.facts
	local main, output = context.mainSkill, context.env.player.output
	local seconds = policy.FightSeconds(context)
	local window = math.min(seconds, policy.recentWindow)
	local enabledMain = model.SkillEnabled(main)
	local mainName = main.activeEffect.grantedEffect.name
	local ownHit = enabledMain and context.selfHit
	local hits = policy.HitRate(context, output)
	local function count(var, rate, reason, review, cap, recentWindow, about)
		local window = recentWindow or window
		local expected = math.max(0, rate or 0) * window
		if expected <= 0 then return end
		local amount, belowOne
		amount, review, belowOne = model.Count(expected, review)
		if cap then amount = math.min(cap, amount) end
		local assumption = {
			rule = "event-count", rate = rate, window = window, expected = expected,
			description = string.format("About %.2f events in %.1f seconds.", expected, window),
		}
		if belowOne then
			assumption.description = assumption.description .. " Confirm at least one happens."
		else
			assumption.description = assumption.description .. " The expected event count is rounded down."
		end
		assumption.automatic = not review
		if review and not about then
			about = belowOne and { off = "it happens less than once in " .. string.format("%g", window) .. "s", share = 100 * policy.Share(rate, window) } or nil
		end
		emit(var, reason, review, (countNames[var] or "Recent events") .. ": " .. amount, amount, nil, assumption, nil, nil, about)
	end
	local function event(var, rate, reason, label, recentWindow, review, about)
		if (rate or 0) <= 0 then return end
		local assumption = policy.Rate(context.settings, rate, recentWindow or math.min(seconds, 4))
		emit(var, reason, review or not assumption.automatic, label, nil, nil, assumption, nil, nil, about)
	end
	local active = model.ActiveSkills(env)
	local combat = context.combatEnv.player.output
	local incoming = policy.Incoming(context.settings, combat, env.configInput.enemyDamageType)
	-- The counters follow the same decision as the recent block and suppression checkboxes
	local function rare(rate, recentWindow, known)
		local result = policy.Rate(context.settings, rate, recentWindow, known)
		return not result.automatic, not result.automatic and { off = "it happens too rarely", share = 100 * result.uptime,
			offMore = string.format("It happens about %.1f times in %gs.", result.expected, recentWindow) } or nil
	end
	local blockRate = policy.BlockRate(context, combat)
	local tooRare, about = rare(blockRate, 10, context.blocks and context.blocks.longShare)
	count("BlockedPast10Sec", blockRate,
		string.format("%g incoming hits/s (%s) give %.3f blocks/s.", context.settings.incomingHitRate, incoming.category, blockRate), tooRare, nil, 10, about)
	-- "-2% chance to Suppress Spell Damage per Hit Suppressed Recently": each one makes the next less likely
	local suppressed, lost = incoming.suppressionRate, 0
	for _, mod in ipairs(env.player.modDB.mods.SpellSuppressionChance or { }) do
		if mod[1] and mod[1].var == "HitsSuppressedRecently" and mod.value < 0 then lost = lost - mod.value end
	end
	if suppressed > 0 and lost > 0 then
		local spells = suppressed / combat.EffectiveSpellSuppressionChance * 100
		local start = (combat.SpellSuppressionChance + (combat.SpellSuppressionChanceOverCap or 0)) / 100
		suppressed = math.min(spells, spells * start / (1 + window * spells * lost / 100))
	end
	tooRare, about = rare(suppressed, window)
	count("multiplierHitsSuppressedRecently", suppressed,
		string.format("%g incoming hits/s (%s) give %.3f suppressions/s.", context.settings.incomingHitRate, incoming.category, suppressed),
		tooRare, nil, nil, about)

	if enabledMain then
		for _, resource in ipairs({ "Mana", "Life" }) do
			local netRate = math.max(0, output[resource .. "PerSecondCost"] or 0) * policy.Activity(context, output)
			local spentRate = netRate
			if resource == "Mana" and (output.ManaCost or 0) > 0
				and main.skillModList:Flag(main.skillCfg, "Every2UseManaCostRefund") then spentRate = spentRate * 2 end
			local pool = output[resource .. "Unreserved"] or output[resource] or 0
			local recovery = math.max(0, output[resource .. "RegenRecovery"] or 0)
				+ math.max(0, output[resource .. "LeechGainRate"] or 0)
			-- You can't spend more than you have and get back in that time
			local limit = math.min(1, (pool + recovery * window) / math.max(1, netRate * window))
			local amount = math.floor(spentRate * window * limit + 1e-8)
			local var, name = "multiplier" .. resource .. "SpentRecently", resource:lower()
			local reason = mainName .. ": " .. string.format("%.2f", netRate) .. " " .. name .. "/s spent."
			if amount <= 0 then
				context.decline(var, "your main skill costs no " .. name, nil, reason)
			elseif main.skillFlags.totem or main.skillFlags.permanentMinion then
				-- Your Totem pays for its own skill. https://poedb.tw/us/Totem
				context.decline(var, main.skillFlags.totem and "your Totems stay and pay for their own skill" or "your minions stay, so you don't keep casting", nil, reason)
			else
				emit(var, reason, false, "Estimated " .. name .. " spent: " .. amount, amount, nil,
					policy.Scenario("Main-skill use over a " .. window .. "-second window."), nil, nil, {
						on = "you keep using " .. mainName,
						onMore = limit < 1 and "It costs more than you get back, so PoB counts what you can pay." or nil, data = { rate = spentRate, unit = resource } })
			end
		end
	end

	local mainUses = useRate(context, main, output)
	local activity = policy.Activity(context, output)
	if activity > 0 and canActivate(main) then
		-- Totems and permanent minions stay, so you do not keep casting them
		local lasting = main.skillFlags.permanentMinion or main.skillFlags.totem
		local stays = { off = main.skillFlags.totem and "your Totems stay, so you don't keep casting them" or "your minions stay, so you don't keep casting them" }
		if mainUses > 0 then
			event("conditionUsedSkillRecently", mainUses, "Main skill: " .. mainName .. ".", "Recent use of your main skill", nil, lasting, lasting and stays or nil)
		end
		if main.skillTypes[SkillType.Channel] or main.skillTypes[SkillType.Vaal] then
			local long = main.skillTypes[SkillType.Channel] and seconds > policy.recentWindow
			emit("multiplierSkillUsedRecently",
				"Main skill: " .. mainName .. ". Only the first activation counts.", long,
				"One recent activation of " .. mainName, 1, nil,
				policy.Scenario("The main skill was started recently."), nil, nil, long and { off = "you started channelling it more than 4s ago" } or nil)
		else
			count("multiplierSkillUsedRecently", mainUses, "Main skill: " .. mainName .. ".", lasting, nil, nil, lasting and stays or nil)
		end
	end
	usedRecently(facts, "conditionUsedSkillRecently", "Recent use of your skills", function() return true end)
	usedRecently(facts, "conditionCastSpellRecently", "Recently cast a spell", function(skill) return skill.skillTypes[SkillType.Spell] end)
	usedRecently(facts, "conditionAttackedRecently", "Recently attacked", function(skill) return skill.skillTypes[SkillType.Attack] end)
	-- PoB answers this itself when your main skill summons temporary minions
	usedRecently(facts, "conditionUsedMinionSkillRecently", "Recently used a minion skill", function(skill) return skill.skillTypes[SkillType.Minion] end)
	if main.skillFlags.permanentMinion then
		context.decline("conditionUsedMinionSkillRecently", "your minions stay, so you don't keep using their skills")
	end
	local distinct, distinctNames = { }, { }
	for _, skill in ipairs(active) do
		local id = skill.activeEffect.grantedEffect.id
		if not distinct[id] and skill.skillTypes[SkillType.Spell] and not skill.skillTypes[SkillType.Instant] and recentShare(facts, skill) >= 0.5 then
			distinct[id] = true
			t_insert(distinctNames, skill.activeEffect.grantedEffect.name)
		end
	end
	if #distinctNames > 0 then
		emit("multiplierNonInstantSpellCastRecently", "Non-instant spells you cast: " .. table.concat(distinctNames, ", ") .. ".", false,
			"Different non-instant spells recently: " .. #distinctNames, #distinctNames, nil,
			policy.Scenario("You cast these spells during combat.", "PoB assumes you keep casting."), nil, nil, { on = "you keep casting " .. table.concat(distinctNames, ", ") })
	end

	if ownHit then
		local reason = "Your hits with " .. mainName .. "."
		if main.skillFlags.attack then count("multiplierCritRecently", hits * (output.CritChance or 0) / 100, reason) end
		local elementalCount, elementalNames = 0, { }
		for _, name in ipairs({ "Ignite", "Poison", "Bleed" }) do
			local rate = model.AilmentRate(env, output, hits, name)
			if rate > 0 then
				if name == "Poison" and not main.skillModList:Flag(main.skillCfg, "CannotMultiplePoison") then
					rate = rate * (1 + math.min(1, main.skillModList:Sum("BASE", main.skillCfg, "AdditionalPoisonChance") / 100)
						+ main.skillModList:Sum("BASE", main.skillCfg, "AdditionalPoisonStacks"))
				end
				if name == "Bleed" then
					event("conditionCausedBleedingRecently", rate, reason, "Recently caused Bleeding")
				else
					local limited = name == "Poison" and main.skillModList:Min(main.skillCfg, "PoisonStackLimit") ~= nil
					count("multiplier" .. name .. "AppliedRecently", rate, reason .. " Counts new applications, not active stacks.", limited, nil, nil,
						limited and { off = "the enemy can only have a few of your Poisons", offMore = "PoB has no source for whether more of them count." } or nil)
				end
				if name == "Ignite" and policy.Rate(context.settings, rate, window).automatic then
					elementalCount = elementalCount + 1
					t_insert(elementalNames, name)
				end
			end
		end
		for _, name in ipairs({ "Chill", "Shock", "Scorch", "Brittle", "Sap", "Freeze" }) do
			local rate = model.AilmentRate(env, output, hits, name)
			if rate > 0 and policy.Rate(context.settings, rate, window).automatic then
				elementalCount = elementalCount + 1; t_insert(elementalNames, name)
			end
		end
		if elementalCount > 0 then
			emit("multiplierAppliedAilmentsRecently",
				"Elemental ailments you apply often: " .. table.concat(elementalNames, ", ") .. ".", false,
				"Different elemental ailments recently: " .. elementalCount, elementalCount, nil,
				policy.Scenario("You keep hitting with your main skill.", "PoB assumes you keep hitting."))
		end
		if main.skillFlags.impale then
			local crit = (output.CritChance or 0) / 100
			local chance = (output.ImpaleChance or 0) * (1 - crit) + (output.ImpaleChanceOnCrit or output.ImpaleChance or 0) * crit
			event("conditionImpaledRecently", hits * chance / 100, reason, "Recently Impaled an enemy")
		end
	end

	if canActivate(main) and (main.skillFlags.trap or main.skillFlags.mine) and not (main.skillFlags.trap and main.skillFlags.mine) then
		local mine = main.skillFlags.mine
		local amount = output[mine and "MineThrowCount" or "TrapThrowCount"] or 1
		local reason = "Main " .. (mine and "mine" or "trap") .. " skill: " .. mainName .. ", " .. amount .. " per throw."
		event("conditionThrownTrapOrMineRecently", mainUses, reason, "Recently threw your main traps/mines")
		count(mine and "multiplierMineDetonatedRecently" or "multiplierTrapTriggeredRecently", mainUses * amount, reason)
	end
	if enabledMain and main.skillFlags.totem and main.skillFlags.spell and main.skillFlags.hit then
		event("conditionTotemsHitSpellRecently", hits,
			"Main spell totem: " .. mainName .. ".", "Recent spell hits by your totem")
	end

	local warcryRate, warcryNames, warcryIds = 0, { }, { }
	for _, skill in ipairs(active) do
		local fraction = skill == main and activity or 1
		local name, id = skill.activeEffect.grantedEffect.name, skill.activeEffect.grantedEffect.id
		-- A Warcry of Autoexertion counts as "Warcried Recently": https://www.poewiki.net/wiki/Autoexertion
		if skill.skillTypes[SkillType.Warcry] and not warcryIds[id] and fraction > 0 and (isDirect(skill) or skill.skillData.triggeredByAutoexertion) then
			warcryIds[id] = true
			local out = probeOutput(context, skill)
			if out and (out.Cooldown or 0) > 0 then warcryRate = warcryRate + fraction / out.Cooldown; t_insert(warcryNames, name) end
		end
		if fraction > 0 and isDirect(skill) then
			if skill.skillTypes[SkillType.AppliesCurse] or skill.skillTypes[SkillType.Mark] then
				local mark = skill.skillTypes[SkillType.Mark]
				local share = recentShare(facts, skill)
				local function cast(var, label)
					if share > 0 then regular(context, var, policy.recentWindow / share, "You cast " .. name .. " yourself.", label, "you keep casting " .. name)
					elseif mark and context.mapping then context.decline(var, "you mark the boss, not every pack") end
				end
				if not model.SelfOnlyCurse(context.build, skill) then cast("conditionCursedEnemyRecently", "Recently cursed with " .. name) end
				if mark then cast("conditionCastMarkRecently", "Recently cast " .. name) end
			end
			if skill.skillTypes[SkillType.Guard] and not skill.skillTypes[SkillType.Vaal] then
				local out = probeOutput(context, skill)
				if out and (out.Duration or 0) > 0 and (out.Cooldown or 0) > 0 then
					regular(context, "LostNonVaalBuffRecently", out.Duration + out.Cooldown, name .. ": it runs out, and then its cooldown starts.",
						"Recently lost " .. name .. " after expiry", name .. " keeps running out")
				end
			end
		end
	end
	if warcryRate > 0 then
		local reason = "Warcries used on cooldown: " .. table.concat(warcryNames, ", ") .. "."
		local assumption = policy.Warcry(1 / warcryRate, 1, 8)
		assumption.description = assumption.description .. " Window: 8 seconds."
		emit("conditionUsedWarcryInPast8Seconds", reason, not assumption.automatic, "Used an enabled warcry in the past eight seconds", nil, nil, assumption,
			nil, nil, warcryAbout(assumption))
		local recent = policy.Warcry(1 / warcryRate)
		if recent.automatic and warcryRate * window < 1 then
			emit("multiplierWarcryUsedRecently", reason, false, countNames.multiplierWarcryUsedRecently .. ": 1", 1, nil, recent)
		else
			count("multiplierWarcryUsedRecently", warcryRate, reason, false, 100, nil, warcryAbout(recent))
		end
	end

	proposeCorpses(facts)
	proposeMinionStates(facts)
	for _, item in ipairs(model.ActiveFlasks(env)) do
		local base = item.baseName and item.baseName:match("^(%a+) Flask$")
		if base == "Amethyst" or base == "Ruby" or base == "Sapphire" or base == "Topaz" then
			emit("conditionUsed" .. base .. "FlaskRecently",
				"Active flask: " .. item.name .. " (" .. item.baseName .. ").", false,
				"Recently used your active " .. base .. " Flask", nil, nil,
				policy.Scenario("You keep this flask active."), nil, nil, { on = "PoB counts your " .. base .. " Flask as active", flask = item.name })
		end
	end
end

-- ============================================================================
-- Mechanics: source-specific charge, buff and stack models
-- ============================================================================
-- The source list also needs to show conditional gains in setups where the
-- corresponding event never happens. Only ChargeGeneration estimates uptime.
local chargeNames = { power = "Power", frenzy = "Frenzy", endurance = "Endurance" }
function Mechanics.ChargeSource(text)
	local chance, charge, trigger = text:match("^([%d%.]+)%% chance to gain an? (%a+) charge (.+)$")
	if not charge then charge, trigger = text:match("^gain an? (%a+) charge (.+)$"); chance = charge and 100 end
	if chargeNames[charge] and (tonumber(chance) or 0) > 0 then return chargeNames[charge], tonumber(chance), trigger end
end

function Mechanics.RageSource(text)
	local rage, qualifier, interval = text:match("^gain (%d+) rage on (.-), no more than once every ([%d%.]+) seconds?$")
	if not rage then rage, qualifier = text:match("^gain (%d+) rage on (.-)$") end
	return rage, qualifier, interval
end

-- Skills that can spend a charge instead of waiting for their cooldown
Mechanics.bypassSkills = { ColdSnapBypassCD = "Cold Snap", ConcPathBypassCD = "Consecrated Path of Endurance", FlickerStrikeBypassCD = "Flicker Strike",
	VigilantStrikeBypassCD = "Vigilant Strike" }

-- The Mark on your target. You mark the boss, not every pack. PoB keeps one Mark
-- on the enemy, also one that is triggered. Mark On Hit needs your attacks; how
-- often damage you take triggers it is unknown. https://poedb.tw/us/Mark_On_Hit_Support
function Mechanics.TargetMark(context)
	local env, main = context.env, context.mainSkill
	local name
	for _, curse in ipairs(env.curseSlots or { }) do if curse.isMark then name = curse.name break end end
	for _, skill in ipairs(name and model.ActiveSkills(env) or { }) do
		if skill.skillTypes[SkillType.Mark] and skill.activeEffect.grantedEffect.name == name then
			if context.mapping then return skill, { off = "you mark the boss, not every pack" } end
			if not model.IsTriggered(skill) then return skill end
			local probe = probeEnv(context, skill)
			local uuid = probe and probe.player.mainSkill.skillData.triggerSourceUUID
			if uuid and (main.skillFlags.attack or cacheSkillUUID(main, env) == uuid or main.skillData.triggerSourceUUID == uuid) then return skill end
			return skill, { off = "PoB has no source for how often " .. name .. " is triggered" }
		end
	end
end

-- These depend on using your skill, so they stop while you travel to the next pack
local ownUse = { hit = true, crit = true, nonCrit = true, mana = true, life = true, ailment = true }
-- Shared with cooldown-bypass profiles: capacity and minimum charges are not
-- spendable generation. Keep actor, chance and loss checks in one place.
function Mechanics.ChargeGeneration(context)
	local main, out = context.mainSkill, (context.combatEnv or context.env).player.output
	local rates, reasons, losses, lossesAtMaximum = { Power = 0, Frenzy = 0, Endurance = 0 }, { Power = { }, Frenzy = { }, Endurance = { } }, { }, { }
	local onBlock, onKill, other, missing, fill, filling = { }, { }, { }, { Power = { }, Frenzy = { }, Endurance = { } }, { }, { }
	context.found, context.facts = context.found or { }, context.facts or model.Facts(context)
	local facts = context.facts
	local function missed(charge, text, why) t_insert(missing[charge], { text = text, why = grants.Worded(why, text) }) end
	-- Charges outlast one pack, so count your hits over the travel time as well.
	local hits = context.selfHit and model.SkillEnabled(main) and policy.HitRate(context, out) * context.pace.fighting or 0
	local ownDamage = model.OwnDamage(main)
	local onLoss, loseAll, steady = { }, { }, { }
	-- Every monster hit can roll the charge, for at most one charge per use.
	-- PoeDb states this for one source; assume the same for the others.
	-- https://poedb.tw/us/Power_Charge_On_Critical_Support
	local function perUse(chance) return 1 - (1 - math.min(100, chance) / 100) ^ (context.pace.perHit or 1) end
	-- The source that gives the most charges comes first in the explanation
	local weights = { Power = { }, Frenzy = { }, Endurance = { } }
	local function because(charge, reason, rate)
		t_insert(reasons[charge], reason)
		weights[charge][reason] = (weights[charge][reason] or 0) + rate
	end
	local function add(charge, rate, reason)
		if rates[charge] and rate > 0 then rates[charge] = rates[charge] + rate; because(charge, reason, rate) end
	end
	-- What your other skills give, for at most one charge of each type per hit
	local secondary = { }
	local function addSecondary(skill, charge, gained, reason)
		secondary[skill] = secondary[skill] or { }
		secondary[skill][charge] = (secondary[skill][charge] or 0) + gained
		because(charge, reason, gained)
	end
	for _, line in ipairs(grants.Lines(context)) do
		local text = model.NormalizeLine(line.text)
		local name, chance, trigger = Mechanics.ChargeSource(text)
		local filled, kind = text:match("^([%d%.]+)%% chance that if you would gain (%a+) charges, you instead gain up to")
		if filled and chargeNames[kind] then
			fill[chargeNames[kind]] = (fill[chargeNames[kind]] or 0) + tonumber(filled) / 100
			t_insert(reasons[chargeNames[kind]], line.source .. "\n" .. line.text)
		end
		if name then
			local rate = trigger == "on hit" and hits or trigger == "on critical strike" and hits * (out.CritChance or 0) / 100 or 0
			local probability = math.min(100, chance) / 100
			if trigger == "when you block" then
				-- Swagger and other on-block sources use incoming hits, not the
				-- player's attack rate. https://poedb.tw/us/Swagger
				onBlock[name] = math.min(1, (onBlock[name] or 0) + probability)
				because(name, line.source .. "\n" .. line.text, probability * policy.BlockRate(context, out))
			elseif trigger == "on kill" and ownDamage and policy.KillRate(context, "player") > 0 then
				onKill[name] = math.min(1, (onKill[name] or 0) + probability)
				because(name, line.source .. "\n" .. line.text, probability * policy.KillRate(context, "player"))
			elseif rate > 0 then
				add(name, rate * perUse(chance), line.source .. "\n" .. line.text)
			end
			-- The skill that triggers your main skill, or that it triggers, is yours as well
			for _, hitter in ipairs((trigger == "on hit" or trigger == "on critical strike") and grants.Hitters(context) or { }) do
				if hitter.link then
					local crit = trigger == "on hit" and 1 or (hitter.output.CritChance or 0) / 100
					local gained = hitter.hits * context.pace.fighting * crit * perUse(chance)
					if gained > 0 then addSecondary(hitter.skill, name, gained, line.source .. "\n" .. line.text) end
				end
			end
		end
		-- Every other trigger, such as a timer, a Warcry or a hit on a certain enemy
		local plain = trigger == "on hit" or trigger == "on critical strike" or trigger == "when you block" or trigger == "on kill"
		local grant = not plain and grants.Parse(text)
		if grant and grant.charges and grant.actor == "player" then
			local rate, why = grants.Rate(context, grant)
			if rate and ownUse[grant.event] then rate = rate * context.pace.fighting end
			for _, kind in ipairs(grant.charges) do
				if why then
					missed(kind, line.source .. "\n" .. line.text, why)
				elseif rate and rate > 0 then
					if grant.full then filling[kind] = (filling[kind] or 0) + rate end
					local gained = rate * grant.amount / (grant.all and 1 or #grant.charges)
					other[kind] = (other[kind] or 0) + gained
					because(kind, line.source .. "\n" .. line.text, gained)
					-- The boss also hits you in the phases in which you can't hit it, and time goes on
					-- A Warcry has its own cooldown, but without an enemy near it gets no Power
					if grant.event == "beenHit" or grant.event == "suppress" or grant.event:match("^block") or grant.event == "time" and not grant.clause
						or grant.event == "warcry" and not grant.perPower then
						steady[kind] = (steady[kind] or 0) + gained
					end
				end
			end
		end
		-- Not "Close Range", nor an effect for when you lose a charge
		local loss = text:gsub("^you ", "")
		local loses = loss:match("^lose ") or loss:find("chance to lose ", 1, true)
		for _, name in pairs(chargeNames) do
			local whole = loss:match("^lose all " .. name:lower() .. " charges (.+)$")
			local lossRate = whole == "on critical strike" and hits * (out.CritChance or 0) / 100
				or whole == "when you block" and policy.BlockRate(context, out)
			if lossRate then
				loseAll[name] = (loseAll[name] or 0) + lossRate
			elseif loses and loss:find(name:lower() .. " charge", 1, true) then losses[name] = true end
			local gained = text:match("^gain an? (%a+) charge when you lose an? " .. name:lower() .. " charge$")
			if gained and chargeNames[gained] then t_insert(onLoss, { gained = chargeNames[gained], lost = name, reason = line.source .. "\n" .. line.text }) end
			if loss == "lose all " .. name:lower() .. " charges on reaching maximum " .. name:lower() .. " charges" then lossesAtMaximum[name] = true end
		end
	end
	if hits > 0 then
		if main.activeEffect.grantedEffect.id == "Frenzy" then add("Frenzy", hits, "Main Frenzy grants a Frenzy Charge on a successful hit.") end
		local intrinsic = skillStats(main)
		for _, name in ipairs({ "Power", "Frenzy", "Endurance" }) do
			add(name, hits * perUse(intrinsic["add_" .. name:lower() .. "_charge_on_skill_hit_%"] or 0),
				"The actual main skill's native on-hit " .. name .. " Charge generation, including its quality.")
		end
		for _, effect in ipairs(main.effectList) do
			if effect.grantedEffect.id == "SupportPowerChargeOnCritical" then
				add("Power", hits * (out.CritChance or 0) / 100 * perUse(effectStats(effect)["add_power_charge_on_critical_strike_%"] or 0),
					"Compatible Power Charge on Critical on the main player's skill.")
			end
		end
		-- A Mark gives the attacker the charge. While mapping you rarely mark the pack.
		-- https://poedb.tw/us/Assassins_Mark  https://poedb.tw/us/Warlords_Mark
		local mark, unknown = Mechanics.TargetMark(context)
		for key, name in pairs(mark and chargeNames or { }) do
			local chance = skillStats(mark)["grant_attacker_" .. key .. "_charge_when_hit_%_chance"] or 0
			local reason = string.format("%s: %g%% chance when you hit the marked enemy.", mark.activeEffect.grantedEffect.name, chance)
			if chance > 0 and unknown then missed(name, reason, unknown)
			else add(name, hits * math.min(100, chance) / 100, reason) end
		end
	end
	-- Charges from your other skills
	for _, skill in ipairs(model.ActiveSkills(context.env)) do
		if skill ~= main and (isDirect(skill) or model.IsTriggered(skill)) and skill.skillFlags.hit and not skill.minion then
			local skillName = skill.activeEffect.grantedEffect.name
			local uses, probe, link, why
			local function count(name, chance, critical, source)
				if chance <= 0 then return end
				if not uses then uses, probe, link, why = linkedHits(facts, skill) end
				if uses > 0 then
					addSecondary(skill, name, uses * (critical and (probe.CritChance or 0) / 100 or 1) * perUse(chance), source .. "\n" .. link)
				else
					missed(name, source, why)
				end
			end
			if skill.activeEffect.grantedEffect.id == "Frenzy" then count("Frenzy", 100, false, skillName .. ": one Frenzy Charge on hit") end
			for _, effect in ipairs(skill.effectList) do
				local stats = effectStats(effect)
				local source = skillName .. (effect ~= skill.activeEffect and " with " .. effect.grantedEffect.name .. " Support" or "")
				for key, name in pairs(chargeNames) do
					local onHit = (stats["add_" .. key .. "_charge_on_skill_hit_%"] or 0)
						+ (context.mapping and 0 or stats["chance_to_gain_" .. key .. "_charge_on_rare_or_unique_enemy_hit_%"] or 0)
					local onCrit = stats["add_" .. key .. "_charge_on_critical_strike_%"] or 0
					count(name, onHit, false, string.format("%s: %g%% chance on hit", source, onHit))
					count(name, onCrit, true, string.format("%s: %g%% chance on Critical Strike", source, onCrit))
				end
			end
		end
	end
	for skill, gains in pairs(secondary) do
		local uses = linkedHits(facts, skill)
		for name, rate in pairs(gains) do other[name] = (other[name] or 0) + math.min(rate, uses) end
	end
	-- Several lines can contribute to one chance stat. Never count more than
	-- one generated charge of each type per hit plus one per personal kill.
	for name, rate in pairs(rates) do
		rates[name] = math.min(rate, hits) + (onKill[name] or 0) * policy.KillRate(context, "player") + (other[name] or 0)
	end
	-- "Gain up to your maximum number of" fills you up at once, like a gain that rolls it
	for name, rate in pairs(filling) do fill[name] = (fill[name] or 0) + rate / math.max(rate, rates[name]) end
	local blocks
	if next(onBlock) then
		blocks = policy.BlockRate(context, out)
		for name, chance in pairs(onBlock) do
			rates[name], steady[name] = rates[name] + blocks * chance, (steady[name] or 0) + blocks * chance
			if blocks * chance > 0 then because(name, string.format("%.2f blocks/s with %.1f%% chance per block.", blocks, chance * 100), 0) end
		end
	end
	-- Enduring Cry grants one Endurance Charge per X Warcry Power on each
	-- self-used activation; the native power of the selected target decides.
	local bursts = { }
	local power = policy.WarcryPower(context, out)
	for _, skill in ipairs(model.ActiveSkills(context.env)) do
		local per = isDirect(skill) and skillStats(skill).endurance_charge_granted_per_X_monster_power_during_endurance_warcry
		local probe = per and per > 0 and probeOutput(context, skill)
		local amount = probe and math.min(out.EnduranceChargesMax or 0, math.floor(power / per)) or 0
		if amount > 0 and (probe.Cooldown or 0) > 0 then
			local name = skill.activeEffect.grantedEffect.name
			local fraction = skill == main and policy.Activity(context, out) or 1
			local use = policy.SkillUse(probe.Cooldown, fraction)
			-- The charges last until you use it again
			use.window = math.max(use.window, out.EnduranceChargesDuration or 0)
			use.automatic = use.cooldown ~= nil and use.cooldown <= 2 * use.window
			if use.cooldown and (not bursts.Endurance or amount / use.cooldown > bursts.Endurance.perEvent * bursts.Endurance.rate) then
				bursts.Endurance = { rate = 1 / use.cooldown, perEvent = amount, first = probe.WarcryCastTime or skill.activeEffect.grantedEffect.castTime,
					assumption = use,
					reason = string.format("%s grants %d Endurance Charges per use (%g Warcry Power); %.2fs between uses.", name, amount,
						power, use.cooldown) }
			end
		end
	end
	-- Discharge loses every charge you gain
	for _, entry in ipairs(main.activeEffect.grantedEffect.id:match("^Discharge") and onLoss or { }) do
		add(entry.gained, rates[entry.lost], entry.reason)
	end
	for name, list in pairs(reasons) do
		local order, weight = { }, weights[name]
		for index, reason in ipairs(list) do order[reason] = order[reason] or index end
		table.sort(list, function(a, b)
			local first, second = weight[a] or 0, weight[b] or 0
			if first ~= second then return first > second end
			return order[a] < order[b]
		end)
	end
	return rates, reasons, losses, lossesAtMaximum, bursts, blocks, onBlock, missing, fill, loseAll, steady
end

function Mechanics.Detect(context)
	local env, main, emit, facts = context.env, context.mainSkill, context.suggest, context.facts
	local out, db = env.player.output, env.player.modDB
	local cfg, skillMods = main.skillCfg, main.skillModList
	local seconds, hits = policy.FightSeconds(context), policy.HitRate(context, env.player.output)
	local ownHit = context.selfHit and model.SkillEnabled(main)
	local active = model.ActiveSkills(env)
	-- Your main skill and the attack that triggers it can both give Rage
	local strikers = { }
	if ownHit and main.skillFlags.attack then t_insert(strikers, { skill = main }) end
	for _, skill in ipairs(active) do
		if skill ~= main and isDirect(skill) and skill.skillFlags.attack and not skill.minion then
			local uses, output, link, _, fighting = linkedHits(facts, skill)
			if uses > 0 then t_insert(strikers, { skill = skill, uses = fighting, crit = (output.CritChance or 0) / 100, link = link }) end
		end
	end
	local function weaponFits(skill, pattern)
		-- With two different weapons, hits alternate between them
		local used, fits = 0, 0
		for index = 1, 2 do
			if skill.skillFlags["weapon" .. index .. "Attack"] then
				local weapon = env.player["weaponData" .. index]
				used = used + 1
				if weapon and tostring(weapon.type):lower():match(pattern) then fits = fits + 1 end
			end
		end
		return fits > 0 and (skill.skillData.doubleHitsWhenDualWielding and 1 or fits / used) or 0
	end
	local function stacks(var, amount, reason, review, requires, calculation, about)
		if amount <= 0 or not context.options[var] then return end
		local belowOne
		amount, review, belowOne = model.Count(amount, review)
		if belowOne then about = { off = "you keep less than one on average" } end
		local assumption = policy.Scenario("The source keeps applying during the fight.", "PoB assumes you keep using it.")
		assumption.calculation = calculation
		emit(var, reason, review, countLabel(context, var, amount), amount, requires, assumption, nil, nil, about)
	end
	local chargeRates, chargeReasons, losses, lossesAtMaximum, chargeBursts, blocks, onBlock, chargeMissing, chargeFill, loseAll, steadyRates = Mechanics.ChargeGeneration(context)
	local rageHitAmount, rageCritAmount, rageHitInterval, corrosionChance = 0, 0, 0.5, 0
	local rageReasons, rageMissing, rageLinked, rageOther, rageOtherEvents = { }, { }, { }, 0, 0
	-- https://poedb.tw/us/Rage_Support
	for _, skill in ipairs(active) do
		for _, support in ipairs(skill.effectList) do
			local amount = (isDirect(skill) or model.IsTriggered(skill)) and effectStats(support).gain_x_rage_on_attack_hit or 0
			if amount > 0 then
				local reason = skill.activeEffect.grantedEffect.name .. " with " .. support.grantedEffect.name .. " Support"
				if skill == main and ownHit then rageHitAmount = rageHitAmount + amount; t_insert(rageReasons, reason)
				else
					local uses, _, link, why, fighting = 0, nil, nil, { off = "your main skill doesn't hit" }, 0
					if skill ~= main then uses, _, link, why, fighting = linkedHits(facts, skill) end
					if uses > 0 then
						t_insert(rageLinked, { amount = amount, uses = fighting, skill = skill })
						t_insert(rageReasons, reason .. "\n" .. link)
					else t_insert(rageMissing, { text = reason, why = why }) end
				end
			end
		end
	end
	for _, line in ipairs(grants.Lines(context)) do
		local text = model.NormalizeLine(line.text)
		local reason = line.source .. "\n" .. line.text
		local rage, qualifier, interval = Mechanics.RageSource(text)
		local grant = not rage and grants.Parse(text)
		if grant and grant.rage then
			local rate, why = grants.Rate(context, grant)
			if not rate then t_insert(rageMissing, { text = reason, why = grants.Worded(why or { off = "PoB has no source for how often this happens" }, reason) })
			elseif rate > 0 then
				rageOther, rageOtherEvents = rageOther + rate * grant.rage, rageOtherEvents + rate
				t_insert(rageReasons, reason)
			end
		end
		for _, striker in ipairs(rage and strikers or { }) do
			local skill = striker.skill
			local melee = skill.skillTypes[SkillType.Melee]
			local critical = qualifier == "critical strike with attacks"
			local share = qualifier == "hit with axes or swords" and math.min(1, weaponFits(skill, "axe") + weaponFits(skill, "sword"))
				or qualifier == "hit with axes" and weaponFits(skill, "axe") or 1
			local valid = qualifier == "attack hit" or qualifier == "hit with attacks" or qualifier == "melee hit" and melee
				or qualifier == "melee weapon hit" and melee and not db:GetCondition("Unarmed")
				or qualifier == "hit with axes or swords" and share > 0
				or qualifier == "hit with axes" and share > 0
			if valid or critical then
				local reason = reason
				if striker.uses then
					t_insert(rageLinked, { amount = tonumber(rage) * share, uses = striker.uses, chance = critical and striker.crit, skill = skill })
					reason = reason .. "\n" .. skill.activeEffect.grantedEffect.name .. ": " .. striker.link
				elseif critical then rageCritAmount = rageCritAmount + tonumber(rage) else rageHitAmount = rageHitAmount + tonumber(rage) * share end
				rageHitInterval = math.max(rageHitInterval, tonumber(interval) or 0.5); t_insert(rageReasons, reason)
			end
		end
		corrosionChance = corrosionChance + (tonumber(text:match("^([%d%.]+)%% chance to inflict corrosion on hit with attacks$")) or 0)
	end
	for _, charge in ipairs(policy.chargeTypes) do
		local cap = out[charge .. "ChargesMax"] or 0
		local minimum = math.min(cap, math.max(out[charge .. "ChargesMin"] or 0, out[charge .. "Charges"] or 0))
		local rate = chargeRates[charge]
		local duration = out[charge .. "ChargesDuration"] or 0
		local converted = charge == "Power" and db:Flag(nil, "PowerChargesConvertToAbsorptionCharges")
			or charge == "Frenzy" and db:Flag(nil, "FrenzyChargesConvertToAfflictionCharges")
			or charge == "Endurance" and db:Flag(nil, "EnduranceChargesConvertToBrutalCharges")
		local id = main.activeEffect.grantedEffect.id
		local consumedCharge = (main.activeEffect.grantedEffect.description or ""):match("bypassed by expending an? (%a+) Charge")
		local discharge = id:match("^Discharge") ~= nil
		-- On its natural cooldown the skill spends no charges
		local bypassing, bypassVar = false
		if consumedCharge == charge then
			for var, name in pairs(Mechanics.bypassSkills) do
				if main.activeEffect.grantedEffect.name:sub(1, #name) == name then bypassing, bypassVar = env.configInput[var] ~= false, var end
			end
		end
		local consumes = losses[charge] and not discharge or bypassing
		local retainedCap = lossesAtMaximum[charge] and math.max(minimum, cap - 1) or cap
		local generated, generation = 0
		if rate > 0 then generated, generation = policy.Charges(rate, duration, retainedCap - minimum, context.pace, loseAll[charge], steadyRates[charge]) end
		if generation and chargeFill[charge] then
			-- One gain that fills you up counts for as long as the charges last
			local full = 1 - math.exp(-rate * math.min(1, chargeFill[charge]) * duration)
			generation.average = full * (retainedCap - minimum) + (1 - full) * generation.average
			generation.shares = nil
			generated = math.floor(generation.average + 0.5)
			generation.automatic = generated > 0
		end
		local burst = chargeBursts[charge]
		if discharge and (rate > 0 or burst) then
			-- Each Discharge removes every charge, before its own hit grants new ones,
			-- so it only has what you gained since the last one. https://poedb.tw/us/Discharge
			local uses = (out.Speed or 0) * policy.Activity(context, out) * context.pace.fighting
			local kept = math.min(99, skillStats(main)["discharge_chance_not_to_consume_charges_%"] or 0) / 100
			local filled = math.min(1, chargeFill[charge] or 0)
			local room = math.max(0, cap - minimum)
			local gains = rate * (1 - filled + filled * room) + (burst and burst.rate * burst.perEvent or 0)
			local average = uses > 0 and math.min(room, gains / uses / (1 - kept)) or 0
			generated = math.floor(average + 0.5)
			generation = { rule = "charge-average", average = average, automatic = generated > 0, gained = gains, spent = uses * (1 - kept) * average,
				description = string.format("Discharge removes your charges. You gain about %.1f between two casts, %.2fs apart.", average,
					uses > 0 and 1 / uses or 0) }
		elseif bypassing and rate > 0 then
			-- A use that the cooldown already allows spends nothing
			local natural = context.probeConfig({ [bypassVar] = false })
			local cooldown = natural and natural.player.output.Cooldown or 0
			local uses = useRate(context, main, out)
			local spend = uses > 0 and cooldown > 0 and math.max(0, 1 - 1 / cooldown / uses) or 1
			local average = uses > 0 and policy.SpentCharges(rate / uses, spend, math.max(0, retainedCap - minimum)) or 0
			generated = math.floor(average + 0.5)
			generation = { rule = "charge-average", average = average, automatic = generated > 0, gained = rate, spent = math.min(rate, uses * spend),
				description = string.format("%.1f uses per second spend about %.1f charges and gain %.1f. About %.1f charges left on average.", uses,
					uses * spend, rate, average) }
			consumes = losses[charge]
		elseif burst and burst.assumption.automatic and burst.assumption.cooldown <= duration then
			-- Every use comes before the charges of the last one run out, so they add up
			generated = math.max(0, retainedCap - minimum)
		elseif burst then
			generated = generated + (model.StackCount(seconds, { rate = burst.rate, perEvent = burst.perEvent, first = burst.first, duration = duration,
				refresh = true, cap = math.max(0, retainedCap - minimum) }) or 0)
		end
		local amount = math.min(retainedCap, minimum + generated)
		if retainedCap > 0 and (minimum > 0 or rate > 0 or burst) then
			if burst and not discharge and not (generation and generation.automatic) then generation = burst.assumption end
			local review = amount < 1 or consumes and true or (minimum < amount and not generation.automatic)
			local kept, about = minimum + (generation and generation.average or generated), nil
			if minimum == 0 and amount < 1 then
				about = { off = string.format("you keep only %.1f on average", kept) }
			elseif consumes then
				about = { off = "something in your build also takes these charges away", offMore = "PoB has no source for how often." }
			elseif review and burst then
				about = { off = string.format("you only get them every %.0fs", burst.assumption.cooldown),
					share = 100 * math.min(1, duration / burst.assumption.cooldown) }
			elseif review then
				about = { off = string.format("you keep only %.1f on average", kept) }
			else
				about = { on = amount > minimum and string.format("you keep about %g", amount) or string.format("you always have at least %g", minimum) }
			end
			about.data = { rate = rate, duration = duration, limit = cap }
			about.minimum = minimum > 0 and rate < 0.005 or nil
			amount = math.max(1, amount)
			if burst then t_insert(chargeReasons[charge], burst.reason) end
			local reason = table.concat(chargeReasons[charge], "\n")
				.. string.format("\nMinimum/maximum: %g/%g; generation %.2f/s; duration %gs; fight time %gs.", minimum, cap, rate, duration, seconds)
			if minimum > 0 then reason = reason .. "\nYour minimum gives " .. minimum .. " charges." end
			if lossesAtMaximum[charge] then reason = reason .. "\nYou lose these charges at maximum." end
			local assumption = (amount > minimum and (rate > 0 or burst)) and generation
				or policy.Scenario("Applied together with the charge setting.")
			if assumption == generation then
				assumption.description = assumption.description .. " Applied together with the charge setting."
			end
			assumption.applyTogether = { "override" .. charge .. "Charges" }
			assumption.chargeCount = { kind = charge, value = amount }
			assumption.calculation = {
				gained = generation and generation.gained, spent = generation and generation.spent,
				seconds = seconds, rate = rate, minimum = minimum, retained = math.min(retainedCap, minimum + generated),
				blocks = blocks, onBlock = onBlock[charge], consumes = consumes or nil, burst = burst and burst.perEvent,
				loseAtMax = lossesAtMaximum[charge], duration = duration, average = assumption.average and minimum + assumption.average, shares = assumption.shares,
				cooldown = assumption.rule == "skill-use" and assumption.cooldown or nil, window = assumption.window,
			}
			local label = string.format("Use %g %s Charge%s", amount, charge, amount == 1 and "" or "s")
			emit("use" .. charge .. "Charges", reason, review, label, nil, nil, assumption, nil, nil, copyTable(about))
			emit("override" .. charge .. "Charges", reason, review, charge .. " Charges: " .. amount, amount, { "use" .. charge .. "Charges" }, assumption, nil, nil, about)
		elseif cap > 0 and retainedCap == 0 and rate > 0 then
			emit("use" .. charge .. "Charges",
				"You lose all " .. charge .. " Charges on reaching the maximum of one.", false,
				"Do not retain " .. charge .. " Charges after the forced loss", false, nil, nil, nil, nil, { off = "you lose them all when you reach your maximum" })
		elseif retainedCap > 0 and chargeMissing[charge][1] then
			local why, texts = nearest(chargeMissing[charge])
			context.decline("use" .. charge .. "Charges", why.off, why.offMore, texts, why)
		end
		if not converted and cap > minimum and rate > 0 and charge ~= "Endurance" then
			local assumption = policy.Rate(context.settings, rate, math.min(4, seconds))
			emit("conditionGained" .. charge .. "ChargeRecently", table.concat(chargeReasons[charge], "\n"), not assumption.automatic,
				"Recently generated " .. charge .. " Charges", nil, nil, assumption)
		end
	end

	local rageRegen = math.max(0, db:Sum("BASE", nil, "RageRegen") * calcLib.mod(db, nil, "RageRegen"))
	if rageRegen > 0 then t_insert(rageReasons, string.format("Calculated Rage regeneration: %.2f/s.", rageRegen)) end
	local crit = math.max(0, math.min(1, (out.CritChance or 0) / 100))
	local rageHitRate = rageHitAmount > 0 and hits or hits * crit
	local ragePerHit = rageHitAmount + rageCritAmount * (rageHitAmount > 0 and crit or 1)
	-- One hit per interval gives Rage, whichever skill it comes from. Every source
	-- on the same skill counts for that hit. https://poedb.tw/us/Rage_Support
	local free, linkedRate, counted = 1 / rageHitInterval - (ragePerHit > 0 and math.min(rageHitRate, 1 / rageHitInterval) or 0), 0, { }
	for _, linked in ipairs(rageLinked) do
		if not counted[linked.skill] then
			counted[linked.skill] = math.min(linked.uses, free - linkedRate)
			linkedRate = linkedRate + counted[linked.skill]
		end
		rageOther = rageOther + linked.amount * math.min(linked.uses * (linked.chance or 1), counted[linked.skill])
	end
	local rageRate = rageRegen + rageOther + ragePerHit * math.min(rageHitRate, 1 / rageHitInterval)
	local spender = (out.RagePerSecondCost or 0) > 0 and { perSecond = out.RagePerSecondCost } or nil
	if main.skillData.MaxRageVortexSacrificePercentage and (out.Speed or 0) > 0 then
		spender = spender or { }
		-- The Ragestorm lasts, so you send the next one when it ends
		spender.uses = main.skillPart == 2 and (out.Duration or 0) > 0 and 1 / out.Duration or useRate(context, main, out)
		spender.share = main.skillData.MaxRageVortexSacrificePercentage / 100
		if spender.uses <= 0 then spender.share = nil end
	end
	for _, skill in ipairs(active) do
		if skill.activeEffect.grantedEffect.name == "Berserk" then
			local stats, probe = skillStats(skill), probeOutput(context, skill)
			spender = spender or { }
			spender.berserk = {
				minimum = stats.berserk_minimum_rage or 5, cooldown = probe and probe.Cooldown or 5, growth = 1 + (stats["berserk_rage_loss_+%_per_second"] or 20) / 100,
				loss = stats.berserk_base_rage_loss_per_second or 5,
			}
			for _, line in ipairs(context.lines) do
				local reduced = tonumber(model.NormalizeLine(line.text):match("^berserk has ([%d%.]+)%% reduced rage loss per second$"))
				if reduced then spender.berserk.loss = spender.berserk.loss * (1 - reduced / 100) end
			end
		end
	end
	local rageCap = out.MaximumRage or 0
	local rageMinimum = math.min(rageCap, db:Sum("BASE", nil, "MinimumRage"))
	if rageCap > 0 and (rageRate > 0 or rageMinimum > 0) then
		local delay = out.InherentRageLossDelay or 2
		local gainRate = math.min(rageHitRate + linkedRate, 1 / rageHitInterval)
		local events = (ragePerHit > 0 and gainRate or linkedRate) + rageOtherEvents
		-- With fewer gains you lose the Rage of one gain before the next one comes
		-- You lose Rage only after the delay without a gain or a Hit on you: https://poedb.tw/us/Rage
		local taken = facts.Incoming().rate
		local rare = (out.InherentRageLoss or 10) > 0 and rageRate > 0 and rageRegen == 0 and (events + taken) * delay < 1
		-- During a boss fight it rises to the maximum when you gain more than you lose.
		local loss = rageRegen > 0 and 0 or (out.InherentRageLoss or 10) * math.exp(-(gainRate + taken) * delay)
		local full = not context.mapping and not rare and not spender and rageRate > loss
		local amount = full and rageCap or math.min(rageCap, rageMinimum + rageRate * seconds)
		if rare then amount = math.min(rageCap, rageMinimum + rageRate * (delay + rageRate / events / 2 / (out.InherentRageLoss or 10))) end
		local fullAfter = full and math.ceil((rageCap - rageMinimum) / (rageRate - loss))
		local kept = not rare and spender and policy.SpentRage(rageRate * context.pace.fighting, rageCap, rageMinimum, spender)
		if kept then amount, full, fullAfter = context.mapping and math.min(amount, kept) or kept, false end
		local attack, curve, rise = full and context.pace.tier and policy.BossTime(context.pace, env), nil
		if attack then
			rise = { gain = rageRate - loss, regen = rageRegen, drop = (out.InherentRageLoss or 10) * math.exp(-taken * delay), delay = delay, minimum = rageMinimum, cap = rageCap }
			amount, curve = policy.RageFight(rise, attack / (context.pace.phases + 1), context.pace)
			kept = amount
		end
		local buildUp = curve and string.format("about %.0f on average during this fight, full after about %gs", amount, fullAfter)
			or kept and string.format("about %.0f on average after what you spend", amount)
			or rare and string.format("about %.0f on average, because you lose it between two gains", amount) or full and string.format("full after about %gs", fullAfter)
			or string.format("counted for %gs", seconds)
		stacks("multiplierRage", amount,
			table.concat(rageReasons, "\n")
				.. string.format("\nGeneration %.2f Rage/s, %s; minimum %g, maximum %g; once per %.2fs on hit.", rageRate, buildUp,
					rageMinimum, rageCap, rageHitInterval), false, nil, {
				seconds = seconds, rate = rageRate, minimum = rageMinimum, interval = rageHitInterval,
				hits = rageHitRate, perHit = ragePerHit, regen = rageRegen, spending = spender and not kept or nil, spends = spender ~= nil, frequent = not rare,
				fullAfter = fullAfter, average = kept or nil, curve = curve, rise = rise,
				unit = "Rage", retained = kept and math.floor(kept) or nil,
			}, { on = string.format("you keep about %d", math.floor(amount + 1e-8)), data = { rate = rageRate, unit = "Rage", limit = rageCap } })
	end

	if rageCap > 0 and rageMissing[1] then
		local why, texts = nearest(rageMissing)
		context.decline("multiplierRage", why.off, why.offMore, texts, why)
	end

	-- A Leech ends when the pool it fills is full, which is the same for Life, Mana and
	-- Energy Shield: https://poedb.tw/us/Leech
	if ownHit and hits > 0 then
		local taken = 0
		for _, kind in ipairs(policy.Incoming(context.settings, out, env.configInput.enemyDamageType).categories) do taken = taken + kind.rate end
		-- Discharge only does damage, and so only leeches, with the charges of the finished setup
		local leeches = env.damageOutput or out
		local shield = out.EnergyShield or 0
		for _, pool in ipairs({ "Mana", "Life", "EnergyShield" }) do
			if (leeches[pool .. "LeechGainRate"] or 0) > 0 then
				local name = pool == "EnergyShield" and "Energy Shield" or pool
				local spent = (out[pool .. "PerSecondCost"] or 0) > 0
				-- Hits only reach your Life when one of them breaks your Energy Shield
				local hurt = pool == "EnergyShield" or pool == "Life" and shield <= (out.totalTakenHit or 0)
				local assumption = policy.Rate(context.settings, spent and (model.IsTriggered(main) and hits or useRate(context, main, out)) or hurt and taken or 0)
				emit("conditionLeeching", string.format("%s leeches %s.\n%s", main.activeEffect.grantedEffect.name, name,
					spent and "Each use spends " .. name .. ", so it isn't full." or hurt and "Enemies keep hitting you, so your " .. name .. " isn't full."
					or "Only while your " .. name .. " isn't full."), not assumption.automatic, "Leeching", nil, nil, assumption, nil, nil,
					not assumption.automatic and { off = hurt and "you aren't hit often enough to keep your " .. name .. " below full"
						or "hits don't reach your " .. name .. ", so it stays full" } or { onMore = string.format("You leech %s, and your %s isn't full.", name, name) })
				if assumption.automatic and pool ~= "Mana" then
					emit("conditionLeeching" .. pool, "Your " .. name .. " isn't full while you fight.", false, "Leeching " .. name, nil, nil, assumption, nil, nil,
						{ onMore = string.format("You leech %s, and your %s isn't full.", name, name) })
				elseif pool ~= "Mana" then
					context.decline("conditionLeeching" .. pool, "your " .. name .. " is often full, which ends the Leech")
				end
			end
		end
	end

	if ownHit then
		if (out.BleedDPS or 0) > 0 and (out.BleedStacks or 0) > 0 and (out.BleedDuration or 0) > 0 then
			stacks("multiplierBleedsOnEnemy",
				math.min(out.BleedStacksMax or 1, out.BleedStacks * math.min(1, seconds / out.BleedDuration) * policy.Activity(context, out, "hit")),
				"Active Bleeds with Crimson Dance.")
		end
		if skillMods:Flag(cfg, "Condition:CanInflictRupture") and (out.BleedDPS or 0) > 0 then
			local bleedOnCrit = out.BleedChanceOnCrit
			if bleedOnCrit == nil then
				local total, hands = 0, 0
				for _, hand in ipairs({ "MainHand", "OffHand" }) do
					if out[hand] and out[hand].BleedChanceOnCrit then total = total + out[hand].BleedChanceOnCrit; hands = hands + 1 end
				end
				bleedOnCrit = hands > 0 and total / hands or out.BleedChance or 0
			end
			stacks("multiplierRuptureStacks", math.min(4, hits * (out.CritChance or 0) / 100 * bleedOnCrit / 100 * math.min(seconds, 3)),
				"Rupture from critical hits that cause Bleeding.")
		end
		if main.skillFlags.attack and corrosionChance > 0 then
			local rate = hits * math.min(100, corrosionChance) / 100
			local sustained = policy.Rate(context.settings, rate, math.min(seconds, 4)).uptime >= 0.95
			stacks("multiplierCorrosionStackCount", rate * math.min(seconds, sustained and seconds or 4),
				"Corrosion on hit: " .. corrosionChance .. "% chance.", not sustained, nil, nil,
				not sustained and { off = "you don't apply it often enough", share = 100 * policy.Share(rate, 4) } or nil)
		end
		for _, ailment in ipairs({ "Shock", "Scorch" }) do
			local rate = model.AilmentRate(env, out, hits, ailment)
			local cap = skillMods:Override(cfg, ailment .. "StacksMax") or skillMods:Sum("BASE", cfg, ailment .. "StacksMax")
			if rate > 0 and skillMods:Flag(cfg, ailment .. "CanStack") and cap > 0 then
				stacks(ailment .. "Stacks", math.min(cap, rate * math.min(seconds, out[ailment .. "Duration"] or 0)),
					"Stacking " .. ailment .. " from your hits, up to " .. cap .. ".", false,
					{ "conditionEnemy" .. (ailment == "Shock" and "Shocked" or "Scorched") })
			end
		end
	end
	local conditions, count, off = { }, 0, false
	for _, var in ipairs({ "conditionEnemyFrozen", "conditionEnemyShocked", "conditionEnemyIgnited" }) do
		local proposal = context.found[var]
		if proposal and proposal.review then off = true
		elseif proposal and proposal.value then t_insert(conditions, var); count = count + 1 end
	end
	if count > 0 then
		stacks("multiplierFreezeShockIgniteOnEnemy", count, "Freeze, Shock and Ignite you apply, once each.", false, conditions)
	elseif off then
		context.decline("multiplierFreezeShockIgniteOnEnemy", "you don't Freeze, Shock or Ignite often enough")
	end

	for _, skill in ipairs(active) do
		local name = skill.activeEffect.grantedEffect.name
		if skill.activeEffect.grantedEffect.id == "AspectOfTheSpider" then
			local interval = (skillStats(skill).spider_aspect_web_interval_ms or 0) / 1000
			local cap = skill.skillModList:Sum("BASE", skill.skillCfg, "Multiplier:SpiderWebApplyStackMax")
			local result = probeOutput(context, skill)
			if interval > 0 and cap > 0 and result then
				stacks("aspectOfTheSpiderWebStacks", math.min(cap, math.min(seconds, result.Duration or 0) / interval),
					"Aspect of the Spider: a web every " .. interval .. "s, up to " .. cap .. ".")
			end
		end
		if skill.skillTypes[SkillType.Vaal] and isDirect(skill) then
			local result = probeOutput(context, skill)
			local duration = result and result.SoulGainPreventionDuration or 0
			local reason = "Vaal skill: " .. name .. "; Soul Gain Prevention " .. string.format("%.2f", duration) .. "s."
			if duration > 0 and skill == main then
				emit("conditionSoulGainPrevention", reason, false, "Soul Gain Prevention after using " .. name, nil, nil,
					policy.Scenario("You just used your Vaal skill."), nil, nil, { on = "it starts when you use " .. name })
			elseif duration > 0 then
				context.decline("conditionSoulGainPrevention", "your main skill isn't a Vaal skill", "Only while you also use " .. name .. ".", reason, { only = name })
			end
		end
	end
	if ownHit and isDirect(main) then
		for _, effect in ipairs(main.effectList) do
			if effect.grantedEffect.id == "SupportMomentum" then
				-- At the maximum you lose all Momentum and gain Swiftness for each one that you
				-- lose. Moving loses it as well. https://poedb.tw/us/Momentum_Support
				local maximum, stats = skillMods:Sum("BASE", cfg, "MomentumStacksMax"), effectStats(effect)
				local rate = main.skillTypes[SkillType.Channel]
					and 1000 * policy.Activity(context, out) / math.max(1, stats.support_momentum_stack_while_channelling_base_ms or 1000)
					or useRate(context, main, out)
				local duration = (stats.support_momentum_base_buff_duration_ms or 0) / 1000 * calcLib.mod(skillMods, cfg, "Duration")
				local share = maximum > 0 and 100 * math.min(1, rate * duration / maximum) or 0
				local reason = string.format("Momentum Support: %.2f Momentum/s, Swiftness at %g for %.1fs.", rate, maximum, duration)
				if half(share) then
					stacks("MomentumSwiftnessStacks", maximum, reason, false, nil, nil,
						{ on = string.format("you have Swiftness about %.0f%% of the time", share), share = share })
				elseif share > 0 then
					context.decline("MomentumSwiftnessStacks", string.format("you have Swiftness only about %.0f%% of the time", share), nil, reason, { share = share })
				end
			end
		end
	end
	for _, kind in ipairs({ "Ash", "Frost" }) do
		local var = "conditionEnemyCoveredIn" .. kind
		-- PoB already applies an independent source and caps the effect at 20%, so the
		-- checkbox would change nothing. ConfigAutoGrants reads the other sources.
		if db:Sum("BASE", nil, "CoveredIn" .. kind .. "Effect") > 0 and context.derived and not context.derived[var] then
			context.derived[var] = "PoB already applies Covered in " .. kind .. " from your gear."
		end
	end
	local actor = policy.MainKillActor(env)
	local actorKills = policy.KillRate(context, actor)
	if actorKills > 0 then
		local countVar = actor == "minion" and "multiplierMinionsKilledRecently" or actor == "totem" and "multiplierTotemsKilledRecently"
			or "multiplierKilledRecently"
		local reason = string.format("Mapping: %.2f kills/s (%s).", actorKills, actor)
		stacks(countVar, actorKills * math.min(seconds, 4), reason)
		local rampage = false
		for _, line in ipairs(context.lines) do if model.NormalizeLine(line.text) == "rampage" then rampage = true end end
		if rampage and actorKills * seconds >= 15 then
			stacks("multiplierRampage", math.min(1000, actorKills * seconds),
				reason .. "\nRampage from your gear; the kill streak reaches 15.")
		end
	end
end

-- ============================================================================
-- Timeline: source-backed combat windows
-- ============================================================================
function Timeline.Detect(context)
	local env, main, emit = context.env, context.mainSkill, context.suggest
	local out, seconds = env.player.output, policy.FightSeconds(context)
	local enabled = model.SkillEnabled(main)
	local name = main.activeEffect.grantedEffect.name
	local function value(var, amount, reason, review, assumption, about)
		amount = math.floor(amount + 1e-8)
		if context.options[var] and amount > 0 then
			emit(var, reason, review or false, countLabel(context, var, amount), amount, nil, assumption, nil, nil, about)
		end
	end
	local activity = policy.Activity(context, out)
	if activity > 0 and isDirect(main) then
		local channel = main.skillTypes[SkillType.Channel]
		if channel then
			value("multiplierChannelling", seconds * activity, "Main channel: " .. name .. ".", false,
				policy.Scenario("You channel for " .. seconds * activity .. " seconds without stopping."))
		end
		if main.skillTypes[SkillType.Spell] then
			local rate = useRate(context, main, out)
			local oneCast = channel or main.skillTypes[SkillType.Vaal]
			local reason = "Main self-cast spell: " .. name .. "."
			local lasting = main.skillFlags.permanentMinion
			local function repeated(var, window, label, amount)
				if lasting then context.decline(var, "your minions stay, so you don't keep casting them", nil, reason)
				elseif rate > 0 then regular(context, var, 1 / rate, reason, label, "you keep casting " .. name, window, amount) end
			end
			if oneCast then
				local old = channel and seconds > 1
				emit("conditionCastLast1Seconds", reason, old, "Cast " .. name .. " within the last second", nil, nil,
					policy.Scenario("You cast the spell at the start."), nil, nil, old and { off = "you started casting it more than a second ago" } or nil)
			else
				repeated("conditionCastLast1Seconds", 1, "Recently cast " .. name .. " within one second")
			end
			if not main.skillTypes[SkillType.Instant] then
				if oneCast then
					value("multiplierCastLast8Seconds", 1, reason .. " Counts one activation.", channel and seconds > 8, policy.Scenario("One cast in the last 8 seconds."))
				elseif rate * 8 >= 1 and not lasting then
					value("multiplierCastLast8Seconds", rate * 8, reason .. string.format("\n%.2f casts/s for 8s.", rate), false,
						policy.Scenario("You keep casting the main spell."), { on = "you keep casting " .. name })
				else
					repeated("multiplierCastLast8Seconds", 8, "Spells cast in the last 8 seconds: 1", 1)
				end
			end
		end
	end
	local vaal, vaalNames = { }, { }
	for _, skill in ipairs(env.player.activeSkillList) do
		if isDirect(skill) and (skill ~= main or activity > 0) then
			local id, sourceName = skill.activeEffect.grantedEffect.id, skill.activeEffect.grantedEffect.name
			if skill ~= main and skill.skillTypes[SkillType.Vaal] and not vaal[id] then
				vaal[id] = true; t_insert(vaalNames, sourceName)
			end
			if skill.skillTypes[SkillType.Golem] then
				for _, window in ipairs({ 8, 10 }) do
					context.decline("conditionSummonedGolemInPast" .. window .. "Sec", "your Golem stays, so you don't keep summoning it", "Turn it on if you keep summoning it again.",
						"Golem skill: " .. sourceName .. ".")
				end
			end
		end
		-- Automation can also use it for you
		if skill.activeEffect.grantedEffect.id == "ArcaneCloak" and model.SkillEnabled(skill) then
			local result = probeOutput(context, skill)
			local fraction = skill.skillModList:Sum("BASE", skill.skillCfg, "Multiplier:ArcaneCloakConsumedMana")
			if result and (result.ManaUnreserved or 0) > 0 and fraction > 0 then
				-- Its cooldown does not recover while it is active. https://poedb.tw/us/Arcane_Cloak
				regular(context, "arcaneCloakUsedRecentlyCheck", (result.Cooldown or 0) + (result.Duration or 0),
					string.format("Arcane Cloak spends %.1f%% of your Mana.", fraction * 100), "Recent Arcane Cloak use", "you use Arcane Cloak whenever it is ready")
			end
		end
	end
	if enabled and isDirect(main) and main.skillTypes[SkillType.Vaal] then
		value("multiplierUsedVaalSkillInPast8Seconds", 1, "Main Vaal skill: " .. name .. ".", false, policy.Scenario("You just used your Vaal skill."),
			{ on = "you use " .. name })
	elseif #vaalNames > 0 then
		local only = table.concat(vaalNames, ", ")
		context.decline("multiplierUsedVaalSkillInPast8Seconds", "your main skill isn't a Vaal skill", "Only while you also use " .. only .. ".", nil,
			{ only = only, value = #vaalNames })
	end
	if enabled then
		-- It keeps growing, so count the average of the fight
		local pace, fight = context.pace, nil
		if context.mapping then fight = pace.killTime
		elseif pace.tier then
			fight = policy.BossTime(pace, env)
			fight = fight and fight + pace.phases * pace.phaseTime
		end
		if fight and fight >= 2 then
			-- The modifiers that use it stop at 100 seconds
			value("enemyMultiplierEnemyPresenceSeconds", rising(1, fight, 100), string.format("The fight takes about %.0fs.", fight), false,
				policy.Scenario("The enemy stays near you during the fight."), { on = string.format("the fight takes about %.0fs", fight),
					onMore = "PoB counts the average.", data = { duration = fight } })
		elseif fight then
			context.decline("enemyMultiplierEnemyPresenceSeconds", string.format("the enemy dies in about %.1fs", fight))
		end
	end
	local kills = policy.KillRate(context, "player")
	if not model.OwnDamage(main) or kills <= 0 then return end
	local reason = "Regular kills: " .. kills .. " kill/s with " .. name .. "."
	-- `chance`: how likely a monster has the effect when it dies. One of the pack is enough.
	local function killEvent(var, detail, chance, window)
		window = window or 4
		local share = policy.KillShare(context.pace, window) or policy.Share(kills, window)
		local assumption = policy.Rate(context.settings, kills * chance, window, share * (1 - (1 - chance) ^ math.max(1, context.pace.packSize or 1)))
		emit(var, reason .. "\n" .. detail, not assumption.automatic, StripEscapes(context.options[var].label), nil, nil, assumption)
	end
	killEvent("conditionKilledLast3Seconds", "Uses this setting's three-second window.", 1, 3)
	local ownHit = context.selfHit and enabled
	local hits = ownHit and policy.HitRate(context, out) or 0
	-- One of the hits that a monster takes has to apply it
	local function carries(name)
		local rate = model.AilmentRate(env, out, hits, name)
		if rate <= 0 then return 0 end
		local _, taken = policy.MonsterShare(context.pace, rate, hits)
		return 1 - (1 - math.min(1, rate / hits)) ^ (taken or 1)
	end
	local poison = carries("Poison")
	if poison > 0 then killEvent("conditionKilledPoisonedLast2Seconds", "Your hits Poison enemies before they die.", poison, 2) end
	local dot = (out.TotalDot or 0) > 0 and not main.skillFlags.hit and 1 or math.max(poison, carries("Ignite"), carries("Bleed"))
	if dot > 0 then killEvent("conditionKilledAffectedByDoT", "Your damage over time affects enemies before they die.", dot) end
	local freeze = carries("Freeze")
	if freeze > 0 then killEvent("conditionShatteredEnemyRecently", "Your hits Freeze enemies before they die.", freeze) end
	local shock = carries("Shock")
	if shock > 0 then
		local window = math.min(seconds, 4)
		local expected = kills * shock * window
		local review = expected < 1
		local about = review and { off = "you don't Shock often enough", share = 100 * expected }
			or { on = string.format("you kill about %.0f in 4s", expected) }
		local assumption = policy.Scenario("Your hits Shock enemies before they die.")
		for _, var in ipairs({ "multiplierShockedEnemyKilledRecently", "multiplierShockedNonShockedEnemyRecently" }) do
			value(var, math.max(1, expected),
				reason .. "\nYour hits Shock; counts enemies, not hits.", review, assumption, copyTable(about))
		end
	end
end

-- ============================================================================
-- Buildup: timed buildup from actual generators
-- ============================================================================
-- Average Bark: you gain 2 per second once no attack hit you for 4 seconds, and lose 1 for
-- every attack that does. https://poedb.tw/us/Barkskin
local function averageBark(rate, cap)
	if rate <= 0 then return cap end
	-- The time between two hits is random, so take evenly likely examples of it
	local gaps, shares = { }, { [0] = 1 }
	for step = 1, 40 do t_insert(gaps, -math.log(1 - (step - 0.5) / 40) / rate) end
	local total, time
	for _ = 1, 100 do
		local after = { }
		total, time = 0, 0
		for held, share in pairs(shares) do
			for _, gap in ipairs(gaps) do
				local growing = math.max(0, gap - policy.recentWindow)
				local full = math.min(growing, (cap - held) / 2)
				local bark = math.min(cap, held + 2 * math.floor(growing))
				total, time = total + share * (held * (gap - growing) + (held + full) * full + cap * (growing - full)), time + share * gap
				local left = math.max(0, bark - 1)
				after[left] = (after[left] or 0) + share / #gaps
			end
		end
		shares = after
	end
	return total / time
end

function Buildup.Detect(context)
	local env, main, emit = context.env, context.mainSkill, context.suggest
	local out, db, seconds = env.player.output, env.player.modDB, policy.FightSeconds(context)
	local active, lines = model.ActiveSkills(env), { }
	for _, line in ipairs(context.lines) do
		-- Passives may combine several modifiers into one multiline stat.
		for text in (StripEscapes(line.text) .. "\n"):gmatch("([^\n]+)\n") do
			t_insert(lines, { text = model.NormalizeLine(text), source = line.source .. "\n" .. text })
		end
	end
	local function number(var, amount, reason, requires, assumption, off, on)
		if not context.options[var] or amount < 0 then return end
		amount = math.floor(amount + 1e-8)
		if amount < 1 and off then context.decline(var, off, nil, reason) return end
		emit(var, reason, false, countLabel(context, var, amount), amount, requires,
			assumption or policy.Scenario("Buildup from your source over the fight."), nil, nil, { on = on or string.format("you keep about %d", amount) })
	end
	-- How often per second an enemy hit reaches you, and one that is an attack
	local taken = context.facts.Incoming()
	-- Average of something that grows by `gain` per second and starts over at every hit
	local function growing(gain, cap, rate) return rate > 0 and gain / rate * (1 - math.exp(-rate * cap / gain)) or cap end
	local ownDamage = model.OwnDamage(main)
	local killRate = ownDamage and policy.KillRate(context, "player") or 0
	local infusionInterval, galeGain, spiritRate, spiritLoss, spiritConsumer = nil, 0, 0, false, false
	local infusionReasons, galeReasons, spiritReasons = { }, { }, { }
	local galeLoss, fragileGain, fragileDecay, fragileCap, fragileHitGain, fragileHitLoss = false, 0, 0, nil, false, false
	local fragileReasons, warcryValour, valourReasons = { }, 0, { }
	local valourGain, valourAlways = 1, false
	for _, line in ipairs(lines) do
		local text = line.text
		local interval = tonumber(text:match("^gain spirit infusion every ([%d%.]+) seconds? while channelling a spell$"))
		if text == "gain spirit infusion every second while channelling a spell" then interval = 1 end
		if interval and interval > 0 then infusionInterval = math.min(infusionInterval or interval, interval); t_insert(infusionReasons, line.source) end
		local gain = tonumber(text:match("^gain (%d+) gale force when you use a skill$"))
		if gain then galeGain = math.max(galeGain, gain); t_insert(galeReasons, line.source) end
		if text == "lose all gale force when hit" then galeLoss = true; t_insert(galeReasons, line.source) end
		local spiritInterval = tonumber(text:match("^gain a spirit charge every ([%d%.]+) seconds?$"))
		if text == "gain a spirit charge every second" then spiritInterval = 1 end
		if spiritInterval and spiritInterval > 0 then spiritRate = spiritRate + 1 / spiritInterval; t_insert(spiritReasons, line.source) end
		local chance = tonumber(text:match("^([%d%.]+)%% chance to gain a spirit charge on kill$"))
		if text == "gain a spirit charge on kill" then chance = 100 end
		if chance and chance > 0 and killRate > 0 then
			spiritRate = spiritRate + math.min(100, chance) / 100 * killRate
			t_insert(spiritReasons, line.source)
		elseif chance and chance > 0 then
			context.decline("overrideSpiritCharges", context.mapping and "you don't get the kills yourself" or "it needs a kill, and a boss fight has none", nil, line.source)
		end
		if text == "you lose all spirit charges when taking a savage hit" then spiritLoss = true; t_insert(spiritReasons, line.source) end
		if text:match("^trigger level %d+ spirit burst when you use a skill while you have a spirit charge$") then
			spiritConsumer = true
			t_insert(spiritReasons, line.source)
		end
		local maximum = tonumber(text:match("^maximum (%d+) fragile regrowth$"))
		if maximum then fragileCap = math.min(fragileCap or maximum, maximum, 10); t_insert(fragileReasons, line.source) end
		local gainRate = tonumber(text:match("^gain (%d+) fragile regrowth each second$"))
		if gainRate then fragileGain = fragileGain + gainRate; t_insert(fragileReasons, line.source) end
		local decayRate = tonumber(text:match("^lose (%d+) fragile regrowth each second$"))
		if decayRate then fragileDecay = fragileDecay + decayRate; t_insert(fragileReasons, line.source) end
		if text == "lose all fragile regrowth when hit" then fragileHitLoss = true; t_insert(fragileReasons, line.source) end
		if text == "gain up to maximum fragile regrowth when hit" then fragileHitGain = true; t_insert(fragileReasons, line.source) end
		local valour = tonumber(text:match("^gain (%d+) valour when you warcry, if able$")) or 0
		if valour > 0 then warcryValour = warcryValour + valour; t_insert(valourReasons, line.source) end
		valourGain = valourGain + (tonumber(text:match("^(%d+)%% increased valour gained$")) or 0) / 100
		valourAlways = valourAlways or text == "having a placed banner does not prevent you gaining valour"
	end
	local activity = policy.Activity(context, out)
	if infusionInterval and activity > 0 and db:Flag(nil, "Condition:CanGainSpiritInfusion") and isDirect(main) and main.skillTypes[SkillType.Channel]
		and main.skillTypes[SkillType.Spell] then
		local maximum = out.SpiritInfusionsMax or 0
		if maximum > 0 then
			number("overrideSpiritInfusion", math.min(maximum, seconds * activity / infusionInterval),
				table.concat(infusionReasons, "\n")
					.. string.format("\nOne Infusion per %gs while channelling, %gs elapsed, maximum %g.", infusionInterval, seconds * activity, maximum))
		end
	end
	if galeGain > 0 and activity > 0 and db:Flag(nil, "Condition:CanGainGaleForce") and canActivate(main) then
		-- Every gain lasts 4 seconds, up to 10. A hit takes them all away.
		-- https://poedb.tw/us/Gathering_Winds
		local uses = main.skillFlags.permanentMinion and 0 or useRate(context, main, out)
		local gained, duration = uses * galeGain, policy.recentWindow
		local loss = galeLoss and taken.rate or 0
		local amount = gained > 0 and math.min(10, loss > 0 and gained / loss * (1 - math.exp(-loss * duration)) or math.floor(uses * duration) * galeGain) or 0
		number("multiplierGaleForce", math.floor(amount + 0.5), table.concat(galeReasons, "\n")
			.. string.format("\n%.2f Gale Force per second%s.", gained, loss > 0 and string.format(", and %.1f hits per second take it all away", loss) or ""),
			nil, nil, loss > 0 and gained > 0 and "hits take it away before you have any" or "you don't use skills often enough")
	end
	if spiritRate > 0 and (out.SpiritChargesMax or 0) > 0 then
		for _, skill in ipairs(active) do if skill.activeEffect.grantedEffect.id == "SpiritBurst" then spiritConsumer = true end end
		-- "A Hit that removes at least 15% of Maximum Life is a Savage Hit": https://poedb.tw/us/Recently
		local hit = spiritLoss and context.facts.SingleHit()
		local savage = hit and hit.lifeLost >= 0.15 * (out.Life or 0) and taken.damage or 0
		local amount = growing(spiritRate, out.SpiritChargesMax, savage)
		local reason = table.concat(spiritReasons, "\n") .. string.format("\n%.2f Spirit Charges/s, maximum %g.", spiritRate, out.SpiritChargesMax)
		if spiritConsumer and canActivate(main) then
			context.decline("overrideSpiritCharges", "Spirit Burst spends them as soon as you get one", nil, reason)
		else
			number("overrideSpiritCharges", math.floor(amount + 0.5), reason, nil, nil, "Savage Hits take them away before you have any")
		end
	end
	if fragileCap and fragileCap > 0 and not (fragileHitLoss and fragileHitGain) then
		local reason = table.concat(fragileReasons, "\n") .. string.format("\n%.1f hits on you per second.", taken.rate)
		if fragileGain > fragileDecay and not fragileHitGain then
			number("multiplierFragileRegrowth", math.floor(growing(fragileGain - fragileDecay, fragileCap, fragileHitLoss and taken.rate or 0) + 0.5), reason,
				nil, nil, "hits take it away before you have any")
		elseif fragileHitGain and fragileDecay > 0 and fragileGain == 0 then
			-- Every hit fills it up
			number("multiplierFragileRegrowth", taken.rate > 0 and math.floor(fragileCap - growing(fragileDecay, fragileCap, taken.rate) + 0.5) or 0, reason,
				nil, nil, "enemies don't hit you, and only a hit gives it")
		end
	end
	local banners = { }
	for _, skill in ipairs(active) do
		local id = skill.activeEffect.grantedEffect.id
		local stats = skillStats(skill)
		if id == "Barkskin" then
			local maximum = stats.max_barkskin_stacks or 0
			if maximum > 0 then
				local bark = averageBark(taken.attack, maximum)
				number("barkskinStacks", math.floor(bark + 0.5), string.format("%.2f attack hits on you per second give about %.1f Bark on average, maximum %g.",
					taken.attack, bark, maximum), nil, nil, "attacks hit you too often to gain Bark")
			end
		elseif id == "AspectOfSolaris" or id == "AspectOfLunaris" then
			local result = probeOutput(context, skill)
			local duration = result and result.Duration or 0
			if duration > 0 then
				if id == "AspectOfSolaris" then
					local interval = (stats.solaris_aspect_debuff_interval_ms or 0) / 1000
					if interval > 0 then
						number("aspectOfSolarisSunscaldStacks", math.min(5, math.min(duration, enemyTime(context) / 2) / interval),
							string.format("Aspect of Solaris: one Sunscald per %gs, duration %gs, cap 5.", interval, duration), nil, nil,
							"monsters die before it helps")
					end
				else
					for _, entry in ipairs({ { "aspectOfLunarisLunarProtection", "Physical" }, { "aspectOfLunarisLunarResistance", "Elemental" } }) do
						number(entry[1], math.min(8, context.settings.incomingDamageEventRate * duration),
							string.format("Aspect of Lunaris: %gs duration, cap 8; %g %s damage events/s.", duration,
								context.settings.incomingDamageEventRate, entry[2]), nil, nil, "you don't take damage often enough")
					end
				end
			end
		end
		if id == "DreadBanner" or id == "WarBanner" or id == "DefianceBanner" then t_insert(banners, skill) end
	end
	if #banners > 0 then
		local baseRate = 0
		if ownDamage and main.skillTypes[SkillType.Melee] then
			local hits = context.selfHit and env.enemy.modDB:GetCondition("RareOrUnique") and policy.HitRate(context, out) or 0
			baseRate = math.min(2, math.max(hits, killRate))
		end
		baseRate = baseRate * valourGain
		local extra, warcryIds = 0, { }
		if warcryValour > 0 then
			for _, skill in ipairs(active) do
				local id = skill.activeEffect.grantedEffect.id
				-- Autoexertion counts too: https://www.poewiki.net/wiki/Autoexertion
				if skill.skillTypes[SkillType.Warcry] and not warcryIds[id] and (isDirect(skill) or skill.skillData.triggeredByAutoexertion) then
					warcryIds[id] = true
					local result = probeOutput(context, skill)
					if result and (result.Cooldown or 0) > 0 and policy.Activity(context, result) > 0 then
						local usesPerSecond = policy.Activity(context, result) / result.Cooldown
						extra = extra + warcryValour * valourGain * usesPerSecond
						t_insert(valourReasons, string.format("%s: every %.1fs, %g Valour each.", skill.activeEffect.grantedEffect.name, 1 / usesPerSecond,
							warcryValour * valourGain))
					end
				end
			end
		end
		-- You only gain Valour while no Banner is placed, and leaving the area ends it. In
		-- maps you build it on one pack and plant it on the next. Count the average of the
		-- time with and without the Banner. https://poedb.tw/us/War_Banner
		local banner = banners[1]
		local bannerName = banner.activeEffect.grantedEffect.name
		local buildup, planted = seconds, math.max(1, (probeOutput(context, banner) or { }).Duration or 10)
		if context.mapping and context.pace.killTime then
			buildup, planted = math.min(buildup, context.pace.killTime), math.min(planted, context.pace.killTime)
		end
		local maximum = db:Sum("BASE", nil, "MaximumValour")
		-- Some builds also gain it while the Banner is placed, so they can plant the next one at once
		if valourAlways then buildup = 0 end
		local expected = math.min(maximum, (baseRate + extra) * (valourAlways and planted or buildup))
		if expected > 0 then
			local assumption = policy.Scenario("You plant your Banner and fight inside it.",
				"PoB assumes you plant it when you have Valour, and fight inside it.")
			assumption.valourGeneration = { rate = baseRate, maximum = maximum }
			local perValour = (skillStats(banner)["banner_buff_effect_+%_final_per_resource"] or 0) / 100
			local average = perValour > 0 and (planted / (planted + buildup) * (1 + perValour * expected) - 1) / perValour or 0
			emit("bannerPlanted", "Enabled source: " .. bannerName .. ".", false, "Banner planted", nil, nil, assumption)
			if average >= 1 then number("bannerValour", average, string.format("Banner: %.2f Valour/s from melee, %.2f/s from Warcries; "
				.. "%.1fs buildup, then %.1fs planted, maximum %g.", baseRate, extra, buildup, planted, maximum)
				.. (extra > 0 and ("\n" .. table.concat(valourReasons, "\n")) or ""), { "bannerPlanted" }, assumption, nil, extra > baseRate and "your Warcries give you Valour" or nil) end
		else
			context.decline("bannerPlanted", "it needs Valour, which only your own melee hits and kills give", nil, "Enabled source: " .. bannerName .. ".")
		end
	end
end

-- ============================================================================
-- Windows: skill windows from actual enabled sources
-- ============================================================================
-- A selectable combat window is distinct from observing the current buff
-- phase or stored resource. Aspect phases are mutually exclusive choices.
local aspects = {
	AspectOfTheAvian = { { "aspectOfTheAvianAviansMight", "Avian's Might" }, { "aspectOfTheAvianAviansFlight", "Avian's Flight" } },
	AspectOfTheCat = { { "aspectOfTheCatCatsStealth", "Cat's Stealth" }, { "aspectOfTheCatCatsAgility", "Cat's Agility" } },
}
for _, pair in pairs(aspects) do
	for index, phase in ipairs(pair) do Windows.exclusive[phase[1]] = pair[3 - index][1] end
end

function Windows.Detect(context)
	local env, main, emit = context.env, context.mainSkill, context.suggest
	local seconds, active = policy.FightSeconds(context), model.ActiveSkills(env)
	local function number(var, count, reason, only)
		count = math.floor(count + 1e-8)
		if count <= 0 then return end
		if only then
			context.decline(var, "your main skill doesn't do this", "Only while you also use " .. only .. ".", reason, { only = only, value = count })
		else
			emit(var, reason, false, countLabel(context, var, count), count, nil, policy.Scenario("You use this skill window during the fight.", "PoB assumes you use it regularly."))
		end
	end
	local plague, ownPoison = false, false
	for _, skill in ipairs(active) do
		local id = skill.activeEffect.grantedEffect.id
		if id == "PlagueBearer" and isDirect(skill) then plague = true end
	end
	for _, skill in ipairs(plague and active or { }) do
		if not skill.minion and not skill.skillFlags.totem and not skill.skillFlags.trap and not skill.skillFlags.mine and skill.skillFlags.hit then
			local output = probeOutput(context, skill)
			if output and (output.PoisonChance or 0) > 0 and (output.PoisonDPS or 0) > 0 then ownPoison = true end
		end
	end
	if plague and ownPoison then
		-- Using it again and again switches between the two states. https://poedb.tw/us/Plague_Bearer
		emit("plagueBearerState", "Your Poisons fill Plague Bearer. It only deals damage after you use it again.", true, "Infecting", "INF", nil,
			nil, nil, nil, { ask = "Do you turn on Plague Bearer when it is full?" })
	end
	local seen = { }
	for _, skill in ipairs(active) do
		local id = skill.activeEffect.grantedEffect.id
		local stats = skillStats(skill)
		if aspects[id] and not seen[id] then
			seen[id] = true
			local output = probeOutput(context, skill)
			local first, second = output and output.Duration or 0, output and output.DurationSecondary or 0
			if first > 0 and second > 0 then
				-- The two take turns, so PoB counts the one that lasts longer
				local longer = second > first and 2 or 1
				for index, phase in ipairs(aspects[id]) do
					local share = 100 * (index == 1 and first or second) / (first + second)
					local reason = string.format("%s: %s for %.1fs, then %s for %.1fs.", skill.activeEffect.grantedEffect.name, aspects[id][1][2], first,
						aspects[id][2][2], second)
					if index == longer then
						emit(phase[1], reason, false, phase[2], nil, nil, policy.Scenario("You keep the Aspect on."), nil, nil,
							{ on = string.format("you have it about %.0f%% of the time", share), share = share })
					else
						context.decline(phase[1], string.format("it takes turns with %s", aspects[id][3 - index][2]), string.format("You have it about %.0f%% of the time.", share),
							reason, { share = share })
					end
				end
			end
		elseif id == "FrostShield" and context.stance.moves then
			context.decline("frostShieldStages", context.stance.name .. " moves you out of its area", nil, "Skill: Frost Shield.")
		elseif id == "FrostShield" and isDirect(skill) then
			-- https://poedb.tw/us/Frost_Shield
			local maximum = env.player.modDB:Sum("BASE", nil, "Multiplier:FrostShieldMaxStages")
			local interval = (stats.frost_globe_stage_gain_interval_ms or 0) / 1000
			local drain = (stats.energy_shield_lost_per_minute or 0) / 60
			-- Use the same scaling inputs as CalcPerform's active-skill Buff.
			local list, cfg = skill.skillModList, skill.skillCfg
			local effect = (1 + (list:Sum("INC", cfg, "BuffEffect", "BuffEffectOnSelf", "BuffEffectOnPlayer") + list:Sum("INC", cfg, "FrostShieldEffect"))
				/ 100) * list:More(cfg, "BuffEffect", "BuffEffectOnSelf")
			drain = math.max(0, math.ceil(drain * effect))
			local budget = env.player.output.EnergyShield or 0
			if maximum > 0 and interval > 0 and drain > 0 and budget > 0 then
				local window = math.min(seconds, 1, budget / drain)
				-- One stage per completed interval of the drain window, never the cap by default.
				local count = math.min(maximum, math.floor(window / interval + 1e-8))
				local probed = probeOutput(context, skill)
				local duration, cooldown = probed and probed.Duration or 0, probed and probed.Cooldown or 0
				local share = duration > 0 and 100 * duration / math.max(duration, cooldown) or 0
				local reason = string.format("Frost Shield drains %g Energy Shield per second for %.1fs and gains a stage every %gs, up to %g.",
					drain, window, interval, maximum)
				if count < 1 then context.decline("frostShieldStages", "you don't have enough Energy Shield for one stage", nil, reason)
				elseif half(share) then
					emit("frostShieldStages", reason, false, countLabel(context, "frostShieldStages", count), count, nil,
						policy.Scenario("You place a new Frost Shield when the last one ends."), nil, nil,
						{ on = string.format("it gains %d stages before the drain stops", count), share = share, data = { duration = duration, limit = maximum } })
				else
					context.decline("frostShieldStages", string.format("it is only up about %.0f%% of the time", share), nil, reason, { share = share, value = count })
				end
			end
		elseif id == "Snipe" and isDirect(skill) then
			local result = probeEnv(context, skill)
			local output = result and result.player.output
			local maximum = result and result.player.modDB:Sum("BASE", nil, "Multiplier:SnipeStagesMax") or 0
			local interval = output and (output.Speed or 0) > 0 and 1 / output.Speed or 0
			if maximum > 0 and interval > 0 then
				local channelTime = seconds * policy.Activity(context, output)
				local stages = channelTime / interval + 0.5
				-- PoB already counts the time that the stages take
				local using = stages >= maximum and (skill == main or main.skillData.triggeredBySnipe)
				number("configSnipeStages", math.min(maximum, stages), string.format("Snipe: a stage every %.2fs, maximum %g. You release at the maximum.",
					interval, maximum), not using and "Snipe" or nil)
			end
		elseif id == "VoltaxicBurst" and isDirect(skill) then
			local output = probeOutput(context, skill)
			local rate = output and math.min(output.CastRate or 0, output.Speed or 0) * policy.Activity(context, output) or 0
			local duration = output and output.Duration or 0
			if rate > 0 and duration > 0 then
				local expected = rate * math.min(seconds, duration)
				number("voltaxicBurstSpellsQueued", math.max(1, expected), string.format("Voltaxic Burst: %g casts/s, delay %gs.", rate, duration),
					skill ~= main and skill.activeEffect.grantedEffect.name or nil)
			end
		elseif (id == "Bladestorm" or id == "BladestormAltX") and isDirect(skill) then
			-- Every use leaves a storm where you attack. Blood storms stay there, and Sand storms
			-- move on. https://poedb.tw/us/Bladestorm
			local stance = context.build.configTab.input.bloodSandStance or "BLOOD"
			local name, output = skill.activeEffect.grantedEffect.name, probeOutput(context, skill)
			local storms = output and useRate(context, skill, output) * (output.Duration or 0) or 0
			for _, storm in ipairs({ { "bladestormInBloodstorm", "BLOOD", "Blood" }, { "bladestormInSandstorm", "SAND", "Sand" } }) do
				local share = id == "Bladestorm" and (stance == storm[2] and 100 or 0) or 100 * (storm[2] == "BLOOD" and 1 - 0.5 ^ math.max(1, storms) or 0.5)
				if skill ~= main then
					context.decline(storm[1], "your main skill doesn't do this", "Only while you also use " .. name .. ".", nil, { only = name })
				elseif share == 0 then
					context.decline(storm[1], "your stance makes the other storm")
				elseif id == "BladestormAltX" and storm[2] == "SAND" then
					context.decline(storm[1], "the storm type is random", "Half of them are Sand storms.", nil, { share = share })
				else
					emit(storm[1], name .. ": you attack inside your own storm.", false, storm[3] .. "storm", nil, nil, policy.Scenario("You keep attacking in the same place."),
						nil, nil, { on = "you stand in the storm that your attack makes", share = share })
				end
			end
		end
	end
end

-- ============================================================================
-- Stuns: guaranteed or sampled outgoing Stuns
-- ============================================================================
-- A sampled hit can estimate Stun chance; a native guarantee is a separate proof.
function Stuns.CanSample(skill)
	return isDirect(skill) and not skill.minion and skill.skillFlags.hit
		and skill.skillFlags.melee and skill.skillFlags.attack and not skill.skillFlags.projectile
end

local function stunAvoidance(facts)
	local db = facts.env.enemy.modDB
	return db:Flag(nil, "StunImmune") and 100 or math.max(0, math.min(100, db:Sum("BASE", nil, "AvoidStun")))
end
local function cannotStun(facts, skill, stats)
	if (stats.cannot_stun or 0) > 0 or skill.skillModList:Flag(skill.skillCfg, "CannotStun", "HitsCannotStun") then return true end
	for _, line in ipairs(facts.Lines()) do
		if line.text == "your hits cannot stun enemies" then return true end
	end
	return false
end
local function guaranteedStun(facts, mainOnly)
	local avoid = stunAvoidance(facts)
	if mainOnly and avoid > 0 then return end
	for _, skill in ipairs(mainOnly and { facts.context.mainSkill } or facts.Active()) do
		if isDirect(skill) and not skill.minion and skill.skillFlags.hit then
			local stats = facts.Stats(skill)
			local conditional = (stats.always_stun_enemies_that_are_on_full_life or 0) > 0
			local guaranteed = (stats.always_stun or 0) > 0
			local possible = (guaranteed or conditional and facts.env.enemy.modDB:GetCondition("FullLife")) and not cannotStun(facts, skill, stats)
			local probe = possible and facts.Probe(skill)
			local out = probe and probe.player.output
			local duration, valid = math.huge, false
			if out and model.HasGeneratingHit(out) then
				valid = true
				for _, pass in ipairs(model.HitOutputs(out)) do
					if pass.AverageHit ~= nil then
						duration = math.min(duration, pass.EnemyStunDuration or 0)
						if pass.AverageHit <= 0 or (pass.HitChance or 100) <= 0 then valid = false end
					end
				end
			end
			local rate = out and policy.HitRate(facts.context, out) or 0
			if possible and rate > 0 and valid and duration >= 0.3 and duration < math.huge then
				return { rate = rate * (1 - avoid / 100), conditional = not guaranteed,
					duration = duration, reason = skill.activeEffect.grantedEffect.name .. " always stuns"
						.. (guaranteed and "." or " enemies on Full Life.") }
			end
		end
	end
end

local function meleeHitChance(pass, threshold, critical)
	local suffix = critical and "CritAverage" or "HitAverage"
	local damage = 1.25 * (pass["Physical" .. suffix] or 0)
	for _, kind in ipairs({ "Fire", "Cold", "Lightning", "Chaos" }) do damage = damage + (pass[kind .. suffix] or 0) end
	local chance = math.min(100, data.misc.StunBaseMult * damage / threshold)
	return chance > data.misc.MinStunChanceNeeded and chance or 0
end

local function sampledStun(facts)
	local base = facts.context.settings.stunSampleThreshold
	if base <= 0 then return end
	local skill, output = facts.context.mainSkill, facts.env.player.output
	if not Stuns.CanSample(skill) or policy.HitRate(facts.context, output) <= 0
		or cannotStun(facts, skill, facts.Stats(skill)) then return end
	local chance, duration = 100, math.huge
	for _, pass in ipairs(model.HitOutputs(output)) do
		if pass.AverageHit ~= nil then
			local threshold = base * (pass.EnemyStunThresholdMod or 0)
			if threshold <= 0 or not pass.EnemyStunDuration or pass.AverageHit <= 0 then return end
			local crit = math.max(0, math.min(1, (pass.CritChance or output.CritChance or 0) / 100))
			local normalChance = meleeHitChance(pass, threshold, false)
			local critChance = meleeHitChance(pass, threshold, true)
			-- Use the weaker hand when the distribution of landed hits is unknown.
			chance = math.min(chance, normalChance * (1 - crit) + critChance * crit)
			duration = math.min(duration, pass.EnemyStunDuration)
		end
	end
	chance = chance * (1 - stunAvoidance(facts) / 100)
	if chance <= 0 or duration < 0.3 or duration == math.huge then return end
	return { rate = policy.HitRate(facts.context, output) * chance / 100, duration = duration, sampleChance = chance, reason = string.format(
		"Base Stun threshold %g gives %.1f%% Stun chance per hit.", base, chance) }
end

for _, var in ipairs({ "conditionStunnedEnemyRecently", "conditionHitsAlwaysStun", "conditionEnemyStunned" }) do
	local always = var == "conditionHitsAlwaysStun"
	define(Stuns, var, "state", "automatic", function(facts)
		if stunAvoidance(facts) >= 100 then
			if facts.context.originalBuild.configTab.input[var] == true then
				return { off = "this enemy can't be Stunned" }
			end
			return
		end
		local applied = guaranteedStun(facts, always)
		if not applied and not always then applied = sampledStun(facts) end
		if not applied then return end
		local window = math.min(facts.seconds, 4)
		local rate = applied.conditional and math.min(applied.rate, 1 / window) or applied.rate
		-- Only enemies on full Life: each new monster is one
		local assumption = policy.Rate(facts.context.settings, rate, window, applied.conditional and rate > 0 and policy.KillShare(facts.context.pace, window) or nil)
		if applied.conditional and not facts.context.mapping then
			return { off = "it only works on enemies on full Life", reason = applied.reason }
		end
		if var == "conditionEnemyStunned" then assumption = policy.Refresh(facts.context.settings, rate, applied.duration, facts.seconds) end
		assumption.stunChance = applied.sampleChance
		return { value = true, review = not assumption.automatic, assumption = assumption, reason = applied.reason
			.. (var == "conditionEnemyStunned" and (" The Stun lasts " .. applied.duration .. "s.") or "") }
	end)
end

-- ============================================================================
-- Resources: confirmed resource snapshots
-- ============================================================================
-- What one average enemy hit leaves you with, and how quickly you get it back.
local function surviving(hit) return hit and hit.after.Life >= 1 end
define(Resources, "conditionFullMana", "boolean", "assisted", function(facts)
	local out = facts.env.player.output
	if policy.Activity(facts.context, out) > 0 and not facts.env.player.modDB:Flag(nil, "EnergyShieldProtectsMana") and canActivate(facts.context.mainSkill)
		and (out.ManaCost or 0) > 0 and out.ManaCost <= (out.ManaUnreserved or 0) then
		return { off = "your main skill spends Mana", reason = string.format("It costs %g of %g unreserved Mana.", out.ManaCost, out.ManaUnreserved) }
	end
end)
define(Resources, "conditionFullEnergyShield", "boolean", "assisted", function(facts)
	local hit = facts.SingleHit()
	if surviving(hit) and (hit.before.EnergyShield or 0) > 0 and hit.esLost > 0 then
		local shield = facts.Shield()
		local share, counts = 100 * shield.full, policy.Enough(facts.context.settings, shield.full)
		local reason = string.format("A hit removes %.0f Energy Shield and leaves %.0f.", hit.esLost, hit.after.EnergyShield)
		if share < 0.5 then return { off = "enemies keep hitting you", reason = reason } end
		return { known = counts, value = counts or nil, reason = reason, off = not counts and string.format("it is full only about %.0f%% of the time", share) or nil,
			assumption = counts and policy.Scenario("You recover it between two hits.") or nil, about = { on = counts and "you recover it before the next hit" or nil, share = share } }
	end
end)
define(Resources, "conditionHaveEnergyShield", "boolean", "assisted", function(facts)
	local hit, out = facts.SingleHit(), facts.env.player.output
	local shield = out.EnergyShield or 0
	if shield <= 0 or hit and not surviving(hit) then return end
	local balance = facts.Shield()
	local loss, gain = balance.loss, balance.gain
	local reason = string.format("Hits take about %.0f Energy Shield per second, and you recover %.0f. You have %.0f.", loss, gain, shield)
	if hit and hit.after.EnergyShield <= 0 then return { off = "one hit empties your Energy Shield", reason = reason } end
	if loss <= gain then
		return { known = true, reason = reason, assumption = policy.Scenario("You keep recovering during the fight."),
			about = { on = loss > 0 and "you recover more Energy Shield than hits take" or "hits don't reach your Energy Shield" } }
	end
	return { off = string.format("hits empty your Energy Shield in about %.0fs", math.max(1, shield / (loss - gain))), reason = reason }
end)
define(Resources, "minionsConditionFullEnergyShield", "boolean", "assisted", function(facts)
	local actor, context = facts.env.minion, facts.context
	if not context.mainSkill.minion or not actor or actor.hostile or actor.modDB:Flag(nil, "Condition:CannotBeDamaged") then return end
	if (actor.output.EnergyShield or 0) <= 0 then return end
	local hit = facts.SingleHit(facts.env, actor)
	if surviving(hit) and hit.esLost > 0 then
		return { off = "enemies keep hitting them", reason = string.format("A hit removes %.0f Energy Shield from your %s and leaves %.0f.", hit.esLost,
			actor.minionData.name, hit.after.EnergyShield) }
	end
end)
define(Resources, "manabondMissingUnreservedManaPercentage", "amount", "assisted", function(facts)
	local main, cloak = facts.Find("Manabond"), facts.Find("ArcaneCloak")
	if not main or not cloak or not isDirect(main) or not isDirect(cloak) or facts.env.player.modDB:Flag(nil, "EnergyShieldProtectsMana") then return end
	local probe = facts.Probe(main)
	local out = probe and probe.player.output
	local pool = out and out.ManaUnreserved or 0
	local fraction = cloak.skillModList:Sum("BASE", cloak.skillCfg, "Multiplier:ArcaneCloakConsumedMana")
	if pool <= 0 or fraction <= 0 or fraction > 1 then return end
	local cloakCost, castCost = math.floor(pool * fraction), out.ManaCost or 0
	if castCost > pool - cloakCost then return end
	local used = facts.context.found.arcaneCloakUsedRecentlyCheck
	if used and used.review then return { off = used.about.off, about = { share = used.about.share } } end
	return {
		known = used ~= nil, about = not used and { off = "PoB has no source for how often you use Arcane Cloak" } or nil,
		amount = 100 * (cloakCost + castCost) / pool, cap = 100, requires = { "arcaneCloakUsedRecentlyCheck" },
		reason = string.format("Unreserved Mana %g; Arcane Cloak spends %.1f%% (%g), then Manabond costs %g.", pool, fraction * 100, cloakCost,
			castCost)
	}
end)
define(Resources, "physicalAegisDepleted", "boolean", "assisted", function(facts)
	local aegis = facts.Find("PhysicalAegis")
	local hit = aegis and facts.SingleHit()
	local rate = facts.Incoming().damage
	if not surviving(hit) or (hit.before.PhysicalAegis or 0) <= 0 or rate <= 0 then return end
	-- It comes back a fixed time after it was depleted. https://poedb.tw/us/Physical_Aegis
	local lost = hit.before.PhysicalAegis - (hit.after.Aegis.Physical or hit.before.PhysicalAegis)
	if lost <= 0 then return { off = "hits don't take Physical Damage from your Aegis" } end
	local delay = (facts.Stats(aegis).aegis_recharge_delay_ms or 0) / 1000
	local lasts = hit.before.PhysicalAegis / lost / rate
	local share = 100 * delay / (delay + lasts)
	local reason = string.format("Hits empty your %.0f Aegis in about %.1fs, and it comes back after %gs.", hit.before.PhysicalAegis, lasts, delay)
	if not half(share) then return { off = string.format("it is only depleted about %.0f%% of the time", share), reason = reason, about = { share = share } } end
	return { known = true, reason = reason, assumption = policy.Scenario("Enemies keep hitting you."),
		about = { on = string.format("hits keep it empty about %.0f%% of the time", share), share = share } }
end)
for _, entry in ipairs({ { "MoltenShellDamageMitigated", "MoltenShell", false }, { "VaalMoltenShellDamageMitigated", "VaalMoltenShell", true } }) do
	local var, id, vaal = unpack(entry)
	define(Resources, var, "amount", "assisted", function(facts)
		local skill = facts.Find(id)
		if not skill then return end
		if vaal and skill ~= facts.context.mainSkill then
			return { off = "your main skill doesn't do this", offMore = "Only while you also use Vaal Molten Shell.", about = { only = "Vaal Molten Shell" } }
		end
		local probe = facts.WindowProbe(skill, "guard")
		local hit = probe and facts.SingleHit(probe)
		if surviving(hit) and (hit.before.sharedGuardAbsorb or 0) > 0 then
			local absorbed = math.max(0, hit.before.sharedGuardAbsorb - (hit.after.Guard.shared or 0))
			if absorbed > 0 then
				-- What the hits during its duration take from it, up to all of it
				local hits = math.max(1, facts.Incoming().damage * (probe.player.output.Duration or 0))
				return { known = true, amount = math.min(hit.before.sharedGuardAbsorb, absorbed * hits), cap = hit.before.sharedGuardAbsorb,
					reason = string.format("%s: a hit uses %.0f of the %.0f damage that it can take, and about %.1f hits reach it.",
						skill.activeEffect.grantedEffect.name, absorbed, hit.before.sharedGuardAbsorb, hits) }
			end
		end
	end)
end
define(Resources, "conditionWardBrokenPast2Seconds", "boolean", "assisted", function(facts)
	local hit = facts.SingleHit()
	local rate = facts.Incoming().damage
	if not surviving(hit) or (hit.before.Ward or 0) <= 0 or hit.after.WardActiveChance >= 1 or rate <= 0 then return end
	-- It breaks at the first hit after it came back
	local delay = facts.env.player.output.WardRechargeDelay or 0
	local cycle = delay + 1 / rate / (1 - hit.after.WardActiveChance)
	local share = 100 * math.min(1, 2 / cycle)
	local reason = string.format("Your Ward comes back after %.1fs and breaks about every %.1fs.", delay, cycle)
	if not half(share) then return { off = string.format("it only breaks every %.0fs", cycle), reason = reason, about = { share = share } } end
	return { known = true, reason = reason, assumption = policy.Scenario("Enemies keep hitting you."), about = { on = "hits keep breaking your Ward", share = share } }
end)
local function recharge(facts, recent)
	local hit, out = facts.SingleHit(), facts.env.player.output
	if not surviving(hit) or hit.esLost <= 0 or not out.EnergyShieldRechargeAppliesToEnergyShield or (out.EnergyShieldRecharge or 0) <= 0 then return end
	if (out.TotalBuildDegen or 0) > 0 or (out.EnergyShieldDegen or 0) > 0 then return end
	local delay = out.EnergyShieldRechargeDelay or math.huge
	local regen = math.max(0, out.EnergyShieldRegenRecovery or 0)
	if delay <= 0 or delay == math.huge or regen * delay >= hit.esLost then return end
	-- It starts when no hit comes for that long, and every hit makes it wait again
	local hits = facts.Incoming().damage
	local assumption = policy.Rate(facts.context.settings, hits * math.exp(-hits * delay), recent)
	local reason = string.format("Recharge starts %.1fs after the last hit, and %.1f hits per second reach you.", delay, hits)
	if assumption.automatic then return { known = true, reason = reason, assumption = assumption } end
	return { off = "enemies hit you too often for it to start", reason = reason, about = { share = 100 * policy.Share(assumption.expected / recent, recent) } }
end
for _, entry in ipairs({ { "conditionEnergyShieldRechargeRecently", 4 }, { "conditionEnergyShieldRechargePastTwoSec", 2 } }) do
	local var, recent = unpack(entry)
	define(Resources, var, "boolean", "assisted", function(facts) return recharge(facts, recent) end)
end
define(Resources, "conditionStoppedTakingDamageOverTimeRecently", "boolean", "assisted", function(facts)
	if facts.seconds > 4 or (facts.env.player.output.TotalBuildDegen or 0) <= 0 then return end
	local burning = false
	for _, skill in ipairs(facts.Active()) do if skill.activeEffect.grantedEffect.id:match("^RighteousFire") then burning = true end end
	if not burning or facts.context.mainSkill.activeEffect.grantedEffect.id:match("^RighteousFire") then return end
	local removal
	for item in pairs(facts.env.flasks or { }) do
		for _, line in ipairs(item.explicitModLines or { }) do
			if not line.disabled and item:CheckModLineVariant(line) and StripEscapes(line.line):lower():find("removes burning on use", 1, true) then
				removal = item.name
			end
		end
	end
	if not removal then return end
	local after = facts.WindowProbe(facts.context.mainSkill, "withoutRF")
	if after and (after.player.output.TotalBuildDegen or 0) <= 0 then
		return { off = "it only holds just after you use your flask", reason = "Your " .. removal .. " removes Righteous Fire burning." }
	end
end)

-- ============================================================================
-- History: source adapters for the shared event and elapsed-window models
-- ============================================================================
-- Application time, target coverage and player actions remain explicit
-- combat assumptions.
local function hexImmune(facts) return facts.env.enemy.modDB:Flag(nil, "HexImmune", "CurseImmune") end
local function selfOnlyCurse(facts, skill) return model.SelfOnlyCurse(facts.context.build, skill) end
-- Expected suppressed spell hits/s from the existing defensive scenario. The
-- Average category carries its configured spell share, so test that share
-- rather than the category name.
local function suppressedSpellRate(facts)
	if facts.Incoming().rate <= 0 then return 0 end
	return policy.Incoming(facts.context.settings, facts.context.combatEnv.player.output, facts.Incoming().category).suppressionRate
end
-- One unambiguous enabled skill matching the predicate, with its positive
-- native duration; conflicting durations or ids give nothing.
local function durationWindow(facts, predicate, field)
	local chosen
	for _, skill in ipairs(facts.Active()) do
		if predicate(skill) then
			local probe = facts.Probe(skill)
			local duration = probe and probe.player.output[field or "Duration"] or 0
			if duration <= 0 then return end
			if duration > 0 then
				if chosen and (chosen.id ~= skill.activeEffect.grantedEffect.id or math.abs(chosen.duration - duration) > 1e-6) then return end
				chosen = { skill = skill, id = skill.activeEffect.grantedEffect.id, duration = duration, probe = probe }
			end
		end
	end
	return chosen
end

define(History, "conditionChangedStanceLastSecond", "boolean", "assisted", function(facts)
	for _, skill in ipairs(facts.Active()) do
		local id = skill.activeEffect.grantedEffect.id
		if (id == "BloodAndSand" or id == "FleshAndStone") and not skill.skillData.triggered then
			local probe = facts.Probe(skill)
			if probe and (probe.player.output.Cooldown or 0) > 0 then
				return { off = "it only holds for a second after you change stance",
					reason = string.format("%s: you can change it every %.1fs.", skill.activeEffect.grantedEffect.name, probe.player.output.Cooldown) }
			end
		end
	end
end)
define(History, "conditionLinkedRecently", "boolean", "assisted", function(facts)
	for _, skill in ipairs(facts.Active()) do
		if personal(skill) and skill.skillTypes[SkillType.Link] then
			local probe = facts.Probe(skill)
			if probe and (probe.player.output.Duration or 0) > 0 then
				return { reason = string.format("%s lasts %.0fs.", skill.activeEffect.grantedEffect.name, probe.player.output.Duration), about = {
					ask = "Do you keep renewing your Link?", share = 100 * math.min(1, policy.recentWindow / probe.player.output.Duration) } }
			end
		end
	end
end)
define(History, "conditionCritWithHeraldSkillRecently", "event", "assisted", function(facts)
	if not facts.PersonalKills() then return end
	for _, skill in ipairs(facts.Active()) do
		local id = skill.activeEffect.grantedEffect.id
		if (id == "HeraldOfIce" or id == "HeraldOfThunder") and not skill.minion and not skill.skillFlags.totem then
			local probe = facts.Probe(skill)
			local out = probe and probe.player.output
			local setup = facts.Ailment(id == "HeraldOfIce" and "Freeze" or "Shock")
			local rate = setup
				and (id == "HeraldOfIce" and math.min(policy.KillRate(facts.context, "player"), setup.rate) or out and policy.HitRate(facts.context, out)) or 0
			if out and (out.AverageDamage or 0) > 0 and (out.CritChance or 0) > 0 and rate > 0 then
				return {
					known = true, rate = rate * out.CritChance / 100, reason = skill.activeEffect.grantedEffect.name .. " hits with " .. out.CritChance
						.. "% critical chance."
				}
			end
		end
	end
end)
-- A Taunt lasts 3 seconds. Some bosses can't be Taunted, or only once every 8 seconds.
-- https://poedb.tw/us/Taunt
for _, entry in ipairs({ { "conditionEnemyTaunted", 3 }, { "conditionTauntedEnemyRecently", policy.recentWindow } }) do
	local var, duration = unpack(entry)
	define(History, var, "boolean", "assisted", function(facts)
		if var == "conditionEnemyTaunted" and facts.env.enemy.modDB:GetCondition("Taunted") then return end
		local source = facts.Taunt()
		local use = source and source.warcry and policy.Warcry(source.warcry, 1, duration)
		if source and not facts.context.mapping then
			return { off = "some bosses can't be Taunted, or only every 8s", reason = source.reason }
		elseif use then
			return { reason = source.reason, known = use.automatic, assumption = use, about = warcryAbout(use) }
		elseif source then
			local assumption = policy.Refresh(facts.context.settings, source.rate, duration, facts.seconds)
			return { reason = source.reason, known = assumption.automatic, assumption = assumption }
		end
	end)
end
define(History, "conditionKilledTauntedEnemyRecently", "event", "automatic", function(facts)
	local taunt = facts.PersonalKills() and facts.Taunt()
	if taunt then
		return {
			rate = math.min(policy.KillRate(facts.context, "player"), taunt.rate), review = taunt.review,
			reason = taunt.reason .. "\nYou Taunt the pack before you kill it."
		}
	end
end)
for _, entry in ipairs({ { "conditionStunnedRecently", false }, { "conditionStunnedWhileCastingRecently", true } }) do
	local var, casting = unpack(entry)
	define(History, var, "event", "assisted", function(facts)
		local out, main = facts.env.player.output, facts.context.mainSkill
		local chance = out.SelfStunChance or 0
		if chance <= 0 or (out.StunDuration or 0) <= 0 then return end
		if casting
			and (not personal(main) or not main.skillTypes[SkillType.Spell] or main.skillTypes[SkillType.Instant]
			or main.skillModList:Flag(main.skillCfg, "StunImmune")) then
			return
		end
		local hit = facts.Incoming()
		if hit.damage > 0 then
			return {
				known = true, rate = hit.damage * chance / 100,
				reason = hit.reason
					.. string.format("\nChance to be stunned %.2f%%, Stun duration %gs.", chance, out.StunDuration)
			}
		end
	end)
end

-- Reload and expenditure are serial phases: spending cancels Call of Steel's
-- continuing reload. Never add its full reload rate to simultaneous attacks.
local function steel(facts, target)
	local main = facts.context.mainSkill
	if not personal(main) or not main.skillTypes[SkillType.Attack] then return end
	local perUse = facts.Stats(main).steel_ammo_consumed_per_use or 0
	if perUse <= 0 then return end
	local reload
	for _, skill in ipairs(facts.Active()) do if skill.activeEffect.grantedEffect.id == "CallOfSteel" and personal(skill) then reload = skill break end end
	local stats, probe, useTime
	if reload then
		stats, probe = facts.Stats(reload), facts.Probe(reload)
		useTime = probe and probe.player.output.Time or 0
		if probe and useTime <= 0 then useTime = activationTime(reload.activeEffect.grantedEffect.castTime, probe.player.output.ActionSpeedMod) end
	else
		local granted = false
		for _, line in ipairs(facts.Lines()) do if line.text == "grants call of steel" then granted = true end end
		if not granted then return end
		stats, useTime = callOfSteel(facts.env.player.output.ActionSpeedMod)
	end
	local amount, interval = stats.call_of_steel_reload_amount or 0, (stats.call_of_steel_reload_time or 0) / 1000
	local rate = useRate(facts.context, main, facts.env.player.output)
	if amount <= 0 or interval <= 0 or rate <= 0 or useTime <= 0 then return end
	local loadTime = math.ceil(target / amount) * interval
	local spendTime = math.ceil(target / perUse) / rate
	if useTime + loadTime + spendTime > math.min(facts.seconds, 4) then return end
	return {
		known = true, reason = string.format("Call of Steel: %g shards per %gs; %s uses %g shards at %.3f uses/s. Call %gs + reload %gs (%g shards) + spend %gs "
			.. "fits %.1fs.", amount, interval, main.activeEffect.grantedEffect.name, perUse, rate, useTime, loadTime, target, spendTime,
			math.min(facts.seconds, 4)),
		assumption = policy.Scenario("Reload with Call of Steel, then spend the shards within 4 seconds.")
	}
end
for _, target in ipairs({ 8, 12 }) do
	define(History, "conditionConsumed" .. target .. "SteelShardsRecently", "boolean", "assisted", function(facts) return steel(facts, target) end)
end

-- window: the setting's own look-back (8s for the Past8Sec condition, the
-- recent window for the loss counter); generation must fit that window.
local function enduranceLoss(facts, window)
	window = math.min(facts.seconds, window or policy.recentWindow)
	local out, main, generation, reasons = facts.env.player.output, facts.context.mainSkill, 0, { }
	if facts.env.player.modDB:Flag(nil, "EnduranceChargesConvertToBrutalCharges") then return end
	-- An otherwise empty Discharge cannot bootstrap charges from its own hits
	-- or kills. This adapter does not assume a separate setup generator.
	if main.activeEffect.grantedEffect.id:match("^Discharge") then return end
	local minimum, cap = out.EnduranceChargesMin or 0, out.EnduranceChargesMax or 0
	if cap <= minimum then return end
	for _, line in ipairs(facts.Lines()) do
		local chance, trigger = line.text:match("^(%d+)%% chance to gain an endurance charge (.+)$")
		if not trigger then trigger = line.text:match("^gain an endurance charge (.+)$"); chance = trigger and 100 end
		local rate = trigger == "on hit" and facts.MainHit() and policy.HitRate(facts.context, out)
			or trigger == "on critical strike" and facts.MainHit() and policy.HitRate(facts.context, out) * (out.CritChance or 0) / 100
			or trigger == "on kill" and facts.PersonalKills() and policy.KillRate(facts.context, "player") or 0
		if chance and rate > 0 then generation = generation + rate * math.min(100, tonumber(chance)) / 100; t_insert(reasons, line.source) end
	end
	if generation <= 0 then return end
	local lossRate, atMaximum = 0, false
	for _, line in ipairs(facts.Lines()) do
		if line.text == "lose an endurance charge each second" then lossRate = math.max(lossRate, 1); t_insert(reasons, line.source) end
		if line.text == "you lose all endurance charges when hit" then lossRate = math.max(lossRate, facts.Incoming().rate); t_insert(reasons, line.source) end
		if line.text == "you lose all endurance charges on reaching maximum endurance charges" then atMaximum = true; t_insert(reasons, line.source) end
	end
	for _, skill in ipairs(facts.Active()) do
		if personal(skill) and skill.activeEffect.grantedEffect.id == "ImmortalCall" then
			local probe = facts.Probe(skill)
			if probe and (probe.player.output.Cooldown or 0) > 0 then
				lossRate = math.max(lossRate, 1 / probe.player.output.Cooldown)
				t_insert(reasons, "Immortal Call spends Endurance Charges.")
			end
		end
	end
	if atMaximum and generation * facts.seconds < cap - minimum then return end
	if not atMaximum and lossRate <= 0 then return end
	-- One actually generated and consumed charge is a conservative lower bound.
	-- Do not pretend a steady-state loss rate while a burst consumer is ramping.
	if generation * window < 1 then return end
	return {
		known = true, reason = table.concat(reasons, "\n")
			.. string.format("\nGeneration %.3f/s over a %gs window, minimum/maximum %g/%g.", generation, window, minimum, cap),
		rate = 1 / window
	}
end
define(History, "conditionLostEnduranceChargeInPast8Sec", "boolean", "assisted", function(facts) return enduranceLoss(facts, 8) end)
define(History, "multiplierEnduranceChargesLostRecently", "count", "assisted", function(facts) return enduranceLoss(facts, policy.recentWindow) end)

for _, ailment in ipairs({
	{ "conditionIgnited", "Ignite" }, { "conditionChilled", "Chill" }, { "conditionFrozen", "Freeze" },
	{ "conditionShocked", "Shock" }, { "conditionScorched", "Scorch" }, { "conditionBrittle", "Brittle" }, { "conditionSapped", "Sap" },
}) do
	local var, name = unpack(ailment)
	define(History, var, "boolean", "assisted", function(facts)
		local source
		for _, line in ipairs(facts.Lines()) do
			if line.text == "elemental ailments you inflict are reflected to you" or name == "Ignite"
				and line.text == "ignites you cause are reflected back to you" then
				source = line.source
				break
			end
		end
		if not source then return end
		local application, db, out = facts.Ailment(name), facts.env.player.modDB, facts.env.player.output
		if not application or db:Flag(nil, name .. "Immune", "ElementalAilmentImmune")
			or math.max(out[name .. "AvoidChance"] or 0, db:Sum("BASE", nil, "Avoid" .. name, "AvoidAilments", "AvoidElementalAilments")) >= 100 then
			return
		end
		local assumption = policy.Refresh(facts.context.settings, application.rate, (application.output or out)[name .. "Duration"] or 0, facts.seconds)
		return { reason = source .. "\n" .. application.reason, known = assumption.automatic, assumption = assumption }
	end)
end

define(History, "conditionEnemyDebilitated", "boolean", "assisted", function(facts)
	local context, sources, rate, duration = facts.context, { }, 0, 0
	-- In maps every monster of the pack needs its own, so each only gets a part of them
	local targets = context.mapping and context.pace.packSize or 1
	local function add(times, seconds, source)
		if times > 0 and seconds > 0 then rate, duration = rate + times, math.max(duration, seconds); t_insert(sources, source) end
	end
	local only, warcry
	for _, skill in ipairs(facts.Active()) do
		if personal(skill) then
			local name = skill.activeEffect.grantedEffect.name
			if skill.activeEffect.grantedEffect.id == "Punishment" and not selfOnlyCurse(facts, skill) and not hexImmune(facts) then
				-- Every hit on you renews it. https://poedb.tw/us/Punishment
				add(facts.Incoming().rate / targets, (facts.Stats(skill).debilitate_self_for_x_milliseconds_on_hit or 0) / 1000,
					"Punishment Debilitates an enemy when it hits you.")
			end
			for _, line in ipairs(facts.Lines()) do
				if skill.skillTypes[SkillType.Retaliation] and line.text:match("^retaliation skills debilitate enemies for %d+ seconds on hit$") then
					only = { name = name, reason = line.source }
				end
				local seconds = skill.skillTypes[SkillType.Warcry] and tonumber(line.text:match("^warcries debilitate enemies for (%d+) seconds?$"))
				local probe = seconds and facts.Probe(skill)
				if probe and (probe.player.output.Cooldown or 0) > 0 then
					local use = policy.Warcry(probe.player.output.Cooldown, 1, seconds)
					use.reason = line.source .. "\nWarcry: " .. name .. "."
					if not warcry or use.cooldown < warcry.cooldown then warcry = use end
				end
			end
		end
	end
	for _, line in ipairs(facts.Lines()) do
		local seconds = tonumber(line.text:match("^debilitate enemies for (%d+) seconds? when you suppress their spell damage$"))
		if seconds then add(suppressedSpellRate(facts) / targets, seconds, line.source) end
	end
	if warcry and warcry.automatic then
		return { known = true, reason = warcry.reason, assumption = warcry, about = { on = "your Warcry Debilitates the enemy" } }
	end
	if rate > 0 then
		local expected, share = rate * duration, 100 * policy.Share(rate, duration)
		local reason = table.concat(sources, "\n") .. string.format("\nAbout %.1f times per enemy while it lasts %gs.", expected, duration)
		if policy.Enough(context.settings, share / 100) then
			return { known = true, reason = reason, about = { on = context.mapping and "each monster hits you often enough" or "the enemy hits you often enough", share = share } }
		end
		return { off = context.mapping and "each monster hits you too rarely" or "the enemy hits you too rarely", reason = reason, about = { share = share } }
	end
	if warcry then return { reason = warcry.reason, assumption = warcry, about = warcryAbout(warcry) } end
	if only then
		return { off = "your main skill doesn't do this", offMore = "Only while you also use " .. only.name .. ".", reason = only.reason, about = { only = only.name } }
	end
end)

-- How long the newest one of a thing with a fixed lifetime has been there at most, when
-- you make a new one as soon as you can.
local function oldest(facts, skill, duration, limit)
	local use = facts.Use(skill)
	local rate = (use.kind == "main" or use.kind == "linked") and use.rate or 0
	if rate > 0 then duration = math.min(duration, (limit or 1) / rate) end
	return math.min(duration, enemyTime(facts.context)), use
end
-- A state that starts after a part of a duration: on when it holds at least half of the time
local function latePart(facts, start, age, reason, name)
	local share = 100 * math.max(0, 1 - start / math.max(age, 1e-6))
	if half(share) then
		return { known = true, reason = reason, assumption = policy.Scenario("You keep using " .. name .. "."),
			about = { on = string.format("it holds about %.0f%% of the time", share), share = share } }
	end
	return { off = share > 0 and string.format("it only holds about %.0f%% of the time", share) or "a new one always comes sooner", reason = reason, about = { share = share } }
end
for _, fraction in ipairs({ { "BrandsInLastHalf", 0.5 }, { "BrandsInLastQuarter", 0.75 } }) do
	local var, threshold = unpack(fraction)
	define(History, var, "boolean", "assisted", function(facts)
		local selected = durationWindow(facts, function(skill) return personal(skill) and skill.skillTypes[SkillType.Brand] end)
		if not selected then return end
		local name = selected.skill.activeEffect.grantedEffect.name
		if (facts.Stats(selected.skill).brand_atttached_duration_is_infinite or 0) > 0 then return { off = "your Brand doesn't run out while it is attached" } end
		local age = oldest(facts, selected.skill, selected.duration, selected.probe.player.output.ActiveBrandLimit)
		return latePart(facts, selected.duration * threshold, age, string.format("%s lasts %.1fs, and you replace it after %.1fs.", name, selected.duration, age), name)
	end)
end
define(History, "conditionTotemsNotSummonedInPastTwoSeconds", "boolean", "assisted", function(facts)
	for _, skill in ipairs(facts.Active()) do
		if canActivate(skill) and skill.skillFlags.totem and not skill.skillData.triggered then
			local probe, name = facts.Probe(skill), skill.activeEffect.grantedEffect.name
			local duration = probe and probe.player.output.TotemDuration or 0
			-- You place them at every pack, and again when they run out
			local age = math.min(duration, enemyTime(facts.context))
			if duration > 0 then return latePart(facts, 2, age, string.format("%s: your Totems last %.1fs.", name, duration), name) end
		end
	end
end)

define(History, "conditionEnemyPacified", "boolean", "assisted", function(facts)
	if hexImmune(facts) then return end
	local selected = durationWindow(facts, function(skill) return personal(skill) and skill.activeEffect.grantedEffect.id == "Pacify" end)
	-- https://poedb.tw/us/Pacify
	if selected then
		return latePart(facts, selected.duration * 0.6, math.min(selected.duration, enemyTime(facts.context)),
			string.format("Pacify lasts %.1fs. The enemy is Pacified after 60%% of it.", selected.duration), "Pacify")
	end
end)

-- PoB gives a boss 20 Power and a pack none. A normal monster has 1.
-- https://poedb.tw/us/Enduring_Cry
define(History, "multiplierWarcryPower", "amount", "automatic", function(facts)
	if not facts.context.mapping or (facts.env.player.output.WarcryPower or 0) > 0 then return end
	for _, skill in ipairs(facts.Active()) do
		if model.Personal(skill) and skill.skillTypes[SkillType.Warcry] then
			local power = policy.WarcryPower(facts.context, facts.env.player.output)
			return { amount = power, assumption = policy.Scenario("You use your Warcries next to a pack.", "PoB assumes you use them next to a pack."),
				reason = string.format("A pack of %g normal monsters has %g Power.", power, power) }
		end
	end
end)
define(History, "multiplierAffectedByWarcryBuffDuration", "elapsed", "assisted", function(facts)
	-- One Warcry whose buff lasts until you can use it again keeps you affected
	for _, skill in ipairs(facts.Active()) do
		local probe = personal(skill) and skill.skillTypes[SkillType.Warcry] and facts.Probe(skill)
		local out = probe and probe.player.mainSkill.buffSkill and probe.player.output
		if out and (out.Cooldown or 0) > 0 and (out.Duration or 0) >= out.Cooldown then
			return { known = true, upkeep = true, duration = out.Duration, assumption = policy.Warcry(out.Cooldown),
				about = { on = skill.activeEffect.grantedEffect.name .. " lasts until you can use it again" },
				reason = string.format("%s: its buff lasts %gs, and you can use it every %.1fs.", skill.activeEffect.grantedEffect.name, out.Duration, out.Cooldown) }
		end
	end
	local selected = durationWindow(facts, function(skill)
		if not personal(skill) or not skill.skillTypes[SkillType.Warcry] then return false end
		local probe = facts.Probe(skill)
		return probe and probe.player.mainSkill.buffSkill
	end)
	if selected then
		local cooldown = math.max(selected.duration, selected.probe.player.output.Cooldown or 0)
		local share, name = 100 * selected.duration / cooldown, selected.skill.activeEffect.grantedEffect.name
		local reason = string.format("%s: its buff lasts %.1fs, and you can use it every %.1fs.", name, selected.duration, cooldown)
		if not half(share) then return { off = string.format("you only have it about %.0f%% of the time", share), reason = reason, about = { share = share } } end
		return { known = true, elapsed = selected.duration / 2, duration = selected.duration, reason = reason,
			assumption = policy.Scenario("PoB counts the average while you have the buff."), about = { on = "you use " .. name .. " whenever it is ready", share = share } }
	end
end)
-- A debuff that you apply again when it runs out is halfway on average
local function halfway(facts, selected, percent)
	local age, use = oldest(facts, selected.skill, selected.duration)
	local name = selected.skill.activeEffect.grantedEffect.name
	if use.kind == "other" then
		return { off = "your main skill doesn't do this", offMore = "Only while you also use " .. name .. ".", about = { only = name } }
	end
	local amount = percent and 50 * age / selected.duration or age / 2
	local reason = string.format("%s lasts %.1fs, and you apply it again after about %.1fs.", name, selected.duration, age)
	if amount < 1 then return { off = "you keep applying it again", reason = reason } end
	return { known = true, elapsed = age / 2, duration = selected.duration, percent = percent, reason = reason,
		assumption = policy.Scenario("PoB counts the average."), about = { on = "you apply " .. name .. " again when it runs out" } }
end
define(History, "multiplierWoCExpiredDuration", "elapsed", "assisted", function(facts)
	local selected = durationWindow(facts, function(skill) return personal(skill) and skill.activeEffect.grantedEffect.id == "WaveOfConviction" end)
	if selected then
		return halfway(facts, selected, true)
	end
end)
for _, entry in ipairs({ { "multiplierCurseExpiredOnEnemy", true }, { "multiplierCurseDurationExpiredOnEnemy", false } }) do
	local var, percent = unpack(entry)
	define(History, var, "elapsed", "assisted", function(facts)
		if hexImmune(facts) then return end
		local selected = durationWindow(facts, function(skill)
			return personal(skill) and skill.skillTypes[SkillType.AppliesCurse] and not skill.skillTypes[SkillType.Mark]
				and not selfOnlyCurse(facts, skill)
		end)
		if selected then
			return halfway(facts, selected, percent)
		end
	end)
end
for _, entry in ipairs({ { "multiplierChilledByYouSeconds", "Chill", "conditionEnemyChilled" },
	{ "multiplierFrozenByYouSeconds", "Freeze", "conditionEnemyFrozen" } }) do
	local var, name, parent = unpack(entry)
	define(History, var, "elapsed", "assisted", function(facts)
		local application = facts.Ailment(name)
		if not application then return end
		local duration = 0.3
		if name == "Chill" then
			local skill = application.skill or facts.context.mainSkill
			local list, cfg, enemy = skill.skillModList, skill.skillCfg, facts.env.enemy.modDB
			local inc = list:Sum("INC", cfg, "EnemyChillDuration", "EnemyAilmentDuration", "EnemyElementalAilmentDuration")
				+ enemy:Sum("INC", nil, "SelfChillDuration", "SelfAilmentDuration", "SelfElementalAilmentDuration")
			local more = list:More(cfg, "EnemyChillDuration", "EnemyAilmentDuration", "EnemyElementalAilmentDuration")
				* enemy:More(nil, "SelfChillDuration", "SelfAilmentDuration", "SelfElementalAilmentDuration")
			duration = data.nonDamagingAilment.Chill.duration * math.max(0, (1 + inc / 100) * more)
		end
		if duration > 0 and policy.Refresh(facts.context.settings, application.rate, duration, facts.seconds).uptime >= 0.95 then
			-- One unbroken stretch, so it may hardly ever run out
			return {
				known = true, elapsed = math.min(facts.seconds, enemyTime(facts.context) / 2), duration = duration, upkeep = true, requires = { parent },
				reason = application.reason
					.. string.format("\n%.3f applications/s, duration %gs, fight %gs.", application.rate, duration, facts.seconds)
			}
		end
	end)
end
define(History, "inventionMineTrapPlacedDuration", "elapsed", "assisted", function(facts)
	local selected
	for _, skill in ipairs(facts.Active()) do
		if canActivate(skill) and (skill.skillFlags.trap or skill.skillFlags.mine) then
			for _, effect in ipairs(skill.effectList) do
				if effect.grantedEffect.id == "SupportInvention" then
					local probe = facts.Probe(skill)
					local base = math.huge
					for _, applied in ipairs(skill.effectList) do
						local stats = effectStats(applied)
						for _, key in ipairs(skill.skillFlags.trap and { "base_trap_duration" }
							or { "base_mine_duration", "support_remote_mine_2_base_mine_duration", "support_locus_mine_base_mine_duration" }) do
							if (stats[key] or 0) > 0 then base = math.min(base, stats[key] / 1000) end
						end
					end
					local duration = probe and base < math.huge
						and base * math.max(0, calcLib.mod(skill.skillModList, skill.skillCfg, skill.skillFlags.trap and "TrapDuration" or "MineDuration")) or 0
					if duration > 0 then
						if selected and selected.duration ~= duration then return end
						-- https://poedb.tw/us/Invention_Support
						selected = { duration = duration, off = "you don't wait before they go off",
							reason = string.format("%s with Invention Support stays up to %.1fs.", skill.activeEffect.grantedEffect.name, duration) }
					end
				end
			end
		end
	end
	return selected
end)

-- ============================================================================
-- Stacks: whole-event stack models
-- ============================================================================
-- Native source/actor adapters feed one shared expiry/reset solver, and PoB
-- counts the average of the fight. Detection
-- neutralises these counts to nil, never 0: several apply callbacks subtract
-- one from an explicit zero and would poison the neutral environment.
local function defineStack(var, evaluate)
	define(Stacks, var, "amount", "assisted", function(facts)
		local rule = evaluate(facts)
		if not rule or rule.off or rule.known then return rule end
		-- A boss fight is long enough to build everything up. In maps you start over at
		-- every pack.
		local pack, samples, total = enemyTime(facts.context), 20, 0
		for step = 1, samples do
			local time = pack < math.huge and pack * step / samples or 30 + 30 * step / samples
			local amount = model.StackCount(time, rule)
			if not amount then return end
			total = total + amount / samples
		end
		rule.amount, rule.known = math.floor(total + 0.5), true
		if total < 0.5 and rule.minimum then return rule.minimum end
		if rule.amount < 1 then return { off = pack < math.huge and "monsters die before it helps" or "you keep less than one on average", reason = rule.reason } end
		rule.assumption = policy.Scenario("You keep doing this during the fight.")
		rule.about = { on = string.format("you keep about %d on average", rule.amount), data = { rate = rule.rate, duration = rule.duration, limit = rule.cap } }
		return rule
	end)
end
-- Only your main skill, and the skills that it works together with, do this all the time
local function notMain(facts, skill)
	local use = facts.Use(skill)
	if use.kind == "main" or use.kind == "linked" then return end
	local name = skill.activeEffect.grantedEffect.name
	return { off = "your main skill doesn't do this", offMore = "Only while you also use " .. name .. ".", about = { only = name } }
end
local function bow(facts)
	local skill = facts.context.mainSkill
	return facts.MainHit() and skill.skillTypes[SkillType.Attack] and skill.skillTypes[SkillType.Projectile]
		and (facts.env.player.weaponData1.type == "Bow" or facts.env.player.weaponData2.type == "Bow")
end
local function nearbyDeathRate(facts)
	return policy.KillRate(facts.context, policy.MainKillActor(facts.env))
end
defineStack("multiplierWitheredStackCountSelf", function(facts)
	if not facts.Find("AspectOfArakaali") or not facts.env.player.modDB:Flag(nil, "Condition:CanBeWithered") then return end
	for _, skill in ipairs(facts.Active()) do
		if personal(skill) and skill.activeEffect.grantedEffect.name == "Wither" then
			if notMain(facts, skill) then return notMain(facts, skill) end
			local probe = facts.Probe(skill)
			local out = probe and probe.player.output
			local rate = out and (out.Speed or 0) * policy.Activity(facts.context, out) or 0
			if rate > 0 and (out.Duration or 0) > 0 then
				return {
					rate = rate, duration = out.Duration, cap = 15, reason = string.format("Aspect of Arakaali reflects your Wither: "
						.. "%.3f/s, duration %gs.", rate, out.Duration)
				}
			end
		end
	end
end)
define(Stacks, "multiplierManaBurnStacks", "amount", "assisted", function(facts)
	local db, out, main = facts.env.player.modDB, facts.env.player.output, facts.context.mainSkill
	if not db:GetCondition("UsingTincture") or db:Flag(nil, "Condition:WeepingWoundsInsteadOfManaBurn")
		or (out.LifeCost or 0) > 0 or main.skillModList:Flag(main.skillCfg, "Every2UseManaCostRefund") then return end
	local pool = out.ManaUnreserved or 0
	if pool <= 0 then return end
	local items = { }
	for item in pairs(facts.env.tinctures or { }) do if item.tinctureData then t_insert(items, item) end end
	table.sort(items, function(a, b)
		local ia, ib = (facts.env.itemSlotIndex or { })[a] or 0, (facts.env.itemSlotIndex or { })[b] or 0
		if ia ~= ib then return ia < ib end
		return (a.id or 0) < (b.id or 0)
	end)
	local clocks, limit = { }, db:Sum("BASE", nil, "TinctureLimit")
	if #items == 0 or limit <= 0 then return end
	for i, item in ipairs(items) do
		if i > limit then break end
		local timed = true
		for _, line in ipairs(item.explicitModLines or { }) do
			if not line.disabled and item:CheckModLineVariant(line) and StripEscapes(line.line):lower() == "does not inflict mana burn over time" then
				timed = false
			end
		end
		if timed and (item.tinctureData.manaBurn or 0) > 0 then t_insert(clocks, { base = item.tinctureData.manaBurn, next = 0 }) end
	end
	local deactivateAt = db:Sum("BASE", nil, "MaxManaBurnStacks")
	local cap = deactivateAt > 0 and deactivateAt or 9999
	local function withCount(count, fn)
		local oldBurn, oldEffective = db.multipliers.ManaBurnStacks, db.multipliers.EffectiveManaBurnStacks
		db.multipliers.ManaBurnStacks, db.multipliers.EffectiveManaBurnStacks = count, count
		local a, b = fn()
		db.multipliers.ManaBurnStacks, db.multipliers.EffectiveManaBurnStacks = oldBurn, oldEffective
		return a, b
	end
	local function interval(clock, count)
		return withCount(count, function()
			local cfg = { actor = "player" }
			local chance = math.min(100, math.max(0, db:Sum("BASE", cfg, "TincturesNotInflictManaBurn")))
			local rate = (1 + db:Sum("INC", cfg, "TinctureManaBurnRate") / 100) * (1 + db:Sum("MORE", cfg, "TinctureManaBurnRate") / 100) * (1 - chance / 100)
			return rate > 0 and clock.base / rate or math.huge
		end)
	end
	for _, clock in ipairs(clocks) do clock.next = interval(clock, 0) end
	local rate = useRate(facts.context, main, out)
	if main.skillTypes[SkillType.Channel] and isDirect(main) then rate = (out.Speed or 0) * policy.Activity(facts.context, out) end
	local cost = out.ManaCost or 0
	local nextCast = rate > 0 and cost > 0 and canActivate(main) and 0 or math.huge
	local mana, count, time, steps = pool, 0, 0, 0
	while time < facts.seconds - 1e-8 do
		steps = steps + 1; if steps > 100000 then return end
		local nextEvent = math.min(facts.seconds, nextCast)
		for _, clock in ipairs(clocks) do nextEvent = math.min(nextEvent, clock.next) end
		local extra, degenMod = withCount(count,
			function() return db:Sum("BASE", { actor = "player" }, "EffectiveManaBurnStacks"), calcLib.mod(db, nil, "ManaDegen") end)
		local net = (out.ManaRegenRecovery or 0) - math.max(1, (out.Mana or 0) / 100) * math.max(0, count + extra) * degenMod
		local delta = math.max(0, nextEvent - time)
		if net < 0 and mana + net * delta <= 0 then return end
		mana = math.min(pool, mana + net * delta); time = nextEvent
		if nextCast <= time + 1e-8 then
			if mana >= cost then mana = mana - cost end
			nextCast = nextCast + 1 / rate
			if mana <= 0 then return end
		end
		for _, clock in ipairs(clocks) do if clock.next <= time + 1e-8 then count = math.min(cap, count + 1); clock.next = time + interval(clock, count) end end
		if deactivateAt > 0 and count >= deactivateAt then return end
	end
	return {
		known = true, amount = count, cap = cap, allowZero = true, reason = string.format("%g active Tinctures, %g Mana Burn clocks. From %g Mana, after %gs about %.1f "
			.. "Mana and %g stacks remain (cap %g).", math.min(#items, limit), #clocks, pool, facts.seconds, mana, count, cap)
	}
end)

defineStack("maniaDebuffsCount", function(facts)
	if not facts.Find("EmbraceMadness") then return end
	for _, line in ipairs(facts.Paragraphs()) do
		if line.text:find("while affected by glorious madness", 1, true) and line.text:match("inflict mania on.-enemies.-every second") then
			return {
				rate = 1, duration = 15, cap = 15, requires = { "embraceMadnessActive" },
				activation = { parent = "embraceMadnessActive", conditions = { AffectedByGloriousMadness = true } },
				reason = line.source .. "\nOne Mania per second, lasting 15s, cap 15."
			}
		end
	end
end)

defineStack("multiplierDefiance", function(facts)
	local hit = facts.SingleHit()
	if not hit or hit.after.Life < 1 or hit.lifeLost <= 0 then return end
	for _, line in ipairs(facts.Paragraphs()) do
		local duration, interval = line.text:match("gain defiance for (%d+) seconds on losing life to an enemy hit, no more than once every ([%d%.]+) seconds")
		if duration and line.text:find("lose all defiance when you reach 10 defiance", 1, true) then
			return {
				rate = math.min(facts.Incoming().damage, 1 / tonumber(interval)), duration = tonumber(duration), cap = 10, resetAt = 10, allowZero = true,
				reason = line.source .. "\nA hit removes " .. hit.lifeLost .. " Life and you survive."
			}
		end
	end
end)
defineStack("multiplierEnemyAffectedByGraspingVines", function(facts)
	if not facts.MainHit() or #model.ActiveFlasks(facts.env, true) == 0 then return end
	for _, line in ipairs(facts.Paragraphs()) do
		if line.text:match("inflict a grasping vine on hit against enemies with fewer than 8 grasping vines during effect of any life flask") then
			return {
				rate = policy.HitRate(facts.context, facts.env.player.output), cap = 8, reason = line.source .. "\nYour hits during an active Life Flask."
			}
		end
	end
end)

for _, entry in ipairs({ { "cinderflameStacks", "ResentmentUniqueSkill", 10, false }, { "weepingBlackStacks", "AnimosityUniqueSkill", 5, true } }) do
	local var, id, cap, impaled = unpack(entry)
	defineStack(var, function(facts)
		local skill = facts.Find(id)
		if not skill or not bow(facts) then return end
		local probe = facts.Probe(skill)
		local duration = probe and probe.player.output.Duration or 0
		local rate = policy.HitRate(facts.context, facts.env.player.output)
		if impaled then
			local chance = facts.env.player.output.ImpaleChance or 0
			if chance <= 0 then return end
			rate = rate * math.min(100, chance) / 100
		end
		if duration > 0 and rate > 0 then
			return {
				rate = rate, first = impaled and 2 / rate or nil, duration = duration, cap = cap, allowZero = true,
				reason = skill.activeEffect.grantedEffect.name .. ": duration " .. duration .. "s, cap " .. cap .. ", " .. rate .. " bow hits/s."
					.. (impaled and " The first hit must Impale." or "")
			}
		end
	end)
end
defineStack("conditionCorruptingCryStages", function(facts)
	local best
	for _, skill in ipairs(facts.Active()) do
		local support = facts.Applied(skill, "SupportCorruptingCry")
		if personal(skill) and skill.skillTypes[SkillType.Warcry] and support then
			local probe = facts.Probe(skill)
			local out, stats = probe and probe.player.output, effectStats(support)
			local cooldown = out and out.Cooldown or 0
			local duration = out and out.DurationSecondary or 0
			local stacks = stats.support_corrupting_cry_warcry_applies_X_stacks_of_corrupted_blood or 0
			if cooldown > 0 and duration > 0 and stacks > 0 then
				if best then return end -- distinct overlapping sources need their own ownership rule
				best = {
					rate = 1 / cooldown, first = out.WarcryCastTime or skill.activeEffect.grantedEffect.castTime, perEvent = stacks, duration = duration,
					cap = 10, allowZero = true, reason = string.format("Corrupting Cry on %s: %g stacks per use, cooldown %gs, lasting %gs.",
						skill.activeEffect.grantedEffect.name, stacks, cooldown, duration)
				}
			end
		end
	end
	return best
end)
defineStack("bloodsoakedBannerStages", function(facts)
	local valour = facts.context.found.bannerValour
	local generator = valour and valour.assumption and valour.assumption.valourGeneration
	if not generator or generator.rate <= 0 then return end
	-- Half of the time you gain Valour, and half of the time the Banner stands
	local buildTime = facts.seconds / 2
	local amount = math.min(generator.maximum, math.floor(generator.rate * buildTime + 1e-8))
	if amount < 8 then return end
	for _, skill in ipairs(facts.Active()) do
		local support = facts.Applied(skill, "SupportBloodsoakedBanner")
		if skill.skillTypes[SkillType.Banner] and support then
			local stats, probe = effectStats(support), facts.Probe(skill)
			local interval = (stats.support_bloodstained_banner_apply_corrupted_blood_every_x_ms or 0) / 1000
			local duration = probe and probe.player.output.DurationSecondary or 0
			if interval > 0 and duration > 0 then
				-- The Valour proposal is retargeted by the registry only once this
				-- Banner suggestion is actually accepted, so a filtered Banner row
				-- never halves another rule's Valour on its own.
				local dependent = { var = "bannerValour", value = amount, label = "Valour before planting: " .. amount,
					reason = string.format("Bloodsoaked Banner: %gs of %gs build Valour (%g/s), giving %g.", buildTime, facts.seconds, generator.rate,
						amount) }
				return {
					rate = 1 / interval, duration = duration, cap = math.min(10, math.floor(amount / 8)), allowZero = true,
					requires = { "bannerPlanted", "bannerValour" }, dependent = dependent, reason = string.format("Bloodsoaked Banner: %gs buildup "
						.. "gives %g Valour; then %gs planted, a stage every %gs (lasting %gs).", buildTime, amount, facts.seconds - buildTime, interval,
						duration)
				}
			end
		end
	end
end)
defineStack("goreblossomBlooms", function(facts)
	local skill, main, out = facts.Find("BloodFlower"), facts.context.mainSkill, facts.env.player.output
	if not skill then return end
	-- PoB reads 0 Blooms as the maximum, so 1 is the lowest number it can count
	local least = { known = true, amount = 1, reason = "Goreblossom needs Life that you spend on Spells.", assumption = policy.Scenario("You spend too little Life for a Bloom."),
		about = { on = "PoB can't count fewer than 1", onMore = "You spend too little Life on Spells to keep a Bloom." } }
	if not personal(main) or not main.skillTypes[SkillType.Spell] or (out.LifePerSecondCost or 0) <= 0 then return least end
	for _, line in ipairs(facts.Paragraphs()) do
		local percent = tonumber(line.text:match("trigger level %d+ goreblossom after spending ([%d%.]+)%% of your maximum life on spells"))
		if percent and percent > 0 then
			local probe = facts.Probe(skill)
			local duration, cooldown = probe and probe.player.output.Duration or 0, probe and probe.player.output.Cooldown or 0
			local threshold = (out.Life or 0) * percent / 100
			local cap = facts.env.player.modDB:Sum("BASE", nil, "Multiplier:GoreblossomMaxBlooms")
			if threshold > 0 and duration > 0 and cooldown > 0 and cap > 0 then
				-- You can't spend more than you have and get back in that time. On a boss
				-- defineStack averages from 30 to 60 seconds.
				local cost, window = out.LifePerSecondCost * policy.Activity(facts.context, out), math.max(0.01, math.min(45, enemyTime(facts.context)))
				local recovery = math.max(0, out.LifeRegenRecovery or 0) + math.max(0, out.LifeLeechGainRate or 0)
				local spending = math.min(cost, (out.LifeUnreserved or 0) / window + recovery)
				if spending <= 0 then return least end
				return {
					rate = math.min(spending / threshold, 1 / cooldown), first = threshold / spending, duration = duration, cap = cap, minimum = least,
					reason = line.source
						.. string.format("\nLife spent %g/s, %g per Bloom, cooldown %gs, lasting %gs, cap %g.", spending, threshold,
							cooldown, duration, cap)
				}
			end
		end
	end
end)

define(Stacks, "shardsConsumed", "amount", "assisted", function(facts)
	local amount = facts.Stats(facts.context.mainSkill).steel_ammo_consumed_per_use or 0
	if amount <= 0 then return end
	local proof = steel(facts, amount)
	if proof then return { known = true, amount = amount, reason = proof.reason .. "\nShards per use." } end
end)
define(Stacks, "steelWards", "amount", "assisted", function(facts)
	local main, out = facts.context.mainSkill, facts.env.player.output
	local perUse = facts.Stats(main).steel_ammo_consumed_per_use or 0
	if not personal(main) or not main.activeEffect.grantedEffect.name:match("^Shattering Steel") or perUse < 2 or not steel(facts, perUse) then return end
	local duration = out.Duration or 0
	local rate = useRate(facts.context, main, out)
	local reloadStats, castTime = callOfSteel(out.ActionSpeedMod)
	local packet = reloadStats.call_of_steel_reload_amount or 0
	local reloadTime = castTime + (reloadStats.call_of_steel_reload_time or 0) / 1000
	if duration <= 0 or rate <= 0 or packet < perUse then return end
	local clock, stock, births, steps = 0, 0, { }, 0
	while clock <= facts.seconds do
		steps = steps + 1; if steps > 100000 then return end
		if stock < perUse then clock, stock = clock + reloadTime, packet end
		clock = clock + 1 / rate
		if clock > facts.seconds then break end
		stock = stock - perUse
		t_insert(births, clock)
	end
	local count = 0
	for _, birth in ipairs(births) do if facts.seconds - birth < duration then count = count + 1 end end
	return {
		known = true, amount = math.min(6, count), cap = 6, allowZero = true, reason = string.format("Shattering Steel: %g shards/use, one Ward per use; reload %gs, "
			.. "attack %.3fs, Ward lasts %gs.", perUse, reloadTime, 1 / rate, duration)
	}
end)
defineStack("stormRainActiveArrows", function(facts)
	local skill = facts.Find("StormRainAltX")
	if not skill or not personal(skill) then return end
	if notMain(facts, skill) then return notMain(facts, skill) end
	local probe = facts.Probe(skill)
	local out, stats = probe and probe.player.output, facts.Stats(skill)
	local frequency = (stats.prismatic_rain_beam_base_frequency_ms or 0) / 1000
	local rate = out and (out.Speed or 0) * policy.Activity(facts.context, out) or 0 -- Speed remains attack rate; HitSpeed can be beams
	local duration = (stats.storm_rain_pulse_count or 0) * frequency / math.max(0.01, calcLib.mod(skill.skillModList, skill.skillCfg, "StormRainBeamFrequency"))
	local cap = skill.skillModList:Sum("BASE", skill.skillCfg, "StormRainAllowedStormArrows")
	if rate > 0 and duration > 0 and cap > 0 and (out.ProjectileCount or 0) > 0 then
		return {
			rate = rate, perEvent = out.ProjectileCount, duration = duration, cap = cap, allowZero = true,
			reason = string.format("Conduit: %.3f attacks/s, %g arrows each, lifetime %.3fs, cap %g.", rate, out.ProjectileCount, duration, cap)
		}
	end
end)
defineStack("multiplierEnsnaredStackCount", function(facts)
	local skill = facts.Find("EnsnaringArrow")
	if not skill or not personal(skill) then return end
	if notMain(facts, skill) then return notMain(facts, skill) end
	local probe = facts.Probe(skill)
	local out, cap = probe and probe.player.output, facts.Stats(skill).tethering_arrow_display_rope_limit or 0
	if out and cap > 0 and policy.HitRate(facts.context, out) > 0 then
		return {
			rate = policy.HitRate(facts.context, out), cap = cap, allowZero = true, reason = "Ensnaring Arrow: cap " .. cap .. "."
		}
	end
end)
defineStack("multiplierBarnacleStacks", function(facts)
	if not facts.env.player.modDB:Flag(nil, "CanInflictBarnacles") then return end
	for _, line in ipairs(facts.Lines()) do
		if line.text:match("^inflict barnacles on .- every second$") then
			return {
				rate = 1, duration = 30, cap = 10, allowZero = true, reason = line.source .. "\nOne per second, lasting 30s, cap 10."
			}
		end
	end
end)
defineStack("HoarfrostStacks", function(facts)
	local main, out, enemy = facts.context.mainSkill, facts.env.player.output, facts.env.enemy.modDB
	if not facts.MainHit() or not main.skillModList:Flag(main.skillCfg, "HitsCanInflictHoarfrost")
		or enemy:Flag(nil, "FreezeImmune", "ElementalAilmentImmune") then
		return
	end
	local ratio, durationMod = out.FreezeHitThresholdRatio or 0, out.FreezeDurationMod or 0
	local avoid = math.min(100, enemy:Sum("BASE", nil, "AvoidFreeze", "AvoidAilments", "AvoidElementalAilments"))
	local rate = policy.HitRate(facts.context, out) * (out.FreezeChance or 0) / 100 * (1 - avoid / 100)
	if facts.env.configInput.ailmentMode == "CRIT" or main.skillModList:Flag(main.skillCfg, "AilmentsOnlyFromCrit") then
		rate = math.min(rate, policy.HitRate(facts.context, out) * (out.CritChance or 0) / 100 * (out.FreezeChanceOnCrit or 0) / 100 * (1 - avoid / 100))
	end
	if ratio <= 0 or durationMod <= 0 or rate <= 0 then return end
	return {
		rate = rate, duration = 10, refresh = true,
		beforeEvent = function(count) if ratio * (durationMod + count * 0.2) / durationMod >= 1 then return "reset" end end, allowZero = true,
		reason = string.format("Hoarfrost: %.3f Freeze attempts/s; each failed Freeze adds one, a Freeze removes all.", rate)
	}
end)

local function soulCap(actor)
	return actor.modDB:Override(nil, "SoulEaterMax") or actor.modDB:Sum("BASE", nil, "SoulEaterMax")
end
-- You eat one soul for every nearby death, and lose them only after 4 seconds without one.
-- https://poedb.tw/us/Soul_Eater
define(Stacks, "multiplierSoulEater", "amount", "assisted", function(facts)
	local db, deaths = facts.env.player.modDB, nearbyDeathRate(facts)
	local cap, best, missed = soulCap(facts.env.player), 0, nil
	if cap <= 0 or not db:Flag(nil, "Condition:CanHaveSoulEater") then return end
	for _, line in ipairs(facts.Paragraphs()) do
		local time
		if line.text:find("gain soul eater during any flask effect", 1, true) then
			for _, item in ipairs(model.ActiveFlasks(facts.env)) do
				time = math.max(time or 0, (item.flaskData.duration or 0) * calcLib.mod(db, nil, "FlaskDuration"))
			end
		end
		local duration = tonumber(line.text:match("gain soul eater for (%d+) seconds when you use a vaal skill"))
		if duration then
			for _, skill in ipairs(facts.Active()) do
				if personal(skill) and skill.skillTypes[SkillType.Vaal] then
					missed = notMain(facts, skill)
					if not missed then time = duration / math.max(1, calcLib.mod(db, nil, "BuffExpireFaster")) end
				end
			end
		end
		if time and time > 0 then
			if deaths <= 0 then return { off = "it needs kills, and a boss fight has none", reason = line.source } end
			best = math.max(best, rising(deaths, time, cap))
			missed = { reason = string.format("%s\n%.2f deaths near you per second while it lasts %.0fs, maximum %g.", line.source, deaths, time, cap) }
		end
	end
	local amount = math.floor(best + 0.5)
	if amount >= 1 then
		return { known = true, amount = amount, reason = missed.reason, assumption = policy.Scenario("PoB counts the average while you have it."),
			about = { on = string.format("you keep about %d souls", amount), data = { rate = deaths, unit = "kills", limit = cap } } }
	end
	return missed and missed.off and missed or nil
end)
define(Stacks, "multiplierMinionSoulEater", "amount", "assisted", function(facts)
	local actor, skill, out = facts.env.minion, facts.context.mainSkill, facts.env.player.output
	if not actor or actor.hostile or not facts.env.player.modDB:Flag(nil, "Condition:MinionCanHaveSoulEater") then return end
	if not skill.activeEffect.grantedEffect.id:match("^RaiseSpectre") then return { off = "only your Raised Spectres can have it" } end
	local deaths = policy.KillRate(facts.context, "minion")
	if deaths <= 0 then return { off = "it needs kills, and a boss fight has none" } end
	local cap = soulCap(actor)
	if cap <= 0 then cap = data.characterConstants.soul_eater_maximum_stacks end
	for _, line in ipairs(facts.Paragraphs()) do
		-- https://poedb.tw/us/Soul_Eater
		local chance, seconds = line.text:match("raised spectres have a ([%d%.]+)%% chance to gain soul eater for (%d+) seconds on kill")
		if chance then
			-- Each spectre needs a kill of its own, and another one before the time is over
			local gains = deaths / math.max(1, out.ActiveMinionLimit or 1) * tonumber(chance) / 100
			local share = policy.Share(gains, tonumber(seconds))
			local average = share * rising(deaths, (math.exp(math.min(20, gains * tonumber(seconds))) - 1) / gains, cap)
			local reason = string.format("%s\nEach spectre has it about %.0f%% of the time. %.2f deaths near them per second, maximum %g souls.", line.source, 100 * share, deaths, cap)
			local amount = math.floor(average + 0.5)
			if amount < 1 then return { off = "your spectres have less than one soul on average", reason = reason, about = { share = 100 * share } } end
			return { known = true, amount = amount, reason = reason, assumption = policy.Scenario("Your spectres share the kills evenly."),
				about = { on = string.format("each spectre keeps about %d souls on average", amount), data = { rate = deaths, unit = "kills", share = 100 * share, limit = cap } } }
		end
	end
end)

for _, entry in ipairs({ { "raiseSpectreBladeVortexBladeCount", { DemonModularBladeVortexSpectre = true, GhostPirateBladeVortexSpectre = true }, false },
	{ "raiseSpectreKaomFireBeamTotemStage", { KaomFireBeamTotemSpectre = true }, true } }) do
	local var, ids, ray = unpack(entry)
	defineStack(var, function(facts)
		local actor = facts.env.minion
		if not actor or actor.hostile then return end
		local skill, out = actor.mainSkill, actor.output
		if not ids[skill.activeEffect.grantedEffect.id] then return end
		local stats = facts.Stats(skill)
		local rate = out.CastRate or out.Speed or 0
		local duration = out.Duration or 0
		local cap = ray and 8 or stats.maximum_number_of_spinning_blades or 0
		if rate > 0 and duration > 0 and cap > 0 then
			return {
				rate = rate, duration = duration, cap = cap, allowZero = true, reason = string.format("Your %s uses %s: %.3f/s, lasting %gs, cap %g.",
					actor.minionData.name, skill.activeEffect.grantedEffect.name, rate, duration, cap)
			}
		end
	end)
end

local function hitType(out, name)
	return (out[name .. "HitAverage"] or 0) + ((out.MainHand or { })[name .. "HitAverage"] or 0) + ((out.OffHand or { })[name .. "HitAverage"] or 0)
end
-- How often each damage type is the highest of a hit. Every type rolls its own
-- damage between a minimum and a maximum, so wide ranges take turns on top.
local function highestShares(out)
	local shares, hands = { }, { }
	for _, hand in ipairs({ out.MainHand or { }, out.OffHand or { }, out }) do
		if (hand.TotalMax or 0) > 0 and (hand ~= out or #hands == 0) then t_insert(hands, hand) end
	end
	for _, hand in ipairs(hands) do
		local ranges = { }
		for _, kind in ipairs({ "Physical", "Fire", "Cold", "Lightning", "Chaos" }) do
			local low, high = hand[kind .. "Min"] or 0, hand[kind .. "Max"] or 0
			if high > 0 and (hand[kind .. "HitAverage"] or 0) > 0 then ranges[kind] = { low, math.max(high, low + 1e-6) } end
		end
		for kind, range in pairs(ranges) do
			local total, steps = 0, 100
			for step = 1, steps do
				local roll, chance = range[1] + (range[2] - range[1]) * (step - 0.5) / steps, 1
				for other, limits in pairs(ranges) do
					if other ~= kind then chance = chance * math.max(0, math.min(1, (roll - limits[1]) / (limits[2] - limits[1]))) end
				end
				total = total + chance / steps
			end
			shares[kind] = (shares[kind] or 0) + total / #hands
		end
	end
	return shares
end

-- A hit grants 25 Resonance per second for 2 seconds to the types that were not
-- its highest. A type loses 5 per second while it gains none, up to 50 in total.
-- https://poedb.tw/us/Trinity_Support  https://poedb.tw/us/Unholy_Trinity_Support
local function mixedResonance(facts, skill, out, allowed)
	local shares, total = highestShares(out), 0
	local rate = policy.HitRate(facts.context, out)
	for kind in pairs(allowed) do total = total + (shares[kind] or 0) end
	local top, second
	for kind in pairs(allowed) do
		if not top or (shares[kind] or 0) > (shares[top] or 0) or shares[kind] == shares[top] and kind < top then top = kind end
	end
	for kind in pairs(allowed) do
		if kind ~= top and (not second or (shares[kind] or 0) > (shares[second] or 0) or shares[kind] == shares[second] and kind < second) then second = kind end
	end
	-- The type that is highest most often gains the least.
	local gains = rate * (total - (shares[top] or 0))
	if gains <= 0 and (shares[top] or 0) > 0 then
		return { amount = 0, allowZero = true, reason = string.format("%s: every hit is mostly %s, so you gain no %s Resonance.",
			skill.activeEffect.grantedEffect.name, top, top), about = { off = "every hit is mostly " .. top .. " damage",
			offMore = string.format("A hit gives Resonance of the other elements, so you gain no %s Resonance and your lowest stays at 0.", top) } }
	end
	local gaining = 1 - math.exp(-2 * gains)
	if gains <= 0 or 25 * gaining <= 5 * (1 - gaining) then return end
	local average = math.floor(math.max(0, 50 - 5 * math.exp(-2 * gains) / gains))
	if average < 1 then return end
	return {
		amount = average, cap = 50, allowZero = true, assumption = policy.Scenario("You keep hitting."),
		reason = string.format("%s: %.0f%% of hits are mostly %s and %.0f%% mostly %s, at %.1f hits per second.\nYour lowest count stays around %d.",
			skill.activeEffect.grantedEffect.name, 100 * shares[top], top, 100 * shares[second], second, rate, average),
		about = { onMore = string.format("Your lowest element stays around %d Resonance.", average) }
	}
end
for _, entry in ipairs({ { "configResonanceCount", "SupportTrinity", { Fire = true, Cold = true, Lightning = true } },
	{ "configUnholyResonanceCount", "SupportUnholyTrinity", { Physical = true, Lightning = true, Chaos = true } } }) do
	local var, id, allowed = unpack(entry)
	define(Stacks, var, "amount", "automatic", function(facts)
		local pure, instances, uncertain = { }, { }, false
		for _, skill in ipairs(facts.Active()) do
			if personal(skill) and facts.Applied(skill, id) then
				local probe = facts.Probe(skill)
				local out = probe and probe.player.output
				if out and policy.HitRate(facts.context, out) > 0 then
					local highest, count = nil, 0
					for _, kind in ipairs({ "Physical", "Fire", "Cold", "Lightning", "Chaos" }) do
						if hitType(out, kind) > 0 then highest, count = kind, count + 1 end
					end
					if count == 1 and allowed[highest] then
						pure[highest] = true; t_insert(instances, { skill = skill })
					else uncertain = true end
				end
			end
		end
		local main = facts.context.mainSkill
		local mainProbe = personal(main) and facts.Applied(main, id) and facts.Probe(main)
		local mixed = mainProbe and mixedResonance(facts, main, mainProbe.player.output, allowed)
		if mixed then return mixed end
		local types = { }; for kind in pairs(pure) do t_insert(types, kind) end; table.sort(types)
		if #types == 1 and not uncertain and #instances > 0 then
			return {
				amount = 0, allowZero = true, reason = "Your supported hits deal only " .. types[1] .. " damage, so the lowest count is zero."
			}
		end
		for _, info in ipairs(#types >= 2 and instances or { }) do
			if info.skill ~= main then
				local name = info.skill.activeEffect.grantedEffect.name
				return { off = "your main skill always deals the same type", offMore = "Only while you also use " .. name .. ".", about = { only = name } }
			end
		end
	end)
end

-- "This Bonfire will deal fire damage over time to surrounding enemies", so its own burn counts too.
-- PoeDb doesn't say whether each Bonfire counts, so every kind of burn counts once.
-- https://poedb.tw/us/Witchhunters_Pyre
define(Stacks, "witchhuntersPyreBurningDebuffs", "amount", "assisted", function(facts)
	local pyre, found = nil, facts.context.found
	for _, skill in ipairs(facts.Active()) do if skill.activeEffect.grantedEffect.name == "Witchhunter's Pyre" then pyre = skill end end
	if not pyre then return end
	local seen, sources, other = { }, { }, notMain(facts, pyre)
	if other then return other end
	local own = facts.Probe(pyre)
	if own and (own.player.output.FireDot or 0) > 0 then t_insert(sources, "the Bonfire's own fire") end
	if found.conditionEnemyIgnited and found.conditionEnemyIgnited.selected then t_insert(sources, "Ignite") end
	local families = {
		RighteousFire = "Righteous Fire", VaalRighteousFire = "Vaal Righteous Fire", FireTrap = "Fire Trap burning ground", ScorchingRay = "Scorching Ray",
		SearingBond = "Searing Bond", FlameWall = "Flame Wall"
	}
	for _, skill in ipairs(facts.Active()) do
		local base = skill.activeEffect.grantedEffect.id:gsub("Alt.*$", "")
		local family = families[base]
		if family and not seen[family] then
			local probe = facts.Probe(skill)
			if probe and (probe.player.output.FireDot or 0) > 0 then
				-- Righteous Fire stays on, and projectiles that go through Flame Wall apply its burn:
				-- https://poedb.tw/us/Flame_Wall  The others burn only while you use them.
				if base == "RighteousFire" or base == "FlameWall" and found.flameWallAddedDamage and found.flameWallAddedDamage.selected
					or not notMain(facts, skill) then seen[family] = true; t_insert(sources, family)
				else other = other or notMain(facts, skill) end
			end
		end
	end
	if #sources > 0 then
		return {
			known = true, amount = #sources, reason = "Burns on the enemy: " .. table.concat(sources, ", ") .. ".",
			assumption = policy.Scenario("The enemy stands near your Bonfires."),
			about = { on = "these burn the enemy: " .. table.concat(sources, ", "), onMore = "Each kind of burn counts once." }
		}
	end
	return other
end)
-- "This debuff cannot benefit the one who inflicted it", so your own hits get nothing from
-- it. https://poedb.tw/us/Hallowing_Flame
for _, entry in ipairs({ { "conditionEnemyHallowingFlame", "boolean" }, { "multiplierEnemyHallowingFlame", "amount" } }) do
	define(Stacks, entry[1], entry[2], "assisted", function(facts)
		if not facts.env.player.modDB:Flag(nil, "Condition:CanInflictHallowingFlame") then return end
		return { off = facts.env.minion and "your minions hit, and only your own hits inflict it" or "your Flames only help your allies, not yourself" }
	end)
end

-- ============================================================================
-- Rule text
-- ============================================================================
-- Capability methods: { module, setting names, method, kind }.
for _, entry in ipairs({
	{ Events, "multiplierLifeSpentRecently multiplierManaSpentRecently", "Resource spent by your main skill." },
	{ Events, "multiplierSkillUsedRecently multiplierNonInstantSpellCastRecently", "Main-skill and spell casts." },
	{ Events, "multiplierCritRecently multiplierIgniteAppliedRecently multiplierPoisonAppliedRecently multiplierAppliedAilmentsRecently "
		.. "conditionCausedBleedingRecently conditionImpaledRecently", "Hits, crits and ailments you apply." },
	{ Events, "multiplierMineDetonatedRecently multiplierTrapTriggeredRecently conditionThrownTrapOrMineRecently conditionTotemsHitSpellRecently",
		"Your trap, mine and totem use." },
	{ Events, "conditionUsedWarcryInPast8Seconds multiplierWarcryUsedRecently", "Warcries you use yourself." },
	{ Events, "conditionCursedEnemyRecently conditionCastMarkRecently", "Curses and marks you cast." },
	{ Events, "conditionSpawnedCorpseRecently conditionConsumedCorpseRecently conditionConsumedCorpseInPast2Sec multiplierCorpseConsumedRecently",
		"Your corpse creation and use." },
	{ Events, "conditionUsedAmethystFlaskRecently conditionUsedRubyFlaskRecently conditionUsedSapphireFlaskRecently conditionUsedTopazFlaskRecently",
		"Your active flasks." },
	{ Events, "LostNonVaalBuffRecently minionsConditionCreatedRecently conditionMinionsDiedRecently", "Guard skills and temporary minions." },
	{ Events, "minionsConditionFullLife minionsConditionLowLife", "How quickly your minions lose and recover Life." },
	{ Events, "BlockedPast10Sec multiplierHitsSuppressedRecently", "Your block and suppression chance." },
	{ Mechanics, "usePowerCharges useFrenzyCharges useEnduranceCharges overridePowerCharges overrideFrenzyCharges overrideEnduranceCharges "
		.. "conditionGainedPowerChargeRecently conditionGainedFrenzyChargeRecently", "Your charge generation." },
	{ Mechanics, "multiplierRage", "Your Rage generation." },
	{ Mechanics, "multiplierBleedsOnEnemy multiplierRuptureStacks multiplierCorrosionStackCount ShockStacks ScorchStacks multiplierFreezeShockIgniteOnEnemy",
		"Ailment stacks you apply." },
	{ Mechanics, "aspectOfTheSpiderWebStacks", "Your Aspect of the Spider." },
	{ Mechanics, "conditionEnemyCoveredInAsh conditionEnemyCoveredInFrost", "Your Ash or Frost source." },
	{ Mechanics, "conditionFocused conditionSoulGainPrevention MomentumSwiftnessStacks", "Your Focus, Vaal or Momentum window.", "assisted" },
	{ Mechanics, "multiplierKilledRecently multiplierTotemsKilledRecently multiplierMinionsKilledRecently multiplierRampage", "Your kill rate." },
	{ Timeline, "conditionCastLast1Seconds multiplierCastLast8Seconds multiplierChannelling", "Your main skill's casts." },
	{ Timeline, "multiplierUsedVaalSkillInPast8Seconds", "Vaal skills you use.", "assisted" },
	{ Timeline, "conditionSummonedGolemInPast8Sec conditionSummonedGolemInPast10Sec", "Golems you resummon.", "assisted" },
	{ Timeline, "conditionKilledLast3Seconds conditionKilledPoisonedLast2Seconds conditionKilledAffectedByDoT conditionShatteredEnemyRecently "
		.. "multiplierShockedEnemyKilledRecently multiplierShockedNonShockedEnemyRecently", "Your kills and the ailments on them." },
	{ Timeline, "enemyMultiplierEnemyPresenceSeconds", "Time the enemy stays near you.", "assisted" },
	{ Timeline, "arcaneCloakUsedRecentlyCheck", "Your Arcane Cloak use.", "assisted" },
}) do model.Register(entry[1], entry[2], entry[3], entry[4]) end

-- Split rules keyed by setting: { condition, confirmation, kind = ... }.
-- Buildup and Windows register directly; registry rules take the text of
-- their pending definitions.
rules = {
	overrideSpiritInfusion = { "Spirit Infusions from channelling a Spell.", "Confirm you keep channelling.", kind = "automatic" },
	overrideSpiritCharges = { "Spirit Charges you generate.", "Confirm nothing spends the charges.", kind = "automatic" },
	multiplierGaleForce = { "Gale Force from your skill use.", "Confirm you are not hit while building it.", kind = "automatic" },
	multiplierFragileRegrowth = { "Fragile Regrowth over time.", "Confirm the hit-free window.", kind = "assisted" },
	barkskinStacks = { "Bark gained while not hit by attacks.", "Confirm the attack-free window.", kind = "assisted" },
	aspectOfSolarisSunscaldStacks = { "Sunscald from Aspect of Solaris.", "Confirm the enemy stays in the area.", kind = "assisted" },
	bannerValour = { "Valour gained before planting.", "Confirm you plant the Banner after building Valour.", kind = "assisted" },
	frostShieldStages = { "Frost Shield stages paid with Energy Shield.", "Confirm you drain ES inside the shield." },
	configSnipeStages = { "Snipe stages from channelling.", "Confirm you release after this channel." },
	voltaxicBurstSpellsQueued = { "Voltaxic Burst casts queued.", "Confirm you keep casting.", kind = "automatic" },
	plagueBearerState = { "Plague Bearer with your Poison skill.", "Confirm you switch to Infecting." },
	conditionFullMana = { "Your main skill costs Mana.", "Confirm you are below full Mana." },
	minionsConditionFullEnergyShield = { "A hit removes your minion's ES.", "Confirm the minion is below full ES." },
	manabondMissingUnreservedManaPercentage = { "Mana spent on Arcane Cloak and Manabond.", "Confirm this cast order." },
	physicalAegisDepleted = { "A physical hit empties Physical Aegis.", "Confirm the hit and that Aegis is empty." },
	conditionWardBrokenPast2Seconds = { "A hit breaks your Ward.", "Confirm Ward broke in the last 2 seconds." },
	conditionStoppedTakingDamageOverTimeRecently = { "A flask removes Righteous Fire burning.", "Confirm the flask stops all DoT." },
	conditionChangedStanceLastSecond = { "Your stance-switch skill.", "Confirm you switched stance in the last second." },
	conditionLinkedRecently = { "Your Link skill.", "Confirm you linked in the last 4 seconds." },
	conditionCritWithHeraldSkillRecently = { "Crits from your Herald's own hits.", "Confirm the Herald crits in the last 4 seconds." },
	conditionTauntedEnemyRecently = { "Your Taunt from hits or Warcries.", "Confirm the Taunt reaches enemies." },
	conditionEnemyTaunted = { "A Warcry or hit that can Taunt.", "Confirm the Taunt is still active." },
	conditionKilledTauntedEnemyRecently = { "Your kills and Taunt source.", "Confirm the enemy was taunted when it died." },
	conditionLostEnduranceChargeInPast8Sec = { "Endurance Charges you gain and lose.", "Confirm a charge was lost in 8 seconds." },
	multiplierEnduranceChargesLostRecently = { "Endurance Charges you gain and lose.", "Confirm a charge was lost in 4 seconds." },
	conditionEnemyDebilitated = { "Your Debilitate source.", "Confirm the enemy is debilitated." },
	conditionTotemsNotSummonedInPastTwoSeconds = { "A totem placed at the start.", "Confirm no totem was placed in 2 seconds." },
	conditionEnemyPacified = { "Your Pacify curse.", "Confirm the curse reached 60% of its duration." },
	multiplierWarcryPower = { "The monsters in a pack.", "Change it when you fight more monsters at once." },
	multiplierAffectedByWarcryBuffDuration = { "Your Warcry buff duration.", "Confirm the buff has not expired." },
	multiplierWoCExpiredDuration = { "Your Wave of Conviction duration.", "Confirm the wave was cast at the start." },
	inventionMineTrapPlacedDuration = { "Your trap or mine with Invention.", "Confirm you hold it until this age." },
	multiplierWitheredStackCountSelf = { "Wither reflected by Aspect of Arakaali.", "Confirm you keep channelling Wither." },
	multiplierManaBurnStacks = { "Mana Burn from your Tinctures.", "Confirm one activation from full Mana." },
	maniaDebuffsCount = { "Mania while affected by Glorious Madness.", "Confirm Madness is active." },
	multiplierDefiance = { "Defiance from losing Life to hits.", "Confirm you take these hits and survive." },
	multiplierEnemyAffectedByGraspingVines = { "Grasping Vines during a Life Flask.", "Confirm the Life Flask is active." },
	conditionCorruptingCryStages = { "Corrupting Cry on your Warcry.", "Confirm the Warcry use and range." },
	bloodsoakedBannerStages = { "Bloodsoaked Banner after building Valour.", "Confirm you build Valour, then plant." },
	goreblossomBlooms = { "Blooms from spending Life on Spells.", "Confirm you stay near the Blooms." },
	shardsConsumed = { "Steel Shards your attack consumes.", "Confirm you reload before each use." },
	steelWards = { "Steel Wards from Shattering Steel.", "Confirm you keep reloading shards." },
	stormRainActiveArrows = { "Arrows from Storm Rain of the Conduit.", "Confirm you keep attacking." },
	multiplierEnsnaredStackCount = { "Your Ensnaring Arrow hits.", "Confirm the target stays ensnared." },
	multiplierBarnacleStacks = { "Your Barnacle source.", "Confirm the enemy stays nearby." },
	HoarfrostStacks = { "Hoarfrost from your Freeze attempts.", "Confirm your hits reach the target." },
	multiplierSoulEater = { "Your Soul Eater source and nearby deaths.", "Confirm the Soul Eater grant is active." },
	multiplierMinionSoulEater = { "Your minion's Soul Eater.", "Confirm the minion's kills and buff." },
	witchhuntersPyreBurningDebuffs = { "Distinct burning effects you apply.", "Confirm they all cover the target." },
	conditionEnemyHallowingFlame = { "Hallowing Flame from your hits.", "Confirm that an ally of yours benefits." },
	multiplierEnemyHallowingFlame = { "Hallowing Flame from your hits.", "Confirm that an ally of yours benefits." },
}
-- Parametrised rule families, written out once per setting.
for _, entry in ipairs({ { "aspectOfLunarisLunarProtection", "Physical Damage" }, { "aspectOfLunarisLunarResistance", "Elemental Damage" } }) do
	rules[entry[1]] = { "Aspect of Lunaris stacks from taking " .. entry[2] .. ".", "Confirm you take this damage.", kind = "assisted" }
end
for id, pair in pairs(aspects) do
	for index, phase in ipairs(pair) do
		local other = pair[3 - index]
		rules[phase[1]] = { (id == "AspectOfTheCat" and "Aspect of the Cat" or "Aspect of the Avian") .. " grants " .. phase[2] .. ".",
			"Confirm the " .. phase[2] .. " window; this clears " .. other[2] .. "." }
	end
end
for _, storm in ipairs({ { "bladestormInBloodstorm", "Blood" }, { "bladestormInSandstorm", "Sand" } }) do
	rules[storm[1]] = { "Your Bladestorm creates a " .. storm[2] .. "storm.", "Confirm you stand in the " .. storm[2] .. "storm." }
end
for _, var in ipairs({ "conditionStunnedEnemyRecently", "conditionHitsAlwaysStun", "conditionEnemyStunned" }) do
	rules[var] = { "Your skill's Stun chance.", "Confirm the Stun." }
end
for _, entry in ipairs({ { "conditionFullEnergyShield", false }, { "conditionHaveEnergyShield", true } }) do
	local var, empty = unpack(entry)
	rules[var] = { empty and "A hit empties your Energy Shield." or "A hit removes some Energy Shield.", "Confirm this hit." }
end
for _, entry in ipairs({ { "MoltenShellDamageMitigated", false }, { "VaalMoltenShellDamageMitigated", true } }) do
	local var, vaal = unpack(entry)
	rules[var] = { "Damage absorbed by " .. (vaal and "Vaal Molten Shell" or "Molten Shell") .. ".", "Confirm a hit while the shield is active." }
end
for _, entry in ipairs({ { "conditionEnergyShieldRechargeRecently", 4 }, { "conditionEnergyShieldRechargePastTwoSec", 2 } }) do
	local var, recent = unpack(entry)
	rules[var] = { "A hit removes ES and recharge starts.", "Confirm recharge started in the last " .. recent .. " seconds." }
end
for _, entry in ipairs({ { "conditionStunnedRecently", false }, { "conditionStunnedWhileCastingRecently", true } }) do
	local var, casting = unpack(entry)
	rules[var] = { "Your chance to be stunned.", "Confirm you were stunned" .. (casting and " while casting" or "") .. " in 4 seconds." }
end
for _, target in ipairs({ 8, 12 }) do
	rules["conditionConsumed" .. target .. "SteelShardsRecently"] = { "Call of Steel and your shard-using attack.",
		"Confirm you used " .. target .. " shards in 4 seconds." }
end
for _, ailment in ipairs({
	{ "conditionIgnited", "Ignite" }, { "conditionChilled", "Chill" }, { "conditionFrozen", "Freeze" },
	{ "conditionShocked", "Shock" }, { "conditionScorched", "Scorch" }, { "conditionBrittle", "Brittle" }, { "conditionSapped", "Sap" },
}) do
	local var, name = unpack(ailment)
	rules[var] = { "Your ailment reflection and " .. name .. ".", "Confirm the " .. name .. " affects you." }
end
for _, fraction in ipairs({ { "BrandsInLastHalf", 0.5 }, { "BrandsInLastQuarter", 0.75 } }) do
	local var, threshold = unpack(fraction)
	rules[var] = { "Your Brand's duration.", "Confirm " .. threshold * 100 .. "% of it has elapsed." }
end
for _, var in ipairs({ "multiplierCurseExpiredOnEnemy", "multiplierCurseDurationExpiredOnEnemy" }) do
	rules[var] = { "Your curse's duration.", "Confirm the curse was not refreshed." }
end
for _, entry in ipairs({ { "multiplierChilledByYouSeconds", "Chill" }, { "multiplierFrozenByYouSeconds", "Freeze" } }) do
	local var, name = unpack(entry)
	rules[var] = { "Your own " .. name .. " hits.", "Confirm you keep applying " .. name .. "." }
end
for _, entry in ipairs({ { "cinderflameStacks", 10, false }, { "weepingBlackStacks", 5, true } }) do
	local var, cap, impaled = unpack(entry)
	rules[var] = { (impaled and "Tears of Rot" or "Cinders") .. " from your bow hits, up to " .. cap .. ".", "Confirm your hits reach the target." }
end
for _, var in ipairs({ "raiseSpectreBladeVortexBladeCount", "raiseSpectreKaomFireBeamTotemStage" }) do
	rules[var] = { "Your selected spectre's skill.", "Confirm the spectre keeps using it." }
end
for _, var in ipairs({ "configResonanceCount", "configUnholyResonanceCount" }) do
	rules[var] = { "Damage types of your supported skills.", "Confirm you alternate skills." }
end

-- Registration. Buildup and Windows publish split rules directly; the
-- registries define their pending evaluators with the matching text.
for _, var in ipairs({ "overrideSpiritInfusion", "overrideSpiritCharges", "multiplierGaleForce", "multiplierFragileRegrowth", "barkskinStacks",
	"aspectOfSolarisSunscaldStacks", "aspectOfLunarisLunarProtection", "aspectOfLunarisLunarResistance", "bannerValour" }) do
	model.RegisterRule(Buildup, var, rules[var][1], rules[var][2], rules[var].kind)
end
for _, var in ipairs({ "aspectOfTheAvianAviansMight", "aspectOfTheAvianAviansFlight", "aspectOfTheCatCatsStealth", "aspectOfTheCatCatsAgility",
	"frostShieldStages", "configSnipeStages", "voltaxicBurstSpellsQueued", "plagueBearerState", "bladestormInBloodstorm", "bladestormInSandstorm" }) do
	model.RegisterRule(Windows, var, rules[var][1], rules[var][2], rules[var].kind)
end
for _, entry in ipairs(pending) do
	local text = assert(rules[entry.var], "Missing rule text: " .. entry.var)
	entry.registry.Define({ var = entry.var, model = entry.model, kind = entry.kind, condition = text[1], confirmation = text[2], evaluate = entry.evaluate })
end

return M
