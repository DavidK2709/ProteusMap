-- Minimap and large map share one widget tree:
--   canvas (fullscreen) > dim, frame, viewport (clipped) > water, content > map, biome labels,
--   markers, other players, player
-- Layout (zoom, mode, screen size) positions everything inside `content` once; per tick only the
-- content offset and the player arrows move, all as render transforms.
local ue = require("proteus.ue")
local util = require("proteus.util")
local catalog = require("proteus.catalog")
local legend = require("proteus.legend")
local text = require("proteus.text")
local players = require("proteus.players")

local M = { largeOpen = false, minimapVisible = true }

local WHITE = { R = 1, G = 1, B = 1, A = 1 }
local EPSILON = 0.25
local STALE_ALPHA = 0.45
local INPUT_RESTORE_DELAY = 0.1   -- seconds after closing before the game gets its input mode back

local Config
local w = nil              -- widgets; nil while detached
local layout = nil
local needLayout = true
local screenW, screenH = nil, nil
local nextAttachAt, nextScreenCheck = 0, 0
local zoom = { mini = 4, large = 1 }
local center = nil         -- large map view centre in map pixels; nil = follow player on next tick
local pausedByUs, previousCursor, inputBlocked, inputModeSet = false, nil, false, false
local restoreInputAt = nil
local wheelBase, wheelStep = nil, nil   -- wheel catcher: confirmed resting offset, smallest step seen
local WHEEL_MAX_STEPS = 4
local WHEEL_SANE = 2000                 -- larger jumps are layout resets, not the wheel
local drag = nil                        -- while the left button is held: start mouse + start centre
local applied = {}         -- last values pushed to render transforms
local hovered = nil
local tooltipShown = false
local clock = 0

function M.init(config)
    Config = config
    legend.init(config)
    text.init(catalog.font)
    players.init(config.OtherPlayers)
    zoom.mini = catalog.getNumber("minimap.zoom", Config.Minimap.Zoom)
    zoom.large = Config.LargeMap.Zoom or 1
    M.minimapVisible = catalog.getFlag("minimap.visible", Config.Minimap.Enabled)
end

local function isActive()
    return M.largeOpen or M.minimapVisible
end

local function othersEnabled()
    return Config.OtherPlayers.Enabled ~= false
end

local function resolveLanguage()
    local wanted = Config.Language or "auto"
    if wanted ~= "auto" then return wanted end
    return ue.language() or "en"
end

local function attach()
    local host, outer = ue.findOverlayHost()
    if not host then return false end

    catalog.applyLanguage(resolveLanguage())

    local canvas = ue.newWidget("CanvasPanel", outer)
    local canvasSlot = canvas and ue.attach(host, canvas, 9000)
    if not canvasSlot then return false end
    ue.fill(canvasSlot, 9000)

    local ok, err = pcall(function()
        local pixel = ue.texture("assets/pixel.png")
        local style = Config.Style
        local built = { host = host, canvas = canvas, outer = outer, markers = {}, biomes = {}, others = {} }

        built.dim, built.dimSlot = ue.newImage(canvas, outer, pixel, { R = 0, G = 0, B = 0, A = Config.LargeMap.DimOpacity }, 0)
        ue.fill(built.dimSlot, 0)
        built.frame, built.frameSlot = ue.newImage(canvas, outer, pixel, style.Border, 10)

        built.viewport = ue.newWidget("CanvasPanel", outer)
        built.viewportSlot = ue.attach(canvas, built.viewport, 20)
        ue.clip(built.viewport)
        ue.show(built.viewport, true)
        built.water, built.waterSlot = ue.newImage(built.viewport, outer, pixel, style.Water, 0)

        built.content = ue.newWidget("CanvasPanel", outer)
        built.contentSlot = ue.attach(built.viewport, built.content, 1)
        ue.show(built.content, true)
        built.map, built.mapSlot = ue.newImage(built.content, outer, ue.texture(catalog.map.image), WHITE, 0)

        for i, biome in ipairs(catalog.biomes) do
            local image, slot = ue.newImage(built.content, outer, ue.texture(biome.label), WHITE, 1)
            built.biomes[i] = { image = image, slot = slot, data = biome, shown = true }
        end
        for i, point in ipairs(catalog.points) do
            local image, slot = ue.newImage(built.content, outer, ue.texture(point.category.icon), WHITE, 2)
            built.markers[i] = { image = image, slot = slot, point = point, shown = true }
        end

        built.player, built.playerSlot = ue.newImage(built.content, outer, ue.texture("assets/player.png"), Config.Player.Color, 10)
        built.tooltip, built.tooltipSlot = ue.newImage(canvas, outer, nil, WHITE, 40)
        ue.show(built.tooltip, false)

        legend.build(canvas, outer, pixel)
        if Config.LargeMap.MouseWheelZoom ~= false or Config.LargeMap.MouseDrag ~= false then
            built.wheel, built.dragButton = ue.newMouseCatcher(canvas, outer, 5)
            if not built.wheel then util.log("Info", "mouse catcher unavailable, wheel zoom falls back to polling") end
            if built.wheel and not built.dragButton then util.log("Info", "drag button unavailable, map dragging is off") end
        end
        ue.show(canvas, false)
        built.canvasShown = false
        w = built
    end)

    if not ok then
        util.log("Error", "overlay build failed: %s", tostring(err))
        ue.try("RemoveFromParent", function() canvas:RemoveFromParent() end)
        return false
    end
    util.log("Info", "overlay attached")
    return true
