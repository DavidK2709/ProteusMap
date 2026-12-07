"""Builds the map image and marker data from the Subnautica 2 Wiki (CC BY-NC-SA 3.0).

Sources:
  https://wiki.subnautica.com/sn2/Proteus_Map        map config (bounds, tile set)
  https://wiki.subnautica.com/sn2/images/<tiles>     map tiles at the highest level
  https://wiki.subnautica.com/sn2/Map:<page>?action=raw   marker / biome data

Wiki pages are cached in tools/.cache/pages/; pass --refresh to download them again.
Tooltips and biome labels are rendered once per language (tools/i18n/*.json).

Output: Scripts/data/
"""
import html
import json
import math
import os
import re
import shutil
import sys
import time
import urllib.request

from PIL import Image, ImageDraw

from catalog import CATEGORIES, MAP_PAGES, category_for
from common import ROOT, SCRIPTS, render_text, render_tooltip, write_lua
from i18n import BASE, Translator, languages

WIKI = "https://wiki.subnautica.com/sn2"
OUT = os.path.join(SCRIPTS, "data")
CACHE = os.path.join(ROOT, "tools", ".cache")
USER_AGENT = "ProteusMap-build/1.0"
TILE = 512
CROP_MARGIN = 32
CATEGORY_TITLE = {key: title for key, title, *_ in CATEGORIES}

Image.MAX_IMAGE_PIXELS = None


REFRESH = "--refresh" in sys.argv


def fetch(url, binary=False):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=60) as resp:
        data = resp.read()
    return data if binary else data.decode("utf-8")


def fetch_page(name, url):
    """Wiki pages are cached so translations can be rebuilt offline; --refresh downloads them again."""
    path = os.path.join(CACHE, "pages", name)
    if REFRESH or not os.path.exists(path):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(fetch(url))
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def map_config():
    page = fetch_page("Proteus_Map.html", f"{WIKI}/Proteus_Map")
    for raw in re.findall(r'data-json="([^"]*)"', page):
        cfg = json.loads(html.unescape(raw)).get("Map") or {}
        if cfg.get("MapTiles") and cfg.get("Bounds"):
            return cfg
    sys.exit("Proteus_Map: no map config with MapTiles found")


def stitch_tiles(tiles):
    name, level, version = tiles["Name"], int(tiles["MaxLevel"]), tiles.get("Version", "")
    n = 2 ** level
    cache = os.path.join(CACHE, f"{name}_{level}_{version}")
    os.makedirs(cache, exist_ok=True)
    full = Image.new("RGBA", (n * TILE, n * TILE), (0, 0, 0, 0))
    for x in range(n):
        for y in range(n):
            path = os.path.join(cache, f"{x}_{y}.png")
            if not os.path.exists(path):
                url = f"{WIKI}/images/{name}_Tile_{level}_{x}_{y}.png?{version}"
                with open(path, "wb") as fh:
                    fh.write(fetch(url, binary=True))
                time.sleep(0.05)
            full.paste(Image.open(path).convert("RGBA"), (x * TILE, y * TILE))
    return full, n * TILE


def world_transform(cfg, full_px):
    """Wiki markers are [X, Y] in world units; the wiki rotates them -90 deg into Leaflet lat/lng.
    Folding that rotation into the Leaflet CRS gives a plain scale + offset per axis."""
    (lat_s, lng_w), (lat_n, lng_e) = cfg["Bounds"]
    cx, cy = (lng_w + lng_e) / 2, (lat_s + lat_n) / 2
    upp = (lng_e - lng_w) / full_px
    return {"originX": lng_w - cx + cy, "originY": cx + cy - lat_n, "unitsPerPixel": upp}


def clean(text):
    text = re.sub(r"<br\s*/?>", "\n", text or "", flags=re.I)
    text = re.sub(r"<[^>]+>", "", text)
    text = re.sub(r"\[\[File:[^\]]*\]\]", "", text)
    text = re.sub(r"\[\[(?:[^\]|]*\|)?([^\]]*)\]\]", r"\1", text)
    text = re.sub(r"'{2,}", "", text)
    text = re.sub(r"[ \t]+", " ", text)
    return re.sub(r"\n{3,}", "\n\n", text).strip()


def marker_text(category, marker):
    popup = marker.get("Popup") or {}
    title = clean(popup.get("Title")) or marker.get("Name") or CATEGORY_TITLE[category]
    body = clean(popup.get("Description"))
    if category == "glyphs":
        title = marker.get("Name") or title
    if category == "blackboxes":
        title = re.sub(r"^Blackbox\s*-\s*", "", title)
    return title, body


def pole_of_inaccessibility(points, step=8):
    """Interior point farthest from the polygon edge (grid search) - a better label anchor than the centroid."""
    xs, ys = [p[0] for p in points], [p[1] for p in points]
    edges = list(zip(points, points[1:] + points[:1]))

    def inside(x, y):
        hit = False
        for (x1, y1), (x2, y2) in edges:
            if (y1 > y) != (y2 > y) and x < x1 + (y - y1) * (x2 - x1) / (y2 - y1):
                hit = not hit
        return hit

    def edge_dist(x, y):
        best = math.inf
        for (x1, y1), (x2, y2) in edges:
            dx, dy = x2 - x1, y2 - y1
            t = max(0.0, min(1.0, ((x - x1) * dx + (y - y1) * dy) / (dx * dx + dy * dy or 1)))
            best = min(best, math.hypot(x - x1 - t * dx, y - y1 - t * dy))
        return best

    best, best_d = (sum(xs) / len(xs), sum(ys) / len(ys)), -1.0
    y = min(ys)
    while y <= max(ys):
        x = min(xs)
        while x <= max(xs):
            if inside(x, y):
                d = edge_dist(x, y)
                if d > best_d:
                    best, best_d = (x, y), d
            x += step
        y += step
    return best


