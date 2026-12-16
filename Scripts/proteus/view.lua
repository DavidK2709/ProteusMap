--- Minimap and large world map. Both share one widget tree:
---
---     canvas (fullscreen) > dim, frame, viewport (clipped) > water, content > map, region labels,
---                                                           biome labels, markers, signals,
---                                                           other players, player
---                         > info lines (location, clock), tooltip, legend, mouse catcher,
---                           texture keeper
---
--- A layout (zoom, mode, screen size) positions everything inside `content` once; per tick only
--- the content offset, the player arrows and the signals move, all as render transforms.
local ue = require("proteus.ue")
local util = require("proteus.util")
local catalog = require("proteus.catalog")
local legend = require("proteus.legend")
local text = require("proteus.text")
local players = require("proteus.players")
local signals = require("proteus.signals")
local location = require("proteus.location")

---@class Layout Geometry of the current mode, in Slate units.
---@field large boolean World map (true) or minimap.
---@field x number Left edge of the map viewport on screen.
---@field y number Top edge of the map viewport on screen.
---@field w number Viewport width.
---@field h number Viewport height.
---@field scale number Slate units per map pixel.
---@field contentW number Width of the whole map at this scale.
---@field contentH number Height of the whole map at this scale.
---@field markerW number Pin width.
---@field markerH number Pin height.
---@field playerSize number Player arrow size.

---@class proteus.view
---@field largeOpen boolean Whether the world map is open.
---@field minimapVisible boolean Whether the minimap is switched on.
local M = { largeOpen = false, minimapVisible = true }

local WHITE = { R = 1, G = 1, B = 1, A = 1 }
local EPSILON = 0.25              -- smaller moves are not pushed to the widgets
local STALE_ALPHA = 0.45          -- opacity of players whose position is only the last known one
local INPUT_RESTORE_DELAY = 0.1   -- seconds after closing before the game gets its input mode back
local WHEEL_MAX_STEPS = 4         -- zoom steps per tick at most, however fast the wheel turns
local WHEEL_SANE = 2000           -- larger scroll jumps are layout resets, not the wheel
local INFO_INTERVAL = 0.5         -- seconds between updates of the info lines below the minimap
local INFO_SIZE = 13              -- font size of the info lines
local INFO_GAP = 2                -- space between the frame and the info lines, and between lines
local CLOCK_RETRY = 10            -- seconds between attempts while the game clock cannot be read

---@type ProteusConfig
local Config
---@type table|nil Our widgets; nil while detached.
local w = nil
---@type Layout|nil
local layout = nil
local needLayout = true
local screenW, screenH = nil, nil
local nextAttachAt, nextScreenCheck = 0, 0
local zoom = { mini = 4, large = 1 }
---@type { x: number, y: number }|nil Large map view centre in map pixels; nil = player on the next tick.
local center = nil
local pausedByUs, previousCursor, inputBlocked, inputModeSet = false, nil, false, false
local restoreInputAt = nil
local wheelBase, wheelStep = nil, nil   -- mouse catcher: confirmed resting offset, smallest step seen
---@type { blocked: boolean, x: number, y: number, cx: number, cy: number }|nil Running drag: start mouse and start centre.
local drag = nil
local applied = {}         -- last values pushed to render transforms
local hovered = nil        -- marker under the mouse
local tooltipShown = false
local clock = 0
local nextIgnoredLog = 0   -- clock time from which an ignored hotkey is logged again
local nextInfoUpdate = 0
local clockFailures, nextClockTry = 0, 0

--- Reads the settings and the remembered minimap state.
---@param config ProteusConfig
function M.init(config)
    Config = config
    legend.init(config)
    text.init(catalog.font)
    players.init(config.OtherPlayers)
    signals.init(config.Signals)
    zoom.mini = catalog.getNumber("minimap.zoom", Config.Minimap.Zoom)
    zoom.large = Config.LargeMap.Zoom or 1
    M.minimapVisible = catalog.getFlag("minimap.visible", Config.Minimap.Enabled)
end

---@return boolean
local function isActive()
    return M.largeOpen or M.minimapVisible
end

---@return boolean
local function othersEnabled()
    return Config.OtherPlayers.Enabled ~= false
end

---@return boolean
local function signalsEnabled()
    return Config.Signals.Enabled ~= false
end

