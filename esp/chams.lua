local cloneref  = type(cloneref) == "function" and cloneref or function(obj) return obj end
local globalEnv = type(getgenv) == "function" and getgenv() or _G
local util      = globalEnv.limbExtenderData.util

-- Services
local CoreGui   = cloneref(game:GetService("CoreGui"))
local Players   = cloneref(game:GetService("Players"))
local Workspace = cloneref(game:GetService("Workspace"))

-- Modules
local Chams = {}

-- Constants / Config
local MAX_ACTIVE_HIGHLIGHTS = 240
local MAX_POOL_SIZE         = 64
local BUDGET_POLL_INTERVAL  = 0.15
local BUDGET_MIN_STEP_DT    = 0.08
local SCREEN_MARGIN_FRAC    = 0.15

local DEFAULT_KEYS = { "FillColor", "OutlineColor", "FillTransparency", "OutlineTransparency" }

local KNOWN_HIGHLIGHT_PROPS = {
	FillColor           = true,
	OutlineColor        = true,
	FillTransparency    = true,
	OutlineTransparency = true,
	DepthMode           = true,
	Enabled             = true,
	Adornee             = true,
}

Chams.VERSION               = "2.5.0"
Chams.MAX_ACTIVE_HIGHLIGHTS = MAX_ACTIVE_HIGHLIGHTS
Chams.Defaults              = {
	FillColor           = Color3.fromRGB(255, 255, 0),
	OutlineColor        = Color3.new(1, 1, 1),
	FillTransparency    = 0.5,
	OutlineTransparency = 0.5,
}

-- State
local cachedContainer      = nil
local activeHighlights     = {}
local entryList            = {}
local entryCount           = 0
local inBudgetList         = {}
local inBudgetCount        = 0
local highlightShadow      = setmetatable({}, { __mode = "ks" })
local orderCounter         = 0
local totalWantedCount     = 0
local activeHighlightCount = 0
local budgetTickerToken    = nil
local externalTicker       = false
local externalWakeFn       = nil
local lastBudgetStepClock  = -1
local originProvider       = nil

local scratchTopDatas      = {}
local scratchTopDists      = {}
local scratchTopTiers      = {}
local scratchRelease       = {}
local scratchRemoveTargets = {}
local highlightPool        = {}
local poolCount            = 0

-- Helper Functions
local function getHighlightContainer()
	if cachedContainer and cachedContainer.Parent ~= nil then
		return cachedContainer
	end
	cachedContainer = CoreGui
	return CoreGui
end

local function parentHighlightSafe(highlight)
	local container = getHighlightContainer()
	local ok = pcall(function()
		highlight.Parent = container
	end)
	if ok and highlight.Parent == container then
		return true
	end
	local lp = Players.LocalPlayer
	local pg = lp and lp:FindFirstChildOfClass("PlayerGui")
	if pg then
		local okPg = pcall(function()
			highlight.Parent = pg
		end)
		if okPg and highlight.Parent == pg then
			cachedContainer = pg
			return true
		end
	end
	return false
end

local function rawSetHighlightProp(highlight, prop, value)
	if highlight[prop] ~= value then
		highlight[prop] = value
	end
end

local function setHighlightPropCached(highlight, shadow, prop, value)
	if shadow[prop] == value then return end
	if KNOWN_HIGHLIGHT_PROPS[prop] then
		highlight[prop] = value
		shadow[prop]    = value
	else
		local ok = pcall(rawSetHighlightProp, highlight, prop, value)
		if ok then
			shadow[prop] = value
		end
	end
end

local function applyMergedProperties(highlight, properties)
	local shadow = highlightShadow[highlight]
	if not shadow then
		shadow = {}
		highlightShadow[highlight] = shadow
	end

	local defs = Chams.Defaults
	for i = 1, 4 do
		local prop = DEFAULT_KEYS[i]
		local val  = (properties and properties[prop] ~= nil) and properties[prop] or defs[prop]
		setHighlightPropCached(highlight, shadow, prop, val)
	end

	if type(properties) == "table" then
		for prop, val in properties do
			if defs[prop] == nil then
				setHighlightPropCached(highlight, shadow, prop, val)
			end
		end
	end
end

