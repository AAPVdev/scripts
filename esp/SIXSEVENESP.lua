local cloneref  = type(cloneref) == "function" and cloneref or function(obj) return obj end
local globalEnv = type(getgenv) == "function" and getgenv() or _G

local Players          = cloneref(game:GetService("Players"))
local RunService       = cloneref(game:GetService("RunService"))
local UserInputService = cloneref(game:GetService("UserInputService"))
local Workspace        = cloneref(game:GetService("Workspace"))

local math_abs       = math.abs
local math_clamp     = math.clamp
local math_floor     = math.floor
local math_sqrt      = math.sqrt
local math_min       = math.min
local math_max       = math.max
local math_huge      = math.huge
local math_random    = math.random
local math_tan       = math.tan
local math_rad       = math.rad
local string_format  = string.format
local table_clear    = table.clear
local table_clone    = table.clone
local Vector2_new    = Vector2.new
local Vector3_new    = Vector3.new
local Color3_fromRGB = Color3.fromRGB
local Drawing_new    = Drawing.new

local cachedLocalPlayer = Players.LocalPlayer
local function getLocalPlayer()
	if not cachedLocalPlayer then
		cachedLocalPlayer = Players.LocalPlayer
	end
	return cachedLocalPlayer
end

local COLOR_OUTLINE         = Color3_fromRGB(0, 0, 0)
local COLOR_HEALTH_TRACK    = Color3_fromRGB(15, 15, 15)
local DEFAULT_RIG_BBOX_SIZE = Vector3_new(4, 5.5, 2)
local RADAR_RADIUS_FACTOR   = 0.48
local RADAR_MIN_RADIUS      = 90
local RADAR_MAX_RADIUS      = 320
local ARROW_LENGTH          = 13
local ARROW_HALF_WIDTH      = 6

local ZINDEX_BACK   = 1
local ZINDEX_MAIN   = 2
local ZINDEX_LABELS = 3

local ROOT_PART_NAMES = {
	"HumanoidRootPart",
	"Root",
	"UpperTorso",
	"Torso",
	"Head",
}

local STANDARD_RIG_PARTS = {
	Head             = true,
	Torso            = true,
	UpperTorso       = true,
	LowerTorso       = true,
	HumanoidRootPart = true,
}

local DEFAULT_FONT = (function()
	local ok, fonts = pcall(function() return Drawing.Fonts end)
	if ok and type(fonts) == "table" then
		return fonts.Plex or fonts.UI or 2
	end
	return 2
end)()

local DEFAULT_LOD = {
	MaxDistance        = 500,
	NearDistance       = 100,
	MediumDistance     = 250,
	OcclusionEnabled   = true,
	OcclusionFrequency = 4,
}

local DEFAULT_FLAGS = {
	Near   = { Box = true, Tracer = true, Skeleton = true,  Health = true,  Label = true,  Box3D = false },
	Medium = { Box = true, Tracer = true, Skeleton = false, Health = true,  Label = true,  Box3D = false },
	Far    = { Box = true, Tracer = true, Skeleton = false, Health = false, Label = false, Box3D = false },
}

local DEFAULT_SKELETON_MAPS = {
	R15 = {
		{ "Head", "UpperTorso" }, { "UpperTorso", "LowerTorso" },
		{ "UpperTorso", "LeftUpperArm" },  { "LeftUpperArm", "LeftLowerArm" },   { "LeftLowerArm", "LeftHand" },
		{ "UpperTorso", "RightUpperArm" }, { "RightUpperArm", "RightLowerArm" }, { "RightLowerArm", "RightHand" },
		{ "LowerTorso", "LeftUpperLeg" },  { "LeftUpperLeg", "LeftLowerLeg" },   { "LeftLowerLeg", "LeftFoot" },
		{ "LowerTorso", "RightUpperLeg" }, { "RightUpperLeg", "RightLowerLeg" }, { "RightLowerLeg", "RightFoot" },
	},
	R6 = {
		{ "Head", "Torso" },
		{ "Torso", "Left Arm" }, { "Torso", "Right Arm" },
		{ "Torso", "Left Leg" }, { "Torso", "Right Leg" },
	},
}

local DEFAULT_OPTIONS = {
	Enabled              = true,
	Color                = Color3_fromRGB(255, 50, 50),
	Box3DColor           = Color3_fromRGB(255, 50, 50),
	HealthColor          = Color3_fromRGB(9, 255, 0),
	EmptyColor           = Color3_fromRGB(255, 0, 0),
	SkeletonColor        = Color3_fromRGB(255, 157, 0),
	TextColor            = Color3_fromRGB(255, 255, 255),
	TextSize             = 16,
	ShowDistance         = false,
	UseOffscreenPoint    = true,
	FilterLocalCharacter = true,
	AutoUntrackMissing   = true,

	LOD          = DEFAULT_LOD,
	Flags        = DEFAULT_FLAGS,
	SkeletonMaps = DEFAULT_SKELETON_MAPS,

	CanDraw                    = nil,
	TracerOrigin               = nil,
	MaxInitPerFrame            = 10,
	MaxOcclusionChecksPerFrame = 15,
	TracerOnOffscreen          = false,

	TextResolver = function(model)
		return model.Name
	end,
}

local function cloneDeep(src, seen)
	if type(src) ~= "table" then return src end
	if seen and seen[src] then return seen[src] end
	seen = seen or {}
	local copy = table_clone(src)
	seen[src] = copy
	for k, v in pairs(copy) do
		if type(v) == "table" then
			copy[k] = cloneDeep(v, seen)
		end
	end
	return copy
end

local function mergeDeep(dst, src)
	for k, v in pairs(src) do
		if type(v) == "table" and type(dst[k]) == "table" then
			mergeDeep(dst[k], v)
		else
			dst[k] = v
		end
	end
	return dst
