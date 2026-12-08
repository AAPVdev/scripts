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
	uiLE.activeUI  = nil
	uiLE.uiLibrary = nil
	if oldActive and oldActive.Window then
		pcall(oldActive.Window.Unload, oldActive.Window)
	end
end

local okBoot, bootErr = pcall(function()
	-- Services
	local Players          = cloneref(game:GetService("Players"))
	local UserInputService = cloneref(game:GetService("UserInputService"))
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
	local LIMB_EXTENDER_URL      = "https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/LimbExtender.lua"
	local RAYFIELD_URL           = "https://sirius.menu/gen2"
	local NO_TEAMS_PLACEHOLDER   = "(no teams found)"
	local NO_PLAYERS_PLACEHOLDER = "(no players online)"
	local NO_DIRS_PLACEHOLDER    = "(workspace fallback)"

	local bootHttpGet = (function()
		local ok, fn = pcall(function() return game.HttpGet end)
		return (ok and type(fn) == "function") and fn or nil
	end)()

	local httpRequestFn = (function()
		local candidates = {
			request,
			http_request,
			type(http) == "table" and http.request or nil,
		}
		for i = 1, #candidates do
			if type(candidates[i]) == "function" then
				return candidates[i]
			end
		end
		return nil
	end)()

	local cachedHttpMode = nil

	local function callGameHttpGet(url)
		return game:HttpGet(url)
	end

	local function tryHttpMode(mode, url)
		if mode == "namecall" then
			local ok, res = pcall(callGameHttpGet, url)
			if ok and type(res) == "string" and res ~= "" then return res end
		elseif mode == "cached" and bootHttpGet then
			local ok, res = pcall(bootHttpGet, game, url)
			if ok and type(res) == "string" and res ~= "" then return res end
		elseif mode == "request" and httpRequestFn then
			local ok, resp = pcall(httpRequestFn, { Url = url, Method = "GET" })
			if ok and type(resp) == "table" and type(resp.Body) == "string" and resp.Body ~= "" then
				local statusOk = (resp.Success ~= false) and (not resp.StatusCode or (resp.StatusCode >= 200 and resp.StatusCode < 300))
				if statusOk then return resp.Body end
			end
		end
		return nil
	end

	local function safeHttpGet(url)
		if type(url) ~= "string" or url == "" then return nil end
		if cachedHttpMode then
			return tryHttpMode(cachedHttpMode, url)
		end
		local modes = { "namecall", "cached", "request" }
		for i = 1, #modes do
			local res = tryHttpMode(modes[i], url)
			if res then
				cachedHttpMode = modes[i]
				return res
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

	local function fetchLuaFn(url)
		local source = safeHttpGet(url)
		return source and compileLua(source) or nil
	end

	local function safeLoadString(url)
		local fn = fetchLuaFn(url)
		if not fn then return nil end
		local okRun, result = pcall(fn)
		return okRun and result or nil
	end

	local prefetchedLibFn = nil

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
				uiLE.limbExtender = safeLoadString(LIMB_EXTENDER_URL)
			end)
		end

		spawnFetch(function()
			prefetchedLibFn = fetchLuaFn(RAYFIELD_URL)
		end)

		if pending > 0 and caller then
			yielded = true
			coroutine.yield()
		end
	end

	if not uiLE.limbExtender then return end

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

	local function safeRefreshDropdown(dropdown, list, fallbackItem)
		if not dropdown then return end
		local opts = (#list > 0) and list or { fallbackItem }
		pcall(dropdown.Refresh, dropdown, opts)
	end

	local function mergeSavedStringsIntoOptions(baseList, listA, listB, placeholder)
		local out  = {}
		local seen = {}
		local function addList(list)
			if type(list) ~= "table" then return end
			for i = 1, #list do
				local item = list[i]
				if type(item) == "string" and item ~= "" and item ~= placeholder and not seen[item] then
					seen[item]    = true
					out[#out + 1] = item
				end
			end
		end
		addList(baseList)
		addList(listA)
		addList(listB)
		if #out == 0 then
			out[1] = placeholder
		end
		return out
	end

	local function normalizeSingleSelection(sel)
		if type(sel) == "table" then
			return sel[1]
		end
		return sel
	end

	local function normalizeMultiSelection(sel, placeholder)
		local out = {}
		if type(sel) == "table" then
			for i = 1, #sel do
				local item = sel[i]
				if type(item) == "string" and item ~= placeholder then
					out[#out + 1] = item
				end
			end
		elseif type(sel) == "string" and sel ~= placeholder then
			out[1] = sel
		end
		return out
	end

	local lowerCache = {}
	local function getLowerCached(str)
		local l = lowerCache[str]
		if not l then
			l = string.lower(str)
			lowerCache[str] = l
		end
		return l
	end

	local function ciComparator(a, b)
		return getLowerCached(a) < getLowerCached(b)
	end

	local function createListScanner(comparator, onRefresh)
		local scanner = {
			list   = {},
			set    = {},
			queued = false,
		}

		function scanner:RefreshNow()
			self.queued = false
			table.sort(self.list, comparator)
			onRefresh(self.list, self.set)
		end

		function scanner:Schedule()
			if self.queued then return end
			self.queued = true
			task.defer(function()
				self:RefreshNow()
			end)
		end

		function scanner:Insert(item)
			if not item or self.set[item] then return false end
			self.set[item] = true
			self.list[#self.list + 1] = item
			return true
		end

		function scanner:Register(item)
			if self:Insert(item) then
				self:Schedule()
			end
		end

		function scanner:Unregister(item)
			if not item or not self.set[item] then return false end
			self.set[item] = nil
			local idx = table.find(self.list, item)
			if idx then
				table.remove(self.list, idx)
				self:Schedule()
			end
			return true
		end

		function scanner:Clear()
			table.clear(self.list)
			table.clear(self.set)
		end

		return scanner
	end

	local limbPriorityCache = {}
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

	local limbScanner = createListScanner(limbComparator, function(list, set)
		local currentTarget = ctrl:Get("TARGET_LIMB")
		if type(currentTarget) == "string" and currentTarget ~= "" and not set[currentTarget] then
			local withCurrent = table.clone(list)
			table.insert(withCurrent, 1, currentTarget)
			safeRefreshDropdown(uiLE.targetLimbDropdown, withCurrent, currentTarget)
			return
		end
		safeRefreshDropdown(uiLE.targetLimbDropdown, list, currentTarget or "Head")
	end)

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

	local scannerConns = ctrl:NewConnectionManager()

	local function scanCharacter(character)
		if character and character == lastScannedChar and character.Parent ~= nil then
			return
		end
		scannerConns:Disconnect("CharDesc")
		lastScannedChar = character
		if not character then return end

		limbScanner:Clear()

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
					local isPart      = child:IsA("BasePart")
					local isContainer = isPart or child:IsA("Model") or child:IsA("Folder")
					if isContainer then
						local fullPath = prefix == "" and child.Name or (prefix .. "." .. child.Name)
						if isPart then
							limbScanner:Insert(fullPath)
						end
						top              = top + 1
						nodeStack[top]   = child
						prefixStack[top] = fullPath
					end
				end
			end
		end

		limbScanner:RefreshNow()

		scannerConns:Connect(character.DescendantAdded, function(desc)
			if not character.Parent or not desc:IsA("BasePart") then return end
			if desc.Parent == character and limbScanner.set[desc.Name] then return end
			local path = resolveValidLimbPath(desc, character)
			if path then
				limbScanner:Register(path)
			end
		end, "CharDesc")
	end

	local function initializeLimbScanning()
		scannerConns:Disconnect("CharAdded")
		scannerConns:Disconnect("CharDesc")
		lastScannedChar = nil
		local refSig = ctrl.ReferenceCharacterChanged
		if typeof(refSig) == "RBXScriptSignal" then
			scannerConns:Connect(refSig, scanCharacter, "CharAdded")
			local current = ctrl:GetReferenceCharacter()
			if current then
				scanCharacter(current)
			end
		elseif localPlayer then
			scannerConns:Connect(localPlayer.CharacterAdded, scanCharacter, "CharAdded")
			if localPlayer.Character then
				scanCharacter(localPlayer.Character)
			end
		end
	end

	local teamScanner = createListScanner(ciComparator, function(list)
		safeRefreshDropdown(uiLE.whitelistTeamsDropdown, list, NO_TEAMS_PLACEHOLDER)
		safeRefreshDropdown(uiLE.blacklistTeamsDropdown, list, NO_TEAMS_PLACEHOLDER)
	end)

	local function initializeTeamScanning()
		scannerConns:Disconnect("TeamsAdded")
		scannerConns:Disconnect("TeamsRemoved")
		teamScanner:Clear()
		local children = TeamsService:GetChildren()
		for i = 1, #children do
			local team = children[i]
			if team.ClassName == "Team" then
				teamScanner:Insert(team.Name)
			end
		end
		teamScanner:RefreshNow()
		scannerConns:Connect(TeamsService.ChildAdded, function(child)
			if child.ClassName == "Team" then teamScanner:Register(child.Name) end
		end, "TeamsAdded")
		scannerConns:Connect(TeamsService.ChildRemoved, function(child)
			if child.ClassName == "Team" then teamScanner:Unregister(child.Name) end
		end, "TeamsRemoved")
	end

	local nameToUserId = {}
	local userIdToName = {}

	local playerScanner = createListScanner(ciComparator, function(list)
		safeRefreshDropdown(uiLE.whitelistPlayersDropdown, list, NO_PLAYERS_PLACEHOLDER)
		safeRefreshDropdown(uiLE.blacklistPlayersDropdown, list, NO_PLAYERS_PLACEHOLDER)
	end)

	local function insertPlayer(player)
		if not player or player.ClassName ~= "Player" then return false end
		local name = player.Name
		if nameToUserId[name] then return false end
		nameToUserId[name]          = player.UserId
		userIdToName[player.UserId] = name
		return playerScanner:Insert(name)
	end

	local function initializePlayerScanning()
		scannerConns:Disconnect("PlayerAdded")
		scannerConns:Disconnect("PlayerRemoving")
		playerScanner:Clear()
		table.clear(nameToUserId)
		table.clear(userIdToName)
		local lp   = localPlayer
		local list = Players:GetPlayers()
		for i = 1, #list do
			if list[i] ~= lp then
				insertPlayer(list[i])
			end
		end
		playerScanner:RefreshNow()
		scannerConns:Connect(Players.PlayerAdded, function(player)
			if player ~= localPlayer and insertPlayer(player) then
				playerScanner:Schedule()
			end
		end, "PlayerAdded")
		scannerConns:Connect(Players.PlayerRemoving, function(player)
			if not player or player.ClassName ~= "Player" then return end
			local name = player.Name
			if not nameToUserId[name] then return end
			nameToUserId[name]          = nil
			userIdToName[player.UserId] = nil
			playerScanner:Unregister(name)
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
		if type(uiLE._cleanupScanners) == "function" then
			uiLE._cleanupScanners()
			uiLE._cleanupScanners = nil
		end
		table.clear(lowerCache)
		table.clear(limbPriorityCache)
		destroyActiveUI()
		if uiLE.controller then
			pcall(uiLE.controller.Destroy, uiLE.controller)
			uiLE.controller = nil
		end
	end

	local LOADING_SUBTITLES = {
			"ESMIRINGHOY",
			"im filipino how could you tell",
			"goddamn discrete structures",
			"im ovulating",
			"im a stupid skid",
			"ching chang chong",
			"jenson's huang 😉",
			"ts so overrated",
			"yall this script is 3 years old",
	}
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
		{ label = "Near",   key = "ESP_NEAR_FLAGS"   },
		{ label = "Medium", key = "ESP_MEDIUM_FLAGS" },
		{ label = "Far",    key = "ESP_FAR_FLAGS"    },
	}
	local LOD_FEATURES = {
		{ name = "2D Box",     field = "Box"      },
		{ name = "3D Box",     field = "Box3D"    },
		{ name = "Tracer",     field = "Tracer"   },
		{ name = "Skeleton",   field = "Skeleton" },
		{ name = "Health", field = "Health"   },
		{ name = "Label",      field = "Label"    },
	}

	local function notifyActiveUI(title, content, duration, useToast)
		local active = uiLE.activeUI
		local w      = active and active.Window
		if not w or w.unloaded then return end
		if useToast and type(w.Toast) == "function" then
			pcall(w.Toast, w, { title = title, subtitle = content, duration = duration or 3.5 })
		elseif type(w.Notify) == "function" then
			pcall(w.Notify, w, { title = title, content = content, duration = duration or 4 })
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

	local function buildUI()
		local libFn = prefetchedLibFn or fetchLuaFn(RAYFIELD_URL)
		if not libFn then return end
		prefetchedLibFn = libFn

		destroyActiveUI()
		globalEnv.RAYFIELD_SECURE = true

		local okRun, Rayfield = pcall(libFn)
		if not (okRun and Rayfield) then
			error("Failed to initialize Rayfield Gen2")
		end
		uiLE.uiLibrary = Rayfield

		local Window = Rayfield:CreateWindow({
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
		uiLE.activeUI         = { Window = Window }

		local thisUI             = uiLE.activeUI
		local bootingUI          = true
		local pendingModifyLimbs = nil
		local reconcileLodFn     = nil
		local loadDepth          = 0

		local function flushBootAndConfig()
			if uiLE.activeUI ~= thisUI or ctrl._destroyed then return end
			if loadDepth > 0 then return end
			bootingUI = false
			if reconcileLodFn then
				reconcileLodFn()
			end
			if pendingModifyLimbs ~= nil then
				local want = pendingModifyLimbs
				pendingModifyLimbs = nil
				ctrl:Toggle(want)
			end
		end

		local origLoad = Window.Load
		if type(origLoad) == "function" then
			Window.Load = function(win, ...)
				if win == Window then
					loadDepth = loadDepth + 1
					bootingUI = true
					local ok, res = pcall(origLoad, win, ...)
					loadDepth = loadDepth - 1
					task.defer(flushBootAndConfig)
					if not ok then
						error(res)
					end
					return res
				end
				return origLoad(win, ...)
			end
		end

		local origShow = Window.Show
		if type(origShow) == "function" then
			Window.Show = function(win, ...)
				if win == Window and bootingUI then
					task.defer(flushBootAndConfig)
				end
				return origShow(win, ...)
			end
		end

		local function setElementLocked(handle, locked, reason)
			if not handle then return end
			if locked and type(handle.Lock) == "function" then
				pcall(handle.Lock, handle, reason)
			elseif not locked and type(handle.Unlock) == "function" then
				pcall(handle.Unlock, handle)
			end
		end

		local function createToggle(tab, name, flag, default, customCallback, description)
			local saved = ctrl:Get(flag)
			local value = saved ~= nil and (saved == true) or (default == true)
			return tab:CreateToggle({
				name        = name,
				description = description,
				flag        = flag,
				value       = value,
				callback    = customCallback or function(v) ctrl:Set(flag, v) end,
			})
		end

		local function createSlider(tab, name, flag, range, increment, suffix, default, description, customCallback)
			local saved = ctrl:Get(flag)
			local value = saved ~= nil and saved or (default ~= nil and default or range[1])
			return tab:CreateSlider({
				name        = name,
				description = description,
				flag        = flag,
				value       = value,
				range       = range,
				increment   = increment,
				suffix      = suffix or "",
				callback    = customCallback or function(v) ctrl:Set(flag, v) end,
			})
		end

		local function createColorPicker(tab, name, flag, description)
			return tab:CreateColorPicker({
				name        = name,
				description = description,
				flag        = flag,
				color       = ctrl:Get(flag) or Color3.new(1, 1, 1),
				callback    = function(v) ctrl:Set(flag, v) end,
			})
		end

		local function createDropdown(tab, name, flag, options, defaultOption, multi, callback, placeholder, description)
			local wrappedCb = multi
				and function(sel) callback(normalizeMultiSelection(sel, placeholder)) end
				or  function(sel) callback(normalizeSingleSelection(sel)) end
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

		local function createToggleRow(tab, items)
			local handles   = table.create(#items)
			local container = tab
			if type(tab.CreateGroup) == "function" then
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

		local function createButtonRow(tab, buttons)
			local container = tab
			if type(tab.CreateGroup) == "function" then
				local okGrp, grp = pcall(tab.CreateGroup, tab, { direction = "row" })
				if okGrp and grp and type(grp.CreateButton) == "function" then
					container = grp
				end
			end
			for i = 1, #buttons do
				container:CreateButton(buttons[i])
			end
		end

		local function createLodMatrix(tab)
			local okRow, rowGrp = pcall(tab.CreateGroup, tab, { direction = "row" })
			if not (okRow and rowGrp and type(rowGrp.CreateGroup) == "function") then return end
			for i = 1, #LOD_TIERS do
				local tier      = LOD_TIERS[i]
				local key       = tier.key
				local tierFlags = ctrl:Get(key)
				local hasTable  = type(tierFlags) == "table"
				local okCol, colGrp = pcall(rowGrp.CreateGroup, rowGrp, { direction = "column" })
				if okCol and colGrp and type(colGrp.CreateToggle) == "function" then
					colGrp:CreateSection({ name = tier.label })
					for j = 1, #LOD_FEATURES do
						local feature = LOD_FEATURES[j]
						local field   = feature.field
						createToggle(
							colGrp,
							feature.name,
							key .. "_" .. field,
							hasTable and tierFlags[field] == true,
							function(v) setLodFlag(key, field, v) end
						)
					end
				end
			end
		end

		local Tabs = {}

		-- Extender
		Window:CreateSection({ name = "Extender" })
		Tabs.Hitbox  = Window:CreateTab({ name = "Hitbox" })
		Tabs.Players = Window:CreateTab({ name = "Players" })
		Tabs.NPCs    = Window:CreateTab({ name = "NPCs" })

		-- Hitbox tab
		Tabs.Hitbox:CreateSection({ name = "Control" })

		local modifyLimbsToggle = createToggle(
			Tabs.Hitbox,
			"Modify Limbs",
			"ModifyLimbs",
			isControllerRunning(),
			function(v)
				local want = (v == true)
				if bootingUI then
					pendingModifyLimbs = want
					return
				end
				ctrl:Toggle(want)
			end
		)

		Tabs.Hitbox:CreateKeybind({
			name     = "Toggle Keybind",
			flag     = "ToggleKeybind",
			value    = Enum.KeyCode.L,
			hold     = false,
			callback = function()
				local current   = (bootingUI and pendingModifyLimbs ~= nil) and pendingModifyLimbs or isControllerRunning()
				local nextState = not current
				if bootingUI then
					pendingModifyLimbs = nextState
				end
				if modifyLimbsToggle then
					if type(modifyLimbsToggle.Set) == "function" then
						modifyLimbsToggle:Set(nextState)
					elseif type(modifyLimbsToggle.SetValue) == "function" then
						modifyLimbsToggle:SetValue(nextState)
					end
				end
				if not bootingUI and isControllerRunning() ~= nextState then
					ctrl:Toggle(nextState)
				end
			end,
		})

		Tabs.Hitbox:CreateSection({ name = "Limb" })
		local currentTargetLimb = ctrl:Get("TARGET_LIMB") or "Head"
		local existingLimbs     = #limbScanner.list > 0 and table.clone(limbScanner.list) or { currentTargetLimb }
		if not limbScanner.set[currentTargetLimb] and existingLimbs[1] ~= currentTargetLimb then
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
		createToggle(Tabs.Hitbox, "Limb CanTouch", "LIMB_CAN_TOUCH", false)

		Tabs.Hitbox:CreateDivider({ text = "Scaling" })
		Tabs.Hitbox:CreateSection({ name = "Proximity Shrink" })
		local shrinkRangeSlider, shrinkRateSlider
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

		Tabs.Hitbox:CreateDivider({ text = "Targeting" })
		Tabs.Hitbox:CreateSection({ name = "Target Rules" })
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
		Tabs.Players:CreateSection({ name = "Players" })
		createToggle(Tabs.Players, "Players", "PLAYER_ENABLED", true)
		if #playerScanner.list == 0 and next(nameToUserId) == nil then
			initializePlayerScanning()
		end

		local function filterOnlinePlayerNames(entryList)
			if type(entryList) ~= "table" then return {} end
			local names, seen = {}, {}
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

		local function buildUpdatedPlayerEntries(selectedNames)
			local entries, seenIds = {}, {}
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

		local savedPlayerWhitelistNames = filterOnlinePlayerNames(ctrl:Get("PLAYER_WHITELIST"))
		local savedPlayerBlacklistNames = filterOnlinePlayerNames(ctrl:Get("PLAYER_BLACKLIST"))
		local playerOptions             = #playerScanner.list > 0 and table.clone(playerScanner.list) or { NO_PLAYERS_PLACEHOLDER }

		uiLE.whitelistPlayersDropdown = createDropdown(Tabs.Players, "Whitelist Players", "PLAYER_WHITELIST_DROPDOWN",
			playerOptions, savedPlayerWhitelistNames, true, function(selectedNames)
				ctrl:Set("PLAYER_WHITELIST", buildUpdatedPlayerEntries(selectedNames))
			end, NO_PLAYERS_PLACEHOLDER)

		uiLE.blacklistPlayersDropdown = createDropdown(Tabs.Players, "Blacklist Players", "PLAYER_BLACKLIST_DROPDOWN",
			playerOptions, savedPlayerBlacklistNames, true, function(selectedNames)
				ctrl:Set("PLAYER_BLACKLIST", buildUpdatedPlayerEntries(selectedNames))
			end, NO_PLAYERS_PLACEHOLDER)

		Tabs.Players:CreateSection({ name = "Teams" })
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
			teamScanner.list, savedTeamWhitelist, savedTeamBlacklist, NO_TEAMS_PLACEHOLDER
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
		Tabs.NPCs:CreateSection({ name = "Detection" })
		createToggle(Tabs.NPCs, "NPCs", "NPC_ENABLED", false)

		local npcDetectOptions, npcDetectOptionToMode, defaultNpcDetectLabel = buildLabeledDropdownOptions(
			NPC_DETECTION_MODES, ctrl:Get("NPC_DETECTION_MODE") or "Humanoid", "Humanoid Only"
		)
		createDropdown(Tabs.NPCs, "NPC Detection", "NPC_DETECTION_MODE", npcDetectOptions, defaultNpcDetectLabel, false, function(selected)
			ctrl:Set("NPC_DETECTION_MODE", npcDetectOptionToMode[selected] or "Humanoid")
		end, nil, "Choose how NPCs are detected: Humanoid Only, Smart heuristics, or All models in explicit NPC Directories")

		Tabs.NPCs:CreateSection({ name = "Directories" })
		local knownNpcDirs   = {}
		local syncingNpcDirs = false

		local function getStringDirectories()
			local raw = ctrl:GetDirectories()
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
				local chosen    = type(selected) == "table" and selected or {}
				local chosenSet = {}
				for i = 1, #chosen do chosenSet[chosen[i]] = true end

				local current    = getStringDirectories()
				local currentSet = {}
				for i = 1, #current do currentSet[current[i]] = true end

				for i = 1, #current do
					if not chosenSet[current[i]] then ctrl:RemoveDirectory(current[i]) end
				end
				for i = 1, #chosen do
					if not currentSet[chosen[i]] then ctrl:AddDirectory(chosen[i]) end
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

		addNpcDirInput = Tabs.NPCs:CreateInput({
			name        = "Add NPC Directory",
			description = "Dot-separated path to an NPC container (e.g. Workspace.NPCs)",
			value       = "",
			placeholder = "e.g. Workspace.NPCs",
			callback    = function(text)
				if clearingNpcDirInput then return end
				local trimmed = trimPatternInput(text)
				if trimmed == "" then return end
				local norm = ctrl:NormalizeDirectoryPath(trimmed)
				if norm == "" then
					notifyActiveUI("NPC Directory", "Invalid directory path", 3, true)
					return
				end
				if table.find(getStringDirectories(), norm) then
					clearAddNpcDirInput()
					notifyActiveUI("NPC Directory", "Already active: " .. norm, 3, true)
					return
				end
				addKnownNpcDir(norm)
				ctrl:AddDirectory(norm)
				syncNpcDirDropdown()
				clearAddNpcDirInput()
				notifyActiveUI("NPC Directory", "Added " .. norm, 3, true)
			end,
		})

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
						ctrl:RemoveDirectory(active[i])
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
					for i = 1, #dirs do
						ctrl:RemoveDirectory(dirs[i])
					end
					table.clear(knownNpcDirs)
					syncNpcDirDropdown()
					notifyActiveUI("NPC Directory", "Cleared custom NPC directories", 3, true)
				end,
			},
		})

		-- Visuals
		Window:CreateSection({ name = "Visuals" })
		Tabs.Chams = Window:CreateTab({ name = "Chams" })

		Tabs.Chams:CreateSection({ name = "Highlight" })
		createToggleRow(Tabs.Chams, {
			{ name = "Chams Enabled", flag = "CHAMS",               default = false },
			{ name = "Always On Top", flag = "CHAMS_ALWAYS_ON_TOP", default = false, description = "Render chams highlights through walls and geometry" },
		})

		Tabs.Chams:CreateSection({ name = "Colors" })
		local function createChamsColorPicker(name, colorFlag, transFlag, defaultColor, desc)
			local savedTrans = ctrl:Get(transFlag)
			Tabs.Chams:CreateColorPicker({
				name        = name,
				description = desc,
				flag        = colorFlag,
				color       = ctrl:Get(colorFlag) or defaultColor,
				alpha       = 1 - (savedTrans ~= nil and savedTrans or 0.5),
				callback    = function(color, alpha)
					if typeof(color) == "Color3" then ctrl:Set(colorFlag, color) end
					if type(alpha) == "number" then ctrl:Set(transFlag, math.clamp(1 - alpha, 0, 1)) end
				end,
			})
		end
		createChamsColorPicker("Fill Color", "CHAMS_FILL_COLOR", "CHAMS_FILL_TRANSPARENCY", Color3.fromRGB(255, 255, 0), "Highlight fill tint and opacity")
		createChamsColorPicker("Outline Color", "CHAMS_OUTLINE_COLOR", "CHAMS_OUTLINE_TRANSPARENCY", Color3.fromRGB(255, 255, 255), "Highlight outline tint and opacity")

		if isPC then
			Tabs.ESP = Window:CreateTab({ name = "ESP" })

			Tabs.ESP:CreateSection({ name = "General" })
			createToggle(Tabs.ESP, "Enabled", "ESP", true)

			local tracerOriginDropdown, offscreenDistSlider
			local function syncTracerLock(enabled)
				setElementLocked(tracerOriginDropdown, not enabled, "Enable Tracer")
			end
			local function syncOffscreenLock(enabled)
				setElementLocked(offscreenDistSlider, not enabled, "Enable Off-Screen Arrow")
			end

			Tabs.ESP:CreateSection({ name = "Elements" })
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
				{ name = "Health", flag = "ESP_HEALTH", default = true },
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

			Tabs.ESP:CreateSection({ name = "Styling" })
			createColorPicker(Tabs.ESP, "Box / Tracer", "ESP_COLOR")
			createColorPicker(Tabs.ESP, "3D Box", "ESP_BOX3D_COLOR")
			createColorPicker(Tabs.ESP, "Skeleton", "ESP_SKELETON_COLOR")
			createColorPicker(Tabs.ESP, "Health (Full)", "ESP_HEALTH_COLOR")
			createColorPicker(Tabs.ESP, "Health (Empty)", "ESP_EMPTY_COLOR")
			createColorPicker(Tabs.ESP, "Text", "ESP_TEXT_COLOR")
			createSlider(Tabs.ESP, "Text Size", "ESP_TEXT_SIZE", { 8, 32 }, 1, "px", 16)

			Tabs.ESP:CreateDivider({ text = "Level of Detail" })
			Tabs.ESP:CreateSection({ name = "Distance Thresholds" })
			if type(Tabs.ESP.CreateText) == "function" then
				Tabs.ESP:CreateText({
					name = "Level of Detail (LOD)",
					text = "Targets within Near use Near. Between Near and Medium uses Medium. Beyond Medium up to Max uses Far.",
				})
			end

			local nearDistSlider, medDistSlider, maxDistSlider
			local syncingDistances = false

			local function applySlider(flag, handle, val)
				ctrl:Set(flag, val)
				if not handle then return end
				if type(handle.Set) == "function" then
					pcall(handle.Set, handle, val)
				elseif type(handle.SetValue) == "function" then
					pcall(handle.SetValue, handle, val)
				end
			end

			local function clampLodDistances(changedFlag, v)
				if changedFlag ~= nil then
					ctrl:Set(changedFlag, v)
				end
				if bootingUI or syncingDistances then return end
				syncingDistances = true
				local near = tonumber(ctrl:Get("ESP_NEAR_DISTANCE")) or 100
				local med  = tonumber(ctrl:Get("ESP_MEDIUM_DISTANCE")) or 250
				local mx   = tonumber(ctrl:Get("ESP_MAX_DISTANCE")) or 500
				local off  = tonumber(ctrl:Get("ESP_OFFSCREEN_MAX_DISTANCE")) or 500

				if changedFlag == "ESP_NEAR_DISTANCE" then
					if near > med then med = math.clamp(near, 100, 1000); applySlider("ESP_MEDIUM_DISTANCE", medDistSlider, med) end
					if med > mx then mx = math.clamp(med, 100, 2000); applySlider("ESP_MAX_DISTANCE", maxDistSlider, mx) end
				elseif changedFlag == "ESP_MEDIUM_DISTANCE" then
					if med < near then near = math.clamp(med, 50, 500); applySlider("ESP_NEAR_DISTANCE", nearDistSlider, near) end
					if med > mx then mx = math.clamp(med, 100, 2000); applySlider("ESP_MAX_DISTANCE", maxDistSlider, mx) end
				elseif changedFlag == "ESP_MAX_DISTANCE" then
					if med > mx then med = math.clamp(mx, 100, 1000); applySlider("ESP_MEDIUM_DISTANCE", medDistSlider, med) end
					if near > med then near = math.clamp(med, 50, 500); applySlider("ESP_NEAR_DISTANCE", nearDistSlider, near) end
					if off > mx then off = math.clamp(mx, 50, 2000); applySlider("ESP_OFFSCREEN_MAX_DISTANCE", offscreenDistSlider, off) end
				elseif changedFlag == "ESP_OFFSCREEN_MAX_DISTANCE" then
					if off > mx then
						applySlider("ESP_OFFSCREEN_MAX_DISTANCE", offscreenDistSlider, math.clamp(mx, 50, 2000))
					end
				else
					if near > med then med = math.clamp(near, 100, 1000); applySlider("ESP_MEDIUM_DISTANCE", medDistSlider, med) end
					if med > mx then mx = math.clamp(med, 100, 2000); applySlider("ESP_MAX_DISTANCE", maxDistSlider, mx) end
					if off > mx then off = math.clamp(mx, 50, 2000); applySlider("ESP_OFFSCREEN_MAX_DISTANCE", offscreenDistSlider, off) end
				end
				syncingDistances = false
			end
			reconcileLodFn = clampLodDistances

			nearDistSlider = createSlider(Tabs.ESP, "Near", "ESP_NEAR_DISTANCE", { 50, 500 }, 10, "st", 100, "Max studs for the Near LOD feature set", function(v)
				clampLodDistances("ESP_NEAR_DISTANCE", v)
			end)
			medDistSlider = createSlider(Tabs.ESP, "Medium", "ESP_MEDIUM_DISTANCE", { 100, 1000 }, 10, "st", 250, "Max studs for the Medium LOD feature set", function(v)
				clampLodDistances("ESP_MEDIUM_DISTANCE", v)
			end)
			maxDistSlider = createSlider(Tabs.ESP, "Max", "ESP_MAX_DISTANCE", { 100, 2000 }, 50, "st", 500, "Hard cutoff beyond which ESP stops rendering", function(v)
				clampLodDistances("ESP_MAX_DISTANCE", v)
			end)
			offscreenDistSlider = createSlider(Tabs.ESP, "Off-Screen", "ESP_OFFSCREEN_MAX_DISTANCE", { 50, 2000 }, 25, "st", 500, "Max studs to draw off-screen arrows (capped by Max)", function(v)
				clampLodDistances("ESP_OFFSCREEN_MAX_DISTANCE", v)
			end)
			syncOffscreenLock(ctrl:Get("ESP_OFFSCREEN_POINT") ~= false)

			Tabs.ESP:CreateDivider({ text = "LOD Tiers" })
			createLodMatrix(Tabs.ESP)

			Tabs.ESP:CreateSection({ name = "Performance" })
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
		Window:CreateSection({ name = "System" })
		Tabs.Settings = Window:CreateTab({ name = "Settings" })

		Tabs.Settings:CreateSection({ name = "Interface" })
		createDropdown(Tabs.Settings, "Current Theme", "CurrentTheme", THEMES_V2, "default", false, function(selected)
			if type(selected) == "string" and selected ~= "" and type(Window.ChangeTheme) == "function" then
				pcall(Window.ChangeTheme, Window, selected)
			end
		end)

		Tabs.Settings:CreateButton({
			name        = "Unload AXIOS",
			description = "Tear down UI, scanners, and controller cleanly",
			callback    = function()
				task.defer(unloadAll)
			end,
		})

		if task.delay then
			task.delay(5, function()
				if bootingUI and loadDepth == 0 then
					flushBootAndConfig()
				end
			end)
		end
	end

	initializeLimbScanning()
	initializeTeamScanning()
	initializePlayerScanning()

	buildUI()
end)

uiLE.loading = false
