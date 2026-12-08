-- Engine boundary: every UObject call goes through here and is guarded, so a changed
-- game build degrades to log lines instead of a broken Lua state.
local UEHelpers = require("UEHelpers")
local util = require("proteus.util")

local M = {}

local VISIBILITY_VISIBLE = 0      -- ESlateVisibility::Visible: drawn and hit-testable
local VISIBILITY_SHOWN = 3        -- ESlateVisibility::HitTestInvisible: drawn, never steals input
local VISIBILITY_HIDDEN = 2       -- ESlateVisibility::Hidden
local VISIBILITY_SELF_ONLY = 4    -- ESlateVisibility::SelfHitTestInvisible: children may be hit
local SCROLLBAR_COLLAPSED = 1     -- ESlateVisibility::Collapsed
local CONSUME_WHEEL_ALWAYS = 1    -- EConsumeMouseWheel::Always
local WHEEL_CONTENT = 100000      -- height of the wheel catcher's invisible content
M.WHEEL_CENTER = WHEEL_CONTENT / 2
local CLIP_TO_BOUNDS = 1     -- EWidgetClipping::ClipToBounds

local defaults = {}
local classes = {}
local textures = {}
local cachedController, cachedPawn = nil, nil
local refreshPawnAt = 0

local function callIsValid(object)
    return object:IsValid()
end

-- Field reads can yield non-UObject userdata (structs, arrays, functions); those are never valid.
function M.valid(object)
    if type(object) ~= "userdata" then return false end
    local ok, result = pcall(callIsValid, object)
    return ok and result == true
end

