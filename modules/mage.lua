local ADDON, Chonk = ...

local D = Chonk.BarDefs
local C = Chonk.BarColors
local PT = Enum.PowerType

-- Mage: Mana everywhere, Arcane Charges (pips) and Arcane Salvo stacks for Arcane.
Chonk.Registry[8] = {
	[1] = {
		D.power("mana", "Mana", PT.Mana, C.mana),
		D.seg("arcaneCharges", "Arcane Charges", PT.ArcaneCharges, C.arcane, 4),
		D.aura("arcaneSalvo", "Arcane Salvo", 1242974, C.arcaneSalvo, { mode = "pips", text = "[cur]" }),
		D.health(),
	},
	[2] = { D.power("mana", "Mana", PT.Mana, C.mana), D.health() },
	[3] = { D.power("mana", "Mana", PT.Mana, C.mana), D.health() },
}

-- Cast-time Arcane Charge generation.
Chonk.CastGen[30451] = { pt = PT.ArcaneCharges, amount = 1 }   -- Arcane Blast

-- Forever: Mana, plus an aura bar for Arcane Blast stacks.
if Chonk.isForever then
	Chonk.Registry[8] = {
		[1] = {
			D.power("mana", "Mana", PT.Mana, C.mana),
			D.aura("arcaneBlast", "Arcane Blast", 400573, C.arcane,
				{ mode = "pips", text = "[cur]", visibility = { mode = "auto" }, max = 4 }),
			D.health(),
		},
	}
end
