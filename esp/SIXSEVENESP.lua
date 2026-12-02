local cloneref  = type(cloneref) == "function" and cloneref or function(obj) return obj end
local globalEnv = type(getgenv) == "function" and getgenv() or _G

local Players          = cloneref(game:GetService("Players"))
local RunService       = cloneref(game:GetService("RunService"))
local UserInputService = cloneref(game:GetService("UserInputService"))
local Workspace        = cloneref(game:GetService("Workspace"))

local FOV_DIAGONAL = Enum.FieldOfViewMode.Diagonal
local FOV_MAX_AXIS = Enum.FieldOfViewMode.MaxAxis

local localPlayer = Players.LocalPlayer
if not localPlayer then
	local conn
	conn = Players:GetPropertyChangedSignal("LocalPlayer"):Connect(function()
		localPlayer = Players.LocalPlayer
		if localPlayer and conn then
			conn:Disconnect()
			conn = nil
		end
	end)
end

local cachedLimbBlocked = nil
local function getLimbBlockedMap()
	if cachedLimbBlocked then
		return cachedLimbBlocked
	end
	local limbData = globalEnv.limbExtenderData
	local blocked  = limbData and limbData.limbBlocked
	if blocked then
		cachedLimbBlocked = blocked
	end
	return blocked
end

local function getPlayerCache()
	local limbData = globalEnv.limbExtenderData
	return limbData and limbData.playerCache or nil
end