local function try(label, fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    util.log("Verbose", "%s failed: %s", label, tostring(result))
    return nil
end
M.try = try

local function get(object, field)
    local ok, value = pcall(function() return object[field] end)
    if ok and M.valid(value) then return value end
    return nil
end

local function default(path)
    local object = defaults[path]
    if not M.valid(object) then
        object = StaticFindObject(path)
        defaults[path] = object
    end
    return object
end

function M.world()
    local world = UEHelpers.GetWorld()
    if M.valid(world) then return world end
    return nil
end

function M.isGameplayWorld()
    local world = M.world()
    if not world then return false end
    local name = try("GetFullName", function() return world:GetFullName() end)
    return name ~= nil and name:find("L_Main", 1, true) ~= nil
end

local function playerArray()
    local world = M.world()
    local gameState = world and get(world, "GameState")
    if not gameState then return nil end
    local array = nil
    pcall(function() array = gameState.PlayerArray end)
    return array
end

local function playerCount()
    local array = playerArray()
    if not array then return nil end
    local count = 0
    M.forEach(array, function(playerState)
        if M.valid(playerState) then count = count + 1 end
    end)
    return count
end

-- Subnautica 2 runs a listen server even in single player, so the net mode alone is not enough:
-- only more than one player in the session counts as multiplayer.
function M.isMultiplayer()
    local world = M.world()
    if not world then return false end
    local mode = try("GetNetMode", function() return world:GetNetMode() end)
    if mode == nil then return false end
    local networked
    if type(mode) == "number" then
        networked = mode ~= 0
    else
        networked = not tostring(mode):find("Standalone", 1, true) and tostring(mode) ~= "0"
    end
    if not networked then return false end
    local count = playerCount()
    return count == nil or count > 1
end

-- WBP_MainScreen.Layers sits above the HUD and below menus; HUDScreen is the fallback.
function M.findOverlayHost()
    local main = try("FindFirstOf", FindFirstOf, "WBP_MainScreen_C")
    if M.valid(main) then
        local tree = get(main, "WidgetTree")
        local layers = get(main, "Layers")
        if tree and layers then return layers, tree end
        local rootWidget = tree and get(tree, "RootWidget")
        if rootWidget then return rootWidget, tree end
    end

    local hud = try("FindFirstOf", FindFirstOf, "WBP_HUDScreen_C")
    local tree = M.valid(hud) and get(hud, "WidgetTree")
    local rootWidget = tree and get(tree, "RootWidget")
    if rootWidget then return rootWidget, tree end
    return nil, nil
end

local function widgetClass(name)
    local class = classes[name]
    if not M.valid(class) then
        class = StaticFindObject("/Script/UMG." .. name)
        classes[name] = class
    end
    return M.valid(class) and class or nil
end

function M.newWidget(className, outer)
    local class = widgetClass(className)
    if not class then
        util.log("Error", "UMG class %s not found", className)
        return nil
    end
    local widget = try("StaticConstructObject", StaticConstructObject, class, outer)
    return M.valid(widget) and widget or nil
end

-- Returns the slot. Canvas slots get top-left anchors; anything else is stretched to fill.
function M.attach(parent, child, zOrder)
    local slot = try("AddChildToCanvas", function() return parent:AddChildToCanvas(child) end)
    if M.valid(slot) then
        try("slot setup", function()
            slot:SetMinimum({ X = 0, Y = 0 })
            slot:SetMaximum({ X = 0, Y = 0 })
            slot:SetAlignment({ X = 0, Y = 0 })
            slot:SetAutoSize(false)
            slot:SetZOrder(zOrder or 0)
        end)
        return slot
    end
    slot = try("AddChild", function() return parent:AddChild(child) end)
    if M.valid(slot) then
        try("slot fill", function()
            slot:SetHorizontalAlignment(0)
            slot:SetVerticalAlignment(0)
        end)
        return slot
    end
    return nil
end

function M.fill(slot, zOrder)
    try("slot fill", function()
        slot:SetMinimum({ X = 0, Y = 0 })
        slot:SetMaximum({ X = 1, Y = 1 })
        slot:SetOffsets({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
        slot:SetZOrder(zOrder or 0)
    end)
end

function M.place(slot, x, y, w, h)
    if not slot then return end
    slot:SetPosition({ X = x, Y = y })
    slot:SetSize({ X = w, Y = h })
end

function M.translate(widget, x, y)
    widget:SetRenderTranslation({ X = x, Y = y })
end

function M.rotate(widget, degrees)
    widget:SetRenderTransformAngle(degrees)
end

-- childrenHittable: the widget itself ignores the mouse, but a hit-testable child (the wheel
-- catcher) still gets it.
function M.show(widget, visible, childrenHittable)
    local shown = childrenHittable and VISIBILITY_SELF_ONLY or VISIBILITY_SHOWN
    widget:SetVisibility(visible and shown or VISIBILITY_HIDDEN)
end

-- Invisible mouse catcher over the whole screen while the world map is open:
--   ScrollBox > Button > Spacer
-- Slate hands the ScrollBox the mouse wheel before the game sees it, so the wheel no longer switches
-- the hotbar; the map reads how far it was scrolled and puts it back to the middle. The Button takes
-- the left mouse button: IsPressed() tells while it is held (dragging the map), and it keeps the
-- mouse captured until release. Returns box, button (button nil if it could not be built).
function M.newMouseCatcher(parent, outer, zOrder)
    local box = M.newWidget("ScrollBox", outer)
    local spacer = M.newWidget("Spacer", outer)
    if not box or not spacer then return nil end
    local slot = M.attach(parent, box, zOrder)
    if not slot then return nil end
    M.fill(slot, zOrder)
    try("Spacer SetSize", function() spacer:SetSize({ X = 1, Y = WHEEL_CONTENT }) return true end)

    local button = M.newWidget("Button", outer)
    if button and M.valid(try("Button AddChild", function() return button:AddChild(spacer) end)) then
        try("Button SetRenderOpacity", function() button:SetRenderOpacity(0) return true end)
        try("Button IsFocusable", function() button.IsFocusable = false end)
    else
        button = nil
    end
    if not M.valid(try("ScrollBox AddChild", function() return box:AddChild(button or spacer) end)) then
        try("RemoveFromParent", function() box:RemoveFromParent() end)
        return nil
    end
    try("SetScrollBarVisibility", function() box:SetScrollBarVisibility(SCROLLBAR_COLLAPSED) return true end)
    try("SetConsumeMouseWheel", function() box:SetConsumeMouseWheel(CONSUME_WHEEL_ALWAYS) return true end)
    try("SetAnimateWheelScrolling", function() box:SetAnimateWheelScrolling(false) return true end)
    try("SetWheelScrollMultiplier", function() box:SetWheelScrollMultiplier(1) return true end)
    try("bAllowRightClickDragScrolling", function() box.bAllowRightClickDragScrolling = false end)
    box:SetVisibility(VISIBILITY_HIDDEN)
    return box, button
end

function M.isPressed(button)
    return try("IsPressed", function() return button:IsPressed() end) == true
end

function M.setWheelCatcherActive(box, active)
    box:SetVisibility(active and VISIBILITY_VISIBLE or VISIBILITY_HIDDEN)
end

function M.scrollOffset(box)
    local offset = try("GetScrollOffset", function() return box:GetScrollOffset() end)
    return type(offset) == "number" and offset or nil
end

function M.setScrollOffset(box, offset)
    try("SetScrollOffset", function() box:SetScrollOffset(offset) return true end)
end

function M.opacity(widget, alpha)
    widget:SetRenderOpacity(alpha)
end

function M.clip(widget)
    try("SetClipping", function() widget:SetClipping(CLIP_TO_BOUNDS) end)
end

function M.tint(image, color)
    image:SetColorAndOpacity(color)
end

function M.brush(image, texture)
    if texture then image:SetBrushFromTexture(texture, false) end
end

-- Imported textures are cached by path; the cache is revalidated because a level change can GC them.
function M.texture(relativePath)
    local texture = textures[relativePath]
    if M.valid(texture) then return texture end
    local world = M.world()
    local lib = default("/Script/Engine.Default__KismetRenderingLibrary")
    if not world or not M.valid(lib) then return nil end
    texture = try("ImportFileAsTexture2D", function()
        return lib:ImportFileAsTexture2D(world, util.path(relativePath))
    end)
    if not M.valid(texture) then
        util.log("Warning", "texture %s could not be loaded", relativePath)
        return nil
    end
    textures[relativePath] = texture
    return texture
end

function M.newImage(parent, outer, texture, color, zOrder)
    local image = M.newWidget("Image", outer)
    if not image then return nil, nil end
    local slot = M.attach(parent, image, zOrder)
    M.brush(image, texture)
    if color then M.tint(image, color) end
    M.show(image, true)
    return image, slot
end

local function layoutLibrary()
    local lib = default("/Script/UMG.Default__WidgetLayoutLibrary")
    return M.valid(lib) and lib or nil
end

-- Sizes and positions are in Slate units (pixels divided by the DPI scale), matching widget layout.
function M.viewportSize()
    local world, lib = M.world(), layoutLibrary()
    if not world or not lib then return nil end
    local size = try("GetViewportSize", function() return lib:GetViewportSize(world) end)
    if not size or not size.X or size.X <= 0 then return nil end
    local scale = try("GetViewportScale", function() return lib:GetViewportScale(world) end) or 1
    if scale <= 0 then scale = 1 end
    return size.X / scale, size.Y / scale
end

function M.mousePosition()
    local world, lib = M.world(), layoutLibrary()
    if not world or not lib then return nil end
    local pos = try("GetMousePositionOnViewport", function() return lib:GetMousePositionOnViewport(world) end)
    if not pos or not pos.X then return nil end
    return pos.X, pos.Y
end

local function refreshPlayer()
    cachedController = UEHelpers.GetPlayerController()
    cachedPawn = M.valid(cachedController) and get(cachedController, "Pawn") or nil
end

-- Returns world X/Y and the camera yaw in degrees (0 = +X, clockwise on the map).
function M.playerPose(now)
    if not M.valid(cachedPawn) or now >= refreshPawnAt then
        refreshPlayer()
        refreshPawnAt = now + 2.0
    end
    if not M.valid(cachedPawn) then return nil end

    local location = try("K2_GetActorLocation", function() return cachedPawn:K2_GetActorLocation() end)
    if not location then return nil end

    local yaw = nil
    if M.valid(cachedController) then
        local rotation = try("GetControlRotation", function() return cachedController:GetControlRotation() end)
        yaw = rotation and rotation.Yaw
    end
    if not yaw then
        local forward = try("GetActorForwardVector", function() return cachedPawn:GetActorForwardVector() end)
        yaw = forward and math.deg(math.atan(forward.Y, forward.X)) or 0
    end
    return location.X, location.Y, yaw
end

function M.setPaused(paused)
    local world, statics = M.world(), default("/Script/Engine.Default__GameplayStatics")
    if not world or not M.valid(statics) then return false end
    return try("SetGamePaused", function() return statics:SetGamePaused(world, paused) end) ~= nil
end

function M.isPaused()
    local world, statics = M.world(), default("/Script/Engine.Default__GameplayStatics")
    if not world or not M.valid(statics) then return false end
    return try("IsGamePaused", function() return statics:IsGamePaused(world) end) == true
end

function M.setCursorVisible(visible)
    local controller = UEHelpers.GetPlayerController()
    if not M.valid(controller) then return nil end
    local previous = try("bShowMouseCursor", function() return controller.bShowMouseCursor end)
    try("bShowMouseCursor", function() controller.bShowMouseCursor = visible end)
    return previous
end

local EMOUSELOCK_DONOTLOCK = 0

-- Input mode while the world map is open: the mouse is released at once (no click needed) and,
-- with uiOnly, clicks and keys no longer reach the game. focus is a widget of ours.
function M.setMapInputMode(open, uiOnly, focus)
    local controller = UEHelpers.GetPlayerController()
    local lib = default("/Script/UMG.Default__WidgetBlueprintLibrary")
    if not M.valid(controller) or not M.valid(lib) then return false end
    if not open then
        return try("SetInputMode_GameOnly", function() lib:SetInputMode_GameOnly(controller, false) return true end) ~= nil
            or try("SetInputMode_GameOnly", function() lib:SetInputMode_GameOnly(controller) return true end) ~= nil
    end
    if uiOnly then
        return try("SetInputMode_UIOnlyEx", function()
            lib:SetInputMode_UIOnlyEx(controller, focus, EMOUSELOCK_DONOTLOCK, true)
            return true
        end) ~= nil or try("SetInputMode_UIOnlyEx", function()
            lib:SetInputMode_UIOnlyEx(controller, focus, EMOUSELOCK_DONOTLOCK)
            return true
        end) ~= nil
    end
    return try("SetInputMode_GameAndUIEx", function()
        lib:SetInputMode_GameAndUIEx(controller, focus, EMOUSELOCK_DONOTLOCK, false, true)
        return true
    end) ~= nil or try("SetInputMode_GameAndUIEx", function()
        lib:SetInputMode_GameAndUIEx(controller, focus, EMOUSELOCK_DONOTLOCK, false)
        return true
    end) ~= nil
end

function M.isCursorVisible()
    local controller = UEHelpers.GetPlayerController()
    if not M.valid(controller) then return false end
    return try("bShowMouseCursor", function() return controller.bShowMouseCursor end) == true
end

local function frameNumber()
    local lib = default("/Script/Engine.Default__KismetSystemLibrary")
    if not M.valid(lib) then return nil end
    local frame = try("GetFrameCount", function() return lib:GetFrameCount() end)
    return type(frame) == "number" and frame or nil
end

-- Mouse wheel this frame: +1 up, -1 down, 0 none. Read from the player's input state, so it only
-- sees the wheel when the wheel catcher did not take it. Two polls in one frame count once.
local wheelKeys = nil
local lastWheelFrame = nil
function M.wheelDelta()
    local frame = frameNumber()
    if frame then
        if frame == lastWheelFrame then return 0 end
        lastWheelFrame = frame
    end
    if FName == nil then return 0 end
    if not wheelKeys then
        local ok = pcall(function()
            wheelKeys = { up = { KeyName = FName("MouseScrollUp") }, down = { KeyName = FName("MouseScrollDown") } }
        end)
        if not ok then return 0 end
    end
    local controller = M.valid(cachedController) and cachedController or UEHelpers.GetPlayerController()
    if not M.valid(controller) then return 0 end
    local ok, delta = pcall(function()
        if controller:WasInputKeyJustPressed(wheelKeys.up) then return 1 end
        if controller:WasInputKeyJustPressed(wheelKeys.down) then return -1 end
        return 0
    end)
    return ok and delta or 0
end

-- SetIgnoreMove/LookInput are counters in the engine; callers must pair true with false.
function M.setGameInputIgnored(ignored)
    local controller = UEHelpers.GetPlayerController()
    if not M.valid(controller) then return false end
    local ok = try("SetIgnoreMoveInput", function() controller:SetIgnoreMoveInput(ignored) return true end) ~= nil
    try("SetIgnoreLookInput", function() controller:SetIgnoreLookInput(ignored) return true end)
    return ok
end

-- DisableInput takes the pawn's and the controller's input components off the input stack, so their
-- bindings (hotbar, tools, menus) stop firing. Key states still update. Paired: the objects that
-- were disabled are remembered and enabled again, even if the HUD was rebuilt in between.
local inputDisabledOn = nil
function M.setGameInputDisabled(disabled)
    if disabled then
        if inputDisabledOn then return true end
        local controller = UEHelpers.GetPlayerController()
        if not M.valid(controller) then return false end
        local pawn = get(controller, "Pawn")
        local done = {}
        if pawn and try("Pawn DisableInput", function() pawn:DisableInput(controller) return true end) then
            done.pawn = pawn
        end
        if try("Controller DisableInput", function() controller:DisableInput(controller) return true end) then
            done.controller = controller
        end
        if not done.pawn and not done.controller then return false end
        inputDisabledOn = done
        return true
    end
    local done = inputDisabledOn
    inputDisabledOn = nil
    if not done then return false end
    local controller = M.valid(done.controller) and done.controller or UEHelpers.GetPlayerController()
    if not M.valid(controller) then return false end
    if done.controller and M.valid(done.controller) then
        try("Controller EnableInput", function() controller:EnableInput(controller) return true end)
    end
    if done.pawn and M.valid(done.pawn) then
        try("Pawn EnableInput", function() done.pawn:EnableInput(controller) return true end)
    end
    return true
end

-- FString / FText / FName results arrive as userdata with ToString; plain strings pass through.
function M.str(value)
    if type(value) == "string" then return value end
    if value == nil then return nil end
    local ok, result = pcall(function() return value:ToString() end)
    if ok and type(result) == "string" then return result end
    return nil
end

-- Stable identity: UE4SS hands out a fresh Lua wrapper per access, so compare engine addresses.
function M.address(object)
    if not M.valid(object) then return nil end
    local ok, result = pcall(function() return object:GetAddress() end)
    if ok and result then return tostring(result) end
    return tostring(object)
end

-- Calls fn(element) for each UObject in a TArray (or a plain Lua list).
function M.forEach(array, fn)
    if type(array) == "table" then
        for _, value in ipairs(array) do pcall(fn, value) end
        return
    end
    if type(array) ~= "userdata" then return end
    local ok, err = pcall(function()
        array:ForEach(function(_, element)
            local value = element
            local got, object = pcall(function() return element:get() end)
            if got then value = object end
            local fine, failure = pcall(fn, value)
            if not fine then util.log("Verbose", "forEach callback: %s", tostring(failure)) end
        end)
    end)
    if not ok then util.log("Verbose", "TArray ForEach failed: %s", tostring(err)) end
end

-- Game language as a lowercase code ("de", "en"), from the engine's active culture.
function M.language()
    local lib = default("/Script/Engine.Default__KismetInternationalizationLibrary")
    if not M.valid(lib) then return nil end
    for _, name in ipairs({ "GetCurrentLanguage", "GetCurrentCulture" }) do
        local value = try(name, function() return lib[name](lib) end)
        local text = M.str(value)
        if text and text ~= "" then
            return text:lower():match("^(%a+)")
        end
    end
    return nil
end

-- Every other player: { key, name, pawn } from GameState.PlayerArray. The pawn is nil while the
-- server does not replicate it to us (out of network range).
function M.otherPlayers()
    local array = playerArray()
    if not array then return {} end

    local controller = UEHelpers.GetPlayerController()
    local ownState = M.valid(controller) and get(controller, "PlayerState") or nil
    local ownStateKey = ownState and M.address(ownState)
    local ownPawnKey = M.valid(cachedPawn) and M.address(cachedPawn) or nil

    local result = {}
    M.forEach(array, function(playerState)
        if not M.valid(playerState) then return end
        local key = M.address(playerState)
        if key == ownStateKey then return end
        local spectator = false
        pcall(function() spectator = playerState.bOnlySpectator == true end)
        if spectator then return end

        local pawn = try("GetPawn", function() return playerState:GetPawn() end)
        if not M.valid(pawn) then pawn = get(playerState, "PawnPrivate") end
        if pawn and M.address(pawn) == ownPawnKey then return end

        local name = M.str(try("GetPlayerName", function() return playerState:GetPlayerName() end))
        if not name or name == "" then
            pcall(function() name = M.str(playerState.PlayerNamePrivate) end)
        end
        result[#result + 1] = { key = key, name = name, pawn = pawn }
    end)
    return result
end

-- World X/Y and yaw of any actor.
function M.actorPose(actor)
    if not M.valid(actor) then return nil end
    local location = try("K2_GetActorLocation", function() return actor:K2_GetActorLocation() end)
    if not location then return nil end
    local rotation = try("K2_GetActorRotation", function() return actor:K2_GetActorRotation() end)
    return location.X, location.Y, rotation and rotation.Yaw or 0
end

function M.forgetWorldObjects()
    cachedController, cachedPawn = nil, nil
    refreshPawnAt = 0
end

return M
