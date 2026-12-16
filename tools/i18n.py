"""Translations for the pre-rendered texts and the in-game UI strings.

English is the source language and lives in the code and the wiki data. Every other language is
one JSON file in tools/i18n/<code>.json:

  groups      legend group key   -> title
  categories  category key       -> title
  ui          UI string key      -> text (see UI below; %d / %s placeholders as in English)
  texts       English text       -> translation, for marker titles, biome names and body lines

Body texts are translated line by line, so a line that repeats across markers is translated once.
Lines without words (coordinates, depths) and signature lines ("-Mantis") are kept as they are.
Anything missing falls back to English and is listed in tools/i18n/<code>.missing.txt.
"""
import json
import os
import re

I18N_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "i18n")
BASE = "en"

# In-game strings drawn with the bitmap font at runtime.
UI = {
    "player_stale": "%s (last seen)",
    "clock_day": "Day %d",
}

_WORD = re.compile(r"[A-Za-z]{2}")
_SIGNATURE = re.compile(r"^[-–—]\s?[\w .]{1,24}$")


def languages():
    """Base language first, then every translation file in tools/i18n."""
    extra = sorted(f[:-5] for f in os.listdir(I18N_DIR) if f.endswith(".json")) if os.path.isdir(I18N_DIR) else []
    return [BASE] + [lang for lang in extra if lang != BASE]


class Translator:
    def __init__(self, lang):
        self.lang = lang
        data = {}
        if lang != BASE:
            with open(os.path.join(I18N_DIR, f"{lang}.json"), encoding="utf-8") as fh:
                data = json.load(fh)
        self.groups = data.get("groups", {})
        self.categories = data.get("categories", {})
        self.ui_strings = data.get("ui", {})
        self.texts = {k.strip(): v for k, v in data.get("texts", {}).items()}
        self.missing = set()

    def _lookup(self, table, key, english, label):
        if self.lang == BASE:
            return english
        if key in table:
            return table[key]
        self.missing.add(f"{label}: {key}")
        return english

    def group(self, key, english):
        return self._lookup(self.groups, key, english, "group")

    def category(self, key, english):
        return self._lookup(self.categories, key, english, "category")

    def ui(self, key):
        return self._lookup(self.ui_strings, key, UI[key], "ui")

    def line(self, line):
        text = line.strip()
        if self.lang == BASE or not text or not _WORD.search(text) or _SIGNATURE.match(text):
            return line
        if text in self.texts:
            return self.texts[text]
        self.missing.add(f"text: {text}")
        return line

    def text(self, text):
        return "\n".join(self.line(line) for line in (text or "").split("\n"))

    def ui_table(self):
        return {key: self.ui(key) for key in UI}

    def report(self, tool):
        """Writes (or removes) tools/i18n/<lang>.missing.txt for this tool's strings."""
        if self.lang == BASE:
            return
        path = os.path.join(I18N_DIR, f"{self.lang}.missing.{tool}.txt")
        if self.missing:
            with open(path, "w", encoding="utf-8", newline="\n") as fh:
                fh.write("\n".join(sorted(self.missing)) + "\n")
            print(f"  {self.lang}: {len(self.missing)} untranslated strings -> {os.path.relpath(path)}")
        elif os.path.exists(path):
            os.remove(path)