end

local function computeLayout()
    local map = catalog.map
    local l = { large = M.largeOpen }
    if l.large then
        local cfg = Config.LargeMap
        local fit = math.min(screenW * cfg.WidthRatio / map.width, screenH * cfg.HeightRatio / map.height)
        l.w, l.h = map.width * fit, map.height * fit
        l.x, l.y = (screenW - l.w) / 2, (screenH - l.h) / 2
        l.scale = fit * zoom.large
        l.markerW = Config.Markers.Size
        l.playerSize = Config.Player.LargeMapSize
    else
        local cfg = Config.Minimap
        l.w, l.h = cfg.Size, cfg.Size
        local right = cfg.Anchor == "TopRight" or cfg.Anchor == "BottomRight"
        local bottom = cfg.Anchor == "BottomLeft" or cfg.Anchor == "BottomRight"
        l.x = right and (screenW - l.w - cfg.MarginX) or cfg.MarginX
        l.y = bottom and (screenH - l.h - cfg.MarginY) or cfg.MarginY
        l.scale = math.min(l.w / map.width, l.h / map.height) * zoom.mini
        l.markerW = Config.Markers.MinimapSize
        l.playerSize = Config.Player.Size
    end
    l.markerH = l.markerW * catalog.pinAspect
    l.contentW, l.contentH = map.width * l.scale, map.height * l.scale
    return l
end

function M.refreshVisibility()
    if not w or not layout then return end
    local markersAllowed = layout.large or Config.Minimap.ShowMarkers
    for _, marker in ipairs(w.markers) do
        local visible = markersAllowed and marker.point.category.visible
        if marker.shown ~= visible then
            ue.show(marker.image, visible)
            marker.shown = visible
        end
    end
    local biomesVisible = catalog.biomesVisible() and (layout.large or Config.Minimap.ShowBiomeNames)
    for _, biome in ipairs(w.biomes) do
        if biome.shown ~= biomesVisible then
            ue.show(biome.image, biomesVisible)
            biome.shown = biomesVisible
        end
    end
    legend.refresh()
end

