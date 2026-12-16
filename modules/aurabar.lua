local ADDON, Chonk = ...

-- Aura stack bars: a Blizzard CustomAuraContainer owns the aura and feeds the stack count into StatusBars we hang
-- inside its buttons, so the bar keeps working while the aura is secret in combat.

local H = Chonk.Helpers
local LSM = LibStub("LibSharedMedia-3.0")
local L = LibStub("AceLocale-3.0"):GetLocale("ChonkyBirb")
local DEFAULT_TEXTURE = [[Interface\AddOns\ChonkyBirb\media\textures\CHONKFlat.tga]]

local ResourceBar = Chonk.ResourceBar

local MAX_PIPS = 40
local PREVIEW_FILL = 0.6

local combatNoticeShown = false   -- one chat line per combat when a layout has to wait

-- Containers outlive the bars: Blizzard offers no way to remove a slot, so they're parked and reused by bar id.
local pools = {}

local function combatNotice()
	if combatNoticeShown then return end
	combatNoticeShown = true
	Chonk:Print(L["Aura bar changes apply once combat ends."])
end

-- Auto, or Custom with its extra box: the whole look rides inside the aura button and vanishes with the aura.
-- Unlocked bars never follow, the positioning preview has to stay visible.
function ResourceBar:FollowsAura()
	if not self.isAuraBar or not Chonk.db.profile.locked then return false end
	local vis = self.cfg and self.cfg.visibility
	local mode = vis and vis.mode or "always"
	return mode == "auto" or (mode == "custom" and vis.hideWithoutAura == true)
end

-- Nothing can move in or out of the buttons while auras are secret: the whole settings pass waits for regen.
function ResourceBar:AuraSettingsDeferred()
	if not C_Secrets.ShouldAurasBeSecret() then return false end
	if not (self._auraInside or self:FollowsAura()) then return false end
	self._auraDirty = true
	combatNotice()
	return true
end

-- Blizzard keeps the bounds as integers. [T-1, T] lights a pip whole at its threshold T: empty right below, full at T.
local function pipRange(k, step, discrete)
	local top = k * step
	if discrete then return top - 1, top end
	return (k - 1) * step, top
end

-- Stack text: the [cur]-style tag becomes the one numeric specifier Blizzard's formatter fills in, the max is a plain number.
local function stacksFormat(text, max, label)
	if not text or text == "" then return end
	local hasCur = false
	local fmt = text:gsub("%%", "%%%%")
	fmt = fmt:gsub("%[(.-)%]", function(key)
		if key == "cur" or key == "curfull" or key == "curmax" or key == "curmaxfull" then
			if hasCur then return "" end
			hasCur = true
			if key == "cur" or key == "curfull" then return "%d" end
			return "%d/" .. max
		end
		if key == "max" or key == "maxfull" then return tostring(max) end
		if key == "name" then return label or "" end
		if Chonk.TextTags[key] then return "" end   -- live tags can't ride along in a Blizzard-formatted string
		return "[" .. key .. "]"
	end)
	if not hasCur then return end
	return fmt
end

-- Override first, else the spell's own maximum (talents included); the API goes secret in combat, so keep the last plain value.
-- A spell with no stack count at all (0) is a presence aura: it reports 0 applications even while it's up.
-- A preset can bring its own max: it fills in when the game has none, and the bar stays count-driven.
function ResourceBar:AuraMax()
	local declared = self.desc.auraMax
	local m = C_Spell.GetSpellMaxCumulativeAuraApplications(self.desc.auraSpellID)
	if H.IsUsableNumber(m) then
		self._auraStackless = (m < 1) and not declared
		if m >= 1 then self._auraMaxKnown = m end
	end
	local a = self.cfg.aura
	local override = (a and a.maxOverride) or 0
	if override > 0 then return override end
	return self._auraMaxKnown or declared or 1
end

function ResourceBar:AuraPipCount()
	local a = self.cfg.aura
	local step = (a and a.stacksPerPip) or 1
	if step < 1 then step = 1 end
	local count = math.ceil(self:AuraMax() / step)
	if count < 1 then count = 1 elseif count > MAX_PIPS then count = MAX_PIPS end
	return count, step
end

