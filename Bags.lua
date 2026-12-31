-- Hoard Value: bags value in the game's own bag window
-- What the items in your bags are worth, on the left of the money row at the
-- bottom of the backpack (or the combined bag). Hover for this character's
-- totals, click to open the window. Bag addons that replace the game's bags
-- never show that money row, so nothing shows there.

local ADDON_NAME, ns = ...
local format = string.format

local LEFT_INSET = 6          -- from the left end of the money row
local CLASSIC_LEFT_INSET = 14 -- from the left edge of the classic backpack
local GAP = 6                 -- kept clear between our text and your gold
local TOKEN_GAP = 10          -- kept clear between tracked currencies and our text
local MAX_CONTAINER_FRAMES = 20

-- The addon's own pouch icon (white, in Media), sized to the text and tinted.
local BAG_ICON = format("|TInterface\\AddOns\\%s\\Media\\bag:0:0:0:0:64:64:0:64:0:64:230:215:180|t", ADDON_NAME)

local labels = {}        -- money frame -> our button on it
local watchedTokens = {} -- token frames already hooked
local report             -- this character's report, until data, prices or settings change

local function charReport()
	report = report or ns.BuildReport("char")
	return report
end

-- Left edge of the coins the money row shows, or nil when it can't be told.
local function coinsLeft(moneyFrame)
	local name = moneyFrame:GetName() or ""
	local left
	for _, key in ipairs({ "GoldButton", "SilverButton", "CopperButton" }) do
		local coin = moneyFrame[key] or _G[name .. key]
		local x = coin and coin:IsShown() and coin:GetLeft()
		if x and (not left or x < left) then left = x end
	end
	return left
end

-- Region bounds converted into `moneyScale` coordinates.
local function scaledBounds(region, moneyScale)
	local left, right, top, bottom = region:GetLeft(), region:GetRight(), region:GetTop(), region:GetBottom()
	if not (left and right and top and bottom) then return end
	local scale = region.GetEffectiveScale and region:GetEffectiveScale()
	if scale and moneyScale and scale ~= moneyScale and moneyScale > 0 then
		local ratio = scale / moneyScale
		left, right, top, bottom = left * ratio, right * ratio, top * ratio, bottom * ratio
	end
	return left, right, top, bottom
end

local function overlapsBand(top, bottom, mTop, mBottom)
	return top > mBottom + 1 and bottom < mTop - 1
end

-- Rightmost edge of visible content (tokens, icons, "..." overflow) inside `frame`
-- that overlaps the money row and sits strictly left of `maxRight`.
local function measureLeftContent(frame, mTop, mBottom, mHeight, maxRight, moneyScale, exclude, depth)
	if not frame or exclude[frame] or not frame:IsVisible() then return nil end
	if frame.ShouldShow and not frame:ShouldShow() then return nil end
	local left, right, top, bottom = scaledBounds(frame, moneyScale)
	if not left or not overlapsBand(top, bottom, mTop, mBottom) then return nil end
	-- Skip tall container backdrops / NineSlice frames that wrap the whole bag.
	if (top - bottom) > mHeight * 2.5 then return nil end
	if left >= maxRight then return nil end

	local best
	local function note(x)
		if x and x < maxRight and (not best or x > best) then best = x end
	end

	if depth < 3 then
		if type(frame.Tokens) == "table" then
			for _, token in ipairs(frame.Tokens) do
				note(measureLeftContent(token, mTop, mBottom, mHeight, maxRight, moneyScale, exclude, depth + 1))
			end
		end
		if frame.GetChildren then
			local children = { frame:GetChildren() }
			for _, child in ipairs(children) do
				note(measureLeftContent(child, mTop, mBottom, mHeight, maxRight, moneyScale, exclude, depth + 1))
			end
		end
	end

	if frame.GetRegions then
		local regions = { frame:GetRegions() }
		for _, region in ipairs(regions) do
			if region:IsVisible() then
				local rl, rr, rt, rb = scaledBounds(region, moneyScale)
				if rl and overlapsBand(rt, rb, mTop, mBottom) and rl < maxRight then
					local kind = region.GetObjectType and region:GetObjectType()
					if kind == "FontString" then
						local text = region.GetText and region:GetText()
						if text and text ~= "" then
							if rr < maxRight then
								note(rr)
							elseif region.GetStringWidth then
								local sw = region:GetStringWidth()
								local scale = region.GetEffectiveScale and region:GetEffectiveScale()
								if scale and moneyScale and scale ~= moneyScale and moneyScale > 0 then
									sw = sw * (scale / moneyScale)
								end
								if sw and sw > 0 then note(rl + sw) end
							end
						end
					elseif kind == "Texture" then
						-- Measure compact icons/indicators ("..."), not borders/backgrounds.
						local layer = region.GetDrawLayer and region:GetDrawLayer()
						if layer ~= "BACKGROUND" and layer ~= "BORDER" then
							local w, h = rr - rl, rt - rb
							if w > 0 and w <= mHeight * 2.5 and h > 0 and h <= mHeight * 2.5 then
								note(rr)
							end
						end
					end
				end
			end
		end
	end

	if best then return best end
	-- Leaf button/frame with no measured regions (only if not a token bar with zero visible tokens).
	if type(frame.Tokens) ~= "table" and right < maxRight then return right end
	return nil
