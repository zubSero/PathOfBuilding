-- Path of Building
--
-- Configuration effect groups. The grid scrolls independently of the
-- activity buttons. A source link and its setting have separate hit areas.
local m_floor, m_max, m_min = math.floor, math.max, math.min
local effectTooltip = require("Modules.ConfigEffectTooltip")
local EffectList = newClass("ConfigEffectListControl", "Control", "TooltipHost")

-- Use locally loaded tree art as category symbols. The name underneath
-- the effect identifies its provider, independently of the illustration.
local icons = {
	useFrenzyCharges = "FrenzyChargeNotable", usePowerCharges = "PowerChargeNotable", useEnduranceCharges = "EnduranceChargeNotable",
	multiplierRage = "RageNotable3", buffFortification = "FortifyNotable1", buffOnslaught = "MovementSpeedandEvasionPassive",
	buffArcaneSurge = "Hierophant/ArcaneSurge", buffTailwind = "increasedrunspeeddex", buffElusive = "EvasionAndBlindNotable",
	conditionEnemyCursed = "CurseEffectNotable", conditionFullLife = "IncreasedMaximumLifeNotable", conditionLeeching = "lifeleech",
	conditionEnemyChilled = "ChillThemedNotable", conditionEnemyFrozen = "ColdDamagenode", conditionEnemyShocked = "Elementalist/ShockSpecialisation",
	conditionEnemyIgnited = "IgniteAshNotable", conditionEnemyBurning = "Elementalist/IgniteSpecialisation",
	conditionEnemyBlinded = "AttackBlindNotable", conditionEnemyBleeding = "BleedingNotable1", conditionEnemyPoisoned = "AttackPoisonNotable",
	conditionEnemyLightningExposure = "IncreasedLightningDamage", conditionEnemyColdExposure = "ColdDamageEnemyNotable",
	conditionEnemyFireExposure = "FirePureElementalCasterKeystone", conditionEnemyScorched = "IgniteAttackNotable",
	conditionEnemyBrittle = "ColdDamageOverTimeNotable", conditionEnemySapped = "LightningResistNotable",
	buffAdrenaline = "Slayer/2HdmgSpeed", buffPhasing = "EvasionAndPhasingNotable", buffLifetap = "BloodSiphon",
	buffChaoticMight = "ChaoticPotential", buffUnholyMight = "Occultist/WitheringPresence",
	buffDiamondShrine = "DivineWrath", buffMassiveShrine = "titanicmight",
	conditionEnemyHindered = "CurseCastSpeed", conditionEnemyMaimed = "TwoHandedweaponImpalesNotable",
	conditionEnemyIntimidated = "Champion/AnETaunt", conditionEnemyCrushed = "BloodyBludgeon",
	conditionEnemyMoving = "Juggernaut/IncreasedArmourMovementSpeed",
	conditionEnemyFullLife = "IncreasedMaximumLifeNotable", conditionEnemyLowLife = "LifeRegenerationLowlifeBonusNotable",
	enemyConditionHitByColdDamage = "frostborn", enemyConditionHitByFireDamage = "lavalash",
	enemyConditionHitByLightningDamage = "IncreasedLightningDamage",
	minionBuffOnslaught = "minionattackspeed", minionbuffChaoticMight = "MinionChaosResistanceNode",
	minionbuffUnholyMight = "Necromancer/OffensiveMinionNotable", minionsConditionFullLife = "minionlife",
	minionsConditionLowLife = "IgnorePain", minionsConditionLeechingEnergyShield = "liferegentoenergyshield",
}

