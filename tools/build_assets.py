"""Draws the mod's own UI assets: category pins, signal badges, player arrow, legend labels per
language and the bitmap font used for text that only exists at runtime (player and signal names).

Output: Scripts/assets/ and Scripts/assets/catalog.lua
"""
import math
import os
import shutil

from PIL import Image, ImageDraw

from catalog import CATEGORIES, GROUPS, SIGNAL_GROUP
from common import SCRIPTS, TEXT_SCALE, font, render_text, write_lua
from i18n import BASE, Translator, languages

OUT = os.path.join(SCRIPTS, "assets")
SS = 4                       # supersampling factor
PIN_W, PIN_H = 64, 84        # final pin size; the tip is at the bottom centre
BADGE = 64                   # signal badge size; the position is at its centre
BADGE_ICON = 0.6             # share of the badge the signal icon covers
BADGE_INSIDE = (8, 20, 30, 235)
WHITE = (255, 255, 255, 255)

# Bitmap font: one outlined glyph per PNG, drawn at FONT_SIZE and scaled in-game.
FONT_SIZE = 16
CHARSET = ("".join(chr(c) for c in range(32, 127))
           + "ÄÖÜäöüßÉÈÊÀÂÁÇÑÓÒÔÚÙÛÍÌÎéèêëàâáçñóòôúùûíìîïœ°–—·…‚‘’“”„«»€§×")


def hex_rgb(value):
    return tuple(int(value[i:i + 2], 16) for i in (1, 3, 5))


def poly(cx, cy, r, n, rot=0.0):
    return [(cx + r * math.cos(math.radians(rot + 360 * i / n)),
             cy + r * math.sin(math.radians(rot + 360 * i / n))) for i in range(n)]


