-- Other players in multiplayer. The player list comes from GameState.PlayerArray (always
-- replicated); positions come from their pawns, which the server only replicates within network
-- range. A player whose pawn is gone keeps the last known position and is shown faded.
local ue = require("proteus.ue")
local catalog = require("proteus.catalog")

local M = {
    list = {},     -- ordered by name: { key, name, x, y, yaw, live, color }
}

local SCAN_INTERVAL = 1.0
local entries = {}     -- key -> entry
local nextScan = 0
local palette = {}

function M.init(config)
    palette = config and config.Colors or {}
    if #palette == 0 then palette = { { R = 0.25, G = 0.78, B = 1.0, A = 1.0 } } end
end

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

local function scan()
    local seen = {}
    for i, player in ipairs(ue.otherPlayers()) do
        local entry = entries[player.key]
        local name = player.name and player.name ~= "" and player.name or ("Player " .. i)
        if not entry then
            entry = { key = player.key }
            entries[player.key] = entry
        end
        if entry.name ~= name then
            entry.name = name
            entry.color = colorFor(name)
        end
        entry.pawn = player.pawn
        seen[player.key] = true
    end
    for key in pairs(entries) do
        if not seen[key] then entries[key] = nil end
    end
end

-- Called every tick while a map is shown.
function M.update(now)
    if now >= nextScan then
        nextScan = now + SCAN_INTERVAL
        scan()
    end
    for _, entry in pairs(entries) do
        local wx, wy, yaw = nil, nil, nil
        if entry.pawn then wx, wy, yaw = ue.actorPose(entry.pawn) end
        if wx then
            entry.x, entry.y = catalog.worldToMap(wx, wy)
            entry.yaw = yaw
            entry.live = true
        else
            entry.pawn = nil
            entry.live = false
        end
    end
    rebuildList()
end

function M.reset()
    entries = {}
    M.list = {}
    nextScan = 0
end

return M