end

-- Rightmost edge of tracked currencies (or any other left-side element) sharing
-- the same row as `moneyFrame`, in `moneyFrame`'s coordinate space.
local function leftObstacleRight(moneyFrame, label, coins)
	local mLeft, mRight, mTop, mBottom = moneyFrame:GetLeft(), moneyFrame:GetRight(), moneyFrame:GetTop(), moneyFrame:GetBottom()
	if not (mLeft and mRight and mTop and mBottom) then return nil end
	local mHeight = math.max(mTop - mBottom, 12)
	local maxRight = (coins or mRight) - 2
	if maxRight <= mLeft then return nil end
	local moneyScale = moneyFrame.GetEffectiveScale and moneyFrame:GetEffectiveScale() or 1

	local name = moneyFrame:GetName() or ""
	local exclude = { [label] = true }
	for _, key in ipairs({ "GoldButton", "SilverButton", "CopperButton", "Border", "NineSlice", "Background", "Bg" }) do
		local child = moneyFrame[key] or _G[name .. key]
		if child then exclude[child] = true end
	end

	local best
	local function scan(frame)
		local r = measureLeftContent(frame, mTop, mBottom, mHeight, maxRight, moneyScale, exclude, 0)
		if r and (not best or r > best) then best = r end
	end

	local container = moneyFrame:GetParent()
	scan(_G.BackpackTokenFrame)
	if container then
		if container.TokenFrame then scan(container.TokenFrame) end
		if container.GetChildren then
			for _, sibling in ipairs({ container:GetChildren() }) do
				if sibling ~= moneyFrame then scan(sibling) end
			end
		end
	end
	if moneyFrame.TokenFrame then scan(moneyFrame.TokenFrame) end
	if moneyFrame.GetChildren then
		for _, child in ipairs({ moneyFrame:GetChildren() }) do
			scan(child)
		end
	end
	return best
end

local function place(label, moneyFrame, obstacle)
	label:ClearAllPoints()
	local mLeft = moneyFrame:GetLeft()
	if obstacle and mLeft then
		local offset = math.max(LEFT_INSET, obstacle - mLeft + TOKEN_GAP)
		label:SetPoint("LEFT", moneyFrame, "LEFT", offset, 0)
	elseif ns.MODERN_UI then
		-- The money row spans the bag's width.
		label:SetPoint("LEFT", moneyFrame, "LEFT", LEFT_INSET, 0)
	else
		-- The money row hugs the coins on the right, so line up with it from the
		-- bag's left edge instead.
		local container = moneyFrame:GetParent()
		local top, containerTop = moneyFrame:GetTop(), container:GetTop()
		if top and containerTop then
			label:SetPoint("TOPLEFT", container, "TOPLEFT", CLASSIC_LEFT_INSET, top - containerTop)
		else
			label:SetPoint("RIGHT", moneyFrame, "LEFT", -GAP, 0)
		end
	end
end

