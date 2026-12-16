--- Runtime text from the pre-rendered bitmap font (assets/font/<codepoint>.png): one Image per glyph
--- inside a small CanvasPanel. Used for text that only exists in-game, such as player names.
--- Everything else (labels, tooltips) is rendered at build time.
local ue = require("proteus.ue")

---@class BitmapFont Font table from assets/catalog.lua.
---@field size number Font size the glyphs were rendered at.
---@field height number Line height in Slate units at `size`.
---@field path string Folder of the glyph images, ending in a slash.
---@field glyphs number[][] `{ codepoint, advance, width, offsetX }` per glyph.

---@class Glyph
---@field advance number Pen advance at the font size.
---@field width number Image width at the font size; 0 for blanks.
---@field offsetX number Distance from the pen position to the image's left edge.
---@field path string|nil Glyph image; nil for blanks.

---@class proteus.text
local M = {}

---@type BitmapFont|nil
local font = nil
---@type table<integer, Glyph>
local glyphs = {}
local FALLBACK = 63        -- "?" stands in for characters the font does not have

--- Indexes the font's glyphs.
---@param fontTable BitmapFont|nil Without a font, `new` returns nil and `measure` returns 0, 0.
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

---@return boolean
function M.available()
    return font ~= nil
end

--- Splits a string into codepoints; without the utf8 library (or on invalid UTF-8), into bytes.
---@param str string
---@return integer[]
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

---@param cp integer
---@return Glyph|nil
local function glyphFor(cp)
    return glyphs[cp] or glyphs[FALLBACK]
end

--- Size of a text at the given font size, without building widgets.
---@param str string|nil
---@param size number Font size.
---@return number width, number height In Slate units.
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

---@class Label A line of runtime text. Created with `proteus.text.new`.
---@field canvas userdata CanvasPanel holding the glyph images.
---@field slot userdata|nil The canvas's slot in its parent.
---@field outer userdata Outer object for new widgets.
---@field items table[] Glyph images, reused between texts: `{ image, slot, path, shown }`.
---@field text string|nil
---@field size number|nil
---@field w number
---@field h number
---@field x number|nil
---@field y number|nil
---@field shown boolean
---@field color LinearColor|nil Tint for glyph images.
local Label = {}
Label.__index = Label

--- Creates an empty, visible label.
---@param parent userdata CanvasPanel to add the label to.
---@param outer userdata Outer object for new widgets (the host's WidgetTree).
---@param zOrder integer|nil
---@return Label|nil label nil without a font or when the widget cannot be built.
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

--- Sets the text and lays out the glyphs. Cheap when text and size are unchanged.
---@param str string|nil
---@param size number Font size.
---@return number width, number height In Slate units.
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

--- Moves the label's top-left corner.
---@param x number
---@param y number
function Label:move(x, y)
    if x == self.x and y == self.y then return end
    self.x, self.y = x, y
    ue.place(self.slot, x, y, self.w, self.h)
end

---@param visible boolean
function Label:show(visible)
    if self.shown == visible then return end
    self.shown = visible
    ue.show(self.canvas, visible)
end

--- Tints all glyphs, including those created later.
---@param color LinearColor
function Label:tint(color)
    self.color = color
    for _, item in ipairs(self.items) do ue.tint(item.image, color) end
end

---@param alpha number 0..1
function Label:opacity(alpha)
    ue.opacity(self.canvas, alpha)
end

return M
