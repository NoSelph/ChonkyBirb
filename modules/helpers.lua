local ADDON, Chonk = ...

-- Shared readers and pixel math. IsUsableNumber before doing math on anything the game hands back.

local issecretvalue = issecretvalue

local H = {}
Chonk.Helpers = H

-- Forever keeps combo points on the target: the player's power holds the old count across a target swap.
function H.ComboPoints()
	if Chonk.isForever then return GetComboPoints("player", "target") end
	return UnitPower("player", Enum.PowerType.ComboPoints, false)
end

-- Forever: the engine's percent/missing readers only see the player's power, not the combo points sitting on the target.
-- Those are never secret, so plain math does the job.
local function targetCombo(powerType)
	if not (Chonk.isForever and powerType == Enum.PowerType.ComboPoints) then return end
	local cur, max = H.ComboPoints(), UnitPowerMax("player", powerType, false)
	if max > 0 then return cur, max end
end

function H.PowerPercent(powerType, curve)
	local cur, max = targetCombo(powerType)
	if cur then return curve:Evaluate(cur / max) end
	return UnitPowerPercent("player", powerType, false, curve)
end

function H.PowerMissing(powerType)
	local cur, max = targetCombo(powerType)
	if cur then return max - cur end
	return UnitPowerMissing("player", powerType, false)
end

-- Accepts a spell ID, name, or chat link (SpellIdentifier); name lookups need the spell in the spellbook.
function H.ResolveSpell(identifier)
	if not identifier then return end
	local info = C_Spell.GetSpellInfo(identifier)
	if info then return info.spellID, info.name, info.iconID end
end

-- Works with an id or a raw name/link. An unlearned name can't resolve, so it counts as not known until the talent shows up.
function H.IsSpellIdentifierKnown(identifier)
	local id = tonumber(identifier) or H.ResolveSpell(identifier)
	if not id then return false end
	return C_SpellBook.IsSpellKnown(id)
end

-- value is a scalar identifier or a list of them.
function H.IsAnySpellKnown(value)
	if type(value) ~= "table" then return H.IsSpellIdentifierKnown(value) end
	for i = 1, #value do
		if H.IsSpellIdentifierKnown(value[i]) then return true end
	end
	return false
end

-- Spell cost for one power type; the API already returns display units (Astral Power 40, not 400).
function H.SpellPowerCost(identifier, powerType)
	if not powerType then return end
	local id = tonumber(identifier) or H.ResolveSpell(identifier)
	if not id then return end
	local costs = C_Spell.GetSpellPowerCost(id)
	if not costs then return end
	for i = 1, #costs do
		local c = costs[i]
		if c.type == powerType then
			if (c.cost or 0) > 0 then return c.cost end
			if (c.minCost or 0) > 0 then return c.minCost end
			-- costPerSec/costPercent are percentages of base max: no flat value to place a tick at.
		end
	end
end

function H.AreAllSpellsKnown(value)
	if type(value) ~= "table" then return H.IsSpellIdentifierKnown(value) end
	for i = 1, #value do
		if not H.IsSpellIdentifierKnown(value[i]) then return false end
	end
	return #value > 0
end

-- One physical pixel in a region's units (768-unit virtual screen / effective scale).
function H.PixelBase(region)
	local _, ph = GetPhysicalScreenSize()
	return 768 / ph / region:GetEffectiveScale()
end

-- Nearest whole-pixel multiple, at least one pixel (sizes/thicknesses).
function H.Snap(value, px)
	local n = math.floor(value / px + 0.5)
	if n < 1 then n = 1 end
	return n * px
end

-- Same but unclamped (coordinates can be zero or negative).
function H.SnapCoord(value, px)
	return math.floor(value / px + 0.5) * px
end

function H.IsUsableNumber(v)
	return v ~= nil and not issecretvalue(v)
end

-- True only for a genuine nil: checks issecretvalue first so we never compare a secret to nil.
function H.IsNil(v)
	return (not issecretvalue(v)) and v == nil
end

function H.PlayerClassID()
	local _, _, classID = UnitClass("player")
	return classID
end

function H.PlayerSpecIndex()
	return C_SpecializationInfo.GetSpecialization()
end