local function applyLayout(l)
    local border = Config.Style.BorderThickness
    ue.place(w.frameSlot, l.x - border, l.y - border, l.w + 2 * border, l.h + 2 * border)
    ue.place(w.viewportSlot, l.x, l.y, l.w, l.h)
    ue.place(w.waterSlot, 0, 0, l.w, l.h)
    ue.place(w.contentSlot, 0, 0, l.contentW, l.contentH)
    ue.place(w.mapSlot, 0, 0, l.contentW, l.contentH)

    for _, marker in ipairs(w.markers) do
        local p = marker.point
        ue.place(marker.slot, p.x * l.scale - l.markerW / 2, p.y * l.scale - l.markerH, l.markerW, l.markerH)
    end
    for _, biome in ipairs(w.biomes) do
        local b = biome.data
        ue.place(biome.slot, b.x * l.scale - b.labelW / 2, b.y * l.scale - b.labelH / 2, b.labelW, b.labelH)
    end
    ue.place(w.playerSlot, 0, 0, l.playerSize, l.playerSize)

    ue.show(w.dim, l.large and Config.LargeMap.DimOpacity > 0)
    local alpha = l.large and 1 or Config.Minimap.Opacity
    ue.opacity(w.viewport, alpha)
    ue.opacity(w.frame, alpha)

    if w.wheel then
        ue.setWheelCatcherActive(w.wheel, l.large)
        wheelBase = nil
    end

    legend.layout(l)
    applied = {}
    for _, item in ipairs(w.others) do item.applied = {} end
    layout = l
    M.refreshVisibility()
end

local function contentOffset(l, cx, cy)
    local ox, oy = l.w / 2 - cx * l.scale, l.h / 2 - cy * l.scale
    if l.large then
        ox = l.contentW <= l.w and (l.w - l.contentW) / 2 or util.clamp(ox, l.w - l.contentW, 0)
        oy = l.contentH <= l.h and (l.h - l.contentH) / 2 or util.clamp(oy, l.h - l.contentH, 0)
    end
    return ox, oy
end

local function clampCenter()
    if not center or not layout then return end
    local map = catalog.map
    local halfW, halfH = layout.w / 2 / layout.scale, layout.h / 2 / layout.scale
    center.x = halfW * 2 >= map.width and map.width / 2 or util.clamp(center.x, halfW, map.width - halfW)
    center.y = halfH * 2 >= map.height and map.height / 2 or util.clamp(center.y, halfH, map.height - halfH)
end

-- Other players --------------------------------------------------------------------------------

local function hideOthers(from)
    for i = from, #w.others do
        local item = w.others[i]
        if item.shown then
            ue.show(item.arrow, false)
            if item.label then item.label:show(false) end
            item.shown = false
        end
    end
end

