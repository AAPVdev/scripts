local extender = ...
if type(extender) ~= "table" then return end

local cloneref           = type(cloneref) == "function" and cloneref or function(obj) return obj end
local hasHookFunction    = type(hookfunction) == "function"
local hasRestoreFunction = type(restorefunction) == "function"
local hasSetStackHidden  = type(setstackhidden) == "function"
local wrapC              = type(newcclosure) == "function" and newcclosure or function(f) return f end

local function hideStackFn(fn)
	if hasSetStackHidden and type(fn) == "function" then
		pcall(setstackhidden, fn, true)
	end
	return fn
end

-- Services
local Players = cloneref(game:GetService("Players"))

-- Modules
if type(getnilinstances) ~= "function" then return end

local worldServiceModule, replicatorServiceModule
local nilInstances = getnilinstances()
for i = 1, #nilInstances do
	local inst = nilInstances[i]
	if inst.ClassName == "ModuleScript" then
		local name = inst.Name
		if name == "WorldService" then
			worldServiceModule = inst
			if replicatorServiceModule then break end
		elseif name == "ReplicatorService" then
			replicatorServiceModule = inst
			if worldServiceModule then break end
		end
	end
end
if not (worldServiceModule and replicatorServiceModule) then return end

local getIdentityFn = type(getthreadidentity) == "function" and getthreadidentity
	or (type(syn) == "table" and type(syn.get_thread_identity) == "function" and syn.get_thread_identity)
	or nil
local setIdentityFn = type(setthreadidentity) == "function" and setthreadidentity
	or (type(syn) == "table" and type(syn.set_thread_identity) == "function" and syn.set_thread_identity)
	or nil

local prevIdentity = nil
if getIdentityFn then
	local okId, curId = pcall(getIdentityFn)
	if okId then prevIdentity = curId end
end

if setIdentityFn then pcall(setIdentityFn, 2) end
local okW, worldService      = pcall(require, worldServiceModule)
local okR, replicatorService = pcall(require, replicatorServiceModule)
if setIdentityFn and prevIdentity ~= nil then pcall(setIdentityFn, prevIdentity) end

if not (okW and okR and worldService and replicatorService) then return end

-- Helper Functions (Connection Manager)
local function createConnectionManager()
	if type(extender.NewConnectionManager) == "function" then
		local cm = extender:NewConnectionManager()
		if cm then return cm end
	end
	local conns = {}
	local manager = {}
	function manager:Track(conn, label)
		if not conn then return nil end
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
	function manager:Connect(sig, fn, label)
		if not sig or not fn then return nil end
		return self:Track(sig:Connect(fn), label)
	end
	function manager:DisconnectAll()
		for _, c in conns do
			if c and c.Connected then c:Disconnect() end
		end
		table.clear(conns)
	end
	function manager:Destroy()
		self:DisconnectAll()
	end
	return manager
end

-- State
local worldConns  = createConnectionManager()
local bootConns   = createConnectionManager()
local localPlayer = Players.LocalPlayer

local actorByModel     = setmetatable({}, { __mode = "ks" })
local actorMaxHealth   = setmetatable({}, { __mode = "ks" })
local registeredOwners = setmetatable({}, { __mode = "k" })
local playerModels     = setmetatable({}, { __mode = "kvs" })
local hookedDiedMts    = {}

local scratchStaleModels = {}
local scratchStaleOwners = {}

local boundWorld             = nil
local boundWorldDir          = nil
local savedSettings          = nil
local hookedCreateActor      = false
local hookedCreateActorViaFn = false
local hadOwnCreateActor      = false
local origCreateActor        = nil

-- Helper Functions
local function isExtenderRunning()
	if type(extender.IsRunning) == "function" then
		return extender:IsRunning()
	end
	return extender._running == true and not extender._destroyed
end

local function isLive(inst)
	if type(extender.IsLiveInstance) == "function" then
		return extender:IsLiveInstance(inst)
	end
	return typeof(inst) == "Instance" and inst.Parent ~= nil and inst:IsDescendantOf(game)
end

local function isValidPlayer(player)
	return typeof(player) == "Instance" and player.Parent ~= nil and player.ClassName == "Player"
end

local function unregisterModel(model, player)
	if not model then return end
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

local function hookActorDied(actor)
	local mt = type(actor) == "table" and getmetatable(actor) or nil
	if type(mt) ~= "table" or hookedDiedMts[mt] then return end
	local origDied = rawget(mt, "Died")
	if type(origDied) ~= "function" then return end

	local callOrig = origDied
	local hookFn = hideStackFn(function(selfActor, ...)
		local res = callOrig(selfActor, ...)
		if not extender._destroyed and type(selfActor) == "table" then
			local char = selfActor.Character
			if char and type(extender.SetTargetDead) == "function" then
				extender:SetTargetDead(char, true)
			end
		end
		return res
	end)

	if hasHookFunction and hasRestoreFunction then
		local okH, realOrig = pcall(hookfunction, origDied, wrapC(hookFn))
		if okH and type(realOrig) == "function" then
			callOrig = realOrig
			hookedDiedMts[mt] = { orig = origDied, viaHookFn = true }
			return
		end
	end

	hookedDiedMts[mt] = { orig = origDied, viaHookFn = false }
	mt.Died = hookFn
end

