"""Builds the map image and marker data from the Subnautica 2 Wiki (CC BY-NC-SA 3.0).

Sources:
  https://wiki.subnautica.com/sn2/Proteus_Map        map config (bounds, tile set)
  https://wiki.subnautica.com/sn2/images/<tiles>     map tiles at the highest level
  https://wiki.subnautica.com/sn2/Map:<page>?action=raw   marker / biome data
  https://wiki.subnautica.com/sn2/Template:Navbox_Biomes?action=raw   which biomes form a region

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


LINK = re.compile(r"\[\[(?:[^\]|]*\|)?([^\]]*)\]\]")


def regions_from_navbox(text):
    """[(region title, [biome names])] from the biome navbox. Groups whose title is no wiki link
    ("Other") are not regions and are left out."""
    regions, current = [], None
    for line in text.splitlines():
        title = re.match(r"\s*\|\s*gtitle\d+\s*=\s*(.*)", line)
        if title:
            link = LINK.fullmatch(title.group(1).strip())
            current = (link.group(1).strip(), []) if link else None
            if current:
                regions.append(current)
            continue
        item = re.match(r"\s*\*\s*(\[\[.*?\]\])", line)
        if item and current:
            current[1].append(LINK.fullmatch(item.group(1)).group(1).strip())
    return regions


def slug(name):
    return re.sub(r"[^a-z0-9]+", "_", name.lower()).strip("_")


def point_in_polygon(points, x, y):
    """Ray casting: whether (x, y) lies inside the polygon."""
    hit = False
    for (x1, y1), (x2, y2) in zip(points, points[1:] + points[:1]):
        if (y1 > y) != (y2 > y) and x < x1 + (y - y1) * (x2 - x1) / (y2 - y1):
            hit = not hit
    return hit


# Scale of the world map at zoom 1 (about 1920 Slate units wide). Labels keep their screen size,
# so labels that do not overlap here do not overlap at any closer zoom either.
LABEL_SCALE = 0.2
LABEL_GAP = 6     # screen units between labels


def label_rect(x, y, w, h):
    """Screen-size label centred on map pixel (x, y), as a map-pixel rectangle at LABEL_SCALE."""
    hw, hh = (w / 2 + LABEL_GAP) / LABEL_SCALE, (h / 2 + LABEL_GAP) / LABEL_SCALE
    return x - hw, y - hh, x + hw, y + hh


def overlaps(a, b):
    return a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]


def free_spot(anchor, size, polygons, taken, reach=1200, step=40):
    """The spot nearest to anchor inside one of the polygons where a label of this screen size
    covers none of the taken rectangles. Falls back to the anchor."""
    offsets = sorted(((dx, dy) for dx in range(-reach, reach + 1, step) for dy in range(-reach, reach + 1, step)),
                     key=lambda d: d[0] ** 2 + d[1] ** 2)
    for dx, dy in offsets:
        x, y = anchor[0] + dx, anchor[1] + dy
        rect = label_rect(x, y, *size)
        if any(point_in_polygon(p, x, y) for p in polygons) and not any(overlaps(rect, t) for t in taken):
            return x, y
    return anchor


def label_size(labels):
    """Largest width and height over the languages of a localized label."""
    return max(e["w"] for e in labels.values()), max(e["h"] for e in labels.values())


def area_centroid(points):
    """(area, x, y) of a simple polygon (shoelace formula)."""
    area = cx = cy = 0.0
    for (x1, y1), (x2, y2) in zip(points, points[1:] + points[:1]):
        cross = x1 * y2 - x2 * y1
        area += cross
        cx += (x1 + x2) * cross
        cy += (y1 + y2) * cross
    area /= 2
    if not area:
        return 0.0, sum(p[0] for p in points) / len(points), sum(p[1] for p in points) / len(points)
    return abs(area), cx / (6 * area), cy / (6 * area)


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
    for sub in ("tooltips", "biomes", "regions"):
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

    navbox = fetch_page("Template_Navbox_Biomes.txt", f"{WIKI}/Template:Navbox_Biomes?action=raw")
    region_of = {biome: title for title, members in regions_from_navbox(navbox) for biome in members}

    def names(text):
        """The text per language, for runtime text (location line below the minimap)."""
        return {lang: tr.text(text) for lang, tr in translators.items()}

    biomes, outlines = [], {}
    for i, poly in enumerate(pages["Biomes"].get("Polygons", []), 1):
        name = poly.get("Label") or poly.get("Name")
        pts = [to_px(p) for p in poly.get("Positions", [])]
        if not name or len(pts) < 3:
            continue
        x, y = pole_of_inaccessibility(pts)

        def render(tr, name=name):
            text = tr.text(name)
            return text, render_text(text, 13, "SemiBold", color=(235, 245, 250, 235))

        region = region_of.get(name)
        if not region:
            print(f"  biome {name!r} belongs to no region in Template:Navbox_Biomes")
        outlines.setdefault(region, []).append(pts)
        biomes.append({"name": name, "x": x, "y": y, "labels": localized("biomes", f"biome_{i:02d}", render),
                       "names": names(name), "region": slug(region) if region else None,
                       "outline": [round(v, 1) for p in pts for v in p]})

    # A region label sits near the area-weighted centre of its biomes, moved to the nearest spot
    # inside the region where it covers no biome label (or another region label).
    taken = [label_rect(b["x"], b["y"], *label_size(b["labels"])) for b in biomes]
    regions = []
    for title, _members in regions_from_navbox(navbox):
        polygons = outlines.get(title, [])
        parts = [area_centroid(pts) for pts in polygons]
        total = sum(a for a, _, _ in parts)
        if not total:
            continue
        centre = (sum(a * cx for a, cx, _ in parts) / total, sum(a * cy for a, _, cy in parts) / total)

        def render(tr, title=title):
            text = tr.text(title)
            return text, render_text(text.upper(), 20, "Bold", color=(180, 220, 240, 200))

        key = slug(title)
        labels = localized("regions", f"region_{key}", render)
        size = label_size(labels)
        x, y = free_spot(centre, size, polygons, taken)
        taken.append(label_rect(x, y, *size))
        regions.append({"key": key, "name": title, "x": x, "y": y, "labels": labels, "names": names(title)})

    for tr in translators.values():
        tr.report("data")

    write_lua(os.path.join(OUT, "pois.lua"), points, "Markers from the Subnautica 2 Wiki (CC BY-NC-SA 3.0). x/y are map pixels.")
    write_lua(os.path.join(OUT, "biomes.lua"), biomes, "Biomes from the Subnautica 2 Wiki (CC BY-NC-SA 3.0): label position, "
              "outline (flat x, y list) and region. All in map pixels.")
    write_lua(os.path.join(OUT, "regions.lua"), regions, "Regions from the Subnautica 2 Wiki (CC BY-NC-SA 3.0): "
              "biome groups of Template:Navbox_Biomes. x/y are map pixels.")

    print(f"map {image.width}x{image.height}, {tf}")
    print(f"{len(points)} markers, {len(biomes)} biome labels, {len(regions)} regions")
    for key, title, *_rest, sources in CATEGORIES:
        if sources or key == "regions":
            count = {"biomes": len(biomes), "regions": len(regions)}.get(key, counts.get(key, 0))
            print(f"  {title:<22} {count:>3}")
    print("languages:", ", ".join(translators))


if __name__ == "__main__":
    main()
