local cloneref  = type(cloneref) == "function" and cloneref or function(obj) return obj end
local globalEnv = type(getgenv) == "function" and getgenv() or _G

-- Services
local Players          = cloneref(game:GetService("Players"))
local RunService       = cloneref(game:GetService("RunService"))
local UserInputService = cloneref(game:GetService("UserInputService"))
local Workspace        = cloneref(game:GetService("Workspace"))

-- Constants / Config
local util = globalEnv.limbExtenderData.util

local OBB_CORNER_SIGNS = {
	{ -1, -1, -1 },
	{ -1,  1, -1 },
	{ -1,  1,  1 },
	{ -1, -1,  1 },
	{  1, -1, -1 },
	{  1,  1, -1 },
	{  1,  1,  1 },
	{  1, -1,  1 },
}

-- State
local localPlayer       = Players.LocalPlayer
local cachedLimbBlocked = nil

-- Helper Functions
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
	SkeletonResolver           = nil,
	BBoxResolver               = nil,
	RootResolver               = nil,
	LimbBoundsResolver         = nil,
	TracerOrigin               = nil,
	MaxInitPerFrame            = 10,
	MaxOcclusionChecksPerFrame = 15,
	TracerOnOffscreen          = false,

	TextResolver = function(model)
		return model.Name
	end,
}

local cloneDeep            = util.CloneDeep
local resolveCharacterRoot = util.ResolveCharacterRoot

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

local function setDrawingZIndex(obj, z)
	obj.ZIndex = z
end

local function setDrawingFont(obj, font)
	obj.Font = font
end

local function removeDrawingRaw(obj)
	obj:Remove()
end

local function destroyDrawingRaw(obj)
	obj:Destroy()
end

local function setZIndexSafe(obj, z)
	pcall(setDrawingZIndex, obj, z)
end

local function createDrawingSlot(bucketKind)
	local rawType = BUCKET_BASE_TYPE[bucketKind] or bucketKind
	local ok, obj = pcall(Drawing.new, rawType)
	if not ok or not obj then
		return nil
	end

	local initColor = nil
	if bucketKind == "Text" then
		obj.Center  = true
		obj.Outline = true
		pcall(setDrawingFont, obj, DEFAULT_FONT)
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

local function setSlotLineCached(slot, x1, y1, vecArr, idx1, x2, y2, idx2, color)
	local raw = slot.raw
	if slot.x1 ~= x1 or slot.y1 ~= y1 then
		local v1 = vecArr[idx1]
		if not v1 then
			v1 = Vector2.new(x1, y1)
			vecArr[idx1] = v1
		end
		slot.x1  = x1
		slot.y1  = y1
		raw.From = v1
	end
	if slot.x2 ~= x2 or slot.y2 ~= y2 then
		local v2 = vecArr[idx2]
		if not v2 then
			v2 = Vector2.new(x2, y2)
			vecArr[idx2] = v2
		end
		slot.x2 = x2
		slot.y2 = y2
		raw.To  = v2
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
	local ok = pcall(removeDrawingRaw, obj)
	if not ok then
		pcall(destroyDrawingRaw, obj)
	end
end

local POOL_KINDS = {
	"Line",
	"HealthBg",
	"HealthFill",
	"Text",
	"BoxOutline",
	"BoxInline",
	"Triangle",
	"ArrowOutline",
}

local DrawingPool = {}
DrawingPool.__index = DrawingPool

function DrawingPool.new()
	local free = {}
	for i = 1, #POOL_KINDS do
		free[POOL_KINDS[i]] = {}
	end
	return setmetatable({ _free = free }, DrawingPool)
end

function DrawingPool:Acquire(kind)
	local bucket = self._free[kind]
	local n      = bucket and #bucket or 0
	if n > 0 then
		local slot = bucket[n]
		bucket[n] = nil
		return slot
	end
	return createDrawingSlot(kind)
end