def draw_glyph(d, kind, cx, cy, g, bg):
    lw = max(1, int(g * 0.2))
    if kind == "capsule":
        d.rounded_rectangle((cx - g * 0.95, cy - g * 0.6, cx + g * 0.95, cy + g * 0.6), radius=g * 0.6, fill=WHITE)
        d.ellipse((cx - g * 0.32, cy - g * 0.32, cx + g * 0.32, cy + g * 0.32), fill=bg)
    elif kind == "dome":
        d.pieslice((cx - g, cy - g * 0.75, cx + g, cy + g * 1.25), 180, 360, fill=WHITE)
        d.rectangle((cx - g, cy + g * 0.25, cx + g, cy + g * 0.6), fill=WHITE)
        d.rectangle((cx - g * 0.22, cy - g * 0.05, cx + g * 0.22, cy + g * 0.6), fill=bg)
    elif kind == "star":
        pts = []
        for i in range(10):
            r = g if i % 2 == 0 else g * 0.45
            a = math.radians(-90 + 36 * i)
            pts.append((cx + r * math.cos(a), cy + r * math.sin(a)))
        d.polygon(pts, fill=WHITE)
    elif kind == "anchor":
        d.ellipse((cx - g * 0.28, cy - g, cx + g * 0.28, cy - g * 0.44), outline=WHITE, width=lw)
        d.line((cx, cy - g * 0.44, cx, cy + g * 0.9), fill=WHITE, width=lw)
        d.line((cx - g * 0.5, cy - g * 0.2, cx + g * 0.5, cy - g * 0.2), fill=WHITE, width=lw)
        d.arc((cx - g * 0.85, cy - g * 0.3, cx + g * 0.85, cy + g * 0.95), 20, 160, fill=WHITE, width=lw)
    elif kind == "helix":
        for phase in (0, math.pi):
            pts = [(cx + g * 0.6 * math.sin(t / 10 * 2 * math.pi + phase), cy - g + 2 * g * t / 20) for t in range(21)]
            d.line(pts, fill=WHITE, width=lw, joint="curve")
        for t in (3, 8, 13, 18):
            y = cy - g + 2 * g * t / 20
            x = g * 0.6 * math.sin(t / 10 * 2 * math.pi)
            d.line((cx - x, y, cx + x, y), fill=WHITE, width=max(1, lw // 2))
    elif kind == "flower":
        pr = g * 0.42
        for i in range(6):
            a = math.radians(60 * i)
            px, py = cx + g * 0.55 * math.cos(a), cy + g * 0.55 * math.sin(a)
            d.ellipse((px - pr, py - pr, px + pr, py + pr), fill=WHITE)
        d.ellipse((cx - pr * 0.7, cy - pr * 0.7, cx + pr * 0.7, cy + pr * 0.7), fill=bg)
    elif kind == "hex":
        d.polygon(poly(cx, cy, g, 6, 30), fill=WHITE)
        d.polygon(poly(cx, cy, g * 0.48, 6, 30), fill=bg)
    elif kind == "box":
        d.rounded_rectangle((cx - g * 0.85, cy - g * 0.85, cx + g * 0.85, cy + g * 0.85), radius=g * 0.2, fill=WHITE)
        d.ellipse((cx - g * 0.42, cy - g * 0.42, cx + g * 0.42, cy + g * 0.42), fill=bg)
        d.ellipse((cx - g * 0.15, cy - g * 0.15, cx + g * 0.15, cy + g * 0.15), fill=WHITE)
    elif kind == "quote":
        d.rounded_rectangle((cx - g, cy - g * 0.75, cx + g, cy + g * 0.5), radius=g * 0.3, fill=WHITE)
        d.polygon([(cx - g * 0.5, cy + g * 0.4), (cx - g * 0.6, cy + g), (cx - g * 0.05, cy + g * 0.4)], fill=WHITE)
        for dx in (-0.5, 0, 0.5):
            x = cx + g * dx
            d.ellipse((x - g * 0.14, cy - g * 0.27, x + g * 0.14, cy + g * 0.01), fill=bg)
    elif kind == "card":
        d.rounded_rectangle((cx - g, cy - g * 0.68, cx + g, cy + g * 0.68), radius=g * 0.15, fill=WHITE)
        d.rectangle((cx - g * 0.72, cy - g * 0.4, cx - g * 0.22, cy + g * 0.05), fill=bg)
        d.line((cx - g * 0.72, cy + g * 0.35, cx + g * 0.72, cy + g * 0.35), fill=bg, width=max(1, lw // 2))
        d.line((cx + g * 0.02, cy - g * 0.3, cx + g * 0.72, cy - g * 0.3), fill=bg, width=max(1, lw // 2))
    elif kind == "radar":
        for r in (1.0, 0.6):
            d.arc((cx - g * r, cy - g * r, cx + g * r, cy + g * r), 0, 360, fill=WHITE, width=lw)
        d.line((cx, cy, cx + g * 0.75, cy - g * 0.6), fill=WHITE, width=lw)
        d.ellipse((cx - g * 0.18, cy - g * 0.18, cx + g * 0.18, cy + g * 0.18), fill=WHITE)
    elif kind == "crystal":
        pts = [(cx, cy - g * 1.05), (cx + g * 0.6, cy - g * 0.35), (cx + g * 0.45, cy + g * 0.9),
               (cx - g * 0.45, cy + g * 0.9), (cx - g * 0.6, cy - g * 0.35)]
        d.polygon(pts, fill=WHITE)
        d.line((cx, cy - g * 1.05, cx, cy + g * 0.9), fill=bg, width=max(1, lw // 2))
    elif kind == "warning":
        d.polygon([(cx, cy - g), (cx + g * 1.05, cy + g * 0.8), (cx - g * 1.05, cy + g * 0.8)], fill=WHITE)
        d.rectangle((cx - g * 0.1, cy - g * 0.35, cx + g * 0.1, cy + g * 0.3), fill=bg)
        d.ellipse((cx - g * 0.12, cy + g * 0.42, cx + g * 0.12, cy + g * 0.66), fill=bg)
    elif kind == "person":
        d.ellipse((cx - g * 0.38, cy - g, cx + g * 0.38, cy - g * 0.24), fill=WHITE)
        d.pieslice((cx - g * 0.85, cy - g * 0.12, cx + g * 0.85, cy + g * 1.6), 180, 360, fill=WHITE)
        d.rectangle((cx - g * 0.85, cy + g * 0.7, cx + g * 0.85, cy + g * 0.9), fill=WHITE)
    elif kind == "label":
        d.rectangle((cx - g * 0.85, cy - g * 0.55, cx + g * 0.85, cy - g * 0.25), fill=WHITE)
        d.rectangle((cx - g * 0.85, cy - g * 0.05, cx + g * 0.45, cy + g * 0.25), fill=WHITE)
        d.rectangle((cx - g * 0.85, cy + g * 0.45, cx + g * 0.65, cy + g * 0.75), fill=WHITE)
    elif kind == "region":
        # An outlined area with a smaller one inside: a region made of biomes.
        outer = [(cx - g * 0.95, cy - g * 0.35), (cx - g * 0.25, cy - g * 0.95), (cx + g * 0.9, cy - g * 0.6),
                 (cx + g * 0.75, cy + g * 0.75), (cx - g * 0.55, cy + g * 0.9)]
        d.polygon(outer, outline=WHITE, width=lw)
        d.polygon(poly(cx, cy + g * 0.05, g * 0.32, 5, -90), fill=WHITE)
    elif kind == "vehicle":
        # A submarine from the side: hull with a window, tower on top, propeller at the back.
        d.rounded_rectangle((cx - g, cy - g * 0.3, cx + g * 0.75, cy + g * 0.6), radius=g * 0.45, fill=WHITE)
        d.rounded_rectangle((cx - g * 0.35, cy - g * 0.75, cx + g * 0.2, cy - g * 0.1), radius=g * 0.12, fill=WHITE)
        d.rounded_rectangle((cx + g * 0.85, cy - g * 0.35, cx + g * 1.05, cy + g * 0.65), radius=g * 0.08, fill=WHITE)
        d.ellipse((cx - g * 0.7, cy - g * 0.08, cx - g * 0.3, cy + g * 0.32), fill=bg)
    elif kind == "chassis":
        # A frame with cross braces.
        d.rounded_rectangle((cx - g, cy - g * 0.65, cx + g, cy + g * 0.65), radius=g * 0.18, outline=WHITE, width=lw)
        d.line((cx - g, cy, cx + g, cy), fill=WHITE, width=lw)
        d.line((cx, cy - g * 0.65, cx, cy + g * 0.65), fill=WHITE, width=lw)
    elif kind == "base":
        # A house: the player's home base.
        d.polygon([(cx, cy - g), (cx + g, cy - g * 0.05), (cx - g, cy - g * 0.05)], fill=WHITE)
        d.rectangle((cx - g * 0.72, cy - g * 0.1, cx + g * 0.72, cy + g * 0.85), fill=WHITE)
        d.rectangle((cx - g * 0.2, cy + g * 0.3, cx + g * 0.2, cy + g * 0.85), fill=bg)
    elif kind == "beacon":
        # A buoy: float, antenna with a light, a wave below.
        d.line((cx, cy - g * 0.85, cx, cy - g * 0.1), fill=WHITE, width=lw)
        d.ellipse((cx - g * 0.22, cy - g * 1.1, cx + g * 0.22, cy - g * 0.66), fill=WHITE)
        d.polygon([(cx - g * 0.6, cy - g * 0.15), (cx + g * 0.6, cy - g * 0.15),
                   (cx + g * 0.38, cy + g * 0.5), (cx - g * 0.38, cy + g * 0.5)], fill=WHITE)
        d.line([(cx - g, cy + g * 0.9), (cx - g * 0.5, cy + g * 0.7), (cx, cy + g * 0.9),
                (cx + g * 0.5, cy + g * 0.7), (cx + g, cy + g * 0.9)], fill=WHITE, width=lw, joint="curve")
    elif kind == "signal":
        # A transmitter: a dot with radio waves on both sides.
        d.ellipse((cx - g * 0.22, cy - g * 0.22, cx + g * 0.22, cy + g * 0.22), fill=WHITE)
        for r in (0.6, 1.0):
            box = (cx - g * r, cy - g * r, cx + g * r, cy + g * r)
            d.arc(box, -45, 45, fill=WHITE, width=lw)
            d.arc(box, 135, 225, fill=WHITE, width=lw)


def make_pin(color, glyph):
    w, h = PIN_W * SS, PIN_H * SS
    rgb = hex_rgb(color)
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    cx, cy, r = w / 2, w / 2, w / 2 - 3 * SS
    outline = tuple(int(c * 0.45) for c in rgb) + (255,)
    for rr, fill in ((r + 2.5 * SS, outline), (r, rgb + (255,))):
        d.ellipse((cx - rr, cy - rr, cx + rr, cy + rr), fill=fill)
        d.polygon([(cx - rr * 0.62, cy + rr * 0.78), (cx + rr * 0.62, cy + rr * 0.78),
                   (cx, h - 1 - (r + 2.5 * SS - rr) * 1.6)], fill=fill)
    draw_glyph(d, glyph, cx, cy, r * 0.56, rgb + (255,))
    return img.resize((PIN_W, PIN_H), Image.LANCZOS)


def draw_badge(d, cx, cy, r, rgb):
    """Round signal badge: dark outline, a ring in the category colour and a dark inside."""
    outline = tuple(int(c * 0.45) for c in rgb) + (255,)
    for rr, fill in ((r, outline), (r - 2 * SS, rgb + (255,)), (r - 7 * SS, BADGE_INSIDE)):
        d.ellipse((cx - rr, cy - rr, cx + rr, cy + rr), fill=fill)


def make_badge(color):
    """Map badge of a signal category, without a glyph: the game's icon is drawn on top."""
    s = BADGE * SS
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    draw_badge(ImageDraw.Draw(img), s / 2, s / 2, s / 2 - SS, hex_rgb(color))
    return img.resize((BADGE, BADGE), Image.LANCZOS)


def make_badge_glyph(glyph):
    """The category glyph alone, white on transparent: drawn on the badge when the game has no icon."""
    s = BADGE * SS
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    draw_glyph(ImageDraw.Draw(img), glyph, s / 2, s / 2, s * BADGE_ICON * 0.5, (0, 0, 0, 0))
    return img.resize((BADGE, BADGE), Image.LANCZOS)


def make_badge_icon(color, glyph):
    """Legend icon of a signal category: the badge with its glyph, centred in a pin-sized image."""
    w, h = PIN_W * SS, PIN_H * SS
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    r = w / 2 - SS
    draw_badge(d, w / 2, h / 2, r, hex_rgb(color))
    draw_glyph(d, glyph, w / 2, h / 2, r * 0.5, BADGE_INSIDE)
    return img.resize((PIN_W, PIN_H), Image.LANCZOS)


def make_arrow():
    s = 64 * SS
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    c = s / 2
    pts = [(c + s * 0.44, c), (c - s * 0.36, c - s * 0.34), (c - s * 0.16, c), (c - s * 0.36, c + s * 0.34)]
    d.polygon(pts, fill=(20, 20, 20, 255))
    inner = [(c + (x - c) * 0.8, c + (y - c) * 0.8) for x, y in pts]
    d.polygon(inner, fill=WHITE)
    return img.resize((64, 64), Image.LANCZOS)


def make_font(out_dir):
    """Renders CHARSET glyph by glyph. Returns the font table for catalog.lua (display units)."""
    f = font(FONT_SIZE, "SemiBold")
    stroke, pad = 2 * TEXT_SCALE, TEXT_SCALE
    ascent, descent = f.getmetrics()
    height = ascent + descent + 2 * (stroke + pad)
    ox = stroke + pad
    glyphs = []
    for ch in CHARSET:
        advance = f.getlength(ch)
        cp = ord(ch)
        if ch.isspace():
            glyphs.append([cp, round(advance / TEXT_SCALE, 2), 0, 0])
            continue
        right = max(advance, f.getbbox(ch)[2])
        width = int(math.ceil(right)) + 2 * ox
        img = Image.new("RGBA", (width, height), (0, 0, 0, 0))
        ImageDraw.Draw(img).text((ox, ox), ch, font=f, fill=(255, 255, 255, 255),
                                 stroke_width=stroke, stroke_fill=(4, 12, 20, 210))
        img.save(os.path.join(out_dir, f"{cp}.png"))
        glyphs.append([cp, round(advance / TEXT_SCALE, 2), round(width / TEXT_SCALE, 2), round(ox / TEXT_SCALE, 2)])
    return {"size": FONT_SIZE, "height": round(height / TEXT_SCALE, 2), "path": "assets/font/", "glyphs": glyphs}


def localized_label(lang, key, text, english, render):
    """Renders text into assets/labels/<lang>/<key>.png; reuses the English file when the text is the same."""
    if lang != BASE and text == english:
        lang = BASE
    rel = f"assets/labels/{lang}/{key}.png"
    path = os.path.join(SCRIPTS, rel)
    if not os.path.exists(path):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        img, w, h = render(text)
        img.save(path)
    else:
        w, h = Image.open(path).size
        w, h = round(w / TEXT_SCALE), round(h / TEXT_SCALE)
    return {"path": rel, "w": w, "h": h}


def main():
    shutil.rmtree(OUT, ignore_errors=True)
    for sub in ("icons", "signals", "labels", "font"):
        os.makedirs(os.path.join(OUT, sub))

    Image.new("RGBA", (4, 4), WHITE).save(os.path.join(OUT, "pixel.png"))
    make_arrow().save(os.path.join(OUT, "player.png"))

    def group_text(text):
        return render_text(text.upper(), 11, "Bold", color=(120, 190, 215, 255), outline=False)

    def category_text(text):
        return render_text(text, 14, "SemiBold", outline=False)

    langs = languages()
    translators = {lang: Translator(lang) for lang in langs}

    groups = []
    for key, title in GROUPS:
        labels = {lang: localized_label(lang, f"group_{key}", tr.group(key, title), title, group_text)
                  for lang, tr in translators.items()}
        groups.append({"key": key, "title": title, "labels": labels})

    categories = []
    for key, title, group, color, glyph, default, _sources in CATEGORIES:
        labels = {lang: localized_label(lang, f"cat_{key}", tr.category(key, title), title, category_text)
                  for lang, tr in translators.items()}
        entry = {"key": key, "title": title, "group": group, "default": default,
                 "icon": f"assets/icons/{key}.png", "labels": labels}
        if group == SIGNAL_GROUP:
            make_badge_icon(color, glyph).save(os.path.join(OUT, "icons", f"{key}.png"))
            make_badge(color).save(os.path.join(OUT, "signals", f"{key}.png"))
            make_badge_glyph(glyph).save(os.path.join(OUT, "signals", f"{key}_glyph.png"))
            entry.update(badge=f"assets/signals/{key}.png", glyph=f"assets/signals/{key}_glyph.png")
        else:
            make_pin(color, glyph).save(os.path.join(OUT, "icons", f"{key}.png"))
        categories.append(entry)

    font_table = make_font(os.path.join(OUT, "font"))
    strings = {lang: tr.ui_table() for lang, tr in translators.items()}
    for tr in translators.values():
        tr.report("assets")

    write_lua(os.path.join(OUT, "catalog.lua"),
              {"pinWidth": PIN_W, "pinHeight": PIN_H, "badgeIcon": BADGE_ICON, "languages": langs, "groups": groups,
               "categories": categories, "strings": strings, "font": font_table},
              "Category catalog (tools/build_assets.py).")
    print(f"assets: {len(categories)} categories, {len(groups)} groups, "
          f"{len(font_table['glyphs'])} glyphs, languages {', '.join(langs)} -> {OUT}")


if __name__ == "__main__":
    main()
