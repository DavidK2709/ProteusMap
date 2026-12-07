import os
import textwrap

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPTS = os.path.join(ROOT, "Scripts")
FONT_PATH = os.path.join(ROOT, "tools", "fonts", "Inter.ttf")

# Text is rendered at 2x and drawn at half size in-game so it stays sharp at high DPI scales.
TEXT_SCALE = 2


def font(size, weight="SemiBold"):
    f = ImageFont.truetype(FONT_PATH, size * TEXT_SCALE)
    try:
        f.set_variation_by_name(weight)
    except (OSError, ValueError):
        pass
    return f


def render_text(text, size, weight="SemiBold", color=(240, 244, 248, 255), outline=True):
    """Single-line label with a soft dark outline. Returns (image, display_w, display_h)."""
    f = font(size, weight)
    stroke = 2 * TEXT_SCALE if outline else 0
    left, top, right, bottom = f.getbbox(text, stroke_width=stroke)
    pad = TEXT_SCALE
    img = Image.new("RGBA", (right - left + 2 * pad, bottom - top + 2 * pad), (0, 0, 0, 0))
    ImageDraw.Draw(img).text((pad - left, pad - top), text, font=f, fill=color,
                             stroke_width=stroke, stroke_fill=(4, 12, 20, 200))
    return img, round(img.width / TEXT_SCALE), round(img.height / TEXT_SCALE)


def render_tooltip(title, subtitle, body, max_chars=46, max_lines=7):
    """Panel with title, category line and wrapped body text. Returns (image, display_w, display_h)."""
    s = TEXT_SCALE
    f_title, f_sub, f_body = font(15, "Bold"), font(11, "Medium"), font(12, "Regular")
    lines = []
    for paragraph in (body or "").split("\n"):
        lines.extend(textwrap.wrap(paragraph, max_chars) or ([""] if lines else []))
    while lines and not lines[-1]:
        lines.pop()
    if len(lines) > max_lines:
        lines = lines[:max_lines]
        while lines and not lines[-1]:
            lines.pop()
        lines[-1] = lines[-1].rstrip(" .,;-") + " …"

    rows = [(title, f_title, (255, 255, 255, 255)), (subtitle, f_sub, (150, 205, 225, 255))]
    rows += [(line, f_body, (215, 222, 228, 255)) for line in lines]
    pad, gap = 10 * s, 3 * s
    heights = [f.getbbox("Ag")[3] for _, f, _ in rows]
    width = max(int(f.getlength(t)) for t, f, _ in rows) + 2 * pad
    height = sum(heights) + gap * (len(rows) - 1) + 2 * pad + (4 * s if lines else 0)
    img = Image.new("RGBA", (width, height), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle((0, 0, width - 1, height - 1), radius=6 * s, fill=(8, 20, 30, 235),
                        outline=(90, 170, 200, 255), width=s)
    y = pad
    for i, ((text, f, color), h) in enumerate(zip(rows, heights)):
        if i == 2:
            y += 4 * s
        d.text((pad, y), text, font=f, fill=color)
        y += h + gap
    return img, round(width / s), round(height / s)


def to_lua(value, indent=0):
    pad = "    " * indent
    if isinstance(value, dict):
        items = [f"{pad}    {k} = {to_lua(v, indent + 1)}," for k, v in value.items()]
        return "{\n" + "\n".join(items) + f"\n{pad}}}"
    if isinstance(value, (list, tuple)):
        if all(not isinstance(v, (dict, list, tuple)) for v in value):
            return "{ " + ", ".join(to_lua(v) for v in value) + " }"
        items = [f"{pad}    {to_lua(v, indent + 1)}," for v in value]
        return "{\n" + "\n".join(items) + f"\n{pad}}}"
    if isinstance(value, bool):
        return "true" if value else "false"
    if value is None:
        return "nil"
    if isinstance(value, float):
        return repr(round(value, 2))
    if isinstance(value, int):
        return str(value)
    s = str(value).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")
    return f'"{s}"'


def write_lua(path, value, header):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(f"-- {header}\n-- Generated file, do not edit.\nreturn {to_lua(value)}\n")
