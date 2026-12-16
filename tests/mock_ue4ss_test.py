"""Runs the ProteusMap Lua code against a mocked UE4SS API and checks the main flows.

usage: python tests/mock_ue4ss_test.py [path/to/Scripts]     (HDEBUG=1 for verbose logs)
"""
import os
import sys
import tempfile

from lupa import LuaRuntime

SCRIPTS = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Scripts")
lua = LuaRuntime(unpack_returned_tuples=True)
T = lua.table_from
log_lines = []


class Obj:
    """Generic UObject: every unknown method is a recorded no-op returning None.

    lupa does not always drop the duplicated self of an obj:Method(...) call, so every mock
    method takes its real arguments from the end of *args."""
    _all = []

    def __init__(self, kind, **props):
        self.kind = kind
        self.props = props
        self.calls = []
        self.texture = None
        self.slot = None
        self.children = []
        self.valid_flag = True
        Obj._all.append(self)

    def IsValid(self, *_):
        return self.valid_flag

    def GetAddress(self, *_):
        return id(self)

    def __getitem__(self, name):
        return getattr(self, name)

    def __setitem__(self, name, value):
        if name in self.props:
            self.props[name] = value
        else:
            setattr(self, name, value)

    def GetFullName(self, *_):
        return self.props.get("fullname", "Obj " + self.kind)

    def __getattr__(self, name):
        if name in ("props", "kind", "calls"):
            raise AttributeError(name)
        if name in self.props:
            return self.props[name]

        # Keep generated methods alive: lupa maps Python objects by identity, and a freed
        # temporary can hand its address to an unrelated object.
        def method(*args):
            if args and args[0] is self:
                args = args[1:]
            self.calls.append((name, args))
            return None
        self.__dict__[name] = method
        return method


class Slot(Obj):
    def __init__(self, widget):
        super().__init__("Slot")
        self.widget = widget
        self.pos = (0, 0)
        self.size = (0, 0)

    def SetPosition(self, *args):
        v = args[-1]
        self.pos = (v["X"], v["Y"])

    def SetSize(self, *args):
        v = args[-1]
        self.size = (v["X"], v["Y"])


class Widget(Obj):
    def __init__(self, cls):
        super().__init__(cls)
        self.visibility = None
        self.translation = (0, 0)
        self.angle = 0

    def AddChildToCanvas(self, *args):
        child = args[-1]
        if self.kind != "CanvasPanel":
            return None
        child.slot = Slot(child)
        self.children.append(child)
        return child.slot

    def SetBrushFromTexture(self, *args):
        self.texture = args[-2]

    def SetVisibility(self, *args):
        self.visibility = args[-1]
        self.__dict__.setdefault("vis_history", []).append(args[-1])

    # CheckBox (legend rows): Slate flips the state on every click
    def IsChecked(self, *_):
        return self.__dict__.get("checked", False)

    def SetIsChecked(self, *args):
        self.checked = args[-1]

    def click(self):
        self.checked = not self.IsChecked()

    def SetRenderTranslation(self, *args):
        v = args[-1]
        self.translation = (v["X"], v["Y"])

    def SetRenderTransformAngle(self, *args):
        self.angle = args[-1]

    def RemoveFromParent(self, *_):
        self.valid_flag = False

    # ScrollBox > Button (the mouse catcher)
    def AddChild(self, *args):
        child = args[-1]
        if self.kind not in ("ScrollBox", "Button"):
            return None
        child.slot = Slot(child)
        self.children.append(child)
        return child.slot

    def GetScrollOffset(self, *_):
        return self.__dict__.get("scroll", 0.0)

    def SetScrollOffset(self, *args):
        self.scroll = args[-1]

    def IsPressed(self, *_):
        return self.__dict__.get("pressed", False)


class Texture(Obj):
    def __init__(self, path):
        super().__init__("Texture2D")
        self.path = path


world = Obj("World", fullname="World /Game/Maps/L_Main.L_Main")
# No GetNetMode: UWorld::GetNetMode is no UFunction, UE4SS cannot call it.
pawn = Obj("Pawn")
pawn.K2_GetActorLocation = lambda *_: T({"X": -337186.0, "Y": 433401.0, "Z": 0.0})
controller = Obj("PlayerController", Pawn=pawn, bShowMouseCursor=False)
controller.GetWorld = lambda *_: world
controller.GetControlRotation = lambda *_: T({"Pitch": 0, "Yaw": 45.0, "Roll": 0})
wheel = {"key": None}         # "MouseScrollUp" / "MouseScrollDown" for one frame
controller.WasInputKeyJustPressed = lambda *args: args[-1]["KeyName"] == wheel["key"]
layers = Widget("CanvasPanel")
main_screen = Obj("WBP_MainScreen_C", WidgetTree=Obj("WidgetTree"), Layers=layers)
main_screen.IsInViewport = lambda *_: True


class Elem(Obj):
    """TArray element wrapper: UE4SS hands ForEach callbacks an element with :get()."""
    def __init__(self, value):
        super().__init__("Elem")
        self.value = value

    def get(self, *_):
        return self.value


class TArray(Obj):
    def __init__(self, items):
        super().__init__("TArray")
        self.elems = [Elem(item) for item in items]   # kept alive, see Obj.__getattr__

    def ForEach(self, *args):
        fn = args[-1]
        for i, elem in enumerate(self.elems, 1):
            fn(i, elem)

    def GetArrayNum(self, *_):
        return len(self.elems)

    def __getitem__(self, key):
        if isinstance(key, int):
            return self.elems[key - 1].value   # UE4SS arrays start at 1
        return super().__getitem__(key)


own_state = Obj("PlayerState", PawnPrivate=pawn)
own_state.GetPlayerName = lambda *_: "Me"
controller.props["PlayerState"] = own_state
other_pawn = Obj("Pawn")
other_pawn.K2_GetActorLocation = lambda *_: T({"X": -327186.0, "Y": 433401.0, "Z": 0.0})
other_pawn.K2_GetActorRotation = lambda *_: T({"Pitch": 0, "Yaw": 90.0, "Roll": 0})
other_state = Obj("PlayerState", PawnPrivate=other_pawn)
other_state.GetPlayerName = lambda *_: "Buddy"
game_state = Obj("GameState", PlayerArray=TArray([own_state]))   # Buddy joins later
world.props["GameState"] = game_state
language = {"value": "de-DE"}

mouse = {"x": 10.0, "y": 10.0}
paused = {"value": False}
missing_textures = []


imports = {}


class RenderLib(Obj):
    def ImportFileAsTexture2D(self, *args):
        path = args[-1]
        key = os.path.basename(path)
        imports[key] = imports.get(key, 0) + 1
        if not os.path.exists(path):
            missing_textures.append(path)
            return None
        return Texture(path)