local function applyPartialProperties(highlight, properties)
	if type(properties) ~= "table" then
		return
	end
	local shadow = highlightShadow[highlight]
	if not shadow then
		shadow = {}
		highlightShadow[highlight] = shadow
	end
	for prop, value in properties do
		setHighlightPropCached(highlight, shadow, prop, value)
	end
end

local function nextOrder()
	orderCounter = orderCounter + 1
	return orderCounter
end

local function parkHighlightRaw(hl)
	hl.Enabled = false
	hl.Adornee = nil
	hl.Parent  = nil
end

local function destroyHighlightRaw(hl)
	hl.Enabled = false
	hl.Adornee = nil
	hl.Parent  = nil
	hl:Destroy()
end

local function drainHighlightPool()
	for i = poolCount, 1, -1 do
		local hl = highlightPool[i]
		highlightPool[i] = nil
		if hl then
			highlightShadow[hl] = nil
			pcall(destroyHighlightRaw, hl)
		end
	end
	poolCount = 0
end

local function acquireHighlight(character, properties)
	local highlight = nil
	local shadow    = nil

	while poolCount > 0 do
		local candidate = highlightPool[poolCount]
		highlightPool[poolCount] = nil
		poolCount = poolCount - 1
		if candidate then
			local ok = pcall(function()
				candidate.Enabled = false
				candidate.Adornee = character
			end)
			if ok then
				highlight = candidate
				shadow    = highlightShadow[highlight]
				if not shadow then
					shadow = {}
					highlightShadow[highlight] = shadow
				end
				shadow.Enabled = false
				shadow.Adornee = character
				break
			else
				highlightShadow[candidate] = nil
			end
		end
	end

	if not highlight then
		highlight = Instance.new("Highlight")
		highlight.Enabled = false
		highlight.Adornee = character
		shadow = { Enabled = false, Adornee = character }
		highlightShadow[highlight] = shadow
	end

	applyMergedProperties(highlight, properties)
	if not parentHighlightSafe(highlight) then
		highlightShadow[highlight] = nil
		pcall(destroyHighlightRaw, highlight)
		return nil
	end
	setHighlightPropCached(highlight, shadow, "Enabled", true)

	activeHighlightCount = activeHighlightCount + 1
	return highlight
end

local function releaseHighlight(highlight)
	if not highlight then return end
	if activeHighlightCount > 0 then
		activeHighlightCount = activeHighlightCount - 1
	end
	if poolCount < MAX_POOL_SIZE then
		local ok = pcall(parkHighlightRaw, highlight)
		if ok then
			local shadow = highlightShadow[highlight]
			if shadow then
				shadow.Enabled = false
				shadow.Adornee = nil
			end
			poolCount = poolCount + 1
			highlightPool[poolCount] = highlight
			return
		end
	end
	highlightShadow[highlight] = nil
	pcall(destroyHighlightRaw, highlight)
end

local function getBestSource(sources)
	local best    = nil
	local bestKey = nil
	for key, source in sources do
		if not best
			or source.priority > best.priority
			or (source.priority == best.priority and source.order > best.order) then
			best    = source
			bestKey = key
		end
	end
	return best, bestKey
end

local function resolveModelRootPos(model, data)
	local root = data.cachedRoot
	if root and root.Parent ~= nil and (root.Parent == model or root:IsDescendantOf(model)) then
		return root.Position
	end
	root = util.ResolveCharacterRoot(model, false)
	if root then
		data.cachedRoot = root
		return root.Position
	end
	data.cachedRoot = nil
	local cf = model:GetPivot()
	return cf and cf.Position or nil
end

local function addEntryToList(data)
	if data._idx then return end
	entryCount = entryCount + 1
	entryList[entryCount] = data
	data._idx = entryCount
end

local function removeEntryFromList(data)
	local idx = data._idx
	if not idx then return end
	data._idx = nil
	if idx ~= entryCount then
		local moved = entryList[entryCount]
		entryList[idx] = moved
		moved._idx     = idx
	end
	entryList[entryCount] = nil
	entryCount = entryCount - 1
end