-- A spell ID can only pick out buffs on units we can assist and debuffs on everyone else, so a target bar swaps
-- sides with its target. Own casts only there.
local function syncFilter(pool)
	local filter = "HELPFUL"
	if pool.unit == "target" then
		filter = UnitCanAssist("player", "target", true, true) and "HELPFUL|PLAYER" or "HARMFUL|PLAYER"
	end
	if pool.filter == filter then return end
	pool.filter = filter
	for key in pairs(pool.slots) do
		pool.ac:SetAuraSlotFilterString(key, filter)
	end
end

local function ensurePool(self)
	local pool = pools[self.id]
	if not pool then
		local ac = CreateFrame("AuraContainer", nil, self.container, "CustomAuraContainerTemplate")
		ac:SetEditModePreviewEnabled(false)
		pool = { ac = ac, slots = {}, spellID = self.desc.auraSpellID }
		pools[self.id] = pool
	end
	local ac = pool.ac
	pool.unit = self.desc.auraUnit or "player"   -- a removed bar can come back under the same id on the other unit
	ac:SetUnit(pool.unit)
	syncFilter(pool)
	ac:SetParent(self.container)
	ac:SetAllPoints(self.container)
	ac:SetFrameLevel(self.container:GetFrameLevel() + 1)
	ac:Show()
	return pool
end

-- One slot per drawn element. The creation callback only builds the inner objects, anchoring and styling come later.
local function getSlot(pool, key, kind)
	local slot = pool.slots[key]
	if slot then
		pool.ac:SetAuraSlotEnabled(key, true)
		return slot
	end
	slot = { kind = kind }
	pool.slots[key] = slot
	slot.btn = pool.ac:AddAuraSlot(key, pool.filter, {
		candidateFilters = { includeSpellIDs = { [pool.spellID] = true } },
		initializeFrame = function(frame)
			if kind == "text" then
				local host = CreateFrame("Frame", nil, frame)
				host:SetAllPoints(frame)
				slot.host = host
				slot.fs = host:CreateFontString(nil, "OVERLAY")
			else
				local sb = CreateFrame("StatusBar", nil, frame)
				sb:SetAllPoints(frame)
				slot.sb = sb
			end
		end,
	})
	return slot
end

local function styleFill(sb, tex, vertical, reverse, r, g, b, a)
	sb:SetStatusBarTexture(tex)
	sb:SetOrientation(vertical and "VERTICAL" or "HORIZONTAL")
	sb:SetReverseFill(reverse)
	sb:SetStatusBarColor(r, g, b, a)
	sb:Show()
end

-- Stack-driven fill, or a full one for a presence aura: the button only exists while the aura is up.
local function feedFill(self, btn, sb, lo, hi, interp)
	if self._auraStackless then
		btn:ClearApplicationBar()
		sb:SetMinMaxValues(0, 1)
		sb:SetValue(1)
	else
		btn:SetApplicationBar(sb, { minApplications = lo, maxApplications = hi, interpolation = interp })
	end
end

-- Buttons answer the mouse by default (aura tooltip); a resource bar shouldn't.
local function quiet(btn)
	btn:EnableMouse(false)
end

local function placePip(btn, ac, x, pipW, pipH, level)
	btn:ClearAllPoints()
	btn:SetSize(pipW, pipH)
	btn:SetPoint("LEFT", ac, "LEFT", x, 0)
	btn:SetFrameLevel(level)
	quiet(btn)
end

-- Sub-rectangle of the inner area between two fractions along the fill axis, 0 = where the fill starts.
local function placeAlongAxis(btn, ac, dir, inset, innerW, innerH, s0, s1)
	btn:ClearAllPoints()
	if dir == "left" then
		btn:SetPoint("TOPLEFT", ac, "TOPLEFT", inset + (1 - s1) * innerW, -inset)
		btn:SetSize((s1 - s0) * innerW, innerH)
	elseif dir == "up" then
		btn:SetPoint("BOTTOMLEFT", ac, "BOTTOMLEFT", inset, inset + s0 * innerH)
		btn:SetSize(innerW, (s1 - s0) * innerH)
	elseif dir == "down" then
		btn:SetPoint("TOPLEFT", ac, "TOPLEFT", inset, -(inset + s0 * innerH))
		btn:SetSize(innerW, (s1 - s0) * innerH)
	else
		btn:SetPoint("TOPLEFT", ac, "TOPLEFT", inset + s0 * innerW, -inset)
		btn:SetSize((s1 - s0) * innerW, innerH)
	end
end

