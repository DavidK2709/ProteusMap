# ProteusMap

*[Deutsche Anleitung](README.de.md)*

A minimap and world map for **Subnautica 2**, built as a [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) Lua mod.
The map and its 164 markers come from the [Subnautica 2 Wiki](https://wiki.subnautica.com/sn2/Proteus_Map).

![Map preview with all marker categories](docs/preview.jpg)

*Preview rendered from the mod's data (not an in-game screenshot).*

## Features

- **Minimap** in a screen corner that follows the player, with markers and a heading arrow.
- **World map** (`M`) with zoom, dragging with the mouse, biome names and hover tooltips for every marker.
- **Legend** with 15 categories in 8 groups. Click a row to toggle a category, or a group header to toggle the whole group.
- **Other players** in multiplayer as coloured arrows with their names. The mod only needs to be installed on your side.
- **English and German**, following the game language (or set in `config.lua`).
- Category choices, minimap zoom and visibility are remembered between sessions.
- The game pauses while the world map is open (single player only by default). The mouse is free at once and no longer turns the diver.

| Group | Categories |
|---|---|
| Locations | Lifepod, Seabases (12), Points of Interest (13), Wrecks (24) |
| Biomods | Biohacking Chambers (7), Bloom Nodes (5), Angel Combs (4) |
| Lore | Blackboxes (33), Crew Glyphs (24) |
| Blueprints | Recipe Data Cards (28), Scanner Station (5) |
| Resources | Conduit Crystals (5) |
| Fauna | Leviathans (3) |
| Map | Biome Names (17) |
| Multiplayer | Players |

## Requirements

- Subnautica 2 (Steam, Early Access)
- UE4SS for Subnautica 2

## Installation

1. Install UE4SS for Subnautica 2.
2. Copy the `ProteusMap` folder (the folder containing `enabled.txt` and `Scripts/`) to
   `Subnautica2/Binaries/Win64/ue4ss/Mods/`.
3. Start the game. The UE4SS console shows `[ProteusMap][Info] loaded`.

If you get the source from GitHub with **Download ZIP**, rename the extracted folder to `ProteusMap`.

Disable other map mods to avoid two maps on screen.

## Controls

| Key | Action |
|---|---|
| `M` | Open / close the world map |
| `H` | Show / hide the minimap |
| Mouse wheel | Zoom the world map at the mouse pointer |
| `+` / `-` (also on the numpad) | Zoom the active map |
| Hold left mouse button + drag | Move the world map |
| Arrow keys | Pan the world map |
| `C` | Centre the world map on the player |
| Left click | Toggle a category in the legend |
| `Esc` | Close the world map |

You can change every key in `Scripts/config.lua`. While a game menu, the pause menu or a text field (e.g. renaming a locker) is open, the map keys do nothing (`IgnoreKeysInMenus`).

## Configuration

`Scripts/config.lua` covers keys, language, the minimap corner and size, zoom limits, marker sizes, colours, pausing, input handling, other players and the update rate.
Restart the game after editing it.

Choices made in-game are stored in `%LOCALAPPDATA%\Subnautica2\Saved\ProteusMap.cfg`. Delete that file to return to the defaults.

## Multiplayer

Other players come from the game's player list and their divers' positions. The game only sends a diver's position while that player is within some distance of you. Beyond that the arrow stays at the last known position, faded, with "(last seen)" after the name.
Subnautica 2 runs a session even in single player; the mod counts it as multiplayer only when another player is in it.
In multiplayer the game keeps running while the world map is open. Clicks and keys then go to the map only. While the map is open the mouse wheel only zooms; it no longer switches the hotbar slot (`LargeMap.MouseWheelZoom`).

## Language

`Language = "auto"` follows the game language. Supported are English and German; other languages fall back to English.
The German texts translate biomes and descriptive place names (Untiefen, Hochebenen, Spinnenkuppel, …), following the German map labels of the fan wiki subnautica2-wiki.com where it has them; proper names such as Camp One stay in English. The official in-game names may differ. Change them in `tools/i18n/de.json` and rebuild.

## Updating the map data

When the wiki map changes, rebuild the data:

```sh
pip install -r tools/requirements.txt
cd tools
python build_assets.py    # pins, player arrow, legend labels, bitmap font -> Scripts/assets/
python build_data.py      # map image, markers, tooltips, biome labels -> Scripts/data/
python render_preview.py  # docs/preview.jpg (python render_preview.py de -> docs/preview_de.jpg)
```

`build_data.py` caches the wiki pages in `tools/.cache/pages/`; run it with `--refresh` to download them again.

`build_data.py` reads the tile set and bounds from the wiki's map configuration. If the wiki moves the map, the world-to-pixel transform in `Scripts/data/map.lua` follows automatically.
Downloaded tiles are cached in `tools/.cache/`.

Edit the marker categories and their wiki sources in `tools/catalog.py`.

### Translations

Every language other than English is one file in `tools/i18n/` (see `tools/i18n.py` for the format). Marker titles, biome names and description lines are translated by their English text, so new wiki markers with known lines need no work.
Untranslated strings fall back to English and are listed in `tools/i18n/<lang>.missing.*.txt` after a build.
To add a language, copy `de.json` to `<code>.json` (the code the game reports, for example `fr`), translate it and run both build scripts.

## Development

```
Scripts/
  main.lua            entry point: key binds, hooks, update loop
  config.lua          user settings
  proteus/
    ue.lua            all engine calls (UMG widgets, textures, viewport, pause, players, language), each one guarded
    view.lua          minimap and world map widget tree, layout and per-tick update
    legend.lua        legend panel and hit testing
    catalog.lua       categories, markers, language selection, UI strings, persisted UI state
    players.lua       other players from the game's player list
    text.lua          runtime text from the bitmap font
    util.lua          logging, paths, state file
  assets/             generated by tools/build_assets.py (MIT)
  data/               generated by tools/build_data.py (CC BY-NC-SA 3.0)
tools/                build scripts (Python 3, Pillow), translations in tools/i18n/
tests/                mocked UE4SS run of the Lua code (lupa)
```

All text is pre-rendered to PNG at 2x, because the mod only draws images. Text that only exists in-game (player names) is put together from one pre-rendered PNG per character.
Each tick moves just two render transforms (the map content and the player arrow). Layout work runs only when the zoom, the mode or the screen size changes.

Run the tests with `python tests/mock_ue4ss_test.py`. They load `main.lua` against a mocked UE4SS API and check the attach, layout, legend, tooltip, pause, persistence, zoom (keys and mouse wheel), input mode, language, other players and level-change flows.

The Lua code is documented with [LuaCATS](https://luals.github.io/wiki/annotations/) annotations (`---@param`, `---@return`, `---@class`). With the [Lua extension](https://marketplace.visualstudio.com/items?itemName=sumneko.lua) for VS Code they show up as hover help and type checks; `.luarc.json` tells it about Lua 5.4, the UE4SS globals and `UEHelpers`.

## Credits and licenses

- **Code, build tools and `Scripts/assets/`:** [MIT](LICENSE)
- **Map image and marker data (`Scripts/data/`):** Subnautica 2 Wiki contributors, [CC BY-NC-SA 3.0](https://creativecommons.org/licenses/by-nc-sa/3.0/). See [Scripts/data/LICENSE.md](Scripts/data/LICENSE.md). The data must not be used commercially.
- **Inter typeface (`tools/fonts/`):** used at build time, [SIL Open Font License 1.1](tools/fonts/OFL.txt)

Subnautica 2 is © Unknown Worlds Entertainment. This project is not affiliated with Unknown Worlds or the Subnautica 2 Wiki.