end

local function resolveCharacterRoot(model)
	if not model or not model.Parent then return nil end
	local primary = model.PrimaryPart
	if primary and primary.Parent ~= nil and primary:IsA("BasePart") then
		return primary
	end
	for i = 1, #ROOT_PART_NAMES do
		local part = model:FindFirstChild(ROOT_PART_NAMES[i])
		if part and part:IsA("BasePart") then
			return part
		end
	end
	return model:FindFirstChildWhichIsA("BasePart", true)
end

local function computeUnextendedBBoxSize(model, root)
	for name in pairs(STANDARD_RIG_PARTS) do
		local p = model:FindFirstChild(name)
		if p and p:IsA("BasePart") then
			return DEFAULT_RIG_BBOX_SIZE
		end
	end

	local limbData = globalEnv.limbExtenderData
	local blocked  = limbData and limbData.limbBlocked

	if not blocked then
		local okBB, _, bbSize = pcall(model.GetBoundingBox, model)
		if okBB and bbSize and bbSize.Magnitude > 0.1 and bbSize.Magnitude < 60 then
			return bbSize
		end
		return DEFAULT_RIG_BBOX_SIZE
	end

	local hasBlockedPart = false
	local descs = model:GetDescendants()
	for i = 1, #descs do
		if blocked[descs[i]] then
			hasBlockedPart = true
			break
		end
	end

	if not hasBlockedPart then
		local okBB, _, bbSize = pcall(model.GetBoundingBox, model)
		if okBB and bbSize and bbSize.Magnitude > 0.1 and bbSize.Magnitude < 60 then
			return bbSize
		end
		return DEFAULT_RIG_BBOX_SIZE
	end

	local basisCF = root and root.CFrame or model:GetPivot()
	if not basisCF or type(basisCF.PointToObjectSpace) ~= "function" then
		return DEFAULT_RIG_BBOX_SIZE
	end

	local minX, minY, minZ =  math_huge,  math_huge,  math_huge
	local maxX, maxY, maxZ = -math_huge, -math_huge, -math_huge
	local count = 0

	for i = 1, #descs do
		local part = descs[i]
		if part:IsA("BasePart")
			and not part:FindFirstAncestorWhichIsA("Accoutrement")
			and not part:FindFirstAncestorWhichIsA("Tool") then
			local entry = blocked[part]
			local sz    = (entry and entry.OriginalSize) or part.Size
			local rel   = basisCF:PointToObjectSpace(part.Position)
			local hx, hy, hz = sz.X * 0.5, sz.Y * 0.5, sz.Z * 0.5
			if rel.X - hx < minX then minX = rel.X - hx end
			if rel.Y - hy < minY then minY = rel.Y - hy end
			if rel.Z - hz < minZ then minZ = rel.Z - hz end
			if rel.X + hx > maxX then maxX = rel.X + hx end
			if rel.Y + hy > maxY then maxY = rel.Y + hy end
			if rel.Z + hz > maxZ then maxZ = rel.Z + hz end
			count = count + 1
		end
	end

	if count > 0 then
		local computed = Vector3_new(
			math_clamp(maxX - minX, 0.5, 40),
			math_clamp(maxY - minY, 0.5, 40),
			math_clamp(maxZ - minZ, 0.5, 40)
		)
		if computed.Magnitude > 0.1 and computed.Magnitude < 60 then
			return computed
		end
	end

	return DEFAULT_RIG_BBOX_SIZE
end

local supportsTriangle = true
local supportsSquare   = true

local BUCKET_BASE_TYPE = {
	Line         = "Line",
	HealthBg     = "Line",
	HealthFill   = "Line",
	Text         = "Text",
	BoxOutline   = "Square",
	BoxInline    = "Square",
	Triangle     = "Triangle",
	ArrowOutline = "Triangle",
}

local function setZIndexSafe(obj, z)
	pcall(function() obj.ZIndex = z end)
end

local function createDrawingPrimitive(bucketKind)
	local rawType = BUCKET_BASE_TYPE[bucketKind] or bucketKind
	if rawType == "Triangle" and not supportsTriangle then
		return nil
	end
	if rawType == "Square" and not supportsSquare then
		return nil
	end

	local ok, obj = pcall(Drawing_new, rawType)
	if not ok or not obj then
		if rawType == "Triangle" then
			supportsTriangle = false
		elseif rawType == "Square" then
			supportsSquare = false
		end
		return nil
	end

	if bucketKind == "Text" then
		obj.Center  = true
		obj.Outline = true
		pcall(function() obj.Font = DEFAULT_FONT end)
		setZIndexSafe(obj, ZINDEX_LABELS)
	elseif bucketKind == "Line" then
		obj.Thickness = 1
		setZIndexSafe(obj, ZINDEX_MAIN)
	elseif bucketKind == "HealthBg" then
		obj.Thickness = 3
		obj.Color     = COLOR_HEALTH_TRACK
		setZIndexSafe(obj, ZINDEX_BACK)
	elseif bucketKind == "HealthFill" then
		obj.Thickness = 1
		setZIndexSafe(obj, ZINDEX_MAIN)
	elseif bucketKind == "BoxOutline" then
		obj.Filled    = false
		obj.Thickness = 3
		obj.Color     = COLOR_OUTLINE
		setZIndexSafe(obj, ZINDEX_BACK)
	elseif bucketKind == "BoxInline" then
		obj.Filled    = false
		obj.Thickness = 1
		setZIndexSafe(obj, ZINDEX_MAIN)
	elseif bucketKind == "Triangle" then
		obj.Filled    = true
		obj.Thickness = 1
		setZIndexSafe(obj, ZINDEX_MAIN)
	elseif bucketKind == "ArrowOutline" then
		obj.Filled    = false
		obj.Thickness = 2
		obj.Color     = COLOR_OUTLINE
		setZIndexSafe(obj, ZINDEX_BACK)
	end

	return obj
