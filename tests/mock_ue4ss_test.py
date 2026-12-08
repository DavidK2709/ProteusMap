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
net_mode = {"value": 0}      # 0 standalone, 2 listen server
world.GetNetMode = lambda *_: net_mode["value"]
pawn = Obj("Pawn")
pawn.K2_GetActorLocation = lambda *_: T({"X": -337186.0, "Y": 433401.0, "Z": 0.0})
controller = Obj("PlayerController", Pawn=pawn, bShowMouseCursor=False)
controller.GetControlRotation = lambda *_: T({"Pitch": 0, "Yaw": 45.0, "Roll": 0})
wheel = {"key": None}         # "MouseScrollUp" / "MouseScrollDown" for one frame
controller.WasInputKeyJustPressed = lambda *args: args[-1]["KeyName"] == wheel["key"]
layers = Widget("CanvasPanel")
main_screen = Obj("WBP_MainScreen_C", WidgetTree=Obj("WidgetTree"), Layers=layers)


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


own_state = Obj("PlayerState", PawnPrivate=pawn)
own_state.GetPlayerName = lambda *_: "Me"
controller.props["PlayerState"] = own_state
other_pawn = Obj("Pawn")
other_pawn.K2_GetActorLocation = lambda *_: T({"X": -327186.0, "Y": 433401.0, "Z": 0.0})
other_pawn.K2_GetActorRotation = lambda *_: T({"Pitch": 0, "Yaw": 90.0, "Roll": 0})
other_state = Obj("PlayerState", PawnPrivate=other_pawn)
other_state.GetPlayerName = lambda *_: "Buddy"
game_state = Obj("GameState", PlayerArray=TArray([own_state, other_state]))
world.props["GameState"] = game_state
language = {"value": "de-DE"}

mouse = {"x": 10.0, "y": 10.0}
paused = {"value": False}
missing_textures = []


class RenderLib(Obj):
    def ImportFileAsTexture2D(self, *args):
        path = args[-1]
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


libs = {
    "/Script/Engine.Default__KismetRenderingLibrary": RenderLib("RenderLib"),
    "/Script/UMG.Default__WidgetLayoutLibrary": LayoutLib("LayoutLib"),
    "/Script/Engine.Default__GameplayStatics": Statics("Statics"),
    "/Script/Engine.Default__KismetInternationalizationLibrary": IntlLib("IntlLib"),
    "/Script/UMG.Default__WidgetBlueprintLibrary": WidgetLib("WidgetLib"),
}


def static_find(*args):
    path = args[-1]
    if path in libs:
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
uehelpers = T({"GetWorld": lambda: world, "GetPlayerController": lambda: controller})
g._UEH = uehelpers
lua.execute("package.preload.UEHelpers = function() return _UEH end")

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


def widgets_with_texture(fragment):
    return [o for o in Obj._all if isinstance(o, Widget) and o.texture is not None and fragment in o.texture.path.replace("\\", "/")]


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

life = [m for m in widgets_with_texture("assets/icons/lifepod.png") if m.slot and m.slot.size[0] == 22]
mx, my = screen_pos_of(life[0])
mouse["x"], mouse["y"] = mx + 11, my + 29 * 0.38
tick(2)
tip = [o for o in canvas.children if o.texture and "tooltips" in o.texture.path]
check(len(tip) == 1 and tip[0].visibility == 3, f"tooltip shown when hovering the lifepod {len(life)} {mx},{my} {[(t.visibility, t.texture and t.texture.path) for t in tip]}")
check(len(tip) == 1 and "tooltips/de/" in tip[0].texture.path.replace("\\", "/"), "game language de picks German tooltips")

wreck_rows = [o for o in canvas.children if o.texture and o.texture.path.endswith("cat_wrecks.png")]
check("labels/de/" in wreck_rows[0].texture.path.replace("\\", "/"), "German legend labels")
lx, ly = wreck_rows[0].slot.pos
mouse["x"], mouse["y"] = lx + 5, ly + 5
press("LEFT_MOUSE_BUTTON")
tick(1)
wreck_markers = [m for m in widgets_with_texture("assets/icons/wrecks.png") if m.slot and m.slot.size[0] == 22]
check(all(m.visibility == 3 for m in wreck_markers), "clicking the Wrecks row shows wreck markers")
state = open(os.path.join(state_dir, "Subnautica2", "Saved", "ProteusMap.cfg")).read()
check("category.wrecks=1" in state, "category choice persisted")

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
press("RIGHT_ARROW"); tick(1)
press("C"); tick(1)
press("M"); tick(2)
check(paused["value"] is False, "closing the large map unpauses")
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
press("H"); tick(1)
check(layers.children[0].visibility == 4, "H ignored while a game menu shows the cursor")
controller.props["bShowMouseCursor"] = False
paused["value"] = True
press("M"); tick(2)
check(mini.slot.size == (280, 280), "M ignored while the game's pause menu has paused the game")
paused["value"] = False
tick(1)

# --- other players (minimap): Buddy is 10000 units (250 map px) east of us
own_arrow = player
other_arrows = [o for o in widgets_with_texture("assets/player.png") if o is not own_arrow]
check(len(other_arrows) == 1 and other_arrows[0].visibility == 3, "other player arrow shown")
if other_arrows:
    scale = 280 / 7825 * 5.0   # minimap zoom after one ADD press
    dx = other_arrows[0].translation[0] - own_arrow.translation[0]
    check(abs(dx - 250 * scale) < 0.5 and other_arrows[0].angle == 90.0,
          f"other player placed and rotated ({dx:.2f} vs {250 * scale:.2f})")

press("M"); tick(2)
check(len(widgets_with_texture("assets/font/66.png")) >= 1, "player name drawn with the bitmap font (B)")
other_state.props["PawnPrivate"] = None
tick(40)
check(other_arrows and last_call(other_arrows[0], "SetRenderOpacity") == (0.45,), "player out of range is faded")
other_state.props["PawnPrivate"] = other_pawn

press("M"); tick(2)

# --- Subnautica 2 hosts a listen server even alone: one player counts as single player
net_mode["value"] = 2
game_state.props["PlayerArray"] = TArray([own_state])
press("M"); tick(2)
check(paused["value"] is True and input_mode["value"] == "GameAndUI", "listen server with only you pauses")
press("M"); tick(4)
game_state.props["PlayerArray"] = TArray([own_state, other_state])
press("M"); tick(2)
check(paused["value"] is False and input_mode["value"] == "UIOnly",
      f"real multiplayer keeps running and keeps clicks from the game ({input_mode['value']})")
press("M"); tick(4)
check(input_mode["value"] == "GameOnly", "multiplayer: input mode restored")
net_mode["value"] = 0

language["value"] = "en-US"
hooks["LoadMap"]()
layers.children.clear()
tick(40)
check(len(layers.children) == 1, "re-attached after level change")
press("M"); tick(2)
rows = [o for o in layers.children[0].children if o.texture and o.texture.path.endswith("cat_wrecks.png")]
check(rows and "labels/en/" in rows[0].texture.path.replace("\\", "/"), "language follows the game after a level change")
press("M"); tick(1)
press("H"); tick(1)
check(layers.children[0].visibility == 2, "H hides the minimap")

errors = [l for l in log_lines if "[Error]" in l or "[Warning]" in l]
check(not errors, "no errors or warnings logged" + ("".join("\n    " + e.strip() for e in errors)))
check(not missing_textures, "all textures exist" + ("".join("\n    " + p for p in missing_textures[:5])))
print("\n".join("  log: " + l.strip() for l in log_lines if "[Info]" in l))
sys.exit(1 if check.failed else 0)