local COLOR_OUTLINE         = Color3.fromRGB(0, 0, 0)
local COLOR_HEALTH_TRACK    = Color3.fromRGB(15, 15, 15)
local DEFAULT_RIG_BBOX_SIZE = Vector3.new(4, 5.5, 2)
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
	Color                = Color3.fromRGB(255, 50, 50),
	Box3DColor           = Color3.fromRGB(255, 50, 50),
	HealthColor          = Color3.fromRGB(9, 255, 0),
	EmptyColor           = Color3.fromRGB(255, 0, 0),
	SkeletonColor        = Color3.fromRGB(255, 157, 0),
	TextColor            = Color3.fromRGB(255, 255, 255),
	TextSize             = 16,
	ShowDistance         = false,
	UseOffscreenPoint    = true,
	OffscreenMaxDistance = 500,
	FilterLocalCharacter = true,
	AutoUntrackMissing   = true,

	LOD          = DEFAULT_LOD,
	Flags        = DEFAULT_FLAGS,
	SkeletonMaps = DEFAULT_SKELETON_MAPS,

	CanDraw                    = nil,
	HealthResolver             = nil,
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
	local copy = table.clone(src)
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

	local blocked = getLimbBlockedMap()
	if not blocked then
		local _, bbSize = model:GetBoundingBox()
		if bbSize and bbSize.Magnitude > 0.1 and bbSize.Magnitude < 60 then
			return bbSize
		end
		return DEFAULT_RIG_BBOX_SIZE
	end

	local basisCF = root and root.CFrame or model:GetPivot()
	if not basisCF or type(basisCF.PointToObjectSpace) ~= "function" then
		return DEFAULT_RIG_BBOX_SIZE
	end

	local descs          = model:GetDescendants()
	local hasBlockedPart = false
	local minX, minY, minZ =  math.huge,  math.huge,  math.huge
	local maxX, maxY, maxZ = -math.huge, -math.huge, -math.huge
	local count = 0

	for i = 1, #descs do
		local part = descs[i]
		if part:IsA("BasePart") then
			local entry = blocked[part]
			if entry then
				hasBlockedPart = true
			end
			if not part:FindFirstAncestorWhichIsA("Accoutrement")
				and not part:FindFirstAncestorWhichIsA("Tool") then
				local sz  = (entry and entry.OriginalSize) or part.Size
				local rel = basisCF:PointToObjectSpace(part.Position)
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
	end

	if not hasBlockedPart then
		local _, bbSize = model:GetBoundingBox()
		if bbSize and bbSize.Magnitude > 0.1 and bbSize.Magnitude < 60 then
			return bbSize
		end
		return DEFAULT_RIG_BBOX_SIZE
	end

	if count > 0 then
		local computed = Vector3.new(
			math.clamp(maxX - minX, 0.5, 40),
			math.clamp(maxY - minY, 0.5, 40),
			math.clamp(maxZ - minZ, 0.5, 40)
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

	local ok, obj = pcall(Drawing.new, rawType)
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

local function setSlotLine(slot, x1, y1, v1, x2, y2, v2, color)
	local raw = slot.raw
	if slot.x1 ~= x1 or slot.y1 ~= y1 then
		slot.x1  = x1
		slot.y1  = y1
		raw.From = v1 or Vector2.new(x1, y1)
	end
	if slot.x2 ~= x2 or slot.y2 ~= y2 then
		slot.x2 = x2
		slot.y2 = y2
		raw.To  = v2 or Vector2.new(x2, y2)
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

local function setSlotSquare(slot, x, y, posVec, w, h, sizeVec, color)
	local raw = slot.raw
	if slot.x1 ~= x or slot.y1 ~= y then
		slot.x1      = x
		slot.y1      = y
		raw.Position = posVec or Vector2.new(x, y)
	end
	if slot.x2 ~= w or slot.y2 ~= h then
		slot.x2  = w
		slot.y2  = h
		raw.Size = sizeVec or Vector2.new(w, h)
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

local function setSlotTriangle(slot, ax, ay, pA, bx, by, pB, cx, cy, pC, color)
	local raw = slot.raw
	if slot.x1 ~= ax or slot.y1 ~= ay then
		slot.x1    = ax
		slot.y1    = ay
		raw.PointA = pA or Vector2.new(ax, ay)
	end
	if slot.x2 ~= bx or slot.y2 ~= by then
		slot.x2    = bx
		slot.y2    = by
		raw.PointB = pB or Vector2.new(bx, by)
	end
	if slot.x3 ~= cx or slot.y3 ~= cy then
		slot.x3    = cx
		slot.y3    = cy
		raw.PointC = pC or Vector2.new(cx, cy)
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
		raw.Position = Vector2.new(cx, y)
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

local function newBucket(kind)
	return { Kind = kind, Slots = {}, Counter = 1, PrevHighWater = 0 }
end

local function acquireBucketSlot(bucket)
	local idx  = bucket.Counter
	local slot = bucket.Slots[idx]
	if not slot then
		slot = createDrawingSlot(bucket.Kind)
		if not slot then return nil end
		bucket.Slots[idx] = slot
	end
	bucket.Counter = idx + 1
	return slot
end

local Pool = {}
Pool.__index = Pool

function Pool.new()
	local line         = newBucket("Line")
	local healthBg     = newBucket("HealthBg")
	local healthFill   = newBucket("HealthFill")
	local text         = newBucket("Text")
	local boxOutline   = newBucket("BoxOutline")
	local boxInline    = newBucket("BoxInline")
	local triangle     = newBucket("Triangle")
	local arrowOutline = newBucket("ArrowOutline")

	return setmetatable({
		Line         = line,
		HealthBg     = healthBg,
		HealthFill   = healthFill,
		Text         = text,
		BoxOutline   = boxOutline,
		BoxInline    = boxInline,
		Triangle     = triangle,
		ArrowOutline = arrowOutline,
		_all         = { line, healthBg, healthFill, text, boxOutline, boxInline, triangle, arrowOutline },
	}, Pool)
end

function Pool:BeginFrame()
	local all = self._all
	for i = 1, #all do
		local bucket = all[i]
		bucket.PrevHighWater = bucket.Counter - 1
		bucket.Counter       = 1
	end
end

function Pool:EndFrame()
	local all = self._all
	for i = 1, #all do
		local bucket = all[i]
		local used   = bucket.Counter - 1
		local prev   = bucket.PrevHighWater
		local slots  = bucket.Slots
		for j = used + 1, prev do
			local slot = slots[j]
			if slot and slot.vis then
				slot.vis         = false
				slot.raw.Visible = false
			end
		end
	end
end

function Pool:Reset()
	local all = self._all
	for i = 1, #all do
		local bucket = all[i]
		bucket.Counter       = 1
		bucket.PrevHighWater = 0
		local slots = bucket.Slots
		for j = 1, #slots do
			local slot = slots[j]
			if slot and slot.vis then
				slot.vis         = false
				slot.raw.Visible = false
			end
		end
	end
end

function Pool:Destroy()
	local all = self._all
	for i = 1, #all do
		local slots = all[i].Slots
		for j = 1, #slots do
			local slot = slots[j]
			if slot then
				destroyDrawingObject(slot.raw)
			end
		end
		table.clear(slots)
	end
	table.clear(all)
end

local scratchChildPartMap = {}
local scratchPartToIdx    = {}

local function buildBoneGraphFromMap(model, map, childrenMapBuilt)
	local parts = {}
	local links = {}
	if not map then return parts, links end

	if not childrenMapBuilt then
		table.clear(scratchChildPartMap)
		local children = model:GetChildren()
		for i = 1, #children do
			local ch = children[i]
			if ch:IsA("BasePart") then
				scratchChildPartMap[ch.Name] = ch
			end
		end
	end

	table.clear(scratchPartToIdx)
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

	table.clear(scratchPartToIdx)
	return parts, links
end

local function resolveBoneGraphForModel(model, hum, maps)
	if not maps then return {}, {} end
	table.clear(scratchChildPartMap)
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
		table.clear(scratchChildPartMap)
		return parts, links
	end

	parts, links = buildBoneGraphFromMap(model, maps.R15, true)
	if #links == 0 then
		parts, links = buildBoneGraphFromMap(model, maps.R6, true)
	end
	table.clear(scratchChildPartMap)
	return parts, links
end

local scratchCornerX  = { 0, 0, 0, 0, 0, 0, 0, 0 }
local scratchCornerY  = { 0, 0, 0, 0, 0, 0, 0, 0 }
local scratchCornerV  = { false, false, false, false, false, false, false, false }
local scratchValid    = { false, false, false, false, false, false, false, false }
local scratchBoneSX   = {}
local scratchBoneSY   = {}
local scratchBoneOK   = {}
local scratchBoneVec  = {}
local staggerCounter  = 0

local camX, camY, camZ = 0, 0, 0
local r00, r01, r02    = 1, 0, 0
local r10, r11, r12    = 0, 1, 0
local r20, r21, r22    = 0, 0, 1
local vpX, vpY         = 0, 0
local halfWX, halfHY   = 0, 0
local focal            = 500

local SIXSEVENESP = {}
SIXSEVENESP.__index = SIXSEVENESP

local function isCharacterModel(model)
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
	self._models          = {}
	self._metas           = {}
	self._index           = {}
	self._count           = 0
	self._hadTargets      = false
	self._meta            = {}
	self._hintRoot        = setmetatable({}, { __mode = "k" })
	self._hintHum         = setmetatable({}, { __mode = "k" })
	self._toUntrack       = {}
	self._customLocalChar = nil
	self._pool            = Pool.new()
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
	self._cachedTracerBottom = Vector2.new(0, 0)
	self._cachedTracerTopX   = 0
	self._camPosVec          = nil

	self._worldStride            = 1
	self._boneStride             = 1
	self._effectiveOccFreq       = 4
	self._effectiveMaxOcclusion  = 15
	self._initDoneThisFrame      = 0
	self._occlusionDoneThisFrame = 0

	return self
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
	return localPlayer and localPlayer.Character or nil
end

function SIXSEVENESP:_resetHealthCache()
	local metas = self._metas
	for i = 1, self._count do
		local meta = metas[i]
		if meta then
			meta._healthPctInt = -1
		end
	end
end

function SIXSEVENESP:SetOptions(options)
	if self._destroyed or type(options) ~= "table" then return end
	local wasEnabled = self.Enabled
	if options.TextResolver ~= nil and options.TextResolver ~= self.Config.TextResolver then
		self._labelEpoch = self._labelEpoch + 1
	end
	local resetHealth = options.HealthResolver ~= nil and options.HealthResolver ~= self.Config.HealthResolver
	mergeDeep(self.Config, options)
	if resetHealth then
		self:_resetHealthCache()
	end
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
	elseif key == "HealthResolver" and value ~= self.Config.HealthResolver then
		self:_resetHealthCache()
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

function SIXSEVENESP:Track(model, rootOrHint, humHint)
	if self._destroyed then
		return false, "ESP instance is destroyed"
	end
	if typeof(model) ~= "Instance" or not model:IsA("Model") or not model.Parent then
		return false, "Model is not in Workspace"
	end
	if self.Config.AutoUntrackMissing and not model:IsDescendantOf(Workspace) then
		return false, "Model is not in Workspace"
	end

	local rHint = nil
	local hHint = nil
	if type(rootOrHint) == "table" then
		rHint = rootOrHint.root
		hHint = rootOrHint.hum
	else
		rHint = rootOrHint
		hHint = humHint
	end

	local hasValidRoot = typeof(rHint) == "Instance" and rHint:IsA("BasePart") and rHint.Parent ~= nil
	if not hasValidRoot then
		if not isCharacterModel(model) then
			return false, "Model is not a valid character rig"
		end
	else
		self._hintRoot[model] = rHint
		local existingMeta = self._meta[model]
		if existingMeta and (not existingMeta.root or existingMeta.root.Parent == nil) then
			existingMeta.root = rHint
		end
	end

	if typeof(hHint) == "Instance" and hHint:IsA("Humanoid") and hHint.Parent ~= nil then
		self._hintHum[model] = hHint
		local existingMeta = self._meta[model]
		if existingMeta and (not existingMeta.hum or existingMeta.hum.Parent == nil) then
			existingMeta.hum = hHint
		end
	end

	if not self._index[model] then
		local idx = self._count + 1
		self._count        = idx
		self._models[idx]  = model
		self._metas[idx]   = self._meta[model] or false
		self._index[model] = idx
	end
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
	local idx = self._index[model]
	if idx then
		self._index[model] = nil
		local count  = self._count
		local models = self._models
		local metas  = self._metas
		if idx ~= count then
			local moved = models[count]
			models[idx]        = moved
			metas[idx]         = metas[count]
			self._index[moved] = idx
		end
		models[count] = nil
		metas[count]  = nil
		self._count   = count - 1
		self._forceNextFrame = true
	end
	self._meta[model]     = nil
	self._hintRoot[model] = nil
	self._hintHum[model]  = nil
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
	table.clear(self._models)
	table.clear(self._metas)
	table.clear(self._index)
	self._count = 0
	table.clear(self._meta)
	table.clear(self._hintRoot)
	table.clear(self._hintHum)
	self._forceNextFrame = true
end

function SIXSEVENESP:GetMeta(model)
	local meta = self._meta[model]
	if meta then
		return meta
	end

	local hintRoot = self._hintRoot[model]
	local hintHum  = self._hintHum[model]
	self._hintRoot[model] = nil
	self._hintHum[model]  = nil

	local root = (hintRoot and hintRoot.Parent ~= nil) and hintRoot or resolveCharacterRoot(model, true)
	if not root then
		return nil
	end

	local hum               = (hintHum and hintHum.Parent ~= nil) and hintHum or model:FindFirstChildOfClass("Humanoid")
	local boneParts, links  = resolveBoneGraphForModel(model, hum, self.Config.SkeletonMaps)
	local freq              = math.max(1, self.Config.LOD.OcclusionFrequency or 4)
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
		px                = 0,
		py                = 0,
		pz                = 0,
		ux                = 0,
		uy                = 1,
		uz                = 0,
		rootWorldFrame    = -100,
		noFallbackRootAt  = 0,
		staticBBoxSize    = staticBBoxSize,
		hasResizedLimb    = false,
		boxOffX           = 0,
		boxOffY           = 0,
		boxOffZ           = 0,
		boxSizeX          = staticBBoxSize.X,
		boxSizeY          = staticBBoxSize.Y,
		boxSizeZ          = staticBBoxSize.Z,
		occluded          = false,
		occludeAt         = -freq + math.random(0, freq - 1),
		ignoreList        = { model, nil },
		_lastIgnoredLocal = false,
		_maxHealth        = 100,
		_maxHealthFrame   = -100,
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
	}

	self._meta[model] = meta
	local idx = self._index[model]
	if idx then
		self._metas[idx] = meta
	end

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

