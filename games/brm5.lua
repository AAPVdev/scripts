local extender = ...
if type(extender) ~= "table" then return end

local cloneref = type(cloneref) == "function" and cloneref or function(obj) return obj end

-- Services
local Players = cloneref(game:GetService("Players"))

-- Modules
if type(getnilinstances) ~= "function" then return end

local worldServiceModule, replicatorServiceModule, clientServiceModule
local nilInstances = getnilinstances()
for i = 1, #nilInstances do
	local inst = nilInstances[i]
	if inst.ClassName == "ModuleScript" then
		local name = inst.Name
		if name == "WorldService" then
			worldServiceModule = inst
		elseif name == "ReplicatorService" then
			replicatorServiceModule = inst
		elseif name == "ClientService" then
			clientServiceModule = inst
		end
		if worldServiceModule and replicatorServiceModule and clientServiceModule then
			break
		end
	end
end
if not (worldServiceModule and replicatorServiceModule) then return end

local getIdentityFn = type(getthreadidentity) == "function" and getthreadidentity or nil
local setIdentityFn = type(setthreadidentity) == "function" and setthreadidentity or nil

local prevIdentity = nil
if getIdentityFn then
	local okId, curId = pcall(getIdentityFn)
	if okId then prevIdentity = curId end
end

if setIdentityFn then pcall(setIdentityFn, 2) end
local okW, worldService      = pcall(require, worldServiceModule)
local okR, replicatorService = pcall(require, replicatorServiceModule)
local clientService          = nil
if clientServiceModule then
	local okC, cs = pcall(require, clientServiceModule)
	if okC and type(cs) == "table" then
		clientService = cs
	end
end
if setIdentityFn and prevIdentity ~= nil then pcall(setIdentityFn, prevIdentity) end

if not (okW and okR and worldService and replicatorService) then return end

-- State
local worldConns   = extender:NewConnectionManager()
local serviceConns = extender:NewConnectionManager()
local bootConns    = extender:NewConnectionManager()
local localPlayer  = Players.LocalPlayer

local actorByModel     = setmetatable({}, { __mode = "ks" })
local actorMaxHealth   = setmetatable({}, { __mode = "ks" })
local registeredOwners = setmetatable({}, { __mode = "k" })
local playerModels     = setmetatable({}, { __mode = "kvs" })
local rootDeathConns   = {}

local scratchStaleModels = {}
local scratchStaleOwners = {}

local boundWorld    = nil
local boundWorldDir = nil
local savedSettings = nil

-- Helper Functions
local function isExtenderRunning()
	if type(extender.IsRunning) == "function" then
		return extender:IsRunning()
	end
	return extender._running == true and not extender._destroyed
end

local function isValidPlayer(player)
	return typeof(player) == "Instance" and player.Parent ~= nil and player.ClassName == "Player"
end

local function disconnectRootDeath(model)
	local conn = rootDeathConns[model]
	if conn then
		rootDeathConns[model] = nil
		if conn.Connected then
			conn:Disconnect()
		end
	end
end

local function disconnectAllRootDeaths()
	for model, conn in rootDeathConns do
		if conn.Connected then
			conn:Disconnect()
		end
		rootDeathConns[model] = nil
	end
end

local function isActorDead(actor)
	if actor.Alive == false then return true end
	if actor.Zombie then
		return not actor.Health
	end
	local state = actor.CurrentState
	if type(state) == "table" and state.Dead ~= nil then return true end
	local health = actor.Health
	return type(health) == "number" and health <= 0
end

local function bindRootDeath(model, actor)
	if rootDeathConns[model] or extender._destroyed then return end
	local root = actor.RootPart or model.PrimaryPart
	if typeof(root) ~= "Instance" then return end
	rootDeathConns[model] = root.Destroying:Connect(function()
		rootDeathConns[model] = nil
		if extender._destroyed then return end
		if type(extender.SetTargetDead) == "function" and isActorDead(actor) then
			extender:SetTargetDead(model, true)
		end
	end)
end