class LayoutLib(Obj):
    def GetViewportSize(self, *_):
        return T({"X": 2560.0, "Y": 1440.0})

    def GetViewportScale(self, *_):
        return 1.3333

    def GetMousePositionOnViewport(self, *_):
        return T({"X": mouse["x"], "Y": mouse["y"]})


class IntlLib(Obj):
    def GetCurrentLanguage(self, *_):
        return language["value"]


input_mode = {"value": None}


class WidgetLib(Obj):
    def SetInputMode_GameAndUIEx(self, *args):
        input_mode["value"] = "GameAndUI"

    def SetInputMode_UIOnlyEx(self, *args):
        input_mode["value"] = "UIOnly"

    def SetInputMode_GameOnly(self, *args):
        input_mode["value"] = "GameOnly"


class Statics(Obj):
    def SetGamePaused(self, *args):
        paused["value"] = args[-1]
        return True

    def IsGamePaused(self, *_):
        return paused["value"]


standalone = {"value": False}   # Subnautica 2 runs a listen server even alone


class SystemLib(Obj):
    def IsStandalone(self, *_):
        return standalone["value"]


game_clock = {"day": 72, "hour": 1, "minute": 18, "readable": True}


class ClockLib(Obj):
    """UWETimeOfDayStatics: GetTimeOfDay returns an FHourMinute struct."""
    def GetDayNumber(self, *_):
        return game_clock["day"] if game_clock["readable"] else None

    def GetTimeOfDay(self, *_):
        return T({"Hour": game_clock["hour"], "Minute": game_clock["minute"]}) if game_clock["readable"] else None


libs = {
    "/Script/UWETimeOfDay.Default__UWETimeOfDayStatics": ClockLib("ClockLib"),
    "/Script/Engine.Default__KismetRenderingLibrary": RenderLib("RenderLib"),
    "/Script/UMG.Default__WidgetLayoutLibrary": LayoutLib("LayoutLib"),
    "/Script/Engine.Default__GameplayStatics": Statics("Statics"),
    "/Script/Engine.Default__KismetInternationalizationLibrary": IntlLib("IntlLib"),
    "/Script/UMG.Default__WidgetBlueprintLibrary": WidgetLib("WidgetLib"),
    "/Script/Engine.Default__KismetSystemLibrary": SystemLib("SystemLib"),
}


find_counts = {}


def static_find(*args):
    path = args[-1]
    if path in libs:
        find_counts[path] = find_counts.get(path, 0) + 1
        return libs[path]
    if path.startswith("/Script/UMG."):
        return Obj("Class", name=path.split(".")[-1])
    return None


def construct(*args):
    return Widget(args[-2].props["name"])


binds = {}
hooks = {}
loops = []

g = lua.globals()
g.StaticFindObject = static_find
g.StaticConstructObject = construct
g.FindFirstOf = lambda name: main_screen if name == "WBP_MainScreen_C" else None
screens = {"WBP_MainScreen_C": [main_screen]}
g.FindAllOf = lambda name: lua.table_from(screens[name]) if name in screens else None
def register_key(key, a, b=None):
    mods = tuple(a.values()) if b is not None else ()
    binds[(key,) + mods] = b or a


g.RegisterKeyBind = register_key
g.RegisterHook = lambda name, fn: hooks.__setitem__(name, fn)
g.RegisterLoadMapPostHook = lambda fn: hooks.__setitem__("LoadMap", fn)
async_loops = []
g.LoopAsync = lambda ms, fn: async_loops.append(fn)
g.LoopInGameThreadWithDelay = lambda ms, fn: loops.append(fn) or 1
g.ExecuteInGameThread = lambda fn: fn()
g.FName = lambda name: name
g.pylog = lambda s: log_lines.append(s)
state_dir = tempfile.mkdtemp()
os.makedirs(os.path.join(state_dir, "Subnautica2", "Saved"))
# lupa's collection of Python object wrappers can, with many short-lived calls, dispatch a method
# call to the wrong Python object (seen with lupa 2.8 on Python 3.14). The run is short, so the
# Lua GC simply stays off; UE4SS itself is not affected.
lua.execute(f"""
    collectgarbage("stop")
    print = function(s) pylog(s) end
    local realGetenv = os.getenv
    os.getenv = function(k) if k == "LOCALAPPDATA" then return [[{state_dir}]] end return realGetenv(k) end
    Key = setmetatable({{}}, {{ __index = function(_, k) return k end }})
    ModifierKey = {{ SHIFT = "SHIFT", CONTROL = "CONTROL", ALT = "ALT" }}
""")
controller_lookups = {"count": 0}


def get_player_controller():
    controller_lookups["count"] += 1
    return controller


uehelpers = T({"GetWorld": lambda: world, "GetPlayerController": get_player_controller})
g._UEH = uehelpers
lua.execute("package.preload.UEHelpers = function() return _UEH end")

# The shipped config has the developer probe off; the tests bind it to Ctrl+F9.
lua.execute(f'''
    local config = dofile([[{os.path.join(SCRIPTS, "config.lua")}]])
    shipped_probe_key = config.Keys.Probe.Key
    config.Keys.Probe = {{ Key = "F9", Modifiers = {{ "CONTROL" }} }}
    package.loaded.config = config
''')
lua.execute(f'dofile([[{os.path.join(SCRIPTS, "main.lua")}]])')


def tick(n=1):
    for _ in range(n):
        for fn in loops:
            fn()


def press(key, *mods):
    binds[(key,) + mods]()


def wheel_catcher():
    return next((o for o in canvas.children if o.kind == "ScrollBox"), None)


def scroll(notches):
    """Turns the mouse wheel over the wheel catcher (positive = up), like Slate's ScrollBox would."""
    box = wheel_catcher()
    box.scroll = box.GetScrollOffset() - 32.0 * notches


def last_call(obj, name):
    calls = [args for n, args in obj.calls if n == name]
    return calls[-1] if calls else None


def keeper_images():
    """Images in the texture keeper (a hidden panel attached with z-order -1) only hold textures."""
    keepers = [o for o in Obj._all if isinstance(o, Widget) and o.kind == "CanvasPanel" and o.slot
               and ("SetZOrder", (-1,)) in o.slot.calls]
    return {id(c) for k in keepers for c in k.children}


def widgets_with_texture(fragment):
    kept = keeper_images()
    return [o for o in Obj._all if isinstance(o, Widget) and o.texture is not None and id(o) not in kept
            and fragment in o.texture.path.replace("\\", "/")]


def screen_pos_of(widget):
    """Absolute position: walk canvas slots plus render translation of parents."""
    x, y = widget.slot.pos
    x, y = x + widget.translation[0], y + widget.translation[1]
    parent = next((p for p in Obj._all if isinstance(p, Widget) and widget in p.children), None)
    while parent is not None and parent is not layers:
        px, py = parent.slot.pos if parent.slot else (0, 0)
        tx, ty = parent.translation
        x, y = x + px + tx, y + py + ty
        widget = parent
        parent = next((p for p in Obj._all if isinstance(p, Widget) and widget in p.children), None)
    return x, y


