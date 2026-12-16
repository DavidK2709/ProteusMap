--- Exploration probe, a developer tool. It finds out where the game keeps data the map could show
--- (time of day, vehicles, signals, the current save slot, ...). It is off by default: with a key
--- set in `Keys.Probe` (e.g. Ctrl+F9) it writes two files next to the game's saves
--- (`%LOCALAPPDATA%\Subnautica2\Saved`):
---
--- * `ProteusMap-probe.txt`: game objects with their fields and values, the actors around the
---   player, text widgets and every text value that contains one of the test names (`needles`).
--- * `ProteusMap-probe-classes.txt`: every loaded game class with its parent class.
---
--- Pass 1 runs on the next tick and freezes the game for a few seconds. Pass 2 runs ten seconds
--- later, reads the same objects again and appends the numbers that changed in between: the game
--- clock moves, almost nothing else on a quiet object does.
---
--- Unlike the map, the probe talks to the engine directly: it walks the reflection data of
--- arbitrary classes, which has no place in proteus.ue. Every engine call is protected, only known
--- property types are read, and no game object is kept beyond the pass that found it.
local util = require("proteus.util")
local ue = require("proteus.ue")

---@class proteus.probe
---@field needles string[] Test names searched in every text value.
local M = {}

local REPORT_FILE = "ProteusMap-probe.txt"
local CLASSES_FILE = "ProteusMap-probe-classes.txt"
local SECOND_PASS_AFTER = 10      -- seconds between the passes
local NEARBY_RADIUS = 3000        -- 30 m: actors this close to the player are listed
local NEARBY_LISTED = 150
local NEARBY_DETAILED = 25        -- the nearest game actors also get their fields
local MAX_CANDIDATES = 250        -- keyword classes with fields, functions and instances
local MAX_INSTANCES = 4           -- per keyword class, nearest first
local MAX_FIELDS = 200            -- per object
local MAX_OWN_MEMBERS = 80        -- declared fields / functions listed per keyword class
local MAX_COMPONENTS = 40         -- per actor
local MAX_ELEMENTS = 8            -- array, map and set elements shown
local MAX_DEPTH = 2               -- structs and arrays inside structs and arrays
local MAX_TEXT = 160
local MAX_LINES = 80000
local MAX_TEXT_WIDGETS = 20
local MAX_CHANGES = 3000

--- Test names, in lower case: every text value that contains one of them is listed at the end of
--- pass 1. Add the names you gave a signal or a vehicle to find where the game keeps them.
M.needles = { "savegame_" }

--- Game classes with a word starting with one of these get their fields, functions and
--- instances listed; earlier entries win when there are more classes than `MAX_CANDIDATES`.
local KEYWORDS = {
    "time", "day", "clock", "calendar", "sky", "sun", "weather",
    "vehicle", "tadpole", "chassis", "scout", "beacon", "signal", "ping", "marker", "waypoint",
    "save", "slot", "profile", "session", "name", "label",
}

--- Module names (`/Script/<module>`) and content mount points of the game itself, lower case.
local GAME_PREFIXES = { "subnautica", "sn2", "uwe" }
--- Blueprint compiler leftovers, never instantiated.
local SKIPPED_PREFIXES = { "SKEL_", "REINST_", "TRASHCLASS", "PLACEHOLDER", "Default__" }

---@param list string[]
---@return table<string, boolean>
local function set(list)
    local result = {}
    for _, value in ipairs(list) do result[value] = true end
    return result
end

local NUMBERS = set({
    "ByteProperty", "Int8Property", "Int16Property", "IntProperty", "Int64Property",
    "UInt16Property", "UInt32Property", "UIntProperty", "UInt64Property",
    "FloatProperty", "DoubleProperty", "EnumProperty",
})
local TEXTS = set({ "StrProperty", "NameProperty", "TextProperty" })
local OBJECTS = set({ "ObjectProperty", "ObjectPtrProperty", "ClassProperty", "ClassPtrProperty" })
local CONTAINERS = set({ "StructProperty", "ArrayProperty", "MapProperty", "SetProperty" })

--- Whether values of a property type are read at all. Weak, soft, lazy, interface, delegate and
--- other exotic properties only show their type.
---@param kind string
---@return boolean
local function readable(kind)
    return NUMBERS[kind] or TEXTS[kind] or OBJECTS[kind] or CONTAINERS[kind] or kind == "BoolProperty" or false
end

