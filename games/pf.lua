local extender = ...
if type(extender) ~= "table" then return end

local cloneref = type(cloneref) == "function" and cloneref or function(obj) return obj end

if type(getactorstates) ~= "function" or type(create_comm_channel) ~= "function" then
	return
end

-- Services
local Players   = cloneref(game:GetService("Players"))
local RunService = cloneref(game:GetService("RunService"))
local CoreGui   = cloneref(game:GetService("CoreGui"))
local Workspace = cloneref(game:GetService("Workspace"))

-- State
local conns          = extender:NewConnectionManager()
local bootConns      = extender:NewConnectionManager()
local localPlayer    = Players.LocalPlayer

local playerByModel  = setmetatable({}, { __mode = "k" })
local partsByModel   = setmetatable({}, { __mode = "k" })
local healthByModel  = setmetatable({}, { __mode = "k" })
local modelByPlayer  = setmetatable({}, { __mode = "kv" })

local savedSettings  = nil
local sampleRig      = nil
local recvConn       = nil
local actorStateConn = nil
local cmdChannel     = nil
local recvId         = nil
local cmdId          = nil
local actorReady     = false
local activeGen      = 0

local PF_BBOX_SIZE       = Vector3.new(4, 5.5, 2)
local PF_MAX_HITBOX_AXIS = 12
local BRICK_GHOSTS       = BrickColor.new("Bright orange")
local BRICK_PHANTOMS     = BrickColor.new("Bright blue")

local MAIN_LIMB_ALIASES = {
	head           = "Head",
	torso          = "Torso",
	humanoidrootpart = "Torso",
	uppertorso     = "Torso",
	lowertorso     = "Torso",
	["left arm"]   = "Left Arm",
	leftupperarm   = "Left Arm",
	leftlowerarm   = "Left Arm",
	lefthand       = "Left Arm",
	["right arm"]  = "Right Arm",
	rightupperarm  = "Right Arm",
	rightlowerarm  = "Right Arm",
	righthand      = "Right Arm",
	["left leg"]   = "Left Leg",
	leftupperleg   = "Left Leg",
	leftlowerleg   = "Left Leg",
	leftfoot       = "Left Leg",
	["right leg"]  = "Right Leg",
	rightupperleg  = "Right Leg",
	rightlowerleg  = "Right Leg",
	rightfoot      = "Right Leg",
}

