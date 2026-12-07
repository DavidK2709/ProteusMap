local ue = require("proteus.ue")
local catalog = require("proteus.catalog")

local M = {}

local PAD, ROW_H, ICON_W, ICON_GAP, GROUP_GAP, MARGIN = 10, 24, 15, 8, 8, 12
local HIDDEN_ALPHA = 0.35

local Config
local panel, panelSlot, highlight, highlightSlot
local rows = {}
local bounds = nil
local hoveredRow = nil

function M.init(config)
    Config = config
end

function M.reset()
    panel, panelSlot, highlight, highlightSlot = nil, nil, nil, nil
    rows, bounds, hoveredRow = {}, nil, nil
end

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
    M.setVisible(false)
end

function M.setVisible(visible)
    if not panel then return end
    ue.show(panel, visible)
    ue.show(highlight, false)
    hoveredRow = nil
    for _, row in ipairs(rows) do
        ue.show(row.label, visible)
        if row.icon then ue.show(row.icon, visible) end
    end
    if not visible then bounds = nil end
end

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
    end

    bounds = { x = x0, y = y0, w = width, h = y + PAD - y0 }
    ue.place(panelSlot, bounds.x, bounds.y, bounds.w, bounds.h)
    M.refresh()
end

local function groupHasVisible(group)
    for _, category in ipairs(group.categories) do
        if category.visible then return true end
    end
    return false
end

function M.refresh()
    if not bounds then return end
    for _, row in ipairs(rows) do
        local on = row.category and row.category.visible or (row.group and groupHasVisible(row.group))
        local color = { R = 1, G = 1, B = 1, A = on and 1 or HIDDEN_ALPHA }
        ue.tint(row.label, color)
        if row.icon then ue.tint(row.icon, color) end
    end
end

local function inside(rect, x, y)
    return x >= rect.x and x <= rect.x + rect.w and y >= rect.y and y <= rect.y + rect.h
end

function M.contains(x, y)
    return bounds ~= nil and inside(bounds, x, y)
end

local function rowAt(x, y)
    if not M.contains(x, y) then return nil end
    for _, row in ipairs(rows) do
        if row.rect and inside(row.rect, x, y) then return row end
    end
    return nil
end

function M.hover(x, y)
    if not bounds then return end
    local row = rowAt(x, y)
    if row == hoveredRow then return end
    hoveredRow = row
    ue.show(highlight, row ~= nil)
    if row then ue.place(highlightSlot, row.rect.x, row.rect.y, row.rect.w, row.rect.h) end
end

-- Returns true when a row was toggled.
function M.click(x, y)
    local row = rowAt(x, y)
    if not row then return false end
    if row.category then
        catalog.setVisible(row.category, not row.category.visible)
    else
        catalog.toggleGroup(row.group)
    end
    return true
end

return M