end

local function destroyDrawingObject(obj)
	if not obj then return end
	local ok = pcall(function() obj:Remove() end)
	if not ok then
		pcall(function() obj:Destroy() end)
	end
end

local function newPool()
	local self = { Objects = {} }

	function self:GetDrawingObject(kind)
		local bucket = self.Objects[kind]
		if not bucket then
			bucket = { Objects = {}, Counter = 1, PrevHighWater = 0 }
			self.Objects[kind] = bucket
		end

		local idx = bucket.Counter
		local obj = bucket.Objects[idx]
		if not obj then
			obj = createDrawingPrimitive(kind)
			if not obj then return nil end
			bucket.Objects[idx] = obj
		end

		bucket.Counter = idx + 1
		return obj
	end

	function self:BeginFrame()
		for _, bucket in pairs(self.Objects) do
			bucket.PrevHighWater = bucket.Counter - 1
			bucket.Counter = 1
		end
	end

	function self:EndFrame()
		for _, bucket in pairs(self.Objects) do
			local used = bucket.Counter - 1
			local prev = bucket.PrevHighWater
			local objs = bucket.Objects
			for i = used + 1, prev do
				local obj = objs[i]
				if obj then
					obj.Visible = false
				end
			end
		end
	end

	function self:Reset()
		for _, bucket in pairs(self.Objects) do
			bucket.Counter = 1
			bucket.PrevHighWater = 0
			local objs = bucket.Objects
			for i = 1, #objs do
				local obj = objs[i]
				if obj then
					obj.Visible = false
				end
			end
		end
	end

	function self:Destroy()
		for _, bucket in pairs(self.Objects) do
			local objs = bucket.Objects
			for i = 1, #objs do
				destroyDrawingObject(objs[i])
			end
			table_clear(objs)
		end
		table_clear(self.Objects)
	end

	return self
end

