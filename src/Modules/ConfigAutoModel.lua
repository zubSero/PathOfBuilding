-- Path of Building
--
-- Shared auto-configure model: user preferences, the combat policy, cached
-- build facts and rule registries, the calculation and zero-only profiles,
-- player-facing text, and the computed-default and condition inventories.
-- Depends only on ConfigOptions; every other ConfigAuto module requires this
-- one. Its popups are built by ConfigAutoUI.
local t_insert = table.insert
local t_remove = table.remove
local t_concat = table.concat
local m_min = math.min
local m_max = math.max

local M = { }

-- An enabled skill: not disabled by the engine, its socket group or its gem.
local function skillEnabled(skill)
	return not skill.skillFlags.disable and (not skill.socketGroup or skill.socketGroup.enabled ~= false)
		and (not skill.activeEffect.srcInstance or skill.activeEffect.srcInstance.enabled ~= false)
end
M.SkillEnabled = skillEnabled
function M.ActiveSkills(env)
	local active = { }
	for _, skill in ipairs(env.player.activeSkillList) do if skillEnabled(skill) then t_insert(active, skill) end end
	return active
end

-- Rule and explanation text, keyed by the setting or rule group it belongs to.
local prose = {
	eventRate = "About %.1f times in %.1fs. Active about %.0f%% of the time.",
	chargeAverage = "You gain a charge about every %.1fs and each lasts %gs, so you have about %.1f on average.",
	incomingScenario = "PoB assumes the enemy (%s) hits you %s times per second%s.",
	calculationModes = {
		condition = "Uses your fight settings.",
		explanation = "PoB uses the average here, not a peak or a lucky case.",
	},
	calculationOverrides = {
		condition = "Clears an enabled calculation override.",
		explanation = "Turns off this special override.",
	},
	bloodSacramentReservationEHP = {
		condition = "Restores PoB's reservation default.",
		explanation = "Restores PoB's normal reservation rule.",
	},
	pvp = {
		condition = "Removes a saved PvP override.",
		explanation = "Lets PoB calculate the PvP value.",
	},
	overlap = {
		condition = "Uses one overlapping %s hit.",
		explanation = "PoB counts one hit. Enter more if several overlap.",
	},
	distance = {
		condition = "Uses your %s distance profile.",
		explanation = "PoB assumes this distance to the enemy. You can change it in Fight settings.",
	},
	hoaOverkill = {
		condition = "Needs Herald of Ash.",
		explanation = "Zero without kills.",
	},
	multiplierHallowingFlameStacksRemovedByAlly = {
		condition = "Solo with no allied attackers.",
		explanation = "Zero if no ally can hit the target.",
		zero = "Solo fight with no allied attackers.",
	},
	heraldOfAgonyVirulenceStack = {
		condition = "Zero only if nothing can Poison.",
		explanation = "Comes from how often you poison. If PoB cannot tell, enter the number on the buff.",
		zero = "No enabled skill can Poison.",
	},
	heraldOfTheHivePressure = {
		condition = "Zero only if nothing applies ailments.",
		explanation = "Zero Pressure if you apply no ailments.",
		zero = "No enabled skill applies ailments.",
	},
	overrideCruelty = {
		condition = "Zero only if no Cruelty skill can hit.",
		explanation = "Zero if no Cruelty skill can hit.",
		zero = "No Cruelty skill can hit now.",
	},
	importedChoice = "Import your character for this choice.",
	stunRecently = "PoB needs the Stun threshold of the enemy for this.",
	incomingEvents = "This depends on your %s and how often enemies hit you. PoB assumes %g%% of those hits are %s. It counts when it is true at least %g%% of the time.",
	charges = "How many charges do you keep?",
	recentEvents = "PoB counts this when it is true at least %g%% of the time.",
	effectRefresh = " PoB counts it when it is active at least %g%% of the time.",
}

-- User preferences for the scanner, kept separate from build calculations.
local Preferences = { }
M.Preferences = Preferences
Preferences.fields = {
	{ key = "effectUptime", label = "Effects and recent events: turn on at", unit = "%", default = 50, min = 1, max = 100,
		help = "How much of the time it must be active before PoB counts it. \"Recently\" lasts 4 seconds." },
	{ key = "mappingHitRate", group = "pace", label = "Enemy hits at you in a pack", unit = "/ second", default = 10, min = 0, max = 100,
		help = "Attacks and spells from whole packs." },
	{ key = "mappingPackSize", group = "pace", label = "Monsters in a pack", unit = "monsters", default = 12, min = 0, max = 100,
		help = "0 assumes no kills while mapping." },
	{ key = "mappingMonstersPerHit", group = "pace", label = "Monsters hit by each attack", unit = "monsters", default = 3, min = 1, max = 100,
		help = "Average for your main skill, minions or totems." },
	{ key = "mappingPackDistance", group = "pace", label = "Distance between packs", unit = "metres", default = 30, min = 0, max = 1000,
		help = "You cover it on foot or with your travel skills." },
	{ key = "bossHitsPerSecond", group = "pace", label = "Enemy hits at you in boss fights", unit = "/ second", default = 2, min = 0, max = 100,
		help = "Attacks and spells from the boss." },
	{ key = "incomingAttackShare", group = "pace", label = "Enemy hits that are attacks", unit = "%", default = 50, min = 0, max = 100,
		help = "The rest are spell hits." },
	{ key = "incomingDamageEventRate", group = "pace", label = "Lunaris damage events each second", unit = "/ second", default = 1, min = 0,
		max = 100, help = "Damage events for Aspect of Lunaris." },
	{ key = "mainSkillActivity", group = "pace", label = "Time using your main skill", unit = "%", default = 100, min = 0, max = 100,
		help = "Share of time on your main skill." },
}
Preferences.modelFields = {
	{ key = "meleeDistanceMetres", label = "Melee distance", unit = "metres", default = 1.5, min = 0, max = 100 },
	{ key = "projectileDistanceMetres", label = "Projectile travel distance", unit = "metres", default = 4, min = 0, max = 1000 },
}
Preferences.modelChoices = {
	{ key = "calculationProfile", label = "Calculation profile", default = "AVERAGE",
		list = { { val = "KEEP", label = "Keep my calculation modes" }, { val = "AVERAGE", label = "Average gameplay" },
		{ val = "CAREFUL", label = "Careful survival estimate" } } },
	{ key = "overlapProfile", label = "Overlapping hits", default = "SINGLE",
		list = { { val = "KEEP", label = "Keep my overlap counts" }, { val = "SINGLE", label = "Count one hit" } } },
	{ key = "distanceProfile", label = "Positioning", default = "PROFILE",
		list = { { val = "KEEP", label = "Keep my distances" }, { val = "PROFILE", label = "Use the distances below" } } },
}
Preferences.sampleFields = {
	{ key = "stunSampleThreshold", label = "Target's base Stun threshold", default = 0, min = 0, max = 1e12,
		help = "Target Stun Life; blank if unknown." },
	{ key = "overkillHitDamage", label = "Damage dealt by your killing hit", default = 0, min = 0, max = 1e12,
		help = "Killing hit damage after defences." },
	{ key = "overkillLifeBeforeHit", label = "Target Life just before that hit", default = 0, min = 0, max = 1e12,
		help = "Life left before your killing hit." },
}
local numericFields = { }; for _, field in ipairs(Preferences.fields) do t_insert(numericFields, field) end
for _, field in ipairs(Preferences.modelFields) do t_insert(numericFields, field) end
for _, field in ipairs(Preferences.sampleFields) do t_insert(numericFields, field) end
Preferences.defaults = { askAllAssumptions = false, showDetails = false, assumeSolo = true }
for _, field in ipairs(numericFields) do Preferences.defaults[field.key] = field.default end
for _, field in ipairs(Preferences.modelChoices) do Preferences.defaults[field.key] = field.default end
function Preferences.Normalize(values)
	values = values or { }
	local result = { }
	for _, field in ipairs(numericFields) do
		local number = tonumber(values[field.key])
		if not number or number ~= number or number == math.huge or number == -math.huge then
			number = field.default
		end
		result[field.key] = m_max(field.min, m_min(field.max, number))
	end
	for _, key in ipairs({ "askAllAssumptions", "showDetails" }) do result[key] = values[key] == true or values[key] == "true" end
	result.assumeSolo = values.assumeSolo == nil or values.assumeSolo == true or values.assumeSolo == "true"
	for _, field in ipairs(Preferences.modelChoices) do
		result[field.key] = field.default
		for _, choice in ipairs(field.list) do if choice.val == values[field.key] then result[field.key] = choice.val end end
	end
	return result
end
function Preferences.Validate(values)
	for _, field in ipairs(numericFields) do
		local number = tonumber(values[field.key])
		if not number or number ~= number or number < field.min or number > field.max then
			return nil, field.label .. ": enter a number from " .. field.min .. " to " .. field.max .. ".", field.key
		end
	end
	return Preferences.Normalize(values)
end
function Preferences.Get(owner) return Preferences.Normalize(owner and owner.autoConfigureSettings) end
-- A loaded build can keep its own combat assumptions without changing the
-- user's global options. Display preferences always come from this client.
function Preferences.ForSetup(config, set)
	local settings = Preferences.Get(main)
	if config.autoSavedSettings and (not set or set.autoActivity) then
		local saved = Preferences.Normalize(set and set.autoSettings or config.autoSavedSettings)
		saved.showDetails = settings.showDetails
		return saved
	end
	return settings
end
function Preferences.Key(values, ignoreDisplay)
	values = Preferences.Normalize(values)
	local parts = { tostring(values.askAllAssumptions), tostring(not ignoreDisplay and values.showDetails) }
	t_insert(parts, tostring(values.assumeSolo))
	for _, field in ipairs(numericFields) do t_insert(parts, tostring(values[field.key])) end
	for _, field in ipairs(Preferences.modelChoices) do t_insert(parts, values[field.key]) end
	return t_concat(parts, ":")
end
function Preferences.SaveNode(values)
	local node = { elem = "AutoConfigure", attrib = { } }
	local saved = Preferences.Normalize(values)
	for _, field in ipairs(Preferences.sampleFields) do saved[field.key] = nil end
	for key, value in pairs(saved) do node.attrib[key] = tostring(value) end
	return node
end
Preferences.presets = {
	{ label = "Careful", values = { effectUptime = 80 } },
	{ label = "Normal", values = { effectUptime = 50 } },
	{ label = "Optimistic", values = { effectUptime = 25 } },
}

-- Combat modelling policy: source evidence and expected combat events are
-- separate. These rules propose assumptions, never observations of gameplay.
-- recentWindow is the "recently" window of Configuration conditions;
-- defaultFightSeconds is the modelled fight length when the scan gives none.
local Policy = { recentWindow = 4, defaultFightSeconds = 4 }
M.Policy = Policy
-- The fight time a detector models: the scan's chosen seconds, else the default.
function Policy.FightSeconds(context) return context.seconds or Policy.defaultFightSeconds end
Policy.capabilities = { }
Policy.rateControlled = { conditionHitRecently = true, conditionHitSpellRecently = true }
local function register(names, method)
	for var in names:gmatch("%S+") do Policy.capabilities[var] = { kind = "automatic", method = method } end
end
register("conditionBlockedRecently conditionBlockedAttackRecently conditionBlockedSpellRecently",
	"Uses block chance and enemy hit rate.")
register("conditionSuppressedRecently",
	"Uses suppression and enemy hit rate.")
register("conditionBlockedHitFromUniqueEnemyInPast10Sec",
	"Uses block chance vs a Boss target.")
register("conditionHitRecentlyWithWeapon conditionUsedBrandRecently conditionTotemsKilledRecently conditionMinionsKilledRecently",
	"Uses your main skill's hit/kill rate.")
register("conditionUsedWarcryRecently conditionUsedTravelSkillRecently conditionUsedDashRecently",
	"Assumes regular use if cooldown <= 4s.")

-- Each scan registers the selected player's output and structural projections.
-- Auxiliary probes keep their full rates. Placed minions and totems scale
-- with use for placement, but their subsequent hits have their own cadence.
function Policy.Activity(context, output, kind)
	local activity = context.mainOutputs[output]
	if not activity or (kind == "hit" and activity ~= "hit") then return 1 end
	return context.settings.mainSkillActivity / 100
end

function Policy.RawHitRate(output)
	return m_max(0, output.HitSpeed or output.Speed or 0) * m_max(0, m_min(100, output.HitChance or 100)) / 100
end

function Policy.HitRate(context, output)
	return Policy.RawHitRate(output) * Policy.Activity(context, output, "hit")
end

Policy.chargeTypes = { "Power", "Frenzy", "Endurance" }
local alternativeCharges = { Power = "Absorption", Frenzy = "Affliction", Endurance = "Brutal" }
function Policy.EffectiveCharges(env, charge)
	local resolved = alternativeCharges[charge]
	if not env.player.modDB:Flag(nil, charge .. "ChargesConvertTo" .. resolved .. "Charges") then resolved = charge end
	return env.player.output[resolved .. "Charges"], resolved
end

-- Boss life = monster life x PoB's boss multiplier for that level x 8.4 x the
-- boss's own multiplier. This matches PoeDb for each boss below, averaged here:
-- https://poedb.tw/us/Massier 4.0  https://poedb.tw/us/Master_of_the_Blade 2.8
-- https://poedb.tw/us/The_Shaper 25.6  https://poedb.tw/us/The_Maven 17.55
-- https://poedb.tw/us/The_Eater_of_Worlds 14  https://poedb.tw/us/The_Searing_Exarch 14.3
-- https://poedb.tw/us/Guardian_of_the_Phoenix 13
-- PoB already includes the reduced damage taken of Uber bosses in your damage.
local bossLife = { Boss = 3.4, Pinnacle = 16.9, Uber = 16.9 }
-- Share of the hits of PoB's boss skills which cannot be blocked or suppressed.
local function unblockableShare(tier)
	local total, unblockable = 0, 0
	for _, skill in pairs(tier == "Boss" and { } or data.bossSkills) do
		if skill.speed and skill.DamageType ~= "DamageOverTime" then
			local uber, stats = tier == "Uber", skill.additionalStats or { }
			local rate = 1000 / (uber and skill.UberSpeed or skill.speed)
			local flags = uber and stats.uber or stats.base or { }
			total = total + rate
			if flags.CannotBeBlocked and flags.CannotBeSuppressed then unblockable = unblockable + rate end
		end
	end
	return total > 0 and unblockable / total or 0
