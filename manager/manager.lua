local cloneref = type(cloneref) == "function" and cloneref or function(obj) return obj end

-- Services
local Players   = cloneref(game:GetService("Players"))
local Workspace = cloneref(game:GetService("Workspace"))
local Terrain   = Workspace.Terrain

-- Constants / Config
local MAX_PENDING_NPC_WATCHES = 128
local LIMB_REFRESH_SYNC_CAP   = 24
local DESC_SCAN_SLICE         = 250
local DEAD_STATE              = Enum.HumanoidStateType.Dead

local globalEnv = type(getgenv) == "function" and getgenv() or _G
local util      = globalEnv.limbExtenderData and globalEnv.limbExtenderData.util

local NON_CONTAINER_CLASSES = {
	Part            = true,
	MeshPart        = true,
	WedgePart       = true,
	CornerWedgePart = true,
	TrussPart       = true,
	UnionOperation  = true,
	Seat            = true,
	VehicleSeat     = true,
	SpawnLocation   = true,
	Decal           = true,
	Texture         = true,
	Attachment      = true,
	Motor6D         = true,
	Weld            = true,
	WeldConstraint  = true,
	Sound           = true,
	ParticleEmitter = true,
	PointLight      = true,
	SpotLight       = true,
	SurfaceLight    = true,
	Script          = true,
	LocalScript     = true,
	ModuleScript    = true,
	NumberValue     = true,
	StringValue     = true,
	BoolValue       = true,
	ObjectValue     = true,
	IntValue        = true,
	SpecialMesh     = true,
	SurfaceGui      = true,
	BillboardGui    = true,
	Beam            = true,
	Trail           = true,
}

-- State
local localPlayer = Players.LocalPlayer

local function isLiveInstance(inst)
	if typeof(inst) ~= "Instance" then return false end
	local p = inst.Parent
	if p == nil then return false end
	if p == game then return true end
	local cn = p.ClassName
	if cn == "Workspace" or cn == "Players" then return true end
	return inst:IsDescendantOf(game)
end

local function isParented(inst)
	return inst ~= nil and inst.Parent ~= nil
end

local resolveCharacterRoot = util.ResolveCharacterRoot
local isEmptyList          = util.IsEmptyList

local function normalizeNPCDetectionMode(mode)
	if mode == "Smart" or mode == "All" then
		return mode
	end
	return "Humanoid"
end

local function hasBasePartChild(model, name)
	local c = model:FindFirstChild(name)
	return c ~= nil and c:IsA("BasePart")
end

local function hasHealthMarker(model)
	if type(model:GetAttribute("Health")) == "number"
		or type(model:GetAttribute("HP")) == "number"
		or type(model:GetAttribute("MaxHealth")) == "number" then
		return true
	end
	local h = model:FindFirstChild("Health") or model:FindFirstChild("HP")
	return h ~= nil and (h.ClassName == "NumberValue" or h.ClassName == "IntValue")
end

local function matchesHeuristicNPC(model, isWorkspaceFallback, targetLimbSeg)
	-- Tier 1: Standard rig anatomy without Humanoid (direct-child C calls, 0 allocs)
	local hasHead = hasBasePartChild(model, "Head")
	local hasHRP  = hasBasePartChild(model, "HumanoidRootPart")
	if hasHead and (hasHRP or hasBasePartChild(model, "UpperTorso") or hasBasePartChild(model, "Torso") or hasBasePartChild(model, "LowerTorso")) then
		return true
	end
	if hasHRP and (hasBasePartChild(model, "UpperTorso") or hasBasePartChild(model, "Torso")) then
		return true
	end

	-- Tier 2: AnimationController-driven custom rig (monsters, skinned meshes)
	if model:FindFirstChildOfClass("AnimationController") ~= nil then
		if not isWorkspaceFallback then
			return true
		end
		if hasHead or hasHRP
			or (targetLimbSeg and hasBasePartChild(model, targetLimbSeg))
			or hasHealthMarker(model) then
			return true
		end
	end

	return false
end

local function disconnectConn(conn)
	if conn and conn.Connected then
		conn:Disconnect()
	end
	return nil
end

local ConnectionManager = {}
ConnectionManager.__index = ConnectionManager

function ConnectionManager.new()
	return setmetatable({ _conns = {} }, ConnectionManager)
end

function ConnectionManager:Track(conn, label)
	if not conn then return nil end
	local conns = self._conns
	if label ~= nil then
		local prev = conns[label]
		if prev and prev ~= conn and prev.Connected then
			prev:Disconnect()
		end
		conns[label] = conn
	else
		conns[conn] = conn
	end
	return conn
end

function ConnectionManager:Connect(signal, fn, label)
	if not signal or not fn then return nil end
	return self:Track(signal:Connect(fn), label)
end

function ConnectionManager:Disconnect(label)
	if label == nil then return end
	local conn = self._conns[label]
	if not conn then return end
	self._conns[label] = nil
	if conn.Connected then conn:Disconnect() end
end

function ConnectionManager:DisconnectAll()
	local conns = self._conns
	for _, conn in conns do
		if conn.Connected then conn:Disconnect() end
	end
	table.clear(conns)
end

function ConnectionManager:Destroy()
	self:DisconnectAll()
end

local DEFAULTS = {
	PLAYER_ENABLED         = true,
	NPC_ENABLED            = false,
	NPC_FILTER             = nil,
	NPC_DIRECTORIES        = {},

	ON_CHARACTER_ADDED     = nil,
	ON_CHARACTER_REMOVING  = nil,
	ON_NPC_ADDED           = nil,
	ON_NPC_REMOVING        = nil,

	TARGET_LIMB            = nil,
	FORCEFIELD_CHECK       = false,
	STOP_TRACKING_ON_DEATH = true,
	DEATH_DETECT_METHOD    = "Health",
	NPC_DETECTION_MODE     = "Humanoid",
	CUSTOM_HEALTH_CHECK    = nil,
	CUSTOM_DEATH_EVENTS    = false,
	ON_LIMB_READY          = nil,
	ON_LIMB_LOST           = nil,
	ON_TARGET_REVIVED      = nil,

	NPC_SPAWN_WAIT_TIMEOUT = 5,

	GET_PLAYER_FROM_CHARACTER = nil,
	CUSTOM_CHARACTER_SYSTEM   = false,

	TEAM_MODE            = "none",
	CUSTOM_TEAM_RESOLVER = nil,
	TEAM_WHITELIST       = nil,
	TEAM_BLACKLIST       = nil,
	PLAYER_WHITELIST     = nil,
	PLAYER_BLACKLIST     = nil,
}

local FILTER_TABLE_KEYS = {
	TEAM_WHITELIST   = true,
	TEAM_BLACKLIST   = true,
	PLAYER_WHITELIST = true,
	PLAYER_BLACKLIST = true,
	NPC_DIRECTORIES  = true,
}

local function normalizeDirectoryPath(path)
	path = tostring(path or "")
	path = string.gsub(path, "^%s+", "")
	path = string.gsub(path, "%s+$", "")
	path = string.gsub(path, "^game:GetService%(%s*['\"]([^'\"]+)['\"]%s*%)", "%1")
	path = string.gsub(path, "^game%.", "")

	if string.lower(string.sub(path, 1, 9)) == "workspace" then
		local nextChar = string.sub(path, 10, 10)
		if nextChar == "" or nextChar == "." or nextChar == ":" or nextChar == "[" then
			path = "Workspace" .. string.sub(path, 10)
		end
	end

	path = string.gsub(path, ":%s*WaitForChild%(%s*['\"]([^'\"]+)['\"]%s*%)", ".%1")
	path = string.gsub(path, ":%s*FindFirstChild%(%s*['\"]([^'\"]+)['\"]%s*%)", ".%1")
	path = string.gsub(path, "%[%s*['\"]([^'\"]+)['\"]%s*%]", ".%1")
	path = string.gsub(path, "%.+", ".")
	path = string.gsub(path, "^%.", "")
	path = string.gsub(path, "%.$", "")

	return path
end