def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond:
        check.failed = True


check.failed = False

if os.environ.get("HDEBUG"):
    lua.execute(f'package.loaded["proteus.util"].init([[{SCRIPTS}]], "Verbose")')
world.props["fullname"] = "World /Game/Maps/MainMenu.MainMenu"
tick(100)
waiting = [l for l in log_lines if "waiting for the game world" in l]
check(len(waiting) == 1 and "MainMenu" in waiting[0] and not layers.children,
      f"outside the game world: no overlay, the wait is logged once ({len(waiting)})")
world.props["fullname"] = "World /Game/Maps/L_Main.L_Main"
tick(40)
if os.environ.get("HDEBUG"):
    print("\n".join(log_lines[-30:]))
canvas = layers.children[0] if layers.children else None
check(len(loops) == 1 and not async_loops, "update loop runs on the game thread (no LoopAsync)")
check(canvas is not None and canvas.visibility == 4, "overlay attached and shown, children hit-testable")
mini = canvas.children[2]  # dim, frame, viewport
check(mini.slot.size == (280, 280), f"minimap size {mini.slot.size}")
sw = 2560 / 1.3333
check(abs(mini.slot.pos[0] - (sw - 280 - 24)) < 0.1 and mini.slot.pos[1] == 24, f"minimap top-right {mini.slot.pos}")
player = widgets_with_texture("assets/player.png")[0]
px, py = screen_pos_of(player)
check(abs(px + 8 - (mini.slot.pos[0] + 140)) < 1 and abs(py + 8 - (mini.slot.pos[1] + 140)) < 1,
      f"player centred on minimap ({px + 8:.1f},{py + 8:.1f})")
check(player.angle == 45.0, "player arrow rotated to camera yaw")

# --- location line below the minimap: "Region · Biome" from the wiki outlines
catalog_data = lua.eval('package.loaded["proteus.catalog"]')
map_info = catalog_data.map


def location_label():
    """The runtime text label of the location line (a CanvasPanel at z-order 15)."""
    return next((o for o in canvas.children if o.kind == "CanvasPanel" and o.slot
                 and ("SetZOrder", (15,)) in o.slot.calls), None)


def clock_label():
    """The runtime text label of the day and time line (z-order 16)."""
    return next((o for o in canvas.children if o.kind == "CanvasPanel" and o.slot
                 and ("SetZOrder", (16,)) in o.slot.calls), None)


def label_text(label):
    glyphs = [c for c in label.children if c.visibility == 3 and c.texture]
    glyphs.sort(key=lambda c: c.slot.pos[0])
    return "".join(chr(int(os.path.basename(c.texture.path)[:-4])) for c in glyphs).replace("  ", " ")


def stand_on(biome_name):
    """Moves the player onto a biome's label point (inside its outline)."""
    biome = next(b for b in catalog_data.biomes.values() if b.name == biome_name)
    x = biome.x * map_info.unitsPerPixel + map_info.originX
    y = biome.y * map_info.unitsPerPixel + map_info.originY
    pawn.K2_GetActorLocation = lambda *_: T({"X": x, "Y": y, "Z": 0.0})


start_location = pawn.K2_GetActorLocation
stand_on("Tar Flats")
tick(20)
loc = location_label()
check(loc is not None and loc.visibility == 3, "location line shown below the minimap")
loc_text = label_text(loc) if loc else ""
check("Teerdelta" in loc_text and "Teerebenen" in loc_text and "·" in loc_text,
      f"location line names region and biome in German ({loc_text!r})")
check(loc is not None and abs(loc.slot.pos[1] - (24 + 280 + 2 + 2)) < 0.5, f"location line sits under the frame {loc.slot.pos if loc else None}")
clk = clock_label()
clk_text = label_text(clk) if clk else ""
check(clk is not None and clk.visibility == 3 and "Tag72" in clk_text and "01:18" in clk_text,
      f"day and time line shown in German 24 h format ({clk_text!r})")
check(clk is not None and loc is not None and abs(clk.slot.pos[1] - (loc.slot.pos[1] + loc.slot.size[1] + 2)) < 0.5,
      f"day and time line sits under the location line ({clk.slot.pos if clk else None})")
check(any("game clock: day 72, 01:18" in l for l in log_lines), "first game clock reading logged")
game_clock["minute"] = 19
tick(20)
check("01:19" in label_text(clk), "day and time line follows the game clock")
stand_on("Root Canyon")
tick(20)
loc_text = label_text(loc) if loc else ""
check("Karakorum-Ruinen" in loc_text and "Wurzelschlucht" in loc_text, f"location line follows the player ({loc_text!r})")
outside = (50 * map_info.unitsPerPixel + map_info.originX, 50 * map_info.unitsPerPixel + map_info.originY)
pawn.K2_GetActorLocation = lambda *_: T({"X": outside[0], "Y": outside[1], "Z": 0.0})
tick(20)
check(loc is not None and loc.visibility == 2, "location line hidden outside every biome")
check(clk is not None and clk.visibility == 3 and abs(clk.slot.pos[1] - (24 + 280 + 2 + 2)) < 0.5,
      f"without a location line the day and time line moves up ({clk.slot.pos if clk else None})")
lua.execute('require("config").Minimap.ClockFormat = "12h"')
game_clock.update(hour=13, minute=5)
tick(20)
check("1:05PM" in label_text(clk), f"12 h format ({label_text(clk)!r})")
game_clock.update(hour=0)
tick(20)
check("12:05AM" in label_text(clk), f"12 h format at midnight ({label_text(clk)!r})")
lua.execute('require("config").Minimap.ClockFormat = "24h"')
game_clock["readable"] = False
tick(60)
check(clk.visibility == 2 and sum("game clock not readable" in l for l in log_lines) == 1,
      "unreadable game clock hides the line and is logged once")
game_clock["readable"] = True
tick(20)
check(clk.visibility == 2, "the clock is not polled again right away")
tick(320)
check(clk.visibility == 3 and "00:05" in label_text(clk), "the clock comes back after the retry delay")
pawn.K2_GetActorLocation = start_location
tick(20)
region_labels = widgets_with_texture("data/regions/")
check(len(region_labels) == 3 and all(r.visibility == 2 for r in region_labels),
      f"three region labels, hidden on the minimap by default ({len(region_labels)})")