local function update(label)
	local moneyFrame = label:GetParent()
	if not ns.db.bagValue then
		label:Hide()
		return
	end
	label:Show()
	if not moneyFrame:IsVisible() then return end

	local coins = coinsLeft(moneyFrame)
	local obstacle = leftObstacleRight(moneyFrame, label, coins)
	local fullText = BAG_ICON .. " " .. ns.Money(charReport().sections.bags)

	label.text:SetText(fullText)
	local fullWidth = label.text:GetStringWidth()
	label:SetSize(fullWidth, math.max(moneyFrame:GetHeight(), 12))
	place(label, moneyFrame, obstacle)

	-- With tracked currencies and/or a lot of gold there may not be room for the
	-- full amount: shrink to just the pouch icon, or hide if even that won't fit.
	local mLeft = moneyFrame:GetLeft()
	local startX = label:GetLeft()
		or (mLeft and (obstacle and math.max(mLeft + LEFT_INSET, obstacle + TOKEN_GAP) or mLeft + LEFT_INSET))
	local right = label:GetRight() or (startX and startX + fullWidth)
	if right and coins and right > coins - GAP then
		label.text:SetText(BAG_ICON)
		local iconWidth = label.text:GetStringWidth()
		label:SetWidth(iconWidth)
		if startX and startX + iconWidth > coins - GAP then
			label:Hide()
		end
	end
end

local function showTooltip(label)
	local r = charReport()
	GameTooltip:SetOwner(label, "ANCHOR_TOPLEFT")
	GameTooltip:SetText("Hoard Value")
	GameTooltip:AddDoubleLine("Items in your bags", ns.Money(r.sections.bags), 1, 1, 1, 1, 1, 1)
	GameTooltip:AddDoubleLine(ns.PlayerName() .. ", everything", ns.Money(r.total), 1, 1, 1, 1, 1, 1)
	GameTooltip:AddLine(" ")
	GameTooltip:AddLine("Click to open, right-click for options", 0.6, 0.6, 0.6)
	GameTooltip:Show()
end

local function createLabel(moneyFrame)
	local label = CreateFrame("Button", nil, moneyFrame)
	label:SetFrameLevel(moneyFrame:GetFrameLevel() + 5)
	label:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	label.text = label:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	label.text:SetPoint("LEFT")
	label:SetScript("OnEnter", showTooltip)
	label:SetScript("OnLeave", GameTooltip_Hide)
	label:SetScript("OnClick", function(_, mouseButton)
		if mouseButton == "RightButton" then ns.OpenOptions() else ns.ToggleWindow() end
	end)
	return label
end

local function updateAll()
	for _, label in pairs(labels) do update(label) end
end

-- The game shows the money row and then moves it, and it redraws your gold
-- after we hear about it, so wait a moment before measuring.
local refresh = ns.Debounce(0.05, updateAll)

local function watchTokens(tokenFrame)
	if not tokenFrame or watchedTokens[tokenFrame] then return end
	watchedTokens[tokenFrame] = true
	if tokenFrame.HookScript then
		tokenFrame:HookScript("OnShow", refresh)
		tokenFrame:HookScript("OnHide", refresh)
		tokenFrame:HookScript("OnSizeChanged", refresh)
	end
	if hooksecurefunc and type(tokenFrame.Update) == "function" then
		hooksecurefunc(tokenFrame, "Update", refresh)
	end
end

local function watch(moneyFrame)
	if not moneyFrame or labels[moneyFrame] then return end
	labels[moneyFrame] = createLabel(moneyFrame)
	moneyFrame:HookScript("OnShow", refresh)
	moneyFrame:HookScript("OnSizeChanged", refresh)
	local container = moneyFrame:GetParent()
	watchTokens(container and container.TokenFrame)
	watchTokens(moneyFrame.TokenFrame)
	if moneyFrame:IsVisible() then refresh() end
end

ns.On("PLAYER_LOGIN", function()
	for i = 1, MAX_CONTAINER_FRAMES do
		local container = _G["ContainerFrame" .. i]
		watch(container and container.MoneyFrame or _G["ContainerFrame" .. i .. "MoneyFrame"])
	end
	local combined = _G.ContainerFrameCombinedBags
	watch(combined and combined.MoneyFrame)
	watchTokens(_G.BackpackTokenFrame)
	if hooksecurefunc and type(_G.BackpackTokenFrame_Update) == "function" then
		hooksecurefunc("BackpackTokenFrame_Update", refresh)
	end
end)

ns.On("CURRENCY_DISPLAY_UPDATE", refresh)

local function changed()
	report = nil
	refresh()
end

ns.Listen("DataChanged", changed)
ns.Listen("ItemInfoLoaded", changed)
ns.Listen("SettingChanged", changed)
ns.Listen("PricesChanged", changed)