local function projectScalars(px, py, pz)
	local dx    = px - camX
	local dy    = py - camY
	local dz    = pz - camZ
	local depth = -(dx * r02 + dy * r12 + dz * r22)
	if depth <= 0 then
		return 0, 0, depth, false
	end
	local scale = focal / depth
	local sx    = halfWX + (dx * r00 + dy * r10 + dz * r20) * scale
	local sy    = halfHY - (dx * r01 + dy * r11 + dz * r21) * scale
	local ok    = sx >= 0 and sx <= vpX and sy >= 0 and sy <= vpY
	return sx, sy, depth, ok
end

local function computeScreenDirectionXYZ(px, py, pz)
	local dx  = px - camX
	local dy  = py - camY
	local dz  = pz - camZ
	local rx  = dx * r00 + dy * r10 + dz * r20
	local ry  = -(dx * r01 + dy * r11 + dz * r21)
	local len = math.sqrt(rx * rx + ry * ry)
	if len == 0 then
		return halfWX, halfHY, 0, -1
	end
	local inv = 1 / len
	return halfWX, halfHY, rx * inv, ry * inv
end

local function compute2DBoxBounds(size, px, py, pz, ux, uy, uz, rootDepth, rootOnScreen)
	if not rootOnScreen or rootDepth <= 0 then
		return false, 0, 0, 0, 0
	end

	local halfH = size.Y * 0.5
	local hx, hy, hz = ux * halfH, uy * halfH, uz * halfH

	local topX, topY, topZ = projectScalars(px + hx, py + hy, pz + hz)
	local botX, botY, botZ = projectScalars(px - hx, py - hy, pz - hz)

	if topZ <= 0 or botZ <= 0 then
		return false, 0, 0, 0, 0
	end

	local height   = math.abs(topY - botY)
	local minProjH = (size.X * 0.5) * focal / rootDepth
	if height < minProjH then
		height = minProjH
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

	return true, x1, y1, x2, y2
