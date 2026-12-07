"""Marker taxonomy shared by build_assets.py and build_data.py.

Each category lists the wiki sources it is built from as (map page, wiki category id).
A wiki category of None takes every marker on that page.
"""

GROUPS = [
    ("locations", "Locations"),
    ("biomods", "Biomods"),
    ("lore", "Lore"),
    ("blueprints", "Blueprints"),
    ("resources", "Resources"),
    ("fauna", "Fauna"),
    ("map", "Map"),
    ("multiplayer", "Multiplayer"),
]

# key, title, group, pin colour, glyph, visible by default, sources
CATEGORIES = [
    ("lifepod",    "Lifepod",              "locations",  "#E0782F", "capsule",  True,  [("Proteus", "Lifepod")]),
    ("seabases",   "Seabases",             "locations",  "#1E9BC0", "dome",     True,  [("Proteus", "Seabases")]),
    ("poi",        "Points of Interest",   "locations",  "#B455C2", "star",     True,  [("Proteus", "POI")]),
    ("wrecks",     "Wrecks",               "locations",  "#8C99A6", "anchor",   False, [("Proteus", "Wrecks")]),
    ("biohacking", "Biohacking Chambers",  "biomods",    "#2FB58A", "helix",    False, [("Proteus", "BiohackingChambers")]),
    ("bloom",      "Bloom Nodes",          "biomods",    "#C8A27A", "flower",   False, [("Bloom", "BloomNodes")]),
    ("angelcombs", "Angel Combs",          "biomods",    "#9A3FA0", "hex",      False, [("Bloom", "AngelCombs")]),
    ("blackboxes", "Blackboxes",           "lore",       "#E2A93B", "box",      False, [("Blackboxes", None)]),
    ("glyphs",     "Crew Glyphs",          "lore",       "#D7C25A", "quote",    False, [("CrewGlyphs", None)]),
    ("datacards",  "Recipe Data Cards",    "blueprints", "#3FB6D8", "card",     False, [("Recipe_Data_Cards", None)]),
    ("scanner",    "Scanner Station",      "blueprints", "#4C7FD9", "radar",    False, [("Scanner_Station", None),
                                                                                         ("Recipe_Data_Cards", "ScannerStationUpgrades")]),
    ("conduits",   "Conduit Crystals",     "resources",  "#E6D23C", "crystal",  False, [("Conduit_Crystal", None)]),
    ("leviathans", "Leviathans",           "fauna",      "#C9372C", "warning",  False, [("Proteus", "Leviathans")]),
    ("biomes",     "Biome Names",          "map",        "#5FA8A0", "label",    True,  [("Biomes", None)]),
    # Filled at runtime: other players in multiplayer.
    ("players",    "Players",              "multiplayer", "#3FC9E0", "person",  True,  []),
]

# Order matters for de-duplication: the first page to place a marker at a position wins.
MAP_PAGES = ["Proteus", "Bloom", "Blackboxes", "CrewGlyphs", "Scanner_Station",
             "Recipe_Data_Cards", "Conduit_Crystal", "Biomes"]


def category_for(page, wiki_category):
    """First category claiming (page, wiki_category); specific claims win over page-wide ones."""
    for key, *_rest, sources in CATEGORIES:
        if (page, wiki_category) in sources:
            return key
    for key, *_rest, sources in CATEGORIES:
        if (page, None) in sources:
            return key
    return None