local function sanitizeDirectoryList(list)
	if type(list) ~= "table" then return {} end
	local out  = {}
	local seen = {}
	for i = 1, #list do
		local entry = list[i]
		if type(entry) == "string" then
			local norm = normalizeDirectoryPath(entry)
			if norm ~= "" and not seen[norm] then
				seen[norm]     = true
				out[#out + 1]  = norm
			end
		elseif typeof(entry) == "Instance" and not seen[entry] then
			seen[entry]   = true
			out[#out + 1] = entry
		end
	end
	return out
end

local function areListsEqual(a, b)
	if a == b then return true end
	if isEmptyList(a) and isEmptyList(b) then return true end
	if type(a) ~= "table" or type(b) ~= "table" then return false end
	local n = #a
	if n ~= #b then return false end
	for i = 1, n do
		if a[i] ~= b[i] then return false end
	end
	return true
end

local function mergeSettings(user)
	local s = table.clone(DEFAULTS)
	if type(user) == "table" then
		for k, v in user do
			if k == "NPC_DIRECTORIES" then
				s[k] = sanitizeDirectoryList(v)
			elseif FILTER_TABLE_KEYS[k] and type(v) == "table" then
				s[k] = table.clone(v)
			else
				s[k] = v
			end
		end
	end

	if type(s.NPC_DIRECTORIES) ~= "table" then
		s.NPC_DIRECTORIES = {}
	elseif not (type(user) == "table" and type(user.NPC_DIRECTORIES) == "table") then
		s.NPC_DIRECTORIES = table.clone(s.NPC_DIRECTORIES)
	end

	s.NPC_DETECTION_MODE = normalizeNPCDetectionMode(s.NPC_DETECTION_MODE)

	return s
end

local function compilePlayerList(list)
	if type(list) ~= "table" or #list == 0 then return nil end
	local byId, byName, byInst = {}, {}, {}
	for i = 1, #list do
		local entry = list[i]
		local t = type(entry)
		if t == "number" then
			byId[entry] = true
		elseif t == "string" then
			byName[entry] = true
		elseif typeof(entry) == "Instance" and entry.ClassName == "Player" then
			byInst[entry] = true
		end
	end
	return { byId = byId, byName = byName, byInst = byInst }
end

local function compileTeamList(list)
	if type(list) ~= "table" or #list == 0 then return nil end
	local byName, byInst = {}, {}
	for i = 1, #list do
		local entry = list[i]
		if type(entry) == "string" then
			byName[entry] = true
		elseif typeof(entry) == "Instance" and entry.ClassName == "Team" then
			byInst[entry] = true
		end
	end
	return { byName = byName, byInst = byInst }
end

local function matchCompiledPlayer(compiled, player)
	return compiled.byInst[player] == true
		or compiled.byId[player.UserId] == true
		or compiled.byName[player.Name] == true
end

local function matchCompiledTeam(compiled, team)
	if team == nil then return false end
	if typeof(team) == "Instance" then
		return compiled.byInst[team] == true or compiled.byName[team.Name] == true
	end
	return compiled.byInst[team] == true or compiled.byName[tostring(team)] == true
end

local function getPlayerFromCharacter(settings, model)
	local custom = settings.GET_PLAYER_FROM_CHARACTER
	if custom then
		local ok, result = pcall(custom, model)
		if ok and result ~= nil then return result end
		return nil
	end
	return Players:GetPlayerFromCharacter(model)
end

local function parseLimbPath(targetLimb)
	if type(targetLimb) ~= "string" or targetLimb == "" then return nil end
	local segs     = {}
	local stepKeys = {}
	local intKeys  = {}
	for seg in string.gmatch(targetLimb, "[^%.]+") do
		local t = string.match(seg, "^%s*(.-)%s*$")
		if t ~= "" then
			local idx = #segs + 1
			segs[idx]     = t
			stepKeys[idx] = "Step" .. idx
			intKeys[idx]  = "Int" .. idx
		end
	end
	if #segs == 0 then return nil end
	return { segs = segs, stepKeys = stepKeys, intKeys = intKeys }
end

local function splitNormalizedRoot(path)
	if type(path) ~= "string" or path == "" then return nil, nil, true end
	local norm = normalizeDirectoryPath(path)
	if norm == "" then return nil, nil, true end

	local parts = string.split(norm, ".")
	if #parts == 0 then return nil, nil, true end

	local rawHead = parts[1]
	local head    = string.lower(rawHead)
	local root

	if head == "game" then
		root = game
	elseif head == "workspace" then
		root = Workspace
	else
		local ok, svc = pcall(game.GetService, game, rawHead)
		if not ok or not svc then
			return nil, nil, true
		end
		root = cloneref(svc)
	end

	return root, parts, false
end

local function resolvePathImmediate(path)
	local current, parts = splitNormalizedRoot(path)
	if not current then return nil end

	for i = 2, #parts do
		local part = parts[i]
		if part ~= "" then
			current = current:FindFirstChild(part)
			if not current then return nil end
		end
	end

	return current
end

local scratchHealthGuards = {}

local function disconnectList(list)
	if not list then return end
	for _, c in list do
		if c and c.Connected then
			c:Disconnect()
		end
	end
	table.clear(list)
end

local function findMatchingChild(container, name, isLeaf)
	local first = container:FindFirstChild(name)
	if not first then return nil end
	if not isLeaf or first:IsA("BasePart") then
		return first
	end
	local children = container:GetChildren()
	for i = 1, #children do
		local c = children[i]
		if c.Name == name and c:IsA("BasePart") then
			return c
		end
	end
	return nil
end

local TargetEntry = {}
TargetEntry.__index = TargetEntry

function TargetEntry.new(manager, model, playerObject, dir, cachedHumanoid, preFiltered)
	local self = setmetatable({
		_manager      = manager,
		model         = model,
		player        = playerObject,
		_dir          = dir,
		_humanoid     = cachedHumanoid,
		_destroyed    = false,
		_ready        = false,
		_eligible     = playerObject ~= nil,
		_tracked      = false,
		_died         = false,
		_ffCount      = 0,
		_customPolled = false,
		_anchor       = nil,
		_limb         = nil,
		_limbReady    = false,
		_pathData     = nil,

		_ancestryConn = nil,
		_anchorConn   = nil,
		_waitDescConn = nil,
		_waitPrimConn = nil,
		_deathConn    = nil,
		_ffAddConn    = nil,
		_ffRemConn    = nil,
		_humWaitConn        = nil,
		_limbConn           = nil,
		_limbWaitConn       = nil,
		_pathConns          = nil,
		_filterAttrConn     = nil,
		_filterChildConn    = nil,
		_filterReevalQueued = false,
	}, TargetEntry)

	if playerObject ~= nil then
		self:_bindAncestry()
		self:_refreshStream()
	else
		self:EvaluateFilter(preFiltered)
	end

	return self
end

function TargetEntry:IsBlocked()
	return self._died or self._ffCount > 0
end

function TargetEntry:IsDead()
	return self._died
end

function TargetEntry:GetAnchor()
	if self._destroyed then return nil end
	local anchor = self._anchor
	if anchor and anchor.Parent ~= nil and (anchor.Parent == self.model or anchor:IsDescendantOf(self.model)) then
		return anchor
	end
	return nil
end

function TargetEntry:GetHumanoid()
	local h = self._humanoid
	if h and h.Parent == self.model then
		return h
	end
	h = self.model and self.model:FindFirstChildOfClass("Humanoid") or nil
	self._humanoid = h
	return h
end

function TargetEntry:_bindAncestry()
	if self._ancestryConn or typeof(self.model) ~= "Instance" then return end
	self._ancestryConn = self.model.AncestryChanged:Connect(function()
		if not self._destroyed then
			self:_refreshStream()
		end
	end)
end

function TargetEntry:_disconnectWaitSignals()
	self._waitDescConn = disconnectConn(self._waitDescConn)
	self._waitPrimConn = disconnectConn(self._waitPrimConn)
end

function TargetEntry:_ensureWaitSignals()
	local model = self.model
	if not self._waitDescConn then
		self._waitDescConn = model.DescendantAdded:Connect(function(desc)
			if not self._destroyed and desc:IsA("BasePart") then
				self:_refreshStream()
			end
		end)
	end
	if not self._waitPrimConn then
		self._waitPrimConn = model:GetPropertyChangedSignal("PrimaryPart"):Connect(function()
			if not self._destroyed then
				self:_refreshStream()
			end
		end)
	end
end

function TargetEntry:_bindAnchor(anchor)
	if self._anchor == anchor then return end
	self._anchor     = anchor
	self._anchorConn = disconnectConn(self._anchorConn)
	if not anchor then return end

	self._anchorConn = anchor.AncestryChanged:Connect(function()
		if not self._destroyed then
			self:_refreshStream()
		end
	end)
end

function TargetEntry:_teardownGuard()
	self._deathConn   = disconnectConn(self._deathConn)
	self._ffAddConn   = disconnectConn(self._ffAddConn)
	self._ffRemConn   = disconnectConn(self._ffRemConn)
	self._humWaitConn = disconnectConn(self._humWaitConn)
	if self._customPolled then
		self._customPolled = false
		self._manager:_unregisterCustomHealthGuard(self)
	end
	self._died    = false
	self._ffCount = 0
end

function TargetEntry:_bindForceField()
	local model = self.model
	local count = 0
	if model:FindFirstChildWhichIsA("ForceField") then
		local children = model:GetChildren()
		for i = 1, #children do
			if children[i].ClassName == "ForceField" then
				count = count + 1
			end
		end
	end
	self._ffCount = count

	self._ffAddConn = model.ChildAdded:Connect(function(child)
		if self._destroyed or child.ClassName ~= "ForceField" then return end
		local wasBlocked = self:IsBlocked()
		self._ffCount = self._ffCount + 1
		if not wasBlocked and self:IsBlocked() then
			self:_updateTrackedState(false, false)
		end
	end)

	self._ffRemConn = model.ChildRemoved:Connect(function(child)
		if self._destroyed or child.ClassName ~= "ForceField" then return end
		local wasBlocked = self:IsBlocked()
		self._ffCount = math.max(0, self._ffCount - 1)
		if wasBlocked and not self:IsBlocked() then
			self:_updateTrackedState(false, false)
		end
	end)
end

function TargetEntry:_connectReviveSignal(humanoid)
	if self._destroyed or not humanoid or not isLiveInstance(self.model) then return end
	self._deathConn = disconnectConn(self._deathConn)
	local method = self._manager._settings.DEATH_DETECT_METHOD

	if method == "Health" then
		self._deathConn = humanoid:GetPropertyChangedSignal("Health"):Connect(function()
			if not self._destroyed and humanoid.Health > 0 then
				self:_onRevived(humanoid)
			end
		end)
	elseif humanoid.StateChanged then
		self._deathConn = humanoid.StateChanged:Connect(function(_, newState)
			if not self._destroyed and newState ~= DEAD_STATE and humanoid.Health > 0 then
				self:_onRevived(humanoid)
			end
		end)
	end
end

function TargetEntry:_connectDeathSignal(humanoid)
	if self._destroyed then return end
	self._humanoid  = humanoid
	self._deathConn = disconnectConn(self._deathConn)
	local method = self._manager._settings.DEATH_DETECT_METHOD

	if method == "Health" then
		if humanoid.Health <= 0 then
			self:_onDied(humanoid, true)
			return
		end
		self._deathConn = humanoid:GetPropertyChangedSignal("Health"):Connect(function()
			if not self._destroyed and humanoid.Health <= 0 then
				self:_onDied(humanoid, false)
			end
		end)
	else
		if humanoid.GetState and humanoid:GetState() == DEAD_STATE then
			self:_onDied(humanoid, true)
			return
		end
		self._deathConn = humanoid.Died:Connect(function()
			if not self._destroyed then
				self:_onDied(humanoid, false)
			end
		end)
	end
end

function TargetEntry:_onDied(humanoid, silent)
	if self._destroyed or self._died then return end
	self._died      = true
	self._deathConn = disconnectConn(self._deathConn)
	if humanoid then
		self:_connectReviveSignal(humanoid)
	end
	if not silent then
		self:_updateTrackedState(true, false)
	end
end

function TargetEntry:_onRevived(humanoid)
	if self._destroyed or not self._died then return end
	self._died      = false
	self._deathConn = disconnectConn(self._deathConn)
	if humanoid and humanoid.Parent == self.model then
		self:_connectDeathSignal(humanoid)
	end
	self:_updateTrackedState(false, true)
end

function TargetEntry:_evaluateCustomHealth(silent)
	if self._destroyed then return end
	local fn = self._manager._settings.CUSTOM_HEALTH_CHECK
	if type(fn) ~= "function" then return end
	local ok, alive = pcall(fn, self.model, self.player)
	if not ok then return end
	local isDead = (alive == false)
	if isDead ~= self._died then
		self._died = isDead
		if not silent then
			self:_updateTrackedState(isDead, not isDead)
		end
	end
end

function TargetEntry:PollCustomHealth()
	if self._destroyed or not self._customPolled then return end
	self:_evaluateCustomHealth(false)
end

function TargetEntry:SetDead(isDead)
	if self._destroyed then return end
	if not self._manager._settings.STOP_TRACKING_ON_DEATH then return end
	local dead = isDead == true
	if dead ~= self._died then
		self._died = dead
		self:_updateTrackedState(dead, not dead)
	end
end

function TargetEntry:RefreshGuard(notifyOnDiff)
	if self._destroyed then return end
	local wasBlocked = self:IsBlocked()
	local wasDead    = self._died

	self:_teardownGuard()

	local model = self.model
	if not isParented(model) then return end
	local settings = self._manager._settings

	if settings.FORCEFIELD_CHECK then
		self:_bindForceField()
	end

	if settings.STOP_TRACKING_ON_DEATH then
		if type(settings.CUSTOM_HEALTH_CHECK) == "function" then
			if not settings.CUSTOM_DEATH_EVENTS then
				self._customPolled = true
				self._manager:_registerCustomHealthGuard(self)
			end
			self:_evaluateCustomHealth(true)
		else
			local cached   = self._humanoid
			local humanoid = (cached and cached.Parent == model) and cached or model:FindFirstChildOfClass("Humanoid")
			self._humanoid = humanoid

			if humanoid then
				self:_connectDeathSignal(humanoid)
			elseif self._manager:_isHumanoidRequired() or self.player ~= nil then
				self._humWaitConn = model.ChildAdded:Connect(function(child)
					if not self._destroyed and child.ClassName == "Humanoid" then
						self._humWaitConn = disconnectConn(self._humWaitConn)
						self:_connectDeathSignal(child)
						if self._died ~= wasDead then
							self:_updateTrackedState(self._died, not self._died)
						end
					end
				end)
			end
		end
	end

	if notifyOnDiff then
		local nowBlocked = self:IsBlocked()
		if wasBlocked ~= nowBlocked then
			self:_updateTrackedState(self._died and not wasDead, wasDead and not self._died)
		else
			self:_updateTrackedState(self._died, false)
		end
	end
end

function TargetEntry:_setReady(ready)
	if self._ready == ready then return end
	self._ready = ready
	if ready then
		self:RefreshGuard(false)
		self:_updateTrackedState(false, false)
	else
		self:_teardownGuard()
		self:_updateTrackedState(false, false)
	end
end

function TargetEntry:_refreshStream()
	if self._destroyed then return end

	local model = self.model
	if not isLiveInstance(model) then
		self:_bindAnchor(nil)
		self:_disconnectWaitSignals()
		self:_setReady(false)
		return
	end

	local currentAnchor = self._anchor
	if currentAnchor and currentAnchor.Parent ~= nil and (currentAnchor.Parent == model or currentAnchor:IsDescendantOf(model)) then
		self:_disconnectWaitSignals()
		self:_setReady(true)
		return
	end

	local anchor = resolveCharacterRoot(model)
	if anchor then
		self:_disconnectWaitSignals()
		self:_bindAnchor(anchor)
		self:_setReady(true)
	else
		self:_bindAnchor(nil)
		self:_ensureWaitSignals()
		self:_setReady(false)
	end
end

function TargetEntry:_clearPathConns()
	if self._pathConns then
		disconnectList(self._pathConns)
	end
end

function TargetEntry:_resolveMultiStep(container, pathData, depth)
	if self._destroyed or self._limbReady or not isParented(container) then return end

	local segs     = pathData.segs
	local stepKeys = pathData.stepKeys
	local intKeys  = pathData.intKeys
	local name     = segs[depth]
	local isLeaf   = depth == #segs
	local stepKey  = stepKeys[depth]

	local pathConns = self._pathConns
	if not pathConns then
		pathConns = {}
		self._pathConns = pathConns
	end

	local function proceed(child)
		if self._destroyed or self._limbReady then return end
		if isLeaf then
			for i = 1, depth - 1 do
				local k = intKeys[i]
				pathConns[k] = disconnectConn(pathConns[k])
			end
			self:_onLimbFound(child)
		else
			local ik = intKeys[depth]
			pathConns[ik] = disconnectConn(pathConns[ik])
			pathConns[ik] = child.AncestryChanged:Connect(function()
				if self._destroyed then return end
				if child.Parent == nil or not child:IsDescendantOf(self.model) then
					for i = depth, #segs do
						pathConns[stepKeys[i]] = disconnectConn(pathConns[stepKeys[i]])
						pathConns[intKeys[i]]  = disconnectConn(pathConns[intKeys[i]])
					end
					if self._limbReady then
						self:_onLimbStreamLost()
					else
						self:_resolveMultiStep(container, pathData, depth)
					end
				end
			end)
			self:_resolveMultiStep(child, pathData, depth + 1)
		end
	end

	local existing = findMatchingChild(container, name, isLeaf)
	if existing then
		proceed(existing)
	else
		pathConns[stepKey] = disconnectConn(pathConns[stepKey])
		pathConns[stepKey] = container.ChildAdded:Connect(function(child)
			if child.Name == name and (not isLeaf or child:IsA("BasePart")) then
				pathConns[stepKey] = disconnectConn(pathConns[stepKey])
				proceed(child)
			end
		end)
	end
end

function TargetEntry:_startLimbTracking()
	if self._destroyed or self._limbReady or not isParented(self.model) then return end
	local pathData = self._manager._limbPath
	self._pathData = pathData
	if not pathData then return end

	local segs = pathData.segs
	if #segs == 1 then
		local name     = segs[1]
		local existing = findMatchingChild(self.model, name, true)
		if existing then
			self:_onLimbFound(existing)
		else
			self._limbWaitConn = disconnectConn(self._limbWaitConn)
			self._limbWaitConn = self.model.ChildAdded:Connect(function(child)
				if not self._destroyed and not self._limbReady and child.Name == name and child:IsA("BasePart") then
					self._limbWaitConn = disconnectConn(self._limbWaitConn)
					self:_onLimbFound(child)
				end
			end)
		end
	else
		self:_resolveMultiStep(self.model, pathData, 1)
	end
end

function TargetEntry:_onLimbFound(limb)
	self._limbWaitConn = disconnectConn(self._limbWaitConn)
	self:_clearPathConns()
	self._limb      = limb
	self._limbReady = true

	self._limbConn = disconnectConn(self._limbConn)
	self._limbConn = limb.AncestryChanged:Connect(function()
		if self._destroyed then return end
		if limb.Parent == nil or not isParented(self.model) or not limb:IsDescendantOf(self.model) then
			self:_onLimbStreamLost()
		end
	end)

	self._manager:_onLimbReady(self.player, self.model, limb)
end

function TargetEntry:_onLimbStreamLost()
	if self._destroyed or not self._limbReady then return end

	self._limbReady = false
	local oldLimb   = self._limb
	self._limb      = nil
	self._limbConn  = disconnectConn(self._limbConn)
	self:_clearPathConns()

	self._manager:_onLimbLost(self.player, self.model, oldLimb, false)

	if not self._destroyed and self._tracked and not self._limbReady and isParented(self.model) and self._manager._limbPath then
		self:_startLimbTracking()
	end
end

function TargetEntry:_teardownLimbTracking(fromDeath)
	self._limbConn     = disconnectConn(self._limbConn)
	self._limbWaitConn = disconnectConn(self._limbWaitConn)
	self:_clearPathConns()

	local wasReady = self._limbReady
	local oldLimb  = self._limb
	self._limbReady = false
	self._limb      = nil

	if wasReady or fromDeath then
		self._manager:_onLimbLost(self.player, self.model, oldLimb, fromDeath == true)
	end
end

function TargetEntry:RefreshLimb()
	if self._destroyed then return end
	self:_teardownLimbTracking(false)
	if not self._destroyed and self._tracked and self._manager._limbPath then
		self:_startLimbTracking()
	end
end

function TargetEntry:_updateTrackedState(fromDeath, wasRevived)
	if self._destroyed then return end
	local manager     = self._manager
	local model       = self.model
	local shouldTrack = self._ready and self._eligible and not self:IsBlocked()

	if shouldTrack and not self._tracked then
		self._tracked = true
		manager:_onTargetTracked(model)
		local anchor = self:GetAnchor() or resolveCharacterRoot(model)
		local hum    = self:GetHumanoid()
		if self.player then
			manager:_fireCallback("ON_CHARACTER_ADDED", manager._settings.ON_CHARACTER_ADDED, self.player, model, anchor, hum)
		else
			manager:_fireCallback("ON_NPC_ADDED", manager._settings.ON_NPC_ADDED, model, anchor, hum)
		end
		if wasRevived and not self._destroyed and self._tracked then
			manager:_onTargetRevived(self.player, model, anchor, hum)
		end
		if not self._destroyed and self._tracked and manager._limbPath then
			self:_startLimbTracking()
		end
	elseif not shouldTrack and self._tracked then
		self._tracked = false
		local diedFlag = fromDeath == true or self._died
		self:_teardownLimbTracking(diedFlag)
		if not self._destroyed then
			manager:_onTargetUntracked(model)
			if self.player then
				manager:_fireCallback("ON_CHARACTER_REMOVING", manager._settings.ON_CHARACTER_REMOVING, self.player, model)
			else
				manager:_fireCallback("ON_NPC_REMOVING", manager._settings.ON_NPC_REMOVING, model)
			end
		end
	end
end

function TargetEntry:_disconnectFilterWatch()
	self._filterAttrConn     = disconnectConn(self._filterAttrConn)
	self._filterChildConn    = disconnectConn(self._filterChildConn)
	self._filterReevalQueued = false
end

function TargetEntry:_bindFilterWatch()
	if self._destroyed or self._eligible or self._filterAttrConn then return end
	local model = self.model
	if not isLiveInstance(model) then return end
	local mgr = self._manager
	if not mgr:_isHumanoidRequired() or type(mgr._settings.NPC_FILTER) ~= "function" then
		return
	end

	local gen = mgr._generation
	local function queueReeval()
		if self._destroyed or self._eligible or self._filterReevalQueued then return end
		self._filterReevalQueued = true
		task.defer(function()
			self._filterReevalQueued = false
			if self._destroyed or self._eligible or not mgr._running or not mgr._npcConnsStarted
				or mgr._generation ~= gen or mgr._npcSet[model] ~= self then
				return
			end
			if not self:IsStructurallyValid() then
				mgr:_unregisterNPC(model)
				return
			end
			self:EvaluateFilter(false)
		end)
	end

	self._filterAttrConn  = model.AttributeChanged:Connect(queueReeval)
	self._filterChildConn = model.ChildAdded:Connect(queueReeval)
end

function TargetEntry:EvaluateFilter(preFiltered)
	if self._destroyed or self.player ~= nil then return end

	local eligible = true
	if not preFiltered then
		local filter = self._manager._settings.NPC_FILTER
		if type(filter) == "function" then
			local ok, result = pcall(filter, self.model)
			eligible = (ok and result) and true or false
		end
	end
	self._eligible = eligible

	if eligible then
		self:_disconnectFilterWatch()
		if not self._ancestryConn then
			self:_bindAncestry()
			self:_refreshStream()
			return
		end
	else
		self:_teardownGuard()
		self._ancestryConn = disconnectConn(self._ancestryConn)
		self:_bindAnchor(nil)
		self:_disconnectWaitSignals()
		self._ready = false
	end

	self:_updateTrackedState(false, false)

	if not eligible and not self._destroyed
		and self._manager:_isHumanoidRequired()
		and type(self._manager._settings.NPC_FILTER) == "function" then
		self:_bindFilterWatch()
	else
		self:_disconnectFilterWatch()
	end
end

function TargetEntry:IsStructurallyValid()
	local manager = self._manager
	local model   = self.model
	if not isParented(model) or not model:IsA("Model") then return false end
	if model == manager:GetLocalCharacter() then return false end
	local hum = model:FindFirstChildOfClass("Humanoid")
	if not hum then
		if manager:_isHumanoidRequired() then
			return false
		end
		if type(manager._settings.NPC_FILTER) ~= "function" then
			local isWsFallback = (self._dir == Workspace) and manager._usingFallbackWorkspace
			local mode = manager._settings.NPC_DETECTION_MODE
			if mode == "Smart" and not matchesHeuristicNPC(model, isWsFallback, manager:_getTargetLimbFirstSeg()) then
				return false
			elseif mode == "All" and (isWsFallback or model:FindFirstChildWhichIsA("BasePart") == nil) then
				return false
			end
		end
	end
	if manager:GetPlayerFromCharacter(model) then return false end
	return true
end

function TargetEntry:Destroy()
	if self._destroyed then return end
	local wasTracked = self._tracked
	local model      = self.model
	local player     = self.player
	self._tracked    = false
	self._destroyed  = true

	self:_disconnectFilterWatch()
	self:_teardownLimbTracking(false)
	self:_teardownGuard()
	self._ancestryConn = disconnectConn(self._ancestryConn)
	self:_bindAnchor(nil)
	self:_disconnectWaitSignals()
	self._ready    = false
	self._humanoid = nil

	if wasTracked then
		self._manager:_onTargetUntracked(model)
		if player then
			self._manager:_fireCallback("ON_CHARACTER_REMOVING", self._manager._settings.ON_CHARACTER_REMOVING, player, model)
		else
			self._manager:_fireCallback("ON_NPC_REMOVING", self._manager._settings.ON_NPC_REMOVING, model)
		end
	end
end

local PlayerSlot = {}
PlayerSlot.__index = PlayerSlot

function PlayerSlot.new(parent, player, initialChar)
	local self = setmetatable({
		_parent      = parent,
		player       = player,
		_destroyed   = false,
		_character   = nil,
		_entry       = nil,
		_eligible    = false,
		_charAddConn = nil,
		_charRemConn = nil,
		_teamConn    = nil,
	}, PlayerSlot)

	self:UpdateCharacterModeSignals()
	self:UpdateTeamSignal()
	self._eligible = parent:_evaluatePlayerFilter(player)

	local char = initialChar
	if not char and not parent._settings.CUSTOM_CHARACTER_SYSTEM then
		char = player.Character
	end
	if char then
		self:_onCharacterAdded(char)
	end

	return self
end

function PlayerSlot:UpdateCharacterModeSignals()
	if self._destroyed then return end
	if not self._parent._settings.CUSTOM_CHARACTER_SYSTEM then
		if not self._charAddConn then
			self._charAddConn = self.player.CharacterAdded:Connect(function(char)
				self:_onCharacterAdded(char)
			end)
		end
		if not self._charRemConn then
			self._charRemConn = self.player.CharacterRemoving:Connect(function(char)
				self:_onCharacterRemoving(char)
			end)
		end
	else
		self._charAddConn = disconnectConn(self._charAddConn)
		self._charRemConn = disconnectConn(self._charRemConn)
	end
end

function PlayerSlot:UpdateTeamSignal()
	local s = self._parent._settings
	if s.TEAM_MODE ~= "none" then
		if not self._teamConn then
			self._teamConn = self.player:GetPropertyChangedSignal("Team"):Connect(function()
				self:EvaluateFilter()
			end)
		end
	else
		self._teamConn = disconnectConn(self._teamConn)
	end
end

function PlayerSlot:EvaluateFilter()
	if self._destroyed then return end
	local eligible = self._parent:_evaluatePlayerFilter(self.player)
	self._eligible = eligible

	if eligible then
		if self._character and not self._entry then
			local entry = TargetEntry.new(self._parent, self._character, self.player)
			if self._destroyed or self._character ~= entry.model or not self._eligible then
				entry:Destroy()
			else
				self._entry = entry
			end
		end
	elseif self._entry then
		local entry = self._entry
		self._entry = nil
		entry:Destroy()
	end
end

function PlayerSlot:_onCharacterAdded(char)
	if self._destroyed or typeof(char) ~= "Instance" or not char:IsA("Model") then return end

	self._parent:_unregisterNPC(char)

	if self._character == char then
		if self._eligible and not self._entry then
			self:EvaluateFilter()
		end
		return
	end

	if self._character ~= nil then
		self:_onCharacterRemoving(self._character)
		if self._destroyed then return end
	end

	self._character = char
	self._parent._playerCharSet[char] = true
	if type(self._parent._settings.CUSTOM_TEAM_RESOLVER) == "function" then
		self._eligible = self._parent:_evaluatePlayerFilter(self.player)
	end
	if self._eligible then
		local entry = TargetEntry.new(self._parent, char, self.player)
		if self._destroyed or self._character ~= char or not self._eligible then
			entry:Destroy()
		else
			self._entry = entry
		end
	end
end

function PlayerSlot:_onCharacterRemoving(char)
	if self._destroyed then return end
	if char ~= nil and self._character ~= char then return end
	local oldChar = self._character
	if not oldChar then return end

	if self._entry then
		local entry = self._entry
		self._entry = nil
		entry:Destroy()
	end
	if self._character == oldChar then
		self._character = nil
	end
	self._parent._playerCharSet[oldChar] = nil
end

function PlayerSlot:Destroy()
	if self._destroyed then return end
	self._destroyed   = true
	self._charAddConn = disconnectConn(self._charAddConn)
	self._charRemConn = disconnectConn(self._charRemConn)
	self._teamConn    = disconnectConn(self._teamConn)
	if self._entry then
		local entry = self._entry
		self._entry = nil
		entry:Destroy()
	end
	local oldChar = self._character
	if oldChar then
		self._parent._playerCharSet[oldChar] = nil
	end
	self._character = nil
end

local Manager = {}
Manager.__index = Manager

function Manager:_fireCallback(name, cb, ...)
	if type(cb) ~= "function" then return true end
	return (pcall(cb, ...))
end

function Manager:_recompileFilters()
	local s = self._settings
	self._compiledPlayerWhitelist = compilePlayerList(s.PLAYER_WHITELIST)
	self._compiledPlayerBlacklist = compilePlayerList(s.PLAYER_BLACKLIST)
	self._compiledTeamWhitelist   = compileTeamList(s.TEAM_WHITELIST)
	self._compiledTeamBlacklist   = compileTeamList(s.TEAM_BLACKLIST)
end

function Manager:_evaluatePlayerFilter(player)
	local s = self._settings

	local wl = self._compiledPlayerWhitelist
	if wl then
		if not matchCompiledPlayer(wl, player) then
			return false
		end
	end

	local bl = self._compiledPlayerBlacklist
	if bl then
		if matchCompiledPlayer(bl, player) then
			return false
		end
	end

	local mode = s.TEAM_MODE
	if mode == "none" then
		return true
	end

	local lp       = localPlayer
	local resolver = s.CUSTOM_TEAM_RESOLVER
	local localTeam, otherTeam
	if type(resolver) == "function" then
		local okL, lt = pcall(resolver, lp)
		local okO, ot = pcall(resolver, player)
		localTeam = okL and lt or nil
		otherTeam = okO and ot or nil
	else
		localTeam = lp and lp.Team or nil
		otherTeam = player.Team
	end

	if mode == "same" then
		if localTeam == nil or otherTeam == nil then return false end
		return localTeam == otherTeam
	elseif mode == "different" then
		if localTeam ~= nil then
			return otherTeam ~= localTeam
		end
		return true
	elseif mode == "whitelist" then
		local twl = self._compiledTeamWhitelist
		if not twl then return false end
		return matchCompiledTeam(twl, otherTeam)
	elseif mode == "blacklist" then
		local tbl = self._compiledTeamBlacklist
		if not tbl then return true end
		return not matchCompiledTeam(tbl, otherTeam)
	end

	return true
end

function Manager.new(userSettings)
	local settings    = mergeSettings(userSettings)
	local refBindable = Instance.new("BindableEvent")

	local self = setmetatable({
		_settings = settings,
		_limbPath = parseLimbPath(settings.TARGET_LIMB),

		_compiledPlayerWhitelist = nil,
		_compiledPlayerBlacklist = nil,
		_compiledTeamWhitelist   = nil,
		_compiledTeamBlacklist   = nil,

		_playerTable        = {},
		_playerCharSet      = {},
		_playerRescanTimer  = nil,
		_customPlayerChars  = {},
		_customCharToPlayer = {},
		_npcSet             = {},
		_customHealthGuards = {},
		_customHealthPoller = false,
		_externalPoller     = false,
		_externalWakeFn     = nil,

		_pendingWatchConns     = {},
		_pendingWatchAncestry  = {},
		_pendingWatchTimers    = {},
		_pendingWatchDeadlines = {},
		_pendingWatchDirs      = {},
		_pendingWatchCount     = 0,
		_limbRefreshToken     = nil,

		_connections    = nil,
		_npcConnections = nil,
		_localConns     = ConnectionManager.new(),

		_playerConnsStarted     = false,
		_npcConnsStarted        = false,
		_usingFallbackWorkspace = false,

		_running          = false,
		_destroyed        = false,
		_generation       = 0,
		_playerGeneration = 0,
		_runGeneration    = 0,

		_dirIdCounter      = 0,
		_dirUidMap         = {},
		_dirRefCount       = {},
		_stringDirMap      = {},
		_stringWatchTokens = {},
		_stringWatchConns  = {},
		_npcDirOwners      = {},

		_customLocalChar    = nil,
		_localAnchor        = nil,
		_localAnchorChar    = nil,
		_sampleChar         = nil,
		_lastEmittedRefChar = nil,
		_refCharBindable    = refBindable,
		ReferenceCharacterChanged = refBindable.Event,
	}, Manager)

	self:_recompileFilters()
	self:_bindLocalPlayerSignals()

	return self
end

function Manager:_isHumanoidRequired()
	return self._settings.NPC_DETECTION_MODE == "Humanoid"
end

function Manager:_getTargetLimbFirstSeg()
	return self._limbPath and self._limbPath.segs[1] or nil
end

function Manager:IsRunning()
	return self._running and not self._destroyed
end

function Manager:GetPlayerFromCharacter(model)
	if not model then return nil end
	local customOwner = self._customCharToPlayer[model]
	if customOwner then
		if isLiveInstance(customOwner) then
			return customOwner
		end
		self._customCharToPlayer[model]      = nil
		self._customPlayerChars[customOwner] = nil
	end
	return getPlayerFromCharacter(self._settings, model)
end

function Manager:_emitReferenceCharIfChanged()
	if self._destroyed or not self._refCharBindable then return end
	local ref = self:GetReferenceCharacter()
	if ref and ref ~= self._lastEmittedRefChar then
		self._lastEmittedRefChar = ref
		self._refCharBindable:Fire(ref)
	elseif not ref then
		self._lastEmittedRefChar = nil
	end
end

function Manager:_onTargetTracked(model)
	if not model or self._destroyed then return end
	if not self:GetLocalCharacter() and not isLiveInstance(self._sampleChar) then
		self._sampleChar = model
		self:_emitReferenceCharIfChanged()
	end
end

function Manager:_onTargetUntracked(model)
	if not model or self._destroyed then return end
	if self._sampleChar == model or self._lastEmittedRefChar == model then
		if self._sampleChar == model then
			self._sampleChar = nil
		end
		self:_emitReferenceCharIfChanged()
	end
end

function Manager:_bindLocalPlayerSignals()
	if self._destroyed then return end
	local lp = localPlayer
	if lp then
		self._localConns:Disconnect("WaitLocalPlayer")

		local stalePd = self._playerTable[lp]
		if stalePd then
			self._playerTable[lp] = nil
			stalePd:Destroy()
		end

		if lp.Character then
			self:_unregisterNPC(lp.Character)
		end

		self._localConns:Connect(lp:GetPropertyChangedSignal("Character"), function()
			if self._destroyed then return end
			local c = lp.Character
			if c then
				self:_unregisterNPC(c)
			end
			self:_emitReferenceCharIfChanged()
		end, "LocalCharChanged")

		self:_emitReferenceCharIfChanged()
	else
		self._localConns:Connect(Players:GetPropertyChangedSignal("LocalPlayer"), function()
			localPlayer = Players.LocalPlayer
			if not self._destroyed then
				self:_bindLocalPlayerSignals()
				if self._running and self._playerConnsStarted then
					self:_bindLocalTeamSignal()
				end
			end
		end, "WaitLocalPlayer")
	end
end

function Manager:_bindLocalTeamSignal()
	if not self._connections then return end
	local lp = localPlayer
	if not lp then return end
	self._connections:Connect(lp:GetPropertyChangedSignal("Team"), function()
		if not self._running or self._destroyed then return end
		local mode = self._settings.TEAM_MODE
		if mode == "none" or mode == "whitelist" or mode == "blacklist" then return end
		for _, pd in self._playerTable do
			if not self._running or self._destroyed then break end
			pd:EvaluateFilter()
		end
	end, "LocalTeamChanged")
end

function Manager:SetLocalCharacter(model)
	if self._destroyed then return end
	if model ~= nil and not isLiveInstance(model) then
		model = nil
	end
	if self._customLocalChar == model then return end
	self._customLocalChar = model

	if model then
		self:_unregisterNPC(model)
		local lp = localPlayer
		if lp and self._playerTable[lp] then
			local pd = self._playerTable[lp]
			self._playerTable[lp] = nil
			pd:Destroy()
		end
	end

	self:_emitReferenceCharIfChanged()
end

function Manager:GetLocalCharacter()
	if self._destroyed then return nil end
	local custom = self._customLocalChar
	if custom then
		if isLiveInstance(custom) then
			return custom
		end
		self._customLocalChar = nil
	end
	local lp = localPlayer
	local stdChar = lp and lp.Character or nil
	return isLiveInstance(stdChar) and stdChar or nil
end

function Manager:GetLocalAnchor()
	if self._destroyed then return nil end
	local char = self:GetLocalCharacter()
	if not char then
		self._localAnchor     = nil
		self._localAnchorChar = nil
		return nil
	end
	local cached = self._localAnchor
	if self._localAnchorChar == char and cached and cached.Parent ~= nil and (cached.Parent == char or cached:IsDescendantOf(char)) then
		return cached
	end
	local anchor = resolveCharacterRoot(char)
	self._localAnchorChar = char
	self._localAnchor     = anchor
	return anchor
end

function Manager:GetTargetContext(model)
	if self._destroyed or not model then return nil, nil, nil end
	local player = self:GetPlayerFromCharacter(model)
	if player then
		local slot = self._playerTable[player]
		if slot and slot._entry and slot._character == model then
			local entry  = slot._entry
			local anchor = entry:GetAnchor() or resolveCharacterRoot(model)
			local hum    = entry:GetHumanoid()
			return anchor, hum, player
		end
	end
	local npcEntry = self._npcSet[model]
	if npcEntry then
		local anchor = npcEntry:GetAnchor() or resolveCharacterRoot(model)
		local hum    = npcEntry:GetHumanoid()
		return anchor, hum, nil
	end
	return resolveCharacterRoot(model), model:FindFirstChildOfClass("Humanoid"), player
end

function Manager:SetSampleCharacter(model)
	if self._destroyed then return end
	if model ~= nil and not isLiveInstance(model) then
		model = nil
	end
	self._sampleChar = model
	self:_emitReferenceCharIfChanged()
end

function Manager:GetReferenceCharacter()
	if self._destroyed then return nil end
	local localChar = self:GetLocalCharacter()
	if localChar then
		return localChar
	end
	if isLiveInstance(self._sampleChar) then
		return self._sampleChar
	end
	for _, char in self._customPlayerChars do
		if isLiveInstance(char) then
			self._sampleChar = char
			return char
		end
	end
	for _, pd in self._playerTable do
		if isLiveInstance(pd._character) then
			self._sampleChar = pd._character
			return pd._character
		end
	end
	for model in self._npcSet do
		if isLiveInstance(model) then
			self._sampleChar = model
			return model
		end
	end
	return nil
end

function Manager:OnReferenceCharacterChanged(callback)
	if self._destroyed or type(callback) ~= "function" or not self._refCharBindable then
		return nil
	end
	return self._refCharBindable.Event:Connect(callback)
end

function Manager:_onLimbReady(player, model, limb)
	local cb = self._settings.ON_LIMB_READY
	self:_fireCallback("ON_LIMB_READY", cb, player, model, limb)
end

function Manager:_onLimbLost(player, model, limb, fromDeath)
	local cb = self._settings.ON_LIMB_LOST
	self:_fireCallback("ON_LIMB_LOST", cb, player, model, limb, fromDeath == true)
end

function Manager:_onTargetRevived(player, model, anchor, hum)
	local cb = self._settings.ON_TARGET_REVIVED
	self:_fireCallback("ON_TARGET_REVIVED", cb, player, model, anchor, hum)
end

local function pollCustomHealthGuards(self, rgen)
	if next(self._customHealthGuards) == nil
		or not self._settings.STOP_TRACKING_ON_DEATH
		or type(self._settings.CUSTOM_HEALTH_CHECK) ~= "function" then
		return false
	end
	local n = 0
	for g in self._customHealthGuards do
		n = n + 1
		scratchHealthGuards[n] = g
	end
	for i = 1, n do
		local g = scratchHealthGuards[i]
		scratchHealthGuards[i] = nil
		if self._running and not self._destroyed and self._runGeneration == rgen
			and self._customHealthGuards[g] and not g._destroyed then
			g:PollCustomHealth()
		end
	end
	return true
end

function Manager:_startCustomHealthPoller()
	if self._externalPoller or self._customHealthPoller or not self._running or self._destroyed then return end
	if next(self._customHealthGuards) == nil then return end
	self._customHealthPoller = true
	local rgen = self._runGeneration
	task.spawn(function()
		while self._running and not self._destroyed and self._runGeneration == rgen and not self._externalPoller do
			task.wait(0.25)
			if not self._running or self._destroyed or self._runGeneration ~= rgen or self._externalPoller then
				break
			end
			if not pollCustomHealthGuards(self, rgen) then
				break
			end
		end
		if self._runGeneration == rgen then
			self._customHealthPoller = false
		end
	end)
end

function Manager:SetExternalPoller(enabled, wakeFn)
	self._externalPoller = enabled == true
	self._externalWakeFn = type(wakeFn) == "function" and wakeFn or nil
	if self._externalPoller then
		self._customHealthPoller = false
		local now = os.clock()
		local running = coroutine.running()
		for model, timer in self._pendingWatchTimers do
			if timer ~= running then
				pcall(task.cancel, timer)
			end
			self._pendingWatchTimers[model] = nil
			if self._pendingWatchConns[model] then
				local t = self._settings.NPC_SPAWN_WAIT_TIMEOUT or 5
				if self._usingFallbackWorkspace and t > 2 then
					t = 2
				end
				self._pendingWatchDeadlines[model] = now + t
			end
		end
		if self:HasPendingTickWork() and self._externalWakeFn then
			self._externalWakeFn()
		end
	elseif self._running and not self._destroyed then
		self:_startCustomHealthPoller()
	end
end

function Manager:HasPendingTickWork()
	return self._running and not self._destroyed
		and (next(self._customHealthGuards) ~= nil or self._pendingWatchCount > 0)
end

function Manager:Step(now)
	if not self._running or self._destroyed then return end
	now = now or os.clock()

	if self._pendingWatchCount > 0 then
		local expired = nil
		for model, deadline in self._pendingWatchDeadlines do
			if now >= deadline then
				if not expired then expired = {} end
				expired[#expired + 1] = model
			end
		end
		if expired then
			for i = 1, #expired do
				self:_cancelPendingNPCWatch(expired[i])
			end
		end
	end

	pollCustomHealthGuards(self, self._runGeneration)
end

function Manager:_registerCustomHealthGuard(guard)
	self._customHealthGuards[guard] = true
	if not self._running or self._destroyed then return end
	if self._externalPoller then
		if self._externalWakeFn then
			self._externalWakeFn()
		end
		return
	end
	self:_startCustomHealthPoller()
end

function Manager:_unregisterCustomHealthGuard(guard)
	self._customHealthGuards[guard] = nil
end

function Manager:_refreshAllTargetGuards()
	for _, slot in self._playerTable do
		if self._destroyed or not self._running then return end
		if slot._entry then
			slot._entry:RefreshGuard(true)
		end
	end
	for _, entry in self._npcSet do
		if self._destroyed or not self._running then return end
		entry:RefreshGuard(true)
	end
end

function Manager:_isIgnoredNPCAncestry(model, rootDir)
	local localChar = self._customLocalChar or (localPlayer and localPlayer.Character)
	if model == localChar then return true end
	local cam    = Workspace.CurrentCamera
	local parent = model.Parent
	while parent and parent ~= rootDir and parent ~= Workspace and parent ~= game do
		if parent == cam or parent == Terrain or parent == localChar then
			return true
		end
		if self._npcSet[parent] or self._customCharToPlayer[parent] or self._playerCharSet[parent] then
			return true
		end
		local cn = parent.ClassName
		if NON_CONTAINER_CLASSES[cn] or cn == "Tool" or cn == "Accessory" or cn == "Hat" then
			return true
		end
		if parent:IsA("Tool") or parent:IsA("Accoutrement") or parent:IsA("BasePart") then
			return true
		end
		parent = parent.Parent
	end
	return false
end

function Manager:_checkNPCStructural(model, allowMissingWatch, isWorkspaceFallback)
	if not model or not model:IsA("Model") then return false, false, nil end
	if model == self:GetLocalCharacter() then return false, false, nil end
	local hum = model:FindFirstChildOfClass("Humanoid")
	if hum then
		if self:GetPlayerFromCharacter(model) then return false, false, nil end
		return true, false, hum
	end
	if self:_isHumanoidRequired() then
		if not allowMissingWatch then return false, false, nil end
		if self:GetPlayerFromCharacter(model) then return false, false, nil end
		return false, true, nil
	end
	if self:GetPlayerFromCharacter(model) then return false, false, nil end
	if type(self._settings.NPC_FILTER) == "function" then
		return true, false, nil
	end
	local mode = self._settings.NPC_DETECTION_MODE
	if mode == "Smart" then
		return matchesHeuristicNPC(model, isWorkspaceFallback == true, self:_getTargetLimbFirstSeg()), false, nil
	elseif mode == "All" then
		return (not isWorkspaceFallback) and (model:FindFirstChildWhichIsA("BasePart") ~= nil), false, nil
	end
	return false, false, nil
end

function Manager:_registerNPC(model, dir, isInitialScan, skipHumanoidWatch, isWorkspaceFallback)
	if self._destroyed or not model then return false end
	if not isParented(model) then return false end
	if self._npcSet[model] or self._pendingWatchConns[model] then return false end
	if not isInitialScan and not isLiveInstance(model) then return false end

	if isWorkspaceFallback == nil then
		isWorkspaceFallback = (dir == Workspace and self._usingFallbackWorkspace)
	end

	local allowWatch = (not isInitialScan) and (not skipHumanoidWatch)
	local valid, missingHumanoid, hum = self:_checkNPCStructural(model, allowWatch, isWorkspaceFallback)
	if not valid then
		if allowWatch and missingHumanoid then
			self:_watchForHumanoid(model, dir)
		end
		return false
	end

	local preFiltered = false
	if not self:_isHumanoidRequired() then
		local filter = self._settings.NPC_FILTER
		if type(filter) == "function" then
			local okF, resF = pcall(filter, model)
			if not (okF and resF) then
				return false
			end
			preFiltered = true
		end
	end

	self:_finishRegisterNPC(model, dir, hum, preFiltered)
	return true
end

function Manager:_finishRegisterNPC(model, dir, cachedHumanoid, preFiltered)
	if self._destroyed or not self._running or not self._npcConnsStarted or not self._settings.NPC_ENABLED then return end
	if not isParented(model) then return end
	if self._npcSet[model] then return end
	if model == self:GetLocalCharacter() or self._playerCharSet[model] or self:GetPlayerFromCharacter(model) then return end

	local entry = TargetEntry.new(self, model, nil, dir, cachedHumanoid, preFiltered)
	if self._destroyed or not self._running or not self._npcConnsStarted or not self._settings.NPC_ENABLED then
		entry:Destroy()
		return
	end
	self._npcSet[model] = entry
	if dir then
		self._npcDirOwners[model] = dir
	end
end

function Manager:_watchForHumanoid(model, dir)
	if self._pendingWatchConns[model] then return end
	if self._pendingWatchCount >= MAX_PENDING_NPC_WATCHES then return end
	local timeout = self._settings.NPC_SPAWN_WAIT_TIMEOUT or 5
	if timeout <= 0 then return end
	if self._usingFallbackWorkspace and timeout > 2 then
		timeout = 2
	end

	local gen = self._generation
	self._pendingWatchCount = self._pendingWatchCount + 1
	if dir then
		self._pendingWatchDirs[model] = dir
	end

	self._pendingWatchConns[model] = model.ChildAdded:Connect(function(child)
		if child.ClassName ~= "Humanoid" then return end
		local savedDir = self._pendingWatchDirs[model] or dir
		self:_cancelPendingNPCWatch(model)
		if self._running and self._npcConnsStarted and not self._destroyed
			and self._generation == gen and isLiveInstance(model) then
			if not savedDir or self._dirUidMap[savedDir] ~= nil then
				self:_registerNPC(model, savedDir, false)
			end
		end
	end)

	self._pendingWatchAncestry[model] = model.AncestryChanged:Connect(function()
		if model.Parent == nil then
			self:_cancelPendingNPCWatch(model)
		end
	end)

	if self._externalPoller then
		self._pendingWatchDeadlines[model] = os.clock() + timeout
		if self._externalWakeFn then
			self._externalWakeFn()
		end
	else
		self._pendingWatchTimers[model] = task.delay(timeout, function()
			self._pendingWatchTimers[model] = nil
			self:_cancelPendingNPCWatch(model)
		end)
	end
end

function Manager:_cancelPendingNPCWatch(model)
	local conn = self._pendingWatchConns[model]
	if conn then
		self._pendingWatchConns[model] = nil
		if self._pendingWatchCount > 0 then
			self._pendingWatchCount = self._pendingWatchCount - 1
		end
		if conn.Connected then conn:Disconnect() end
	end
	local aConn = self._pendingWatchAncestry[model]
	if aConn then
		self._pendingWatchAncestry[model] = nil
		if aConn.Connected then aConn:Disconnect() end
	end
	local timer = self._pendingWatchTimers[model]
	if timer then
		self._pendingWatchTimers[model] = nil
		if timer ~= coroutine.running() then
			pcall(task.cancel, timer)
		end
	end
	self._pendingWatchDeadlines[model] = nil
	self._pendingWatchDirs[model] = nil
end

function Manager:_clearAllPendingNPCWatches()
	for _, conn in self._pendingWatchConns do
		if conn.Connected then conn:Disconnect() end
	end
	for _, aConn in self._pendingWatchAncestry do
		if aConn.Connected then aConn:Disconnect() end
	end
	local running = coroutine.running()
	for _, timer in self._pendingWatchTimers do
		if timer ~= running then
			pcall(task.cancel, timer)
		end
	end
	table.clear(self._pendingWatchConns)
	table.clear(self._pendingWatchAncestry)
	table.clear(self._pendingWatchTimers)
	table.clear(self._pendingWatchDeadlines)
	table.clear(self._pendingWatchDirs)
	self._pendingWatchCount = 0
end

function Manager:_unregisterNPC(model)
	if not model then return end
	self:_cancelPendingNPCWatch(model)

	local data = self._npcSet[model]
	if data then
		self._npcSet[model]       = nil
		self._npcDirOwners[model] = nil
		data:Destroy()
	else
		self._npcDirOwners[model] = nil
	end
end

function Manager:_hasStringDir(entry)
	local dirs = self._settings.NPC_DIRECTORIES
	if type(dirs) ~= "table" then return false end
	for i = 1, #dirs do
		if dirs[i] == entry then return true end
	end
	return false
end

function Manager:_activateAndWatchStringDir(entry, resolved, gen, token)
	self._stringDirMap[entry] = resolved
	local uid = self:_activateDirectory(resolved, false)
	if uid and self._npcConnections then
		local rebound = false
		self._npcConnections:Connect(resolved.AncestryChanged, function()
			if rebound or self._destroyed or not self._running or not self._npcConnsStarted then return end
			if self._generation ~= gen or self._stringWatchTokens[entry] ~= token then return end
			if not isLiveInstance(resolved) then
				rebound = true
				if self._stringDirMap[entry] == resolved then
					self._stringDirMap[entry] = nil
				end
				self:_deactivateDirectoryInstance(resolved)
				if self:_hasStringDir(entry) then
					self:_bindStringDirectoryAsync(entry)
				end
			end
		end, uid .. "_StringDirAncestry_" .. tostring(token))
	end
end

function Manager:_clearStringDirWatch(entry)
	local conns = self._stringWatchConns[entry]
	if conns then
		self._stringWatchConns[entry] = nil
		disconnectList(conns)
	end
end

function Manager:_bindStringDirectoryAsync(entry)
	self:_clearStringDirWatch(entry)

	local root, parts, fatal = splitNormalizedRoot(entry)
	if fatal or not root then return end

	local segs = {}
	for i = 2, #parts do
		local p = parts[i]
		if p ~= "" then
			segs[#segs + 1] = p
		end
	end

	local gen   = self._generation
	local token = {}
	self._stringWatchTokens[entry] = token

	if #segs == 0 then
		if isLiveInstance(root) then
			self:_activateAndWatchStringDir(entry, root, gen, token)
		end
		return
	end

	local conns = {}
	self._stringWatchConns[entry] = conns

	local function isStillValid()
		return self._running and self._npcConnsStarted and not self._destroyed
			and self._generation == gen and self._stringWatchTokens[entry] == token
			and self:_hasStringDir(entry)
	end

	local watchStep
	local function advance(child, idx)
		if not isStillValid() then
			self:_clearStringDirWatch(entry)
			return
		end
		if idx == #segs then
			self:_clearStringDirWatch(entry)
			if isLiveInstance(child) then
				self:_activateAndWatchStringDir(entry, child, gen, token)
			else
				self:_bindStringDirectoryAsync(entry)
			end
			return
		end
		local aConn
		aConn = child.AncestryChanged:Connect(function()
			if not isStillValid() then
				self:_clearStringDirWatch(entry)
				return
			end
			if child.Parent == nil then
				self:_bindStringDirectoryAsync(entry)
			end
		end)
		conns[#conns + 1] = aConn
		watchStep(child, idx + 1)
	end

	watchStep = function(container, idx)
		if not isStillValid() then
			self:_clearStringDirWatch(entry)
			return
		end
		local seg      = segs[idx]
		local existing = container:FindFirstChild(seg)
		if existing then
			advance(existing, idx)
			return
		end
		local cConn
		cConn = container.ChildAdded:Connect(function(child)
			if not isStillValid() then
				self:_clearStringDirWatch(entry)
				return
			end
			if child.Name == seg then
				if cConn and cConn.Connected then cConn:Disconnect() end
				advance(child, idx)
			end
		end)
		conns[#conns + 1] = cConn
	end

	watchStep(root, 1)
end

function Manager:_bindDirectoryEntry(entry)
	if isLiveInstance(entry) then
		self:_activateDirectory(entry, false)
	elseif type(entry) == "string" then
		local immediate = resolvePathImmediate(entry)
		if immediate and isLiveInstance(immediate) then
			local token = {}
			self._stringWatchTokens[entry] = token
			self:_activateAndWatchStringDir(entry, immediate, self._generation, token)
		else
			self:_bindStringDirectoryAsync(entry)
		end
	end
end

function Manager:_scanDirectoryTree(dir, uid, gen, isWorkspaceFallback)
	task.spawn(function()
		local stack   = { dir }
		local top     = 1
		local budget  = 0
		local cam     = Workspace.CurrentCamera
		local localCh = self:GetLocalCharacter()

		while top > 0 do
			if not self._running or self._destroyed or self._generation ~= gen or self._dirUidMap[dir] ~= uid then
				return
			end

			local node = stack[top]
			stack[top] = nil
			top        = top - 1

			if isParented(node) or node == Workspace then
				local children = node:GetChildren()
				for i = 1, #children do
					local child = children[i]
					if child ~= Terrain and child ~= cam and child ~= localCh then
						local cn = child.ClassName
						if NON_CONTAINER_CLASSES[cn] then
							budget = budget + 1
						elseif cn == "Model" or child:IsA("Model") then
							if not self._npcSet[child] and not self._customCharToPlayer[child] then
								local hum = child:FindFirstChildOfClass("Humanoid")
								if hum then
									if not self:GetPlayerFromCharacter(child) then
										self:_finishRegisterNPC(child, dir, hum)
									end
									budget = budget + 8
								elseif not self:_isHumanoidRequired() then
									local filter = self._settings.NPC_FILTER
									local hasFilter = type(filter) == "function"
									local accepted = false
									if hasFilter then
										local okF, resF = pcall(filter, child)
										accepted = okF and resF == true
									else
										local mode = self._settings.NPC_DETECTION_MODE
										if mode == "Smart" then
											accepted = matchesHeuristicNPC(child, isWorkspaceFallback, self:_getTargetLimbFirstSeg())
										elseif mode == "All" then
											accepted = (not isWorkspaceFallback) and (child:FindFirstChildWhichIsA("BasePart") ~= nil)
										end
									end
									if accepted and not self:GetPlayerFromCharacter(child) then
										self:_finishRegisterNPC(child, dir, nil, hasFilter)
										budget = budget + 8
									else
										top        = top + 1
										stack[top] = child
										budget     = budget + 1
									end
								else
									top        = top + 1
									stack[top] = child
									budget     = budget + 1
								end
							end
						elseif cn == "Folder" then
							top        = top + 1
							stack[top] = child
							budget     = budget + 1
						elseif not child:IsA("BasePart")
							and not child:IsA("Tool")
							and not child:IsA("Accoutrement") then
							top        = top + 1
							stack[top] = child
							budget     = budget + 1
						else
							budget = budget + 1
						end
					end
				end

				if budget >= DESC_SCAN_SLICE and top > 0 then
					budget = 0
					task.wait()
					cam     = Workspace.CurrentCamera
					localCh = self:GetLocalCharacter()
				end
			end
		end
	end)
end

function Manager:_activateDirectory(dir, useDescendants)
	if not dir or not self._npcConnections then return nil end

	local existingUid = self._dirUidMap[dir]
	if existingUid then
		self._dirRefCount[dir] = (self._dirRefCount[dir] or 1) + 1
		return existingUid
	end

	self._dirIdCounter = self._dirIdCounter + 1
	local uid = tostring(self._dirIdCounter)
	self._dirUidMap[dir]   = uid
	self._dirRefCount[dir] = 1

	local gen = self._generation
	local isWorkspaceFallback = useDescendants == true

	self._npcConnections:Connect(dir.DescendantAdded, function(desc)
		local model
		if desc.ClassName == "Humanoid" then
			local parent = desc.Parent
			if not parent or not parent:IsA("Model") or self._npcSet[parent] then return end
			model = parent
		elseif desc:IsA("Model") then
			if self._npcSet[desc] then return end
			model = desc
		elseif not self:_isHumanoidRequired() then
			if desc.ClassName == "AnimationController"
				or ((desc.Name == "Head" or desc.Name == "HumanoidRootPart") and desc:IsA("BasePart")) then
				local parent = desc.Parent
				if not parent or not parent:IsA("Model") or self._npcSet[parent] then return end
				model = parent
			else
				return
			end
		else
			return
		end

		if self:_isIgnoredNPCAncestry(model, dir) then return end

		task.defer(function()
			if self._running and self._npcConnsStarted
				and not self._destroyed
				and self._generation == gen
				and self._dirUidMap[dir] == uid
				and isParented(model)
				and not self._npcSet[model]
				and not self:_isIgnoredNPCAncestry(model, dir) then
				self:_registerNPC(model, dir, false, true, isWorkspaceFallback)
			end
		end)
	end, uid .. "_DescendantAdded")

	self._npcConnections:Connect(dir.DescendantRemoving, function(desc)
		if not desc:IsA("Model") then return end
		if self._npcSet[desc] or self._pendingWatchConns[desc] then
			self:_unregisterNPC(desc)
		end
	end, uid .. "_DescendantRemoving")

	self:_scanDirectoryTree(dir, uid, gen, isWorkspaceFallback)

	return uid
end

function Manager:_deactivateDirectoryInstance(instance)
	if not instance then return end
	local uid = self._dirUidMap[instance]
	if not uid then return end

	local refs = (self._dirRefCount[instance] or 1) - 1
	if refs > 0 then
		self._dirRefCount[instance] = refs
		return
	end

	self._dirRefCount[instance] = nil
	self._dirUidMap[instance]   = nil

	if self._npcConnections then
		self._npcConnections:Disconnect(uid .. "_DescendantAdded")
		self._npcConnections:Disconnect(uid .. "_DescendantRemoving")
		self._npcConnections:Disconnect(uid .. "_ChildAdded")
		self._npcConnections:Disconnect(uid .. "_ChildRemoved")
	end

	local pendingModels = {}
	for model, owner in self._pendingWatchDirs do
		if owner == instance then
			pendingModels[#pendingModels + 1] = model
		end
	end
	for i = 1, #pendingModels do
		self:_cancelPendingNPCWatch(pendingModels[i])
	end

	local toRemove = {}
	for model, owner in self._npcDirOwners do
		if owner == instance then
			toRemove[#toRemove + 1] = model
		end
	end
	for i = 1, #toRemove do
		self:_unregisterNPC(toRemove[i])
	end
end

local function refreshSingleEntryLimb(entry, hasTarget)
	if not entry or entry._destroyed then return end
	if entry._tracked then
		if hasTarget then
			entry:RefreshLimb()
		else
			entry:_teardownLimbTracking(false)
		end
	elseif entry._limbReady then
		entry:_teardownLimbTracking(false)
	end
end

function Manager:_refreshAllLimbObservers()
	local hasTarget = self._limbPath ~= nil
	local token     = {}
	self._limbRefreshToken = token

	local processed  = 0
	local deferredPD = nil
	local deferredND = nil

	for _, slot in self._playerTable do
		if self._destroyed or not self._running or self._limbRefreshToken ~= token then return end
		local entry = slot._entry
		if entry and (entry._tracked or entry._limbReady) then
			if processed < LIMB_REFRESH_SYNC_CAP then
				processed = processed + 1
				refreshSingleEntryLimb(entry, hasTarget)
			else
				if not deferredPD then deferredPD = {} end
				deferredPD[#deferredPD + 1] = slot
			end
		end
	end

	for _, entry in self._npcSet do
		if self._destroyed or not self._running or self._limbRefreshToken ~= token then return end
		if entry._tracked or entry._limbReady then
			if processed < LIMB_REFRESH_SYNC_CAP then
				processed = processed + 1
				refreshSingleEntryLimb(entry, hasTarget)
			else
				if not deferredND then deferredND = {} end
				deferredND[#deferredND + 1] = entry
			end
		end
	end

	if not deferredPD and not deferredND then return end

	task.spawn(function()
		task.wait()
		local slice = 0
		if deferredPD then
			for i = 1, #deferredPD do
				if self._destroyed or not self._running or self._limbRefreshToken ~= token then return end
				local slot = deferredPD[i]
				if not slot._destroyed and self._playerTable[slot.player] == slot then
					refreshSingleEntryLimb(slot._entry, self._limbPath ~= nil)
					slice = slice + 1
					if slice >= LIMB_REFRESH_SYNC_CAP then
						slice = 0
						task.wait()
					end
				end
			end
		end
		if deferredND then
			for i = 1, #deferredND do
				if self._destroyed or not self._running or self._limbRefreshToken ~= token then return end
				local entry = deferredND[i]
				if not entry._destroyed and self._npcSet[entry.model] == entry then
					refreshSingleEntryLimb(entry, self._limbPath ~= nil)
					slice = slice + 1
					if slice >= LIMB_REFRESH_SYNC_CAP then
						slice = 0
						task.wait()
					end
				end
			end
		end
	end)
end

function Manager:_rescanAllNPCDirectories()
	local mode = self._settings.NPC_DETECTION_MODE
	local gen  = self._generation
	for dir, uid in self._dirUidMap do
		if isLiveInstance(dir) and (dir ~= Workspace or mode == "Smart" or type(self._settings.NPC_FILTER) == "function") then
			self:_scanDirectoryTree(dir, uid, gen, dir == Workspace)
		end
	end
end

function Manager:_rescanNPCFilter()
	if self._destroyed or not self._running or not self._npcConnsStarted then return end

	local snapshotModels = {}
	for model in self._npcSet do
		snapshotModels[#snapshotModels + 1] = model
	end

	local gen = self._generation
	for i = 1, #snapshotModels do
		if not self._running or self._destroyed or not self._npcConnsStarted or self._generation ~= gen then
			return
		end
		local model = snapshotModels[i]
		local data  = self._npcSet[model]
		if data then
			if not data:IsStructurallyValid() then
				self:_unregisterNPC(model)
			else
				data:EvaluateFilter(false)
			end
		end
	end
end

function Manager:_setCustomCharMapping(player, model)
	local prevModel = self._customPlayerChars[player]
	if prevModel and prevModel ~= model then
		if self._customCharToPlayer[prevModel] == player then
			self._customCharToPlayer[prevModel] = nil
		end
	end
	if model then
		local prevOwner = self._customCharToPlayer[model]
		if prevOwner and prevOwner ~= player then
			self._customPlayerChars[prevOwner] = nil
			local prevPd = self._playerTable[prevOwner]
			if prevPd then
				prevPd:_onCharacterRemoving(model)
			end
		end
		self._customPlayerChars[player] = model
		self._customCharToPlayer[model] = player
	else
		self._customPlayerChars[player] = nil
	end
end

function Manager:_applyStoredCustomCharacters()
	if not self._running or not self._playerConnsStarted or not self._settings.PLAYER_ENABLED then return end
	local lp = localPlayer
	for player, model in self._customPlayerChars do
		if not self._running or not self._playerConnsStarted or not self._settings.PLAYER_ENABLED or self._destroyed then return end
		if not isLiveInstance(player) or not isLiveInstance(model) then
			self._customPlayerChars[player] = nil
			if model and self._customCharToPlayer[model] == player then
				self._customCharToPlayer[model] = nil
			end
		elseif player ~= lp then
			local slot = self._playerTable[player]
			if not slot then
				slot = PlayerSlot.new(self, player, model)
				if self._destroyed or not self._running or not self._playerConnsStarted or not self._settings.PLAYER_ENABLED or self._playerTable[player] then
					slot:Destroy()
				else
					self._playerTable[player] = slot
				end
			else
				slot:_onCharacterAdded(model)
			end
		end
	end
end

function Manager:_rescanCustomPlayers()
	if not self._running or not self._settings.CUSTOM_CHARACTER_SYSTEM then return end

	self:_applyStoredCustomCharacters()

	local getPlayer = self._settings.GET_PLAYER_FROM_CHARACTER
	if type(getPlayer) ~= "function" then return end

	local dirs        = self._settings.NPC_DIRECTORIES
	local hasUserDirs = type(dirs) == "table" and #dirs > 0
	if not hasUserDirs then return end

	for i = 1, #dirs do
		local entry    = dirs[i]
		local instance = isLiveInstance(entry) and entry or self._stringDirMap[entry]
		if not instance and type(entry) == "string" then
			instance = resolvePathImmediate(entry)
		end
		if instance and isLiveInstance(instance) then
			local children = instance:GetChildren()
			for j = 1, #children do
				local obj = children[j]
				if obj:IsA("Model") then
					local ok, player = pcall(getPlayer, obj)
					if ok and player then
						self:RegisterPlayerCharacter(player, obj)
					end
				end
			end
		end
	end
end

function Manager:_createPlayerSlot(player, isCustom)
	if self._destroyed or not self._running or not self._playerConnsStarted or not self._settings.PLAYER_ENABLED then
		return nil
	end
	local initChar = isCustom and self._customPlayerChars[player] or player.Character
	if initChar and not isLiveInstance(initChar) then
		initChar = nil
	end
	local slot = PlayerSlot.new(self, player, initChar)
	if self._destroyed or not self._running or not self._playerConnsStarted or not self._settings.PLAYER_ENABLED or self._playerTable[player] then
		slot:Destroy()
		return nil
	end
	self._playerTable[player] = slot
	return slot
end

function Manager:_rescanPlayers()
	if self._destroyed or not self._running or not self._playerConnsStarted then return false end

	local changed  = false
	local isCustom = self._settings.CUSTOM_CHARACTER_SYSTEM
	local lp       = localPlayer
	local snapshot = Players:GetPlayers()

	for i = 1, #snapshot do
		if not self._running or self._destroyed or not self._playerConnsStarted then break end
		local p = snapshot[i]
		if p ~= lp and isLiveInstance(p) then
			local pd = self._playerTable[p]
			if not pd then
				self:_createPlayerSlot(p, isCustom)
				changed = true
			else
				local wasTracked = pd._entry ~= nil and pd._entry._tracked == true
				if not isCustom and p.Character then
					pd:_onCharacterAdded(p.Character)
				elseif isCustom then
					local customChar = self._customPlayerChars[p]
					if customChar and isLiveInstance(customChar) then
						pd:_onCharacterAdded(customChar)
					end
				end
				pd:EvaluateFilter()
				local nowTracked = pd._entry ~= nil and pd._entry._tracked == true
				if nowTracked ~= wasTracked then
					changed = true
				end
			end
		end
	end
	return changed
end

function Manager:_startPlayerTracking()
	if self._destroyed or not self._running or self._playerConnsStarted then return end
	self._playerConnsStarted = true

	local pgen = self._playerGeneration

	self._connections:Connect(Players.PlayerAdded, function(p)
		if self._destroyed or not self._running or not self._playerConnsStarted then return end
		if p ~= localPlayer and not self._playerTable[p] then
			self:_createPlayerSlot(p, self._settings.CUSTOM_CHARACTER_SYSTEM)
		end
	end, "PlayerAdded")

	self._connections:Connect(Players.PlayerRemoving, function(p)
		self:_setCustomCharMapping(p, nil)
		local pd = self._playerTable[p]
		if pd then
			self._playerTable[p] = nil
			pd:Destroy()
		end
	end, "PlayerRemoving")

	self:_bindLocalTeamSignal()

	local snapshot = Players:GetPlayers()
	local isCustom = self._settings.CUSTOM_CHARACTER_SYSTEM
	local lp       = localPlayer

	for i = 1, #snapshot do
		if not self._running or self._destroyed or not self._playerConnsStarted or not self._settings.PLAYER_ENABLED then return end
		local p = snapshot[i]
		if p ~= lp and not self._playerTable[p] and isLiveInstance(p) then
			self:_createPlayerSlot(p, isCustom)
		end
	end

	if isCustom then
		self:_applyStoredCustomCharacters()
	end

	self._playerRescanTimer = task.delay(2, function()
		self._playerRescanTimer = nil
		if not self._destroyed and self._running and self._playerConnsStarted
			and self._playerGeneration == pgen then
			self:_rescanPlayers()
		end
	end)
end

function Manager:_bindNPCDedup()
	if not self._npcConnections or self._settings.CUSTOM_CHARACTER_SYSTEM then return end
	local conns = self._npcConnections
	local lp    = localPlayer

	local function bindPlayer(p)
		if not p or p == lp then return end
		if p.Character then
			self:_unregisterNPC(p.Character)
		end
		conns:Connect(p:GetPropertyChangedSignal("Character"), function()
			if self._destroyed or not self._running or not self._npcConnsStarted then return end
			if p.Character then
				self:_unregisterNPC(p.Character)
			end
		end, p)
	end

	conns:Connect(Players.PlayerAdded, function(p)
		if self._destroyed or not self._running or not self._npcConnsStarted then return end
		bindPlayer(p)
	end, "NPCDedupPlayerAdded")

	conns:Connect(Players.PlayerRemoving, function(p)
		conns:Disconnect(p)
	end, "NPCDedupPlayerRemoving")

	local snapshot = Players:GetPlayers()
	for i = 1, #snapshot do
		if not self._running or self._destroyed or not self._npcConnsStarted then return end
		bindPlayer(snapshot[i])
	end
end

function Manager:_startNPCTracking()
	if self._destroyed or not self._running or self._npcConnsStarted then return end
	self._npcConnsStarted = true
	self._npcConnections  = ConnectionManager.new()

	self:_bindNPCDedup()
	if not self._running or self._destroyed or not self._npcConnsStarted then return end

	local dirs        = self._settings.NPC_DIRECTORIES
	local hasUserDirs = type(dirs) == "table" and #dirs > 0

	if not hasUserDirs then
		self._usingFallbackWorkspace = true
		self:_activateDirectory(Workspace, true)
		return
	end

	self._usingFallbackWorkspace = false
	for i = 1, #dirs do
		if not self._running or self._destroyed or not self._npcConnsStarted then return end
		self:_bindDirectoryEntry(dirs[i])
	end
end

function Manager:_stopPlayerTracking()
	if not self._playerConnsStarted and next(self._playerTable) == nil then return end
	self._playerConnsStarted = false
	self._playerGeneration   = self._playerGeneration + 1

	local rescanTimer = self._playerRescanTimer
	if rescanTimer then
		self._playerRescanTimer = nil
		if rescanTimer ~= coroutine.running() then
			pcall(task.cancel, rescanTimer)
		end
	end

	if self._connections then
		self._connections:Disconnect("PlayerAdded")
		self._connections:Disconnect("PlayerRemoving")
		self._connections:Disconnect("LocalTeamChanged")
	end

	local toDestroy = {}
	for _, pd in self._playerTable do
		toDestroy[#toDestroy + 1] = pd
	end
	table.clear(self._playerTable)
	table.clear(self._playerCharSet)

	for i = 1, #toDestroy do
		toDestroy[i]:Destroy()
	end
end

function Manager:_stopNPCTracking()
	if not self._npcConnsStarted and next(self._npcSet) == nil then return end
	self._npcConnsStarted        = false
	self._usingFallbackWorkspace = false
	self._generation             = self._generation + 1

	if self._npcConnections then
		self._npcConnections:Destroy()
		self._npcConnections = nil
	end

	self:_clearAllPendingNPCWatches()

	local npcDataList = {}
	for _, data in self._npcSet do
		if data then npcDataList[#npcDataList + 1] = data end
	end
	table.clear(self._npcSet)
	table.clear(self._dirUidMap)
	table.clear(self._dirRefCount)
	table.clear(self._stringDirMap)
	table.clear(self._stringWatchTokens)
	for _, conns in self._stringWatchConns do
		disconnectList(conns)
	end
	table.clear(self._stringWatchConns)
	table.clear(self._npcDirOwners)

	for i = 1, #npcDataList do
		npcDataList[i]:Destroy()
	end
end

function Manager:Start()
	if self._destroyed or self._running then return end
	self._running       = true
	self._runGeneration = self._runGeneration + 1
	self._connections   = ConnectionManager.new()

	if self._settings.PLAYER_ENABLED then
		self:_startPlayerTracking()
	end

	if self._settings.NPC_ENABLED and self._running and not self._destroyed then
		self:_startNPCTracking()
	end
end

function Manager:Stop()
	if self._destroyed or not self._running then return end
	self._running            = false
	self._runGeneration      = self._runGeneration + 1
	self._limbRefreshToken   = nil
	self._customHealthPoller = false

	self:_stopNPCTracking()
	self:_stopPlayerTracking()
	table.clear(self._customHealthGuards)

	if self._connections then
		self._connections:Destroy()
		self._connections = nil
	end
end

function Manager:AddDirectory(dir)
	if self._destroyed then return end
	if type(dir) == "string" then
		dir = normalizeDirectoryPath(dir)
		if dir == "" then return end
	elseif not isLiveInstance(dir) then
		return
	end

	local dirs = self._settings.NPC_DIRECTORIES
	if type(dirs) ~= "table" then
		dirs = {}
		self._settings.NPC_DIRECTORIES = dirs
	end

	for i = 1, #dirs do
		if dirs[i] == dir then return end
	end

	table.insert(dirs, dir)

	if self._running and self._settings.NPC_ENABLED and self._npcConnsStarted then
		if self._usingFallbackWorkspace then
			self._usingFallbackWorkspace = false
			self:_deactivateDirectoryInstance(Workspace)
		end
		self:_bindDirectoryEntry(dir)
	end
end

function Manager:RemoveDirectory(dir)
	if self._destroyed then return end
	if type(dir) == "string" then
		dir = normalizeDirectoryPath(dir)
		if dir == "" then return end
	end

	local dirs = self._settings.NPC_DIRECTORIES
	if type(dirs) ~= "table" then return end

	for i = 1, #dirs do
		if dirs[i] == dir then
			table.remove(dirs, i)

			if type(dir) == "string" then
				self._stringWatchTokens[dir] = nil
				self:_clearStringDirWatch(dir)
			end

			if self._running and self._settings.NPC_ENABLED and self._npcConnsStarted then
				local instance
				if isLiveInstance(dir) then
					instance = dir
				elseif type(dir) == "string" then
					instance = self._stringDirMap[dir]
					self._stringDirMap[dir] = nil
				end

				if instance then
					self:_deactivateDirectoryInstance(instance)
				end

				if #dirs == 0 and not self._usingFallbackWorkspace then
					self._usingFallbackWorkspace = true
					self:_activateDirectory(Workspace, true)
				end
			end
			return
		end
	end
end

function Manager:GetDirectories()
	local dirs = self._settings.NPC_DIRECTORIES
	if type(dirs) ~= "table" then return {} end
	return table.clone(dirs)
end

function Manager:Set(key, value)
	if self._destroyed then return end

	if key == "NPC_DIRECTORIES" then
		local cleanDirs = sanitizeDirectoryList(value)
		if areListsEqual(self._settings[key], cleanDirs) then return end
		self._settings[key] = cleanDirs
	elseif key == "NPC_DETECTION_MODE" then
		local norm = normalizeNPCDetectionMode(value)
		if self._settings[key] == norm then return end
		self._settings[key] = norm
		if self._running and self._npcConnsStarted then
			self:_rescanNPCFilter()
			if norm ~= "Humanoid" then
				self:_rescanAllNPCDirectories()
			end
		end
		return
	elseif FILTER_TABLE_KEYS[key] then
		local nextList = type(value) == "table" and table.clone(value) or nil
		if areListsEqual(self._settings[key], nextList) then return end
		self._settings[key] = nextList
	else
		if self._settings[key] == value then return end
		self._settings[key] = value
	end

	if key == "TARGET_LIMB" then
		self._limbPath = parseLimbPath(value)
		if self._running then
			self:_refreshAllLimbObservers()
		end
		return
	end

	if key == "FORCEFIELD_CHECK" or key == "STOP_TRACKING_ON_DEATH"
		or key == "DEATH_DETECT_METHOD" or key == "CUSTOM_HEALTH_CHECK"
		or key == "CUSTOM_DEATH_EVENTS" then
		if self._running then
			self:_refreshAllTargetGuards()
		end
		return
	end

	if key == "CUSTOM_CHARACTER_SYSTEM" then
		if self._running and self._playerConnsStarted then
			for p, slot in self._playerTable do
				if not self._running or self._destroyed then break end
				slot:UpdateCharacterModeSignals()
				if not value then
					if p.Character then
						slot:_onCharacterAdded(p.Character)
					elseif slot._character then
						slot:_onCharacterRemoving(slot._character)
					end
				else
					local customChar = self._customPlayerChars[p]
					if customChar and isLiveInstance(customChar) then
						slot:_onCharacterAdded(customChar)
					elseif slot._character then
						slot:_onCharacterRemoving(slot._character)
					end
				end
			end
			if value then
				self:_rescanCustomPlayers()
			elseif self._npcConnsStarted then
				self:_bindNPCDedup()
			end
		end
		return
	end

	if key == "GET_PLAYER_FROM_CHARACTER" then
		if self._running and self._npcConnsStarted then
			self:_rescanNPCFilter()
		end
		if self._running and self._settings.CUSTOM_CHARACTER_SYSTEM and self._settings.PLAYER_ENABLED then
			self:_rescanCustomPlayers()
		end
		return
	end

	if key == "PLAYER_WHITELIST" or key == "PLAYER_BLACKLIST"
		or key == "TEAM_WHITELIST" or key == "TEAM_BLACKLIST" then
		self:_recompileFilters()
	end

	if key == "TEAM_MODE" and self._running then
		for _, slot in self._playerTable do
			if not self._running or self._destroyed then break end
			slot:UpdateTeamSignal()
		end
	end

	if key == "TEAM_MODE" or key == "CUSTOM_TEAM_RESOLVER"
		or key == "TEAM_WHITELIST" or key == "TEAM_BLACKLIST"
		or key == "PLAYER_WHITELIST" or key == "PLAYER_BLACKLIST" then
		self:ReevaluatePlayerFilters()
		return
	end

	if key == "NPC_FILTER" then
		self:_rescanNPCFilter()
		if self._running and self._npcConnsStarted and not self:_isHumanoidRequired() then
			self:_rescanAllNPCDirectories()
		end
		return
	end

	if key == "PLAYER_ENABLED" and self._running then
		if value then
			self:_startPlayerTracking()
			if self._settings.CUSTOM_CHARACTER_SYSTEM then
				self:_rescanCustomPlayers()
			end
		else
			self:_stopPlayerTracking()
		end
		return
	end

	if key == "NPC_ENABLED" and self._running then
		if value then
			self:_startNPCTracking()
		else
			self:_stopNPCTracking()
		end
		return
	end

	if key == "NPC_DIRECTORIES" and self._running and self._settings.NPC_ENABLED then
		self:_stopNPCTracking()
		self:_startNPCTracking()
	end
end

function Manager:Get(key)
	local val = self._settings[key]
	if FILTER_TABLE_KEYS[key] and type(val) == "table" then
		return table.clone(val)
	end
	return val
end

function Manager:RegisterPlayerCharacter(player, model)
	if self._destroyed then return end
	if not player or not model or typeof(model) ~= "Instance" or not model:IsA("Model") then return end

	if player == localPlayer then
		self:SetLocalCharacter(model)
		return
	end

	self:_unregisterNPC(model)
	self:_setCustomCharMapping(player, model)

	if not isLiveInstance(self._sampleChar) then
		self._sampleChar = model
		self:_emitReferenceCharIfChanged()
	end

	if not self._running or not self._playerConnsStarted or not self._settings.PLAYER_ENABLED then
		return
	end

	local slot = self._playerTable[player]
	if not slot then
		slot = PlayerSlot.new(self, player, model)
		if self._destroyed or not self._running or not self._playerConnsStarted or not self._settings.PLAYER_ENABLED or self._playerTable[player] then
			slot:Destroy()
		else
			self._playerTable[player] = slot
		end
	else
		slot:_onCharacterAdded(model)
	end
end

function Manager:UnregisterPlayerCharacter(player, model)
	if self._destroyed or not player then return end
	if model == nil or self._customPlayerChars[player] == model then
		self:_setCustomCharMapping(player, nil)
	end
	local pd = self._playerTable[player]
	if pd then
		pd:_onCharacterRemoving(model)
	end
end

function Manager:ReevaluatePlayerFilters()
	if not self._running or self._destroyed then return end
	for _, pd in self._playerTable do
		if not self._running or self._destroyed then break end
		pd:EvaluateFilter()
	end
end

function Manager:SetTargetDead(model, isDead)
	if self._destroyed or not self._running or not model then return end
	local entry = self._npcSet[model]
	if entry then
		entry:SetDead(isDead)
		return
	end
	local player = self:GetPlayerFromCharacter(model)
	if player then
		local slot = self._playerTable[player]
		if slot and slot._entry and slot._character == model then
			slot._entry:SetDead(isDead)
		end
	end
end

function Manager:ReevaluateNPC(model)
	if self._destroyed or not self._running or not self._npcConnsStarted then return end
	if typeof(model) ~= "Instance" or not model:IsA("Model") or not isLiveInstance(model) then return end

	local entry = self._npcSet[model]
	if entry then
		if not entry:IsStructurallyValid() then
			self:_unregisterNPC(model)
		else
			entry:EvaluateFilter(false)
		end
		return
	end

	local matchedDir = nil
	for dir in self._dirUidMap do
		if isLiveInstance(dir) and model:IsDescendantOf(dir) then
			matchedDir = dir
			break
		end
	end
	if matchedDir and not self:_isIgnoredNPCAncestry(model, matchedDir) then
		self:_registerNPC(model, matchedDir, false, true)
	end
end

function Manager:Destroy()
	if self._destroyed then return end
	self:Stop()
	self._destroyed = true

	self._localConns:Destroy()
	table.clear(self._customPlayerChars)
	table.clear(self._customCharToPlayer)
	table.clear(self._playerCharSet)
	table.clear(self._customHealthGuards)
	self._customLocalChar    = nil
	self._localAnchor        = nil
	self._localAnchorChar    = nil
	self._sampleChar         = nil
	self._lastEmittedRefChar = nil

	if self._refCharBindable then
		self._refCharBindable:Destroy()
		self._refCharBindable          = nil
		self.ReferenceCharacterChanged = nil
	end
end

setmetatable(Manager, {
	__call = function(_, userSettings)
		return Manager.new(userSettings)
	end,
})

return {
	Manager                = Manager,
	ConnectionManager      = ConnectionManager,
	NormalizeDirectoryPath = normalizeDirectoryPath,
	ResolveCharacterRoot   = resolveCharacterRoot,
	IsLiveInstance         = isLiveInstance,
}
