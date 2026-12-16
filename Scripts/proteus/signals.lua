--- The game's own signals (its ping system): the player's vehicles, chassis, bases and beacons,
--- with the names given to them in the game. Story signals (lifepod, story places) are left out
--- unless `Signals.ShowStorySignals` is set, as the wiki markers show those already. Signals the
--- player hid in the game stay hidden. Only plain data is kept (see the lifetime rule in
--- proteus.ue).
local ue = require("proteus.ue")
local util = require("proteus.util")
local catalog = require("proteus.catalog")

---@class SignalEntry
---@field key string Unique ID of the ping.
---@field name string Name shown by the game.
---@field kind string Name of the ping data asset, e.g. "DA_BeaconPing"; "?" when unknown.
---@field path string|nil Object path of that asset, for the game's icon.
---@field category Category|nil Legend category; nil until the details were read.
---@field color LinearColor|nil Colour set in the game; nil when the ping has none.
---@field wanted boolean Drawn (not a left-out story signal, not hidden in the game).
---@field x number Map pixel X.
---@field y number Map pixel Y.

---@class proteus.signals
---@field list SignalEntry[] Signals to draw, in legend order, then by name.
local M = { list = {} }

local POSITION_INTERVAL = 0.25   -- seconds between position reads
local DETAIL_INTERVAL = 1.0      -- seconds between reads of names, kinds, colours and hidden flags
local MAX_LOGGED_NAMES = 30

--- Ping data asset name -> category. The first matching rule wins; anything else is OTHER.
local RULES = {
    { pattern = "^DA_LifepodPing$", story = true },
    { pattern = "^DA_Signal", story = true },
    { pattern = "Chassis", category = "chassis" },
    { pattern = "Vehicle", category = "vehicles" },
    { pattern = "^DA_BasePing$", category = "bases" },
    { pattern = "Beacon", category = "beacons" },
}
local OTHER = "othersignals"

---@type table The `Signals` section of the config.
local Config = {}
---@type table<string, SignalEntry>
local entries = {}
local nextRead, nextDetails = 0, 0
local lastSummary = nil
---@type boolean|nil Whether the ping system was found on the last read; nil before the first.
local systemFound = nil
---@type table<string, integer>|nil Legend position of each category key.
local order = nil

---@param config table|nil The `Signals` section of the config.
function M.init(config)
    Config = config or {}
end

--- Category key of a ping kind, and whether it is a story signal.
---@param kind string
---@return string key
---@return boolean story
local function classify(kind)
    for _, rule in ipairs(RULES) do
        if kind:find(rule.pattern) then return rule.category or OTHER, rule.story == true end
    end
    return OTHER, false
end

--- The ping's colour, or nil when it has none (unset colours read as black or transparent).
---@param color LinearColor|nil
---@return LinearColor|nil
local function usableColor(color)
    if type(color) ~= "table" then return nil end
    local r, g, b, a = tonumber(color.R) or 0, tonumber(color.G) or 0, tonumber(color.B) or 0, tonumber(color.A) or 0
    if a < 0.05 or r + g + b < 0.05 then return nil end
    return { R = r, G = g, B = b, A = 1 }
end

---@param a LinearColor|nil
---@param b LinearColor|nil
---@return boolean
local function sameColor(a, b)
    if a == nil or b == nil then return a == b end
    return math.abs(a.R - b.R) < 0.002 and math.abs(a.G - b.G) < 0.002 and math.abs(a.B - b.B) < 0.002
end