local function setInBudget(data, flag)
	if flag then
		if not data.inBudget then
			data.inBudget = true
			inBudgetCount = inBudgetCount + 1
			inBudgetList[inBudgetCount] = data
			data._budgetIdx = inBudgetCount
		end
	else
		if data.inBudget then
			data.inBudget = false
			local bIdx = data._budgetIdx
			if bIdx then
				data._budgetIdx = nil
				if bIdx ~= inBudgetCount then
					local moved = inBudgetList[inBudgetCount]
					inBudgetList[bIdx] = moved
					moved._budgetIdx   = bIdx
				end
				inBudgetList[inBudgetCount] = nil
				inBudgetCount = inBudgetCount - 1
			end
		end
	end
end

local function syncCharacterHighlightInstance(character, data)
	local best = data.bestSource
	if not best or not data.inBudget or character.Parent == nil or not character:IsDescendantOf(Workspace) then
		if data.highlight then
			releaseHighlight(data.highlight)
			data.highlight     = nil
			data.appliedSource = nil
		end
		return
	end

	local hl = data.highlight
	if not hl or hl.Parent == nil then
		if hl then
			highlightShadow[hl] = nil
			if activeHighlightCount > 0 then
				activeHighlightCount = activeHighlightCount - 1
			end
			pcall(destroyHighlightRaw, hl)
			data.highlight = nil
		end
		if activeHighlightCount >= MAX_ACTIVE_HIGHLIGHTS then
			setInBudget(data, false)
			return
		end
		data.highlight     = acquireHighlight(character, best.props)
		data.appliedSource = best
	else
		local shadow = highlightShadow[hl]
		if not shadow then
			shadow = {}
			highlightShadow[hl] = shadow
		end
		setHighlightPropCached(hl, shadow, "Adornee", character)
		if data.appliedSource ~= best then
			applyMergedProperties(hl, best.props)
			data.appliedSource = best
		end
		setHighlightPropCached(hl, shadow, "Enabled", true)
	end
end

local function stopBudgetTicker()
	budgetTickerToken = nil
end

local function ensureBudgetTicker()
	if externalTicker then
		if externalWakeFn then
			externalWakeFn()
		end
		return
	end
	if budgetTickerToken then return end
	local token = {}
	budgetTickerToken = token
	task.spawn(function()
		while budgetTickerToken == token and totalWantedCount > MAX_ACTIVE_HIGHLIGHTS do
			task.wait(BUDGET_POLL_INTERVAL)
			if budgetTickerToken ~= token or totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS then
				break
			end
			Chams.StepBudget(nil, false)
		end
		if budgetTickerToken == token then
			budgetTickerToken = nil
		end
	end)
end

local function promoteAllWithinCap()
	stopBudgetTicker()
	for i = 1, entryCount do
		local data = entryList[i]
		if data.wanted and not data.inBudget then
			setInBudget(data, true)
			syncCharacterHighlightInstance(data.character, data)
		end
	end
end

local function recomputeVisibility(character)
	local data = activeHighlights[character]
	if not data then return end

	local best, bestKey
	if data.sourceCount == 1 then
		local s = data.singleSource
		if s then
			best    = s
			bestKey = data.singleKey
		end
	else
		best, bestKey = getBestSource(data.sources)
	end

	local wasWanted   = data.wanted
	local wasInBudget = data.inBudget
	local nowWanted   = best ~= nil

	data.bestSource = best
	data.bestKey    = bestKey
	data.wanted     = nowWanted

	if not wasWanted and nowWanted then
		totalWantedCount = totalWantedCount + 1
		if totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS and activeHighlightCount < MAX_ACTIVE_HIGHLIGHTS then
			setInBudget(data, true)
		else
			setInBudget(data, false)
			ensureBudgetTicker()
		end
	elseif wasWanted and not nowWanted then
		if totalWantedCount > 0 then
			totalWantedCount = totalWantedCount - 1
		end
		setInBudget(data, false)
	end

	syncCharacterHighlightInstance(character, data)

	if wasWanted and not nowWanted then
		if totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS then
			promoteAllWithinCap()
		elseif wasInBudget then
			Chams.StepBudget(nil, false)
		end
	elseif not wasWanted and nowWanted and totalWantedCount > MAX_ACTIVE_HIGHLIGHTS then
		Chams.StepBudget(nil, false)
	end
end

