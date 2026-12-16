--- Legend panel on the large map: one row per group and per category. A click on a row toggles
--- the category (or the whole group). Hidden categories are drawn faded.
---
--- Clicks are taken by an invisible checkbox over each row and read in the tick (`poll`), on the
--- game thread. Rows whose checkbox could not be built fall back to `click`.
local ue = require("proteus.ue")
local util = require("proteus.util")
local catalog = require("proteus.catalog")

---@class proteus.legend
local M = {}

local PAD, ROW_H, ICON_W, ICON_GAP, GROUP_GAP, MARGIN = 10, 24, 15, 8, 8, 12
local HIDDEN_ALPHA = 0.35

---@class Rect
---@field x number
---@field y number
---@field w number
---@field h number

---@class LegendRow A group heading (`group` set) or a category row (`category` and `icon` set).
---@field group Group|nil
---@field category Category|nil
---@field label userdata Label image.
---@field labelSlot userdata
---@field icon userdata|nil Pin image of a category row.
---@field iconSlot userdata|nil
---@field box userdata|nil Invisible checkbox that takes the clicks on this row.
---@field boxSlot userdata|nil
---@field checked boolean|nil Checkbox state last set or read.
---@field rect Rect|nil Clickable area in screen units, set by `layout`.

---@type ProteusConfig
local Config
local panel, panelSlot, highlight, highlightSlot
---@type LegendRow[]
local rows = {}
---@type Rect|nil Panel area while the legend is shown.
local bounds = nil
---@type LegendRow|nil
local hoveredRow = nil

---@param config ProteusConfig
function M.init(config)
    Config = config
end

--- Forgets all widgets (they belong to a widget tree that is gone).
function M.reset()
    panel, panelSlot, highlight, highlightSlot = nil, nil, nil, nil
    rows, bounds, hoveredRow = {}, nil, nil
end

