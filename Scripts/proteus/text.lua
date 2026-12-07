-- Runtime text from the pre-rendered bitmap font (assets/font/<codepoint>.png): one Image per glyph
-- inside a small CanvasPanel. Used for names that only exist in-game (other players).
local ue = require("proteus.ue")

local M = {}

local font = nil
local glyphs = {}          -- codepoint -> { advance, width, offsetX, path }
local FALLBACK = 63        -- "?"

function M.init(fontTable)
    font = fontTable
    glyphs = {}
    if not font then return end
    for _, g in ipairs(font.glyphs or {}) do
        local cp, advance, width, offsetX = g[1], g[2], g[3], g[4]
        glyphs[cp] = {
            advance = advance, width = width, offsetX = offsetX,
            path = width > 0 and (font.path .. cp .. ".png") or nil,
        }
    end
end

function M.available()
    return font ~= nil
end

local function codepoints(str)
    local list = {}
    local ok = utf8 ~= nil and pcall(function()
        for _, cp in utf8.codes(str) do list[#list + 1] = cp end
    end)
    if not ok then
        list = {}
        for i = 1, #str do list[#list + 1] = str:byte(i) end
    end
    return list
end

local function glyphFor(cp)
    return glyphs[cp] or glyphs[FALLBACK]
end

-- Width and height in Slate units at the given font size.
function M.measure(str, size)
    if not font then return 0, 0 end
    local scale = size / font.size
    local width = 0
    for _, cp in ipairs(codepoints(str or "")) do
        local g = glyphFor(cp)
        if g then width = width + g.advance end
    end
    return width * scale, font.height * scale
end

local Label = {}
Label.__index = Label

function M.new(parent, outer, zOrder)
    if not font then return nil end
    local canvas = ue.newWidget("CanvasPanel", outer)
    if not canvas then return nil end
    local slot = ue.attach(parent, canvas, zOrder)
    ue.show(canvas, true)
    return setmetatable({
        canvas = canvas, slot = slot, outer = outer, items = {},
        text = nil, size = nil, w = 0, h = 0, shown = true, color = nil,
    }, Label)
end

-- Lays out the glyphs; cheap when text and size are unchanged. Returns width, height.
function Label:set(str, size)
    str = str or ""
    if str == self.text and size == self.size then return self.w, self.h end
    self.text, self.size = str, size
    local scale = size / font.size
    local x, used = 0, 0
    for _, cp in ipairs(codepoints(str)) do
        local g = glyphFor(cp)
        if g then
            if g.path then
                used = used + 1
                local item = self.items[used]
                if not item then
                    local image, slot = ue.newImage(self.canvas, self.outer, nil, self.color, 0)
                    item = { image = image, slot = slot, path = nil, shown = true }
                    self.items[used] = item
                end
                if item.path ~= g.path then
                    ue.brush(item.image, ue.texture(g.path))
                    item.path = g.path
                end
                ue.place(item.slot, x - g.offsetX * scale, 0, g.width * scale, font.height * scale)
                if not item.shown then
                    ue.show(item.image, true)
                    item.shown = true
                end
            end
            x = x + g.advance * scale
        end
    end
    for i = used + 1, #self.items do
        local item = self.items[i]
        if item.shown then
            ue.show(item.image, false)
            item.shown = false
        end
    end
    self.w, self.h = x, font.height * scale
    ue.place(self.slot, self.x or 0, self.y or 0, self.w, self.h)
    return self.w, self.h
end

function Label:move(x, y)
    if x == self.x and y == self.y then return end
    self.x, self.y = x, y
    ue.place(self.slot, x, y, self.w, self.h)
end

function Label:show(visible)
    if self.shown == visible then return end
    self.shown = visible
    ue.show(self.canvas, visible)
end

function Label:tint(color)
    self.color = color
    for _, item in ipairs(self.items) do ue.tint(item.image, color) end
end

function Label:opacity(alpha)
    ue.opacity(self.canvas, alpha)
end

return M
