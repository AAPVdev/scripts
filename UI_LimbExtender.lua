local cloneref  = type(cloneref) == "function" and cloneref or function(obj) return obj end
local globalEnv = type(getgenv) == "function" and getgenv() or _G

globalEnv.uiLE = globalEnv.uiLE or {}
local uiLE = globalEnv.uiLE

if uiLE.loading then return end
uiLE.loading = true

local function clearDropdownRefs()
	uiLE.targetLimbDropdown       = nil
	uiLE.whitelistTeamsDropdown   = nil
	uiLE.blacklistTeamsDropdown   = nil
	uiLE.whitelistPlayersDropdown = nil
	uiLE.blacklistPlayersDropdown = nil
	uiLE.npcDirsDropdown          = nil
end

local function destroyActiveUI()
	clearDropdownRefs()
	local oldActive = uiLE.activeUI
	local oldLib    = uiLE.uiLibrary
	uiLE.activeUI  = nil
	uiLE.uiLibrary = nil
	if not oldActive then return end

	local w = oldActive.Window
	local v = oldActive.version
	if v == 1 and oldLib then
		pcall(oldLib.Destroy, oldLib)
	elseif v == 2 and w then
		pcall(w.Unload, w)
	end
end

local okBoot, bootErr = pcall(function()
	-- Services
	local Players          = cloneref(game:GetService("Players"))
	local UserInputService = cloneref(game:GetService("UserInputService"))
	local HttpService      = cloneref(game:GetService("HttpService"))
	local TeamsService     = cloneref(game:GetService("Teams"))

	-- State (LocalPlayer)
	local localPlayer = Players.LocalPlayer
	local lpWaitConn  = nil
	if not localPlayer then
		lpWaitConn = Players:GetPropertyChangedSignal("LocalPlayer"):Connect(function()
			localPlayer = Players.LocalPlayer
			if localPlayer and lpWaitConn then
				lpWaitConn:Disconnect()
				lpWaitConn = nil
			end
		end)
	end

	-- Constants / Config
	local CONFIG_FILE = "AXIOS_Config.json"
	local LIMB_EXTENDER_URLS = {
		"https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/LimbExtender.lua",
		"https://api.rubis.app/v2/scrap/DkwppyJ0KaQvou0r/raw",
	}
	local CHANGELOG_URLS = {
		"https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/changelogs.json",
		"https://api.rubis.app/v2/scrap/5olUvAKK803Tl2js/raw",
	}
	local NO_TEAMS_PLACEHOLDER   = "(no teams found)"
	local NO_PLAYERS_PLACEHOLDER = "(no players online)"
	local NO_DIRS_PLACEHOLDER    = "(workspace fallback)"
	local BULLET                 = "\226\128\162 "

	local function normalizeVersion(s)
		if not s then return nil end
		local str = string.gsub(tostring(s), "^%s+", "")
		str = string.gsub(str, "%s+$", "")
		return (string.gsub(str, "^v", ""))
	end

	local function loadConfig()
		if type(uiLE._axiosConfig) == "table" then
			return uiLE._axiosConfig
		end
		local cfg = {}
		if isfile and readfile and isfile(CONFIG_FILE) then
			local ok, data = pcall(readfile, CONFIG_FILE)
			if ok and type(data) == "string" and data ~= "" then
				local ok2, tbl = pcall(HttpService.JSONDecode, HttpService, data)
				if ok2 and type(tbl) == "table" then
					cfg = tbl
				end
			end
		end
		uiLE._axiosConfig = cfg
		return cfg
	end

	local function saveConfig(tbl)
		if not (writefile and type(tbl) == "table") then return false end
		uiLE._axiosConfig = tbl
		local ok, json = pcall(HttpService.JSONEncode, HttpService, tbl)
		if not ok then return false end
		local ok2 = pcall(writefile, CONFIG_FILE, json)
		return ok2
	end

	local function persistSeenVersion(ver)
		if not ver then return end
		local norm = normalizeVersion(ver)
		local cfg  = loadConfig()
		if cfg.lastSeenVersion == norm then return end
		cfg.lastSeenVersion = norm
		saveConfig(cfg)
	end

	local function loadSeenVersion()
		local cfg = loadConfig()
		return normalizeVersion(cfg.lastSeenVersion)
	end

	local function saveUIVersion(version)
		local cfg = loadConfig()
		if cfg.uiVersion == version then return end
		cfg.uiVersion = version
		saveConfig(cfg)
	end

	local function loadUIVersion()
		local cfg = loadConfig()
		if cfg.uiVersion == 1 or cfg.uiVersion == 2 then
			return cfg.uiVersion
		end
		return 2
	end

	local bootHttpGet = (function()
		local ok, fn = pcall(function() return game.HttpGet end)
		return (ok and type(fn) == "function") and fn or nil
	end)()

	local httpRequestFn = (function()
		local candidates = {
			request,
			http_request,
			type(http) == "table" and http.request or nil,
			type(syn) == "table" and syn.request or nil,
			type(fluxus) == "table" and fluxus.request or nil,
		}
		for i = 1, #candidates do
			if type(candidates[i]) == "function" then
				return candidates[i]
			end
		end
		return nil
	end)()

	local function callGameHttpGet(url)
		return game:HttpGet(url)
	end

	local function safeHttpGet(url)
		if type(url) ~= "string" or url == "" then return nil end

		local okNamecall, resNamecall = pcall(callGameHttpGet, url)
		if okNamecall and type(resNamecall) == "string" and resNamecall ~= "" then
			return resNamecall
		end

		if bootHttpGet then
			local okCached, resCached = pcall(bootHttpGet, game, url)
			if okCached and type(resCached) == "string" and resCached ~= "" then
				return resCached
			end
		end

		if httpRequestFn then
			local okReq, resp = pcall(httpRequestFn, { Url = url, Method = "GET" })
			if okReq and type(resp) == "table" and type(resp.Body) == "string" and resp.Body ~= "" then
				local statusOk = (resp.Success ~= false) and (not resp.StatusCode or (resp.StatusCode >= 200 and resp.StatusCode < 300))
				if statusOk then
					return resp.Body
				end
			end
		end

		return nil
	end

	local function fetchUrlList(urls)
		for i = 1, #urls do
			local result = safeHttpGet(urls[i])
			if result then
				return result
			end
		end
		return nil
	end

	local function compileLua(source)
		if type(source) ~= "string" or source == "" or type(loadstring) ~= "function" then
			return nil
		end
		local fn = loadstring(source)
		return type(fn) == "function" and fn or nil
	end

	local function fetchLuaSource(urls)
		for i = 1, #urls do
			local source = safeHttpGet(urls[i])
			if source then
				local fn = compileLua(source)
				if fn then
					return source, fn
				end
			end
		end
		return nil, nil
	end

	local function compileAndRun(source)
		local fn = compileLua(source)
		if not fn then return nil end
		local okRun, result = pcall(fn)
		return okRun and result or nil
	end

	local function safeLoadString(urls)
		for i = 1, #urls do
			local source = safeHttpGet(urls[i])
			if source then
				local result = compileAndRun(source)
				if result then
					return result
				end
			end
		end
		return nil
	end

	local initialVersion   = loadUIVersion()
	local initialLibURL    = initialVersion == 1 and "https://sirius.menu/rayfield" or "https://sirius.menu/gen2"
	local prefetchedLibFns = {}

	do
		local caller  = coroutine.running()
		local pending = 0
		local yielded = false

		local function spawnFetch(fn)
			pending = pending + 1
			task.spawn(function()
				pcall(fn)
				pending = pending - 1
				if pending == 0 and yielded and caller then
					task.spawn(caller)
				end
			end)
		end

		if not uiLE.limbExtender then
			spawnFetch(function()
				uiLE.limbExtender = safeLoadString(LIMB_EXTENDER_URLS)
			end)
		end

		spawnFetch(function()
			local _, fn = fetchLuaSource({ initialLibURL })
			if fn then
				prefetchedLibFns[initialVersion] = fn
			end
		end)

		if initialVersion == 2 and type(uiLE._cachedChangelogData) ~= "table" then
			spawnFetch(function()
				local content = fetchUrlList(CHANGELOG_URLS)
				if content then
					local okDec, data = pcall(HttpService.JSONDecode, HttpService, content)
					if okDec and type(data) == "table" then
						uiLE._cachedChangelogData = data
					end
				end
			end)
		end

		if pending > 0 and caller then
			yielded = true
			coroutine.yield()
		end
	end

	if not uiLE.limbExtender then return end

	if type(uiLE._stopSwitchWorker) == "function" then
		uiLE._stopSwitchWorker()
		uiLE._stopSwitchWorker = nil
	end

	if type(uiLE._cleanupScanners) == "function" then
		uiLE._cleanupScanners()
		uiLE._cleanupScanners = nil
	end

	destroyActiveUI()

	if uiLE.controller then
		pcall(uiLE.controller.Destroy, uiLE.controller)
		uiLE.controller = nil
	end

	local isPC = (function()
		local okPlat, platform = pcall(UserInputService.GetPlatform, UserInputService)
		if okPlat and platform then
			return platform == Enum.Platform.Windows
				or platform == Enum.Platform.OSX
				or platform == Enum.Platform.Linux
				or platform == Enum.Platform.UWP
		end
		return not UserInputService.TouchEnabled or UserInputService.KeyboardEnabled
	end)()

	local ctrl = uiLE.limbExtender.new(not isPC and { ESP = false } or nil)
	if not ctrl then return end
	uiLE.controller = ctrl

	local function isControllerRunning()
		if type(ctrl.IsRunning) == "function" then
			return ctrl:IsRunning()
		end
		return ctrl._running == true
	end

	local function setLodFlag(key, field, value)
		ctrl:Set(key, { [field] = value })
	end

	local function safeRefreshDropdown(dropdown, list, fallbackItem, clearSelection)
		if not dropdown then return end
		local opts = (#list > 0) and list or { fallbackItem }
		pcall(dropdown.Refresh, dropdown, opts)
		if clearSelection and type(dropdown.Set) == "function" then
			pcall(dropdown.Set, dropdown, {})
		end
	end

	local function mergeSavedStringsIntoOptions(baseList, listA, listB, placeholder)
		local out  = {}
		local seen = {}
		for i = 1, #baseList do
			local item = baseList[i]
			if type(item) == "string" and item ~= placeholder and not seen[item] then
				seen[item]    = true
				out[#out + 1] = item
			end
		end
		local function addExtras(list)
			if type(list) ~= "table" then return end
			for i = 1, #list do
				local item = list[i]
				if type(item) == "string" and item ~= "" and item ~= placeholder and not seen[item] then
					seen[item]    = true
					out[#out + 1] = item
				end
			end
		end
		addExtras(listA)
		addExtras(listB)
		if #out == 0 then
			out[1] = placeholder
		end
		return out
	end

	local function normalizeSingleSelection(sel)
		if type(sel) == "table" then
			local _, firstVal = next(sel)
			if type(sel[1]) == "string" then
				return sel[1]
			elseif type(firstVal) == "boolean" then
				for k, v in sel do
					if v and type(k) == "string" then return k end
				end
				return nil
			end
			return sel[1]
		end
		return sel
	end

	local function normalizeMultiSelection(sel, placeholder)
		local out = {}
		if type(sel) == "table" then
			local isArray = (#sel > 0) or next(sel) == nil
			if isArray then
				for i = 1, #sel do
					local item = sel[i]
					if type(item) == "string" and item ~= placeholder then
						out[#out + 1] = item
					end
				end
			else
				for k, v in sel do
					if v and type(k) == "string" and k ~= placeholder then
						out[#out + 1] = k
					end
				end
			end
		elseif type(sel) == "string" and sel ~= placeholder then
			out[1] = sel
		end
		return out
	end

	local scannedLimbs      = {}
	local scannedLimbSet    = {}
	local limbPriorityCache = {}
	local limbLowerCache    = {}
	local limbRefreshQueued = false
	local lastScannedChar   = nil

	local LIMB_PRIORITY = {
		"Head", "HumanoidRootPart", "UpperTorso", "LowerTorso", "Torso",
		"LeftUpperArm", "LeftLowerArm", "LeftHand", "RightUpperArm", "RightLowerArm", "RightHand",
		"Left Arm", "Right Arm",
		"LeftUpperLeg", "LeftLowerLeg", "LeftFoot", "RightUpperLeg", "RightLowerLeg", "RightFoot",
		"Left Leg", "Right Leg",
	}

	local limbPriorityLower = {}
	for i = 1, #LIMB_PRIORITY do
		limbPriorityLower[i] = string.lower(LIMB_PRIORITY[i])
	end

	local function getLowerCached(str)
		local l = limbLowerCache[str]
		if not l then
			l = string.lower(str)
			limbLowerCache[str] = l
		end
		return l
	end

	local function getLimbPriority(name)
		local cached = limbPriorityCache[name]
		if cached then return cached end
		local lower = getLowerCached(name)
		for index = 1, #limbPriorityLower do
			if string.find(lower, limbPriorityLower[index], 1, true) then
				limbPriorityCache[name] = index
				return index
			end
		end
		limbPriorityCache[name] = math.huge
		return math.huge
	end

	local function limbComparator(a, b)
		local pa = getLimbPriority(a)
		local pb = getLimbPriority(b)
		if pa ~= pb then return pa < pb end
		return getLowerCached(a) < getLowerCached(b)
	end

	local function ciComparator(a, b)
		return getLowerCached(a) < getLowerCached(b)
	end

	local function insertLimbName(name)
		if not name or scannedLimbSet[name] then return false end
		scannedLimbSet[name] = true
		scannedLimbs[#scannedLimbs + 1] = name
		return true
	end

	local function refreshLimbDropdownNow()
		limbRefreshQueued = false
		table.sort(scannedLimbs, limbComparator)
		local currentTarget = ctrl:Get("TARGET_LIMB")
		if type(currentTarget) == "string" and currentTarget ~= "" and not scannedLimbSet[currentTarget] then
			local withCurrent = table.clone(scannedLimbs)
			table.insert(withCurrent, 1, currentTarget)
			safeRefreshDropdown(uiLE.targetLimbDropdown, withCurrent, currentTarget)
			return
		end
		safeRefreshDropdown(uiLE.targetLimbDropdown, scannedLimbs, currentTarget or "Head")
	end

	local function scheduleLimbDropdownRefresh()
		if limbRefreshQueued then return end
		limbRefreshQueued = true
		task.defer(refreshLimbDropdownNow)
	end

	local function registerLimb(name)
		if insertLimbName(name) then
			scheduleLimbDropdownRefresh()
		end
	end

	local function resolveValidLimbPath(part, character)
		local parent = part.Parent
		if parent == character then
			return part.Name
		end
		local path = part.Name
		while parent and parent ~= character do
			if parent:IsA("Accoutrement") or parent:IsA("Tool") then
				return nil
			end
			path   = parent.Name .. "." .. path
			parent = parent.Parent
		end
		if parent ~= character then
			return nil
		end
		return path
	end

	local scannerConns = (type(ctrl.NewConnectionManager) == "function" and ctrl:NewConnectionManager()) or (function()
		local map = {}
		local fallback = {}
		function fallback:Track(conn, label)
			if not conn then return nil end
			if label ~= nil then
				if map[label] and map[label] ~= conn and map[label].Connected then
					map[label]:Disconnect()
				end
				map[label] = conn
			else
				map[conn] = conn
			end
			return conn
		end
		function fallback:Connect(sig, fn, label)
			if not sig or not fn then return nil end
			return self:Track(sig:Connect(fn), label)
		end
		function fallback:Disconnect(label)
			local c = map[label]
			if c then
				map[label] = nil
				if c.Connected then c:Disconnect() end
			end
		end
		function fallback:DisconnectAll()
			for _, c in map do
				if c and c.Connected then c:Disconnect() end
			end
			table.clear(map)
		end
		function fallback:Destroy()
			self:DisconnectAll()
		end
		return fallback
	end)()

	local function scanCharacter(character)
		if character and character == lastScannedChar and character.Parent ~= nil then
			return
		end
		scannerConns:Disconnect("CharDesc")
		lastScannedChar = character
		if not character then return end

		table.clear(scannedLimbs)
		table.clear(scannedLimbSet)

		local nodeStack   = { character }
		local prefixStack = { "" }
		local top         = 1

		while top > 0 do
			local node   = nodeStack[top]
			local prefix = prefixStack[top]
			nodeStack[top]   = nil
			prefixStack[top] = nil
			top              = top - 1

			local children = node:GetChildren()
			for i = 1, #children do
				local child = children[i]
				if not child:IsA("Accoutrement") and not child:IsA("Tool") then
					local isPart = child:IsA("BasePart")
					local isContainer = isPart or child:IsA("Model") or child:IsA("Folder")
					if isContainer then
						local fullPath = prefix == "" and child.Name or (prefix .. "." .. child.Name)
						if isPart then
							insertLimbName(fullPath)
						end
						top              = top + 1
						nodeStack[top]   = child
						prefixStack[top] = fullPath
					end
				end
			end
		end

		refreshLimbDropdownNow()

		scannerConns:Connect(character.DescendantAdded, function(desc)
			if not character.Parent or not desc:IsA("BasePart") then return end
			if desc.Parent == character and scannedLimbSet[desc.Name] then return end
			local path = resolveValidLimbPath(desc, character)
			if path then
				registerLimb(path)
			end
		end, "CharDesc")
	end

	local function initializeLimbScanning()
		scannerConns:Disconnect("CharAdded")
		scannerConns:Disconnect("CharDesc")
		lastScannedChar = nil
		if type(ctrl.OnReferenceCharacterChanged) == "function" then
			local refSig = ctrl.ReferenceCharacterChanged
			if typeof(refSig) == "RBXScriptSignal" then
				scannerConns:Connect(refSig, scanCharacter, "CharAdded")
			else
				local c = ctrl:OnReferenceCharacterChanged(scanCharacter)
				if c then
					scannerConns:Track(c, "CharAdded")
				end
			end
			local current = ctrl:GetReferenceCharacter()
			if current then
				scanCharacter(current)
			end
		else
			local lp = localPlayer
			if lp then
				scannerConns:Connect(lp.CharacterAdded, scanCharacter, "CharAdded")
				if lp.Character then
					scanCharacter(lp.Character)
				end
			end
		end
	end

	local scannedTeams      = {}
	local scannedTeamSet    = {}
	local teamRefreshQueued = false

	local function refreshTeamDropdownsNow()
		teamRefreshQueued = false
		table.sort(scannedTeams, ciComparator)
		safeRefreshDropdown(uiLE.whitelistTeamsDropdown, scannedTeams, NO_TEAMS_PLACEHOLDER)
		safeRefreshDropdown(uiLE.blacklistTeamsDropdown, scannedTeams, NO_TEAMS_PLACEHOLDER)
	end

	local function scheduleTeamDropdownRefresh()
		if teamRefreshQueued then return end
		teamRefreshQueued = true
		task.defer(refreshTeamDropdownsNow)
	end

	local function registerTeam(name)
		if not name or scannedTeamSet[name] then return end
		scannedTeamSet[name] = true
		scannedTeams[#scannedTeams + 1] = name
		scheduleTeamDropdownRefresh()
	end

	local function unregisterTeam(name)
		if not name or not scannedTeamSet[name] then return end
		scannedTeamSet[name] = nil
		local idx = table.find(scannedTeams, name)
		if idx then
			table.remove(scannedTeams, idx)
			scheduleTeamDropdownRefresh()
		end
	end

	local function scanTeams()
		table.clear(scannedTeams)
		table.clear(scannedTeamSet)
		local children = TeamsService:GetChildren()
		for i = 1, #children do
			local team = children[i]
			if team.ClassName == "Team" and not scannedTeamSet[team.Name] then
				scannedTeamSet[team.Name] = true
				scannedTeams[#scannedTeams + 1] = team.Name
			end
		end
		refreshTeamDropdownsNow()
	end

	local function initializeTeamScanning()
		scannerConns:Disconnect("TeamsAdded")
		scannerConns:Disconnect("TeamsRemoved")
		scanTeams()
		scannerConns:Connect(TeamsService.ChildAdded, function(child)
			if child.ClassName == "Team" then registerTeam(child.Name) end
		end, "TeamsAdded")
		scannerConns:Connect(TeamsService.ChildRemoved, function(child)
			if child.ClassName == "Team" then unregisterTeam(child.Name) end
		end, "TeamsRemoved")
	end

	local scannedPlayers      = {}
	local nameToUserId        = {}
	local userIdToName        = {}
	local playerRefreshQueued = false

	local function refreshPlayerDropdownsNow()
		playerRefreshQueued = false
		table.sort(scannedPlayers, ciComparator)
		safeRefreshDropdown(uiLE.whitelistPlayersDropdown, scannedPlayers, NO_PLAYERS_PLACEHOLDER)
		safeRefreshDropdown(uiLE.blacklistPlayersDropdown, scannedPlayers, NO_PLAYERS_PLACEHOLDER)
	end

	local function schedulePlayerDropdownRefresh()
		if playerRefreshQueued then return end
		playerRefreshQueued = true
		task.defer(refreshPlayerDropdownsNow)
	end

	local function registerPlayer(player)
		if not player or player.ClassName ~= "Player" then return end
		local name = player.Name
		if nameToUserId[name] then return end
		scannedPlayers[#scannedPlayers + 1] = name
		nameToUserId[name]          = player.UserId
		userIdToName[player.UserId] = name
		schedulePlayerDropdownRefresh()
	end

	local function unregisterPlayer(player)
		if not player or player.ClassName ~= "Player" then return end
		local name = player.Name
		if not nameToUserId[name] then return end
		nameToUserId[name]          = nil
		userIdToName[player.UserId] = nil
		local idx = table.find(scannedPlayers, name)
		if idx then
			table.remove(scannedPlayers, idx)
			schedulePlayerDropdownRefresh()
		end
	end

	local function scanPlayers()
		table.clear(scannedPlayers)
		table.clear(nameToUserId)
		table.clear(userIdToName)
		local lp   = localPlayer
		local list = Players:GetPlayers()
		for i = 1, #list do
			local player = list[i]
			if player ~= lp and player.ClassName == "Player" then
				local name = player.Name
				if not nameToUserId[name] then
					scannedPlayers[#scannedPlayers + 1] = name
					nameToUserId[name]          = player.UserId
					userIdToName[player.UserId] = name
				end
			end
		end
		refreshPlayerDropdownsNow()
	end

	local function initializePlayerScanning()
		scannerConns:Disconnect("PlayerAdded")
		scannerConns:Disconnect("PlayerRemoving")
		scanPlayers()
		scannerConns:Connect(Players.PlayerAdded, function(player)
			if player ~= localPlayer then
				registerPlayer(player)
			end
		end, "PlayerAdded")
		scannerConns:Connect(Players.PlayerRemoving, function(player)
			unregisterPlayer(player)
		end, "PlayerRemoving")
	end

	uiLE._cleanupScanners = function()
		if lpWaitConn and lpWaitConn.Connected then
			lpWaitConn:Disconnect()
		end
		lpWaitConn = nil
		scannerConns:Destroy()
		lastScannedChar = nil
	end

	local function unloadAll()
		if type(uiLE._stopSwitchWorker) == "function" then
			uiLE._stopSwitchWorker()
			uiLE._stopSwitchWorker = nil
		end
		if type(uiLE._cleanupScanners) == "function" then
			uiLE._cleanupScanners()
			uiLE._cleanupScanners = nil
		end
		table.clear(limbLowerCache)
		table.clear(limbPriorityCache)
		destroyActiveUI()
		if uiLE.controller then
			pcall(uiLE.controller.Destroy, uiLE.controller)
			uiLE.controller = nil
		end
	end

	local function ensureChangelogHelper()
		if globalEnv.ChangelogHelper then
			return globalEnv.ChangelogHelper
		end
		local M          = {}
		local changelogs = {}
		local tabHandle  = nil

		local function buildBoxes(sections)
			local boxes = {}
			if not sections then return boxes end
			for sIdx = 1, #sections do
				local sec   = sections[sIdx]
				local items = sec.items
				local desc  = ""
				if items and #items > 0 then
					local parts = {}
					for i = 1, #items do
						parts[i] = BULLET .. items[i]
					end
					desc = table.concat(parts, "\n")
				end
				boxes[#boxes + 1] = { title = sec.title, description = desc }
			end
			return boxes
		end

		local function showPopup(window, entry)
			if not window or not entry then return end
			local content = nil
			if entry.highlights and #entry.highlights > 0 then
				content = "Highlights:\n" .. BULLET .. table.concat(entry.highlights, "\n" .. BULLET)
			end
			local popup = {
				title       = entry.version or "Changelog",
				subtitle    = entry.date,
				content     = content,
				boxes       = buildBoxes(entry.sections),
				dismissable = true,
				options     = {
					{ text = "Close", style = "primary" },
					{
						text     = "Copy notes",
						style    = "neutral",
						callback = function()
							if setclipboard then
								local lines = { "# " .. (entry.version or "Changelog") }
								if entry.date then
									lines[#lines + 1] = "_" .. entry.date .. "_"
									lines[#lines + 1] = ""
								end
								local highlights = entry.highlights
								if highlights then
									lines[#lines + 1] = "## Highlights"
									for i = 1, #highlights do
										lines[#lines + 1] = "- " .. highlights[i]
									end
									lines[#lines + 1] = ""
								end
								local sections = entry.sections
								if sections then
									for i = 1, #sections do
										local s = sections[i]
										lines[#lines + 1] = "## " .. s.title
										local items = s.items
										if items then
											for j = 1, #items do
												lines[#lines + 1] = "- " .. items[j]
											end
										end
										lines[#lines + 1] = ""
									end
								end
								setclipboard(table.concat(lines, "\n"))
							end
						end,
					},
				},
			}
			pcall(window.Popup, window, popup)
		end

		local function createChangelogTab(window)
			if tabHandle then return tabHandle end
			if not window then return nil end
			local t = window:CreateTab({ name = "Changelog" })
			t:CreateSection({ name = "Releases" })
			for i = 1, #changelogs do
				local entry = changelogs[i]
				local title = entry.version or ("Release " .. i)
				local descr = entry.date or ""
				t:CreateButton({
					name        = title,
					description = descr,
					callback    = function()
						showPopup(window, entry)
						persistSeenVersion(entry.version)
					end,
				})
			end
			tabHandle = t
			return t
		end

		local function parseFullSemver(v)
			if not v then return nil end
			local major, minor, patch = string.match(normalizeVersion(v), "^(%d+)%.(%d+)%.?(%d*)$")
			return tonumber(major), tonumber(minor), tonumber(patch) or 0
		end

		local function significant(oldV, newV)
			if not newV then return false end
			if not oldV then return true end
			local o1, o2 = parseFullSemver(oldV)
			local n1, n2 = parseFullSemver(newV)
			if not (o1 and n1) then return true end
			if n1 > o1 then return true end
			if (n2 and o2) and n2 > o2 then return true end
			return false
		end

		M.Add = function(entry)
			table.insert(changelogs, 1, entry or {})
			tabHandle = nil
		end

		M.SetEntries = function(entries)
			table.clear(changelogs)
			if type(entries) == "table" then
				for i = 1, #entries do
					changelogs[i] = entries[i] or {}
				end
			end
			tabHandle = nil
		end

		M.Reset = function()
			table.clear(changelogs)
			tabHandle = nil
		end

		M.Register = function(window, opts)
			createChangelogTab(window)
			opts = opts or {}
			local latestRaw = changelogs[1] and changelogs[1].version
			if not latestRaw then return end
			local latest = normalizeVersion(latestRaw)
			local seen   = loadSeenVersion()

			local wantPopups = true
			if type(window.Get) == "function" then
				local okGet, gotVal = pcall(window.Get, window, "Changelog.ShowPopups")
				if okGet and gotVal ~= nil then
					wantPopups = gotVal
				end
			end

			if seen == latest then return end

			local entryToShow
			if seen == nil then
				local latestMajor, latestMinor = parseFullSemver(latest)
				for i = 1, #changelogs do
					local entry = changelogs[i]
					local major, minor, patch = parseFullSemver(entry.version)
					if major == latestMajor and minor == latestMinor and patch == 0 then
						entryToShow = entry
						break
					end
				end
				entryToShow = entryToShow or changelogs[1]
			else
				entryToShow = changelogs[1]
			end

			if entryToShow then
				if significant(seen, entryToShow.version) and wantPopups and opts.showPopupOnUpdate ~= false then
					local shouldNotify = true
					if entryToShow.notify ~= nil then shouldNotify = entryToShow.notify end
					if shouldNotify then
						pcall(window.Toast, window, { title = "New update: " .. (entryToShow.version or latest), subtitle = (entryToShow.date or "") })
						task.spawn(function()
							task.wait(0.18)
							showPopup(window, entryToShow)
						end)
					else
						pcall(window.Toast, window, { title = "Updated to " .. (entryToShow.version or latest) })
					end
					persistSeenVersion(entryToShow.version)
				else
					pcall(window.Toast, window, { title = "Updated: " .. (entryToShow.version or latest) })
					persistSeenVersion(entryToShow.version)
				end
			end
		end

		M.List = function() return changelogs end
		globalEnv.ChangelogHelper = M
		return M
	end

	local function loadRemoteChangelogs()
		local ch     = ensureChangelogHelper()
		local cached = uiLE._cachedChangelogData
		if type(cached) == "table" then
			ch.SetEntries(cached)
			return true
		end

		local content = fetchUrlList(CHANGELOG_URLS)
		if content then
			local success, data = pcall(HttpService.JSONDecode, HttpService, content)
			if success and type(data) == "table" then
				uiLE._cachedChangelogData = data
				ch.SetEntries(data)
				return true
			end
		end
		return false
	end

	local LOADING_SUBTITLES = {
		"multiply by delta",
		"working for the cia",
		"shoutout serene fr",
		"avis was here",
		"seizure causing soap?",
		"skids skid from skids",
	}
	local THEMES_V1      = { "Default", "AmberGlow", "Amethyst", "Bloom", "DarkBlue", "Green", "Light", "Ocean", "Serenity" }
	local THEMES_V2      = { "default", "cobalt", "ember", "amethyst", "frost", "rose" }
	local TRACER_ORIGINS = { "Bottom", "Center", "Mouse", "Top" }
	local DEATH_METHODS  = {
		{ label = "Health",        value = "Health" },
		{ label = "Humanoid.Died", value = "Died"   },
	}
	local NPC_DETECTION_MODES = {
		{ label = "Humanoid Only",       value = "Humanoid" },
		{ label = "Smart (No-Humanoid)", value = "Smart"    },
		{ label = "All (Dirs Only)",     value = "All"      },
	}
	local TEAM_MODES = {
		{ label = "None",           value = "none"      },
		{ label = "Different Team", value = "different" },
		{ label = "Same Team",      value = "same"      },
		{ label = "Whitelist",      value = "whitelist" },
		{ label = "Blacklist",      value = "blacklist" },
	}
	local LOD_TIERS = {
		{ label = "Near Range Features",   key = "ESP_NEAR_FLAGS"   },
		{ label = "Medium Range Features", key = "ESP_MEDIUM_FLAGS" },
		{ label = "Far Range Features",    key = "ESP_FAR_FLAGS"    },
	}
	local LOD_FEATURES = {
		{ name = "2D Box",     field = "Box"      },
		{ name = "3D Box",     field = "Box3D"    },
		{ name = "Tracer",     field = "Tracer"   },
		{ name = "Skeleton",   field = "Skeleton" },
		{ name = "Health Bar", field = "Health"   },
		{ name = "Label",      field = "Label"    },
	}

	local function notifyActiveUI(title, content, duration, useToast)
		local active = uiLE.activeUI
		local lib    = uiLE.uiLibrary
		if not active then return end
		if active.version == 1 then
			if lib and type(lib.Notify) == "function" then
				pcall(lib.Notify, lib, {
					Title    = title,
					Content  = content,
					Duration = duration or 4,
				})
			end
		else
			local w = active.Window
			if not w or w.unloaded then return end
			if useToast and type(w.Toast) == "function" then
				pcall(w.Toast, w, {
					title    = title,
					subtitle = content,
					duration = duration or 3.5,
				})
			elseif type(w.Notify) == "function" then
				pcall(w.Notify, w, {
					title    = title,
					content  = content,
					duration = duration or 4,
				})
			end
		end
	end

	local function buildLabeledDropdownOptions(defs, savedValue, fallbackLabel)
		local options      = table.create(#defs)
		local labelToValue = {}
		local defaultLabel = fallbackLabel
		for i = 1, #defs do
			local pair = defs[i]
			options[i]               = pair.label
			labelToValue[pair.label] = pair.value
			if pair.value == savedValue then
				defaultLabel = pair.label
			end
		end
		return options, labelToValue, defaultLabel
	end

	local function trimPatternInput(text)
		return type(text) == "string" and string.match(text, "^%s*(.-)%s*$") or ""
	end

	local uiBuilding = false
	local requestUISwitch

	local function buildUI(version, isSwitch)
		if uiBuilding then return end
		uiBuilding = true

		local okBuild, buildErr = pcall(function()
			local libURL = version == 1 and "https://sirius.menu/rayfield" or "https://sirius.menu/gen2"
			local libFn  = prefetchedLibFns[version]
			if not libFn then
				local _, fn = fetchLuaSource({ libURL })
				if fn then
					prefetchedLibFns[version] = fn
					libFn = fn
				end
			end
			if not libFn then
				notifyActiveUI("UI Switch Failed", "Could not load Rayfield Gen " .. tostring(version), 5, false)
				return
			end

			destroyActiveUI()

			saveUIVersion(version)
			uiLE.uiVersion = version

			globalEnv.RAYFIELD_SECURE = true
			if version == 1 then
				globalEnv.RAYFIELD_ASSET_ID = 84895246331982
			end

			local okRun, lib = pcall(libFn)
			if not (okRun and lib) then
				error("Failed to initialize Rayfield Gen " .. tostring(version))
			end
			uiLE.uiLibrary = lib

			local Rayfield = lib

			local Window
			if version == 1 then
				Window = Rayfield:CreateWindow({
					Name                   = "AXIOS",
					ScriptID               = "sid_k2rgzy25rkgy",
					LoadingTitle           = "AXIOS",
					LoadingSubtitle        = LOADING_SUBTITLES[math.random(#LOADING_SUBTITLES)],
					Theme                  = "Default",
					DisableRayfieldPrompts = true,
					ConfigurationSaving    = {
						Enabled    = true,
						FolderName = "LimbExtenderConfigs",
						FileName   = "Configuration",
					},
				})
			else
				Window = Rayfield:CreateWindow({
					name          = "AXIOS",
					subtitle      = LOADING_SUBTITLES[math.random(#LOADING_SUBTITLES)],
					theme         = "default",
					sidebarLayout = true,
					configuration = {
						autoSave     = true,
						autoLoad     = true,
						fileName     = "Configuration",
						customFolder = "LimbExtenderConfigs",
					},
				})
				uiLE.uiLibrary.Window = Window
			end

			uiLE.activeUI = { Window = Window, version = version }

			local function createSidebarSection(title)
				if version == 2 and type(Window.CreateSection) == "function" then
					pcall(Window.CreateSection, Window, { name = title })
				end
			end

			local function setElementLocked(handle, locked, reason)
				if version ~= 2 or not handle then return end
				if locked and type(handle.Lock) == "function" then
					pcall(handle.Lock, handle, reason)
				elseif not locked and type(handle.Unlock) == "function" then
					pcall(handle.Unlock, handle)
				end
			end

			local function createTab(name)
				if version == 1 then
					return Window:CreateTab(name)
				end
				return Window:CreateTab({ name = name })
			end

			local function createSection(tab, title)
				if version == 1 then
					tab:CreateSection(title)
				else
					tab:CreateSection({ name = title })
				end
			end

			local function createDivider(tab, text)
				if type(tab.CreateDivider) ~= "function" then return end
				if version == 1 then
					tab:CreateDivider()
				else
					tab:CreateDivider({ text = text })
				end
			end

			local function createToggle(tab, name, flag, default, customCallback, description)
				local saved = ctrl:Get(flag)
				local value = default == true
				if saved ~= nil then
					value = saved == true
				end
				local callbackFn = customCallback or function(v) ctrl:Set(flag, v) end
				if version == 1 then
					return tab:CreateToggle({
						Name         = name,
						Flag         = flag,
						CurrentValue = value,
						Callback     = callbackFn,
					})
				else
					return tab:CreateToggle({
						name        = name,
						description = description,
						flag        = flag,
						value       = value,
						callback    = callbackFn,
					})
				end
			end

			local function createSlider(tab, name, flag, range, increment, suffix, default, description, customCallback)
				local saved = ctrl:Get(flag)
				local value = saved
				if value == nil then
					value = default ~= nil and default or range[1]
				end
				local callbackFn = customCallback or function(v) ctrl:Set(flag, v) end
				if version == 1 then
					return tab:CreateSlider({
						Name         = name,
						Flag         = flag,
						CurrentValue = value,
						Range        = range,
						Increment    = increment,
						Suffix       = suffix or "",
						Callback     = callbackFn,
					})
				else
					return tab:CreateSlider({
						name        = name,
						description = description,
						flag        = flag,
						value       = value,
						range       = range,
						increment   = increment,
						suffix      = suffix or "",
						callback    = callbackFn,
					})
				end
			end

			local function createColorPicker(tab, name, flag, description)
				local color = ctrl:Get(flag) or Color3.new(1, 1, 1)
				if version == 1 then
					return tab:CreateColorPicker({
						Name     = name,
						Flag     = flag,
						Color    = color,
						Callback = function(v) ctrl:Set(flag, v) end,
					})
				else
					return tab:CreateColorPicker({
						name        = name,
						description = description,
						flag        = flag,
						color       = color,
						callback    = function(v) ctrl:Set(flag, v) end,
					})
				end
			end

			local function createKeybind(tab, name, flag, defaultKey, callback, description)
				if version == 1 then
					return tab:CreateKeybind({
						Name           = name,
						Flag           = flag,
						CurrentKeybind = defaultKey,
						HoldToInteract = false,
						Callback       = callback,
					})
				else
					return tab:CreateKeybind({
						name        = name,
						description = description,
						flag        = flag,
						value       = Enum.KeyCode[defaultKey] or Enum.KeyCode.L,
						hold        = false,
						callback    = callback,
					})
				end
			end

			local function createDropdown(tab, name, flag, options, defaultOption, multi, callback, placeholder, description)
				local wrappedCb = multi
					and function(sel) callback(normalizeMultiSelection(sel, placeholder)) end
					or  function(sel) callback(normalizeSingleSelection(sel)) end
				if version == 1 then
					local currentOption = defaultOption and (multi and defaultOption or { defaultOption }) or {}
					return tab:CreateDropdown({
						Name            = name,
						Flag            = flag,
						Options         = options,
						CurrentOption   = currentOption,
						MultipleOptions = multi or false,
						Callback        = wrappedCb,
					})
				else
					return tab:CreateDropdown({
						name        = name,
						description = description,
						flag        = flag,
						options     = options,
						value       = defaultOption,
						multiSelect = multi or false,
						callback    = wrappedCb,
					})
				end
			end

			local function createButton(tab, name, callback, description)
				if version == 1 then
					return tab:CreateButton({ Name = name, Callback = callback })
				else
					return tab:CreateButton({ name = name, description = description, callback = callback })
				end
			end

			local function createToggleRow(tab, items)
				local handles = table.create(#items)
				local container = tab
				if version == 2 and type(tab.CreateGroup) == "function" then
					local okGrp, grp = pcall(tab.CreateGroup, tab, { direction = "row" })
					if okGrp and grp and type(grp.CreateToggle) == "function" then
						container = grp
					end
				end
				for i = 1, #items do
					local item = items[i]
					handles[i] = createToggle(container, item.name, item.flag, item.default, item.callback, item.description)
				end
				return handles
			end

			local function createLodMatrix(tab)
				if version == 2 and type(tab.CreateGroup) == "function" then
					local okRow, rowGrp = pcall(tab.CreateGroup, tab, { direction = "row" })
					if okRow and rowGrp and type(rowGrp.CreateGroup) == "function" then
						for i = 1, #LOD_TIERS do
							local tier      = LOD_TIERS[i]
							local key       = tier.key
							local tierFlags = ctrl:Get(key)
							local hasTable  = type(tierFlags) == "table"
							local okCol, colGrp = pcall(rowGrp.CreateGroup, rowGrp, { direction = "column" })
							if okCol and colGrp and type(colGrp.CreateToggle) == "function" then
								local shortTitle = string.match(tier.label, "^(%S+)") or tier.label
								if type(colGrp.CreateSection) == "function" then
									colGrp:CreateSection({ name = shortTitle })
								end
								for j = 1, #LOD_FEATURES do
									local feature = LOD_FEATURES[j]
									local field   = feature.field
									createToggle(
										colGrp,
										feature.name,
										key .. "_" .. field,
										hasTable and tierFlags[field] == true,
										function(v)
											setLodFlag(key, field, v)
										end
									)
								end
							end
						end
						return
					end
				end

				for i = 1, #LOD_TIERS do
					local tier      = LOD_TIERS[i]
					local key       = tier.key
					local tierFlags = ctrl:Get(key)
					local hasTable  = type(tierFlags) == "table"
					createSection(tab, tier.label)
					for j = 1, #LOD_FEATURES do
						local feature = LOD_FEATURES[j]
						local field   = feature.field
						createToggle(
							tab,
							feature.name,
							key .. "_" .. field,
							hasTable and tierFlags[field] == true,
							function(v)
								setLodFlag(key, field, v)
							end
						)
					end
				end
			end

			local function createButtonRow(tab, buttons)
				if version == 2 and type(tab.CreateGroup) == "function" then
					local okGrp, grp = pcall(tab.CreateGroup, tab, { direction = "row" })
					if okGrp and grp and type(grp.CreateButton) == "function" then
						for i = 1, #buttons do
							local b = buttons[i]
							grp:CreateButton({
								name        = b.name,
								description = b.description,
								callback    = b.callback,
							})
						end
						return
					end
				end
				for i = 1, #buttons do
					local b = buttons[i]
					createButton(tab, b.name, b.callback, b.description)
				end
			end

			local function createParagraph(tab, title, content)
				if version == 1 then
					return tab:CreateParagraph({ Title = title, Content = content })
				elseif type(tab.CreateText) == "function" then
					return tab:CreateText({ name = title, text = content })
				end
				return nil
			end

			local function createInput(tab, name, flag, placeholder, currentValue, callback, description)
				if type(tab.CreateInput) ~= "function" then return nil end
				if version == 1 then
					return tab:CreateInput({
						Name                     = name,
						Flag                     = flag,
						CurrentValue             = currentValue or "",
						PlaceholderText          = placeholder or "",
						RemoveTextAfterFocusLost = false,
						Callback                 = callback,
					})
				else
					return tab:CreateInput({
						name        = name,
						description = description,
						flag        = flag,
						value       = currentValue or "",
						placeholder = placeholder or "",
						callback    = callback,
					})
				end
			end

			local Tabs = {}

			-- Extender
			createSidebarSection("Extender")
			Tabs.Hitbox  = createTab("Hitbox")
			Tabs.Players = createTab("Players")
			Tabs.NPCs    = createTab("NPCs")

			-- Hitbox tab
			createSection(Tabs.Hitbox, "Control")

			local modifyLimbsToggle = createToggle(
				Tabs.Hitbox,
				"Modify Limbs",
				"ModifyLimbs",
				isControllerRunning(),
				function(v)
					ctrl:Toggle(v == true)
				end
			)

			local function toggleLimbs()
				if uiBuilding then return end
				local nextState = not isControllerRunning()
				if modifyLimbsToggle then
					if type(modifyLimbsToggle.Set) == "function" then
						modifyLimbsToggle:Set(nextState)
					elseif type(modifyLimbsToggle.SetValue) == "function" then
						modifyLimbsToggle:SetValue(nextState)
					end
				end
				if isControllerRunning() ~= nextState then
					ctrl:Toggle(nextState)
				end
			end
			createKeybind(Tabs.Hitbox, "Toggle Keybind", "ToggleKeybind", "L", toggleLimbs)

			createSection(Tabs.Hitbox, "Limb")
			local currentTargetLimb = ctrl:Get("TARGET_LIMB") or "Head"
			local existingLimbs     = #scannedLimbs > 0 and table.clone(scannedLimbs) or { currentTargetLimb }
			if not scannedLimbSet[currentTargetLimb] and existingLimbs[1] ~= currentTargetLimb then
				table.insert(existingLimbs, 1, currentTargetLimb)
			end
			uiLE.targetLimbDropdown = createDropdown(Tabs.Hitbox, "Target Limb", "TARGET_LIMB",
				existingLimbs, currentTargetLimb, false, function(selected)
					if type(selected) == "string" and selected ~= "" then
						ctrl:Set("TARGET_LIMB", selected)
					end
				end)
			createSlider(Tabs.Hitbox, "Limb Size", "LIMB_SIZE", { 1, 30 }, 0.5, "", 15)
			createSlider(Tabs.Hitbox, "Limb Transparency", "LIMB_TRANSPARENCY", { 0, 1 }, 0.05, "", 0.7)
			createToggleRow(Tabs.Hitbox, {
				{ name = "Limb Collisions", flag = "LIMB_CAN_COLLIDE", default = false },
				{ name = "Limb CanTouch",   flag = "LIMB_CAN_TOUCH",   default = false },
			})

			createDivider(Tabs.Hitbox, "Scaling")
			createSection(Tabs.Hitbox, "Proximity Shrink")
			local shrinkRangeSlider
			local shrinkRateSlider
			local function syncShrinkLocks(enabled)
				setElementLocked(shrinkRangeSlider, not enabled, "Enable Proximity Shrink")
				setElementLocked(shrinkRateSlider, not enabled, "Enable Proximity Shrink")
			end
			createToggle(Tabs.Hitbox, "Shrink Enabled", "DYNAMIC_SCALE_ENABLED", true, function(v)
				ctrl:Set("DYNAMIC_SCALE_ENABLED", v)
				syncShrinkLocks(v == true)
			end, "Automatically scale down extended limbs when targets get close")
			shrinkRangeSlider = createSlider(Tabs.Hitbox, "Shrink Range", "DYNAMIC_SCALE_RANGE_MULT", { 0.2, 5 }, 0.1, "x", 1.5, "Multiplier on limb size controlling when shrink begins")
			shrinkRateSlider  = createSlider(Tabs.Hitbox, "Update Rate", "DYNAMIC_SCALE_UPDATE_RATE", { 5, 60 }, 1, "Hz", 8, "How often proximity scaling recalculates per second")
			syncShrinkLocks(ctrl:Get("DYNAMIC_SCALE_ENABLED") ~= false)

			createDivider(Tabs.Hitbox, "Targeting")
			createSection(Tabs.Hitbox, "Target Rules")
			local deathMethodDropdown
			local function syncDeathLock(enabled)
				setElementLocked(deathMethodDropdown, not enabled, "Enable Ignore Dead Targets")
			end
			createToggleRow(Tabs.Hitbox, {
				{ name = "ForceField Check",    flag = "FORCEFIELD_CHECK",       default = false },
				{
					name     = "Ignore Dead Targets",
					flag     = "STOP_TRACKING_ON_DEATH",
					default  = true,
					callback = function(v)
						ctrl:Set("STOP_TRACKING_ON_DEATH", v)
						syncDeathLock(v == true)
					end,
				},
			})

			local deathMethodOptions, deathOptionToMethod, defaultDeathLabel = buildLabeledDropdownOptions(
				DEATH_METHODS, ctrl:Get("DEATH_DETECT_METHOD") or "Health", "Health"
			)
			deathMethodDropdown = createDropdown(Tabs.Hitbox, "Death Detection", "DEATH_DETECT_METHOD", deathMethodOptions, defaultDeathLabel, false, function(selected)
				ctrl:Set("DEATH_DETECT_METHOD", deathOptionToMethod[selected] or "Health")
			end, nil, "Choose whether dead targets are detected via Health == 0 or Humanoid.Died")
			syncDeathLock(ctrl:Get("STOP_TRACKING_ON_DEATH") ~= false)

			-- Players tab
			createSection(Tabs.Players, "Players")
			createToggle(Tabs.Players, "Players", "PLAYER_ENABLED", true)
			if #scannedPlayers == 0 and next(nameToUserId) == nil then
				scanPlayers()
			end
			local function filterOnlinePlayerNames(entryList)
				if type(entryList) ~= "table" then return {} end
				local names = {}
				local seen  = {}
				for i = 1, #entryList do
					local item = entryList[i]
					local name = type(item) == "number" and userIdToName[item]
						or (type(item) == "string" and nameToUserId[item] ~= nil and item or nil)
					if name and not seen[name] then
						seen[name] = true
						names[#names + 1] = name
					end
				end
				return names
			end

			local savedPlayerWhitelistNames = filterOnlinePlayerNames(ctrl:Get("PLAYER_WHITELIST"))
			local savedPlayerBlacklistNames = filterOnlinePlayerNames(ctrl:Get("PLAYER_BLACKLIST"))
			local playerOptions             = #scannedPlayers > 0 and table.clone(scannedPlayers) or { NO_PLAYERS_PLACEHOLDER }

			local function buildUpdatedPlayerEntries(selectedNames)
				local entries = {}
				local seenIds = {}
				for i = 1, #selectedNames do
					local name = selectedNames[i]
					local uid  = nameToUserId[name]
					if uid then
						if not seenIds[uid] then
							seenIds[uid] = true
							entries[#entries + 1] = uid
						end
					elseif type(name) == "string" and name ~= "" and name ~= NO_PLAYERS_PLACEHOLDER then
						entries[#entries + 1] = name
					end
				end
				return entries
			end

			uiLE.whitelistPlayersDropdown = createDropdown(Tabs.Players, "Whitelist Players", "PLAYER_WHITELIST_DROPDOWN",
				playerOptions, savedPlayerWhitelistNames, true, function(selectedNames)
					ctrl:Set("PLAYER_WHITELIST", buildUpdatedPlayerEntries(selectedNames))
				end, NO_PLAYERS_PLACEHOLDER)

			uiLE.blacklistPlayersDropdown = createDropdown(Tabs.Players, "Blacklist Players", "PLAYER_BLACKLIST_DROPDOWN",
				playerOptions, savedPlayerBlacklistNames, true, function(selectedNames)
					ctrl:Set("PLAYER_BLACKLIST", buildUpdatedPlayerEntries(selectedNames))
				end, NO_PLAYERS_PLACEHOLDER)

			createSection(Tabs.Players, "Teams")
			local function syncTeamLocks(mode)
				setElementLocked(uiLE.whitelistTeamsDropdown, mode ~= "whitelist", "Set Team Filter to Whitelist")
				setElementLocked(uiLE.blacklistTeamsDropdown, mode ~= "blacklist", "Set Team Filter to Blacklist")
			end
			local teamModeOptions, teamOptionToMode, defaultTeamLabel = buildLabeledDropdownOptions(
				TEAM_MODES, ctrl:Get("TEAM_MODE") or "none", "None"
			)
			createDropdown(Tabs.Players, "Team Filter", "TEAM_MODE", teamModeOptions, defaultTeamLabel, false, function(selected)
				local mode = teamOptionToMode[selected] or "none"
				ctrl:Set("TEAM_MODE", mode)
				syncTeamLocks(mode)
			end, nil, "Filter targets by team relation, whitelist, or blacklist")

			local savedTeamWhitelist = ctrl:Get("TEAM_WHITELIST") or {}
			local savedTeamBlacklist = ctrl:Get("TEAM_BLACKLIST") or {}
			local teamOptions        = mergeSavedStringsIntoOptions(
				scannedTeams, savedTeamWhitelist, savedTeamBlacklist, NO_TEAMS_PLACEHOLDER
			)

			uiLE.whitelistTeamsDropdown = createDropdown(Tabs.Players, "Whitelist Teams", "TEAM_WHITELIST_DROPDOWN",
				teamOptions, savedTeamWhitelist, true, function(selected)
					ctrl:Set("TEAM_WHITELIST", selected)
				end, NO_TEAMS_PLACEHOLDER)

			uiLE.blacklistTeamsDropdown = createDropdown(Tabs.Players, "Blacklist Teams", "TEAM_BLACKLIST_DROPDOWN",
				teamOptions, savedTeamBlacklist, true, function(selected)
					ctrl:Set("TEAM_BLACKLIST", selected)
				end, NO_TEAMS_PLACEHOLDER)
			syncTeamLocks(ctrl:Get("TEAM_MODE") or "none")

			-- NPCs tab
			createSection(Tabs.NPCs, "Detection")
			createToggle(Tabs.NPCs, "NPCs", "NPC_ENABLED", false)

			local npcDetectOptions, npcDetectOptionToMode, defaultNpcDetectLabel = buildLabeledDropdownOptions(
				NPC_DETECTION_MODES, ctrl:Get("NPC_DETECTION_MODE") or "Humanoid", "Humanoid Only"
			)
			createDropdown(Tabs.NPCs, "NPC Detection", "NPC_DETECTION_MODE", npcDetectOptions, defaultNpcDetectLabel, false, function(selected)
				ctrl:Set("NPC_DETECTION_MODE", npcDetectOptionToMode[selected] or "Humanoid")
			end, nil, "Choose how NPCs are detected: Humanoid Only, Smart heuristics, or All models in explicit NPC Directories")

			createSection(Tabs.NPCs, "Directories")
			local knownNpcDirs   = {}
			local syncingNpcDirs = false

			local function getStringDirectories()
				local raw = type(ctrl.GetDirectories) == "function" and ctrl:GetDirectories() or {}
				local out = {}
				for i = 1, #raw do
					if type(raw[i]) == "string" and raw[i] ~= "" then
						out[#out + 1] = raw[i]
					end
				end
				return out
			end

			local function addKnownNpcDir(dir)
				if type(dir) == "string" and dir ~= "" and not table.find(knownNpcDirs, dir) then
					knownNpcDirs[#knownNpcDirs + 1] = dir
				end
			end

			local initialNpcDirs = getStringDirectories()
			for i = 1, #initialNpcDirs do
				addKnownNpcDir(initialNpcDirs[i])
			end

			local function syncNpcDirDropdown()
				if not uiLE.npcDirsDropdown then return end
				local active = getStringDirectories()
				for i = 1, #active do
					addKnownNpcDir(active[i])
				end
				local opts = (#knownNpcDirs > 0) and knownNpcDirs or { NO_DIRS_PLACEHOLDER }
				local sel  = (#active > 0) and active or { NO_DIRS_PLACEHOLDER }

				syncingNpcDirs = true
				pcall(uiLE.npcDirsDropdown.Refresh, uiLE.npcDirsDropdown, opts)
				if type(uiLE.npcDirsDropdown.Set) == "function" then
					pcall(uiLE.npcDirsDropdown.Set, uiLE.npcDirsDropdown, sel)
				end
				syncingNpcDirs = false
			end

			local npcDirOptions = #knownNpcDirs > 0 and knownNpcDirs or { NO_DIRS_PLACEHOLDER }
			local npcDirDefault = #initialNpcDirs > 0 and initialNpcDirs or { NO_DIRS_PLACEHOLDER }
			uiLE.npcDirsDropdown = createDropdown(Tabs.NPCs, "NPC Directories", nil,
				npcDirOptions, npcDirDefault, true, function(selected)
					if syncingNpcDirs then return end
					local chosen = type(selected) == "table" and selected or {}
					local chosenSet = {}
					for i = 1, #chosen do
						chosenSet[chosen[i]] = true
					end

					local current = getStringDirectories()
					local currentSet = {}
					for i = 1, #current do
						currentSet[current[i]] = true
					end

					if type(ctrl.RemoveDirectory) == "function" then
						for i = 1, #current do
							if not chosenSet[current[i]] then
								ctrl:RemoveDirectory(current[i])
							end
						end
					end

					if type(ctrl.AddDirectory) == "function" then
						for i = 1, #chosen do
							if not currentSet[chosen[i]] then
								ctrl:AddDirectory(chosen[i])
							end
						end
					end

					if #chosen == 0 and #knownNpcDirs == 0 and type(uiLE.npcDirsDropdown.Set) == "function" then
						syncingNpcDirs = true
						pcall(uiLE.npcDirsDropdown.Set, uiLE.npcDirsDropdown, { NO_DIRS_PLACEHOLDER })
						syncingNpcDirs = false
					end
				end, NO_DIRS_PLACEHOLDER, "Checked folders are actively scanned; uncheck all for workspace fallback")

			local addNpcDirInput
			local clearingNpcDirInput = false
			local function clearAddNpcDirInput()
				if addNpcDirInput and type(addNpcDirInput.Set) == "function" then
					clearingNpcDirInput = true
					pcall(addNpcDirInput.Set, addNpcDirInput, "")
					clearingNpcDirInput = false
				end
			end

			addNpcDirInput = createInput(Tabs.NPCs, "Add NPC Directory", nil, "e.g. Workspace.NPCs", "", function(text)
				if clearingNpcDirInput then return end
				local trimmed = trimPatternInput(text)
				if trimmed == "" then return end
				local norm = type(ctrl.NormalizeDirectoryPath) == "function" and ctrl:NormalizeDirectoryPath(trimmed) or trimmed
				if norm == "" then
					notifyActiveUI("NPC Directory", "Invalid directory path", 3, true)
					return
				end
				local current = getStringDirectories()
				if table.find(current, norm) then
					clearAddNpcDirInput()
					notifyActiveUI("NPC Directory", "Already active: " .. norm, 3, true)
					return
				end
				if type(ctrl.AddDirectory) == "function" then
					addKnownNpcDir(norm)
					ctrl:AddDirectory(norm)
					syncNpcDirDropdown()
					clearAddNpcDirInput()
					notifyActiveUI("NPC Directory", "Added " .. norm, 3, true)
				end
			end, "Dot-separated path to an NPC container (e.g. Workspace.NPCs)")

			createButtonRow(Tabs.NPCs, {
				{
					name        = "Remove Selected Directories",
					description = "Delete checked folders from the NPC directory list",
					callback    = function()
						local active = getStringDirectories()
						if #active == 0 then
							notifyActiveUI("NPC Directory", "No active directories selected to remove", 3, true)
							return
						end
						local removeSet = {}
						for i = 1, #active do
							removeSet[active[i]] = true
							if type(ctrl.RemoveDirectory) == "function" then
								ctrl:RemoveDirectory(active[i])
							end
						end
						for i = #knownNpcDirs, 1, -1 do
							if removeSet[knownNpcDirs[i]] then
								table.remove(knownNpcDirs, i)
							end
						end
						syncNpcDirDropdown()
						notifyActiveUI("NPC Directory", "Removed " .. tostring(#active) .. " directory(s)", 3, true)
					end,
				},
				{
					name        = "Clear Custom Directories",
					description = "Reset NPC scan list back to workspace fallback",
					callback    = function()
						local dirs = getStringDirectories()
						if #dirs == 0 and #knownNpcDirs == 0 then
							syncNpcDirDropdown()
							notifyActiveUI("NPC Directory", "No custom directories to clear", 3, true)
							return
						end
						if type(ctrl.RemoveDirectory) == "function" then
							for i = 1, #dirs do
								ctrl:RemoveDirectory(dirs[i])
							end
						end
						table.clear(knownNpcDirs)
						syncNpcDirDropdown()
						notifyActiveUI("NPC Directory", "Cleared custom NPC directories", 3, true)
					end,
				},
			})

			-- Visuals
			createSidebarSection("Visuals")
			Tabs.Chams = createTab("Chams")

			createSection(Tabs.Chams, "Highlight")
			createToggleRow(Tabs.Chams, {
				{ name = "Chams Enabled", flag = "CHAMS",               default = false },
				{ name = "Always On Top", flag = "CHAMS_ALWAYS_ON_TOP", default = false, description = "Render chams highlights through walls and geometry" },
			})

			createSection(Tabs.Chams, "Colors")
			if version == 1 then
				createColorPicker(Tabs.Chams, "Fill Color", "CHAMS_FILL_COLOR")
				createColorPicker(Tabs.Chams, "Outline Color", "CHAMS_OUTLINE_COLOR")
				createSlider(Tabs.Chams, "Fill Transparency", "CHAMS_FILL_TRANSPARENCY", { 0, 1 }, 0.05, "", 0.5)
				createSlider(Tabs.Chams, "Outline Transparency", "CHAMS_OUTLINE_TRANSPARENCY", { 0, 1 }, 0.05, "", 0.5)
			else
				local savedFillColor      = ctrl:Get("CHAMS_FILL_COLOR") or Color3.fromRGB(255, 255, 0)
				local savedOutlineColor   = ctrl:Get("CHAMS_OUTLINE_COLOR") or Color3.fromRGB(255, 255, 255)
				local savedFillTrans      = ctrl:Get("CHAMS_FILL_TRANSPARENCY")
				local savedOutlineTrans   = ctrl:Get("CHAMS_OUTLINE_TRANSPARENCY")
				local defaultFillAlpha    = 1 - (savedFillTrans ~= nil and savedFillTrans or 0.5)
				local defaultOutlineAlpha = 1 - (savedOutlineTrans ~= nil and savedOutlineTrans or 0.5)

				Tabs.Chams:CreateColorPicker({
					name        = "Fill Color",
					description = "Highlight fill tint and opacity",
					flag        = "CHAMS_FILL_COLOR",
					color       = savedFillColor,
					alpha       = defaultFillAlpha,
					callback    = function(color, alpha)
						if typeof(color) == "Color3" then
							ctrl:Set("CHAMS_FILL_COLOR", color)
						end
						if type(alpha) == "number" then
							ctrl:Set("CHAMS_FILL_TRANSPARENCY", math.clamp(1 - alpha, 0, 1))
						end
					end,
				})

				Tabs.Chams:CreateColorPicker({
					name        = "Outline Color",
					description = "Highlight outline tint and opacity",
					flag        = "CHAMS_OUTLINE_COLOR",
					color       = savedOutlineColor,
					alpha       = defaultOutlineAlpha,
					callback    = function(color, alpha)
						if typeof(color) == "Color3" then
							ctrl:Set("CHAMS_OUTLINE_COLOR", color)
						end
						if type(alpha) == "number" then
							ctrl:Set("CHAMS_OUTLINE_TRANSPARENCY", math.clamp(1 - alpha, 0, 1))
						end
					end,
				})
			end

			if isPC then
				Tabs.ESP = createTab("ESP")

				createSection(Tabs.ESP, "General")
				createToggle(Tabs.ESP, "Enabled", "ESP", true)

				local tracerOriginDropdown
				local offscreenDistSlider
				local function syncTracerLock(enabled)
					setElementLocked(tracerOriginDropdown, not enabled, "Enable Tracer")
				end
				local function syncOffscreenLock(enabled)
					setElementLocked(offscreenDistSlider, not enabled, "Enable Off-Screen Arrow")
				end

				createSection(Tabs.ESP, "Elements")
				createToggleRow(Tabs.ESP, {
					{ name = "2D Box", flag = "ESP_BOX",   default = true  },
					{ name = "3D Box", flag = "ESP_BOX3D", default = false },
				})
				createToggleRow(Tabs.ESP, {
					{
						name     = "Tracer",
						flag     = "ESP_TRACER",
						default  = true,
						callback = function(v)
							ctrl:Set("ESP_TRACER", v)
							syncTracerLock(v == true)
						end,
					},
					{ name = "Skeleton", flag = "ESP_SKELETON", default = true },
				})
				createToggleRow(Tabs.ESP, {
					{ name = "Health Bar", flag = "ESP_HEALTH", default = true },
					{ name = "Label",      flag = "ESP_LABEL",  default = true },
				})
				createToggleRow(Tabs.ESP, {
					{ name = "Distance Tag", flag = "ESP_DISTANCE", default = false },
					{
						name     = "Off-Screen Arrow",
						flag     = "ESP_OFFSCREEN_POINT",
						default  = true,
						callback = function(v)
							ctrl:Set("ESP_OFFSCREEN_POINT", v)
							syncOffscreenLock(v == true)
						end,
					},
				})

				local savedOrigin   = ctrl:Get("ESP_TRACER_ORIGIN")
				local defaultOrigin = (type(savedOrigin) == "string" and table.find(TRACER_ORIGINS, savedOrigin)) and savedOrigin or "Bottom"
				tracerOriginDropdown = createDropdown(Tabs.ESP, "Tracer Origin", "ESP_TRACER_ORIGIN", TRACER_ORIGINS, defaultOrigin, false, function(selected)
					if type(selected) == "string" and selected ~= "" then
						ctrl:Set("ESP_TRACER_ORIGIN", selected)
					end
				end)
				syncTracerLock(ctrl:Get("ESP_TRACER") ~= false)

				createSection(Tabs.ESP, "Styling")
				createColorPicker(Tabs.ESP, "Box / Tracer", "ESP_COLOR")
				createColorPicker(Tabs.ESP, "3D Box", "ESP_BOX3D_COLOR")
				createColorPicker(Tabs.ESP, "Skeleton", "ESP_SKELETON_COLOR")
				createColorPicker(Tabs.ESP, "Health (Full)", "ESP_HEALTH_COLOR")
				createColorPicker(Tabs.ESP, "Health (Empty)", "ESP_EMPTY_COLOR")
				createColorPicker(Tabs.ESP, "Text", "ESP_TEXT_COLOR")
				createSlider(Tabs.ESP, "Text Size", "ESP_TEXT_SIZE", { 8, 32 }, 1, "px", 16)

				createDivider(Tabs.ESP, "Level of Detail")
				createSection(Tabs.ESP, "Distance Thresholds")
				createParagraph(Tabs.ESP, "Level of Detail (LOD)",
					"Targets within Near use Near. " ..
					"Between Near and Medium uses Medium. " ..
					"Beyond Medium up to Max uses Far.")

				local nearDistSlider, medDistSlider, maxDistSlider
				local syncingDistances = false

				local function setSliderValue(elem, val)
					if not elem then return end
					if type(elem.Set) == "function" then
						pcall(elem.Set, elem, val)
					elseif type(elem.SetValue) == "function" then
						pcall(elem.SetValue, elem, val)
					end
				end

				local function getDist(flag, fallback)
					return tonumber(ctrl:Get(flag)) or fallback
				end

				local function applySlider(flag, handle, val)
					ctrl:Set(flag, val)
					setSliderValue(handle, val)
				end

				nearDistSlider = createSlider(Tabs.ESP, "Near", "ESP_NEAR_DISTANCE", { 50, 500 }, 10, "st", 100, "Max studs for the Near LOD feature set", function(v)
					ctrl:Set("ESP_NEAR_DISTANCE", v)
					if syncingDistances then return end
					syncingDistances = true
					local med = getDist("ESP_MEDIUM_DISTANCE", 250)
					local mx  = getDist("ESP_MAX_DISTANCE", 500)
					if v > med then
						med = math.clamp(v, 100, 1000)
						applySlider("ESP_MEDIUM_DISTANCE", medDistSlider, med)
					end
					if med > mx then
						mx = math.clamp(med, 100, 2000)
						applySlider("ESP_MAX_DISTANCE", maxDistSlider, mx)
					end
					syncingDistances = false
				end)

				medDistSlider = createSlider(Tabs.ESP, "Medium", "ESP_MEDIUM_DISTANCE", { 100, 1000 }, 10, "st", 250, "Max studs for the Medium LOD feature set", function(v)
					ctrl:Set("ESP_MEDIUM_DISTANCE", v)
					if syncingDistances then return end
					syncingDistances = true
					local near = getDist("ESP_NEAR_DISTANCE", 100)
					local mx   = getDist("ESP_MAX_DISTANCE", 500)
					if v < near then
						near = math.clamp(v, 50, 500)
						applySlider("ESP_NEAR_DISTANCE", nearDistSlider, near)
					end
					if v > mx then
						mx = math.clamp(v, 100, 2000)
						applySlider("ESP_MAX_DISTANCE", maxDistSlider, mx)
					end
					syncingDistances = false
				end)

				maxDistSlider = createSlider(Tabs.ESP, "Max", "ESP_MAX_DISTANCE", { 100, 2000 }, 50, "st", 500, "Hard cutoff beyond which ESP stops rendering", function(v)
					ctrl:Set("ESP_MAX_DISTANCE", v)
					if syncingDistances then return end
					syncingDistances = true
					local med  = getDist("ESP_MEDIUM_DISTANCE", 250)
					local near = getDist("ESP_NEAR_DISTANCE", 100)
					local off  = getDist("ESP_OFFSCREEN_MAX_DISTANCE", 500)
					if med > v then
						med = math.clamp(v, 100, 1000)
						applySlider("ESP_MEDIUM_DISTANCE", medDistSlider, med)
					end
					if near > med then
						near = math.clamp(med, 50, 500)
						applySlider("ESP_NEAR_DISTANCE", nearDistSlider, near)
					end
					if off > v then
						off = math.clamp(v, 50, 2000)
						applySlider("ESP_OFFSCREEN_MAX_DISTANCE", offscreenDistSlider, off)
					end
					syncingDistances = false
				end)

				offscreenDistSlider = createSlider(Tabs.ESP, "Off-Screen", "ESP_OFFSCREEN_MAX_DISTANCE", { 50, 2000 }, 25, "st", 500, "Max studs to draw off-screen arrows (capped by Max)", function(v)
					if syncingDistances then
						ctrl:Set("ESP_OFFSCREEN_MAX_DISTANCE", v)
						return
					end
					local mx = getDist("ESP_MAX_DISTANCE", 500)
					if v > mx then
						syncingDistances = true
						local clamped = math.clamp(mx, 50, 2000)
						applySlider("ESP_OFFSCREEN_MAX_DISTANCE", offscreenDistSlider, clamped)
						syncingDistances = false
					else
						ctrl:Set("ESP_OFFSCREEN_MAX_DISTANCE", v)
					end
				end)
				syncOffscreenLock(ctrl:Get("ESP_OFFSCREEN_POINT") ~= false)

				createDivider(Tabs.ESP, "LOD Tiers")
				createLodMatrix(Tabs.ESP)

				createSection(Tabs.ESP, "Performance")
				local occlusionFreqSlider
				local function syncOcclusionLock(enabled)
					setElementLocked(occlusionFreqSlider, not enabled, "Enable Occlusion Checking")
				end
				createToggle(Tabs.ESP, "Occlusion Checking", "ESP_OCCLUSION", false, function(v)
					ctrl:Set("ESP_OCCLUSION", v)
					syncOcclusionLock(v == true)
				end, "Raycast visibility checks to dim or hide occluded targets")
				occlusionFreqSlider = createSlider(Tabs.ESP, "Occlusion Frequency", "ESP_OCCLUSION_FREQUENCY", { 1, 20 }, 1, "frames", 4, "Frames between raycast occlusion updates (higher = faster)")
				syncOcclusionLock(ctrl:Get("ESP_OCCLUSION") == true)
			end

			-- System
			createSidebarSection("System")
			Tabs.Settings = createTab("Settings")

			createSection(Tabs.Settings, "Interface")

			local themes       = version == 1 and THEMES_V1 or THEMES_V2
			local defaultTheme = version == 1 and "Default" or "default"

			createDropdown(Tabs.Settings, "Current Theme", "CurrentTheme", themes, defaultTheme, false, function(selected)
				if type(selected) == "string" and selected ~= "" then
					if version == 1 then
						if type(Window.ModifyTheme) == "function" then
							pcall(Window.ModifyTheme, selected)
						end
					elseif type(Window.ChangeTheme) == "function" then
						pcall(Window.ChangeTheme, Window, selected)
					end
				end
			end)

			local switchLabel = version == 1 and "Switch to Gen2 UI" or "Switch to Gen1 UI"
			createButtonRow(Tabs.Settings, {
				{
					name        = switchLabel,
					description = "Swap between Rayfield Gen1 and Gen2 without losing controller state",
					callback    = function()
						requestUISwitch(version == 1 and 2 or 1)
					end,
				},
				{
					name        = "Unload AXIOS",
					description = "Tear down UI, scanners, and controller cleanly",
					callback    = function()
						task.defer(unloadAll)
					end,
				},
			})

			if version == 1 then
				pcall(Rayfield.LoadConfiguration, Rayfield)
			else
				local ch = ensureChangelogHelper()
				ch.Reset()
				loadRemoteChangelogs()
				ch.Register(Window, { showPopupOnUpdate = true })
			end
		end)

		uiBuilding = false
		if not okBuild then
			notifyActiveUI("AXIOS UI Error", tostring(buildErr), 5, false)
		elseif isSwitch then
			notifyActiveUI("AXIOS UI", "Switched to Rayfield Gen " .. tostring(version), 3, true)
		end
	end

	do
		local switchWorkerAlive    = true
		local pendingSwitchVersion = nil
		local switchWorkerThread   = coroutine.create(function()
			while switchWorkerAlive do
				local target = pendingSwitchVersion
				pendingSwitchVersion = nil
				if target ~= nil then
					buildUI(target, true)
				else
					coroutine.yield()
				end
			end
		end)
		coroutine.resume(switchWorkerThread)

		requestUISwitch = function(targetVersion)
			if not switchWorkerAlive then return end
			pendingSwitchVersion = targetVersion
			task.defer(function()
				if switchWorkerAlive and coroutine.status(switchWorkerThread) == "suspended" then
					task.spawn(switchWorkerThread)
				end
			end)
		end

		uiLE._stopSwitchWorker = function()
			switchWorkerAlive    = false
			pendingSwitchVersion = nil
			if coroutine.status(switchWorkerThread) == "suspended" then
				coroutine.resume(switchWorkerThread)
			end
		end
	end

	initializeLimbScanning()
	initializeTeamScanning()
	initializePlayerScanning()

	buildUI(initialVersion)
end)

uiLE.loading = false
