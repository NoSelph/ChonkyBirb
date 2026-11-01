local ADDON, Chonk = ...

-- Heal prediction segments on the health bar: heal absorbs, incoming heals, damage absorbs.

local H = Chonk.Helpers
local LSM = LibStub("LibSharedMedia-3.0")
local DEFAULT_TEXTURE = [[Interface\AddOns\ChonkyBirb\media\textures\CHONKFlat.tga]]

local ResourceBar = Chonk.ResourceBar

local TRANSPARENT = { 0, 0, 0, 0 }

-- Chain order off the health edge. rank = stacking when layers overlap, heal absorbs on top.
local LAYERS = {
	{ key = "healAbsorb", getter = "GetTotalHealAbsorbs",   rank = 3 },
	{ key = "incHeal",    getter = "GetTotalIncomingHeals", rank = 2 },
	{ key = "dmgAbsorb",  getter = "GetTotalDamageAbsorbs", rank = 1 },
}

local ALIGN = { START = 0, CENTER = 0.5, END = 1 }

-- Fill axis per direction: START is where the fill begins, END where it stops.
local AXIS = {
	right = { vertical = false, startEdge = "LEFT",   endEdge = "RIGHT"  },
	left  = { vertical = false, startEdge = "RIGHT",  endEdge = "LEFT"   },
	up    = { vertical = true,  startEdge = "BOTTOM", endEdge = "TOP"    },
	down  = { vertical = true,  startEdge = "TOP",    endEdge = "BOTTOM" },
}

-- Anchor corner on a fill-axis edge: top corners on a horizontal bar, left corners on a vertical one.
local function corner(ax, edge)
	if ax.vertical then return edge .. "LEFT" end
	return "TOP" .. edge
end

-- Offset that shifts a region by d across the fill axis (down on a horizontal bar, right on a vertical one).
local function across(ax, d)
	if ax.vertical then return d, 0 end
	return 0, -d
end

-- Offset that pulls a region inward by d from the given edge.
local function inward(edge, d)
	if edge == "LEFT" then return d, 0 end
	if edge == "RIGHT" then return -d, 0 end
	if edge == "TOP" then return 0, -d end
	return 0, d
end

-- bar's barEdge sits on ref's refEdge. o* = band offsets across the axis, plain config numbers.
local function attach(bar, ax, barEdge, ref, refEdge, oBar, oRef)
	local dx, dy = across(ax, oBar - oRef)
	bar:ClearAllPoints()
	bar:SetPoint(corner(ax, barEdge), ref, corner(ax, refEdge), dx, dy)
end

-- bar's edge sits on the container's inner edge (inside the border), shifted to its band.
-- overshoot pushes it that far past the edge, for a clip to take back.
local function attachInner(bar, ax, edge, c, inset, oBar, overshoot)
	local dx, dy = across(ax, inset + oBar)
	local ix, iy = inward(edge, inset - (overshoot or 0))
	bar:ClearAllPoints()
	bar:SetPoint(corner(ax, edge), c, corner(ax, edge), dx + ix, dy + iy)
end

-- Band-sized clip over the inner area, stretched past the END edge by extra for the outside limit.
-- Both corners anchor to the container so the clip ends exactly on the border, no size rounding.
local function layoutForwardClip(clip, c, ax, inset, o, t, cross, extra)
	local far = cross - o - t
	clip:ClearAllPoints()
	if ax.vertical then
		local top = (ax.endEdge == "TOP") and extra or 0
		clip:SetPoint("TOPLEFT", c, "TOPLEFT", inset + o, -inset + top)
		clip:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", -(inset + far), inset - (extra - top))
	else
		local left = (ax.endEdge == "LEFT") and extra or 0
		clip:SetPoint("TOPLEFT", c, "TOPLEFT", inset - left, -(inset + o))
		clip:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", -inset + (extra - left), inset + far)
	end
end

-- Band-sized clip over the current health fill.
local function layoutHealthClip(clip, healthTex, ax, o, t, cross)
	local far = cross - o - t
	clip:ClearAllPoints()
	if ax.vertical then
		clip:SetPoint("TOPLEFT", healthTex, "TOPLEFT", o, 0)
		clip:SetPoint("BOTTOMRIGHT", healthTex, "BOTTOMRIGHT", -far, 0)
	else
		clip:SetPoint("TOPLEFT", healthTex, "TOPLEFT", 0, -o)
		clip:SetPoint("BOTTOMRIGHT", healthTex, "BOTTOMRIGHT", 0, far)
	end
end

-- Twins get two clips: the inner area with exact pixel edges, and inside it the one that follows the health fill.
local function createLayer(container)
	local fwdClip = CreateFrame("Frame", nil, container)
	fwdClip:SetClipsChildren(true)
	local revOuter = CreateFrame("Frame", nil, container)
	revOuter:SetClipsChildren(true)
	local revClip = CreateFrame("Frame", nil, revOuter)
	revClip:SetClipsChildren(true)
	return {
		fwdClip = fwdClip, fwd = CreateFrame("StatusBar", nil, fwdClip),
		revOuter = revOuter, revClip = revClip, rev = CreateFrame("StatusBar", nil, revClip),
	}
end

local function style(sb, ax, len, t, tex, col, level, reverse)
	if ax.vertical then sb:SetSize(t, len) else sb:SetSize(len, t) end
	sb:SetStatusBarTexture(tex)
	sb:SetOrientation(ax.vertical and "VERTICAL" or "HORIZONTAL")
	sb:SetReverseFill(reverse)
	sb:SetStatusBarColor(col[1], col[2], col[3], col[4] or 1)
	sb:SetFrameLevel(level)
	sb:Show()
end