end
-- Phases per fight in which you wait before you can attack again, and the
-- seconds of each wait. Rough estimates of ordinary play, not game data.
local bossPhases, phaseTime = { Boss = 0, Pinnacle = 2, Uber = 3 }, 4
local function bossPace(settings, env)
	local tier, level = env.configInput.enemyIsBoss, env.enemyLevel
	local pace = { killRate = 0, fighting = 1, incoming = settings.bossHitsPerSecond, unblockable = unblockableShare(tier) }
	if bossLife[tier] then
		pace.tier, pace.enemyLevel = tier, level
		pace.life = data.monsterLifeTable[level] * data.mapLevelBossLifeMult[level] * 8.4 * bossLife[tier]
		pace.phases, pace.phaseTime = bossPhases[tier], phaseTime
		pace.activity = settings.mainSkillActivity / 100
		local time = Policy.BossTime(pace, env)
		-- Phases split the attack time in equal parts
		pace.stretch = time and pace.phases > 0 and time / (pace.phases + 1) or nil
	end
	return pace
end
-- The attacking actor's output and how many of them attack at once.
local function attackers(env)
	local out = env.damageOutput or env.player.output
	local source = env.minion and not env.minion.hostile and env.minion.output or out
	return source, m_max(1, source ~= out and out.ActiveMinionLimit or env.player.mainSkill.skillFlags.totem and out.TotemsSummoned or 1)
end
-- Time to kill the boss with the finished setup, including its charges.
function Policy.BossTime(pace, env)
	local source, count = attackers(env)
	local dps = (source.CombinedDPS or 0) * count * pace.activity
	return dps > 0 and pace.life / dps or nil, dps
