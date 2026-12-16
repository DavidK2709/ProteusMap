--- Engine boundary: every UObject call of the mod goes through this module and is guarded, so a
--- changed game build degrades to log lines instead of a broken Lua state. The one exception is
--- the developer probe (proteus.probe), which walks reflection data on its own.
---
--- Lifetime rule: no game object (controller, pawns, player states, the game's widgets) is kept
--- from one tick to the next. UE4SS's IsValid can call a freed object valid once its slot in the
--- object array is reused, and a call on it crashes inside UE4SS. Players and pawns are read fresh
--- from engine fields, which the engine clears itself. Only default objects (never freed), native
--- classes and the textures held by the texture keeper are cached.
---
--- Sizes and positions are in Slate units (pixels divided by the DPI scale), like widget layout.
local UEHelpers = require("UEHelpers")
local util = require("proteus.util")

---@class LinearColor FLinearColor as a Lua table; components 0..1.
---@field R number
---@field G number
---@field B number
---@field A number

---@class OtherPlayerInfo One other player, read now. Plain data only.
---@field key string Address of the PlayerState.
---@field name string|nil Player name; nil when names were not requested.
---@field x number|nil World X; nil while the pawn is not replicated to us (out of range).
---@field y number|nil World Y.
---@field yaw number|nil Heading in degrees.

---@class PingInfo One signal of the game's ping system, read now. Plain data only.
---@field key string The ping's unique ID as text.
---@field x number World X (of the tracked actor for vehicles and bases, else of the ping).
---@field y number World Y.
---@field name string|nil Name shown by the game (the one the player gave it); details only.
---@field kind string|nil Name of the ping data asset, e.g. "DA_BeaconPing"; details only.
---@field path string|nil Object path of that asset, for `pingIcon`; details only.
---@field color LinearColor|nil The ping's colour as set in the game; details only.
---@field visible boolean|nil false when the player hid it in the game, nil when unknown; details only.

---@class proteus.ue
local M = {}

local VISIBILITY_VISIBLE = 0      -- ESlateVisibility::Visible: drawn and hit-testable
local VISIBILITY_SHOWN = 3        -- ESlateVisibility::HitTestInvisible: drawn, never steals input
local VISIBILITY_HIDDEN = 2       -- ESlateVisibility::Hidden
local VISIBILITY_SELF_ONLY = 4    -- ESlateVisibility::SelfHitTestInvisible: children may be hit
local SCROLLBAR_COLLAPSED = 1     -- ESlateVisibility::Collapsed
local CONSUME_WHEEL_ALWAYS = 1    -- EConsumeMouseWheel::Always
local WHEEL_CONTENT = 100000      -- height of the wheel catcher's invisible content
--- Resting scroll offset of the wheel catcher; it is put back here after every read.
M.WHEEL_CENTER = WHEEL_CONTENT / 2
local CLIP_TO_BOUNDS = 1          -- EWidgetClipping::ClipToBounds
local EMOUSELOCK_DONOTLOCK = 0    -- EMouseLockMode::DoNotLock

---@type table<string, userdata> Default objects by path.
local defaults = {}
---@type table<string, userdata> UMG classes by name.
local classes = {}
---@type table<string, userdata> Imported textures by relative path, alive while the keeper holds them.
local textures = {}
local keeper, keeperOuter = nil, nil
---@type { controller: userdata|false|nil, world: userdata|false|nil }|nil Lookups of the running `batch`.
local cache = nil

---@param object userdata
---@return boolean
local function callIsValid(object)
    return object:IsValid()
end

--- Whether a value is a valid UObject. Field reads can yield non-UObject userdata (structs,
--- arrays, functions); those are never valid.
---@param object any
---@return boolean
function M.valid(object)
    if type(object) ~= "userdata" then return false end
    local ok, result = pcall(callIsValid, object)
    return ok and result == true
end

--- Calls `fn(...)` protected; a failure is logged at Verbose level.
---@param label string Name for the log line.
---@param fn function
---@param ... any Arguments for `fn`.
---@return any result The first result of `fn`, or nil on failure.
local function try(label, fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    util.log("Verbose", "%s failed: %s", label, tostring(result))
    return nil
end
M.try = try

--- Reads a UObject field.
---@param object userdata
---@param field string
---@return userdata|nil value nil when the read fails or the value is not a valid UObject.
local function get(object, field)
    local ok, value = pcall(function() return object[field] end)
    if ok and M.valid(value) then return value end
    return nil
end

--- A default object (CDO) by path, cached.
---@param path string Full object path, e.g. "/Script/Engine.Default__GameplayStatics".
---@return userdata|nil
local function default(path)
    local object = defaults[path]
    if not M.valid(object) then
        object = StaticFindObject(path)
        defaults[path] = object
    end
    return object
end

--- Runs `fn(...)` with the player controller and the world looked up at most once. UEHelpers
--- searches the whole object list for the controller on every call, and one tick needs it
--- several times. The lookups are dropped when `fn` returns, so nothing outlives the tick.
---@param fn function
---@param ... any Arguments for `fn`.
function M.batch(fn, ...)
    if cache then return fn(...) end
    cache = {}
    local ok, err = pcall(fn, ...)
    cache = nil
    if not ok then error(err, 0) end
end

--- The local player controller (once per `batch`).
---@return userdata|nil
local function playerController()
    if cache and cache.controller ~= nil then return cache.controller or nil end
    local controller = UEHelpers.GetPlayerController()
    if not M.valid(controller) then controller = nil end
    if cache then cache.controller = controller or false end
    return controller
end
M.playerController = playerController

--- The current world (once per `batch`).
---@return userdata|nil
function M.world()
    if cache and cache.world ~= nil then return cache.world or nil end
    local world = nil
    local controller = playerController()
    if controller then world = try("GetWorld", function() return controller:GetWorld() end) end
    if not M.valid(world) then world = UEHelpers.GetWorld() end
    if not M.valid(world) then world = nil end
    if cache then cache.world = world or false end
    return world
end

--- Whether the current world is the game world (L_Main), not the main menu or a loading level.
---@return boolean gameplay
---@return string|nil name Full name of the world, for log lines.
function M.isGameplayWorld()
    local world = M.world()
    if not world then return false, nil end
    local name = try("GetFullName", function() return world:GetFullName() end)
    return name ~= nil and name:find("L_Main", 1, true) ~= nil, name
end

---@return userdata|nil array GameState.PlayerArray (a TArray of PlayerStates).
local function playerArray()
    local world = M.world()
    local gameState = world and get(world, "GameState")
    if not gameState then return nil end
    local array = nil
    pcall(function() array = gameState.PlayerArray end)
    return array
end

---@return integer|nil count Players in the session; nil when the player array cannot be read.
local function playerCount()
    local array = playerArray()
    if not array then return nil end
    local count = 0
    M.forEach(array, function(playerState)
        if M.valid(playerState) then count = count + 1 end
    end)
    return count
end

--- Whether other players are in the session. Subnautica 2 runs a listen server even in single
--- player, so only the player list tells: more than one player is multiplayer. (The net mode
--- cannot be read: UWorld::GetNetMode is no UFunction.) When the list cannot be read, only a
--- standalone game counts as single player, so a session is never paused by mistake.
---@return boolean
function M.isMultiplayer()
    local count = playerCount()
    if count then return count > 1 end
    local world, lib = M.world(), default("/Script/Engine.Default__KismetSystemLibrary")
    if not world or not M.valid(lib) then return true end
    return try("IsStandalone", function() return lib:IsStandalone(world) end) ~= true
end

--- Whether a game screen is shown: in the viewport or inside another widget (CommonUI layer).
--- A screen the game has dropped (HUD rebuilt) is neither, but exists until garbage collection.
---@param screen userdata
---@return boolean
local function isLive(screen)
    if try("IsInViewport", function() return screen:IsInViewport() end) == true then return true end
    return M.valid(try("GetParent", function() return screen:GetParent() end))
end

--- The game screen to attach to: the live instance of the class, else the first valid one.
---@param className string
---@return userdata|nil screen
---@return boolean live
local function pickScreen(className)
    local all = try("FindAllOf", FindAllOf, className)
    local first = nil
    if type(all) == "table" then
        for _, screen in ipairs(all) do
            if M.valid(screen) then
                if isLive(screen) then return screen, true end
                first = first or screen
            end
        end
    end
    if first then return first, false end
    local one = try("FindFirstOf", FindFirstOf, className)
    if M.valid(one) then return one, false end
    return nil, false
end

--- Finds the widget the overlay is added to. WBP_MainScreen.Layers sits above the HUD and below
--- menus; the HUD screen's root widget is the fallback.
---@return userdata|nil host Panel to add the overlay to.
---@return userdata|nil outer Outer object for new widgets (the screen's WidgetTree).
---@return string|nil ownerKey Address of the game screen, so a rebuilt HUD (a new screen object)
---  is noticed while the old one still exists.
---@return boolean live Whether that screen is shown right now.
function M.findOverlayHost()
    local main, live = pickScreen("WBP_MainScreen_C")
    if main then
        local tree = get(main, "WidgetTree")
        local layers = get(main, "Layers")
        if tree and layers then return layers, tree, M.address(main), live end
        local rootWidget = tree and get(tree, "RootWidget")
        if rootWidget then return rootWidget, tree, M.address(main), live end
    end

    local hud
    hud, live = pickScreen("WBP_HUDScreen_C")
    local tree = hud and get(hud, "WidgetTree")
    local rootWidget = tree and get(tree, "RootWidget")
    if rootWidget then return rootWidget, tree, M.address(hud), live end
    return nil, nil, nil, false
end

--- The owner key of the live game screen.
---@return string|nil key nil when no screen is known to be live (then nothing should change).
function M.liveOwnerKey()
    local _, _, key, live = M.findOverlayHost()
    return live and key or nil
end

---@param name string UMG class name, e.g. "CanvasPanel".
---@return userdata|nil
local function widgetClass(name)
    local class = classes[name]
    if not M.valid(class) then
        class = StaticFindObject("/Script/UMG." .. name)
        classes[name] = class
    end
    return M.valid(class) and class or nil
end

--- Creates a UMG widget.
---@param className string UMG class name, e.g. "Image".
---@param outer userdata Outer object (the host's WidgetTree).
---@return userdata|nil widget
function M.newWidget(className, outer)
    local class = widgetClass(className)
    if not class then
        util.log("Error", "UMG class %s not found", className)
        return nil
    end
    local widget = try("StaticConstructObject", StaticConstructObject, class, outer)
    return M.valid(widget) and widget or nil
end

--- Adds a child to a panel. Canvas slots get top-left anchors and no auto size; slots of other
--- panels are stretched to fill.
---@param parent userdata Panel widget.
---@param child userdata
---@param zOrder integer|nil Only used by canvas slots.
---@return userdata|nil slot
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

--- Stretches a canvas slot over the whole parent.
---@param slot userdata CanvasPanelSlot.
---@param zOrder integer|nil
function M.fill(slot, zOrder)
    try("slot fill", function()
        slot:SetMinimum({ X = 0, Y = 0 })
        slot:SetMaximum({ X = 1, Y = 1 })
        slot:SetOffsets({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
        slot:SetZOrder(zOrder or 0)
    end)
end

--- Sets position and size of a canvas slot.
---@param slot userdata|nil CanvasPanelSlot; nil is ignored.
---@param x number
---@param y number
---@param w number
---@param h number
function M.place(slot, x, y, w, h)
    if not slot then return end
    slot:SetPosition({ X = x, Y = y })
    slot:SetSize({ X = w, Y = h })
end

--- Moves a widget by a render transform (no re-layout).
---@param widget userdata
---@param x number
---@param y number
function M.translate(widget, x, y)
    widget:SetRenderTranslation({ X = x, Y = y })
end

---@param widget userdata
---@param degrees number Clockwise.
function M.rotate(widget, degrees)
    widget:SetRenderTransformAngle(degrees)
end

--- Shows or hides a widget. Shown widgets never take the mouse.
---@param widget userdata
---@param visible boolean
---@param childrenHittable boolean|nil The widget itself ignores the mouse, but a hit-testable
---  child (the mouse catcher) still gets it.
function M.show(widget, visible, childrenHittable)
    local shown = childrenHittable and VISIBILITY_SELF_ONLY or VISIBILITY_SHOWN
    widget:SetVisibility(visible and shown or VISIBILITY_HIDDEN)
end

--- Builds the invisible mouse catcher that covers the screen while the world map is open:
--- `ScrollBox > Button > Spacer`.
---
--- Slate hands the ScrollBox the mouse wheel before the game sees it, so the wheel no longer
--- switches the hotbar; the map reads how far it was scrolled and puts it back to the middle.
--- The Button takes the left mouse button: `IsPressed()` tells while it is held (dragging the
--- map), and it keeps the mouse captured until release. The catcher starts hidden.
---@param parent userdata Overlay CanvasPanel.
---@param outer userdata Outer object for new widgets.
---@param zOrder integer
---@return userdata|nil box The ScrollBox; nil if the catcher could not be built.
---@return userdata|nil button The Button; nil if it could not be built (no dragging then).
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

--- Whether the mouse catcher's button is held down.
---@param button userdata
---@return boolean
function M.isPressed(button)
    return try("IsPressed", function() return button:IsPressed() end) == true
end

--- Turns a mouse-handling widget (mouse catcher, legend checkbox) on (hit-testable) or off (hidden).
---@param widget userdata
---@param active boolean
function M.setInteractive(widget, active)
    widget:SetVisibility(active and VISIBILITY_VISIBLE or VISIBILITY_HIDDEN)
end

--- Creates an invisible checkbox that takes clicks: Slate toggles its state on every click, so a
--- click is never missed between two ticks, and no key binding runs Lua on another thread.
--- Starts hidden.
---@param parent userdata Overlay CanvasPanel.
---@param outer userdata Outer object for new widgets.
---@param zOrder integer
---@return userdata|nil box
---@return userdata|nil slot
function M.newCheckBox(parent, outer, zOrder)
    local box = M.newWidget("CheckBox", outer)
    if not box then return nil, nil end
    local slot = M.attach(parent, box, zOrder)
    if not slot then return nil, nil end
    try("CheckBox SetRenderOpacity", function() box:SetRenderOpacity(0) return true end)
    try("CheckBox IsFocusable", function() box.IsFocusable = false end)
    box:SetVisibility(VISIBILITY_HIDDEN)
    return box, slot
end

---@param box userdata CheckBox.
---@return boolean|nil checked nil when it cannot be read.
function M.isChecked(box)
    local checked = try("IsChecked", function() return box:IsChecked() end)
    if type(checked) ~= "boolean" then return nil end
    return checked
end

---@param box userdata CheckBox.
---@param checked boolean
function M.setChecked(box, checked)
    try("SetIsChecked", function() box:SetIsChecked(checked) return true end)
end

---@param box userdata ScrollBox.
---@return number|nil offset
function M.scrollOffset(box)
    local offset = try("GetScrollOffset", function() return box:GetScrollOffset() end)
    return type(offset) == "number" and offset or nil
end

---@param box userdata ScrollBox.
---@param offset number
function M.setScrollOffset(box, offset)
    try("SetScrollOffset", function() box:SetScrollOffset(offset) return true end)
end

---@param widget userdata
---@param alpha number 0..1
function M.opacity(widget, alpha)
    widget:SetRenderOpacity(alpha)
end

--- Clips a widget's children to its bounds.
---@param widget userdata
function M.clip(widget)
    try("SetClipping", function() widget:SetClipping(CLIP_TO_BOUNDS) end)
end

---@param image userdata
---@param color LinearColor
function M.tint(image, color)
    image:SetColorAndOpacity(color)
end

--- Sets an image's texture; nil leaves the brush unchanged.
---@param image userdata
---@param texture userdata|nil
function M.brush(image, texture)
    if texture then image:SetBrushFromTexture(texture, false) end
end

--- Texture keeper: a hidden panel in our widget tree with one image per imported texture. Only
--- images hold a texture alive; a tooltip texture whose image shows another one would otherwise
--- be garbage collected while still in the cache. The cache lives exactly as long as the keeper:
--- a new widget tree starts with an empty cache (`forgetWorldObjects`).
---@param texture userdata
local function hold(texture)
    if not keeper then return end
    local image = M.newWidget("Image", keeperOuter)
    if not image then return end
    try("keeper AddChildToCanvas", function() return keeper:AddChildToCanvas(image) end)
    try("keeper SetBrushFromTexture", function() image:SetBrushFromTexture(texture, false) return true end)
    try("keeper SetVisibility", function() image:SetVisibility(VISIBILITY_HIDDEN) return true end)
end

--- Sets the keeper panel and lets it hold every texture imported so far.
---@param panel userdata Hidden CanvasPanel in the overlay.
---@param outer userdata Outer object for new widgets.
function M.setTextureKeeper(panel, outer)
    keeper, keeperOuter = panel, outer
    for _, texture in pairs(textures) do hold(texture) end
end

--- Imports an image file as a texture, cached by path while the keeper holds it.
---@param relativePath string Path relative to the Scripts folder.
---@return userdata|nil texture nil (logged) when the file cannot be imported.
function M.texture(relativePath)
    local texture = textures[relativePath]
    if texture and M.valid(texture) then return texture end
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
    hold(texture)
    return texture
end

--- Creates a visible image in a panel.
---@param parent userdata Panel widget.
---@param outer userdata Outer object for new widgets.
---@param texture userdata|nil
---@param color LinearColor|nil Tint.
---@param zOrder integer|nil
---@return userdata|nil image
---@return userdata|nil slot
function M.newImage(parent, outer, texture, color, zOrder)
    local image = M.newWidget("Image", outer)
    if not image then return nil, nil end
    local slot = M.attach(parent, image, zOrder)
    M.brush(image, texture)
    if color then M.tint(image, color) end
    M.show(image, true)
    return image, slot
end

---@return userdata|nil
local function layoutLibrary()
    local lib = default("/Script/UMG.Default__WidgetLayoutLibrary")
    return M.valid(lib) and lib or nil
end

--- Viewport size in Slate units.
---@return number|nil width, number|nil height
function M.viewportSize()
    local world, lib = M.world(), layoutLibrary()
    if not world or not lib then return nil end
    local size = try("GetViewportSize", function() return lib:GetViewportSize(world) end)
    if not size or not size.X or size.X <= 0 then return nil end
    local scale = try("GetViewportScale", function() return lib:GetViewportScale(world) end) or 1
    if scale <= 0 then scale = 1 end
    return size.X / scale, size.Y / scale
end

--- Mouse position on the viewport in Slate units.
---@return number|nil x, number|nil y
function M.mousePosition()
    local world, lib = M.world(), layoutLibrary()
    if not world or not lib then return nil end
    local pos = try("GetMousePositionOnViewport", function() return lib:GetMousePositionOnViewport(world) end)
    if not pos or not pos.X then return nil end
    return pos.X, pos.Y
end

--- The local player controller and its pawn, read now.
---@return userdata|nil controller
---@return userdata|nil pawn
local function controllerAndPawn()
    local controller = playerController()
    if not M.valid(controller) then return nil, nil end
    return controller, get(controller, "Pawn")
end

--- Position and heading of the local player.
---@return number|nil x World X; nil without a pawn.
---@return number|nil y World Y.
---@return number|nil yaw Camera yaw in degrees (0 = +X, clockwise on the map).
function M.playerPose()
    local controller, pawn = controllerAndPawn()
    if not pawn then return nil end

    local location = try("K2_GetActorLocation", function() return pawn:K2_GetActorLocation() end)
    if not location then return nil end

    local rotation = try("GetControlRotation", function() return controller:GetControlRotation() end)
    local yaw = rotation and rotation.Yaw
    if not yaw then
        local forward = try("GetActorForwardVector", function() return pawn:GetActorForwardVector() end)
        yaw = forward and math.deg(math.atan(forward.Y, forward.X)) or 0
    end
    return location.X, location.Y, yaw
end

---@param paused boolean
---@return boolean ok Whether the call went through.
function M.setPaused(paused)
    local world, statics = M.world(), default("/Script/Engine.Default__GameplayStatics")
    if not world or not M.valid(statics) then return false end
    return try("SetGamePaused", function() return statics:SetGamePaused(world, paused) end) ~= nil
end

---@return boolean
function M.isPaused()
    local world, statics = M.world(), default("/Script/Engine.Default__GameplayStatics")
    if not world or not M.valid(statics) then return false end
    return try("IsGamePaused", function() return statics:IsGamePaused(world) end) == true
end

--- Shows or hides the mouse cursor.
---@param visible boolean
---@return boolean|nil previous The previous state, to restore it later; nil without a controller.
function M.setCursorVisible(visible)
    local controller = playerController()
    if not M.valid(controller) then return nil end
    local previous = try("bShowMouseCursor", function() return controller.bShowMouseCursor end)
    try("bShowMouseCursor", function() controller.bShowMouseCursor = visible end)
    return previous
end

--- Input mode while the world map is open: the mouse is released at once (no click needed).
--- Closing restores game-only input.
---@param open boolean
---@param uiOnly boolean|nil While open: clicks and keys no longer reach the game.
---@param focus userdata|nil Widget of ours to focus.
---@return boolean ok
function M.setMapInputMode(open, uiOnly, focus)
    local controller = playerController()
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

--- Whether the game shows the mouse cursor (a menu or text field is open, or our map).
---@return boolean
function M.isCursorVisible()
    local controller = playerController()
    if not M.valid(controller) then return false end
    return try("bShowMouseCursor", function() return controller.bShowMouseCursor end) == true
end

---@return integer|nil frame The engine's frame counter.
local function frameNumber()
    local lib = default("/Script/Engine.Default__KismetSystemLibrary")
    if not M.valid(lib) then return nil end
    local frame = try("GetFrameCount", function() return lib:GetFrameCount() end)
    return type(frame) == "number" and frame or nil
end

local wheelKeys = nil
local lastWheelFrame = nil

--- Mouse wheel this frame, read from the player's input state. Only sees the wheel when the mouse
--- catcher did not take it (fallback). Two polls in one frame count once.
---@return integer delta +1 up, -1 down, 0 none.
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
    local controller = playerController()
    if not M.valid(controller) then return 0 end
    local ok, delta = pcall(function()
        if controller:WasInputKeyJustPressed(wheelKeys.up) then return 1 end
        if controller:WasInputKeyJustPressed(wheelKeys.down) then return -1 end
        return 0
    end)
    return ok and delta or 0
end

--- Stops or resumes mouse look and movement. SetIgnoreMove/LookInput are counters in the engine:
--- every `true` must be paired with a `false`.
---@param ignored boolean
---@return boolean ok Whether the move input call went through.
function M.setGameInputIgnored(ignored)
    local controller = playerController()
    if not M.valid(controller) then return false end
    local ok = try("SetIgnoreMoveInput", function() controller:SetIgnoreMoveInput(ignored) return true end) ~= nil
    try("SetIgnoreLookInput", function() controller:SetIgnoreLookInput(ignored) return true end)
    return ok
end

---@type { pawn: boolean, controller: boolean }|nil What was disabled; the objects are looked up again.
local inputDisabled = nil

--- Takes the pawn's and the controller's input components off the input stack, so their bindings
--- (hotbar, tools, menus) stop firing; key states still update. Enabling undoes exactly what was
--- disabled, on the current controller and pawn, even if the HUD was rebuilt in between.
---@param disabled boolean
---@return boolean ok
function M.setGameInputDisabled(disabled)
    if disabled then
        if inputDisabled then return true end
        local controller, pawn = controllerAndPawn()
        if not controller then return false end
        local done = {}
        done.pawn = pawn ~= nil and try("Pawn DisableInput", function() pawn:DisableInput(controller) return true end) == true
        done.controller = try("Controller DisableInput", function() controller:DisableInput(controller) return true end) == true
        if not done.pawn and not done.controller then return false end
        inputDisabled = done
        return true
    end
    local done = inputDisabled
    inputDisabled = nil
    if not done then return false end
    -- If the pawn changed meanwhile, enabling the new one is harmless.
    local controller, pawn = controllerAndPawn()
    if not controller then return false end
    if done.controller then
        try("Controller EnableInput", function() controller:EnableInput(controller) return true end)
    end
    if done.pawn and pawn then
        try("Pawn EnableInput", function() pawn:EnableInput(controller) return true end)
    end
    return true
end

--- Forgets the disabled input state (after a level change the old world's controller is gone).
function M.forgetInputState()
    inputDisabled = nil
end

--- Converts FString / FText / FName results (userdata with ToString) to a Lua string.
---@param value any
---@return string|nil
function M.str(value)
    if type(value) == "string" then return value end
    if value == nil then return nil end
    local ok, result = pcall(function() return value:ToString() end)
    if ok and type(result) == "string" then return result end
    return nil
end

--- Stable identity of a UObject. UE4SS hands out a fresh Lua wrapper per access, so objects are
--- compared by engine address.
---@param object any
---@return string|nil key nil for invalid objects.
function M.address(object)
    if not M.valid(object) then return nil end
    local ok, result = pcall(function() return object:GetAddress() end)
    if ok and result then return tostring(result) end
    return tostring(object)
end

--- Calls `fn(element)` for each element of a TArray (or a plain Lua list). Errors in `fn` are
--- logged and do not stop the loop.
---@param array any
---@param fn fun(element: any)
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

--- Game language from the engine's active culture.
---@return string|nil code Lowercase language code such as "de" or "en".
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

--- The game clock from the game's own library (UWETimeOfDayStatics): day number and time of day,
--- as the game counts them. A game day lasts `DayLengthMinutes` (24) real minutes.
---@return integer|nil day nil when the clock cannot be read.
---@return integer|nil hour 0..23
---@return integer|nil minute 0..59
function M.gameClock()
    local world = M.world()
    local lib = default("/Script/UWETimeOfDay.Default__UWETimeOfDayStatics")
    if not world or not M.valid(lib) then return nil end
    local day = try("GetDayNumber", function() return lib:GetDayNumber(world) end)
    if type(day) ~= "number" then return nil end
    local hour, minute = nil, nil
    local time = try("GetTimeOfDay", function() return lib:GetTimeOfDay(world) end)
    if time ~= nil then pcall(function() hour, minute = time.Hour, time.Minute end) end
    if type(hour) ~= "number" or type(minute) ~= "number" then
        local fraction = try("GetTimeOfDayFraction", function() return lib:GetTimeOfDayFraction(world) end)
        if type(fraction) ~= "number" then return nil end
        local minutes = math.floor((fraction % 1) * 1440)
        hour, minute = minutes // 60, minutes % 60
    end
    return math.floor(day), math.floor(hour), math.floor(minute)
end

--- Position and heading of an actor, read now.
---@param actor userdata
---@return number|nil x, number|nil y, number|nil yaw
local function actorPose(actor)
    local location = try("K2_GetActorLocation", function() return actor:K2_GetActorLocation() end)
    if not location then return nil end
    local rotation = try("K2_GetActorRotation", function() return actor:K2_GetActorRotation() end)
    return location.X, location.Y, rotation and rotation.Yaw or 0
end

--- Every other player, read fresh from GameState.PlayerArray. Spectators, inactive players and
--- the local player are left out. The pawn comes from the PawnPrivate field (the engine clears it
--- when the pawn goes) and is used at once, never kept.
---@param withNames boolean|nil false skips the name lookup.
---@return OtherPlayerInfo[]
function M.otherPlayers(withNames)
    local array = playerArray()
    if not array then return {} end

    local controller, ownPawn = controllerAndPawn()
    local ownState = controller and get(controller, "PlayerState") or nil
    local ownStateKey = ownState and M.address(ownState)
    local ownPawnKey = ownPawn and M.address(ownPawn)

    local result = {}
    M.forEach(array, function(playerState)
        if not M.valid(playerState) then return end
        local key = M.address(playerState)
        if key == ownStateKey then return end
        local skip = false
        pcall(function() skip = playerState.bOnlySpectator == true or playerState.bIsInactive == true end)
        if skip then return end

        local entry = { key = key }
        local pawn = get(playerState, "PawnPrivate")
        if pawn then
            if M.address(pawn) == ownPawnKey then return end
            entry.x, entry.y, entry.yaw = actorPose(pawn)
        end
        if withNames ~= false then
            entry.name = M.str(try("GetPlayerName", function() return playerState:GetPlayerName() end))
            if not entry.name or entry.name == "" then
                pcall(function() entry.name = M.str(playerState.PlayerNamePrivate) end)
            end
        end
        result[#result + 1] = entry
    end)
    return result
end

local PING_STATICS = "/Script/UWEPingSystem.Default__UWEPingSystemStatics"
---@type { statics: boolean, component: boolean } Ways to ask the game whether a ping is hidden; one that fails is not tried again.
local visibilityCalls = { statics = true, component = true }

--- The ping system of the game state (UWEPingSystemComponent), read now.
---@param world userdata
---@return userdata|nil
local function pingSystem(world)
    local gameState = get(world, "GameState")
    local component = gameState and get(gameState, "PingSystemComponent")
    if component then return component end
    local lib = default(PING_STATICS)
    if not M.valid(lib) then return nil end
    local found = try("GetPingSystemComponent", function() return lib:GetPingSystemComponent(world) end)
    return M.valid(found) and found or nil
end

---@param value any FText, FString or FName.
---@return string|nil text nil when empty or unreadable.
local function nonEmpty(value)
    local text = M.str(value)
    if text and text ~= "" then return text end
    return nil
end

--- Object path without the class prefix of GetFullName ("Class /Game/X.Y" -> "/Game/X.Y").
---@param object userdata
---@return string|nil
local function objectPath(object)
    local full = try("GetFullName", function() return object:GetFullName() end)
    if type(full) ~= "string" then return nil end
    return full:match("^%S+%s+(.+)$") or full
end

--- Whether the game shows a ping to the player: signals can be hidden in the game's signal list.
---@param world userdata
---@param component userdata The ping system.
---@param guid table The ping's unique ID as `{ A, B, C, D }`.
---@param playerState userdata|nil The local player's state.
---@return boolean|nil visible nil when the game cannot be asked.
local function pingVisible(world, component, guid, playerState)
    if not playerState then return nil end
    if visibilityCalls.statics then
        local lib = default(PING_STATICS)
        local ok, result = pcall(function() return lib:IsPingVisibleToPlayer(world, guid, playerState) end)
        if ok and type(result) == "boolean" then return result end
        visibilityCalls.statics = false
        util.log("Verbose", "IsPingVisibleToPlayer unavailable: %s", tostring(result))
    end
    if visibilityCalls.component then
        local ok, result = pcall(function() return component:IsPingHiddenForPlayer(guid, playerState) end)
        if ok and type(result) == "boolean" then return not result end
        visibilityCalls.component = false
        util.log("Verbose", "IsPingHiddenForPlayer unavailable: %s", tostring(result))
    end
    return nil
end

--- Reads one FUWEPing.
---@param ping userdata The struct, an element of ActivePings.
---@param details boolean
---@param world userdata
---@param component userdata
---@param playerState userdata|nil
---@return PingInfo|nil
local function readPing(ping, details, world, component, playerState)
    local id = ping.UniqueID
    local guid = { A = id.A, B = id.B, C = id.C, D = id.D }
    local entry = { key = string.format("%s-%s-%s-%s", guid.A, guid.B, guid.C, guid.D) }
    local actor = ping.bHasTrackingActor == true and get(ping, "TrackingActor") or nil
    if actor then entry.x, entry.y = actorPose(actor) end
    if not entry.x then
        local location = ping.Location
        entry.x, entry.y = location.X, location.Y
    end
    if type(entry.x) ~= "number" or type(entry.y) ~= "number" then return nil end
    if not details then return entry end

    pcall(function() entry.name = nonEmpty(ping.DisplayName) or nonEmpty(ping.OriginalName) end)
    local data = get(ping, "PingData")
    if data then
        entry.kind = M.str(try("GetFName", function() return data:GetFName() end))
        entry.path = objectPath(data)
    end
    pcall(function()
        local c = ping.ThumbnailColor
        entry.color = { R = c.R, G = c.G, B = c.B, A = c.A }
    end)
    entry.visible = pingVisible(world, component, guid, playerState)
    return entry
end

--- Every signal of the game's ping system (GameState.PingSystemComponent.ActivePings): the
--- player's vehicles, bases and beacons, story signals, pings of other players. Tracked actors
--- (vehicles, bases) give the position, as they move; they are used at once, never kept.
---@param withDetails boolean|nil false reads only keys and positions.
---@return PingInfo[]|nil pings nil when the ping system cannot be found.
function M.pings(withDetails)
    local world = M.world()
    local component = world and pingSystem(world)
    if not component then return nil end
    local array = nil
    pcall(function() array = component.ActivePings end)
    local count = array and try("GetArrayNum", function() return array:GetArrayNum() end)
    if type(count) ~= "number" then return nil end

    local details = withDetails ~= false
    local playerState = nil
    if details then
        local controller = playerController()
        playerState = controller and get(controller, "PlayerState") or nil
    end
    local result = {}
    for i = 1, count do
        local ok, entry = pcall(function() return readPing(array[i], details, world, component, playerState) end)
        if ok and entry then
            result[#result + 1] = entry
        elseif not ok then
            util.log("Verbose", "ping %d unreadable: %s", i, tostring(entry))
        end
    end
    return result
end

--- The game's icon for a kind of ping: the Thumbnail texture of its ping data asset. Looked up by
--- path when an image needs it and handed to the image at once; the image's brush holds it.
---@param path string Object path of the ping data asset.
---@return userdata|nil texture
function M.pingIcon(path)
    local data = try("StaticFindObject", StaticFindObject, path)
    if not M.valid(data) then return nil end
    return get(data, "Thumbnail")
end

--- Drops every texture reference together with the keeper. Called when our widgets are gone
--- (HUD rebuilt, level change) or before a new widget tree is built.
function M.forgetWorldObjects()
    textures = {}
    keeper, keeperOuter = nil, nil
    visibilityCalls = { statics = true, component = true }
end

return M