local function unregisterModel(model, player)
	if not model then return end
	disconnectRootDeath(model)
	if registeredOwners[model] == player then
		registeredOwners[model] = nil
	end
	local actor = actorByModel[model]
	if actor then
		local actors = replicatorService.Actors
		if not (type(actors) == "table" and actor.UID ~= nil and actors[actor.UID] == actor) then
			actorByModel[model]   = nil
			actorMaxHealth[actor] = nil
		end
	end
	if player and playerModels[player] == model then
		playerModels[player] = nil
	end
	if extender._destroyed then return end
	if player == localPlayer then
		if extender:GetLocalCharacter() == model then
			extender:SetLocalCharacter(nil)
		end
	elseif isValidPlayer(player) then
		extender:UnregisterPlayerCharacter(player, model)
	end
end

local function registerActor(actor)
	if type(actor) ~= "table" or extender._destroyed then return end
	local model = actor.Character
	if typeof(model) ~= "Instance" then return end

	actorByModel[model] = actor
	if isExtenderRunning() then
		bindRootDeath(model, actor)
	end
	if model.Parent == nil then return end

	local owner         = actor.Owner
	local isLocalPlayer = actor.IsLocalPlayer == true
	if isLocalPlayer and not owner then
		owner = localPlayer
	end
	if not isValidPlayer(owner) then
		if actor.Owner == nil and not actor.IsLocalPlayer and isExtenderRunning() then
			if type(extender.ReevaluateNPC) == "function" then
				extender:ReevaluateNPC(model)
			end
			if not isActorDead(actor) and type(extender.SetTargetDead) == "function" then
				extender:SetTargetDead(model, false)
			end
		end
		return
	end

	local prevOwner = registeredOwners[model]
	if prevOwner and prevOwner ~= owner then
		unregisterModel(model, prevOwner)
	end

	local prevModel = playerModels[owner]
	if prevModel and prevModel ~= model then
		unregisterModel(prevModel, owner)
	end

	playerModels[owner]     = model
	if registeredOwners[model] == owner then return end
	registeredOwners[model] = owner

	if isLocalPlayer or owner == localPlayer then
		extender:SetLocalCharacter(model)
	else
		if not extender:GetReferenceCharacter() then
			extender:SetSampleCharacter(model)
		end
		extender:RegisterPlayerCharacter(owner, model)
	end
end

local function syncExistingActors()
	if extender._destroyed then return end
	local actors = replicatorService.Actors
	if type(actors) == "table" then
		for _, actor in actors do
			registerActor(actor)
		end
	end
	if replicatorService.LocalActor then
		registerActor(replicatorService.LocalActor)
	end

	local staleCount = 0
	for model, owner in registeredOwners do
		local actor = actorByModel[model]
		local alive = model.Parent ~= nil
			and actor ~= nil
			and type(actors) == "table"
			and actor.UID ~= nil
			and actors[actor.UID] == actor
			and isValidPlayer(owner)
		if not alive then
			staleCount = staleCount + 1
			scratchStaleModels[staleCount] = model
			scratchStaleOwners[staleCount] = owner
		end
	end

	if staleCount > 0 then
		for i = 1, staleCount do
			unregisterModel(scratchStaleModels[i], scratchStaleOwners[i])
			scratchStaleModels[i] = nil
			scratchStaleOwners[i] = nil
		end
	end
end

local function getActorUID(model)
	local primary = model.PrimaryPart
	if primary then
		local uid = primary:GetAttribute("ActorUID")
		if uid ~= nil then return uid end
	end
	for _, child in model:GetChildren() do
		local uid = child:GetAttribute("ActorUID")
		if uid ~= nil then return uid end
	end
	return nil
end

local function resolveActorForModel(model)
	local actor = actorByModel[model]
	if actor then return actor end
	local actors = replicatorService.Actors
	if type(actors) ~= "table" then return nil end
	local uid = getActorUID(model)
	if uid ~= nil then
		actor = actors[uid]
		if type(actor) == "table" and actor.Character == model then
			return actor
		end
	end
	for _, a in actors do
		if type(a) == "table" and a.Character == model then
			return a
		end
	end
	return nil
end

local function customGetPlayer(model)
	if not model then return nil end
	local actor = actorByModel[model]
	if actor then
		local owner = actor.Owner
		if isValidPlayer(owner) then
			return owner
		end
	end
	return nil
end

local function isBRM5AICharacter(model)
	if not model or model.Parent == nil or extender._destroyed then return false end
	local actor = resolveActorForModel(model)
	if actor and actorByModel[model] ~= actor then
		actorByModel[model] = actor
		if isExtenderRunning() then
			bindRootDeath(model, actor)
		end
	end
	return actor ~= nil and actor.Owner == nil and not actor.IsLocalPlayer