-- Settings without an icon of their own share one with their subject.
local subjects = {
	{ "Crit", "MeleeCriticalStrikesNotable" }, { "Block", "GenericBlockNotable1" }, { "Suppressed", "SpellSupressionNotable1" },
	{ "Killed", "HiredKiller2" }, { "BeenHit", "AntiStunNotable" }, { "LowLife", "LifeRegenerationLowlifeBonusNotable" },
	{ "Focused", "CombatFocusNotable" }, { "Corpse", "CorpsesNotable" }, { "Warcr", "IncreasedWarcryNotable" }, { "Banner", "BannersNotable" },
	{ "Taunt", "Champion/AnETaunt" }, { "Intimidate", "Champion/AnETaunt" }, { "Wither", "Occultist/WitheringPresence" }, { "Brand", "BrandDmgNotable" },
	{ "Mine", "MineAreaOfEffectNotable" }, { "Golem", "GolemsNotable" }, { "Totem", "RangedTotemOffensive" }, { "[mM]inion", "Necromancer/GenericMinionNotable" },
	{ "Mana", "ManaNotable" }, { "Movement", "MovementSpeedandEvasionPassive" }, { "Shocked", "Elementalist/ShockSpecialisation" },
	{ "Chill", "ChillThemedNotable" }, { "Ignite", "IgniteAshNotable" }, { "Poison", "AttackPoisonNotable" }, { "Impale", "TwoHandedweaponImpalesNotable" },
}
local function iconOf(var)
	if icons[var] == nil then
		icons[var] = "ElementalDominion2"
		for _, subject in ipairs(subjects) do
			if var:find(subject[1]) then icons[var] = subject[2] break end
		end
	end
	return icons[var]
end

local function art(tree, name, x, y, size)
	local set = tree.spriteMap and tree.spriteMap["Art/2DArt/SkillIcons/passives/" .. name .. ".png"]
	local sprite = set and (set.notableActive or set.keystoneActive or set.normalActive)
	if sprite then
		SetDrawColor(1, 1, 1)
		DrawImage(sprite.handle, x, y, size, size, unpack(sprite))
	end
end

-- The tail stays visible when the label is too long
local function text(x, y, size, label, width, tail)
	SetDrawColor(1, 1, 1)
	tail = tail or ""
	if DrawStringWidth(size, "VAR", label .. tail) > width then
		local last = DrawStringCursorIndex(size, "VAR", label, width - DrawStringWidth(size, "VAR", "..." .. tail), 0)
		label = label:sub(1, last - 1) .. "..."
	end
	DrawString(x, y, "LEFT", size, "VAR", label .. tail)
end

local function drawEffect(tree, x, y, w, h, row, hover, action)
	local tint = row.active and "^x87DAC2" or "^xA5ABB0"
	SetDrawColor(hover and "^xD7B57A" or row.active and "^x41474A" or "^x36393B")
	DrawImage(nil, x, y, w, h)
	SetDrawColor(hover and "^x252526" or row.active and "^x121719" or "^x111213")
	DrawImage(nil, x + 1, y + 1, w - 2, h - 2)
	local top = y + m_floor((h - 74) / 2)
	local icon = 42
	local ix, iy = x + 12, y + m_floor((h - icon) / 2)
	SetDrawColor(row.active and "^x937D55" or "^x4B4C4D")
	DrawImage(nil, ix - 1, iy - 1, icon + 2, icon + 2)
	art(tree, iconOf(row.var), ix, iy, icon)
	local left, right = ix + icon + 12, x + w - 14
	local width = right - left
	local value = row.value
	local valueWidth = DrawStringWidth(18, "VAR", value)
	text(left, top + 8, 18, "^7" .. row.title, width - valueWidth - 10)
	DrawString(right, top + 8, "RIGHT_X", 18, "VAR", tint .. value)
	-- Every card uses the same places: what it is and its value, where it comes
	-- from and how sure that is, why it counts or not and what it is worth.
	local label = row.gain and (row.active and "^x87DAC2" .. row.gain or "^xE9C686" .. effectTooltip.Missed(row))
		or row.active and (row.small and "^xAAAFB3Under 0.5% damage and EHP" or row.unmeasured and "^xAAAFB3Gain not measured") or ""
	local labelWidth = DrawStringWidth(14, "VAR", label)
	local meter = row.meter and 76 or 0
	if row.badge ~= "" then DrawString(right - meter, top + 32, "RIGHT_X", 14, "VAR", (row.attention and "^xEDBE74" or "^xB6C5CE") .. row.badge) end
	local sourceWidth = width - meter - (row.badge ~= "" and DrawStringWidth(14, "VAR", row.badge) + 10 or 0)
	local icon = sourceWidth >= 148 and row.sources[1] and effectTooltip.DrawIcon(row.sources[1], left, top + 30, 16)
	local offset = icon and 21 or 0
	local link = action == "source"
	text(left + offset, top + 30, 16, (link and "^xFFE1A8" or "^xD7C8B3") .. row.source, sourceWidth - offset, row.more)
	if link then
		SetDrawColor("^xD7B57A")
		DrawImage(nil, left + offset, top + 46, m_min(row.linkWidth, sourceWidth) - offset, 1)
	end
	local triggerWidth = width - labelWidth - 8
	if row.killToggle then
		local colour = action == "kills" and "^xFFE1A8" or "^xD7C8B3"
		SetDrawColor(colour)
		DrawImage(nil, left, top + 50, 14, 14)
		SetDrawColor(0, 0, 0)
		DrawImage(nil, left + 1, top + 51, 12, 12)
		if row.killed then
			SetDrawColor(colour)
			main:DrawCheckMark(left + 7, top + 57, 11)
		end
		text(left + 19, top + 50, 14, colour .. "You've Killed Recently", triggerWidth - 19)
	else
		text(left, top + 50, 14, "^xAAAFB3" .. row.trigger, triggerWidth)
	end
	DrawString(right, top + 50, "RIGHT_X", 14, "VAR", label)
	if row.meter then
		local steps = row.maximum <= 10 and row.maximum or 1
		local size = m_floor(64 / steps)
		for i = 1, steps do
			local px = right - (steps - i + 1) * size
			SetDrawColor(0.23, 0.25, 0.26)
			DrawImage(nil, px, top + 32, size - 2, 4)
			SetDrawColor(tint)
			DrawImage(nil, px, top + 32, (size - 2) * m_min(1, m_max(0, row.amount * steps / row.maximum - i + 1)), 4)
		end
	end
