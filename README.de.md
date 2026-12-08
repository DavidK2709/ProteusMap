# ProteusMap

*[English](README.md)*

Eine Minimap und Weltkarte für **Subnautica 2** als [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS)-Lua-Mod.
Die Karte und ihre 164 Marker stammen aus dem [Subnautica-2-Wiki](https://wiki.subnautica.com/sn2/Proteus_Map).

![Kartenvorschau mit allen Kategorien](docs/preview_de.jpg)

*Vorschau aus den Daten der Mod gerendert (kein Screenshot aus dem Spiel).*

## Funktionen

- **Minimap** in einer Bildschirmecke, die dir folgt, mit Markern und Blickrichtungspfeil.
- **Weltkarte** (`M`) mit Zoom, Verschieben per Maus, Biomnamen und Tooltips zu jedem Marker.
- **Legende** mit 15 Kategorien in 8 Gruppen. Ein Klick auf eine Zeile blendet die Kategorie ein oder aus, ein Klick auf die Gruppenüberschrift die ganze Gruppe.
- **Mitspieler** im Mehrspielermodus als farbige Pfeile mit Namen. Die Mod muss nur bei dir installiert sein.
- **Deutsch und Englisch**, passend zur Spielsprache (oder fest in `config.lua`).
- Kategorien, Minimap-Zoom und -Sichtbarkeit werden gespeichert.
- Das Spiel pausiert, solange die Weltkarte offen ist (standardmäßig nur im Einzelspieler). Die Maus ist sofort frei und dreht den Taucher nicht mehr.

| Gruppe | Kategorien |
|---|---|
| Orte | Rettungskapsel, Basen & Lager (12), Interessante Orte (13), Wracks (24) |
| Bio-Mods | Biohacking-Kammern (7), Bloom-Knoten (5), Engelskämme (4) |
| Hintergrund | Blackboxen (33), Crew-Glyphen (24) |
| Baupläne | Rezept-Datenkarten (28), Scannerstation (5) |
| Ressourcen | Conduit-Kristalle (5) |
| Fauna | Leviathane (3) |
| Karte | Biomnamen (17) |
| Mehrspieler | Mitspieler |

## Voraussetzungen

- Subnautica 2 (Steam, Early Access)
- UE4SS für Subnautica 2

## Installation

1. UE4SS für Subnautica 2 installieren.
2. Den Ordner `ProteusMap` (der Ordner mit `enabled.txt` und `Scripts/`) nach
   `Subnautica2/Binaries/Win64/ue4ss/Mods/` kopieren.
3. Spiel starten. Die UE4SS-Konsole zeigt `[ProteusMap][Info] loaded`.

Wenn du den Quellcode auf GitHub per **Download ZIP** lädst, benenne den entpackten Ordner in `ProteusMap` um.

Deaktiviere andere Karten-Mods, sonst liegen zwei Karten auf dem Bildschirm.

## Steuerung

| Taste | Aktion |
|---|---|
| `M` | Weltkarte öffnen / schließen |
| `H` | Minimap ein- / ausblenden |
| Mausrad | Weltkarte zum Mauszeiger hin zoomen |
| `+` / `-` (auch auf dem Ziffernblock) | Aktive Karte zoomen |
| Linke Maustaste halten + ziehen | Weltkarte verschieben |
| Pfeiltasten | Weltkarte verschieben |
| `C` | Weltkarte auf dich zentrieren |
| Linksklick | Kategorie in der Legende umschalten |
| `Esc` | Weltkarte schließen |

Alle Tasten lassen sich in `Scripts/config.lua` ändern. Solange ein Spielmenü, das Pausemenü oder ein Textfeld (z. B. Spind umbenennen) offen ist, tun die Kartentasten nichts (`IgnoreKeysInMenus`).

## Einstellungen

`Scripts/config.lua` enthält Tasten, Sprache, Ecke und Größe der Minimap, Zoomgrenzen, Markergrößen, Farben, Pause, Eingabeverhalten, Mitspieler und die Aktualisierungsrate.
Nach einer Änderung das Spiel neu starten.

Deine Auswahl im Spiel steht in `%LOCALAPPDATA%\Subnautica2\Saved\ProteusMap.cfg`. Datei löschen, um zu den Standardwerten zurückzukehren.

## Mehrspieler

Mitspieler kommen aus der Spielerliste des Spiels und den Positionen ihrer Taucher. Das Spiel schickt die Position eines Tauchers nur, solange er sich in einer gewissen Entfernung zu dir befindet. Weiter weg bleibt der Pfeil blass an der letzten bekannten Position stehen, mit „(zuletzt gesehen)“ hinter dem Namen.
Subnautica 2 startet auch im Einzelspieler eine Sitzung; die Mod wertet sie erst als Mehrspieler, wenn ein weiterer Spieler darin ist.
Im Mehrspielermodus läuft das Spiel weiter, während die Weltkarte offen ist. Klicks und Tasten gehen dann nur an die Karte. Bei offener Karte zoomt das Mausrad nur noch und wechselt nicht mehr den Hotbar-Platz (`LargeMap.MouseWheelZoom`).

## Sprache

`Language = "auto"` folgt der Spielsprache. Unterstützt werden Deutsch und Englisch; andere Sprachen fallen auf Englisch zurück.
Biome und beschreibende Ortsnamen sind übersetzt (Untiefen, Hochebenen, Wurzelschlucht, Spinnenkuppel, …), soweit möglich nach den deutschen Kartenbeschriftungen der Fan-Wiki subnautica2-wiki.com. Eigennamen wie Camp One oder Stairway to Heaven bleiben englisch. Die offiziellen Spielnamen können abweichen. Du kannst sie in `tools/i18n/de.json` ändern und die Daten neu bauen (siehe [README.md](README.md#translations)).

## Mitwirkende und Lizenzen

- **Code, Build-Tools und `Scripts/assets/`:** [MIT](LICENSE)
- **Kartenbild und Markerdaten (`Scripts/data/`):** Mitwirkende des Subnautica-2-Wikis, [CC BY-NC-SA 3.0](https://creativecommons.org/licenses/by-nc-sa/3.0/). Siehe [Scripts/data/LICENSE.md](Scripts/data/LICENSE.md). Die Daten dürfen nicht kommerziell genutzt werden. Die deutschen Texte sind eine Bearbeitung dieser Daten unter derselben Lizenz.
- **Schrift Inter (`tools/fonts/`):** beim Bauen verwendet, [SIL Open Font License 1.1](tools/fonts/OFL.txt)

Subnautica 2 ist © Unknown Worlds Entertainment. Dieses Projekt steht in keiner Verbindung zu Unknown Worlds oder dem Subnautica-2-Wiki.
