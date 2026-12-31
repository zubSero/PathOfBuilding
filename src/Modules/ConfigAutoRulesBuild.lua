-- Path of Building
--
-- Build-evidence rules for Auto-configure: Advanced, Guided, Quests, Ground,
-- Shrines, Choices, Minions, Position and Batch. Each family is a table on the
-- returned module; ConfigAutoScan runs their Detect passes and ConfigAutoInventory
-- reads their capabilities and rule text. Depends on ConfigAutoModel and
-- ConfigVisibility and ConfigAutoRulesCombat (Mechanics); popups live in ConfigAutoUI.
local model = require("Modules.ConfigAutoModel")
local policy = model.Policy
local visibility = require("Modules.ConfigVisibility")
local byName = model.optionsByName
local t_insert = table.insert
local mechanics = require("Modules.ConfigAutoRulesCombat").Mechanics
local M = { }

local skillEnabled = model.SkillEnabled

-- ============================================================================
-- Rule text: the long condition, confirmation and reason prose, keyed by the
-- setting var (or by the family for rules defined in a loop). Registration
-- below reads it at load, so it precedes the families.
-- ============================================================================
local text = {
	sigilOfPowerStages = {
		method = "Uses Sigil stages from your mana spent.",
	},
	resistancePenalty = {
		condition = "Uses PoB's estimated Act; confirm it.",
	},
	profaneGroundOccupant = {
		condition = "Needs a modifier explicitly making your Profane Ground affect you and allies.",
	},
	conditionEnemyChilledByYourHits = {
		condition = "Your own hits must Chill the enemy.",
	},
	shrineBuff = {
		confirmation = "Choose the buff you got; confirm it.",
	},
	bloodSandStance = {
		condition = "Needs a stance-switching skill.",
	},
	doomBlastSource = {
		condition = "Needs a Hex with Impending Doom.",
		confirmation = "Confirm what ends your curses.",
	},
	divineSentinel = {
		condition = "Needs Divine Sentinel on a Sentinel.",
		confirmation = "Confirm this aura reaches you.",
	},
	linkedSourceRate = {
		condition = "Needs Intuitive Link and a minion.",
		confirmation = "Confirm the minion you stay linked to.",
	},
	conditionEnemyBlinded = {
		condition = "Blind from a source or your hits.",
	},
	overrideBuffBlinded = {
		condition = "Needs a real Blind source.",
		confirmation = "Confirm clearing your Blind value.",
	},
	waitForMaxSeals = {
		condition = "Needs Unleash on your main skill.",
		confirmation = "Confirm how you cast with Unleash.",
	},
	repeatMode = {
		condition = "Needs a main skill that repeats.",
		confirmation = "Confirm full repeat cycles.",
	},
	ruthlessSupportMode = {
		condition = "Needs Ruthless on your main skill.",
		confirmation = "Confirm your attack rotation.",
	},
	bypassCooldown = {
		confirmation = "Confirm you can sustain the charges.",
	},
	darkPactSkeletonLife = {
		condition = "Uses your Skeleton's calculated Life.",
		confirmation = "Confirm which Skeleton you target.",
	},
	carrionGolemNearbyMinion = {
		condition = "Counts your other minions.",
	},
	raiseSpectreEnableBuffs = {
		condition = "Needs a spectre with a Buff or Aura.",
	},
	raiseSpidersSpiderCount = {
		condition = "Two Spiders per kill trigger.",
		confirmation = "Confirm your kills and corpses.",
	},
	ActiveBrands = {
		condition = "Counts your active Brands.",
	},
	conditionMoving = {
		condition = "PoB derives Moving from a real source.",
	},
	conditionStationary = {
		condition = "Main skill cast or channelled in place.",
	},
	multiplierNearbyAlly = {
		condition = "Counts your maintained minions.",
		confirmation = "Confirm these minions stay near you.",
	},
	multiplierNearbyCorpse = {
		condition = "Counts corpses your skill creates.",
		confirmation = "Confirm the corpses land nearby.",
	},
	multiplierLinkedTargets = {
		condition = "Needs a Link skill and a minion.",
		confirmation = "Confirm one linked minion.",
	},
	linkedTargetPosition = {
		condition = "Needs a Link skill and a target.",
		confirmation = "Confirm the Link and enemy position.",
	},
	conditionAtCloseRange = {
		condition = "Needs a melee Strike main skill.",
		confirmation = "Confirm you attack at close range.",
	},
	tornadoShotSecondaryHitChance = {
		condition = "Tornado Shot uses PoB's average.",
		confirmation = "Confirm PoB's average hit chance.",
	},
	incomingEvent = {
		confirmation = "Assumes regular enemy hits.",
	},
	conditionBeenSavageHitRecently = {
		condition = "A hit must take 15% of your Life.",
		confirmation = "Confirm such a hit happened recently.",
	},
	buffConflux = {
		condition = "Needs a timed Conflux source.",
	},
}

-- ============================================================================
-- Advanced: source-backed rules shared by the scanner and its UI inventory
-- ============================================================================
local Advanced = { capabilities = { }, neutralInputs = { } }
local function capability(names, kind, method)
	for name in names:gmatch("%S+") do
		Advanced.capabilities[name] = { kind = kind, method = method }
		Advanced.neutralInputs[name] = true
	end
end

Advanced.ailments = {
	{ name = "Chill", condition = "conditionEnemyChilled", magnitude = "conditionEnemyChilledEffect", recent = "conditionChilledEnemyRecently" },
	{ name = "Shock", condition = "conditionEnemyShocked", magnitude = "conditionShockEffect", recent = "conditionShockedEnemyRecently" },
	{ name = "Scorch", condition = "conditionEnemyScorched", magnitude = "conditionScorchedEffect" },
	{ name = "Brittle", condition = "conditionEnemyBrittle", magnitude = "conditionBrittleEffect" },
	{ name = "Sap", condition = "conditionEnemySapped", magnitude = "conditionSapEffect" },
}
for _, rule in ipairs(Advanced.ailments) do
	capability(rule.condition .. " " .. rule.magnitude .. (rule.recent and (" " .. rule.recent) or ""), "automatic",
		"Uses PoB's ailment estimate.")
end
capability("conditionEnemyFrozen conditionFrozenEnemyRecently", "automatic",
	"Uses PoB's freeze threshold.")
capability("multiplierPoisonOnEnemy", "automatic",
	"Uses PoB's expected poison stacks.")

-- ----------------------------------------------------------------------------
-- What you do at the moment your damage dealer attacks. PoB shows that moment.
-- ----------------------------------------------------------------------------
-- The skill you use yourself: your main skill, or the one that triggers it.
local function ownAttack(context)
	local main = context.mainSkill
	if not model.IsTriggered(main) then return main end
	local uuid = main.skillData.triggerSourceUUID
	for _, skill in ipairs(context.facts.Active()) do
		if uuid and skill ~= main and cacheSkillUUID(skill, context.env) == uuid then return skill end
	end
end
-- Exactly one of: stands, moves, teleports, or `free` to walk. `why` says so in a
-- clause. A teleport never counts as moving, and "while stationary" keeps working:
-- https://www.poewiki.net/wiki/Moving  https://www.poewiki.net/wiki/Stationary
-- (PoeDb has no page about either)
function Advanced.Stance(context)
	if context.stance then return context.stance end
	local main, stance = context.mainSkill, { }
	local flags, types, name = main.skillFlags, main.skillTypes, main.activeEffect.grantedEffect.name
	context.stance = stance
	if flags.totem or flags.trap or flags.mine then
		stance.free, stance.dealer = true, flags.totem and "Totems" or flags.trap and "Traps" or "Mines"
		stance.why = "your " .. stance.dealer .. " hit while you walk"
		return stance
	elseif main.minion or types[SkillType.CreatesMinion] then
		-- Minions that last only a few seconds keep you casting
		local out = context.env.player.output
		local limit, duration = out.ActiveMinionLimit or 0, out.Duration or 0
		-- Some skills summon more than one per cast. https://poedb.tw/us/Summon_Skeletons
		local perCast = 0
		for stat, value in pairs(context.facts.Stats(main)) do
			if stat:match("^number_of_%a+_%a+_to_summon$") then perCast = perCast + value end
		end
		local casting = model.IsDirect(main) and not types[SkillType.Instant] and duration > 0 and limit / math.max(1, perCast) / duration * (out.Time or 0) or 0
		if casting >= 0.5 then
			stance.skill, stance.name, stance.output = main, name, out
			stance.stands, stance.why = true, "you keep casting " .. name
			return stance
		end
		stance.free, stance.dealer = true, "minions"
		stance.why = casting >= 0.1 and string.format("you cast %s only about %.0f%% of the time", name, casting * 100) or "your minions fight while you walk"
		return stance
	end
	local skill = ownAttack(context)
	if not skill then
		stance.free, stance.why = true, name .. " is triggered, so you can walk while it hits"
		return stance
	end
	types = skill.skillTypes
	stance.skill, stance.name = skill, skill.activeEffect.grantedEffect.name
	local probe = context.facts.Probe(skill)
	stance.output = probe and probe.player.output or { }
	local description = (skill.activeEffect.grantedEffect.description or ""):lower()
	if types[SkillType.Movement] or types[SkillType.Travel] then
		if types[SkillType.Blink] or description:find("teleport", 1, true) then
			stance.teleports, stance.why = true, stance.name .. " teleports you, which does not count as moving"
		else
			stance.moves, stance.why = true, stance.name .. " moves you while you attack"
		end
	elseif context.env.player.modDB:GetCondition("Moving") then
		stance.moves, stance.why = true, "your build makes you count as moving"
	elseif types[SkillType.HasReservation] then
		stance.free, stance.why = true, stance.name .. " is always on, so you can walk"
	elseif not model.IsDirect(skill) or types[SkillType.Instant] or (stance.output.Time or 0) <= 0 then
		stance.free, stance.why = true, "you can walk while you use " .. stance.name
	else
		stance.stands, stance.why = true, "you stand still while you attack"
	end
	return stance
end

-- How far away the enemy is while you attack, in PoB's units. An area around you
-- only hits what is inside it, so you are never further away than its radius.
function Advanced.Distance(context)
	local stance, input, placeholder = Advanced.Stance(context), context.env.configInput, context.env.configPlaceholder
	local skill = stance.skill
	if skill and skill.skillFlags.melee then return input.meleeDistance or placeholder.meleeDistance or 0 end
	local distance = input.projectileDistance or placeholder.projectileDistance or 0
	-- The blades of Blade Vortex circle around you. https://poedb.tw/us/Blade_Vortex
	local radius = skill and (skill.skillTypes[SkillType.Nova] or skill.activeEffect.grantedEffect.id:match("^BladeVortex")) and stance.output.AreaOfEffectRadius or 0
	return radius > 0 and math.min(distance, radius) or distance
end
-- Does an area around you reach the enemy?
function Advanced.Reaches(context, radius) return radius >= Advanced.Distance(context) end
function Advanced.Radius(context, skill)
	local probe = context.probeSkill(skill)
	return probe and probe.player.output.AreaOfEffectRadius or 0
end

-- ----------------------------------------------------------------------------
-- Answers. Each is a table with `on` or `off`, the clause after "On because" or
-- "Off because", and optionally more: onMore, offMore, share, only, data.
-- ----------------------------------------------------------------------------
-- An effect that you start yourself counts when it covers at least half of the time.
local function covers(share, on, onMore, data)
	share = math.max(0, math.min(1, share))
	local about = { share = share * 100, data = data }
	if share >= 0.5 - 1e-6 then about.on, about.onMore = on, onMore
	else about.off, about.offMore = string.format("it is active only about %.0f%% of the time", share * 100), "Turn it on to see your damage while it is active." end
	return about
end
-- An effect that needs a skill which neither is your main skill nor triggers it
local function unused(use, name)
	if use.kind == "other" or use.kind == "triggered" and use.only then
		return { off = "it only works while you also use " .. use.only, offMore = "PoB calculates your damage while you use your main skill.", only = use.only }
	elseif use.kind == "triggered" then
		return { off = "PoB has no source for how often " .. name .. " is triggered" }
	end
end
-- An aura effect that starts once the enemy has been inside for `delay` seconds
local function held(context, skill, delay, on)
	local name, radius = skill.activeEffect.grantedEffect.name, Advanced.Radius(context, skill)
	if radius > 0 and not Advanced.Reaches(context, radius) then return { off = "your enemy is outside the area of " .. name } end
	local boss = context.pace.tier
	local life = boss and policy.BossTime(context.pace, context.env) or not boss and context.pace.killTime
	if not life then return { on = on } end
	local about = covers(1 - delay / life, on, "PoB assumes the enemy stays near you.", { life = life, boss = boss ~= nil })
	if about.off then
		about.off = boss and "the boss dies too soon" or "monsters die too soon"
		about.offMore = string.format("It starts after %g seconds, and %s in about %.1fs.", delay, boss and "the boss dies" or "monsters die", life)
	end
	return about
end
-- Turns an answer into a proposal. A setting that PoB turns on by default is turned off.
local function settle(context, var, source, answer, value, requires)
	if not answer then return end
	local on = answer.on ~= nil
	local default = not on and byName[var].type == "check" and byName[var].defaultState
	if default then value = false end
	context.suggest(var, source, not on and not default, nil, value, requires,
		on and policy.Scenario(answer.onMore or "You keep using this.") or nil, nil, nil, answer)
end

local function onFrostbolt(context, skill, enabled)
	local name = skill.activeEffect.grantedEffect.name
	if not enabled.Frostbolt then return { off = "you have no Frostbolt to cast it on" } end
	return unused(context.facts.Use(skill), name)
		or { on = "you cast " .. name .. " on your Frostbolts", onMore = "PoB assumes you cast Frostbolt first." }
end
-- A new relic has a random element. It joins the others, or renews the one of its own
-- element, so you can have all three. 25% chance per kill or per hit on a boss, at most
-- once per 0.3 seconds, for 5 seconds. As with charges, PoB counts the average number,
-- rounded, in the order of the Configuration tab.
-- https://poedb.tw/us/Summon_Elemental_Relic  https://poedb.tw/us/Unwavering_Crusade
local function relics(context, skill, order)
	local env, stats, probe = context.env, context.facts.Stats(skill), context.facts.Probe(skill)
	local chance = (stats["skill_triggered_by_nearby_allies_kill_or_hit_rare_unique_%_chance"] or 0) / 100
	local minion = env.minion and not env.minion.hostile and env.minion.output
	local tries = context.mapping and context.pace.killRate
		or minion and policy.HitRate(context, minion) * math.max(1, env.player.output.ActiveMinionLimit or 1) or policy.HitRate(context, env.player.output)
	local duration = probe and probe.player.output.Duration or 0
	if chance <= 0 or tries <= 0 or duration <= 0 then return { off = "PoB has no source for how often you get a relic" } end
	local rate = 1 / ((probe.player.output.Cooldown or 0) + 1 / (tries * chance))
	local average = 3 * policy.Share(rate / 3, duration)
	local data = { rate = rate, duration = duration, limit = 3 }
	local count = math.floor(average + 0.5)
	if order > count then
		return { off = string.format("you have about %.1f of the three relics at a time", average),
			offMore = count > 0 and string.format("Their element is random. PoB counts %s first.", count == 1 and "Anger" or "Anger and Hatred") or nil, data = data }
	end
	return { on = "you keep getting new relics", onMore = string.format("You have about %.1f of the three at a time. Their element is random.", average), data = data }
end
local function resummon(kind)
	return function() return { off = "you keep your " .. kind .. " alive instead of summoning them again" } end
end