-- Every segment is a full-size StatusBar doing its own (amount / max) sizing, the anchors do the stacking.
-- Forward chain: each segment starts where the previous one ends, the first one at the health edge.
-- Folded chain: a reverse-fill twin per chained segment, clipped to the current health, so only what spills past the bar shows.
function ResourceBar:LayoutHealPrediction()
	if self.desc.source ~= "health" then return end
	local cfg = self.cfg
	local c = self.container
	local inset = self.inset or 0
	local px = H.PixelBase(c)
	local dir = cfg.fillDirection or "right"
	local ax = AXIS[dir] or AXIS.right
	local mainReverse = (dir == "left" or dir == "down")
	local tex = LSM:Fetch("statusbar", cfg.texture) or DEFAULT_TEXTURE
	-- Same snapped size as the container, otherwise the segments miss its inner edge by a sub-pixel.
	local width, height = H.Snap(cfg.width, px), H.Snap(cfg.height, px)
	local innerW, innerH = math.max(width - inset * 2, 1), math.max(height - inset * 2, 1)
	local len = ax.vertical and innerH or innerW
	local cross = ax.vertical and innerW or innerH
	local healthTex = self.bar:GetStatusBarTexture()
	local baseLevel = self.bar:GetFrameLevel() + 1

	if not self.healCalc then self.healCalc = CreateUnitHealPredictionCalculator() end
	local layers = self.predLayers
	if not layers then layers = {}; self.predLayers = layers end
	local active = {}
	self.predActive = active

	local fwdRef, fwdO = healthTex, 0
	local revRef, revO = nil, 0
	local hp = cfg.healPrediction

	for i = 1, #LAYERS do
		local def = LAYERS[i]
		local lcfg = hp and hp[def.key]
		local lay = layers[def.key]
		if not lay then lay = createLayer(c); layers[def.key] = lay end
		local fwd, rev = lay.fwd, lay.rev
		lay.fwdClip:Hide()
		lay.revOuter:Hide()

		if lcfg and lcfg.enabled then
			local mode = lcfg.anchorMode or "healthBar"
			local t = H.Snap(cross * (lcfg.barSize or 1), px)
			if t > cross then t = cross end
			local o = H.SnapCoord((cross - t) * (ALIGN[lcfg.barAlign or "CENTER"] or 0.5), px)
			local col = lcfg.color or { 1, 1, 1, 0.6 }
			local level = baseLevel + def.rank
			local feed = { getter = def.getter }
			active[#active + 1] = feed

			if mode == "overlay" then
				lay.revOuter:SetFrameLevel(level)
				layoutForwardClip(lay.revOuter, c, ax, inset, o, t, cross, 0)
				lay.revOuter:Show()
				lay.revClip:SetFrameLevel(level)
				layoutHealthClip(lay.revClip, healthTex, ax, o, t, cross)
				lay.revClip:Show()
				style(rev, ax, len, t, tex, col, level, not mainReverse)
				attach(rev, ax, ax.endEdge, healthTex, ax.endEdge, o, 0)
				feed[1] = rev
			elseif mode == "frame" then
				lay.fwdClip:SetFrameLevel(level)
				layoutForwardClip(lay.fwdClip, c, ax, inset, o, t, cross, 0)
				lay.fwdClip:Show()
				local fromEnd = (lcfg.frameEdge or "END") == "END"
				style(fwd, ax, len, t, tex, col, level, fromEnd ~= mainReverse)
				attachInner(fwd, ax, fromEnd and ax.endEdge or ax.startEdge, c, inset, o, fromEnd and px or 0)
				feed[1] = fwd
			else
				local overflow = (mode == "healthBarOverflow")
				local extra = overflow and 0 or math.max(((lcfg.cap or 1) - 1) * len, 0)
				lay.fwdClip:SetFrameLevel(level)
				layoutForwardClip(lay.fwdClip, c, ax, inset, o, t, cross, extra)
				lay.fwdClip:Show()
				style(fwd, ax, len, t, tex, col, level, mainReverse)
				attach(fwd, ax, ax.startEdge, fwdRef, ax.endEdge, o, fwdO)
				fwdRef, fwdO = fwd:GetStatusBarTexture(), o
				feed[1] = fwd

				-- The twin stays in the folded chain even when it isn't drawn, later overflows anchor to it.
				lay.revOuter:SetFrameLevel(level)
				layoutForwardClip(lay.revOuter, c, ax, inset, o, t, cross, 0)
				lay.revOuter:Show()
				lay.revClip:SetFrameLevel(level)
				layoutHealthClip(lay.revClip, healthTex, ax, o, t, cross)
				lay.revClip:Show()
				style(rev, ax, len, t, tex, overflow and col or TRANSPARENT, level, not mainReverse)
				if revRef then
					attach(rev, ax, ax.endEdge, revRef, ax.startEdge, o, revO)
				else
					-- Starts one pixel past the inner edge and the outer clip cuts it back: anchored right on the edge, a reverse fill left that pixel to the health bar.
					attachInner(rev, ax, ax.endEdge, c, inset, o, px)
				end
				revRef, revO = rev:GetStatusBarTexture(), o
				feed[2] = rev
			end
		end
	end
end

-- Amounts and max come out secret and go straight into the StatusBars.
function ResourceBar:UpdateHealPrediction()
	local calc, active = self.healCalc, self.predActive
	if not (calc and active) then return end
	if not pcall(UnitGetDetailedHealPrediction, "player", nil, calc) then return end
	local max = calc:GetMaximumHealth()
	for i = 1, #active do
		local feed = active[i]
		local amount = calc[feed.getter](calc)
		for j = 1, #feed do
			feed[j]:SetMinMaxValues(0, max)
			feed[j]:SetValue(amount)
		end
	end
end
