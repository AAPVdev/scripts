local UPDATED_LOADSTRING = 'loadstring(game:HttpGet("https://raw.githubusercontent.com/Axiogenesis/AXIOS/refs/heads/main/dist/limb-extender-ui.lua"))()'
local TITLE_TEXT         = "AXIOS"
local SUBTITLE_TEXT      = "Outdated Loadstring"
local BODY_TEXT          = "The loadstring you executed is outdated and no longer maintained. Stop using this link and switch to the updated AXIOS bundle below."
local BUTTON_TEXT        = "Copy Updated Loadstring"
local COPIED_TEXT        = "Copied! Closing..."
local FALLBACK_BTN_TEXT  = "Clipboard Unavailable — Click to Close"
local COPIED_HOLD_SEC    = 0.6

local cloneref  = type(cloneref) == "function" and cloneref or function(obj) return obj end
local globalEnv = type(getgenv) == "function" and getgenv() or _G

local function getService(name)
	return cloneref(game:GetService(name))
end

local CoreGui      = getService("CoreGui")
local Players      = getService("Players")
local TweenService = getService("TweenService")
local HttpService  = getService("HttpService")
local RunService   = getService("RunService")

local SINGLETON_KEY = "_AXIOS_DEPRECATED_POPUP"
if type(globalEnv[SINGLETON_KEY]) == "function" then
	pcall(globalEnv[SINGLETON_KEY])
	globalEnv[SINGLETON_KEY] = nil
end

local function randomName()
	local ok, guid = pcall(HttpService.GenerateGUID, HttpService, false)
	if ok and type(guid) == "string" and guid ~= "" then
		return guid
	end
	return string.format("ax_%08x%08x", math.random(0, 0x7fffffff), math.random(0, 0x7fffffff))
end

local function mountProtectedGui(gui)
	if RunService:IsStudio() then
		local lp = Players.LocalPlayer
		if lp then
			local pg = lp:FindFirstChildOfClass("PlayerGui") or lp:WaitForChild("PlayerGui", 5)
			if pg then
				gui.Parent = pg
				return true
			end
		end
	end

	if type(gethui) == "function" then
		local ok, hui = pcall(gethui)
		if ok and typeof(hui) == "Instance" then
			local okParent = pcall(function()
				gui.Parent = hui
			end)
			if okParent and gui.Parent ~= nil then
				return true
			end
		end
	end

	local protectFn = (type(syn) == "table" and type(syn.protect_gui) == "function" and syn.protect_gui)
		or (type(protect_gui) == "function" and protect_gui)
		or (type(protectgui) == "function" and protectgui)
	if protectFn then
		pcall(protectFn, gui)
	end

	local okCore = pcall(function()
		gui.Parent = CoreGui
	end)
	if okCore and gui.Parent ~= nil then
		return true
	end

	local lp = Players.LocalPlayer
	if lp then
		local pg = lp:FindFirstChildOfClass("PlayerGui") or lp:WaitForChild("PlayerGui", 5)
		if pg then
			gui.Parent = pg
			return true
		end
	end

	return false
end

local function tryCopyToClipboard(text)
	local copyFn = (type(setclipboard) == "function" and setclipboard)
		or (type(toclipboard) == "function" and toclipboard)
		or (type(Clipboard) == "table" and type(Clipboard.set) == "function" and Clipboard.set)
		or (type(syn) == "table" and type(syn.write_clipboard) == "function" and syn.write_clipboard)
	if not copyFn then
		return false
	end
	local ok = pcall(copyFn, text)
	return ok
end

local THEME = {
	CornerRoundness       = UDim.new(0, 20),
	ElementCornerRadius   = UDim.new(0, 12),
	PillCornerRadius      = UDim.new(1, 0),
	WindowColor           = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(10, 10, 10)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(25, 25, 25)),
	}),
	ShadowColor           = Color3.fromRGB(20, 20, 20),
	SurfaceStroke         = Color3.fromRGB(255, 255, 255),
	ElementGradient       = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(30, 30, 30)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(35, 35, 35)),
	}),
	ElementStrokeGradient = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(48, 48, 48)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(58, 58, 58)),
	}),
	TitlingColor          = Color3.fromRGB(255, 255, 255),
	ContentColor          = Color3.fromRGB(255, 255, 255),
	AccentColor           = Color3.fromRGB(23, 153, 110),
	AccentStroke          = Color3.fromRGB(32, 201, 144),
	NeutralButton         = Color3.fromRGB(38, 38, 38),
	NeutralButtonHover    = Color3.fromRGB(54, 54, 54),
	NeutralButtonStroke   = Color3.fromRGB(255, 255, 255),
}

