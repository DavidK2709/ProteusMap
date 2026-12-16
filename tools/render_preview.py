"""Renders docs/preview.jpg: the map with every marker category, region and biome label, plus the legend.

usage: python render_preview.py [language]      (default: en)
"""
import os
import sys

from lupa import LuaRuntime, lua_type
from PIL import Image

from common import ROOT, SCRIPTS

Image.MAX_IMAGE_PIXELS = None
SCALE = 0.2
PIN = (16, 21)
LANG = sys.argv[1] if len(sys.argv) > 1 else "en"
lua = LuaRuntime(unpack_returned_tuples=True)


def to_py(value):
    if lua_type(value) != "table":
        return value
    keys = list(value.keys())
    if keys and all(isinstance(k, int) for k in keys):
        return [to_py(value[k]) for k in sorted(keys)]
    return {k: to_py(v) for k, v in value.items()}


def lua_table(relative):
    with open(os.path.join(SCRIPTS, relative), encoding="utf-8") as fh:
        return to_py(lua.execute(fh.read()))


def label_of(record):
    """Flattens the localized label/tooltip table to the chosen language."""
    labels = record.get("labels") or {}
    entry = labels.get(LANG) or labels.get("en")
    return {**record, "label": entry["path"], "labelW": entry["w"], "labelH": entry["h"]}


def main():
    canvas = Image.open(os.path.join(SCRIPTS, "data", "map.jpg")).convert("RGBA")
    canvas = canvas.resize((int(canvas.width * SCALE), int(canvas.height * SCALE)), Image.LANCZOS)

    for b in map(label_of, lua_table("data/regions.lua") + lua_table("data/biomes.lua")):
        label = Image.open(os.path.join(SCRIPTS, b["label"])).resize((int(b["labelW"]), int(b["labelH"])), Image.LANCZOS)
        canvas.alpha_composite(label, (int(b["x"] * SCALE - label.width / 2), int(b["y"] * SCALE - label.height / 2)))
    for p in lua_table("data/pois.lua"):
        pin = Image.open(os.path.join(SCRIPTS, "assets", "icons", p["category"] + ".png")).resize(PIN, Image.LANCZOS)
        canvas.alpha_composite(pin, (int(p["x"] * SCALE - PIN[0] / 2), int(p["y"] * SCALE - PIN[1])))

    catalog = lua_table("assets/catalog.lua")
    groups = [label_of(g) for g in catalog["groups"]]
    categories = [label_of(c) for c in catalog["categories"]]
    rows = []
    for group in groups:
        rows.append(group)
        rows.extend(c for c in categories if c["group"] == group["key"])
    pad, row_h = 10, 24
    height = pad * 2 + sum(row_h if "group" in r else 22 for r in rows)
    width = pad * 2 + 22 + max(int(r["labelW"]) for r in rows)
    legend = Image.new("RGBA", (width, height), (5, 18, 28, 220))
    y = pad
    for r in rows:
        label = Image.open(os.path.join(SCRIPTS, r["label"]))
        label = label.resize((int(r["labelW"]), int(r["labelH"])), Image.LANCZOS)
        if "group" in r:
            icon = Image.open(os.path.join(SCRIPTS, r["icon"])).resize((15, 20), Image.LANCZOS)
            legend.alpha_composite(icon, (pad, y + 2))
            legend.alpha_composite(label, (pad + 22, y + (row_h - label.height) // 2))
            y += row_h
        else:
            legend.alpha_composite(label, (pad, y + 6))
            y += 22
    canvas.alpha_composite(legend, (12, 12))

    out = os.path.join(ROOT, "docs", "preview.jpg" if LANG == "en" else f"preview_{LANG}.jpg")
    os.makedirs(os.path.dirname(out), exist_ok=True)
    canvas.convert("RGB").save(out, quality=86)
    print("preview ->", out)


if __name__ == "__main__":
    main()