local function uninstallDiedHooks()
	for mt, rec in hookedDiedMts do
		if rec.viaHookFn and hasRestoreFunction then
			pcall(restorefunction, rec.orig)
		else
			mt.Died = rec.orig
		end
	end
	table.clear(hookedDiedMts)
end

local function registerActor(actor)
	if type(actor) ~= "table" or extender._destroyed then return end
	local model = actor.Character
	if typeof(model) ~= "Instance" then return end

	actorByModel[model] = actor
	if isExtenderRunning() then
		hookActorDied(actor)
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

local function installActorHook()
	if hookedCreateActor or type(replicatorService._createActor) ~= "function" then return end
	hadOwnCreateActor = rawget(replicatorService, "_createActor") ~= nil
	origCreateActor   = replicatorService._createActor
	hookedCreateActor = true

	local callOrig = origCreateActor
	local hookFn = hideStackFn(function(rs, uid, owner, payload, isZombie, pending, ...)
		local res = callOrig(rs, uid, owner, payload, isZombie, pending, ...)
		if not extender._destroyed then
			local actors = rs and rs.Actors
			local actor  = type(actors) == "table" and actors[uid] or nil
			if actor then
				registerActor(actor)
			end
		end
		return res
	end)

	if hasHookFunction and hasRestoreFunction then
		local okH, realOrig = pcall(hookfunction, origCreateActor, wrapC(hookFn))
		if okH and type(realOrig) == "function" then
			callOrig = realOrig
			hookedCreateActorViaFn = true
			return
		end
	end

	hookedCreateActorViaFn = false
	replicatorService._createActor = hookFn
end

local function uninstallActorHook()
	if not hookedCreateActor then return end
	if hookedCreateActorViaFn and hasRestoreFunction then
		pcall(restorefunction, origCreateActor)
	else
		replicatorService._createActor = hadOwnCreateActor and origCreateActor or nil
	end
	hookedCreateActor      = false
	hookedCreateActorViaFn = false
	hadOwnCreateActor      = false
	origCreateActor        = nil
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
	local actor = actorByModel[model]
	if not actor then
		local actors = replicatorService.Actors
		if type(actors) == "table" then
			for _, a in actors do
				if type(a) == "table" and a.Character == model then
					actor = a
					actorByModel[model] = a
					if isExtenderRunning() then
						hookActorDied(a)
					end
					break
				end
			end
		end
	end
	return actor ~= nil and actor.Owner == nil and not actor.IsLocalPlayer
end

local function isActorDead(actor)
	if actor.Alive == false then return true end
	local state = actor.CurrentState
	if type(state) == "table" and state.Dead ~= nil then return true end
	local health = actor.Health
	return type(health) == "number" and health <= 0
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
	end
	return nil, nil
end

local function handleModelRemoved(child)
	if not child or not child:IsA("Model") then return end
	local actor  = actorByModel[child]
	local actors = replicatorService.Actors
	if actor and actor.UID ~= nil and type(actors) == "table" and actors[actor.UID] == actor then
		return
	end
	local player = registeredOwners[child] or (actor and actor.Owner)
	actorByModel[child] = nil
	unregisterModel(child, player)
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

	if isLive(world) and type(extender.AddDirectory) == "function" then
		boundWorldDir = world
		extender:AddDirectory(world)
	end

	worldConns:Connect(world.ChildRemoved, handleModelRemoved, "WorldRemoved")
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
	uninstallActorHook()
	uninstallDiedHooks()
	worldConns:DisconnectAll()
	bootConns:DisconnectAll()
	if boundWorldDir and not extender._destroyed and type(extender.RemoveDirectory) == "function" then
		extender:RemoveDirectory(boundWorldDir)
	end
	boundWorldDir = nil
	if savedSettings and not extender._destroyed then
		extender:Set("NPC_REQUIRE_HUMANOID", savedSettings.NPC_REQUIRE_HUMANOID)
		extender:Set("NPC_FILTER", savedSettings.NPC_FILTER)
		extender:Set("CUSTOM_HEALTH_CHECK", savedSettings.CUSTOM_HEALTH_CHECK)
		extender:Set("CUSTOM_DEATH_EVENTS", savedSettings.CUSTOM_DEATH_EVENTS)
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
		local prevResolver = extender:Get("ESP_HEALTH_RESOLVER")
		savedSettings = {
			NPC_REQUIRE_HUMANOID   = extender:Get("NPC_REQUIRE_HUMANOID"),
			NPC_FILTER             = extender:Get("NPC_FILTER"),
			CUSTOM_HEALTH_CHECK    = extender:Get("CUSTOM_HEALTH_CHECK"),
			CUSTOM_DEATH_EVENTS    = extender:Get("CUSTOM_DEATH_EVENTS"),
			ESP_HEALTH_RESOLVER    = prevResolver,
			wroteESPHealthResolver = prevResolver == nil,
		}
	end
	extender:Set("NPC_REQUIRE_HUMANOID", false)
	extender:Set("NPC_FILTER", isBRM5AICharacter)
	extender:Set("CUSTOM_HEALTH_CHECK", brm5HealthCheck)
	extender:Set("CUSTOM_DEATH_EVENTS", true)
	if savedSettings.wroteESPHealthResolver then
		extender:Set("ESP_HEALTH_RESOLVER", brm5ESPHealthResolver)
	end

	installActorHook()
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