-- Text fields Blizzard will format, by index.
local function drivenFormats(self, max)
	local out = {}
	local texts = self.cfg.texts or {}
	for i = 1, #texts do
		out[i] = stacksFormat(texts[i].text, max, self.desc.label)
	end
	return out
end

local function applyLayout(self, pool)
	local cfg = self.cfg
	local a = cfg.aura or {}
	local ac = pool.ac
	local c = self.container
	local inset = self.inset or 0
	local innerW = math.max(cfg.width - inset * 2, 1)
	local innerH = math.max(cfg.height - inset * 2, 1)
	local dir = cfg.fillDirection or "right"
	local vertical = (dir == "up" or dir == "down")
	local reverse = (dir == "left" or dir == "down")
	local tex = LSM:Fetch("statusbar", cfg.texture) or DEFAULT_TEXTURE
	local r, g, b, alpha = self:FillColor()
	local max = self._auraMax
	local pips = self.segmented
	local tiers = a.tiers or {}
	local baseLevel = ac:GetFrameLevel()

	ac:SetEnabled(cfg.enabled ~= false)

	-- Main button: the continuous fill lives here, pips mode leaves it empty.
	local main = getSlot(pool, "main", "fill")
	main.btn:ClearAllPoints()
	main.btn:SetPoint("TOPLEFT", ac, "TOPLEFT", inset, -inset)
	main.btn:SetPoint("BOTTOMRIGHT", ac, "BOTTOMRIGHT", -inset, inset)
	main.btn:SetFrameLevel(baseLevel + 1)
	quiet(main.btn)

	-- Follow mode: Blizzard shows and hides the main button with the aura, so the border, background, pip backgrounds,
	-- markers and static texts are born inside it (nothing can be reparented into a button, it has to be created there).
	-- Otherwise the container wears the look like any other bar.
	local follow = self:FollowsAura()
	local inside = pool.inside
	if follow and not inside then
		inside = { pipBgs = {}, markerHosts = {} }
		inside.chrome = CreateFrame("Frame", nil, main.btn)
		inside.chrome.bg = inside.chrome:CreateTexture(nil, "BACKGROUND")
		inside.edge = CreateFrame("Frame", nil, main.btn, "BackdropTemplate")
		pool.inside = inside
	end
	if inside then
		local chrome, edge = inside.chrome, inside.edge
		chrome:ClearAllPoints()
		chrome:SetAllPoints(c)
		chrome:SetFrameLevel(baseLevel + 1)
		edge:ClearAllPoints()
		edge:SetAllPoints(c)
		edge:SetFrameLevel(self:BorderLevel())
		if follow then
			self:StyleBorder(edge, true)
			self:StyleBackground(chrome.bg, true)
		end
		chrome:SetShown(follow)
		edge:SetShown(follow)
	end
	self._auraInside = follow

	-- Only a stack change glides, the aura showing up or dropping still lands straight.
	local interp = self:IsSmooth() and Enum.StatusBarInterpolation.ExponentialEaseOut or nil

	if pips then
		main.btn:ClearApplicationBar()
		main.sb:Hide()
	else
		styleFill(main.sb, tex, vertical, reverse, r, g, b, alpha)
		feedFill(self, main.btn, main.sb, 0, max, interp)
	end

	local used = {}

	-- Colour tiers on a continuous bar: once a threshold T is reached the whole fill takes the tier colour.
	-- Two overlays per tier redraw the fill above the base one: a block over [0, T] that turns solid at T
	-- (bounds [T-1, T]), and a span over [T, max] that keeps filling with the stacks past T. Below T both stay clear.
	if not pips and not self._auraStackless then
		for i = 1, #tiers do
			local t = tiers[i]
			local from = t.from or 0
			if from > 0 and from <= max then
				local col = t.color or { 1, 1, 1, 1 }
				local level = baseLevel + 2 + i   -- higher thresholds draw over lower ones
				local keyA = "tier" .. i .. "a"
				used[keyA] = true
				local block = getSlot(pool, keyA, "fill")
				placeAlongAxis(block.btn, ac, dir, inset, innerW, innerH, 0, from / max)
				block.btn:SetFrameLevel(level)
				quiet(block.btn)
				styleFill(block.sb, tex, vertical, reverse, col[1], col[2], col[3], col[4] or 1)
				block.btn:SetApplicationBar(block.sb, { minApplications = from - 1, maxApplications = from })
				if from < max then
					local keyB = "tier" .. i .. "b"
					used[keyB] = true
					local span = getSlot(pool, keyB, "fill")
					placeAlongAxis(span.btn, ac, dir, inset, innerW, innerH, from / max, 1)
					span.btn:SetFrameLevel(level)
					quiet(span.btn)
					styleFill(span.sb, tex, vertical, reverse, col[1], col[2], col[3], col[4] or 1)
					span.btn:SetApplicationBar(span.sb, { minApplications = from, maxApplications = max, interpolation = interp })
				end
			end
		end
	end

	-- Pips: one button per segment in the base colour.
	-- The preview pip carries its own dim background; the live one sits on the container, or inside with the rest.
	local bgs, bgHost
	if follow then
		bgs, bgHost = inside.pipBgs, inside.chrome
	else
		bgs = self.pipBgs
		if not bgs then bgs = {}; self.pipBgs = bgs end
		bgHost = c
	end
	local idleBgs = follow and self.pipBgs or (inside and inside.pipBgs)
	if idleBgs then
		for k = 1, #idleBgs do idleBgs[k]:Hide() end
	end
	if pips then
		local count, step = self:AuraPipCount()
		local pipW, pipH, gap, _, rev = self:PipGeometry(count)
		local discrete = (a.pipFill or "discrete") ~= "progressive"
		local dr, dg, db, da = self:PipOffColor()
		for k = 1, count do
			local key = "pip" .. k
			used[key] = true
			local slot = getSlot(pool, key, "fill")
			local index = rev and (count - k) or (k - 1)
			local x = inset + index * (pipW + gap)
			placePip(slot.btn, ac, x, pipW, pipH, baseLevel + 1)
			styleFill(slot.sb, tex, false, false, r, g, b, alpha)
			local lo, hi = pipRange(k, step, discrete)
			feedFill(self, slot.btn, slot.sb, lo, hi)

			local bg = bgs[k]
			if not bg then
				bg = bgHost:CreateTexture(nil, "BACKGROUND", nil, 1)
				bgs[k] = bg
			end
			bg:SetColorTexture(dr, dg, db, da)
			bg:ClearAllPoints()
			bg:SetSize(pipW, pipH)
			bg:SetPoint("LEFT", c, "LEFT", x, 0)
			bg:Show()
			local preview = self.pips[k]
			if preview and preview.bg then preview.bg:Hide() end
		end
		for k = count + 1, #bgs do bgs[k]:Hide() end

		-- Colour tiers: a full overlay pip set per tier, clear below the threshold T, over every base pip at or past it.
		-- Pips whose own threshold sits at or under T all turn on together at T; the ones past T follow their own stacks.
		if not self._auraStackless then
			for i = 1, #tiers do
				local t = tiers[i]
				local from = t.from or 0
				if from > 0 and from <= max then
					local col = t.color or { 1, 1, 1, 1 }
					local level = baseLevel + 2 + i
					for k = 1, count do
						local key = "tier" .. i .. "pip" .. k
						used[key] = true
						local slot = getSlot(pool, key, "fill")
						local index = rev and (count - k) or (k - 1)
						placePip(slot.btn, ac, inset + index * (pipW + gap), pipW, pipH, level)
						styleFill(slot.sb, tex, false, false, col[1], col[2], col[3], col[4] or 1)
						local lo, hi
						if k * step <= from then
							lo, hi = from - 1, from
						else
							lo, hi = pipRange(k, step, discrete)
						end
						slot.btn:SetApplicationBar(slot.sb, { minApplications = lo, maxApplications = hi })
					end
				end
			end
		end
	else
		for k = 1, #bgs do bgs[k]:Hide() end
	end

	-- Texts: a field with a [cur]-style tag is formatted by Blizzard inside its own button. When the bar follows its
	-- aura the static fields get a button too, text set once, so they vanish with the aura as well.
	local texts = cfg.texts or {}
	local fontDef = Chonk.db.profile.barDefaults.font
	for i = 1, #texts do
		local t = texts[i]
		local fmt = self._drivenText[i]
		if fmt or follow then
			local key = "text" .. i
			used[key] = true
			local slot = getSlot(pool, key, "text")
			slot.btn:ClearAllPoints()
			slot.btn:SetAllPoints(ac)
			slot.btn:SetFrameLevel(baseLevel + 20)   -- above every tier overlay and the markers
			quiet(slot.btn)
			local fs = slot.fs
			self:ApplyFontStyle("aura" .. i, fs, t.font, fontDef)
			local point = Chonk.AnchorPoints[t.point] and t.point or "CENTER"
			fs:ClearAllPoints()
			fs:SetPoint(point, slot.btn, point, t.x or 0, t.y or 0)
			if fmt then
				-- min = 1: a presence aura reports 0 applications while it's up, and the text only shows while it's up.
				local formatter = C_StringUtil.CreateNumericRuleFormatter()
				formatter:AddBreakpoint({ threshold = 0, min = 1, format = fmt })
				slot.btn:SetApplicationCount(fs, { formatter = formatter })
			else
				slot.btn:ClearApplicationCount()
				fs:SetText(self:FormatText(i, nil, max))
			end
		end
	end

	-- Markers: the container's ticks stay put; a follow bar hides them and gets a second set born inside the button.
	local outHosts = self.markerHosts
	if follow then
		if outHosts then
			for i = 1, #outHosts do outHosts[i]:Hide() end
		end
		self:LayoutMarkerHosts(inside.markerHosts, inside.chrome)
		self:ApplyMarkerValues(inside.markerHosts, max)
	elseif inside then
		for i = 1, #inside.markerHosts do inside.markerHosts[i]:Hide() end
	end

	-- Whatever a previous layout used and this one doesn't goes dormant; main always stays.
	for key in pairs(pool.slots) do
		if key ~= "main" and not used[key] then
			ac:SetAuraSlotEnabled(key, false)
		end
	end