local function watchCharacter(character, skipWatch)
	local conns = {}
	if not skipWatch then
		if character.Destroying then
			conns[#conns + 1] = character.Destroying:Connect(function()
				Chams.RemoveAllHighlights(character)
			end)
		end
		conns[#conns + 1] = character.AncestryChanged:Connect(function()
			if not character.Parent or not character:IsDescendantOf(Workspace) then
				Chams.RemoveAllHighlights(character)
			end
		end)
	else
		conns[#conns + 1] = character.AncestryChanged:Connect(function()
			local data = activeHighlights[character]
			if data then
				syncCharacterHighlightInstance(character, data)
			end
		end)
	end
	return conns
end

local function teardownEntry(character, data, deferBudget)
	local wasInBudget = data.inBudget
	if data.wanted and totalWantedCount > 0 then
		totalWantedCount = totalWantedCount - 1
	end
	setInBudget(data, false)
	if data.highlight then
		releaseHighlight(data.highlight)
		data.highlight = nil
	end
	table.clear(data.sources)
	data.sourceCount  = 0
	data.singleSource = nil
	data.singleKey    = nil
	util.DisconnectList(data.connections)
	removeEntryFromList(data)
	activeHighlights[character] = nil

	if not deferBudget then
		if totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS then
			promoteAllWithinCap()
		elseif wasInBudget then
			Chams.StepBudget(nil, false)
		end
	end
	return wasInBudget
end

local function removeHighlightInternal(character, sourceKey, deferBudget)
	local data = activeHighlights[character]
	if not data then return false, false end

	local source = data.sources[sourceKey]
	if not source then return false, false end

	data.sources[sourceKey] = nil
	if data.appliedSource == source then
		data.appliedSource = nil
	end

	local sc = data.sourceCount - 1
	data.sourceCount = sc
	if sc <= 0 then
		local wasInBudget = teardownEntry(character, data, deferBudget)
		return true, wasInBudget
	end

	if sc == 1 then
		local k, s = next(data.sources)
		data.singleKey    = k
		data.singleSource = s
	end
	recomputeVisibility(character)
	return true, false
end

-- Core Logic
function Chams.SetOriginProvider(fn)
	originProvider = type(fn) == "function" and fn or nil
end

