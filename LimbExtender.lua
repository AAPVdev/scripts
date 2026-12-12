local cloneref  = type(cloneref) == "function" and cloneref or function(obj) return obj end
local globalEnv = type(getgenv) == "function" and getgenv() or _G

-- Services
local Players    = cloneref(game:GetService("Players"))
local RunService = cloneref(game:GetService("RunService"))
local Workspace  = cloneref(game:GetService("Workspace"))

-- State
local localPlayer = Players.LocalPlayer

local limbData = globalEnv.limbExtenderData or {}
globalEnv.limbExtenderData = limbData

limbData.limbBlocked           = limbData.limbBlocked           or {}
if getmetatable(limbData.limbBlocked) ~= nil then
	setmetatable(limbData.limbBlocked, nil)
end
limbData.ownWatchCallbacks     = limbData.ownWatchCallbacks     or setmetatable({}, { __mode = "ks" })
limbData._spoofReadKeys        = limbData._spoofReadKeys        or {}
limbData._spoofWriteKeys       = limbData._spoofWriteKeys       or {}
limbData._spoofFirstByte       = limbData._spoofFirstByte       or {}
limbData._readNegCount         = limbData._readNegCount         or 0
limbData._writeNegCount        = limbData._writeNegCount        or 0
limbData._gameScriptFns        = limbData._gameScriptFns        or {}
limbData.chamsIdCounter        = limbData.chamsIdCounter        or 0
limbData._hooksV2Installed     = limbData._hooksV2Installed     or false
limbData._hooksArmed           = limbData._hooksArmed           or limbData._hooksV2Installed or false
limbData._hookBackend          = limbData._hookBackend          or nil
limbData._getPropSigHandler    = nil
limbData._active               = limbData._active               or false

local function terminateExisting()
	if type(limbData.terminate) == "function" then
		pcall(limbData.terminate)
		limbData.terminate = nil
	end
	table.clear(limbData.limbBlocked)
	limbData._active = false
	if type(limbData._disarmHooks) == "function" then
		pcall(limbData._disarmHooks)
	end
end

local hasLoadstring               = type(loadstring) == "function"
local okHttp, httpGetFn           = pcall(function() return game.HttpGet end)
local hasHttpGet                  = okHttp and type(httpGetFn) == "function"
local okSig, rawGetPropChangedSig = pcall(function() return game.GetPropertyChangedSignal end)
local hasGetPropSig               = okSig and type(rawGetPropChangedSig) == "function"
local hasCheckcaller              = type(checkcaller) == "function"
local hasGetconnections           = type(getconnections) == "function"
local hasHookmetamethod           = type(hookmetamethod) == "function"
local hasGetrawmetatable          = type(getrawmetatable) == "function"
local hasSetreadonly              = type(setreadonly) == "function"
local hasSetStackHidden           = type(setstackhidden) == "function"

local function hideStackFn(fn)
	if hasSetStackHidden and type(fn) == "function" then
		pcall(setstackhidden, fn, true)
	end
	return fn
end

if hasGetPropSig and not limbData._origGetPropSig then
	limbData._origGetPropSig = rawGetPropChangedSig
end

local getIdentityFn = type(getthreadidentity) == "function" and getthreadidentity or nil
local setIdentityFn = type(setthreadidentity) == "function" and setthreadidentity or nil
local hasThreadIdentity = getIdentityFn ~= nil and setIdentityFn ~= nil
local executorIdentity  = nil
local fastIdentity      = false
if hasThreadIdentity then
	local okId, curId = pcall(getIdentityFn)
	if okId and type(curId) == "number" then
		executorIdentity = curId >= 6 and curId or 8
		if pcall(setIdentityFn, executorIdentity) then
			pcall(setIdentityFn, curId)
			fastIdentity = true
		end
	else
		executorIdentity = 8
	end
end

local function beginElevated()
	if not hasThreadIdentity then return nil end
	if fastIdentity then
		local curId = getIdentityFn()
		if type(curId) == "number" and curId < executorIdentity then
			setIdentityFn(executorIdentity)
			return curId
		end
		return nil
	end
	local okId, curId = pcall(getIdentityFn)
	if okId and type(curId) == "number" and curId < executorIdentity then
		if pcall(setIdentityFn, executorIdentity) then
			return curId
		end
	end
	return nil
end

local function endElevated(prevIdentity)
	if prevIdentity ~= nil then
		if fastIdentity then
			setIdentityFn(prevIdentity)
		else
			pcall(setIdentityFn, prevIdentity)
		end
	end
end

local COSMETIC_BATCH_SIZE      = 16
local DYNAMIC_SLICE_SIZE       = 16
local MAX_SIZE_WRITES_PER_FRAME = 4
local DYNAMIC_SCALE_STEPS      = 10
local DYNAMIC_SCALE_INV_STEPS  = 1 / DYNAMIC_SCALE_STEPS
local DYNAMIC_HYSTERESIS       = 0.65
local DIRTY_COALESCE_INTERVAL  = 0.03
local NON_HRP_ROOT_PRIORITY    = -127
local DIST_MAX_PAD             = 5
local DIST_MIN_FACTOR          = 0.1
local MIN_LIMB_AXIS            = 0.05
local CONN_RECHECK_INTERVAL    = 1.0

local READ_SPECIAL_COM      = 3

local ROOT_PART_NAMES = {
	"HumanoidRootPart",
	"Root",
	"UpperTorso",
	"Torso",
	"Head",
}

local LIMB_PROPS = {
	Size                 = { writable = true,  staticWatch = false, valType = "Vector3" },
	Transparency         = { writable = true,  staticWatch = true,  valType = "number"  },
	CanTouch             = { writable = true,  staticWatch = true,  valType = "boolean" },
	CastShadow           = { writable = true,  staticWatch = true,  valType = "boolean" },
	Massless             = { writable = true,  staticWatch = true,  valType = "boolean" },
	RootPriority         = { writable = true,  staticWatch = true,  valType = "int8"    },
	Mass                 = { writable = false, staticWatch = false },
	AssemblyMass         = { writable = false, staticWatch = false },
	CenterOfMass         = { writable = false, staticWatch = false },
	AssemblyCenterOfMass = { writable = false, staticWatch = false },
}

local PROP_ALIASES = {
	size                 = "Size",
	transparency         = "Transparency",
	canTouch             = "CanTouch",
	castShadow           = "CastShadow",
	massless             = "Massless",
	rootPriority         = "RootPriority",
	mass                 = "Mass",
	assemblyMass         = "AssemblyMass",
	centerOfMass         = "CenterOfMass",
	assemblyCenterOfMass = "AssemblyCenterOfMass",
}

local CLAMPED_UNIT_KEYS = {
	LIMB_TRANSPARENCY          = true,
	CHAMS_FILL_TRANSPARENCY    = true,
	CHAMS_OUTLINE_TRANSPARENCY = true,
}

local ESP_DIRECT_KEY_MAP = {
	ESP_COLOR           = "Color",
	ESP_BOX3D_COLOR     = "Box3DColor",
	ESP_HEALTH_COLOR    = "HealthColor",
	ESP_EMPTY_COLOR     = "EmptyColor",
	ESP_SKELETON_COLOR  = "SkeletonColor",
	ESP_TEXT_COLOR      = "TextColor",
	ESP_TEXT_SIZE       = "TextSize",
	ESP_DISTANCE               = "ShowDistance",
	ESP_OFFSCREEN_POINT        = "UseOffscreenPoint",
	ESP_OFFSCREEN_MAX_DISTANCE = "OffscreenMaxDistance",
	ESP_FILTER_LOCAL           = "FilterLocalCharacter",
	ESP_TRACER_ORIGIN   = "TracerOrigin",
	ESP_CAN_DRAW             = "CanDraw",
	ESP_HEALTH_RESOLVER      = "HealthResolver",
	ESP_SKELETON_RESOLVER    = "SkeletonResolver",
	ESP_BBOX_RESOLVER        = "BBoxResolver",
	ESP_ROOT_RESOLVER        = "RootResolver",
	ESP_LIMB_BOUNDS_RESOLVER = "LimbBoundsResolver",
}

local SWEPT_BLOCKED_PROPS  = {}
local WATCH_PROP_TO_TARGET = {}
local spoofReadKeys        = limbData._spoofReadKeys
local spoofWriteKeys       = limbData._spoofWriteKeys
local spoofFirstByte       = limbData._spoofFirstByte

table.clear(spoofReadKeys)
table.clear(spoofWriteKeys)
table.clear(spoofFirstByte)
limbData._readNegCount  = 0
limbData._writeNegCount = 0