respawned = Obj("Pawn")
respawned.K2_GetActorLocation = lambda *_: T({"X": -333186.0, "Y": 433401.0, "Z": 0.0})
before_shift = content_translation = layers.children[0].children[2].children[1].translation
controller.props["Pawn"] = respawned
tick(1)
check(layers.children[0].children[2].children[1].translation != before_shift, "a new pawn (respawn) is followed on the next tick")
controller.props["Pawn"] = pawn
tick(1)
lookups_before = controller_lookups["count"]
tick(30)
check(controller_lookups["count"] - lookups_before <= 30,
      f"player controller looked up at most once per tick ({controller_lookups['count'] - lookups_before} in 30)")

press("M")
tick(3)
check(paused["value"] is True and controller.props["bShowMouseCursor"] is True, "large map pauses and shows cursor")
check(input_mode["value"] == "GameAndUI", f"mouse released at once while paused ({input_mode['value']})")
check(last_call(pawn, "DisableInput") is not None and last_call(controller, "DisableInput") is not None,
      "pawn and controller input disabled (hotbar)")
check(wheel_catcher() is not None and wheel_catcher().visibility == 0, "wheel catcher active over the world map")
pixels = [o for o in canvas.children if o.texture and o.texture.path.endswith("pixel.png")]
print("    pixel widgets:", [(round(o.slot.pos[0]), round(o.slot.pos[1]), round(o.slot.size[0]), round(o.slot.size[1]), o.visibility) for o in pixels])
legend_panel = [o for o in pixels if o.visibility == 3 and 100 < o.slot.size[0] < 400 and o.slot.size[1] > 300]
check(len(legend_panel) == 1, "legend panel visible")
check(all(r.visibility == 3 for r in region_labels), "region labels shown on the world map")
check(location_label().visibility == 2 and clock_label().visibility == 2, "info lines hidden on the world map")

legend_right = legend_panel[0].slot.pos[0] + legend_panel[0].slot.size[0] if legend_panel else 0
vx, vy = mini.slot.pos
vw, vh = mini.slot.size


def hoverable(marker):
    """A shown pin on the open map, away from the legend (no tooltips there) and the map edge."""
    x, y = screen_pos_of(marker)
    return marker.visibility == 3 and x > legend_right + 30 and vx + 30 < x < vx + vw - 30 and vy + 30 < y < vy + vh - 30


pins = [m for m in widgets_with_texture("assets/icons/") if m.slot and m.slot.size[0] == 22 and hoverable(m)]
mx, my = screen_pos_of(pins[0]) if pins else (0, 0)
mouse["x"], mouse["y"] = mx + 11, my + 29 * 0.38
tick(2)
tip = [o for o in canvas.children if o.texture and "tooltips" in o.texture.path]
check(len(tip) == 1 and tip[0].visibility == 3, f"tooltip shown when hovering a pin {len(pins)} {mx},{my} {[(t.visibility, t.texture and t.texture.path) for t in tip]}")
check(len(tip) == 1 and "tooltips/de/" in tip[0].texture.path.replace("\\", "/"), "game language de picks German tooltips")
kept = [o for o in Obj._all if id(o) in keeper_images()]
check(any(o.texture and "tooltips" in o.texture.path for o in kept),
      "texture keeper holds the tooltip texture (it survives showing another tooltip)")

wreck_rows = [o for o in canvas.children if o.texture and o.texture.path.endswith("cat_wrecks.png")]
check("labels/de/" in wreck_rows[0].texture.path.replace("\\", "/"), "German legend labels")
lx, ly = wreck_rows[0].slot.pos
mouse["x"], mouse["y"] = lx + 5, ly + 5
check(not any(k[0] == "LEFT_MOUSE_BUTTON" for k in binds), "no key binding on the left mouse button")


def checkbox_at(x, y):
    """The legend checkbox whose row covers a screen point."""
    for o in canvas.children:
        if o.kind == "CheckBox" and o.slot:
            (bx, by), (bw, bh) = o.slot.pos, o.slot.size
            if bx <= x <= bx + bw and by <= y <= by + bh:
                return o
    return None


wreck_box = checkbox_at(lx + 5, ly + 5)
check(wreck_box is not None and wreck_box.visibility == 0 and wreck_box.IsChecked() is False,
      "an unchecked, clickable checkbox lies over the hidden Wrecks row")
wreck_box.click()
tick(1)
wreck_markers = [m for m in widgets_with_texture("assets/icons/wrecks.png") if m.slot and m.slot.size[0] == 22]
check(all(m.visibility == 3 for m in wreck_markers), "clicking the Wrecks row shows wreck markers")
state = open(os.path.join(state_dir, "Subnautica2", "Saved", "ProteusMap.cfg")).read()
check("category.wrecks=1" in state, "category choice persisted")
toggles_before = state
wreck_box.click(); wreck_box.click()
tick(1)
check(open(os.path.join(state_dir, "Subnautica2", "Saved", "ProteusMap.cfg")).read() == toggles_before,
      "two clicks between ticks cancel out")
region_row = next(o for o in canvas.children if o.texture and o.texture.path.endswith("cat_regions.png"))
region_box = checkbox_at(region_row.slot.pos[0] + 5, region_row.slot.pos[1] + 5)
region_box.click()
tick(1)
check(all(r.visibility == 2 for r in region_labels), "the Region Names row hides the region labels")
region_box.click()
tick(1)
check(all(r.visibility == 3 for r in region_labels), "and shows them again")

viewport = mini
content = viewport.children[1]   # water, content
map_image = widgets_with_texture("data/map.jpg")[0]


def map_point_under_mouse():
    scale = map_image.slot.size[0] / 7825
    return ((mouse["x"] - viewport.slot.pos[0] - content.translation[0]) / scale,
            (mouse["y"] - viewport.slot.pos[1] - content.translation[1]) / scale)


width_before = map_image.slot.size[0]
press("ADD"); press("ADD"); tick(1)
check(abs(map_image.slot.size[0] / width_before - 1.5625) < 0.001, "Num + zooms the world map")
press("OEM_MINUS"); tick(1)
check(abs(map_image.slot.size[0] / width_before - 1.25) < 0.001, "main keyboard - zooms out")
mouse["x"], mouse["y"] = 1300.0, 700.0
before = map_point_under_mouse()
scroll(1); tick(2)
after = map_point_under_mouse()
check(abs(map_image.slot.size[0] / width_before - 1.5625) < 0.001, f"mouse wheel zooms in {map_image.slot.size[0] / width_before}")
check(abs(before[0] - after[0]) < 1 and abs(before[1] - after[1]) < 1,
      f"wheel zoom keeps the point under the mouse ({before[0]:.0f},{before[1]:.0f} -> {after[0]:.0f},{after[1]:.0f})")
check(wheel_catcher().GetScrollOffset() == 50000, "wheel catcher reset to the middle")
scroll(-1); tick(2)
check(abs(map_image.slot.size[0] / width_before - 1.25) < 0.001, "mouse wheel zooms out")
scroll(2); tick(2)
check(abs(map_image.slot.size[0] / width_before - 1.953125) < 0.001, "two notches between ticks zoom two steps")
scroll(-2); tick(2)

