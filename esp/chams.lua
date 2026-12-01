local cloneref = type(cloneref) == "function" and cloneref or function(obj) return obj end

local CoreGui   = cloneref(game:GetService("CoreGui"))
local Workspace = cloneref(game:GetService("Workspace"))

local table_clear = table.clear
local table_clone = table.clone
local task_spawn  = task.spawn
local task_wait   = task.wait
local os_clock    = os.clock
local math_huge   = math.huge

local MAX_ACTIVE_HIGHLIGHTS = 31
local MAX_POOL_SIZE         = 32
local BUDGET_POLL_INTERVAL  = 0.25
local BUDGET_MIN_STEP_DT    = 0.10

local ROOT_NAMES = {
	"HumanoidRootPart",
	"Root",
	"UpperTorso",
	"Torso",
	"Head",
}

local cachedContainer  = nil
local cachedFromGethui = false
local function getHighlightContainer()
	if cachedContainer then
		if cachedFromGethui or cachedContainer.Parent ~= nil then
			return cachedContainer
		end
		cachedContainer = nil
	end
	if type(gethui) == "function" then
		local ok, container = pcall(gethui)
		if ok and container then
			cachedContainer  = container
			cachedFromGethui = true
			return container
		end
	end
	cachedContainer  = CoreGui
	cachedFromGethui = false
	return CoreGui
end

local Chams                   = {}
Chams.VERSION                 = "2.5.0"
Chams.MAX_ACTIVE_HIGHLIGHTS   = MAX_ACTIVE_HIGHLIGHTS

local activeHighlights     = {}
local highlightPool        = {}
local highlightShadow      = setmetatable({}, { __mode = "k" })
local uniqueCounter        = 0
local orderCounter         = 0
local totalWantedCount     = 0
local activeHighlightCount = 0
local budgetTickerToken    = nil
local lastBudgetStepClock  = -1

local scratchTopChars = {}
local scratchTopDists = {}
local scratchRelease  = {}

Chams.defaults = {
	FillColor           = Color3.fromRGB(255, 255, 0),
	OutlineColor        = Color3.new(1, 1, 1),
	FillTransparency    = 0.5,
	OutlineTransparency = 0.5,
}

local KNOWN_HIGHLIGHT_PROPS = {
	FillColor           = true,
	OutlineColor        = true,
	FillTransparency    = true,
	OutlineTransparency = true,
	DepthMode           = true,
	Enabled             = true,
	Adornee             = true,
}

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
		local ok, err = pcall(rawSetHighlightProp, highlight, prop, value)
		if ok then
			shadow[prop] = value
		else
			warn(("[Chams] failed to set property '%s': %s"):format(tostring(prop), tostring(err)))
		end
	end
end

local function applyMergedProperties(highlight, properties)
	local shadow = highlightShadow[highlight]
	if not shadow then
		shadow = {}
		highlightShadow[highlight] = shadow
	end

	local defs = Chams.defaults
	for prop, defVal in defs do
		local val = (properties and properties[prop] ~= nil) and properties[prop] or defVal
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
		warn("[Chams] properties must be a table, got " .. typeof(properties))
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

local function getUniqueId()
	uniqueCounter = uniqueCounter + 1
	return "id" .. uniqueCounter
end

local function nextOrder()
	orderCounter = orderCounter + 1
	return orderCounter
end

local function acquireHighlight(character, sourceKey, properties)
	local highlight = nil
	while #highlightPool > 0 do
		local idx = #highlightPool
		local candidate = highlightPool[idx]
		highlightPool[idx] = nil
		if candidate and candidate.Parent ~= nil then
			highlight = candidate
			break
		end
	end

	local shadow
	if not highlight then
		highlight         = Instance.new("Highlight")
		highlight.Enabled = false
		highlight.Parent  = getHighlightContainer()
		shadow            = { Enabled = false, Adornee = nil }
		highlightShadow[highlight] = shadow
	else
		shadow = highlightShadow[highlight]
		if not shadow then
			shadow = {}
			highlightShadow[highlight] = shadow
		end
		setHighlightPropCached(highlight, shadow, "Enabled", false)
	end

	highlight.Name = "Highlight_" .. character.Name .. "_" .. sourceKey .. "_" .. getUniqueId()
	setHighlightPropCached(highlight, shadow, "Adornee", character)
	applyMergedProperties(highlight, properties)
	setHighlightPropCached(highlight, shadow, "Enabled", true)

	activeHighlightCount = activeHighlightCount + 1
	return highlight