end

local function projectBoxCorner(idx, wx, wy, wz)
	local sx, sy, depth, onScr = projectScalars(wx, wy, wz)
	local isOk = onScr and depth > 0
	scratchCornerX[idx] = sx // 1
	scratchCornerY[idx] = sy // 1
	scratchValid[idx]   = isOk
	return isOk
end

local function compute3DBoxScalarCorners(cframe, size)
	local center = cframe.Position
	local hx     = cframe.XVector * (size.X * 0.5)
	local hy     = cframe.YVector * (size.Y * 0.5)
	local hz     = cframe.ZVector * (size.Z * 0.5)

	local nx = center - hx
	local px = center + hx

	local nxx, nxy, nxz = nx.X, nx.Y, nx.Z
	local pxx, pxy, pxz = px.X, px.Y, px.Z
	local hyx, hyy, hyz = hy.X, hy.Y, hy.Z
	local hzx, hzy, hzz = hz.X, hz.Y, hz.Z

	local anyVisible = projectBoxCorner(1, nxx - hyx - hzx, nxy - hyy - hzy, nxz - hyz - hzz)
	if projectBoxCorner(2, nxx + hyx - hzx, nxy + hyy - hzy, nxz + hyz - hzz) then anyVisible = true end
	if projectBoxCorner(3, nxx + hyx + hzx, nxy + hyy + hzy, nxz + hyz + hzz) then anyVisible = true end
	if projectBoxCorner(4, nxx - hyx + hzx, nxy - hyy + hzy, nxz - hyz + hzz) then anyVisible = true end
	if projectBoxCorner(5, pxx - hyx - hzx, pxy - hyy - hzy, pxz - hyz - hzz) then anyVisible = true end
	if projectBoxCorner(6, pxx + hyx - hzx, pxy + hyy - hzy, pxz + hyz - hzz) then anyVisible = true end
	if projectBoxCorner(7, pxx + hyx + hzx, pxy + hyy + hzy, pxz + hyz + hzz) then anyVisible = true end
	if projectBoxCorner(8, pxx - hyx + hzx, pxy - hyy + hzy, pxz - hyz + hzz) then anyVisible = true end

	if not anyVisible then return nil end
	return scratchCornerX, scratchCornerY, scratchValid
end

local function updateUnionOBB(meta, model, rootCF, playerCache)
	local entry = playerCache and playerCache[model]
	local limb  = entry and entry.Limb
	if not (limb and limb.Parent ~= nil) then
		meta.hasResizedLimb = false
		return
	end

	local limbSize = entry._appliedSize or entry.TargetSize or limb.Size
	if not limbSize then
		meta.hasResizedLimb = false
		return
	end

	local relCF = rootCF:ToObjectSpace(limb.CFrame)
	local lx, ly, lz, m00, m01, m02, m10, m11, m12, m20, m21, m22 = relCF:GetComponents()

	local hx, hy, hz = limbSize.X * 0.5, limbSize.Y * 0.5, limbSize.Z * 0.5
	local ex = math.abs(m00) * hx + math.abs(m01) * hy + math.abs(m02) * hz
	local ey = math.abs(m10) * hx + math.abs(m11) * hy + math.abs(m12) * hz
	local ez = math.abs(m20) * hx + math.abs(m21) * hy + math.abs(m22) * hz

	local baseSize = meta.staticBBoxSize or DEFAULT_RIG_BBOX_SIZE
	local bhx, bhy, bhz = baseSize.X * 0.5, baseSize.Y * 0.5, baseSize.Z * 0.5

	local minX = math.min(-bhx, lx - ex)
	local maxX = math.max( bhx, lx + ex)
	local minY = math.min(-bhy, ly - ey)
	local maxY = math.max( bhy, ly + ey)
	local minZ = math.min(-bhz, lz - ez)
	local maxZ = math.max( bhz, lz + ez)

	meta.boxOffX = (minX + maxX) * 0.5
	meta.boxOffY = (minY + maxY) * 0.5
	meta.boxOffZ = (minZ + maxZ) * 0.5
	meta.boxSizeX = maxX - minX
	meta.boxSizeY = maxY - minY
	meta.boxSizeZ = maxZ - minZ
	meta.hasResizedLimb = true
end