# --- drag: the grabbed map point stays under the mouse
drag_button = wheel_catcher().children[0]
check(drag_button.kind == "Button", "drag button inside the wheel catcher")
mouse["x"], mouse["y"] = 1000.0, 600.0
grabbed = map_point_under_mouse()
drag_button.pressed = True
tick(1)
mouse["x"], mouse["y"] = 1150.0, 680.0
tick(2)
now = map_point_under_mouse()
check(abs(now[0] - grabbed[0]) < 1 and abs(now[1] - grabbed[1]) < 1,
      f"dragging moves the map with the mouse ({grabbed[0]:.0f},{grabbed[1]:.0f} -> {now[0]:.0f},{now[1]:.0f})")
drag_button.pressed = False
tick(1)
offset_after = content.translation
mouse["x"], mouse["y"] = 900.0, 500.0
tick(2)
check(content.translation == offset_after, "map stays put after releasing the button")
lx, ly = wreck_rows[0].slot.pos
mouse["x"], mouse["y"] = lx + 5, ly + 5
drag_button.pressed = True
tick(1)
mouse["x"], mouse["y"] = lx + 200, ly + 100
tick(2)
check(content.translation == offset_after, "a press on the legend does not drag")
drag_button.pressed = False
tick(1)
check("category.wrecks=1" in open(os.path.join(state_dir, "Subnautica2", "Saved", "ProteusMap.cfg")).read(),
      "a press of the mouse catcher does not toggle rows that have a checkbox")
press("RIGHT_ARROW"); tick(1)
press("C"); tick(1)
history_before = len(content.vis_history)
press("M"); tick(2)
check(paused["value"] is False, "closing the large map unpauses")
check(content.vis_history[history_before:][-2:] == [2, 3],
      f"closing rebuilds the map content (hidden and shown in one tick): {content.vis_history[history_before:]}")
check(wreck_box.visibility == 2, "legend checkboxes off with the map closed")
check(last_call(pawn, "EnableInput") is not None and last_call(controller, "EnableInput") is not None,
      "pawn and controller input enabled again")
check(wheel_catcher().visibility == 2, "wheel catcher off with the map closed")
tick(4)
check(input_mode["value"] == "GameOnly", "game input mode restored after closing")
check(mini.slot.size == (280, 280), f"back to minimap layout {mini.slot.size} {mini.slot.pos}")

press("ADD"); tick(1)
check("minimap.zoom=5.000" in open(os.path.join(state_dir, "Subnautica2", "Saved", "ProteusMap.cfg")).read(), "minimap zoom persisted")

# --- a game menu or text field has the keyboard: map keys stay out of it
controller.props["bShowMouseCursor"] = True
press("M"); tick(2)
check(paused["value"] is False and mini.slot.size == (280, 280), "M ignored while a game menu shows the cursor")
check(any("[Info] map key ignored: the game shows the mouse cursor" in l for l in log_lines),
      "an ignored map key is logged at Info level, with the IgnoreKeysInMenus hint")
press("H"); tick(1)
check(layers.children[0].visibility == 4, "H ignored while a game menu shows the cursor")
controller.props["bShowMouseCursor"] = False
paused["value"] = True
press("M"); tick(2)
check(mini.slot.size == (280, 280), "M ignored while the game's pause menu has paused the game")
paused["value"] = False
tick(1)

# --- other players (minimap): Buddy is 10000 units (250 map px) east of us
game_state.props["PlayerArray"] = TArray([own_state, other_state])
tick(2)
own_arrow = player
other_arrows = [o for o in widgets_with_texture("assets/player.png") if o is not own_arrow]
check(len(other_arrows) == 1 and other_arrows[0].visibility == 3, "other player arrow shown")
if other_arrows:
    scale = 280 / 7825 * 5.0   # minimap zoom after one ADD press
    dx = other_arrows[0].translation[0] - own_arrow.translation[0]
    check(abs(dx - 250 * scale) < 0.5 and other_arrows[0].angle == 90.0,
          f"other player placed and rotated ({dx:.2f} vs {250 * scale:.2f})")

other_pawn.K2_GetActorLocation = lambda *_: T({"X": -323186.0, "Y": 433401.0, "Z": 0.0})
before_move = other_arrows[0].translation if other_arrows else None
tick(1)
check(other_arrows and other_arrows[0].translation != before_move, "other player's position is read fresh every tick")
other_pawn.K2_GetActorLocation = lambda *_: T({"X": -327186.0, "Y": 433401.0, "Z": 0.0})
check(last_call(other_state, "GetPawn") is None, "pawns come from PawnPrivate, no GetPawn call")
press("M"); tick(2)
check(len(widgets_with_texture("assets/font/66.png")) >= 1, "player name drawn with the bitmap font (B)")
other_state.props["PawnPrivate"] = None
tick(40)
check(other_arrows and last_call(other_arrows[0], "SetRenderOpacity") == (0.45,), "player out of range is faded")
other_state.props["PawnPrivate"] = other_pawn

press("M"); tick(2)

# --- Subnautica 2 hosts a listen server even alone: the player list decides
game_state.props["PlayerArray"] = TArray([own_state])
press("M"); tick(2)
check(paused["value"] is True and input_mode["value"] == "GameAndUI", "alone in the session: the world map pauses")
press("M"); tick(4)
game_state.props["PlayerArray"] = TArray([own_state, other_state])
press("M"); tick(2)
check(paused["value"] is False and input_mode["value"] == "UIOnly",
      f"real multiplayer keeps running and keeps clicks from the game ({input_mode['value']})")
check(any("world map opened (multiplayer, game running)" in l for l in log_lines), "multiplayer named in the log")
press("M"); tick(4)
check(input_mode["value"] == "GameOnly", "multiplayer: input mode restored")

game_state.props["PlayerArray"] = TArray([own_state])
press("M"); tick(2)
check(paused["value"] is True, "map opened alone pauses")
game_state.props["PlayerArray"] = TArray([own_state, other_state])
tick(40)
check(paused["value"] is False and input_mode["value"] == "UIOnly",
      f"a player joining while the map is open resumes the game ({paused['value']}, {input_mode['value']})")
press("M"); tick(4)

game_state.props["PlayerArray"] = None
press("M"); tick(2)
check(paused["value"] is False, "player list unreadable on a listen server: no pause")
press("M"); tick(4)
standalone["value"] = True
press("M"); tick(2)
check(paused["value"] is True, "player list unreadable in a standalone game: pauses")
press("M"); tick(4)
standalone["value"] = False
game_state.props["PlayerArray"] = TArray([own_state, other_state])