---@type boolean A probe was asked for and runs on the next tick.
local requested = false
---@type number|nil Mod clock time of pass 2.
local secondPassAt = nil
---@class ProbeFirstPass Plain data pass 2 compares against.
---@field numbers table<string, number>
---@field candidates string[] Keyword class names.
---@field clock number
---@field gameTime number|nil
---@field realTime number|nil
---@type ProbeFirstPass|nil
local first = nil
local componentClass = nil

-- Engine helpers -----------------------------------------------------------------------------

--- Calls `fn(...)` protected.
---@return any result nil on failure.
local function try(fn, ...)
    local ok, result = pcall(fn, ...)
    if ok then return result end
    return nil
end

---@param object any UObject, property or anything with GetFName.
---@return string|nil
local function nameOf(object)
    return ue.str(try(function() return object:GetFName() end))
end

--- Object path without the class prefix of GetFullName ("Class /Script/X.Y" -> "/Script/X.Y").
---@param object any
---@return string|nil
local function pathOf(object)
    local full = try(function() return object:GetFullName() end)
    if type(full) ~= "string" then return nil end
    return full:match("^%S+%s+(.+)$") or full
end

---@param object any
---@return number|nil x, number|nil y, number|nil z
local function location(object)
    local loc = try(function() return object:K2_GetActorLocation() end)
    if loc == nil then return nil end
    local ok, x, y, z = pcall(function() return loc.X, loc.Y, loc.Z end)
    if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then return x, y, z end
    return nil
end

---@return number|nil gameSeconds, number|nil realSeconds
local function clocks()
    local world = ue.world()
    local statics = try(StaticFindObject, "/Script/Engine.Default__GameplayStatics")
    if not world or not ue.valid(statics) then return nil end
    local game = try(function() return statics:GetTimeSeconds(world) end)
    local real = try(function() return statics:GetRealTimeSeconds(world) end)
    return type(game) == "number" and game or nil, type(real) == "number" and real or nil
end

-- Text helpers -------------------------------------------------------------------------------

---@param text string
---@return string
local function clip(text)
    text = text:gsub("[\r\n\t]", " ")
    if #text > MAX_TEXT then text = text:sub(1, MAX_TEXT) .. "..." end
    return text
end

---@param value number
---@return string
local function number(value)
    if math.type(value) == "integer" then return tostring(value) end
    return string.format("%.4f", value)
end

---@param map table
---@return integer
local function count(map)
    local n = 0
    for _ in pairs(map) do n = n + 1 end
    return n
end

---@param text string
---@return boolean
local function hasNeedle(text)
    local lower = text:lower()
    for _, needle in ipairs(M.needles) do
        if lower:find(needle, 1, true) then return true end
    end
    return false
end