local function projectOBBCorners(rootCF, offX, offY, offZ, sizeX, sizeY, sizeZ)
	local rx, ry, rz, x0, y0, z0, x1, y1, z1, x2, y2, z2 = rootCF:GetComponents()
	local cx = rx + x0 * offX + y0 * offY + z0 * offZ
	local cy = ry + x1 * offX + y1 * offY + z1 * offZ
	local cz = rz + x2 * offX + y2 * offY + z2 * offZ

	local halfX, halfY, halfZ = sizeX * 0.5, sizeY * 0.5, sizeZ * 0.5
	local hxx, hxy, hxz = x0 * halfX, x1 * halfX, x2 * halfX
	local hyx, hyy, hyz = y0 * halfY, y1 * halfY, y2 * halfY
	local hzx, hzy, hzz = z0 * halfZ, z1 * halfZ, z2 * halfZ

	local nxx, nxy, nxz = cx - hxx, cy - hxy, cz - hxz
	local pxx, pxy, pxz = cx + hxx, cy + hxy, cz + hxz

	local any3D   = false
	local inFront = 0
	local minSX, maxSX =  math.huge, -math.huge
	local minSY, maxSY =  math.huge, -math.huge

	local function pushCorner(idx, wx, wy, wz)
		local sx, sy, depth, onScr = projectScalars(wx, wy, wz)
		local isOk = onScr and depth > 0
		scratchCornerX[idx] = sx // 1
		scratchCornerY[idx] = sy // 1
		scratchValid[idx]   = isOk
		if isOk then
			any3D = true
		end
		if depth > 0 then
			inFront = inFront + 1
			if sx < minSX then minSX = sx end
			if sx > maxSX then maxSX = sx end
			if sy < minSY then minSY = sy end
			if sy > maxSY then maxSY = sy end
		end
	end

	pushCorner(1, nxx - hyx - hzx, nxy - hyy - hzy, nxz - hyz - hzz)
	pushCorner(2, nxx + hyx - hzx, nxy + hyy - hzy, nxz + hyz - hzz)
	pushCorner(3, nxx + hyx + hzx, nxy + hyy + hzy, nxz + hyz + hzz)
	pushCorner(4, nxx - hyx + hzx, nxy - hyy + hzy, nxz - hyz + hzz)
	pushCorner(5, pxx - hyx - hzx, pxy - hyy - hzy, pxz - hyz - hzz)
	pushCorner(6, pxx + hyx - hzx, pxy + hyy - hzy, pxz + hyz - hzz)
	pushCorner(7, pxx + hyx + hzx, pxy + hyy + hzy, pxz + hyz + hzz)
	pushCorner(8, pxx - hyx + hzx, pxy - hyy + hzy, pxz - hyz + hzz)

	local has2D = false
	local bx1, by1, bx2, by2 = 0, 0, 0, 0
	if inFront > 0 then
		bx1 = math.clamp(minSX, -vpX, vpX * 2) // 1
		by1 = math.clamp(minSY, -vpY, vpY * 2) // 1
		bx2 = math.clamp(maxSX, -vpX, vpX * 2) // 1
		by2 = math.clamp(maxSY, -vpY, vpY * 2) // 1
		if bx2 >= 0 and bx1 <= vpX and by2 >= 0 and by1 <= vpY then
			if bx2 < bx1 + 2 then bx2 = bx1 + 2 end
			if by2 < by1 + 2 then by2 = by1 + 2 end
			has2D = true
		end
	end

	return has2D, bx1, by1, bx2, by2, any3D
end

function SIXSEVENESP:IsObstructedThrottled(px, py, pz, model, localChar, meta, frame)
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

	local dx = px - camX
	local dy = py - camY
	local dz = pz - camZ
	if (dx * dx + dy * dy + dz * dz) < 0.000001 then
		meta.occluded = false
		return false
	end

	local camPos = self._camPosVec
	if not camPos then
		camPos = Vector3.new(camX, camY, camZ)
		self._camPosVec = camPos
	end
	local dir = Vector3.new(dx, dy, dz)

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
			local blocked = getLimbBlockedMap()
			if not (blocked and blocked[hit]) then
				solid = hit.Transparency < 0.7
			end
		end
	end

	meta.occluded = solid
	return solid
end

function SIXSEVENESP:_drawOffscreenArrowFast(px, py, pz, color)
	local cx, cy, dirX, dirY = computeScreenDirectionXYZ(px, py, pz)
	if not cx then return end

	local radius = math.clamp(math.min(cx, cy) * RADAR_RADIUS_FACTOR, RADAR_MIN_RADIUS, RADAR_MAX_RADIUS)
	local tipX   = (cx + dirX * radius) // 1
	local tipY   = (cy + dirY * radius) // 1
	local baseX  = cx + dirX * (radius - ARROW_LENGTH)
	local baseY  = cy + dirY * (radius - ARROW_LENGTH)
	local perpX  = -dirY * ARROW_HALF_WIDTH
	local perpY  =  dirX * ARROW_HALF_WIDTH

	local bx  = (baseX + perpX) // 1
	local by  = (baseY + perpY) // 1
	local cx2 = (baseX - perpX) // 1
	local cy2 = (baseY - perpY) // 1

	local pool    = self._pool
	local outline = acquireBucketSlot(pool.ArrowOutline)
	local tri     = acquireBucketSlot(pool.Triangle)
	if tri then
		local pA, pB, pC
		if (outline and (outline.x1 ~= tipX or outline.y1 ~= tipY)) or (tri.x1 ~= tipX or tri.y1 ~= tipY) then
			pA = Vector2.new(tipX, tipY)
		end
		if (outline and (outline.x2 ~= bx or outline.y2 ~= by)) or (tri.x2 ~= bx or tri.y2 ~= by) then
			pB = Vector2.new(bx, by)
		end
		if (outline and (outline.x3 ~= cx2 or outline.y3 ~= cy2)) or (tri.x3 ~= cx2 or tri.y3 ~= cy2) then
			pC = Vector2.new(cx2, cy2)
		end
		if outline then
			setSlotTriangle(outline, tipX, tipY, pA, bx, by, pB, cx2, cy2, pC, nil)
		end
		setSlotTriangle(tri, tipX, tipY, pA, bx, by, pB, cx2, cy2, pC, color)
	else
		local l1 = acquireBucketSlot(pool.Line)
		local l2 = acquireBucketSlot(pool.Line)
		if l1 and l2 then
			local pTip = Vector2.new(tipX, tipY)
			setSlotLine(l1, tipX, tipY, pTip, bx, by, nil, color)
			setSlotLine(l2, tipX, tipY, pTip, cx2, cy2, nil, color)
		end
	end
end

