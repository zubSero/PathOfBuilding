-- Path of Building
--
-- Source-based configuration scan for Auto-configure. Detect runs the rule
-- families over a neutral calculation (a manually enabled buff cannot prove its
-- own source), the selection state previews and applies proposals, BuildSetup
-- produces the one-click config set and the setting checks back the
-- Configuration markers. Depends on ConfigAutoModel, ConfigAutoRulesBuild,
-- ConfigAutoRulesCombat, ConfigAutoInventory, ConfigOptions and ConfigVisibility.
-- The popups live in ConfigAutoUI, which requires this module.
local t_insert = table.insert
local t_remove = table.remove
local t_concat = table.concat
local m_min = math.min
local m_max = math.max

local M = { }

local options = require("Modules.ConfigOptions")
local visibility = require("Modules.ConfigVisibility")
local support = require("Modules.ConfigAutoInventory").Support
local advanced = require("Modules.ConfigAutoRulesBuild").Advanced
local policy = require("Modules.ConfigAutoModel").Policy
local preferences = require("Modules.ConfigAutoModel").Preferences
local plainText = require("Modules.ConfigAutoModel").Text
local guided = require("Modules.ConfigAutoRulesBuild").Guided
local events = require("Modules.ConfigAutoRulesCombat").Events
local mechanics = require("Modules.ConfigAutoRulesCombat").Mechanics
local timeline = require("Modules.ConfigAutoRulesCombat").Timeline
local ground = require("Modules.ConfigAutoRulesBuild").Ground
local buildup = require("Modules.ConfigAutoRulesCombat").Buildup
local minions = require("Modules.ConfigAutoRulesBuild").Minions
local windows = require("Modules.ConfigAutoRulesCombat").Windows
local batch = require("Modules.ConfigAutoRulesBuild").Batch
local history = require("Modules.ConfigAutoRulesCombat").History
local stacks = require("Modules.ConfigAutoRulesCombat").Stacks
local resources = require("Modules.ConfigAutoRulesCombat").Resources
local choices = require("Modules.ConfigAutoRulesBuild").Choices
local position = require("Modules.ConfigAutoRulesBuild").Position
local shrines = require("Modules.ConfigAutoRulesBuild").Shrines
local model = require("Modules.ConfigAutoModel")
local grants = require("Modules.ConfigAutoGrants")
local profiles = require("Modules.ConfigAutoModel").Profiles
local quests = require("Modules.ConfigAutoRulesBuild").Quests
local stuns = require("Modules.ConfigAutoRulesCombat").Stuns
local uncertain = require("Modules.ConfigAutoModel").Uncertain
local optionsByName, sectionsByName = model.optionsByName, model.sectionsByName

-- Structural settings change what is calculated (skill choices, profiles,
-- quest facts) rather than describing a combat state; Preview re-runs the
-- scan with the selected structural values staged.
local structural = { }; for var in pairs(choices.structural) do structural[var] = true end
shrines.RegisterStructural(structural)
for var in pairs(profiles.structural) do structural[var] = true end
for var in pairs(quests.structural) do structural[var] = true end
for var in pairs(uncertain.limited) do structural[var] = true end
-- Sentinel proposal value: clear the input so PoB's native default applies.
local DEFAULT = { }
-- Scan state keyed by the suggestions table; setting checks keyed by config set.
local scans = setmetatable({ }, { __mode = "k" })
local settingChecks = setmetatable({ }, { __mode = "k" })

local function isValidChoice(choices, value)
	for _, choice in ipairs(choices or { }) do if choice.val == value then return true end end
	return false
end
local function enabledDependency(value)
	return value ~= nil and value ~= false and (type(value) ~= "number" or value > 0)
		and value ~= "NONE" and value ~= "None"
end

-- A setting such as the Shock effect only matters while its parent is on
local function parentEnabled(option, input)
	local parents = option.ifOption
	for _, parent in ipairs(type(parents) == "table" and parents or { parents }) do
		if enabledDependency(input[parent]) then return true end
	end
	return parents == nil
end

-- ============================================================================
-- Isolation helpers
-- ============================================================================
-- Scan calculations must leave the real tab untouched. ConfigOptions apply
-- functions push boss placeholders through the tab's controls (no undo), and
-- CALCULATOR results are cached globally where mirages, tree and item
-- comparisons would later reuse the neutral-config numbers.
local isolationDepth = 0
-- The stepped scan being resumed (see M.StartDetect)
local stepping
local function withIsolatedCalc(fn, ...)
	if isolationDepth > 0 then return fn(...) end
	local isolation = { cache = GlobalCache and GlobalCache.cachedData, own = { } }
	if stepping and coroutine.running() == stepping.thread then stepping.isolation = isolation end
	isolation.saved = isolation.cache and isolation.cache.CALCULATOR
	if isolation.cache then isolation.cache.CALCULATOR = isolation.own end
	isolationDepth = 1
	local results = { pcall(fn, ...) }
	isolationDepth = 0
	if isolation.cache then isolation.cache.CALCULATOR = isolation.saved end
	if not results[1] then error(results[2], 0) end
	return unpack(results, 2)
end
-- A point between two scan stages or probe calculations. A stepped scan that has
-- used its frame budget yields here, with the real CALCULATOR cache back in place
-- for the build's own calculations until it resumes. Nothing else is swapped at
-- these points: scan environments are proxies over the build, and their changes
-- stay on the proxies. A probe can be requested from inside a C callback such as
-- a sort comparator, which cannot yield, so `nested` points check first.
local function pause(nested)
	local scan = stepping
	-- A probe is one whole calculation, often longer than the budget, so it starts a
	-- new frame unless the current one has barely begun
	local budget = scan and (nested and scan.budget / 4 or scan.budget)
	if not scan or isolationDepth ~= 1 or coroutine.running() ~= scan.thread or GetTime() - scan.sliceStart < budget then return end
	if nested and not (coroutine.isyieldable and coroutine.isyieldable()) then return end
	local isolation = scan.isolation
	if isolation.cache then isolation.cache.CALCULATOR = isolation.saved end
	isolationDepth = 0
	coroutine.yield()
	isolation.cache = GlobalCache and GlobalCache.cachedData
	isolation.saved = isolation.cache and isolation.cache.CALCULATOR
	if isolation.cache then isolation.cache.CALCULATOR = isolation.own end
	isolationDepth = 1
end
local function silentControls(configTab, placeholders)
	local stubs = { }
	return setmetatable({ }, { __index = function(_, var)
		if not stubs[var] then
			local control = configTab.varControls and configTab.varControls[var]
			-- Keep numeric preset updates in the scan's copy of the config.
			stubs[var] = setmetatable({ SetPlaceholder = function(_, value, notify)
				if notify then placeholders[var] = tonumber(value) end
			end, SelByValue = function() end, SetSel = function() end },
				{ __index = control, __newindex = function() end })
		end
		return stubs[var]
	end })
end
-- Build a neutral CALCULATOR environment: in-scope combat checkboxes, manual
-- exposure choices and rule-owned inputs are removed; `planned` stages
-- structural values for a combined preview; `accepted` puts back conditions
-- which the scan has already established without them.
local function detectionEnv(build, planned, accepted)
	local config = setmetatable({ }, { __index = build.configTab })
	config.input = copyTable(build.configTab.input)
	config.placeholder = copyTable(build.configTab.placeholder)
	for _, option in ipairs(options) do
		-- Self-only curse selection changes where a spell is applied; it is a
		-- structural skill choice, not a combat condition to neutralise.
		if option.type == "check" and support.IsInScope(option.var) and not structural[option.var] then
			config.input[option.var] = nil
			config.placeholder[option.var] = nil
		end
	end
	-- These manual exposure choices must not become evidence for themselves.
	config.input.waveOfConvictionExposureType = nil
	config.input.elementalArmyExposureType = nil
	for var in pairs(support.defaults) do
		config.input[var], config.placeholder[var] = nil, nil
	end
	for _, rules in ipairs({ advanced, events, mechanics, timeline, ground, buildup, minions, windows }) do
		for var in pairs(rules.neutralInputs) do config.input[var], config.placeholder[var] = nil, nil end
	end
	for _, rules in ipairs({ batch, history, stacks, resources, choices, position, shrines }) do rules.Neutralize(config) end
	-- CalcOffence cannot calculate a Ruthless chance for an unknown mode.
	-- Keep the original value for the policy check and its review warning.
	if config.input.ruthlessSupportMode ~= nil and not isValidChoice(optionsByName.ruthlessSupportMode.list, config.input.ruthlessSupportMode) then
		config.input.ruthlessSupportMode = nil
	end
	for var, value in pairs(planned or { }) do
		local option, valid = optionsByName[var], false
		if structural[var] and option then
			if option.type == "check" then
				valid = type(value) == "boolean"
			elseif option.type == "list" then
				valid = isValidChoice(option.list, value)
			else
				valid = value == DEFAULT and profiles.defaultVars[var]
					or type(value) == "number" and value >= 0 and value < math.huge and value == math.floor(value)
			end
			if valid then
				if value == DEFAULT then config.input[var] = nil else config.input[var] = value end
				config.placeholder[var] = nil
			end
		end
	end
	for _, color in ipairs({ "Red", "Green", "Blue", "White" }) do
		config.input["overrideEmpty" .. color .. "Sockets"] = nil
	end
	for var, value in pairs(accepted or { }) do config.input[var] = value end
	config.configSets = { [config.activeConfigSetId] = {
		input = config.input, placeholder = config.placeholder,
		customModsList = build.configTab.configSets[config.activeConfigSetId].customModsList,
	} }
	local snapshot = setmetatable({ configTab = config }, { __index = build })
	config.build = snapshot
	-- Boss presets write placeholders through the tab's controls; keep that
	-- side effect away from the real configuration set.
	config.varControls = silentControls(build.configTab, config.placeholder)
	config:BuildModList()
	local calcs = build.calcsTab.calcs
	local env = calcs.initEnv(snapshot, "CALCULATOR")
	env.ailmentEstimates = true
	calcs.perform(env)
	-- Usage tables are collected by buildOutput for MAIN, not by perform for
	-- CALCULATOR. Reuse that structural metadata with the neutral actors.
	local relevanceEnv = setmetatable({ player = env.player, enemy = env.enemy }, { __index = build.calcsTab.mainEnv })
	snapshot.calcsTab = setmetatable({ mainEnv = relevanceEnv }, { __index = build.calcsTab })
	return env, snapshot
end
local function registerMainOutput(ctx, probe)
	local skill = probe.player.mainSkill
	if events.CanActivate(skill) then
		ctx.mainOutputs[probe.player.output] = (skill.minion or skill.skillFlags.totem) and "use" or "hit"
	end
end
-- Neutral environment with structural overrides staged on top of the scan's
-- plan; one probe per distinct override signature.
local function probeConfig(ctx, overrides)
	local keys = { }; for var in pairs(overrides) do t_insert(keys, var) end; table.sort(keys)
	local signature, changes = { }, false
	local projected = copyTable(ctx.planned or { })
	for _, var in ipairs(keys) do
		-- detectionEnv silently ignores non-structural overrides; a probe
		-- on such a variable would report the unchanged environment.
		assert(structural[var], "probeConfig: " .. tostring(var) .. " is not a structural setting")
		projected[var] = overrides[var]
		changes = changes or ctx.snapshot.configTab.input[var] ~= overrides[var]
		t_insert(signature, var .. "=" .. tostring(overrides[var]))
	end
	if not changes then return ctx.env end
	local key = t_concat(signature, "|")
	if not ctx.configProbes[key] then
		pause(true)
		local probe = detectionEnv(ctx.originalBuild, projected)
		registerMainOutput(ctx, probe)
		ctx.configProbes[key] = probe
	end
	return ctx.configProbes[key]
end
-- Neutral environment calculated with `skill` as the main skill; nil when the
-- skill cannot be selected. One probe per skill.
-- `minionSkill` picks another skill of its minion than the one selected in the gem
local function probeSkill(ctx, skill, minionSkill)
	local probes = ctx.skillProbes
	if minionSkill then
		ctx.minionProbes[minionSkill] = ctx.minionProbes[minionSkill] or { }
		probes = ctx.minionProbes[minionSkill]
	end
	if probes[skill] ~= nil then return probes[skill] or nil end
	pause(true)
	local probeBuild = setmetatable({ }, { __index = ctx.snapshot })
	for index, group in ipairs(ctx.originalBuild.skillsTab.socketGroupList) do
		if group == skill.socketGroup then probeBuild.mainSocketGroup = index break end
	end
	local calcs = ctx.originalBuild.calcsTab.calcs
	local probe = calcs.initEnv(probeBuild, "CALCULATOR")
	probe.ailmentEstimates = true
	for _, candidate in ipairs(probe.player.activeSkillList) do
		if candidate.activeEffect.srcInstance == skill.activeEffect.srcInstance
			and candidate.activeEffect.grantedEffect.id == skill.activeEffect.grantedEffect.id then
			probe.player.mainSkill = candidate
			-- The calculation reads the minion's skill from the gem, so the gem has this one only during it
			local gem = candidate.activeEffect.srcInstance
			local selected = gem.skillMinionSkill
			gem.skillMinionSkill = minionSkill or selected
			local ok, message = pcall(calcs.perform, probe)
			gem.skillMinionSkill = selected
			if not ok then error(message, 0) end
			probes[skill] = probe
			return probe
		end
	end
	probes[skill] = false
end

-- ============================================================================
-- Source stamps: what a scan was based on, for staleness checks
-- ============================================================================
function M.SkillSources(build)
	local groups = { }
	for _, group in ipairs(build.skillsTab.socketGroupList) do
		local raw = { enabled = group.enabled ~= false, slot = group.slot, count = group.groupCount or 1,
			main = group.mainActiveSkill or 1, part = group.skillPart, include = group.includeInFullDPS == true, imbued = group.imbuedSupport, gems = { } }
		for _, gem in ipairs(group.gemList) do
			t_insert(raw.gems, { name = gem.nameSpec, id = gem.gemId, skill = gem.skillId, level = gem.level, quality = gem.quality,
				enabled = gem.enabled ~= false, count = gem.count or 1, global1 = gem.enableGlobal1 ~= false, global2 = gem.enableGlobal2 ~= false,
				part = gem.skillPart, stages = gem.skillStageCount, mines = gem.skillMineCount,
				minion = gem.skillMinion, minionItems = gem.skillMinionItemSet, minionSkill = gem.skillMinionSkill })
		end
		t_insert(groups, raw)
	end
	return groups
end
function M.PartySources(build)
	local party, controls = { }, build.partyTab and build.partyTab.controls or { }
	for _, name in ipairs({ "editPartyMemberStats", "editAuras", "editCurses", "editWarcries", "editLinks", "enemyCond", "enemyMods" }) do
		party[name] = controls[name] and controls[name].buf or ""
	end
	return party
end
local function sourceStamp(build, baseId)
	local config = build.configTab
	local base = config.configSets[baseId or config.activeConfigSetId]
	local refs = { specObject = build.spec }
	for _, key in ipairs({ "configTab", "skillsTab", "itemsTab", "spec" }) do
		local object = build[key]; refs[key] = object and object.undo and object.undo[1]
	end
	local equipment
	if baseId then
		refs.configTab = nil
		equipment = { }
		for slot, control in pairs(build.itemsTab.slots) do
			equipment[slot] = { id = control.selItemId, active = control.active }
		end
	end
	return { refs = refs, values = {
		input = copyTable(base.input), placeholder = copyTable(base.placeholder),
		custom = copyTable(base.customModsList or { }), equipment = equipment,
		groups = M.SkillSources(build), party = M.PartySources(build), spectres = copyTable(build.spectreList or { }), quests = copyTable(build.autoConfigureQuestEvidence or { }),
		level = build.characterLevel, main = build.mainSocketGroup, config = base.id,
		skills = build.skillsTab.activeSkillSetId, items = build.itemsTab.activeItemSetId,
	} }
end
function M.SetupSource(build, baseId, settings)
	local stamp = sourceStamp(build, baseId)
	stamp.values.settings = preferences.Key(settings, true)
	return stamp
end
local function sameValues(a, b)
	if type(a) ~= type(b) then return false end
	if type(a) ~= "table" then return a == b end
	for key, value in pairs(a) do if not sameValues(value, b[key]) then return false end end
	for key in pairs(b) do if a[key] == nil then return false end end
	return true
end
function M.SameSetupValues(a, b)
	return sameValues(a.input, b.input) and sameValues(a.placeholder, b.placeholder) and sameValues(a.customModsList, b.customModsList)
end
function M.SameSetupSource(a, b)
	if not a or not b or not sameValues(a.values, b.values) then return false end
	for key, value in pairs(a.refs) do if b.refs[key] ~= value then return false end end
	for key, value in pairs(b.refs) do if a.refs[key] ~= value then return false end end
	return true
end
local function scanIsCurrent(state, force)
	if not state then return true end
	local revision = state.build.outputRevision
	if not force then
		if state.outputRevision == revision then return true end
		-- The popup asks every frame; rebuild the source stamp once per output revision.
		if state.checkedRevision == revision then return state.checkedCurrent end
	end
	local current = M.SameSetupSource(state.source, sourceStamp(state.build))
	state.checkedRevision, state.checkedCurrent = revision, current
	-- Drawing/native placeholder refresh may rebuild outputs without changing
	-- the character. That is not a stale scan and must not disable Apply.
	if current then state.outputRevision = revision end
	return current
end

-- ============================================================================
-- Detect: staged scan over one shared context table
-- ============================================================================
-- The context (`ctx`) is shared by every stage and every rule registry. Rule
-- modules read: build (the isolated snapshot), originalBuild, env, mapping,
-- seconds, suggest, mainSkill, selfHit, probeSkill, probeConfig, lines, found,
-- options, defaultValue and facts.