end

function EffectList:ConfigEffectListControl(anchor, onSelect)
	self:Control(anchor)
	self:TooltipHost()
	self.list = { }
	self.onSelect = onSelect
	self.scrollBar = new("ScrollBarControl"):ScrollBarControl({ "TOPRIGHT", self, "TOPRIGHT" }, { 0, 0, 16, 0 }, 80, "VERTICAL", true)
	return self
end

function EffectList:Layout(width, height)
	if self.layoutList == self.list and self.width == width and self.height == height then return end
	self.layoutList, self.width, self.height = self.list, width, height
	self.groups = { }
	self.columns = width >= 734 and 2 or 1
	local y, group = 0
	local cardHeight, gap = height < 586 and 66 or 74, height < 586 and 6 or 8
	for _, row in ipairs(self.list) do
		if not group or group.active ~= row.active then
			if group then y = y + 12 end
			group = { active = row.active, y = y, size = 0 }
			table.insert(self.groups, group)
			y = y + 32
		end
		row.column = group.size % self.columns
		if row.column == 0 then y = y + cardHeight + gap end
		row.y, row.height = y - cardHeight - gap, cardHeight
		group.size = group.size + 1
	end
	local bar = self.scrollBar
	bar.height = height
	bar:SetContentDimension(y, height)
	self.contentWidth = width - (bar.enabled and 24 or 0)
	local cell = m_floor((self.contentWidth + 10) / self.columns)
	for _, row in ipairs(self.list) do
		row.x, row.width = cell * row.column, cell - 10
		row.meter = row.amount and row.maximum and row.maximum > 0 and not row.percent
		if row.link or #row.targets > 1 then
			row.linkWidth = m_min(row.width - 80 - (row.meter and 76 or 0), 21 + DrawStringWidth(16, "VAR", row.source .. row.more))
		end
		if self.reveal == row.var then bar:ScrollIntoView(row.y, row.height) end
	end
	self.reveal = nil
end

function EffectList:IsMouseOver()
	return self:IsShown() and self:IsMouseInBounds() and not self.scrollBar:IsMouseOver()
end