--- Builds the panel, the hover highlight and all rows, hidden until `layout` shows them.
---@param canvas userdata Overlay CanvasPanel.
---@param outer userdata Outer object for new widgets.
---@param pixel userdata|nil 1x1 white texture for the panel backgrounds.
function M.build(canvas, outer, pixel)
    M.reset()
    panel, panelSlot = ue.newImage(canvas, outer, pixel, Config.Style.Panel, 30)
    highlight, highlightSlot = ue.newImage(canvas, outer, pixel, Config.Style.Highlight, 31)
    for _, group in ipairs(catalog.groups) do
        local label, labelSlot = ue.newImage(canvas, outer, ue.texture(group.label), nil, 32)
        rows[#rows + 1] = { group = group, label = label, labelSlot = labelSlot }
        for _, category in ipairs(group.categories) do
            local icon, iconSlot = ue.newImage(canvas, outer, ue.texture(category.icon), nil, 32)
            local label_, labelSlot_ = ue.newImage(canvas, outer, ue.texture(category.label), nil, 32)
            rows[#rows + 1] = { category = category, icon = icon, iconSlot = iconSlot, label = label_, labelSlot = labelSlot_ }
        end
    end
    local missing = 0
    for _, row in ipairs(rows) do
        row.box, row.boxSlot = ue.newCheckBox(canvas, outer, 33)
        if not row.box then missing = missing + 1 end
    end
    if missing > 0 then util.log("Info", "%d legend checkboxes unavailable, those rows use the mouse catcher", missing) end
    M.setVisible(false)
end

--- Shows or hides the whole legend. Hiding also ends hover and click handling.
---@param visible boolean
function M.setVisible(visible)
    if not panel then return end
    ue.show(panel, visible)
    ue.show(highlight, false)
    hoveredRow = nil
    for _, row in ipairs(rows) do
        ue.show(row.label, visible)
        if row.icon then ue.show(row.icon, visible) end
        if row.box then ue.setInteractive(row.box, visible) end
    end
    if not visible then bounds = nil end
end

--- Places the legend in the top-left corner of the large map; hides it on the minimap or when
--- `LargeMap.ShowLegend` is off.
---@param l Layout
function M.layout(l)
    if not panel then return end
    local visible = l.large and Config.LargeMap.ShowLegend
    M.setVisible(visible)
    if not visible then return end

    local iconH = ICON_W * catalog.pinAspect
    local textX = PAD + ICON_W + ICON_GAP
    local width = 0
    for _, row in ipairs(rows) do
        local data = row.category or row.group
        width = math.max(width, (row.category and textX or PAD) + data.labelW + PAD)
    end

    local x0, y0 = l.x + MARGIN, l.y + MARGIN
    local y = y0 + PAD
    for i, row in ipairs(rows) do
        if row.group then
            if i > 1 then y = y + GROUP_GAP end
            local g = row.group
            ue.place(row.labelSlot, x0 + PAD, y, g.labelW, g.labelH)
            row.rect = { x = x0, y = y - 2, w = width, h = g.labelH + 4 }
            y = y + g.labelH + 4
        else
            local c = row.category
            ue.place(row.iconSlot, x0 + PAD, y + (ROW_H - iconH) / 2, ICON_W, iconH)
            ue.place(row.labelSlot, x0 + textX, y + (ROW_H - c.labelH) / 2, c.labelW, c.labelH)
            row.rect = { x = x0, y = y, w = width, h = ROW_H }
            y = y + ROW_H
        end
        if row.boxSlot then ue.place(row.boxSlot, row.rect.x, row.rect.y, row.rect.w, row.rect.h) end
    end

    bounds = { x = x0, y = y0, w = width, h = y + PAD - y0 }
    ue.place(panelSlot, bounds.x, bounds.y, bounds.w, bounds.h)
    M.refresh()
end

---@param group Group
---@return boolean
local function groupHasVisible(group)
    for _, category in ipairs(group.categories) do
        if category.visible then return true end
    end
    return false
end

---@param row LegendRow
---@return boolean on Category shown, or for a group: any of its categories shown.
local function rowOn(row)
    if row.category then return row.category.visible == true end
    return groupHasVisible(row.group)
end

--- Fades the rows of hidden categories (and groups with no visible category) and sets every
--- checkbox to its row's state, so the next click is seen as a change.
function M.refresh()
    if not bounds then return end
    for _, row in ipairs(rows) do
        local on = rowOn(row)
        local color = { R = 1, G = 1, B = 1, A = on and 1 or HIDDEN_ALPHA }
        ue.tint(row.label, color)
        if row.icon then ue.tint(row.icon, color) end
        if row.box and row.checked ~= on then
            ue.setChecked(row.box, on)
            row.checked = on
        end
    end
end

--- Reads the checkboxes: a row whose checkbox changed state was clicked and is toggled. Called
--- every tick while the large map is open. The caller refreshes the markers and saves the state.
---@return boolean toggled
function M.poll()
    if not bounds then return false end
    local toggled = false
    for _, row in ipairs(rows) do
        local checked = row.box and ue.isChecked(row.box)
        if checked ~= nil and checked ~= row.checked then
            row.checked = checked
            if row.category then
                catalog.setVisible(row.category, not row.category.visible)
            else
                catalog.toggleGroup(row.group)
            end
            toggled = true
        end
    end
    if toggled then M.refresh() end
    return toggled
end

---@param rect Rect
---@param x number
---@param y number
---@return boolean
local function inside(rect, x, y)
    return x >= rect.x and x <= rect.x + rect.w and y >= rect.y and y <= rect.y + rect.h
end

--- Whether a screen position lies on the shown legend.
---@param x number
---@param y number
---@return boolean
function M.contains(x, y)
    return bounds ~= nil and inside(bounds, x, y)
end

---@param x number
---@param y number
---@return LegendRow|nil
local function rowAt(x, y)
    if not M.contains(x, y) then return nil end
    for _, row in ipairs(rows) do
        if row.rect and inside(row.rect, x, y) then return row end
    end
    return nil
end

--- Moves the hover highlight to the row under the mouse.
---@param x number Mouse X in Slate units.
---@param y number Mouse Y in Slate units.
function M.hover(x, y)
    if not bounds then return end
    local row = rowAt(x, y)
    if row == hoveredRow then return end
    hoveredRow = row
    ue.show(highlight, row ~= nil)
    if row then ue.place(highlightSlot, row.rect.x, row.rect.y, row.rect.w, row.rect.h) end
end

--- Fallback for rows without a checkbox: toggles the row under a press of the mouse catcher.
--- The caller refreshes the markers and saves the state.
---@param x number Mouse X in Slate units.
---@param y number Mouse Y in Slate units.
---@return boolean toggled true when such a row was hit.
function M.click(x, y)
    local row = rowAt(x, y)
    if not row or row.box then return false end
    if row.category then
        catalog.setVisible(row.category, not row.category.visible)
    else
        catalog.toggleGroup(row.group)
    end
    return true
end

return M
