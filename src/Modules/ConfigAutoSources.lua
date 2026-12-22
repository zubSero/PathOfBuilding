-- Path of Building
--
-- Effects in the current calculation. A modifier can explain where to get an
-- effect even while its condition is false. Only the live output determines
-- what is in use. These rows never feed back into the setup rules.
local model = require("Modules.ConfigAutoModel")
local mechanics = require("Modules.ConfigAutoRulesCombat").Mechanics
local scan = require("Modules.ConfigAutoScan")
local ailments = require("Modules.ConfigAutoRulesBuild").Advanced.ailments
local t_insert = table.insert
local M = { }

local function words(id)
	return (id:gsub("(%l)(%u)", "%1 %2"))
end

local function sourceName(build, source)
	if type(source) ~= "string" or source == "" or source == "Base" or source == "Config" then return end
	local item = build.itemsTab.items[tonumber(source:match("^Item:(%d+)"))]
	local node = build.spec.nodes[tonumber(source:match("^Tree:(%d+)"))]
	if item then return item.name end
	if node then return node.dn end
	if not source:match("^Tree:") and not source:match("^Item:") then return (source:gsub("^Skill:", "")) end
end

local function add(row, name, trigger, condition)
	if not name then return end
	for _, source in ipairs(row.sources) do
		if source.name == name and (not trigger or not source.trigger or source.trigger == trigger) then
			source.trigger = trigger or source.trigger
			source.condition = condition or source.condition
			return
		end
	end
	t_insert(row.sources, { name = name, trigger = trigger, condition = condition })
end

local function modifierSources(build, row, db, stat, trigger)
	for _, mod in ipairs(db.mods[stat] or { }) do
		local when, condition
		for _, tag in ipairs(mod) do
			if tag.type == "Condition" and tag.var and tag.var ~= "Combat" and tag.var ~= "Effective" then
				condition = not tag.neg and tag.var
				when = condition == "KilledRecently" and "After a kill" or (tag.neg and "Without " or "") .. words(tag.var)
				break
			end
		end
		add(row, sourceName(build, mod.source), when or trigger, condition)
	end
end

-- Read the same modifiers as the scan, including grants excluded by this
-- encounter. A higher maximum is useful context but cannot grant a charge.
-- https://poedb.tw/us/Swagger  https://poedb.tw/us/Savagery  https://poedb.tw/us/Rage
local function stackSources(build, env, rows)
	local db, output = env.player.modDB, env.player.output
	local rage = rows.multiplierRage
	for _, line in ipairs(scan.SourceLines(env)) do
		local text = model.NormalizeLine(line.text)
		local kind, chance, trigger = mechanics.ChargeSource(text)
		local amount, qualifier = mechanics.RageSource(text)
		if kind then
			add(rows["use" .. kind .. "Charges"], line.name, (chance < 100 and chance .. "% chance " or "") .. trigger)
		elseif amount then
			add(rage, line.name, "+" .. amount .. " on " .. qualifier)
		end
	end
	if #rage.sources == 0 then modifierSources(build, rage, db, "Condition:CanGainRage") end
	modifierSources(build, rage, db, "RageRegen", "Regeneration")
	modifierSources(build, rage, db, "MinimumRage", "Minimum")
	for _, kind in ipairs(model.Policy.chargeTypes) do
		local stat = kind .. "Charges"
		local row = rows["use" .. stat]
		modifierSources(build, row, db, stat .. "Min", "Minimum")
		if (output[stat .. "Min"] or 0) > 0 then row.minimum = output[stat .. "Min"] end
		for _, mod in ipairs(db.mods[stat .. "Max"] or { }) do
			local name = sourceName(build, mod.source)
			if name and mod.type == "BASE" and type(mod.value) == "number" and mod.value > 0 then
				row.limitSource = name
				break
			end
		end
	end
end

local function skillSources(env, rows)
	for _, skill in ipairs(model.ActiveSkills(env)) do
		local effect = skill.activeEffect.grantedEffect
		if model.Personal(skill) then
			if effect.id == "Frenzy" then add(rows.useFrenzyCharges, effect.name, "On hit") end
			for _, link in ipairs(skill.effectList) do
				local id = link.grantedEffect.id
				if id == "SupportFortify" then
					-- The link identifies a source even when uptime is unknown.
					-- https://poedb.tw/us/Fortify_Support
					add(rows.buffFortification, effect.name, "Linked to Fortify Support")
				elseif id == "SupportPowerChargeOnCritical" then
					add(rows.usePowerCharges, effect.name, "Power Charge on Critical")
				elseif id == "SupportArcaneSurge" then
					add(rows.buffArcaneSurge, effect.name, "Linked to Arcane Surge")
				end
			end
		end
	end
end