language["value"] = "en-US"
hooks["LoadMap"]()
layers.children.clear()
tick(40)
check(len(layers.children) == 1, "re-attached after level change")
check(imports.get("map.jpg") == 2, f"new widget tree imports its textures again ({imports.get('map.jpg')})")
press("M"); tick(2)
rows = [o for o in layers.children[0].children if o.texture and o.texture.path.endswith("cat_wrecks.png")]
check(rows and "labels/en/" in rows[0].texture.path.replace("\\", "/"), "language follows the game after a level change")
press("M"); tick(1)
press("H"); tick(1)
check(layers.children[0].visibility == 2, "H hides the minimap")
press("H"); tick(1)

# --- the game rebuilds its HUD: a new live screen exists while the old one is not freed yet
layers2 = Widget("CanvasPanel")
main2 = Obj("WBP_MainScreen_C", WidgetTree=Obj("WidgetTree"), Layers=layers2)
main2.IsInViewport = lambda *_: True
main_screen.IsInViewport = lambda *_: False
screens["WBP_MainScreen_C"] = [main_screen, main2]
old_canvas = layers.children[0]
tick(40)
check(len(layers2.children) == 1 and old_canvas.valid_flag is False,
      "overlay leaves a replaced HUD and moves to the live one")
attached_to = layers2.children[0] if layers2.children else None
tick(40)
check(len(layers2.children) == 1 and layers2.children[0] is attached_to, "no re-attach loop while both screens exist")


# --- developer probe (Ctrl+F9): a small reflection world with a clock, a named signal and a save slot
class FN(Obj):
    """FName / FText / FString: only ToString."""
    def __init__(self, text):
        super().__init__("FName")
        self.text = text

    def ToString(self, *_):
        return self.text


class Named(Obj):
    def __init__(self, kind, name, **props):
        super().__init__(kind, **props)
        self.fname = FN(name)

    def GetFName(self, *_):
        return self.fname


class Prop(Named):
    """FProperty: GetClass() is the field class whose name is the property type."""
    def __init__(self, name, kind, struct=None, inner=None):
        super().__init__("Property", name)
        self.field_class = Named("FieldClass", kind)
        self.struct, self.inner = struct, inner

    def GetClass(self, *_):
        return self.field_class

    def GetStruct(self, *_):
        return self.struct

    def GetInner(self, *_):
        return self.inner


class Klass(Named):
    """UClass or UScriptStruct; ForEachProperty lists only its own fields, like UE4SS."""
    def __init__(self, path, parent=None, fields=(), functions=()):
        super().__init__("Class", path.rsplit(".", 1)[-1], fullname="Class " + path)
        self.parent, self.fields = parent, list(fields)
        self.functions = [Named("Function", f) for f in functions]

    def GetSuperStruct(self, *_):
        return self.parent

    def ForEachProperty(self, *args):
        for prop in self.fields:
            if args[-1](prop):
                break

    def ForEachFunction(self, *args):
        for fn in self.functions:
            if args[-1](fn):
                break


class Instance(Obj):
    def __init__(self, klass, path, **props):
        super().__init__(klass.fname.text, fullname=klass.fname.text + " " + path, **props)
        self.klass = klass

    def GetClass(self, *_):
        return self.klass


class TMap(Obj):
    """UE4SS TMap: # gives the size, ForEach hands key and value wrappers with :get()."""
    def __init__(self, pairs):
        super().__init__("TMap")
        self.pairs = [(Elem(k), Elem(v)) for k, v in pairs]

    def __len__(self):
        return len(self.pairs)

    def ForEach(self, *args):
        for key, value in self.pairs:
            if args[-1](key, value):
                break


actor_class = Klass("/Script/Engine.Actor")
world_subsystem = Klass("/Script/Engine.WorldSubsystem")
clock_class = Klass("/Script/Subnautica2.UWETimeOfDaySubsystem", world_subsystem,
                    [Prop("TimeOfDay", "FloatProperty"), Prop("DayCount", "IntProperty"),
                     Prop("OnDawn", "MulticastInlineDelegateProperty")], ["GetTimeOfDay"])
clock_sub = Instance(clock_class, "/Game/Maps/L_Main.L_Main:UWETimeOfDaySubsystem_0", TimeOfDay=0.25, DayCount=3)
color_struct = Klass("/Script/CoreUObject.LinearColor", None, [Prop(c, "FloatProperty") for c in "RGBA"])
signal_class = Klass("/Game/Signals/BP_Signal.BP_Signal_C", actor_class,
                     [Prop("Label", "TextProperty"), Prop("Color", "StructProperty", struct=color_struct),
                      Prop("Tags", "ArrayProperty", inner=Prop("Tags", "NameProperty")),
                      Prop("Owner", "WeakObjectProperty"), Prop("Pings", "MapProperty")])
signal = Instance(signal_class, "/Game/Maps/L_Main.L_Main:PersistentLevel.BP_Signal_C_1", Label=FN("Bake7"),
                  Color=Obj("LinearColor", R=0.5, G=1.0, B=0.0, A=1.0), Tags=TArray([FN("Beacon"), FN("Player")]),
                  Pings=TMap([(FN("Bake7"), 3)]))
signal.K2_GetActorLocation = lambda *_: T({"X": -337000.0, "Y": 433500.0, "Z": -500.0})
signal_component = Instance(Klass("/Script/Subnautica2.UWESignalComponent", Klass("/Script/Engine.ActorComponent"),
                                  [Prop("SignalRange", "FloatProperty")]),
                            "/Game/Maps/L_Main.L_Main:PersistentLevel.BP_Signal_C_1.Signal", SignalRange=500.0)
mesh_component = Instance(Klass("/Script/Engine.StaticMeshComponent"),
                          "/Game/Maps/L_Main.L_Main:PersistentLevel.BP_Signal_C_1.Mesh")
signal.K2_GetComponentsByClass = lambda *_: T([signal_component, mesh_component])
libs["/Script/Engine.ActorComponent"] = Obj("Class", name="ActorComponent")
instance_class = Klass("/Script/Subnautica2.UWEGameInstance", Klass("/Script/Engine.GameInstance"),
                       [Prop("CurrentSlotName", "StrProperty"), Prop("Clock", "ObjectProperty")])
game_instance = Instance(instance_class, "/Engine/Transient.UWEGameInstance_0",
                         CurrentSlotName=FN("savegame_1"), Clock=clock_sub)
world.props["OwningGameInstance"] = game_instance
marker_class = Klass("/Game/UI/WBP_PingMarker.WBP_PingMarker_C", Klass("/Script/UMG.UserWidget"),
                     [Prop("Target", "ObjectProperty")])