-- Each entry names a real active skill or an applied support. `decide` answers for
-- this build; the question is what the Details popup shows.
local skillQuestions = {
	-- ConfigAutoRulesCombat decides when you plant a banner
	{ skills = { "Dread Banner", "War Banner", "Defiance Banner" }, var = "bannerPlanted", question = "Do you fight inside your banner?" },
	{ skills = { "Unbound Avatar" }, var = "Unbound", question = "Include the Unbound window?", decide = function(context)
		-- One Unbound Fury for each Elemental Ailment your hits inflict, at most one per
		-- 0.2s for each type. 100 of them make you Unbound for 15 seconds.
		-- https://poedb.tw/us/Unbound_Avatar
		if not context.facts.MainHit() then return { off = "only your own hits give Unbound Fury" } end
		local out, fury = context.env.player.output, 0
		for _, ailment in ipairs({ "Ignite", "Chill", "Freeze", "Shock", "Scorch", "Brittle", "Sap" }) do
			fury = fury + math.min(5, model.AilmentRate(context.env, out, policy.HitRate(context, out), ailment))
		end
		fury = fury * context.pace.fighting
		if fury <= 0 then return { off = "your hits inflict no Elemental Ailments" } end
		return covers(15 / (15 + 100 / fury), "your hits inflict enough Elemental Ailments", string.format("You become Unbound about every %.0fs.", 15 + 100 / fury),
			{ rate = fury, duration = 15 })
	end },
	{ skills = { "Embrace Madness" }, var = "embraceMadnessActive", question = "Do you activate Embrace Madness?", decide = function(context)
		-- It gives a random Touched Debuff every 2 seconds. You can end it after 9 seconds,
		-- with about 4 debuffs of 4 kinds. https://poedb.tw/us/Embrace_Madness
		settle(context, "touchedDebuffsCount", "Enabled source: Embrace Madness.", { on = "you end Embrace Madness before they pile up",
			onMore = "PoB assumes you use the skill again as soon as you can, about every 9 seconds." }, 1, { "embraceMadnessActive" })
		return { on = "you use Embrace Madness", onMore = "It stays until you use the skill again." }
	end },
	{ skills = { "Gluttony" }, var = "Disgorged", question = "Include Gluttony's Disgorge window?", decide = function(context, skill)
		-- 10 casts give Disgorge, for 4 seconds. https://poedb.tw/us/Gluttony (the duration is in PoB's skill data)
		local use = context.facts.Use(skill)
		if use.kind ~= "main" then return unused(use, skill.activeEffect.grantedEffect.name) end
		if use.rate <= 0 then return { off = "PoB has no cast rate for this skill" } end
		return covers(4 / (4 + 10 / use.rate), "you cast fast enough for it", string.format("You get it after every 10 casts, about %.1fs.", 10 / use.rate),
			{ rate = use.rate / 10, duration = 4 })
	end },
	-- PoB's tooltips for these two settings give 8 seconds, with a cooldown of 10 or 20
	{ skills = { "Summon Greater Harbinger of Time" }, var = "greaterHarbingerOfTimeSlipstream", question = "Are you in your Slipstream?", decide = function()
		return covers(8 / 10, "your Harbinger keeps creating it", "It lasts 8 seconds, every 10 seconds.", { duration = 8, rate = 1 / 10 })
	end },
	{ skills = { "Summon Harbinger of Time" }, var = "harbingerOfTimeSlipstream", question = "Are you in your Harbinger's Slipstream?", decide = function()
		return covers(8 / 20, "your Harbinger keeps creating it", nil, { duration = 8, rate = 1 / 20 })
	end },
	{ skills = { "Fresh Meat" }, var = "freshMeatBuffs", minion = true,
		question = "Are minions in the first 10% of their duration?", decide = function(context, skill)
		-- 10% of their duration, at most 10 seconds. https://poedb.tw/us/Fresh_Meat_Support
		local probe = context.facts.Probe(skill)
		local out = probe and probe.player.output or { }
		local duration = out.Duration or 0
		if skill.skillFlags.permanentMinion or duration <= 0 then return { off = "it ends a few seconds after you summon them" } end
		-- At the limit, each new minion replaces your oldest one, unless the skill refreshes one
		local rate, limit = context.facts.Use(skill).rate, math.max(1, out[skill.minion.minionData.limit or ""] or 1)
		local refreshes = (skill.activeEffect.grantedEffect.description or ""):find("refresh", 1, true)
		local life = rate > 0 and not refreshes and math.min(duration, limit / rate) or duration
		return covers(math.min(10, duration / 10) / life, "you keep summoning new minions", nil, { duration = math.min(10, duration / 10), limit = limit })
	end },
	-- They stay close to you and always target the enemies around you. https://poedb.tw/us/Meat_Shield_Support
	{ skills = { "Meat Shield" }, var = "meatShieldEnemyNearYou", minion = true, question = "Does your minion fight near you?", decide = function()
		return { on = "Meat Shield makes them attack enemies near you" }
	end },
	-- After 5 seconds in the aura. https://poedb.tw/us/Eldritch_Blasphemy_Support
	{ skills = { "Eldritch Blasphemy" }, var = "conditionEnemyMalignantMadness", question = "Is this enemy in Malignant Madness?", decide = function(context, skill)
		return held(context, skill, 5, "the enemy stays in your Eldritch Blasphemy aura")
	end },
	{ skills = { "Misty Reflection" }, var = "enemyHitMistyReflection", question = "Does Misty Reflection hit this enemy?", decide = function(context, skill)
		-- An enemy has to kill the copy, which lasts 3 seconds. The debuff lasts 4.
		-- https://poedb.tw/us/Misty_Reflection  https://poedb.tw/us/Taunt
		local pace, probe = context.pace, context.probeSkill(skill)
		if pace.tier then
			return { off = "an enemy has to kill your copy", offMore = "Some bosses can't be Taunted, so PoB can't count on them to attack it." }
		elseif not pace.killTime then
			return { off = "PoB can't calculate how fast you kill monsters" }
		end
		local cooldown = probe and probe.player.output.Cooldown or 6
		return covers(math.min(1, (pace.killTime + pace.travel) / cooldown) * math.min(1, 4 / pace.killTime) * policy.Share(pace.incoming, 3),
			"monsters kill your copy", "PoB assumes you use it at each pack.", { duration = 4, rate = 1 / cooldown })
	end },
	-- https://poedb.tw/us/Summon_Elemental_Relic
	{ skills = { "Summon Elemental Relic" }, var = "summonElementalRelicEnableAngerAura", question = "Is an Anger relic active near you?", decide = function(context, skill) return relics(context, skill, 1) end },
	{ skills = { "Summon Elemental Relic" }, var = "summonElementalRelicEnableHatredAura", question = "Is a Hatred relic active near you?", decide = function(context, skill) return relics(context, skill, 2) end },
	{ skills = { "Summon Elemental Relic" }, var = "summonElementalRelicEnableWrathAura", question = "Is a Wrath relic active near you?", decide = function(context, skill) return relics(context, skill, 3) end },
	-- Your attack hits trigger it, and it lasts 4 seconds. https://poedb.tw/us/Summon_Holy_Relic
	{ skills = { "Summon Holy Relic" }, var = "summonHolyRelicEnableHolyRelicBoon", question = "Is your Holy Relic's Boon on you?", decide = function(context)
		if not context.facts.MainHit() or not context.mainSkill.skillTypes[SkillType.Attack] then return { off = "only your own attack hits trigger it" } end
		local rate = policy.HitRate(context, context.env.player.output)
		return covers(4 * rate, "your attack hits keep triggering it", nil, { rate = rate, duration = 4 })
	end },
	{ skills = { "Raise Spectre" }, var = "conditionSummonedSpectreInPast8Sec", question = "Do you resummon a spectre every 8s?", decide = resummon("spectres") },
	{ skills = { "Raise Zombie" }, var = "conditionSummonedZombieInPast8Sec", question = "Do you resummon a zombie every 8s?", decide = resummon("zombies") },
	{ skills = { "Summon Reaper" }, var = "summonReaperConsumeRecently",
		question = "Does your Reaper consume a minion?", decide = function(context, _, _, otherMinion)
		-- PoeDb lists the skill without its numbers: https://poedb.tw/us/Summon_Reaper
		-- https://www.poewiki.net/wiki/Summon_Reaper gives the same as PoB's skill data.
		if not otherMinion then return { off = "you have no other minion that it can consume" } end
		local consume = context.env.data.skills.ReaperConsumeMinionForBuff
		local duration, cooldown = 6, consume and consume.levels[1].cooldown or 25
		return covers(duration / cooldown, "it consumes your other minions", nil, { duration = duration, rate = 1 / cooldown })
	end },
	-- Projectiles of you and your allies. https://poedb.tw/us/Flame_Wall
	{ skills = { "Flame Wall" }, var = "flameWallAddedDamage", projectile = true, question = "Do projectiles pass through Flame Wall?", decide = function()
		return { on = "your projectiles go through your Flame Wall", onMore = "PoB assumes you keep a Flame Wall in front of the enemy." }
	end },
	-- https://poedb.tw/us/Ice_Nova_of_Frostbolts  https://poedb.tw/us/Vortex_of_Projection
	{ skills = { "Ice Nova of Frostbolts" }, var = "iceNovaCastOnFrostbolt", question = "Do you cast Ice Nova on Frostbolts?", decide = onFrostbolt },
	{ skills = { "Vortex of Projection" }, var = "vortexCastOnFrostbolt", question = "Do you cast Vortex on your Frostbolts?", decide = onFrostbolt },
	-- https://poedb.tw/us/Bladefall  https://www.poewiki.net/wiki/Lingering_blade
	{ skills = { "Animate Weapon", "Animate Weapon of Ranged Arms" }, var = "animateWeaponLingeringBlade",
		question = "Do you animate your Lingering Blades?", decide = function(_, _, enabled)
		local source = enabled.Bladefall and "Bladefall" or enabled["Ethereal Knives"] and "Ethereal Knives"
		if not source then return { off = "no skill of yours leaves Lingering Blades" } end
		return { on = "you animate the blades that " .. source .. " leaves" }
	end },
	-- https://poedb.tw/us/Pride
	{ skills = { "Pride" }, var = "prideEffect", value = "MAX", question = "Does the enemy stay in Pride for 4s?", decide = function(context, skill)
		return held(context, skill, 4, "the enemy stays in your Pride aura")
	end },
	{ skills = { "Righteous Fire", "Scorching Ray" }, var = "enemyInRFOrScorchingRay",
		question = "Is the enemy in RF or Scorching Ray?", decide = function(context, skill)
		local name = skill.activeEffect.grantedEffect.name
		if name:match("^Righteous Fire") then
			if Advanced.Reaches(context, Advanced.Radius(context, skill)) then return { on = "the enemy is inside your Righteous Fire" } end
			return { off = "your enemy is outside your Righteous Fire" }
		end
		return unused(context.facts.Use(skill), name) or { on = "you keep the enemy in Scorching Ray" }
	end },
}
Advanced.skillQuestions = skillQuestions
for _, rule in ipairs(skillQuestions) do
	capability(rule.var, "assisted", "Verify an enabled " .. table.concat(rule.skills, " / ") .. " skill; confirm: "
		.. rule.question)
end
capability("channellingCycloneCheck", "automatic", "Detects self-used Cyclone.")
capability("useSiphoningCharges useChallengerCharges useBlitzCharges minionsUsePowerCharges minionsUseFrenzyCharges minionsUseEnduranceCharges buffHerEmbrace "
	.. "buffDivinity conditionChampionIntimidate conditionInsane changedStance linkedToMinion", "assisted",
	"Needs a source; confirm the window.")
capability("touchedDebuffsCount", "assisted", "Debuffs when you end Embrace Madness in time.")
capability("intensifyIntensity", "assisted", "Average from your cast rate and movement.")
capability("OverloadedIntensity", "assisted", "Average from the Intensity you lose.")
capability("multiplierWitheredStackCount", "assisted", "Stacks from your Wither sources.")
capability("sigilOfPowerStages", "assisted", text.sigilOfPowerStages.method)
capability("conditionSacrificeMinion conditionBleeding conditionPoisoned multiplierPoisonOnSelf", "assisted", "Needs the exact source; confirm use.")

-- Low and full Life of the player. Never both.
function Advanced.Life(context)
	local env, out, db = context.env, context.env.player.output, context.env.player.modDB
	local life, lowest = out.Life or 0, out.LowLifePercentage or 50
	local low = db:GetCondition("LowLife")
	if life <= 0 then return end
	if not low then
		if out.ChaosInoculation then
			context.decline("conditionLowLife", "Chaos Inoculation keeps you on full Life")
		elseif db:GetCondition("AffectedByPetrifiedBlood") then
			-- Only a Flask can raise your Life above half. https://poedb.tw/us/Petrified_Blood
			local flask = model.ActiveFlasks(env, true)[1]
			if flask then
				context.decline("conditionLowLife", "your Life Flask lifts you above half Life",
					"Petrified Blood keeps you on low Life when you don't use a Life Flask.", "Enabled source: Petrified Blood.")
			else
				low = true
				context.suggest("conditionLowLife", "Enabled source: Petrified Blood.", false, "Low Life from Petrified Blood", nil, nil,
					policy.Scenario("You use no Life Flask."), nil, nil,
					{ on = "Petrified Blood keeps you there", onMore = "Only a Life Flask can raise your Life above half." })
			end
		else
			local free = 100 * (out.LifeUnreserved or life) / life
			context.decline("conditionLowLife", string.format("you have %.0f%% of your Life free", free),
				string.format("Low Life starts at %g%% of your maximum Life.", lowest))
		end
	end
	if db:GetCondition("FullLife") then return end
	local name = context.mainSkill.activeEffect.grantedEffect.name
	local reserved = 100 * (1 - (out.LifeUnreserved or life) / life)
	if low then
		context.decline("conditionFullLife", "you are on low Life")
	elseif reserved > 100 - (out.FullLifePercentage or 100) then
		context.decline("conditionFullLife", string.format("you reserve %.0f%% of your Life", reserved), "Reserved Life doesn't count, so you can't reach full Life.")
	elseif math.max(out.LifeCost or 0, out.LifePerSecondCost or 0) > 0 and skillEnabled(context.mainSkill) then
		context.decline("conditionFullLife", name .. " costs Life")
	elseif (out.NetLifeRegen or 0) < 0 then
		context.decline("conditionFullLife", "you lose Life over time")
	else
		local hit, shield = context.facts.SingleHit(env), context.facts.Shield()
		if hit and hit.esLost > 0 and shield.loss > shield.gain then
			context.decline("conditionFullLife", string.format("hits empty your Energy Shield in about %.0fs", math.max(1, shield.amount / (shield.loss - shield.gain))),
				"After that they take part of your Life.")
		elseif hit and life - hit.lifeLost >= life * (out.FullLifePercentage or 100) / 100 then
			context.suggest("conditionFullLife", "The enemy hit that PoB calculates with takes no Life.", false, nil, nil, nil,
				policy.Scenario("Your Energy Shield takes the hits."), nil, nil, { on = "your Energy Shield takes the hits" })
		else
			context.decline("conditionFullLife", "enemy hits take part of your Life")
		end
	end
end

-- Stacks that build up while you stand in the Sigil. https://poedb.tw/us/Sigil_of_Power
local function sigilOfPower(context, active)
	local out, pace = context.env.player.output, context.pace
	local stats = calcLib.buildSkillInstanceStats(active.activeEffect, active.activeEffect.grantedEffect)
	local threshold, cap = stats.base_circle_of_power_mana_spend_per_upgrade or 0, stats.circle_of_power_max_stages or 0
	local probe = context.probeSkill(active)
	local duration, cooldown = probe and probe.player.output.Duration or 0, probe and probe.player.output.Cooldown or 0
	local spending = (out.ManaPerSecondCost or 0) * policy.Activity(context, out)
	if threshold <= 0 or cap <= 0 or duration <= 0 then return end
	local reason = string.format("Enabled Sigil of Power: %g mana per new stage, maximum %g.\nMain skill spends %.2f mana/s.", threshold, cap, spending)
	local function off(clause, more, extra) context.decline("sigilOfPowerStages", clause, more, reason, extra) end
	if context.env.player.modDB:Flag(nil, "EnergyShieldProtectsMana") then return off("your Energy Shield may pay the Mana cost") end
	if spending <= 0 then return off("your main skill spends no Mana") end
	if Advanced.Stance(context).moves then return off(Advanced.Stance(context).name .. " moves you out of its area") end
	-- In maps you place one at each pack, as often as its cooldown allows
	local window = math.min(duration, pace.killTime or duration)
	local share = cooldown <= 0 and 1 or math.min(1, (pace.killTime and pace.killTime + pace.travel or duration) / cooldown)
	if share < 0.5 then return off(string.format("you have it at only %.0f%% of the packs", share * 100), "Its cooldown is longer than your time per pack.", { share = share * 100 }) end
	-- At least 1 second between stages
	local interval, total = math.max(1, threshold / spending), 0
	for stage = 1, cap do total = total + math.max(0, window - (stage - 1) * interval) / window end
	local count = math.max(1, math.floor(total + 0.5))
	local assumption = policy.Scenario("You stand in your Sigil while you attack.")
	assumption.calculation = { average = total, retained = count, unit = "stages" }
	context.suggest("sigilOfPowerStages", reason, false, "Sigil of Power stages: " .. count, count, nil, assumption, nil, nil,
		{ on = "the Mana you spend builds them up", onMore = "PoB assumes you stand in your Sigil while you attack.", share = share * 100,
			data = { rate = 1 / interval, limit = cap, duration = duration } })
end