-- These conditions are already derived by PoB from equipment, reservation and
-- the main skill. They are reported and marked, not written as checkboxes.
local derivedConditions = {
	conditionLowLife = "LowLife", conditionFullLife = "FullLife",
	conditionLowMana = "LowMana", conditionLowEnergyShield = "LowEnergyShield",
	conditionUnbrokenWard = "UnbrokenWard", conditionUsingFlask = "UsingFlask",
	conditionUsingTincture = "UsingTincture", conditionHaveTotem = "HaveTotem",
	conditionSummonedTotemRecently = "SummonedTotemRecently",
	conditionHitRecently = "HitRecently", conditionChannelling = "Channelling",
	conditionHitSpellRecently = "HitSpellRecently",
	conditionAttackedRecently = "AttackedRecently", conditionCastSpellRecently = "CastSpellRecently",
	conditionUsedMovementSkillRecently = "UsedMovementSkillRecently",
	conditionUsedMinionSkillRecently = "UsedMinionSkillRecently",
	conditionUsedVaalSkillRecently = "UsedVaalSkillRecently",
	conditionLeeching = "Leeching", conditionLeechingLife = "LeechingLife",
	conditionLeechingMana = "LeechingMana", conditionLeechingEnergyShield = "LeechingEnergyShield",
	buffOnslaught = "Onslaught", buffArcaneSurge = "ArcaneSurge",
	buffUnholyMight = "UnholyMight", buffChaoticMight = "ChaoticMight",
	buffPhasing = "Phasing", buffFortification = "Fortified",
	buffTailwind = "Tailwind", buffAdrenaline = "Adrenaline", buffElusive = "Elusive",
}
local enemyConditions = {
	conditionEnemyBleeding = "Bleeding", conditionEnemyPoisoned = "Poisoned",
	conditionEnemyIgnited = "Ignited", conditionEnemyChilled = "Chilled",
	conditionEnemyBlinded = "Blinded", conditionEnemyTaunted = "Taunted",
	conditionEnemyShocked = "Shocked",
}
local derivedEnemyConditions = {
	conditionEnemyCursed = "Cursed", conditionEnemyBurning = "Burning",
	conditionEnemyMaimed = "Maimed", conditionEnemyHindered = "Hindered",
	conditionEnemyIntimidated = "Intimidated", conditionEnemyCrushed = "Crushed", conditionEnemyUnnerved = "Unnerved",
}
local resourceBuffs = {
	SupportArcaneSurge = {
		var = "buffArcaneSurge", resource = "Mana", name = "Arcane Surge",
		threshold = "support_arcane_surge_gain_buff_on_mana_use_threshold",
		duration = "support_arcane_surge_base_duration_ms",
	},
	SupportLifetap = {
		var = "buffLifetap", resource = "Life", name = "Lifetap",
		threshold = "support_lifetap_spent_life_threshold",
		duration = "support_base_lifetap_buff_duration",
	},
}

local function playerUsesSkill(skill)
	return model.SkillEnabled(skill) and not skill.skillFlags.totem
		and not skill.skillFlags.trap and not skill.skillFlags.mine
		and not skill.minion