local function updateOthers(l)
    local cfg = Config.OtherPlayers
    local visible = othersEnabled() and catalog.isVisible("players") and (l.large or cfg.ShowOnMinimap ~= false)
    if not visible then
        hideOthers(1)
        return
    end
    local showNames = l.large and cfg.ShowNames ~= false or (not l.large and cfg.MinimapNames == true)
    local size = l.playerSize
    for i, p in ipairs(players.list) do
        local item = w.others[i]
        if not item then
            local arrow, slot = ue.newImage(w.content, w.outer, ue.texture("assets/player.png"), p.color, 9)
            item = { arrow = arrow, slot = slot, label = text.new(w.content, w.outer, 9), shown = true, applied = {} }
            w.others[i] = item
        end
        if not item.shown then
            ue.show(item.arrow, true)
            item.shown = true
        end
        if item.color ~= p.color then
            ue.tint(item.arrow, p.color)
            item.color = p.color
        end
        if item.size ~= size then
            ue.place(item.slot, 0, 0, size, size)
            item.size = size
        end
        local a = item.applied
        local ax, ay = p.x * l.scale - size / 2, p.y * l.scale - size / 2
        if not a.ax or math.abs(ax - a.ax) > EPSILON or math.abs(ay - a.ay) > EPSILON then
            ue.translate(item.arrow, ax, ay)
            a.ax, a.ay = ax, ay
        end
        if p.yaw and (not a.yaw or math.abs(p.yaw - a.yaw) > 0.5) then
            ue.rotate(item.arrow, p.yaw)
            a.yaw = p.yaw
        end
        local alpha = p.live and 1 or STALE_ALPHA
        if a.alpha ~= alpha then
            ue.opacity(item.arrow, alpha)
            if item.label then item.label:opacity(alpha) end
            a.alpha = alpha
        end
        if item.label then
            item.label:show(showNames)
            if showNames then
                local name = p.live and p.name or catalog.text("player_stale", p.name)
                local _, lh = item.label:set(name, 12)
                item.label:move(ax + size + 2, ay + size / 2 - lh / 2)
            end
        end
    end
    hideOthers(#players.list + 1)
end

-- Tooltips ------------------------------------------------------------------------------------

local function hideTooltip()
    if tooltipShown then
        ue.show(w.tooltip, false)
        tooltipShown = false
    end
    hovered = nil
end

local function updateHover(ox, oy)
    local mx, my = ue.mousePosition()
    if not mx then return end
    legend.hover(mx, my)

    local best = nil
    local inside = mx >= layout.x and mx <= layout.x + layout.w and my >= layout.y and my <= layout.y + layout.h
    if inside and not legend.contains(mx, my) then
        local bestDist = Config.Markers.HoverRadius ^ 2
        local baseX, baseY = layout.x + ox, layout.y + oy - layout.markerH * 0.62
        for _, marker in ipairs(w.markers) do
            if marker.shown then
                local dx = baseX + marker.point.x * layout.scale - mx
                local dy = baseY + marker.point.y * layout.scale - my
                local dist = dx * dx + dy * dy
                if dist < bestDist then best, bestDist = marker, dist end
            end
        end
    end

    if best ~= hovered then
        hovered = best
        if not best then
            hideTooltip()
            return
        end
        ue.brush(w.tooltip, ue.texture(best.point.tooltip))
        ue.show(w.tooltip, true)
        tooltipShown = true
    end
    if not hovered then return end

    local p = hovered.point
    local tx = mx + 18
    if tx + p.tooltipW > screenW - 8 then tx = mx - 18 - p.tooltipW end
    local ty = util.clamp(my - p.tooltipH / 2, 8, screenH - p.tooltipH - 8)
    ue.place(w.tooltipSlot, tx, ty, p.tooltipW, p.tooltipH)
end

local function setCanvasShown(shown)
    if w and w.canvasShown ~= shown then
        ue.show(w.canvas, shown, true)
        w.canvasShown = shown
    end
end

-- Gives the game its normal input mode back, unless something else (the game's own menu, opened
-- with the same Esc press) has shown the mouse cursor in the meantime.
local function restoreInputMode(now)
    if not restoreInputAt or now < restoreInputAt then return end
    restoreInputAt = nil
    if M.largeOpen or ue.isCursorVisible() then return end
    ue.setMapInputMode(false)
end

-- Mouse wheel on the open world map. The wheel catcher scrolls instead of the game; its offset is
-- read here and reset to the middle, so several notches between two ticks are not lost. Without a
-- catcher the wheel is polled from the player's input state.
local function readWheel()
    if Config.LargeMap.MouseWheelZoom == false then return end
    if not w.wheel then
        local delta = ue.wheelDelta()
        if delta ~= 0 then M.zoom(delta, true) end
        return
    end
    local offset = ue.scrollOffset(w.wheel)
    if not offset then return end
    local moved = offset - (wheelBase or ue.WHEEL_CENTER)
    if not wheelBase or math.abs(moved) > WHEEL_SANE then
        if math.abs(offset - ue.WHEEL_CENTER) < 0.5 then
            wheelBase = ue.WHEEL_CENTER
        else
            wheelBase = nil
            ue.setScrollOffset(w.wheel, ue.WHEEL_CENTER)
        end
        return
    end
    if math.abs(moved) < 0.5 then return end
    ue.setScrollOffset(w.wheel, ue.WHEEL_CENTER)
    local size = math.abs(moved)
    wheelStep = math.max(4, wheelStep and math.min(wheelStep, size) or size)
    local steps = util.clamp(math.floor(size / wheelStep + 0.5), 1, WHEEL_MAX_STEPS)
    M.zoom(moved < 0 and 1 or -1, true, steps)   -- scrolling up moves the offset towards 0
end

-- Dragging the world map: the map point grabbed at the press stays under the mouse. A press on the
-- legend or outside the map does not drag.
local function updateDrag()
    if not w.dragButton or Config.LargeMap.MouseDrag == false or not ue.isPressed(w.dragButton) then
        drag = nil
        return
    end
    local mx, my = ue.mousePosition()
    if not mx then return end
    if not drag then
        local inside = mx >= layout.x and mx <= layout.x + layout.w and my >= layout.y and my <= layout.y + layout.h
        drag = { blocked = not inside or legend.contains(mx, my), x = mx, y = my, cx = center.x, cy = center.y }
        return
    end
    if drag.blocked then return end
    center.x = drag.cx - (mx - drag.x) / layout.scale
    center.y = drag.cy - (my - drag.y) / layout.scale
    clampCenter()
end

function M.tick(now)
    clock = now
    restoreInputMode(now)
    if not isActive() then
        setCanvasShown(false)
        return
    end

    if not w or not ue.valid(w.canvas) or not ue.valid(w.host) then
        w = nil
        if now < nextAttachAt then return end
        nextAttachAt = now + 1
        if not ue.isGameplayWorld() or not attach() then return end
        needLayout = true
    end

    if needLayout or now >= nextScreenCheck then
        nextScreenCheck = now + 1
        local sw, sh = ue.viewportSize()
        if sw and (sw ~= screenW or sh ~= screenH) then
            screenW, screenH = sw, sh
            needLayout = true
        end
    end
    if not screenW then return end

    local wx, wy, yaw = ue.playerPose(now)
    if not wx then return end
    local px, py = catalog.worldToMap(wx, wy)

    if needLayout then
        needLayout = false
        applyLayout(computeLayout())
    end
    if layout.large and not center then
        center = { x = px, y = py }
        clampCenter()
    end
    if layout.large then updateDrag() end
    setCanvasShown(true)

    local ox, oy = contentOffset(layout, layout.large and center.x or px, layout.large and center.y or py)
    if not applied.ox or math.abs(ox - applied.ox) > EPSILON or math.abs(oy - applied.oy) > EPSILON then
        ue.translate(w.content, ox, oy)
        applied.ox, applied.oy = ox, oy
    end

    local half = layout.playerSize / 2
    local ax, ay = px * layout.scale - half, py * layout.scale - half
    if not applied.ax or math.abs(ax - applied.ax) > EPSILON or math.abs(ay - applied.ay) > EPSILON then
        ue.translate(w.player, ax, ay)
        applied.ax, applied.ay = ax, ay
    end
    if not applied.yaw or math.abs(yaw - applied.yaw) > 0.5 then
        ue.rotate(w.player, yaw)
        applied.yaw = yaw
    end

    if othersEnabled() then
        players.update(now)
        updateOthers(layout)
    end

    if layout.large then
        updateHover(ox, oy)
        readWheel()
    end
end

function M.setLargeOpen(open)
    if open == M.largeOpen then return end
    M.largeOpen = open
    if open then
        center = nil
        restoreInputAt = nil
        local multiplayer = ue.isMultiplayer()
        local allowPause = Config.LargeMap.PauseGame and (Config.LargeMap.PauseInMultiplayer or not multiplayer)
        pausedByUs = allowPause and ue.setPaused(true) or false
        previousCursor = ue.setCursorVisible(true)
        if Config.LargeMap.BlockGameInput ~= false then
            -- The mouse is released right away; mouse look and movement stop. While the game keeps
            -- running (multiplayer), clicks and keys are kept from the game entirely.
            inputBlocked = ue.setGameInputIgnored(true)
            ue.setGameInputDisabled(true)
            inputModeSet = ue.setMapInputMode(true, not pausedByUs, w and w.canvas or nil)
        end
        util.log("Info", "world map opened (%s, game %s)", multiplayer and "multiplayer" or "single player",
            pausedByUs and "paused" or "running")
    else
        if pausedByUs then ue.setPaused(false) end
        pausedByUs = false
        if inputBlocked then ue.setGameInputIgnored(false) end
        inputBlocked = false
        ue.setGameInputDisabled(false)
        ue.setCursorVisible(previousCursor == true)
        if inputModeSet then restoreInputAt = clock + INPUT_RESTORE_DELAY end
        inputModeSet = false
        drag = nil
        if w then hideTooltip() end
    end
    needLayout = true
end

-- While a game menu, the pause menu or a text field (renaming lockers or signals) is open, the
-- game shows the mouse cursor or is paused; map hotkeys then belong to the game. On our own open
-- map they always work.
function M.hotkeysAllowed()
    if M.largeOpen or Config.IgnoreKeysInMenus == false then return true end
    if ue.isCursorVisible() or ue.isPaused() then
        util.log("Verbose", "hotkey ignored: a game menu or text field is open")
        return false
    end
    return true
end

function M.toggleMinimap()
    M.minimapVisible = not M.minimapVisible
    catalog.set("minimap.visible", M.minimapVisible)
    catalog.save()
end

-- Map pixel under the mouse and the mouse offset inside the map, or nil outside the large map.
local function mouseOnMap()
    if not M.largeOpen or not w or not layout or not layout.large or not applied.ox then return nil end
    local mx, my = ue.mousePosition()
    if not mx then return nil end
    local vx, vy = mx - layout.x, my - layout.y
    if vx < 0 or vx > layout.w or vy < 0 or vy > layout.h then return nil end
    return (vx - applied.ox) / layout.scale, (vy - applied.oy) / layout.scale, vx, vy
end

-- atMouse: keep the map point under the mouse in place (mouse wheel). steps: zoom levels at once.
function M.zoom(direction, atMouse, steps)
    local factor = (direction > 0 and Config.ZoomFactor or 1 / Config.ZoomFactor) ^ (steps or 1)
    if M.largeOpen then
        local anchorX, anchorY, vx, vy = nil, nil, nil, nil
        if atMouse then anchorX, anchorY, vx, vy = mouseOnMap() end
        local before = zoom.large
        zoom.large = util.clamp(zoom.large * factor, 1, Config.LargeMap.ZoomMax)
        if zoom.large == before then return end
        drag = nil   -- a running drag restarts from the new scale
        if layout and center then
            layout = computeLayout()
            if anchorX then
                center.x = anchorX - (vx - layout.w / 2) / layout.scale
                center.y = anchorY - (vy - layout.h / 2) / layout.scale
            end
            clampCenter()
        end
    elseif M.minimapVisible then
        zoom.mini = util.clamp(zoom.mini * factor, Config.Minimap.ZoomMin, Config.Minimap.ZoomMax)
        catalog.set("minimap.zoom", string.format("%.3f", zoom.mini))
        catalog.save()
    else
        return
    end
    needLayout = true
end

function M.pan(dx, dy)
    if not M.largeOpen or not center or not layout then return end
    local step = Config.LargeMap.PanStep / layout.scale
    center.x = center.x + dx * layout.w * step
    center.y = center.y + dy * layout.h * step
    clampCenter()
end

function M.centerOnPlayer()
    if M.largeOpen then center, drag = nil, nil end
end

function M.click()
    if not M.largeOpen or not w then return end
    local mx, my = ue.mousePosition()
    if mx and legend.click(mx, my) then
        M.refreshVisibility()
        catalog.save()
    end
end

-- The HUD can be rebuilt (respawn, possession change); remove our tree so it is re-attached to the live one.
function M.detach()
    if w and ue.valid(w.canvas) then
        ue.try("RemoveFromParent", function() w.canvas:RemoveFromParent() end)
    end
    w, layout, hovered, drag = nil, nil, nil, nil
    tooltipShown = false
    needLayout = true
    nextAttachAt = 0
    applied = {}
    ue.forgetWorldObjects()
    legend.reset()
end

-- After a level change the widgets, the pause state and the player list belong to the old world.
function M.reset()
    M.detach()
    M.largeOpen = false
    pausedByUs, previousCursor, inputBlocked, inputModeSet = false, nil, false, false
    ue.setGameInputDisabled(false)   -- forgets the old world's objects (they are no longer valid)
    restoreInputAt = nil
    wheelBase = nil
    center = nil
    players.reset()
end

return M