marker = Instance(marker_class, "/Engine/Transient.WBP_PingMarker_C_3", Target=signal)
marker.GetOuter = lambda *_: None
marker_tree = Instance(Klass("/Script/UMG.WidgetTree"), "/Engine/Transient.WBP_PingMarker_C_3.WidgetTree")
marker_tree.GetOuter = lambda *_: marker
marker_label = Instance(Klass("/Script/UMG.TextBlock"), "/Engine/Transient.WBP_PingMarker_C_3.WidgetTree.Label")
marker_label.GetOuter = lambda *_: marker_tree
marker_label.GetText = lambda *_: FN("Bake7 (5 m)")
screens.update({
    "Class": [actor_class, world_subsystem, clock_class, signal_class, instance_class, marker_class,
              Klass("/Game/Signals/BP_Signal.SKEL_BP_Signal_C", actor_class)],
    "Actor": [signal], "Subsystem": [clock_sub], "TextBlock": [marker_label],
    "UWETimeOfDaySubsystem": [clock_sub], "BP_Signal_C": [signal], "WBP_PingMarker_C": [marker],
})

check(lua.eval("shipped_probe_key") == "", "the developer probe has no key in the shipped config")
lua.execute('require("proteus.probe").needles = { "bake7", "savegame_" }')
press("F9", "CONTROL"); tick(1)
saved = os.path.join(state_dir, "Subnautica2", "Saved")
report_path = os.path.join(saved, "ProteusMap-probe.txt")
report = open(report_path, encoding="utf-8").read() if os.path.exists(report_path) else ""
check("TimeOfDay: FloatProperty = 0.2500" in report and "DayCount: IntProperty = 3" in report,
      "probe lists the fields of a game subsystem")
check("functions: GetTimeOfDay" in report and "parents: WorldSubsystem" in report,
      "probe lists functions and parents of a keyword class")
check("Color: StructProperty = LinearColor{R=0.5000, G=1.0000, B=0.0000, A=1.0000}" in report,
      "probe reads struct fields")
check('Tags: ArrayProperty = [2 x NameProperty] "Beacon"; "Player"' in report
      and "Owner: WeakObjectProperty = (WeakObjectProperty)" in report,
      "probe reads array elements and leaves weak pointers unread")
check('Pings: MapProperty = {map of 1} "Bake7" => 3' in report, "probe reads map entries")
check("SignalRange: FloatProperty = 500.0000" in report and "- StaticMeshComponent" in report,
      "probe lists an actor's game components with fields and engine components by name")
check('BP_Signal_C_1  Label = "Bake7"' in report and 'UWEGameInstance_0  CurrentSlotName = "savegame_1"' in report,
      "probe finds the test name and the save slot in text values")
check("WBP_PingMarker_C" in report.split("## Text widgets")[-1] and "Target: ObjectProperty = -> /Game/Maps" in report,
      "probe follows a HUD label to the widget that owns it")
classes_path = os.path.join(saved, "ProteusMap-probe-classes.txt")
classes_list = open(classes_path, encoding="utf-8").read() if os.path.exists(classes_path) else ""
check("/Script/Subnautica2.UWETimeOfDaySubsystem  <  WorldSubsystem" in classes_list
      and "SKEL_" not in classes_list and "/Script/Engine.Actor" not in classes_list,
      "probe writes the game classes with their parents, without engine or compiler classes")
clock_sub.props["TimeOfDay"] = 0.2513
tick(320)
report = open(report_path, encoding="utf-8").read() if os.path.exists(report_path) else ""
changes = report.split("## Numbers that changed")[-1] if "## Numbers that changed" in report else ""
check("UWETimeOfDaySubsystem_0 TimeOfDay: 0.2500 -> 0.2513" in changes and "DayCount" not in changes,
      "probe pass 2 lists exactly the numbers that changed")
check(any("probe: finished" in l for l in log_lines), "probe logs when it is done")

# --- the game's signals (ping system): beacons, bases, vehicles; story signals and hidden ones left out
check(any("ping system was not found" in l and "[Info]" in l for l in log_lines),
      "a game without a ping system is logged at Info level")
canvas = layers2.children[0]
content2 = canvas.children[2].children[1]   # viewport > water, content
hidden_pings = set()


class PingLib(Obj):
    """UWEPingSystemStatics: the game answers whether the player hid a signal."""
    def IsPingVisibleToPlayer(self, *args):
        return args[-2]["A"] not in hidden_pings


libs["/Script/UWEPingSystem.Default__UWEPingSystemStatics"] = PingLib("PingLib")


def ping_data(name, thumbnail=True):
    path = f"/Game/Data/Pings/{name}.{name}"
    data = Named("UWEPingData", name, fullname="UWEPingData " + path,
                 Thumbnail=Texture(f"game/{name}_Thumbnail") if thumbnail else None)
    libs[path] = data
    return data


def make_ping(n, name, data, x, y, color=(1.0, 1.0, 1.0, 1.0), tracking=None):
    return Obj("UWEPing", UniqueID=Obj("Guid", A=n, B=11, C=22, D=33), Location=Obj("Vector", X=x, Y=y, Z=0.0),
               DisplayName=FN(name), OriginalName=FN(name), PingData=data,
               ThumbnailColor=Obj("LinearColor", R=color[0], G=color[1], B=color[2], A=color[3]),
               bHasTrackingActor=tracking is not None, TrackingActor=tracking)


tadpole = Obj("BP_Tadpole_C")
tadpole_at = {"x": -339186.0, "y": 435401.0}
tadpole.K2_GetActorLocation = lambda *_: T({"X": tadpole_at["x"], "Y": tadpole_at["y"], "Z": 0.0})
tadpole.K2_GetActorRotation = lambda *_: T({"Pitch": 0, "Yaw": 0.0, "Roll": 0})
beacon_data = ping_data("DA_BeaconPing")
pings = [
    make_ping(1, "Boje007", beacon_data, -332186.0, 433401.0, color=(1.0, 0.3, 0.3, 1.0)),   # 125 px east
    make_ping(2, "Bake7", ping_data("DA_BasePing", thumbnail=False), -337186.0, 428401.0),   # 125 px north
    make_ping(3, "Boot7", ping_data("DA_VehiclePing"), 0.0, 0.0, tracking=tadpole),         # at the Tadpole
    make_ping(4, "Rettungskapsel", ping_data("DA_LifepodPing"), -335186.0, 433401.0),
    make_ping(5, "Willkommenszentrum", ping_data("DA_SignalPing_AlterraStructure_NoCompass"), -336186.0, 433401.0),
    make_ping(6, "Versteckt", beacon_data, -334186.0, 431401.0),
    make_ping(7, "Kaulquappe-Transportchassis", ping_data("DA_HaulChassisPing"), -338186.0, 431401.0,
              color=(0.0, 0.0, 0.0, 0.0)),
]
hidden_pings.add(6)
ping_array = TArray(pings)
# An attribute, not a prop: Obj keeps the method it made up when the mod looked for this field before.
game_state.PingSystemComponent = Obj("UWEPingSystemComponent", ActivePings=ping_array)
tick(20)