function SIXSEVENESP:_draw2DBoxFast(x1, y1, x2, y2, color)
	local pool       = self._pool
	local boxOutline = acquireBucketSlot(pool.BoxOutline)
	local boxInline  = acquireBucketSlot(pool.BoxInline)
	if boxInline then
		local w = x2 - x1
		local h = y2 - y1
		local posVec, sizeVec
		if (boxOutline and (boxOutline.x1 ~= x1 or boxOutline.y1 ~= y1)) or (boxInline.x1 ~= x1 or boxInline.y1 ~= y1) then
			posVec = Vector2.new(x1, y1)
		end
		if (boxOutline and (boxOutline.x2 ~= w or boxOutline.y2 ~= h)) or (boxInline.x2 ~= w or boxInline.y2 ~= h) then
			sizeVec = Vector2.new(w, h)
		end
		if boxOutline then
			setSlotSquare(boxOutline, x1, y1, posVec, w, h, sizeVec, nil)
		end
		setSlotSquare(boxInline, x1, y1, posVec, w, h, sizeVec, color)
		return
	end

	local lineBucket = pool.Line
	local top = acquireBucketSlot(lineBucket)
	if not top then return end
	local tl = Vector2.new(x1, y1)
	local tr = Vector2.new(x2, y1)
	local bl = Vector2.new(x1, y2)
	local br = Vector2.new(x2, y2)
	setSlotLine(top, x1, y1, tl, x2, y1, tr, color)

	local bot = acquireBucketSlot(lineBucket)
	if bot then setSlotLine(bot, x1, y2, bl, x2, y2, br, color) end

	local lft = acquireBucketSlot(lineBucket)
	if lft then setSlotLine(lft, x1, y1, tl, x1, y2, bl, color) end

	local rgt = acquireBucketSlot(lineBucket)
	if rgt then setSlotLine(rgt, x2, y1, tr, x2, y2, br, color) end
end

function SIXSEVENESP:_draw3DBoxFast(cxArr, cyArr, valid, color)
	local lineBucket = self._pool.Line
	local cVec = scratchCornerV
	for i = 1, 8 do
		cVec[i] = false
	end

	for i = 1, 4 do
		local iNext     = i == 4 and 1 or i + 1
		local iBack     = i + 4
		local iBackNext = iNext + 4

		if valid[i] and valid[iNext] then
			local l1 = acquireBucketSlot(lineBucket)
			if l1 then
				local v1 = cVec[i]
				if not v1 then v1 = Vector2.new(cxArr[i], cyArr[i]); cVec[i] = v1 end
				local v2 = cVec[iNext]
				if not v2 then v2 = Vector2.new(cxArr[iNext], cyArr[iNext]); cVec[iNext] = v2 end
				setSlotLine(l1, cxArr[i], cyArr[i], v1, cxArr[iNext], cyArr[iNext], v2, color)
			end
		end

		if valid[i] and valid[iBack] then
			local l2 = acquireBucketSlot(lineBucket)
			if l2 then
				local v1 = cVec[i]
				if not v1 then v1 = Vector2.new(cxArr[i], cyArr[i]); cVec[i] = v1 end
				local v2 = cVec[iBack]
				if not v2 then v2 = Vector2.new(cxArr[iBack], cyArr[iBack]); cVec[iBack] = v2 end
				setSlotLine(l2, cxArr[i], cyArr[i], v1, cxArr[iBack], cyArr[iBack], v2, color)
			end
		end

		if valid[iBack] and valid[iBackNext] then
			local l3 = acquireBucketSlot(lineBucket)
			if l3 then
				local v1 = cVec[iBack]
				if not v1 then v1 = Vector2.new(cxArr[iBack], cyArr[iBack]); cVec[iBack] = v1 end
				local v2 = cVec[iBackNext]
				if not v2 then v2 = Vector2.new(cxArr[iBackNext], cyArr[iBackNext]); cVec[iBackNext] = v2 end
				setSlotLine(l3, cxArr[iBack], cyArr[iBack], v1, cxArr[iBackNext], cyArr[iBackNext], v2, color)
			end
		end
	end
end

function SIXSEVENESP:_resolveTracerOriginFrame(tracerOrigin)
	if tracerOrigin == nil or tracerOrigin == "Bottom" then
		local v = self._cachedTracerBottom
		return v.X, v.Y, v
	elseif tracerOrigin == "Center" then
		return halfWX // 1, halfHY // 1, nil
	elseif tracerOrigin == "Mouse" then
		local m = UserInputService:GetMouseLocation()
		local mx, my = m.X // 1, m.Y // 1
		return mx, my, Vector2.new(mx, my)
	elseif tracerOrigin == "Top" then
		return self._cachedTracerTopX, 10, nil
	elseif type(tracerOrigin) == "function" then
		local p = tracerOrigin()
		if p then
			local px, py = p.X // 1, p.Y // 1
			return px, py, Vector2.new(px, py)
		end
		return nil, nil, nil
	elseif typeof(tracerOrigin) == "Vector2" then
		return tracerOrigin.X // 1, tracerOrigin.Y // 1, tracerOrigin
	end
	return nil, nil, nil
end