---@param entry SignalEntry
---@param ping PingInfo With details.
---@param stats table Counts for the summary line.
local function applyDetails(entry, ping, stats)
    entry.name = ping.name or entry.name
    entry.kind = ping.kind or "?"
    entry.path = ping.path
    local color = usableColor(ping.color)
    if not sameColor(color, entry.color) then entry.color = color end

    local key, story = classify(entry.kind)
    local hidden = ping.visible == false
    entry.category = catalog.byKey[key]
    entry.wanted = entry.category ~= nil and not hidden and (not story or Config.ShowStorySignals == true)

    stats.kinds[entry.kind] = (stats.kinds[entry.kind] or 0) + 1
    if ping.visible == nil then stats.unknown = stats.unknown + 1 end
    if hidden then
        stats.hidden = stats.hidden + 1
    elseif story and not entry.wanted then
        stats.story = stats.story + 1
    end
end

--- Logs which signals the game has and which are drawn: the first time in a world at Info level,
--- later changes at Verbose (tracking tags and the game's own hiding come and go all the time).
---@param count integer Pings read.
---@param stats table
local function summarize(count, stats)
    local kinds = {}
    for kind, n in pairs(stats.kinds) do kinds[#kinds + 1] = string.format("%s %d", kind, n) end
    table.sort(kinds)
    local names = {}
    for _, entry in ipairs(M.list) do
        if #names < MAX_LOGGED_NAMES then names[#names + 1] = entry.name ~= "" and entry.name or "?" end
    end
    local line = string.format("signals: %d in the game (%s); drawn: %s; story signals left out: %d, hidden in the game: %d%s",
        count, #kinds > 0 and table.concat(kinds, ", ") or "none",
        #names > 0 and table.concat(names, ", ") or "none", stats.story, stats.hidden,
        stats.unknown > 0 and string.format(" (hidden flag unreadable for %d)", stats.unknown) or "")
    if line ~= lastSummary then
        util.log(lastSummary and "Verbose" or "Info", "%s", line)
        lastSummary = line
    end
end

local function rebuildList()
    if not order then
        order = {}
        for i, category in ipairs(catalog.categories) do order[category.key] = i end
    end
    local list = {}
    for _, entry in pairs(entries) do
        if entry.wanted and entry.x then list[#list + 1] = entry end
    end
    table.sort(list, function(a, b)
        local oa, ob = order[a.category.key] or 0, order[b.category.key] or 0
        if oa ~= ob then return oa < ob end
        if a.name ~= b.name then return a.name < b.name end
        return a.key < b.key
    end)
    M.list = list
end

--- Reads the game's signals and rebuilds `list`: positions every `POSITION_INTERVAL`, names,
--- kinds, colours and hidden flags every `DETAIL_INTERVAL` (and on the next read after a new
--- signal appeared). Signals that are gone are dropped.
---@param now number Mod clock in seconds.
function M.update(now)
    if now < nextRead then return end
    nextRead = now + POSITION_INTERVAL
    local withDetails = now >= nextDetails
    if withDetails then nextDetails = now + DETAIL_INTERVAL end

    local pings = ue.pings(withDetails)
    if not pings then
        if systemFound ~= false then
            util.log("Info", "signals: the game's ping system was not found, no signals on the map")
        end
        systemFound = false
        entries, M.list, lastSummary = {}, {}, nil
        return
    end
    systemFound = true

    local stats = { kinds = {}, story = 0, hidden = 0, unknown = 0 }
    local seen = {}
    for _, ping in ipairs(pings) do
        local entry = entries[ping.key]
        if not entry then
            entry = { key = ping.key, name = "", kind = "?", wanted = false }
            entries[ping.key] = entry
            if not withDetails then nextDetails = 0 end
        end
        entry.x, entry.y = catalog.worldToMap(ping.x, ping.y)
        if withDetails then applyDetails(entry, ping, stats) end
        seen[ping.key] = true
    end
    for key in pairs(entries) do
        if not seen[key] then entries[key] = nil end
    end
    rebuildList()
    if withDetails then summarize(#pings, stats) end
end

--- Forgets every signal (level change).
function M.reset()
    entries, M.list = {}, {}
    nextRead, nextDetails = 0, 0
    lastSummary, systemFound = nil, nil
end

return M