function Chams.StepBudget(originPos, force)
	if totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS then
		promoteAllWithinCap()
		return
	end

	local now = os.clock()
	if not force and (now - lastBudgetStepClock) < BUDGET_MIN_STEP_DT then
		return
	end
	lastBudgetStepClock = now

	local cam = Workspace.CurrentCamera

	if not originPos and originProvider then
		local ok, provided = pcall(originProvider)
		if ok and typeof(provided) == "Vector3" then
			originPos = provided
		end
	end
	if not originPos then
		originPos = cam and cam.CFrame.Position or nil
	end
	if not originPos then return end

	local camPos, camRight, camUp, camLook
	local halfWX, halfHY, focal, minSX, maxSX, minSY, maxSY
	if cam then
		local camCF = cam.CFrame
		camPos   = camCF.Position
		camRight = camCF.RightVector
		camUp    = camCF.UpVector
		camLook  = camCF.LookVector
		local vp      = cam.ViewportSize
		local vpX     = vp.X
		local vpY     = vp.Y
		halfWX        = vpX * 0.5
		halfHY        = vpY * 0.5
		focal        = util.ComputeFocalLength(vpX, vpY, cam.FieldOfView, cam.FieldOfViewMode)
		local marginX = vpX * SCREEN_MARGIN_FRAC
		local marginY = vpY * SCREEN_MARGIN_FRAC
		minSX, maxSX = -marginX, vpX + marginX
		minSY, maxSY = -marginY, vpY + marginY
	end

	local topDatas = scratchTopDatas
	local topDists = scratchTopDists
	local topTiers = scratchTopTiers
	local topCount = 0
	local maxIdx   = 1
	local maxTier  = -1
	local maxDist  = -1

	for i = 1, entryCount do
		local data      = entryList[i]
		local character = data.character
		if data.wanted and character.Parent ~= nil and character:IsDescendantOf(Workspace) then
			local pos = resolveModelRootPos(character, data)
			local dSq, tier
			if pos then
				local d = pos - originPos
				dSq = vector.dot(d, d)
				if cam then
					local cd    = pos - camPos
					local depth = vector.dot(cd, camLook)
					if depth > 0 then
						local scale = focal / depth
						local sx    = halfWX + vector.dot(cd, camRight) * scale
						local sy    = halfHY - vector.dot(cd, camUp) * scale
						tier = (sx >= minSX and sx <= maxSX and sy >= minSY and sy <= maxSY) and 0 or 1
					else
						tier = 1
					end
				else
					tier = 0
				end
			else
				dSq  = math.huge
				tier = 1
			end

			if topCount < MAX_ACTIVE_HIGHLIGHTS then
				topCount = topCount + 1
				topDatas[topCount] = data
				topDists[topCount] = dSq
				topTiers[topCount] = tier
				if tier > maxTier or (tier == maxTier and dSq > maxDist) then
					maxTier = tier
					maxDist = dSq
					maxIdx  = topCount
				end
			elseif tier < maxTier or (tier == maxTier and dSq < maxDist) then
				topDatas[maxIdx] = data
				topDists[maxIdx] = dSq
				topTiers[maxIdx] = tier
				maxTier = topTiers[1]
				maxDist = topDists[1]
				maxIdx  = 1
				for j = 2, MAX_ACTIVE_HIGHLIGHTS do
					local tj = topTiers[j]
					local dj = topDists[j]
					if tj > maxTier or (tj == maxTier and dj > maxDist) then
						maxTier = tj
						maxDist = dj
						maxIdx  = j
					end
				end
			end
		end
	end

	for i = 1, topCount do
		topDatas[i]._markKeep = true
	end

	local relCount = 0
	for i = inBudgetCount, 1, -1 do
		local data = inBudgetList[i]
		if not data._markKeep then
			setInBudget(data, false)
			if data.highlight then
				relCount = relCount + 1
				scratchRelease[relCount] = data
			end
		end
	end

	for i = 1, relCount do
		local d = scratchRelease[i]
		scratchRelease[i] = nil
		if d.highlight then
			releaseHighlight(d.highlight)
			d.highlight     = nil
			d.appliedSource = nil
		end
	end

	for i = 1, topCount do
		local d = topDatas[i]
		topDatas[i] = nil
		topDists[i] = nil
		topTiers[i] = nil
		d._markKeep = nil
		if d.wanted then
			if not (d.inBudget and d.highlight and d.highlight.Parent ~= nil and d.appliedSource == d.bestSource) then
				setInBudget(d, true)
				syncCharacterHighlightInstance(d.character, d)
			end
		end
	end
end

function Chams.AddHighlight(character, sourceKey, properties, priority, skipWatch, rootHint)
	if typeof(character) ~= "Instance" or not character:IsA("Model") or character == Workspace then
		return nil
	end
	if type(sourceKey) ~= "string" then
		return nil
	end
	if not character.Parent then
		return nil
	end
	if not skipWatch and not character:IsDescendantOf(Workspace) then
		return nil
	end

	local validHint = typeof(rootHint) == "Instance" and rootHint:IsA("BasePart") and rootHint.Parent ~= nil and rootHint or nil

	local data = activeHighlights[character]
	if not data then
		data = {
			character     = character,
			sources       = {},
			sourceCount   = 0,
			singleSource  = nil,
			singleKey     = nil,
			connections   = watchCharacter(character, skipWatch),
			watchFull     = not skipWatch,
			bestSource    = nil,
			bestKey       = nil,
			appliedSource = nil,
			highlight     = nil,
			wanted        = false,
			inBudget      = false,
			cachedRoot    = validHint,
			_idx          = nil,
			_budgetIdx    = nil,
		}
		activeHighlights[character] = data
		addEntryToList(data)
	else
		if validHint and not (data.cachedRoot and data.cachedRoot.Parent ~= nil) then
			data.cachedRoot = validHint
		end
		if not skipWatch and not data.watchFull then
			util.DisconnectList(data.connections)
			data.connections = watchCharacter(character, false)
			data.watchFull   = true
		end
	end

	local existing = data.sources[sourceKey]
	if existing then
		existing.order = nextOrder()
		if priority ~= nil then
			existing.priority = priority
		end
		if type(properties) == "table" then
			local dst = existing.props
			for k, v in properties do
				dst[k] = v
			end
			if data.appliedSource == existing and data.highlight and data.highlight.Parent ~= nil then
				applyPartialProperties(data.highlight, properties)
			end
		end
	else
		local newSrc = {
			props    = type(properties) == "table" and table.clone(properties) or {},
			priority = priority or 0,
			order    = nextOrder(),
		}
		data.sources[sourceKey] = newSrc
		local sc = data.sourceCount + 1
		data.sourceCount = sc
		if sc == 1 then
			data.singleSource = newSrc
			data.singleKey    = sourceKey
		else
			data.singleSource = nil
			data.singleKey    = nil
		end
	end

	recomputeVisibility(character)
	return data.highlight
