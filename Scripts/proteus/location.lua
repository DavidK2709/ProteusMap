--- Where the player is: the biome (and through it the region) whose wiki outline contains a map
--- position. The biome found last is checked first, so where outlines overlap the name does not
--- flicker between two biomes.
local catalog = require("proteus.catalog")

---@class proteus.location
local M = {}

---@type Biome|nil
local current = nil
---@type table<Biome, number[]> Bounding box per biome: minX, minY, maxX, maxY.
local boxes = {}

---@param biome Biome
---@return number[]|nil box
local function boxOf(biome)
    local box = boxes[biome]
    if box then return box end
    local outline = biome.outline
    if not outline or #outline < 6 then return nil end
    box = { math.huge, math.huge, -math.huge, -math.huge }
    for i = 1, #outline - 1, 2 do
        local x, y = outline[i], outline[i + 1]
        if x < box[1] then box[1] = x end
        if y < box[2] then box[2] = y end
        if x > box[3] then box[3] = x end
        if y > box[4] then box[4] = y end
    end
    boxes[biome] = box
    return box
end

--- Ray casting against the biome's outline (flat x, y list).
---@param biome Biome
---@param x number Map pixel X.
---@param y number Map pixel Y.
---@return boolean
local function contains(biome, x, y)
    local box = boxOf(biome)
    if not box or x < box[1] or x > box[3] or y < box[2] or y > box[4] then return false end
    local outline, inside = biome.outline, false
    local n = #outline
    local x2, y2 = outline[n - 1], outline[n]
    for i = 1, n - 1, 2 do
        local x1, y1 = outline[i], outline[i + 1]
        if (y1 > y) ~= (y2 > y) and x < x1 + (y - y1) * (x2 - x1) / (y2 - y1) then
            inside = not inside
        end
        x2, y2 = x1, y1
    end
    return inside
end

--- The biome at a map position.
---@param x number Map pixel X.
---@param y number Map pixel Y.
---@return Biome|nil biome nil outside every outline (open water between biomes, the void).
function M.biomeAt(x, y)
    if current and contains(current, x, y) then return current end
    current = nil
    for _, biome in ipairs(catalog.biomes) do
        if contains(biome, x, y) then
            current = biome
            break
        end
    end
    return current
end

--- The location line for a map position: "Region · Biome" in the active language, or only the
--- biome when it belongs to no region.
---@param x number Map pixel X.
---@param y number Map pixel Y.
---@return string|nil text nil outside every biome.
function M.describe(x, y)
    local biome = M.biomeAt(x, y)
    if not biome then return nil end
    local region = biome.region and catalog.regionByKey[biome.region]
    if region then return catalog.nameOf(region) .. " · " .. catalog.nameOf(biome) end
    return catalog.nameOf(biome)
end

--- Forgets the last biome (level change).
function M.reset()
    current = nil
end

return M