end

-- The buttons, and everything we put inside them, refuse addon calls while auras are secret: lay out only while
-- they aren't, the next regen catches up.
function ResourceBar:LayoutAuraBar()
	self._auraMax = self:AuraMax()
	self._drivenText = drivenFormats(self, self._auraMax)
	if C_Secrets.ShouldAurasBeSecret() then
		self._auraDirty = true
		combatNotice()
		return
	end
	applyLayout(self, ensurePool(self))
	self._auraDirty = nil
end

-- Unlocked = positioning preview: the container can't be fed fake stacks, so our own fill/pips stand in.
function ResourceBar:UpdateAuraBar()
	local max = self._auraMax or self:AuraMax()
	self._max = max
	local pool = pools[self.id]
	local preview = not Chonk.db.profile.locked
	self._auraLive = not preview

	if preview then
		if pool then pool.ac:Hide() end
		local cur = math.floor(max * PREVIEW_FILL + 0.5)
		if self.segmented then
			local lit = math.floor(self.pipCount * PREVIEW_FILL + 0.5)
			for i = 1, self.pipCount do
				local pip = self.pips[i]
				pip:SetMinMaxValues(i - 1, i)
				pip:SetValue(lit)
				pip:Show()
			end
		else
			self.bar:SetMinMaxValues(0, max)
			self.bar:SetValue(cur)
			self.bar:Show()
		end
		self:RefreshTexts(cur, max)
		return
	end

	if self.segmented then
		for i = 1, self.pipCount do self.pips[i]:Hide() end
	else
		self.bar:Hide()
	end
	if pool and not self._auraDirty then pool.ac:Show() end
	self:RefreshTexts(nil, max)