function Advanced.Detect(context)
	local env, emit, facts = context.env, context.suggest, context.facts
	local actor = env.minion or env.player
	local output, skill = actor.output, actor.mainSkill
	local ownerOutput = env.player.output
	local mainEnabled = skillEnabled(context.mainSkill)
	local rate = mainEnabled and policy.HitRate(context, output) or 0
	Advanced.Stance(context)
	local name = context.mainSkill.activeEffect.grantedEffect.name .. (env.minion and " minion" or "")
	local selfHit = context.selfHit and not env.minion
	local seconds = policy.FightSeconds(context)
	-- What an effect that depends on chance needs is PoB's own rule, policy.Refresh
	local function kept(perSecond, duration, on, onMore, known, often)
		local assumption = policy.Refresh(context.settings, perSecond, duration, seconds, known)
		local share = assumption.uptime
		local about = { share = share * 100, data = { rate = perSecond, duration = duration ~= math.huge and duration or nil } }
		if assumption.automatic then about.on, about.onMore = policy.Wording(share, on, often or on), onMore
		else
			about.off = perSecond <= 0 and "your hits never give it" or string.format("it is active only about %.0f%% of the time", share * 100)
			about.offMore = "Turn it on to see your damage while it is active."
		end
		return assumption, about
	end
	-- A chilling area left by a travel skill only covers the target while that
	-- skill is reused before its ground expires. When such a skill alone accounts
	-- for the independent source, its use rate decides instead.
	local travel = { }
	for _, active in ipairs(env.player.activeSkillList) do
		if skillEnabled(active) and active.skillTypes[SkillType.Travel] then travel[active.activeEffect.grantedEffect.name] = active end
	end
	local function travelSource(ailment, guaranteed)
		local best, source = 0, nil
		for _, value in ipairs(env.player.modDB:Tabulate("BASE", nil, ailment .. "Override")) do
			local active = travel[value.mod.source]
			if active and value.value > best then best, source = value.value, active end
		end
		if source and best * calcLib.mod(env.enemy.modDB, nil, "Self" .. ailment .. "Effect") >= guaranteed then
			local probe = context.probeSkill(source)
			local out = probe and probe.player.output or { }
			local interval = out.Cooldown or out.Time or 0
			local assumption, about = kept(interval > 0 and 1 / interval or 0, out.Duration or 0, "you keep using " .. source.activeEffect.grantedEffect.name, nil,
				interval > 0 and math.min(1, (out.Duration or 0) / interval) or nil)
			assumption.area = true
			return source.activeEffect.grantedEffect.name, assumption, about, interval > 0 and 1 / interval or 0
		end
	end
	-- Your main skill, and the skills it works together with, such as the Cyclone that triggers it
	local hitters = { }
	if mainEnabled and skill.skillFlags.hit then hitters[1] = { output = output, hits = rate, own = selfHit, name = name } end
	for _, hitter in ipairs(context.Hitters and context.Hitters() or { }) do
		if hitter.link then
			table.insert(hitters, { output = hitter.output, hits = hitter.hits, own = true, name = hitter.skill.activeEffect.grantedEffect.name, link = true })
		end
	end
	local function strongest(measure)
		local best
		for _, hitter in ipairs(hitters) do
			local result = hitter.hits > 0 and measure(hitter)
			if result then
				result.hitter = hitter
				local always, before = result.assumption.automatic, best and best.assumption.automatic
				if not best or always and not before or always == before and result.estimate > best.estimate then best = result end
			end
		end
		return best
	end
	for _, rule in ipairs(Advanced.ailments) do
		local ailment = rule.name
		if not model.AilmentImmune(env, ailment) then
			local guaranteed = math.max(ownerOutput[ailment .. "IndependentSourceEffect"] or 0, output[ailment .. "IndependentSourceEffect"] or 0)
			-- The hit estimate only counts when a skill actually lands hits;
			-- a disabled, non-hitting or idle skill leaves the independent source alone.
			local best = strongest(function(hitter)
				local out, rate = hitter.output, hitter.hits
				local estimate = out[ailment .. "HitEffectEstimate"] or 0
				local chance = out[ailment .. "Chance"] or (ailment == "Chill" and estimate > 0 and 100 or 0)
				local critOnly = (out[ailment .. "EstimateUsesCrit"] or 0) > 0
				if critOnly then chance = math.min(chance, out.CritChance or 0) end
				if estimate <= 0 or chance <= 0 then return end
				local duration = out[ailment .. "Duration"] or 0
				local assumption, about = kept(chance / 100 * rate, duration, "your hits keep it up", nil,
					policy.EveryHit(chance, rate, duration), "your hits apply it often enough")
				-- The card names the skill
				if hitter.link then
					about.source, about.hitter, about.on = hitter.name, hitter.name, nil
					assumption.hitRate = rate
				end
				return { estimate = estimate, frequency = chance / 100 * rate, critOnly = critOnly, assumption = assumption, about = about }
			end)
			local estimate = best and best.estimate or 0
			-- What your build always applies still counts when your hits come too late
			local usesEstimate = estimate > guaranteed and (guaranteed == 0 or best.assumption.automatic
				and not (context.mapping and not policy.Enough(context.settings, (policy.MonsterShare(context.pace, best.frequency, best.assumption.hitRate)))))
			local magnitude = usesEstimate and estimate or guaranteed
			if magnitude > 0 then
				local assumption, about
				if usesEstimate then assumption, about = best.assumption, best.about end
				local reason = guaranteed > 0 and ("Your build applies " .. ailment .. " of at least " .. guaranteed .. "% to the enemy.") or ""
				local travelName, travelRate
				if not usesEstimate then travelName, assumption, about, travelRate = travelSource(ailment, guaranteed) end
				if travelName then
					reason = reason .. " It comes from " .. travelName .. ", which you use again before its area is gone."
					about = about or { }
					about.source = travelName
				end
				local frequent = not assumption or assumption.automatic
				if usesEstimate then
					-- The combined estimate uses the best hand. Read its hit and
					-- threshold together instead of combining the inputs separately.
					local key, output, critOnly = ailment .. "HitEffectEstimate", best.hitter.output, best.critOnly
					local hand = output.MainHand and output.MainHand[key] == estimate and output.MainHand
						or output.OffHand and output.OffHand[key] == estimate and output.OffHand or output
					assumption.calculation = {
						damage = hand[ailment .. "EstimateDamage"], threshold = hand[ailment .. "EstimateThreshold"],
						unclamped = hand[ailment .. "EstimateBeforeLimits"], effect = estimate, critOnly = critOnly,
					}
					reason = reason .. (guaranteed > 0 and "\n" or "") .. (best.hitter.link and "Skill: " or "Main damage source: ") .. best.hitter.name .. ". PoB estimates " .. estimate .. "% "
						.. ailment:lower()
						.. " from your damage and its threshold."
						.. (guaranteed > 0 and " This exceeds the independent source." or "")
				end
				reason = reason .. "\nActual uptime can vary."
				if not assumption and env.enemy.modDB:GetCondition(rule.condition:match("^conditionEnemy(.+)$")) then
					-- PoB already applies the state and this effect itself (Skitterbots);
					-- the checkbox would only go stale when the source is removed.
					for _, var in ipairs({ rule.condition, rule.magnitude }) do
						if context.derived and not context.derived[var] then context.derived[var] = reason end
					end
				else
					-- Each setting gets its own copy: the scan may turn one of them off
					context.propose({ var = rule.condition, reason = reason, review = not frequent, assumption = assumption,
						label = "Enemy " .. ailment:lower() .. " from your build", about = about and copyTable(about) or nil })
					emit(rule.magnitude, reason, not frequent, ailment .. " effect: " .. magnitude .. "%", magnitude, { rule.condition }, assumption,
						nil, nil, about and copyTable(about) or nil)
				end
				if rule.recent and best and best.hitter.own then
					local assumption = policy.Rate(context.settings, best.frequency, math.min(seconds, 4))
					emit(rule.recent, reason .. "\nNeeds an application within 4s.", not assumption.automatic,
						"Recently applied " .. ailment .. " with " .. (best.hitter.link and best.hitter.name or "your main skill"), nil, nil, assumption)
				elseif rule.recent and travelName then
					local assumption = policy.Rate(context.settings, travelRate, math.min(seconds, 4))
					emit(rule.recent, reason .. "\nNeeds an application within 4s.", not assumption.automatic,
						"Recently applied " .. ailment .. " with " .. travelName, nil, nil, assumption, nil, nil,
						assumption.automatic and { on = "you keep using " .. travelName } or nil)
				end
			end
		end
	end
	-- PoB only estimates these during a scan, and 0 means below the game's minimum.
	-- https://poedb.tw/us/Shock  https://poedb.tw/us/Freeze
	context.tooWeak = {
		conditionEnemyFrozen = rate > 0 and output.FreezeCanApply == 0 and (output.FreezeChance or 0) > 0,
		conditionEnemyShocked = rate > 0 and output.ShockHitEffectEstimate == 0 and (output.ShockChance or 0) > 0,
	}
	for var, verb in pairs({ conditionEnemyFrozen = "Freeze", conditionEnemyShocked = "Shock" }) do
		if context.tooWeak[var] and not (context.found[var] and context.found[var].selected) then
			context.decline(var, "your hits are too small to " .. verb .. " this enemy",
				"How long a Freeze lasts and how strong a Shock is depends on your damage against the enemy's Life.")
		end
	end
	local freeze = not env.enemy.modDB:Flag(nil, "FreezeImmune", "ElementalAilmentImmune") and strongest(function(hitter)
		local out, rate = hitter.output, hitter.hits
		if (out.FreezeCanApply or 0) <= 0 or (out.FreezeChance or 0) <= 0 then return end
		local frequency = out.FreezeChance / 100 * rate * out.FreezeCanApply
		local assumption, about = kept(frequency, 0.3, "your hits keep freezing it", nil, policy.EveryHit(out.FreezeChance, rate, 0.3), "your hits Freeze it often enough")
		if hitter.link then
			about.source, about.hitter, about.on = hitter.name, hitter.name, nil
			assumption.hitRate = rate
		end
		return { estimate = assumption.uptime, frequency = frequency, assumption = assumption, about = about }
	end)
	if freeze then
		local reason, assumption = freeze.hitter.name .. " can freeze for at least 0.3s.", freeze.assumption
		emit("conditionEnemyFrozen", reason, not assumption.automatic, "Enemy frozen by your main damage source", nil, nil, assumption, nil, nil, freeze.about)
		if freeze.hitter.own then
			local assumption = policy.Rate(context.settings, freeze.frequency, math.min(seconds, 4))
			emit("conditionFrozenEnemyRecently", reason, not assumption.automatic, "Recently froze an enemy with your main skill", nil, nil, assumption)
		end
	end
	local function poisonCount(out)
		local duration = out.PoisonDuration or 0
		if duration <= 0 then return 0 end
		return (out.PoisonStacks or 0) * math.min(1, seconds / duration) * policy.Activity(context, out, "hit")
	end
	local poisonStacks = poisonCount(output)
	if mainEnabled and skill.skillFlags.hit and poisonStacks >= 1 and (output.PoisonChance or 0) > 0
		and (output.PoisonDPS or 0) > 0 and (output.PoisonDuration or 0) > 0 then
		local amount = math.floor(poisonStacks)
		local reason = "PoB calculates " .. string.format("%.2f", poisonStacks) .. " expected poison stacks for " .. name
			.. ".\nRounded down; assumes continued use."
		-- PoB has no hit rate for a skill that shows its average hit
		if skill.skillData.showAverage then
			context.decline("conditionEnemyPoisoned", "PoB has no hit rate for " .. name, nil, reason)
		else
			local window = math.min(seconds, output.PoisonDuration)
			local assumption, about = kept(poisonStacks / window, window, "your hits keep it Poisoned", nil, nil, "your hits Poison it often enough")
			emit("conditionEnemyPoisoned", reason, not assumption.automatic, "Enemy poisoned by your main damage source", nil, nil, assumption, nil, nil, about)
			if assumption.automatic then
				emit("multiplierPoisonOnEnemy", reason, false, "Poison stacks from your main source: " .. amount, amount, { "conditionEnemyPoisoned" },
					policy.Scenario("Keep using your Poison skill."), nil, nil, { on = about.on, onMore = "PoB assumes you keep hitting." })
			else
				context.decline("multiplierPoisonOnEnemy", about.off, about.offMore, reason, { share = about.share })
			end
		end
	end
	if rate > 0 and skill.skillFlags.hit and (output.PoisonChance or 0) > 0 and poisonStacks < 1 and not model.AilmentImmune(env, "Poison") then
		local off = (output.PoisonDPS or 0) <= 0 and "your hits don't deal damage that can Poison"
			or string.format("your hits keep only %.1f Poisons on the enemy on average", poisonStacks)
		context.decline("conditionEnemyPoisoned", off)
		context.decline("multiplierPoisonOnEnemy", off)
	end
	Advanced.Life(context)

	local enabled, otherMinion = { }, false
	for _, active in ipairs(env.player.activeSkillList) do
		if skillEnabled(active) then
			local effect = active.activeEffect.grantedEffect
			enabled[effect.name] = active
			if active.minion and not effect.name:match("^Summon Reaper") then otherMinion = true end
		end
	end
	for _, active in ipairs(env.player.activeSkillList) do
		if skillEnabled(active) then
			local sourceName, use = active.activeEffect.grantedEffect.name, facts.Use(active)
			local source = "Enabled source: " .. sourceName .. "."
			local applied = { [sourceName] = true }
			for _, effect in ipairs(active.effectList) do applied[effect.grantedEffect.name] = true end
			for _, rule in ipairs(skillQuestions) do
				local matched = false
				for _, candidate in ipairs(rule.skills) do
					if applied[candidate] or sourceName:sub(1, #candidate + 4) == candidate .. " of " then matched = true end
				end
				if matched and rule.decide and (not rule.minion or active.minion)
					and (not rule.projectile or context.mainSkill.skillTypes[SkillType.Projectile]) then
					settle(context, rule.var, source, rule.decide(context, active, enabled, otherMinion), rule.value)
				end
			end
			if sourceName:match("^Cyclone") and not active.skillFlags.totem and not active.skillFlags.trap and not active.skillFlags.mine then
				if policy.Activity(context, ownerOutput) > 0 then
					settle(context, "channellingCycloneCheck", "Enabled skill: " .. sourceName .. ".", use.kind ~= "main" and use.kind ~= "linked"
						and { off = "it only works while you also use " .. sourceName, offMore = "PoB calculates your damage while you use your main skill.", only = sourceName } or { on = use.kind == "main" and "it is your main skill" or sourceName .. " triggers your main skill", onMore = "PoB assumes you keep channelling." })
				end
			end
			if sourceName == "Unhinge" then
				-- You are Sane until you use the skill. https://poedb.tw/us/Unhinge
				settle(context, "conditionInsane", source, { off = "you are Sane until you use Unhinge",
					offMore = "Sane, you take less damage. Insane, you have more Critical Strike Chance. Turn it on if you use Unhinge." })
			end
			if sourceName == "Blood and Sand" or sourceName == "Flesh and Stone" then
				-- https://poedb.tw/us/Blood_and_Sand
				local probe = context.probeSkill(active)
				local cooldown = probe and probe.player.output.Cooldown or 0
				settle(context, "changedStance", source, covers(cooldown > 0 and policy.recentWindow / cooldown or 0, "you can change stance with " .. sourceName,
					string.format("Its cooldown is %.1fs. PoB assumes you keep changing.", cooldown), { rate = cooldown > 0 and 1 / cooldown or nil, duration = policy.recentWindow }))
			end
			if sourceName:match(" Link$") and env.player.modDB:Flag(nil, "Condition:CanLinkToMinions") and otherMinion then
				settle(context, "linkedToMinion", source, { on = "you link your minion", onMore = "PoB assumes you keep using " .. sourceName .. "." })
			end
			if sourceName == "Wither" then
				-- https://poedb.tw/us/Wither  https://poedb.tw/us/Withered
				local probe = facts.Probe(active)
				local out = probe and probe.player.output or { }
				local rate = (out.Speed or 0) * (active.skillFlags.totem and 1 or policy.Activity(context, out))
				local count = math.min(15, math.floor(rate * (out.Duration or 0) + 0.5))
				local off = not active.skillFlags.totem and unused(use, sourceName)
				if off then
					settle(context, "multiplierWitheredStackCount", source, off, math.max(1, count))
				elseif count > 0 then
					settle(context, "multiplierWitheredStackCount", string.format("Enabled Wither: %.2f applications/s, %.2fs duration, maximum 15.", rate, out.Duration or 0),
						{ on = active.skillFlags.totem and "your Totem keeps casting Wither" or "you keep channelling Wither",
							data = { rate = rate, duration = out.Duration, limit = 15 } }, count)
				end
			end
			if sourceName == "Sigil of Power" then sigilOfPower(context, active) end
			-- Support Gems with an effect of their own
			if applied.Predator and active.minion then
				-- Signal Prey lasts 8 seconds. https://poedb.tw/us/Predator_Support
				settle(context, "deathmarkDeathmarkActive", source, context.mapping
					and { off = "you rarely mark a pack in maps", offMore = "Turn it on if you use Signal Prey while mapping." }
					or { on = "you use Signal Prey on the boss" })
			end
			if applied["Close Combat"] then
				-- 2 seconds, on hit. https://poedb.tw/us/Close_Combat_Support
				local assumption, about = kept(use.hits or 0, 2, "your hits with " .. sourceName .. " keep it up", nil, policy.EveryHit(100, use.hits or 0, 2),
					"your hits with " .. sourceName .. " give it often enough")
				about = unused(use, sourceName) or about
				emit("closeCombatCombatRush", source, about.on == nil, nil, nil, nil, assumption, nil, nil, about)
			end
			if applied.Innervate then
				-- 8 seconds, for killing a Shocked enemy with this skill. https://poedb.tw/us/Innervate_Support
				local killRate = active == context.mainSkill and policy.KillRate(context, "player") or 0
				local shock = killRate > 0 and model.AilmentRate(env, ownerOutput, 1, "Shock") or 0
				local assumption, about = kept(killRate * shock, 8, "you kill Shocked enemies with " .. sourceName)
				if not context.mapping then about = { off = "it needs a kill, and a boss fight has none" }
				else about = unused(use, sourceName) or about end
				emit("innervateInnervation", source, about.on == nil, nil, nil, nil, assumption, nil, nil, about)
			end
		end
	end
	local main = context.mainSkill
	local mainOutput = ownerOutput
	local activity = policy.Activity(context, mainOutput)
	local selfCast = mainEnabled and activity > 0 and not main.skillData.triggered and not main.skillFlags.totem and not main.skillFlags.trap
		and not main.skillFlags.mine and not main.minion
	if main.skillModList:Flag(nil, "Condition:CanGainConvergence") then
		-- 4 seconds, at most once every 8. https://poedb.tw/us/Convergence
		local hits = selfHit and rate or 0
		settle(context, "conditionConvergence", "Convergence from hitting a Unique enemy.", context.mapping and { off = "it needs a hit on a Unique enemy" }
			or hits <= 0 and { off = "only your own hits give it" }
			or covers(4 / math.max(8, 1 / hits), "you hit a Unique enemy", "It lasts 4 seconds, every 8 seconds.", { duration = 4, rate = math.min(1 / 8, hits) }))
	end
	if selfCast and main.skillTypes[SkillType.GainsIntensity] then
		-- Repeats are not counted, as no source confirms that they grant Intensity.
		local casts = (mainOutput.Speed or 0) / math.max(1, mainOutput.Repeats or 1) * activity
		local cap = main.skillModList:Sum("BASE", main.skillCfg, "Multiplier:IntensityLimit")
		local loss = 0
		for _, line in ipairs(context.lines) do
			local interval = tonumber(model.NormalizeLine(line.text):match("^spells which have gained intensity recently lose 1 intensity every ([%d%.]+) seconds$"))
			if interval and interval > 0 then loss = loss + 1 / interval end
		end
		local function stacks(var, name, average, maximum, reason, rate)
			local amount = math.min(maximum, math.floor(average + 0.5))
			local assumption = policy.Scenario(context.mapping and "You lose Intensity while travelling between packs." or "You stand still while casting.",
				not context.mapping and "PoB assumes you stand still while you attack." or nil)
			assumption.calculation = { average = average, retained = amount, minimum = 0, rate = rate, unit = name }
			emit(var, reason .. string.format("\nAbout %.1f on average, maximum %d.", average, maximum), amount < 1,
				name .. ": " .. math.max(1, amount), math.max(1, amount), nil, assumption, nil, nil,
				{ on = amount >= 1 and "you keep casting" or nil, off = amount < 1 and string.format("you keep only %.1f on average", average) or nil,
					onMore = context.mapping and "You lose Intensity while travelling between packs." or nil, data = { rate = rate, limit = maximum } })
		end
		if casts > 0 and cap > 0 then
			local average, lost = policy.Intensity(casts, loss, cap, context.pace)
			stacks("intensifyIntensity", "Intensity", average, cap, string.format("One Intensity per cast, %.1f casts per second.", casts)
				.. (loss > 0 and string.format("\nYou lose %g per second while casting.", loss) or ""), casts)
			for _, effect in ipairs(main.effectList) do
				if effect.grantedEffect.id == "SupportOverloadedIntensity" and lost > 0 then
					-- https://poedb.tw/us/Overloaded_Intensity_Support
					local stats = calcLib.buildSkillInstanceStats(effect, effect.grantedEffect)
					local duration = (stats.gain_overloaded_intensity_for_x_ms_after_losing_6_intensity or 0) / 1000
					local _, charges = policy.Charges(lost / 6, duration, 3, context.pace)
					stacks("OverloadedIntensity", "Overloaded Intensity", charges.average, 3,
						string.format("One stack for %gs after losing 6 Intensity. You lose about %.1f Intensity per second.", duration, lost), lost / 6)
				end
			end
		end
	end
	local triggers = { }
	for _, line in ipairs(context.lines) do
		local trigger = modLib.parseModTrigger(model.NormalizeLine(line.text), line.mods)
		if trigger then
			trigger.source = line.source .. "\n" .. line.text
			t_insert(triggers, trigger)
		end
	end
	local bleed = context.facts.SelfBleed()
	if bleed then
		local assumption = policy.Refresh(context.settings, bleed.rate, bleed.duration, context.seconds)
		assumption.effectRefresh = nil
		local share = 100 * assumption.uptime
		emit("conditionBleeding", bleed.reason, not assumption.automatic, "Bleeding", nil, nil, assumption, nil, nil,
			{ on = assumption.automatic and "the attacks that hit you make you Bleed" or nil, off = not assumption.automatic and "the attacks that hit you don't do it often enough" or nil,
				share = share, data = { rate = bleed.rate, duration = bleed.duration } })
	end
	local ownRate = context.selfHit and policy.HitRate(context, mainOutput) or 0
	for _, trigger in ipairs(triggers) do
		local kind, share = trigger.name, (trigger.chance or 100) / 100
		-- `duration` is how long it lasts, `perSecond` how often you gain it
		local function gain(var, perSecond, duration, on, onMore)
			local assumption, about = kept(perSecond, duration, on, onMore)
			emit(var, trigger.source, not assumption.automatic, nil, nil, nil, assumption, nil, nil, about)
			return assumption.automatic
		end
		-- PoB counts the maximum of these charges, so enter the average when that is lower
		local function charges(use, override, perSecond, duration, cap, onMore)
			if perSecond <= 0 then return end
			if (cap or 0) <= 0 then return context.decline(use, "your maximum is 0", nil, trigger.source) end
			local amount, assumption = policy.Charges(perSecond, duration, cap, context.pace)
			assumption.calculation = { rate = perSecond, duration = duration, average = assumption.average, retained = amount, minimum = 0, shares = assumption.shares }
			local about = { onMore = amount >= 1 and onMore or nil, data = { rate = perSecond, duration = duration, limit = cap },
				on = amount >= 1 and string.format("you keep about %d", amount) or nil, off = amount < 1 and string.format("you keep only %.1f on average", assumption.average) or nil }
			emit(use, trigger.source, amount < 1, nil, nil, nil, assumption, nil, nil, about)
			if amount >= 1 and amount < cap then emit(override, trigger.source, false, nil, amount, { use }, assumption, nil, nil, copyTable(about)) end
		end
		local minions = env.minion and env.minion.output or { }
		local function minionCharges(perSecond, duration, onMore)
			charges("minionsUse" .. trigger.charge .. "Charges", "minionsOverride" .. trigger.charge .. "Charges", perSecond, duration,
				minions[trigger.charge .. "ChargesMax"] or data.characterConstants["max_" .. trigger.charge:lower() .. "_charges"], onMore)
		end
		if kind == "SiphoningOnSkillUse" and selfCast then
			-- PoeDb gives no duration, so they count for the 4 seconds of "Recently"
			charges("useSiphoningCharges", "overrideSiphoningCharges", model.UseRate(context, main, mainOutput) * share, policy.recentWindow, mainOutput.SiphoningChargesMax)
		elseif kind == "BlitzOnCrit" and context.selfHit and (mainOutput.CritChance or 0) > 0 then
			-- 5 seconds. https://poedb.tw/us/Blitz_Charge
			charges("useBlitzCharges", "overrideBlitzCharges", ownRate * mainOutput.CritChance / 100, 5, mainOutput.BlitzChargesMax)
		elseif (kind == "ChallengerOnHit" or kind == "ChallengerOnKill") and (kind == "ChallengerOnKill") ~= (context.build.configTab.input.bloodSandStance == "SAND") then
			-- Hits need Blood Stance and kills need Sand Stance. https://poedb.tw/us/Arena_Challenger
			context.decline("useChallengerCharges", kind == "ChallengerOnKill" and "kills only give them in Sand Stance" or "hits only give them in Blood Stance", nil, trigger.source)
		elseif kind == "ChallengerOnHit" and context.selfHit then
			-- From Rare and Unique enemies. 10 seconds. https://poedb.tw/us/Arena_Challenger
			if context.mapping then context.decline("useChallengerCharges", "it needs hits on a Rare or Unique enemy", nil, trigger.source)
			else charges("useChallengerCharges", "overrideChallengerCharges", ownRate * share, 10, mainOutput.ChallengerChargesMax, "You gain them in Blood Stance.") end
		elseif kind == "ChallengerOnKill" and policy.KillRate(context, "player") > 0
			and policy.MainKillActor(env) == "player" then
			charges("useChallengerCharges", "overrideChallengerCharges", policy.KillRate(context, "player"), 10, mainOutput.ChallengerChargesMax, "You gain them in Sand Stance.")
		elseif kind == "HerEmbrace" and context.selfHit and (mainOutput.IgniteDPS or 0) > 0 then
			-- 3 seconds. https://poedb.tw/us/Oni-Goroshi
			gain("buffHerEmbrace", ownRate * math.min(100, mainOutput.IgniteChance or 0) / 100, 3, "you keep Igniting enemies")
		elseif kind == "Divinity" and context.selfHit and ownRate > 0 then
			for _, generator in ipairs(triggers) do
				if generator.name == "DivineOnHit" then
					-- 10 hits give Divinity for 10 seconds. https://poedb.tw/us/Divinity
					settle(context, "buffDivinity", trigger.source .. "\n" .. generator.source, covers(10 / (10 + 10 / ownRate), "your hits keep giving it",
						string.format("You get it after 10 hits, about %.1fs.", 10 / ownRate), { duration = 10, rate = ownRate / 10 }))
				end
			end
		elseif kind == "ChampionIntimidate" and context.selfHit then
			-- Your first hit lands on full Life, and the effect is permanent. https://poedb.tw/us/Champion
			local assumption = policy.Refresh(context.settings, rate, math.huge, seconds)
			assumption.automatic = true
			emit("conditionChampionIntimidate", trigger.source, false, "Champion: Intimidate", nil, nil, assumption, nil, nil,
				{ on = "your first hit on an enemy is on full Life", onMore = "On that enemy it never wears off." })
		elseif kind == "SacrificeMinionOnAttack" and selfCast
			and main.skillTypes[SkillType.Attack] and main.skillTypes[SkillType.Projectile] and otherMinion then
			settle(context, "conditionSacrificeMinion", trigger.source, { on = "your bow attacks sacrifice your minions", onMore = "PoB assumes you always have a minion left." })
		elseif kind == "ReflectBleed" and context.selfHit and (mainOutput.BleedDPS or 0) > 0
			and not env.player.modDB:Flag(nil, "BleedImmune") and (mainOutput.BleedAvoidChance or 0) < 100 then
			gain("conditionBleeding", model.AilmentRate(env, mainOutput, ownRate, "Bleed"), mainOutput.BleedDuration or 0, "the Bleeding you inflict is reflected to you")
		elseif kind == "ReflectPoison"
			and context.selfHit and (mainOutput.PoisonDPS or 0) > 0
			and not env.player.modDB:Flag(nil, "PoisonImmune") and (mainOutput.PoisonAvoidChance or 0) < 100 then
			local on = "the Poison you inflict is reflected to you"
			local count = math.min(100, math.floor(poisonCount(mainOutput)))
			if gain("conditionPoisoned", model.AilmentRate(env, mainOutput, ownRate, "Poison"), mainOutput.PoisonDuration or 0, on) and count > 0 then
				settle(context, "multiplierPoisonOnSelf", trigger.source .. "\nUses your poisons, capped at 100.", { on = on }, count, { "conditionPoisoned" })
			end
		elseif kind == "GrantChargeOnHit" and otherMinion and context.selfHit then
			minionCharges(ownRate * share, mainOutput[trigger.charge .. "ChargesDuration"] or 10, "Your hits give them to your minions.")
		elseif kind == "MinionChargeOnHit" and env.minion and rate > 0 then
			minionCharges(rate * share, 10, "Their own hits give them these charges.")
		end
	end
end
M.Advanced = Advanced

-- ============================================================================
-- Guided: settings whose answers are not stored in gear or gems. They are
-- editable in the workflow, with explicit confirmation, but are not detections.
-- ============================================================================
local Guided = { }
local questions = model.Text.questions
local labels = {
	overrideCruelty = "Cruelty bonus to damage over time (%)",
	meleeDistance = "Distance from the enemy (metres)", projectileDistance = "Projectile travel distance (metres)",
	hoaOverkill = "Damage left over from the killing hit",
}
function Guided.Question(var) return questions[var] end
function Guided.Bounds(entry, build)
	local option, scale, minimum, maximum = byName[entry.var], 1, 1, nil
	if option.type == "countAllowZero" then minimum = 0 end
	if entry.var == "overrideCruelty" then minimum, maximum = 0, 40 end
	if entry.var == "meleeDistance" or entry.var == "projectileDistance" then scale, minimum = 10, 0 end
	local env = build.calcsTab.mainEnv
	if entry.var == "heraldOfAgonyVirulenceStack" then
		local cap = env.player.modDB:Sum("BASE", nil, "Multiplier:VirulenceStacksMax")
		if cap > 0 then maximum = cap end
	elseif entry.var == "heraldOfTheHivePressure" then
		-- The cap lives on the Herald's own skill mods, not on the main skill.
		for _, skill in ipairs(env.player.activeSkillList) do
			if skill.activeEffect.grantedEffect.name == "Herald of the Hive" and skillEnabled(skill) then
				local cap = skill.skillModList:Sum("BASE", skill.skillCfg, "Multiplier:OtherworldlyPressureMax")
				if cap > 0 then maximum = cap end
			end
		end
	elseif entry.var == "perforateSpikeOverlap" then
		local skill = env.player.mainSkill
		local name = skill.activeEffect.grantedEffect.name
		if name:match("^Perforate") then
			local cap = skill.skillModList:Sum("BASE", skill.skillCfg, "Multiplier:" .. name:gsub(" ", "") .. "MaxSpikes")
			if cap > 0 then maximum = cap end
		end
	elseif entry.var == "toxicRainPodOverlap" or entry.var == "ShrapnelBallistaProjectileOverlap" then
		local name = env.player.mainSkill.activeEffect.grantedEffect.name
		local matches = entry.var == "toxicRainPodOverlap" and name:match("^Toxic Rain") or entry.var == "ShrapnelBallistaProjectileOverlap"
			and name:match("^Shrapnel Ballista")
		if matches and (env.player.output.ProjectileCount or 0) > 0 then maximum = env.player.output.ProjectileCount end
	elseif entry.var == "skillChainCount" or entry.var == "skillForkCount" or entry.var == "skillPierceCount" then
		-- The main skill's native limit; which hit along the route to model stays the player's choice.
		local output = env.player.output
		local cap = entry.var == "skillChainCount" and output.ChainMax
			or entry.var == "skillForkCount" and output.ForkCountMax
			or entry.var == "skillPierceCount" and output.PierceCount
		if cap and math.floor(cap) >= minimum then maximum = math.floor(cap) end
	elseif entry.var == "multiplierHexDoom" then
		-- CalcPerform records the highest MaxDoom among the enabled Hexes and clamps the applied Doom to it.
		-- curseOverlaps, stormRainBeamOverlap and the distances have no native maximum, so they stay open.
		local cap = env.player.output.HexDoomLimit
		if cap and math.floor(cap) >= minimum then maximum = math.floor(cap) end
	end
	return minimum, maximum, scale
end
function Guided.Number(entry, build, input)
	local value = tonumber(input)
	if not value or value ~= value or value == math.huge or value == -math.huge then return nil, "Enter a number." end
	local minimum, maximum, scale = Guided.Bounds(entry, build)
	value = value * scale
	if value < minimum or maximum and value > maximum then
		return nil, "Enter " .. minimum / scale .. " or more" .. (maximum and (", up to " .. maximum / scale) or "") .. "."
	end
	if byName[entry.var].type ~= "float" and math.abs(value - math.floor(value + 0.5)) > 1e-7 then
		return nil, scale == 10 and "Use tenths of a metre, such as 1.5." or "Enter a whole number."
	end
	return byName[entry.var].type == "float" and value or math.floor(value + 0.5)
end
function Guided.Entries(configTab, inventory)
	local entries, retired = { }, 0
	for _, info in ipairs(inventory) do
		if info.inScope and (not info.supported or info.editableFallback) then
			if info.kind == "legacy" then retired = retired + 1
			else
				local option = byName[info.var]
				local entry = { var = info.var, baseLabel = labels[info.var] or info.label, section = info.section,
					current = configTab.input[info.var], selected = false, review = true, guided = true,
					reason = questions[info.var] or "Choose the value you actually use.",
					available = visibility.isRelevantForBuild(option, configTab.build), assessment = info }
				entry.label = entry.baseLabel
				if option.type == "list" then entry.choices = copyTable(option.list)
				elseif option.type == "check" then entry.choices = { { val = false, label = "Off" }, { val = true, label = "On" } } end
				entry.validate = function(value)
					if not entry.available or not visibility.isRelevantForBuild(option, configTab.build) then
						return "Not used by the current build: " .. entry.baseLabel
					end
					if not value.choiceConfirmed then return "Confirm a value for " .. entry.baseLabel end
					if value.useDefault or value.choices then return end
					if type(value.value) ~= "number" then return "Enter a number for " .. entry.baseLabel end
					local _, _, scale = Guided.Bounds(entry, configTab.build)
					local _, err = Guided.Number(entry, configTab.build, value.value / scale)
					return err
				end
				t_insert(entries, entry)
			end
		end
	end
	return entries, retired
end
M.Guided = Guided

-- ============================================================================
-- Quests: import records retained separately from editable calculation choices
-- ============================================================================
local Quests = model.Registry()
local fields = { bandit = "bandit_choice", pantheonMajorGod = "pantheon_major", pantheonMinorGod = "pantheon_minor" }
Quests.structural = { resistancePenalty = true }
local function valid(var, value)
	for _, choice in ipairs(byName[var].list) do if choice.val == value then return true end end
	return false
end
function Quests.Capture(build, passives, characterName)
	local hash = characterName and common.sha1(characterName)
	local previous = build.autoConfigureQuestEvidence
	local records = { }
	-- Fields this import does not report keep the same character's earlier records
	if previous and previous._characterHash == hash then
		for var in pairs(fields) do records[var] = previous[var] end
	end
	for var, field in pairs(fields) do
		local mask = passives._autoConfigureQuestFields
		local reported = mask == nil or type(mask) == "table" and mask[field] == true
		if reported then
			local value = passives[field]
			if var == "bandit" and value == "Eramir" then value = "None" end
			records[var] = valid(var, value) and value or nil
		end
	end
	if hash and next(records) then records._characterHash = hash end
	build.autoConfigureQuestEvidence = records
	return records
end
function Quests.InvalidateForCharacter(build, characterName)
	if characterName and build.autoConfigureQuestEvidence and next(build.autoConfigureQuestEvidence)
		and build.autoConfigureQuestEvidence._characterHash ~= common.sha1(characterName) then build.autoConfigureQuestEvidence = { } end
end
function Quests.Save(records)
	local node = { elem = "AutoConfigureQuests", attrib = { source = "character-import" } }
	local count = 0
	for var in pairs(fields) do if records and valid(var, records[var]) then node.attrib[var], count = records[var], count + 1 end end
	if records and type(records._characterHash) == "string" and #records._characterHash == 40 and records._characterHash:match("^%x+$") then
		node.attrib.characterHash = records._characterHash
	end
	if count > 0 then return node end
end
function Quests.Load(node)
	local records = { }
	if node.attrib and node.attrib.source == "character-import" then
		for var in pairs(fields) do if valid(var, node.attrib[var]) then records[var] = node.attrib[var] end end
		if node.attrib.characterHash and #node.attrib.characterHash == 40 and node.attrib.characterHash:match("^%x+$") then
			records._characterHash = node.attrib.characterHash
		end
	end
	return records
end
for var in pairs(fields) do
	Quests.structural[var] = true
	Quests.Define({ var = var, model = "setting", kind = "automatic", keepDuringDetection = true,
		condition = "Read a native-valid " .. var .. " from your last character import.",
		confirmation = "Asks before replacing your value.",
		evaluate = function(facts)
			local build = facts.context.originalBuild
			local value = build.autoConfigureQuestEvidence and build.autoConfigureQuestEvidence[var]
			if not valid(var, value) then return end
			local current = build.configTab.input[var]
			return { value = value, review = current ~= nil and current ~= value,
				reason = "Your character import reports " .. var .. " = " .. value .. "." }
		end })
end
Quests.Define({ var = "resistancePenalty", model = "setting", kind = "assisted", keepDuringDetection = true,
	condition = text.resistancePenalty.condition,
	confirmation = "Confirm your campaign progress.",
	evaluate = function(facts)
		local act = facts.context.originalBuild.Act
		local value = act == "Endgame" and -60 or type(act) == "number" and (act > 10 and -60 or act > 5 and -30 or act >= 1 and act < 5 and 0)
		if type(value) ~= "number" then return end
		local assumption = policy.Scenario("Confirm your Kitava quest progress.")
		assumption.automatic = false
		return { value = value, assumption = assumption, reason = "PoB's native progress estimate is " .. tostring(act) .. ". It suggests a " .. value
			.. "% resistance penalty; confirm it." }
	end })
M.Quests = Quests

-- ============================================================================
-- Ground: ground/area generation is build evidence; occupying that area is a
-- separate confirmation. An ailment never proves a particular ground source.
-- ============================================================================
local Ground = { capabilities = { }, neutralInputs = { } }
local function groundRule(var, condition, confirmation, kind)
	if var:find("ConsecratedGround", 1, true) or var:find("FungalGround", 1, true) or var:find("ProfaneGround", 1, true) then
		condition = condition .. " Conflicting replacements are skipped."
	end
	model.RegisterRule(Ground, var, condition, confirmation, kind)
end
for _, ground in ipairs({ "Shocked", "Scorched", "Brittle", "Sapped" }) do
	groundRule("conditionEnemyOn" .. ground .. "Ground", "A source drops " .. ground .. " Ground, or a skill creates it.",
		"Confirm the target stays on the ground.")
end
groundRule("conditionEnemyInChillingArea", "A skill must create a Chilling Area.", "Confirm the target stays in the area.")
groundRule("conditionEnemyInFrostGlobe", "Frost Shield must create the area.",
	"Confirm the enemy stays inside it.")
for _, entry in ipairs({ { "conditionOnConsecratedGround", "you and the affected minions" }, { "conditionEnemyOnConsecratedGround", "the enemy" } }) do
	groundRule(entry[1], "Needs a real Consecrated Ground source.", "Confirm keeping "
		.. entry[2] .. " on the ground.")
end
for _, entry in ipairs({ { "conditionOnBrineGround", "you" }, { "minionConditionOnBrineGround", "the enabled minions" },
	{ "conditionEnemyOnBrineGround", "the enemy" } }) do
	groundRule(entry[1], "Needs a Brine Ground modifier.",
		"Confirm keeping " .. entry[2] .. " on Brine Ground.")
end
for _, entry in ipairs({ { "conditionOnFungalGround", "you" }, { "conditionEnemyOnFungalGround", "the enemy" } }) do
	groundRule(entry[1], "Needs a real Fungal Ground source.", "Confirm the trigger and that " .. entry[2]
		.. " occupies the created Fungal Ground.")
end
groundRule("conditionEnemyOnProfaneGround", "Needs a Profane Ground source.", "Confirm the enemy stays on it.")
for _, var in ipairs({ "conditionOnProfaneGround", "minionConditionOnProfaneGround" }) do
	groundRule(var, text.profaneGroundOccupant.condition, "Confirm the actor stays on this ground.")
end
groundRule("conditionEnemyChilledByYourHits", text.conditionEnemyChilledByYourHits.condition, "Uses your Chill application rate.", "automatic")

-- Do you hold the enemy inside an effect that this skill leaves where it lands?
-- Nothing when you do, otherwise the reason.
local function leaves(context, skill, delivered)
	local name, use = skill.activeEffect.grantedEffect.name, context.facts.Use(skill)
	local off = use.kind ~= "main" and use.kind ~= "linked" and unused(use, name)
	if off then return off end
	local probe = context.facts.Probe(skill)
	local out = probe and probe.player.output or { }
	local interval = out.Cooldown or 0
	if use.kind ~= "main" and interval > (out.Duration or 0) then
		local answer = covers((out.Duration or 0) / interval, delivered)
		return answer.off and answer
	end
end
function Ground.Detect(context)
	local env, main, emit = context.env, context.mainSkill, context.suggest
	local out, db, pace = env.player.output, env.player.modDB, context.pace
	local ownHit = skillEnabled(main) and context.selfHit
	local active, hasMinion = { }, false
	for _, skill in ipairs(env.player.activeSkillList) do
		if skillEnabled(skill) then t_insert(active, skill); hasMinion = hasMinion or skill.minion ~= nil end
	end
	local stance = Advanced.Stance(context)
	-- Every source answers for you and for the enemy: nothing when they stand on the
	-- ground at the moment you attack, otherwise the reason.
	local further = { off = "your enemy is further away" }
	-- A source around you, and the reason that you don't have it all the time
	local function around(off, radius)
		return off, off or not Advanced.Reaches(context, radius or 18) and { off = "it is around you, and your enemy is further away" } or nil
	end
	-- A trail that you leave while moving. It is under the enemy only when your skill
	-- moves you through your enemies.
	local function trail()
		if stance.moves then return nil, not Advanced.Reaches(context, 18) and further or nil end
		local off = { off = "you only drop it while moving, not while you attack", offMore = not stance.stands and stance.why:gsub("^%l", string.upper) .. "." or nil }
		if stance.free then off = { off = "you drop it where you walk, not where " .. (stance.dealer and "your " .. stance.dealer .. " fight" or "the enemy stands") } end
		return off, off
	end
	local function stationary()
		return around(not (stance.stands or stance.teleports) and { off = "you only have it while you stand still", offMore = stance.why:gsub("^%l", string.upper) .. "." } or nil)
	end
	local nowhere = { off = "PoB has no source for where it appears" }

	local consecrated, profane, fungal, brine = { }, { }, { }, { }
	local function add(list, source, you, enemy) t_insert(list, { source = source, you = you, enemy = enemy }) end
	-- The best source decides
	local function place(var, list, who, on, onMore)
		for _, entry in ipairs(list) do
			local about = entry[who]
			if about then
				context.suggest(var, entry.source, true, nil, nil, nil, nil, nil, nil, copyTable(about))
			else
				emit(var, entry.source, false, nil, nil, nil, policy.Scenario(onMore), nil, nil, { on = on, onMore = onMore })
			end
		end
	end
	local function one(var, source, who, on, onMore) place(var, { { source = source, who = who or nil } }, "who", on, onMore) end

	local convertsSkills, replaceProfane, replaceFungal = false, false, false
	for _, line in ipairs(context.lines) do
		local text = model.NormalizeLine(line.text)
		if text == "create profane ground instead of consecrated ground" then replaceProfane = true end
		if text == "create fungal ground instead of consecrated ground" then replaceFungal = true end
		if text == "consecrated path and purifying flame create profane ground instead of consecrated ground" then convertsSkills = true end
	end
	for _, skill in ipairs(active) do
		local id, name = skill.activeEffect.grantedEffect.id, skill.activeEffect.grantedEffect.name
		local source = "Enabled skill: " .. name .. "."
		if not skill.minion then
			if id == "ArcticArmour" then
				-- You drop it while moving. https://poedb.tw/us/Arctic_Armour
				one("conditionEnemyInChillingArea", source, (select(2, trail())), "you move over the enemy", "PoB assumes the enemy stays on your trail.")
			elseif id == "FrostShield" then
				-- https://poedb.tw/us/Frost_Shield
				local probe = context.probeSkill(skill)
				local shield = probe and probe.player.output or { }
				local cooldown, duration = shield.Cooldown or 0, shield.Duration or 0
				local answer = cooldown > duration and covers(duration / cooldown) or { }
				local _, enemy = around(answer.off and answer, shield.AreaOfEffectRadius)
				if stance.moves then enemy = { off = stance.name .. " moves you out of its area" } end
				one("conditionEnemyInFrostGlobe", source, enemy, "it covers you and the enemy next to you", "PoB assumes you stand in your Frost Shield.")
				one("conditionEnemyInChillingArea", source, enemy, "the enemy is in your Frost Shield", "PoB assumes you stand in your Frost Shield.")
			elseif skill.skillTypes[SkillType.ChillingArea] or skill.skillTypes[SkillType.NonHitChill] then
				one("conditionEnemyInChillingArea", source, leaves(context, skill, "you keep using " .. name), "you keep using " .. name, "PoB assumes the enemy stays in its area.")
			end
			if id:match("^PurifyingFlame") or id:match("^ConsecratedPath") then
				-- At the place you target. https://poedb.tw/us/Purifying_Flame
				local enemy = leaves(context, skill, "you keep using " .. name)
				local you = enemy or not Advanced.Reaches(context, 18) and { off = "it is under your enemy, and you stand further away" } or nil
				-- Two replacements at once don't prove which ground wins
				if not (convertsSkills and replaceFungal) then add(convertsSkills and profane or consecrated, source, you, enemy) end
			elseif id:match("^HolyFlameTotem") then
				-- https://poedb.tw/us/Holy_Flame_Totem
				add(consecrated, source, { off = "it is around your Totem, not around you" }, { off = "it is around your Totem, and your enemy is further away" })
			elseif id == "TriggeredShockedGround" then
				-- Around you, for 5 seconds, when you are hit (PoB's skill data)
				local _, enemy = around(covers(policy.Share(pace.incoming, 5)).off and { off = "you are not hit often enough" } or nil,
					Advanced.Radius(context, skill))
				one("conditionEnemyOnShockedGround", source, enemy, "you make it when you are hit", "PoB assumes the enemy stays next to you.")
			elseif id == "CreateFungalGroundOnKill" then
				local off = context.mapping and nowhere or { off = "it needs a kill, and a boss fight has none" }
				add(fungal, source, off, off)
			end
		end
	end
	local profaneAllies
	for _, line in ipairs(context.lines) do
		local text = model.NormalizeLine(line.text)
		local source = line.source .. "\n" .. line.text
		if text == "profane ground you create also affects you and your allies, granting chaotic might" then profaneAllies = source end
		local qualified = true
		local body = text
		-- Same gate as ModParser: ActorCondition enemy RareOrUnique / PinnacleBoss.
		if body:match("^while a unique enemy is in your presence, ") then
			qualified = env.enemy.modDB:GetCondition("RareOrUnique")
			body = body:gsub("^while a unique enemy is in your presence, ", "")
		elseif body:match("^while a pinnacle atlas boss is in your presence, ") then
			qualified = env.enemy.modDB:GetCondition("PinnacleBoss")
			body = body:gsub("^while a pinnacle atlas boss is in your presence, ", "")
		end
		for _, ground in ipairs({ "Shocked", "Scorched", "Brittle", "Sapped" }) do
			if qualified and body:match("^drops? " .. ground:lower() .. " ground while moving, lasting [%d%.]+ seconds$") then
				one("conditionEnemyOn" .. ground .. "Ground", source, (select(2, trail())), "your trail is under the enemy you move over", "PoB assumes the enemy stays on your trail.")
			end
		end
		if text == "drop brine ground while moving, lasting 4 seconds" and db:Flag(nil, "CanCreateBrineGround") then add(brine, source, trail()) end
		if text == "you have fungal ground around you while stationary" then add(fungal, source, stationary()) end
		if text == "you have consecrated ground around you while stationary" then add(consecrated, source, stationary()) end
		if text == "you have consecrated ground around you while stationary if strength is your highest attribute" then
			local off = not db:GetCondition("StrHighestAttribute") and { off = "Strength is not your highest Attribute" }
			if off then add(consecrated, source, off, off) else add(consecrated, source, stationary()) end
		end
		local needed, influence = text:match("^consecrated ground around you while stationary if (%d+) (%a+) items are equipped$")
		if needed then
			local equipped = db:Sum("BASE", nil, "Multiplier:" .. influence:gsub("^%l", string.upper) .. "Item")
			local off = equipped < tonumber(needed) and { off = "you have fewer than " .. needed .. " " .. influence:gsub("^%l", string.upper) .. " Items" }
			if off then add(consecrated, source, off, off) else add(consecrated, source, stationary()) end
		end
		if text:match("^creates? consecrated ground on critical strike$") and ownHit and (out.CritChance or 0) > 0
			or (tonumber(text:match("^([%d%.]+)%% chance to create consecrated ground when you block$")) or 0) > 0 and math.max(out.BlockChance or 0, out.SpellBlockChance or 0) > 0
			or text == "create consecrated ground when you shatter an enemy" and ownHit and (out.FreezeCanApply or 0) > 0 and (out.FreezeChance or 0) > 0 then
			add(consecrated, source, nowhere, nowhere)
		end
		-- https://poedb.tw/us/Rational_Doctrine
		local chance = tonumber(text:match("^([%d%.]+)%% chance to create profane ground on critical strike if intelligence is your highest attribute$"))
		if chance and chance > 0 and ownHit and (out.CritChance or 0) > 0 then
			local off = not db:GetCondition("IntHighestAttribute") and { off = "Intelligence is not your highest Attribute" } or nowhere
			add(profane, source, off, off)
		end
	end
	for index = 1, 5 do
		local slot = context.build.itemsTab.slots["Flask " .. index]
		local item = slot and context.build.itemsTab.items[slot.selItemId]
		if item and item.flaskData then
			-- https://poedb.tw/us/Bottled_Faith
			local creates, radius = item.baseName == "Sulphur Flask", 18
			for _, line in ipairs(item.explicitModLines or { }) do
				if not line.disabled and item:CheckModLineVariant(line) and StripEscapes(line.line):lower() == "creates consecrated ground on use" then
					creates = true
				elseif not line.disabled and item:CheckModLineVariant(line) and StripEscapes(line.line):lower() == "consecrated ground created by this flask has tripled radius" then
					radius = radius * 3
				end
			end
			if creates then
				-- It stays where you use the flask, so in maps you need the charges for one use
				-- at each pack. A normal monster gives 1 charge. https://poedb.tw/us/Flasks
				local off = not slot.active and { off = "this Flask is turned off in the Items tab", offMore = item.name .. " makes the ground when you use it." } or nil
				if context.mapping and not off then
					local gained = (pace.packSize or 0) * (item.flaskData.gainMod or 1) * calcLib.mod(db, nil, "FlaskChargesGained")
					local used = (item.flaskData.chargesUsed or 0) * calcLib.mod(db, nil, "FlaskChargesUsed")
					local share = used > 0 and math.min(1, gained / used) or 1
					if share < 0.5 then
						off = { off = "you leave it behind on the way to the next pack", share = share * 100,
							offMore = string.format("Normal monsters give enough charges to use the flask at about %.0f%% of the packs.", share * 100) }
					end
				end
				add(consecrated, "Equipped flask: " .. item.name .. ".", around(off, radius))
			end
		end
	end
	-- Multiple competing replacements do not prove which ground wins.
	if replaceProfane and replaceFungal then consecrated = { }
	elseif replaceProfane or replaceFungal then
		for _, entry in ipairs(consecrated) do
			t_insert(replaceProfane and profane or fungal, entry)
			local off = "your Consecrated Ground becomes " .. (replaceProfane and "Profane" or "Fungal") .. " Ground"
			context.decline("conditionOnConsecratedGround", off, nil, entry.source)
			context.decline("conditionEnemyOnConsecratedGround", off, nil, entry.source)
		end
		consecrated = { }
	end
	local assumes = stance.stands and "PoB assumes you stand still while you attack." or "PoB assumes you stay on it."
	place("conditionOnConsecratedGround", consecrated, "you", "you stand on your own Consecrated Ground", assumes)
	place("conditionEnemyOnConsecratedGround", consecrated, "enemy", "the enemy stands on your Consecrated Ground", "PoB assumes the enemy stays on it.")
	place("conditionEnemyOnProfaneGround", profane, "enemy", "the enemy stands on your Profane Ground", "PoB assumes the enemy stays on it.")
	if #profane > 0 and profaneAllies then
		place("conditionOnProfaneGround", profane, "you", "you stand on your own Profane Ground", assumes)
		if hasMinion then
			-- Your minions fight where the enemy is
			place("minionConditionOnProfaneGround", profane, "enemy", "your minions stand on your Profane Ground", "PoB assumes they stay on it.")
			local live = context.originalBuild
			local mainEnv = live.calcsTab and live.calcsTab.mainEnv
			local actor = mainEnv and mainEnv.minion
			if live.configTab.input.minionConditionOnProfaneGround == true and actor and not actor.hostile
				and not context.derived.minionbuffChaoticMight then
				for _, entry in ipairs(actor.modDB:Tabulate("FLAG", nil, "Condition:ChaoticMight")) do
					local trigger = entry.mod[1]
					if entry.mod.source ~= "Config" and trigger and trigger.type == "Condition" and trigger.var == "OnProfaneGround" then
						context.derived.minionbuffChaoticMight = "Chaotic Might from Profane Ground.\n" .. profaneAllies
						break
					end
				end
			end
		end
	end
	place("conditionOnFungalGround", fungal, "you", "you stand on your own Fungal Ground", assumes)
	place("conditionEnemyOnFungalGround", fungal, "enemy", "the enemy stands on your Fungal Ground", "PoB assumes the enemy stays on it.")
	place("conditionOnBrineGround", brine, "you", "you drop it while you attack", "PoB assumes you keep moving.")
	place("conditionEnemyOnBrineGround", brine, "enemy", "your trail is under the enemy you move over", "PoB assumes the enemy stays on your trail.")
	if hasMinion then place("minionConditionOnBrineGround", brine, "enemy", "your minions fight on your trail", "PoB assumes they stay on it.") end
	if not model.AilmentImmune(env, "Chill") then
		local rate, hits, duration = 0, 0, 0
		for _, hitter in ipairs(context.Hitters and context.Hitters() or { }) do
			local each = hitter.own and (hitter.output.ChillHitEffectEstimate or 0) > 0 and model.AilmentRate(env, hitter.output, hitter.hits, "Chill") or 0
			if each > rate then rate, hits, duration = each, hitter.hits, hitter.output.ChillDuration or 0 end
		end
		if rate > 0 then
			local assumption = policy.Refresh(context.settings, rate, duration, policy.FightSeconds(context), policy.EveryHit(100 * rate / hits, hits, duration))
			local share = 100 * assumption.uptime
			emit("conditionEnemyChilledByYourHits", "Your own hits Chill the enemy.", not assumption.automatic,
				"Enemy chilled by your main skill's own hits", nil, nil, assumption, nil, nil, { share = share, on = assumption.automatic and policy.Wording(assumption.uptime, "your hits keep it Chilled", "your hits Chill it often enough") or nil,
					off = not assumption.automatic and "your hits Chill it too rarely" or nil })
		end
	end
end

M.Ground = Ground

-- ============================================================================
-- Shrines: equipment-granted states and actual Shrine generators, never
-- arbitrary map encounters. Random outcomes require a confirmed fresh grant.
-- ============================================================================
local Shrines = model.Registry()
local families = {
	regular = { "AccelerationShrine", "BrutalShrine", "DiamondShrine", "DivineShrine", "EchoingShrine", "GloomShrine", "GreaterFreezingShrine",
		"GreaterShockingShrine", "GreaterSkeletalShrine", "ImpenetrableShrine", "MassiveShrine", "ReplenishingShrine", "ResistanceShrine", "ResonatingShrine" },
	lesser = { "LesserAccelerationShrine", "LesserBrutalShrine", "LesserImpenetrableShrine", "LesserMassiveShrine", "LesserReplenishingShrine",
		"LesserResistanceShrine" },
	blood = { "BloodShrineOfRats", "BloodShrineOfLocusts", "BloodShrineOfToads", "BloodShrineOfCrows", "BloodShrineOfBats" },
}
-- Every Shrine buff is a structural decision; ConfigAutoScan merges the set.
Shrines.controlled, Shrines.structural = { }, { }
function Shrines.RegisterStructural(target)
	for var in pairs(Shrines.structural) do target[var] = true end
	return target
end
local function independent(facts, flag)
	if not facts.env.player.modDB:Flag(nil, flag) then return false end
	for _, entry in ipairs(facts.env.player.modDB:Tabulate("FLAG", nil, flag)) do
		if entry.mod.source ~= "Config" then return true end
	end
	return false
end
local function sources(facts)
	if facts.shrineSources then return facts.shrineSources end
	local result = { regular = { }, lesser = { }, blood = { }, direct = { }, budgets = { } }
	for family, names in pairs(families) do
		result.budgets[family] = { }
		for _, name in ipairs(names) do
			local var = "buff" .. name
			result.direct[var] = independent(facts, "Condition:" .. name)
			if not result.direct[var] then t_insert(result.budgets[family], var) end
		end
	end
	local gull
	for _, line in ipairs(facts.Lines()) do
		if line.text:match("^gain a random shrine buff every %d+ seconds$") and facts.env.player.modDB:Flag(nil, "Condition:CanHaveRegularShrines") then
			t_insert(result.regular, line.source .. "\nConfirm one grant and its outcome.")
		end
		-- https://poedb.tw/us/The_Covetous_Dark
		if line.text:match("^gain a random shrine buff for %d+ seconds when you blind a non%-blinded rare or unique enemy$")
			or facts.context.mapping and line.text:match("^gain a random shrine buff for %d+ seconds when you kill a rare or unique enemy$") then
			t_insert(result.regular, line.source .. "\nConfirm one grant and its outcome.")
		end
		if line.text:match("^gain a random blood shrine buff every %d+ seconds$") and facts.env.player.modDB:Flag(nil, "Condition:CanHaveBloodShrines") then
			t_insert(result.blood, line.source .. "\nConfirm one Blood Shrine grant.")
		end
		if line.text:match("^trigger level %d+ create lesser shrine when you kill an enemy$") then gull = line.source end
	end
	local creator = gull and facts.Find("TriggeredSummonLesserShrine")
	if creator and facts.PersonalKills() then
		local probe, stats = facts.Probe(creator), facts.Stats(creator)
		local out = probe and probe.player.output
		if out and (out.Cooldown or 0) > 0 and (out.Duration or 0) > 0 and (stats["chance_to_cast_on_kill_%"] or 0) > 0 then
			t_insert(result.lesser, gull .. string.format("\nCooldown %gs (starts on cooldown), chance %g%%.", out.Cooldown,
				stats["chance_to_cast_on_kill_%"]) .. " Object lifetime is not buff duration.")
		end
	end
	facts.shrineSources = result
	return result
end
for family, names in pairs(families) do
	for _, name in ipairs(names) do
		local var, flag = "buff" .. name, "Condition:" .. name
		Shrines.controlled[var], Shrines.structural[var] = true, true
		local permanent = name == "LesserBrutalShrine" or name == "LesserMassiveShrine" or name == "DiamondShrine" or name == "MassiveShrine"
		Shrines.Define({ var = var, model = "state", kind = permanent and "automatic" or "assisted", neutralValue = false,
			condition = "Needs a granted flag or a periodic " .. family .. " Shrine source.",
			confirmation = text.shrineBuff.confirmation,
			evaluate = function(facts)
				local source = sources(facts)
				if source.direct[var] then
					return { value = true, activation = { nativeFlag = flag }, reason = "The neutral native player has " .. flag .. " from a real modifier." }
				end
				if #source[family] == 0 then return end
				return { choices = { { val = false, label = "This Shrine buff is absent" }, { val = true, label = "Confirm this Shrine buff was granted" } },
					reason = table.concat(source[family], "\n") .. "\nChoose the outcome of one grant.",
					assumption = { automatic = false, description = "Confirm this buff is active now.",
						selectionBudget = { group = "shrine:" .. family, label = family .. " Shrine outcomes", limitLabel = "the single fresh-grant profile",
						maximum = 1, vars = source.budgets[family] } } }
			end,
		})
	end
end
M.Shrines = Shrines

-- ============================================================================
-- Choices: source-backed decisions sharing native actor probes and one staged
-- transaction. Random Sentinel outcomes and curse targeting are explicit.
-- ============================================================================
local Choices = model.Registry()
Choices.structural = { bloodSandStance = true, doomBlastSource = true }
Choices.sentinelVars = { "divineSentinelPhysAsFire", "divineSentinelPhysAsLightning", "divineSentinelRegenLife", "divineSentinelRegenMana",
	"divineSentinelChaosResistance", "divineSentinelSelfCurseEffect" }
-- Parent explanations that are not registry definitions of this module.
Choices.parentRules = { }
local function decision(var, condition, confirmation, evaluate, keep, mode, kind)
	Choices.Define({ var = var, model = mode or "decision", kind = kind or "assisted", condition = condition, confirmation = confirmation, evaluate = evaluate,
		keepDuringDetection = keep })
end
-- ConfigAutoRulesCombat reads these through this namespace.
Choices.Personal, Choices.BalanceOfTerrorVar = model.Personal, model.BalanceOfTerrorVar
function Choices.SelfOnlyCurse(facts, skill) return model.SelfOnlyCurse(facts.context.build, skill) end
local selfOnly = Choices.SelfOnlyCurse
local function ownHex(skill) return model.Personal(skill) and skill.skillTypes[SkillType.Hex] end
for _, name in ipairs({ "Conductivity", "Despair", "Elemental Weakness", "Enfeeble", "Flammability", "Frostbite", "Punishment", "Temporal Chains",
	"Vulnerability" }) do
	local var = Choices.BalanceOfTerrorVar(name)
	Choices.structural[var] = true
	decision(var, "An actually enabled personal " .. name .. " and a matching modifier exist.", "Confirm if this curse reaches enemies.",
		function(facts)
		local enabled = false
		for _, skill in ipairs(facts.Active()) do if ownHex(skill) and skill.activeEffect.grantedEffect.name == name then enabled = true break end end
		if not enabled then return end
		for _, line in ipairs(facts.Lines()) do
			if line.text:find("if you've cast " .. name:lower() .. " in the past 10 seconds", 1, true) then
				return { choices = { { val = false, label = "Apply " .. name .. " to enemies" },
					{ val = true, label = "Cast " .. name .. " for the buff only" } }, reason = line.source .. "\nActual personal " .. name
						.. " exists. Choose how you use it." }
			end
		end
	end, true)
end
decision("bloodSandStance", text.bloodSandStance.condition, "Choose the stance you maintain.", function(facts)
	local skill = facts.Find("BloodAndSand") or facts.Find("FleshAndStone")
	if skill then
		-- "You are in Blood Stance by default." https://poedb.tw/us/Bladestorm
		local sand = facts.context.originalBuild.configTab.input.bloodSandStance == "SAND"
		return { choices = { { val = "BLOOD", label = "Blood Stance" }, { val = "SAND", label = "Sand Stance" } }, reason = skill.activeEffect.grantedEffect.name .. " alternates between Blood Stance and Sand Stance.",
			about = sand and { on = "you chose Sand Stance yourself" } or { on = "you are in Blood Stance until you switch", onMore = "Choose Sand Stance if you attack in that stance." } }
	end
end, true)
decision("doomBlastSource", text.doomBlastSource.condition, text.doomBlastSource.confirmation, function(facts)
	local supported, curses, doomCurses, vixenCurses, expiration, hexblast = false, { }, { }, { }, false, false
	for _, skill in ipairs(facts.Active()) do
		if ownHex(skill) and not selfOnly(facts, skill) then
			curses[skill.activeEffect.grantedEffect.name] = true
			if facts.Applied(skill, "SupportImpendingDoom") then
				supported = true
				doomCurses[skill.activeEffect.grantedEffect.name] = true
				local probe = facts.Probe(skill)
				if probe and (probe.player.output.Duration or 0) > 0 then expiration = true end
			end
		end
		if skill.activeEffect.grantedEffect.id:match("^Hexblast") and model.Personal(skill) then hexblast = true end
		if skill.skillTypes[SkillType.Hex] and not selfOnly(facts, skill) and skill.socketGroup and skill.socketGroup.slot == "Gloves"
			and skill.triggeredBy and skill.triggeredBy.grantedEffect.id == "SupportUniqueCastCurseOnCurse" then
			vixenCurses[skill.activeEffect.grantedEffect.name] = true
		end
	end
	if not supported then return end
	local count = 0; for _ in pairs(curses) do count = count + 1 end
	-- CalcPerform resolves CurseLimitIsMaximumPowerCharges into output.EnemyCurseLimit.
	local limit = facts.env.player.output.EnemyCurseLimit or 0
	local choices = { }
	if expiration then t_insert(choices, { val = "expiration", label = "Curse Expiration" }) end
	if limit > 0 and count > limit then t_insert(choices, { val = "replacement", label = "Curse Replacement" }) end
	local gloves = facts.env.player.itemList.Gloves
	local vixenTotal = 0
	for name in pairs(doomCurses) do if not vixenCurses[name] then vixenTotal = vixenTotal + 1 end end
	for _ in pairs(vixenCurses) do vixenTotal = vixenTotal + 1 end
	if next(vixenCurses) and limit > 0 and vixenTotal > limit and gloves and (gloves.title or ""):find("Vixen's Entrapment", 1, true) then
		t_insert(choices, { val = "vixen", label = "Vixen's Curse" })
	end
	if hexblast then t_insert(choices, { val = "hexblast", label = "Hexblast Replacement" }) end
	local names = { }; for name in pairs(doomCurses) do t_insert(names, name) end; table.sort(names)
	if #choices > 0 then return { choices = choices, reason = "Impending Doom supports " .. table.concat(names, ", ") .. "." } end
end, true)
local function sentinelCapacity(facts)
	if facts.divineSentinelCapacity ~= nil then return facts.divineSentinelCapacity end
	local capacities = { }
	for _, skill in ipairs(facts.Active()) do
		if skill.skillTypes[SkillType.CreatesSentinelMinion] and skill.minion and not skill.minion.hostile
			and facts.Applied(skill, "SupportDivineSentinel") then
			local probe = facts.Probe(skill)
			local actor = probe and probe.minion
			local key = actor and actor.minionData.limit
			local capacity = key and probe.player.output[key] or 0
			if capacity > 0 then capacities[key] = math.max(capacities[key] or 0, capacity) end
		end
	end
	local total = 0; for _, capacity in pairs(capacities) do total = total + capacity end
	facts.divineSentinelCapacity = total
	return total
end
for _, var in ipairs(Choices.sentinelVars) do
	Choices.structural[var] = true
	decision(var, text.divineSentinel.condition, text.divineSentinel.confirmation, function(facts)
		local maximum = sentinelCapacity(facts)
		if maximum <= 0 then return end
		return { choices = { { val = false, label = "This aura is absent" }, { val = true, label = "Confirm this aura is present" } },
			about = { off = "each Sentinel gets a random aura", offMore = "Turn on the auras that your Sentinels have." },
			assumption = { automatic = false, description = "Your Sentinels' auras are random.", selectionBudget = { group = "divineSentinel",
				maximum = maximum, vars = Choices.sentinelVars } },
			reason = "Your Sentinels can have " .. maximum .. " of these auras." }
	end, false)
end
decision("linkedSourceRate", text.linkedSourceRate.condition, "You link the minion that hits most often.", function(facts)
	if not facts.Find("IntuitiveLink") or not facts.env.player.modDB:Flag(nil, "Condition:CanLinkToMinions") then return end
	local best, name
	for _, skill in ipairs(facts.Active()) do
		if skill.minion and not skill.minion.hostile and not skill.skillTypes[SkillType.MinionsAreUndamagable] then
			local probe = facts.Probe(skill)
			local actor = probe and probe.minion
			if actor and not actor.modDB:Flag(nil, "Condition:CannotBeDamaged") and actor.mainSkill.skillFlags.hit then
				local rate = facts.MinionHitRate(skill) * policy.Activity(facts.context, actor.output, "hit")
				if rate > (best or 0) and rate < math.huge then best, name = rate, actor.minionData.name end
			end
		end
	end
	if best then
		return { value = best, requires = { "linkedToMinion" }, reason = string.format("Your %s hits %.2f times per second.", name, best),
			assumption = policy.Scenario("You link the minion that hits most often."), about = { on = "you link your " .. name, onMore = "It hits most often of your minions.", data = { rate = best, unit = "hits" } } }
	end
end, false, "setting", "automatic")
-- The on-hit Blind adapter is its own rule so that the override reset below
-- never proposes its parent as a side effect. "BlindChance" is the only native
-- mod name (ModParser: "chance to blind enemies on hit"); the native enemy
-- state from CalcPerform is handled separately by ConfigAutoConditions.
decision("conditionEnemyBlinded", text.conditionEnemyBlinded.condition,
	"Your hits have to Blind often enough.",
		function(facts)
	-- A Blind PoB already applies (Blind Enemies on Hit) needs no checkbox.
	if not facts.MainHit() or facts.context.derived and facts.context.derived.conditionEnemyBlinded then return end
	local main = facts.context.mainSkill
	local chance = main.skillModList:Sum("BASE", main.skillCfg, "BlindChance")
	for _, line in ipairs(facts.Lines()) do
		local raw = tonumber(line.text:match("^(%d+)%% chance to blind enemies on hit$"))
		if main.skillTypes[SkillType.Attack] then raw = raw or tonumber(line.text:match("^(%d+)%% chance to blind enemies on hit with attacks$")) end
		if line.text == "blind enemies on hit" then raw = 100 end
		chance = math.max(chance, raw or 0)
	end
	if chance <= 0 or facts.env.enemy.modDB:Flag(nil, "Condition:CannotBeBlinded", "BlindImmune", "UnaffectedByBlind") then return end
	local hits = policy.HitRate(facts.context, facts.env.player.output)
	local rate = hits * math.min(100, chance) / 100
	-- Blind lasts 4 seconds. https://poedb.tw/us/Blind
	local assumption = policy.Refresh(facts.context.settings, rate, 4, facts.seconds, policy.EveryHit(chance, hits, 4))
	return { value = true, review = not assumption.automatic, assumption = assumption, reason = "Your hits have " .. chance .. "% chance to Blind.",
		about = { on = assumption.automatic and policy.Wording(assumption.uptime, "your hits keep it Blinded", "your hits Blind it often enough") or nil,
			share = 100 * assumption.uptime, data = { rate = rate, duration = 4 } } }
end, false, "boolean", "automatic")
-- Clearing a user's explicit override is a deliberate choice: always a review row.
decision("overrideBuffBlinded", text.overrideBuffBlinded.condition, text.overrideBuffBlinded.confirmation, function(facts)
	-- The parent is a Blind proposal or a Blind PoB derives itself.
	local parent = facts.context.found.conditionEnemyBlinded or facts.context.derived and facts.context.derived.conditionEnemyBlinded
	local original = (facts.context.originalBuild or facts.context.build).configTab
	if parent and (original.input.overrideBuffBlinded ~= nil or original.placeholder.overrideBuffBlinded ~= nil) then
		return { requires = { "conditionEnemyBlinded" }, reason = "Your build already Blinds the enemy; a manual Blind value replaces that." }
	end
end, false, "default")

-- These are actual source-backed rotation profiles, never inferred intentions.
-- Keep existing cast policies where they do not prove their own source. Bypass
-- defaults are neutralised explicitly: their native default can be true even
-- when no spendable generator exists. The core holds mismatched approvals.
Choices.rotationVars = { }
local function rotation(var, neutral, condition, confirmation, evaluate, keep)
	Choices.structural[var] = true
	Choices.rotationVars[var] = true
	Choices.Define({ var = var, model = "decision", kind = "assisted", neutralValue = neutral,
		condition = condition, confirmation = confirmation, evaluate = evaluate, keepDuringDetection = keep })
end
local function personalMain(facts)
	local skill = facts.context.mainSkill
	return model.Personal(skill) and not skill.skillTypes[SkillType.Channel] and skill or nil
end
rotation("waitForMaxSeals", false,
	text.waitForMaxSeals.condition,
	text.waitForMaxSeals.confirmation, function(facts)
	local skill, out = personalMain(facts), facts.env.player.output
	if not skill or not (facts.Applied(skill, "SupportUnleash") or facts.Applied(skill, "SupportGreaterUnleash"))
		or not skill.skillTypes[SkillType.CanRapidFire] or not skill.skillModList:Flag(nil, "HasSeals")
		or skill.skillModList:Flag(nil, "NoRepeatBonuses") or (out.SealCooldown or 0) <= 0 or (out.SealMax or 0) <= 0 then return end
	local allowed = { { val = false, label = "Cast continuously without waiting for full seals" } }
	if (out.TimeMaxSeals or math.huge) <= facts.seconds then t_insert(allowed, { val = true, label = "Wait for full Unleash seals between casts" }) end
	return { choices = allowed, reason = string.format("%g seals, %.3fs each, %.3fs to fill.", out.SealMax,
		out.SealCooldown, out.TimeMaxSeals, facts.seconds) }
end, true)
rotation("repeatMode", "AVERAGE",
	text.repeatMode.condition,
	text.repeatMode.confirmation, function(facts)
	local skill, out = personalMain(facts), facts.env.player.output
	if not skill or (out.Repeats or 1) <= 1 then return end
	local rate = model.UseRate(facts.context, skill, out)
	if rate <= 0 or 1 / rate > facts.seconds then return end
	return { choices = { { val = "AVERAGE", label = "Complete cycles: average of all repeated hits" },
		{ val = "FINAL", label = "Complete cycles: count only each final hit" } },
		reason = string.format("%g hits per cycle at %.3f/s.", out.Repeats, rate,
			1 / rate, facts.seconds) }
end, true)
rotation("ruthlessSupportMode", "AVERAGE",
	text.ruthlessSupportMode.condition,
	text.ruthlessSupportMode.confirmation, function(facts)
	local skill, out = personalMain(facts), facts.env.player.output
	if not skill or not facts.Applied(skill, "SupportRuthless") then return end
	local count = skill.skillModList:Sum("BASE", skill.skillCfg, "RuthlessBlowMaxCount")
	local rate = model.UseRate(facts.context, skill, out)
	if count <= 0 or rate <= 0 or math.floor(rate * facts.seconds + 1e-8) < count then return end
	return { choices = { { val = "AVERAGE", label = "Average over the whole Ruthless cycle" },
		{ val = "MAX", label = "Count only Ruthless hits at their native reduced frequency" } },
		reason = string.format("One Ruthless hit every %g attacks.", count, rate, facts.seconds, count) }
end, true)
Choices.bypassSkills = mechanics.bypassSkills
for var, skillName in pairs(Choices.bypassSkills) do
	rotation(var, false,
		"The actual personal main " .. skillName .. " uses charges to skip its cooldown.",
		text.bypassCooldown.confirmation, function(facts)
		local skill = personalMain(facts)
		if not skill then return end
		local name = skill.activeEffect.grantedEffect.name
		if name ~= skillName and not (skillName == "Cold Snap" or skillName == "Flicker Strike") then return end
		if name ~= skillName and not name:find(skillName .. " of ", 1, true) then return end
		local charge = (skill.activeEffect.grantedEffect.description or ""):match("bypassed by expending an? (%a+) Charge")
		if not charge then return end
		local natural = facts.context.probeConfig({ [var] = false })
		local out = natural and natural.player.output
		if not out or (out.Cooldown or 0) <= 0 then return end
		local allowed = { { val = false, label = "Use the natural cooldown without spending charges" } }
		local reason = string.format("%s spends %s Charges to skip %.3fs.", name, charge, out.Cooldown)
		local bypass = facts.context.probeConfig({ [var] = true })
		if bypass then
			local actor, bypassSkill = bypass.player, bypass.player.mainSkill
			local rates, reasons, losses = mechanics.ChargeGeneration({
				env = bypass, mainSkill = bypassSkill, probeSkill = facts.context.probeSkill,
				selfHit = bypassSkill.skillFlags.hit and not bypassSkill.minion and not bypassSkill.skillFlags.totem
					and not bypassSkill.skillFlags.trap and not bypassSkill.skillFlags.mine,
				mapping = facts.context.mapping,
				-- Charges are spent only while attacking, so compare with the gains of that time
				pace = setmetatable({ fighting = 1 }, { __index = facts.context.pace }), lines = facts.context.lines,
				settings = facts.context.settings, mainOutputs = facts.context.mainOutputs,
			})
			local rate, demand = rates[charge], model.UseRate(facts.context, bypassSkill, actor.output)
			local maximum, minimum, duration = actor.output[charge .. "ChargesMax"] or 0, actor.output[charge .. "ChargesMin"] or 0,
				actor.output[charge .. "ChargesDuration"] or 0
			local converted = actor.modDB:Flag(nil, charge .. "ChargesConvertTo"
				.. ({ Power = "Absorption", Frenzy = "Affliction", Endurance = "Brutal" })[charge] .. "Charges")
			-- One use per cooldown is free
			demand = math.max(0, demand - 1 / out.Cooldown)
			reason = reason .. string.format("\n%.3f %s Charges/s vs %.3f uses/s that need one.\n", rate, charge, demand)
				.. table.concat(reasons[charge], "\n")
			if maximum > minimum and not converted and not losses[charge] and rate + 1e-8 >= demand
				and rate * math.min(duration, facts.seconds) >= 1 then
				t_insert(allowed, { val = true, label = "Confirm continuous charge generation covers cooldown bypass" })
				reason = reason .. "\nGeneration covers one charge per use."
			else
				reason = reason .. "\nOnly the natural cooldown is offered."
			end
		end
		return { choices = allowed, reason = reason }
	end)
end
M.Choices = Choices

-- ============================================================================
-- Minions: minion sources, calculated life and summon/brand buildup. Selected
-- spectres supply abilities; a generic summon gem or a maximum is not proof.
-- ============================================================================
local Minions = { capabilities = { }, neutralInputs = { } }
local function minionRule(var, condition, confirmation, kind) model.RegisterRule(Minions, var, condition, confirmation, kind) end
minionRule("darkPactSkeletonLife", text.darkPactSkeletonLife.condition, text.darkPactSkeletonLife.confirmation, "automatic")
minionRule("carrionGolemNearbyMinion", text.carrionGolemNearbyMinion.condition, "Your minions fight together.")
local golemPairs = { { "carrionGolemEqualsChaosGolem", "Carrion", "Chaos" }, { "chaosGolemEqualsStoneGolem", "Chaos", "Stone" },
	{ "stoneGolemEqualsCarrionGolem", "Stone", "Carrion" } }
for _, entry in ipairs(golemPairs) do
	minionRule(entry[1], "Enabled " .. entry[2] .. " and " .. entry[3] .. " Golems fit the global limit.", "You summon the same number of both.")
end
minionRule("raiseSpectreEnableBuffs", text.raiseSpectreEnableBuffs.condition, "Your spectre uses its own buffs.")
minionRule("raiseSpectreEnableCurses", "Needs a spectre with a curse.", "Your spectre curses the enemy you fight.")
minionRule("raiseSpectreEnableSummonedUrsaRallyingCry", "Needs Summoned Ursa's Rallying Cry.", "It lasts 4 of every 5 seconds.")
minionRule("raiseSpectreEnableSlashingHorrorEnrage", "Needs Slashing Horror's Enrage.", "It lasts 5 of every 12 seconds.")
minionRule("raiseSpectreEnableSanguimancerDemonLowLife", "Needs the Sanguimancer Demon's buff.",
	"PoB counts your minions on full Life.")
for _, entry in ipairs({ { "configSpectralTigerCount", "Tiger" }, { "configSpectralWolfCount", "Wolf" } }) do
	minionRule(entry[1], "An enabled Summon Spectral " .. entry[2] .. " has a kill or crit trigger.", "Uses how often you trigger it.", "automatic")
end
minionRule("raiseSpidersSpiderCount", text.raiseSpidersSpiderCount.condition, text.raiseSpidersSpiderCount.confirmation)
minionRule("ActiveBrands", text.ActiveBrands.condition, "You keep casting your Brand.", "automatic")
minionRule("targetBrandedEnemy", "Needs a Brand on the target.", "You attack the enemy your Brand is on.")

local baseBrands = { ArmageddonBrand = true, StormBrand = true, BrandSupport = true, PenanceBrand = true, WintertideBrand = true }
-- Cooldowns and durations: https://poedb.tw/us/Summoned_Ursa  https://poedb.tw/us/Slashing_Horror
local specificSpectre = {
	DropBearSummonedRallyingCry = { var = "raiseSpectreEnableSummonedUrsaRallyingCry", label = "Rallying Cry of your Summoned Ursa", buffs = true,
		about = { on = "your Summoned Ursa keeps using it", onMore = "It lasts 4 seconds, every 5 seconds.", share = 80 } },
	AzmeriDualStrikeDemonFireEnrage = { var = "raiseSpectreEnableSlashingHorrorEnrage", label = "Slashing Horror without Enrage", buffs = true,
		about = { on = "it is Enraged for only 5 of every 12 seconds", onMore = "PoB shows your damage without it. Turn this off to see your damage while it is Enraged." } },
	ABTTAzmeriShepherdSpellDamage = { var = "raiseSpectreEnableSanguimancerDemonLowLife", label = "Sanguimancer Demon above low Life",
		about = { on = "PoB counts your minions on full Life" } },
}

function Minions.Detect(context)
	local env, main, emit = context.env, context.mainSkill, context.suggest
	local seconds, out = policy.FightSeconds(context), env.player.output
	local active, lines = { }, { }
	for _, skill in ipairs(env.player.activeSkillList) do if skillEnabled(skill) then t_insert(active, skill) end end
	for _, line in ipairs(context.lines) do
		for text in (StripEscapes(line.text) .. "\n"):gmatch("([^\n]+)\n") do
			t_insert(lines, { text = model.NormalizeLine(text), source = line.source .. "\n" .. text, slot = line.source:match("^(.-):") })
		end
	end
	-- The scanner's probeSkill caches one probe per skill.
	local function probe(skill)
		if skill == main then return env end
		return context.probeSkill(skill)
	end
	local function number(var, expected, reason, on, off)
		if not context.options[var] or expected <= 0 then return end
		local amount = math.floor(expected + 1e-8)
		if off then return context.decline(var, off.off, off.offMore, reason, off) end
		if amount < 1 then return context.decline(var, string.format("you have only %.1f on average", expected), nil, reason) end
		emit(var, reason, false, StripEscapes(context.options[var].label):gsub(":$", "") .. ": " .. amount, amount, nil,
			policy.Scenario(string.format("About %.1f on average.", expected)), nil, nil, { on = on })
	end
	local ownHit = skillEnabled(main) and context.selfHit
	local killRate = model.OwnDamage(main) and policy.KillRate(context, "player") or 0
	local golems, golemFamilies = { }, { }
	local skeletonLives, skeletonUnknown, skeletonAmbiguous, nearby, nearbyReasons = { }, false, false, { }, { }
	local darkPact, bestBrands, targetBrand = false, nil, nil
	for _, skill in ipairs(active) do
		local id, name = skill.activeEffect.grantedEffect.id, skill.activeEffect.grantedEffect.name
		if id == "DarkPact" and skill.skillPart == 2 then darkPact = true end
		if skill.skillTypes[SkillType.Golem] then
			local family = name:gsub(" of .*$", "")
			golemFamilies[family] = true
			for _, pair in ipairs(golemPairs) do if name:match("^Summon " .. pair[2] .. " Golem") then golems[pair[2]] = true end end
		end
		if skill.minion and not skill.minion.hostile then
			local result = probe(skill)
			local actualSpectre = id:match("^RaiseSpectre") and isValueInArray(context.build.spectreList, skill.minion.type)
			local intrinsic = actualSpectre or isValueInArray(skill.activeEffect.grantedEffect.minionList or { }, skill.minion.type)
			local limit = skill.minion.minionData.limit
			local capacity = result and result.player.output[limit or ""] or 1
			capacity = math.max(0, capacity or 0)
			if not skill.skillTypes[SkillType.Golem] then
				local count = intrinsic and capacity or 0
				if not skill.skillFlags.permanentMinion then
					local duration = result and result.player.output.Duration or 0
					local rate = result and model.UseRate(context, skill, result.player.output) or 0
					-- One minion per activation is conservative for multi-summons.
					count = intrinsic and math.min(capacity, rate * math.min(seconds, duration)) or 0
				end
				local key = limit or id .. ":" .. skill.minion.type
				nearby[key] = math.max(nearby[key] or 0, math.floor(count + 1e-8))
				if count > 0 then
					t_insert(nearbyReasons, name .. ": at most " .. math.floor(count + 1e-8) .. " (summon window).")
				end
			end
			if id:match("^SummonSkeleton") then
				local types = 0
				for _, kind in ipairs(skill.minionList or { }) do if kind:lower():find("skeleton", 1, true) then types = types + 1 end end
				local life = result and result.minion and result.minion.output.Life
				if not skill.minion.type:lower():find("skeleton", 1, true) or not life or life <= 0 then skeletonUnknown = true else
					skeletonLives[math.floor(life + 0.5)] = true
					skeletonAmbiguous = skeletonAmbiguous or types ~= 1
				end
			end
			do
				local isSpectre = not not actualSpectre
				local data = skill.minion.minionData
				local buff, curse = false, false
				local definitions = { }
				for _, skillId in ipairs(data.skillList or { }) do definitions[skillId] = env.data.skills[skillId] end
				for _, extra in ipairs(skill.skillModList:List(skill.skillCfg, "ExtraMinionSkill")) do
					if not extra.minionList or isValueInArray(extra.minionList, skill.minion.type) then
						definitions[extra.skillId] = env.data.skills[extra.skillId]
					end
				end
				for _, definition in pairs(definitions) do
					buff = buff or definition.skillTypes[SkillType.Buff] or definition.skillTypes[SkillType.Aura]
					curse = curse or definition.skillTypes[SkillType.Hex] or definition.skillTypes[SkillType.Mark]
						or definition.skillTypes[SkillType.AppliesCurse]
				end
				local minionName = data.name or skill.minion.type
				local source = "Selected friendly " .. (isSpectre and "spectre: " or "minion: ") .. minionName .. "."
				local function own(var, label, about) emit(var, source, false, label, true, nil, policy.Scenario(about.onMore or "Your minion uses its own skills."), nil, nil, copyTable(about)) end
				if isSpectre and buff then own("raiseSpectreEnableBuffs", "Buffs from your spectre", { on = "your Spectre, " .. minionName .. ", gives you its buffs" }) end
				if isSpectre and curse then own("raiseSpectreEnableCurses", "Curses from your spectre", { on = "your Spectre, " .. minionName .. ", curses the enemy" }) end
				for skillId, choice in pairs(specificSpectre) do
					if definitions[skillId] then
						emit(choice.var, source, false, choice.label, true, isSpectre and choice.buffs and { "raiseSpectreEnableBuffs" } or nil,
							policy.Scenario(choice.about.onMore or "Your minion is not damaged."), nil, nil, copyTable(choice.about))
					end
				end
			end
		end
		if skill.skillTypes[SkillType.Brand] then
			local off = unused(context.facts.Use(skill), name)
			if not targetBrand or targetBrand.answer.off and not off then
				targetBrand = { name = name, answer = off or { on = "you attack the enemy your Brand is on" } }
			end
			if baseBrands[id:gsub("Alt[XY]$", "")] and model.IsDirect(skill) then
				local result = probe(skill)
				local calculated = result and result.player.output
				if calculated then
					local duration = math.min(calculated.Duration or 0, calculated.DurationSecondary or calculated.Duration or 0)
					local cap = calculated.ActiveBrandLimit or 0
					local rate = (calculated.CastRate or calculated.Speed or 0) / math.max(1, calculated.Repeats or 1) * policy.Activity(context, calculated)
					if (calculated.Cooldown or 0) > 0 then rate = math.min(rate, 1 / calculated.Cooldown) end
					local count = math.min(cap, rate * math.min(seconds, duration))
					if count > 0 and (not bestBrands or count > bestBrands.count) then
						bestBrands = { count = count, name = name, off = off, duration = duration, rate = rate, cap = cap }
					end
				end
			end
		end
		if id == "RaiseSpiders" or id == "SummonSpectralTiger" or id == "SummonSpectralWolf" then
			local result = probe(skill)
			local calculated = result and result.player.output
			local kind = id == "SummonSpectralTiger" and "tiger" or "wolf"
			local rate, reasons, perTrigger = 0, { }, 1
			if id == "RaiseSpiders" then
				local stats = calcLib.buildSkillInstanceStats(skill.activeEffect, skill.activeEffect.grantedEffect)
				rate = killRate * (stats["chance_to_cast_on_kill_%_target_self"] or 0) / 100
				perTrigger = 2
				t_insert(reasons, "Raise Spiders: two Spiders per kill.")
			else
				for _, line in ipairs(lines) do
					local chance, suffix = line.text:match("^([%d%.]+)%% chance to trigger level %d+ summon spectral " .. kind .. " on critical strike(.*)$")
					if not chance then
						suffix = line.text:match("^trigger level %d+ summon spectral " .. kind .. " on critical strike(.*)$"); chance = suffix and 100
					end
					if chance and ownHit then
						local hits, crit = policy.HitRate(context, out), (out.CritChance or 0) / 100
						local valid = suffix == ""
						if suffix == " with this weapon" then
							local hand = line.slot == "Weapon 1" and 1 or line.slot == "Weapon 2" and 2
							valid = hand and main.skillFlags.attack and main.skillFlags["weapon" .. hand .. "Attack"]
							if valid then
								local hands = (main.skillFlags.weapon1Attack and 1 or 0) + (main.skillFlags.weapon2Attack and 1 or 0)
								hits = hits / math.max(1, hands)
								crit = ((out[hand == 1 and "MainHand" or "OffHand"] or { }).CritChance or out.CritChance or 0) / 100
							end
						end
						if valid then rate = rate + hits * crit * math.min(100, tonumber(chance)) / 100; t_insert(reasons, line.source) end
					elseif line.text:match("^trigger level %d+ summon spectral " .. kind .. " on kill$") and killRate > 0 then
						rate = rate + killRate; t_insert(reasons, line.source)
					end
				end
			end
			if calculated and rate > 0 and skill.minion then
				local cap = calculated[skill.minion.minionData.limit or ""] or 0
				local cooldown, duration = calculated.Cooldown or 0, calculated.Duration or 0
				if cooldown > 0 then rate = math.min(rate, 1 / cooldown) end
				if cap > 0 and duration > 0 then
					local var = id == "RaiseSpiders" and "raiseSpidersSpiderCount" or id == "SummonSpectralTiger" and "configSpectralTigerCount"
						or "configSpectralWolfCount"
					local expected = rate * math.min(seconds, duration)
					number(var, math.min(cap, expected * perTrigger), table.concat(reasons, "\n") .. string.format("\n%.2f/s, %g each, %gs life, cap %g.", rate,
						perTrigger, duration, cap), id == "RaiseSpiders" and "your kills keep raising them" or "you trigger it often enough")
				end
			end
		end
	end
	if darkPact and not skeletonUnknown then
		local life, count = nil, 0
		for value in pairs(skeletonLives) do life, count = value, count + 1 end
		if count == 1 then
			emit("darkPactSkeletonLife", "Dark Bargain casts on your Skeleton."
				.. (skeletonAmbiguous and "" or "\nOnly one Skeleton type applies."), false, "Calculated Skeleton maximum Life: " .. life, life, nil,
				policy.Scenario("You cast it on a Skeleton with full Life."), nil, nil, { on = "PoB knows the Life of your Skeletons" })
		end
	end
	if golems.Carrion then
		local count = 0
		for _, value in pairs(nearby) do count = count + value end
		if count > 0 then
			number("carrionGolemNearbyMinion", count, table.concat(nearbyReasons, "\n"), "your minions fight next to it")
		end
	end
	local familyCount = 0
	for _ in pairs(golemFamilies) do familyCount = familyCount + 1 end
	-- Each Golem gem supplies its own base count (one for ordinary Golems).
	-- Do not mistake a Hordes gem's larger local base for shared extra slots.
	local globalLimit = math.max(0, math.floor(env.player.modDB:Override(nil, "ActiveGolemLimit")
		or ((1 + env.player.modDB:Sum("BASE", nil, "ActiveGolemLimit")) * calcLib.mod(env.player.modDB, nil, "ActiveGolemLimit"))))
	if familyCount > 1 and globalLimit >= familyCount then
		for _, pair in ipairs(golemPairs) do
			if golems[pair[2]] and golems[pair[3]] then
				emit(pair[1], "Golem limit " .. globalLimit .. " fits one of each of "
					.. familyCount .. " families.", false, "As many " .. pair[2] .. " as " .. pair[3] .. " Golems", true, nil,
					policy.Scenario("You summon the same number of each Golem."), nil, nil, { on = "you can have the same number of both", onMore = "PoB assumes you summon the same number of each Golem." })
			end
		end
	end
	if bestBrands then
		number("ActiveBrands", bestBrands.count, string.format("%s: %.2f casts/s, %gs, limit %g.", bestBrands.name, bestBrands.rate,
			bestBrands.duration, bestBrands.cap), "you keep casting " .. bestBrands.name, bestBrands.off)
	end
	if targetBrand then settle(context, "targetBrandedEnemy", "Enabled Brand: " .. targetBrand.name .. ".", targetBrand.answer) end
end

M.Minions = Minions

-- ============================================================================
-- Position: build-created actors and effects provide sources. Occupancy and a
-- first-hit profile are explicit assumptions; geometry is not invented.
-- ============================================================================
local Position = model.Registry()
local function placement(var, mode, condition, confirmation, evaluate, kind)
	Position.Define({ var = var, model = mode, kind = kind or "assisted", condition = condition, confirmation = confirmation, evaluate = evaluate })
end
local function friendly(facts)
	if facts.friendlyPopulation then return facts.friendlyPopulation end
	local groups, damageable, sources = { }, { }, { }
	for _, skill in ipairs(facts.Active()) do
		local actor = skill.minion
		if actor and not actor.hostile then
			local id = skill.activeEffect.grantedEffect.id
			local intrinsic = isValueInArray(skill.activeEffect.grantedEffect.minionList or { }, actor.type)
				or id:match("^RaiseSpectre") and isValueInArray(facts.context.build.spectreList, actor.type)
			local probe = intrinsic and facts.Probe(skill)
			actor = probe and probe.minion
			local key = actor and actor.minionData.limit
			local capacity = key and probe.player.output[key] or 0
			local count = math.max(0, capacity or 0)
			if not skill.skillFlags.permanentMinion then
				local out = probe and probe.player.output
				local rate = out and model.UseRate(facts.context, skill, out) or 0
				count = math.min(count, math.floor(rate * math.min(facts.seconds, out and out.Duration or 0) + 1e-8))
			end
			if count > 0 then
				groups[key] = math.max(groups[key] or 0, count)
				if not skill.skillTypes[SkillType.MinionsAreUndamagable] and not actor.modDB:Flag(nil, "Condition:CannotBeDamaged") then
					damageable[key] = math.max(damageable[key] or 0, count)
				end
				t_insert(sources, skill.activeEffect.grantedEffect.name .. ": " .. count .. " (summon window)")
			end
		end
	end
	local result = { count = 0, damageable = 0, reason = table.concat(sources, "\n") }
	for _, count in pairs(groups) do result.count = result.count + count end
	for _, count in pairs(damageable) do result.damageable = result.damageable + count end
	facts.friendlyPopulation = result
	return result
end
placement("conditionStationary", "amount", text.conditionStationary.condition, "Confirm gaps and clear Always Moving.", function(facts)
	local main, out, stance = facts.context.mainSkill, facts.env.player.output, Advanced.Stance(facts.context)
	if stance.teleports then
		return { amount = 1, assumption = policy.Scenario("You don't walk while you attack."), reason = stance.name .. " teleports you.",
			about = { on = stance.name .. " teleports you, which counts as standing still", onMore = "Each teleport starts the count again." } }
	elseif not stance.stands then
		return { off = stance.why, offMore = "Turn it on if you stand still during your fights." }
	end
	local assumption = policy.Scenario("You stand still while you attack.", "PoB assumes you stand still while you attack.")
	local original = facts.context.originalBuild.configTab
	local moving = original.input.conditionMoving == true
	-- Clearing maps means moving between packs, so only a boss window can be continuous.
	local continuous = not facts.context.mapping and main.skillTypes[SkillType.Channel] and policy.Activity(facts.context, out) == 1 and not moving
	if moving then
		assumption.applyTogether = { "conditionMoving" }
		facts.context.suggest("conditionMoving", "Clears Always Moving for this window.", true, "Clear Always Moving for the stationary window", false, nil,
			{ automatic = false, description = "Confirm the stationary window.",
				applyTogether = { "conditionStationary" } })
	end
	-- PoB shows your damage while you attack. You walk between packs and during the
	-- phases of a boss, so count half of the time you attack in one go.
	local pace = facts.context.pace
	local window = pace.killTime or pace.stretch or pace.tier and policy.BossTime(pace, facts.env) or 0
	local seconds = continuous and facts.seconds or math.max(1, math.floor(math.min(window, facts.seconds) / 2))
	return { amount = seconds, assumption = assumption, review = moving,
		about = not moving and { on = "you stand still while you attack", onMore = not continuous and "PoB counts half of the time you attack in one go." or nil } or nil,
		reason = continuous and ("Your main skill " .. main.activeEffect.grantedEffect.name .. " channels in place for " .. facts.seconds
			.. "s main-skill window.")
			or ("Your main skill " .. main.activeEffect.grantedEffect.name .. " casts in place.") }
end, "automatic")
-- https://www.poewiki.net/wiki/Moving (PoeDb has no page about it)
placement("conditionMoving", "boolean", text.conditionMoving.condition, "Uses how your main skill moves you.", function(facts)
	local context = facts.context
	local stance = Advanced.Stance(context)
	if context.derived and context.derived.conditionMoving or stance.stands and context.originalBuild.configTab.input.conditionMoving == true then return end
	if not stance.moves then
		return { off = stance.why, offMore = "Turn it on if you keep moving during your fights." }
	end
	return { reason = "Your skill moves you: " .. (stance.name or "") .. ".", assumption = policy.Scenario("You keep moving while you attack."), about = { on = stance.why } }
end, "automatic")
placement("multiplierNearbyAlly", "amount", text.multiplierNearbyAlly.condition, text.multiplierNearbyAlly.confirmation, function(facts)
	local population = friendly(facts)
	if population.count > 0 then
		return { amount = population.count, known = true, reason = population.reason, assumption = policy.Scenario("Your minions stay near you."),
			about = { on = "your minions are near you", onMore = "PoB assumes they stay near you." } }
	end
end)
placement("multiplierNearbyCorpse", "amount", text.multiplierNearbyCorpse.condition, text.multiplierNearbyCorpse.confirmation, function(facts)
	local best
	for _, skill in ipairs(facts.Active()) do
		-- Your main skill can also trigger the skill that makes them
		local linked = not skill.minion and skill.skillTypes[SkillType.CreatesCorpse] and facts.Use(skill).kind == "linked"
		if (linked or model.IsDirect(skill)) and not skill.minion and skill.skillTypes[SkillType.CreatesCorpse] then
			local stats, probe = facts.Stats(skill), facts.Probe(skill)
			local out = probe and probe.player.output
			local cap = stats.desecrate_maximum_number_of_corpses or 0
			local perUse = stats.desecrate_number_of_corpses_to_create or (out and out.ProjectileCount or 0)
			local rate = linked and facts.Use(skill).rate or out and model.UseRate(facts.context, skill, out) or 0
			local uses = math.floor(rate * facts.seconds + 1e-8)
			if out and cap > 0 and perUse > 0 and uses > 0 then
				-- A conservative initial budget avoids counting recovery that
				-- arrives after a scheduled cast, while full-pool regen is lost.
				local mana = out.ManaUnreserved or 0
				local life = (out.LifeUnreserved or 0) - 1
				local cost, lifeCost = out.ManaCost or 0, out.LifeCost or 0
				if cost > 0 then uses = math.min(uses, math.floor(mana / cost)) end
				if lifeCost > 0 then uses = math.min(uses, math.floor(life / lifeCost)) end
				if cost > (out.ManaUnreserved or 0) or lifeCost >= (out.LifeUnreserved or 0) then uses = 0 end
				local count = math.min(cap, uses * perUse)
				if count > 0 and (not best or count > best.amount) then
					best = { amount = count, assumption = policy.Scenario("You make them next to the enemy."),
						about = { on = "you make them with " .. skill.activeEffect.grantedEffect.name, onMore = "PoB assumes you use it when you arrive." }, reason = string.format("%s: %g uses in %gs, %g corpses each.", skill.activeEffect.grantedEffect.name, uses,
						facts.seconds, perUse, cap) }
				end
			end
		end
	end
	-- A pack takes several hits, so the first monsters leave corpses next to the rest
	local pace = facts.context.pace
	if not best then
		if (pace.volleys or 0) >= 2 then
			return { amount = 1, reason = string.format("You need about %.0f hits to kill a pack, so there are corpses while you fight.", pace.volleys),
				about = { on = "the first monsters of a pack leave corpses", onMore = string.format("You need about %.0f hits to kill a pack.", pace.volleys) } }
		end
		if facts.context.mapping then return { off = "a pack can die in one hit, before there are corpses" } end
		return { off = "a boss leaves no corpses, and you have no skill that makes them" }
	end
	return best
end, "automatic")
local function link(facts)
	local skill
	for _, active in ipairs(facts.Active()) do if active.skillTypes[SkillType.Link] and model.IsDirect(active) then skill = active break end end
	if not skill or not facts.env.player.modDB:Flag(nil, "Condition:CanLinkToMinions") or friendly(facts).damageable <= 0 then return end
	local probe = facts.Probe(skill)
	if not probe or (probe.player.output.Duration or 0) < facts.seconds then return end
	return skill
end
placement("multiplierLinkedTargets", "amount", text.multiplierLinkedTargets.condition, text.multiplierLinkedTargets.confirmation, function(facts)
	local skill = link(facts)
	if skill then
		return { amount = 1, known = true, requires = { "linkedToMinion" }, reason = skill.activeEffect.grantedEffect.name .. " links your minion.",
			assumption = policy.Scenario("You keep one minion linked."), about = { on = "you link your minion with " .. skill.activeEffect.grantedEffect.name } }
	end
end)
for _, var in ipairs({ "conditionNearLinkedTarget", "conditionBetweenYouAndLinkedTarget" }) do
	placement(var, "boolean", text.linkedTargetPosition.condition, text.linkedTargetPosition.confirmation, function(facts)
		if link(facts) then return { off = "PoB has no source for where your linked minion stands" } end
	end)
end
placement("conditionAtCloseRange", "boolean", text.conditionAtCloseRange.condition, text.conditionAtCloseRange.confirmation, function(facts)
	local main = facts.context.mainSkill
	if not facts.MainHit() then return { off = "you don't hit the enemy yourself" } end
	if not main.skillTypes[SkillType.Melee] then
		return { off = "you attack from further away", offMore = "Turn it on if you use " .. main.activeEffect.grantedEffect.name .. " right next to the enemy." }
	end
	return { known = true, reason = "Your main skill is a melee attack.", assumption = policy.Scenario("You fight next to the enemy."),
		about = { on = "you fight next to the enemy" } }
end)
placement("tornadoShotSecondaryHitChance", "default", text.tornadoShotSecondaryHitChance.condition, text.tornadoShotSecondaryHitChance.confirmation,
	function(facts)
	local original = facts.context.originalBuild.configTab
	if original.input.tornadoShotSecondaryHitChance == nil and original.placeholder.tornadoShotSecondaryHitChance == nil then return end
	for _, skill in ipairs(facts.Active()) do
		if skill.activeEffect.grantedEffect.id == "TornadoShot" and skill.skillPart == 2 then
			local probe = facts.Probe(skill)
			if probe and (probe.player.output.ReturnChance or 0) == 0 then return { reason = "PoB calculates the secondary hit chance for this Tornado Shot." } end
		end
	end
end, "calculated-default")
M.Position = Position

-- ============================================================================
-- Batch: declarative event/time rules. Source adapters supply facts; shared
-- models handle estimation, review policy, native choices and documentation.
-- ============================================================================
local Batch = model.Registry()
local incoming = {
	{ "conditionBeenHitRecently", "rate", "hit",
		"Enemies can hit you." },
	{ "multiplierBeenHitRecently", "rate", "hit count", "Uses the Been Hit Recently rate.", "count" },
	{ "conditionBeenHitByAttackRecently", "attack", "attack hit", "Only incoming attack hits count." },
	{ "conditionHitBySpellDamageRecently", "spellDamage", "spell damage", "Only damaging spell hits count." },
	{ "conditionBeenCritRecently", "critical", "critical hit", "Enemies can land critical hits." },
}
for _, element in ipairs({ "Fire", "Cold", "Lightning" }) do
	t_insert(incoming, { "conditionHitBy" .. element .. "DamageRecently", element, element .. " damage",
		"Enemy hits deal positive " .. element
		.. " hit damage to you." })
end
t_insert(incoming, { "conditionTakenFireDamageFromEnemyHitRecently", "Fire", "enemy Fire damage", "Enemy hits deal Fire damage to you." })
for _, entry in ipairs(incoming) do
	local var, key, label, condition, model = unpack(entry)
	Batch.Define({ var = var, model = model or "event", kind = "automatic", window = 4,
		condition = "Uses your enemy hit rate. " .. condition,
		confirmation = text.incomingEvent.confirmation,
		evaluate = function(facts)
			local hit = facts.Incoming()
			local rate = hit[key] or hit.elemental[key] or 0
			if rate > 0 then return { rate = rate, label = "Recent incoming " .. label, reason = hit.reason .. "\n" .. condition } end
		end,
	})
end
Batch.Define({ var = "conditionBeenSavageHitRecently", model = "event", kind = "automatic", window = 4,
	condition = text.conditionBeenSavageHitRecently.condition,
	confirmation = text.conditionBeenSavageHitRecently.confirmation,
	evaluate = function(facts)
		local hit, out = facts.Incoming(), facts.env.player.output
		if hit.damage <= 0 or (out.Life or 0) <= 0 then return end
		local damage = { }
		for _, kind in ipairs({ "Physical", "Fire", "Cold", "Lightning", "Chaos" }) do damage[kind] = out[kind .. "TakenHit"] or 0 end
		local remaining = facts.context.build.calcsTab.calcs.reducePoolsByDamage(nil, damage, facts.env.player)
		local lost = math.max(0, (out.LifeRecoverable or 0) - remaining.Life)
		if lost / out.Life < 0.15 then return end
		return { rate = hit.damage, reason = hit.reason .. string.format("\nLoses %g Life through the simulated starting pools (%.1f%%).", lost, 100 * lost / out.Life, out.Life) }
	end,
})

-- Effects of your passives and items that come and go on a timer. A grant is the
-- value of the setting and a pattern that captures its duration in seconds.
local function timed(facts, pattern)
	for _, line in ipairs(facts.Paragraphs()) do
		local first, last, duration = line.text:find(pattern)
		if first then
			return tonumber(duration), tonumber(line.text:sub(last + 1):match("^ every (%d+) seconds") or line.text:sub(1, first):match(".*every (%d+) seconds")),
				line.source
		end
	end
end
local function cycle(var, condition, grants, extra)
	Batch.Define({ var = var, model = "setting", kind = "automatic", neutralValue = type(grants[1][1]) ~= "boolean" and 0 or nil, condition = condition,
		confirmation = "On when it is active at least half of the time.", evaluate = function(facts)
		local best = extra and extra(facts)
		for _, grant in ipairs(grants) do
			local duration, period, source = timed(facts, grant[2])
			if duration then
				local about = period and covers(duration / period, "it is active often enough", string.format("It lasts %d seconds, every %d seconds.", duration, period),
					{ duration = duration, rate = 1 / period }) or { off = "PoB has no source for how often it is active" }
				if not best or (about.share or 0) > (best.about.share or 0) then best = { value = grant[1], reason = source, about = about } end
			end
		end
		if best then
			best.review = best.about.on == nil
			best.assumption = not best.review and policy.Scenario("It is active at least half of the time.") or nil
		end
		return best
	end })
end
cycle("buffPendulum", "Needs a timed Pendulum grant.", { { "AREA", "gain %d+%% increased area of effect for (%d+) seconds" },
	{ "DAMAGE", "gain %d+%% increased elemental damage for (%d+) seconds" } })
-- https://poedb.tw/us/Shaper_of_Desolation
cycle("buffConflux", text.buffConflux.condition, { { "CHILLING", "gain chilling conflux for (%d+) seconds" }, { "SHOCKING", "gain shocking conflux for (%d+) seconds" },
	{ "IGNITING", "gain igniting conflux for (%d+) seconds" } }, function(facts)
	if not facts.PersonalKills() then return end
	for _, line in ipairs(facts.Lines()) do
		local chance, duration = line.text:match("(%d+)%% chance to gain elemental conflux for (%d+) seconds when you kill an enemy")
		if chance then
			local rate = policy.KillRate(facts.context, "player") * chance / 100
			local about = { share = 100 * policy.Share(rate, tonumber(duration)), data = { rate = rate, duration = tonumber(duration) } }
			if policy.Refresh(facts.context.settings, rate, tonumber(duration), tonumber(duration)).automatic then about.on = policy.Wording(about.share / 100, "your kills keep it up", "your kills give it often enough")
			else about.off = "you kill too slowly to keep it up" end
			return { value = "ALL", reason = line.source, about = about }
		end
	end
end)
-- Less damage from hits for 5 seconds, then less damage over time for 5 seconds.
-- https://poedb.tw/us/Heartstopper
Batch.Define({ var = "buffHeartstopper", model = "setting", kind = "automatic", neutralValue = 0, condition = "Needs a timed Heartstopper grant.",
	confirmation = "Uses the average of both.", evaluate = function(facts)
	for _, line in ipairs(facts.Lines()) do
		if line.text:match("take %d+%% less damage from hits for %d+ seconds") then
			return { value = "AVERAGE", label = "Heartstopper: average", reason = line.source, assumption = policy.Scenario("Average of both halves."),
				about = { on = "each half is active half of the time", onMore = "PoB counts the average of both." } }
		end
	end
end })
cycle("buffBastionOfHope", "Needs a timed Block grant.", { { true, "%+%d+%% chance to block attack damage for (%d+) seconds?" } })
-- https://poedb.tw/us/Magmatic_Strikes
cycle("buffNgamahuFlamesAdvance", "Needs a timed grant of extra Fire Damage.", { { true, "gain %d+%% of physical damage as extra fire damage for (%d+) seconds" } })
-- 8 seconds of one Keystone, then 8 of the other. https://poedb.tw/us/Augyre
Batch.Define({ var = "conditionHaveAugyre", model = "setting", kind = "automatic", condition = "Needs Augyre.", confirmation = "Choose a Keystone.",
	evaluate = function(facts)
		if not facts.env.player.modDB:Flag(nil, "Condition:HaveAugyre") then return end
		return { value = "EleOverload", review = true, reason = "Your Augyre grants a keystone that changes over time.",
			about = { off = "it switches between two Keystones", offMore = "Each is active half of the time. Choose one to see your damage with it.", share = 50 } }
	end })
-- The boots give a new random roll when you are hit. https://poedb.tw/us/Gamblesprint
Batch.Define({ var = "GamblesprintMovementSpeed", model = "setting", kind = "automatic", neutralValue = 0, condition = "Needs Gamblesprint.",
	confirmation = "Uses PoB's default roll.", evaluate = function(facts)
		if not facts.env.player.modDB:Flag(nil, "Condition:HaveGamblesprint") then return end
		local option = byName.GamblesprintMovementSpeed
		return { value = option.list[option.defaultIndex].val, reason = "Gamblesprint gives a random Movement Speed roll.",
			assumption = policy.Scenario("You have the middle roll."), about = { on = "PoB counts the middle roll", onMore = "You get a new random roll when you are hit." } }
	end })

for _, family in ipairs({ { "Absolution", "absolutionSkillDamageCountedOnce" }, { "Dominating Blow", "dominatingBlowSkillDamageCountedOnce" },
	{ "Holy Strike", "holyStrikeSkillDamageCountedOnce" } }) do
	local name, var = unpack(family)
	Batch.Define({ var = var, model = "boolean", kind = "automatic", condition = "An enabled self-used " .. name .. " with a minion uses Count > 1.",
		confirmation = "Counts your damage once.",
		evaluate = function(facts)
			local needed, safe, reasons = false, true, { }
			for _, skill in ipairs(facts.Active()) do
				if skill.activeEffect.grantedEffect.name:match("^" .. name) and skill.socketGroup and skill.socketGroup.includeInFullDPS then
					local count = facts.SkillCount(skill)
					if count > 1 then
						local compatible = model.IsDirect(skill) and skill.minion and not skill.minion.hostile and not skill.mirage
						for _, effect in ipairs(skill.effectList) do
							if effect.grantedEffect.support and effect.grantedEffect.name:find("Spell Cascade", 1, true) then
								compatible = false
							end
						end
						if not compatible then safe = false end
						needed = true; t_insert(reasons, skill.activeEffect.grantedEffect.name .. ": in Full DPS with Count " .. count)
					end
				end
			end
			if needed and safe then
				return { reason = table.concat(reasons, "\n") .. "\nCounts your damage once." }
			end
		end,
	})
end

M.Batch = Batch

return M