local function makeBrandFont(weight)
	local ok, font = pcall(function()
		local base = Font.fromEnum(Enum.Font.BuilderSans)
		return Font.new(base.Family, weight)
	end)
	if ok and font then
		return font
	end
	return Font.fromEnum(Enum.Font.Gotham)
end

local function makeMonoFont()
	local ok, font = pcall(Font.fromEnum, Enum.Font.RobotoMono)
	if ok and font then
		return font
	end
	return Font.fromEnum(Enum.Font.Code)
end

local FONT_TITLE = makeBrandFont(Enum.FontWeight.SemiBold)
local FONT_BODY  = makeBrandFont(Enum.FontWeight.Medium)
local FONT_MONO  = makeMonoFont()

local TWEEN_CARD_OPEN     = TweenInfo.new(0.5, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out)
local TWEEN_REVEAL_OPEN   = TweenInfo.new(0.4, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out)
local TWEEN_BACKDROP_OPEN = TweenInfo.new(0.35, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out)
local TWEEN_CLOSE         = TweenInfo.new(0.3, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out)
local TWEEN_HOVER         = TweenInfo.new(0.25, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

local destroyed           = false
local closing             = false
local awaitingManualClose = false
local connections         = {}
local activeTweens        = {}
local revealList          = {}

local function playTween(inst, info, props)
	local tw = TweenService:Create(inst, info, props)
	activeTweens[#activeTweens + 1] = tw
	tw:Play()
	return tw
end

local function connect(signal, fn)
	local conn = signal:Connect(fn)
	connections[#connections + 1] = conn
	return conn
end

local function registerReveal(inst, prop, targetVal)
	revealList[#revealList + 1] = {
		instance = inst,
		prop     = prop,
		to       = targetVal,
	}
	return inst
end

local function create(className, props, parent)
	local inst = Instance.new(className)
	inst.Name = randomName()
	if props then
		for k, v in pairs(props) do
			inst[k] = v
		end
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end

local screenGui = create("ScreenGui", {
	IgnoreGuiInset = true,
	ResetOnSpawn   = false,
	Enabled        = true,
	DisplayOrder   = 100001,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	AutoLocalize   = false,
})

local function destroyAll()
	if destroyed then return end
	destroyed = true
	closing = true

	for i = 1, #activeTweens do
		pcall(activeTweens[i].Cancel, activeTweens[i])
	end
	table.clear(activeTweens)

	for i = 1, #connections do
		pcall(connections[i].Disconnect, connections[i])
	end
	table.clear(connections)

	if globalEnv[SINGLETON_KEY] == destroyAll then
		globalEnv[SINGLETON_KEY] = nil
	end

	pcall(screenGui.Destroy, screenGui)
end

globalEnv[SINGLETON_KEY] = destroyAll

local backdrop = create("Frame", {
	BackgroundColor3       = Color3.fromRGB(0, 0, 0),
	BorderSizePixel        = 0,
	Size                   = UDim2.fromScale(1, 1),
	Active                 = false,
	BackgroundTransparency = 1,
}, screenGui)
registerReveal(backdrop, "BackgroundTransparency", 0.5)

local card = create("Frame", {
	BackgroundColor3       = Color3.fromRGB(255, 255, 255),
	AnchorPoint            = Vector2.new(0.5, 0.5),
	Position               = UDim2.new(0.5, 0, 0.5, 14),
	Size                   = UDim2.new(0.92, 0, 0, 0),
	AutomaticSize          = Enum.AutomaticSize.Y,
	Active                 = true,
	BorderSizePixel        = 0,
	BackgroundTransparency = 1,
}, screenGui)
registerReveal(card, "BackgroundTransparency", 0)

create("UISizeConstraint", {
	MaxSize = Vector2.new(400, math.huge),
	MinSize = Vector2.new(280, 0),
}, card)

create("UIGradient", {
	Rotation = 270,
	Offset   = Vector2.new(0, -0.1),
	Color    = THEME.WindowColor,
}, card)

create("UICorner", {
	CornerRadius = THEME.CornerRoundness,
}, card)

local cardStroke = create("UIStroke", {
	Color        = THEME.SurfaceStroke,
	Transparency = 1,
}, card)
registerReveal(cardStroke, "Transparency", 0.95)

pcall(function()
	local shadow = Instance.new("UIShadow")
	shadow.Name         = randomName()
	shadow.BlurRadius   = UDim.new(0, 26)
	shadow.Color        = THEME.ShadowColor
	shadow.Transparency = 1
	shadow.ZIndex       = -1
	shadow.Parent       = card
	registerReveal(shadow, "Transparency", 0.55)
end)

create("UIPadding", {
	PaddingLeft   = UDim.new(0, 22),
	PaddingRight  = UDim.new(0, 22),
	PaddingTop    = UDim.new(0, 24),
	PaddingBottom = UDim.new(0, 22),
}, card)

create("UIListLayout", {
	FillDirection       = Enum.FillDirection.Vertical,
	HorizontalAlignment = Enum.HorizontalAlignment.Center,
	SortOrder           = Enum.SortOrder.LayoutOrder,
	Padding             = UDim.new(0, 16),
}, card)

local header = create("Frame", {
	BackgroundTransparency = 1,
	Size                   = UDim2.new(1, 0, 0, 0),
	AutomaticSize          = Enum.AutomaticSize.Y,
	LayoutOrder            = 1,
}, card)

create("UIListLayout", {
	FillDirection = Enum.FillDirection.Vertical,
	SortOrder     = Enum.SortOrder.LayoutOrder,
	Padding       = UDim.new(0, 3),
}, header)

local titleLabel = create("TextLabel", {
	Text                   = TITLE_TEXT,
	Size                   = UDim2.new(1, 0, 0, 0),
	AutomaticSize          = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1,
	FontFace               = FONT_TITLE,
	TextSize               = 18,
	TextColor3             = THEME.TitlingColor,
	TextXAlignment         = Enum.TextXAlignment.Left,
	TextWrapped            = true,
	LayoutOrder            = 1,
	TextTransparency       = 1,
}, header)
registerReveal(titleLabel, "TextTransparency", 0)

local subtitleLabel = create("TextLabel", {
	Text                   = SUBTITLE_TEXT,
	Size                   = UDim2.new(1, 0, 0, 0),
	AutomaticSize          = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1,
	FontFace               = FONT_BODY,
	TextSize               = 14,
	TextColor3             = THEME.TitlingColor,
	TextXAlignment         = Enum.TextXAlignment.Left,
	TextWrapped            = true,
	LayoutOrder            = 2,
	TextTransparency       = 1,
}, header)
registerReveal(subtitleLabel, "TextTransparency", 0.55)

local bodyLabel = create("TextLabel", {
	Text                   = BODY_TEXT,
	Size                   = UDim2.new(1, 0, 0, 0),
	AutomaticSize          = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1,
	FontFace               = FONT_BODY,
	TextSize               = 15,
	TextColor3             = THEME.ContentColor,
	TextXAlignment         = Enum.TextXAlignment.Left,
	TextYAlignment         = Enum.TextYAlignment.Top,
	TextWrapped            = true,
	LayoutOrder            = 2,
	TextTransparency       = 1,
}, card)
registerReveal(bodyLabel, "TextTransparency", 0.5)

local codePanel = create("Frame", {
	BackgroundColor3       = Color3.fromRGB(255, 255, 255),
	BorderSizePixel        = 0,
	Size                   = UDim2.new(1, 0, 0, 0),
	AutomaticSize          = Enum.AutomaticSize.Y,
	LayoutOrder            = 3,
	BackgroundTransparency = 1,
}, card)
registerReveal(codePanel, "BackgroundTransparency", 0)

create("UIGradient", {
	Rotation = 270,
	Color    = THEME.ElementGradient,
}, codePanel)

create("UICorner", {
	CornerRadius = THEME.ElementCornerRadius,
}, codePanel)

local codeStroke = create("UIStroke", {
	Color        = Color3.fromRGB(255, 255, 255),
	Transparency = 1,
}, codePanel)
registerReveal(codeStroke, "Transparency", 0)

create("UIGradient", {
	Rotation = 270,
	Color    = THEME.ElementStrokeGradient,
}, codeStroke)

create("UIPadding", {
	PaddingLeft   = UDim.new(0, 14),
	PaddingRight  = UDim.new(0, 14),
	PaddingTop    = UDim.new(0, 12),
	PaddingBottom = UDim.new(0, 12),
}, codePanel)

local codeBox = create("TextBox", {
	Text                   = UPDATED_LOADSTRING,
	Size                   = UDim2.new(1, 0, 0, 0),
	AutomaticSize          = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1,
	BorderSizePixel        = 0,
	FontFace               = FONT_MONO,
	TextSize               = 12,
	TextColor3             = Color3.fromRGB(224, 228, 236),
	TextXAlignment         = Enum.TextXAlignment.Left,
	TextYAlignment         = Enum.TextYAlignment.Top,
	TextWrapped            = true,
	TextEditable           = false,
	ClearTextOnFocus       = false,
	MultiLine              = false,
	TextTransparency       = 1,
}, codePanel)
registerReveal(codeBox, "TextTransparency", 0.15)

local footer = create("Frame", {
	BackgroundTransparency = 1,
	Size                   = UDim2.new(1, 0, 0, 40),
	LayoutOrder            = 4,
}, card)

local buttonFrame = create("Frame", {
	BackgroundColor3       = THEME.AccentColor,
	BorderSizePixel        = 0,
	Size                   = UDim2.fromScale(1, 1),
	BackgroundTransparency = 1,
}, footer)
registerReveal(buttonFrame, "BackgroundTransparency", 0)

create("UICorner", {
	CornerRadius = THEME.PillCornerRadius,
}, buttonFrame)

local buttonStroke = create("UIStroke", {
	Color        = THEME.AccentStroke,
	Transparency = 1,
}, buttonFrame)
registerReveal(buttonStroke, "Transparency", 0.1)

local buttonLabel = create("TextLabel", {
	Text                   = BUTTON_TEXT,
	Size                   = UDim2.fromScale(1, 1),
	BackgroundTransparency = 1,
	FontFace               = FONT_BODY,
	TextSize               = 16,
	TextColor3             = Color3.fromRGB(255, 255, 255),
	TextXAlignment         = Enum.TextXAlignment.Center,
	TextTruncate           = Enum.TextTruncate.AtEnd,
	TextTransparency       = 1,
}, buttonFrame)
registerReveal(buttonLabel, "TextTransparency", 0)

local buttonHit = create("TextButton", {
	Text                   = "",
	BackgroundTransparency = 1,
	BorderSizePixel        = 0,
	Size                   = UDim2.fromScale(1, 1),
	AutoButtonColor        = false,
	ZIndex                 = 2,
}, buttonFrame)

local function showPopup()
	if destroyed or not screenGui.Parent then return end
	playTween(card, TWEEN_CARD_OPEN, { Position = UDim2.new(0.5, 0, 0.5, 0) })
	for i = 1, #revealList do
		local entry = revealList[i]
		local info = (entry.instance == backdrop) and TWEEN_BACKDROP_OPEN or TWEEN_REVEAL_OPEN
		playTween(entry.instance, info, { [entry.prop] = entry.to })
	end
end

local function closeAndDestroy()
	if destroyed then return end
	closing = true

	for i = 1, #connections do
		pcall(connections[i].Disconnect, connections[i])
	end
	table.clear(connections)

	if not screenGui.Parent then
		destroyAll()
		return
	end

	playTween(card, TWEEN_CLOSE, { Position = UDim2.new(0.5, 0, 0.5, 10) })
	for i = 1, #revealList do
		local entry = revealList[i]
		playTween(entry.instance, TWEEN_CLOSE, { [entry.prop] = 1 })
	end

	task.delay(TWEEN_CLOSE.Time + 0.02, destroyAll)
end

connect(buttonHit.MouseEnter, function()
	if closing or destroyed then return end
	local hoverColor = awaitingManualClose and THEME.NeutralButtonHover or THEME.AccentStroke
	playTween(buttonFrame, TWEEN_HOVER, { BackgroundColor3 = hoverColor })
end)

connect(buttonHit.MouseLeave, function()
	if closing or destroyed then return end
	local idleColor = awaitingManualClose and THEME.NeutralButton or THEME.AccentColor
	playTween(buttonFrame, TWEEN_HOVER, { BackgroundColor3 = idleColor })
end)

connect(buttonHit.MouseButton1Click, function()
	if closing or destroyed then return end

	if awaitingManualClose then
		closeAndDestroy()
		return
	end

	local copied = tryCopyToClipboard(UPDATED_LOADSTRING)
	if copied then
		closing = true
		buttonLabel.Text = COPIED_TEXT
		playTween(buttonStroke, TWEEN_HOVER, { Transparency = 1 })
		playTween(buttonFrame, TWEEN_HOVER, { BackgroundColor3 = THEME.AccentStroke })
		task.delay(COPIED_HOLD_SEC, closeAndDestroy)
	else
		awaitingManualClose = true
		warn("[AXIOS] Clipboard API unavailable. Copy the updated loadstring below:")
		print(UPDATED_LOADSTRING)

		buttonLabel.Text = FALLBACK_BTN_TEXT
		playTween(buttonFrame, TWEEN_HOVER, { BackgroundColor3 = THEME.NeutralButton })
		playTween(buttonStroke, TWEEN_HOVER, {
			Color        = THEME.NeutralButtonStroke,
			Transparency = 0.85,
		})

		pcall(function()
			codeBox:CaptureFocus()
			codeBox.SelectionStart = 1
			codeBox.CursorPosition = #UPDATED_LOADSTRING + 1
		end)
	end
end)

if mountProtectedGui(screenGui) then
	task.spawn(showPopup)
else
	warn("[AXIOS] Failed to mount deprecation popup. Updated loadstring:")
	print(UPDATED_LOADSTRING)
	destroyAll()
end