function SIXSEVENESP:_drawTracerFast(hasBox, x1, x2, y2, px, py, pz, ox, oy, oVec, color)
	if not ox then return end
	local tx, ty
	if hasBox then
		tx = ((x1 + x2) * 0.5) // 1
		ty = y2
	elseif self.Config.TracerOnOffscreen then
		local sx, sy, _, onScreen = projectScalars(px, py, pz)
		if not onScreen and self.Config.UseOffscreenPoint then
			local cx, cy, dirX, dirY = computeScreenDirectionXYZ(px, py, pz)
			if cx then
				local sxLim = dirX ~= 0 and math.abs(math.max(1, cx) / dirX) or math.huge
				local syLim = dirY ~= 0 and math.abs(math.max(1, cy) / dirY) or math.huge
				local t = math.min(sxLim, syLim)
				tx = (cx + dirX * t) // 1
				ty = (cy + dirY * t) // 1
			end
		end
		if not tx then
			tx, ty = sx // 1, sy // 1
		end
	else
		return
	end

	local slot = acquireBucketSlot(self._pool.Line)
	if slot then
		setSlotLine(slot, ox, oy, oVec, tx, ty, nil, color)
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

	local sxArr  = scratchBoneSX
	local syArr  = scratchBoneSY
	local okArr  = scratchBoneOK
	local vecArr = scratchBoneVec

	for i = 1, numPart do
		vecArr[i] = false
		if boneAlive[i] then
			local sx, sy, depth, onScr = projectScalars(boneWX[i], boneWY[i], boneWZ[i])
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

	local lineBucket = self._pool.Line
	local numLinks   = #links
	for i = 1, numLinks, 2 do
		local a  = links[i]
		local b  = links[i + 1]
		local sa = okArr[a]
		local sb = okArr[b]
		if sa > 0 and sb > 0 and (sa == 2 or sb == 2) then
			local slot = acquireBucketSlot(lineBucket)
			if slot then
				local va = vecArr[a]
				if not va then va = Vector2.new(sxArr[a], syArr[a]); vecArr[a] = va end
				local vb = vecArr[b]
				if not vb then vb = Vector2.new(sxArr[b], syArr[b]); vecArr[b] = vb end
				setSlotLine(slot, sxArr[a], syArr[a], va, sxArr[b], syArr[b], vb, color)
			end
		end
	end
end

function SIXSEVENESP:_drawHealthFast(x1, y1, y2, fullColor, emptyColor, meta, frame, model)
	local healthResolver = self.Config.HealthResolver
	local hasResolver    = type(healthResolver) == "function"
	local hum            = meta.hum
	local hasHum         = hum ~= nil and hum.Parent ~= nil
	if not hasResolver and not hasHum then return end

	local wY = y2 - y1
	if wY <= 0 then return end

	local stride = self._boneStride
	local pctInt = meta._healthPctInt
	if pctInt < 0 or stride <= 1 or ((frame + meta.stagger) % stride == 0) then
		local curH, maxH
		if hasResolver then
			local okR, hVal, mVal = pcall(healthResolver, model, meta)
			if okR and type(hVal) == "number" and type(mVal) == "number" and mVal > 0 then
				curH, maxH = hVal, mVal
			end
		end
		if not curH and hasHum then
			curH = hum.Health
			maxH = meta._maxHealth
			if (frame - meta._maxHealthFrame) >= 30 or curH > maxH or maxH <= 0 then
				maxH = hum.MaxHealth
				meta._maxHealth      = maxH
				meta._maxHealthFrame = frame
			end
		end
		if type(curH) ~= "number" or type(maxH) ~= "number" or maxH <= 0 then
			meta._healthPctInt = -1
			return
		end
		local pct = math.clamp(curH / maxH, 0, 1)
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
	local bg   = acquireBucketSlot(pool.HealthBg)
	if bg then
		setSlotLine(bg, xPos, y1 - 1, nil, xPos, y2 + 1, nil, nil)
	end

	if pctInt > 0 then
		local bar = acquireBucketSlot(pool.HealthFill)
		if bar then
			local tipY = (y2 - wY * (pctInt * 0.01)) // 1
			setSlotLine(bar, xPos, tipY, nil, xPos, y2, nil, meta._healthColor or fullColor)
		end
	end
end

function SIXSEVENESP:_drawLabelFast(model, x1, y1, x2, textSize, textColor, distStuds, meta, frame)
	local slot = acquireBucketSlot(self._pool.Text)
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
			finalLabel     = string.format("%s [%dst]", baseLabel, distStuds)
			meta._fmtBase  = baseLabel
			meta._fmtDist  = distStuds
			meta._fmtLabel = finalLabel
		end
	else
		finalLabel = baseLabel
	end

	setSlotText(slot, finalLabel, cx, anchorY, textSize, textColor)
end