function DrawingPool:Release(kind, slot)
	if not slot then return end
	if slot.vis then
		slot.vis         = false
		slot.raw.Visible = false
	end
	local bucket = self._free[kind]
	if bucket then
		bucket[#bucket + 1] = slot
	end
end

function DrawingPool:Destroy()
	local free = self._free
	for i = 1, #POOL_KINDS do
		local bucket = free[POOL_KINDS[i]]
		if bucket then
			for j = 1, #bucket do
				local slot = bucket[j]
				if slot then
					destroyDrawingObject(slot.raw)
				end
			end
			table.clear(bucket)
		end
	end
end

local function newTargetDraw()
	return {
		visible      = false,
		boxOutline   = nil,
		boxInline    = nil,
		box3DLines   = nil,
		box3DUsed    = 0,
		tracer       = nil,
		healthBg     = nil,
		healthFill   = nil,
		label        = nil,
		distLabel    = nil,
		arrowOutline = nil,
		arrowFill    = nil,
		skelLines    = nil,
		skelUsed     = 0,
	}
end

local function hideSlot(slot)
	if slot and slot.vis then
		slot.vis         = false
		slot.raw.Visible = false
	end
end

local function hide2DBox(draw)
	hideSlot(draw.boxOutline)
	hideSlot(draw.boxInline)
end

local function hide3DBox(draw)
	local lines = draw.box3DLines
	local used  = draw.box3DUsed
	if lines and used > 0 then
		for i = 1, used do
			hideSlot(lines[i])
		end
	end
	draw.box3DUsed = 0
end

local function hideArrow(draw)
	hideSlot(draw.arrowOutline)
	hideSlot(draw.arrowFill)
end

local function hideSkeleton(draw)
	local lines = draw.skelLines
	local used  = draw.skelUsed
	if lines and used > 0 then
		for i = 1, used do
			hideSlot(lines[i])
		end
	end
	draw.skelUsed = 0
end

local function hideTargetDraw(draw)
	if not draw or not draw.visible then return end
	draw.visible = false
	hide2DBox(draw)
	hide3DBox(draw)
	hideSlot(draw.tracer)
	hideSlot(draw.healthBg)
	hideSlot(draw.healthFill)
	hideSlot(draw.label)
	hideSlot(draw.distLabel)
	hideArrow(draw)
	hideSkeleton(draw)
end

local function releaseTargetDraw(pool, draw)
	if not draw then return end
	draw.visible = false
	if draw.boxOutline then pool:Release("BoxOutline", draw.boxOutline); draw.boxOutline = nil end
	if draw.boxInline then pool:Release("BoxInline", draw.boxInline); draw.boxInline = nil end
	if draw.box3DLines then
		local lines = draw.box3DLines
		for i = 1, #lines do
			pool:Release("Line", lines[i])
		end
		draw.box3DLines = nil
	end
	draw.box3DUsed = 0
	if draw.tracer then pool:Release("Line", draw.tracer); draw.tracer = nil end
	if draw.healthBg then pool:Release("HealthBg", draw.healthBg); draw.healthBg = nil end
	if draw.healthFill then pool:Release("HealthFill", draw.healthFill); draw.healthFill = nil end
	if draw.label then pool:Release("Text", draw.label); draw.label = nil end
	if draw.distLabel then pool:Release("Text", draw.distLabel); draw.distLabel = nil end
	if draw.arrowOutline then pool:Release("ArrowOutline", draw.arrowOutline); draw.arrowOutline = nil end
	if draw.arrowFill then pool:Release("Triangle", draw.arrowFill); draw.arrowFill = nil end
	if draw.skelLines then
		local lines = draw.skelLines
		for i = 1, #lines do
			pool:Release("Line", lines[i])
		end
		draw.skelLines = nil
	end
	draw.skelUsed = 0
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

local function resolveBoneGraphForModel(model, hum, maps, resolver)
	if type(resolver) == "function" then
		local ok, customParts, customLinks = pcall(resolver, model, hum)
		if ok and type(customParts) == "table" and type(customLinks) == "table" and #customParts > 0 then
			return customParts, customLinks
		end
	end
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

local camPos         = vector.zero
local camRight       = vector.create(1, 0, 0)
local camUp          = vector.create(0, 1, 0)
local camLook        = vector.create(0, 0, -1)
local vpX, vpY       = 0, 0
local halfWX, halfHY = 0, 0
local focal          = 500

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
	self._hintRoot        = setmetatable({}, { __mode = "ks" })
	self._hintHum         = setmetatable({}, { __mode = "ks" })
	self._toUntrack       = {}
	self._customLocalChar = nil
	self._pool            = DrawingPool.new()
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
	self._cachedTracerCenter = Vector2.new(0, 0)
	self._cachedTracerTop    = Vector2.new(0, 10)
	self._cachedTracerTopX   = 0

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

function SIXSEVENESP:_resetSkeletonCache()
	local metas = self._metas
	for i = 1, self._count do
		local meta = metas[i]
		if meta then
			meta.boneParts      = {}
			meta.boneLinks      = {}
			meta.boneRetries    = 0
			meta.boneRetryFrame = -100
			meta.boneWorldFrame = -100
		end
	end
end

function SIXSEVENESP:_resetBBoxCache()
	local resolver = self.Config.BBoxResolver
	local metas    = self._metas
	local models   = self._models
	for i = 1, self._count do
		local meta  = metas[i]
		local model = models[i]
		if meta and model then
			local customSz = nil
			if type(resolver) == "function" then
				local okB, sz = pcall(resolver, model, meta.root)
				if okB and typeof(sz) == "Vector3" then
					customSz = sz
				end
			end
			meta.staticBBoxSize = customSz or (meta.hum and DEFAULT_RIG_BBOX_SIZE or computeUnextendedBBoxSize(model, meta.root))
			meta.bboxDirty      = true
		end
	end
end

function SIXSEVENESP:_resetBoundsCache()
	local metas = self._metas
	for i = 1, self._count do
		local meta = metas[i]
		if meta then
			meta.rootWorldFrame = -100
			meta.hasResizedLimb = false
		end
	end
	self._forceNextFrame = true
end

function SIXSEVENESP:_resetRootCache()
	local resolver = self.Config.RootResolver
	local hasRes   = type(resolver) == "function"
	local metas    = self._metas
	local models   = self._models
	for i = 1, self._count do
		local meta  = metas[i]
		local model = models[i]
		if meta and model then
			local customRoot = nil
			if hasRes then
				local okR, r = pcall(resolver, model)
				if okR and typeof(r) == "Instance" and r:IsA("BasePart") and r.Parent ~= nil then
					customRoot = r
				end
			end
			meta.root           = customRoot or resolveCharacterRoot(model, true)
			meta.rootCF         = nil
			meta.rootWorldFrame = -100
		end
	end
	self._forceNextFrame = true
end

function SIXSEVENESP:_hideAllDraws()
	local metas = self._metas
	for i = 1, self._count do
		local meta = metas[i]
		if meta and meta.draw then
			hideTargetDraw(meta.draw)
		end
	end
end

function SIXSEVENESP:SetOptions(options)
	if self._destroyed or type(options) ~= "table" then return end
	local wasEnabled = self.Enabled
	if options.TextResolver ~= nil and options.TextResolver ~= self.Config.TextResolver then
		self._labelEpoch = self._labelEpoch + 1
	end
	local resetHealth     = options.HealthResolver ~= nil and options.HealthResolver ~= self.Config.HealthResolver
	local resetSkeleton   = options.SkeletonResolver ~= self.Config.SkeletonResolver
	local resetBBox       = options.BBoxResolver ~= self.Config.BBoxResolver
	local resetRoot       = options.RootResolver ~= self.Config.RootResolver
	local resetLimbBounds = options.LimbBoundsResolver ~= self.Config.LimbBoundsResolver
	mergeDeep(self.Config, options)
	if resetHealth then
		self:_resetHealthCache()
	end
	if resetSkeleton then
		self:_resetSkeletonCache()
	end
	if resetRoot then
		self:_resetRootCache()
	end
	if resetBBox then
		self:_resetBBoxCache()
	end
	if resetLimbBounds or resetRoot then
		self:_resetBoundsCache()
	end
	self.Enabled         = self.Config.Enabled ~= false
	self._forceNextFrame = true
	if wasEnabled and not self.Enabled then
		self:_hideAllDraws()
	end
end

function SIXSEVENESP:Set(key, value)
	if self._destroyed or type(key) ~= "string" then return end
	if key == "TextResolver" and value ~= self.Config.TextResolver then
		self._labelEpoch = self._labelEpoch + 1
	elseif key == "HealthResolver" and value ~= self.Config.HealthResolver then
		self:_resetHealthCache()
	end
	local skeletonChanged   = key == "SkeletonResolver" and value ~= self.Config.SkeletonResolver
	local bboxChanged       = key == "BBoxResolver" and value ~= self.Config.BBoxResolver
	local rootChanged       = key == "RootResolver" and value ~= self.Config.RootResolver
	local limbBoundsChanged = key == "LimbBoundsResolver" and value ~= self.Config.LimbBoundsResolver
	if type(value) == "table" and type(self.Config[key]) == "table" then
		mergeDeep(self.Config[key], value)
	else
		self.Config[key] = value
	end
	if skeletonChanged then
		self:_resetSkeletonCache()
	end
	if rootChanged then
		self:_resetRootCache()
	end
	if bboxChanged then
		self:_resetBBoxCache()
	end
	if limbBoundsChanged or rootChanged then
		self:_resetBoundsCache()
	end
	self._forceNextFrame = true
	if key == "Enabled" then
		local wasEnabled = self.Enabled
		self.Enabled = self.Config.Enabled ~= false
		if wasEnabled and not self.Enabled then
			self:_hideAllDraws()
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

	if typeof(hHint) == "Instance" and hHint.ClassName == "Humanoid" and hHint.Parent ~= nil then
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
		if meta.draw then
			releaseTargetDraw(self._pool, meta.draw)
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
	local pool = self._pool
	for _, meta in self._meta do
		if meta._ancestryConn then
			meta._ancestryConn:Disconnect()
		end
		if meta._destroyingConn then
			meta._destroyingConn:Disconnect()
		end
		if meta.draw then
			releaseTargetDraw(pool, meta.draw)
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

	local customRoot = nil
	if type(self.Config.RootResolver) == "function" then
		local okR, r = pcall(self.Config.RootResolver, model)
		if okR and typeof(r) == "Instance" and r:IsA("BasePart") and r.Parent ~= nil then
			customRoot = r
		end
	end
	local root = customRoot or ((hintRoot and hintRoot.Parent ~= nil) and hintRoot or resolveCharacterRoot(model, true))
	if not root then
		return nil
	end

	local hum               = (hintHum and hintHum.Parent ~= nil) and hintHum or model:FindFirstChildOfClass("Humanoid")
	local boneParts, links  = resolveBoneGraphForModel(model, hum, self.Config.SkeletonMaps, self.Config.SkeletonResolver)
	local freq              = math.max(1, self.Config.LOD.OcclusionFrequency or 4)
	local customBBox        = nil
	if type(self.Config.BBoxResolver) == "function" then
		local okB, sz = pcall(self.Config.BBoxResolver, model, root)
		if okB and typeof(sz) == "Vector3" then
			customBBox = sz
		end
	end
	local staticBBoxSize    = customBBox or (hum and DEFAULT_RIG_BBOX_SIZE or computeUnextendedBBoxSize(model, root))

	local numBones          = #boneParts
	staggerCounter = (staggerCounter + 1) % 12

	meta = {
		draw              = newTargetDraw(),
		hum               = hum,
		humCheckFrame     = 0,
		boneParts         = boneParts,
		boneLinks         = links,
		bonePos           = numBones > 0 and table.create(numBones) or {},
		boneAlive         = numBones > 0 and table.create(numBones) or {},
		boneWorldFrame    = -100,
		boneRetryFrame    = 0,
		boneRetries       = 0,
		maxBoneRetries    = #boneParts > 0 and 4 or 1,
		stagger           = staggerCounter,
		root              = root,
		rootCF            = nil,
		rootPos           = vector.zero,
		rootRight         = vector.create(1, 0, 0),
		rootUp            = vector.create(0, 1, 0),
		rootLook          = vector.create(0, 0, -1),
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
		_fmtDist          = -1,
		_fmtDistStr       = nil,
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

local function projectVec(pos)
	local d     = pos - camPos
	local depth = vector.dot(d, camLook)
	if depth <= 0 then
		return 0, 0, depth, false
	end
	local scale = focal / depth
	local sx    = halfWX + vector.dot(d, camRight) * scale
	local sy    = halfHY - vector.dot(d, camUp) * scale
	local ok    = sx >= 0 and sx <= vpX and sy >= 0 and sy <= vpY
	return sx, sy, depth, ok
end

local function computeScreenDirection(pos)
	local d   = pos - camPos
	local rx  = vector.dot(d, camRight)
	local ry  = -vector.dot(d, camUp)
	local len = math.sqrt(rx * rx + ry * ry)
	if len == 0 then
		return halfWX, halfHY, 0, -1
	end
	local inv = 1 / len
	return halfWX, halfHY, rx * inv, ry * inv
end

local function compute2DBoxBounds(size, rootPos, rootUp, rootDepth, rootOnScreen)
	if not rootOnScreen or rootDepth <= 0 then
		return false, 0, 0, 0, 0
	end

	local hVec = rootUp * (size.Y * 0.5)
	local topX, topY, topZ = projectVec(rootPos + hVec)
	local botX, botY, botZ = projectVec(rootPos - hVec)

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

local function compute3DBoxScalarCorners(rootPos, rootRight, rootUp, rootLook, size)
	local hx = rootRight * (size.X * 0.5)
	local hy = rootUp    * (size.Y * 0.5)
	local hz = rootLook  * (size.Z * 0.5)

	local anyVisible = false
	for idx = 1, 8 do
		local signs = OBB_CORNER_SIGNS[idx]
		local sx, sy, depth, onScr = projectVec(rootPos + hx * signs[1] + hy * signs[2] + hz * signs[3])
		local isOk = onScr and depth > 0
		scratchCornerX[idx] = sx // 1
		scratchCornerY[idx] = sy // 1
		scratchValid[idx]   = isOk
		if isOk then
			anyVisible = true
		end
	end

	if not anyVisible then return nil end
	return scratchCornerX, scratchCornerY, scratchValid
end

local function updateUnionOBB(meta, model, rootPos, rootRight, rootUp, rootLook, playerCache, limbBoundsResolver)
	local limb, limbSize
	local entry = playerCache and playerCache[model]
	if entry then
		limb     = entry.Limb
		limbSize = entry._appliedSize or entry.TargetSize or (limb and limb.Size)
	elseif type(limbBoundsResolver) == "function" then
		local okL, rLimb, rSize = pcall(limbBoundsResolver, model)
		if okL then
			limb     = rLimb
			limbSize = rSize
		end
	end
	if not (limb and limb.Parent ~= nil and typeof(limbSize) == "Vector3") then
		meta.hasResizedLimb = false
		return
	end

	local limbCF = limb.CFrame
	local d      = limbCF.Position - rootPos
	local lx     = vector.dot(d, rootRight)
	local ly     = vector.dot(d, rootUp)
	local lz     = vector.dot(d, rootLook)

	local lR = limbCF.RightVector
	local lU = limbCF.UpVector
	local lL = limbCF.LookVector

	local hx, hy, hz = limbSize.X * 0.5, limbSize.Y * 0.5, limbSize.Z * 0.5
	local ex = math.abs(vector.dot(rootRight, lR)) * hx + math.abs(vector.dot(rootRight, lU)) * hy + math.abs(vector.dot(rootRight, lL)) * hz
	local ey = math.abs(vector.dot(rootUp, lR))    * hx + math.abs(vector.dot(rootUp, lU))    * hy + math.abs(vector.dot(rootUp, lL))    * hz
	local ez = math.abs(vector.dot(rootLook, lR))  * hx + math.abs(vector.dot(rootLook, lU))  * hy + math.abs(vector.dot(rootLook, lL))  * hz

	local baseSize = meta.staticBBoxSize or DEFAULT_RIG_BBOX_SIZE
	local bhx, bhy, bhz = baseSize.X * 0.5, baseSize.Y * 0.5, baseSize.Z * 0.5

	local minX = math.min(-bhx, lx - ex)
	local maxX = math.max( bhx, lx + ex)
	local minY = math.min(-bhy, ly - ey)
	local maxY = math.max( bhy, ly + ey)
	local minZ = math.min(-bhz, lz - ez)
	local maxZ = math.max( bhz, lz + ez)

	meta.boxOffX  = (minX + maxX) * 0.5
	meta.boxOffY  = (minY + maxY) * 0.5
	meta.boxOffZ  = (minZ + maxZ) * 0.5
	meta.boxSizeX = maxX - minX
	meta.boxSizeY = maxY - minY
	meta.boxSizeZ = maxZ - minZ
	meta.hasResizedLimb = true
end

local function projectOBBCorners(rootPos, rootRight, rootUp, rootLook, offX, offY, offZ, sizeX, sizeY, sizeZ)
	local center = rootPos + rootRight * offX + rootUp * offY + rootLook * offZ
	local hx     = rootRight * (sizeX * 0.5)
	local hy     = rootUp    * (sizeY * 0.5)
	local hz     = rootLook  * (sizeZ * 0.5)

	local any3D   = false
	local inFront = 0
	local minSX, maxSX =  math.huge, -math.huge
	local minSY, maxSY =  math.huge, -math.huge

	for idx = 1, 8 do
		local signs = OBB_CORNER_SIGNS[idx]
		local sx, sy, depth, onScr = projectVec(center + hx * signs[1] + hy * signs[2] + hz * signs[3])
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

function SIXSEVENESP:IsObstructedThrottled(delta, distSq, model, localChar, meta, frame)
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

	if distSq < 0.000001 then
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

	local result = Workspace:Raycast(camPos, delta, rp)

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

function SIXSEVENESP:_drawOffscreenArrowFast(draw, rootPos, color)
	local cx, cy, dirX, dirY = computeScreenDirection(rootPos)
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

	local pool = self._pool
	local tri  = draw.arrowFill
	if not tri then
		tri = pool:Acquire("Triangle")
		if not tri then return end
		draw.arrowFill = tri
	end
	local outline = draw.arrowOutline
	if not outline then
		outline = pool:Acquire("ArrowOutline")
		draw.arrowOutline = outline
	end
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
end

function SIXSEVENESP:_draw2DBoxFast(draw, x1, y1, x2, y2, color)
	local pool      = self._pool
	local boxInline = draw.boxInline
	if not boxInline then
		boxInline = pool:Acquire("BoxInline")
		if not boxInline then return end
		draw.boxInline = boxInline
	end
	local boxOutline = draw.boxOutline
	if not boxOutline then
		boxOutline = pool:Acquire("BoxOutline")
		draw.boxOutline = boxOutline
	end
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
end

function SIXSEVENESP:_draw3DBoxFast(draw, cxArr, cyArr, valid, color)
	local pool  = self._pool
	local lines = draw.box3DLines
	if not lines then
		lines = {}
		draw.box3DLines = lines
	end
	local cVec = scratchCornerV
	for i = 1, 8 do
		cVec[i] = false
	end

	local used = 0
	local function pushEdge(iA, iB)
		used = used + 1
		local slot = lines[used]
		if not slot then
			slot = pool:Acquire("Line")
			if not slot then
				used = used - 1
				return
			end
			lines[used] = slot
		end
		setSlotLineCached(slot, cxArr[iA], cyArr[iA], cVec, iA, cxArr[iB], cyArr[iB], iB, color)
	end

	for i = 1, 4 do
		local iNext     = i == 4 and 1 or i + 1
		local iBack     = i + 4
		local iBackNext = iNext + 4

		if valid[i] and valid[iNext] then
			pushEdge(i, iNext)
		end
		if valid[i] and valid[iBack] then
			pushEdge(i, iBack)
		end
		if valid[iBack] and valid[iBackNext] then
			pushEdge(iBack, iBackNext)
		end
	end

	local prevUsed = draw.box3DUsed
	for i = used + 1, prevUsed do
		hideSlot(lines[i])
	end
	draw.box3DUsed = used
end

function SIXSEVENESP:_resolveTracerOriginFrame(tracerOrigin)
	if tracerOrigin == nil or tracerOrigin == "Bottom" then
		local v = self._cachedTracerBottom
		return v.X, v.Y, v
	elseif tracerOrigin == "Center" then
		local v = self._cachedTracerCenter
		return v.X, v.Y, v
	elseif tracerOrigin == "Mouse" then
		local m = UserInputService:GetMouseLocation()
		local mx, my = m.X // 1, m.Y // 1
		return mx, my, Vector2.new(mx, my)
	elseif tracerOrigin == "Top" then
		local v = self._cachedTracerTop
		return v.X, v.Y, v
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

function SIXSEVENESP:_drawTracerFast(draw, hasBox, x1, x2, y2, rootPos, ox, oy, oVec, color)
	if not ox then
		hideSlot(draw.tracer)
		return
	end
	local tx, ty
	if hasBox then
		tx = ((x1 + x2) * 0.5) // 1
		ty = y2
	elseif self.Config.TracerOnOffscreen then
		local sx, sy, _, onScreen = projectVec(rootPos)
		if not onScreen and self.Config.UseOffscreenPoint then
			local cx, cy, dirX, dirY = computeScreenDirection(rootPos)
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
		hideSlot(draw.tracer)
		return
	end

	local slot = draw.tracer
	if not slot then
		slot = self._pool:Acquire("Line")
		draw.tracer = slot
	end
	if slot then
		setSlotLine(slot, ox, oy, oVec, tx, ty, nil, color)
	end
end

function SIXSEVENESP:_drawSkeletonFast(draw, model, meta, color, frame)
	local parts   = meta.boneParts
	local links   = meta.boneLinks
	local numPart = #parts

	if numPart == 0 then
		if meta.boneRetries < meta.maxBoneRetries and (frame - meta.boneRetryFrame) >= 45 then
			meta.boneRetryFrame = frame
			meta.boneRetries    = meta.boneRetries + 1
			parts, links        = resolveBoneGraphForModel(model, meta.hum, self.Config.SkeletonMaps, self.Config.SkeletonResolver)
			meta.boneParts      = parts
			meta.boneLinks      = links
			meta.boneWorldFrame = -100
			numPart             = #parts
			if numPart > 0 then
				meta.maxBoneRetries = 4
				meta.bonePos        = table.create(numPart)
				meta.boneAlive      = table.create(numPart)
			end
		end
		if numPart == 0 then
			hideSkeleton(draw)
			return
		end
	end

	local bonePos   = meta.bonePos
	local boneAlive = meta.boneAlive
	local stride    = self._boneStride
	local refreshW  = meta.boneWorldFrame < 0 or stride <= 1 or ((frame + meta.stagger) % stride == 0)

	if refreshW then
		meta.boneWorldFrame = frame
		local missingAny    = false
		for i = 1, numPart do
			local p = parts[i]
			if p.Parent ~= nil then
				bonePos[i]   = p.Position
				boneAlive[i] = true
			else
				boneAlive[i] = false
				missingAny   = true
			end
		end

		if missingAny and meta.boneRetries < meta.maxBoneRetries and (frame - meta.boneRetryFrame) >= 30 then
			meta.boneRetryFrame = frame
			meta.boneRetries    = meta.boneRetries + 1
			parts, links        = resolveBoneGraphForModel(model, meta.hum, self.Config.SkeletonMaps, self.Config.SkeletonResolver)
			meta.boneParts      = parts
			meta.boneLinks      = links
			numPart             = #parts
			for i = 1, numPart do
				local p = parts[i]
				if p.Parent ~= nil then
					bonePos[i]   = p.Position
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
			local sx, sy, depth, onScr = projectVec(bonePos[i])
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

	local pool  = self._pool
	local lines = draw.skelLines
	if not lines then
		lines = {}
		draw.skelLines = lines
	end
	local used     = 0
	local numLinks = #links
	for i = 1, numLinks, 2 do
		local a  = links[i]
		local b  = links[i + 1]
		local sa = okArr[a]
		local sb = okArr[b]
		if sa > 0 and sb > 0 and (sa == 2 or sb == 2) then
			used = used + 1
			local slot = lines[used]
			if not slot then
				slot = pool:Acquire("Line")
				if not slot then
					used = used - 1
					break
				end
				lines[used] = slot
			end
			setSlotLineCached(slot, sxArr[a], syArr[a], vecArr, a, sxArr[b], syArr[b], b, color)
		end
	end

	local prevUsed = draw.skelUsed
	for i = used + 1, prevUsed do
		hideSlot(lines[i])
	end
	draw.skelUsed = used
end

function SIXSEVENESP:_drawHealthFast(draw, x1, y1, y2, fullColor, emptyColor, meta, frame, model)
	local healthResolver = self.Config.HealthResolver
	local hasResolver    = type(healthResolver) == "function"
	local hum            = meta.hum
	local hasHum         = hum ~= nil and hum.Parent ~= nil
	if not hasResolver and not hasHum then
		hideSlot(draw.healthBg)
		hideSlot(draw.healthFill)
		return
	end

	local wY = y2 - y1
	if wY <= 0 then
		hideSlot(draw.healthBg)
		hideSlot(draw.healthFill)
		return
	end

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
			hideSlot(draw.healthBg)
			hideSlot(draw.healthFill)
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
	local bg   = draw.healthBg
	if not bg then
		bg = pool:Acquire("HealthBg")
		draw.healthBg = bg
	end
	if bg then
		setSlotLine(bg, xPos, y1 - 1, nil, xPos, y2 + 1, nil, nil)
	end

	if pctInt > 0 then
		local bar = draw.healthFill
		if not bar then
			bar = pool:Acquire("HealthFill")
			draw.healthFill = bar
		end
		if bar then
			local tipY = (y2 - wY * (pctInt * 0.01)) // 1
			setSlotLine(bar, xPos, tipY, nil, xPos, y2, nil, meta._healthColor or fullColor)
		end
	else
		hideSlot(draw.healthFill)
	end
end

function SIXSEVENESP:_drawLabelFast(draw, model, x1, y1, x2, textSize, textColor, meta, frame)
	local slot = draw.label
	if not slot then
		slot = self._pool:Acquire("Text")
		draw.label = slot
	end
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

	setSlotText(slot, baseLabel, cx, anchorY, textSize, textColor)
end

function SIXSEVENESP:_drawDistanceFast(draw, x1, y2, x2, textSize, textColor, distStuds, meta)
	local slot = draw.distLabel
	if not slot then
		slot = self._pool:Acquire("Text")
		draw.distLabel = slot
	end
	if not slot then return end

	local cx      = ((x1 + x2) * 0.5) // 1
	local anchorY = (y2 + 3) // 1

	if meta._fmtDist ~= distStuds or not meta._fmtDistStr then
		meta._fmtDist    = distStuds
		meta._fmtDistStr = string.format("[%dst]", distStuds)
	end

	setSlotText(slot, meta._fmtDistStr, cx, anchorY, textSize, textColor)
end

function SIXSEVENESP:RenderStep(dt)
	local count = self._count
	if count == 0 then
		if self._hadTargets then
			self._hadTargets = false
			self:_hideAllDraws()
		end
		return
	end
	self._hadTargets = true

	local cam = Workspace.CurrentCamera
	if not cam then
		self:_hideAllDraws()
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

	self._initDoneThisFrame      = 0
	self._occlusionDoneThisFrame = 0

	local newVpX, newVpY = vp.X, vp.Y
	local fovMode        = cam.FieldOfViewMode
	if newVpX ~= self._cachedVPX or newVpY ~= self._cachedVPY or fov ~= self._cachedFOV or fovMode ~= self._cachedFOVMode then
		self._cachedVPX     = newVpX
		self._cachedVPY     = newVpY
		self._cachedFOV     = fov
		self._cachedFOVMode = fovMode

		self._cachedFocalLen     = util.ComputeFocalLength(newVpX, newVpY, fov, fovMode)
		self._cachedTracerTopX   = (newVpX * 0.5) // 1
		self._cachedTracerBottom = Vector2.new(self._cachedTracerTopX, (newVpY - 10) // 1)
		self._cachedTracerCenter = Vector2.new(self._cachedTracerTopX, (newVpY * 0.5) // 1)
		self._cachedTracerTop    = Vector2.new(self._cachedTracerTopX, 10)
	end

	camPos         = camCF.Position
	camRight       = camCF.RightVector
	camUp          = camCF.UpVector
	camLook        = camCF.LookVector
	vpX, vpY       = newVpX, newVpY
	halfWX, halfHY = newVpX * 0.5, newVpY * 0.5
	focal          = self._cachedFocalLen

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

	local maxDistSq          = lod.MaxDistance * lod.MaxDistance
	local offscreenMaxDist   = cfg.OffscreenMaxDistance
	local offscreenMaxDistSq = (type(offscreenMaxDist) == "number" and offscreenMaxDist > 0)
		and (offscreenMaxDist * offscreenMaxDist)
		or maxDistSq
	local nearDistSq   = lod.NearDistance * lod.NearDistance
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
		local meta  = metas[i]
		if autoUntrack and (not model or model.Parent == nil) then
			untrackN = untrackN + 1
			toUntrack[untrackN] = model
		elseif filterLocal and model == localChar then
			if meta and meta.draw then
				hideTargetDraw(meta.draw)
			end
		else
			if not meta then
				if self._initDoneThisFrame < maxInit then
					meta = self:GetMeta(model)
					if meta then
						self._initDoneThisFrame = self._initDoneThisFrame + 1
					end
				end
			end

			if meta then
				local draw         = meta.draw
				local refreshWorld = (meta.rootWorldFrame < 0) or worldStride <= 1 or ((frame + meta.stagger) % worldStride == 0)
				local root         = meta.root
				if not root or (refreshWorld and root.Parent == nil) then
					local allowDeep = (frame - meta.noFallbackRootAt) >= 60
					local customRoot = nil
					if type(cfg.RootResolver) == "function" then
						local okR, r = pcall(cfg.RootResolver, model)
						if okR and typeof(r) == "Instance" and r:IsA("BasePart") and r.Parent ~= nil then
							customRoot = r
						end
					end
					root = customRoot or resolveCharacterRoot(model, allowDeep)
					if not root and allowDeep then
						meta.noFallbackRootAt = frame
					end
					meta.root           = root
					meta.rootWorldFrame = -100
					refreshWorld        = true
				end

				local rendered = false
				if root and (not canDrawFn or canDrawFn(model) ~= false) then
					local rootCF = meta.rootCF
					if refreshWorld or not rootCF then
						rootCF         = root.CFrame
						meta.rootCF    = rootCF
						meta.rootPos   = rootCF.Position
						meta.rootRight = rootCF.RightVector
						meta.rootUp    = rootCF.UpVector
						meta.rootLook  = rootCF.LookVector
						meta.rootWorldFrame = frame
						updateUnionOBB(meta, model, meta.rootPos, meta.rootRight, meta.rootUp, meta.rootLook, playerCache, cfg.LimbBoundsResolver)
					end

					local rootPos = meta.rootPos
					local delta   = rootPos - camPos
					local distSq  = vector.dot(delta, delta)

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

						local _, _, rootDepth, rootOnScreen = projectVec(rootPos)
						local potentiallyOnScreen = (rootOnScreen and rootDepth > 0) or flags.Box3D or meta.hasResizedLimb

						local obstructed = false
						if potentiallyOnScreen then
							obstructed = self:IsObstructedThrottled(delta, distSq, model, localChar, meta, frame)
						end

						local allowOffscreen = useOffscreen and distSq <= offscreenMaxDistSq
						if not obstructed and (potentiallyOnScreen or allowOffscreen or (flags.Tracer and offTracer)) then
							rendered     = true
							draw.visible = true

							local drew2DBox = false
							local drew3DBox = false
							local hasBox, bx1, by1, bx2, by2

							if meta.hasResizedLimb then
								local any3D
								hasBox, bx1, by1, bx2, by2, any3D = projectOBBCorners(
									rootPos, meta.rootRight, meta.rootUp, meta.rootLook,
									meta.boxOffX, meta.boxOffY, meta.boxOffZ,
									meta.boxSizeX, meta.boxSizeY, meta.boxSizeZ
								)
								if flags.Box and hasBox then
									self:_draw2DBoxFast(draw, bx1, by1, bx2, by2, cfgColor)
									drew2DBox = true
								end
								if flags.Box3D and any3D then
									self:_draw3DBoxFast(draw, scratchCornerX, scratchCornerY, scratchValid, cfgBox3DCol)
									drew3DBox = true
								end
							else
								local bboxSize = meta.staticBBoxSize or DEFAULT_RIG_BBOX_SIZE
								hasBox, bx1, by1, bx2, by2 = compute2DBoxBounds(bboxSize, rootPos, meta.rootUp, rootDepth, rootOnScreen)
								if flags.Box and hasBox then
									self:_draw2DBoxFast(draw, bx1, by1, bx2, by2, cfgColor)
									drew2DBox = true
								end
								if flags.Box3D then
									local cxArr, cyArr, valid = compute3DBoxScalarCorners(rootPos, meta.rootRight, meta.rootUp, meta.rootLook, bboxSize)
									if cxArr then
										self:_draw3DBoxFast(draw, cxArr, cyArr, valid, cfgBox3DCol)
										drew3DBox = true
									end
								end
							end

							if not drew2DBox then hide2DBox(draw) end
							if not drew3DBox then hide3DBox(draw) end

							if flags.Tracer then
								self:_drawTracerFast(draw, hasBox, bx1, bx2, by2, rootPos, tracerOx, tracerOy, tracerOVec, cfgColor)
							else
								hideSlot(draw.tracer)
							end

							if not hasBox then
								hideSkeleton(draw)
								hideSlot(draw.healthBg)
								hideSlot(draw.healthFill)
								hideSlot(draw.label)
								hideSlot(draw.distLabel)
								if allowOffscreen then
									self:_drawOffscreenArrowFast(draw, rootPos, cfgColor)
								else
									hideArrow(draw)
								end
							else
								hideArrow(draw)
								if flags.Skeleton then
									self:_drawSkeletonFast(draw, model, meta, cfgSkelCol, frame)
								else
									hideSkeleton(draw)
								end

								if flags.Health then
									self:_drawHealthFast(draw, bx1, by1, by2, cfgHealthCol, cfgEmptyCol, meta, frame, model)
								else
									hideSlot(draw.healthBg)
									hideSlot(draw.healthFill)
								end

								if flags.Label then
									self:_drawLabelFast(draw, model, bx1, by1, bx2, cfgTextSize, cfgTextCol, meta, frame)
								else
									hideSlot(draw.label)
								end

								if showDist then
									local distStuds = (math.sqrt(distSq) + 0.5) // 1
									self:_drawDistanceFast(draw, bx1, by2, bx2, cfgTextSize, cfgTextCol, distStuds, meta)
								else
									hideSlot(draw.distLabel)
								end
							end
						end
					end
				end

				if not rendered then
					hideTargetDraw(draw)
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
		self:_hideAllDraws()
		return
	end
	self._running = false
	for _, conn in self._connections do
		if conn and conn.Connected then
			conn:Disconnect()
		end
	end
	table.clear(self._connections)
	self:_hideAllDraws()
end

function SIXSEVENESP:Destroy()
	if self._destroyed then return end
	self:Stop()
	self._destroyed = true
	self:ClearCharacters()
	self._pool:Destroy()
end

-- Connections / Init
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

return setmetatable(SIXSEVENESP, {
	__call = function(_, config)
		return SIXSEVENESP.new(config)
	end,
})
