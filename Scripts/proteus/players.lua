--- Other players in multiplayer. The player list comes from GameState.PlayerArray, which is always
--- replicated; positions come from the players' pawns, which the server only replicates within
--- network range. A player whose pawn is out of range keeps the last known position and is shown
--- faded. Only plain data is stored, never a game object (see the lifetime rule in proteus.ue).
local ue = require("proteus.ue")
local catalog = require("proteus.catalog")

---@class PlayerEntry
---@field key string Address of the player's PlayerState.
---@field name string Player name, or "Player <n>" until the name is known.
---@field color LinearColor Arrow colour, picked from the name.
---@field x number|nil Map pixel X of the last known position.
---@field y number|nil Map pixel Y of the last known position.
---@field yaw number|nil Last known heading in degrees.
---@field live boolean false while the position is only the last known one.

---@class proteus.players
---@field list PlayerEntry[] Players with a known position, sorted by name.
local M = {
    list = {},
}

local SCAN_INTERVAL = 1.0  -- seconds between name lookups
---@type table<string, PlayerEntry>
local entries = {}
local nextScan = 0
---@type LinearColor[]
local palette = {}

---@param config table|nil The `OtherPlayers` section of the config (`Colors` is used here).
function M.init(config)
    palette = config and config.Colors or {}
    if #palette == 0 then palette = { { R = 0.25, G = 0.78, B = 1.0, A = 1.0 } } end
end

--- Picks a palette colour from the name, so a player keeps one colour across sessions.
---@param name string
---@return LinearColor
local function colorFor(name)
    local hash = 0
    for i = 1, #name do hash = (hash * 31 + name:byte(i)) % 1000003 end
    return palette[hash % #palette + 1]
end

local function rebuildList()
    local list = {}
    for _, entry in pairs(entries) do
        if entry.x then list[#list + 1] = entry end
    end
    table.sort(list, function(a, b) return a.name < b.name end)
    M.list = list
end

--- Reads all other players and rebuilds `list`. Positions are read every call, names once per
--- `SCAN_INTERVAL` (and on the next call after a new player joined). Players who left are dropped.
---@param now number Mod clock in seconds.
function M.update(now)
    local withNames = now >= nextScan
    if withNames then nextScan = now + SCAN_INTERVAL end
    local seen = {}
    for i, player in ipairs(ue.otherPlayers(withNames)) do
        local entry = entries[player.key]
        if not entry then
            entry = { key = player.key }
            entries[player.key] = entry
            if not player.name then nextScan = 0 end
        end
        if player.name ~= nil or not entry.name then
            local name = player.name and player.name ~= "" and player.name or entry.name or ("Player " .. i)
            if entry.name ~= name then
                entry.name = name
                entry.color = colorFor(name)
            end
        end
        if player.x then
            entry.x, entry.y = catalog.worldToMap(player.x, player.y)
            entry.yaw = player.yaw
            entry.live = true
        else
            entry.live = false
        end
        seen[player.key] = true
    end
    for key in pairs(entries) do
        if not seen[key] then entries[key] = nil end
    end
    rebuildList()
end

--- Forgets every player (level change).
function M.reset()
    entries = {}
    M.list = {}
    nextScan = 0
end

return M
