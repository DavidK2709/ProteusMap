-- ProteusMap: minimap and world map for Subnautica 2 (UE4SS).
local scriptsDir = debug.getinfo(1, "S").source:match("^@(.+)[\\/][^\\/]+$") or "."
package.path = scriptsDir .. "\\?.lua;" .. package.path

local Config = require("config")
local util = require("proteus.util")
util.init(scriptsDir, Config.LogLevel)

-- Older config files lack the newer sections.
Config.OtherPlayers = Config.OtherPlayers or {}

local ue = require("proteus.ue")
local catalog = require("proteus.catalog")
local view = require("proteus.view")

if not catalog.load() then
    util.log("Error", "map data missing, mod disabled")
    return
end
view.init(Config)

local function guarded(label, fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then util.log("Error", "%s: %s", label, tostring(err)) end
    end
end

-- Key callbacks are marshalled to the game thread like everything else touching UObjects.
local function bind(label, binding, fn)
    if not binding or not binding.Key or binding.Key == "" then return end
    local key = Key[binding.Key]
    if not key then
        util.log("Warning", "unknown key '%s' for %s", tostring(binding.Key), label)
        return
    end
    local modifiers = {}
    for _, name in ipairs(binding.Modifiers or {}) do
        if ModifierKey[name] then modifiers[#modifiers + 1] = ModifierKey[name] end
    end
    local run = guarded(label, fn)
    local handler = function() ExecuteInGameThread(run) end
    if #modifiers > 0 then
        RegisterKeyBind(key, modifiers, handler)
    else
        RegisterKeyBind(key, handler)
    end
end

local keys = Config.Keys
bind("LargeMap", keys.LargeMap, function()
    if view.largeOpen or ue.isGameplayWorld() then view.setLargeOpen(not view.largeOpen) end
end)
bind("Minimap", keys.Minimap, view.toggleMinimap)
bind("ZoomIn", keys.ZoomIn, function() view.zoom(1) end)
bind("ZoomOut", keys.ZoomOut, function() view.zoom(-1) end)
bind("ZoomInAlt", keys.ZoomInAlt, function() view.zoom(1) end)
bind("ZoomOutAlt", keys.ZoomOutAlt, function() view.zoom(-1) end)
bind("PanUp", keys.PanUp, function() view.pan(0, -1) end)
bind("PanDown", keys.PanDown, function() view.pan(0, 1) end)
bind("PanLeft", keys.PanLeft, function() view.pan(-1, 0) end)
bind("PanRight", keys.PanRight, function() view.pan(1, 0) end)
bind("CenterOnPlayer", keys.CenterOnPlayer, view.centerOnPlayer)
bind("Close", { Key = "ESCAPE" }, function() view.setLargeOpen(false) end)
bind("Click", { Key = "LEFT_MOUSE_BUTTON" }, view.click)

RegisterLoadMapPostHook(guarded("LoadMap", view.reset))
pcall(RegisterHook, "/Script/Engine.PlayerController:ClientRestart", guarded("ClientRestart", view.detach))

local intervalMs = math.max(10, Config.UpdateIntervalMs or 33)
local clock = 0
local tick = guarded("tick", function()
    clock = clock + intervalMs / 1000
    view.tick(clock)
end)

-- One loop only. The mouse wheel is read in this tick as well (see view.readWheel); an extra
-- per-frame game-thread loop (LoopInGameThreadAfterFrames) is the suspected cause of a UE4SS 4.0
-- crash ("Ref was not function"), so it is not used.
LoopAsync(intervalMs, function()
    ExecuteInGameThread(tick)
    return false
end)

util.log("Info", "loaded (M: world map, H: minimap, mouse wheel / + / -: zoom)")