function EffectList:GetHoverIndex()
	if not self:IsMouseOver() then return end
	local cx, cy = GetCursorPos()
	local x, y = self:GetPos()
	cx, cy = cx - x, cy - y + self.scrollBar.offset
	for index, row in ipairs(self.list) do
		if cx >= row.x and cx < row.x + row.width and cy >= row.y and cy < row.y + row.height then
			local dx, dy = cx - row.x - 66, cy - row.y - m_floor((row.height - 74) / 2)
			if dx >= 0 and dy >= 28 and dy < 48 and row.linkWidth and dx < row.linkWidth then return index, "source" end
			if dx >= 0 and dy >= 48 and dy < 66 and row.killToggle and dx < 21 + DrawStringWidth(14, "VAR", "You've Killed Recently") then
				return index, "kills"
			end
			return index
		end
	end
end

function EffectList:Draw(viewPort, noTooltip)
	local x, y = self:GetPos()
	local top = self.scrollBar.offset
	local hover, action = self:GetHoverIndex()
	SetViewport(x, y, self.contentWidth, self.height)
	for _, group in ipairs(self.groups) do
		local label = (group.active and "Counted in your stats" or "Not counted in your stats") .. "   " .. group.size
		local w = DrawStringWidth(18, "VAR", label)
		text(0, group.y - top + 3, 18, (group.active and "^x87DAC2" or "^xB3BABF") .. label, self.contentWidth)
		local right = self.contentWidth
		local hint = group == self.groups[1] and group.active and "Hover a card to see why. Click it to check or change it."
			or not group.active and "Is one of these active in your fights? Click it to count it."
		if hint and right > w + DrawStringWidth(14, "VAR", hint) + 32 then
			DrawString(right, group.y - top + 5, "RIGHT_X", 14, "VAR", "^xB3B3B3" .. hint)
			right = right - DrawStringWidth(14, "VAR", hint) - 12
		end
		SetDrawColor(0.27, 0.26, 0.23)
		DrawImage(nil, w + 12, group.y - top + 13, right - w - 12, 1)
	end
	for index, row in ipairs(self.list) do
		if row.y + row.height > top and row.y < top + self.height then
			drawEffect(main.tree[latestTreeVersion], row.x, row.y - top, row.width, row.height, row, hover == index or self.hasFocus and index == self.selIndex, hover == index and action)
		end
	end
	SetViewport()
	local row = self.list[hover]
	if row and not noTooltip and not self.scrollBar.dragging and not self.pressed and not main.popups[1] then
		SetDrawLayer(nil, 100)
		effectTooltip.Draw(self.tooltip, row, x + row.x, y + row.y - top, viewPort, action)
		SetDrawLayer(nil, 0)
	end
end

function EffectList:OnKeyDown(key)
	if not self:IsShown() then return end
	if key:match("BUTTON") and not self:IsMouseOver() then return end
	if key == "LEFTBUTTON" then
		local index, action = self:GetHoverIndex()
		self.pressed, self.pressedAction = self.list[index], action
	elseif key == "ESCAPE" then
		return
	elseif key == "RETURN" and self.selIndex then
		self.onSelect(self.list[self.selIndex], IsKeyDown("CTRL") and "source" or nil)
	elseif key == "SPACE" and self.selIndex and self.list[self.selIndex].killToggle then
		self.onSelect(self.list[self.selIndex], "kills")
	else
		local step = ({ UP = -self.columns, DOWN = self.columns, LEFT = -1, RIGHT = 1 })[key]
		if step or key == "HOME" or key == "END" then
			local index = step and (self.selIndex and self.selIndex + step or 1) or key == "END" and #self.list or 1
			self.selIndex = m_max(1, m_min(#self.list, index))
			local row = self.list[self.selIndex]
			self.scrollBar:ScrollIntoView(row.y, row.height)
		end
	end
	return self
end

function EffectList:OnKeyUp(key)
	if key == "LEFTBUTTON" then
		local index, action = self:GetHoverIndex()
		local row = self.list[index]
		-- A refresh between press and release replaces the rows
		if self.pressed and row and row.var == self.pressed.var and self.pressedAction == action then
			self.selIndex = index
			self.onSelect(row, action)
		end
		self.pressed, self.pressedAction = nil, nil
	elseif self.scrollBar:IsScrollDownKey(key) then
		self.scrollBar:Scroll(1)
	elseif self.scrollBar:IsScrollUpKey(key) then
		self.scrollBar:Scroll(-1)
	end
	return self
end