def signal_icons(fragment):
    """Signal icon images in the map content whose texture path contains `fragment`."""
    return [o for o in content2.children if o.texture and fragment in o.texture.path.replace("\\", "/")]


def shown(widgets):
    return [o for o in widgets if o.visibility == 3]


own = next(o for o in content2.children if o.texture and o.texture.path.endswith("player.png"))
mini_scale = 280 / 7825 * 5.0
beacon_icons = signal_icons("game/DA_BeaconPing_Thumbnail")
check(len(beacon_icons) == 1 and beacon_icons[0].visibility == 3,
      f"a beacon is drawn with the game's own icon, the one hidden in the game is not ({len(beacon_icons)})")
if beacon_icons:
    b = beacon_icons[0]
    dx, dy = b.translation[0] - own.translation[0], b.translation[1] - own.translation[1]
    check(abs(dx - 125 * mini_scale) < 0.5 and abs(dy) < 0.5, f"beacon placed on the minimap ({dx:.2f},{dy:.2f})")
    tint = last_call(b, "SetColorAndOpacity")
    check(tint is not None and abs(tint[-1]["G"] - 0.3) < 0.01, "beacon icon tinted with the colour set in the game")
    badge = next((o for o in content2.children if o.translation == b.translation and o is not b
                  and o.texture and o.texture.path.replace("\\", "/").endswith("assets/signals/beacons.png")), None)
    check(badge is not None and badge.slot.size == (16, 16) and abs(b.slot.size[0] - 16 * 0.6) < 0.01,
          "the icon sits on the category's badge (16 units on the minimap)")
base_icons = shown(signal_icons("assets/signals/bases_glyph.png"))
check(len(base_icons) == 1 and any("no game icon for DA_BasePing" in l for l in log_lines),
      "a signal kind without a game icon gets the mod's own (logged)")
chassis_icons = shown(signal_icons("game/DA_HaulChassisPing_Thumbnail"))
check(len(chassis_icons) == 1 and last_call(chassis_icons[0], "SetColorAndOpacity")[-1]["R"] == 1,
      "a chassis signal is drawn, without a colour of its own the icon stays white")
story = shown(signal_icons("game/DA_LifepodPing")) + shown(signal_icons("game/DA_SignalPing"))
check(not story, "story signals are left out (the wiki markers show them)")
vehicle = shown(signal_icons("game/DA_VehiclePing_Thumbnail"))
check(len(vehicle) == 1 and abs(vehicle[0].translation[0] - own.translation[0] + 50 * mini_scale) < 0.5,
      "a vehicle is drawn where its tracked actor is, not at the ping's stored location")
summary = [l for l in log_lines if "signals: 7 in the game" in l]
check(len(summary) == 1 and "Boje007" in summary[0] and "Boot7" in summary[0] and "Bake7" in summary[0]
      and "story signals left out: 2, hidden in the game: 1" in summary[0],
      "the signals are summarized in the log once" + (f": {summary[0].strip()}" if summary else ""))
lookups = find_counts.get("/Game/Data/Pings/DA_BeaconPing.DA_BeaconPing", 0)
before_move = vehicle[0].translation if vehicle else None
tadpole_at["x"] += 4000.0
tick(10)
check(vehicle and abs(vehicle[0].translation[0] - before_move[0] - 100 * mini_scale) < 0.5,
      "the vehicle follows its actor")
pings.append(make_ping(8, "Sensor-Tag", ping_data("DA_TrackingTagPing"), -336186.0, 432401.0))
ping_array.elems.append(Elem(pings[-1]))
tick(40)
check(len(shown(signal_icons("game/DA_TrackingTagPing"))) == 1 and not any("signals: 8 in the game" in l for l in log_lines),
      "a signal that comes later is drawn, the changed summary stays out of the Info log")
ping_array.elems.pop()
pings.pop()
tick(40)
check(find_counts.get("/Game/Data/Pings/DA_BeaconPing.DA_BeaconPing", 0) == lookups,
      "the game's icon is looked up only when a badge changes kind, not every read")

press("M"); tick(3)
labels = [o for o in content2.children if o.kind == "CanvasPanel" and o.slot and ("SetZOrder", (7,)) in o.slot.calls]
names = sorted(label_text(o) for o in labels if o.visibility == 3)
check(names == ["Bake7", "Boje007", "Boot7", "Kaulquappe-Transportchassis"], f"signal names on the world map {names}")
check(beacon_icons and beacon_icons[0].slot.size[0] == 22 * 0.6, "signals drawn larger on the world map")
beacon_row = next(o for o in canvas.children if o.texture and o.texture.path.endswith("cat_beacons.png"))
beacon_box = checkbox_at(beacon_row.slot.pos[0] + 5, beacon_row.slot.pos[1] + 5)
beacon_box.click()
tick(2)
check(not shown(signal_icons("DA_BeaconPing")) and shown(signal_icons("bases_glyph")),
      "the Beacons legend row hides beacons and nothing else")
check("category.beacons=0" in open(os.path.join(state_dir, "Subnautica2", "Saved", "ProteusMap.cfg")).read(),
      "the signal row choice is saved")
beacon_box.click()
tick(2)
check(len(shown(signal_icons("DA_BeaconPing"))) == 1, "and shows them again")
press("M"); tick(3)
check(not any(o.visibility == 3 for o in labels), "no signal names on the minimap by default")

hidden_pings.add(1)
pings.pop(2)                       # Boot7 is gone
game_state.PingSystemComponent = Obj("UWEPingSystemComponent", ActivePings=TArray(pings))
tick(40)
check(not shown(signal_icons("DA_BeaconPing")) and not shown(signal_icons("DA_VehiclePing")),
      "a signal hidden in the game later and a removed one disappear")
lua.execute('require("config").Signals.ShowStorySignals = true')
tick(40)
check(len(shown(signal_icons("game/DA_LifepodPing"))) == 1 and len(shown(signal_icons("game/DA_SignalPing"))) == 1,
      "ShowStorySignals draws the story signals too")
lua.execute('require("config").Signals.ShowStorySignals = false')
lua.execute('require("config").Signals.GameIcons = false')
hooks["LoadMap"]()
tick(40)
canvas = layers2.children[-1]
content2 = canvas.children[2].children[1]
check(shown(signal_icons("assets/signals/chassis_glyph.png")) and not shown(signal_icons("game/")),
      "GameIcons = false draws the mod's own icons")
lua.execute('require("config").Signals.GameIcons = true')

errors = [l for l in log_lines if "[Error]" in l or "[Warning]" in l]
check(not errors, "no errors or warnings logged" + ("".join("\n    " + e.strip() for e in errors)))
check(not missing_textures, "all textures exist" + ("".join("\n    " + p for p in missing_textures[:5])))
print("\n".join("  log: " + l.strip() for l in log_lines if "[Info]" in l))
sys.exit(1 if check.failed else 0)
