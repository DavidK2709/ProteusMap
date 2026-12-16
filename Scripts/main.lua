--- ProteusMap: minimap and world map for Subnautica 2 (UE4SS Lua mod).
---
--- Entry point: loads the config and the map data, registers the hotkeys and hooks, and starts
--- the update loop. Everything that touches game objects runs on the game thread.
local scriptsDir = debug.getinfo(1, "S").source:match("^@(.+)[\\/][^\\/]+$") or "."
package.path = scriptsDir .. "\\?.lua;" .. package.path

---@class KeyBinding
---@field Key string UE4SS key name, see https://docs.ue4ss.com/lua-api/table-definitions/key.html
---@field Modifiers string[]|nil "SHIFT", "CONTROL" and/or "ALT".

---@class ProteusConfig Settings from config.lua; that file documents every option.
---@field UpdateIntervalMs number
---@field LogLevel LogLevel
---@field Language string "auto" or a language code.
---@field IgnoreKeysInMenus boolean
---@field Keys table<string, KeyBinding>
---@field ZoomFactor number
---@field Minimap table
---@field LargeMap table
---@field Markers table
---@field Player table
---@field OtherPlayers table
---@field Signals table
---@field Style table

---@type ProteusConfig
local Config = require("config")
local util = require("proteus.util")
util.init(scriptsDir, Config.LogLevel)

-- Config files from older versions lack the newer sections.
Config.OtherPlayers = Config.OtherPlayers or {}
Config.Signals = Config.Signals or {}

local ue = require("proteus.ue")
local catalog = require("proteus.catalog")
local view = require("proteus.view")
local probe = require("proteus.probe")

if not catalog.load() then
    util.log("Error", "map data missing, mod disabled")
    return
end
view.init(Config)

--- Wraps a callback so an error is logged instead of propagating into UE4SS.
---@param label string Name for the log line.
---@param fn function
---@return function
local function guarded(label, fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then util.log("Error", "%s: %s", label, tostring(err)) end
    end
end

--- Registers a hotkey from the config. UE4SS calls key callbacks on a thread of its own, so the
--- handler does nothing but pass the work on to the game thread, like everything else that
--- touches game objects. The left mouse button is deliberately not bound: it fires on every
--- click in the game; legend clicks are read from widgets in the tick instead.
---@param label string Name for log lines.
---@param binding KeyBinding|nil An empty or missing key disables the hotkey.
---@param fn function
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
    local run = guarded(label, function() ue.batch(fn) end)
    local handler = function() ExecuteInGameThread(run) end
    if #modifiers > 0 then
        RegisterKeyBind(key, modifiers, handler)
    else
        RegisterKeyBind(key, handler)
    end
end

--- Map hotkeys act only in normal gameplay or on the open world map, never while a game menu or
--- a text field (renaming lockers or signals) has the keyboard.
---@param fn function
---@return function
local function hotkey(fn)
    return function()
        if view.hotkeysAllowed() then fn() end
    end
end

local keys = Config.Keys
bind("LargeMap", keys.LargeMap, hotkey(view.toggleLarge))
bind("Minimap", keys.Minimap, hotkey(view.toggleMinimap))
bind("ZoomIn", keys.ZoomIn, hotkey(function() view.zoom(1) end))
bind("ZoomOut", keys.ZoomOut, hotkey(function() view.zoom(-1) end))
bind("ZoomInAlt", keys.ZoomInAlt, hotkey(function() view.zoom(1) end))
bind("ZoomOutAlt", keys.ZoomOutAlt, hotkey(function() view.zoom(-1) end))
bind("PanUp", keys.PanUp, hotkey(function() view.pan(0, -1) end))
bind("PanDown", keys.PanDown, hotkey(function() view.pan(0, 1) end))
bind("PanLeft", keys.PanLeft, hotkey(function() view.pan(-1, 0) end))
bind("PanRight", keys.PanRight, hotkey(function() view.pan(1, 0) end))
bind("CenterOnPlayer", keys.CenterOnPlayer, hotkey(view.centerOnPlayer))
bind("Close", { Key = "ESCAPE" }, function() view.setLargeOpen(false) end)
bind("Probe", keys.Probe, probe.request)

RegisterLoadMapPostHook(guarded("LoadMap", view.reset))
pcall(RegisterHook, "/Script/Engine.PlayerController:ClientRestart", guarded("ClientRestart", view.detach))

local intervalMs = math.max(10, Config.UpdateIntervalMs or 33)
local clock = 0
local tick = guarded("tick", function()
    clock = clock + intervalMs / 1000
    ue.batch(view.tick, clock)
    if probe.due(clock) then ue.batch(probe.run, clock) end
end)

--- Starts the one update loop, on the game thread where UE4SS offers it (4.0 and later).
---
--- LoopAsync runs its callback on a thread of its own while the key and hook callbacks run on the
--- game thread, both in the same Lua state; at 30 calls a second that eventually corrupted the
--- state (base globals like pcall turned nil, "Ref was not function", then a crash a minute later).
--- It remains only as the fallback for older UE4SS versions. The mouse wheel is read in this tick.
local function startLoop()
    if LoopInGameThreadWithDelay then
        local ok, err = pcall(LoopInGameThreadWithDelay, intervalMs, tick)
        if ok then
            util.log("Info", "update loop on the game thread")
            return
        end
        util.log("Warning", "LoopInGameThreadWithDelay failed (%s), using LoopAsync", tostring(err))
    else
        util.log("Info", "UE4SS without LoopInGameThreadWithDelay, using LoopAsync")
    end
    LoopAsync(intervalMs, function()
        ExecuteInGameThread(tick)
        return false
    end)
end
startLoop()

util.log("Info", "loaded (M: world map, H: minimap, mouse wheel / + / -: zoom)")