---@return string lang Configured language, or the game's language for "auto".
local function resolveLanguage()
    local wanted = Config.Language or "auto"
    if wanted ~= "auto" then return wanted end
    return ue.language() or "en"
end

--- Builds the whole widget tree into the game's screen, hidden until the first layout.
---@return boolean ok
local function attach()
    local host, outer, ownerKey = ue.findOverlayHost()
    if not host then return false end

    catalog.applyLanguage(resolveLanguage())
    ue.forgetWorldObjects()   -- textures of an earlier widget tree may already be freed

    local canvas = ue.newWidget("CanvasPanel", outer)
    local canvasSlot = canvas and ue.attach(host, canvas, 9000)
    if not canvasSlot then return false end
    ue.fill(canvasSlot, 9000)

    local ok, err = pcall(function()
        local pixel = ue.texture("assets/pixel.png")
        local style = Config.Style
        local built = { host = host, canvas = canvas, outer = outer, ownerKey = ownerKey,
                        markers = {}, biomes = {}, regions = {}, others = {}, signals = {} }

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

        -- Region labels first: at the same z-order, biome labels are drawn on top of them.
        for i, region in ipairs(catalog.regions) do
            local image, slot = ue.newImage(built.content, outer, ue.texture(region.label), WHITE, 1)
            built.regions[i] = { image = image, slot = slot, data = region, shown = true }
        end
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
        built.location = text.new(canvas, outer, 15)
        built.clock = text.new(canvas, outer, 16)
        for _, line in pairs({ location = built.location, clock = built.clock }) do
            line:show(false)
            line:opacity(Config.Minimap.Opacity or 1)
        end

        legend.build(canvas, outer, pixel)
        if Config.LargeMap.MouseWheelZoom ~= false or Config.LargeMap.MouseDrag ~= false then
            built.wheel, built.dragButton = ue.newMouseCatcher(canvas, outer, 5)
            if not built.wheel then util.log("Info", "mouse catcher unavailable, wheel zoom falls back to polling") end
            if built.wheel and not built.dragButton then util.log("Info", "drag button unavailable, map dragging is off") end
        end
        built.keeper = ue.newWidget("CanvasPanel", outer)
        if built.keeper and ue.attach(canvas, built.keeper, -1) then
            ue.show(built.keeper, false)
            ue.setTextureKeeper(built.keeper, outer)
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

--- Geometry for the current mode, zoom and screen size.
---@return Layout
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

--- Shows or hides label images (biome or region names) as a group.
---@param items table[] `{ image, shown }` entries.
---@param visible boolean
local function showLabels(items, visible)
    for _, item in ipairs(items) do
        if item.shown ~= visible then
            ue.show(item.image, visible)
            item.shown = visible
        end
    end
end

--- Shows or hides markers, biome and region names according to the legend and the minimap settings.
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
    showLabels(w.biomes, catalog.biomesVisible() and (layout.large or Config.Minimap.ShowBiomeNames == true))
    showLabels(w.regions, catalog.regionsVisible() and (layout.large or Config.Minimap.ShowRegionNames == true))
    legend.refresh()
end

--- Positions every widget for a layout and makes it the current one.
---@param l Layout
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
    for _, list in ipairs({ w.regions, w.biomes }) do
        for _, item in ipairs(list) do
            local d = item.data
            ue.place(item.slot, d.x * l.scale - d.labelW / 2, d.y * l.scale - d.labelH / 2, d.labelW, d.labelH)
        end
    end
    ue.place(w.playerSlot, 0, 0, l.playerSize, l.playerSize)
    -- Slate caches what it drew. Pins that leave the clipped viewport (world map -> minimap) are
    -- not painted again, so their old picture could stay on screen while another mod or a game
    -- menu keeps that frame busy. Hiding and showing the content in the same tick makes Slate
    -- rebuild it; both happen before the next paint, so nothing flickers.
    ue.show(w.content, false)
    ue.show(w.content, true)

    ue.show(w.dim, l.large and Config.LargeMap.DimOpacity > 0)
    local alpha = l.large and 1 or Config.Minimap.Opacity
    ue.opacity(w.viewport, alpha)
    ue.opacity(w.frame, alpha)

    if w.wheel then
        ue.setInteractive(w.wheel, l.large)
        wheelBase = nil
    end

    legend.layout(l)
    applied = {}
    for _, item in ipairs(w.others) do item.applied = {} end
    for _, item in ipairs(w.signals) do item.applied = {} end
    layout = l
    M.refreshVisibility()
end

--- Offset of `content` inside the viewport that puts a map point in the middle. On the large map
--- the map edges are not scrolled past, and a map smaller than the viewport is centred.
---@param l Layout
---@param cx number Map pixel X to centre on.
---@param cy number Map pixel Y to centre on.
---@return number ox, number oy
local function contentOffset(l, cx, cy)
    local ox, oy = l.w / 2 - cx * l.scale, l.h / 2 - cy * l.scale
    if l.large then
        ox = l.contentW <= l.w and (l.w - l.contentW) / 2 or util.clamp(ox, l.w - l.contentW, 0)
        oy = l.contentH <= l.h and (l.h - l.contentH) / 2 or util.clamp(oy, l.h - l.contentH, 0)
    end
    return ox, oy
end

--- Keeps the large map's view centre where no map edge is scrolled past.
local function clampCenter()
    if not center or not layout then return end
    local map = catalog.map
    local halfW, halfH = layout.w / 2 / layout.scale, layout.h / 2 / layout.scale
    center.x = halfW * 2 >= map.width and map.width / 2 or util.clamp(center.x, halfW, map.width - halfW)
    center.y = halfH * 2 >= map.height and map.height / 2 or util.clamp(center.y, halfH, map.height - halfH)
end

-- Other players ---------------------------------------------------------------------------------

--- Hides the arrows (and names) of other players from index `from` on.
---@param from integer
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

--- Draws one arrow (and optionally a name) per other player; widgets are reused between ticks.
---@param l Layout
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

-- Tooltips --------------------------------------------------------------------------------------

local function hideTooltip()
    if tooltipShown then
        ue.show(w.tooltip, false)
        tooltipShown = false
    end
    hovered = nil
end

--- Shows the tooltip of the marker nearest to the mouse (within `Markers.HoverRadius` of the pin
--- head) and moves the legend's hover highlight.
---@param ox number Current content offset X.
---@param oy number Current content offset Y.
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

---@param shown boolean
local function setCanvasShown(shown)
    if w and w.canvasShown ~= shown then
        ue.show(w.canvas, shown, true)
        w.canvasShown = shown
    end
end

--- Gives the game its normal input mode back once the delay after closing has passed, unless
--- something else (the game's own menu, opened with the same Esc press) has shown the mouse
--- cursor in the meantime.
---@param now number Mod clock in seconds.
local function restoreInputMode(now)
    if not restoreInputAt or now < restoreInputAt then return end
    restoreInputAt = nil
    if M.largeOpen or ue.isCursorVisible() then return end
    ue.setMapInputMode(false)
end

--- Mouse wheel on the open world map. The mouse catcher scrolls instead of the game; its offset
--- is read here and put back to the middle, so several notches between two ticks are not lost.
--- The step size of one notch is learned from the smallest move seen. Without a catcher the wheel
--- is polled from the player's input state.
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

--- Toggles legend rows that were clicked and applies the change to the markers.
local function pollLegend()
    if legend.poll() then
        M.refreshVisibility()
        catalog.save()
    end
end

--- Dragging the world map: the map point grabbed at the press stays under the mouse. A press on
--- the legend or outside the map does not drag; on a legend row without a checkbox it toggles
--- the row instead.
local function updateDrag()
    if not w.dragButton or not ue.isPressed(w.dragButton) then
        drag = nil
        return
    end
    local mx, my = ue.mousePosition()
    if not mx then return end
    if not drag then
        local inside = mx >= layout.x and mx <= layout.x + layout.w and my >= layout.y and my <= layout.y + layout.h
        local onLegend = legend.contains(mx, my)
        drag = { blocked = Config.LargeMap.MouseDrag == false or not inside or onLegend,
                 x = mx, y = my, cx = center.x, cy = center.y }
        if onLegend and legend.click(mx, my) then
            M.refreshVisibility()
            catalog.save()
        end
        return
    end
    if drag.blocked then return end
    center.x = drag.cx - (mx - drag.x) / layout.scale
    center.y = drag.cy - (my - drag.y) / layout.scale
    clampCenter()
end

local notes = {}

--- Logs a status line at Info level, but only when `value` differs from the last one of that
--- kind, so a waiting state is reported once instead of every second.
---@param kind string
---@param value any
---@param fmt string
---@param ... any
local function note(kind, value, fmt, ...)
    if notes[kind] == value then return end
    notes[kind] = value
    util.log("Info", fmt, ...)
end

-- Signals ---------------------------------------------------------------------------------------

--- Hides the signal badges (and names) from index `from` on.
---@param from integer
local function hideSignals(from)
    for i = from, #w.signals do
        local item = w.signals[i]
        if item.shown then
            ue.show(item.badge, false)
            ue.show(item.icon, false)
            if item.label then item.label:show(false) end
            item.shown = false
        end
    end
end

--- Points a pooled badge at a signal: the badge of its category with the game's icon for its kind
--- on top (the category glyph when the game has none), tinted with the colour set in the game.
---@param item table
---@param s SignalEntry
local function dressSignal(item, s)
    local category = s.category
    if item.categoryKey ~= category.key then
        ue.brush(item.badge, ue.texture(category.badge))
        item.categoryKey, item.path = category.key, nil
    end
    local path = s.path or ""
    if item.path ~= path then
        item.path = path
        local icon = nil
        if Config.Signals.GameIcons ~= false and s.path then
            icon = ue.pingIcon(s.path)
            if not icon then note("icon " .. s.kind, true, "signals: no game icon for %s, the mod's own is used", s.kind) end
        end
        ue.brush(item.icon, icon or ue.texture(category.glyph))
    end
    if item.color ~= s.color then
        ue.tint(item.icon, s.color or WHITE)
        item.color = s.color
    end
end

--- Draws one badge (and optionally a name) per signal of a shown category; widgets are pooled.
---@param l Layout
local function updateSignals(l)
    local cfg = Config.Signals
    if not l.large and cfg.ShowOnMinimap == false then
        hideSignals(1)
        return
    end
    local showNames = l.large and cfg.ShowNames ~= false or (not l.large and cfg.MinimapNames == true)
    local size = l.large and (cfg.Size or 22) or (cfg.MinimapSize or 16)
    local iconSize = size * catalog.badgeIcon
    local used = 0
    for _, s in ipairs(signals.list) do
        if s.category.visible then
            used = used + 1
            local item = w.signals[used]
            if not item then
                local badge, badgeSlot = ue.newImage(w.content, w.outer, nil, WHITE, 5)
                local icon, iconSlot = ue.newImage(w.content, w.outer, nil, WHITE, 6)
                item = { badge = badge, badgeSlot = badgeSlot, icon = icon, iconSlot = iconSlot,
                         label = text.new(w.content, w.outer, 7), shown = true, applied = {} }
                w.signals[used] = item
            end
            if not item.shown then
                ue.show(item.badge, true)
                ue.show(item.icon, true)
                item.shown = true
            end
            dressSignal(item, s)
            if item.size ~= size then
                ue.place(item.badgeSlot, 0, 0, size, size)
                ue.place(item.iconSlot, (size - iconSize) / 2, (size - iconSize) / 2, iconSize, iconSize)
                item.size = size
            end
            local a = item.applied
            local ax, ay = s.x * l.scale - size / 2, s.y * l.scale - size / 2
            if not a.ax or math.abs(ax - a.ax) > EPSILON or math.abs(ay - a.ay) > EPSILON then
                ue.translate(item.badge, ax, ay)
                ue.translate(item.icon, ax, ay)
                a.ax, a.ay = ax, ay
            end
            if item.label then
                item.label:show(showNames and s.name ~= "")
                if showNames then
                    local _, lh = item.label:set(s.name, 12)
                    item.label:move(ax + size + 2, ay + size / 2 - lh / 2)
                end
            end
        end
    end
    hideSignals(used + 1)
end

--- A player joined while the world map is open and the game is paused by us: resume, so the
--- session does not stay frozen for them, and keep clicks and keys from the game from now on.
local function resumeForJoiners()
    if not M.largeOpen or not pausedByUs or not ue.isMultiplayer() then return end
    ue.setPaused(false)
    pausedByUs = false
    if inputModeSet then inputModeSet = ue.setMapInputMode(true, true, w and w.canvas or nil) end
    util.log("Info", "another player joined, game resumed")
end

--- The clock line: "Tag 72 · 01:18", or "Day 72 · 1:18 AM" with `Minimap.ClockFormat = "12h"`.
--- After three failed reads it only tries again every `CLOCK_RETRY` seconds (logged once).
---@param now number Mod clock in seconds.
---@return string|nil line nil while the game clock cannot be read.
local function clockLine(now)
    if now < nextClockTry then return nil end
    local day, hour, minute = ue.gameClock()
    if not day then
        clockFailures = clockFailures + 1
        if clockFailures >= 3 then
            nextClockTry = now + CLOCK_RETRY
            note("clock", false, "game clock not readable, the day and time line stays hidden")
        end
        return nil
    end
    clockFailures = 0
    note("clock", true, "game clock: day %d, %02d:%02d", day, hour, minute)
    local time
    if Config.Minimap.ClockFormat == "12h" then
        local h12 = hour % 12
        time = string.format("%d:%02d %s", h12 == 0 and 12 or h12, minute, hour < 12 and "AM" or "PM")
    else
        time = string.format("%02d:%02d", hour, minute)
    end
    return catalog.text("clock_day", day) .. " · " .. time
end

--- The info lines below the minimap (above it for a bottom anchor), top to bottom: region and
--- biome of the player, then the game's day and time. Updated twice a second, hidden on the world
--- map. A line without content (outside every biome, clock unreadable) or switched off
--- (`Minimap.ShowLocation`, `Minimap.ShowClock`) leaves no gap.
---@param now number Mod clock in seconds.
---@param px number Player map pixel X.
---@param py number Player map pixel Y.
local function updateInfoLines(now, px, py)
    if not w.location and not w.clock then return end
    if layout.large then
        if w.location then w.location:show(false) end
        if w.clock then w.clock:show(false) end
        return
    end
    if now < nextInfoUpdate and w.infoLayout == layout then return end
    nextInfoUpdate = now + INFO_INTERVAL
    w.infoLayout = layout

    local lines = {
        { label = w.location, content = w.location and Config.Minimap.ShowLocation ~= false and location.describe(px, py) or nil },
        { label = w.clock, content = w.clock and Config.Minimap.ShowClock ~= false and clockLine(now) or nil },
    }
    local shown, total = {}, 0
    for _, line in ipairs(lines) do
        if line.content then
            line.w, line.h = line.label:set(line.content, INFO_SIZE)
            total = total + line.h + INFO_GAP
            shown[#shown + 1] = line
        elseif line.label then
            line.label:show(false)
        end
    end
    local border = Config.Style.BorderThickness
    local bottom = Config.Minimap.Anchor == "BottomLeft" or Config.Minimap.Anchor == "BottomRight"
    local y = bottom and (layout.y - border - total) or (layout.y + layout.h + border + INFO_GAP)
    for _, line in ipairs(shown) do
        local x = util.clamp(layout.x + (layout.w - line.w) / 2, 4, math.max(4, screenW - line.w - 4))
        line.label:move(x, y)
        line.label:show(true)
        y = y + line.h + INFO_GAP
    end
end

--- One update, called by the game-thread loop in main.lua. Attaches the overlay when needed,
--- follows HUD rebuilds and screen size changes, and moves the map, the arrows and the tooltip.
---@param now number Mod clock in seconds.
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
        local gameplay, worldName = ue.isGameplayWorld()
        if not gameplay then
            note("attach", worldName, "waiting for the game world (current world: %s)", tostring(worldName))
            return
        end
        if not attach() then
            note("attach", worldName, "game screen not found yet, retrying every second")
            return
        end
        notes.attach = nil
        needLayout = true
    end

    if needLayout or now >= nextScreenCheck then
        nextScreenCheck = now + 1
        resumeForJoiners()
        -- A rebuilt HUD is a new screen object: leave the old tree at once, before the engine
        -- frees it, instead of waiting until it reads as invalid.
        local liveKey = ue.liveOwnerKey()
        if liveKey and liveKey ~= w.ownerKey then
            util.log("Verbose", "game screen replaced, re-attaching")
            M.detach()
            return
        end
        local sw, sh = ue.viewportSize()
        if sw and (sw ~= screenW or sh ~= screenH) then
            screenW, screenH = sw, sh
            needLayout = true
        end
    end
    if not screenW then return end

    local wx, wy, yaw = ue.playerPose()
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
    updateInfoLines(now, px, py)

    if signalsEnabled() then
        signals.update(now)
        updateSignals(layout)
    end
    if othersEnabled() then
        players.update(now)
        updateOthers(layout)
    end

    if layout.large then
        pollLegend()
        updateHover(ox, oy)
        readWheel()
    end
end

--- Opens or closes the world map. Opening pauses the game (single player, configurable), shows
--- the mouse and, with `BlockGameInput`, stops mouse look, movement and the game's key bindings;
--- closing undoes exactly what opening did.
---@param open boolean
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
            -- While the game keeps running (multiplayer), clicks and keys are kept from it entirely.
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

--- Whether map hotkeys may act now. While a game menu, the pause menu or a text field (renaming
--- lockers or signals) is open, the game shows the mouse cursor or is paused, and the keys belong
--- to the game. On our own open map they always work.
---
--- An ignored key is logged at Info level (at most every 30 seconds), so a game that shows the
--- cursor during normal play can be told from the log.
---@return boolean
function M.hotkeysAllowed()
    if M.largeOpen or Config.IgnoreKeysInMenus == false then return true end
    local cursor, paused = ue.isCursorVisible(), ue.isPaused()
    if not cursor and not paused then return true end
    if clock >= nextIgnoredLog then
        nextIgnoredLog = clock + 30
        util.log("Info", "map key ignored: the game %s (a menu or text field is open). If this happens"
            .. " during normal play, set IgnoreKeysInMenus = false in config.lua",
            cursor and "shows the mouse cursor" or "is paused")
    end
    return false
end

--- The world map key: opens the map in the game world, closes it anywhere.
function M.toggleLarge()
    if M.largeOpen then
        M.setLargeOpen(false)
        return
    end
    local gameplay, worldName = ue.isGameplayWorld()
    if gameplay then
        M.setLargeOpen(true)
    else
        util.log("Info", "world map not opened: not in the game world (%s)", tostring(worldName))
    end
end

--- Switches the minimap on or off and remembers the choice.
function M.toggleMinimap()
    M.minimapVisible = not M.minimapVisible
    catalog.set("minimap.visible", M.minimapVisible)
    catalog.save()
end

--- The map point under the mouse on the large map.
---@return number|nil mapX Map pixel X; nil when the mouse is not over the open large map.
---@return number|nil mapY Map pixel Y.
---@return number|nil vx Mouse X inside the viewport.
---@return number|nil vy Mouse Y inside the viewport.
local function mouseOnMap()
    if not M.largeOpen or not w or not layout or not layout.large or not applied.ox then return nil end
    local mx, my = ue.mousePosition()
    if not mx then return nil end
    local vx, vy = mx - layout.x, my - layout.y
    if vx < 0 or vx > layout.w or vy < 0 or vy > layout.h then return nil end
    return (vx - applied.ox) / layout.scale, (vy - applied.oy) / layout.scale, vx, vy
end

--- Zooms the open map: the world map if open, else the minimap (whose zoom is remembered).
---@param direction number > 0 zooms in, otherwise out.
---@param atMouse boolean|nil Keep the map point under the mouse in place (mouse wheel).
---@param steps integer|nil Zoom steps at once (default 1).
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

--- Moves the world map's view by `LargeMap.PanStep` of the visible area.
---@param dx number -1 left, 1 right, 0 none.
---@param dy number -1 up, 1 down, 0 none.
function M.pan(dx, dy)
    if not M.largeOpen or not center or not layout then return end
    local step = Config.LargeMap.PanStep / layout.scale
    center.x = center.x + dx * layout.w * step
    center.y = center.y + dy * layout.h * step
    clampCenter()
end

--- Centres the world map on the player again (on the next tick).
function M.centerOnPlayer()
    if M.largeOpen then center, drag = nil, nil end
end

--- Removes our widget tree; the next tick attaches a new one to the live game screen. Used when
--- the HUD is rebuilt (respawn, possession change).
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

--- Resets everything that belongs to the old world after a level change: widgets, pause and
--- input state, the view and the player list.
function M.reset()
    M.detach()
    M.largeOpen = false
    pausedByUs, previousCursor, inputBlocked, inputModeSet = false, nil, false, false
    ue.forgetInputState()
    restoreInputAt = nil
    wheelBase = nil
    center = nil
    players.reset()
    signals.reset()
    location.reset()
    clockFailures, nextClockTry = 0, 0
end

return M