function SIXSEVENESP:RenderStep(dt)
	local count = self._count
	if count == 0 then
		if self._hadTargets then
			self._hadTargets = false
			self._pool:Reset()
		end
		return
	end
	self._hadTargets = true

	local cam = Workspace.CurrentCamera
	if not cam then
		self._camPosVec = nil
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

	local newVpX, newVpY = vp.X, vp.Y
	local fovMode        = cam.FieldOfViewMode
	if newVpX ~= self._cachedVPX or newVpY ~= self._cachedVPY or fov ~= self._cachedFOV or fovMode ~= self._cachedFOVMode then
		self._cachedVPX     = newVpX
		self._cachedVPY     = newVpY
		self._cachedFOV     = fov
		self._cachedFOVMode = fovMode

		local halfTan = math.tan(math.rad(math.clamp(fov, 1, 179) * 0.5))
		local refAxis = newVpY
		if fovMode == FOV_DIAGONAL then
			refAxis = math.sqrt(newVpX * newVpX + newVpY * newVpY)
		elseif fovMode == FOV_MAX_AXIS then
			refAxis = math.max(newVpX, newVpY)
		end

		self._cachedFocalLen     = halfTan > 0 and ((refAxis * 0.5) / halfTan) or 500
		self._cachedTracerTopX   = (newVpX * 0.5) // 1
		self._cachedTracerBottom = Vector2.new(self._cachedTracerTopX, (newVpY - 10) // 1)
	end

	camX, camY, camZ, r00, r01, r02, r10, r11, r12, r20, r21, r22 = camCF:GetComponents()
	vpX, vpY        = newVpX, newVpY
	halfWX, halfHY  = newVpX * 0.5, newVpY * 0.5
	focal           = self._cachedFocalLen
	self._camPosVec = nil

	local cfg     = self.Config
	local lod     = cfg.LOD
	local baseOcc = math.max(1, lod.OcclusionFrequency or 4)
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
		self._effectiveMaxOcclusion = math.max(4, baseMax // 2)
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
	local tracerOx, tracerOy, tracerOVec = self:_resolveTracerOriginFrame(cfg.TracerOrigin)

	local maxDistSq          = lod.MaxDistance    * lod.MaxDistance
	local offscreenMaxDist   = cfg.OffscreenMaxDistance
	local offscreenMaxDistSq = (type(offscreenMaxDist) == "number" and offscreenMaxDist > 0)
		and (offscreenMaxDist * offscreenMaxDist)
		or maxDistSq
	local nearDistSq         = lod.NearDistance   * lod.NearDistance
	local mediumDistSq = lod.MediumDistance * lod.MediumDistance
	local flagsTable   = cfg.Flags
	local flagsNear    = flagsTable.Near
	local flagsMed     = flagsTable.Medium
	local flagsFar     = flagsTable.Far

	local toUntrack   = self._toUntrack
	local untrackN    = 0
	local models      = self._models
	local metas       = self._metas
	local playerCache = getPlayerCache()

	for i = 1, count do
		local model = models[i]
		if autoUntrack and (not model or model.Parent == nil) then
			untrackN = untrackN + 1
			toUntrack[untrackN] = model
		elseif not (filterLocal and model == localChar) then
			local meta = metas[i]
			if not meta then
				if self._initDoneThisFrame < maxInit then
					meta = self:GetMeta(model)
					if meta then
						self._initDoneThisFrame = self._initDoneThisFrame + 1
					end
				end
			end

			if meta then
				local refreshWorld = (meta.rootWorldFrame < 0) or worldStride <= 1 or ((frame + meta.stagger) % worldStride == 0)
				local root = meta.root
				if not root or (refreshWorld and root.Parent == nil) then
					local allowDeep = (frame - meta.noFallbackRootAt) >= 60
					root = resolveCharacterRoot(model, allowDeep)
					if not root and allowDeep then
						meta.noFallbackRootAt = frame
					end
					meta.root           = root
					meta.rootWorldFrame = -100
					refreshWorld        = true
				end

				if root then
					if not canDrawFn or canDrawFn(model) ~= false then
						local rootCF = meta.rootCF
						if refreshWorld or not rootCF then
							rootCF = root.CFrame
							local rx, ry, rz, _, ux, _, _, uy, _, _, uz = rootCF:GetComponents()
							meta.rootCF         = rootCF
							meta.px, meta.py, meta.pz = rx, ry, rz
							meta.ux, meta.uy, meta.uz = ux, uy, uz
							meta.rootWorldFrame = frame
							updateUnionOBB(meta, model, rootCF, playerCache)
						end

						local px, py, pz = meta.px, meta.py, meta.pz
						local dx         = px - camX
						local dy         = py - camY
						local dz         = pz - camZ
						local distSq     = dx * dx + dy * dy + dz * dz

						if distSq <= maxDistSq then
							local flags
							if distSq <= nearDistSq then
								flags = flagsNear
							elseif distSq <= mediumDistSq then
								flags = flagsMed
							else
								flags = flagsFar
							end

							if flags.Health and (not meta.hum or meta.hum.Parent == nil) then
								if frame - meta.humCheckFrame >= 45 then
									meta.humCheckFrame = frame
									meta.hum           = model:FindFirstChildOfClass("Humanoid")
								end
							end

							local _, _, rootDepth, rootOnScreen = projectScalars(px, py, pz)
							local potentiallyOnScreen = (rootOnScreen and rootDepth > 0) or flags.Box3D or meta.hasResizedLimb

							local obstructed = false
							if potentiallyOnScreen then
								obstructed = self:IsObstructedThrottled(px, py, pz, model, localChar, meta, frame)
							end

							local allowOffscreen = useOffscreen and distSq <= offscreenMaxDistSq
							if not obstructed and (potentiallyOnScreen or allowOffscreen or (flags.Tracer and offTracer)) then
								local hasBox, bx1, by1, bx2, by2
								if meta.hasResizedLimb then
									local any3D
									hasBox, bx1, by1, bx2, by2, any3D = projectOBBCorners(
										rootCF,
										meta.boxOffX, meta.boxOffY, meta.boxOffZ,
										meta.boxSizeX, meta.boxSizeY, meta.boxSizeZ
									)
									if flags.Box and hasBox then
										self:_draw2DBoxFast(bx1, by1, bx2, by2, cfgColor)
									end
									if flags.Box3D and any3D then
										self:_draw3DBoxFast(scratchCornerX, scratchCornerY, scratchValid, cfgBox3DCol)
									end
								else
									local bboxSize = meta.staticBBoxSize or DEFAULT_RIG_BBOX_SIZE
									hasBox, bx1, by1, bx2, by2 = compute2DBoxBounds(bboxSize, px, py, pz, meta.ux, meta.uy, meta.uz, rootDepth, rootOnScreen)
									if flags.Box and hasBox then
										self:_draw2DBoxFast(bx1, by1, bx2, by2, cfgColor)
									end
									if flags.Box3D then
										local cxArr, cyArr, valid = compute3DBoxScalarCorners(rootCF, bboxSize)
										if cxArr then
											self:_draw3DBoxFast(cxArr, cyArr, valid, cfgBox3DCol)
										end
									end
								end

								if flags.Tracer then
									self:_drawTracerFast(hasBox, bx1, bx2, by2, px, py, pz, tracerOx, tracerOy, tracerOVec, cfgColor)
								end

								if not hasBox then
									if allowOffscreen then
										self:_drawOffscreenArrowFast(px, py, pz, cfgColor)
									end
								else
									if flags.Skeleton then
										self:_drawSkeletonFast(model, meta, cfgSkelCol, frame)
									end

									if flags.Health then
										self:_drawHealthFast(bx1, by1, by2, cfgHealthCol, cfgEmptyCol, meta, frame, model)
									end

									if flags.Label then
										local distStuds = showDist and ((math.sqrt(distSq) + 0.5) // 1) or nil
										self:_drawLabelFast(model, bx1, by1, bx2, cfgTextSize, cfgTextCol, distStuds, meta, frame)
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
		table.clear(toUntrack)
	end

	self._camPosVec = nil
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
	table.clear(self._connections)
	self._pool:Reset()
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