local function ailmentSources(build, env, effect)
	local actor = env.minion or env.player
	local output = actor.output
	local main = env.player.mainSkill
	local name = main.activeEffect.grantedEffect.name .. (env.minion and " minion" or "")
	local flags = actor.mainSkill and actor.mainSkill.skillFlags or { }
	local hitting = model.SkillEnabled(main) and flags.hit and model.HasGeneratingHit(output)
	local enemy = env.enemy.modDB
	local function hits(row, ailment, capable)
		-- Chance can include a critical strike contribution even when this
		-- skill deals no damage capable of inflicting the ailment.
		local chance = output[ailment .. "Chance"] or output[ailment .. "ChancePerHit"] or (ailment == "Chill" and 100 or 0)
		if hitting and capable and chance > 0 and not model.AilmentImmune(env, ailment) then
			local trigger = chance < 0.1 and "<0.1% chance on hit" or string.format("%.1f%% chance on hit", chance):gsub("%.0%%", "%%")
			add(row, name, chance >= 100 and "On hit" or trigger)
		end
	end
	for _, rule in ipairs(ailments) do
		local ailment = rule.name
		local value = env.player.output["Current" .. ailment] or 0
		local row = effect(rule.condition, ailment, value > 0, value, env.player.output["Maximum" .. ailment], rule.magnitude)
		row.percent = true
		hits(row, ailment, flags[ailment:lower()] and (output[ailment .. "Duration"] or 0) > 0)
		modifierSources(build, row, env.player.modDB, ailment .. "Override")
	end
	for _, pair in ipairs({ { "Bleed", "Bleeding" }, { "Poison", "Poisoned" }, { "Ignite", "Ignited" }, { "Freeze", "Frozen" } }) do
		local ailment, condition = unpack(pair)
		local row = effect("conditionEnemy" .. condition, ailment, enemy:GetCondition(condition))
		hits(row, ailment, (output[ailment .. "DPS"] or 0) > 0 or ailment == "Freeze" and flags.freeze)
		modifierSources(build, row, enemy, "Condition:" .. condition)
	end
end

function M.Collect(config, edited)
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
		local stat = kind .. "Charges"
		local count = out[stat] or 0
		effect("use" .. stat, kind .. " Charges", count > 0, count, out[stat .. "Max"], "override" .. stat)
	end
	effect("multiplierRage", "Rage", (out.Rage or 0) > 0, out.Rage or 0, out.MaximumRage, "multiplierRage")
	effect("buffFortification", "Fortification", db:GetCondition("Fortified"), out.FortificationStacks or 0,
		out.MaximumFortification or db:Override(nil, "MaximumFortification") or db:Sum("BASE", nil, "MaximumFortification"), "overrideFortification")
	stackSources(build, env, rows)
	ailmentSources(build, env, effect)
	local skill = env.player.mainSkill
	local mainName = model.SkillEnabled(skill) and skill.activeEffect.grantedEffect.name
	for _, element in ipairs({ "Fire", "Cold", "Lightning" }) do
		local stat = element .. "Exposure"
		local row = effect("conditionEnemy" .. stat, element .. " Exposure", enemy:GetCondition("Has" .. stat))
		row.exposure = env.enemy.output[stat]
		add(row, sourceName(build, env.enemy.output[stat .. "Source"]))
		modifierSources(build, row, enemy, stat)
		modifierSources(build, row, db, stat .. "Chance", "On hit")
		if #row.sources == 0 and mainName and skill.skillFlags["apply" .. stat] then add(row, mainName, "On hit") end
	end
	for var, spec in pairs(model.Conditions) do
		if env[spec.actor] and (var:match("^buff") or spec.actor ~= "player" or var == "conditionFullLife" or var == "conditionLeeching") then
			local actorDB = env[spec.actor].modDB
			local condition = spec.flag:match("^Condition:(.+)$") or spec.flag
			local prefix = spec.actor == "minion" and "Minion " or spec.actor == "enemy" and "Enemy " or ""
			local name = prefix .. words(condition)
			local row = rows[var] or effect(var, name, actorDB:GetCondition(condition))
			modifierSources(build, row, actorDB, spec.flag)
		end
	end
	-- CalcPerform sets these conditions directly rather than adding a
	-- Condition modifier. Follow the same provider as the active calculation.
	-- https://poedb.tw/us/Chaos_Inoculation  https://poedb.tw/us/Essentia_Sanguis
	if out.ChaosInoculation then
		modifierSources(build, rows.conditionFullLife, db, "ChaosInoculation", "Maximum Life is 1")
	end
	if db:Flag(nil, "CanLeechEnergyShieldOnFullEnergyShield") then
		modifierSources(build, rows.conditionLeeching, db, "CanLeechEnergyShieldOnFullEnergyShield", "Even at full Energy Shield")
	end
	if db:Flag(nil, "CanLeechLifeOnFullLife") and not db:Flag(nil, "GhostReaver") then
		modifierSources(build, rows.conditionLeeching, db, "CanLeechLifeOnFullLife", "Even at full Life")
	end
	-- CalcSetup also derives Burning from Ignite. https://poedb.tw/us/Ignite
	if rows.conditionEnemyIgnited.active and rows.conditionEnemyBurning.active then
		add(rows.conditionEnemyBurning, "Ignite", "Enemy is ignited")
	end
	rows.conditionEnemyCursed.name = "Enemy curse"
	for _, curse in ipairs(env.curseSlots or { }) do
		add(rows.conditionEnemyCursed, curse.name, curse.isMark and "Active mark" or "Active curse")
	end
	skillSources(env, rows)
	local list = { }
	for _, row in ipairs(order) do
		local var = row.var
		row.configured = not not (config.input[var] and config.input[var] ~= 0)
		row.edited = edited and (edited(var) or edited(row.amountVar))
		if row.active or row.configured or row.edited or #row.sources > 0 then
			if row.exposure then
				row.value = string.format("%g%%", row.exposure)
			elseif row.percent then
				row.value = row.amount .. "%"
			elseif row.amount then
				row.value = row.amount .. (row.maximum and (" / " .. row.maximum) or "")
			else
				row.value = row.active and "On" or "Off"
			end
			t_insert(list, row)
		end
	end
	table.sort(list, function(a, b)
		if a.active ~= b.active then return a.active end
		return a.name < b.name
	end)
	return list
end

return M
