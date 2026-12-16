-- ProteusMap configuration. Restart the game after editing.
-- Key names: https://docs.ue4ss.com/lua-api/table-definitions/key.html
-- Modifiers: { "SHIFT" }, { "CONTROL" }, { "ALT" }
return {
    UpdateIntervalMs = 33,          -- player marker refresh; 33 ms is about 30 updates per second
    LogLevel = "Info",              -- Off, Error, Warning, Info, Verbose
    Language = "auto",              -- auto (game language), en, de
    IgnoreKeysInMenus = true,       -- map keys do nothing while a game menu, the pause menu or a text field is open

    Keys = {
        LargeMap       = { Key = "M" },
        Minimap        = { Key = "H" },
        ZoomIn         = { Key = "ADD" },
        ZoomOut        = { Key = "SUBTRACT" },
        PanUp          = { Key = "UP_ARROW" },
        PanDown        = { Key = "DOWN_ARROW" },
        PanLeft        = { Key = "LEFT_ARROW" },
        PanRight       = { Key = "RIGHT_ARROW" },
        CenterOnPlayer = { Key = "C" },
        ZoomInAlt      = { Key = "OEM_PLUS" },   -- "+" next to Enter; the mouse wheel zooms the world map too
        ZoomOutAlt     = { Key = "OEM_MINUS" },  -- "-"
        Probe          = { Key = "", Modifiers = { "CONTROL" } },    -- developer tool, off; Key = "F9" writes ProteusMap-probe.txt next to the game's saves (freezes the game for a few seconds)
    },

    ZoomFactor = 1.25,              -- per key press, both maps

    Minimap = {
        Enabled = true,             -- initial state; H toggles and the choice is remembered
        Anchor = "TopRight",        -- TopRight, TopLeft, BottomRight, BottomLeft
        Size = 280,
        MarginX = 24,
        MarginY = 24,
        Zoom = 4.0,                 -- 1.0 shows the whole map
        ZoomMin = 1.0,
        ZoomMax = 16.0,
        Opacity = 0.95,
        ShowMarkers = true,
        ShowBiomeNames = false,
        ShowRegionNames = false,
        ShowLocation = true,        -- current region and biome below the minimap
        ShowClock = true,           -- the game's day and time below that
        ClockFormat = "24h",        -- 24h (01:18) or 12h (1:18 AM)
    },

    LargeMap = {
        WidthRatio = 0.92,          -- maximum share of the screen
        HeightRatio = 0.88,
        Zoom = 1.0,
        ZoomMax = 10.0,
        PanStep = 0.25,             -- share of the visible area per arrow key press
        PauseGame = true,
        PauseInMultiplayer = false, -- a session with only you in it counts as single player
        BlockGameInput = true,      -- free the mouse at once, stop mouse look, movement and hotbar; when not paused also clicks and keys
        MouseWheelZoom = true,      -- the mouse wheel zooms the map and no longer reaches the game (hotbar)
        MouseDrag = true,           -- hold the left mouse button on the map and drag to move it
        DimOpacity = 0.6,
        ShowLegend = true,
    },

    Markers = {
        Size = 22,                  -- large map pin width
        MinimapSize = 14,
        HoverRadius = 14,           -- tooltip distance from the pin head
    },

    Player = {
        Size = 16,
        LargeMapSize = 20,
        Color = { R = 0.25, G = 0.95, B = 0.45, A = 1.0 },
    },

    -- The game's own signals: your vehicles, chassis, bases and beacons with the names you gave
    -- them, drawn with the game's signal icons in the colour you picked. Signals you hid in the
    -- game stay hidden. The legend's "Signals" rows switch each kind on or off.
    Signals = {
        Enabled = true,
        ShowOnMinimap = true,
        ShowNames = true,           -- names next to the icons on the large map
        MinimapNames = false,       -- names on the minimap as well
        GameIcons = true,           -- false draws the mod's own icons instead of the game's
        ShowStorySignals = false,   -- lifepod and story signals too (the wiki markers show them already)
        Size = 22,                  -- large map icon size
        MinimapSize = 16,
    },

    -- Other players in multiplayer. Positions only update while the game sends them to you
    -- (usually within some distance); beyond that the last known position is shown faded.
    OtherPlayers = {
        Enabled = true,
        ShowOnMinimap = true,
        ShowNames = true,           -- names next to the arrows on the large map
        MinimapNames = false,       -- names on the minimap as well
        Colors = {                  -- each player keeps one colour, picked from the name
            { R = 0.25, G = 0.78, B = 1.00, A = 1.0 },
            { R = 1.00, G = 0.62, B = 0.20, A = 1.0 },
            { R = 0.95, G = 0.35, B = 0.75, A = 1.0 },
            { R = 1.00, G = 0.90, B = 0.30, A = 1.0 },
            { R = 0.70, G = 0.50, B = 1.00, A = 1.0 },
            { R = 1.00, G = 0.40, B = 0.40, A = 1.0 },
        },
    },

    Style = {
        Border = { R = 0.35, G = 0.75, B = 0.85, A = 0.9 },
        BorderThickness = 2,
        Water = { R = 0.02, G = 0.06, B = 0.10, A = 0.85 },
        Panel = { R = 0.02, G = 0.07, B = 0.11, A = 0.85 },
        Highlight = { R = 0.30, G = 0.70, B = 0.85, A = 0.25 },
    },
}