for prop, info in LIMB_PROPS do
	local origField = "Original" .. prop
	spoofReadKeys[prop] = origField
	if info.writable then
		SWEPT_BLOCKED_PROPS[#SWEPT_BLOCKED_PROPS + 1] = prop
		spoofWriteKeys[prop] = origField
	end
	if info.staticWatch then
		WATCH_PROP_TO_TARGET[prop] = "Target" .. prop
	end
end

for alias, canon in PROP_ALIASES do
	spoofReadKeys[alias] = spoofReadKeys[canon]
	if spoofWriteKeys[canon] then
		spoofWriteKeys[alias] = spoofWriteKeys[canon]
	end
end

if limbData._hooksV2DynamicCOM then
	spoofReadKeys.AssemblyCenterOfMass = READ_SPECIAL_COM
	spoofReadKeys.assemblyCenterOfMass = READ_SPECIAL_COM
end

for k in spoofReadKeys do
	local b = string.byte(k, 1)
	if b then
		spoofFirstByte[b] = true
	end
end

local HOT_NON_SPOOF_KEYS = {
	"CFrame", "Position", "Parent", "Name", "ClassName",
	"AssemblyLinearVelocity", "AssemblyAngularVelocity", "Velocity", "RotVelocity",
	"CanCollide", "Anchored", "Color", "BrickColor", "Material",
	"Orientation", "Rotation", "Changed", "GetPropertyChangedSignal",
	"IsA", "FindFirstChild", "IsDescendantOf", "GetAttribute",
}
for i = 1, #HOT_NON_SPOOF_KEYS do
	local k = HOT_NON_SPOOF_KEYS[i]
	if spoofReadKeys[k] == nil then
		spoofReadKeys[k] = false
	end
	if spoofWriteKeys[k] == nil then
		spoofWriteKeys[k] = false
	end
end

local function normalizeSpoofKey(key)
	if type(key) == "string" and spoofFirstByte[string.byte(key, 1)] then
		local nulPos = string.find(key, "\0", 1, true)
		if nulPos then
			return nulPos > 1 and string.sub(key, 1, nulPos - 1) or key
		end
	end
	return key
end

local PROP_VALIDATORS = {
	Vector3 = function(value)
		if typeof(value) ~= "Vector3" then return false, nil end
		return true, Vector3.new(
			math.max(0.001, value.X),
			math.max(0.001, value.Y),
			math.max(0.001, value.Z)
		)
	end,
	boolean = function(value)
		if type(value) ~= "boolean" then return false, nil end
		return true, value
	end,
	number = function(value)
		if type(value) ~= "number" or value ~= value then return false, nil end
		return true, value
	end,
	int8 = function(value)
		if type(value) ~= "number" or value ~= value or value < -127 or value > 127 then
			return false, nil
		end
		return true, value >= 0 and math.floor(value) or math.ceil(value)
	end,
}

local WRITE_PROP_DESC = {}
for prop, info in LIMB_PROPS do
	if info.writable then
		WRITE_PROP_DESC[prop] = {
			orig     = "Original" .. prop,
			canon    = prop,
			validate = PROP_VALIDATORS[info.valType],
		}
	end
end
for alias, canon in PROP_ALIASES do
	if WRITE_PROP_DESC[canon] then
		WRITE_PROP_DESC[alias] = WRITE_PROP_DESC[canon]
	end
end

local REMOTE_URLS = {
	ESP     = "https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/esp/SIXSEVENESP.lua",
	CHAMS   = "https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/esp/chams.lua",
	MANAGER = "https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/manager/manager.lua",
}

local GAME_SCRIPT_URLS = {
	[1054526971] = "https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/games/brm5.lua",
	[113491250]  = "https://raw.githubusercontent.com/AAPVdev/scripts/refs/heads/main/games/pf.lua",
}

local SCHEMA = {
	TARGET_LIMB                = { default = "Head",       kind = "manager",  manager = "TARGET_LIMB" },
	LIMB_SIZE                  = { default = 15,           kind = "cosmetic" },
	LIMB_TRANSPARENCY          = { default = 0.7,          kind = "cosmetic" },
	LIMB_CAN_TOUCH             = { default = false,        kind = "cosmetic" },
	FORCEFIELD_CHECK           = { default = false,        kind = "manager",  manager = "FORCEFIELD_CHECK" },
	STOP_TRACKING_ON_DEATH     = { default = true,         kind = "manager",  manager = "STOP_TRACKING_ON_DEATH" },
	DEATH_DETECT_METHOD        = { default = "Health",     kind = "manager",  manager = "DEATH_DETECT_METHOD" },
	NPC_DETECTION_MODE         = { default = "Humanoid",   kind = "manager",  manager = "NPC_DETECTION_MODE" },
	CUSTOM_HEALTH_CHECK        = { default = nil,          kind = "manager",  manager = "CUSTOM_HEALTH_CHECK" },
	CUSTOM_DEATH_EVENTS        = { default = false,        kind = "manager",  manager = "CUSTOM_DEATH_EVENTS" },
	NPC_SPAWN_WAIT_TIMEOUT     = { default = 5,            kind = "manager",  manager = "NPC_SPAWN_WAIT_TIMEOUT" },
	PLAYER_ENABLED             = { default = true,         kind = "manager",  manager = "PLAYER_ENABLED" },
	NPC_ENABLED                = { default = false,        kind = "manager",  manager = "NPC_ENABLED" },
	NPC_FILTER                 = { default = nil,          kind = "manager",  manager = "NPC_FILTER" },
	NPC_DIRECTORIES            = { default = {},           kind = "manager",  manager = "NPC_DIRECTORIES" },
	CUSTOM_CHARACTER_SYSTEM    = { default = false,        kind = "manager",  manager = "CUSTOM_CHARACTER_SYSTEM" },
	GET_PLAYER_FROM_CHARACTER  = { default = nil,          kind = "manager",  manager = "GET_PLAYER_FROM_CHARACTER" },

	DYNAMIC_SCALE_ENABLED      = { default = true,         kind = "dynamic" },
	DYNAMIC_SCALE_RANGE_MULT   = { default = 1.5,          kind = "dynamic" },
	DYNAMIC_SCALE_UPDATE_RATE  = { default = 8,            kind = "dynamic" },

	TEAM_MODE                  = { default = "none",       kind = "manager",  manager = "TEAM_MODE" },
	CUSTOM_TEAM_RESOLVER       = { default = nil,          kind = "manager",  manager = "CUSTOM_TEAM_RESOLVER" },
	TEAM_WHITELIST             = { default = nil,          kind = "manager",  manager = "TEAM_WHITELIST" },
	TEAM_BLACKLIST             = { default = nil,          kind = "manager",  manager = "TEAM_BLACKLIST" },
	PLAYER_WHITELIST           = { default = nil,          kind = "manager",  manager = "PLAYER_WHITELIST" },
	PLAYER_BLACKLIST           = { default = nil,          kind = "manager",  manager = "PLAYER_BLACKLIST" },

	ESP                        = { default = true,                            kind = "esp" },
	ESP_COLOR                  = { default = Color3.fromRGB(255, 50, 50),     kind = "esp" },
	ESP_BOX3D_COLOR            = { default = Color3.fromRGB(255, 50, 50),     kind = "esp" },
	ESP_HEALTH_COLOR           = { default = Color3.fromRGB(9, 255, 0),       kind = "esp" },
	ESP_EMPTY_COLOR            = { default = Color3.fromRGB(255, 0, 0),       kind = "esp" },
	ESP_SKELETON_COLOR         = { default = Color3.fromRGB(255, 157, 0),     kind = "esp" },
	ESP_TEXT_COLOR             = { default = Color3.fromRGB(255, 255, 255),   kind = "esp" },
	ESP_TEXT_SIZE              = { default = 16,                              kind = "esp" },
	ESP_OFFSCREEN_POINT        = { default = true,                            kind = "esp" },
	ESP_OFFSCREEN_MAX_DISTANCE = { default = 500,                             kind = "esp" },
	ESP_FILTER_LOCAL           = { default = true,                            kind = "esp" },
	ESP_MAX_DISTANCE           = { default = 500,                             kind = "esp" },
	ESP_NEAR_DISTANCE          = { default = 100,                             kind = "esp" },
	ESP_MEDIUM_DISTANCE        = { default = 250,                             kind = "esp" },
	ESP_OCCLUSION              = { default = false,                           kind = "esp" },
	ESP_OCCLUSION_FREQUENCY    = { default = 4,                               kind = "esp" },
	ESP_BOX                    = { default = true,                            kind = "esp" },
	ESP_BOX3D                  = { default = false,                           kind = "esp" },
	ESP_TRACER                 = { default = true,                            kind = "esp" },
	ESP_SKELETON               = { default = true,                            kind = "esp" },
	ESP_HEALTH                 = { default = true,                            kind = "esp" },
	ESP_LABEL                  = { default = true,                            kind = "esp" },
	ESP_DISTANCE               = { default = false,                           kind = "esp" },
	ESP_NEAR_FLAGS             = { default = { Box = true, Tracer = true, Skeleton = true,  Health = true,  Label = true,  Box3D = false }, kind = "esp", merge = true },
	ESP_MEDIUM_FLAGS           = { default = { Box = true, Tracer = true, Skeleton = false, Health = true,  Label = true,  Box3D = false }, kind = "esp", merge = true },
	ESP_FAR_FLAGS              = { default = { Box = true, Tracer = true, Skeleton = false, Health = false, Label = false, Box3D = false }, kind = "esp", merge = true },
	ESP_TEXT_RESOLVER          = { default = nil,                             kind = "esp" },
	ESP_CAN_DRAW               = { default = nil,                             kind = "esp" },
	ESP_HEALTH_RESOLVER        = { default = nil,                             kind = "esp" },
	ESP_SKELETON_RESOLVER      = { default = nil,                             kind = "esp" },
	ESP_BBOX_RESOLVER          = { default = nil,                             kind = "esp" },
	ESP_ROOT_RESOLVER          = { default = nil,                             kind = "esp" },
	ESP_LIMB_BOUNDS_RESOLVER   = { default = nil,                             kind = "esp" },
	ESP_TRACER_ORIGIN          = { default = nil,                             kind = "esp" },

	CHAMS                      = { default = false,                           kind = "chams" },
	CHAMS_FILL_COLOR           = { default = Color3.fromRGB(255, 255, 0),     kind = "chams" },
	CHAMS_OUTLINE_COLOR        = { default = Color3.fromRGB(255, 255, 255),   kind = "chams" },
	CHAMS_FILL_TRANSPARENCY    = { default = 0.5,                             kind = "chams" },
	CHAMS_OUTLINE_TRANSPARENCY = { default = 0.5,                             kind = "chams" },
	CHAMS_ALWAYS_ON_TOP        = { default = false,                           kind = "chams" },
}

local function cloneDeep(src, seen)
	if type(src) ~= "table" then return src end
	if seen and seen[src] then return seen[src] end
	seen = seen or {}
	local copy = table.clone(src)
	seen[src] = copy
	for k, v in copy do
		if type(v) == "table" then
			copy[k] = cloneDeep(v, seen)
		end
	end
	return copy
end

local function isEmptyList(t)
	return t == nil or (type(t) == "table" and next(t) == nil)
end

local function tablesShallowEqual(a, b)
	if a == b then return true end
	if isEmptyList(a) and isEmptyList(b) then return true end
	if type(a) ~= "table" or type(b) ~= "table" then return false end
	if #a ~= #b then return false end
	for k, v in a do
		if b[k] ~= v then return false end
	end
	for k in b do
		if a[k] == nil then return false end
	end
	return true
end

local function mergeSettings(user)
	local s = {}
	for key, meta in SCHEMA do
		local def = meta.default
		if def ~= nil then
			s[key] = type(def) == "table" and cloneDeep(def) or def
		end
	end
	if type(user) ~= "table" then return s end
	for key, val in user do
		local meta = SCHEMA[key]
		if meta then
			if meta.merge then
				if type(val) == "table" and type(s[key]) == "table" then
					for fk, fv in val do
						s[key][fk] = fv
					end
				end
			elseif CLAMPED_UNIT_KEYS[key] and type(val) == "number" then
				s[key] = math.clamp(val, 0, 1)
			else
				s[key] = type(val) == "table" and cloneDeep(val) or val
			end
		end
	end
	return s
end

local function resolveSizeVector(sizeVal)
	if typeof(sizeVal) == "Vector3" then
		return Vector3.new(
			math.max(MIN_LIMB_AXIS, sizeVal.X),
			math.max(MIN_LIMB_AXIS, sizeVal.Y),
			math.max(MIN_LIMB_AXIS, sizeVal.Z)
		)
	end
	local n = math.max(MIN_LIMB_AXIS, tonumber(sizeVal) or 15)
	return Vector3.new(n, n, n)
end

local FOV_DIAGONAL = Enum.FieldOfViewMode.Diagonal
local FOV_MAX_AXIS = Enum.FieldOfViewMode.MaxAxis

local function resolveCharacterRoot(char, allowFallbackSearch)
	if not char or not char.Parent then return nil end
	local primary = char.PrimaryPart
	if primary and primary.Parent ~= nil and primary:IsA("BasePart") then
		return primary
	end
	for i = 1, #ROOT_PART_NAMES do
		local part = char:FindFirstChild(ROOT_PART_NAMES[i])
		if part and part:IsA("BasePart") then
			return part
		end
	end
	if allowFallbackSearch ~= false then
		return char:FindFirstChildWhichIsA("BasePart", true)
	end
	return nil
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

local function computeFocalLength(vpX, vpY, fov, fovMode)
	local halfTan = math.tan(math.rad(math.clamp(fov or 70, 1, 179) * 0.5))
	local refAxis = vpY
	if fovMode == FOV_DIAGONAL then
		refAxis = math.sqrt(vpX * vpX + vpY * vpY)
	elseif fovMode == FOV_MAX_AXIS then
		refAxis = math.max(vpX, vpY)
	end
	return halfTan > 0 and ((refAxis * 0.5) / halfTan) or 500
end

limbData.util = {
	HideStackFn          = hideStackFn,
	CloneDeep            = cloneDeep,
	IsEmptyList          = isEmptyList,
	DisconnectList       = disconnectList,
	ResolveCharacterRoot = resolveCharacterRoot,
	ComputeFocalLength   = computeFocalLength,
}

local function resolveUpdateInterval(rate)
	local r = tonumber(rate)
	return (r and r > 0) and (1 / r) or 0.125
end

local function fetchAndCompileURL(url)
	if not (hasLoadstring and hasHttpGet and type(url) == "string") then return nil end
	local okFetch, source = pcall(httpGetFn, game, url)
	if okFetch and type(source) == "string" and source ~= "" then
		local okCompile, fn = pcall(loadstring, source)
		if okCompile and type(fn) == "function" then
			return fn
		end
	end
	return nil
end

local function tryLoadURL(url, requireResult, ...)
	local fn = fetchAndCompileURL(url)
	if fn then
		local okRun, result = pcall(fn, ...)
		if okRun and (not requireResult or result) then
			return true, result
		end
	end
	return false, nil
end

local loadingWaiters = {}
local gameScriptFns  = limbData._gameScriptFns

local function runSingleFlight(waitKey, workFn)
	local waiters = loadingWaiters[waitKey]
	if waiters then
		local co = coroutine.running()
		if co then
			waiters[#waiters + 1] = co
			coroutine.yield()
		end
		return
	end

	loadingWaiters[waitKey] = {}
	pcall(workFn)

	local queued = loadingWaiters[waitKey]
	loadingWaiters[waitKey] = nil
	if queued then
		for i = 1, #queued do
			task.spawn(queued[i])
		end
	end
end

local function ensureRemoteModule(cacheKey, skipSet)
	if limbData[cacheKey] then return limbData[cacheKey] end
	if skipSet and skipSet[cacheKey] then return nil end

	local url = REMOTE_URLS[cacheKey]
	if not url then return nil end

	runSingleFlight("mod:" .. cacheKey, function()
		if not limbData[cacheKey] then
			local ok, mod = tryLoadURL(url, true)
			if ok and mod then
				limbData[cacheKey] = mod
			end
		end
	end)

	return limbData[cacheKey]
end

local function ensureGameScriptFn(gameId, skipSet)
	if gameScriptFns[gameId] then return gameScriptFns[gameId] end
	if skipSet and skipSet[gameId] then return nil end

	local url = GAME_SCRIPT_URLS[gameId]
	if not url then return nil end

	runSingleFlight("game:" .. tostring(gameId), function()
		if not gameScriptFns[gameId] then
			local fn = fetchAndCompileURL(url)
			if fn then
				gameScriptFns[gameId] = fn
			end
		end
	end)

	return gameScriptFns[gameId]
end

local function prefetchRemoteModules(s)
	local failedSet = {}
	local caller    = coroutine.running()
	local pending   = 0
	local yielded   = false

	local function spawnTask(fn)
		pending = pending + 1
		task.spawn(function()
			local pId = beginElevated()
			pcall(fn)
			endElevated(pId)
			pending = pending - 1
			if pending == 0 and yielded and caller then
				task.spawn(caller)
			end
		end)
	end

	if not limbData.MANAGER then
		spawnTask(function()
			if not ensureRemoteModule("MANAGER") then
				failedSet.MANAGER = true
			end
		end)
	end
	if s.ESP and not limbData.ESP then
		spawnTask(function()
			if not ensureRemoteModule("ESP") then
				failedSet.ESP = true
			end
		end)
	end
	if s.CHAMS and not limbData.CHAMS then
		spawnTask(function()
			if not ensureRemoteModule("CHAMS") then
				failedSet.CHAMS = true
			end
		end)
	end

	local gameId = game.GameId
	if GAME_SCRIPT_URLS[gameId] and not gameScriptFns[gameId] then
		spawnTask(function()
			if not ensureGameScriptFn(gameId) then
				failedSet[gameId] = true
			end
		end)
	end

	if pending > 0 and caller then
		yielded = true
		coroutine.yield()
	end

	return failedSet
end

local function nextChamsSourceKey()
	limbData.chamsIdCounter = limbData.chamsIdCounter + 1
	return "LimbExtender_" .. limbData.chamsIdCounter
end

local limbBlocked       = limbData.limbBlocked
local ownWatchCallbacks = limbData.ownWatchCallbacks

local function getRealPropSig(entry, limb, prop)
	local propSigs = entry._realPropSigs
	if not propSigs then
		propSigs = {}
		entry._realPropSigs = propSigs
	end
	local sig = propSigs[prop]
	if not sig and hasGetPropSig then
		local origFn = limbData._origGetPropSig or rawGetPropChangedSig
		sig = origFn(limb, prop)
		if sig then
			propSigs[prop] = sig
		end
	end
	return sig
end

local function suppressSignalConnections(realSignal, disabledConns, disabledSet, emptyAt, now)
	if not realSignal then return end
	if emptyAt and emptyAt[realSignal] and (now - emptyAt[realSignal]) < CONN_RECHECK_INTERVAL then
		return
	end
	local conns = getconnections(realSignal)
	local foundExternal = false
	for i = 1, #conns do
		local conn = conns[i]
		if conn.ForeignState ~= true and conn.LuaConnection ~= false then
			local fn = conn.Function
			if not (fn and ownWatchCallbacks[fn]) then
				foundExternal = true
				if conn.Enabled then
					pcall(conn.Disable, conn)
					if conn.Enabled then
						pcall(conn.Disconnect, conn)
					elseif disabledSet and not disabledSet[conn] then
						disabledSet[conn] = true
						disabledConns[#disabledConns + 1] = conn
					end
				end
			end
		end
	end
	if emptyAt then
		emptyAt[realSignal] = foundExternal and nil or now
	end
end

local function beginSuppressedWrite(entry, limb, propName)
	if not (hasGetconnections and entry and limb) then return end
	local disabledConns = entry._disabledConns
	if not disabledConns then
		disabledConns = {}
		entry._disabledConns = disabledConns
	end
	local disabledSet = entry._disabledConnSet
	if not disabledSet then
		disabledSet = setmetatable({}, { __mode = "k" })
		entry._disabledConnSet = disabledSet
	end
	local emptyAt = entry._connEmptyAt
	if not emptyAt then
		emptyAt = setmetatable({}, { __mode = "k" })
		entry._connEmptyAt = emptyAt
	end
	local now = os.clock()

	suppressSignalConnections(entry._realChangedSig, disabledConns, disabledSet, emptyAt, now)
	if not propName then
		for i = 1, #SWEPT_BLOCKED_PROPS do
			suppressSignalConnections(getRealPropSig(entry, limb, SWEPT_BLOCKED_PROPS[i]), disabledConns, disabledSet, emptyAt, now)
		end
	elseif spoofWriteKeys[propName] then
		local canon = PROP_ALIASES[propName] or propName
		suppressSignalConnections(getRealPropSig(entry, limb, canon), disabledConns, disabledSet, emptyAt, now)
	end
end

local function capturePhysicsSnapshot(entry, limb)
	local origCOM                      = limb.AssemblyCenterOfMass
	entry.OriginalMass                 = limb.Mass
	entry.OriginalAssemblyMass         = limb.AssemblyMass
	entry.OriginalCenterOfMass         = limb.CenterOfMass or Vector3.new()
	entry.OriginalAssemblyCenterOfMass = origCOM
	entry.OriginalCOMOffset            = limb.CFrame:PointToObjectSpace(origCOM)
end

local function rawWriteProp(limb, prop, value)
	local origNew = limbData._origNewIndex
	if origNew then
		origNew(limb, prop, value)
	else
		limb[prop] = value
	end
end

local function setLimbPropSuppressed(entry, limb, propName, value)
	beginSuppressedWrite(entry, limb, propName)
	entry._internalWrite = true
	rawWriteProp(limb, propName, value)
	entry._internalWrite = false
end

local function runSuppressedMultiWrite(entry, limb, fn)
	beginSuppressedWrite(entry, limb, nil)
	entry._internalWrite = true
	fn(entry, limb)
	entry._internalWrite = false
end

local function rawRestoreBody(entry, limb)
	local origNew = limbData._origNewIndex
	if origNew then
		if entry.OriginalSize ~= nil then
			origNew(limb, "Size", entry.OriginalSize)
		end
		if entry.OriginalTransparency ~= nil then
			origNew(limb, "Transparency", entry.OriginalTransparency)
		end
		if entry.OriginalCanTouch ~= nil then
			origNew(limb, "CanTouch", entry.OriginalCanTouch)
		end
		if entry.OriginalCastShadow ~= nil then
			origNew(limb, "CastShadow", entry.OriginalCastShadow)
		end
		if entry.TargetMassless ~= nil and entry.OriginalMassless ~= nil then
			origNew(limb, "Massless", entry.OriginalMassless)
		end
		if entry.TargetRootPriority ~= nil and entry.OriginalRootPriority ~= nil then
			origNew(limb, "RootPriority", entry.OriginalRootPriority)
		end
		return
	end
	if entry.OriginalSize ~= nil then
		limb.Size = entry.OriginalSize
	end
	if entry.OriginalTransparency ~= nil then
		limb.Transparency = entry.OriginalTransparency
	end
	if entry.OriginalCanTouch ~= nil then
		limb.CanTouch = entry.OriginalCanTouch
	end
	if entry.OriginalCastShadow ~= nil then
		limb.CastShadow = entry.OriginalCastShadow
	end
	if entry.TargetMassless ~= nil and entry.OriginalMassless ~= nil then
		limb.Massless = entry.OriginalMassless
	end
	if entry.TargetRootPriority ~= nil and entry.OriginalRootPriority ~= nil then
		limb.RootPriority = entry.OriginalRootPriority
	end
end

local function restoreEntryRawProps(entry, limb)
	runSuppressedMultiWrite(entry, limb, rawRestoreBody)
end

local function reenableDisabledConns(disabledConns)
	local prevId = beginElevated()
	for i = 1, #disabledConns do
		pcall(disabledConns[i].Enable, disabledConns[i])
	end
	endElevated(prevId)
end

local function flushReenableBatches(batches)
	if not batches or #batches == 0 then return end
	local prevId = beginElevated()
	for i = 1, #batches do
		local conns = batches[i].conns
		for j = 1, #conns do
			pcall(conns[j].Enable, conns[j])
		end
	end
	endElevated(prevId)
end

local function detachEntrySignals(entry, limbAlive, pendingReenables)
	entry._realChangedSig  = nil
	entry._realPropSigs    = nil
	entry._connEmptyAt     = nil
	entry._disabledConnSet = nil

	local disabledConns = entry._disabledConns
	entry._disabledConns = nil
	if disabledConns and #disabledConns > 0 and limbAlive then
		if pendingReenables then
			pendingReenables[#pendingReenables + 1] = {
				conns = disabledConns,
				dueAt = os.clock() + 0.05,
			}
			return true
		elseif task.delay then
			task.delay(0.05, reenableDisabledConns, disabledConns)
		else
			task.defer(function()
				task.defer(reenableDisabledConns, disabledConns)
			end)
		end
	end
	return false
end

limbData._readSpoof = hideStackFn(function(data, keyOrTag, preTag, rawIdx)
	if data._internalWrite then
		return false, nil
	end
	local tag = preTag ~= nil and preTag or keyOrTag
	if type(tag) == "string" then
		local mapped = spoofReadKeys[tag]
		if type(mapped) == "string" then
			return true, data[mapped]
		elseif mapped == nil then
			local clean = normalizeSpoofKey(tag)
			if clean ~= tag then
				mapped = spoofReadKeys[clean]
				if type(mapped) == "string" then
					return true, data[mapped]
				end
			end
		end
		tag = mapped
	end
	if tag == READ_SPECIAL_COM then
		local limb   = data.Limb
		local offset = data.OriginalCOMOffset
		if limb and offset then
			if rawIdx then
				if rawIdx(limb, "Parent") ~= nil then
					local cf = rawIdx(limb, "CFrame")
					if cf then
						return true, cf:PointToWorldSpace(offset)
					end
				end
			elseif limb.Parent ~= nil then
				data._internalWrite = true
				local cf = limb.CFrame
				data._internalWrite = false
				if cf then
					return true, cf:PointToWorldSpace(offset)
				end
			end
		end
		return true, data.OriginalAssemblyCenterOfMass
	end
	return false, nil
end)

local function fireSignalConnections(realSignal, tempSet, ...)
	if not (hasGetconnections and realSignal) then return end
	local ok, conns = pcall(getconnections, realSignal)
	if not ok or type(conns) ~= "table" then return end

	for i = 1, #conns do
		local conn = conns[i]
		if conn.ForeignState ~= true and conn.LuaConnection ~= false then
			local fn = conn.Function
			if not (fn and ownWatchCallbacks[fn]) then
				if conn.Enabled then
					if type(conn.Fire) == "function" then
						pcall(conn.Fire, conn, ...)
					elseif type(fn) == "function" then
						task.spawn(fn, ...)
					end
				elseif tempSet and tempSet[conn] and type(fn) == "function" then
					task.spawn(fn, ...)
				end
			end
		end
	end
end

local applySpoofedWriteSignals = hideStackFn(function(limb, data, canon)
	data._connEmptyAt = nil
	local disabledSet = data._disabledConnSet
	fireSignalConnections(getRealPropSig(data, limb, canon), disabledSet)
	fireSignalConnections(data._realChangedSig, disabledSet, canon)
end)

limbData._writeSpoof = hideStackFn(function(limb, data, clean, value, orig)
	if data._internalWrite then
		return false
	end
	local desc = WRITE_PROP_DESC[clean]
	if not desc then
		if orig then return false end
		clean = normalizeSpoofKey(clean)
		desc  = WRITE_PROP_DESC[clean]
		if not desc then
			return false
		end
	end
	local valid, sanitized = desc.validate(value)
	if not valid then
		return false
	end
	value = sanitized

	local canon = desc.canon
	orig        = orig or desc.orig
	if (canon == "RootPriority" and data.TargetRootPriority == nil)
		or (canon == "Massless" and data.TargetMassless == nil) then
		data[orig] = value
		return false
	end
	local prevVal = data[orig]
	if prevVal == value then
		return true
	end
	if canon == "Size" and type(data.OriginalMass) == "number" and typeof(prevVal) == "Vector3" then
		local oldVol = prevVal.X * prevVal.Y * prevVal.Z
		local newVol = value.X * value.Y * value.Z
		if oldVol > 0 and newVol > 0 then
			data.OriginalMass = data.OriginalMass * (newVol / oldVol)
		end
	end
	data[orig] = value

	local prevId = beginElevated()
	applySpoofedWriteSignals(limb, data, canon)
	endElevated(prevId)
	return true
end)

local lastSweepAt = 0
local function sweepDeadLimbBlocked()
	local now = os.clock()
	if (now - lastSweepAt) < 10 then return end
	lastSweepAt = now
	for limb in limbBlocked do
		if limb.Parent == nil then
			limbBlocked[limb] = nil
		end
	end
end

local _checkcaller  = checkcaller
local _type         = type
local _strByte      = string.byte
local _strFind      = string.find
local _strSub       = string.sub
local _firstByte    = spoofFirstByte
local MAX_NEG_CACHE = 256

local handleIndexSlow = hideStackFn(function(data, key, tag, rawIdx)
	if tag == READ_SPECIAL_COM then
		local readSpoof = limbData._readSpoof
		if readSpoof then
			return readSpoof(data, key, tag, rawIdx)
		end
		return false, nil
	end
	if _type(key) ~= "string" or data._internalWrite or _checkcaller() then
		return false, nil
	end
	if _firstByte[_strByte(key, 1)] then
		local nulPos = _strFind(key, "\0", 1, true)
		if nulPos then
			if nulPos > 1 then
				local cleanTag = spoofReadKeys[_strSub(key, 1, nulPos - 1)]
				if cleanTag then
					if cleanTag ~= READ_SPECIAL_COM then
						return true, data[cleanTag]
					end
					local readSpoof = limbData._readSpoof
					if readSpoof then
						return readSpoof(data, key, cleanTag, rawIdx)
					end
				end
			end
			return false, nil
		end
	end
	if limbData._readNegCount < MAX_NEG_CACHE then
		spoofReadKeys[key] = false
		limbData._readNegCount += 1
	end
	return false, nil
end)

local handleNewIndexSlow = hideStackFn(function(self, data, key, value, orig)
	if data._internalWrite or _checkcaller() then
		return false
	end
	if orig then
		local writeSpoof = limbData._writeSpoof
		return writeSpoof ~= nil and writeSpoof(self, data, key, value, orig)
	end
	if _type(key) ~= "string" then
		return false
	end
	if _firstByte[_strByte(key, 1)] then
		local nulPos = _strFind(key, "\0", 1, true)
		if nulPos then
			if nulPos > 1 then
				local clean = _strSub(key, 1, nulPos - 1)
				local cleanOrig = spoofWriteKeys[clean]
				if cleanOrig then
					local writeSpoof = limbData._writeSpoof
					return writeSpoof ~= nil and writeSpoof(self, data, clean, value, cleanOrig)
				end
			end
			return false
		end
	end
	if limbData._writeNegCount < MAX_NEG_CACHE then
		spoofWriteKeys[key] = false
		limbData._writeNegCount += 1
	end
	return false
end)

local NATIVE_HOOK_FACTORY_SRC = [[--!native
--!optimize 2
return function(activeLimbBlocked, activeSpoofRead, activeSpoofWrite, checkcallerFn, indexSlow, newIndexSlow, specialComTag)
	local originalIndex, originalNewIndex
	local function setOriginals(oi, oni)
		originalIndex, originalNewIndex = oi, oni
	end

	local function rawIndexHook(...)
		local self = ...
		local data = activeLimbBlocked[self]
		if data then
			local _, key = ...
			local tag = activeSpoofRead[key]
			if tag ~= false then
				if tag then
					if not data._internalWrite and not checkcallerFn() then
						if tag ~= specialComTag then
							return data[tag]
						end
						local hit, val = indexSlow(data, key, tag, originalIndex)
						if hit then
							return val
						end
					end
				else
					local hit, val = indexSlow(data, key, nil, originalIndex)
					if hit then
						return val
					end
				end
			end
		end
		return originalIndex(...)
	end

	local function rawNewIndexHook(...)
		local self = ...
		local data = activeLimbBlocked[self]
		if data then
			local _, key, value = ...
			local orig = activeSpoofWrite[key]
			if orig ~= false then
				if newIndexSlow(self, data, key, value, orig) then
					return
				end
			end
		end
		return originalNewIndex(...)
	end

	return rawIndexHook, rawNewIndexHook, setOriginals
end]]

local function fallbackHookFactory(activeLimbBlocked, activeSpoofRead, activeSpoofWrite, checkcallerFn, indexSlow, newIndexSlow, specialComTag)
	local originalIndex, originalNewIndex
	local function setOriginals(oi, oni)
		originalIndex, originalNewIndex = oi, oni
	end

	local function rawIndexHook(...)
		local self = ...
		local data = activeLimbBlocked[self]
		if data then
			local _, key = ...
			local tag = activeSpoofRead[key]
			if tag ~= false then
				if tag then
					if not data._internalWrite and not checkcallerFn() then
						if tag ~= specialComTag then
							return data[tag]
						end
						local hit, val = indexSlow(data, key, tag, originalIndex)
						if hit then
							return val
						end
					end
				else
					local hit, val = indexSlow(data, key, nil, originalIndex)
					if hit then
						return val
					end
				end
			end
		end
		return originalIndex(...)
	end

	local function rawNewIndexHook(...)
		local self = ...
		local data = activeLimbBlocked[self]
		if data then
			local _, key, value = ...
			local orig = activeSpoofWrite[key]
			if orig ~= false then
				if newIndexSlow(self, data, key, value, orig) then
					return
				end
			end
		end
		return originalNewIndex(...)
	end

	return rawIndexHook, rawNewIndexHook, setOriginals
end

local function getOrCreateHookClosures()
	if limbData._idxClosure and limbData._newIdxClosure and limbData._setHookOriginals then
		return limbData._idxClosure, limbData._newIdxClosure, limbData._setHookOriginals
	end
	local factory = nil
	if hasLoadstring then
		local okCompile, chunk = pcall(loadstring, NATIVE_HOOK_FACTORY_SRC)
		if okCompile and type(chunk) == "function" then
			local okRun, res = pcall(chunk)
			if okRun and type(res) == "function" then
				factory = res
			end
		end
	end
	if not factory then
		factory = fallbackHookFactory
	end
	local rawIdx, rawNewIdx, setOriginals = factory(
		limbBlocked,
		spoofReadKeys,
		spoofWriteKeys,
		_checkcaller,
		handleIndexSlow,
		handleNewIndexSlow,
		READ_SPECIAL_COM
	)
	limbData._idxClosure       = hideStackFn(rawIdx)
	limbData._newIdxClosure    = hideStackFn(rawNewIdx)
	limbData._setHookOriginals = setOriginals
	return limbData._idxClosure, limbData._newIdxClosure, limbData._setHookOriginals
end

local function ensureHooksArmed()
	if limbData._hooksArmed then
		return true
	end
	if not hasCheckcaller then
		return false
	end

	local idxClosure, newIdxClosure, setOriginals = getOrCreateHookClosures()
	local originalIndex, originalNewIndex
	local indexHooked    = false
	local newIndexHooked = false
	local backend        = nil

	if hasHookmetamethod then
		local okIdx, origIdx = pcall(hookmetamethod, game, "__index", idxClosure)
		if okIdx and origIdx then
			originalIndex = origIdx
			indexHooked   = true
			local okNew, origNew = pcall(hookmetamethod, game, "__newindex", newIdxClosure)
			if okNew and origNew then
				originalNewIndex = origNew
				newIndexHooked   = true
				backend          = "hookmetamethod"
			else
				pcall(hookmetamethod, game, "__index", origIdx)
				originalIndex = nil
				indexHooked   = false
			end
		end
	end

	if not (indexHooked and newIndexHooked) and hasGetrawmetatable and hasSetreadonly then
		local mt = getrawmetatable(game)
		setreadonly(mt, false)
		originalIndex    = mt.__index
		originalNewIndex = mt.__newindex
		mt.__index       = idxClosure
		mt.__newindex    = newIdxClosure
		setreadonly(mt, true)
		indexHooked    = true
		newIndexHooked = true
		backend        = "rawmt"
	end

	if indexHooked and newIndexHooked then
		setOriginals(originalIndex, originalNewIndex)
		limbData._origIndex         = originalIndex
		limbData._origNewIndex      = originalNewIndex
		limbData._hookBackend       = backend
		limbData._hooksArmed        = true
		limbData._hooksV2Installed  = true
		limbData._hooksV2DynamicCOM = true
		spoofReadKeys.AssemblyCenterOfMass = READ_SPECIAL_COM
		spoofReadKeys.assemblyCenterOfMass = READ_SPECIAL_COM
		return true
	end
	return false
end

local function disarmHooks()
	if not limbData._hooksArmed then
		return
	end
	local origIdx = limbData._origIndex
	local origNew = limbData._origNewIndex
	local backend = limbData._hookBackend
	if not (origIdx and origNew) then
		return
	end

	local restored = false
	if backend == "hookmetamethod" and hasHookmetamethod then
		local ok1 = pcall(hookmetamethod, game, "__index", origIdx)
		local ok2 = pcall(hookmetamethod, game, "__newindex", origNew)
		restored = ok1 and ok2
	elseif backend == "rawmt" and hasGetrawmetatable and hasSetreadonly then
		local mt = getrawmetatable(game)
		setreadonly(mt, false)
		mt.__index    = origIdx
		mt.__newindex = origNew
		setreadonly(mt, true)
		restored = true
	end

	if restored then
		limbData._hooksArmed       = false
		limbData._hooksV2Installed = false
		limbData._origIndex        = nil
		limbData._origNewIndex     = nil
	end
end

limbData._disarmHooks = disarmHooks

local function recalcEntryDistFields(entry, rangeMult)
	local radius = entry.LimbRadius
	if not radius then return end
	entry._maxDistSq  = (radius * rangeMult + DIST_MAX_PAD) ^ 2
	entry._minDistSq  = (radius * DIST_MIN_FACTOR) ^ 2
	local rangeSq     = entry._maxDistSq - entry._minDistSq
	entry._rangeInvSq = (rangeSq > 0) and (1 / rangeSq) or 0
	entry._scaleStep  = nil
end

local function applyEntryTargets(entry, newVec, isHRP, settings)
	entry.BaseTargetSize     = newVec
	entry.TargetSize         = newVec
	entry.TargetTransparency = settings.LIMB_TRANSPARENCY
	entry.TargetCanTouch     = settings.LIMB_CAN_TOUCH == true
	entry.TargetCastShadow   = false
	if isHRP then
		entry.TargetMassless     = nil
		entry.TargetRootPriority = nil
	else
		entry.TargetMassless     = true
		entry.TargetRootPriority = NON_HRP_ROOT_PRIORITY
	end
	entry.LimbRadius = math.max(newVec.X, newVec.Y, newVec.Z) * 0.5
	recalcEntryDistFields(entry, settings.DYNAMIC_SCALE_RANGE_MULT or 1.0)
end

local function evalDynamicStep(entry, limbPos, localPos)
	local baseSize  = entry.BaseTargetSize
	local origSize  = entry.OriginalSize
	local maxDistSq = entry._maxDistSq
	if not baseSize or not origSize or not maxDistSq or not localPos then
		return DYNAMIC_SCALE_STEPS
	end

	local d      = limbPos - localPos
	local sqDist = vector.dot(d, d)
	if sqDist >= maxDistSq then
		return DYNAMIC_SCALE_STEPS
	end

	local minDistSq  = entry._minDistSq
	local rangeInvSq = entry._rangeInvSq
	if not rangeInvSq or rangeInvSq <= 0 then
		return DYNAMIC_SCALE_STEPS
	end
	if sqDist <= minDistSq then
		return 0
	end

	local factor     = math.sqrt(math.clamp((sqDist - minDistSq) * rangeInvSq, 0, 1))
	local continuous = factor * DYNAMIC_SCALE_STEPS
	local prevStep   = entry._scaleStep

	if prevStep ~= nil and prevStep > 0 and prevStep < DYNAMIC_SCALE_STEPS then
		if math.abs(continuous - prevStep) < DYNAMIC_HYSTERESIS then
			return prevStep
		end
	end

	local nextStep = (continuous + 0.5) // 1
	if nextStep < 1 then
		nextStep = 1
	elseif nextStep >= DYNAMIC_SCALE_STEPS then
		nextStep = DYNAMIC_SCALE_STEPS - 1
	end
	return nextStep
end

local function stepToSizeAndBound(entry, step)
	if step >= DYNAMIC_SCALE_STEPS then
		return entry.BaseTargetSize, "max"
	elseif step <= 0 then
		return entry.OriginalSize, "min"
	end
	return entry.OriginalSize:Lerp(entry.BaseTargetSize, step * DYNAMIC_SCALE_INV_STEPS), nil
end

local function writeLimbSize(entry, limb, targetSize, boundState, step)
	setLimbPropSuppressed(entry, limb, "Size", targetSize)
	entry.TargetSize   = targetSize
	entry._appliedSize = targetSize
	entry._scaleBound  = boundState
	entry._scaleStep   = step
end

local function syncSizeWatchdog(entry, _, dynamicEnabled)
	entry._watchSize = not dynamicEnabled
end

local function disconnectEntryWatchdogs(entry)
	if entry._watchConn then
		entry._watchConn:Disconnect()
		entry._watchConn = nil
	end
end

local function setupLimbWatchdog(entry, limb, settings)
	if not entry or not limb then return end
	disconnectEntryWatchdogs(entry)

	entry._watchSize = not settings.DYNAMIC_SCALE_ENABLED
	local sig = entry._realChangedSig
	if not sig then
		entry._internalWrite = true
		sig = limb.Changed
		entry._internalWrite = false
		entry._realChangedSig = sig
	end

	local lastWatchWrite = {}
	local cb = function(propName)
		if entry._internalWrite or not limb.Parent then return end
		local targetField = WATCH_PROP_TO_TARGET[propName]
		if not targetField then
			if propName == "Size" and entry._watchSize then
				targetField = "TargetSize"
			else
				return
			end
		end
		local target = entry[targetField]
		if target ~= nil and limb[propName] ~= target then
			local now  = os.clock()
			local prev = lastWatchWrite[propName]
			lastWatchWrite[propName] = now
			if prev and (now - prev) < 0.1 then
				entry._internalWrite = true
				rawWriteProp(limb, propName, target)
				entry._internalWrite = false
			else
				local prevId = beginElevated()
				setLimbPropSuppressed(entry, limb, propName, target)
				endElevated(prevId)
			end
			if propName == "Size" then
				entry._appliedSize = target
			end
		end
	end
	ownWatchCallbacks[cb] = true
	entry._watchConn = sig:Connect(cb)
end

local LimbExtender = {}
LimbExtender.__index = LimbExtender

function LimbExtender:_saveEntryData(char, limb)
	local cache = self._playerCache
	local entry = cache[char]
	if entry then
		if entry.Limb == limb then
			return entry
		end
		local prevLimb = entry.Limb
		if prevLimb then
			disconnectEntryWatchdogs(entry)
			local prevAlive = prevLimb.Parent ~= nil
			if prevAlive then
				restoreEntryRawProps(entry, prevLimb)
			end
			limbBlocked[prevLimb] = nil
			if detachEntrySignals(entry, prevAlive, self._pendingReenables) then
				self:_syncHeartbeat()
			end
		end
		entry._appliedSize = nil
		entry._scaleBound  = nil
		entry._scaleStep   = nil
	else
		entry = {
			Character                    = false,
			Limb                         = false,
			OriginalSize                 = false,
			OriginalTransparency         = false,
			OriginalCanTouch             = false,
			OriginalCastShadow           = false,
			OriginalMassless             = false,
			OriginalRootPriority         = false,
			OriginalMass                 = false,
			OriginalAssemblyMass         = false,
			OriginalCenterOfMass         = false,
			OriginalAssemblyCenterOfMass = false,
			OriginalCOMOffset            = false,
			BaseTargetSize               = false,
			TargetSize                   = false,
			TargetTransparency           = false,
			TargetCanTouch               = false,
			TargetCastShadow             = false,
			TargetMassless               = nil,
			TargetRootPriority           = nil,
			LimbRadius                   = false,
			_internalWrite               = false,
			_appliedSize                 = nil,
			_scaleBound                  = nil,
			_scaleStep                   = nil,
			_maxDistSq                   = nil,
			_minDistSq                   = nil,
			_rangeInvSq                  = nil,
			_watchSize                   = false,
			_watchConn                   = nil,
			_realChangedSig              = false,
			_realPropSigs                = nil,
			_disabledConns               = nil,
			_disabledConnSet             = nil,
			_connEmptyAt                 = nil,
		}
		cache[char] = entry
		local count = self._cacheCount + 1
		self._cacheCount       = count
		self._cacheList[count] = entry
		self._cacheIndex[char] = count
	end

	entry._internalWrite       = true
	entry.Character            = char
	entry.Limb                 = limb
	entry.OriginalSize         = limb.Size
	entry.OriginalTransparency = limb.Transparency
	entry.OriginalCanTouch     = limb.CanTouch
	entry.OriginalCastShadow   = limb.CastShadow
	entry.OriginalMassless     = limb.Massless
	entry.OriginalRootPriority = limb.RootPriority
	entry._realChangedSig      = limb.Changed

	local hooksReady = ensureHooksArmed()
	if hooksReady then
		capturePhysicsSnapshot(entry, limb)
	end
	entry._internalWrite = false

	limbBlocked[limb] = entry
	limbData._active  = true
	sweepDeadLimbBlocked()

	return entry
end

function LimbExtender:_syncESPLocalCharacter(char)
	if self._ESP and type(self._ESP.SetLocalCharacter) == "function" then
		self._ESP:SetLocalCharacter(char)
	end
end

function LimbExtender:_updateLocalCharacter()
	local char = nil
	if self._manager and type(self._manager.GetLocalCharacter) == "function" then
		char = self._manager:GetLocalCharacter()
	end
	if not char then
		local custom = self._customLocalChar
		if custom and custom.Parent then
			char = custom
		else
			self._customLocalChar = nil
			char = localPlayer and localPlayer.Character or nil
		end
	end

	self._localChar = char
	if self._manager and type(self._manager.GetLocalAnchor) == "function" then
		self._localHRP = self._manager:GetLocalAnchor()
	else
		self._localHRP = resolveCharacterRoot(char)
	end
	self:_syncESPLocalCharacter(char)

	if char and (self._playerCache[char] or self._trackedTargets[char] ~= nil) then
		local prevId = beginElevated()
		self:_onTargetRemoved(char)
		endElevated(prevId)
	end
end

function LimbExtender:_getLocalPosition()
	local hrp = self._localHRP
	if hrp and hrp.Parent then
		return hrp.Position
	end
	if self._manager and type(self._manager.GetLocalAnchor) == "function" then
		hrp = self._manager:GetLocalAnchor()
		self._localHRP = hrp
		if hrp and hrp.Parent then
			return hrp.Position
		end
	end
	local char = self._localChar
	if char and char.Parent then
		hrp = resolveCharacterRoot(char)
		self._localHRP = hrp
		if hrp and hrp.Parent then
			return hrp.Position
		end
	elseif self._customLocalChar then
		self._customLocalChar = nil
		self._localChar       = nil
	end
	local cam = Workspace.CurrentCamera
	return cam and cam.CFrame.Position or nil
end

local function rawApplyTargetsBody(entry, limb)
	local origNew = limbData._origNewIndex
	if origNew then
		if limb.Size ~= entry.TargetSize then
			origNew(limb, "Size", entry.TargetSize)
		end
		if limb.Transparency ~= entry.TargetTransparency then
			origNew(limb, "Transparency", entry.TargetTransparency)
		end
		if limb.CanTouch ~= entry.TargetCanTouch then
			origNew(limb, "CanTouch", entry.TargetCanTouch)
		end
		if limb.CastShadow ~= entry.TargetCastShadow then
			origNew(limb, "CastShadow", entry.TargetCastShadow)
		end
		if entry.TargetMassless ~= nil and limb.Massless ~= entry.TargetMassless then
			origNew(limb, "Massless", entry.TargetMassless)
		end
		if entry.TargetRootPriority ~= nil and limb.RootPriority ~= entry.TargetRootPriority then
			origNew(limb, "RootPriority", entry.TargetRootPriority)
		end
		return
	end
	if limb.Size ~= entry.TargetSize then
		limb.Size = entry.TargetSize
	end
	if limb.Transparency ~= entry.TargetTransparency then
		limb.Transparency = entry.TargetTransparency
	end
	if limb.CanTouch ~= entry.TargetCanTouch then
		limb.CanTouch = entry.TargetCanTouch
	end
	if limb.CastShadow ~= entry.TargetCastShadow then
		limb.CastShadow = entry.TargetCastShadow
	end
	if entry.TargetMassless ~= nil and limb.Massless ~= entry.TargetMassless then
		limb.Massless = entry.TargetMassless
	end
	if entry.TargetRootPriority ~= nil and limb.RootPriority ~= entry.TargetRootPriority then
		limb.RootPriority = entry.TargetRootPriority
	end
end

function LimbExtender:_syncLimbProperties(entry, limb, resetWatchdogs, cachedLocalPos)
	local s      = self._settings
	local newVec = self._limbSizeVec
	local isHRP  = limb.Name == "HumanoidRootPart"

	applyEntryTargets(entry, newVec, isHRP, s)

	local appliedSize, boundState, step
	if s.DYNAMIC_SCALE_ENABLED then
		local localPos = cachedLocalPos or self:_getLocalPosition()
		if localPos then
			step = evalDynamicStep(entry, limb.Position, localPos)
		else
			step = DYNAMIC_SCALE_STEPS
		end
		appliedSize, boundState = stepToSizeAndBound(entry, step)
	else
		step = DYNAMIC_SCALE_STEPS
		appliedSize, boundState = newVec, "max"
	end

	entry.TargetSize   = appliedSize
	entry._appliedSize = appliedSize
	entry._scaleBound  = boundState
	entry._scaleStep   = step

	runSuppressedMultiWrite(entry, limb, rawApplyTargetsBody)

	if resetWatchdogs or not entry._watchConn then
		setupLimbWatchdog(entry, limb, s)
	end
end

function LimbExtender:_cancelESPRetry(char)
	local conn = self._espRetryConns[char]
	if conn then
		self._espRetryConns[char] = nil
		if conn.Connected then
			conn:Disconnect()
		end
	end
end

function LimbExtender:_enqueueESPRetry(char)
	if not char or self._espRetryConns[char] then return end
	if not self._running or self._destroyed or not self._settings.ESP or not self._ESP then return end

	if char.Parent ~= nil then
		local anchor = self._targetAnchors[char]
		local hum    = self._targetHumanoids[char]
		if self._ESP:Track(char, anchor, hum) then
			return
		end
	end

	local runId = self._runId
	self._espRetryConns[char] = char.AncestryChanged:Connect(function()
		if self._destroyed or not self._running or self._runId ~= runId
			or self._trackedTargets[char] == nil or not self._settings.ESP or not self._ESP then
			self:_cancelESPRetry(char)
			return
		end
		if char.Parent ~= nil then
			local prevId = beginElevated()
			local anchor = self._targetAnchors[char]
			local hum    = self._targetHumanoids[char]
			if (not anchor or not anchor.Parent) and self._manager and type(self._manager.GetTargetContext) == "function" then
				local a, h = self._manager:GetTargetContext(char)
				anchor = a or anchor
				hum    = h or hum
				self._targetAnchors[char]   = anchor
				self._targetHumanoids[char] = hum
			end
			if self._ESP:Track(char, anchor, hum) then
				self:_cancelESPRetry(char)
			end
			endElevated(prevId)
		end
	end)
end

function LimbExtender:_attachVisuals(char, anchor, hum)
	if anchor == nil and hum == nil and self._manager and type(self._manager.GetTargetContext) == "function" then
		anchor, hum = self._manager:GetTargetContext(char)
	end
	if anchor then self._targetAnchors[char] = anchor end
	if hum then self._targetHumanoids[char] = hum end

	if self._settings.ESP and self._ESP then
		if not self._ESP:Track(char, anchor or self._targetAnchors[char], hum or self._targetHumanoids[char]) then
			self:_enqueueESPRetry(char)
		end
	end

	if self._settings.CHAMS and self._CHAMS then
		local cfg = self._cachedChamsConfig
		if not cfg then
			cfg = self:_buildChamsConfig()
			self._cachedChamsConfig = cfg
		end
		self._chamsActive = true
		self._CHAMS.AddHighlight(char, self._chamsSourceKey, cfg, 0, true, anchor or self._targetAnchors[char])
	end
end

function LimbExtender:_detachVisuals(char)
	self:_cancelESPRetry(char)
	if self._ESP then
		self._ESP:Untrack(char)
	end
	if self._CHAMS and self._chamsActive then
		self._CHAMS.RemoveHighlight(char, self._chamsSourceKey)
	end
end

function LimbExtender:_isLocalChar(char)
	return char == self._localChar or char == self._customLocalChar or (localPlayer and localPlayer.Character == char)
end

function LimbExtender:_markTargetActive(player, char, anchor, hum)
	if anchor then self._targetAnchors[char] = anchor end
	if hum then self._targetHumanoids[char] = hum end
	if self._trackedTargets[char] == nil then
		self._trackedTargets[char] = player or false
		self:_attachVisuals(char, anchor, hum)
	elseif player then
		self._trackedTargets[char] = player
	end
end

function LimbExtender:_canTrackCategory(player)
	if not self._running or self._destroyed then return false end
	if player ~= nil then
		return self._settings.PLAYER_ENABLED == true
	end
	return self._settings.NPC_ENABLED == true
end

function LimbExtender:_onTargetAdded(player, char, anchor, hum)
	if not char or not self:_canTrackCategory(player) or self:_isLocalChar(char) then return end
	local prevId = beginElevated()
	self:_markTargetActive(player, char, anchor, hum)
	endElevated(prevId)
end

function LimbExtender:_onTargetRemoved(char)
	if not char then return end
	local prevId = beginElevated()
	self._trackedTargets[char]  = nil
	self._targetAnchors[char]   = nil
	self._targetHumanoids[char] = nil
	self:_restoreLimb(char)
	self:_detachVisuals(char)
	endElevated(prevId)
end

function LimbExtender:_onTargetRevived(player, char, anchor, hum)
	if not char or not self:_canTrackCategory(player) or self:_isLocalChar(char) then return end
	local prevId = beginElevated()
	self:_markTargetActive(player, char, anchor, hum)
	endElevated(prevId)
end

function LimbExtender:_applyLimb(char, limb)
	local entry = self:_saveEntryData(char, limb)
	if not entry then return end

	self:_syncLimbProperties(entry, limb, true)
	self:_syncHeartbeat()
end

function LimbExtender:_restoreLimb(char, activeLimb)
	local cache = self._playerCache
	local entry = cache[char]
	if not entry then return end

	disconnectEntryWatchdogs(entry)

	local targetLimb = activeLimb or entry.Limb
	local limbAlive  = targetLimb ~= nil and targetLimb.Parent ~= nil
	if limbAlive then
		restoreEntryRawProps(entry, targetLimb)
	end

	if targetLimb then
		limbBlocked[targetLimb] = nil
	end
	if entry.Limb and entry.Limb ~= targetLimb then
		if entry.Limb.Parent ~= nil then
			restoreEntryRawProps(entry, entry.Limb)
		end
		limbBlocked[entry.Limb] = nil
	end

	local queuedReenable = detachEntrySignals(entry, limbAlive, self._pendingReenables)

	cache[char] = nil
	local idx   = self._cacheIndex[char]
	local count = self._cacheCount
	if idx then
		self._cacheIndex[char] = nil
		local list = self._cacheList
		if idx ~= count then
			local moved = list[count]
			list[idx] = moved
			self._cacheIndex[moved.Character] = idx
			if self._cosmeticCursor > 0 and idx < self._cosmeticCursor and count >= self._cosmeticCursor then
				self._cosmeticCursor = idx
			end
		end
		list[count] = nil
		if self._scaleCursor > count - 1 then
			self._scaleCursor = 1
		end
		if self._cosmeticCursor > count - 1 then
			self._cosmeticCursor = 0
		end
	end
	if count > 0 then
		count = count - 1
		self._cacheCount = count
	end
	if count <= 0 then
		limbData._active = false
		self._cosmeticCursor = 0
		disarmHooks()
	end
	if queuedReenable or count <= 0 then
		self:_syncHeartbeat()
	end
	sweepDeadLimbBlocked()
	table.clear(entry)
end

function LimbExtender:_applyLimbs(player, char, limb)
	if not char or not limb or not self:_canTrackCategory(player) or self:_isLocalChar(char) then return end
	local prevId = beginElevated()
	self:_markTargetActive(player, char)
	if self._customHitboxMode then
		if type(self._customHitboxSync) == "function" then
			pcall(self._customHitboxSync, self)
		end
	else
		self:_applyLimb(char, limb)
	end
	endElevated(prevId)
end

function LimbExtender:_removeLimbs(_, char, limb)
	if self._suppressOnLimbLost or not char then return end
	local prevId = beginElevated()
	self:_restoreLimb(char, limb)
	if self._trackedTargets[char] == nil or not char.Parent then
		self._trackedTargets[char]  = nil
		self._targetAnchors[char]   = nil
		self._targetHumanoids[char] = nil
		self:_detachVisuals(char)
	end
	endElevated(prevId)
end

function LimbExtender:_needsHeartbeat()
	if self._destroyed then return false end
	if #self._pendingReenables > 0 then return true end
	if not self._running then return false end
	if self._dirtyESP or self._dirtyCHAMS or self._dirtyCosmetic or self._cosmeticCursor > 0 then
		return true
	end
	if self._settings.DYNAMIC_SCALE_ENABLED and self._cacheCount > 0 then
		return true
	end
	if self._chamsActive and self._CHAMS and type(self._CHAMS.NeedsBudgetStep) == "function" and self._CHAMS.NeedsBudgetStep() then
		return true
	end
	if self._manager and type(self._manager.HasPendingTickWork) == "function" and self._manager:HasPendingTickWork() then
		return true
	end
	return false
end

function LimbExtender:_syncHeartbeat()
	if self._destroyed then return end
	local want = self:_needsHeartbeat()
	if want and not self._hbActive then
		self._hbActive = true
		self._conns:Connect(RunService.Heartbeat, function(dt)
			self:_onHeartbeat(dt)
		end, "MainHeartbeat")
	elseif not want and self._hbActive then
		self._hbActive = false
		self._conns:Disconnect("MainHeartbeat")
		self._scaleCursor = 1
	end
end

function LimbExtender:_stopAuxQueues()
	for _, conn in self._espRetryConns do
		if conn and conn.Connected then
			conn:Disconnect()
		end
	end
	table.clear(self._espRetryConns)
end

function LimbExtender:_syncESP(skipSet)
	local s = self._settings
	if s.ESP then
		local espModule = ensureRemoteModule("ESP", skipSet)
		if self._destroyed then return end
		if not s.ESP then
			if self._ESP then
				self._ESP:Destroy()
				self._ESP = nil
			end
			return
		end
		if espModule then
			if not self._ESP then
				self._ESP = espModule.new(self:_buildESPConfig())
				self:_syncESPLocalCharacter(self._localChar)
				if self._running then
					self._ESP:Start()
					for char in self._trackedTargets do
						if not self._ESP:Track(char, self._targetAnchors[char], self._targetHumanoids[char]) then
							self:_enqueueESPRetry(char)
						end
					end
				end
			else
				self._ESP:SetOptions(self:_buildESPConfig())
			end
		else
			s.ESP = false
		end
	elseif self._ESP then
		self:_stopAuxQueues()
		self._ESP:Destroy()
		self._ESP = nil
	end
end

function LimbExtender:_detachAllChams(clearOrigin)
	local chams = self._CHAMS
	if not chams then
		self._chamsActive = false
		return
	end
	if clearOrigin and type(chams.SetExternalTicker) == "function" then
		chams.SetExternalTicker(false)
	end
	if clearOrigin and type(chams.SetOriginProvider) == "function" then
		chams.SetOriginProvider(nil)
	end
	if self._chamsActive then
		if type(chams.RemoveSource) == "function" then
			chams.RemoveSource(self._chamsSourceKey)
		else
			for char in self._trackedTargets do
				chams.RemoveHighlight(char, self._chamsSourceKey)
			end
		end
	end
	self._chamsActive = false
end

function LimbExtender:_syncChams(skipSet)
	local s = self._settings
	self._cachedChamsConfig = nil

	if s.CHAMS then
		local chamsModule = ensureRemoteModule("CHAMS", skipSet)
		if self._destroyed then return end
		if s.CHAMS then
			if chamsModule then
				self._CHAMS = chamsModule
				if type(chamsModule.SetOriginProvider) == "function" then
					chamsModule.SetOriginProvider(self._originProviderFn)
				end
				if type(chamsModule.SetExternalTicker) == "function" then
					chamsModule.SetExternalTicker(true, self._wakeHeartbeatFn)
				end
				local config = self:_buildChamsConfig()
				self._cachedChamsConfig = config
				if self._running and next(self._trackedTargets) ~= nil then
					self._chamsActive = true
					for char in self._trackedTargets do
						if not chamsModule.UpdateHighlight(char, self._chamsSourceKey, config) then
							chamsModule.AddHighlight(char, self._chamsSourceKey, config, 0, true, self._targetAnchors[char])
						end
					end
					if type(chamsModule.StepBudget) == "function" then
						chamsModule.StepBudget(self:_getLocalPosition(), true)
					end
					self:_syncHeartbeat()
				end
				return
			else
				s.CHAMS = false
			end
		end
	end

	self:_detachAllChams(true)
	self:_syncHeartbeat()
end

function LimbExtender:_restoreAllCachedLimbs()
	local list = self._cacheList
	for i = self._cacheCount, 1, -1 do
		local entry = list[i]
		if entry and entry.Character then
			self:_restoreLimb(entry.Character, entry.Limb)
		end
	end
	table.clear(self._playerCache)
	table.clear(list)
	table.clear(self._cacheIndex)
	self._cacheCount = 0
	table.clear(limbBlocked)
	limbData._active = false
	disarmHooks()
end

function LimbExtender:_teardownAllTargets()
	self:_restoreAllCachedLimbs()

	self:_stopAuxQueues()
	if self._ESP then
		if type(self._ESP.ClearCharacters) == "function" then
			self._ESP:ClearCharacters()
		else
			for char in self._trackedTargets do
				self._ESP:Untrack(char)
			end
		end
	end
	self:_detachAllChams(false)
	table.clear(self._trackedTargets)
	table.clear(self._targetAnchors)
	table.clear(self._targetHumanoids)
end

function LimbExtender:_scheduleDirtyWork()
	if not self._running or self._destroyed then return end
	if self._dirtyFlushAt == 0 then
		self._dirtyFlushAt = os.clock() + DIRTY_COALESCE_INTERVAL
	end
	self:_syncHeartbeat()
end

function LimbExtender:_flushDirtyFlags()
	self._dirtyFlushAt = 0
	if self._dirtyESP then
		self._dirtyESP = false
		if self._settings.ESP and not limbData.ESP then
			task.spawn(function()
				if not self._running or self._destroyed then return end
				local prevId = beginElevated()
				pcall(self._syncESP, self)
				endElevated(prevId)
				self:_syncHeartbeat()
			end)
		else
			local prevId = beginElevated()
			pcall(self._syncESP, self)
			endElevated(prevId)
		end
	end
	if self._dirtyCHAMS then
		self._dirtyCHAMS = false
		if self._settings.CHAMS and not limbData.CHAMS then
			task.spawn(function()
				if not self._running or self._destroyed then return end
				local prevId = beginElevated()
				pcall(self._syncChams, self)
				endElevated(prevId)
				self:_syncHeartbeat()
			end)
		else
			local prevId = beginElevated()
			pcall(self._syncChams, self)
			endElevated(prevId)
		end
	end
	if self._dirtyCosmetic then
		self._dirtyCosmetic = false
		if self._cacheCount > 0 then
			self._cosmeticCursor = 1
		else
			self._cosmeticCursor = 0
		end
	end
end

function LimbExtender:_stepCosmeticSlice()
	local n = self._cacheCount
	local startIdx = self._cosmeticCursor
	if startIdx <= 0 or n == 0 or startIdx > n then
		self._cosmeticCursor = 0
		return
	end
	local list           = self._cacheList
	local dynamicEnabled = self._settings.DYNAMIC_SCALE_ENABLED
	local localPos       = dynamicEnabled and self:_getLocalPosition() or nil
	local last           = math.min(startIdx + COSMETIC_BATCH_SIZE - 1, n)
	local prevId         = beginElevated()
	for j = startIdx, last do
		local entry = list[j]
		if entry then
			local limb = entry.Limb
			if limb and limb.Parent then
				self:_syncLimbProperties(entry, limb, false, localPos)
			end
		end
	end
	endElevated(prevId)
	if last >= self._cacheCount then
		self._cosmeticCursor = 0
	else
		self._cosmeticCursor = last + 1
	end
end

function LimbExtender:_drainPendingReenables(now)
	local queue = self._pendingReenables
	local n = #queue
	if n == 0 then return end
	local elevated = false
	local prevId   = nil
	local i = 1
	while i <= n do
		local item = queue[i]
		if now >= item.dueAt then
			queue[i] = queue[n]
			queue[n] = nil
			n = n - 1
			if not elevated then
				elevated = true
				prevId   = beginElevated()
			end
			local conns = item.conns
			for j = 1, #conns do
				pcall(conns[j].Enable, conns[j])
			end
		else
			i = i + 1
		end
	end
	if elevated then
		endElevated(prevId)
	end
end

function LimbExtender:_onHeartbeat(dt)
	local now = os.clock()
	self:_drainPendingReenables(now)

	if not self._running or self._destroyed then
		self:_syncHeartbeat()
		return
	end

	if self._dirtyFlushAt > 0 and now >= self._dirtyFlushAt then
		self:_flushDirtyFlags()
	end
	if self._cosmeticCursor > 0 then
		self:_stepCosmeticSlice()
	end

	if self._settings.DYNAMIC_SCALE_ENABLED and self._cacheCount > 0 then
		self:_stepDynamicScale(dt)
	end

	if self._chamsActive and self._CHAMS and type(self._CHAMS.NeedsBudgetStep) == "function"
		and self._CHAMS.NeedsBudgetStep() and now >= self._nextChamsBudgetAt then
		self._nextChamsBudgetAt = now + 0.15
		self._CHAMS.StepBudget(self:_getLocalPosition(), false)
	end

	if self._manager and type(self._manager.HasPendingTickWork) == "function"
		and self._manager:HasPendingTickWork() and now >= self._nextManagerStepAt then
		self._nextManagerStepAt = now + 0.25
		local prevId = beginElevated()
		self._manager:Step(now)
		endElevated(prevId)
	end

	self:_syncHeartbeat()
end

function LimbExtender:_initGameScript(skipSet)
	local gameId  = game.GameId
	local urlList = GAME_SCRIPT_URLS[gameId]
	if not urlList or self._gameScriptFetched or self._fetchingGameScript then return end
	self._fetchingGameScript = true

	task.spawn(function()
		local prevId = beginElevated()
		local fn     = ensureGameScriptFn(gameId, skipSet)
		local loaded = false
		if type(fn) == "function" and not self._destroyed then
			loaded = pcall(fn, self)
		end
		endElevated(prevId)
		self._fetchingGameScript = false
		if loaded then
			self._gameScriptFetched = true
			if self._destroyed then
				if type(self._customDestroy) == "function" then
					pcall(self._customDestroy, self)
				end
				return
			end
			if self._running and self._customSetup and not self._runningCustomSetup then
				self._runningCustomSetup = true
				local pId = beginElevated()
				pcall(self._customSetup, self)
				endElevated(pId)
				self._runningCustomSetup = false
			end
		elseif self._destroyed and type(self._customDestroy) == "function" then
			pcall(self._customDestroy, self)
		end
	end)
end

function LimbExtender:_runGameScriptIfNeeded()
	local gameId  = game.GameId
	local urlList = GAME_SCRIPT_URLS[gameId]
	if not urlList then return end

	if self._customSetup then
		if self._runningCustomSetup or not self._running or self._destroyed then return end
		local runId = self._runId
		task.spawn(function()
			if not self._running or self._destroyed or self._runId ~= runId or self._runningCustomSetup then return end
			self._runningCustomSetup = true
			local prevId = beginElevated()
			pcall(self._customSetup, self)
			endElevated(prevId)
			self._runningCustomSetup = false
		end)
		return
	end

	self:_initGameScript()
end

function LimbExtender:_syncAllSizeWatchdogs(dynamicEnabled)
	local list = self._cacheList
	for i = 1, self._cacheCount do
		local entry = list[i]
		if entry then
			local limb = entry.Limb
			if limb and limb.Parent then
				syncSizeWatchdog(entry, limb, dynamicEnabled)
			end
		end
	end
end

function LimbExtender:_stepDynamicScale(dt)
	if not self._running or self._destroyed then return end
	local total = self._cacheCount
	if total == 0 then
		return
	end

	local list     = self._cacheList
	local interval = self._dynamicInterval
	self._nextDynamicUpdate = self._nextDynamicUpdate + dt

	local startIdx = self._scaleCursor
	local localPos
	if startIdx == 1 then
		if self._nextDynamicUpdate < interval then return end
		self._nextDynamicUpdate = interval > 0 and (self._nextDynamicUpdate % interval) or 0

		localPos = self:_getLocalPosition()
		if not localPos then return end
	else
		localPos = self:_getLocalPosition()
		if not localPos then
			self._scaleCursor = 1
			return
		end
	end

	local lastIdx    = math.min(startIdx + DYNAMIC_SLICE_SIZE - 1, total)
	local elevated   = false
	local prevId     = nil
	local writesDone = 0
	local stoppedAt  = lastIdx
	for i = startIdx, lastIdx do
		local entry = list[i]
		local limb  = entry and entry.Limb
		if limb and limb.Parent and entry._maxDistSq then
			local prevStep = entry._scaleStep
			local nextStep = evalDynamicStep(entry, limb.Position, localPos)
			if nextStep ~= prevStep then
				local targetSize, boundState = stepToSizeAndBound(entry, nextStep)
				if targetSize then
					if not elevated then
						elevated = true
						prevId   = beginElevated()
					end
					writeLimbSize(entry, limb, targetSize, boundState, nextStep)
					writesDone = writesDone + 1
					if writesDone >= MAX_SIZE_WRITES_PER_FRAME then
						stoppedAt = i
						break
					end
				end
			end
		end
	end
	if elevated then
		endElevated(prevId)
	end

	self._scaleCursor = stoppedAt >= total and 1 or (stoppedAt + 1)
end

function LimbExtender:_resolveTargetLabel(model)
	local cached = self._trackedTargets[model]
	if cached ~= nil then
		if cached ~= false and typeof(cached) == "Instance" then
			return cached.Name
		end
		return model.Name
	end
	if self._manager and type(self._manager.GetPlayerFromCharacter) == "function" then
		local player = self._manager:GetPlayerFromCharacter(model)
		if player and typeof(player) == "Instance" then
			return player.Name
		end
	end
	return model.Name
end

local function syncTogglesInto(dst, s, flags)
	local hasFlags = type(flags) == "table"
	dst.Box      = hasFlags and (s.ESP_BOX      and flags.Box)      or false
	dst.Box3D    = hasFlags and (s.ESP_BOX3D    and flags.Box3D)    or false
	dst.Tracer   = hasFlags and (s.ESP_TRACER   and flags.Tracer)   or false
	dst.Skeleton = hasFlags and (s.ESP_SKELETON and flags.Skeleton) or false
	dst.Health   = hasFlags and (s.ESP_HEALTH   and flags.Health)   or false
	dst.Label    = hasFlags and (s.ESP_LABEL    and flags.Label)    or false
end

function LimbExtender:_buildESPConfig()
	local s   = self._settings
	local cfg = self._espConfigCache
	if not cfg then
		cfg = {
			AutoUntrackMissing = false,
			LOD                = {},
			Flags              = { Near = {}, Medium = {}, Far = {} },
		}
		self._espConfigCache = cfg
	end
	cfg.Color                = s.ESP_COLOR
	cfg.Box3DColor           = s.ESP_BOX3D_COLOR
	cfg.HealthColor          = s.ESP_HEALTH_COLOR
	cfg.EmptyColor           = s.ESP_EMPTY_COLOR
	cfg.SkeletonColor        = s.ESP_SKELETON_COLOR
	cfg.TextColor            = s.ESP_TEXT_COLOR
	cfg.TextSize             = s.ESP_TEXT_SIZE
	cfg.ShowDistance         = s.ESP_DISTANCE
	cfg.UseOffscreenPoint    = s.ESP_OFFSCREEN_POINT
	cfg.OffscreenMaxDistance = s.ESP_OFFSCREEN_MAX_DISTANCE
	cfg.FilterLocalCharacter = s.ESP_FILTER_LOCAL
	cfg.TextResolver         = s.ESP_TEXT_RESOLVER or self._defaultTextResolver
	cfg.CanDraw              = s.ESP_CAN_DRAW
	cfg.HealthResolver       = s.ESP_HEALTH_RESOLVER
	cfg.SkeletonResolver     = s.ESP_SKELETON_RESOLVER
	cfg.BBoxResolver         = s.ESP_BBOX_RESOLVER
	cfg.RootResolver         = s.ESP_ROOT_RESOLVER
	cfg.LimbBoundsResolver   = s.ESP_LIMB_BOUNDS_RESOLVER
	cfg.TracerOrigin         = s.ESP_TRACER_ORIGIN

	local lod = cfg.LOD
	lod.MaxDistance        = s.ESP_MAX_DISTANCE
	lod.NearDistance       = s.ESP_NEAR_DISTANCE
	lod.MediumDistance     = s.ESP_MEDIUM_DISTANCE
	lod.OcclusionEnabled   = s.ESP_OCCLUSION
	lod.OcclusionFrequency = s.ESP_OCCLUSION_FREQUENCY

	syncTogglesInto(cfg.Flags.Near,   s, s.ESP_NEAR_FLAGS)
	syncTogglesInto(cfg.Flags.Medium, s, s.ESP_MEDIUM_FLAGS)
	syncTogglesInto(cfg.Flags.Far,    s, s.ESP_FAR_FLAGS)
	return cfg
end

function LimbExtender:_buildChamsConfig()
	local s = self._settings
	return {
		FillColor           = s.CHAMS_FILL_COLOR,
		OutlineColor        = s.CHAMS_OUTLINE_COLOR,
		FillTransparency    = s.CHAMS_FILL_TRANSPARENCY,
		OutlineTransparency = s.CHAMS_OUTLINE_TRANSPARENCY,
		DepthMode           = s.CHAMS_ALWAYS_ON_TOP and "AlwaysOnTop" or "Occluded",
	}
end

function LimbExtender:_buildManagerConfig()
	local s   = self._settings
	local cfg = {
		ON_CHARACTER_ADDED    = function(player, model, anchor, hum) self:_onTargetAdded(player, model, anchor, hum) end,
		ON_CHARACTER_REMOVING = function(_, model) self:_onTargetRemoved(model) end,
		ON_NPC_ADDED          = function(model, anchor, hum) self:_onTargetAdded(nil, model, anchor, hum) end,
		ON_NPC_REMOVING       = function(model) self:_onTargetRemoved(model) end,
		ON_LIMB_READY         = function(player, model, limb) self:_applyLimbs(player, model, limb) end,
		ON_LIMB_LOST          = function(player, model, limb) self:_removeLimbs(player, model, limb) end,
		ON_TARGET_REVIVED     = function(player, model, anchor, hum) self:_onTargetRevived(player, model, anchor, hum) end,
	}
	for key, meta in SCHEMA do
		if meta.manager then
			cfg[meta.manager] = s[key]
		end
	end
	return cfg
end

function LimbExtender:_syncDirectoriesFromManager()
	local dirs = self._manager:GetDirectories()
	if type(dirs) == "table" then
		self._settings.NPC_DIRECTORIES = table.clone(dirs)
	end
end

function LimbExtender.new(userSettings)
	local prevId  = beginElevated()
	local myEpoch = (limbData._createEpoch or 0) + 1
	limbData._createEpoch = myEpoch
	terminateExisting()

	local settings  = mergeSettings(userSettings)
	local failedSet = prefetchRemoteModules(settings)
	if prevId == nil then
		prevId = beginElevated()
	end
	if limbData._createEpoch ~= myEpoch then
		endElevated(prevId)
		return false
	end

	local managerModule = ensureRemoteModule("MANAGER", failedSet)
	if limbData._createEpoch ~= myEpoch or not managerModule or not managerModule.Manager then
		endElevated(prevId)
		return false
	end

	terminateExisting()

	local playerCache = {}
	limbData.playerCache    = playerCache
	limbData.targetLimbName = settings.TARGET_LIMB

	local fallbackRefBindable = nil

	local self = setmetatable({
		_settings            = settings,
		_limbSizeVec         = resolveSizeVector(settings.LIMB_SIZE),
		_dynamicInterval     = resolveUpdateInterval(settings.DYNAMIC_SCALE_UPDATE_RATE),
		_playerCache         = playerCache,
		_trackedTargets      = {},
		_targetAnchors       = {},
		_targetHumanoids     = {},
		_cacheCount          = 0,
		_cacheList           = {},
		_cacheIndex          = {},
		_manager             = nil,
		_managerModule       = managerModule,
		_conns               = managerModule.ConnectionManager.new(),
		_ESP                 = nil,
		_espConfigCache      = nil,
		_CHAMS               = nil,
		_chamsActive         = false,
		_cachedChamsConfig   = nil,
		_originProviderFn    = nil,
		_running             = false,
		_destroyed           = false,
		_runId               = 0,
		_dirtyCosmetic       = false,
		_dirtyESP            = false,
		_dirtyCHAMS          = false,
		_suppressOnLimbLost  = false,
		_dirtyFlushAt        = 0,
		_cosmeticCursor      = 0,
		_nextChamsBudgetAt   = 0,
		_nextManagerStepAt   = 0,
		_pendingReenables    = {},
		_hbActive            = false,
		_wakeHeartbeatFn     = nil,
		_gameScriptFetched   = false,
		_fetchingGameScript  = false,
		_runningCustomSetup  = false,
		_customSetup         = nil,
		_customCleanup       = nil,
		_customDestroy       = nil,
		_customHitboxMode    = false,
		_customHitboxSync    = nil,
		_nextDynamicUpdate   = 0,
		_scaleCursor         = 1,
		_espRetryConns       = {},
		_customLocalChar     = nil,
		_sampleChar          = nil,
		_fallbackRefBindable = nil,
		ReferenceCharacterChanged = nil,
		_localChar           = nil,
		_localHRP            = nil,
		_chamsSourceKey      = nextChamsSourceKey(),
		_defaultTextResolver = nil,
		_terminateFn         = nil,
	}, LimbExtender)

	self._defaultTextResolver = function(model)
		return self:_resolveTargetLabel(model)
	end
	self._originProviderFn = function()
		return self:_getLocalPosition()
	end
	self._wakeHeartbeatFn = function()
		self:_syncHeartbeat()
	end

	local mgr = managerModule.Manager.new(self:_buildManagerConfig())
	self._manager = mgr
	if type(mgr.SetExternalPoller) == "function" then
		mgr:SetExternalPoller(true, self._wakeHeartbeatFn)
	end

	local terminateFn = function() self:Destroy() end
	self._terminateFn  = terminateFn
	limbData.terminate = terminateFn

	if type(mgr.OnReferenceCharacterChanged) == "function" then
		self.ReferenceCharacterChanged = mgr.ReferenceCharacterChanged
		self._conns:Connect(mgr.ReferenceCharacterChanged, function()
			self:_updateLocalCharacter()
		end, "MgrRef")
	else
		fallbackRefBindable = Instance.new("BindableEvent")
		self._fallbackRefBindable      = fallbackRefBindable
		self.ReferenceCharacterChanged = fallbackRefBindable.Event
	end

	self:_syncESP(failedSet)
	self:_syncChams(failedSet)
	self:_updateLocalCharacter()
	self:_initGameScript(failedSet)

	endElevated(prevId)
	return self
end

function LimbExtender:IsRunning()
	return self._running and not self._destroyed
end

function LimbExtender:SetLocalCharacter(model)
	if self._destroyed then return end
	if model ~= nil and (typeof(model) ~= "Instance" or not model.Parent) then
		model = nil
	end
	self._customLocalChar = model
	if self._manager and type(self._manager.SetLocalCharacter) == "function" then
		local prevId = beginElevated()
		self._manager:SetLocalCharacter(model)
		endElevated(prevId)
	end
	self:_updateLocalCharacter()
	if self._fallbackRefBindable and model then
		self._fallbackRefBindable:Fire(model)
	end
end

function LimbExtender:GetLocalCharacter()
	if self._destroyed then return nil end
	local char = self._localChar
	if char and char.Parent then
		return char
	end
	self:_updateLocalCharacter()
	return self._localChar
end

function LimbExtender:SetSampleCharacter(model)
	if self._destroyed then return end
	if model ~= nil and (typeof(model) ~= "Instance" or not model.Parent) then
		model = nil
	end
	self._sampleChar = model
	if self._manager and type(self._manager.SetSampleCharacter) == "function" then
		local prevId = beginElevated()
		self._manager:SetSampleCharacter(model)
		endElevated(prevId)
	elseif self._fallbackRefBindable and not self._localChar and model then
		self._fallbackRefBindable:Fire(model)
	end
end

function LimbExtender:GetReferenceCharacter()
	if self._destroyed then return nil end
	if self._manager and type(self._manager.GetReferenceCharacter) == "function" then
		local ref = self._manager:GetReferenceCharacter()
		if ref and ref.Parent then
			return ref
		end
	end
	local localChar = self:GetLocalCharacter()
	if localChar and localChar.Parent then
		return localChar
	end
	if self._sampleChar and self._sampleChar.Parent then
		return self._sampleChar
	end
	for char in self._trackedTargets do
		if char and char.Parent then
			return char
		end
	end
	return nil
end

function LimbExtender:OnReferenceCharacterChanged(callback)
	if self._destroyed or type(callback) ~= "function" then
		return nil
	end
	if self._manager and type(self._manager.OnReferenceCharacterChanged) == "function" then
		return self._manager:OnReferenceCharacterChanged(callback)
	end
	if self._fallbackRefBindable then
		return self._fallbackRefBindable.Event:Connect(callback)
	end
	return nil
end

function LimbExtender:Start()
	if self._destroyed or self._running then return end
	local prevId  = beginElevated()
	self._running = true
	self._runId   = self._runId + 1
	self._dirtyCosmetic = false

	self:_updateLocalCharacter()

	if self._dirtyESP then
		self._dirtyESP = false
		self:_syncESP()
	end
	if self._dirtyCHAMS then
		self._dirtyCHAMS = false
		self:_syncChams()
	end
	if not self._running or self._destroyed then
		endElevated(prevId)
		return
	end

	self._manager:Start()
	if self._ESP and self._settings.ESP then
		self._ESP:Start()
	end

	self._nextDynamicUpdate = self._dynamicInterval
	if self._settings.CHAMS and self._CHAMS and type(self._CHAMS.SetOriginProvider) == "function" then
		self._CHAMS.SetOriginProvider(self._originProviderFn)
	end
	if self._settings.CHAMS and self._CHAMS and type(self._CHAMS.SetExternalTicker) == "function" then
		self._CHAMS.SetExternalTicker(true, self._wakeHeartbeatFn)
	end

	self:_runGameScriptIfNeeded()

	if self._dirtyCosmetic or self._dirtyESP or self._dirtyCHAMS then
		self:_scheduleDirtyWork()
	else
		self:_syncHeartbeat()
	end
	endElevated(prevId)
end

function LimbExtender:Stop()
	if self._destroyed or not self._running then return end
	self._running = false
	self._runId   = self._runId + 1

	local prevId = beginElevated()
	if type(self._customCleanup) == "function" then
		pcall(self._customCleanup, self)
	end

	self._dirtyFlushAt   = 0
	self._cosmeticCursor = 0
	self._scaleCursor    = 1
	self:_stopAuxQueues()

	self._suppressOnLimbLost = true
	self._manager:Stop()
	self._suppressOnLimbLost = false

	if self._ESP then
		self._ESP:Stop()
	end

	self:_teardownAllTargets()
	if self._CHAMS then
		if type(self._CHAMS.SetExternalTicker) == "function" then
			self._CHAMS.SetExternalTicker(false)
		end
		if type(self._CHAMS.SetOriginProvider) == "function" then
			self._CHAMS.SetOriginProvider(nil)
		end
	end
	self:_syncHeartbeat()
	endElevated(prevId)
end

function LimbExtender:Toggle(state)
	if self._destroyed then return end
	if type(state) == "boolean" then
		if state then self:Start() else self:Stop() end
	else
		if self._running then self:Stop() else self:Start() end
	end
end

function LimbExtender:SetDynamicScale(enabled, rangeMult)
	if self._destroyed then return end
	local prevId = beginElevated()
	enabled = not not enabled

	local s           = self._settings
	local prevEnabled = s.DYNAMIC_SCALE_ENABLED
	s.DYNAMIC_SCALE_ENABLED = enabled
	if rangeMult ~= nil then
		s.DYNAMIC_SCALE_RANGE_MULT = tonumber(rangeMult) or s.DYNAMIC_SCALE_RANGE_MULT
	end

	self._scaleCursor       = 1
	self._nextDynamicUpdate = self._dynamicInterval

	if enabled then
		local mult = s.DYNAMIC_SCALE_RANGE_MULT or 1.0
		local list = self._cacheList
		for i = 1, self._cacheCount do
			recalcEntryDistFields(list[i], mult)
		end
	else
		local list = self._cacheList
		for i = 1, self._cacheCount do
			local entry = list[i]
			local limb  = entry.Limb
			local base  = entry.BaseTargetSize
			if limb and limb.Parent and base then
				writeLimbSize(entry, limb, base, "max", DYNAMIC_SCALE_STEPS)
			end
			entry._maxDistSq  = nil
			entry._minDistSq  = nil
			entry._rangeInvSq = nil
			entry._scaleStep  = nil
		end
	end

	if enabled ~= prevEnabled then
		self:_syncAllSizeWatchdogs(enabled)
	end
	self:_syncHeartbeat()
	endElevated(prevId)
end

function LimbExtender:_syncCustomHitboxState()
	if not self._customHitboxMode then return end
	if type(self._customHitboxSync) == "function" then
		pcall(self._customHitboxSync, self)
	end
	if self._ESP and type(self._ESP._resetBoundsCache) == "function" then
		self._ESP:_resetBoundsCache()
	end
end

function LimbExtender:Set(key, value)
	if self._destroyed then return end
	local meta = SCHEMA[key]
	if not meta then return end

	local s = self._settings
	if key == "DYNAMIC_SCALE_ENABLED" then
		local boolVal = not not value
		if s.DYNAMIC_SCALE_ENABLED == boolVal then return end
		self:SetDynamicScale(boolVal)
		return
	end

	if key == "LIMB_SIZE" then
		local nextVec = resolveSizeVector(value)
		s[key] = value
		if nextVec == self._limbSizeVec then return end
		self._limbSizeVec = nextVec
		if self._customHitboxMode then
			local prevId = beginElevated()
			self:_syncCustomHitboxState()
			endElevated(prevId)
			return
		end
		self._dirtyCosmetic = true
		self:_scheduleDirtyWork()
		return
	end

	if CLAMPED_UNIT_KEYS[key] and type(value) == "number" then
		value = math.clamp(value, 0, 1)
	end

	if meta.merge then
		if type(value) ~= "table" then return end
		if type(s[key]) ~= "table" then s[key] = {} end
		local changed = false
		for k, v in value do
			if s[key][k] ~= v then
				s[key][k] = v
				changed = true
			end
		end
		if not changed then return end
	elseif type(value) == "table" then
		if tablesShallowEqual(s[key], value) then return end
		s[key] = cloneDeep(value)
	else
		if s[key] == value then return end
		s[key] = value
	end

	local kind = meta.kind
	if kind == "manager" then
		local prevId = beginElevated()
		if key == "TARGET_LIMB" then
			limbData.targetLimbName = value
			if self._running and self._cacheCount > 0 then
				self:_restoreAllCachedLimbs()
			end
			self:_syncCustomHitboxState()
		end
		self._manager:Set(meta.manager, s[key])
		if key == "PLAYER_ENABLED" then
			self:_syncCustomHitboxState()
		end
		if (key == "PLAYER_ENABLED" or key == "NPC_ENABLED") and not s[key] then
			local wantPlayer = (key == "PLAYER_ENABLED")
			local toRemove   = nil
			for char, owner in self._trackedTargets do
				local isPlayer = (owner ~= false)
				if isPlayer == wantPlayer then
					if not toRemove then toRemove = {} end
					toRemove[#toRemove + 1] = char
				end
			end
			if toRemove then
				for i = 1, #toRemove do
					self:_onTargetRemoved(toRemove[i])
				end
			end
		end
		endElevated(prevId)
		return
	elseif kind == "dynamic" then
		if key == "DYNAMIC_SCALE_RANGE_MULT" then
			local mult = tonumber(value) or 1.0
			s[key] = mult
			if s.DYNAMIC_SCALE_ENABLED then
				local list = self._cacheList
				for i = 1, self._cacheCount do
					recalcEntryDistFields(list[i], mult)
				end
				self._nextDynamicUpdate = self._dynamicInterval
			end
		elseif key == "DYNAMIC_SCALE_UPDATE_RATE" then
			self._dynamicInterval = resolveUpdateInterval(value)
		end
		return
	elseif kind == "esp" then
		local directKey = ESP_DIRECT_KEY_MAP[key]
		if directKey and self._ESP and s.ESP then
			self._ESP:Set(directKey, s[key])
			return
		end
		self._dirtyESP = true
	elseif kind == "chams" then
		self._dirtyCHAMS = true
	else
		self._dirtyCosmetic = true
	end

	self:_scheduleDirtyWork()
end

function LimbExtender:Get(key)
	local val = self._settings[key]
	return type(val) == "table" and cloneDeep(val) or val
end

function LimbExtender:_callManager(method, ...)
	if self._destroyed or not self._manager then return nil end
	local fn = self._manager[method]
	if type(fn) ~= "function" then return nil end
	local prevId = beginElevated()
	local res    = fn(self._manager, ...)
	endElevated(prevId)
	return res
end

function LimbExtender:AddDirectory(dir)
	self:_callManager("AddDirectory", dir)
	if not self._destroyed then
		local prevId = beginElevated()
		self:_syncDirectoriesFromManager()
		endElevated(prevId)
	end
end

function LimbExtender:RemoveDirectory(dir)
	self:_callManager("RemoveDirectory", dir)
	if not self._destroyed then
		local prevId = beginElevated()
		self:_syncDirectoriesFromManager()
		endElevated(prevId)
	end
end

function LimbExtender:GetDirectories()
	local dirs = self:_callManager("GetDirectories")
	return type(dirs) == "table" and table.clone(dirs) or {}
end

function LimbExtender:RegisterPlayerCharacter(player, model)
	self:_callManager("RegisterPlayerCharacter", player, model)
end

function LimbExtender:UnregisterPlayerCharacter(player, model)
	self:_callManager("UnregisterPlayerCharacter", player, model)
end

function LimbExtender:SetTargetDead(model, isDead)
	self:_callManager("SetTargetDead", model, isDead)
end

function LimbExtender:ReevaluateNPC(model)
	self:_callManager("ReevaluateNPC", model)
end

function LimbExtender:ReevaluatePlayerFilters()
	self:_callManager("ReevaluatePlayerFilters")
end

function LimbExtender:NewConnectionManager()
	local mod = self._managerModule
	return mod and mod.ConnectionManager.new() or nil
end

function LimbExtender:NormalizeDirectoryPath(path)
	local mod = self._managerModule
	return mod and mod.NormalizeDirectoryPath(path) or tostring(path or "")
end

function LimbExtender:IsLiveInstance(inst)
	local mod = self._managerModule
	if mod and mod.IsLiveInstance then
		return mod.IsLiveInstance(inst)
	end
	return typeof(inst) == "Instance" and inst.Parent ~= nil and inst:IsDescendantOf(game)
end

function LimbExtender:Destroy()
	if self._destroyed then return end
	self:Stop()
	self._destroyed = true

	local prevId = beginElevated()
	if type(self._customDestroy) == "function" then
		pcall(self._customDestroy, self)
	end
	if self._conns then
		self._conns:Destroy()
	end
	self._hbActive = false
	if #self._pendingReenables > 0 then
		local leftover = table.clone(self._pendingReenables)
		table.clear(self._pendingReenables)
		if task.delay then
			task.delay(0.05, flushReenableBatches, leftover)
		else
			flushReenableBatches(leftover)
		end
	end
	if self._fallbackRefBindable then
		self._fallbackRefBindable:Destroy()
		self._fallbackRefBindable = nil
	end
	self.ReferenceCharacterChanged = nil

	self:_detachAllChams(true)
	self._cachedChamsConfig = nil
	self._CHAMS             = nil

	if self._ESP then
		self._ESP:Destroy()
		self._ESP = nil
	end

	if self._manager then
		if type(self._manager.SetExternalPoller) == "function" then
			self._manager:SetExternalPoller(false)
		end
		if type(self._manager.Destroy) == "function" then
			self._manager:Destroy()
		end
		self._manager = nil
	end

	if limbData.playerCache == self._playerCache then
		limbData.playerCache    = nil
		limbData.targetLimbName = nil
	end
	if limbData.terminate == self._terminateFn then
		limbData.terminate = nil
	end
	endElevated(prevId)
end

-- Connections / Init
if limbData._lpWaitConn and limbData._lpWaitConn.Connected then
	limbData._lpWaitConn:Disconnect()
end
limbData._lpWaitConn = nil

if not localPlayer then
	local conn
	conn = Players:GetPropertyChangedSignal("LocalPlayer"):Connect(function()
		localPlayer = Players.LocalPlayer
		if localPlayer and conn then
			conn:Disconnect()
			if limbData._lpWaitConn == conn then
				limbData._lpWaitConn = nil
			end
			conn = nil
		end
	end)
	limbData._lpWaitConn = conn
end

return setmetatable(LimbExtender, {
	__call = function(_, userSettings)
		return LimbExtender.new(userSettings)
	end,
})