end

local function brm5TeamResolver(player)
	if not player or not clientService then return nil end
	local uid = player.UserId
	if (player == localPlayer or (localPlayer and uid == localPlayer.UserId))
		and clientService.LocalClient and clientService.LocalClient.Squad ~= nil then
		return clientService.LocalClient.Squad
	end
	local clients = clientService.Clients
	if type(clients) ~= "table" then return nil end
	local client = clients[player]
	if not client then
		for p, c in clients do
			if p == player or (typeof(p) == "Instance" and p.UserId == uid) then
				client = c
				break
			end
		end
	end
	if client and client.Squad ~= nil then
		return client.Squad
	end
	return nil
end

local function brm5HealthCheck(model)
	if not model or model.Parent == nil then return false end
	local actor = actorByModel[model]
	if actor then
		return not isActorDead(actor)
	end
	local hum = model:FindFirstChildOfClass("Humanoid")
	return not hum or hum.Health > 0
end

local function brm5ESPHealthResolver(model)
	if not model or model.Parent == nil then return nil, nil end
	local actor = actorByModel[model]
	if actor then
		local maxHealth = actor.MaxHealth
		if type(maxHealth) ~= "number" or maxHealth <= 0 then
			local prev   = actorMaxHealth[actor] or 100
			local health = actor.Health
			maxHealth = (type(health) == "number" and health > prev) and health or prev
			actorMaxHealth[actor] = maxHealth
		end
		if isActorDead(actor) then
			return 0, maxHealth
		end
		local health = actor.Health
		if type(health) == "number" then
			return math.max(0, health), maxHealth
		end
		if actor.Zombie then
			return maxHealth, maxHealth
		end
	end
	return nil, nil
end

local function handleModelAdded(child)
	if extender._destroyed or not child or not child:IsA("Model") then return end
	local actor = resolveActorForModel(child)
	if actor then
		registerActor(actor)
		return
	end
	task.defer(function()
		if extender._destroyed or child.Parent == nil then return end
		local deferredActor = resolveActorForModel(child)
		if deferredActor then
			registerActor(deferredActor)
		end
	end)
end

local function finalizeModelRemoved(child)
	if extender._destroyed then return end
	local actor  = actorByModel[child]
	local actors = replicatorService.Actors
	if actor and actor.UID ~= nil and type(actors) == "table" and actors[actor.UID] == actor then
		return
	end
	local player = registeredOwners[child] or (actor and actor.Owner)
	actorByModel[child] = nil
	unregisterModel(child, player)
end

local function handleModelRemoved(child)
	if extender._destroyed or not child or not child:IsA("Model") then return end
	local actor  = actorByModel[child]
	local actors = replicatorService.Actors
	if actor and actor.UID ~= nil and type(actors) == "table" and actors[actor.UID] == actor then
		task.defer(finalizeModelRemoved, child)
		return
	end
	finalizeModelRemoved(child)
end

local function bindActiveWorld(world)
	if world == boundWorld then
		syncExistingActors()
		return
	end
	worldConns:DisconnectAll()
	if boundWorldDir and type(extender.RemoveDirectory) == "function" then
		extender:RemoveDirectory(boundWorldDir)
		boundWorldDir = nil
	end
	boundWorld = world
	if not world then
		syncExistingActors()
		extender:SetLocalCharacter(nil)
		return
	end

	syncExistingActors()

	if extender:IsLiveInstance(world) and type(extender.AddDirectory) == "function" then
		boundWorldDir = world
		extender:AddDirectory(world)
	end

	worldConns:Connect(world.ChildAdded, handleModelAdded, "WorldAdded")
	worldConns:Connect(world.ChildRemoved, handleModelRemoved, "WorldRemoved")
	local inactiveWorld = worldService.InactiveWorld
	if typeof(inactiveWorld) == "Instance" and inactiveWorld ~= world then
		worldConns:Connect(inactiveWorld.ChildAdded, handleModelAdded, "InactiveAdded")
		worldConns:Connect(inactiveWorld.ChildRemoved, handleModelRemoved, "InactiveRemoved")
	end
	if type(worldService.Changed) == "table" and type(worldService.Changed.Connect) == "function" then
		worldConns:Connect(worldService.Changed, function()
			if not extender._destroyed then
				syncExistingActors()
			end
		end, "WorldChanged")
	end