end
-- Modifier text from equipped items and allocated passives, in source order.
local function itemLines(lines, slot, item)
	for _, field in ipairs({ "explicitModLines", "implicitModLines", "enchantModLines", "scourgeModLines", "crucibleModLines" }) do
		for _, line in ipairs(item[field] or { }) do
			if not line.disabled and item:CheckModLineVariant(line) then
				t_insert(lines, { text = itemLib.applyRange(line.line, line.range or 1, line.valueScalar, line.corruptedRange),
					mods = not line.extra and line.modList, source = slot .. ": " .. item.name, name = item.name, location = slot, itemId = item.id, order = #lines + 1 })
			end
		end
	end
end
-- Effects of the flasks and tinctures that you enabled on the Items tab.
function M.FlaskLines(env)
	local lines = { }
	for item in pairs(env.flasks or { }) do itemLines(lines, "Flask", item) end
	for item in pairs(env.tinctures or { }) do itemLines(lines, "Tincture", item) end
	table.sort(lines, function(a, b) return a.source == b.source and a.order < b.order or a.source < b.source end)
	return lines
end
-- The utility flasks you turned on, with the charges they get in a boss fight.
local function flaskSupply(ctx)
	local env, result = ctx.combatEnv, { }
	local db, out, slots = env.player.modDB, env.player.output, ctx.originalBuild.itemsTab
	local crits = ctx.selfHit and policy.HitRate(ctx, out) * m_min(100, out.CritChance or 0) / 100 or 0
	local shared, empty = 0, 0
	for _, entry in ipairs(db:Tabulate("BASE", nil, "FlaskChargeOnCritChance")) do
		local item = slots.items[tonumber(tostring(entry.mod.source):match("^Item:(%d+)"))]
		if not (item and item.flaskData) then shared = shared + entry.value end
	end
	for index = 1, 5 do
		if slots.slots["Flask " .. index].selItemId == 0 then empty = empty + 1 end
	end
	for _, item in ipairs(model.ActiveFlasks(env)) do
		if not item.base.flask.life and not item.base.flask.mana then
			local stats, lines, slot = item.flaskData, { }
			for index = 1, 5 do
				local control = slots.slots["Flask " .. index]
				if control.selItemId == item.id then slot = control end
			end
			local critChance, perHit, pauses = shared, 0, false
			itemLines(lines, "Flask", item)
			for _, line in ipairs(lines) do
				-- A flask with one of these only fills itself. https://poedb.tw/us/Stormblood
				local text = model.NormalizeLine(line.text)
				critChance = critChance + (tonumber(text:match("^([%d%.]+)%% chance to gain a flask charge when you deal a critical strike$"))
					or text:match("^recharges 1 charge when you deal a critical strike$") and 100 or 0)
				perHit = perHit + (tonumber(text:match("^gain (%d+) charges? when you are hit by an enemy$")) or 0)
				pauses = pauses or text:match("^gains no charges during effect") ~= nil
			end
			local mod = stats.gainMod * (1 + db:Sum("INC", nil, "FlaskChargesGained") / 100)
			local gain = db:Sum("BASE", nil, "FlaskChargesGenerated") + db:Sum("BASE", nil, "UtilityFlaskChargesGenerated")
				+ db:Sum("BASE", nil, "FlaskChargesGeneratedPerEmptyFlask") * empty
			t_insert(result, {
				id = item.id, name = item.title or item.baseName, max = stats.chargesMax, pauses = pauses,
				duration = stats.duration * calcLib.mod(db, nil, "FlaskDuration"),
				used = stats.chargesUsed * calcLib.mod(db, nil, "FlaskChargesUsed") * (1 - m_min(100, db:Sum("BASE", nil, "FlaskChanceNotConsumeCharges")) / 100),
				gain = (gain + perHit * ctx.facts.Incoming().rate) * mod, fightGain = crits * m_min(100, critChance) / 100 * mod,
				-- Mageblood keeps these on without using them. https://poedb.tw/us/Mageblood
				constant = not (slot and slot.active) or item.rarity == "MAGIC"
					and db:Sum("BASE", nil, "LeftActiveMagicUtilityFlasks") + db:Sum("BASE", nil, "RightActiveMagicUtilityFlasks") > 0,
			})
		end
	end
	return result
end
function M.SourceLines(env)
	local lines = { }
	for slot, item in pairs(env.player.itemList) do
		-- Flask activation is an Items-tab choice; do not infer permanent uptime.
		local shieldForMinions = item.type == "Shield" and env.allocNodes[45175] and env.allocNodes[45175].dn == "Necromantic Aegis"
		if not item.flaskData and not item.tinctureData and not shieldForMinions then itemLines(lines, slot, item) end
	end
	for _, node in pairs(env.allocNodes) do
		-- Conversion ("Other") radius jewels rewrite the stats of nodes in
		-- range, so their text no longer describes the node. Attribute-tally,
		-- threshold and self jewels leave the node's own stats intact.
		local changed = node.isTattoo
		for _, radius in ipairs(env.radiusJewelList or { }) do
			if radius.type == "Other" and radius.nodes and radius.nodes[node.id] then changed = true end
		end
		if not changed then
			for index, text in ipairs(node.sd or { }) do
				local parsed = node.mods and node.mods[index]
				t_insert(lines, { text = text, mods = parsed and not parsed.extra and parsed.list,
					source = "Passive: " .. node.dn, name = node.dn, location = node.type or "Passive", nodeId = node.id, order = #lines + 1 })
			end
		end
	end
	-- Preserve native line order within a source: passive descriptions can wrap
	-- a single rule across several sd entries.
	table.sort(lines, function(a, b) return a.source == b.source and a.order < b.order or a.source < b.source end)
	return lines
end
-- Explain independently calculated conditions using their granting sources.
local function conditionSources(actor, condition, build)
	local sources = { }
	for _, entry in ipairs(actor.modDB:Tabulate("FLAG", nil, "Condition:" .. condition)) do
		local source = entry.mod.source or "Build"
		local itemId = source:match("^Item:(%d+):")
		local nodeId = source:match("^Tree:(%d+)")
		if itemId and build.itemsTab.items[tonumber(itemId)] then
			source = build.itemsTab.items[tonumber(itemId)].name
		elseif nodeId and build.spec.nodes[tonumber(nodeId)] then
			source = "Passive: " .. build.spec.nodes[tonumber(nodeId)].dn
		end
		sources[source] = true
	end
	local names = { }
	for source in pairs(sources) do t_insert(names, source) end
	table.sort(names)
	return #names > 0 and t_concat(names, ", ") or nil
end
local function exposureType(actorOutput)
	local highest, damage, tied = nil, 0, false
	for _, element in ipairs({ "Fire", "Cold", "Lightning" }) do
		local key = element .. "HitAverage"
		local value = actorOutput[key]
		if value == nil then
			-- Attack actors keep damage by hand; spell actors expose it on
			-- the global output. Include both hands for the inferred average.
			value = ((actorOutput.MainHand or { })[key] or 0) + ((actorOutput.OffHand or { })[key] or 0)
		end
		if value > damage then highest, damage, tied = element, value, false
		elseif value > 0 and math.abs(value - damage) < 0.001 then tied = true end
	end
	return not tied and highest or nil
end
local function singleExposureElement(out, element)
	-- An average winner can change from hit to hit. A single element in
	-- both native damage rolls is stable even if the target's resists vary.
	for _, other in ipairs({ "Fire", "Cold", "Lightning" }) do
		if other ~= element and ((out[other .. "HitAverage"] or 0) > 0
			or (out.CritChance or 0) > 0 and (out[other .. "CritAverage"] or 0) > 0) then
			return false
		end
	end
	return true
end
-- Refresh assumption for Wave of Conviction's Exposure: direct casts of the
-- main skill, or an Arcanist Brand trigger (second result true).
local function waveApplication(ctx, skill, probe, element)
	local wave, out = probe.player.mainSkill, probe.player.output
	local duration = out.DurationSecondary or 0
	local manaCost, manaPool = out.ManaCost or 0, out.ManaUnreserved or 0
	local window = m_min(duration, ctx.seconds)
	if not singleExposureElement(out, element) or duration <= 0
		or probe.player.modDB:Flag(nil, "ElementalEquilibrium")
		or not model.HasGeneratingHit(out) or manaCost > manaPool
		or manaCost > 0 and probe.player.modDB:Flag(nil, "EnergyShieldProtectsMana")
		or (out.ManaPerSecondCost or 0) * window > manaPool + m_max(0, out.ManaRegen or 0) * window then return end
	if skill == ctx.mainSkill and events.IsDirect(skill) then
		return policy.Refresh(ctx.settings, policy.HitRate(ctx, out), duration, ctx.seconds)
	end
	local link = wave.triggeredBy
	local brand = wave.skillData.triggeredByBrand and link and link.grantedEffect and link.grantedEffect.id == "SupportBrandSupport" and link.mainSkill
	if brand and brand.activeEffect.grantedEffect.id == "BrandSupport" and events.IsDirect(brand) then
		local accuracy = m_max(0, m_min(100, out.HitChance or 100)) / 100
		local singleBrandRate = (out.SkillTriggerRate or 0) / m_max(1, link.attachedBrandCount or 1)
		local assumption = policy.Refresh(ctx.settings, singleBrandRate * accuracy, duration, ctx.seconds)
		return assumption, true
	end
end

-- Table-form proposal. Filters out-of-scope and ineligible settings, attaches
-- recent-activity assumptions and resolves dependency eligibility. Returns the
-- accepted entry, or nil when the proposal was filtered out. A later non-review
-- proposal replaces an earlier review one for the same setting. A parent PoB
-- derives itself satisfies `requires` and ifOption without a checkbox.
-- Several sources can propose the same setting. One that turns it on always wins,
-- then a question to the player, then a known reason why it is off.
local function weight(about, asked) return (asked or about.ask) and 3 or about.off and 2 or 1 end
local function proposeEntry(ctx, spec)
	local var, reason, label, value, requires, assumption, choices, activation =
		spec.var, spec.reason, spec.label, spec.value, spec.requires, spec.assumption, spec.choices, spec.activation
	-- What the screen shows. Nothing else reads the sentences of a reason.
	local about = spec.about or { }
	local review, asked = not not spec.review, false
	local option = optionsByName[var]
	if not option or not support.IsInScope(var) then return end
	local env, found, build = ctx.env, ctx.found, ctx.originalBuild
	if var == "conditionChannelling" and ctx.activity < 1 then
		if ctx.activity == 0 then return end
		review = true
		assumption = policy.Scenario("Confirm that the selected damage window is while you are channelling.")
	end
	if not assumption and policy.IsRecent(var, option.label) then
		assumption = policy.Scenario("Estimated from your enabled skills, not measured in combat.")
	end
	if assumption then reason = reason .. "\n" .. assumption.description end
	if assumption and ctx.settings.askAllAssumptions and not review then review, asked = true, true end
	if not requires and type(option.ifOption) == "string" then requires = { option.ifOption } end
	local eligibility = option
	if activation and activation.nativeFlag and env.player.modDB:Flag(nil, activation.nativeFlag) then
		eligibility = copyTable(eligibility, true)
		eligibility.ifFlag = nil
	end
	if activation and activation.parent and activation.conditions and option.ifFlag and type(option.ifFlag) == "string" then
		local parent = found[activation.parent]
		if (parent and parent.value == true or build.configTab.input[activation.parent] == true)
			and env.player.mainSkill.skillModList:Flag({ skillCond = activation.conditions }, option.ifFlag) then
			eligibility = copyTable(eligibility, true)
			eligibility.ifFlag = nil
			requires = copyTable(requires or { })
			local present = false
			for _, parentVar in ipairs(requires) do if parentVar == activation.parent then present = true end end
			if not present then t_insert(requires, activation.parent) end
		end
	end
	if option.ifOption then
		local parents = type(option.ifOption) == "table" and option.ifOption or { option.ifOption }
		for _, parent in ipairs(parents) do
			if found[parent] and enabledDependency(found[parent].value) or enabledDependency(build.configTab.input[parent])
				or not found[parent] and ctx.derived[parent] then
				eligibility = copyTable(eligibility, true)
				eligibility.ifOption = nil
				break
			end
		end
	end
	-- A coupled correction must be able to clear an old checked condition
	-- even when its conditional benefit is no longer used by this build.
	if value == false and build.configTab.input[var] == true and assumption and assumption.applyTogether then
		eligibility = copyTable(eligibility, true)
		eligibility.ifCond = nil
	end
	local useDefault = value == DEFAULT
	-- Clearing an override can be relevant on the live build when its parent
	-- condition is off in the neutral snapshot, as with manual Fortification.
	if not visibility.isRelevantForBuild(eligibility, ctx.snapshot)
		and not (useDefault and visibility.isRelevantForBuild(eligibility, build)) then return end
	local existing = found[var]
	if existing and not existing.review then return end
	local current = build.configTab.input[var]
	if value == nil then value = (option.type == "check" or option.type == "list") and true or 1 end
	if useDefault then value = nil end
	if ctx.mapping and not review and assumption and assumption.effectRefresh and not assumption.area
		and (var:match("^conditionEnemy") or var == "conditionChampionIntimidate") then
		local rate = assumption.expected / m_max(0.001, m_min(assumption.window, ctx.seconds))
		local share, hits = policy.MonsterShare(ctx.pace, rate, assumption.hitRate)
		if not policy.Enough(ctx.settings, share) then
			review = true
			reason = reason .. string.format("\nA monster only takes about %.1f of your hits, so this comes too late.", hits)
			assumption.automatic = false
			assumption.calculation = assumption.calculation or { }
			local monsters = policy.Monsters(ctx.pace, assumption.hitRate, function(time) return policy.Enough(ctx.settings, (policy.MonsterShare(ctx.pace, rate, assumption.hitRate, time))) end)
			assumption.calculation.monsters = monsters
			about.on, about.onMore, about.share, about.data = nil, nil, nil, nil
			about.off, about.offMore = "monsters die before it helps", policy.TooFast(monsters)
		end
	end
	-- Counted as always active, so show how much of the time that really is
	if assumption and assumption.rule == "event-rate" and assumption.uptime > 0 and not about.off and not about.ask then
		about.share = about.share or 100 * assumption.uptime
	end
	if assumption and assumption.note and assumption.rule ~= "event-rate" and not about.on and not about.onMore and not (assumption.calculation and assumption.calculation.average) then
		about.onMore = assumption.note
	end
	if review and assumption and not about.off and not about.ask then
		if assumption.answer then about.off = assumption.answer
		elseif assumption.effectRefresh and not assumption.automatic then
			about.off = assumption.uptime < 0.005 and "your build almost never gives it" or string.format("it is active only about %.0f%% of the time", assumption.uptime * 100)
			about.offMore = string.format("PoB counts it when it is active at least %g%% of the time.", ctx.settings.effectUptime)
		elseif assumption.rule == "event-rate" and assumption.expected and not assumption.automatic then
			local expected, window = assumption.expected, assumption.window
			about.off = "it happens too rarely"
			about.offMore = string.format("It happens about %.1f times in %gs. PoB counts it when it is true at least %g%% of the time.", expected, window, ctx.settings.effectUptime)
		end
	end
	if existing and review then
		local now, before = weight(about, asked), weight(existing.about, existing.asked)
		if now < before or now == before and (now ~= 2 or (about.share or 0) <= (existing.about.share or 0)) then return end
	end
	local selected = not review
	if requires then
		local kept = { }
		-- A parent that nothing in this build uses has no proposal, such as Poisoned next to
		-- the number of Poisons. That only matters when this setting is hidden without it.
		local listed = type(option.ifOption) == "table" and option.ifOption or { option.ifOption }
		for _, parent in ipairs(requires) do
			if found[parent] or not ctx.derived[parent]
				and (isValueInArray(listed, parent) or visibility.isRelevantForBuild(optionsByName[parent], ctx.snapshot)) then
				t_insert(kept, parent)
			end
		end
		requires = kept[1] and kept or nil
	end
	for _, parent in ipairs(requires or { }) do
		local proposal = found[parent]
		local parentValue = build.configTab.input[parent]
		if proposal and proposal.selected then parentValue = proposal.value end
		if not enabledDependency(parentValue) then selected = false end
	end
	if about.share and about.share < 0.5 then about.share = nil end
	found[var] = {
		var = var, label = label or StripEscapes(option.label), value = value, useDefault = useDefault,
		section = sectionsByName[var],
		reason = reason, review = review or false, current = current,
		-- A supported setting is ready to apply, including a currently off
		-- checkbox. Only gameplay questions need an answer from the user.
		selected = selected, requires = requires, assumption = assumption, choices = choices, about = about, asked = asked,
	}
	return found[var]
end
-- Recent-activity proposal from a per-second rate over the fight window.
local function proposeRecent(ctx, var, rate, reason, label, evidence, known)
	if rate <= 0 then return end
	local assumption = policy.Rate(ctx.settings, rate, m_min(ctx.seconds, policy.recentWindow), known)
	ctx.propose({ var = var, reason = reason, review = not assumption.automatic, label = label, assumption = assumption, about = { evidence = evidence } })
end

-- Your main skill can be one that does no damage, such as Immortal Call. The
-- skills you ticked for Full DPS then set the pace: take the strongest of them.
local function noDamage(env)
	local main = env.player.mainSkill
	return not main.minion and not main.skillFlags.hit and (env.player.output.CombinedDPS or 0) <= 0
end
local function damageSkill(build, planned, env, snapshot)
	if not noDamage(env) then return build, env, snapshot end
	local best, bestEnv, bestSnapshot, most = build, env, snapshot, 0
	for index, group in ipairs(build.skillsTab.socketGroupList) do
		if group.includeInFullDPS and group.enabled and index ~= build.mainSocketGroup then
			local candidate = setmetatable({ mainSocketGroup = index }, { __index = build })
			local other, otherSnapshot = detectionEnv(candidate, planned)
			local output = other.minion and other.minion.output or other.player.output
			if (output.CombinedDPS or 0) > most then
				best, bestEnv, bestSnapshot, most = candidate, other, otherSnapshot, output.CombinedDPS
			end
		end
	end
	return best, bestEnv, bestSnapshot
end

local function addHelpers(ctx)
	function ctx.propose(spec) return proposeEntry(ctx, spec) end
	-- Rule modules keep the positional form; in-file callers use propose().
	function ctx.suggest(var, reason, review, label, value, requires, assumption, choices, activation, about)
		return ctx.propose({ var = var, reason = reason, review = review, label = label, value = value,
			requires = requires, assumption = assumption, choices = choices, activation = activation, about = about })
	end
	-- PoB knows why this does not count. The card says so instead of asking.
	-- `extra` adds other fields of `about`, such as share, only and data.
	function ctx.decline(var, off, offMore, reason, extra)
		local option, about = optionsByName[var], { off = off, offMore = offMore }
		for key, value in pairs(extra or { }) do if about[key] == nil then about[key] = value end end
		return ctx.propose({ var = var, reason = reason or off:gsub("^%l", string.upper) .. ".", review = true,
			value = about.value or option and option.type ~= "check" and 1 or nil, about = about })
	end
end

-- Stage 1: neutral environment, main-skill facts and the proposal helpers.
local function newScanContext(build, mapping, seconds, planned, settings, charges)
	seconds = tonumber(seconds) or 4
	if seconds ~= seconds or seconds == math.huge or seconds == -math.huge then seconds = 4 end
	seconds = m_max(1, m_min(300, seconds))
	local env, snapshot
	build, env, snapshot = damageSkill(build, planned, detectionEnv(build, planned))
	local mainSkill = env.player.mainSkill
	if charges then env.damageOutput = detectionEnv(build, planned, charges).player.output end
	settings = copyTable(settings, true)
	local ctx = {
		build = snapshot, snapshot = snapshot, originalBuild = build, env = env, mapping = mapping,
		seconds = seconds, planned = planned, settings = settings, options = optionsByName, defaultValue = DEFAULT,
		mainSkill = mainSkill, output = env.player.output,
		killActor = policy.MainKillActor(env), mainOutputs = { },
		-- found: proposals by var. derived: states PoB already derives from the
		-- build; they are reported and marked, never written, since a manual
		-- checkbox would keep forcing the condition after its source is removed.
		found = { }, derived = { }, derivedFrom = { },
		skillProbes = { [mainSkill] = env }, minionProbes = { }, configProbes = { },
		combatEnv = env, -- replaced by calculateCombat once conditions are established
	}
	registerMainOutput(ctx, env)
	ctx.activity = policy.Activity(ctx, env.player.output)
	ctx.hitRate = policy.HitRate(ctx, env.player.output)
	ctx.selfHit = mainSkill.skillFlags.hit and playerUsesSkill(mainSkill) and ctx.activity > 0
	ctx.lines, ctx.flaskLines = M.SourceLines(env), M.FlaskLines(env)
	addHelpers(ctx)
	-- Your main skill and the skills it works together with
	function ctx.Hitters() return grants.Hitters(ctx) end
	function ctx.probeSkill(skill, minionSkill) return probeSkill(ctx, skill, minionSkill) end
	function ctx.probeConfig(overrides) return probeConfig(ctx, overrides) end
	ctx.pace = policy.Pace(ctx)
	settings.incomingHitRate, settings.incomingUnblockable = ctx.pace.incoming, ctx.pace.unblockable
	ctx.facts = model.Facts(ctx)
	return ctx
end

-- Stage 2: states PoB derives itself on the player, minion and enemy actors.
local function collectDerivedStates(ctx)
	local env, build = ctx.env, ctx.originalBuild
	local function noteDerived(var, reason, sources)
		if optionsByName[var] and support.IsInScope(var) and not ctx.derived[var] then
			ctx.derived[var], ctx.derivedFrom[var] = reason .. (sources and "\nSource: " .. sources or ""), sources
		end
	end
	for var, condition in pairs(derivedConditions) do
		if not policy.rateControlled[var] and not shrines.controlled[var] and env.player.modDB:GetCondition(condition) then
			noteDerived(var, "PoB derives " .. condition .. " from your build.", conditionSources(env.player, condition, build))
		end
	end
	for var, condition in pairs(derivedEnemyConditions) do
		-- Tombfist's Maim applies in the context of the hitting main attack.
		local skillCfg = var == "conditionEnemyMaimed" and ctx.selfHit and ctx.hitRate > 0 and ctx.mainSkill.skillCfg or nil
		if env.enemy.modDB:GetCondition(condition, skillCfg) then
			noteDerived(var, "PoB calculates " .. condition .. " on the enemy from your build.", conditionSources(env.enemy, condition, build))
		end
	end
	-- A later rule can still propose the checkbox when it adds something PoB
	-- does not derive (a stronger ailment from hits, a travel skill's uptime).
	for var, condition in pairs(enemyConditions) do
		if env.enemy.modDB:GetCondition(condition) then
			noteDerived(var, "PoB derives the enemy's " .. condition .. " state from your build.", conditionSources(env.enemy, condition, build))
		end
	end
	-- These two flags describe how the selected skill applies ailments.
	local skillModList = ctx.mainSkill.skillModList
	if skillModList:Flag(ctx.mainSkill.skillCfg, "Condition:SingleBleed") then
		noteDerived("conditionSingleBleed", "PoB derives this from your main skill.")
	end
	if skillModList:Flag(ctx.mainSkill.skillCfg, "Condition:NonPoisonedOnly") then
		noteDerived("conditionNonPoisonedOnly", "PoB derives this from your main skill.")
	end
	-- Generated source links cover independently provided states on all three
	-- actor types. A benefit from a condition does not make this check pass.
	for var, rule in pairs(support.conditions) do
		local actor = env[rule.actor]
		local condition = rule.flag:match("^Condition:(.+)$")
		if not derivedEnemyConditions[var] and not policy.rateControlled[var] and not shrines.controlled[var]
			and actor and condition and actor.modDB:GetCondition(condition) then
			noteDerived(var, "PoB derives " .. condition .. " for the " .. rule.actor .. "."
				.. (rule.actor == "minion" and "\nChecked for the selected minion only." or ""), conditionSources(actor, condition, build))
		end
	end
end

local function proposeSecondaryHits(ctx)
	local needHit = not ctx.found.conditionHitRecently and not ctx.env.player.modDB:GetCondition("HitRecently")
		and visibility.isRelevantForBuild(optionsByName.conditionHitRecently, ctx.snapshot)
	local needSpell = not ctx.found.conditionHitSpellRecently and not ctx.env.player.modDB:GetCondition("HitSpellRecently")
		and visibility.isRelevantForBuild(optionsByName.conditionHitSpellRecently, ctx.snapshot)
	-- Such as The Iron Mass, which rewards your Skeletons for your own weapon hit.
	-- https://poedb.tw/us/The_Iron_Mass
	local needWeapon = not ctx.found.conditionHitRecentlyWithWeapon and not ctx.env.player.modDB:GetCondition("HitRecentlyWithWeapon")
		and not ctx.env.player.modDB:GetCondition("Unarmed") and visibility.isRelevantForBuild(optionsByName.conditionHitRecentlyWithWeapon, ctx.snapshot)
	if not (needHit or needSpell or needWeapon) then return end
	for _, skill in ipairs(ctx.env.player.activeSkillList) do
		local weapon = skill.skillFlags.weapon1Attack or skill.skillFlags.weapon2Attack
		if skill ~= ctx.mainSkill and skill.skillFlags.hit and (needHit or needSpell and skill.skillFlags.spell or needWeapon and weapon)
			and playerUsesSkill(skill) then
			local use, probe = ctx.facts.Use(skill), ctx.probeSkill(skill)
			if probe and model.HasGeneratingHit(probe.player.output) then
				local name = skill.activeEffect.grantedEffect.name
				local rate = use.hits or use.kind == "movement" and use.rate or 0
				local function hit(var)
					if rate > 0 then
						proposeRecent(ctx, var, rate, "Enabled skill: " .. name .. "." .. (use.link and " " .. use.link or ""), "Recent hits with " .. name)
						return ctx.found[var] ~= nil and not ctx.found[var].review
					end
					ctx.decline(var, "your main skill doesn't do this", "Only while you also hit with " .. name .. ".", nil, { only = name })
				end
				if needHit then needHit = not hit("conditionHitRecently") end
				if needSpell and skill.skillFlags.spell then needSpell = not hit("conditionHitSpellRecently") end
				if needWeapon and weapon then needWeapon = not hit("conditionHitRecentlyWithWeapon") end
				if not (needHit or needSpell or needWeapon) then return end
			end
		end
	end
end

-- What you take after a block, when an item or passive changes your block chance then.
-- https://poedb.tw/us/Mistwall  https://poedb.tw/us/Daressos_Courage
local function blockStates(ctx, before)
	local any, kinds
	for name, mods in pairs(ctx.env.player.modDB.mods) do
		for _, mod in ipairs(name:find("Block", 1, true) and mods or { }) do
			for _, tag in ipairs(mod) do
				if tag.type == "Condition" then
					any = any or tag.var == "BlockedRecently"
					kinds = kinds or tag.var == "BlockedAttackRecently" or tag.var == "BlockedSpellRecently"
				end
			end
		end
	end
	if not any and not kinds then return end
	local function after(attack, spell)
		pause(true)
		local env = detectionEnv(ctx.originalBuild, ctx.planned, { conditionBlockedRecently = true, conditionBlockedAttackRecently = attack, conditionBlockedSpellRecently = spell })
		return policy.Incoming(ctx.settings, env.player.output, env.configInput.enemyDamageType)
	end
	local both = after(true, true)
	return { before, kinds and after(true) or both, kinds and after(nil, true) or both, both }, kinds
end

-- Stage 3: recent hits with the main skill and frequent incoming events.
local function proposeIncomingEvents(ctx)
	local mainSkill, output, env = ctx.mainSkill, ctx.output, ctx.env
	if ctx.selfHit then
		local reason = "Main skill: " .. mainSkill.activeEffect.grantedEffect.name .. ". Calculated from its hit rate."
		local evidence = "Your main skill is " .. mainSkill.activeEffect.grantedEffect.name .. "."
		proposeRecent(ctx, "conditionHitRecently", ctx.hitRate, reason, "Recent hits with your main skill", evidence)
		if mainSkill.skillFlags.spell then proposeRecent(ctx, "conditionHitSpellRecently", ctx.hitRate, reason, "Recent spell hits with your main skill", evidence) end
		if mainSkill.skillFlags.attack and (mainSkill.skillFlags.weapon1Attack or mainSkill.skillFlags.weapon2Attack)
			and not env.player.modDB:GetCondition("Unarmed") then
			proposeRecent(ctx, "conditionHitRecentlyWithWeapon", ctx.hitRate, reason, "Recent hits with your weapon", evidence)
		end
	end
	proposeSecondaryHits(ctx)
	-- Frequent incoming events are modelled under an explicit combat policy.
	-- Use calculated, neutral chances so a recent-block bonus cannot activate
	-- itself, and never substitute spell block for attack block or vice versa.
	local incomingFacts = policy.Incoming(ctx.settings, output, env.configInput.enemyDamageType)
	local attackBlock, spellBlock = incomingFacts.attackBlockChance, incomingFacts.spellBlockChance
	local blockReason = string.format("Incoming attack block: %.1f%%, spell block: %.1f%%.", attackBlock, spellBlock)
	local blockText = string.format("You block %.1f%% of attacks and %.1f%% of spells.", attackBlock, spellBlock)
	local states, kinds = blockStates(ctx, incomingFacts)
	local rates, changes = incomingFacts, nil
	if states then
		rates = policy.Blocks(states)
		ctx.blocks = rates
		changes = kinds and string.format("For 4 seconds after you block an attack, you block %.0f%% of spells. After you block a spell, you block %.0f%% of attacks.",
				states[2].spellBlockChance, states[3].attackBlockChance)
			or string.format("For 4 seconds after a block, you block %.0f%% of attacks and %.0f%% of spells.", states[4].attackBlockChance, states[4].spellBlockChance)
	end
	local function incoming(var, name, rate, known, reason, on, window)
		if rate <= 0 then return end
		window = window or m_min(ctx.seconds, policy.recentWindow)
		local assumption = policy.Rate(ctx.settings, rate, window, known)
		local about = { on = assumption.automatic and on or nil, share = assumption.uptime * 100, data = { rate = rate, duration = window } }
		if known then
			if about.on then about.onMore = changes or blockText
			else about.off, about.offMore = string.format("it is active only about %.0f%% of the time", about.share), changes end
		end
		ctx.propose({ var = var, reason = reason, review = not assumption.automatic, label = name, assumption = assumption, about = about })
	end
	local blocks, suppresses = "you block often enough", "you suppress spells often enough"
	incoming("conditionBlockedRecently", "Recent blocks from incoming hits", rates.blockRate, rates.share, blockReason, blocks)
	incoming("conditionBlockedAttackRecently", "Recent attack blocks", rates.attackBlockRate, rates.attackShare, blockReason, blocks)
	incoming("conditionBlockedSpellRecently", "Recent spell blocks", rates.spellBlockRate, rates.spellShare, blockReason, blocks)
	incoming("conditionSuppressedRecently", "Recent spell suppression", incomingFacts.suppressionRate, nil,
		string.format("Calculated spell suppression chance: %.1f%%.", output.EffectiveSpellSuppressionChance or output.SpellSuppressionChance or 0), suppresses)
	local target = env.configInput.enemyIsBoss
	if target == "Boss" or target == "Pinnacle" or target == "Uber" then
		incoming("conditionBlockedHitFromUniqueEnemyInPast10Sec", "Blocked a unique target's hit in the past 10 seconds", rates.blockRate, rates.longShare,
			blockReason .. "\nTarget: " .. target .. ".", blocks, 10)
	elseif rates.blockRate > 0 then
		ctx.decline("conditionBlockedHitFromUniqueEnemyInPast10Sec", "most monsters are not Unique", "Turn it on to see your stats against a Unique enemy.", blockReason)
	end
end

-- Estimates that follow from combat use PoB's own result with the recent hits,
-- blocks and suppression from stage 3 on. Those passed on neutral chances, so
-- lucky block "if you've Blocked Recently" counts here without proving itself.
local function calculateCombat(ctx)
	local accepted = { }
	local rejected = ctx.originalBuild.configTab.autoRejected or { }
	for var, entry in pairs(ctx.found) do
		if entry.selected and entry.value == true and not rejected[var] then accepted[var] = true end
	end
	if not next(accepted) then return end
	pause(true)
	ctx.combatEnv = detectionEnv(ctx.originalBuild, ctx.planned, accepted)
	registerMainOutput(ctx, ctx.combatEnv)
end

-- Stage 4: effects granted by sources, the main skill's own use and its hits.
-- CanBeElusive also covers kills, blocks and Withering Step. Only an
-- applicable on-crit source can turn this skill's crits into Elusive rolls.
-- https://poedb.tw/us/Elusive  https://poedb.tw/us/Mistwalker
-- https://poedb.tw/us/Nightblade_Support  https://poedb.tw/us/Withering_Step
local function elusiveOnCrit(ctx, skill)
	if skill.skillModList:Flag(skill.skillCfg, "SupportedByNightblade") then
		return 100, skill.activeEffect.grantedEffect.name .. " is linked to Nightblade Support."
	end
	local eligible, sources, chance = { }, { }, 0
	for _, entry in ipairs(skill.skillModList:Tabulate("FLAG", skill.skillCfg, "Condition:CanBeElusive")) do
		if entry.mod.source then eligible[entry.mod.source] = true end
	end
	for _, line in ipairs(ctx.lines) do
		local text = model.NormalizeLine(line.text)
		local roll = text == "gain elusive on critical strike" and 100
			or tonumber(text:match("^([%d%.]+)%% chance to gain elusive on critical strike$"))
		if roll and roll > 0 then
			for _, mod in ipairs(line.mods or { }) do
				if mod.name == "Condition:CanBeElusive" and eligible[mod.source] then
					chance = chance + roll
					t_insert(sources, line.source .. "\n" .. line.text)
					break
				end
			end
		end
	end
	return m_min(100, chance), t_concat(sources, "\n")
end
-- The seconds one Elusive lasts and its average effect while it does. It loses 20%
-- effect per second, and you cannot gain it again before it ends. This follows
-- PoB's own Elusive calculation in CalcPerform. https://poedb.tw/us/Elusive
local function elusiveTime(ctx)
	local db, skillModList = ctx.env.player.modDB, ctx.mainSkill.skillModList
	local inc = db:Sum("INC", nil, "ElusiveEffect", "BuffEffectOnSelf") + (db:Max({ source = "Skill" }, "ElusiveEffect") or 0)
	if skillModList:Flag(nil, "SupportedByNightblade") then inc = inc + db:Sum("INC", nil, "NightbladeSupportedElusiveEffect") end
	local start = (1 + inc / 100) * db:More(nil, "ElusiveEffect", "BuffEffectOnSelf") * 100
	local lowest = db:Override(nil, "ElusiveEffectMinThreshold") or 0
	local perSecond = 20 / (1 + db:Sum("INC", nil, "ElusiveEffectLossSlower") / 100)
	local rising = db:Sum("BASE", nil, "ElusiveEffectIncreaseDuration")
	local peak = start + perSecond * rising
	local falling = m_max(0, peak - lowest) / perSecond
	if rising + falling <= 0 then return 0, 0 end
	return rising + falling, ((start + peak) / 2 * rising + (peak + lowest) / 2 * falling) / (rising + falling)
end
local function proposeElusive(ctx)
	if not visibility.isRelevantForBuild(optionsByName.buffElusive, ctx.snapshot) then return end
	local pace, player = ctx.pace, ctx.env.player
	-- Gains per second over the whole fight, travel between packs included
	local gains, reasons, only, moving, blink = 0, { }, nil, nil, false
	local function add(rate, reason)
		if rate > 0 then gains = gains + rate; t_insert(reasons, reason) end
	end
	for _, skill in ipairs(player.activeSkillList) do
		if skill.activeEffect.grantedEffect.id == "WitheringStep" and model.SkillEnabled(skill) then blink = true end
		if playerUsesSkill(skill) and skill.skillFlags.hit then
			local chance, source = elusiveOnCrit(ctx, skill)
			local use = chance > 0 and ctx.facts.Use(skill)
			if use and use.kind == "movement" then
				local probe = ctx.probeSkill(skill)
				local crit = probe and probe.player.output.CritChance or 0
				if crit > 0 then
					moving = moving or skill.activeEffect.grantedEffect.name
					-- Every monster you pass through can roll it
					add(use.rate * (1 - (1 - crit / 100 * chance / 100) ^ (pace.perHit or 1)), source)
				end
			elseif use and (use.kind == "main" or use.kind == "linked") then
				add((use.hits or 0) * pace.fighting * (use.output and use.output.CritChance or 0) / 100 * chance / 100, source)
			elseif use and chance >= 100 then
				only = only or use.only
			end
		end
	end
	local blocks = policy.BlockRate(ctx, ctx.output)
	for _, line in ipairs(ctx.lines) do
		local text = model.NormalizeLine(line.text)
		local onKill = tonumber(text:match("^([%d%.]+)%% chance to gain elusive on kill$"))
		local onBlock = tonumber(text:match("^([%d%.]+)%% chance to gain elusive when you block while dual wielding$"))
		if onKill and ctx.killActor == "player" and policy.KillRate(ctx, "player") > 0 then
			-- A pack dies at almost the same time, so it gives Elusive once at most
			add((1 - (1 - m_min(100, onKill) / 100) ^ pace.packSize) / (pace.killTime + pace.travel), line.source .. "\n" .. line.text)
		elseif onBlock and player.modDB:GetCondition("DualWielding") then
			add(blocks * m_min(100, onBlock) / 100, line.source .. "\n" .. line.text)
		end
	end
	local duration, effect = elusiveTime(ctx)
	local share = policy.Share(gains, duration, true)
	-- You can't gain it again while you have it. https://poedb.tw/us/Elusive
	local data = { rate = gains, duration = duration, share = share * 100, once = true }
	local enough = policy.Enough(ctx.settings, share)
	if enough then
		local assumption = policy.Scenario("You gain it again soon after it ends.")
		assumption.uptime = share
		local average = math.floor(effect * share + 0.5)
		ctx.propose({ var = "buffElusive", label = "Elusive", assumption = assumption,
			reason = t_concat(reasons, "\n") .. string.format("\nOne Elusive lasts %.1fs and you gain it again after about %.1fs.", duration, 1 / gains),
			about = { on = "you gain it often enough", onMore = string.format("It fades, and you have it about %.0f%% of the time. PoB counts the average.", share * 100), share = share * 100, averaged = true, data = data } })
		ctx.propose({ var = "overrideBuffElusive", label = "Average effect of Elusive: " .. average, value = average, requires = { "buffElusive" }, assumption = assumption,
			reason = string.format("Elusive starts strong and fades. Its average effect is %.0f%%, and you have it about %.0f%% of the time.", effect, share * 100),
			about = { on = "Elusive fades and is not always up", share = share * 100, data = data } })
	elseif gains > 0 then
		ctx.decline("buffElusive", string.format("you have it only about %.0f%% of the time", share * 100),
			string.format("PoB counts it when you have it at least %g%% of the time.", ctx.settings.effectUptime), t_concat(reasons, "\n"), { share = share * 100, data = data })
	elseif moving and ctx.mapping then
		ctx.decline("buffElusive", "you travel with another skill", "Only while you also use " .. moving .. ".", nil, { only = moving })
	elseif moving then
		ctx.propose({ var = "buffElusive", review = true, label = "Do you keep using " .. moving .. " on bosses?",
			reason = moving .. " can give you Elusive.", about = { ask = "Do you keep using " .. moving .. " on bosses?", only = moving } })
	elseif only then
		ctx.decline("buffElusive", "your main skill doesn't give it", "Only while you also use " .. only .. ".", nil, { only = only })
	elseif blink then
		-- https://poedb.tw/us/Withering_Step
		ctx.decline("buffElusive", "Withering Step's Elusive ends when you use a skill")
	else
		ctx.decline("buffElusive", ctx.mapping and "nothing you do while mapping gives it" or "nothing you do in this fight gives it")
	end
end

-- Buffs from one line on an item or passive, that PoB only offers as a checkbox.
-- Each rule returns how much of the time you have it (0 to 1), or why you don't.
local grantedStates = {
	-- https://poedb.tw/us/Sacrificial_Zeal lasts 4 seconds
	buffSacrificialZeal = function(ctx)
		local rate = model.UseRate(ctx, ctx.mainSkill, ctx.output)
		return m_min(1, 4 * rate), "you use a skill all the time"
	end,
	-- It lasts 4 seconds: the reminder text on the passive tree. Flasks that stay on
	-- without using them, as with Mageblood, don't count as a use.
	buffAlchemistsGenius = function(ctx)
		local rate, chance = 0, 0
		for _, line in ipairs(ctx.lines) do
			local text = model.NormalizeLine(line.text)
			if text == "gain alchemist's genius when you use a flask" then chance = 100 end
			chance = m_max(chance, tonumber(text:match("^([%d%.]+)%% chance to gain alchemist's genius when you use a flask$")) or 0)
		end
		for _, flask in ipairs(flaskSupply(ctx)) do
			if not flask.constant and flask.duration > 0 then
				local covered = 1
				if ctx.pace.bossTime then
					local time, total = policy.FlaskTime(flask, ctx.pace)
					covered = total > 0 and time / total or 0
				end
				rate = rate + covered / flask.duration
			end
		end
		if rate <= 0 then return 0, nil, "you have no flasks turned on that you use yourself" end
		return policy.Share(rate * m_min(100, chance) / 100, 4), "you use your flasks often enough"
	end,
	-- https://poedb.tw/us/Arborix (older versions of the bow)  https://poedb.tw/us/Vulconus
	conditionHaveArborix = function() return 0.5, "it is on for 8s of every 16s" end,
	conditionHaveVulconus = function() return 0.5, "it is on for 4s of every 8s" end,
	conditionEnemyExcommunicated = function(ctx)
		local duration = 0
		for _, line in ipairs(ctx.lines) do
			duration = m_max(duration, tonumber(model.NormalizeLine(line.text):match("^excommunicate enemies on melee hit for (%d+) seconds$")) or 0)
		end
		for _, effect in ipairs(ctx.mainSkill.effectList) do
			local stats = calcLib.buildSkillInstanceStats(effect, effect.grantedEffect)
			duration = m_max(duration, (stats.support_excommunicate_on_melee_attack_hit_for_X_ms or stats.excommunicate_on_melee_attack_hit_for_X_ms or 0) / 1000)
		end
		if duration <= 0 then return 0, nil, "your main skill doesn't do this" end
		if not ctx.mainSkill.skillFlags.melee or not ctx.selfHit then return 0, nil, "only your own melee hits do this" end
		return policy.Share(ctx.hitRate, duration), "your melee hits do this"
	end,
	-- https://poedb.tw/us/Vaal_Arc
	buffVaalArcLuckyHits = function() return 0, nil, "it only lasts 4s after Vaal Arc" end,
	buffWildSavagery = function() return 0, nil, "it only lasts a moment after you reach maximum Rage" end,
	conditionCanBeCurseImmune = function() return 0, nil, "it needs a kill on an enemy with your Hex" end,
	conditionHaveManaStorm = function() return 0, nil, "PoB has no source for how much Mana is left at each cast" end,
	buffFanaticism = function() return 0, nil, "PoB has no source for how fast you gain Fanatic Charges" end,
	-- https://poedb.tw/us/Everlasting_Sacrifice
	EverlastingSacrifice = function() return 0, nil, nil, "Do you refill all your Energy Shield every 4s?" end,
}
local function proposeGrantedStates(ctx)
	for var, flag in pairs(support.availability) do
		if grantedStates[var] and (ctx.mainSkill.skillModList:Flag(nil, flag) or ctx.env.player.modDB:Flag(nil, flag)) then
			local share, on, off, ask = grantedStates[var](ctx)
			if ask then
				ctx.propose({ var = var, review = true, label = ask, reason = "Your build can give you this.", about = { ask = ask } })
			elseif share >= 0.5 then
				local assumption = policy.Scenario(on:gsub("^%l", string.upper) .. ".")
				assumption.uptime = share
				ctx.propose({ var = var, label = StripEscapes(optionsByName[var].label), reason = "Your build gives you this.", assumption = assumption,
					about = { on = on, share = share * 100 } })
			else
				ctx.decline(var, off or string.format("it is active only about %.0f%% of the time", share * 100), nil, nil, { share = share > 0 and share * 100 or nil })
			end
		end
	end
end

local function proposeMainSkillEffects(ctx)
	local mainSkill, output, env, build = ctx.mainSkill, ctx.output, ctx.env, ctx.originalBuild
	local selfHit, hitRate, activity, killActor = ctx.selfHit, ctx.hitRate, ctx.activity, ctx.killActor
	proposeGrantedStates(ctx)
	-- PoB counts empty sockets itself. Only an existing manual override that
	-- disagrees with that count is worth a row: writing the computed number
	-- would freeze a value the calculation already keeps up to date.
	for _, color in ipairs({ "Red", "Green", "Blue", "White" }) do
		local var = "overrideEmpty" .. color .. "Sockets"
		local count = env.itemModDB.multipliers["Empty" .. color .. "SocketsInAnySlot"] or 0
		local override = build.configTab.input[var]
		if override ~= nil and override ~= count then
			ctx.propose({ var = var, reason = "Counted " .. count .. " empty " .. color:lower()
				.. " sockets; your override says " .. tostring(override) .. ".", review = true,
				label = "Use PoB's count of " .. count .. " empty " .. color:lower() .. " sockets instead of " .. tostring(override) .. "?", value = DEFAULT })
		end
	end
	for _, line in ipairs(ctx.lines) do
		local text = StripEscapes(line.text):lower()
		-- Onslaught from your minions' kills is in ConfigAutoRulesCombat.
		local chance, duration = text:match("^([%d%.]+)%% chance to gain onslaught for ([%d%.]+) seconds on kill$")
		local kills = killActor == "player" and policy.KillRate(ctx, killActor) or 0
		if kills > 0 and chance and tonumber(chance) > 0 then
			-- PoB already turns it on after a kill, so only add it when it hardly ever ends
			local onslaught = policy.Refresh(ctx.settings, kills * m_min(100, tonumber(chance)) / 100, tonumber(duration), ctx.seconds)
			onslaught.answer = onslaught.automatic and "PoB already turns it on after a kill" or nil
			onslaught.automatic = onslaught.uptime >= 0.95
			ctx.propose({ var = "buffOnslaught", review = not onslaught.automatic, reason = line.source .. "\n" .. line.text, label = "Onslaught from your kills",
				assumption = onslaught })
		end
	end
	local name = mainSkill.activeEffect.grantedEffect.name
	proposeElusive(ctx)
	if selfHit and (output.CritChance or 0) > 0 then
		local rate = output.CritChance / 100 * hitRate
		local reason = "Main skill: " .. name .. ". Uses its crit chance and hit rate."
		proposeRecent(ctx, "conditionCritRecently", rate, reason, "Recent crits with your main skill")
		proposeRecent(ctx, "conditionSkillCritRecently", rate, reason, "Your main skill has crit recently")
	end
	if selfHit and (output.CritChance or 0) < 100 then
		proposeRecent(ctx, "conditionNonCritRecently", (1 - (output.CritChance or 0) / 100) * hitRate,
			"Main skill: " .. name .. ". Uses its non-crit chance and hit rate.", "Recent non-crits with your main skill")
	end
	if activity > 0 and playerUsesSkill(mainSkill) and not mainSkill.skillData.triggered
		and (mainSkill.skillFlags.hit or mainSkill.skillTypes[SkillType.Channel]) then
		ctx.propose({ var = "conditionUsedSkillRecently", reason = "You are using " .. name
			.. " as your main skill.",
			review = activity < 1, label = "Using your main skill during combat" })
		if mainSkill.skillTypes[SkillType.Brand] then
			ctx.propose({ var = "conditionUsedBrandRecently", reason = "Main self-used brand: " .. name .. ".", review = activity < 1,
				label = "Recent use of your main brand", assumption = policy.Scenario("You cast your main brand within the last four seconds.") })
		end
		for _, element in ipairs({ "Fire", "Cold" }) do
			if mainSkill.skillTypes[SkillType[element]] then
				ctx.propose({ var = "conditionUsed" .. element .. "SkillRecently", reason = "Main skill: " .. name
					.. ", a " .. element:lower() .. " skill.", review = activity < 1,
					label = "Recently used your " .. element:lower() .. " main skill" })
			end
		end
	end
	if killActor then
		local var = killActor == "player" and "conditionKilledRecently" or killActor == "totem" and "conditionTotemsKilledRecently"
			or "conditionMinionsKilledRecently"
		proposeRecent(ctx, var, policy.KillRate(ctx, killActor), string.format("One pack takes %.1fs to kill and %.1fs to reach.",
			ctx.pace.killTime or 0, ctx.pace.travel or 0), StripEscapes(optionsByName[var].label), nil, policy.KillShare(ctx.pace, policy.recentWindow))
	end
	for _, element in ipairs({ "Fire", "Cold", "Lightning" }) do
		if activity > 0 and mainSkill.skillFlags.hit and mainSkill.skillFlags["apply" .. element .. "Exposure"] then
			-- Exposure lasts 4 seconds: https://poedb.tw/us/Exposure
			local chance = m_min(100, mainSkill.skillModList:Sum("BASE", mainSkill.skillCfg, element .. "ExposureChance"))
			local assumption = policy.Refresh(ctx.settings, policy.RawHitRate(output) * activity * chance / 100, 4, ctx.seconds,
				chance >= 100 and m_min(1, policy.RawHitRate(output) * activity * 4) or nil)
			ctx.propose({ var = "conditionEnemy" .. element .. "Exposure", reason = string.format("Main skill: %s. %g%% chance to apply %s Exposure on hit.",
				name, chance, element), review = not assumption.automatic, label = element .. " Exposure from your main skill", assumption = assumption })
		end
	end
end

-- Stage 5: enabled auxiliary skills can supply a condition even when they are
-- not selected as the main skill. Their actual use is an explicit assumption.
local function proposeAuxiliarySkills(ctx)
	local mainSkill, output, env, activity = ctx.mainSkill, ctx.output, ctx.env, ctx.activity
	local found = ctx.found
	for _, skill in ipairs(env.player.activeSkillList) do
		local name = skill.activeEffect.grantedEffect.name
		if model.SkillEnabled(skill) then
			if name:match("^Righteous Fire") and playerUsesSkill(skill) and env.player.modDB:Sum("BASE", nil, "FireDegen") > 0 then
				ctx.propose({ var = "conditionBurning", reason = "Enabled skill: " .. name
					.. ". It burns you while active." })
			end
			if skill.activeEffect.grantedEffect.id == "WaveOfConviction" then
				local probe = ctx.probeSkill(skill)
				local element = probe and exposureType(probe.player.output)
				if element then
					local assumption, branded = waveApplication(ctx, skill, probe, element)
					local automatic = assumption and assumption.automatic or false
					local use = ctx.facts.Use(skill)
					if automatic then
						ctx.propose({ var = "waveOfConvictionExposureType", reason = name .. " deals only " .. element:lower() .. " hit damage"
							.. (branded and ", triggered by Arcanist Brand." or "."),
							label = element .. " Exposure from Wave of Conviction", value = element, assumption = assumption })
					elseif use.kind == "main" or use.kind == "linked" then
						-- PoB's average hit decides the element. https://poedb.tw/us/Wave_of_Conviction
						local refresh = policy.Refresh(ctx.settings, use.hits or 0, probe.player.output.DurationSecondary or 0, ctx.seconds)
						ctx.propose({ var = "waveOfConvictionExposureType", reason = name .. " deals mostly " .. element:lower() .. " damage.",
							review = not refresh.automatic, label = element .. " Exposure from Wave of Conviction", value = element, assumption = refresh })
					else
						ctx.decline("waveOfConvictionExposureType", "your main skill doesn't use it", "Only while you also use " .. (use.only or name) .. ".",
							name .. " deals mostly " .. element:lower() .. " damage.", { only = use.only or name, value = element })
					end
					if automatic and branded and found.waveOfConvictionExposureType
						and found.waveOfConvictionExposureType.assumption == assumption then
						ctx.arcanistWave = assumption
						ctx.propose({ var = "targetBrandedEnemy", reason = "Your Arcanist Brand triggers Wave of Conviction on this target.", review = false,
							label = "Arcanist Brand attached to the target", value = true, requires = { "waveOfConvictionExposureType" },
								assumption = assumption })
					end
				end
			end
			if skill.skillFlags.totem and not ctx.derived.conditionHaveTotem then
				ctx.propose({ var = "conditionHaveTotem", reason = "Enabled skill: " .. name .. ".", label = name .. " is summoned",
					assumption = policy.Scenario("You keep " .. name .. " summoned."), about = { on = "you use " .. name } })
			end
			local skillActivity = skill == mainSkill and activity or 1
			if skillActivity > 0 and skill.skillTypes[SkillType.Warcry] then
				local probe = playerUsesSkill(skill) and not skill.skillData.triggered and ctx.probeSkill(skill)
				local assumption = policy.Warcry(probe and (probe.player.output.Cooldown or probe.player.output.Time), skillActivity)
				ctx.propose({ var = "conditionUsedWarcryRecently", reason = "Enabled warcry: " .. name .. ".", review = not assumption.automatic,
					label = "Recent use of " .. name, assumption = assumption })
			end
			if skillActivity > 0 and playerUsesSkill(skill) and not skill.skillData.triggered and skill.skillTypes[SkillType.Travel] then
				local probe = ctx.probeSkill(skill)
				local assumption = policy.SkillUse(probe and (probe.player.output.Cooldown or probe.player.output.Time), skillActivity)
				ctx.propose({ var = "conditionUsedTravelSkillRecently", reason = "Enabled travel skill: " .. name .. ".", review = not assumption.automatic,
					label = "Recent use of " .. name, assumption = assumption })
				if name == "Dash" then
					ctx.propose({ var = "conditionUsedDashRecently", reason = "Enabled self-cast Dash.", review = not assumption.automatic,
						label = "Recently cast Dash", assumption = assumption })
				end
			end
			-- In maps you cross the gaps between packs with it. A boss fight may not need it.
			if skillActivity > 0 and playerUsesSkill(skill) and not skill.skillData.triggered and skill.skillTypes[SkillType.Movement] then
				local probe = ctx.probeSkill(skill)
				local assumption = policy.SkillUse(probe and (probe.player.output.Cooldown or probe.player.output.Time), skillActivity)
				ctx.propose({ var = "conditionUsedMovementSkillRecently", reason = "Enabled movement skill: " .. name .. ".",
					review = not (ctx.mapping and assumption.automatic), label = "Recent use of " .. name, assumption = assumption,
					about = not ctx.mapping and { ask = "Do you keep using " .. name .. " on bosses?" } or nil })
			end
			if name:match("^Summon Lightning Golem") then
				ctx.propose({ var = "summonLightningGolemEnableWrath", reason = "Enabled skill: " .. name
					.. ". Its aura reaches nearby allies.", label = "Your Lightning Golem's aura",
					-- https://poedb.tw/us/Summon_Lightning_Golem
					assumption = policy.Scenario("Your golem stays near you and keeps casting its aura."),
					about = { on = "your Lightning Golem casts it", onMore = "PoB assumes that the golem stays near you." } })
			end
			if playerUsesSkill(skill) then
				local use = ctx.facts.Use(skill)
				for _, effect in ipairs(skill.effectList) do
					if effect.grantedEffect.id == "SupportInfusedChannelling" and skill.skillTypes[SkillType.Channel] then
						-- https://poedb.tw/us/Infused_Channelling_Support
						if skill == mainSkill and activity > 0 or use.kind == "linked" then
							ctx.propose({ var = "infusedChannellingInfusion", reason = "Enabled skill: " .. name .. ", supported by Infused Channelling.",
								label = "Infused Channelling while using " .. name, assumption = policy.Scenario("You keep channelling " .. name .. "."),
								about = { on = "you keep channelling " .. name } })
						else
							ctx.decline("infusedChannellingInfusion", "you don't attack with " .. name, "Only while you also use " .. name .. ".",
								"Enabled skill: " .. name .. ", supported by Infused Channelling.", { only = name })
						end
					end
					local buff = resourceBuffs[effect.grantedEffect.id]
					if buff then
						local stats = calcLib.buildSkillInstanceStats(effect, effect.grantedEffect)
						local threshold, duration = stats[buff.threshold] or 0, (stats[buff.duration] or 0) / 1000
						local perSecond, resource, reason = 0, buff.resource:lower(), "Enabled skill: " .. name .. ", supported by " .. buff.name .. "."
						if skill == mainSkill then perSecond = (output[buff.resource .. "PerSecondCost"] or 0) * activity
						elseif use.output and use.kind == "linked" then perSecond = use.output[buff.resource .. "PerSecondCost"] or 0
						elseif use.rate > 0 then
							local probe = ctx.probeSkill(skill)
							perSecond = (probe and probe.player.output[buff.resource .. "Cost"] or 0) * use.rate
						end
						-- https://poedb.tw/us/Eldritch_Battery
						if buff.resource == "Mana" and env.player.modDB:Flag(nil, "EnergyShieldProtectsMana") then
							ctx.decline(buff.var, "Eldritch Battery pays with Energy Shield first", "PoB has no source that this counts as Mana spent.", reason)
						elseif threshold > 0 and perSecond > 0 then
							-- Spending adds up until it reaches the threshold, so you gain the buff
							-- again every threshold / spending seconds.
							-- https://poedb.tw/us/Arcane_Surge_Support  https://poedb.tw/us/Lifetap_Support
							local share = m_min(1, duration * perSecond / threshold)
							local data = { rate = perSecond, unit = buff.resource, duration = duration, share = share * 100, needs = threshold }
							reason = reason .. string.format("\n%s spends about %.0f %s per second. The buff needs %.0f and lasts %.0fs.", name, perSecond, resource, threshold, duration)
							if share >= 0.5 then
								local assumption = policy.Scenario("You keep using " .. name .. ".")
								assumption.uptime = share
								ctx.propose({ var = buff.var, reason = reason, label = buff.name .. " from using " .. name, assumption = assumption,
									about = { on = "you spend enough " .. resource .. " on " .. name, share = share * 100, data = data } })
							else
								ctx.decline(buff.var, "you spend too little " .. resource .. " on " .. name,
									string.format("You would have it about %.0f%% of the time.", share * 100), reason, { share = share * 100, data = data })
							end
						elseif skill ~= mainSkill then
							ctx.decline(buff.var, "you don't use " .. name .. " all the time", "Only while you also use " .. name .. ".", reason, { only = name })
						end
					end
				end
			end
			for _, effect in ipairs(skill.effectList) do
				if effect.grantedEffect.name == "Feeding Frenzy" and skill.minion then
					-- https://poedb.tw/us/Feeding_Frenzy_Support
					local stats, probe = calcLib.buildSkillInstanceStats(effect, effect.grantedEffect), ctx.probeSkill(skill)
					local chance = m_min(100, stats["minion_grant_puppet_master_buff_to_parent_on_hit_%"] or 0)
					local hits = probe and probe.minion and ctx.facts.MinionHitRate(skill) * m_max(1, probe.player.output.ActiveMinionLimit or 1) or 0
					local assumption = policy.Refresh(ctx.settings, hits * chance / 100, (stats.puppet_master_base_duration_ms or 0) / 1000, ctx.seconds)
					ctx.propose({ var = "feedingFrenzyFeedingFrenzyActive", review = not assumption.automatic, label = "Feeding Frenzy from " .. name, assumption = assumption,
						reason = string.format("%s, supported by Feeding Frenzy.\n%.1f hits per second, %g%% chance per hit.\nActive about %.0f%% of the time.",
							name, hits, chance, assumption.uptime * 100) })
				end
				if effect.grantedEffect.name == "Elemental Army" and skill.minion then
					local probe = ctx.probeSkill(skill)
					local element = probe and probe.minion and exposureType(probe.minion.output)
					if element then
						-- Every hit applies it. https://poedb.tw/us/Elemental_Army_Support
						local hits = ctx.facts.MinionHitRate(skill) * m_max(1, probe.player.output.ActiveMinionLimit or 1)
						ctx.propose({ var = "elementalArmyExposureType", reason = "Enabled minion skill: " .. name
							.. ", supported by Elemental Army. Its minion mostly deals " .. element:lower() .. " damage.",
							label = element .. " Exposure from your Elemental Army minion", value = element, assumption = policy.Refresh(ctx.settings, hits, 4, ctx.seconds) })
					end
				end
			end
		end
	end
end

local function proposeBurningTarget(ctx)
	local ignite = ctx.found.conditionEnemyIgnited
	if ctx.derived.conditionEnemyBurning or (ignite and ignite.selected)
		or not visibility.isRelevantForBuild(optionsByName.conditionEnemyBurning, ctx.snapshot) then return end
	local other
	for _, skill in ipairs(ctx.env.player.activeSkillList) do
		local effect, main = skill.activeEffect.grantedEffect, skill == ctx.mainSkill
		if skill.skillTypes[SkillType.CausesBurning] and not skill.minion
			and (main and ctx.activity > 0 or not main and playerUsesSkill(skill) and events.IsDirect(skill)) then
			local probe = ctx.probeSkill(skill)
			if probe and (probe.player.output.FireDot or 0) > 0 then
				local use = ctx.facts.Use(skill)
				if use.kind == "main" or use.kind == "linked" then
					return ctx.propose({ var = "conditionEnemyBurning", label = effect.name .. " burns the enemy", reason = "Enabled skill: " .. effect.name .. ".",
						assumption = policy.Scenario("You keep the enemy in " .. effect.name .. "."), about = { on = effect.name .. " burns it" } })
				elseif effect.id:match("^RighteousFire") then
					if advanced.Reaches(ctx, advanced.Radius(ctx, skill)) then
						return ctx.propose({ var = "conditionEnemyBurning", label = effect.name .. " burns the enemy", reason = "Enabled skill: " .. effect.name .. ".",
							assumption = policy.Scenario("You fight close enough for " .. effect.name .. "."), about = { on = "the enemy is inside your " .. effect.name } })
					end
					other = other or { "your enemy is outside your " .. effect.name }
				else
					other = other or { "your main skill doesn't burn it", "Only while you also use " .. effect.name .. ".", nil, { only = effect.name } }
				end
			end
		end
	end
	if other then ctx.decline("conditionEnemyBurning", unpack(other, 1, 4)) end
end

-- Stage 6: damaging ailments inflicted by the main skill's hits.
local function proposeMainSkillAilments(ctx)
	for _, ailment in ipairs({ { "Bleed", "Bleeding" }, { "Poison", "Poisoned" }, { "Ignite", "Ignited" } }) do
		-- Your main skill, or the skill it works together with that does it most
		local hitters = { { skill = ctx.mainSkill, output = ctx.output, hits = ctx.hitRate } }
		for _, hitter in ipairs(grants.Hitters(ctx)) do if hitter.link then t_insert(hitters, hitter) end end
		local mainSkill, assumption, hitRate, chance
		for _, hitter in ipairs(hitters) do
			local out = hitter.output
			local each = out[ailment[1] .. "Chance"] or out[ailment[1] .. "ChancePerHit"] or 0
			if hitter.skill.skillFlags.hit and each > 0 and (out[ailment[1] .. "DPS"] or 0) > 0 then
				local duration = out[ailment[1] .. "Duration"] or 0
				local result = policy.Refresh(ctx.settings, each / 100 * hitter.hits, duration, ctx.seconds, each >= 100 and m_min(1, hitter.hits * duration) or nil)
				if hitter.link then result.hitRate = hitter.hits end
				if not assumption or result.automatic and not assumption.automatic
					or result.automatic == assumption.automatic and result.expected > assumption.expected then
					mainSkill, assumption, hitRate, chance = hitter.skill, result, hitter.hits, each
				end
			end
		end
		if mainSkill then
			local frequent, own, name = assumption.automatic, mainSkill == ctx.mainSkill, mainSkill.activeEffect.grantedEffect.name
			ctx.propose({ var = "conditionEnemy" .. ailment[2], reason = (own and "Main skill: " or "Skill: ") .. name
				.. ". Has a " .. string.format("%.1f", chance) .. "% chance to inflict " .. ailment[1]
				.. ".", review = not frequent,
				label = frequent and ("Enemy " .. ailment[2]:lower() .. " from " .. (own and "your main skill" or name))
					or ("Do you keep the enemy " .. ailment[2]:lower() .. " during the fight?"), assumption = assumption,
				about = frequent and not own and { on = name .. (ailment[1] == "Bleed" and " makes the enemy Bleed" or " " .. ailment[1] .. "s the enemy") } or nil })
			if ctx.selfHit and ailment[1] ~= "Bleed" then
				proposeRecent(ctx, "condition" .. ailment[2] .. "EnemyRecently", chance / 100 * hitRate,
					(own and "Main skill: " or "Skill: ") .. name .. ". Can inflict " .. ailment[1]:lower() .. ".",
					"Recently " .. ailment[2]:lower() .. " an enemy with " .. (own and "your main skill" or name))
			end
		end
	end
	proposeBurningTarget(ctx)
end

-- Stage 7: rule registries in precedence order, then the calculated-default
-- overrides. The Arcanist Brand counts sit between the minion and window rules
-- so that an earlier registry can claim those settings first.
local function runRuleRegistries(ctx)
	for _, rules in ipairs({ advanced, events, mechanics, timeline, ground, buildup, minions }) do pause() rules.Detect(ctx) end
	if ctx.arcanistWave then
		local source = "Your Arcanist Brand for Wave of Conviction counts as one Brand."
		local requires = { "waveOfConvictionExposureType" }
		ctx.propose({ var = "ActiveBrands", reason = source, review = false, label = "One active Arcanist Brand", value = 1, requires = requires,
			assumption = ctx.arcanistWave })
		ctx.propose({ var = "BrandsAttachedToEnemy", reason = source, review = false, label = "One Brand attached to the target", value = 1,
			requires = requires, assumption = ctx.arcanistWave })
	end
	for _, rules in ipairs({ windows, batch, history, stacks, resources, choices, position, shrines, profiles, quests, stuns, uncertain, grants }) do
		pause()
		rules.Detect(ctx)
	end
	local input = ctx.originalBuild.configTab.input
	for var, rule in pairs(support.defaults) do
		if input[var] ~= nil and input[var] ~= rule.defaultValue then
			ctx.propose({ var = var, reason = "PoB has a live calculated default for " .. rule.stat
				.. ". Clear the override so it follows your build.", review = true,
				label = "Use PoB's calculated value for " .. StripEscapes(optionsByName[var].label):gsub(":$", "") .. "?", value = DEFAULT })
		end
	end
end

-- Stage 8: an unsupported trigger or cast policy must not approve estimates
-- calculated under it. Incoming event rates do not use the main skill's
-- cooldown, and packs keep dying whichever choice you make. Keep hit and charge
-- estimates coupled to the choice, even if part of the generation comes from blocks.
local independentOfCooldown = {
	conditionBlockedRecently = true, conditionBlockedAttackRecently = true, conditionBlockedSpellRecently = true,
	conditionBlockedHitFromUniqueEnemyInPast10Sec = true, conditionSuppressedRecently = true, conditionKilledRecently = true,
}
local function holdForPolicy(ctx, policyVar, description, note, unresolved)
	for var, entry in pairs(ctx.found) do
		if not structural[var] and not (choices.bypassSkills[policyVar] and independentOfCooldown[var]) then
			entry.review, entry.selected = true, false
			if unresolved then entry.unresolved, entry.status = true, "Main trigger source missing" end
			entry.assumption = copyTable(entry.assumption or { description = description }, true)
			entry.assumption.automatic = false
			entry.assumption.applyTogether = copyTable(entry.assumption.applyTogether or { }, true)
			entry.policyWarning = description
			t_insert(entry.assumption.applyTogether, policyVar)
			entry.reason = entry.reason .. note
		end
	end
end
-- Player states PoB derives from a proposed checkbox alone, such as Adrenaline
-- on kill following Killed Recently: reported as derived, never written.
local function collectFollowingStates(ctx)
	local found = ctx.found
	local function parentOf(mod)
		local parent
		for _, tag in ipairs(mod) do
			local proposal = tag.type == "Condition" and tag.var and not tag.neg and found["condition" .. tag.var]
			if not (proposal and proposal.value == true) then return end
			parent = proposal
		end
		return parent
	end
	for var, condition in pairs(derivedConditions) do
		if not found[var] and not ctx.derived[var] and support.IsInScope(var) then
			local db = ctx.env.player.modDB
			while db and not ctx.derived[var] do
				for _, mod in ipairs(db.mods and db.mods["Condition:" .. condition] or { }) do
					local parent = parentOf(mod)
					if parent then
						ctx.derived[var] = "PoB derives " .. condition .. " from the proposed \"" .. parent.label .. "\" without enabling this checkbox."
						break
					end
				end
				db = db.parent
			end
		end
	end
end
-- An unset Ruthless mode averages hits in CalcOffence. Unset default-off
-- checkboxes are off, including Unleash and Cold Snap's cooldown bypass.
local function rotationValue(input, var)
	local value = input[var]
	if value == nil then
		if var == "ruthlessSupportMode" then return "AVERAGE" end
		local option = optionsByName[var]
		if option.type == "check" and not option.defaultState then return false end
	end
	return value
end
local function resolveTriggerPolicies(ctx)
	local found, env, input = ctx.found, ctx.env, ctx.originalBuild.configTab.input
	-- Resolve the actual main Doom Blast actor's source first.
	local doom = found.doomBlastSource
	if ctx.mainSkill.activeEffect.grantedEffect.name == "Doom Blast" and not isValidChoice(doom and doom.choices, env.configInput.doomBlastSource) then
		holdForPolicy(ctx, "doomBlastSource", "Choose your Doom Blast trigger source first.",
			"\nYour build has no source for the current Doom Blast trigger mode.", not doom)
	end
	-- Native bypass defaults can be true without a generator. Do not approve
	-- estimates from the neutral cooldown while leaving that old policy active.
	-- Unsupported saved repeat/seal modes likewise require an explicit profile.
	for policyVar in pairs(choices.rotationVars) do
		local proposal = found[policyVar]
		if proposal then
			local value = rotationValue(env.configInput, policyVar)
			local matches = ctx.planned and ctx.planned[policyVar] ~= nil or rotationValue(input, policyVar) == value
			if not isValidChoice(proposal.choices, value) or not matches then
				local skill = choices.bypassSkills[policyVar]
				local warning = skill and ("Choose whether to bypass the cooldown of " .. skill .. ".")
					or ("Choose a supported value for " .. StripEscapes(optionsByName[policyVar].label):gsub("[?:]$", "") .. ".")
				holdForPolicy(ctx, policyVar, warning,
					"\nThe saved cast mode is unsupported or changed: " .. policyVar .. ".")
			end
		end
	end
end

-- Stage 9: suggestions (proposals plus guided numeric fallbacks) and the full
-- report, which adds derived states and eligible settings without a source.
local function buildReport(ctx)
	local build, snapshot, settings, found, derived = ctx.originalBuild, ctx.snapshot, ctx.settings, ctx.found, ctx.derived
	local suggestions, report = { }, { }
	local numericFallbacks
	for _, option in ipairs(options) do
		local suggestion = found[option.var]
		local assessment = option.var and support.GetAssessment(option, settings)
		local function eligible() return visibility.isRelevantForBuild(option, snapshot) or visibility.isRelevantForBuild(option, build) end
		if suggestion then
			suggestion.assessment = assessment
			suggestion.settings = settings
			t_insert(suggestions, suggestion)
			t_insert(report, suggestion)
		elseif option.var and derived[option.var] and eligible() then
			-- Report only: PoB applies this state itself, so there is nothing to write.
			local current = build.configTab.input[option.var]
			t_insert(report, {
				var = option.var, label = StripEscapes(option.label), section = sectionsByName[option.var],
				unresolved = true, derived = true, sources = ctx.derivedFrom[option.var], selected = false, current = current, value = nil,
				status = "Calculated by PoB", assessment = assessment, settings = settings,
				reason = derived[option.var] .. (current == true
					and "\nThe checkbox is currently enabled but not needed; turn it off." or "\nNo checkbox is needed."),
			})
		elseif option.var and assessment.inScope and not option.legacy and eligible() then
			local isCheck = option.type == "check"
			local current = build.configTab.input[option.var]
			local default = support.defaults[option.var]
			if assessment.needsObservedValue and not numericFallbacks then
				numericFallbacks = { }
				for _, entry in ipairs(guided.Entries(snapshot.configTab, support.GetInventory())) do numericFallbacks[entry.var] = entry end
			end
			local numeric = numericFallbacks and numericFallbacks[option.var]
			if assessment.needsObservedValue and numeric and numeric.available then
				numeric.numeric, numeric.valueBuild, numeric.assessment = true, snapshot, assessment
				numeric.current, numeric.useDefault = current, false
				numeric.status = "Positive amount needs your input"
				numeric.reason = numeric.reason .. (uncertain.sampleDerived[option.var]
					and "\nEnter the amount you saw." or "\nEnter the amount you maintain.")
				t_insert(suggestions, numeric); t_insert(report, numeric)
			else
				local status = assessment.needsObservedValue and "Positive amount needs your input"
					or assessment.detectionMode == "imported-quest-record" and "Needs a character import record"
					or stuns.capabilities[option.var] and "Stun not established"
					or profiles.capabilities[option.var] and (profiles.GetStatus(option.var, settings))
					or assessment.supported and (assessment.kind == "calculated-default"
						and (current == nil or default and current == default.defaultValue) and "Calculated by PoB" or "No source detected")
					or assessment.feasibility == "possible-with-additional-rule" and "Rule not implemented"
					or "Requires your input"
				local entry = {
					var = option.var, label = StripEscapes(option.label), section = sectionsByName[option.var],
					unresolved = true, selected = false, current = current,
					status = status, assessment = assessment,
					reason = isCheck and ("No source found for this setting." .. (current == true and " It is enabled in the current set." or ""))
						or "Needs a value or choice; your current value is kept.",
				}
				if not assessment.supported or status == "Calculated by PoB" then entry.reason = assessment.method end
				t_insert(report, entry)
			end
		end
	end
	return suggestions, report
end

local function runStages(ctx)
	for _, stage in ipairs({ collectDerivedStates, proposeIncomingEvents, calculateCombat, proposeMainSkillEffects, proposeAuxiliarySkills,
		proposeMainSkillAilments, runRuleRegistries, collectFollowingStates, resolveTriggerPolicies }) do
		pause()
		stage(ctx)
	end
	pause()
	return ctx
end

local function detect(build, mapping, seconds, planned, settings)
	local ctx = newScanContext(build, mapping, seconds, planned, settings)
	if ctx.mainSkill.activeEffect.grantedEffect.id:match("^Discharge") then
		-- Discharge only does damage per charge it removes, and how fast it kills
		-- decides how many charges it has. Scan with full charges, then again
		-- with the charges that scan found. https://poedb.tw/us/Discharge
		local charges = { }
		for _, kind in ipairs(policy.chargeTypes) do charges["use" .. kind .. "Charges"] = true end
		ctx = runStages(newScanContext(build, mapping, seconds, planned, settings, charges))
		for _, kind in ipairs(policy.chargeTypes) do
			local amount = ctx.found["override" .. kind .. "Charges"]
			charges["use" .. kind .. "Charges"] = amount and amount.selected or nil
			charges["override" .. kind .. "Charges"] = amount and amount.selected and amount.value or nil
		end
		ctx = newScanContext(build, mapping, seconds, planned, settings, charges)
	end
	runStages(ctx)
	local suggestions, report = buildReport(ctx)
	scans[suggestions] = { build = build, mapping = mapping, seconds = ctx.seconds, pace = ctx.pace, report = report, signature = "",
		damageSkill = ctx.originalBuild ~= build and ctx.mainSkill.activeEffect.grantedEffect.name or nil,
		damageGroup = ctx.originalBuild ~= build and ctx.originalBuild.mainSocketGroup or nil, noDamage = noDamage(ctx.env),
		flasks = ctx.pace.tier and flaskSupply(ctx) or { }, tooWeak = ctx.tooWeak or { }, context = ctx, settings = settings, outputRevision = build.outputRevision, source = sourceStamp(build) }
	return suggestions, report
end
-- Returns suggestions (proposals the user can select) and the full report.
-- `planned` stages structural values; `settings` overrides the saved
-- sensitivity preferences. Every scan and probe path runs inside detect, so
-- this single wrapper isolates the whole calculation from the real tab and
-- the global cache.
function M.Detect(build, mapping, seconds, planned, settings)
	settings = settings and preferences.Normalize(settings) or preferences.Get(main)
	return withIsolatedCalc(detect, build, mapping, seconds, planned, settings)
end
-- The same scan spread over frames, for the automatic marker check. Each
-- ResumeDetect runs it until about `budget` milliseconds have passed and the
-- next stage boundary is reached; once it has finished it returns true plus
-- pcall-style results (ok, suggestions or error, report). A scan dropped before
-- then has written nothing and holds no swapped state.
function M.StartDetect(build, mapping, seconds, planned, settings)
	settings = settings and preferences.Normalize(settings) or preferences.Get(main)
	local source = sourceStamp(build)
	return { thread = coroutine.create(function()
		local entries, report = withIsolatedCalc(detect, build, mapping, seconds, planned, settings)
		if not M.SameSetupSource(source, scans[entries].source) then error("Build changed during scan.", 0) end
		return entries, report
	end) }
end
function M.ResumeDetect(scan, budget)
	scan.budget, scan.sliceStart = budget, GetTime()
	stepping = scan
	local results = { coroutine.resume(scan.thread) }
	stepping = nil
	if coroutine.status(scan.thread) ~= "dead" then
		if isolationDepth == 0 then return false end
		-- Only pause() may suspend a scan, and it puts the real cache back first. Anything
		-- else that yields would leave the scan's cache in place for the build's own
		-- calculations, so the real one is restored here and the scan is given up.
		local isolation = scan.isolation
		if isolation and isolation.cache then isolation.cache.CALCULATOR = isolation.saved end
		isolationDepth = 0
		return true, false, "the scan was suspended outside a scan step"
	end
	return true, unpack(results)
end

-- ============================================================================
-- Selection state: Preview, Toggle, Choose, Apply and the one-click setup
-- ============================================================================
-- Entry flags. Detect sets the first group; Preview, Choose and
-- the guided editor (ConfigAutoRulesBuild.Guided) maintain the rest. Readers
-- are the selection functions below, the setting checks and the popups.
--   selected        Apply writes this entry. Toggle keeps the closure over
--                   requires, applyTogether and the alternating (exclusive) windows.
--   review          A gameplay question: starts unselected, shown on the Review page.
--   unresolved      Report-only row (no source, derived state, missing trigger
--                   source); never applied, even if a caller selects it.
--   derived         PoB applies the state itself; a manual checkbox is redundant.
--   numeric         Guided numeric entry; needs a confirmed value before it counts.
--   choices         Possible values {val, label}; the user must pick one.
--   choiceConfirmed A choice or number has been confirmed (Choose,
--                   the one-click setup) and survives a Preview when still valid.
--   useDefault      Apply clears the input (DEFAULT proposal) so PoB's native
--                   default applies; the placeholder is cleared with it.
--   restorePlaceholder / clearPlaceholder
--                   Guided editor: placeholder value to restore on apply, or
--                   clear the placeholder together with the value.
--   requires        Parent settings that must be enabled (selected or already on).
--   assumption.applyTogether
--                   Peers that must be selected and applied with this entry.
--   reviewTogether  Preview-added curse corrections: selecting the parent must
--                   not auto-select them; they stay explicit review rows.
--   proof           Reason text before Preview appends its "changed" note, so a
--                   later preview can tell an unchanged entry from a new one.
--   status          Tag shown for unresolved rows ("No source detected", ...).
--   current         The real configuration value when the scan ran.
--   valueBuild      Snapshot the guided editor validates a numeric entry against.
function M.SelectionError(configTab, suggestions)
	local selected, budgets = { }, { }
	for _, entry in ipairs(suggestions) do
		if entry.selected and not entry.unresolved then selected[entry.var] = entry end
		local budget = entry.assumption and entry.assumption.selectionBudget
		if budget then budgets[budget.group] = budget end
	end
	for _, entry in pairs(selected) do
		if entry.validate then local problem = entry.validate(entry); if problem then return problem end end
		if entry.choices and (not entry.choiceConfirmed or not isValidChoice(entry.choices, entry.value)) then
			return "Choose a valid value for " .. entry.label
		end
		local opposite = windows.exclusive[entry.var]
		if entry.value == true and selected[opposite] and selected[opposite].value == true then
			return "Choose only one phase of this buff."
		end
		for _, parent in ipairs(entry.requires or { }) do
			local value = configTab.input[parent]
			if selected[parent] then value = selected[parent].value end
			if value == nil and configTab.GetDefaultState then value = configTab:GetDefaultState(parent) end
			local other = selected[windows.exclusive[parent]]
			if not enabledDependency(value) or other and other.value == true then
				return "Enable the required setting first: " .. StripEscapes(optionsByName[parent].label)
			end
		end
		for _, peer in ipairs(entry.assumption and entry.assumption.applyTogether or { }) do
			if not selected[peer] then return "Confirm the linked change before applying: " .. StripEscapes(optionsByName[peer].label) end
		end
	end
	for _, budget in pairs(budgets) do
		local count, changed = 0, false
		for _, var in ipairs(budget.vars) do
			local entry = selected[var]
			local value = configTab.input[var]
			if entry then value = entry.value; changed = changed or value == true end
			if value == true then count = count + 1 end
		end
		if changed and count > budget.maximum then
			return string.format("%g selected %s exceed %s (%g). Confirm the actual outcomes.", count, budget.label or "Sentinel auras",
				budget.limitLabel or "native Sentinel capacity", budget.maximum)
		end
	end
end

-- Recompute all structural decisions on an isolated snapshot. Preserve only
-- unchanged approvals; newly available or changed derived values need review.
function M.Preview(suggestions)
	local state = scans[suggestions]
	if not state or state.previewing then return end
	local plan, parts, previous = { }, { }, { }
	for _, entry in ipairs(suggestions) do
		previous[entry.var] = entry
		if entry.selected and structural[entry.var] and (not entry.choices or entry.choiceConfirmed) then
			if entry.choices and not isValidChoice(entry.choices, entry.value) then return state.report end
			plan[entry.var] = entry.useDefault and DEFAULT or entry.value
			t_insert(parts, entry.var .. "=" .. (entry.useDefault and "native-default" or tostring(entry.value)))
		end
	end
	table.sort(parts)
	local signature = t_concat(parts, ";")
	if signature == state.signature then
		state.previewError = nil
		return state.report
	end
	state.previewing = true
	local ok, fresh, report = pcall(M.Detect, state.build, state.mapping, state.seconds, plan, state.settings)
	if not ok then
		-- Leave the popup usable: keep the last report and surface the failure.
		state.previewing = false
		state.previewError = tostring(fresh)
		if launch and launch.ShowErrMsg then launch:ShowErrMsg("Auto-configure preview failed:\n%s", state.previewError) end
		return state.report
	end
	state.previewError = nil
	local byVar = { }
	for _, entry in ipairs(fresh) do
		byVar[entry.var] = entry
		local old = previous[entry.var]
		if entry.numeric and old and old.choiceConfirmed and not old.useDefault then
			local candidate = { value = old.value, choiceConfirmed = true }
			if not entry.validate(candidate) then
				entry.value, entry.choiceConfirmed, entry.label = old.value, true, old.label
			end
		end
		if entry.choices and old and old.choiceConfirmed then
			for _, choice in ipairs(entry.choices) do
				if choice.val == old.value then entry.value, entry.choiceConfirmed, entry.label = old.value, true, old.label break end
			end
		end
		entry.proof = entry.reason
		local unchanged = old and old.value == entry.value and old.useDefault == entry.useDefault and (not entry.choices or entry.choiceConfirmed)
			and (structural[entry.var] or (not entry.review or old.review) and (old.proof or old.reason) == entry.proof)
		entry.selected = unchanged and old.selected or false
		if not unchanged then
			entry.review = true
			entry.reason = entry.reason .. "\nChanged by your choices above; review it."
		end
	end
	-- Self-only curse decisions remove the enemy-curse evidence; stale claims
	-- become explicit corrections coupled to those decisions.
	local parents = { }
	for var, value in pairs(plan) do if value == true and var:match("^balanceOfTerrorSelfCast") then t_insert(parents, var) end end
	table.sort(parents)
	if #parents > 0 then
		local enemyCursed
		for _, row in ipairs(report) do
			if row.var == "conditionEnemyCursed" then enemyCursed = row.derived break end
		end
		for _, var in ipairs({ "conditionEnemyCursed", "conditionCursedEnemyRecently", "conditionEnemyDebilitated", "multiplierCurseExpiredOnEnemy",
			"multiplierCurseDurationExpiredOnEnemy" }) do
			local current = state.build.configTab.input[var]
			local placeholder = state.build.configTab.placeholder[var]
			local needsClear = current == true or type(current) == "number" and current > 0 or type(placeholder) == "number" and placeholder > 0
			local known = var == "conditionEnemyCursed" or var == "conditionCursedEnemyRecently" or previous[var]
			if not byVar[var] and not (var == "conditionEnemyCursed" and enemyCursed) and needsClear and known then
				local value = optionsByName[var].type ~= "check" and 0 or false
				local entry = { var = var, value = value, current = current, review = true, selected = false, useDefault = false,
					label = "Clear stale " .. StripEscapes(optionsByName[var].label), section = sectionsByName[var], requires = copyTable(parents),
					assessment = support.GetAssessment(var), reason = "With self-cast only, nothing curses the enemy anymore; "
						.. "clear this together with that choice." }
				local old = previous[var]
				if old and old.value == value then entry.selected = old.selected end
				byVar[var] = entry; t_insert(fresh, entry)
				for i = #report, 1, -1 do if report[i].var == var then t_remove(report, i) end end
				t_insert(report, entry)
				for _, parent in ipairs(parents) do
					local proposal = byVar[parent]
					if proposal then
						proposal.assumption = proposal.assumption
							or { automatic = false, description = "Apply together with the curse corrections." }
						proposal.assumption.applyTogether = proposal.assumption.applyTogether or { }
						t_insert(proposal.assumption.applyTogether, var)
						proposal.reviewTogether = true
					end
				end
			end
		end
	end
	-- Keep the caller's entry tables: the popup holds references to them.
	for _, entry in ipairs(fresh) do
		local old = previous[entry.var]
		if old then
			for key in pairs(old) do old[key] = nil end
			for key, value in pairs(entry) do old[key] = value end
			byVar[entry.var] = old
		end
	end
	for _, old in ipairs(suggestions) do if not byVar[old.var] then old.selected = false end end
	for i = #suggestions, 1, -1 do suggestions[i] = nil end
	for _, entry in ipairs(fresh) do t_insert(suggestions, byVar[entry.var]) end
	for i, entry in ipairs(report) do if byVar[entry.var] then report[i] = byVar[entry.var] end end
	state.report, state.signature, state.previewing = report, signature, false
	return M.Preview(suggestions) or report
end

-- Write the selected, applicable entries to configTab. `applied` collects the
-- entries written. Returns whether anything changed.
local function applySelected(configTab, suggestions, applied)
	local changed = false
	local selected, resolved, resolving = { }, { }, { }
	for _, suggestion in ipairs(suggestions) do
		if suggestion.selected and not suggestion.unresolved and support.IsInScope(suggestion.var) then selected[suggestion.var] = suggestion end
	end
	-- Alternating Aspect phases cannot be applied together, including callers
	-- that bypass the popup's mutually exclusive selection handling.
	for var, suggestion in pairs(selected) do
		local opposite = windows.exclusive[var]
		if suggestion.value == true and opposite and selected[opposite] and selected[opposite].value == true then
			resolved[var], resolved[opposite] = false, false
		end
	end
	local function canApply(suggestion)
		if resolved[suggestion.var] ~= nil then return resolved[suggestion.var] end
		if resolving[suggestion.var] then return false end
		if suggestion.choices and (not suggestion.choiceConfirmed or not isValidChoice(suggestion.choices, suggestion.value)) then
			resolved[suggestion.var] = false
			return false
		end
		resolving[suggestion.var] = true
		for _, parent in ipairs(suggestion.requires or { }) do
			local proposal = selected[parent]
			local value = configTab.input[parent]
			local opposite = windows.exclusive[parent]
			if opposite and selected[opposite] and selected[opposite].value == true and canApply(selected[opposite]) then value = false end
			if proposal and canApply(proposal) then value = proposal.value end
			if value == nil and configTab.GetDefaultState then value = configTab:GetDefaultState(parent) end
			if not enabledDependency(value) then resolving[suggestion.var], resolved[suggestion.var] = nil, false return false end
		end
		for _, peer in ipairs(suggestion.assumption and suggestion.assumption.applyTogether or { }) do
			if not selected[peer] then resolving[suggestion.var], resolved[suggestion.var] = nil, false return false end
		end
		resolving[suggestion.var], resolved[suggestion.var] = nil, true
		return true
	end
	for _, suggestion in ipairs(suggestions) do
		if selected[suggestion.var] and canApply(suggestion) then
			if applied then applied[suggestion.var] = suggestion end
			local opposite = suggestion.value == true and windows.exclusive[suggestion.var]
			if opposite then
				if configTab.input[opposite] ~= false then configTab.input[opposite], changed = false, true end
				if configTab.placeholder[opposite] ~= nil then configTab.placeholder[opposite], changed = nil, true end
			end
			if configTab.input[suggestion.var] ~= suggestion.value then
				configTab.input[suggestion.var] = suggestion.value
				changed = true
			end
			-- For count inputs, zero otherwise falls back to a user placeholder.
			-- Restoring a native default must also remove that old override.
			if suggestion.restorePlaceholder ~= nil and configTab.placeholder[suggestion.var] ~= suggestion.restorePlaceholder then
				configTab.placeholder[suggestion.var] = suggestion.restorePlaceholder
				changed = true
			elseif suggestion.restorePlaceholder == nil and (suggestion.value == 0 or suggestion.useDefault or suggestion.clearPlaceholder)
				and configTab.placeholder[suggestion.var] ~= nil then
				configTab.placeholder[suggestion.var] = nil
				changed = true
			end
		end
	end
	return changed
end

-- Apply the selection to the active config set as one undo step. Refuses a
-- stale scan or an invalid selection. Returns whether anything changed.
function M.Apply(configTab, suggestions)
	local state = scans[suggestions]
	if not scanIsCurrent(state, true) then return false end
	M.Preview(suggestions)
	if state and state.previewError or M.SelectionError(configTab, suggestions) then return false end
	local applied = state and { }
	local changed = applySelected(configTab, suggestions, applied)
	if changed then
		configTab:UpdateControls()
		configTab:BuildModList()
		configTab:AddUndoState()
		configTab.build.buildFlag = true
	end
	if state then
		M.RecordSettingChecks(configTab, configTab.configSets[configTab.activeConfigSetId], state.report, applied, state.settings)
	end
	return changed
end

function M.Toggle(suggestions, value)
	if value.unresolved then return end
	if value.numeric and not value.choiceConfirmed then return end
	local byVar = { }
	for _, suggestion in ipairs(suggestions) do byVar[suggestion.var] = suggestion end
	local function select(entry, seen)
		if seen[entry.var] then return end
		if entry.choices and not entry.choiceConfirmed then return end
		seen[entry.var], entry.selected = true, true
		local opposite = windows.exclusive[entry.var]
		if opposite and entry.value == true and byVar[opposite] then byVar[opposite].selected = false end
		for _, parent in ipairs(entry.requires or { }) do
			if byVar[parent] then select(byVar[parent], seen) end
		end
		for _, peer in ipairs(not entry.reviewTogether and entry.assumption and entry.assumption.applyTogether or { }) do
			if byVar[peer] then select(byVar[peer], seen) end
		end
	end
	if not value.selected then
		select(value, { })
	else
		value.selected = false
	end
	-- Deselecting cascades to dependants until the selection is closed.
	local changed = true
	while changed do
		changed = false
		for _, entry in ipairs(suggestions) do
			for _, parent in ipairs(entry.requires or { }) do
				if entry.selected and byVar[parent] and (not byVar[parent].selected or not enabledDependency(byVar[parent].value)) then
					entry.selected, changed = false, true
				end
			end
			for _, peer in ipairs(not entry.reviewTogether and entry.assumption and entry.assumption.applyTogether or { }) do
				if entry.selected and byVar[peer] and not byVar[peer].selected then entry.selected, changed = false, true end
			end
		end
	end
	M.Preview(suggestions)
end

function M.Choose(suggestions, entry, value)
	if not entry.choices then return false end
	for _, choice in ipairs(entry.choices) do
		if choice.val == value then
			entry.value, entry.choiceConfirmed = value, true
			entry.label = StripEscapes(optionsByName[entry.var].label):gsub(":$", "") .. ": " .. StripEscapes(choice.label)
			if not entry.selected then M.Toggle(suggestions, entry) else M.Preview(suggestions) end
			return true
		end
	end
	return false
end

-- One-click setup: a generated fight starts from PoB's native defaults and
-- adds the settings the scan can justify without asking.
local savedQuest = { bandit = true, pantheonMajorGod = true, pantheonMinorGod = true }
-- How PoB calculates, not something that happens in the fight
local keptChoices = { resistancePenalty = true, DisableEHPGainOnBlock = true }
-- Calculated with the scan itself, but still worth a card
local shownStructural = { bloodSandStance = true, projectileDistance = true, meleeDistance = true }
local partialEnemyLife = { "conditionEnemyLowLife", "conditionEnemyFullLife" }
local setupOptions
local function startingSetup(base, settings)
	if not setupOptions then
		setupOptions = { }
		for _, entry in ipairs(support.GetInventory()) do
			if entry.supported then setupOptions[entry.var] = optionsByName[entry.var] end
		end
	end
	local draft = { id = base.id, input = copyTable(base.input), placeholder = copyTable(base.placeholder),
		customModsList = copyTable(base.customModsList or { }) }
	for var, option in pairs(setupOptions) do
		if not savedQuest[var] and not keptChoices[var] and not profiles.KeepsSetting(var, settings) then
			-- Start from the values a new native config set has, so the set
			-- computes the same after save and reload: an unset list stays unset
			-- (Augyre's first entry would grant Elemental Overload), and default
			-- placeholders (Shock stacks, Withered...) stay in place.
			draft.placeholder[var] = option.defaultPlaceholderState
			if option.type == "list" then
				draft.input[var] = option.defaultIndex and option.list[option.defaultIndex].val or option.defaultState
			elseif option.type == "check" then
				-- Checkboxes start at the native default, like a new config set;
				-- turning off a native default-on effect needs evidence too.
				draft.input[var] = option.defaultState
			else
				-- Zero-only adapters (Cruelty, Virulence, overkill...) start at
				-- PoB's native default too. A seeded 0 would replace Cruelty's
				-- native 40% for every Cruelty build while reading as "Left out".
				-- Their reviewed zero stays an explicit, confirmable proposal.
				draft.input[var] = option.defaultState
			end
		end
	end
	-- You kill the enemy from full Life, so neither holds for the whole fight
	for _, var in ipairs(partialEnemyLife) do draft.input[var] = nil end
	return draft
end
local function approveSetup(entries, base, editedSet, plan, baseline)
	local edits = editedSet and editedSet.autoOverrides or { }
	for _, entry in ipairs(entries) do
		local var = entry.var
		if not entry.unresolved and not entry.numeric then
			if entry.choices then
				local preferred = base.input[var]
				if profiles.capabilities[var] or var == "doomBlastSource" then
					preferred = entry.choices[1].val
					if var == "doomBlastSource" then preferred = base.input[var] or preferred end
				elseif var == "bloodSandStance" then
					preferred = preferred or optionsByName[var].list[1].val
				elseif choices.bypassSkills[var] and optionsByName[var].defaultState then
					-- Bypassing is only offered when your charges can pay for it
					preferred = entry.choices[#entry.choices].val
				elseif not choices.rotationVars[var] then
					-- Random outcomes stay optional. Your own cast rotation is kept.
					preferred = nil
				end
				for _, choice in ipairs(entry.choices) do
					if choice.val == preferred then entry.value, entry.choiceConfirmed, entry.selected = choice.val, true, true end
				end
				if var == "doomBlastSource" and not entry.choiceConfirmed then
					entry.value, entry.choiceConfirmed, entry.selected = entry.choices[1].val, true, true
				end
			elseif (not entry.review or profiles.capabilities[var] or entry.useDefault) and not keptChoices[var] then
				entry.selected = true
			end
		end
		if entry.assumption and entry.settings and entry.settings.askAllAssumptions then
			entry.selected = false
		elseif edits[var] ~= nil and (structural[var] or entry.value == true and not editedSet.input[var]) then
			entry.selected = false
		elseif plan and structural[var] then
			local projected = plan[var]
			if projected == nil then projected = baseline[var] end
			if (entry.useDefault and DEFAULT or entry.value) ~= projected then entry.selected = false end
		end
		-- An edit disabling Shock or charges also rules out generating a new
		-- magnitude or count. Explicit edits to either field are kept separately.
		for _, parent in ipairs(entry.requires or { }) do
			if edits[parent] ~= nil and not enabledDependency(editedSet.input[parent]) then entry.selected = false end
		end
	end
end
function M.SetupValueLabel(var, input, placeholder)
	local option = optionsByName[var]
	local value = input[var]
	if value == nil and option.type == "check" then value = false end
	if value == nil then value = placeholder[var] end
	return plainText.ValueLabel(var, option, value)
end

local function markerEvidence(entry)
	if (entry.unresolved and not entry.derived) or entry.numeric then return end
	if entry.derived then
		return entry.sources and ("This comes from " .. entry.sources .. ".")
			or entry.var:find("Enemy", 1, true) and "PoB already puts this on the enemy because of your build."
			or "PoB already counts this because of your build."
	end
	if entry.about and entry.about.evidence then return entry.about.evidence end
	local first = entry.reason:match("^[^\n]*")
	local damageSource, amount = entry.reason:match("Main damage source: (.-)%. PoB estimates ([%d%.]+%% %a+)")
	if damageSource then return "From " .. damageSource .. " hits: about " .. amount .. " on this enemy." end
	if entry.assumption and entry.assumption.chargeCount then
		local bonus = entry.reason:match("\n([^\n]+)")
		if bonus and bonus:lower():match("chance to gain ") then return first .. "\n" .. bonus end
	end
	return first
end


local function withoutQuestions(text)
	return (text:gsub("\n[^\n]*%?%f[\n%z]", ""):gsub("\nConfirm [^\n]*", ""))
end

-- The scan estimates Rage from your damage before the buffs of the setup. Count it again
-- with the length of the fight in the finished setup.
local function recountRage(build, pace, report, applied, input)
	for _, entry in ipairs(report) do
		local calculation = entry.assumption and entry.assumption.calculation
		if entry.var == "multiplierRage" and applied.multiplierRage and calculation and calculation.rise then
			local average, amount
			-- Less Rage makes the fight longer, which gives more Rage again. The second time it is close enough
			for _ = 1, 2 do
				local env = withIsolatedCalc(function()
					local env = build.calcsTab.calcs.initEnv(build, "CALCULATOR")
					build.calcsTab.calcs.perform(env)
					return env
				end)
				local attack = policy.BossTime(pace, env)
				if not attack then break end
				average, calculation.curve = policy.RageFight(calculation.rise, attack / (pace.phases + 1), pace)
				amount = math.floor(average + 1e-8)
				if amount == input.multiplierRage then break end
				input.multiplierRage = amount
				build.configTab:BuildModList()
			end
			if not average then return end
			calculation.average, calculation.retained = average, amount
			entry.reason = entry.reason:gsub("about %d+ on average during this fight", string.format("about %.0f on average during this fight", average))
			if amount < 1 then
				entry.value, entry.review, entry.selected = 1, true, false
				entry.about = { off = "you keep less than one on average" }
				applied.multiplierRage, input.multiplierRage = nil, nil
				return
			end
			entry.value, applied.multiplierRage.value = amount, amount
			entry.about.on = string.format("you keep about %d", amount)
			return
		end
	end
end

-- The scan compares your Energy Shield with the hits before the buffs of the setup. Compare
-- them again in the finished setup, without the settings that follow from it.
local shieldVars = { "conditionFullEnergyShield", "conditionHaveEnergyShield", "conditionFullLife" }
local function recountShield(build, ctx, report, applied, draft, base, editedSet, settings)
	local entries, before = { }, { }
	for _, entry in ipairs(report) do
		if entry.about and isValueInArray(shieldVars, entry.var) and not (editedSet and editedSet.autoOverrides or { })[entry.var]
			and not profiles.KeepsSetting(entry.var, settings) then entries[entry.var] = entry end
	end
	local hit = next(entries) and ctx.facts.SingleHit()
	if not hit or hit.esLost <= 0 then return end
	for var in pairs(entries) do before[var], draft.input[var] = draft.input[var], nil end
	build.configTab:BuildModList()
	local again = setmetatable({ found = { } }, { __index = ctx })
	addHelpers(again)
	withIsolatedCalc(function()
		local env = build.calcsTab.calcs.initEnv(build, "CALCULATOR")
		build.calcsTab.calcs.perform(env)
		-- Your main skill does no damage, so the scan looked at another skill
		if ctx.originalBuild.mainSocketGroup ~= build.mainSocketGroup then env.damageOutput = ctx.env.player.output end
		again.env, again.combatEnv = env, env
		again.facts = model.Facts(again)
		resources.Detect(again)
		advanced.Life(again)
	end)
	for var, entry in pairs(entries) do
		local fresh = again.found[var]
		if fresh then
			fresh.assessment, fresh.settings, fresh.current = entry.assessment, entry.settings, entry.current
			wipeTable(entry)
			for key, value in pairs(fresh) do entry[key] = value end
			approveSetup({ entry }, base, editedSet)
			applied[var] = nil
			applySelected(build.configTab, { entry }, applied)
		else
			draft.input[var] = before[var]
		end
	end
	build.configTab:BuildModList()
end

-- Returns the draft config set, a summary for the setup popup, the report and
-- the applied entries. The draft is not installed; the caller decides.
function M.BuildSetup(build, base, mapping, settings, editedSet)
	settings = settings and preferences.Normalize(settings) or preferences.Get(main)
	local draft = startingSetup(base, settings)
	-- A manual mapping set often has "No" selected. Preserve a specific boss
	-- tier, otherwise use the same boss preset as a fresh Configuration tab.
	local boss = optionsByName.enemyIsBoss
	if mapping then
		draft.input.enemyIsBoss = "None"
	elseif draft.input.enemyIsBoss == "None" or not isValidChoice(boss.list, draft.input.enemyIsBoss) then
		draft.input.enemyIsBoss = boss.list[boss.defaultIndex].val
	end
	local edits, rejected = editedSet and editedSet.autoOverrides or { }, { }
	for var in pairs(edits) do
		-- Never let a combat checkbox become evidence for itself.
		if not support.IsInScope(var) or structural[var] then draft.input[var] = editedSet.input[var] end
		if not editedSet.input[var] then rejected[var] = true end
	end
	-- The boss is Unique and the one enemy near you
	local near = { }
	for _, var in ipairs(mapping and { } or { "multiplierNearbyRareOrUniqueEnemies", "multiplierNearbyEnemies" }) do
		if draft.input[var] == nil and edits[var] == nil then draft.input[var], near[var] = 1, true end
	end
	local config = setmetatable({ input = draft.input, placeholder = draft.placeholder, activeConfigSetId = draft.id,
		configSets = { [draft.id] = draft }, autoRejected = rejected }, { __index = build.configTab })
	local isolated = setmetatable({ configTab = config }, { __index = build })
	config.build = isolated
	config.varControls = silentControls(build.configTab, draft.placeholder)
	local seconds = policy.recentWindow
	local entries, report = M.Detect(isolated, mapping, seconds, nil, settings)
	approveSetup(entries, base, editedSet)
	local plan = { }
	for _, entry in ipairs(entries) do
		if structural[entry.var] and entry.selected then
			local value = entry.useDefault and DEFAULT or entry.value
			-- The first scan used the natural cooldown, whatever the default says
			if value ~= draft.input[entry.var] or entry.useDefault or value == true and choices.bypassSkills[entry.var] then plan[entry.var] = value end
		end
	end
	if next(plan) then
		entries, report = M.Detect(isolated, mapping, seconds, plan, settings)
		approveSetup(entries, base, editedSet, plan, draft.input)
	end
	local applied = { }
	applySelected(config, entries, applied)
	-- Champion's Intimidate is on by default, but does nothing when a monster dies to the hit that applies it
	for _, entry in ipairs(entries) do
		local var, calculation = entry.var, entry.assumption and entry.assumption.calculation
		if entry.review and calculation and calculation.monsters and optionsByName[var].defaultState and edits[var] == nil
			and not profiles.KeepsSetting(var, settings) then
			draft.input[var] = false
		end
	end
	config:BuildModList()
	recountShield(isolated, scans[entries].context, report, applied, draft, base, editedSet, settings)
	scans[entries].context = nil
	if not scans[entries].damageSkill and edits.multiplierRage == nil then
		recountRage(isolated, scans[entries].pace, report, applied, draft.input)
	end
	-- The question of the scan, when it fits on a card
	local function asked(entry)
		if entry.about and (entry.about.ask or entry.about.off) then return entry.about.ask end
		local label = StripEscapes(entry.label or "")
		return entry.review and label:match("%?$") and #label <= 60 and label or nil
	end
	local summary = { {
		var = "enemyIsBoss", label = "Enemy", status = "Activity",
		value = M.SetupValueLabel("enemyIsBoss", draft.input, draft.placeholder),
		reason = mapping and "Mapping uses regular enemies and allows effects from kills."
			or "Boss fights assume no kills. They start with the boss of your manual setup, or a Pinnacle boss. Change it on the overview.",
	} }
	summary.pace, summary.flasks, summary.tooWeak = scans[entries].pace, scans[entries].flasks, scans[entries].tooWeak
	summary.damageSkill, summary.damageGroup, summary.noDamage = scans[entries].damageSkill, scans[entries].damageGroup, scans[entries].noDamage
	summary.checked, summary.estimates = { }, { }
	for _, entry in ipairs(report) do
		local var = entry.var
		-- What PoB would use instead of your edit
		if edits[var] ~= nil and entry.status ~= "No source detected" then summary.estimates[var] = not entry.review and (entry.useDefault or entry.value) or false end
		local kept = profiles.KeepsSetting(var, settings) and (base.input[var] ~= nil or base.placeholder[var] ~= nil)
		local changed = base.input[var] ~= draft.input[var] and base.input[var] ~= nil
		-- Optional rotation choices and observed counts stay out of the summary.
		-- Include a skipped setting when it changed, or has a concrete source.
		local skipped = entry.review and not (entry.choices or entry.numeric or shrines.controlled[var] or entry.requires)
		if kept or applied[var] or skipped or changed or entry.derived and (derivedConditions[var] or enemyConditions[var] or derivedEnemyConditions[var]) then
			local option = optionsByName[var]
			local estimated = not savedQuest[var] and (entry.assumption or entry.review)
			local status = kept and "Kept" or not applied[var] and "Left out" or estimated and "Estimated" or "From build"
			local explanation = kept and "Kept from your manual setup."
				or plainText.Reason(entry, entry.assessment, option, settings, false)
			if option.type == "check" and not kept and entry.status == "No source detected" then
				explanation = "No source found for this setting."
				if not mapping and var == "conditionKilledRecently" then
					explanation = "Boss fights assume no kills."
				elseif not mapping and var == "buffOnslaught" then
					explanation = "PoB found nothing that gives you this without kills. Boss fights assume no kills."
				end
			end
			local evidence = not kept and markerEvidence(entry)
			if evidence and evidence ~= "" then explanation = evidence .. "\n" .. explanation end
			if applied[var] and not settings.showDetails and not entry.policyWarning then
				if var == "multiplierRage" then
					explanation = entry.reason
				elseif entry.assumption and entry.assumption.rule == "event-rate" then
					explanation = (evidence or entry.reason:match("^[^\n]*")) .. plainText.MeasuredReason(entry)
				end
			end
			if applied[var] and entry.about and entry.about.onMore and not entry.policyWarning then
				explanation = entry.reason .. "\n" .. entry.about.onMore
			end
			if not applied[var] and entry.about and entry.about.off then
				explanation = (evidence and evidence .. "\n" or "") .. (entry.about.offMore or entry.about.off:gsub("^%l", string.upper) .. ".")
			end
			-- A question makes no sense once the effect counts
			if applied[var] then explanation = withoutQuestions(explanation) end
			if applied[var] and choices.bypassSkills[var] and entry.value == false then
				explanation = "Using the natural cooldown. Enable bypass only if you can keep spending charges.\n" .. entry.reason
			end
			local rate = entry.assumption
			-- Keep only the numbers used by this decision. Hovering never
			-- reruns the scan or tries to recover inputs from formatted text.
			local events = rate and rate.rule == "event-rate"
				and { expected = rate.expected, seconds = rate.window, rare = not policy.Enough(settings, rate.uptime) or nil }
			t_insert(summary, { var = var, label = StripEscapes(option.label):gsub("[?:]$", ""),
				value = M.SetupValueLabel(var, draft.input, draft.placeholder), status = status, reason = explanation,
				assumed = rate and (rate.rule == "combat-scenario" or rate.rule == "skill-use"), question = asked(entry), about = entry.about,
				events = events, calculation = rate and (rate.calculation or rate.spending), ask = rate and settings.askAllAssumptions,
				missing = entry.status == "No source detected" })
		end
		-- Everything the overview should measure: what the scan applied, and what it
		-- left out with a source, a manual value or a bonus in your build that asks for it.
		local option = optionsByName[var]
		if (option.type == "check" or option.type == "count" or option.type == "countAllowZero"
			or option.type == "list" and (entry.review or applied[var]) and not entry.choices) and not kept and not savedQuest[var]
			and (uncertain.limited[var] or not structural[var] or shownStructural[var]) then
			local proposed, manual = (entry.review or applied[var] and option.type == "list") and entry.value, base.input[var]
			if entry.numeric or entry.review and uncertain.limited[var] then
				-- A number only you know: measure the one you had, or else the maximum
				local _, maximum = guided.Bounds(entry, build)
				local own = tonumber(manual) or 0
				proposed = own > 0 and m_min(own, maximum or own) or maximum or not entry.numeric and entry.value
			elseif entry.review and option.type ~= "check" and (tonumber(manual) or 0) > 0 then
				proposed = tonumber(manual)
			end
			local on = proposed or manual
			if on == nil or on == false or on == 0 then on = option.type == "check" or 1 end
			local missing = entry.status == "No source detected"
			if applied[var] or entry.review and proposed and proposed ~= 0 or missing then
				summary.checked[var] = { on = on, missing = missing, question = asked(entry), about = entry.about, manual = manual and manual ~= 0, requires = entry.requires,
					choice = entry.choices ~= nil, reason = not missing and ((applied[var] or draft.input[var] == true) and withoutQuestions(entry.reason) or entry.reason) or nil }
			end
		end
		-- One of these buffs at random: the overview shows the best one
		local budget = entry.assumption and entry.assumption.selectionBudget
		local family = budget and budget.group:match("^shrine:(%a+)$")
		if family and not kept then summary.checked[var] = { on = true, manual = base.input[var], reason = entry.reason, random = family } end
	end
	for var in pairs(near) do summary.checked[var] = { on = 1, reason = "The boss is the one enemy near you.", about = { on = "the boss is the one enemy near you" } } end
	for _, var in ipairs(partialEnemyLife) do
		-- Losing damage in that part of the fight is not something you miss
		summary.checked[var] = { on = true, manual = base.input[var], choice = not base.input[var], reason = "Only true for part of the fight. Turn it on to see your damage at that moment.",
			about = { off = "it is only true for part of the fight", offMore = "Turn it on to see your damage at that moment." } }
	end
	-- Never drop a setting of yours in silence. The scan skips those that do nothing
	-- for your main skill, but they can still matter to another skill in Full DPS.
	local found, children = { }, { }
	summary.was = { }
	for _, entry in ipairs(report) do found[entry.var] = entry end
	for var, yours in pairs(base.input) do
		local option, ours = optionsByName[var], draft.input[var]
		-- Off and 0 are only a choice of yours where PoB starts with something else
		local chosen = option and (yours == false and option.defaultState or yours == 0 and option.type == "countAllowZero" or yours and yours ~= 0)
		if chosen and option.type ~= "text" and var ~= "enemyIsBoss" and not savedQuest[var] and not keptChoices[var] and not profiles.KeepsSetting(var, settings) then
			if ours == nil then ours = draft.placeholder[var] end
			if ours == nil and option.type == "list" then ours = option.list[option.defaultIndex or 1].val end
			if option.type == "check" then ours = ours or false end
			if not parentEnabled(option, draft.input) then
				children[var] = yours
			elseif yours ~= ours or edits[var] ~= nil then
				local before = plainText.ValueLabel(var, option, yours)
				if yours ~= ours then summary.was[var] = before end
				local entry = found[var] or { unresolved = true }
				summary.checked[var] = not shownStructural[var] and summary.checked[var] or { on = yours or ours, manual = true, missing = entry.unresolved, requires = entry.requires,
					reason = not entry.unresolved and entry.reason or nil,
					changed = option.type ~= "check" and { before = before, now = ours ~= nil and plainText.ValueLabel(var, option, ours) or nil,
						amount = tonumber(ours) } or nil }
			end
		end
	end
	-- Your Shock effect, for example, belongs to the card of Shocked itself
	for var, yours in pairs(children) do
		local parents = optionsByName[var].ifOption
		for _, parent in ipairs(type(parents) == "table" and parents or { parents }) do
			local checked = base.input[parent] and summary.checked[parent]
			if checked then
				checked.with = checked.with or { }
				checked.with[var] = yours
			end
		end
	end
	return draft, summary, report, applied
end

-- Details opens after the native calculation. A conditional modifier such as
-- Onslaught on kill can be active even though the scan left its box off.
function M.CalculatedEffect(build, var)
	local condition = derivedConditions[var] or enemyConditions[var] or derivedEnemyConditions[var]
	local env = build.calcsTab.mainEnv
	local actor = env and (derivedConditions[var] and env.player or env.enemy)
	if condition and actor and actor.modDB:GetCondition(condition) then
		local text = "PoB already counts this because of your build, even with its box off."
		local sources = conditionSources(actor, condition, build)
		if sources then text = text .. "\nSource: " .. sources end
		for _, source in ipairs(actor.modDB:Tabulate("FLAG", nil, "Condition:" .. condition)) do
			for _, tag in ipairs(source.mod) do
				if tag.type == "Condition" and tag.var == "KilledRecently" and not tag.neg then
					return text .. "\nIt only works after a kill, and You've Killed Recently is on in this setup."
				end
			end
		end
		return text
	end
end

-- ============================================================================
-- Setting checks: per-set scan records behind the configuration markers
-- ============================================================================
local function checkSource(config, set)
	local source = M.SetupSource(config.build, set.id, preferences.ForSetup(config, set))
	for _, values in ipairs({ source.values.input, source.values.placeholder }) do
		for var in pairs(values) do
			-- The values being checked can change without invalidating the scan.
			if support.IsInScope(var) and not structural[var] then values[var] = nil end
		end
	end
	return source
end

-- Requirement predicates from ConfigOptions, in the order ConfigVisibility
-- tests them, with the wording for a requirement the current build fails.
local function quoted(name)
	local words = tostring(name):gsub("^Condition:", ""):gsub("(%u)(%u%l)", "%1 %2"):gsub("([%l%d])(%u)", "%1 %2")
	return '"' .. words .. '"'
end
local requirementRules = {
	{ key = "ifCond", text = function(name) return "a skill, item or passive that uses " .. quoted(name) end },
	{ key = "ifMinionCond", text = function(name) return "a minion bonus that uses " .. quoted(name) end },
	{ key = "ifEnemyCond", text = function(name) return "a bonus that uses " .. quoted(name) .. " on the enemy" end },
	{ key = "ifMult", text = function(name) return "a bonus that scales with " .. quoted(name) end },
	{ key = "ifEnemyMult", text = function(name) return "a bonus that scales with the enemy's " .. quoted(name) end },
	{ key = "ifEnemyStat", text = function(name) return "a bonus that scales with the enemy's " .. quoted(name) end },
	{ key = "ifTagType", text = function(name) return "a bonus with " .. quoted(name) end },
	{ key = "ifMod", text = function(name) return "a source of " .. quoted(name) end },
	{ key = "ifNode", text = function(id, build)
		local node = build and build.spec and build.spec.nodes[id]
		return "the " .. quoted(node and node.dn or id) .. " passive allocated"
	end },
	{ key = "ifOption", text = function(var)
		local parent = optionsByName[var]
		return (parent and '"' .. StripEscapes(parent.label) .. '"' or quoted(var)) .. " turned on"
	end },
	{ key = "ifCondTrue", text = function(name) return quoted(name) .. " to be active" end },
	{ key = "ifStat", text = function(name) return "a bonus that uses " .. quoted(name) end },
	{ key = "ifFlag", text = function(name)
		return name == "randomPhys" and "a main skill that gains physical damage as a random element"
			or "a main skill that uses " .. quoted(name)
	end },
	{ key = "ifSkill", text = function(name) return quoted(name) .. " enabled in Skills" end },
	{ key = "ifSkillFlag", text = function(name) return "an enabled skill that uses " .. quoted(name) end },
	{ key = "ifSkillData", text = function(name) return "an enabled skill that uses " .. quoted(name) end },
}
-- Each predicate is tested on its own; the first one the build fails names
-- the requirement.
local function missingRequirement(config, option)
	local build = config.build
	for _, rule in ipairs(requirementRules) do
		local value = option[rule.key]
		if value then
			local single = { var = option.var, [rule.key] = value, includeTransfigured = option.includeTransfigured,
				implyCond = option.implyCond, implyCondList = option.implyCondList, implyMinionCond = option.implyMinionCond,
					implyEnemyCond = option.implyEnemyCond }
			if not visibility.isRelevantForBuild(single, build) then
				local names = { }
				for _, name in ipairs(type(value) == "table" and value or { value }) do t_insert(names, rule.text(name, build)) end
				return t_concat(names, " or ")
			end
		end
	end
end
-- Tooltip text for a setting whose value is set but whose ConfigOptions
-- requirements the build no longer meets.
function M.GetInvalidSettingReason(config, option)
	if type(option.ifOption) == "string" and not enabledDependency(config.input[option.ifOption]) then
		local parent = optionsByName[option.ifOption]
		if parent then return 'Turn on "' .. StripEscapes(parent.label) .. '" to use this setting.' end
	end
	local requirement = missingRequirement(config, option)
	if requirement then return "To use this, you need " .. requirement .. "." end
	return "Clear this setting. Your build doesn't use it."
end

function M.RecordSettingChecks(config, set, report, applied, settings)
	local source = checkSource(config, set)
	local rows = { }
	local scanSettings = copyTable(settings or preferences.Get(main))
	scanSettings.showDetails = false
	for _, entry in ipairs(report) do
		local var = entry.var
		local option = optionsByName[var]
		local chosen = applied and applied[var]
		local certain = not (entry.unresolved or entry.review or entry.assumption or entry.numeric or entry.choices or entry.useDefault)
		-- A value the one-click setup would apply without asking is verified by
		-- the rule itself when nothing was applied: a manual set, or the
		-- automatic check. An Apply verifies exactly what it chose.
		local automatic = not entry.numeric and not entry.unresolved and not entry.choices and not entry.useDefault
			and not entry.review
		local verified = automatic and (chosen or not applied)
		local chargeCount = entry.assumption and entry.assumption.chargeCount
		local dependencies = { }
		for _, parent in ipairs(entry.requires or { }) do
			local value = set.input[parent]
			if value == nil then value = config:GetDefaultState(parent) end
			dependencies[parent] = value
		end
		rows[var] = {
			expected = entry.value, verified = not not verified,
			dependencies = dependencies, derived = entry.derived or nil,
			chargeCount = chargeCount and var == "use" .. chargeCount.kind .. "Charges" and chargeCount or nil,
			certain = certain, evidence = markerEvidence(entry),
			measurements = plainText.MeasuredReason(entry),
			explanation = plainText.Reason(entry, entry.assessment or support.GetAssessment(var, scanSettings), option, scanSettings, false),
		}
	end
	settingChecks[set] = { source = source, rows = rows, settings = scanSettings, revision = config.build.outputRevision, current = true }
end

-- Whether the set's scan record still matches the build: nil without a record,
-- otherwise true or false plus the source stamp it was compared with. The stamp
-- is rebuilt once per output revision; the markers ask every frame.
function M.SettingChecksState(config, set)
	local record = settingChecks[set]
	if not record then return nil end
	if record.revision ~= config.build.outputRevision then
		record.checked = checkSource(config, set)
		record.current = M.SameSetupSource(record.source, record.checked)
		record.revision = config.build.outputRevision
	end
	return record.current, record.checked or record.source
end

-- Marker status for a set value: "passed", "failed" or "review" (nil for no
-- marker), plus label and message when `details` is requested.
function M.GetSettingCheck(config, var, nativeInvalid, details)
	local set = config.configSets[config.activeConfigSetId]
	local option = optionsByName[var]
	local value = set.input[var]
	if value == nil or value == false or value == "" then return end
	local label = details and StripEscapes(option.label)
	if nativeInvalid then
		if not details then return "failed" end
		return "failed", label, M.GetInvalidSettingReason(config, option)
	end
	local opposite = windows.exclusive[var]
	if value == true and opposite and set.input[opposite] == true then
		if not details then return "failed" end
		return "failed", label, 'This buff alternates with "' .. StripEscapes(optionsByName[opposite].label)
			.. '". Leave one phase on for this setup.'
	end
	local record = settingChecks[set]
	if not record or profiles.KeepsSetting(var, record.settings) then return end
	M.SettingChecksState(config, set)
	local row = record.rows[var]
	-- Placeholders are PoB's live default for count inputs; a value equal to
	-- the effective default is not a manual claim and needs no marker.
	local isDefault = value == config:GetDefaultState(var, type(value))
	if not record.current or not row then
		if isDefault then return end
		if not details then return "review" end
		local message = record.current and support.GetPlainDescription(var)
			or "Your build changed since the last scan. Open Auto-configure to check this again."
		return "review", label, message
	end
	for parent, expected in pairs(row.dependencies) do
		local actual = set.input[parent]
		if actual == nil then actual = config:GetDefaultState(parent) end
		if actual ~= expected then
			if isDefault then return end
			if not details then return "review" end
			return "review", label, 'Scan again after changing "' .. StripEscapes(optionsByName[parent].label) .. '".'
		end
	end
	if row.derived then
		-- PoB applies this state natively; the manual checkbox is redundant.
		if not details then return "passed" end
		return "passed", label, row.evidence .. "\nYou can leave this box off."
	end
	local countText
	if row.chargeCount and value == row.expected then
		local charge = row.chargeCount.kind
		local actual, kind = policy.EffectiveCharges(config.build.calcsTab.mainEnv, charge)
		local used = string.format("PoB uses %g %s Charge%s.", actual, kind, actual == 1 and "" or "s")
		if actual ~= row.chargeCount.value then
			if not details then return "review" end
			local action = row.verified and string.format(" Try %g for this fight.", row.chargeCount.value)
				or " Check how many you keep in this fight."
			local mismatch = used .. action
			if row.evidence then mismatch = mismatch .. "\n" .. row.evidence end
			return "review", label, mismatch .. row.measurements
		end
		countText = "\n" .. used
	end
	if row.verified and value == row.expected then
		if not details then return "passed" end
		local message = row.evidence or ""
		if type(value) == "number" and not message:find(plainText.ValueLabel(var, option, value), 1, true) then
			message = message .. "\nPoB uses " .. plainText.ValueLabel(var, option, value) .. "."
		end
		return "passed", label, ((message .. (countText or "") .. row.measurements):gsub("^\n", ""))
	end
	if isDefault then return end
	if row.certain and row.expected ~= nil and row.expected ~= value then
		if not details then return "failed" end
		local message = "Your setting is " .. plainText.ValueLabel(var, option, value)
			.. ". PoB found " .. plainText.ValueLabel(var, option, row.expected) .. "."
		if row.evidence then message = message .. "\n" .. row.evidence end
		return "failed", label, message
	end
	if not details then return "review" end
	local lines = { }
	if row.expected ~= nil and row.expected ~= value then
		t_insert(lines, "Your setting is " .. plainText.ValueLabel(var, option, value)
			.. ". Try " .. plainText.ValueLabel(var, option, row.expected) .. " for this fight.")
	end
	if row.evidence then t_insert(lines, row.evidence) end
	t_insert(lines, row.measurements == "" and row.explanation or row.measurements:sub(2))
	return "review", label, t_concat(lines, "\n")
end

return M
