local util = require("proteus.util")

local M = {
    map = nil,         -- data/map.lua
    groups = {},       -- ordered; each holds its categories
    categories = {},   -- ordered as in the legend
    byKey = {},
    points = {},       -- every marker, each with .category (table)
    biomes = {},
    font = nil,        -- bitmap font table (assets/catalog.lua)
    languages = { "en" },
    lang = "en",
    pinAspect = 84 / 64,
}

local state = {}
local strings = {}

local function flag(value, fallback)
    if value == "1" then return true end
    if value == "0" then return false end
    return fallback
end

function M.load()
    local catalog = util.loadTable("assets/catalog.lua")
    M.map = util.loadTable("data/map.lua")
    local points = util.loadTable("data/pois.lua") or {}
    M.biomes = util.loadTable("data/biomes.lua") or {}
    if not catalog or not M.map then return false end

    state = util.readState()
    M.pinAspect = catalog.pinHeight / catalog.pinWidth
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
    util.log("Info", "loaded %d markers in %d categories, %d biome labels, languages: %s",
        #M.points, #M.categories, #M.biomes, table.concat(M.languages, ", "))
    return true
end

-- Picks one entry of a { en = {path, w, h}, de = ... } table.
local function pick(localized, lang)
    if type(localized) ~= "table" then return nil end
    return localized[lang] or localized.en
end

local function applyLabel(record, localized, lang)
    local entry = pick(localized, lang)
    if entry then
        record.label, record.labelW, record.labelH = entry.path, entry.w, entry.h
    end
end

-- Points every label and tooltip at the given language; unknown languages fall back to English.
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
    for _, point in ipairs(M.points) do
        local tip = pick(point.tooltips, lang)
        if tip then point.tooltip, point.tooltipW, point.tooltipH = tip.path, tip.w, tip.h end
    end
    if M.lang ~= lang then util.log("Info", "language: %s", lang) end
    M.lang = lang
    M.languageApplied = true
    return lang
end

-- UI string in the active language, formatted like string.format.
function M.text(key, ...)
    local table_ = strings[M.lang] or strings.en or {}
    local value = table_[key] or (strings.en and strings.en[key]) or key
    if select("#", ...) > 0 then
        local ok, formatted = pcall(string.format, value, ...)
        if ok then return formatted end
    end
    return value
end

function M.worldToMap(x, y)
    local map = M.map
    return (x - map.originX) / map.unitsPerPixel, (y - map.originY) / map.unitsPerPixel
end

function M.isVisible(key)
    local category = M.byKey[key]
    return category ~= nil and category.visible
end

function M.biomesVisible()
    return M.isVisible("biomes")
end

function M.setVisible(category, visible)
    category.visible = visible
    state["category." .. category.key] = visible and "1" or "0"
end

function M.toggleGroup(group)
    local anyHidden = false
    for _, category in ipairs(group.categories) do
        if not category.visible then anyHidden = true end
    end
    for _, category in ipairs(group.categories) do
        M.setVisible(category, anyHidden)
    end
end

function M.getNumber(key, fallback)
    return tonumber(state[key]) or fallback
end

function M.getFlag(key, fallback)
    return flag(state[key], fallback)
end

function M.set(key, value)
    if type(value) == "boolean" then value = value and "1" or "0" end
    state[key] = tostring(value)
end

function M.save()
    util.writeState(state)
end

return M