local ACTOR_SOURCE = [[
	local recvId, cmdId, gen = ...
	local recvCh = get_comm_channel(recvId)
	local cmdCh  = get_comm_channel(cmdId)

	local mods = type(getloadedmodules) == "function" and getloadedmodules() or {}
	local repMod, hbMod = nil, nil
	for i = 1, #mods do
		local m = mods[i]
		local name = m.Name
		if name == "ReplicationInterface" then
			repMod = m
		elseif name == "HitBoxConfig" then
			hbMod = m
		end
		if repMod and hbMod then break end
	end
	if not (repMod and hbMod) then
		return
	end

	local okRep, ReplicationInterface = pcall(require, repMod)
	local okHB, HitBoxConfig           = pcall(require, hbMod)
	if not (okRep and okHB and ReplicationInterface and HitBoxConfig) then
		return
	end

	local RunService = game:GetService("RunService")

	local LIMB_ALIASES = {
		head           = "Head",
		torso          = "Torso",
		humanoidrootpart = "Torso",
		uppertorso     = "Torso",
		lowertorso     = "Torso",
		["left arm"]   = "Left Arm",
		leftupperarm   = "Left Arm",
		leftlowerarm   = "Left Arm",
		lefthand       = "Left Arm",
		["right arm"]  = "Right Arm",
		rightupperarm  = "Right Arm",
		rightlowerarm  = "Right Arm",
		righthand      = "Right Arm",
		["left leg"]   = "Left Leg",
		leftupperleg   = "Left Leg",
		leftlowerleg   = "Left Leg",
		leftfoot       = "Left Leg",
		["right leg"]  = "Right Leg",
		rightupperleg  = "Right Leg",
		rightlowerleg  = "Right Leg",
		rightfoot      = "Right Leg",
	}

	local function mapLimbName(name)
		if type(name) ~= "string" then return nil end
		local leaf = name:match("([^%.]+)$") or name
		return LIMB_ALIASES[string.lower(leaf)]
	end

	local function ensureWritable(tbl)
		if type(tbl) ~= "table" then return end
		if type(isreadonly) == "function" and isreadonly(tbl) then
			if type(setreadonly) == "function" then
				pcall(setreadonly, tbl, false)
			elseif type(makewritable) == "function" then
				pcall(makewritable, tbl)
			end
		end
	end

	local hbConfigs = {}
	local origConfigs = {}
	local function captureConfig(cfg)
		if type(cfg) ~= "table" or origConfigs[cfg] then return end
		local snap = {}
		for partName, entry in pairs(cfg) do
			if type(entry) == "table" and entry.size ~= nil then
				snap[partName] = {
					size   = entry.size,
					radius = entry.radius,
				}
			end
		end
		origConfigs[cfg] = snap
		hbConfigs[#hbConfigs + 1] = cfg
	end

	local okF, cfgDesktop = pcall(HitBoxConfig.get, HitBoxConfig, false)
	if okF then captureConfig(cfgDesktop) end
	local okT, cfgConsole = pcall(HitBoxConfig.get, HitBoxConfig, true)
	if okT then captureConfig(cfgConsole) end

	local function restoreAllHitboxes()
		for i = 1, #hbConfigs do
			local cfg  = hbConfigs[i]
			local snap = origConfigs[cfg]
			if snap then
				ensureWritable(cfg)
				for partName, orig in pairs(snap) do
					local entry = cfg[partName]
					if type(entry) == "table" then
						ensureWritable(entry)
						entry.size   = orig.size
						entry.radius = orig.radius
					end
				end
			end
		end
	end

	local PF_MAX_AXIS = 12

	local function clampHitboxVec(vec)
		return Vector3.new(
			math.clamp(vec.X, 1, PF_MAX_AXIS),
			math.clamp(vec.Y, 1, PF_MAX_AXIS),
			math.clamp(vec.Z, 1, PF_MAX_AXIS)
		)
	end

	local function applyHitbox(active, limbName, sizeVec)
		restoreAllHitboxes()
		if not active or typeof(sizeVec) ~= "Vector3" then return end
		local targetKey = mapLimbName(limbName)
		if not targetKey then return end
		local clampedVec = clampHitboxVec(sizeVec)
		for i = 1, #hbConfigs do
			local cfg   = hbConfigs[i]
			local entry = cfg[targetKey]
			if type(entry) == "table" then
				ensureWritable(cfg)
				ensureWritable(entry)
				entry.size = clampedVec
			end
		end
	end

	local tracked = {}
	local tickGen = 0
	local deadList = {}

	local function emitFullState(forceAll)
		tickGen = tickGen + 1
		local operate = ReplicationInterface.operateOnAllEntries
		if type(operate) ~= "function" then return end

		operate(function(player, entry)
			if type(entry) ~= "table" then return end
			local rec = tracked[player]
			if not rec then
				rec = { gen = tickGen }
				tracked[player] = rec
			else
				rec.gen = tickGen
			end

			local alive = entry.isAlive and entry:isAlive() == true or false
			local tpo   = alive and entry.getThirdPersonObject and entry:getThirdPersonObject() or nil
			local model = tpo and tpo.getCharacterModel and tpo:getCharacterModel() or nil
			local health, maxHealth = 0, 100
			if entry.getHealth then
				local okH, h, mh = pcall(entry.getHealth, entry)
				if okH and type(h) == "number" then
					health    = h
					maxHealth = (type(mh) == "number" and mh > 0) and mh or 100
				end
			end

			if alive and typeof(model) == "Instance" then
				if forceAll or not rec.alive or rec.model ~= model then
					local hash = tpo and tpo.getCharacterHash and tpo:getCharacterHash() or nil
					rec.alive     = true
					rec.model     = model
					rec.health    = health
					rec.maxHealth = maxHealth
					recvCh:Fire({
						kind      = "spawn",
						gen       = gen,
						player    = player,
						model     = model,
						head      = hash and hash.Head or nil,
						torso     = hash and hash.Torso or nil,
						leftArm   = hash and hash["Left Arm"] or nil,
						rightArm  = hash and hash["Right Arm"] or nil,
						leftLeg   = hash and hash["Left Leg"] or nil,
						rightLeg  = hash and hash["Right Leg"] or nil,
						health    = health,
						maxHealth = maxHealth,
					})
				elseif math.abs((rec.health or -1) - health) >= 0.5 or rec.maxHealth ~= maxHealth then
					rec.health    = health
					rec.maxHealth = maxHealth
					recvCh:Fire({
						kind      = "health",
						gen       = gen,
						player    = player,
						model     = model,
						health    = health,
						maxHealth = maxHealth,
					})
				end
			elseif rec.alive or rec.model ~= nil then
				local oldModel = rec.model
				rec.alive = false
				rec.model = nil
				recvCh:Fire({
					kind   = "despawn",
					gen    = gen,
					player = player,
					model  = oldModel,
				})
			end
		end)

		local dc = 0
		for player, rec in pairs(tracked) do
			if rec.gen ~= tickGen then
				dc = dc + 1
				deadList[dc] = player
			end
		end
		for i = 1, dc do
			local player = deadList[i]
			deadList[i] = nil
			local rec = tracked[player]
			if rec and rec.model ~= nil then
				recvCh:Fire({
					kind   = "despawn",
					gen    = gen,
					player = player,
					model  = rec.model,
				})
			end
			tracked[player] = nil
		end
	end

	local alive = true
	local accum = 0
	local hbConn, cmdConn

	local function shutdown()
		if not alive then return end
		alive = false
		if hbConn and hbConn.Connected then hbConn:Disconnect() end
		if cmdConn and cmdConn.Connected then cmdConn:Disconnect() end
		restoreAllHitboxes()
		table.clear(tracked)
	end

	cmdConn = cmdCh.Event:Connect(function(msg)
		if not alive or type(msg) ~= "table" then return end
		if msg.gen ~= nil and msg.gen ~= gen then
			if msg.cmd == "shutdown" then
				shutdown()
			end
			return
		end
		if msg.cmd == "hitbox" then
			applyHitbox(msg.active == true, msg.limb, msg.size)
		elseif msg.cmd == "resync" then
			emitFullState(true)
		elseif msg.cmd == "shutdown" then
			shutdown()
		end
	end)

	hbConn = RunService.Heartbeat:Connect(function(dt)
		if not alive then return end
		accum = accum + dt
		if accum < 0.1 then return end
		accum = 0
		emitFullState(false)
	end)

	recvCh:Fire({ kind = "ready", gen = gen })
	emitFullState(true)
]]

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

local function resolveSizeVector(val)
	if typeof(val) == "Vector3" then
		return Vector3.new(
			math.clamp(val.X, 1, PF_MAX_HITBOX_AXIS),
			math.clamp(val.Y, 1, PF_MAX_HITBOX_AXIS),
			math.clamp(val.Z, 1, PF_MAX_HITBOX_AXIS)
		)
	end
	local n = math.clamp(tonumber(val) or 15, 1, PF_MAX_HITBOX_AXIS)
	return Vector3.new(n, n, n)
end

local function mapLimbNameMain(name)
	if type(name) ~= "string" then return "Head" end
	local leaf = name:match("([^%.]+)$") or name
	return MAIN_LIMB_ALIASES[string.lower(leaf)] or "Head"
end

local function createSampleRig()
	if sampleRig and sampleRig.Parent then
		return sampleRig
	end
	local model = Instance.new("Model")
	model.Name = "PFSampleRig"
	model.Archivable = false

	local partNames = { "Head", "Torso", "Left Arm", "Right Arm", "Left Leg", "Right Leg" }
	for i = 1, #partNames do
		local p = Instance.new("Part")
		p.Name = partNames[i]
		p.Size = Vector3.new(1, 1, 1)
		p.Transparency = 1
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.Anchored = true
		p.Archivable = false
		p.Parent = model
		if partNames[i] == "Torso" then
			model.PrimaryPart = p
		end
	end

	model.Parent = CoreGui
	sampleRig = model
	return model
end

local function destroySampleRig()
	if sampleRig then
		if extender:GetReferenceCharacter() == sampleRig and type(extender.SetSampleCharacter) == "function" then
			pcall(extender.SetSampleCharacter, extender, nil)
		end
		pcall(sampleRig.Destroy, sampleRig)
		sampleRig = nil
	end
end

local function syncHitboxConfig()
	if not (actorReady and cmdChannel) then return end
	local active = isExtenderRunning() and extender:Get("PLAYER_ENABLED") ~= false
	local limb   = extender:Get("TARGET_LIMB") or "Head"
	local size   = resolveSizeVector(extender:Get("LIMB_SIZE"))
	pcall(cmdChannel.Fire, cmdChannel, {
		cmd    = "hitbox",
		gen    = activeGen,
		active = active,
		limb   = limb,
		size   = size,
	})
end

local function clearPlayerData(player, model)
	if model then
		playerByModel[model] = nil
		partsByModel[model]  = nil
		healthByModel[model] = nil
		if player and modelByPlayer[player] == model then
			modelByPlayer[player] = nil
		end
		if not extender._destroyed then
			pcall(extender.SetTargetDead, extender, model, true)
			if isValidPlayer(player) then
				pcall(extender.UnregisterPlayerCharacter, extender, player, model)
			end
		end
	elseif player then
		local prevModel = modelByPlayer[player]
		if prevModel then
			clearPlayerData(player, prevModel)
		end
	end
end

local function handleActorMessage(msg)
	if type(msg) ~= "table" or msg.gen ~= activeGen or extender._destroyed then return end
	local kind = msg.kind

	if kind == "ready" then
		actorReady = true
		syncHitboxConfig()
		return
	end

	if not isExtenderRunning() then return end

	local player = msg.player
	local model  = msg.model

	if kind == "spawn" then
		if not isValidPlayer(player) or typeof(model) ~= "Instance" then return end
		local prevModel = modelByPlayer[player]
		if prevModel and prevModel ~= model then
			clearPlayerData(player, prevModel)
		end

		playerByModel[model]  = player
		modelByPlayer[player] = model
		partsByModel[model] = {
			Head          = msg.head,
			Torso         = msg.torso,
			["Left Arm"]  = msg.leftArm,
			["Right Arm"] = msg.rightArm,
			["Left Leg"]  = msg.leftLeg,
			["Right Leg"] = msg.rightLeg,
		}
		healthByModel[model] = {
			alive     = true,
			health    = msg.health or 100,
			maxHealth = msg.maxHealth or 100,
		}

		extender:RegisterPlayerCharacter(player, model)
		extender:SetTargetDead(model, false)
	elseif kind == "health" then
		if typeof(model) ~= "Instance" then return end
		local rec = healthByModel[model]
		if rec then
			rec.health    = msg.health or rec.health
			rec.maxHealth = msg.maxHealth or rec.maxHealth
		else
			healthByModel[model] = {
				alive     = true,
				health    = msg.health or 100,
				maxHealth = msg.maxHealth or 100,
			}
		end
	elseif kind == "despawn" then
		clearPlayerData(player, model or (player and modelByPlayer[player]))
	end
end

local function pfGetPlayer(model)
	return model and playerByModel[model] or nil
end

local function pfHealthCheck(model)
	if not model then return false end
	local h = healthByModel[model]
	if h then
		return h.alive == true and (h.health or 0) > 0
	end
	return model.Parent ~= nil
end

local function pfESPHealthResolver(model)
	if not model then return nil, nil end
	local h = healthByModel[model]
	if h then
		if not h.alive then
			return 0, h.maxHealth or 100
		end
		return math.max(0, h.health or 0), (h.maxHealth and h.maxHealth > 0) and h.maxHealth or 100
	end
	return nil, nil
end

local BONE_PART_ORDER = { "Head", "Torso", "Left Arm", "Right Arm", "Left Leg", "Right Leg" }
local BONE_LINK_NAMES = {
	{ "Head",  "Torso" },
	{ "Torso", "Left Arm" },
	{ "Torso", "Right Arm" },
	{ "Torso", "Left Leg" },
	{ "Torso", "Right Leg" },
}

local function pfESPSkeletonResolver(model)
	local p = model and partsByModel[model]
	if not p then return nil, nil end

	local parts = {}
	local idxByName = {}
	for i = 1, #BONE_PART_ORDER do
		local name = BONE_PART_ORDER[i]
		local inst = p[name]
		if inst and inst.Parent ~= nil then
			local idx = #parts + 1
			parts[idx] = inst
			idxByName[name] = idx
		end
	end

	local links = {}
	for i = 1, #BONE_LINK_NAMES do
		local pair = BONE_LINK_NAMES[i]
		local a = idxByName[pair[1]]
		local b = idxByName[pair[2]]
		if a and b then
			links[#links + 1] = a
			links[#links + 1] = b
		end
	end

	if #links == 0 then return nil, nil end
	return parts, links
end

local function pfESPBBoxResolver(model)
	if model and partsByModel[model] then
		return PF_BBOX_SIZE
	end
	return nil
end

local function pfESPRootResolver(model)
	local p = model and partsByModel[model]
	if not p then return nil end
	local torso = p.Torso
	if torso and torso.Parent ~= nil then
		return torso
	end
	return nil
end

local function pfESPLimbBoundsResolver(model)
	if not (isExtenderRunning() and extender:Get("PLAYER_ENABLED") ~= false) then
		return nil, nil
	end
	local p = model and partsByModel[model]
	if not p then return nil, nil end
	local key  = mapLimbNameMain(extender:Get("TARGET_LIMB"))
	local part = p[key]
	if not part or part.Parent == nil then
		return nil, nil
	end
	return part, resolveSizeVector(extender:Get("LIMB_SIZE"))
end

local function pfTeamResolver(player)
	if typeof(player) ~= "Instance" or player.ClassName ~= "Player" then return nil end
	local bc = player.TeamColor
	if bc == BRICK_GHOSTS then
		return "Ghosts"
	elseif bc == BRICK_PHANTOMS then
		return "Phantoms"
	end
	local team = player.Team
	return team and team.Name or tostring(bc)
end

local function syncLocalRigFromIgnore()
	if extender._destroyed then return end
	local ignore = Workspace:FindFirstChild("Ignore")
	local found  = nil
	if ignore then
		local children = ignore:GetChildren()
		for i = 1, #children do
			local ch = children[i]
			if ch:IsA("Model") then
				local hum = ch:FindFirstChildOfClass("Humanoid")
				if hum and hum.Health > 0 then
					found = ch
					break
				end
			end
		end
	end
	if found and found:FindFirstChild("Head") then
		extender:SetLocalCharacter(found)
	elseif extender:GetLocalCharacter() ~= nil then
		extender:SetLocalCharacter(nil)
	end
end

local function attachActorStates()
	local states = getactorstates()
	for i = 1, #states do
		local st = states[i]
		if st and st.IsActorState and type(st.Execute) == "function" then
			pcall(st.Execute, st, ACTOR_SOURCE, recvId, cmdId, activeGen)
		end
	end
end

-- Core Logic
local function cleanup()
	activeGen  = activeGen + 1
	actorReady = false

	if cmdChannel then
		pcall(cmdChannel.Fire, cmdChannel, { cmd = "shutdown", gen = activeGen - 1 })
		cmdChannel = nil
	end
	if recvConn and recvConn.Connected then
		recvConn:Disconnect()
	end
	recvConn = nil
	if actorStateConn and actorStateConn.Connected then
		actorStateConn:Disconnect()
	end
	actorStateConn = nil

	conns:DisconnectAll()
	bootConns:DisconnectAll()
	destroySampleRig()

	extender._customHitboxMode = false
	extender._customHitboxSync = nil

	if savedSettings and not extender._destroyed then
		extender:Set("CUSTOM_HEALTH_CHECK", savedSettings.CUSTOM_HEALTH_CHECK)
		extender:Set("CUSTOM_DEATH_EVENTS", savedSettings.CUSTOM_DEATH_EVENTS)
		if savedSettings.wroteTeamResolver then
			extender:Set("CUSTOM_TEAM_RESOLVER", savedSettings.CUSTOM_TEAM_RESOLVER)
		end
		if savedSettings.wroteESPHealthResolver then
			extender:Set("ESP_HEALTH_RESOLVER", savedSettings.ESP_HEALTH_RESOLVER)
		end
		if savedSettings.wroteESPSkeletonResolver then
			extender:Set("ESP_SKELETON_RESOLVER", savedSettings.ESP_SKELETON_RESOLVER)
		end
		if savedSettings.wroteESPBBoxResolver then
			extender:Set("ESP_BBOX_RESOLVER", savedSettings.ESP_BBOX_RESOLVER)
		end
		if savedSettings.wroteESPRootResolver then
			extender:Set("ESP_ROOT_RESOLVER", savedSettings.ESP_ROOT_RESOLVER)
		end
		if savedSettings.wroteESPLimbBoundsResolver then
			extender:Set("ESP_LIMB_BOUNDS_RESOLVER", savedSettings.ESP_LIMB_BOUNDS_RESOLVER)
		end
		savedSettings = nil
	end

	table.clear(playerByModel)
	table.clear(partsByModel)
	table.clear(healthByModel)
	table.clear(modelByPlayer)
end

local function setup()
	if extender._destroyed then return end

	if not savedSettings then
		local prevHealth     = extender:Get("ESP_HEALTH_RESOLVER")
		local prevSkeleton   = extender:Get("ESP_SKELETON_RESOLVER")
		local prevBBox       = extender:Get("ESP_BBOX_RESOLVER")
		local prevRoot       = extender:Get("ESP_ROOT_RESOLVER")
		local prevLimbBounds = extender:Get("ESP_LIMB_BOUNDS_RESOLVER")
		local prevTeam       = extender:Get("CUSTOM_TEAM_RESOLVER")
		savedSettings = {
			CUSTOM_HEALTH_CHECK        = extender:Get("CUSTOM_HEALTH_CHECK"),
			CUSTOM_DEATH_EVENTS        = extender:Get("CUSTOM_DEATH_EVENTS"),
			CUSTOM_TEAM_RESOLVER       = prevTeam,
			wroteTeamResolver          = prevTeam == nil,
			ESP_HEALTH_RESOLVER        = prevHealth,
			wroteESPHealthResolver     = prevHealth == nil,
			ESP_SKELETON_RESOLVER      = prevSkeleton,
			wroteESPSkeletonResolver   = prevSkeleton == nil,
			ESP_BBOX_RESOLVER          = prevBBox,
			wroteESPBBoxResolver       = prevBBox == nil,
			ESP_ROOT_RESOLVER          = prevRoot,
			wroteESPRootResolver       = prevRoot == nil,
			ESP_LIMB_BOUNDS_RESOLVER   = prevLimbBounds,
			wroteESPLimbBoundsResolver = prevLimbBounds == nil,
		}
	end

	extender._customHitboxMode = true
	extender._customHitboxSync = syncHitboxConfig

	extender:SetSampleCharacter(createSampleRig())
	extender:Set("CUSTOM_HEALTH_CHECK", pfHealthCheck)
	extender:Set("CUSTOM_DEATH_EVENTS", true)
	if savedSettings.wroteTeamResolver then
		extender:Set("CUSTOM_TEAM_RESOLVER", pfTeamResolver)
	end
	if savedSettings.wroteESPHealthResolver then
		extender:Set("ESP_HEALTH_RESOLVER", pfESPHealthResolver)
	end
	if savedSettings.wroteESPSkeletonResolver then
		extender:Set("ESP_SKELETON_RESOLVER", pfESPSkeletonResolver)
	end
	if savedSettings.wroteESPBBoxResolver then
		extender:Set("ESP_BBOX_RESOLVER", pfESPBBoxResolver)
	end
	if savedSettings.wroteESPRootResolver then
		extender:Set("ESP_ROOT_RESOLVER", pfESPRootResolver)
	end
	if savedSettings.wroteESPLimbBoundsResolver then
		extender:Set("ESP_LIMB_BOUNDS_RESOLVER", pfESPLimbBoundsResolver)
	end

	-- Tear down any prior bridge before starting fresh
	activeGen  = activeGen + 1
	actorReady = false
	if recvConn and recvConn.Connected then recvConn:Disconnect() end
	if actorStateConn and actorStateConn.Connected then actorStateConn:Disconnect() end
	conns:DisconnectAll()

	local rId, rCh = create_comm_channel()
	local cId, cCh = create_comm_channel()
	recvId     = rId
	cmdId      = cId
	cmdChannel = cCh
	recvConn   = rCh.Event:Connect(handleActorMessage)

	attachActorStates()

	if on_actor_state_created then
		local okC, conn = pcall(function()
			return on_actor_state_created:Connect(function(actor)
				if extender._destroyed or not isExtenderRunning() then return end
				local st = type(getluastate) == "function" and getluastate(actor) or nil
				if st and st.IsActorState and type(st.Execute) == "function" then
					pcall(st.Execute, st, ACTOR_SOURCE, recvId, cmdId, activeGen)
				end
			end)
		end)
		if okC and conn then
			actorStateConn = conn
		end
	end

	local ignore = Workspace:FindFirstChild("Ignore")
	if ignore then
		conns:Connect(ignore.ChildAdded, syncLocalRigFromIgnore, "IgnoreAdd")
		conns:Connect(ignore.ChildRemoved, syncLocalRigFromIgnore, "IgnoreRem")
	end
	syncLocalRigFromIgnore()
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
extender:Set("GET_PLAYER_FROM_CHARACTER", pfGetPlayer)
extender._customSetup   = setup
extender._customCleanup = cleanup
extender._customDestroy = cleanup

if isExtenderRunning() then
	setup()
end
