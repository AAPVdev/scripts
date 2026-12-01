local cloneref  = type(cloneref) == "function" and cloneref or function(obj) return obj end
local globalEnv = type(getgenv) == "function" and getgenv() or _G

local Players          = cloneref(game:GetService("Players"))
local RunService       = cloneref(game:GetService("RunService"))
local UserInputService = cloneref(game:GetService("UserInputService"))
local Workspace        = cloneref(game:GetService("Workspace"))

local math_abs       = math.abs
local math_clamp     = math.clamp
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

local FOV_DIAGONAL = Enum.FieldOfViewMode.Diagonal
local FOV_MAX_AXIS = Enum.FieldOfViewMode.MaxAxis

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

local LABEL_CACHE_FRAMES     = 120
local STATIONARY_MIN_DT      = 1 / 60
local HIGH_FPS_THRESHOLD_DT  = 0.0110
local ULTRA_FPS_THRESHOLD_DT = 0.0055
local FAST_FPS_THRESHOLD_DT  = 0.0095
local PRESSURE_THRESHOLD_DT  = 0.0190

local ROOT_PART_NAMES = {
	"HumanoidRootPart",
	"Root",
	"UpperTorso",
	"Torso",
	"Head",
}

local STANDARD_RIG_PART_LIST = {
	"Head",
	"Torso",
	"UpperTorso",
	"LowerTorso",
	"HumanoidRootPart",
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
	for k, v in copy do
		if type(v) == "table" then
			copy[k] = cloneDeep(v, seen)
		end
	end
	return copy
end

local function mergeDeep(dst, src)
	for k, v in src do
		if type(v) == "table" and type(dst[k]) == "table" then
			mergeDeep(dst[k], v)
		else
			dst[k] = v
		end
	end
	return dst
end

local function resolveCharacterRoot(model, allowFallbackSearch)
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
	if allowFallbackSearch ~= false then
		return model:FindFirstChildWhichIsA("BasePart", true)
	end
	return nil
end

local function computeUnextendedBBoxSize(model, root)
	for i = 1, #STANDARD_RIG_PART_LIST do
		local p = model:FindFirstChild(STANDARD_RIG_PART_LIST[i])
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

	local descs          = model:GetDescendants()
	local hasBlockedPart = false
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

local function createDrawingSlot(bucketKind)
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

	local initColor = nil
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
		initColor     = COLOR_HEALTH_TRACK
		setZIndexSafe(obj, ZINDEX_BACK)
	elseif bucketKind == "HealthFill" then
		obj.Thickness = 1
		setZIndexSafe(obj, ZINDEX_MAIN)
	elseif bucketKind == "BoxOutline" then
		obj.Filled    = false
		obj.Thickness = 3
		obj.Color     = COLOR_OUTLINE
		initColor     = COLOR_OUTLINE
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
		initColor     = COLOR_OUTLINE
		setZIndexSafe(obj, ZINDEX_BACK)
	end
	obj.Visible = false

	return {
		raw  = obj,
		vis  = false,
		col  = initColor,
		x1   = -999999,
		y1   = -999999,
		x2   = -999999,
		y2   = -999999,
		x3   = -999999,
		y3   = -999999,
		size = -1,
		txt  = nil,
	}
end

local function setSlotLine(slot, x1, y1, x2, y2, color)
	local raw = slot.raw
	if slot.x1 ~= x1 or slot.y1 ~= y1 then
		slot.x1  = x1
		slot.y1  = y1
		raw.From = Vector2_new(x1, y1)
	end
	if slot.x2 ~= x2 or slot.y2 ~= y2 then
		slot.x2 = x2
		slot.y2 = y2
		raw.To  = Vector2_new(x2, y2)
	end
	if color and slot.col ~= color then
		slot.col  = color
		raw.Color = color
	end
	if not slot.vis then
		slot.vis    = true
		raw.Visible = true
	end
end

local function setSlotSquare(slot, x, y, w, h, color)
	local raw = slot.raw
	if slot.x1 ~= x or slot.y1 ~= y then
		slot.x1      = x
		slot.y1      = y
		raw.Position = Vector2_new(x, y)
	end
	if slot.x2 ~= w or slot.y2 ~= h then
		slot.x2  = w
		slot.y2  = h
		raw.Size = Vector2_new(w, h)
	end
	if color and slot.col ~= color then
		slot.col  = color
		raw.Color = color
	end
	if not slot.vis then
		slot.vis    = true
		raw.Visible = true
	end
end

local function setSlotTriangle(slot, ax, ay, bx, by, cx, cy, color)
	local raw = slot.raw
	if slot.x1 ~= ax or slot.y1 ~= ay then
		slot.x1    = ax
		slot.y1    = ay
		raw.PointA = Vector2_new(ax, ay)
	end
	if slot.x2 ~= bx or slot.y2 ~= by then
		slot.x2    = bx
		slot.y2    = by
		raw.PointB = Vector2_new(bx, by)
	end
	if slot.x3 ~= cx or slot.y3 ~= cy then
		slot.x3    = cx
		slot.y3    = cy
		raw.PointC = Vector2_new(cx, cy)
	end
	if color and slot.col ~= color then
		slot.col  = color
		raw.Color = color
	end
	if not slot.vis then
		slot.vis    = true
		raw.Visible = true
	end
end

local function setSlotText(slot, text, cx, y, size, color)
	local raw = slot.raw
	if slot.txt ~= text then
		slot.txt = text
		raw.Text = text
	end
	if color and slot.col ~= color then
		slot.col  = color
		raw.Color = color
	end
	if slot.size ~= size then
		slot.size = size
		raw.Size  = size
	end
	if slot.x1 ~= cx or slot.y1 ~= y then
		slot.x1      = cx
		slot.y1      = y
		raw.Position = Vector2_new(cx, y)
	end
	if not slot.vis then
		slot.vis    = true
		raw.Visible = true
	end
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

	function self:AcquireSlot(kind)
		local bucket = self.Objects[kind]
		if not bucket then
			bucket = { Slots = {}, Counter = 1, PrevHighWater = 0 }
			self.Objects[kind] = bucket
		end

		local idx  = bucket.Counter
		local slot = bucket.Slots[idx]
		if not slot then
			slot = createDrawingSlot(kind)
			if not slot then return nil end
			bucket.Slots[idx] = slot
		end

		bucket.Counter = idx + 1
		return slot
	end

	function self:GetDrawingObject(kind)
		local slot = self:AcquireSlot(kind)
		if not slot then return nil end
		slot.vis = true
		return slot.raw
	end

	function self:BeginFrame()
		for _, bucket in self.Objects do
			bucket.PrevHighWater = bucket.Counter - 1
			bucket.Counter       = 1
		end
	end

	function self:EndFrame()
		for _, bucket in self.Objects do
			local used  = bucket.Counter - 1
			local prev  = bucket.PrevHighWater
			local slots = bucket.Slots
			for i = used + 1, prev do
				local slot = slots[i]
				if slot and slot.vis then
					slot.vis         = false
					slot.raw.Visible = false
				end
			end
		end
	end

	function self:Reset()
		for _, bucket in self.Objects do
			bucket.Counter       = 1
			bucket.PrevHighWater = 0
			local slots = bucket.Slots
			for i = 1, #slots do
				local slot = slots[i]
				if slot and slot.vis then
					slot.vis         = false
					slot.raw.Visible = false
				end
			end
		end
	end

	function self:Destroy()
		for _, bucket in self.Objects do
			local slots = bucket.Slots
			for i = 1, #slots do
				local slot = slots[i]
				if slot then
					destroyDrawingObject(slot.raw)
				end
			end
			table_clear(slots)
		end
		table_clear(self.Objects)
	end

	return self
end

local scratchChildPartMap = {}
local scratchPartToIdx    = {}

local function buildBoneGraphFromMap(model, map, childrenMapBuilt)
	local parts = {}
	local links = {}
	if not map then return parts, links end

	if not childrenMapBuilt then
		table_clear(scratchChildPartMap)
		local children = model:GetChildren()
		for i = 1, #children do
			local ch = children[i]
			if ch:IsA("BasePart") then
				scratchChildPartMap[ch.Name] = ch
			end
		end
	end

	table_clear(scratchPartToIdx)
	local linkLen = 0
	local partLen = 0

	for i = 1, #map do
		local pair  = map[i]
		local nameA = pair[1]
		local nameB = pair[2]

		local a = scratchChildPartMap[nameA]
		if not a then
			local found = model:FindFirstChild(nameA, true)
			if found and found:IsA("BasePart") then
				a = found
				scratchChildPartMap[nameA] = found
			end
		end

		local b = scratchChildPartMap[nameB]
		if not b then
			local found = model:FindFirstChild(nameB, true)
			if found and found:IsA("BasePart") then
				b = found
				scratchChildPartMap[nameB] = found
			end
		end

		if a and b then
			local idxA = scratchPartToIdx[a]
			if not idxA then
				partLen            = partLen + 1
				idxA               = partLen
				parts[partLen]     = a
				scratchPartToIdx[a] = idxA
			end

			local idxB = scratchPartToIdx[b]
			if not idxB then
				partLen            = partLen + 1
				idxB               = partLen
				parts[partLen]     = b
				scratchPartToIdx[b] = idxB
			end

			links[linkLen + 1] = idxA
			links[linkLen + 2] = idxB
			linkLen            = linkLen + 2
		end
	end

	table_clear(scratchPartToIdx)
	return parts, links
end

local function resolveBoneGraphForModel(model, hum, maps)
	if not maps then return {}, {} end
	table_clear(scratchChildPartMap)
	local children = model:GetChildren()
	for i = 1, #children do
		local ch = children[i]
		if ch:IsA("BasePart") then
			scratchChildPartMap[ch.Name] = ch
		end
	end

	local parts, links
	if hum and maps[hum.RigType.Name] then
		parts, links = buildBoneGraphFromMap(model, maps[hum.RigType.Name], true)
		table_clear(scratchChildPartMap)
		return parts, links
	end

	parts, links = buildBoneGraphFromMap(model, maps.R15, true)
	if #links == 0 then
		parts, links = buildBoneGraphFromMap(model, maps.R6, true)
	end
	table_clear(scratchChildPartMap)
	return parts, links
end

local scratchCornerX  = { 0, 0, 0, 0, 0, 0, 0, 0 }
local scratchCornerY  = { 0, 0, 0, 0, 0, 0, 0, 0 }
local scratchCorners  = { false, false, false, false, false, false, false, false }
local scratchValid    = { false, false, false, false, false, false, false, false }
local scratchBoneSX   = {}
local scratchBoneSY   = {}
local scratchBoneOK   = {}
local staggerCounter  = 0

local SIXSEVENESP = {}
SIXSEVENESP.__index = SIXSEVENESP

function SIXSEVENESP.IsCharacterModel(model)
	if typeof(model) ~= "Instance" or not model:IsA("Model") then
		return false
	end
	return resolveCharacterRoot(model, true) ~= nil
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
	self._labelEpoch      = 1

	self._emaDt              = 1 / 60
	self._stationaryAccum    = 0
	self._lastRenderedCamCF  = nil
	self._lastRenderedVP     = nil
	self._lastRenderedFOV    = nil
	self._forceNextFrame     = true

	self._cachedVPX          = -1
	self._cachedVPY          = -1
	self._cachedFOV          = -1
	self._cachedFOVMode      = nil
	self._cachedFocalLen     = 500
	self._cachedCenter       = Vector2_new(0, 0)
	self._cachedTracerBottom = Vector2_new(0, 0)
	self._cachedTracerTop    = Vector2_new(0, 10)

	self._frameCam          = nil
	self._frameCamCF        = nil
	self._frameCamPos       = nil
	self._frameVP           = nil
	self._frameCenter       = nil
	self._frameFocalLen     = nil
	self._frameTracerOrigin = nil
	self._frameMousePos     = nil

	self._camX   = 0
	self._camY   = 0
	self._camZ   = 0
	self._r00    = 1; self._r10 = 0; self._r20 = 0
	self._r01    = 0; self._r11 = 1; self._r21 = 0
	self._r02    = 0; self._r12 = 0; self._r22 = 1
	self._vpX    = 0
	self._vpY    = 0
	self._halfWX = 0
	self._halfHY = 0
	self._focal  = 500
	self._hasMat = false

	self._worldStride            = 1
	self._boneStride             = 1
	self._effectiveOccFreq       = 4
	self._effectiveMaxOcclusion  = 15
	self._initDoneThisFrame      = 0
	self._occlusionDoneThisFrame = 0

	return self
end

function SIXSEVENESP:IsRunning()
	return self._running and not self._destroyed
end

function SIXSEVENESP:SetLocalCharacter(model)
	self._customLocalChar = model
	self._forceNextFrame  = true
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
	if options.TextResolver ~= nil and options.TextResolver ~= self.Config.TextResolver then
		self._labelEpoch = self._labelEpoch + 1
	end
	mergeDeep(self.Config, options)
	self.Enabled         = self.Config.Enabled ~= false
	self._forceNextFrame = true
	if wasEnabled and not self.Enabled then
		self._pool:Reset()
	end
end

function SIXSEVENESP:Set(key, value)
	if self._destroyed or type(key) ~= "string" then return end
	if key == "TextResolver" and value ~= self.Config.TextResolver then
		self._labelEpoch = self._labelEpoch + 1
	end
	if type(value) == "table" and type(self.Config[key]) == "table" then
		mergeDeep(self.Config[key], value)
	else
		self.Config[key] = value
	end
	self._forceNextFrame = true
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
	self._camCache       = Workspace.CurrentCamera
	self._forceNextFrame = true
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
	if typeof(model) ~= "Instance" or not model:IsA("Model") or not model.Parent then
		return false, "Model is not in Workspace"
	end
	if self.Config.AutoUntrackMissing and not model:IsDescendantOf(Workspace) then
		return false, "Model is not in Workspace"
	end
	if not self.IsCharacterModel(model) then
		return false, "Model is not a valid character rig"
	end
	self._tracked[model] = true
	self._forceNextFrame = true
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
	if self._tracked[model] then
		self._forceNextFrame = true
	end
	self._tracked[model] = nil
	self._meta[model]    = nil
end

function SIXSEVENESP:ClearCharacters()
	for _, meta in self._meta do
		if meta._ancestryConn then
			meta._ancestryConn:Disconnect()
		end
		if meta._destroyingConn then
			meta._destroyingConn:Disconnect()
		end
	end
	table_clear(self._tracked)
	table_clear(self._meta)
	self._forceNextFrame = true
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

	local root = resolveCharacterRoot(model, true)
	if not root then
		return nil
	end

	local hum               = model:FindFirstChildOfClass("Humanoid")
	local boneParts, links  = resolveBoneGraphForModel(model, hum, self.Config.SkeletonMaps)
	local freq              = math_max(1, self.Config.LOD.OcclusionFrequency or 4)
	local staticBBoxSize    = hum and DEFAULT_RIG_BBOX_SIZE or computeUnextendedBBoxSize(model, root)

	staggerCounter = (staggerCounter + 1) % 12

	meta = {
		hum               = hum,
		humCheckFrame     = 0,
		boneParts         = boneParts,
		boneLinks         = links,
		boneWX            = {},
		boneWY            = {},
		boneWZ            = {},
		boneAlive         = {},
		boneWorldFrame    = -100,
		boneRetryFrame    = 0,
		boneRetries       = 0,
		maxBoneRetries    = #boneParts > 0 and 4 or 1,
		stagger           = staggerCounter,
		root              = root,
		rootCF            = nil,
		rootPos           = nil,
		rootWorldFrame    = -100,
		noFallbackRootAt  = 0,
		staticBBoxSize    = staticBBoxSize,
		bboxCF            = nil,
		bboxSize          = staticBBoxSize,
		bboxFrame         = -1,
		boxPtsFrame       = -1,
		boxPtsValid       = false,
		boxX1             = 0,
		boxY1             = 0,
		boxX2             = 0,
		boxY2             = 0,
		pts               = nil,
		occluded          = false,
		occludeAt         = -freq + math_random(0, freq - 1),
		ignoreList        = { model, nil },
		_lastIgnoredLocal = false,
		_healthFrame      = -100,
		_healthPctInt     = -1,
		_healthColor      = nil,
		_lastFullCol      = nil,
		_lastEmptyCol     = nil,
		_baseLabel        = nil,
		_labelFrame       = -1000,
		_labelEpoch       = 0,
		_fmtLabel         = nil,
		_fmtBase          = nil,
		_fmtDist          = -1,
		pivot             = Vector3_new(),
	}

	self._meta[model] = meta

	if self.Config.AutoUntrackMissing then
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
	end

	return meta
end

function SIXSEVENESP:_projectScalars(px, py, pz)
	local dx    = px - self._camX
	local dy    = py - self._camY
	local dz    = pz - self._camZ
	local depth = -(dx * self._r02 + dy * self._r12 + dz * self._r22)
	if depth <= 0 then
		return 0, 0, depth, false
	end
	local scale = self._focal / depth
	local sx    = self._halfWX + (dx * self._r00 + dy * self._r10 + dz * self._r20) * scale
	local sy    = self._halfHY - (dx * self._r01 + dy * self._r11 + dz * self._r21) * scale
	local ok    = sx >= 0 and sx <= self._vpX and sy >= 0 and sy <= self._vpY
	return sx, sy, depth, ok
end

function SIXSEVENESP:_computeScreenDirectionXYZ(px, py, pz)
	if self._hasMat then
		local dx  = px - self._camX
		local dy  = py - self._camY
		local dz  = pz - self._camZ
		local rx  = dx * self._r00 + dy * self._r10 + dz * self._r20
		local ry  = -(dx * self._r01 + dy * self._r11 + dz * self._r21)
		local len = math_sqrt(rx * rx + ry * ry)
		if len == 0 then
			return self._halfWX, self._halfHY, 0, -1
		end
		local inv = 1 / len
		return self._halfWX, self._halfHY, rx * inv, ry * inv
	end

	local cam = self:GetCamera()
	if not cam then return nil end
	local camCF  = cam.CFrame
	local center = cam.ViewportSize * 0.5
	local vec    = Vector3_new(px, py, pz) - camCF.Position
	local rx     = vec:Dot(camCF.RightVector)
	local ry     = -vec:Dot(camCF.UpVector)
	local len    = math_sqrt(rx * rx + ry * ry)
	if len == 0 then
		return center.X, center.Y, 0, -1
	end
	local inv = 1 / len
	return center.X, center.Y, rx * inv, ry * inv
end

function SIXSEVENESP:_computeScreenDirection(pos)
	local cx, cy, dirX, dirY = self:_computeScreenDirectionXYZ(pos.X, pos.Y, pos.Z)
	if not cx then return nil, nil end
	return Vector2_new(cx, cy), Vector2_new(dirX, dirY)
end

function SIXSEVENESP:GetOffscreenPoint(pos, inset)
	local cx, cy, dirX, dirY = self:_computeScreenDirectionXYZ(pos.X, pos.Y, pos.Z)
	if not cx then return nil, nil end

	local pad  = inset or 0
	local maxX = math_max(1, cx - pad)
	local maxY = math_max(1, cy - pad)
	local sx   = dirX ~= 0 and math_abs(maxX / dirX) or math_huge
	local sy   = dirY ~= 0 and math_abs(maxY / dirY) or math_huge
	local t    = math_min(sx, sy)
	return Vector2_new(cx + dirX * t, cy + dirY * t), Vector2_new(dirX, dirY)
end

function SIXSEVENESP:ToScreenPoint(pos, allowOffscreen)
	if typeof(pos) == "CFrame" then
		pos = pos.Position
	end

	if self._hasMat then
		local sx, sy, _, onScreen = self:_projectScalars(pos.X, pos.Y, pos.Z)
		if not onScreen and allowOffscreen and self.Config.UseOffscreenPoint then
			local edge = self:GetOffscreenPoint(pos, 0)
			if edge then
				return edge, false
			end
		end
		return Vector2_new(sx, sy), onScreen
	end

	local cam = self:GetCamera()
	if not cam then return nil, false end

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

	local cframe = meta.rootCF
	if not cframe then
		local root = (meta.root and meta.root.Parent and meta.root) or resolveCharacterRoot(model, false)
		cframe = root and root.CFrame or model:GetPivot()
	end
	local size = meta.staticBBoxSize or DEFAULT_RIG_BBOX_SIZE

	meta.bboxCF    = cframe
	meta.bboxSize  = size
	meta.bboxFrame = frame
	return cframe, size
end

function SIXSEVENESP:_compute2DBoxBounds(model, meta, rootSX, rootSY, rootDepth, rootOnScreen)
	local frame = self._frameCount
	if meta.boxPtsFrame == frame then
		return meta.boxPtsValid
	end
	meta.boxPtsFrame = frame

	local cframe, size = self:GetModelBBox(model, meta)
	local cfPos = cframe.Position
	local px, py, pz = cfPos.X, cfPos.Y, cfPos.Z

	local depth, onScreen
	if rootDepth ~= nil then
		depth, onScreen = rootDepth, rootOnScreen
	elseif self._hasMat then
		rootSX, rootSY, depth, onScreen = self:_projectScalars(px, py, pz)
	else
		local cam = self:GetCamera()
		if not cam then
			meta.boxPtsValid = false
			return false
		end
		local p, ok = cam:WorldToViewportPoint(cfPos)
		rootSX, rootSY, depth, onScreen = p.X, p.Y, p.Z, ok
	end

	if not onScreen or depth <= 0 then
		meta.boxPtsValid = false
		return false
	end

	local up     = cframe.UpVector
	local halfH  = size.Y * 0.5
	local ux, uy, uz = up.X * halfH, up.Y * halfH, up.Z * halfH

	local topX, topY, topZ, botX, botY, botZ
	if self._hasMat then
		topX, topY, topZ = self:_projectScalars(px + ux, py + uy, pz + uz)
		botX, botY, botZ = self:_projectScalars(px - ux, py - uy, pz - uz)
	else
		local cam = self:GetCamera()
		local tRaw = cam:WorldToViewportPoint(Vector3_new(px + ux, py + uy, pz + uz))
		local bRaw = cam:WorldToViewportPoint(Vector3_new(px - ux, py - uy, pz - uz))
		topX, topY, topZ = tRaw.X, tRaw.Y, tRaw.Z
		botX, botY, botZ = bRaw.X, bRaw.Y, bRaw.Z
	end

	if topZ <= 0 or botZ <= 0 then
		meta.boxPtsValid = false
		return false
	end

	local height   = math_abs(topY - botY)
	local focalLen = self._frameFocalLen
	if focalLen and depth > 0.1 then
		local minProjH = (size.X * 0.5) * focalLen / depth
		if height < minProjH then
			height = minProjH
		end
	end

	local cx     = (topX + botX) * 0.5
	local cy     = (topY + botY) * 0.5
	local hw, hh = height * 0.325, height * 0.5
	local x1 = (cx - hw) // 1
	local y1 = (cy - hh) // 1
	local x2 = (cx + hw) // 1
	local y2 = (cy + hh) // 1
	if x2 < x1 + 2 then x2 = x1 + 2 end
	if y2 < y1 + 2 then y2 = y1 + 2 end

	meta.boxX1       = x1
	meta.boxY1       = y1
	meta.boxX2       = x2
	meta.boxY2       = y2
	meta.boxPtsValid = true
	return true
end

function SIXSEVENESP:Get2DBoxPoints(model, meta, rootScreenPos, rootOnScreen)
	local rSX, rSY, rDepth
	if rootScreenPos ~= nil then
		rSX, rSY, rDepth = rootScreenPos.X, rootScreenPos.Y, rootScreenPos.Z
	end
	if not self:_compute2DBoxBounds(model, meta, rSX, rSY, rDepth, rootOnScreen) then
		return nil
	end
	local pts = meta.pts
	if not pts then
		pts = { false, false, false, false }
		meta.pts = pts
	end
	local x1, y1, x2, y2 = meta.boxX1, meta.boxY1, meta.boxX2, meta.boxY2
	pts[1] = Vector2_new(x1, y1)
	pts[2] = Vector2_new(x2, y1)
	pts[3] = Vector2_new(x1, y2)
	pts[4] = Vector2_new(x2, y2)
	return pts
end

function SIXSEVENESP:_compute3DBoxScalarCorners(model, meta)
	local cframe, size = self:GetModelBBox(model, meta)
	local center = cframe.Position
	local hx     = cframe.XVector * (size.X * 0.5)
	local hy     = cframe.YVector * (size.Y * 0.5)
	local hz     = cframe.ZVector * (size.Z * 0.5)

	local nx = center - hx
	local px = center + hx

	local cxArr      = scratchCornerX
	local cyArr      = scratchCornerY
	local valid      = scratchValid
	local anyVisible = false

	local nxx, nxy, nxz = nx.X, nx.Y, nx.Z
	local pxx, pxy, pxz = px.X, px.Y, px.Z
	local hyx, hyy, hyz = hy.X, hy.Y, hy.Z
	local hzx, hzy, hzz = hz.X, hz.Y, hz.Z

	local function proj(idx, wx, wy, wz)
		local sx, sy, depth, onScr
		if self._hasMat then
			sx, sy, depth, onScr = self:_projectScalars(wx, wy, wz)
		else
			local cam = self:GetCamera()
			if not cam then
				valid[idx] = false
				return
			end
			local s, ok = cam:WorldToViewportPoint(Vector3_new(wx, wy, wz))
			sx, sy, depth, onScr = s.X, s.Y, s.Z, ok
		end
		local isOk = onScr and depth > 0
		cxArr[idx] = sx // 1
		cyArr[idx] = sy // 1
		valid[idx] = isOk
		if isOk then anyVisible = true end
	end

	proj(1, nxx - hyx - hzx, nxy - hyy - hzy, nxz - hyz - hzz)
	proj(2, nxx + hyx - hzx, nxy + hyy - hzy, nxz + hyz - hzz)
	proj(3, nxx + hyx + hzx, nxy + hyy + hzy, nxz + hyz + hzz)
	proj(4, nxx - hyx + hzx, nxy - hyy + hzy, nxz - hyz + hzz)
	proj(5, pxx - hyx - hzx, pxy - hyy - hzy, pxz - hyz - hzz)
	proj(6, pxx + hyx - hzx, pxy + hyy - hzy, pxz + hyz - hzz)
	proj(7, pxx + hyx + hzx, pxy + hyy + hzy, pxz + hyz + hzz)
	proj(8, pxx - hyx + hzx, pxy - hyy + hzy, pxz - hyz + hzz)

	if not anyVisible then return nil end
	return cxArr, cyArr, valid
end

function SIXSEVENESP:Get3DBoxCorners(model, meta)
	local cxArr, cyArr, valid = self:_compute3DBoxScalarCorners(model, meta)
	if not cxArr then return nil end
	local corners = scratchCorners
	for i = 1, 8 do
		corners[i] = Vector2_new(cxArr[i], cyArr[i])
	end
	return corners, valid
end

function SIXSEVENESP:IsObstructedThrottled(pivot, model, localChar, meta, frame)
	if self.Config.LOD.OcclusionEnabled == false then
		meta.occluded = false
		return false
	end

	if frame - meta.occludeAt < self._effectiveOccFreq then
		return meta.occluded
	end

	if self._occlusionDoneThisFrame >= self._effectiveMaxOcclusion then
		return meta.occluded
	end

	meta.occludeAt               = frame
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
		rp             = RaycastParams.new()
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
	if result then
		local hit = result.Instance
		if hit then
			local limbData = globalEnv.limbExtenderData
			local blocked  = limbData and limbData.limbBlocked
			if not (blocked and blocked[hit]) then
				solid = hit.Transparency < 0.7
			end
		end
	end

	meta.occluded = solid
	return solid
end

function SIXSEVENESP:_drawOffscreenArrowFast(pivot, color)
	local cx, cy, dirX, dirY = self:_computeScreenDirectionXYZ(pivot.X, pivot.Y, pivot.Z)
	if not cx then return end

	local radius = math_clamp(math_min(cx, cy) * RADAR_RADIUS_FACTOR, RADAR_MIN_RADIUS, RADAR_MAX_RADIUS)
	local tipX   = (cx + dirX * radius) // 1
	local tipY   = (cy + dirY * radius) // 1
	local baseX  = cx + dirX * (radius - ARROW_LENGTH)
	local baseY  = cy + dirY * (radius - ARROW_LENGTH)
	local perpX  = -dirY * ARROW_HALF_WIDTH
	local perpY  =  dirX * ARROW_HALF_WIDTH

	local bx = (baseX + perpX) // 1
	local by = (baseY + perpY) // 1
	local cx2 = (baseX - perpX) // 1
	local cy2 = (baseY - perpY) // 1

	local pool    = self._pool
	local outline = pool:AcquireSlot("ArrowOutline")
	local tri     = pool:AcquireSlot("Triangle")
	if tri then
		if outline then
			setSlotTriangle(outline, tipX, tipY, bx, by, cx2, cy2, nil)
		end
		setSlotTriangle(tri, tipX, tipY, bx, by, cx2, cy2, color)
	else
		local l1 = pool:AcquireSlot("Line")
		local l2 = pool:AcquireSlot("Line")
		if l1 and l2 then
			setSlotLine(l1, tipX, tipY, bx, by, color)
			setSlotLine(l2, tipX, tipY, cx2, cy2, color)
		end
	end
end

function SIXSEVENESP:DrawOffscreenArrow(pivot, opts)
	local color = (opts and opts.Color) or self.Config.Color
	self:_drawOffscreenArrowFast(pivot, color)
end

function SIXSEVENESP:_draw2DBoxFast(x1, y1, x2, y2, color)
	local pool       = self._pool
	local boxOutline = pool:AcquireSlot("BoxOutline")
	local boxInline  = pool:AcquireSlot("BoxInline")
	if boxInline then
		local w = x2 - x1
		local h = y2 - y1
		if boxOutline then
			setSlotSquare(boxOutline, x1, y1, w, h, nil)
		end
		setSlotSquare(boxInline, x1, y1, w, h, color)
		return
	end

	local top = pool:AcquireSlot("Line")
	if not top then return end
	setSlotLine(top, x1, y1, x2, y1, color)

	local bot = pool:AcquireSlot("Line")
	if bot then setSlotLine(bot, x1, y2, x2, y2, color) end

	local lft = pool:AcquireSlot("Line")
	if lft then setSlotLine(lft, x1, y1, x1, y2, color) end

	local rgt = pool:AcquireSlot("Line")
	if rgt then setSlotLine(rgt, x2, y1, x2, y2, color) end
end

function SIXSEVENESP:Draw2DBox(pts, opts)
	local color  = (opts and opts.Color) or self.Config.Color
	local tl, br = pts[1], pts[4]
	self:_draw2DBoxFast(tl.X // 1, tl.Y // 1, br.X // 1, br.Y // 1, color)
end

function SIXSEVENESP:_draw3DBoxFast(cxArr, cyArr, valid, color)
	local pool = self._pool
	for i = 1, 4 do
		local iNext     = i == 4 and 1 or i + 1
		local iBack     = i + 4
		local iBackNext = iNext + 4

		if valid[i] and valid[iNext] then
			local l1 = pool:AcquireSlot("Line")
			if l1 then
				setSlotLine(l1, cxArr[i], cyArr[i], cxArr[iNext], cyArr[iNext], color)
			end
		end

		if valid[i] and valid[iBack] then
			local l2 = pool:AcquireSlot("Line")
			if l2 then
				setSlotLine(l2, cxArr[i], cyArr[i], cxArr[iBack], cyArr[iBack], color)
			end
		end

		if valid[iBack] and valid[iBackNext] then
			local l3 = pool:AcquireSlot("Line")
			if l3 then
				setSlotLine(l3, cxArr[iBack], cyArr[iBack], cxArr[iBackNext], cyArr[iBackNext], color)
			end
		end
	end
end

function SIXSEVENESP:Draw3DBox(corners, valid, opts)
	local color = (opts and (opts.Box3DColor or opts.Color)) or self.Config.Box3DColor
	local cxArr, cyArr = scratchCornerX, scratchCornerY
	for i = 1, 8 do
		local c = corners[i]
		cxArr[i] = c.X // 1
		cyArr[i] = c.Y // 1
	end
	self:_draw3DBoxFast(cxArr, cyArr, valid, color)
end

function SIXSEVENESP:_resolveTracerOriginXY(tracerOrigin)
	if tracerOrigin == nil or tracerOrigin == "Bottom" then
		local o = self._frameTracerOrigin
		if o then return o.X, o.Y end
		local cam = self:GetCamera()
		if not cam then return nil end
		local vp = cam.ViewportSize
		return (vp.X * 0.5) // 1, (vp.Y - 10) // 1
	elseif tracerOrigin == "Center" then
		local c = self._frameCenter
		if c then return c.X // 1, c.Y // 1 end
		local cam = self:GetCamera()
		if not cam then return nil end
		local vp = cam.ViewportSize
		return (vp.X * 0.5) // 1, (vp.Y * 0.5) // 1
	elseif tracerOrigin == "Mouse" then
		local m = self:GetMousePosition()
		return m.X // 1, m.Y // 1
	elseif tracerOrigin == "Top" then
		return (self._vpX > 0 and (self._vpX * 0.5) // 1) or 0, 10
	elseif type(tracerOrigin) == "function" then
		local p = tracerOrigin()
		if p then return p.X // 1, p.Y // 1 end
		return nil
	elseif typeof(tracerOrigin) == "Vector2" then
		return tracerOrigin.X // 1, tracerOrigin.Y // 1
	end
	return nil
end

function SIXSEVENESP:_drawTracerFast(hasBox, x1, x2, y2, pivot, tracerOrigin, color)
	local tx, ty
	if hasBox then
		tx = ((x1 + x2) * 0.5) // 1
		ty = y2
	elseif self.Config.TracerOnOffscreen then
		local sp = self:ToScreenPoint(pivot, true)
		if not sp then return end
		tx, ty = sp.X // 1, sp.Y // 1
	else
		return
	end

	local ox, oy = self:_resolveTracerOriginXY(tracerOrigin)
	if not ox then return end

	local slot = self._pool:AcquireSlot("Line")
	if slot then
		setSlotLine(slot, ox, oy, tx, ty, color)
	end
end

function SIXSEVENESP:DrawTracer(pts, opts)
	local color  = (opts and opts.Color) or self.Config.Color
	local origin = opts and opts.TracerOrigin or self.Config.TracerOrigin
	if pts then
		self:_drawTracerFast(true, pts[3].X // 1, pts[4].X // 1, pts[3].Y // 1, nil, origin, color)
	else
		self:_drawTracerFast(false, 0, 0, 0, opts and opts.Pivot, origin, color)
	end
end

function SIXSEVENESP:_drawSkeletonFast(model, meta, color, frame)
	local parts   = meta.boneParts
	local links   = meta.boneLinks
	local numPart = #parts

	if numPart == 0 then
		if meta.boneRetries < meta.maxBoneRetries and (frame - meta.boneRetryFrame) >= 45 then
			meta.boneRetryFrame = frame
			meta.boneRetries    = meta.boneRetries + 1
			parts, links        = resolveBoneGraphForModel(model, meta.hum, self.Config.SkeletonMaps)
			meta.boneParts      = parts
			meta.boneLinks      = links
			meta.boneWorldFrame = -100
			numPart             = #parts
			if numPart > 0 then
				meta.maxBoneRetries = 4
			end
		end
		if numPart == 0 then return end
	end

	local boneWX    = meta.boneWX
	local boneWY    = meta.boneWY
	local boneWZ    = meta.boneWZ
	local boneAlive = meta.boneAlive
	local stride    = self._boneStride
	local refreshW  = meta.boneWorldFrame < 0 or stride <= 1 or ((frame + meta.stagger) % stride == 0)

	if refreshW then
		meta.boneWorldFrame = frame
		local missingAny    = false
		for i = 1, numPart do
			local p = parts[i]
			if p.Parent ~= nil then
				local pos     = p.Position
				boneWX[i]     = pos.X
				boneWY[i]     = pos.Y
				boneWZ[i]     = pos.Z
				boneAlive[i]  = true
			else
				boneAlive[i] = false
				missingAny   = true
			end
		end

		if missingAny and meta.boneRetries < meta.maxBoneRetries and (frame - meta.boneRetryFrame) >= 30 then
			meta.boneRetryFrame = frame
			meta.boneRetries    = meta.boneRetries + 1
			parts, links        = resolveBoneGraphForModel(model, meta.hum, self.Config.SkeletonMaps)
			meta.boneParts      = parts
			meta.boneLinks      = links
			numPart             = #parts
			for i = 1, numPart do
				local p = parts[i]
				if p.Parent ~= nil then
					local pos    = p.Position
					boneWX[i]    = pos.X
					boneWY[i]    = pos.Y
					boneWZ[i]    = pos.Z
					boneAlive[i] = true
				else
					boneAlive[i] = false
				end
			end
		end
	end

	local sxArr = scratchBoneSX
	local syArr = scratchBoneSY
	local okArr = scratchBoneOK

	for i = 1, numPart do
		if boneAlive[i] then
			local sx, sy, depth, onScr = self:_projectScalars(boneWX[i], boneWY[i], boneWZ[i])
			if depth > 0 then
				sxArr[i] = sx // 1
				syArr[i] = sy // 1
				okArr[i] = onScr and 2 or 1
			else
				okArr[i] = 0
			end
		else
			okArr[i] = 0
		end
	end

	local pool     = self._pool
	local numLinks = #links
	for i = 1, numLinks, 2 do
		local a  = links[i]
		local b  = links[i + 1]
		local sa = okArr[a]
		local sb = okArr[b]
		if sa > 0 and sb > 0 and (sa == 2 or sb == 2) then
			local slot = pool:AcquireSlot("Line")
			if slot then
				setSlotLine(slot, sxArr[a], syArr[a], sxArr[b], syArr[b], color)
			end
		end
	end
end

function SIXSEVENESP:DrawSkeleton(model, opts, meta)
	local color = (opts and (opts.SkeletonColor or opts.Color)) or self.Config.SkeletonColor
	self:_drawSkeletonFast(model, meta, color, self._frameCount)
end

function SIXSEVENESP:_drawHealthFast(x1, y1, y2, fullColor, emptyColor, meta, frame)
	local hum = meta.hum
	if not hum or not hum.Parent then return end

	local wY = y2 - y1
	if wY <= 0 then return end

	local stride = self._boneStride
	local pctInt = meta._healthPctInt
	if pctInt < 0 or stride <= 1 or ((frame + meta.stagger) % stride == 0) then
		local maxH = hum.MaxHealth
		if maxH <= 0 then
			meta._healthPctInt = -1
			return
		end
		local pct = math_clamp(hum.Health / maxH, 0, 1)
		pctInt    = (pct * 100 + 0.5) // 1
		if pctInt ~= meta._healthPctInt or meta._lastFullCol ~= fullColor or meta._lastEmptyCol ~= emptyColor then
			meta._healthPctInt = pctInt
			meta._lastFullCol  = fullColor
			meta._lastEmptyCol = emptyColor
			meta._healthColor  = (emptyColor and fullColor and type(emptyColor.Lerp) == "function")
				and emptyColor:Lerp(fullColor, pctInt * 0.01)
				or fullColor
		end
	end

	local xPos = x1 - 5
	local pool = self._pool
	local bg   = pool:AcquireSlot("HealthBg")
	if bg then
		setSlotLine(bg, xPos, y1 - 1, xPos, y2 + 1, nil)
	end

	if pctInt > 0 then
		local bar = pool:AcquireSlot("HealthFill")
		if bar then
			local tipY = (y2 - wY * (pctInt * 0.01)) // 1
			setSlotLine(bar, xPos, tipY, xPos, y2, meta._healthColor or fullColor)
		end
	end
end

function SIXSEVENESP:DrawHealth(pts, opts, meta)
	local fullColor  = (opts and opts.HealthColor) or self.Config.HealthColor
	local emptyColor = (opts and opts.EmptyColor)  or self.Config.EmptyColor
	self:_drawHealthFast(pts[1].X // 1, pts[1].Y // 1, pts[3].Y // 1, fullColor, emptyColor, meta, self._frameCount)
end

function SIXSEVENESP:_drawLabelFast(model, x1, y1, x2, textSize, textColor, distStuds, meta, frame)
	local slot = self._pool:AcquireSlot("Text")
	if not slot then return end

	local cx      = ((x1 + x2) * 0.5) // 1
	local anchorY = (y1 - textSize - 3) // 1

	local baseLabel = meta._baseLabel
	if not baseLabel or meta._labelEpoch ~= self._labelEpoch or (frame - meta._labelFrame) >= LABEL_CACHE_FRAMES then
		local resolver = self.Config.TextResolver
		baseLabel        = (resolver and resolver(model, meta)) or model.Name or "?"
		meta._baseLabel  = baseLabel
		meta._labelFrame = frame
		meta._labelEpoch = self._labelEpoch
	end

	local finalLabel
	if distStuds ~= nil then
		if meta._fmtBase == baseLabel and meta._fmtDist == distStuds and meta._fmtLabel then
			finalLabel = meta._fmtLabel
		else
			finalLabel     = string_format("%s [%dst]", baseLabel, distStuds)
			meta._fmtBase  = baseLabel
			meta._fmtDist  = distStuds
			meta._fmtLabel = finalLabel
		end
	else
		finalLabel = baseLabel
	end

	setSlotText(slot, finalLabel, cx, anchorY, textSize, textColor)
end

function SIXSEVENESP:DrawLabel(model, pts, opts, meta)
	local size      = (opts and opts.Size) or self.Config.TextSize
	local textColor = (opts and opts.TextColor) or self.Config.TextColor
	local distStuds = (self.Config.ShowDistance and opts) and opts.DistStuds or nil
	if opts and opts.Text then
		local slot = self._pool:AcquireSlot("Text")
		if slot then
			local tl, tr  = pts[1], pts[2]
			local cx      = ((tl.X + tr.X) * 0.5) // 1
			local anchorY = (tl.Y - size - 3) // 1
			local txt     = distStuds and string_format("%s [%dst]", opts.Text, distStuds) or opts.Text
			setSlotText(slot, txt, cx, anchorY, size, textColor)
		end
		return
	end
	self:_drawLabelFast(model, pts[1].X // 1, pts[1].Y // 1, pts[2].X // 1, size, textColor, distStuds, meta, self._frameCount)
end

function SIXSEVENESP:DrawModel(model, flags, opts, meta, rootScreenPos, rootOnScreen)
	local rSX, rSY, rDepth
	if rootScreenPos ~= nil then
		rSX, rSY, rDepth = rootScreenPos.X, rootScreenPos.Y, rootScreenPos.Z
	end
	local hasBox = self:_compute2DBoxBounds(model, meta, rSX, rSY, rDepth, rootOnScreen)
	local cfg    = self.Config
	local color  = (opts and opts.Color) or cfg.Color

	if flags.Box and hasBox then
		self:_draw2DBoxFast(meta.boxX1, meta.boxY1, meta.boxX2, meta.boxY2, color)
	end

	if flags.Box3D then
		local cxArr, cyArr, valid = self:_compute3DBoxScalarCorners(model, meta)
		if cxArr then
			local b3dCol = (opts and (opts.Box3DColor or opts.Color)) or cfg.Box3DColor
			self:_draw3DBoxFast(cxArr, cyArr, valid, b3dCol)
		end
	end

	if flags.Tracer then
		local origin = (opts and opts.TracerOrigin) or cfg.TracerOrigin
		local pivot  = (opts and opts.Pivot) or meta.pivot
		self:_drawTracerFast(hasBox, meta.boxX1, meta.boxX2, meta.boxY2, pivot, origin, color)
	end

	if not hasBox then
		if cfg.UseOffscreenPoint then
			local pivot = (opts and opts.Pivot) or meta.pivot
			self:_drawOffscreenArrowFast(pivot, color)
		end
		return
	end

	local frame = self._frameCount
	if flags.Skeleton then
		local skelCol = (opts and (opts.SkeletonColor or opts.Color)) or cfg.SkeletonColor
		self:_drawSkeletonFast(model, meta, skelCol, frame)
	end

	if flags.Health then
		local fullCol  = (opts and opts.HealthColor) or cfg.HealthColor
		local emptyCol = (opts and opts.EmptyColor)  or cfg.EmptyColor
		self:_drawHealthFast(meta.boxX1, meta.boxY1, meta.boxY2, fullCol, emptyCol, meta, frame)
	end

	if flags.Label then
		local size      = (opts and opts.Size) or cfg.TextSize
		local textColor = (opts and opts.TextColor) or cfg.TextColor
		local distStuds = (cfg.ShowDistance and opts) and opts.DistStuds or nil
		self:_drawLabelFast(model, meta.boxX1, meta.boxY1, meta.boxX2, size, textColor, distStuds, meta, frame)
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

function SIXSEVENESP:RenderStep(dt)
	local cam = Workspace.CurrentCamera
	self._camCache = cam
	if not cam then
		self._frameCam = nil
		self._hasMat   = false
		self._pool:BeginFrame()
		self._pool:EndFrame()
		return
	end

	local camCF = cam.CFrame
	local vp    = cam.ViewportSize
	local fov   = cam.FieldOfView or 70

	if type(dt) == "number" and dt > 0 and dt < 0.5 then
		local ema = self._emaDt
		ema = ema + (dt - ema) * 0.12
		self._emaDt = ema

		if not self._forceNextFrame
			and ema < HIGH_FPS_THRESHOLD_DT
			and camCF == self._lastRenderedCamCF
			and vp == self._lastRenderedVP
			and fov == self._lastRenderedFOV then
			local accum = self._stationaryAccum + dt
			if accum < STATIONARY_MIN_DT then
				self._stationaryAccum = accum
				return
			end
		end
	end

	self._stationaryAccum   = 0
	self._forceNextFrame    = false
	self._lastRenderedCamCF = camCF
	self._lastRenderedVP    = vp
	self._lastRenderedFOV   = fov

	local frame = self._frameCount + 1
	self._frameCount = frame

	self._pool:BeginFrame()

	self._initDoneThisFrame      = 0
	self._occlusionDoneThisFrame = 0
	self._frameMousePos          = nil

	local vpX, vpY = vp.X, vp.Y
	local fovMode  = cam.FieldOfViewMode
	if vpX ~= self._cachedVPX or vpY ~= self._cachedVPY or fov ~= self._cachedFOV or fovMode ~= self._cachedFOVMode then
		self._cachedVPX     = vpX
		self._cachedVPY     = vpY
		self._cachedFOV     = fov
		self._cachedFOVMode = fovMode

		local halfTan = math_tan(math_rad(math_clamp(fov, 1, 179) * 0.5))
		local refAxis = vpY
		if fovMode == FOV_DIAGONAL then
			refAxis = math_sqrt(vpX * vpX + vpY * vpY)
		elseif fovMode == FOV_MAX_AXIS then
			refAxis = math_max(vpX, vpY)
		end

		self._cachedFocalLen     = halfTan > 0 and ((refAxis * 0.5) / halfTan) or 500
		self._cachedCenter       = Vector2_new(vpX * 0.5, vpY * 0.5)
		self._cachedTracerBottom = Vector2_new((vpX * 0.5) // 1, (vpY - 10) // 1)
	end

	local cx, cy, cz, r00, r01, r02, r10, r11, r12, r20, r21, r22 = camCF:GetComponents()
	self._camX   = cx;  self._camY = cy;  self._camZ = cz
	self._r00    = r00; self._r10  = r10; self._r20  = r20
	self._r01    = r01; self._r11  = r11; self._r21  = r21
	self._r02    = r02; self._r12  = r12; self._r22  = r22
	self._vpX    = vpX; self._vpY  = vpY
	self._halfWX = vpX * 0.5
	self._halfHY = vpY * 0.5
	self._focal  = self._cachedFocalLen
	self._hasMat = true

	local camPos            = camCF.Position
	self._frameCam          = cam
	self._frameCamCF        = camCF
	self._frameCamPos       = camPos
	self._frameVP           = vp
	self._frameCenter       = self._cachedCenter
	self._frameFocalLen     = self._cachedFocalLen
	self._frameTracerOrigin = self._cachedTracerBottom

	local cfg     = self.Config
	local lod     = cfg.LOD
	local baseOcc = math_max(1, lod.OcclusionFrequency or 4)
	local baseMax = cfg.MaxOcclusionChecksPerFrame or 15
	local emaDt   = self._emaDt

	local worldStride, boneStride
	if emaDt < ULTRA_FPS_THRESHOLD_DT then
		worldStride = 2
		boneStride  = 3
		self._effectiveOccFreq      = baseOcc * 2
		self._effectiveMaxOcclusion = baseMax
	elseif emaDt < FAST_FPS_THRESHOLD_DT then
		worldStride = 1
		boneStride  = 2
		self._effectiveOccFreq      = baseOcc
		self._effectiveMaxOcclusion = baseMax
	elseif emaDt <= PRESSURE_THRESHOLD_DT then
		worldStride = 1
		boneStride  = 1
		self._effectiveOccFreq      = baseOcc
		self._effectiveMaxOcclusion = baseMax
	else
		worldStride = 2
		boneStride  = 2
		self._effectiveOccFreq      = baseOcc * 2
		self._effectiveMaxOcclusion = math_max(4, baseMax // 2)
	end
	self._worldStride = worldStride
	self._boneStride  = boneStride

	local localChar    = self:GetLocalCharacter()
	local filterLocal  = cfg.FilterLocalCharacter
	local autoUntrack  = cfg.AutoUntrackMissing
	local maxInit      = cfg.MaxInitPerFrame
	local canDrawFn    = cfg.CanDraw
	local useOffscreen = cfg.UseOffscreenPoint
	local offTracer    = cfg.TracerOnOffscreen
	local showDist     = cfg.ShowDistance

	local cfgColor     = cfg.Color
	local cfgBox3DCol  = cfg.Box3DColor
	local cfgSkelCol   = cfg.SkeletonColor
	local cfgHealthCol = cfg.HealthColor
	local cfgEmptyCol  = cfg.EmptyColor
	local cfgTextCol   = cfg.TextColor
	local cfgTextSize  = cfg.TextSize
	local cfgTracerOrg = cfg.TracerOrigin

	local maxDistSq    = lod.MaxDistance    * lod.MaxDistance
	local nearDistSq   = lod.NearDistance   * lod.NearDistance
	local mediumDistSq = lod.MediumDistance * lod.MediumDistance
	local flagsTable   = cfg.Flags
	local flagsNear    = flagsTable.Near
	local flagsMed     = flagsTable.Medium
	local flagsFar     = flagsTable.Far

	local toUntrack = self._toUntrack
	local untrackN  = 0
	local metaMap   = self._meta

	for model in self._tracked do
		if not model or model.Parent == nil then
			if autoUntrack then
				untrackN = untrackN + 1
				toUntrack[untrackN] = model
			end
		elseif not (filterLocal and model == localChar) then
			local meta = metaMap[model]
			if not meta then
				if self._initDoneThisFrame < maxInit then
					meta = self:GetMeta(model)
					if meta then
						self._initDoneThisFrame = self._initDoneThisFrame + 1
					end
				end
			end

			if meta then
				local root = meta.root
				if not root or root.Parent == nil then
					local allowDeep = (frame - meta.noFallbackRootAt) >= 60
					root = resolveCharacterRoot(model, allowDeep)
					if not root and allowDeep then
						meta.noFallbackRootAt = frame
					end
					meta.root           = root
					meta.rootWorldFrame = -100
				end

				if root then
					if not canDrawFn or canDrawFn(model) ~= false then
						local rootCF = meta.rootCF
						if not rootCF or worldStride <= 1 or ((frame + meta.stagger) % worldStride == 0) then
							rootCF              = root.CFrame
							meta.rootCF         = rootCF
							meta.rootPos        = rootCF.Position
							meta.rootWorldFrame = frame
						end

						local pivot  = meta.rootPos
						local px, py, pz = pivot.X, pivot.Y, pivot.Z
						local dx     = px - cx
						local dy     = py - cy
						local dz     = pz - cz
						local distSq = dx * dx + dy * dy + dz * dz

						if distSq <= maxDistSq then
							local flags
							if distSq <= nearDistSq then
								flags = flagsNear
							elseif distSq <= mediumDistSq then
								flags = flagsMed
							else
								flags = flagsFar
							end
							meta.pivot = pivot

							if flags.Health and (not meta.hum or meta.hum.Parent == nil) then
								if frame - meta.humCheckFrame >= 45 then
									meta.humCheckFrame = frame
									meta.hum           = model:FindFirstChildOfClass("Humanoid")
								end
							end

							local rootSX, rootSY, rootDepth, rootOnScreen = self:_projectScalars(px, py, pz)
							local potentiallyOnScreen = (rootOnScreen and rootDepth > 0) or flags.Box3D

							local obstructed = false
							if potentiallyOnScreen then
								obstructed = self:IsObstructedThrottled(pivot, model, localChar, meta, frame)
							end

							if not obstructed and (potentiallyOnScreen or useOffscreen or (flags.Tracer and offTracer)) then
								local hasBox = self:_compute2DBoxBounds(model, meta, rootSX, rootSY, rootDepth, rootOnScreen)

								if flags.Box and hasBox then
									self:_draw2DBoxFast(meta.boxX1, meta.boxY1, meta.boxX2, meta.boxY2, cfgColor)
								end

								if flags.Box3D then
									local cxArr, cyArr, valid = self:_compute3DBoxScalarCorners(model, meta)
									if cxArr then
										self:_draw3DBoxFast(cxArr, cyArr, valid, cfgBox3DCol)
									end
								end

								if flags.Tracer then
									self:_drawTracerFast(hasBox, meta.boxX1, meta.boxX2, meta.boxY2, pivot, cfgTracerOrg, cfgColor)
								end

								if not hasBox then
									if useOffscreen then
										self:_drawOffscreenArrowFast(pivot, cfgColor)
									end
								else
									if flags.Skeleton then
										self:_drawSkeletonFast(model, meta, cfgSkelCol, frame)
									end

									if flags.Health then
										self:_drawHealthFast(meta.boxX1, meta.boxY1, meta.boxY2, cfgHealthCol, cfgEmptyCol, meta, frame)
									end

									if flags.Label then
										local distStuds = showDist and ((math_sqrt(distSq) + 0.5) // 1) or nil
										self:_drawLabelFast(model, meta.boxX1, meta.boxY1, meta.boxX2, cfgTextSize, cfgTextCol, distStuds, meta, frame)
									end
								end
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
	self._hasMat   = false
	self._pool:EndFrame()
end

function SIXSEVENESP:Start()
	if self._destroyed or self._running then return end
	self._running         = true
	self._forceNextFrame  = true
	self._stationaryAccum = 0

	local renderSignal = RunService.PreRender or RunService.RenderStepped
	self._connections.Render = renderSignal:Connect(function(dt)
		if self.Enabled and not self._destroyed then
			self:RenderStep(dt)
		end
	end)
end

function SIXSEVENESP:Stop()
	if not self._running then
		self._pool:Reset()
		return
	end
	self._running = false
	for _, conn in self._connections do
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
