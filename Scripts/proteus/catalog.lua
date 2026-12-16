--- Map data and settings: loads the generated data files, links markers to their categories,
--- switches labels and tooltips between languages and keeps the persistent state (legend choices,
--- minimap zoom and visibility).
local util = require("proteus.util")

---@class LocalizedImage Pre-rendered text image for one language.
---@field path string Path relative to the Scripts folder.
---@field w number Width in Slate units.
---@field h number Height in Slate units.

---@alias Localized table<string, LocalizedImage> Images by language code; `en` is always present.

---@class MapInfo Contents of data/map.lua.
---@field image string Path of the map image.
---@field width integer Map image width in pixels.
---@field height integer Map image height in pixels.
---@field originX number World X at map pixel 0.
---@field originY number World Y at map pixel 0.
---@field unitsPerPixel number World units per map pixel.

---@class Group A legend heading with its categories.
---@field key string
---@field title string English title.
---@field labels Localized
---@field categories Category[] Filled by `load`.
---@field label string Label image path in the active language.
---@field labelW number
---@field labelH number

---@class Category A marker type with its own legend row.
---@field key string
---@field title string English title.
---@field group string Key of the owning group.
---@field icon string Legend and pin image path.
---@field badge string|nil Signal categories: map badge image path (the game's icon goes on top).
---@field glyph string|nil Signal categories: the category glyph alone, used when the game has no icon.
---@field default boolean Shown when the player has not chosen yet.
---@field labels Localized
---@field visible boolean Current legend choice.
---@field points Point[] Markers of this category.
---@field label string Label image path in the active language.
---@field labelW number
---@field labelH number

---@class Point A map marker.
---@field id string
---@field category Category Replaced from the category key by `load`.
---@field x number Map pixel X.
---@field y number Map pixel Y.
---@field title string English title.
---@field tooltips Localized
---@field tooltip string Tooltip image path in the active language.
---@field tooltipW number
---@field tooltipH number

---@class Biome A biome: name label, outline and region.
---@field name string English name.
---@field x number Map pixel X of the label centre.
---@field y number Map pixel Y of the label centre.
---@field labels Localized
---@field names table<string, string> Name by language, for runtime text.
---@field region string|nil Key of the region the biome belongs to.
---@field outline number[] Outline in map pixels as a flat list: x1, y1, x2, y2, ...
---@field label string Label image path in the active language.
---@field labelW number
---@field labelH number

---@class Region A group of biomes (Coral Gardens, ...) with its own name label.
---@field key string
---@field name string English name.
---@field x number Map pixel X of the label centre.
---@field y number Map pixel Y of the label centre.
---@field labels Localized
---@field names table<string, string> Name by language, for runtime text.
---@field label string Label image path in the active language.
---@field labelW number
---@field labelH number

---@class proteus.catalog
---@field map MapInfo|nil data/map.lua
---@field groups Group[] Legend order; groups without categories are left out.
---@field categories Category[] Legend order.
---@field byKey table<string, Category>
---@field points Point[] Every marker.
---@field biomes Biome[]
---@field regions Region[]
---@field regionByKey table<string, Region>
---@field font table|nil Bitmap font table from assets/catalog.lua (see proteus.text).
---@field languages string[] Language codes the data was rendered in.
---@field lang string Active language code.
---@field languageApplied boolean|nil
---@field pinAspect number Pin height divided by pin width.
---@field badgeIcon number Share of a signal badge that the signal's icon covers.
local M = {
    map = nil,
    groups = {},
    categories = {},
    byKey = {},
    points = {},
    biomes = {},
    regions = {},
    regionByKey = {},
    font = nil,
    languages = { "en" },
    lang = "en",
    pinAspect = 84 / 64,
    badgeIcon = 0.6,
}

---@type table<string, string>
local state = {}
---@type table<string, table<string, string>> UI strings by language, then key.
local strings = {}

---@param value string|nil State file value ("1" or "0").
---@param fallback boolean|nil
---@return boolean|nil
local function flag(value, fallback)
    if value == "1" then return true end
    if value == "0" then return false end
    return fallback
end

--- Loads the catalog, map, markers, biomes, regions and the persistent state, and applies English.
---@return boolean ok false when the catalog or the map data is missing (the mod then stays off).
function M.load()
    local catalog = util.loadTable("assets/catalog.lua")
    M.map = util.loadTable("data/map.lua")
    local points = util.loadTable("data/pois.lua") or {}
    M.biomes = util.loadTable("data/biomes.lua") or {}
    M.regions = util.loadTable("data/regions.lua") or {}
    if not catalog or not M.map then return false end
    for _, region in ipairs(M.regions) do M.regionByKey[region.key] = region end

    state = util.readState()
    M.pinAspect = catalog.pinHeight / catalog.pinWidth
    M.badgeIcon = catalog.badgeIcon or M.badgeIcon
    M.font = catalog.font
    M.languages = catalog.languages or { "en" }
    strings = catalog.strings or {}

    local groupByKey = {}
    for _, group in ipairs(catalog.groups) do
        group.categories = {}
        groupByKey[group.key] = group
    end

    for _, category in ipairs(catalog.categories) do
        category.visible = flag(state["category." .. category.key], category.default)
        category.points = {}
        M.byKey[category.key] = category
        local group = groupByKey[category.group]
        if group then group.categories[#group.categories + 1] = category end
    end

    for _, group in ipairs(catalog.groups) do
        if #group.categories > 0 then
            M.groups[#M.groups + 1] = group
            for _, category in ipairs(group.categories) do
                M.categories[#M.categories + 1] = category
            end
        end
    end

    for _, point in ipairs(points) do
        local category = M.byKey[point.category]
        if category then
            point.category = category
            category.points[#category.points + 1] = point
            M.points[#M.points + 1] = point
        end
    end

    M.applyLanguage("en")
    util.log("Info", "loaded %d markers in %d categories, %d biomes in %d regions, languages: %s",
        #M.points, #M.categories, #M.biomes, #M.regions, table.concat(M.languages, ", "))
    return true
end

--- Picks the entry for one language, falling back to English.
---@param localized Localized|nil
---@param lang string
---@return LocalizedImage|nil
local function pick(localized, lang)
    if type(localized) ~= "table" then return nil end
    return localized[lang] or localized.en
end

---@param record Group|Category|Biome|Region Receives `label`, `labelW` and `labelH`.
---@param localized Localized|nil
---@param lang string
local function applyLabel(record, localized, lang)
    local entry = pick(localized, lang)
    if entry then
        record.label, record.labelW, record.labelH = entry.path, entry.w, entry.h
    end
end

--- Points every label and tooltip at the given language.
---@param lang string Language code; one the data was not rendered in falls back to English.
---@return string lang The language actually applied.
function M.applyLanguage(lang)
    local supported = false
    for _, code in ipairs(M.languages) do
        if code == lang then supported = true end
    end
    if not supported then lang = "en" end
    if lang == M.lang and M.languageApplied then return lang end

    for _, group in ipairs(M.groups) do applyLabel(group, group.labels, lang) end
    for _, category in ipairs(M.categories) do applyLabel(category, category.labels, lang) end
    for _, biome in ipairs(M.biomes) do applyLabel(biome, biome.labels, lang) end
    for _, region in ipairs(M.regions) do applyLabel(region, region.labels, lang) end
    for _, point in ipairs(M.points) do
        local tip = pick(point.tooltips, lang)
        if tip then point.tooltip, point.tooltipW, point.tooltipH = tip.path, tip.w, tip.h end
    end
    if M.lang ~= lang then util.log("Info", "language: %s", lang) end
    M.lang = lang
    M.languageApplied = true
    return lang
end

--- UI string in the active language (English, then the key itself as fallback).
---@param key string
---@param ... any Arguments for `string.format`; without them the string is returned as is.
---@return string
function M.text(key, ...)
    local table_ = strings[M.lang] or strings.en or {}
    local value = table_[key] or (strings.en and strings.en[key]) or key
    if select("#", ...) > 0 then
        local ok, formatted = pcall(string.format, value, ...)
        if ok then return formatted end
    end
    return value
end

--- Name of a biome or region in the active language, for runtime text.
---@param record Biome|Region
---@return string
function M.nameOf(record)
    local names = record.names or {}
    return names[M.lang] or names.en or record.name
end

--- Converts a world position to map pixels.
---@param x number World X.
---@param y number World Y.
---@return number px, number py
function M.worldToMap(x, y)
    local map = M.map
    return (x - map.originX) / map.unitsPerPixel, (y - map.originY) / map.unitsPerPixel
end

---@param key string Category key.
---@return boolean visible false for unknown keys.
function M.isVisible(key)
    local category = M.byKey[key]
    return category ~= nil and category.visible
end

---@return boolean
function M.biomesVisible()
    return M.isVisible("biomes")
end

---@return boolean
function M.regionsVisible()
    return M.isVisible("regions")
end

--- Shows or hides a category and records the choice (written on the next `save`).
---@param category Category
---@param visible boolean
function M.setVisible(category, visible)
    category.visible = visible
    state["category." .. category.key] = visible and "1" or "0"
end

--- Shows every category of the group if any is hidden, otherwise hides them all.
---@param group Group
function M.toggleGroup(group)
    local anyHidden = false
    for _, category in ipairs(group.categories) do
        if not category.visible then anyHidden = true end
    end
    for _, category in ipairs(group.categories) do
        M.setVisible(category, anyHidden)
    end
end

---@param key string State key.
---@param fallback number
---@return number
function M.getNumber(key, fallback)
    return tonumber(state[key]) or fallback
end

---@param key string State key.
---@param fallback boolean
---@return boolean
function M.getFlag(key, fallback)
    return flag(state[key], fallback)
end

--- Records a state value; booleans are stored as "1" / "0". Written on the next `save`.
---@param key string
---@param value any
function M.set(key, value)
    if type(value) == "boolean" then value = value and "1" or "0" end
    state[key] = tostring(value)
end

--- Writes the state file.
function M.save()
    util.writeState(state)
end

return M