local function buildBonesFromMap(model, map)
	local bones = {}
	if not map then return bones end
	for i = 1, #map do
		local pair = map[i]
		local a = model:FindFirstChild(pair[1], true)
		local b = model:FindFirstChild(pair[2], true)
		if a and b and a:IsA("BasePart") and b:IsA("BasePart") then
			bones[#bones + 1] = { a, b }
		end
	end
	return bones
end

local function resolveBonesForModel(model, hum, maps)
	if not maps then return {} end
	if hum and maps[hum.RigType.Name] then
		return buildBonesFromMap(model, maps[hum.RigType.Name])
	end
	local bones = buildBonesFromMap(model, maps.R15)
	if #bones == 0 then
		bones = buildBonesFromMap(model, maps.R6)
	end
	return bones
end

local scratchWorld   = { false, false, false, false, false, false, false, false }
local scratchCorners = { false, false, false, false, false, false, false, false }
local scratchValid   = { false, false, false, false, false, false, false, false }

local SIXSEVENESP = {}
SIXSEVENESP.__index = SIXSEVENESP

function SIXSEVENESP.IsCharacterModel(model)
	if typeof(model) ~= "Instance" or not model:IsA("Model") then
		return false
	end
	return resolveCharacterRoot(model) ~= nil
end

function SIXSEVENESP.new(config)
	local self = setmetatable({}, SIXSEVENESP)

	self.Config = cloneDeep(DEFAULT_OPTIONS)
	if type(config) == "table" then
		mergeDeep(self.Config, config)
	end

	self.Enabled          = self.Config.Enabled ~= false
	self._tracked         = {}
	self._meta            = {}
	self._toUntrack       = {}
	self._camCache        = nil
	self._customLocalChar = nil
	self._pool            = newPool()
	self._connections     = {}
	self._running         = false
	self._destroyed       = false
	self._frameCount      = 0

	self._frameCam          = nil
	self._frameCamCF        = nil
	self._frameCamPos       = nil
	self._frameVP           = nil
	self._frameCenter       = nil
	self._frameFocalLen     = nil
	self._frameTracerOrigin = nil
	self._frameMousePos     = nil

	self._initDoneThisFrame      = 0
	self._occlusionDoneThisFrame = 0

	return self
end

function SIXSEVENESP:IsRunning()
	return self._running and not self._destroyed
end

function SIXSEVENESP:SetLocalCharacter(model)
	self._customLocalChar = model
end

function SIXSEVENESP:GetLocalCharacter()
	local custom = self._customLocalChar
	if custom and custom.Parent then
		return custom
	end
	local lp = getLocalPlayer()
	return lp and lp.Character or nil
end

function SIXSEVENESP:SetOptions(options)
	if self._destroyed or type(options) ~= "table" then return end
	local wasEnabled = self.Enabled
	mergeDeep(self.Config, options)
	self.Enabled = self.Config.Enabled ~= false
	if wasEnabled and not self.Enabled then
		self._pool:Reset()
	end
end

function SIXSEVENESP:Set(key, value)
	if self._destroyed or type(key) ~= "string" then return end
	if type(value) == "table" and type(self.Config[key]) == "table" then
		mergeDeep(self.Config[key], value)
	else
		self.Config[key] = value
	end
	if key == "Enabled" then
		local wasEnabled = self.Enabled
		self.Enabled = self.Config.Enabled ~= false
		if wasEnabled and not self.Enabled then
			self._pool:Reset()
		end
	end
end

function SIXSEVENESP:Get(key)
	local val = self.Config[key]
	return type(val) == "table" and cloneDeep(val) or val
end

function SIXSEVENESP:GetCamera()
	local cam = self._frameCam or self._camCache
	if not cam or not cam.Parent then
		cam = Workspace.CurrentCamera
		self._camCache = cam
	end
	return cam
end

function SIXSEVENESP:FlushCache()
	self._camCache = Workspace.CurrentCamera
end

function SIXSEVENESP:GetObject(kind)
	return self._pool:GetDrawingObject(kind)
end

function SIXSEVENESP:GetMousePosition()
	local cached = self._frameMousePos
	if not cached then
		cached = UserInputService:GetMouseLocation()
		self._frameMousePos = cached
	end
	return cached
end

function SIXSEVENESP:Track(model)
	if self._destroyed then
		return false, "ESP instance is destroyed"
	end
	if typeof(model) ~= "Instance" or not model:IsA("Model") or not model.Parent or not model:IsDescendantOf(Workspace) then
		return false, "Model is not in Workspace"
	end
	if not self.IsCharacterModel(model) then
		return false, "Model is not a valid character rig"
	end
	self._tracked[model] = true
	return true
end

function SIXSEVENESP:Untrack(model)
	local meta = self._meta[model]
	if meta then
		if meta._ancestryConn then
			meta._ancestryConn:Disconnect()
			meta._ancestryConn = nil
		end
		if meta._destroyingConn then
			meta._destroyingConn:Disconnect()
			meta._destroyingConn = nil
		end
	end
	self._tracked[model] = nil
	self._meta[model]    = nil
end

function SIXSEVENESP:ClearCharacters()
	for _, meta in pairs(self._meta) do
		if meta._ancestryConn then
			meta._ancestryConn:Disconnect()
		end
		if meta._destroyingConn then
			meta._destroyingConn:Disconnect()
		end
	end
	table_clear(self._tracked)
	table_clear(self._meta)
end

function SIXSEVENESP:SetCharacters(list)
	if self._destroyed then return end
	self:ClearCharacters()
	if not list then return end
	for i = 1, #list do
		self:Track(list[i])
	end
end

function SIXSEVENESP:GetMeta(model)
	local meta = self._meta[model]
	if meta then
		return meta
	end

	local root = resolveCharacterRoot(model)
	if not root then
		return nil
	end

	local hum   = model:FindFirstChildOfClass("Humanoid")
	local bones = resolveBonesForModel(model, hum, self.Config.SkeletonMaps)
	local freq  = math_max(1, self.Config.LOD.OcclusionFrequency or 4)

	local staticBBoxSize = hum and DEFAULT_RIG_BBOX_SIZE or computeUnextendedBBoxSize(model, root)

	meta = {
		hum               = hum,
		humCheckFrame     = 0,
		bones             = bones,
		boneRetryFrame    = 0,
		boneRetries       = 0,
		root              = root,
		rootPos           = nil,
		staticBBoxSize    = staticBBoxSize,
		bboxCF            = nil,
		bboxSize          = DEFAULT_RIG_BBOX_SIZE,
		bboxFrame         = -1,
		boxPtsFrame       = -1,
		boxPtsValid       = false,
		pts               = { false, false, false, false },
		occluded          = false,
		occludeAt         = -freq + math_random(0, freq - 1),
		ignoreList        = { model, nil },
		_lastIgnoredLocal = false,
		opts = {
			Color         = false,
			Box3DColor    = false,
			HealthColor   = false,
			EmptyColor    = false,
			SkeletonColor = false,
			TextColor     = false,
			Size          = 0,
			Text          = nil,
			TracerOrigin  = nil,
			Pivot         = nil,
			DistStuds     = 0,
		},
		pivot = Vector3_new(),
	}

	self._meta[model] = meta

	meta._ancestryConn = model.AncestryChanged:Connect(function()
		if self.Config.AutoUntrackMissing and (model.Parent == nil or not model:IsDescendantOf(Workspace)) then
			self:Untrack(model)
		end
	end)
	if model.Destroying then
		meta._destroyingConn = model.Destroying:Connect(function()
			if self.Config.AutoUntrackMissing then
				self:Untrack(model)
			end
		end)
	end

	return meta
end

function SIXSEVENESP:_computeScreenDirection(pos)
	local camCF  = self._frameCamCF
	local center = self._frameCenter
	if not camCF then
		local cam = self:GetCamera()
		if not cam then return nil, nil end
		camCF  = cam.CFrame
		center = cam.ViewportSize * 0.5
	end

	local vec  = pos - camCF.Position
	local dx   = vec.X * camCF.RightVector.X + vec.Y * camCF.RightVector.Y + vec.Z * camCF.RightVector.Z
	local dy   = vec.X * camCF.UpVector.X    + vec.Y * camCF.UpVector.Y    + vec.Z * camCF.UpVector.Z
	local flat = Vector2_new(dx, -dy)
	if flat.Magnitude == 0 then
		return center, Vector2_new(0, -1)
	end

	return center, flat.Unit
end

function SIXSEVENESP:GetOffscreenPoint(pos, inset)
	local center, flat = self:_computeScreenDirection(pos)
	if not center then return nil, nil end

	local pad  = inset or 0
	local maxX = math_max(1, center.X - pad)
	local maxY = math_max(1, center.Y - pad)
	local sx   = flat.X ~= 0 and math_abs(maxX / flat.X) or math_huge
	local sy   = flat.Y ~= 0 and math_abs(maxY / flat.Y) or math_huge
	return center + flat * math_min(sx, sy), flat
end

function SIXSEVENESP:ToScreenPoint(pos, allowOffscreen)
	local cam = self:GetCamera()
	if not cam then return nil, false end

	if typeof(pos) == "CFrame" then
		pos = pos.Position
	end

	local p, onScreen = cam:WorldToViewportPoint(pos)
	if not onScreen and allowOffscreen and self.Config.UseOffscreenPoint then
		local edge = self:GetOffscreenPoint(pos, 0)
		if edge then
			return edge, false
		end
	end

	return Vector2_new(p.X, p.Y), onScreen
end

function SIXSEVENESP:GetModelBBox(model, meta)
	local frame = self._frameCount
	if meta.bboxFrame == frame then
		return meta.bboxCF, meta.bboxSize
	end

	local root   = (meta.root and meta.root.Parent and meta.root) or resolveCharacterRoot(model)
	local cframe = root and root.CFrame or model:GetPivot()
	local size   = meta.staticBBoxSize or DEFAULT_RIG_BBOX_SIZE

	meta.bboxCF    = cframe
	meta.bboxSize  = size
	meta.bboxFrame = frame
	return cframe, size
end

function SIXSEVENESP:Get2DBoxPoints(model, meta, rootScreenPos, rootOnScreen)
	local frame = self._frameCount
	if meta.boxPtsFrame == frame then
		return meta.boxPtsValid and meta.pts or nil
	end
	meta.boxPtsFrame = frame

	local cam = self._frameCam or self:GetCamera()
	if not cam then
		meta.boxPtsValid = false
		return nil
	end

	local cframe, size = self:GetModelBBox(model, meta)
	local cfPos = cframe.Position

	local pos, onScreen
	if rootScreenPos ~= nil and meta.rootPos == cfPos then
		pos, onScreen = rootScreenPos, rootOnScreen
	else
		pos, onScreen = cam:WorldToViewportPoint(cfPos)
	end

	if not onScreen or pos.Z <= 0 then
		meta.boxPtsValid = false
		return nil
	end

	local upOffset = cframe.UpVector * (size.Y * 0.5)
	local topRaw   = cam:WorldToViewportPoint(cfPos + upOffset)
	local botRaw   = cam:WorldToViewportPoint(cfPos - upOffset)

	if topRaw.Z <= 0 or botRaw.Z <= 0 then
		meta.boxPtsValid = false
		return nil
	end

	local height   = math_abs(topRaw.Y - botRaw.Y)
	local focalLen = self._frameFocalLen
	if focalLen and pos.Z > 0.1 then
		local minProjH = (size.X * 0.5) * focalLen / pos.Z
		if height < minProjH then
			height = minProjH
		end
	end

	local cx     = (topRaw.X + botRaw.X) * 0.5
	local cy     = (topRaw.Y + botRaw.Y) * 0.5
	local hw, hh = height * 0.325, height * 0.5
	local x1 = math_floor(cx - hw)
	local y1 = math_floor(cy - hh)
	local x2 = math_max(x1 + 2, math_floor(cx + hw))
	local y2 = math_max(y1 + 2, math_floor(cy + hh))

	local pts = meta.pts
	pts[1] = Vector2_new(x1, y1)
	pts[2] = Vector2_new(x2, y1)
	pts[3] = Vector2_new(x1, y2)
	pts[4] = Vector2_new(x2, y2)

	meta.boxPtsValid = true
	return pts
end

function SIXSEVENESP:Get3DBoxCorners(model, meta)
	local cam = self._frameCam or self:GetCamera()
	if not cam then return nil end

	local cframe, size = self:GetModelBBox(model, meta)
	local center = cframe.Position
	local hx     = cframe.XVector * (size.X * 0.5)
	local hy     = cframe.YVector * (size.Y * 0.5)
	local hz     = cframe.ZVector * (size.Z * 0.5)

	local nx = center - hx
	local px = center + hx

	local world = scratchWorld
	world[1] = nx - hy - hz
	world[2] = nx + hy - hz
	world[3] = nx + hy + hz
	world[4] = nx - hy + hz
	world[5] = px - hy - hz
	world[6] = px + hy - hz
	world[7] = px + hy + hz
	world[8] = px - hy + hz

	local corners    = scratchCorners
	local valid      = scratchValid
	local anyVisible = false

	for i = 1, 8 do
		local s, onScreen = cam:WorldToViewportPoint(world[i])
		local ok = onScreen and s.Z > 0
		corners[i] = Vector2_new(s.X, s.Y)
		valid[i]   = ok
		if ok then anyVisible = true end
	end

	if not anyVisible then return nil end
	return corners, valid
end

function SIXSEVENESP:IsObstructedThrottled(pivot, model, localChar, meta, frame)
	if self.Config.LOD.OcclusionEnabled == false then
		meta.occluded = false
		return false
	end

	local freq = self.Config.LOD.OcclusionFrequency
	if frame - meta.occludeAt < freq then
		return meta.occluded
	end

	if self._occlusionDoneThisFrame >= self.Config.MaxOcclusionChecksPerFrame then
		return meta.occluded
	end

	meta.occludeAt = frame
	self._occlusionDoneThisFrame = self._occlusionDoneThisFrame + 1

	local camPos = self._frameCamPos
	if not camPos then
		local cam = self:GetCamera()
		if not cam then
			meta.occluded = false
			return false
		end
		camPos = cam.CFrame.Position
	end

	local dir = pivot - camPos
	if dir:Dot(dir) < 0.000001 then
		meta.occluded = false
		return false
	end

	local rp = meta.rayParams
	if not rp then
		rp = RaycastParams.new()
		rp.FilterType  = Enum.RaycastFilterType.Exclude
		rp.IgnoreWater = true
		meta.rayParams = rp
		meta._lastIgnoredLocal = nil
	end

	if meta._lastIgnoredLocal ~= localChar then
		meta._lastIgnoredLocal = localChar
		local ignoreList = meta.ignoreList
		if localChar then
			ignoreList[1] = localChar
			ignoreList[2] = model
		else
			ignoreList[1] = model
			ignoreList[2] = nil
		end
		rp.FilterDescendantsInstances = ignoreList
	end

	local result = Workspace:Raycast(camPos, dir, rp)

	local solid = false
	if result and result.Instance then
		local hit      = result.Instance
		local limbData = globalEnv.limbExtenderData
		local blocked  = limbData and limbData.limbBlocked
		if not (blocked and blocked[hit]) then
			solid = hit:IsA("BasePart") and hit.Transparency < 0.7
		end
	end

	meta.occluded = solid
	return solid
end

function SIXSEVENESP:DrawOffscreenArrow(pivot, opts)
	local center, dir = self:_computeScreenDirection(pivot)
	if not center or not dir then return end

	local radius = math_clamp(math_min(center.X, center.Y) * RADAR_RADIUS_FACTOR, RADAR_MIN_RADIUS, RADAR_MAX_RADIUS)
	local tip    = center + dir * radius
	local color  = opts.Color or self.Config.Color
	local base   = tip - dir * ARROW_LENGTH
	local perp   = Vector2_new(-dir.Y * ARROW_HALF_WIDTH, dir.X * ARROW_HALF_WIDTH)
	local ptB    = base + perp
	local ptC    = base - perp

	local outline = self:GetObject("ArrowOutline")
	local tri     = self:GetObject("Triangle")
	if tri then
		if outline then
			outline.PointA  = tip
			outline.PointB  = ptB
			outline.PointC  = ptC
			outline.Visible = true
		end
		tri.PointA  = tip
		tri.PointB  = ptB
		tri.PointC  = ptC
		tri.Color   = color
		tri.Visible = true
	else
		local l1 = self:GetObject("Line")
		local l2 = self:GetObject("Line")
		if l1 and l2 then
			l1.From, l1.To, l1.Color, l1.Visible = tip, ptB, color, true
			l2.From, l2.To, l2.Color, l2.Visible = tip, ptC, color, true
		end
	end
end

function SIXSEVENESP:Draw2DBox(pts, opts)
	local color          = opts.Color or self.Config.Color
	local tl, tr, bl, br = pts[1], pts[2], pts[3], pts[4]

	local boxOutline = self:GetObject("BoxOutline")
	local boxInline  = self:GetObject("BoxInline")
	if boxInline then
		local boxSize = Vector2_new(tr.X - tl.X, bl.Y - tl.Y)
		if boxOutline then
			boxOutline.Position = tl
			boxOutline.Size     = boxSize
			boxOutline.Visible  = true
		end
		boxInline.Position = tl
		boxInline.Size     = boxSize
		boxInline.Color    = color
		boxInline.Visible  = true
		return
	end

	local top = self:GetObject("Line")
	if not top then return end
	top.Color, top.From, top.To, top.Visible = color, tl, tr, true

	local bot = self:GetObject("Line")
	if bot then bot.Color, bot.From, bot.To, bot.Visible = color, bl, br, true end

	local lft = self:GetObject("Line")
	if lft then lft.Color, lft.From, lft.To, lft.Visible = color, tl, bl, true end

	local rgt = self:GetObject("Line")
	if rgt then rgt.Color, rgt.From, rgt.To, rgt.Visible = color, tr, br, true end
end

function SIXSEVENESP:Draw3DBox(corners, valid, opts)
	local color = opts.Box3DColor or opts.Color or self.Config.Box3DColor

	for i = 1, 4 do
		local iNext     = i == 4 and 1 or i + 1
		local iBack     = i + 4
		local iBackNext = iNext + 4

		if valid[i] and valid[iNext] then
			local line1 = self:GetObject("Line")
			if line1 then
				line1.From    = corners[i]
				line1.To      = corners[iNext]
				line1.Color   = color
				line1.Visible = true
			end
		end

		if valid[i] and valid[iBack] then
			local line2 = self:GetObject("Line")
			if line2 then
				line2.From    = corners[i]
				line2.To      = corners[iBack]
				line2.Color   = color
				line2.Visible = true
			end
		end

		if valid[iBack] and valid[iBackNext] then
			local line3 = self:GetObject("Line")
			if line3 then
				line3.From    = corners[iBack]
				line3.To      = corners[iBackNext]
				line3.Color   = color
				line3.Visible = true
			end
		end
	end
end

function SIXSEVENESP:_resolveTracerOrigin(tracerOrigin)
	if tracerOrigin == nil or tracerOrigin == "Bottom" then
		if self._frameTracerOrigin then return self._frameTracerOrigin end
		local cam = self:GetCamera()
		if not cam then return nil end
		local vp = cam.ViewportSize
		return Vector2_new(vp.X * 0.5, vp.Y - 10)
	elseif tracerOrigin == "Center" then
		if self._frameCenter then return self._frameCenter end
		local cam = self:GetCamera()
		return cam and (cam.ViewportSize * 0.5) or nil
	elseif tracerOrigin == "Mouse" then
		return self:GetMousePosition()
	elseif tracerOrigin == "Top" then
		local vp = self._frameVP
		if not vp then
			local cam = self:GetCamera()
			if not cam then return nil end
			vp = cam.ViewportSize
		end
		return Vector2_new(vp.X * 0.5, 10)
	elseif type(tracerOrigin) == "function" then
		return tracerOrigin()
	end
	return tracerOrigin
end

function SIXSEVENESP:DrawTracer(pts, opts)
	local target
	if pts then
		target = Vector2_new(math_floor((pts[3].X + pts[4].X) * 0.5), pts[3].Y)
	elseif self.Config.TracerOnOffscreen then
		local sp = self:ToScreenPoint(opts.Pivot, true)
		if not sp then return end
		target = sp
	else
		return
	end

	local origin = self:_resolveTracerOrigin(opts.TracerOrigin)
	if not origin then return end

	local l = self:GetObject("Line")
	if not l then return end
	l.Color   = opts.Color or self.Config.Color
	l.From    = origin
	l.To      = target
	l.Visible = true
end

function SIXSEVENESP:DrawSkeleton(model, opts, meta)
	local cam = self._frameCam or self:GetCamera()
	if not cam then return end

	local bones      = meta.bones
	local staleBones = #bones == 0
	if not staleBones then
		for i = 1, #bones do
			local pair = bones[i]
			if not pair[1].Parent or not pair[2].Parent then
				staleBones = true
				break
			end
		end
	end

	if staleBones and meta.boneRetries < 6 and (self._frameCount - meta.boneRetryFrame) >= 30 then
		meta.boneRetryFrame = self._frameCount
		meta.boneRetries    = meta.boneRetries + 1
		bones = resolveBonesForModel(model, meta.hum, self.Config.SkeletonMaps)
		meta.bones = bones
	end

	local color = opts.SkeletonColor or opts.Color or self.Config.SkeletonColor
	for i = 1, #bones do
		local pair         = bones[i]
		local partA, partB = pair[1], pair[2]
		if partA.Parent and partB.Parent then
			local pA, okA = cam:WorldToViewportPoint(partA.Position)
			local pB, okB = cam:WorldToViewportPoint(partB.Position)
			if pA.Z > 0 and pB.Z > 0 and (okA or okB) then
				local line = self:GetObject("Line")
				if line then
					line.From    = Vector2_new(pA.X, pA.Y)
					line.To      = Vector2_new(pB.X, pB.Y)
					line.Color   = color
					line.Visible = true
				end
			end
		end
	end
end

function SIXSEVENESP:DrawHealth(pts, opts, meta)
	local hum = meta.hum
	if not hum or not hum.Parent or hum.MaxHealth <= 0 then return end

	local tl, bl = pts[1], pts[3]
	local wY = bl.Y - tl.Y
	if wY <= 0 then return end

	local xPos = tl.X - 5
	local pct  = math_clamp(hum.Health / hum.MaxHealth, 0, 1)

	local bg = self:GetObject("HealthBg")
	if bg then
		bg.From    = Vector2_new(xPos, tl.Y - 1)
		bg.To      = Vector2_new(xPos, bl.Y + 1)
		bg.Visible = true
	end

	if pct > 0 then
		local bar = self:GetObject("HealthFill")
		if bar then
			local fullColor  = opts.HealthColor or self.Config.HealthColor
			local emptyColor = opts.EmptyColor or self.Config.EmptyColor
			local barColor   = (emptyColor and fullColor and type(emptyColor.Lerp) == "function")
				and emptyColor:Lerp(fullColor, pct)
				or fullColor
			local tipY = math_floor(bl.Y - wY * pct)
			bar.From    = Vector2_new(xPos, tipY)
			bar.To      = Vector2_new(xPos, bl.Y)
			bar.Color   = barColor
			bar.Visible = true
		end
	end
end

function SIXSEVENESP:DrawLabel(model, pts, opts, meta)
	local t = self:GetObject("Text")
	if not t then return end

	local size    = opts.Size or self.Config.TextSize
	local tl, tr  = pts[1], pts[2]
	local cx      = math_floor((tl.X + tr.X) * 0.5)
	local anchorY = math_floor(tl.Y - size - 3)

	local labelText = opts.Text
	if not labelText then
		local resolver = self.Config.TextResolver
		labelText = (resolver and resolver(model, meta)) or model.Name or "?"
	end

	if self.Config.ShowDistance and opts.DistStuds then
		labelText = string_format("%s [%dst]", labelText, opts.DistStuds)
	end

	t.Text     = labelText
	t.Color    = opts.TextColor or self.Config.TextColor
	t.Size     = size
	t.Position = Vector2_new(cx, anchorY)
	t.Visible  = true
end

function SIXSEVENESP:DrawModel(model, flags, opts, meta, rootScreenPos, rootOnScreen)
	local pts = self:Get2DBoxPoints(model, meta, rootScreenPos, rootOnScreen)

	if flags.Box and pts then
		self:Draw2DBox(pts, opts)
	end

	if flags.Box3D then
		local corners, valid = self:Get3DBoxCorners(model, meta)
		if corners then
			self:Draw3DBox(corners, valid, opts)
		end
	end

	if flags.Tracer then
		self:DrawTracer(pts, opts)
	end

	if not pts then
		if self.Config.UseOffscreenPoint then
			self:DrawOffscreenArrow(opts.Pivot, opts)
		end
		return
	end

	if flags.Skeleton then
		self:DrawSkeleton(model, opts, meta)
	end

	if flags.Health then
		self:DrawHealth(pts, opts, meta)
	end

	if flags.Label then
		self:DrawLabel(model, pts, opts, meta)
	end
end

function SIXSEVENESP:GetLODFlags(distSq, nearDistSq, mediumDistSq)
	local flags = self.Config.Flags
	if distSq <= nearDistSq then
		return flags.Near
	elseif distSq <= mediumDistSq then
		return flags.Medium
	else
		return flags.Far
	end
end

function SIXSEVENESP:RenderStep()
	local frame = self._frameCount + 1
	self._frameCount = frame

	self._pool:BeginFrame()

	self._initDoneThisFrame      = 0
	self._occlusionDoneThisFrame = 0
	self._frameMousePos          = nil

	local cam = Workspace.CurrentCamera
	self._camCache = cam
	if not cam then
		self._frameCam = nil
		self._pool:EndFrame()
		return
	end

	local camCF  = cam.CFrame
	local camPos = camCF.Position
	local vp     = cam.ViewportSize
	local fov    = cam.FieldOfView or 70
	local halfTan = math_tan(math_rad(math_clamp(fov, 1, 179) * 0.5))

	self._frameCam          = cam
	self._frameCamCF        = camCF
	self._frameCamPos       = camPos
	self._frameVP           = vp
	self._frameCenter       = vp * 0.5
	self._frameFocalLen     = halfTan > 0 and ((vp.Y * 0.5) / halfTan) or nil
	self._frameTracerOrigin = Vector2_new(math_floor(vp.X * 0.5), math_floor(vp.Y - 10))

	local cfg          = self.Config
	local localChar    = self:GetLocalCharacter()
	local filterLocal  = cfg.FilterLocalCharacter
	local autoUntrack  = cfg.AutoUntrackMissing
	local maxInit      = cfg.MaxInitPerFrame
	local canDrawFn    = cfg.CanDraw
	local useOffscreen = cfg.UseOffscreenPoint
	local offTracer    = cfg.TracerOnOffscreen
	local showDist     = cfg.ShowDistance

	local lod          = cfg.LOD
	local maxDistSq    = lod.MaxDistance    * lod.MaxDistance
	local nearDistSq   = lod.NearDistance   * lod.NearDistance
	local mediumDistSq = lod.MediumDistance * lod.MediumDistance

	local toUntrack = self._toUntrack
	local untrackN  = 0

	for model in pairs(self._tracked) do
		if not model or model.Parent == nil or not model:IsDescendantOf(Workspace) then
			if autoUntrack then
				untrackN = untrackN + 1
				toUntrack[untrackN] = model
			end
		elseif not (filterLocal and model == localChar) then
			local meta = self._meta[model]
			if not meta then
				if self._initDoneThisFrame < maxInit then
					meta = self:GetMeta(model)
					if meta then
						self._initDoneThisFrame = self._initDoneThisFrame + 1
					end
				end
			end

			if meta then
				local root = (meta.root and meta.root.Parent and meta.root) or resolveCharacterRoot(model)
				if root then
					meta.root = root

					if not canDrawFn or canDrawFn(model) ~= false then
						local pivot   = root.Position
						meta.rootPos  = pivot
						local dx      = pivot.X - camPos.X
						local dy      = pivot.Y - camPos.Y
						local dz      = pivot.Z - camPos.Z
						local distSq  = dx * dx + dy * dy + dz * dz

						if distSq <= maxDistSq then
							local flags = self:GetLODFlags(distSq, nearDistSq, mediumDistSq)
							meta.pivot  = pivot

							if flags.Health and (not meta.hum or not meta.hum.Parent) then
								if frame - meta.humCheckFrame >= 30 then
									meta.humCheckFrame = frame
									meta.hum = model:FindFirstChildOfClass("Humanoid")
								end
							end

							local rootScreen, rootOnScreen = cam:WorldToViewportPoint(pivot)
							local potentiallyOnScreen = (rootOnScreen and rootScreen.Z > 0) or flags.Box3D

							local obstructed = false
							if potentiallyOnScreen then
								obstructed = self:IsObstructedThrottled(pivot, model, localChar, meta, frame)
							end

							if not obstructed and (potentiallyOnScreen or useOffscreen or (flags.Tracer and offTracer)) then
								local opts = meta.opts
								opts.Color         = cfg.Color
								opts.Box3DColor    = cfg.Box3DColor
								opts.HealthColor   = cfg.HealthColor
								opts.EmptyColor    = cfg.EmptyColor
								opts.SkeletonColor = cfg.SkeletonColor
								opts.TextColor     = cfg.TextColor
								opts.Size          = cfg.TextSize
								opts.Text          = nil
								opts.TracerOrigin  = cfg.TracerOrigin
								opts.Pivot         = pivot
								opts.DistStuds     = (showDist and flags.Label) and math_floor(math_sqrt(distSq) + 0.5) or nil

								self:DrawModel(model, flags, opts, meta, rootScreen, rootOnScreen)
							end
						end
					end
				end
			end
		end
	end

	if untrackN > 0 then
		for i = 1, untrackN do
			self:Untrack(toUntrack[i])
		end
		table_clear(toUntrack)
	end

	self._frameCam = nil
	self._pool:EndFrame()
end

function SIXSEVENESP:Start()
	if self._destroyed or self._running then return end
	self._running = true

	local renderSignal = RunService.PreRender or RunService.RenderStepped
	self._connections.Render = renderSignal:Connect(function()
		if self.Enabled and not self._destroyed then
			self:RenderStep()
		end
	end)
end

function SIXSEVENESP:Stop()
	if not self._running then
		self._pool:Reset()
		return
	end
	self._running = false
	for _, conn in pairs(self._connections) do
		if conn and conn.Connected then
			conn:Disconnect()
		end
	end
	table_clear(self._connections)
	self._pool:Reset()
end

function SIXSEVENESP:Toggle(state)
	if self._destroyed then return end
	if type(state) == "boolean" then
		if state then self:Start() else self:Stop() end
	else
		if self._running then self:Stop() else self:Start() end
	end
end

function SIXSEVENESP:Restart()
	if self._destroyed then return end
	local wasRunning = self._running
	self:Stop()
	if wasRunning then self:Start() end
end

function SIXSEVENESP:Destroy()
	if self._destroyed then return end
	self:Stop()
	self._destroyed = true
	self:ClearCharacters()
	self._pool:Destroy()
end

return setmetatable(SIXSEVENESP, {
	__call = function(_, config)
		return SIXSEVENESP.new(config)
	end,
})