end
-- Mapping alternates between killing one pack and travelling to the next.
-- A monster needs at least one action, and as many as its life takes.
function Policy.Pace(context)
	local settings, env = context.settings, context.env
	if not context.mapping then return bossPace(settings, env) end
	local source, count = attackers(env)
	local activity = settings.mainSkillActivity / 100
	local speed, dps = Policy.RawHitRate(source) * activity, (source.CombinedDPS or 0) * activity
	local pace = {
		enemyLevel = env.enemyLevel, speed = speed, dps = dps, count = count,
		packSize = settings.mappingPackSize, perHit = settings.mappingMonstersPerHit,
		life = data.monsterLifeTable[m_min(env.enemyLevel, #data.monsterLifeTable)] * (data.mapLevelLifeMult[env.enemyLevel] or 1),
		distance = settings.mappingPackDistance,
	}
	if dps > 0 and pace.packSize > 0 then
		pace.volleyTime = m_max(pace.life / dps, speed > 0 and 1 / speed or 0)
		pace.volleys = m_max(1, pace.packSize / (pace.perHit * count))
		pace.killTime = pace.volleys * pace.volleyTime
		M.Travel(context, pace)
		pace.killRate = pace.packSize / (pace.killTime + pace.travel)
		pace.fighting = pace.killTime / (pace.killTime + pace.travel)
		-- Monsters notice you and attack from range during the second half of the trip.
		pace.exposed = (pace.killTime + pace.travel / 2) / (pace.killTime + pace.travel)
	else
		pace.killRate, pace.fighting, pace.exposed = 0, 1, 1
	end
	pace.incoming = settings.mappingHitRate * pace.exposed
	return pace
end
local killActors = { player = true, minion = true, totem = true }
function Policy.KillRate(context, actor)
	return killActors[actor] and context.pace.killRate or 0
end

function Policy.MainKillActor(env)
	local skill = env.player.mainSkill
	if skill.skillFlags.disable then return end
	local actor, output = "player", env.damageOutput or env.player.output
	if env.minion then
		if env.minion.hostile then return end
		actor, output = "minion", env.minion.output
	elseif skill.skillFlags.totem then
		actor = "totem"
	elseif skill.skillFlags.trap or skill.skillFlags.mine or skill.minion then
		return
	end
	if (output.TotalDPS or 0) + (output.TotalDotDPS or output.TotalDot or 0) > 0 then return actor end
end

-- PoB can only turn something on or off, so it counts when it is active for enough of the time.
function Policy.Enough(settings, share) return share * 100 >= settings.effectUptime - 1e-6 end

-- "Recently" is an effect of 4 seconds that every new event renews. `known` is the share
-- of the time when the events do not come at random moments.
function Policy.Rate(settings, rate, window, known)
	window = window or Policy.recentWindow
	local expected, uptime = m_max(0, rate or 0) * window, known or Policy.Share(rate, window)
	return {
		rule = "event-rate", window = window, expected = expected, uptime = uptime, automatic = Policy.Enough(settings, uptime),
		description = string.format(prose.eventRate, expected, window, uptime * 100),
	}
end
-- Kills come a whole pack at a time, with the trip to the next pack in between
function Policy.KillShare(pace, window)
	return pace.killTime and m_min(1, (pace.killTime + window) / (pace.killTime + pace.travel)) or nil
end

-- Gaining a charge refreshes every charge of that type, so a stack is lost only
-- when no gain arrives within one duration. With gains at random moments,
-- at least n charges are up for (1 - e^(-rate * duration))^n of the fight.
-- PoB shows your damage while you attack, so for a boss count the charges at that
-- time. Until one duration after a phase, part of that duration had no gains.
-- PoB needs a whole number, so use the average rounded to the nearest charge.
-- `loseAll` is how often per second you lose every charge at once. You then have n
-- again only when n gains arrive before the next loss.
-- `steady` is the part of the rate that goes on during a phase, such as charges when you block.
function Policy.Charges(rate, duration, cap, pace, loseAll, steady)
	local average, shares, up, steps = 0, { }, { [0] = 1 }, 50
	local function kept(window, n) return (1 - math.exp(-rate * window - (steady or 0) * (duration - window))) ^ n end
	for n = 1, cap do
		up[n] = kept(duration, n)
		if pace.stretch then
			local after = 0
			for step = 1, steps do
				local since = pace.stretch * (step - 0.5) / steps
				after = after + kept(m_min(duration, m_max(since, duration - pace.phaseTime)), n) / steps
			end
			up[n] = (up[n] + pace.phases * after) / (pace.phases + 1)
		end
		if loseAll then up[n] = up[n] * (rate / (rate + loseAll)) ^ n end
	end
	for n = 0, cap do
		if n > 0 then average = average + up[n] end
		t_insert(shares, up[n] - (up[n + 1] or 0))
	end
	local amount = math.floor(average + 0.5)
	return amount, {
		rule = "charge-average", average = average, shares = shares, automatic = amount > 0,
		description = string.format(prose.chargeAverage, 1 / rate, duration, average),
	}
end

-- Every monster in a pack is a new target, so an effect from your hits only helps the
-- later hits on the same monster. Returns the share of those hits that benefit.
-- `speed` is the hit rate of the skill that applies it, when that is not your main skill.
-- `time` is how long the monster lives, when that is not a normal one.
function Policy.MonsterShare(pace, rate, speed, time)
	speed = speed or pace.speed
	if not pace.volleyTime or speed <= 0 then return 1 end
	local hits = m_max(1, (time or pace.volleyTime) * speed)
	local chance = m_min(1, rate / speed)
	if chance <= 0 then return 0, hits end
	return 1 - (1 - (1 - chance) ^ hits) / (chance * hits), hits
end

-- How long each kind of monster lives and how many of your hits it takes. Magic monsters
-- have 148% more life and rare ones 390% more: https://poedb.tw/us/Monster
-- Without hits, such as Righteous Fire, only the time is known.
-- Their own modifiers are left out. `helps` tells if an effect has time to work on it, and
-- `helpsFrom` is the shortest life for which it does.
local rarities = { { "Normal", 1 }, { "Magic", 2.48 }, { "Rare", 4.9 } }
function Policy.Monsters(pace, speed, helps)
	speed = speed or pace.speed
	if not pace.volleyTime then return end
	local list = { }
	for index, rarity in ipairs(rarities) do
		local time = m_max(pace.life * rarity[2] / pace.dps, pace.speed > 0 and 1 / pace.speed or 0)
		list[index] = { name = rarity[1], life = pace.life * rarity[2], time = time, hits = speed > 0 and m_max(1, time * speed) or nil, helps = helps and helps(time) }
	end
	if helps and not list[1].helps and helps(60) then
		local short, long = list[1].time, 60
		for _ = 1, 20 do
			local middle = (short + long) / 2
			if helps(middle) then long = middle else short = middle end
		end
		list.helpsFrom = long
	end
	return list
end

-- Why an effect comes too late for normal monsters, and if it helps against rare ones
function Policy.TooFast(monsters)
	local normal, rare = monsters[1].hits, monsters[3].hits
	if monsters[3].time == monsters[1].time then return "Even rare monsters die in one hit." end
	return string.format(monsters[3].helps and "Normal monsters take about %.1f of these hits. Rare monsters take %.1f, so it helps there."
		or "Normal monsters take about %.1f of these hits and rare monsters %.1f, so it comes too late.", normal, rare)
end

-- Average charges of a skill that spends them: each use spends one with the given
-- chance and then grants a random number, `gain` on average.
function Policy.SpentCharges(gain, spend, cap)
	local grants, left = { }, 1
	local chance = math.exp(-gain)
	for n = 0, cap - 1 do grants[n], left, chance = chance, left - chance, chance * gain / (n + 1) end
	grants[cap] = m_max(0, left)
	local shares = { [0] = 1 }
	for _ = 1, 300 do
		local after = { }
		for held = 0, cap do
			local share = shares[held] or 0
			for used = 0, 1 do
				local chanceUsed = used == 1 and spend or 1 - spend
				local rest = m_max(0, held - used)
				for n = 0, cap do
					local total = m_min(cap, rest + n)
					after[total] = (after[total] or 0) + share * chanceUsed * grants[n]
				end
			end
		end
		shares = after
	end
	local average = 0
	for held = 1, cap do average = average + held * shares[held] end
	return average
end

-- Average Rage of a build that spends it, from second to second in steady combat.
-- spender.perSecond: Rage lost all the time. spender.uses and spender.share: each use
-- sacrifices that share while you have 10 or more. spender.berserk: Berserk starts
-- whenever it is ready and ends without Rage.
-- https://poedb.tw/us/Rage_Vortex  https://poedb.tw/us/Berserk
function Policy.SpentRage(rate, cap, minimum, spender)
	local step, warmUp, length = 1 / data.misc.ServerTickRate, 60, 180
	local rage, total, samples, berserk, ready, use = minimum, 0, 0, nil, 0, 0
	for tick = 1, math.floor((warmUp + length) / step) do
		local time = tick * step
		local loss = spender.perSecond or 0
		if spender.berserk then
			if not berserk and time >= ready and rage >= spender.berserk.minimum then berserk = time end
			if berserk then loss = loss + spender.berserk.loss * spender.berserk.growth ^ (time - berserk) end
		end
		rage = m_min(cap, rage + (rate - loss) * step)
		if spender.share and time >= use then
			use = time + 1 / spender.uses
			if rage >= 10 then rage = rage * (1 - spender.share) end
		end
		if rage <= minimum then
			rage = minimum
			-- Its cooldown does not recover while Berserk is active
			if berserk then berserk, ready = nil, time + spender.berserk.cooldown end
		end
		if time > warmUp then total, samples = total + rage, samples + 1 end
	end
	return total / samples
end

-- Rage in a boss fight. It rises while you attack, `attack` seconds in one go, and drops in
-- the phases once you gained none for `delay` seconds. Hits on you slow that drop. Returns the average while you attack,
-- as PoB shows your damage at that time, and the line of the whole fight.
-- https://poedb.tw/us/Rage
function Policy.RageFight(rage, attack, pace)
	local value, time, total, line = rage.minimum, 0, 0, { { 0, rage.minimum } }
	local function go(seconds, change)
		local limit = change > 0 and rage.cap or rage.minimum
		local moving = change == 0 and seconds or m_min(seconds, (limit - value) / change)
		local reached = value + change * moving
		local area = moving * (value + reached) / 2 + (seconds - moving) * reached
		if moving > 0 then t_insert(line, { time + moving, reached }) end
		if seconds > moving then t_insert(line, { time + seconds, reached }) end
		value, time = reached, time + seconds
		return area
	end
	for part = 0, pace.phases do
		if part > 0 then
			local wait = m_min(rage.delay, pace.phaseTime)
			go(wait, rage.regen)
			go(pace.phaseTime - wait, rage.regen > 0 and rage.regen or -rage.drop)
		end
		total = total + go(attack, rage.gain)
	end
	return total / (attack * (pace.phases + 1)), { line = line, total = time, attack = attack, phases = pace.phases, phaseTime = pace.phaseTime }
end

-- Virulence drops one at a time, after 533ms with none and 12.5ms sooner for each
-- one you have, at least 33ms. PoeDb gives no number: https://poedb.tw/us/Herald_of_Agony
-- These come from https://www.poewiki.net/wiki/Herald_of_Agony
function Policy.Virulence(rate, cap, slower)
	for count = 0, cap - 1 do
		if rate * m_max(33, 533 - 12.5 * count) / 1000 * slower < 1 then return count end
	end
	return cap
end

-- You gain one Intensity per cast and lose one every 0.5 seconds while moving,
-- or all of it when you teleport: https://poedb.tw/us/Intensify_Support
-- `loss` is what you lose each second while standing still. Returns the average
-- a cast benefits from, not counting its own gain, and the total lost per second.
function Policy.Intensity(rate, loss, cap, pace)
	local average, lost = cap, 0
	if loss > 0 then
		-- Gains and losses at random moments, between zero and the maximum
		local sum, total, weight = 0, 0, 1
		for n = 0, cap do
			sum, total = sum + weight, total + n * weight
			weight = weight * rate / loss
		end
		average, lost = total / sum, loss * (1 - 1 / sum)
	end
	if pace.killTime then
		local start = pace.blink and 0 or m_max(0, average - pace.travel / 0.5)
		local casts, total = m_max(1, math.floor(pace.killTime * rate + 1e-8)), 0
		local building = m_min(casts, math.ceil(cap))
		for cast = 1, building do total = total + m_min(average, start + cast - 1) end
		local highest = m_min(average, start + casts)
		lost = lost * pace.fighting + (highest - start) / (pace.killTime + pace.travel)
		average = (total + (casts - building) * average) / casts
	end
	return average, lost
end

-- How much of the time an effect is up, from 0 to 1, when `rate` applications per
-- second arrive at random moments. An effect that you cannot gain again while it is
-- active, such as Elusive, starts over only after it ends: pass `once`.
function Policy.Share(rate, duration, once)
	if (rate or 0) <= 0 or (duration or 0) <= 0 then return 0 end
	if duration == math.huge then return 1 end
	if once then return duration / (duration + 1 / rate) end
	return 1 - math.exp(-rate * duration)
end

-- Some items change your chance to block for the 4 seconds after a block. `states` holds
-- the hits you take with no recent block, after blocking an attack, a spell, or both. This
-- follows how long ago you blocked each kind until the shares no longer change. Returns the
-- average rates and how much of the time you blocked each kind recently, any hit recently
-- and any hit in the past 10 seconds.
function Policy.Blocks(states)
	local step, recent, last = 0.2, 20, 50
	local size, attack, spell = last + 1, { }, { }
	for index, state in ipairs(states) do
		attack[index], spell[index] = 1 - math.exp(-state.attackBlockRate * step), 1 - math.exp(-state.spellBlockRate * step)
	end
	local function stateOf(a, s) return 1 + (a < recent and 1 or 0) + (s < recent and 2 or 0) end
	local now = { }
	for index = 1, size * size do now[index] = 0 end
	now[size * size] = 1
	for _ = 1, 2000 do
		local after, change = { }, 0
		for index = 1, size * size do after[index] = 0 end
		for a = 0, last do
			for s = 0, last do
				local part = now[a * size + s + 1]
				if part > 0 then
					local state = stateOf(a, s)
					local hitA, hitS = attack[state], spell[state]
					local nextA, nextS = m_min(last, a + 1) * size, m_min(last, s + 1) + 1
					after[1] = after[1] + part * hitA * hitS
					after[nextS] = after[nextS] + part * hitA * (1 - hitS)
					after[nextA + 1] = after[nextA + 1] + part * (1 - hitA) * hitS
					after[nextA + nextS] = after[nextA + nextS] + part * (1 - hitA) * (1 - hitS)
				end
			end
		end
		for index = 1, size * size do change = change + math.abs(after[index] - now[index]) end
		now = after
		if change < 1e-6 then break end
	end
	local result = { attackBlockRate = 0, spellBlockRate = 0, attackShare = 0, spellShare = 0, share = 0, longShare = 0 }
	for a = 0, last do
		for s = 0, last do
			local part, state = now[a * size + s + 1], states[stateOf(a, s)]
			result.attackBlockRate = result.attackBlockRate + part * state.attackBlockRate
			result.spellBlockRate = result.spellBlockRate + part * state.spellBlockRate
			if a < recent then result.attackShare = result.attackShare + part end
			if s < recent then result.spellShare = result.spellShare + part end
			if a < recent or s < recent then result.share = result.share + part end
			if a < last or s < last then result.longShare = result.longShare + part end
		end
	end
	result.blockRate = result.attackBlockRate + result.spellBlockRate
	return result
end
-- Blocks per second, also when your chance changes after a block
function Policy.BlockRate(context, output)
	return context.blocks and context.blocks.blockRate or Policy.Incoming(context.settings, output, context.env.configInput.enemyDamageType).blockRate
end

-- The same for an effect with its own duration, such as Blind. `known` is for a cooldown
-- or a 100% chance on every hit.
function Policy.Refresh(settings, rate, duration, seconds, known)
	local result = Policy.Rate(settings, rate, m_min(duration or 0, seconds or math.huge), known or Policy.Share(rate, duration))
	result.effectRefresh = true
	return result
end

-- The share when every hit applies the effect: known when `chance` is 100%, otherwise nil.
function Policy.EveryHit(chance, rate, duration)
	return chance > 99.999 and m_min(1, rate * duration) or nil
end

-- "Keep" is only true for an effect that is almost always active
function Policy.Wording(share, keep, often)
	return share >= 0.95 and keep or often
end

-- Share one total attempt rate between the configured hit types. Avoided hits
-- cannot block or suppress. Reading this scenario never edits enemy settings.
function Policy.Incoming(settings, output, category)
	category = category or "Average"
	local result = { category = category, categories = {}, blockRate = 0, attackBlockRate = 0, spellBlockRate = 0, suppressionRate = 0,
		attackBlockChance = 0, spellBlockChance = 0 }
	local types = category == "Average" and { "Melee", "Projectile", "Spell", "SpellProjectile" } or { category }
	local stoppable = 1 - (settings.incomingUnblockable or 0)
	for _, kind in ipairs(types) do
		if kind == "Untyped" then
			t_insert(result.categories, { kind = kind, rate = settings.incomingHitRate * m_max(0, 1 - (output.UntypedNotHitChance or 0) / 100),
				blockChance = 0 })
		elseif kind == "Melee" or kind == "Projectile" or kind == "Spell" or kind == "SpellProjectile" then
			local attack = kind == "Melee" or kind == "Projectile"
			local share = category == "Average" and (attack and settings.incomingAttackShare or 100 - settings.incomingAttackShare) / 200 or 1
			local rate = settings.incomingHitRate * share * m_max(0, 1 - (output[kind .. "NotHitChance"] or 0) / 100)
			local key = kind == "Melee" and "BlockChance" or kind .. "BlockChance"
			local chance = m_max(0, m_min(100, output["Effective" .. key] or output[key] or 0))
			local blocked = rate * chance / 100 * stoppable
			t_insert(result.categories, { kind = kind, rate = rate, blockChance = chance })
			result.blockRate = result.blockRate + blocked
			local prefix = attack and "attack" or "spell"
			result[prefix .. "BlockRate"] = result[prefix .. "BlockRate"] + blocked
			if rate > 0 then result[prefix .. "BlockChance"] = m_max(result[prefix .. "BlockChance"], chance) end
			if not attack then
				local suppression = m_max(0, m_min(100, output.EffectiveSpellSuppressionChance or output.SpellSuppressionChance or 0))
				result.suppressionRate = result.suppressionRate + rate * suppression / 100 * stoppable
			end
		end
	end
	return result
end

-- `note` says on the card what PoB assumes, when the rule has nothing better to say
function Policy.Scenario(description, note)
	return { rule = "combat-scenario", automatic = true, description = "Combat assumption: " .. description, note = note }
end

function Policy.SkillUse(cooldown, activity)
	activity = activity or 1
	cooldown = type(cooldown) == "number" and activity > 0 and m_max(0, cooldown) / activity or nil
	return {
		rule = "skill-use", cooldown = cooldown, window = Policy.recentWindow,
		automatic = cooldown ~= nil and cooldown <= Policy.recentWindow, note = "PoB assumes you use it regularly.",
		description = "Assumes regular use in combat. "
			.. (cooldown and string.format("Cooldown about %.2fs.", cooldown)
				or "Unknown cooldown; please confirm."),
	}
end

function Policy.WarcryPower(context, output)
	return (output.WarcryPower or 0) > 0 and output.WarcryPower or context.pace.packSize or 0
end
-- With a Warcry in your build, PoB assumes that you use it whenever it is ready. It
-- counts when that covers at least half of the time.
function Policy.Warcry(cooldown, activity, window)
	local use = Policy.SkillUse(cooldown, activity)
	use.window = window or use.window
	use.automatic = use.cooldown ~= nil and use.cooldown <= 2 * use.window
	if use.cooldown and not use.automatic then use.answer = string.format("you can only use it every %.0fs", use.cooldown) end
	return use
end

function Policy.IsRecent(var, label)
	return var:find("Recently", 1, true) or var:find("Past", 1, true)
		or (label or ""):lower():find("recent", 1, true)
end

-- Shared rule execution and cached build facts. The same definition supplies
-- neutralisation, detection, capability metadata, marker explanations and Details text.

-- Capability inventory shared by every detector module: one marker entry and
-- one neutralised input per listed setting.
local function inventory(module)
	module.capabilities = module.capabilities or { }
	module.neutralInputs = module.neutralInputs or { }
end
-- The capability entry for a rule whose text is split into a source condition
-- and a confirmation (the form ConfigAutoInventory.Rules.Get reads back).
local function ruleEntry(condition, confirmation, kind)
	return { kind = kind or "assisted", method = condition .. " " .. (confirmation or ""), rule = { condition = condition, confirmation = confirmation } }
end
function M.Register(module, names, method, kind)
	inventory(module)
	for var in names:gmatch("%S+") do
		module.capabilities[var] = { kind = kind or "automatic", method = method }
		module.neutralInputs[var] = true
	end
end
function M.RegisterRule(module, var, condition, confirmation, kind)
	inventory(module)
	module.capabilities[var], module.neutralInputs[var] = ruleEntry(condition, confirmation, kind), true
end

-- Configuration inputs by var, and the section each belongs to. Built once;
-- every module that needs an option by name reads these instead of rescanning.
M.optionsByName, M.sectionsByName = { }, { }
do
	local section
	for _, option in ipairs(require("Modules.ConfigOptions")) do
		section = option.section or section
		if option.var then M.optionsByName[option.var], M.sectionsByName[option.var] = option, section end
	end
end

-- One modifier-line normalisation for pattern matching: strip colour codes,
-- lower-case, collapse runs of whitespace and trim. The cached build lines and
-- the rule modules' line splitters all produce this text.
function M.NormalizeLine(text)
	return (StripEscapes(text):lower():gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

-- A personal skill: self-used by the player, not a minion's.
function M.Personal(skill) return M.IsDirect(skill) and not skill.minion end
-- The Balance of Terror self-only key for a curse name (one definition for
-- every reader), and whether the build has that curse marked self-only.
function M.BalanceOfTerrorVar(curseName) return "balanceOfTerrorSelfCast" .. curseName:gsub(" ", "") end
function M.SelfOnlyCurse(build, skill)
	return build.configTab.input[M.BalanceOfTerrorVar(skill.activeEffect.grantedEffect.name)]
end
-- Full enemy immunity or avoidance of one ailment. Poison and Bleed are not
-- elemental, so the elemental-ailment immunity and avoidance do not apply.
function M.AilmentImmune(env, name)
	local elemental = name ~= "Poison" and name ~= "Bleed"
	local db = env.enemy.modDB
	return db:Flag(nil, name .. "Immune", elemental and "ElementalAilmentImmune" or nil)
		or db:Sum("BASE", nil, "Avoid" .. name, "AvoidAilments", elemental and "AvoidElementalAilments" or nil) >= 100
end

-- Player activation adapters. Triggered, reserved and proxy skills are not
-- self-used activations; mines are the one reservation that is thrown.
function M.CanActivate(skill)
	return skillEnabled(skill) and not skill.skillData.triggered
		and not skill.skillTypes[SkillType.Triggered] and not skill.skillTypes[SkillType.InbuiltTrigger]
		and (not skill.skillTypes[SkillType.HasReservation] or skill.skillFlags.mine)
end
-- Something else uses this skill for you, such as Manaforged Arrows
function M.IsTriggered(skill)
	return skillEnabled(skill) and (skill.skillData.triggered or skill.skillTypes[SkillType.Triggered] or skill.skillTypes[SkillType.InbuiltTrigger])
		and not skill.skillFlags.trap and not skill.skillFlags.mine and not skill.skillFlags.totem and true or false
end
function M.IsDirect(skill)
	return M.CanActivate(skill) and not skill.skillFlags.trap and not skill.skillFlags.mine and not skill.skillFlags.totem
end
function M.UseRate(context, skill, output)
	if not M.CanActivate(skill) or skill.skillTypes[SkillType.Channel] or skill.skillTypes[SkillType.Vaal] then return 0 end
	local rate
	if skill.skillTypes[SkillType.Instant] then rate = output.Cooldown and output.Cooldown > 0 and 1 / output.Cooldown or 0
	elseif skill.skillFlags.mine then rate = output.MineLayingSpeed
	elseif skill.skillFlags.trap then rate = output.TrapThrowingSpeed
	elseif skill.skillFlags.totem then rate = output.TotemPlacementSpeed
	else rate = (output.Speed or 0) / m_max(1, output.Repeats or 1) end
	local cooldown = skill.skillFlags.trap and output.TrapCooldown or output.Cooldown
	if cooldown and cooldown > 0 then rate = m_min(rate or 1 / cooldown, 1 / cooldown) end
	return m_max(0, rate or 0) * Policy.Activity(context, output)
end
-- Maximum distance of one use in metres, before the gem's own bonuses.
-- https://poedb.tw/us/Leap_Slam  https://poedb.tw/us/Shield_Charge
-- https://poedb.tw/us/Flame_Dash  https://poedb.tw/us/Frostblink
-- PoeDb lists no distance for the rest; those are estimates.
local travelSkills = {
	["Leap Slam"] = 6, ["Leap Slam of Groundbreaking"] = 6, ["Shield Charge"] = 6, ["Flame Dash"] = 6, ["Frostblink"] = 4.2,
	["Frostblink of Wintry Blast"] = 4.2, ["Whirling Blades"] = 4, ["Dash"] = 3, ["Lightning Warp"] = 6, ["Bodyswap"] = 6, ["Bodyswap of Sacrifice"] = 6,
	["Blink Arrow"] = 6, ["Blink Arrow of Bombarding Clones"] = 6, ["Blink Arrow of Prismatic Clones"] = 6,
}
-- How you cover the fixed distance to the next pack: on foot or with the
-- fastest travel skill you can repeat, plus one skill with a cooldown.
function M.Travel(context, pace)
	local walk = data.characterConstants["base_speed"] / 10 * m_max(0.1, context.env.player.output.EffectiveMovementSpeedMod or 1)
	local fastest, speed, blinks = nil, walk, { }
	for _, skill in ipairs(M.ActiveSkills(context.env)) do
		local effect = skill.activeEffect.grantedEffect
		local range = travelSkills[effect.name]
		local probe = range and M.IsDirect(skill) and not skill.skillTypes[SkillType.Triggered] and context.probeSkill(skill)
		if probe then
			local out, stats = probe.player.output, calcLib.buildSkillInstanceStats(skill.activeEffect, effect)
			range = range * (1 + ((stats["skill_maximum_travel_distance_+%"] or 0) + (stats["skill_travel_distance_+%"] or 0)) / 100)
			local cooldown = out.Cooldown or 0
			-- PoB's use rate includes the cooldown. A stored use is ready at once.
			local time = cooldown == 0 and (out.Speed or 0) > 0 and 1 / out.Speed or skill.skillTypes[SkillType.Attack] and out.Time or 0
			if effect.name == "Shield Charge" then
				-- 90% to 109% increased movement speed while charging
				time = m_max(time, range / (walk + data.characterConstants["base_speed"] / 10))
			elseif effect.name == "Lightning Warp" then
				-- The delay is the time to run there, shortened by less duration
				time = time + 0.1 + range / walk * m_max(0, calcLib.mod(probe.player.mainSkill.skillModList, probe.player.mainSkill.skillCfg, "Duration", "PrimaryDuration"))
			end
			if cooldown > 0 then
				t_insert(blinks, { name = effect.name, range = range, time = time, cooldown = cooldown })
			elseif time > 0 and range / time > speed then
				fastest, speed = { name = effect.name, range = range, time = time }, range / time
			end
		end
	end
	pace.walkSpeed, pace.walkTime = walk, pace.distance / walk
	pace.mover, pace.moveTime = fastest, pace.distance / speed
	pace.travel = pace.moveTime
	for _, blink in ipairs(blinks) do
		-- Use it once per trip, or less often when its cooldown is longer.
		blink.uses = m_min(1, (pace.killTime + pace.moveTime) / blink.cooldown)
		local travel = pace.moveTime - blink.uses * (m_min(blink.range, pace.distance) / speed - blink.time)
		if travel < pace.travel then pace.travel, pace.blink = travel, blink end
	end
end
-- The main player's own damage: no minion, totem, trap or mine proxies.
-- Policy.KillRate is only above zero for a skill that does damage.
function M.OwnDamage(main)
	return skillEnabled(main) and not main.minion and not main.skillFlags.totem and not main.skillFlags.trap and not main.skillFlags.mine
end
-- Flasks activated in the Items tab, in slot order. An equipped inactive flask
-- is never activated by a scan.
function M.ActiveFlasks(env, lifeOnly)
	local result = { }
	for item in pairs(env.flasks or { }) do if item.flaskData and (not lifeOnly or (item.flaskData.lifeTotal or 0) > 0) then t_insert(result, item) end end
	local slots = env.itemSlotIndex or { }
	table.sort(result, function(a, b)
		if (slots[a] or 0) ~= (slots[b] or 0) then return (slots[a] or 0) < (slots[b] or 0) end
		return (a.id or 0) < (b.id or 0)
	end)
	return result
end
-- The seconds of a boss fight that a flask covers when you use it whenever you can.
-- You start with full charges, and a boss gives none for kills. Also returns when it is active.
-- https://poedb.tw/us/Flasks  https://poedb.tw/us/Enkindling_Orb
function Policy.FlaskTime(flask, pace)
	local total = pace.bossTime + pace.phases * pace.phaseTime
	if flask.constant or flask.used <= 0 then return total, total, { { 0, total } } end
	-- You only crit while you attack
	local gain = flask.gain + flask.fightGain * pace.bossTime / total
	local time, charges, covered, active = 0, flask.max, 0, { }
	for _ = 1, 1000 do
		if time >= total or flask.duration <= 0 then break end
		if charges < flask.used then
			if gain <= 0 then break end
			time, charges = time + (flask.used - charges) / gain, flask.used
		else
			charges = m_min(flask.max, charges - flask.used + (flask.pauses and 0 or gain * flask.duration))
			covered = covered + m_max(0, m_min(flask.duration, total - time))
			local last = active[#active]
			-- Used again at the moment it ends
			if last and last[2] >= time then last[2] = m_min(total, time + flask.duration)
			else t_insert(active, { time, m_min(total, time + flask.duration) }) end
			time = time + flask.duration
		end
	end
	-- After that many uses the rest of the fight looks the same
	return m_min(total, time < total and time > 0 and gain > 0 and covered / time * total or covered), total, active
end
-- Expected counts are rounded down. Fewer than one expected event offers one
-- only with confirmation. Returns amount, review, belowOne.
function M.Count(expected, review)
	local amount = math.floor(m_max(0, expected or 0) + 1e-8)
	if amount < 1 then return 1, true, true end
	return amount, not not review, false
end
-- Successful applications per second of one ailment by the given hits.
-- Poison and Bleed are not elemental; immunity and full avoidance give zero.
function M.AilmentRate(env, output, hits, name)
	if (hits or 0) <= 0 then return 0 end
	local elemental = name ~= "Poison" and name ~= "Bleed"
	if M.AilmentImmune(env, name) then return 0 end
	local applies
	if name == "Ignite" or not elemental then applies = (output[name .. "DPS"] or 0) > 0
	elseif name == "Freeze" then applies = (output.FreezeCanApply or 0) > 0
	else applies = (output[name .. "HitEffectEstimate"] or 0) > 0 end
	if not applies then return 0 end
	local chance = output[name .. "Chance"] or (name == "Chill" and 100 or 0)
	if (output[name .. "EstimateUsesCrit"] or 0) > 0 then chance = m_min(chance, output.CritChance or 0) end
	return hits * m_min(100, m_max(0, chance)) / 100
end
-- Attacks keep hit damage and Stun duration on individual weapon passes.
-- A missing top-level AverageHit is not evidence of a zero-damage attack.
function M.HitOutputs(output)
	if output.MainHand or output.OffHand then
		local passes = { }
		if output.MainHand then t_insert(passes, output.MainHand) end
		if output.OffHand then t_insert(passes, output.OffHand) end
		return passes
	end
	return { output }
end
function M.HasGeneratingHit(output)
	if Policy.RawHitRate(output) <= 0 then return false end
	for _, pass in ipairs(M.HitOutputs(output)) do if (pass.AverageHit or 0) > 0 and (pass.HitChance or 100) > 0 then return true end end
	return false
end

-- Independent instances expire individually. Refreshing debuffs instead keep
-- their group alive. Resets consume the entire group at the stated threshold.
function M.StackCount(seconds, rule)
	local rate, amount, duration, cap = rule.rate or 0, rule.perEvent or 1, rule.duration or math.huge, rule.cap or math.huge
	if rate <= 0 or amount <= 0 or duration <= 0 or cap < 0 then return end
	local first, interval = rule.first or 1 / rate, 1 / rate
	local stop = m_min(seconds, rule.stop or seconds)
	if first > stop + 1e-8 then return 0 end
	local total = m_max(0, math.floor((stop - first) / interval + 1e-8) + 1)
	if not rule.resetAt and not rule.beforeEvent then
		local alive = total
		if rule.refresh then
			if seconds - (first + (total - 1) * interval) >= duration - 1e-8 then return 0 end
			if interval >= duration then alive = 1 end
		elseif duration < math.huge then
			local expired = m_max(0, math.floor((seconds - duration - first) / interval + 1e-8) + 1)
			alive = m_max(0, total - expired)
		end
		return m_min(cap, alive * amount)
	end
	if total > 100000 then return end -- never return an unfinished simulation
	local births = { }
	for index = 1, total do
		local time = first + (index - 1) * interval
		for i = #births, 1, -1 do if time - births[i] >= duration - 1e-8 then t_remove(births, i) end end
		if rule.beforeEvent and rule.beforeEvent(#births, time) == "reset" then
			births = { }
		else
			if rule.refresh then for i = 1, #births do births[i] = time end end
			for _ = 1, m_min(amount, cap - #births) do t_insert(births, time) end
			if rule.resetAt and #births >= rule.resetAt then births = { } end
		end
	end
	for i = #births, 1, -1 do if seconds - births[i] >= duration - 1e-8 then t_remove(births, i) end end
	return #births
end

function M.Facts(context)
	local facts = { context = context, env = context.env, seconds = Policy.FightSeconds(context) }
	local cached = { }
	function facts.Active()
		if not cached.active then
			cached.active = M.ActiveSkills(context.env)
		end
		return cached.active
	end
	-- The scanner's probeSkill already caches one probe per skill; no second cache here.
	function facts.Probe(skill)
		if skill == context.mainSkill then return context.env end
		return context.probeSkill(skill) or nil
	end
	-- The results of every skill of a minion that deals damage with hits. PoB calculates only
	-- the one selected in the gem, but the minion uses them all.
	function facts.MinionSkills(skill)
		cached.minions = cached.minions or { }
		if cached.minions[skill] then return cached.minions[skill] end
		local result, probe = { }, facts.Probe(skill)
		cached.minions[skill] = result
		for index, used in ipairs(probe and probe.minion and probe.minion.activeSkillList or { }) do
			local other = used == probe.minion.mainSkill and probe or used.skillFlags.hit and context.probeSkill(skill, index)
			if other and M.HasGeneratingHit(other.minion.output) then t_insert(result, { skill = used, output = other.minion.output }) end
		end
		return result
	end
	-- How often one of these minions hits. A skill with a cooldown is used whenever it is ready,
	-- and the others share the time that is left. CastRate leaves the cooldown out.
	function facts.MinionHitRate(skill)
		local rate, free, sum, count = 0, 1, 0, 0
		for _, used in ipairs(facts.MinionSkills(skill)) do
			local hits, out = Policy.RawHitRate(used.output), used.output
			if (out.Cooldown or 0) > 0 then
				rate, free = rate + hits, free - hits / m_max(0.01, out.CastRate or out.MainHand and out.MainHand.CastRate or 1)
			else
				sum, count = sum + hits, count + 1
			end
		end
		return rate + (count > 0 and m_max(0, free) * sum / count or 0)
	end
	-- Your Energy Shield against the enemy's hits, per second. `full` is the share of the time
	-- in which it is full. Leech ends when it is full and then has to build up again:
	-- https://poedb.tw/us/Leech
	function facts.Shield()
		if cached.shield then return cached.shield end
		local out, hit = context.env.damageOutput or context.env.player.output, facts.SingleHit()
		local instant = m_max(0, out.EnergyShieldLeechInstantRate or 0)
		local steady = m_max(0, out.EnergyShieldRegenRecovery or 0) + m_max(0, out.EnergyShieldOnHitRate or 0) + instant
		local cap = m_max(0, (out.EnergyShieldLeechRate or 0) - instant)
		local shield = { amount = out.EnergyShield or 0, loss = hit and hit.esLost * facts.Incoming().damage or 0, gain = steady + cap, full = 0 }
		cached.shield = shield
		if shield.loss <= 0 then shield.full = 1
		elseif shield.loss < shield.gain then
			local growth = ((out.EnergyShieldLeechInstances or 0) > 0 and out.EnergyShieldLeechInstanceRate or out.LifeLeechInstanceRate or 0)
				* (out.EnergyShieldRecoveryRateMod or 1) * Policy.HitRate(context, out)
			local leech, always = cap, context.env.player.modDB:Flag(nil, "CanLeechEnergyShieldOnFullEnergyShield") or cap <= 0 or growth <= 0
			for _ = 1, always and 1 or 50 do
				local recovery = steady + leech
				shield.full = m_max(0, 1 - shield.loss / recovery)
				if shield.full <= 0 or always then break end
				-- The time between two moments of full Energy Shield, with one hit in each
				local busy = shield.loss / recovery / shield.full / facts.Incoming().damage
				local build = cap / growth
				leech = (leech + (busy < build and growth * busy / 2 or cap * (1 - build / (2 * busy)))) / 2
			end
		end
		return shield
	end
	function facts.Lines()
		if not cached.lines then
			cached.lines = { }
			for _, line in ipairs(context.lines or { }) do
				t_insert(cached.lines, { text = M.NormalizeLine(line.text), source = line.source .. "\n" .. line.text })
			end
		end
		return cached.lines
	end
	function facts.Paragraphs()
		if not cached.paragraphs then
			local grouped = { }; cached.paragraphs = { }
			for _, line in ipairs(context.lines or { }) do
				grouped[line.source] = grouped[line.source] or { }
				t_insert(grouped[line.source], StripEscapes(line.text))
			end
			for source, lines in pairs(grouped) do t_insert(cached.paragraphs,
				{ text = M.NormalizeLine(t_concat(lines, " ")), source = source .. "\n" .. t_concat(lines, "\n") }) end
			table.sort(cached.paragraphs, function(a, b) return a.source < b.source end)
		end
		return cached.paragraphs
	end
	function facts.Find(id)
		for _, skill in ipairs(facts.Active()) do if skill.activeEffect.grantedEffect.id == id then return skill end end
	end
	function facts.Applied(skill, id)
		for _, effect in ipairs(skill.effectList or { }) do if effect.grantedEffect.id == id then return effect end end
	end
	function facts.WindowProbe(skill, mode)
		cached.windows = cached.windows or { }
		cached.windows[skill] = cached.windows[skill] or { }
		if cached.windows[skill][mode] ~= nil then return cached.windows[skill][mode] or nil end
		local calcs = context.build.calcsTab.calcs
		local shadow = setmetatable({ }, { __index = context.env.build })
		for index, group in ipairs(context.build.skillsTab.socketGroupList) do if group == skill.socketGroup then shadow.mainSocketGroup = index break end end
		local probe = calcs.initEnv(shadow, "CALCULATOR")
		probe.ailmentEstimates = true
		local candidate
		for i = #probe.player.activeSkillList, 1, -1 do
			local other = probe.player.activeSkillList[i]
			local match = other.activeEffect.srcInstance == skill.activeEffect.srcInstance
				and other.activeEffect.grantedEffect.id == skill.activeEffect.grantedEffect.id
			local remove = mode == "guard" and other.skillTypes[SkillType.Guard] and not match
				or mode == "withoutRF" and other.activeEffect.grantedEffect.id:match("^RighteousFire")
			if remove then t_remove(probe.player.activeSkillList, i) elseif match then candidate = other end
		end
		if not candidate then cached.windows[skill][mode] = false return end
		probe.player.mainSkill = candidate
		if calcs.perform(probe) == false then cached.windows[skill][mode] = false return end
		cached.windows[skill][mode] = probe
		return probe
	end
	function facts.SingleHit(probe, actor)
		probe = probe or context.env; actor = actor or probe.player
		local out = actor.output
		if probe.configInput.enemyDamageType == "DamageOverTime" or (out.ConfiguredNotHitChance or 0) >= 100 or (out.totalTakenHit or 0) <= 0 then return end
		local damage = { }
		for _, kind in ipairs({ "Physical", "Fire", "Cold", "Lightning", "Chaos" }) do damage[kind] = out[kind .. "TakenHit"] or 0 end
		local after = context.build.calcsTab.calcs.reducePoolsByDamage(nil, damage, actor)
		return { before = out, after = after, lifeLost = m_max(0, (out.LifeRecoverable or 0) - after.Life),
			esLost = m_max(0, (out.EnergyShieldRecoveryCap or out.EnergyShield or 0) - after.EnergyShield) }
	end
	function facts.SkillCount(skill)
		local group = skill.socketGroup
		if not group then return 1 end
		if group.groupCount then return group.groupCount end
		for _, gem in pairs(group.gemList) do
			local data = gem.gemData
			if data and (skill.activeEffect.grantedEffect == data.grantedEffect
				or skill.activeEffect.grantedEffect == data.secondaryGrantedEffect) then return gem.count or 1 end
		end
		return 1
	end
	function facts.Stats(skill)
		cached.stats = cached.stats or { }
		if not cached.stats[skill] then cached.stats[skill] = calcLib.buildSkillInstanceStats(skill.activeEffect, skill.activeEffect.grantedEffect) end
		return cached.stats[skill]
	end
	function facts.MainHit()
		local skill = context.mainSkill
		return skillEnabled(skill) and M.IsDirect(skill) and not skill.minion and skill.skillFlags.hit
			and Policy.HitRate(context, context.env.player.output) > 0
	end
	function facts.PersonalKills()
		return Policy.KillRate(context, "player") > 0 and M.IsDirect(context.mainSkill) and Policy.MainKillActor(context.env) == "player"
	end
	-- How you use a skill next to your main skill, and how often per second.
	--  main      the skill you attack with
	--  linked    it triggers your main skill, or your main skill triggers it; `hits` is its hit rate
	--  triggered another skill of yours triggers it; `only` is that skill when PoB knows it
	--  aura      it reserves, so it is always on
	--  support   buff, guard, curse, Mark, warcry, banner or offering: you keep using it.
	--            Not a Vaal skill, because that needs Souls. https://poedb.tw/us/Vaal_Haste
	--  movement  a travel skill; in maps you use it on the way to the next pack
	--  other     only while you also use it; PoB can't know that
	local supportTypes = { "Guard", "Warcry", "Banner", "Offering", "AppliesCurse", "Mark", "Buff" }
	function facts.Use(skill)
		cached.uses = cached.uses or { }
		if cached.uses[skill] then return cached.uses[skill] end
		local use = { kind = "other", rate = 0, only = skill.activeEffect.grantedEffect.name }
		cached.uses[skill] = use
		local env, main, types, pace = context.env, context.mainSkill, skill.skillTypes, context.pace
		local function triggers(source, data) return data.triggerSourceUUID ~= nil and cacheSkillUUID(source, env) == data.triggerSourceUUID end
		local function linked(link)
			local probe = facts.Probe(skill)
			local out = probe and probe.player.output
			use.kind, use.only, use.link, use.output = "linked", nil, link, out
			use.hits = out and Policy.RawHitRate(out) * Policy.Activity(context, context.env.player.output) or 0
			use.rate = use.hits
		end
		if skill == main then
			use.kind, use.only, use.output = "main", nil, env.player.output
			use.rate, use.hits = M.UseRate(context, skill, use.output), Policy.HitRate(context, use.output)
		elseif triggers(skill, main.skillData) then linked("It triggers your main skill.")
		elseif M.IsTriggered(skill) then
			local probe = facts.Probe(skill)
			local data = probe and probe.player.mainSkill.skillData or { }
			if triggers(main, data) then linked("Your main skill triggers it.")
			else
				use.kind, use.only = "triggered", nil
				for _, source in ipairs(facts.Active()) do
					if triggers(source, data) then use.only = source.activeEffect.grantedEffect.name break end
				end
			end
		elseif types[SkillType.HasReservation] and not types[SkillType.Banner] and not skill.skillFlags.mine then use.kind, use.only = "aura", nil
		elseif M.IsDirect(skill) and (types[SkillType.Movement] or types[SkillType.Travel] or types[SkillType.Blink]) then
			use.kind = "movement"
			local cycle = (pace.killTime or 0) + (pace.travel or 0)
			if context.mapping and cycle > 0 then
				if pace.mover and pace.mover.name == use.only then use.rate = math.ceil(pace.distance / pace.mover.range) / cycle
				elseif pace.blink and pace.blink.name == use.only then use.rate = pace.blink.uses / cycle end
			end
		elseif M.IsDirect(skill) then
			for _, name in ipairs(supportTypes) do
				if types[SkillType[name]] and not types[SkillType.Vaal] then use.kind = "support" break end
			end
			if use.kind == "support" then
				use.only = nil
				local probe = facts.Probe(skill)
				use.output = probe and probe.player.output
				-- As often as it is ready, but no sooner than it runs out
				local interval = use.output and m_max(use.output.Cooldown or 0, use.output.Duration or 0) or 0
				if interval > 0 then use.interval, use.rate = interval, 1 / interval end
			end
		end
		return use
	end
	function facts.Taunt()
		if cached.taunt ~= nil then return cached.taunt or nil end
		local out, rate, chanceTotal, reasons, review, warcry = facts.env.player.output, 0, 0, { }, false
		if facts.MainHit() then
			for _, line in ipairs(facts.Lines()) do
				local chance = tonumber(line.text:match("^(%d+)%% chance to taunt enemies on hit$"))
				if chance then chanceTotal = chanceTotal + chance; t_insert(reasons, line.source) end
			end
			rate = Policy.HitRate(context, out) * m_min(100, chanceTotal) / 100
		end
		for _, skill in ipairs(facts.Active()) do
			if skill.skillTypes[SkillType.Warcry] and M.IsDirect(skill)
				and (skill.activeEffect.grantedEffect.description or ""):lower():find("taunt", 1, true) then
				local probe = facts.Probe(skill)
				local cooldown = probe and probe.player.output.Cooldown or 0
				if cooldown > 0 then
					if 1 / cooldown > rate then rate, review = 1 / cooldown, true end
					warcry = m_min(warcry or cooldown, cooldown)
					t_insert(reasons, "Enabled self-used " .. skill.activeEffect.grantedEffect.name .. " taunts; native cooldown " .. cooldown
						.. "s. Confirm target range and actual use.")
				end
			end
		end
		if rate > 0 and not facts.env.enemy.modDB:Flag(nil, "TauntImmune") then cached.taunt = { rate = rate, reason = t_concat(reasons, "\n"),
			review = review, warcry = warcry } else cached.taunt = false end
		return cached.taunt or nil
	end
	-- With your main skill, or a skill that it works together with
	function facts.Ailment(name)
		local best
		if facts.MainHit() then
			local out = facts.env.player.output
			best = { rate = M.AilmentRate(facts.env, out, Policy.HitRate(context, out), name), reason = "Your hits apply " .. name .. "." }
		end
		for _, hitter in ipairs(context.Hitters and context.Hitters() or { }) do
			local rate = hitter.link and M.AilmentRate(facts.env, hitter.output, hitter.hits, name) or 0
			if rate > (best and best.rate or 0) then
				best = { rate = rate, reason = hitter.skill.activeEffect.grantedEffect.name .. " applies " .. name .. ".", skill = hitter.skill, output = hitter.output }
			end
		end
		return best and best.rate > 0 and best or nil
	end
	-- Bleeding on yourself from the attacks that hit you: how often, how long and the source
	-- PoeDb does not say whether a hit that you block counts. This assumes that it doesn't.
	-- https://poedb.tw/us/The_Red_Trail
	function facts.SelfBleed()
		if cached.selfBleed ~= nil then return cached.selfBleed or nil end
		cached.selfBleed = false
		local db, out = context.env.player.modDB, context.combatEnv.player.output
		if db:Flag(nil, "BleedImmune") then return end
		local chance, sources = 0, { }
		for _, line in ipairs(facts.Lines()) do
			local percent = tonumber(line.text:match("^([%d%.]+)%% chance to be inflicted with bleeding when hit by an attack$"))
			if percent then chance = chance + percent; t_insert(sources, line.source) end
		end
		local rate = facts.Incoming().attackDamage * m_min(100, chance) / 100 * (1 - m_min(100, out.BleedAvoidChance or 0) / 100)
		if rate > 0 then
			cached.selfBleed = { rate = rate, duration = data.misc.BleedDurationBase * calcLib.mod(db, nil, "SelfBleedDuration", "SelfAilmentDuration"),
				reason = t_concat(sources, "\n") }
		end
		return cached.selfBleed or nil
	end
	function facts.Incoming()
		if cached.incoming then return cached.incoming end
		local env, out = context.env, context.combatEnv.player.output
		local category = env.configInput.enemyDamageType or "Average"
		local incoming = { category = category, rate = 0, attack = 0, attackDamage = 0, spellDamage = 0, damage = 0, elemental = { }, critical = 0 }
		cached.incoming = incoming
		if category == "DamageOverTime" then return incoming end
		local taken, attacks, spells = Policy.Incoming(context.settings, out, category), 0, 0
		for _, source in ipairs(taken.categories) do
			if source.kind == "Melee" or source.kind == "Projectile" then attacks = attacks + source.rate
			elseif source.kind ~= "Untyped" then spells = spells + source.rate end
		end
		for _, source in ipairs(taken.categories) do
			local kind, rate = source.kind, source.rate
			local attack = kind == "Melee" or kind == "Projectile"
			incoming.rate = incoming.rate + rate
			if attack then incoming.attack = incoming.attack + rate end
			local block = source.blockChance
			-- Your block chance can change after a block, and then these are the averages
			if context.blocks and kind ~= "Untyped" and rate > 0 then
				block = 100 * (attack and context.blocks.attackBlockRate / attacks or not attack and context.blocks.spellBlockRate / spells)
			end
			local damageRate = rate * ((out.BlockEffect or 100) >= 100 and (1 - m_min(100, block) / 100) or 1)
			if (kind == "Spell" or kind == "SpellProjectile") and (out.SpellSuppressionEffect or 0) >= 100 then
				damageRate = damageRate * (1 - m_min(100, out.EffectiveSpellSuppressionChance or 0) / 100)
			end
			incoming.damage = incoming.damage + damageRate
			if attack then incoming.attackDamage = incoming.attackDamage + damageRate end
			if kind == "Spell" or kind == "SpellProjectile" then incoming.spellDamage = incoming.spellDamage + damageRate end
		end
		if (out.totalTakenHit or 0) <= 0 then incoming.damage, incoming.spellDamage = 0, 0 end
		for _, element in ipairs({ "Fire", "Cold", "Lightning" }) do
			incoming.elemental[element] = (out[element .. "TakenHit"] or 0) > 0 and incoming.damage or 0
		end
		incoming.critical = incoming.rate * m_max(0, m_min(100, out.EnemyCritChance or 0)) / 100
		local mix = category == "Average" and string.format(" with %g%% attacks and %g%% spells", context.settings.incomingAttackShare,
			100 - context.settings.incomingAttackShare) or ""
		incoming.reason = string.format(prose.incomingScenario, category, formatRound(context.settings.incomingHitRate, 1), mix, incoming.rate, incoming.attack,
			incoming.spellDamage)
		return incoming
	end
	return facts
end

local modelRules = {
	setting = "Native value only.",
	state = "Needs a real granting source.",
	decision = "You choose; nothing is guessed.",
	default = "Clears the override for PoB's value.",
	event = "Auto at the expected-event threshold.",
	count = "Expected count, rounded down.",
	choice = "You choose the option.",
	boolean = "Checks source and activation.",
	elapsed = "Elapsed time of one application.",
	stack = "Stacks built from zero.",
	amount = "Amount from the native budget.",
}
function M.Registry()
	local registry = { definitions = { }, capabilities = { }, neutralInputs = { } }
	function registry.Register(names, method, kind) M.Register(registry, names, method, kind) end
	function registry.Define(definition)
		assert(not registry.capabilities[definition.var], "Duplicate auto-config rule: " .. definition.var)
		assert(modelRules[definition.model] and definition.evaluate and definition.condition)
		registry.capabilities[definition.var] = ruleEntry(definition.condition .. " " .. modelRules[definition.model], definition.confirmation, definition.kind)
		t_insert(registry.definitions, definition)
	end
	function registry.Neutralize(config)
		for _, definition in ipairs(registry.definitions) do
			if not definition.keepDuringDetection then config.input[definition.var], config.placeholder[definition.var] = definition.neutralValue, nil end
		end
	end
	function registry.Detect(context)
		local facts = context.facts or M.Facts(context)
		for _, definition in ipairs(registry.definitions) do
			local result = definition.evaluate(facts)
			local function suggest(var, reason, review, label, value, requires, assumption, choices, activation)
				return context.suggest(var, reason, review, label, value, requires, assumption, choices, activation, result.about)
			end
			if result and result.off then
				context.decline(definition.var, result.off, result.offMore, result.reason, result.about)
			elseif result then
				local review = definition.kind ~= "automatic" and not result.known or not not result.review
				local label, value, assumption = result.label or StripEscapes(context.options[definition.var].label), result.value, result.assumption
				if definition.model == "setting" then
					suggest(definition.var, result.reason, review, label, result.value, result.requires, assumption)
				elseif definition.model == "state" and type(result.value) == "boolean" then
					suggest(definition.var, result.reason, review, label, result.value, result.requires, assumption, nil, result.activation)
				elseif definition.model == "decision" or definition.model == "state" then
					local choices = result.choices or { }
					if #choices > 0 then suggest(definition.var, result.reason, true, "Choose " .. label:gsub(":$", ""), choices[1].val,
						result.requires, result.assumption, choices) end
				elseif definition.model == "default" then
					suggest(definition.var, result.reason, review, label, context.defaultValue, result.requires, assumption)
				elseif definition.model == "stack" or definition.model == "amount" then
					local amount = definition.model == "stack" and M.StackCount(facts.seconds, result) or result.amount
					if amount and amount >= 0 and amount < math.huge then
						value = math.floor(amount + 1e-8)
						if result.cap then value = m_min(value, result.cap) end
						if value > 0 or result.allowZero then
							assumption = assumption or Policy.Scenario("Starts at zero; confirm the window.")
							assumption.automatic = not review
							local before = context.found and context.found[definition.var]
							suggest(definition.var, result.reason, review, label:gsub(":$", "") .. ": " .. value, value, result.requires,
								assumption, nil, result.activation)
							-- A dependent proposal is retargeted only once this one is
							-- actually accepted; a filtered or superseded suggestion
							-- must not alter another rule's output.
							local dependent, accepted = result.dependent, context.found and context.found[definition.var]
							if dependent and accepted and accepted ~= before then
								local target = context.found[dependent.var]
								if target then
									target.value, target.label = dependent.value, dependent.label or target.label
									if dependent.reason then target.reason = target.reason .. "\n" .. dependent.reason end
								end
							end
						end
					end
				elseif definition.model == "event" or definition.model == "count" then
					local window = m_min(facts.seconds, definition.window or Policy.recentWindow)
					local rate = result.rate or 0
					if rate > 0 then
						assumption = Policy.Rate(facts.context.settings, rate, window)
						if definition.model == "count" then
							value, review = M.Count(assumption.expected, review)
							if result.cap then value = m_min(result.cap, value) end
							label = label:gsub(":$", "") .. ": " .. value
							assumption.description = assumption.description
								.. " Rounded down."
						else review = review or not assumption.automatic end
						assumption.automatic = not review
						suggest(definition.var, result.reason, review, label, value, result.requires, assumption)
					end
				elseif definition.model == "elapsed" then
					local elapsed, duration = result.elapsed or facts.seconds, result.duration or 0
					if elapsed >= 0 and duration > 0 and (elapsed < duration or result.upkeep) then
						value = math.floor((result.percent and m_min(100, 100 * elapsed / duration) or elapsed) + 1e-8)
						if result.cap then value = m_min(value, result.cap) end
						if value > 0 then
							label = label:gsub(":$", "") .. ": " .. value
							assumption = result.assumption or Policy.Scenario("Confirm one uninterrupted window of " .. duration
								.. "s.")
							suggest(definition.var, result.reason, review, label, value, result.requires, assumption)
						end
					end
				elseif definition.model == "choice" then
					local choices = { }
					for _, option in ipairs(context.options[definition.var].list) do
						if not result.allowed or result.allowed[option.val] then t_insert(choices, { val = option.val, label = option.label }) end
					end
					if #choices > 0 then suggest(definition.var, result.reason, true, "Choose " .. label:gsub(":$", ""), choices[1].val,
						result.requires, assumption, choices) end
				else
					assert(value == nil or type(value) == "boolean", "Boolean auto-config rule returned a non-boolean: " .. definition.var)
					suggest(definition.var, result.reason, review, label, value, result.requires, assumption)
				end
			end
		end
	end
	return registry
end
-- Profile rules (Profiles, Uncertain) keep the user's value during detection
-- and carry a plain explanation that Text reads back.
local function defineProfile(registry, var, model, condition, confirmation, explanation, evaluate)
	registry.explanations[var] = explanation
	registry.Define({ var = var, model = model, kind = "assisted", keepDuringDetection = true, condition = condition, confirmation = confirmation,
		evaluate = evaluate })
end

-- Shared modelling policies are explicit assumptions, never character facts.
local Profiles = M.Registry()
M.Profiles = Profiles
Profiles.structural, Profiles.explanations, Profiles.defaultVars = { }, { }, { }
Profiles.geometry = { }
function Profiles.KeepsSetting(var, settings)
	if not Profiles.structural[var] then return false end
	local geometry = Profiles.geometry[var]
	if geometry == "distance" then return settings.distanceProfile == "KEEP" end
	if geometry == "overlap" then return settings.overlapProfile == "KEEP" end
	return settings.calculationProfile == "KEEP"
end
function Profiles.GetStatus(var, settings)
	if Profiles.KeepsSetting(var, settings) then return "Kept by your fight settings" end
	if not Profiles.geometry[var] then return "Matches your fight settings" end
end
local function define(var, mode, condition, text, evaluate)
	Profiles.structural[var] = true
	defineProfile(Profiles, var, mode, condition, "Check your fight settings.", text, evaluate)
end
local averages = { ailmentMode = "AVERAGE", physMode = "AVERAGE", lifeRegenMode = "AVERAGE", resourceGainMode = "AVERAGE",
	EHPUnluckyWorstOf = 1, armourCalculationMode = "AVERAGE", warcryMode = "AVERAGE", pactMode = "AVERAGE",
		ChanceToIgnoreEnemyPhysicalDamageReductionMode = "AVERAGE" }
for var, value in pairs(averages) do
	define(var, "choice", prose.calculationModes.condition, prose.calculationModes.explanation, function(facts)
		local profile = facts.context.settings.calculationProfile
		if profile == "KEEP" then return end
		local target = profile == "CAREFUL" and var == "EHPUnluckyWorstOf" and 4 or value
		local option = facts.context.options[var]
		local current = facts.context.originalBuild.configTab.input[var]
		if current == nil then current = option.list[option.defaultIndex or 1].val end
		if current == target then return end
		return { allowed = { [target] = true }, reason = "The " .. profile .. " model uses " .. tostring(target)
			.. " for this setting." }
	end)
end
for _, var in ipairs({ "DisableEHPGainOnBlock", "EVBypass", "ignoreItemDisablers", "ignoreJewelLimits", "EEIgnoreHitDamage" }) do
	define(var, "state", prose.calculationOverrides.condition, prose.calculationOverrides.explanation, function(facts)
		if facts.context.settings.calculationProfile == "KEEP" or facts.context.originalBuild.configTab.input[var] ~= true then return end
		return { value = false, reason = "Clears this calculation override." }
	end)
end
define("bloodSacramentReservationEHP", "state", prose.bloodSacramentReservationEHP.condition, prose.bloodSacramentReservationEHP.explanation, function(facts)
	-- Relic of the Pact grants the skill with id "BloodSacramentUnique" (Data/Skills/other.lua).
	if facts.context.settings.calculationProfile == "KEEP" or not facts.Find("BloodSacramentUnique") then return end
	local option = facts.context.options.bloodSacramentReservationEHP
	local target = option.defaultState == true
	if facts.context.originalBuild.configTab.input.bloodSacramentReservationEHP == target
		or facts.context.originalBuild.configTab.input.bloodSacramentReservationEHP == nil then return end
	return { value = target, reason = "Restores Blood Sacrament's default." }
end)
for _, var in ipairs({ "multiplierPvpTvalueOverride", "multiplierPvpDamage" }) do
	Profiles.defaultVars[var] = true
	define(var, "default", prose.pvp.condition, prose.pvp.explanation, function(facts)
		if facts.context.settings.calculationProfile == "KEEP" then return end
		local config = facts.context.originalBuild.configTab
		if config.input[var] == nil and config.placeholder[var] == nil then return end
		return { reason = "Removes the manual PvP value." }
	end)
end
local skills = { curseOverlaps = "Doom Blast", perforateSpikeOverlap = "Perforate", ShrapnelBallistaProjectileOverlap = "Shrapnel Ballista",
	stormRainBeamOverlap = "Storm Rain", toxicRainPodOverlap = "Toxic Rain" }
for var, name in pairs(skills) do
	Profiles.geometry[var] = "overlap"
	define(var, "amount", string.format(prose.overlap.condition, name), prose.overlap.explanation, function(facts)
		if facts.context.settings.overlapProfile ~= "SINGLE" then return end
		for _, skill in ipairs(facts.Active()) do
			local actual = skill.activeEffect.grantedEffect.name
			if actual == name or (var == "perforateSpikeOverlap" or var == "ShrapnelBallistaProjectileOverlap" or var == "toxicRainPodOverlap")
				and actual:sub(1, #name + 4) == name .. " of " then
				local probe = facts.Probe(skill)
				local out = probe and probe.player.output
				local blood = var ~= "perforateSpikeOverlap" or actual == "Perforate of Bloodshed" or probe and probe.player.modDB:GetCondition("BloodStance")
				if blood and out and (out.TotalDPS or out.AverageHit or 0) > 0 then
					local assumption = Policy.Scenario("Models one overlapping hit.")
					assumption.automatic = false
					return { amount = 1, assumption = assumption, reason = "Actual enabled " .. actual
						.. " deals damage; one overlap is used." }
				end
			end
		end
	end)
end
for _, entry in ipairs({ { "meleeDistance", "meleeDistanceMetres", "melee" }, { "projectileDistance", "projectileDistanceMetres", "projectile" } }) do
	local var, setting, kind = unpack(entry)
	Profiles.geometry[var] = "distance"
	define(var, "amount", string.format(prose.distance.condition, kind), prose.distance.explanation, function(facts)
		if facts.context.settings.distanceProfile ~= "PROFILE" then return end
		local skill, out = facts.context.mainSkill, facts.env.player.output
		if not skill.skillFlags[kind] or (out.TotalDPS or out.AverageHit or 0) <= 0 then return end
		local distance = facts.context.settings[setting]
		local units = distance * 10
		if math.abs(units - math.floor(units + 0.5)) > 1e-7 then return end
		return { amount = units, allowZero = true, label = StripEscapes(facts.context.options[var].label) .. " (" .. distance .. " metres)",
			reason = "PoB assumes a distance of " .. distance .. " metres for your main " .. kind .. " skill.",
				assumption = { automatic = false, description = "Uses your positioning profile." },
				about = { on = string.format("PoB assumes you are %g metres away", distance), onMore = "You can change it in Fight settings." } }
	end)
end

-- Absence/zero rules do not pretend to solve unknown positive quantities.
local Uncertain = M.Registry()
M.Uncertain = Uncertain
Uncertain.limited, Uncertain.explanations = { }, { }
Uncertain.sampleDerived = { hoaOverkill = true }
local function define(var, condition, explanation, evaluate)
	local sample = Uncertain.sampleDerived[var]
	Uncertain.limited[var] = true
	defineProfile(Uncertain, var, "amount", condition .. (sample and " Positive amount needs a hit sample."
		or " Zero only without generation."),
		sample and "Confirm both numbers are for one kill."
			or "Confirm a fresh window without stacks.", explanation, evaluate)
end
local function zero(reason)
	return { amount = 0, allowZero = true, reason = reason, assumption = { automatic = false,
		description = "Confirm a fresh fight window." } }
end
local function noApplyingHit(facts, test)
	for _, skill in ipairs(facts.Active()) do
		if skill.skillFlags.hit then
			local probe = facts.Probe(skill)
			local actor = probe and (skill.minion and probe.minion or probe.player)
			if not actor or not actor.output then return false end -- unknown is not zero
			if test(actor.output) then return false end
			for _, pass in ipairs(M.HitOutputs(actor.output)) do if test(pass) then return false end end
		end
	end
	return true
end
define("hoaOverkill", prose.hoaOverkill.condition, prose.hoaOverkill.explanation, function(facts)
	if not facts.Find("HeraldOfAsh") then return end
	if not facts.context.mapping then return zero("Herald of Ash with no kills: zero.") end
	local hit, life = facts.context.settings.overkillHitDamage, facts.context.settings.overkillLifeBeforeHit
	if life <= 0 or hit < life or not facts.MainHit() or not facts.PersonalKills() then return end
	return { amount = hit - life, allowZero = true, reason = string.format("Hit %g minus %g Life = %g overkill.", hit, life, hit - life),
		assumption = { automatic = false, description = "Uses your killing-hit sample." } }
end)
define("multiplierHallowingFlameStacksRemovedByAlly", prose.multiplierHallowingFlameStacksRemovedByAlly.condition,
	prose.multiplierHallowingFlameStacksRemovedByAlly.explanation, function(facts)
	if not facts.context.settings.assumeSolo then return end
	for _, skill in ipairs(facts.Active()) do
		if skill.minion or skill.skillFlags.totem or skill.skillFlags.trap or skill.skillFlags.mine then return end
	end
	return zero(prose.multiplierHallowingFlameStacksRemovedByAlly.zero)
end)
define("heraldOfAgonyVirulenceStack", prose.heraldOfAgonyVirulenceStack.condition, prose.heraldOfAgonyVirulenceStack.explanation, function(facts)
	local herald, unknown = facts.Find("HeraldOfAgony")
	for _, skill in ipairs(herald and facts.Active() or { }) do
		-- PoB has no rate for skills that an ally triggers. https://poedb.tw/us/Intuitive_Link
		local output = not unknown and M.IsTriggered(skill) and not skill.minion and skill.skillFlags.hit and facts.Probe(skill)
		output = output and output.player.output
		if output and Policy.RawHitRate(output) == 0 and (output.PoisonChance or 0) > 0 then unknown = skill end
	end
	if herald and not unknown and noApplyingHit(facts, function(out) return (out.PoisonDPS or 0) > 0 and (out.PoisonChance or 0) > 0 end) then
		local none = zero(prose.heraldOfAgonyVirulenceStack.zero)
		none.about = { off = "your skills don't Poison the enemy" }
		return none
	end
	local poison, poisoner = herald and facts.Ailment("Poison"), facts.context.mainSkill
	poisoner = poison and poison.skill or poisoner
	if herald and not facts.MainHit() then
		-- The Agony Crawler needs your own poisons, so count your skill that poisons most often
		for _, skill in ipairs(facts.Active()) do
			local probe = not skill.minion and skill.skillFlags.hit and not skill.skillTypes[SkillType.Vaal] and facts.Probe(skill)
			local rate = probe and M.AilmentRate(facts.env, probe.player.output, Policy.RawHitRate(probe.player.output), "Poison") or 0
			if rate > (poison and poison.rate or 0) then poison, poisoner = { rate = rate }, skill end
		end
	end
	local cap = facts.env.player.modDB:Sum("BASE", nil, "Multiplier:VirulenceStacksMax")
	if not poison and unknown and cap > 0 then
		return { amount = 1, review = true, reason = string.format("%s can Poison, but PoB can't tell how often it is triggered.",
			unknown.activeEffect.grantedEffect.name), about = { ask = "How much Virulence do you see in game?",
				offMore = "PoB has no source for how often " .. unknown.activeEffect.grantedEffect.name .. " is triggered. Click to enter your own number." } }
	end
	if not herald or cap <= 0 then return end
	if not poison then return { off = "your main skill doesn't Poison the enemy", reason = "Herald of Agony needs Poison from your skills." } end
	local slower = 1
	for _, line in ipairs(facts.Lines()) do
		local percent, direction = line.text:match("^you lose virulence ([%d%.]+)%% (%a+)$")
		if percent then slower = slower * (direction == "slower" and 1 / m_max(0.01, 1 - percent / 100) or 1 / (1 + percent / 100)) end
	end
	-- Virulence rises within a second or two, so travel time matters more than the start
	local rate = poison.rate * facts.context.pace.fighting * (facts.context.pace.perHit or 1)
	local amount = Policy.Virulence(rate, cap, slower)
	if amount > 0 then
		return { amount = amount, known = true, reason = string.format("%s poisons about %.1f times per second. That keeps about %d Virulence, maximum %d.",
			poisoner.activeEffect.grantedEffect.name, rate, amount, cap),
			assumption = Policy.Scenario("You keep poisoning enemies.") }
	end
	return { off = "you Poison the enemy too rarely", reason = string.format("%s poisons about %.1f times per second.", poisoner.activeEffect.grantedEffect.name, rate) }
end)
define("heraldOfTheHivePressure", prose.heraldOfTheHivePressure.condition, prose.heraldOfTheHivePressure.explanation, function(facts)
	if not facts.Find("HeraldOfTheBreach") then return end
	local absent = noApplyingHit(facts, function(out)
		for _, kind in ipairs({ "Poison", "Bleed", "Ignite" }) do if (out[kind .. "DPS"] or 0) > 0 and (out[kind .. "Chance"] or 0) > 0 then return true end end
		if (out.FreezeCanApply or 0) > 0 then return true end
		for _, kind in ipairs({ "Chill", "Shock", "Scorch", "Brittle", "Sap" }) do if (out[kind .. "HitEffectEstimate"] or 0) > 0 then return true end end
		return false
	end)
	if absent then return zero(prose.heraldOfTheHivePressure.zero) end
end)
define("overrideCruelty", prose.overrideCruelty.condition, prose.overrideCruelty.explanation, function(facts)
	local supported = false
	for _, skill in ipairs(facts.Active()) do
		if skill.baseSkillModList:Flag(skill.skillCfg, "Cruelty") then
			supported = true
			local probe = facts.Probe(skill)
			local out = probe and probe.player.output
			if not out or M.HasGeneratingHit(out) then return end
		end
	end
	if supported then return zero(prose.overrideCruelty.zero) end
end)

-- Short player-facing explanations. Full source rules are shown in Details and
-- are available through the optional calculation-details preference.
local Text = { }
M.Text = Text
local specific = {
	buffOnslaught = "What gives you Onslaught?",
	minionBuffOnslaught = "Do minions keep Onslaught from kills?",
	conditionFullMana = "Are you at full mana when it matters?",
	conditionFullEnergyShield = "Are you still at full Energy Shield?",
	conditionHaveEnergyShield = "Do you still have Energy Shield?",
	minionsConditionFullEnergyShield = "Is your minion at full Energy Shield?",
	conditionStationary = "How long do you stand still?",
	conditionConvergence = "Enable to see your Convergence boost.",
	summonLightningGolemEnableWrath = "Does the Golem's aura reach you?",
	conditionMoving = "Count this only while you move.",
	bloodSandStance = "Choose the stance you use.",
	doomBlastSource = "What ends your curses for Doom Blast?",
	linkedSourceRate = "Choose the minion you stay linked to.",
	waitForMaxSeals = "Keep casting or wait for all seals?",
	repeatMode = "Average the cycle or use the last hit?",
	ruthlessSupportMode = "Average or Ruthless hits only?",
	waveOfConvictionExposureType = "Which Exposure does your Wave apply?",
	elementalArmyExposureType = "Which Exposure does your minion apply?",
	buffArcaneSurge = "How do you get Arcane Surge?",
	buffFortification = "Only enable this if you stay Fortified during the fight.",
	buffLifetap = "Do you spend enough life for Lifetap?",
	conditionAtCloseRange = "Does your attack hit at close range?",
	multiplierNearbyAlly = "How many minions stay near you?",
	multiplierNearbyCorpse = "How many corpses stay near you?",
	tornadoShotSecondaryHitChance = "Clear it to use PoB's average.",
	overrideBuffBlinded = "Clear it to let PoB calculate Blind.",
}
-- Prompts for Guided settings whose answers are not stored in gear or gems.
Text.questions = {
	resistancePenalty = "How far have you finished the campaign?",
	bandit = "Who did you help in the bandit quest?",
	pantheonMajorGod = "Which major Pantheon do you use?",
	pantheonMinorGod = "Which minor Pantheon do you use?",
	ailmentMode = "Which hit should ailments use?",
	physMode = "How should random elements be modelled?",
	lifeRegenMode = "Average or peak life regeneration?",
	resourceGainMode = "Average or burst recovery?",
	EHPUnluckyWorstOf = "How cautious should survival be?",
	DisableEHPGainOnBlock = "Ignore recovery from blocks and hits?",
	armourCalculationMode = "Average or peak armour?",
	warcryMode = "Average or peak Warcry bonuses?",
	pactMode = "How should Pact bonuses be averaged?",
	EVBypass = "Disable Emperor's Vigilance bypass?",
	ignoreItemDisablers = "Ignore item disablers? Usually off.",
	ignoreJewelLimits = "Ignore jewel limits? Usually off.",
	bloodSacramentReservationEHP = "Count Blood Sacrament in survival?",
	ChanceToIgnoreEnemyPhysicalDamageReductionMode = "Average, unlucky or best case?",
	multiplierPvpTvalueOverride = "PvP timing in ms; usually the default.",
	multiplierPvpDamage = "PvP damage multiplier to test.",
	EEIgnoreHitDamage = "Leave this skill's hit damage out?",
	overrideCruelty = "Cruelty % you maintain (0-40).",
	curseOverlaps = "How many curse areas overlap?",
	heraldOfAgonyVirulenceStack = "Virulence stacks you keep in the fight.",
	heraldOfTheHivePressure = "Pressure stacks you keep in the fight.",
	hoaOverkill = "Overkill damage from a killing hit.",
	perforateSpikeOverlap = "How many spikes hit together?",
	ShrapnelBallistaProjectileOverlap = "How many projectiles hit together?",
	stormRainBeamOverlap = "How many beams hit at once?",
	toxicRainPodOverlap = "How many pods overlap the target?",
	meleeDistance = "Distance to the enemy, in metres.",
	projectileDistance = "Projectile travel distance, in metres.",
	conditionStunnedEnemyRecently = "Did your hits stun an enemy recently?",
	conditionHitsAlwaysStun = "Does every relevant hit stun?",
	conditionEnemyStunned = "Is the enemy actually stunned?",
	multiplierHallowingFlameStacksRemovedByAlly = "Flames an ally removed recently?",
	multiplierHexDoom = "Doom your Hex has built up?",
	skillForkCount = "How many forks before this hit?",
	skillChainCount = "How many chains before this hit?",
	skillPierceCount = "How many pierces before this hit?",
}

-- Where a player finds an item or gem, without knowing PoB's slot names.
local slotNames = { ["Weapon 1"] = "your main hand", ["Weapon 2"] = "your off hand", ["Weapon 1 Swap"] = "the main hand of your second weapon set",
	["Weapon 2 Swap"] = "the off hand of your second weapon set" }
-- A change in percent. A very large one is easier to read as a multiple.
function Text.Change(change, name)
	if change < 1000 then return string.format("%+.0f%% %s", change, name) end
	return formatNumSep(string.format("%.0f", change / 100 + 1)) .. "x " .. name
end
function Text.Seconds(seconds)
	return seconds >= 120 and string.format("%.0f min", seconds / 60) or string.format("%.0f s", seconds)
end
function Text.SlotName(slot)
	if slot:match("^Jewel") then return "a jewel in your passive tree" end
	if slot:match("^Flask") or slot == "Tincture" then return "one of your flasks" end
	local holder = slot:match("^(.-) Abyssal")
	if holder then return "a jewel in " .. (slotNames[holder] or "your " .. holder:lower()) end
	return slotNames[slot] or "your " .. slot:gsub(" ?%d+$", ""):lower()
end

-- The scan writes its reasons for the rules that read them again. Say the same
-- thing for the player: where a source is, and what follows from it.
local generic = { ["What gives you this effect?"] = true, ["What creates this area?"] = true, ["What gives you Onslaught?"] = true,
	["What Blinds the enemy?"] = true, ["When is this effect active?"] = true }
local slots = { "Weapon 1", "Weapon 2", "Ring 1", "Ring 2", "Ring 3", "Body Armour", "Helmet", "Gloves", "Boots", "Belt", "Amulet" }
local plain = {
	{ "^No source found for this setting%.", "PoB found nothing in your gear, gems or passives that does this." },
	{ "^Incoming attack block: ([%d.]+)%%, spell block: ([%d.]+)%%%.", "You block %1%% of attacks and %2%% of spells." },
	{ "^Calculated spell suppression chance: ([%d.]+)%%%.", "You suppress %1%% of spells." },
	{ "^The neutral native player has Condition:%a+ from a real modifier%.", "Your build gives you this Shrine buff all the time." },
	{ "Applied together with the charge setting%.", "" },
	{ "^Minimum/maximum: ([%d.]+)/([%d.]+); generation ([%d.]+)/s; duration ([%d.]+)s; fight time [%d.]+s%.", "You can have %1 to %2. You gain %3 per second and each lasts %4s." },
	{ "^Generation ([%d.]+) Rage/s, (.-); minimum ([%d.]+), maximum ([%d.]+); once per ([%d.]+)s on hit%.", "You gain %1 Rage per second, %2. You can have %3 to %4 Rage." },
	{ "Enabled skill: (.-), supported by (.+)$", "%1, linked to %2" }, { "Enabled skill: ", "" },
	{ "Passive: ", "the passive " }, { "Jewel %d+: ", "the jewel " }, { "Spectre:(%u)", "your Spectre %1" },
	{ "^([%a ]+ ?%d?) Abyssal Socket %d+: ", function(slot) return Text.SlotName(slot .. " Abyssal") .. ", " end },
}
for _, part in ipairs({ "Arm", "Head", "Body", "Leg", "Legs", "Torso" }) do t_insert(plain, { "^" .. part .. ": ", "your Wickerman, " }) end
function Text.Plain(text)
	local lines = { }
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		if generic[line] then line = lines[1] and "PoB can't tell how often it is active." or "PoB can't tell what gives you this." end
		for _, form in ipairs(plain) do line = line:gsub(form[1], form[2]) end
		for _, slot in ipairs(slots) do line = line:gsub(slot .. ": ", Text.SlotName(slot) .. ", ") end
		t_insert(lines, (line:gsub("^%l", string.upper)))
	end
	return (table.concat(lines, "\n"):gsub("^\n+", ""))
end

local function has(value, word) return value:lower():find(word:lower(), 1, true) ~= nil end
-- Internal helpers take settings already normalised by the public entry point.
local function describe(info, option, settings)
	local var = info.var
	if Profiles.explanations[var] then return Profiles.explanations[var] end
	if Uncertain.explanations[var] then return Uncertain.explanations[var] end
	if var == "resistancePenalty" then return "Which Kitava fights have you finished?" end
	if var == "bandit" or var == "pantheonMajorGod" or var == "pantheonMinorGod" then return prose.importedChoice end
	if var == "conditionHitsAlwaysStun" then return "Does your skill guarantee a Stun?" end
	if var == "conditionStunnedEnemyRecently" or var == "conditionEnemyStunned" then
		return prose.stunRecently
	end
	if not info.supported then
		return Text.questions[var] or (info.kind == "legacy" and "This setting is for older builds."
			or "Use the value from your fight.")
	end
	if var == "conditionSuppressedRecently" or var:find("Blocked", 1, true) and not has(var, "multiplier") and var ~= "BlockedPast10Sec" then
		local suppress = var == "conditionSuppressedRecently"
		return string.format(prose.incomingEvents, suppress and "chance to suppress spells" or "block chance",
			suppress and 100 - settings.incomingAttackShare or settings.incomingAttackShare, suppress and "spells" or "attacks", settings.effectUptime)
			.. (var:find("10", 1, true) and " This needs a Boss, Pinnacle or Uber target." or "")
	elseif specific[var] then return specific[var]
	elseif info.kind == "calculated-default" then
		return "PoB works this out itself, so this setup leaves the box empty."
	elseif has(var,"Shrine") then
		return "Choose the Shrine buff you received."
	elseif var:match("^balanceOfTerrorSelfCast") then
		return "Do you also curse enemies with it?"
	elseif var:match("^divineSentinel") then
		return "Which aura did your Sentinel get?"
	elseif var:find("BypassCD",1,true) then
		return "Can you skip the cooldown with charges?"
	elseif has(var,"Empty") and has(var,"Sockets") then
		return "Clear it to count empty sockets."
	elseif var == "conditionLowLife" or var == "conditionFullLife" or var == "conditionLowMana" or var == "conditionLowEnergyShield" then
		return "Use the box for a state you reach."
	elseif has(var,"Ground") or has(var,"ChillingArea") or has(var,"FrostGlobe") then
		return "What creates this area?"
	elseif has(var,"NearLinked") or has(var,"BetweenYouAndLinked") or var == "multiplierLinkedTargets" then
		return "Does the target stay linked?"
	elseif has(var,"ForkCount") or has(var,"ChainCount") or has(var,"PierceCount") then
		return "Zero for the first hit."
	elseif has(var,"Charge") then
		return prose.charges
	elseif has(var,"Blinded") or has(var,"Blind") then
		return "What Blinds the enemy?"
	elseif has(var,"Effect") and (has(var,"Shock") or has(var,"Chill") or has(var,"Brittle") or has(var,"Scorch") or has(var,"Sap")) then
		return "How strong is this effect on the enemy?"
	elseif has(var,"Spectre") or has(var,"Golem") then
		return "Can your minion apply this effect?"
	elseif has(var,"Minion") and (has(var,"Life") or has(var,"EnergyShield")) then
		return "Check your minion's Life and ES."
	elseif has(var,"Killed") or has(var,"Kill") or has(var,"Rampage") or has(var,"SoulEater") then
		return "From how fast you kill a pack and reach the next one."
	elseif has(var,"BeenHit") or has(var,"Taken") or has(var,"StunnedRecently") or has(var,"Suppressed") or var == "BlockedPast10Sec" then
		return "From your defences and how often enemies hit you."
	elseif has(var,"Recently") or has(var,"Past") or has(var,"Last") then
		return string.format(prose.recentEvents, settings.effectUptime)
	elseif has(var,"Intensity") or has(var,"ResonanceCount") then
		return "The average while you keep using your main skill."
	elseif has(var,"Stacks") or has(var,"Stages") or has(var,"multiplier") or option
		and (option.type == "count" or option.type == "countAllowZero" or option.type == "float") then
		return "How many do you usually have?"
	elseif option and option.type == "list" then
		return "Choose the option you use."
	elseif info.kind == "assisted" then
		return "When is this effect active?"
	end
	return "What gives you this effect?"
end
local refreshVars = {
	conditionEnemyChilled = true, conditionEnemyShocked = true, conditionEnemyScorched = true,
	conditionEnemyBrittle = true, conditionEnemySapped = true, conditionEnemyFrozen = true,
	conditionEnemyPoisoned = true, conditionEnemyBleeding = true, conditionEnemyIgnited = true,
	conditionEnemyChilledByYourHits = true, conditionEnemyBlinded = true,
	conditionEnemyCoveredInAsh = true, conditionEnemyCoveredInFrost = true,
	multiplierChilledByYouSeconds = true, multiplierFrozenByYouSeconds = true,
}
local function explain(info, option, settings)
	local text = describe(info, option, settings)
	if refreshVars[info.var] then
		text = text .. string.format(prose.effectRefresh, settings.effectUptime)
	end
	if info.var == "conditionHitRecently" or info.var == "conditionCritRecently" or info.var == "conditionHitSpellRecently"
		or info.var == "multiplierSkillUsedRecently" or info.var == "multiplierChannelling" or info.var == "multiplierLifeSpentRecently"
		or info.var == "multiplierManaSpentRecently" then
		text = text .. string.format(" Main skill use: %g%% of the fight.", settings.mainSkillActivity)
	end
	return text
end
-- Public entry points normalise the settings exactly once.
function Text.Describe(info, option, settings)
	return explain(info, option, Preferences.Normalize(settings))
end
local percentValues = {
	conditionShockEffect = true, conditionEnemyChilledEffect = true, conditionScorchedEffect = true,
	conditionBrittleEffect = true, conditionSapEffect = true, overrideCruelty = true, resistancePenalty = true,
	manabondMissingUnreservedManaPercentage = true,
}
function Text.ValueLabel(var, option, value)
	-- Without a choice Augyre gives neither Keystone. Every other list uses its default
	if value == nil and var == "conditionHaveAugyre" then return "None" end
	if value == nil and option and option.type == "list" then value = option.list[option.defaultIndex or 1].val end
	if value == nil then return "PoB default" end
	if type(value) == "boolean" then return value and "On" or "Off" end
	if option and option.type == "list" then
		for _, choice in ipairs(option.list) do
			if choice.val == value then return StripEscapes(choice.label) end
		end
	end
	if type(value) == "number" then
		if var == "meleeDistance" or var == "projectileDistance" then return string.format(value == 10 and "%g metre" or "%g metres", value / 10) end
		if percentValues[var] then return string.format("%g%%", value) end
	end
	return tostring(value)
end
function Text.MeasuredReason(entry)
	local assumption = entry.assumption
	if not assumption then return "" end
	if assumption.rule == "charge-average" then
		return "\n" .. assumption.description
	elseif assumption.rule == "event-rate" then
		local text = ""
		if assumption.stunChance then text = string.format("\nEach hit has a %g%% chance to Stun.", assumption.stunChance) end
		text = text .. string.format("\nAbout %.1f times in %g seconds.", assumption.expected, assumption.window)
		if assumption.uptime then text = text .. string.format(" Active about %.0f%% of the time.", assumption.uptime * 100) end
		return text
	elseif assumption.spending then
		local spending = assumption.spending
		if spending.paidByShield then
			return "\nEnergy Shield can pay for this skill."
		end
		return string.format("\nSpent: %g %s in %gs; needs %g.", spending.amount, spending.resource:lower(), spending.window,
			spending.threshold)
	end
	return ""
end

function Text.Reason(entry, info, option, settings, showProposal)
	settings = Preferences.Normalize(settings)
	local text = explain(info, option, settings)
	if showProposal ~= false then
		if entry.numeric and not entry.choiceConfirmed then text = text .. "\nEnter the number you usually have in a fight."
		elseif entry.numeric then text = text .. "\nYour confirmed value: " .. tostring(entry.value) .. "."
		elseif entry.choices then text = text .. "\nChoose the option you use."
		elseif entry.useDefault then text = text .. "\nThis clears your own number, so PoB works it out."
		elseif entry.value ~= nil and not entry.unresolved then
			text = text .. "\nPoB suggests: " .. Text.ValueLabel(entry.var, option, entry.value) .. "."
		end
	end
	text = text .. Text.MeasuredReason(entry)
	if entry.policyWarning then text = text .. "\n" .. entry.policyWarning end
	if settings.showDetails then text = text .. "\n\nCalculation details:\n" .. entry.reason end
	return text
end

-- Overrides for which the calculation files explicitly supply a computed fallback.
-- Keeping the input blank retains the live calculation rather than freezing a sampled number.
M.Defaults = {
	["TotemsSummoned"] = { stat = "TotemsSummoned" },
	["conditionChilledEffect"] = { stat = "ChillVal" },
	["conditionHallowingFlameMagnitude"] = { stat = "HallowingFlameMagnitude" },
	["conditionPlayerShockEffect"] = { stat = "ShockVal" },
	["minesPerThrow"] = { stat = "MineThrowCount" },
	["missingUnreservedLifePercent"] = { stat = "MissingUnreservedLifePercent" },
	["multiplierWarcryPower"] = { stat = "WarcryPower" },
	["overrideBlitzCharges"] = { stat = "BlitzCharges" },
	["overrideBloodCharges"] = { stat = "BloodCharges" },
	["overrideChallengerCharges"] = { stat = "ChallengerCharges" },
	["overrideCrabBarriers"] = { stat = "CrabBarriers" },
	["overrideEnduranceCharges"] = { stat = "EnduranceCharges" },
	["overrideFortification"] = { stat = "FortificationStacks" },
	["overrideFrenzyCharges"] = { stat = "FrenzyCharges" },
	["overrideInspirationCharges"] = { stat = "InspirationCharges" },
	["overridePowerCharges"] = { stat = "PowerCharges" },
	["overrideSiphoningCharges"] = { stat = "SiphoningCharges" },
	["trapsPerThrow"] = { stat = "TrapThrowCount" },
}

-- Config checkbox targets with independent providers in the calculation or data files.
-- The scan still checks the neutral actor state; eligibility alone never enables a setting.
M.Conditions = {
	["DetonatedMinesRecently"] = { flag = "Condition:DetonatedMinesRecently", actor = "player" },
	["TriggeredTrapsRecently"] = { flag = "Condition:TriggeredTrapsRecently", actor = "player" },
	["buffAdrenaline"] = { flag = "Condition:Adrenaline", actor = "player" },
	["buffArcaneSurge"] = { flag = "Condition:ArcaneSurge", actor = "player" },
	["buffChaoticMight"] = { flag = "Condition:ChaoticMight", actor = "player" },
	["buffDiamondShrine"] = { flag = "Condition:DiamondShrine", actor = "player" },
	["buffElusive"] = { flag = "Condition:Elusive", actor = "player" },
	["buffFortification"] = { flag = "Condition:Fortified", actor = "player" },
	["buffMassiveShrine"] = { flag = "Condition:MassiveShrine", actor = "player" },
	["buffOnslaught"] = { flag = "Condition:Onslaught", actor = "player" },
	["buffPhasing"] = { flag = "Condition:Phasing", actor = "player" },
	["buffTailwind"] = { flag = "Condition:Tailwind", actor = "player" },
	["buffUnholyMight"] = { flag = "Condition:UnholyMight", actor = "player" },
	["conditionAttackedRecently"] = { flag = "Condition:AttackedRecently", actor = "player" },
	["conditionBlinded"] = { flag = "Condition:Blinded", actor = "player" },
	["conditionBurning"] = { flag = "Condition:Burning", actor = "player" },
	["conditionCastSpellRecently"] = { flag = "Condition:CastSpellRecently", actor = "player" },
	["conditionChannelling"] = { flag = "Condition:Channelling", actor = "player" },
	["conditionChilled"] = { flag = "Condition:Chilled", actor = "player" },
	["conditionEnemyBlinded"] = { flag = "Condition:Blinded", actor = "enemy" },
	["conditionEnemyBurning"] = { flag = "Condition:Burning", actor = "enemy" },
	["conditionEnemyChilled"] = { flag = "Condition:Chilled", actor = "enemy" },
	["conditionEnemyCrushed"] = { flag = "Condition:Crushed", actor = "enemy" },
	["conditionEnemyCursed"] = { flag = "Condition:Cursed", actor = "enemy" },
	["conditionEnemyFullLife"] = { flag = "Condition:FullLife", actor = "enemy" },
	["conditionEnemyHindered"] = { flag = "Condition:Hindered", actor = "enemy" },
	["conditionEnemyIntimidated"] = { flag = "Condition:Intimidated", actor = "enemy" },
	["conditionEnemyLowLife"] = { flag = "Condition:LowLife", actor = "enemy" },
	["conditionEnemyMaimed"] = { flag = "Condition:Maimed", actor = "enemy" },
	["conditionEnemyMoving"] = { flag = "Condition:Moving", actor = "enemy" },
	["conditionEnemyPoisoned"] = { flag = "Condition:Poisoned", actor = "enemy" },
	["conditionEnemyScorched"] = { flag = "Condition:Scorched", actor = "enemy" },
	["conditionEnemyShocked"] = { flag = "Condition:Shocked", actor = "enemy" },
	["conditionFullLife"] = { flag = "Condition:FullLife", actor = "player" },
	["conditionHaveTotem"] = { flag = "Condition:HaveTotem", actor = "player" },
	["conditionHitRecently"] = { flag = "Condition:HitRecently", actor = "player" },
	["conditionHitSpellRecently"] = { flag = "Condition:HitSpellRecently", actor = "player" },
	["conditionLeeching"] = { flag = "Condition:Leeching", actor = "player" },
	["conditionLeechingEnergyShield"] = { flag = "Condition:LeechingEnergyShield", actor = "player" },
	["conditionLeechingLife"] = { flag = "Condition:LeechingLife", actor = "player" },
	["conditionLowLife"] = { flag = "Condition:LowLife", actor = "player" },
	["conditionMoving"] = { flag = "Condition:Moving", actor = "player" },
	["conditionNonPoisonedOnly"] = { flag = "Condition:NonPoisonedOnly", actor = "player" },
	["conditionPoisoned"] = { flag = "Condition:Poisoned", actor = "player" },
	["conditionScorched"] = { flag = "Condition:Scorched", actor = "player" },
	["conditionShocked"] = { flag = "Condition:Shocked", actor = "player" },
	["conditionSingleBleed"] = { flag = "Condition:SingleBleed", actor = "player" },
	["conditionSummonedTotemRecently"] = { flag = "Condition:SummonedTotemRecently", actor = "player" },
	["conditionTotemsHitRecently"] = { flag = "Condition:TotemsHitRecently", actor = "player" },
	["conditionUnbrokenWard"] = { flag = "Condition:UnbrokenWard", actor = "player" },
	["conditionUsedMinionSkillRecently"] = { flag = "Condition:UsedMinionSkillRecently", actor = "player" },
	["conditionUsedMovementSkillRecently"] = { flag = "Condition:UsedMovementSkillRecently", actor = "player" },
	["conditionUsedVaalSkillRecently"] = { flag = "Condition:UsedVaalSkillRecently", actor = "player" },
	["conditionUsingFlask"] = { flag = "Condition:UsingFlask", actor = "player" },
	["enemyConditionHitByColdDamage"] = { flag = "Condition:HitByColdDamage", actor = "enemy" },
	["enemyConditionHitByFireDamage"] = { flag = "Condition:HitByFireDamage", actor = "enemy" },
	["enemyConditionHitByLightningDamage"] = { flag = "Condition:HitByLightningDamage", actor = "enemy" },
	["minionBuffOnslaught"] = { flag = "Condition:Onslaught", actor = "minion" },
	["minionbuffChaoticMight"] = { flag = "Condition:ChaoticMight", actor = "minion" },
	["minionbuffUnholyMight"] = { flag = "Condition:UnholyMight", actor = "minion" },
	["minionsConditionFullLife"] = { flag = "Condition:FullLife", actor = "minion" },
	["minionsConditionLeechingEnergyShield"] = { flag = "Condition:LeechingEnergyShield", actor = "minion" },
	["minionsConditionLowLife"] = { flag = "Condition:LowLife", actor = "minion" },
}

-- Clearing a checkbox stores false where an untouched one has no value.
function M.SameValue(var, a, b)
	local option = M.optionsByName[var]
	if option and option.type == "check" and not option.defaultState then return not a == not b end
	return a == b
end

return M