end

local function releaseHighlight(highlight)
	if not highlight then return end
	if activeHighlightCount > 0 then
		activeHighlightCount = activeHighlightCount - 1
	end
	if #highlightPool < MAX_POOL_SIZE and highlight.Parent ~= nil then
		local shadow = highlightShadow[highlight]
		if shadow then
			setHighlightPropCached(highlight, shadow, "Enabled", false)
			setHighlightPropCached(highlight, shadow, "Adornee", nil)
		else
			highlight.Enabled = false
			highlight.Adornee = nil
		end
		highlightPool[#highlightPool + 1] = highlight
	else
		highlightShadow[highlight] = nil
		pcall(highlight.Destroy, highlight)
	end
end

local function disconnectList(conns)
	if not conns then return end
	for i = 1, #conns do
		local conn = conns[i]
		if conn and conn.Connected then
			conn:Disconnect()
		end
	end
end

local function getBestSource(sources)
	local best    = nil
	local bestKey = nil
	for key, source in sources do
		if not source.suppressed then
			if not best
				or source.priority > best.priority
				or (source.priority == best.priority and source.order > best.order) then
				best    = source
				bestKey = key
			end
		end
	end
	return best, bestKey
end

local function resolveModelRootPos(model, data)
	local root = data.cachedRoot
	if root and root.Parent == model then
		return root.Position
	end
	local primary = model.PrimaryPart
	if primary and primary.Parent ~= nil and primary:IsA("BasePart") then
		data.cachedRoot = primary
		return primary.Position
	end
	for i = 1, #ROOT_NAMES do
		local p = model:FindFirstChild(ROOT_NAMES[i])
		if p and p:IsA("BasePart") then
			data.cachedRoot = p
			return p.Position
		end
	end
	data.cachedRoot = nil
	local ok, cf = pcall(model.GetPivot, model)
	return ok and cf and cf.Position or nil
end

local function syncCharacterHighlightInstance(character, data)
	local best    = data.bestSource
	local bestKey = data.bestKey
	if not best or not data.inBudget or character.Parent == nil then
		if data.highlight then
			releaseHighlight(data.highlight)
			data.highlight      = nil
			data.appliedSource  = nil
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
			pcall(hl.Destroy, hl)
			data.highlight = nil
		end
		if activeHighlightCount >= MAX_ACTIVE_HIGHLIGHTS then
			data.inBudget = false
			return
		end
		data.highlight     = acquireHighlight(character, bestKey or "src", best.props)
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
	if budgetTickerToken then return end
	local token = {}
	budgetTickerToken = token
	task_spawn(function()
		while budgetTickerToken == token and totalWantedCount > MAX_ACTIVE_HIGHLIGHTS do
			task_wait(BUDGET_POLL_INTERVAL)
			if budgetTickerToken ~= token or totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS then
				break
			end
			Chams.stepBudget(nil, false)
		end
		if budgetTickerToken == token then
			budgetTickerToken = nil
		end
	end)
end

local function promoteAllWithinCap()
	stopBudgetTicker()
	for character, data in activeHighlights do
		if data.wanted and not data.inBudget then
			data.inBudget = true
			syncCharacterHighlightInstance(character, data)
		end
	end
end

function Chams.stepBudget(originPos, force)
	if totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS then
		promoteAllWithinCap()
		return
	end

	local now = os_clock()
	if not force and (now - lastBudgetStepClock) < BUDGET_MIN_STEP_DT then
		return
	end
	lastBudgetStepClock = now

	if not originPos then
		local cam = Workspace.CurrentCamera
		originPos = cam and cam.CFrame.Position or nil
	end
	if not originPos then return end

	local ox, oy, oz = originPos.X, originPos.Y, originPos.Z
	local topChars   = scratchTopChars
	local topDists   = scratchTopDists
	local topCount   = 0
	local maxIdx     = 1
	local maxDist    = -1

	for character, data in activeHighlights do
		if data.wanted and character.Parent ~= nil then
			local pos = resolveModelRootPos(character, data)
			local dSq
			if pos then
				local dx = pos.X - ox
				local dy = pos.Y - oy
				local dz = pos.Z - oz
				dSq = dx * dx + dy * dy + dz * dz
			else
				dSq = math_huge
			end

			if topCount < MAX_ACTIVE_HIGHLIGHTS then
				topCount = topCount + 1
				topChars[topCount] = character
				topDists[topCount] = dSq
				if dSq > maxDist then
					maxDist = dSq
					maxIdx  = topCount
				end
			elseif dSq < maxDist then
				topChars[maxIdx] = character
				topDists[maxIdx] = dSq
				maxDist = topDists[1]
				maxIdx  = 1
				for i = 2, MAX_ACTIVE_HIGHLIGHTS do
					local di = topDists[i]
					if di > maxDist then
						maxDist = di
						maxIdx  = i
					end
				end
			end
		end
	end

	for i = 1, topCount do
		local d = activeHighlights[topChars[i]]
		if d then d._markKeep = true end
	end

	local relCount = 0
	for character, data in activeHighlights do
		if data._markKeep then
			data._markKeep = nil
		elseif data.inBudget then
			data.inBudget = false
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
		local ch = topChars[i]
		topChars[i] = nil
		topDists[i] = nil
		local d = activeHighlights[ch]
		if d and d.wanted then
			d.inBudget = true
			syncCharacterHighlightInstance(ch, d)
		end
	end
end

local function recomputeVisibility(character)
	local data = activeHighlights[character]
	if not data then return end

	local best, bestKey = getBestSource(data.sources)
	local wasWanted     = data.wanted
	local nowWanted     = best ~= nil

	data.bestSource = best
	data.bestKey    = bestKey
	data.wanted     = nowWanted

	if not wasWanted and nowWanted then
		totalWantedCount = totalWantedCount + 1
		if totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS and activeHighlightCount < MAX_ACTIVE_HIGHLIGHTS then
			data.inBudget = true
		else
			data.inBudget = false
			ensureBudgetTicker()
		end
	elseif wasWanted and not nowWanted then
		if totalWantedCount > 0 then
			totalWantedCount = totalWantedCount - 1
		end
		data.inBudget = false
	end

	syncCharacterHighlightInstance(character, data)

	if wasWanted and not nowWanted and totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS then
		promoteAllWithinCap()
	end
end

local function watchCharacter(character)
	local conns = {}
	if character.Destroying then
		conns[#conns + 1] = character.Destroying:Connect(function()
			Chams.removeAllHighlights(character)
		end)
	end
	conns[#conns + 1] = character.AncestryChanged:Connect(function()
		if not character.Parent or not character:IsDescendantOf(Workspace) then
			Chams.removeAllHighlights(character)
		end
	end)
	return conns
end

function Chams.addHighlight(character, sourceKey, properties, priority, skipWatch)
	if typeof(character) ~= "Instance" or not character:IsA("Model") then
		warn("[Chams] Expected a Model")
		return nil
	end
	if type(sourceKey) ~= "string" then
		warn("[Chams] addHighlight requires a sourceKey string")
		return nil
	end
	if not character.Parent then
		return nil
	end
	if not skipWatch and not character:IsDescendantOf(Workspace) then
		return nil
	end

	local data = activeHighlights[character]
	if not data then
		data = {
			sources       = {},
			connections   = not skipWatch and watchCharacter(character) or nil,
			bestSource    = nil,
			bestKey       = nil,
			appliedSource = nil,
			highlight     = nil,
			wanted        = false,
			inBudget      = false,
			cachedRoot    = nil,
		}
		activeHighlights[character] = data
	elseif not skipWatch and not data.connections then
		data.connections = watchCharacter(character)
	end

	local existing = data.sources[sourceKey]
	if existing then
		existing.suppressed = false
		existing.order      = nextOrder()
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
		data.sources[sourceKey] = {
			props      = type(properties) == "table" and table_clone(properties) or {},
			priority   = priority or 0,
			order      = nextOrder(),
			suppressed = false,
		}
	end

	recomputeVisibility(character)
	return data.highlight
end

function Chams.removeHighlight(character, sourceKey)
	if type(sourceKey) ~= "string" then
		warn("[Chams] removeHighlight requires a sourceKey string - did you mean removeAllHighlights?")
		return
	end

	local data = activeHighlights[character]
	if not data then return end

	local source = data.sources[sourceKey]
	if not source then return end

	data.sources[sourceKey] = nil
	if data.appliedSource == source then
		data.appliedSource = nil
	end

	if next(data.sources) == nil then
		if data.wanted and totalWantedCount > 0 then
			totalWantedCount = totalWantedCount - 1
		end
		if data.highlight then
			releaseHighlight(data.highlight)
			data.highlight = nil
		end
		disconnectList(data.connections)
		activeHighlights[character] = nil
		if totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS then
			promoteAllWithinCap()
		end
	else
		recomputeVisibility(character)
	end
end

function Chams.removeAllHighlights(character)
	local data = activeHighlights[character]
	if not data then return end

	if data.wanted and totalWantedCount > 0 then
		totalWantedCount = totalWantedCount - 1
	end
	if data.highlight then
		releaseHighlight(data.highlight)
		data.highlight = nil
	end
	table_clear(data.sources)
	disconnectList(data.connections)
	activeHighlights[character] = nil

	if totalWantedCount <= MAX_ACTIVE_HIGHLIGHTS then
		promoteAllWithinCap()
	end
end

function Chams.getHighlight(character, sourceKey)
	local data = activeHighlights[character]
	if not data then return nil end
	if sourceKey == nil then
		return data.highlight
	end
	local source = data.sources[sourceKey]
	if not source then return nil end
	return data.bestSource == source and data.highlight or nil
end

function Chams.isHighlighted(character, sourceKey)
	local data = activeHighlights[character]
	if not data then return false end
	if sourceKey == nil then
		return next(data.sources) ~= nil
	end
	return data.sources[sourceKey] ~= nil
end

function Chams.updateHighlight(character, sourceKey, properties)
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

function Chams.updateSource(sourceKey, properties)
	if type(sourceKey) ~= "string" or type(properties) ~= "table" then return 0 end
	local count = 0
	for _, data in activeHighlights do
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

function Chams.removeSource(sourceKey)
	if type(sourceKey) ~= "string" then return 0 end
	local targets = {}
	for character, data in activeHighlights do
		if data.sources[sourceKey] then
			targets[#targets + 1] = character
		end
	end
	for i = 1, #targets do
		Chams.removeHighlight(targets[i], sourceKey)
	end
	return #targets
end

function Chams.setEnabled(character, sourceKey, enabled)
	local data = activeHighlights[character]
	if not data then return false end
	local source = data.sources[sourceKey]
	if not source then return false end
	local nextSuppressed = not enabled
	if source.suppressed == nextSuppressed then return true end
	source.suppressed = nextSuppressed
	recomputeVisibility(character)
	return true
end

function Chams.allHighlights()
	return coroutine.wrap(function()
		for character, data in activeHighlights do
			if data.bestSource and data.highlight then
				coroutine.yield(character, data.highlight)
			end
		end
	end)
end

function Chams.allSources()
	return coroutine.wrap(function()
		for character, data in activeHighlights do
			for sourceKey, source in data.sources do
				coroutine.yield(character, sourceKey, data.bestSource == source and data.highlight or nil)
			end
		end
	end)
end

function Chams.clearAllHighlights()
	stopBudgetTicker()
	for _, data in activeHighlights do
		if data.highlight then
			releaseHighlight(data.highlight)
			data.highlight = nil
		end
		table_clear(data.sources)
		disconnectList(data.connections)
	end
	table_clear(activeHighlights)
	totalWantedCount     = 0
	activeHighlightCount = 0
end

function Chams.Destroy()
	Chams.clearAllHighlights()
	for i = #highlightPool, 1, -1 do
		local highlight = highlightPool[i]
		highlightPool[i] = nil
		if highlight then
			highlightShadow[highlight] = nil
			pcall(highlight.Destroy, highlight)
		end
	end
end

return Chams