def main():
    cfg = map_config()
    print("map tiles:", cfg["MapTiles"])
    full, full_px = stitch_tiles(cfg["MapTiles"])
    tf = world_transform(cfg, full_px)

    left, top, right, bottom = full.getchannel("A").getbbox()
    crop = (max(0, left - CROP_MARGIN), max(0, top - CROP_MARGIN),
            min(full_px, right + CROP_MARGIN), min(full_px, bottom + CROP_MARGIN))
    tf["originX"] += crop[0] * tf["unitsPerPixel"]
    tf["originY"] += crop[1] * tf["unitsPerPixel"]
    image = full.crop(crop)

    def to_px(pos):
        return ((pos[0] - tf["originX"]) / tf["unitsPerPixel"],
                (pos[1] - tf["originY"]) / tf["unitsPerPixel"])

    # Only generated content is replaced; data/LICENSE.md is maintained by hand.
    for sub in ("tooltips", "biomes"):
        shutil.rmtree(os.path.join(OUT, sub), ignore_errors=True)
        os.makedirs(os.path.join(OUT, sub))

    flat = Image.new("RGB", image.size, (6, 16, 26))
    flat.paste(image, mask=image.getchannel("A"))
    flat.save(os.path.join(OUT, "map.jpg"), quality=90)
    write_lua(os.path.join(OUT, "map.lua"), {
        "image": "data/map.jpg", "width": image.width, "height": image.height,
        "originX": tf["originX"], "originY": tf["originY"], "unitsPerPixel": tf["unitsPerPixel"],
    }, "Map image and world -> pixel transform: px = (worldX - originX) / unitsPerPixel.")

    pages = {name: json.loads(fetch_page(f"Map_{name}.json", f"{WIKI}/Map:{name}?action=raw")) for name in MAP_PAGES}

    translators = {lang: Translator(lang) for lang in languages()}

    def localized(sub, name, render):
        """Renders one image per language into data/<sub>/<lang>/<name>.png.
        A language whose text equals English points at the English file."""
        out, base_text = {}, None
        for lang, tr in translators.items():
            text_key, img_and_size = render(tr)
            if lang != BASE and text_key == base_text:
                out[lang] = out[BASE]
                continue
            img, w, h = img_and_size
            rel = f"data/{sub}/{lang}/{name}.png"
            os.makedirs(os.path.join(OUT, sub, lang), exist_ok=True)
            img.save(os.path.join(SCRIPTS, rel))
            out[lang] = {"path": rel, "w": w, "h": h}
            if lang == BASE:
                base_text = text_key
        return out

    # The same marker can appear on several map pages; markers sharing a spot on one page are distinct.
    points, seen, counts = [], {}, {}
    for page in MAP_PAGES:
        data = pages[page]
        for marker in data.get("Markers", []) + data.get("Circles", []):
            category = category_for(page, marker.get("Category"))
            pos = marker.get("Position") or []
            if not category or category == "biomes" or len(pos) < 2:
                continue
            title, body = marker_text(category, marker)
            dedupe = (category, round(pos[0] / 100), round(pos[1] / 100))
            if seen.setdefault(dedupe, page) != page:
                continue
            counts[category] = counts.get(category, 0) + 1
            pid = f"{category}_{counts[category]:02d}"

            def render(tr, title=title, body=body, category=category):
                texts = (tr.text(title), tr.category(category, CATEGORY_TITLE[category]), tr.text(body))
                return texts, render_tooltip(*texts)

            x, y = to_px(pos)
            points.append({"id": pid, "category": category, "x": x, "y": y, "title": title,
                           "tooltips": localized("tooltips", pid, render)})

    biomes = []
    for i, poly in enumerate(pages["Biomes"].get("Polygons", []), 1):
        name = poly.get("Label") or poly.get("Name")
        pts = [to_px(p) for p in poly.get("Positions", [])]
        if not name or len(pts) < 3:
            continue
        x, y = pole_of_inaccessibility(pts)

        def render(tr, name=name):
            text = tr.text(name)
            return text, render_text(text, 13, "SemiBold", color=(235, 245, 250, 235))

        biomes.append({"name": name, "x": x, "y": y, "labels": localized("biomes", f"biome_{i:02d}", render)})

    for tr in translators.values():
        tr.report("data")

    write_lua(os.path.join(OUT, "pois.lua"), points, "Markers from the Subnautica 2 Wiki (CC BY-NC-SA 3.0). x/y are map pixels.")
    write_lua(os.path.join(OUT, "biomes.lua"), biomes, "Biome names from the Subnautica 2 Wiki (CC BY-NC-SA 3.0). x/y are map pixels.")

    print(f"map {image.width}x{image.height}, {tf}")
    print(f"{len(points)} markers, {len(biomes)} biome labels")
    for key, title, *_rest, sources in CATEGORIES:
        if sources:
            print(f"  {title:<22} {counts.get(key, len(biomes) if key == 'biomes' else 0):>3}")
    print("languages:", ", ".join(translators))


if __name__ == "__main__":
    main()