end

function ResourceBar:ParkAuraBar()
	local pool = pools[self.id]
	if not pool then return end
	pool.ac:SetEnabled(false)
	pool.ac:Hide()
end

-- Layouts deferred by combat land here.
local regen = CreateFrame("Frame")
regen:RegisterEvent("PLAYER_REGEN_ENABLED")
regen:SetScript("OnEvent", function()
	combatNoticeShown = false
	local bars, profile = Chonk.BarFactory.bars, Chonk.db.profile
	for i = 1, #bars do
		local bar = bars[i]
		if bar._auraDirty then
			bar:ApplySettings(profile.bars[bar.id])
			bar:Position()
			bar:Update()
		end
	end
end)

-- The container only hears about aura changes: a new target, or the same one changing side, needs a push.
local watch = CreateFrame("Frame")
watch:RegisterEvent("PLAYER_TARGET_CHANGED")
watch:RegisterUnitEvent("UNIT_FACTION", "target")
watch:RegisterUnitEvent("UNIT_FLAGS", "target")
watch:SetScript("OnEvent", function()
	local bars = Chonk.BarFactory.bars
	for i = 1, #bars do
		local pool = pools[bars[i].id]
		if pool and pool.unit == "target" then
			syncFilter(pool)
			pool.ac:UpdateAllAuras()
		end
	end
end)