--- Lower-case words of a class name: "BP_PingMarker_C" -> bp, ping, marker, c;
--- "UWESnappingOverride" -> uwe, snapping, override.
---@param name string
---@return string[]
local function words(name)
    local list = {}
    for part in name:gmatch("%w+") do
        local spaced = part:gsub("(%l)(%u)", "%1 %2"):gsub("(%u)(%u%l)", "%1 %2")
        for word in spaced:gmatch("%S+") do list[#list + 1] = word:lower() end
    end
    return list
end

---@param name string
---@return integer|nil rank Position of the first keyword a word starts with.
local function keywordRank(name)
    local list = words(name)
    for rank, keyword in ipairs(KEYWORDS) do
        for _, word in ipairs(list) do
            if word:sub(1, #keyword) == keyword then return rank end
        end
    end
    return nil
end

---@param name string
---@return boolean
local function skippedClass(name)
    for _, prefix in ipairs(SKIPPED_PREFIXES) do
        if name:sub(1, #prefix) == prefix then return true end
    end
    return false
end

--- Whether an object path belongs to the game rather than the engine or a third-party plugin.
---@param path string
---@return boolean
local function isGamePath(path)
    if path:sub(1, 6) == "/Game/" then return true end
    local mount = path:match("^/Script/([^%.]+)") or path:match("^/([^/]+)/")
    if not mount or mount == "Script" or mount == "Engine" then return false end
    mount = mount:lower()
    for _, prefix in ipairs(GAME_PREFIXES) do
        if mount:sub(1, #prefix) == prefix then return true end
    end
    return false
end

---@param path string
---@return string package "/Script/Module" or "/Mount/".
local function packageOf(path)
    return path:match("^(/Script/[^%.]+)") or path:match("^(/[^/]+/)") or "?"
end

-- One pass ---------------------------------------------------------------------------------

---@class ProbeClass
---@field class userdata Valid during the pass only.
---@field name string
---@field path string
---@field game boolean
---@field fields ProbeField[]|nil
---@field gameFields ProbeField[]|nil

---@class ProbeField
---@field name string
---@field kind string Property type, e.g. "FloatProperty".
---@field prop userdata
---@field owner string Name of the class or struct that declares it.

---@class ProbePass
---@field lines string[]|nil nil in pass 2, which only reads numbers.
---@field dropped integer Lines over `MAX_LINES`.
---@field numbers table<string, number> "objectPath field" -> value.
---@field hits string[] Text values containing a needle.
---@field seen table<string, boolean> Objects already listed, by address.
---@field classes table<string, ProbeClass> By address.
---@field player { x: number, y: number, z: number }|nil

---@param writing boolean
---@return ProbePass
local function newPass(writing)
    return { lines = writing and {} or nil, dropped = 0, numbers = {}, hits = {}, seen = {}, classes = {} }
end

---@param pass ProbePass
---@param fmt string
local function emit(pass, fmt, ...)
    if not pass.lines then return end
    if #pass.lines >= MAX_LINES then
        pass.dropped = pass.dropped + 1
        return
    end
    pass.lines[#pass.lines + 1] = select("#", ...) > 0 and string.format(fmt, ...) or fmt
end

---@param pass ProbePass
---@param class any UClass or UScriptStruct.
---@return ProbeClass|nil
local function classInfo(pass, class)
    if not ue.valid(class) then return nil end
    local key = ue.address(class)
    local info = key and pass.classes[key]
    if info then return info end
    local path = pathOf(class) or "?"
    info = { class = class, name = nameOf(class) or "?", path = path, game = isGamePath(path) }
    if key then pass.classes[key] = info end
    return info
end

---@param pass ProbePass
---@param object any
---@return ProbeClass|nil
local function classOf(pass, object)
    return classInfo(pass, try(function() return object:GetClass() end))
end

--- Type name of a property, e.g. "FloatProperty".
---@param prop userdata
---@return string
local function fieldType(prop)
    local kind = ue.str(try(function() return prop:GetClass():GetFName() end))
    if kind then return kind end
    if type(PropertyTypes) == "table" then
        for name, propertyType in pairs(PropertyTypes) do
            if try(function() return prop:IsA(propertyType) end) == true then return name end
        end
    end
    return "?"
end

--- Fields of a class or struct including its parents. `gameOnly` stops at the first engine
--- class, so actors list their game fields and not the hundreds of the engine's base classes.
---@param pass ProbePass
---@param struct any
---@param gameOnly boolean
---@return ProbeField[]
local function fieldsOf(pass, struct, gameOnly)
    local info = classInfo(pass, struct)
    if not info then return {} end
    local cacheKey = gameOnly and "gameFields" or "fields"
    if info[cacheKey] then return info[cacheKey] end
    local fields = {}
    local current, depth = struct, 0
    while current ~= nil and depth < 40 and #fields < MAX_FIELDS do
        local owner = classInfo(pass, current)
        if not owner or (gameOnly and not owner.game) then break end
        local declaring = current
        pcall(function()
            declaring:ForEachProperty(function(prop)
                if #fields >= MAX_FIELDS then return true end
                local name = nameOf(prop)
                if name then
                    fields[#fields + 1] = { name = name, kind = fieldType(prop), prop = prop, owner = owner.name }
                end
            end)
        end)
        current = try(function() return declaring:GetSuperStruct() end)
        depth = depth + 1
    end
    info[cacheKey] = fields
    return fields
end

---@param pass ProbePass
---@param owner string Object path.
---@param path string Field path.
---@param text string
local function noteText(pass, owner, path, text)
    if hasNeedle(text) then
        pass.hits[#pass.hits + 1] = string.format('%s  %s = "%s"', owner, path, clip(text))
    end
end

--- Describes a value without type information (map and set elements).
---@param pass ProbePass
---@param owner string
---@param path string
---@param value any
---@return string
local function describe(pass, owner, path, value)
    if type(value) == "number" then
        pass.numbers[owner .. " " .. path] = value
        return number(value)
    end
    if type(value) ~= "userdata" then return tostring(value) end
    local text = ue.str(value)
    if text then
        noteText(pass, owner, path, text)
        return '"' .. clip(text) .. '"'
    end
    if ue.valid(value) then return "-> " .. clip(pathOf(value) or "?") end
    return "(value)"
end

local render

--- Elements of a TArray, read by index (UE4SS arrays start at 1).
---@return string
local function renderArray(pass, owner, path, prop, value, depth)
    local count = try(function() return value:GetArrayNum() end)
    if type(count) ~= "number" then return "[?]" end
    local inner = try(function() return prop:GetInner() end)
    local innerKind = inner and fieldType(inner) or "?"
    local parts = {}
    if depth < MAX_DEPTH and readable(innerKind) then
        for i = 1, math.min(count, MAX_ELEMENTS) do
            local ok, element = pcall(function() return value[i] end)
            if ok and element ~= nil then
                parts[#parts + 1] = render(pass, owner, path .. "[" .. i .. "]", innerKind, inner, element, depth + 1)
            end
        end
    end
    return string.format("[%d x %s] %s", count, innerKind, table.concat(parts, "; "))
end

--- Entries of a TMap or TSet. Without a size (`#` failed) all entries are walked to count them.
---@return string
local function renderMapOrSet(pass, owner, path, kind, value, depth)
    local size = try(function() return #value end)
    local known = type(size) == "number"
    local parts, seen = {}, 0
    local walked = true
    if depth < MAX_DEPTH or not known then
        walked = pcall(function()
            value:ForEach(function(a, b)
                seen = seen + 1
                if depth < MAX_DEPTH and seen <= MAX_ELEMENTS then
                    local at = path .. "{" .. seen .. "}"
                    local text = describe(pass, owner, at, try(function() return a:get() end))
                    if kind == "MapProperty" then
                        text = text .. " => " .. describe(pass, owner, at .. ".value", try(function() return b:get() end))
                    end
                    parts[seen] = text
                end
                if known and seen >= MAX_ELEMENTS then return true end
            end)
        end)
    end
    if not known then size = walked and seen or "?" end
    return string.format("{%s of %s} %s", kind == "MapProperty" and "map" or "set", tostring(size),
        table.concat(parts, "; "))
end

--- Formats one value; numbers and needle hits are recorded under `owner path`.
---@param pass ProbePass
---@param owner string Object path.
---@param path string Field path, e.g. "Color.R" or "Tags[2]".
---@param kind string Property type.
---@param prop userdata The property (for struct and array element types).
---@param value any
---@param depth integer
---@return string
render = function(pass, owner, path, kind, prop, value, depth)
    if NUMBERS[kind] then
        if type(value) ~= "number" then return tostring(value) end
        pass.numbers[owner .. " " .. path] = value
        return number(value)
    elseif kind == "BoolProperty" then
        return tostring(value)
    elseif TEXTS[kind] then
        local text = ue.str(value)
        if not text then return "?" end
        noteText(pass, owner, path, text)
        return '"' .. clip(text) .. '"'
    elseif OBJECTS[kind] then
        if not ue.valid(value) then return "None" end
        return "-> " .. clip(pathOf(value) or "?")
    elseif kind == "StructProperty" then
        local struct = try(function() return prop:GetStruct() end)
        local name = struct and nameOf(struct) or "?"
        if depth >= MAX_DEPTH or type(value) ~= "userdata" or not struct then return name .. "{...}" end
        local parts = {}
        for _, field in ipairs(fieldsOf(pass, struct, false)) do
            if readable(field.kind) then
                local ok, fieldValue = pcall(function() return value[field.name] end)
                if ok and fieldValue ~= nil then
                    parts[#parts + 1] = field.name .. "=" ..
                        render(pass, owner, path .. "." .. field.name, field.kind, field.prop, fieldValue, depth + 1)
                end
            end
        end
        return name .. "{" .. table.concat(parts, ", ") .. "}"
    elseif kind == "ArrayProperty" then
        return renderArray(pass, owner, path, prop, value, depth)
    elseif kind == "MapProperty" or kind == "SetProperty" then
        return renderMapOrSet(pass, owner, path, kind, value, depth)
    end
    return "(" .. kind .. ")"
end

--- Writes the game fields of an object, grouped by the class that declares them.
---@param pass ProbePass
---@param object userdata
---@param indent string
local function dumpFields(pass, object, indent)
    local info = classOf(pass, object)
    if not info then return end
    local owner = pathOf(object) or "?"
    local group = nil
    for _, field in ipairs(fieldsOf(pass, info.class, true)) do
        if field.owner ~= group then
            group = field.owner
            emit(pass, "%s  [%s]", indent, group)
        end
        local text
        if not readable(field.kind) then
            text = "(" .. field.kind .. ")"
        else
            local ok, value = pcall(function() return object[field.name] end)
            if not ok then
                text = "(unreadable)"
            elseif value == nil then
                text = "nil"
            else
                text = render(pass, owner, field.name, field.kind, field.prop, value, 0)
            end
        end
        emit(pass, "%s    %s: %s = %s", indent, field.name, field.kind, text)
    end
end

---@param pass ProbePass
---@param x number|nil
---@param y number|nil
---@param z number|nil
---@return string
local function whereText(pass, x, y, z)
    if not x then return "" end
    local text = string.format("  at %.0f, %.0f, %.0f", x, y, z)
    local p = pass.player
    if p then
        text = text .. string.format(" (%.0f m away)", math.sqrt((x - p.x) ^ 2 + (y - p.y) ^ 2 + (z - p.z) ^ 2) / 100)
    end
    return text
end

---@param actor userdata
---@return userdata[] components Valid components, at most `MAX_COMPONENTS`.
local function componentsOf(actor)
    if not ue.valid(componentClass) then componentClass = try(StaticFindObject, "/Script/Engine.ActorComponent") end
    local list = {}
    if not ue.valid(componentClass) then return list end
    local array = try(function() return actor:K2_GetComponentsByClass(componentClass) end)
    ue.forEach(array, function(component)
        if #list < MAX_COMPONENTS and ue.valid(component) then list[#list + 1] = component end
    end)
    return list
end

--- Writes one object: class, path, position, game fields and (actors) the game components.
---@param pass ProbePass
---@param object userdata
---@param indent string
---@param withComponents boolean
local function inspect(pass, object, indent, withComponents)
    local key = ue.address(object)
    if not key then return end
    local info = classOf(pass, object)
    local className = info and info.name or "?"
    if pass.seen[key] then
        emit(pass, "%s== %s %s (listed above)", indent, className, pathOf(object) or "?")
        return
    end
    pass.seen[key] = true
    emit(pass, "%s== %s %s%s", indent, className, pathOf(object) or "?", whereText(pass, location(object)))
    dumpFields(pass, object, indent)
    if not withComponents then return end
    for _, component in ipairs(componentsOf(object)) do
        local componentInfo = classOf(pass, component)
        if componentInfo and componentInfo.game then
            inspect(pass, component, indent .. "    ", false)
        elseif componentInfo then
            emit(pass, "%s    - %s %s", indent, componentInfo.name, nameOf(component) or "?")
        end
    end
end

-- Sections ---------------------------------------------------------------------------------

---@return userdata[] classes Every loaded UClass.
local function allClasses()
    local list = try(FindAllOf, "Class")
    if type(list) == "table" and #list > 0 then return list end
    list = {}
    pcall(ForEachUObject, function(object)
        if try(function() return object:IsClass() end) == true then list[#list + 1] = object end
    end)
    return list
end

--- The objects that usually hold game-wide state: game state and mode, game instance, world
--- settings, the local controller, player state and pawn.
---@return { label: string, object: userdata, actor: boolean }[]
local function gameObjects()
    local list = {}
    local function add(label, object, actor)
        if ue.valid(object) then list[#list + 1] = { label = label, object = object, actor = actor } end
    end
    local world = ue.world()
    if world then
        add("GameState", try(function() return world.GameState end), true)
        add("GameMode", try(function() return world.AuthorityGameMode end), true)
        add("GameInstance", try(function() return world.OwningGameInstance end), false)
        add("WorldSettings", try(function() return world.PersistentLevel.WorldSettings end), true)
    end
    local controller = ue.playerController()
    if controller then
        add("PlayerController", controller, true)
        add("PlayerState", try(function() return controller.PlayerState end), true)
        add("Pawn", try(function() return controller.Pawn end), true)
    end
    return list
end

--- Game subsystems (world, game instance, local player): game-wide services such as a clock.
---@param pass ProbePass
---@return userdata[]
local function gameSubsystems(pass)
    local found = try(FindAllOf, "Subsystem")
    local list = {}
    if type(found) ~= "table" then return list end
    for _, subsystem in ipairs(found) do
        local info = classOf(pass, subsystem)
        if info and info.game then list[#list + 1] = subsystem end
    end
    return list
end

--- Instances of a class, nearest to the player first (objects without a position last).
---@param pass ProbePass
---@param className string
---@return { object: userdata, d: number }[]
local function instancesOf(pass, className)
    local found = try(FindAllOf, className)
    local list = {}
    if type(found) ~= "table" then return list end
    for _, object in ipairs(found) do
        if ue.valid(object) then
            local x, y, z = location(object)
            local p = pass.player
            local d = (x and p) and math.sqrt((x - p.x) ^ 2 + (y - p.y) ^ 2 + (z - p.z) ^ 2) or math.huge
            list[#list + 1] = { object = object, d = d }
        end
    end
    table.sort(list, function(a, b) return a.d < b.d end)
    return list
end

--- Reads (pass 2) or writes (pass 1) the objects whose numbers are compared between the passes.
---@param pass ProbePass
---@param candidates string[] Keyword class names.
---@param candidateInfo table<string, ProbeClass>|nil Their classes (pass 1): fields, functions and
---  parents are written too.
local function stateSections(pass, candidates, candidateInfo)
    emit(pass, "")
    emit(pass, "## Game state objects")
    for _, entry in ipairs(gameObjects()) do
        emit(pass, "-- %s", entry.label)
        inspect(pass, entry.object, "", entry.actor)
    end

    emit(pass, "")
    emit(pass, "## Game subsystems")
    for _, subsystem in ipairs(gameSubsystems(pass)) do inspect(pass, subsystem, "", false) end

    emit(pass, "")
    emit(pass, "## Keyword classes (game classes named after time, day, vehicles, signals, saves, names)")
    for _, className in ipairs(candidates) do
        local info = candidateInfo and candidateInfo[className]
        if info then
            local chain, current = {}, try(function() return info.class:GetSuperStruct() end)
            while current ~= nil and #chain < 12 do
                local parent = classInfo(pass, current)
                if not parent then break end
                chain[#chain + 1] = parent.name
                current = try(function() return parent.class:GetSuperStruct() end)
            end
            emit(pass, "")
            emit(pass, "# %s  %s", className, info.path)
            emit(pass, "  parents: %s", table.concat(chain, " < "))
            local fields, functions = {}, {}
            pcall(function()
                info.class:ForEachProperty(function(prop)
                    if #fields >= MAX_OWN_MEMBERS then return true end
                    fields[#fields + 1] = (nameOf(prop) or "?") .. ": " .. fieldType(prop)
                end)
            end)
            pcall(function()
                info.class:ForEachFunction(function(fn)
                    if #functions >= MAX_OWN_MEMBERS then return true end
                    functions[#functions + 1] = nameOf(fn) or "?"
                end)
            end)
            emit(pass, "  fields: %s", table.concat(fields, ", "))
            emit(pass, "  functions: %s", table.concat(functions, ", "))
        end
        local instances = instancesOf(pass, className)
        emit(pass, "  instances: %d", #instances)
        for i = 1, math.min(#instances, MAX_INSTANCES) do
            local object = instances[i].object
            inspect(pass, object, "  ", location(object) ~= nil)
        end
    end
end

--- Class census: classes per package, the game class list file and the keyword classes.
---@param pass ProbePass
---@return integer classCount
---@return table<string, integer> packages Classes per package.
---@return string[] candidates Keyword class names, at most `MAX_CANDIDATES`.
---@return table<string, ProbeClass> candidateInfo
---@return integer keywordCount All keyword classes.
local function surveyClasses(pass)
    local classes = allClasses()
    local packages, ranked, lines = {}, {}, {}
    for _, class in ipairs(classes) do
        local info = classInfo(pass, class)
        if info then
            local package = packageOf(info.path)
            packages[package] = (packages[package] or 0) + 1
            if info.game and not skippedClass(info.name) then
                local parent = try(function() return class:GetSuperStruct() end)
                lines[#lines + 1] = info.path .. "  <  " .. (parent and nameOf(parent) or "-")
                local rank = keywordRank(info.name)
                if rank then ranked[#ranked + 1] = { info = info, rank = rank } end
            end
        end
    end
    table.sort(lines)
    local path = util.savedPath(CLASSES_FILE)
    local file = path and io.open(path, "w")
    if file then
        file:write(table.concat(lines, "\n"), "\n")
        file:close()
    end
    table.sort(ranked, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        return a.info.name < b.info.name
    end)
    local candidates, candidateInfo = {}, {}
    for i = 1, math.min(#ranked, MAX_CANDIDATES) do
        local info = ranked[i].info
        if not candidateInfo[info.name] then
            candidates[#candidates + 1] = info.name
            candidateInfo[info.name] = info
        end
    end
    return #classes, packages, candidates, candidateInfo, #ranked
end

--- Actor census: actors per class and the actors near the player.
---@param pass ProbePass
local function surveyActors(pass)
    local actors = try(FindAllOf, "Actor")
    local counts, near = {}, {}
    if type(actors) ~= "table" then actors = {} end
    for _, actor in ipairs(actors) do
        local info = classOf(pass, actor)
        if info then
            local key = info.name .. (info.game and "" or "  (engine)")
            counts[key] = (counts[key] or 0) + 1
            local x, y, z = location(actor)
            local p = pass.player
            if x and p then
                local d = math.sqrt((x - p.x) ^ 2 + (y - p.y) ^ 2 + (z - p.z) ^ 2)
                if d <= NEARBY_RADIUS then near[#near + 1] = { actor = actor, info = info, d = d } end
            end
        end
    end
    table.sort(near, function(a, b) return a.d < b.d end)

    emit(pass, "")
    emit(pass, "## Actors within %d m (%d)", NEARBY_RADIUS // 100, #near)
    local detailed = 0
    for i = 1, math.min(#near, NEARBY_LISTED) do
        local entry = near[i]
        if entry.info.game and detailed < NEARBY_DETAILED then
            detailed = detailed + 1
            inspect(pass, entry.actor, "", true)
        else
            emit(pass, "- %.1f m  %s  %s", entry.d / 100, entry.info.name, nameOf(entry.actor) or "?")
        end
    end

    local names = {}
    for name in pairs(counts) do names[#names + 1] = name end
    table.sort(names, function(a, b)
        if counts[a] ~= counts[b] then return counts[a] > counts[b] end
        return a < b
    end)
    emit(pass, "")
    emit(pass, "## Actor classes (%d actors, %d classes)", #actors, #names)
    for _, name in ipairs(names) do emit(pass, "%6d  %s", counts[name], name) end
end

--- Text widgets showing a test name (the HUD label of a signal or vehicle), with the widget that
--- owns them: its fields usually point at the object the label belongs to.
---@param pass ProbePass
local function searchTextWidgets(pass)
    local blocks = try(FindAllOf, "TextBlock")
    if type(blocks) ~= "table" then blocks = {} end
    emit(pass, "")
    emit(pass, "## Text widgets showing a test name (%d text widgets searched)", #blocks)
    local matches = 0
    for _, block in ipairs(blocks) do
        local text = ue.str(try(function() return block:GetText() end))
        if text and hasNeedle(text) then
            matches = matches + 1
            emit(pass, '== TextBlock %s = "%s"', pathOf(block) or "?", clip(text))
            local outer, chain, owner = block, {}, nil
            for _ = 1, 8 do
                local current = outer
                outer = try(function() return current:GetOuter() end)
                if not ue.valid(outer) then break end
                local info = classOf(pass, outer)
                chain[#chain + 1] = (info and info.name or "?") .. " " .. (nameOf(outer) or "?")
                if not owner and info and info.game then owner = outer end
            end
            emit(pass, "  outers: %s", table.concat(chain, " < "))
            if owner then inspect(pass, owner, "  ", false) end
            if matches >= MAX_TEXT_WIDGETS then break end
        end
    end
end

---@param name string
---@param lines string[]
---@param mode string "w" or "a".
---@return string|nil path nil when the file cannot be written (logged).
local function writeReport(name, lines, mode)
    local path = util.savedPath(name)
    local file = path and io.open(path, mode)
    if not file then
        util.log("Warning", "probe: cannot write %s", tostring(path))
        return nil
    end
    file:write(table.concat(lines, "\n"), "\n")
    file:close()
    return path
end

---@param now number Mod clock in seconds.
local function firstPass(now)
    local gameplay, worldName = ue.isGameplayWorld()
    if not gameplay then
        util.log("Info", "probe: load a save first (current world: %s)", tostring(worldName))
        return
    end
    local started = os.clock()
    local pass = newPass(true)
    local controller = ue.playerController()
    local pawn = controller and try(function() return controller.Pawn end)
    local px, py, pz = location(pawn)
    if px then pass.player = { x = px, y = py, z = pz } end
    local gameTime, realTime = clocks()

    emit(pass, "ProteusMap probe, pass 1, %s", os.date("%Y-%m-%d %H:%M:%S"))
    emit(pass, "world: %s", tostring(worldName))
    emit(pass, "player: %s", px and string.format("%.0f, %.0f, %.0f", px, py, pz) or "unknown")
    emit(pass, "game clock: %s s, real clock: %s s, paused: %s, multiplayer: %s, language: %s",
        gameTime and number(gameTime) or "?", realTime and number(realTime) or "?", tostring(ue.isPaused()),
        tostring(ue.isMultiplayer()), tostring(ue.language()))
    emit(pass, "test names: %s", table.concat(M.needles, ", "))

    local classCount, packages, candidates, candidateInfo, keywordCount = surveyClasses(pass)
    local packageNames = {}
    for name in pairs(packages) do packageNames[#packageNames + 1] = name end
    table.sort(packageNames, function(a, b)
        if packages[a] ~= packages[b] then return packages[a] > packages[b] end
        return a < b
    end)
    emit(pass, "")
    emit(pass, "## Classes per package (%d classes; game classes in %s)", classCount, CLASSES_FILE)
    for _, name in ipairs(packageNames) do
        emit(pass, "%6d  %s%s", packages[name], name, isGamePath(name) and "  (game)" or "")
    end
    emit(pass, "keyword classes: %d, listed: %d", keywordCount, #candidates)

    stateSections(pass, candidates, candidateInfo)
    surveyActors(pass)
    searchTextWidgets(pass)

    emit(pass, "")
    emit(pass, "## Text values containing a test name (%d)", #pass.hits)
    for _, hit in ipairs(pass.hits) do emit(pass, "%s", hit) end
    emit(pass, "")
    emit(pass, "pass 1 took %.1f s, %d numbers recorded%s", os.clock() - started, count(pass.numbers),
        pass.dropped > 0 and string.format(", %d lines dropped", pass.dropped) or "")

    local path = writeReport(REPORT_FILE, pass.lines, "w")
    first = { numbers = pass.numbers, candidates = candidates, clock = now, gameTime = gameTime, realTime = realTime }
    secondPassAt = now + SECOND_PASS_AFTER
    util.log("Info", "probe: pass 1 written to %s (%d lines, %.1f s, %d test name hits); pass 2 in %d s, keep playing with the map closed",
        tostring(path), #pass.lines, os.clock() - started, #pass.hits, SECOND_PASS_AFTER)
end

---@param now number Mod clock in seconds.
local function secondPass(now)
    local before = first
    first = nil
    if not before then return end
    local pass = newPass(false)
    local controller = ue.playerController()
    local px, py, pz = location(controller and try(function() return controller.Pawn end))
    if px then pass.player = { x = px, y = py, z = pz } end
    stateSections(pass, before.candidates, nil)
    local gameTime, realTime = clocks()

    local keys = {}
    for key, value in pairs(pass.numbers) do
        local old = before.numbers[key]
        if old ~= nil and old ~= value then keys[#keys + 1] = key end
    end
    table.sort(keys)
    local elapsed = now - before.clock
    local lines = {
        "",
        string.format("## Numbers that changed in %.1f s (game clock %s, real clock %s, paused now: %s)", elapsed,
            (gameTime and before.gameTime) and string.format("+%.1f s", gameTime - before.gameTime) or "?",
            (realTime and before.realTime) and string.format("+%.1f s", realTime - before.realTime) or "?",
            tostring(ue.isPaused())),
    }
    for i = 1, math.min(#keys, MAX_CHANGES) do
        local key = keys[i]
        local old, new = before.numbers[key], pass.numbers[key]
        lines[#lines + 1] = string.format("%s: %s -> %s  (%+.6g, %+.6g per s)", key, number(old), number(new),
            new - old, elapsed > 0 and (new - old) / elapsed or 0)
    end
    if #keys > MAX_CHANGES then lines[#lines + 1] = string.format("... %d more", #keys - MAX_CHANGES) end
    lines[#lines + 1] = string.format("%d of %d numbers changed", #keys, count(pass.numbers))
    local path = writeReport(REPORT_FILE, lines, "a")
    util.log("Info", "probe: finished, %d numbers changed; report: %s", #keys, tostring(path))
end

-- Public -----------------------------------------------------------------------------------

--- Asks for a probe run on the next tick (the hotkey). The work itself runs in the tick.
function M.request()
    if secondPassAt then
        util.log("Info", "probe: still running, pass 2 follows in a few seconds")
        return
    end
    requested = true
    util.log("Info", "probe: starting, the game freezes for a few seconds")
end

--- Whether a pass is due; cheap enough for every tick.
---@param now number Mod clock in seconds.
---@return boolean
function M.due(now)
    return requested or (secondPassAt ~= nil and now >= secondPassAt)
end

--- Runs the pass that is due. Errors end the probe with a log line.
---@param now number Mod clock in seconds.
function M.run(now)
    local pass
    if requested then
        requested = false
        pass = firstPass
    elseif secondPassAt and now >= secondPassAt then
        secondPassAt = nil
        pass = secondPass
    else
        return
    end
    local ok, err = pcall(pass, now)
    if not ok then
        secondPassAt, first = nil, nil
        util.log("Error", "probe failed: %s", tostring(err))
    end
end

return M
