local ADDON, Chonk = ...

-- Shared registry infrastructure; the class files (warrior.lua .. evoker.lua) fill these tables.

local L = LibStub("AceLocale-3.0"):GetLocale("ChonkyBirb")

Chonk.Registry = {}   -- [classID][specIndex] = ordered bar descriptor list (Forever: always spec 1)
Chonk.Sources = {}    -- [source] = function(bar) -> cur, max (bespoke resource readers)
Chonk.CastGen = {}    -- [spellID] = { pt, amount | bySpec } (cast-time generation, display units)

Chonk.BarColors = {
	mana        = { 0.16, 0.31, 0.54 },   -- #29508A
	rage        = { 0.44, 0.04, 0.06 },   -- #710B10
	energy      = { 0.54, 0.50, 0.16 },   -- #8A8029
	focus       = { 0.69, 0.43, 0.20 },   -- #B06E34
	runicPower  = { 0.16, 0.49, 0.54 },   -- #297D8A
	runes       = { 0.48, 0.15, 0.20 },   -- #7A2634
	astral      = { 0.26, 0.37, 0.54 },   -- #425E8A
	soulShards  = { 0.38, 0.34, 0.48 },   -- #60567A
	holyPower   = { 0.79, 0.75, 0.46 },   -- #C9BE75
	chi         = { 0.31, 0.54, 0.49 },   -- #4F8A7C
	insanity    = { 0.30, 0.12, 0.48 },   -- #4C1F7A
	maelstrom   = { 0.12, 0.33, 0.54 },   -- #1F548A
	fury        = { 0.44, 0.18, 0.54 },   -- #702E8A
	combo       = { 0.82, 0.61, 0.29 },   -- #D29B4B
	arcane      = { 0.21, 0.21, 0.54 },   -- #36368A
	essence     = { 0.22, 0.46, 0.46 },   -- #377575
	health      = { 0.46, 0.57, 0.12 },   -- #76911E
	stagger     = { 0.34, 0.45, 0.30 },   -- #56734D
	soulFrag    = { 0.33, 0.19, 0.43 },   -- #54306E
	arcaneSalvo = { 0.56, 0.27, 0.66 },   -- #8F45A8
	auraDefault = { 0.30, 0.50, 0.55 },   -- #4D808C
}

-- Descriptor builders (pure data).
local Defs = {}
Chonk.BarDefs = Defs

function Defs.power(id, labelKey, pt, color, vis)
	return { id = id, label = L[labelKey], source = "power", powerType = pt, kind = "power", defaultColor = color, defaultVisibility = vis }
end

function Defs.seg(id, labelKey, pt, color, maxNodes, vis)
	return { id = id, label = L[labelKey], source = "power", powerType = pt, kind = "segmented", maxNodes = maxNodes, defaultColor = color, defaultVisibility = vis }
end

function Defs.health()
	return { id = "health", label = L["Health"], source = "health", kind = "power", defaultColor = Chonk.BarColors.health }
end

-- Built-in aura stack bar. opts: mode ("bar" | "pips"), text (first text field), visibility; all one-time seeds.
-- opts.max = the stack cap to use when the game won't give one.
function Defs.aura(id, labelKey, spellID, color, opts)
	opts = opts or {}
	return { id = id, label = L[labelKey], source = "aurabar", auraSpellID = spellID, kind = "power", defaultColor = color,
		defaultMode = opts.mode, defaultText = opts.text or "[curmax]", defaultVisibility = opts.visibility, auraMax = opts.max }
end

-- Aura bars come out as fresh copies: the kind follows the profile's display mode, the label the game's spell name.
-- The mode is seeded here rather than in the bar factory because the kind must be right on the very first build.
local function resolveAura(desc, cfg)
	local copy = {}
	for k, v in pairs(desc) do copy[k] = v end
	if cfg and desc.defaultMode and not cfg.position._seeded then
		cfg.aura.mode = desc.defaultMode
	end
	local mode = cfg and cfg.aura and cfg.aura.mode
	copy.kind = (mode == "pips") and "segmented" or "power"
	local _, name = Chonk.Helpers.ResolveSpell(desc.auraSpellID)
	if name then copy.label = name end
	return copy
end

-- Registry list for the spec, plus the player-made aura bars that belong to it.
function Chonk:GetBarsForSpec(classID, specIndex)
	local byClass = classID and self.Registry[classID]
	local list = (byClass and specIndex and byClass[specIndex]) or { Defs.health() }
	local profile = self.db and self.db.profile

	local out = {}
	for i = 1, #list do
		local d = list[i]
		if d.source == "aurabar" then d = resolveAura(d, profile and profile.bars[d.id]) end
		out[i] = d
	end

	local custom = profile and profile.auraBars
	if custom then
		local keys = {}
		for key in pairs(custom) do keys[#keys + 1] = key end
		table.sort(keys)
		for _, key in ipairs(keys) do
			local e = custom[key]
			if (not e.class or e.class == classID) and (not e.spec or e.spec == specIndex) then
				local d = resolveAura({
					id = key, label = e.label or tostring(e.spellID), source = "aurabar", auraSpellID = e.spellID, auraUnit = e.unit,
					defaultColor = Chonk.BarColors.auraDefault, defaultMode = "pips", defaultText = "[curmax]", custom = true,
				}, profile.bars[key])
				if e.name and e.name ~= "" then   -- player-given name wins over the spell name
					d.label = e.name
					d.named = true
				end
				out[#out + 1] = d
			end
		end
	end
	return out
end

function Chonk:IsAuraBar(barId)
	local H = self.Helpers
	local descs = self:GetBarsForSpec(H.PlayerClassID(), H.PlayerSpecIndex())
	for i = 1, #descs do
		if descs[i].id == barId then return descs[i].source == "aurabar" end
	end
	return false
end