end

function Chams.RemoveHighlight(character, sourceKey)
	if type(sourceKey) ~= "string" then
		return
	end
	removeHighlightInternal(character, sourceKey, false)
end

function Chams.RemoveAllHighlights(character)
	local data = activeHighlights[character]
	if not data then return end
	teardownEntry(character, data, false)
end

function Chams.IsHighlighted(character, sourceKey)
	local data = activeHighlights[character]
	if not data then return false end
	if sourceKey == nil then
		return next(data.sources) ~= nil
	end
	return data.sources[sourceKey] ~= nil
end

function Chams.UpdateHighlight(character, sourceKey, properties)
	local data = activeHighlights[character]
	if not data then return false end
	local source = data.sources[sourceKey]
	if not source then return false end
	if type(properties) == "table" then
		local dst = source.props
		for k, v in properties do
			dst[k] = v
		end
		if data.bestSource == source and data.highlight and data.highlight.Parent ~= nil then
			applyPartialProperties(data.highlight, properties)
		end
	end
	return true
end

function Chams.UpdateSource(sourceKey, properties)
	if type(sourceKey) ~= "string" or type(properties) ~= "table" then return 0 end
	local count = 0
	for i = 1, entryCount do
		local data   = entryList[i]
		local source = data.sources[sourceKey]
		if source then
			local dst = source.props
			for k, v in properties do
				dst[k] = v
			end
			if data.bestSource == source and data.highlight and data.highlight.Parent ~= nil then
				applyPartialProperties(data.highlight, properties)
			end
			count = count + 1
		end
	end
	return count
end

function Chams.RemoveSource(sourceKey)
	if type(sourceKey) ~= "string" then return 0 end
	local targets = scratchRemoveTargets
	local count   = 0
	for i = 1, entryCount do
		local data = entryList[i]
		if data.sources[sourceKey] then
			count = count + 1
			targets[count] = data.character
		end
	end
	if count == 0 then return 0 end

	local anyInBudget = false
	for i = 1, count do
		local ch = targets[i]
		targets[i] = nil
		local _, wasInBudget = removeHighlightInternal(ch, sourceKey, true)
		if wasInBudget then
			anyInBudget = true
		end
	end

	if totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS then
		promoteAllWithinCap()
	elseif anyInBudget then
		Chams.StepBudget(nil, false)
	end
	return count
end

function Chams.ClearAllHighlights()
	stopBudgetTicker()
	for i = 1, entryCount do
		local data = entryList[i]
		data._idx       = nil
		data._budgetIdx = nil
		data.inBudget   = false
		if data.highlight then
			releaseHighlight(data.highlight)
			data.highlight = nil
		end
		table.clear(data.sources)
		util.DisconnectList(data.connections)
	end
	table.clear(entryList)
	table.clear(inBudgetList)
	table.clear(activeHighlights)
	entryCount           = 0
	inBudgetCount        = 0
	totalWantedCount     = 0
	activeHighlightCount = 0
end

function Chams.SetExternalTicker(enabled, wakeFn)
	externalTicker = enabled == true
	externalWakeFn = type(wakeFn) == "function" and wakeFn or nil
	if externalTicker then
		stopBudgetTicker()
		if totalWantedCount > MAX_ACTIVE_HIGHLIGHTS and externalWakeFn then
			externalWakeFn()
		end
	elseif totalWantedCount > MAX_ACTIVE_HIGHLIGHTS then
		ensureBudgetTicker()
	end
end

function Chams.NeedsBudgetStep()
	return totalWantedCount > MAX_ACTIVE_HIGHLIGHTS
end

function Chams.Destroy()
	originProvider = nil
	externalTicker = false
	externalWakeFn = nil
	Chams.ClearAllHighlights()
	drainHighlightPool()
end

return Chams