end

-- Core Logic
local function cleanup()
	disconnectAllRootDeaths()
	serviceConns:DisconnectAll()
	worldConns:DisconnectAll()
	bootConns:DisconnectAll()
	if boundWorldDir and not extender._destroyed and type(extender.RemoveDirectory) == "function" then
		extender:RemoveDirectory(boundWorldDir)
	end
	boundWorldDir = nil
	if savedSettings and not extender._destroyed then
		extender:Set("NPC_DETECTION_MODE", savedSettings.NPC_DETECTION_MODE)
		extender:Set("NPC_FILTER", savedSettings.NPC_FILTER)
		extender:Set("CUSTOM_HEALTH_CHECK", savedSettings.CUSTOM_HEALTH_CHECK)
		extender:Set("CUSTOM_DEATH_EVENTS", savedSettings.CUSTOM_DEATH_EVENTS)
		if savedSettings.wroteTeamResolver then
			extender:Set("CUSTOM_TEAM_RESOLVER", savedSettings.CUSTOM_TEAM_RESOLVER)
		end
		if savedSettings.wroteESPHealthResolver then
			extender:Set("ESP_HEALTH_RESOLVER", savedSettings.ESP_HEALTH_RESOLVER)
		end
		savedSettings = nil
	end
	table.clear(registeredOwners)
	table.clear(actorByModel)
	table.clear(actorMaxHealth)
	table.clear(playerModels)
	table.clear(scratchStaleModels)
	table.clear(scratchStaleOwners)
	boundWorld = nil
end

local function setup()
	if extender._destroyed then return end
	if not savedSettings then
		local prevResolver     = extender:Get("ESP_HEALTH_RESOLVER")
		local prevTeamResolver = extender:Get("CUSTOM_TEAM_RESOLVER")
		savedSettings = {
			NPC_DETECTION_MODE     = extender:Get("NPC_DETECTION_MODE"),
			NPC_FILTER             = extender:Get("NPC_FILTER"),
			CUSTOM_HEALTH_CHECK    = extender:Get("CUSTOM_HEALTH_CHECK"),
			CUSTOM_DEATH_EVENTS    = extender:Get("CUSTOM_DEATH_EVENTS"),
			CUSTOM_TEAM_RESOLVER   = prevTeamResolver,
			wroteTeamResolver      = prevTeamResolver == nil and clientService ~= nil,
			ESP_HEALTH_RESOLVER    = prevResolver,
			wroteESPHealthResolver = prevResolver == nil,
		}
	end
	extender:Set("NPC_DETECTION_MODE", "Smart")
	extender:Set("NPC_FILTER", isBRM5AICharacter)
	extender:Set("CUSTOM_HEALTH_CHECK", brm5HealthCheck)
	extender:Set("CUSTOM_DEATH_EVENTS", false)
	if savedSettings.wroteTeamResolver then
		extender:Set("CUSTOM_TEAM_RESOLVER", brm5TeamResolver)
	end
	if savedSettings.wroteESPHealthResolver then
		extender:Set("ESP_HEALTH_RESOLVER", brm5ESPHealthResolver)
	end

	if clientService and type(clientService.SquadChanged) == "table"
		and type(clientService.SquadChanged.Connect) == "function" then
		serviceConns:Connect(clientService.SquadChanged, function()
			if not extender._destroyed and type(extender.ReevaluatePlayerFilters) == "function" then
				extender:ReevaluatePlayerFilters()
			end
		end, "SquadChanged")
	end

	bindActiveWorld(worldService.ActiveWorld)
end

-- Connections / Init
if not localPlayer then
	bootConns:Connect(Players:GetPropertyChangedSignal("LocalPlayer"), function()
		localPlayer = Players.LocalPlayer
		if localPlayer then
			bootConns:DisconnectAll()
		end
	end, "WaitLP")
end

extender:Set("CUSTOM_CHARACTER_SYSTEM", true)
extender:Set("GET_PLAYER_FROM_CHARACTER", customGetPlayer)
extender._customSetup   = setup
extender._customCleanup = cleanup
extender._customDestroy = cleanup

if isExtenderRunning() then
	setup()
else
	syncExistingActors()
end
