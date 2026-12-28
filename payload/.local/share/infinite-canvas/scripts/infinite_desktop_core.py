#!/usr/bin/env python3
# Infinite canvas daemon (evdev): mouse/touchpad pan, wheel zoom, edge push and magnets; gestures from infinite-canvas.lua
import sys, struct, threading, time, subprocess, json, os, socket
import math, fcntl, select
from evdev import InputDevice, list_devices, ecodes

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from zoom_canvas import CanvasZoom
from window_magnet import WindowMagnet, ResizeMagnet, HyprSocket, border_extent
from hypr_ipc import DESKTOP_LOCK_FILE, is_popup
import canvas_config
RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"  # per-user; /tmp is shared between users

DEVICE_RESCAN_INTERVAL = 3.0

EVENT_SIZE = struct.calcsize('llHHi')
EV_KEY = 1; EV_REL = 2; REL_X = 0; REL_Y = 1
REL_WHEEL = 8   # hi-res mice also send REL_WHEEL_HI_RES (11); counting both doubles each click
KEY_LEFTMETA = 125; KEY_RIGHTMETA = 126
KEY_LEFTALT = 56; KEY_RIGHTALT = 100
KEY_LEFTCTRL = 29; KEY_RIGHTCTRL = 97
KEY_LEFTSHIFT = 42; KEY_RIGHTSHIFT = 54
BTN_LEFT = 272; BTN_RIGHT = 273; BTN_MIDDLE = 274
MOD_KEYS = {KEY_LEFTMETA: "SUPER", KEY_RIGHTMETA: "SUPER", KEY_LEFTALT: "ALT", KEY_RIGHTALT: "ALT",
            KEY_LEFTCTRL: "CTRL", KEY_RIGHTCTRL: "CTRL", KEY_LEFTSHIFT: "SHIFT", KEY_RIGHTSHIFT: "SHIFT"}

# Gesture id -> (config key, button); mods come from the config "gestures" section, false disables
GESTURE_KEYS = {"pan": ("pan_middle", BTN_MIDDLE), "zoom": ("zoom", None), "touch": ("touch", None),
                "win_drag": ("drag", BTN_LEFT), "win_resize": ("resize", BTN_RIGHT)}
native_input = canvas_config.flag("general", "native_input", True)
gestures = {}
_gest_seen = None

def load_gestures():
    global gestures, _gest_seen
    sec = canvas_config.load().get("gestures", {})
    if sec is _gest_seen:
        return
    _gest_seen = sec
    out = {}
    for gid, (key, button) in GESTURE_KEYS.items():
        mods = None if native_input and gid in ("zoom", "pan") else sec.get(key)
        ms = frozenset(m.upper() for m in mods.replace("+", " ").split()) if isinstance(mods, str) else None
        out[gid] = (ms, button) if ms else None
    gestures = out
    print(f"gestures: {gestures}", flush=True)

held = set()        # modifier names held right now
input_changed = threading.Event()   # set on modifier/button changes: wakes the idle drag loop
_magnet_wakes = [threading.Event(), threading.Event(), threading.Event()]   # move magnet, resize magnet, main loop

def input_event():
    input_changed.set()
    for e in _magnet_wakes:
        e.set()
buttons = set()     # mouse buttons held right now

def g_held(gid):
    g = gestures.get(gid)
    return bool(g) and held == g[0]

def g_button(gid):
    # gesture mods held and only its button down
    g = gestures.get(gid)
    return bool(g) and held == g[0] and buttons == {g[1]}

def drag_active():
    return g_button("win_drag")

load_gestures()

def pan_speed():
    return canvas_config.number("canvas", "pan_speed", 1.6, 0.1, 10.0)

# Pan inertia: the canvas glides on release with exponential friction
INERTIA_ENABLED   = True
INERTIA_FRICTION  = 4.0     # 1/s, higher stops sooner (4 -> ~1 s)
INERTIA_SAMPLE    = 0.08    # s of recent motion used to measure release speed
INERTIA_MIN_START = 250.0   # px/s, slower releases stop dead
INERTIA_MIN_SPEED = 20.0    # px/s, glide ends here
INERTIA_MAX_SPEED = 5000.0  # px/s
INERTIA_MAX_DIST  = 0.6     # max glide distance as a fraction of monitor width

# canvas.inertia*: read on each release
def read_inertia_config():
    t = canvas_config.number("canvas", "inertia_time", 1.0, 0.3, 2.0)
    return {'enabled': canvas_config.flag("canvas", "inertia", INERTIA_ENABLED),
            'friction': min(15.0, max(1.0, 4.0 / t)),
            'maxDist': canvas_config.number("canvas", "inertia_max", INERTIA_MAX_DIST, 0.1, 1.0)}

# Bumped on every key press and left click; a change cancels the glide
input_press_seq = 0

# Optional parallax hook: pan deltas as "dx dy" datagrams for wallpaper tools that listen
PARALLAX_SOCK = os.path.join(RUNTIME_DIR, "infinite-canvas-parallax.sock")
_parallax_sock = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
_parallax_sock.setblocking(False)

def notify_parallax(dx, dy):
    if dx == 0 and dy == 0:
        return
    try:
        _parallax_sock.sendto(f"{dx} {dy}".encode(), PARALLAX_SOCK)
    except OSError:
        pass   # nobody listening (parallax off)


lock = threading.Lock()
acc_x = 0.0; acc_y = 0.0
mouse_rel_x = 0
mouse_rel_y = 0

# Read on every pan event; the config is re-stat'ed at most every 0.25 s
def read_inverted():
    return canvas_config.flag("canvas", "invert_pan", False)

# Canvas moves use `canvaszoom pan` when loaded (one IPC per frame), else relative moves
_ipc = HyprSocket()


def canvas_state():
    """`canvaszoom get` as a dict (fresh, raw socket), or None without the plugin."""
    out = _ipc.request("canvaszoom get").strip()
    if not out.startswith("{"):
        return None
    try:
        return json.loads(out)
    except ValueError:
        return None


def applied_zoom(st):
    """Zoom actually drawn right now (1 on fullscreen/special/identity)."""
    if not st or not st.get("active"):
        return 1.0
    z = float(st.get("zoom") or 1.0)
    return z if z > 0 else 1.0


def pan_canvas(dx, dy, screen=False):
    """Moves the canvas by dx, dy (world px, or screen px with screen=True); False if not applied."""
    if dx == 0 and dy == 0:
        return True
    out = _ipc.request(f"canvaszoom pan {dx} {dy}" + (" screen" if screen else "")).strip()
    if out == "ok":
        return True
    if _pan_fallback(dx, dy):
        notify_parallax(dx, dy)
        return True
    return False


def _pan_fallback(dx, dy):
    try:
        clients = _ipc.j("clients") or []
        ws = (_ipc.j("activeworkspace") or {}).get("id")
        exprs = [f'hl.dsp.window.move({{ window = "address:{w["address"]}", x = {int(round(dx))}, '
                 f'y = {int(round(dy))}, relative = true }})'
                 for w in clients
                 if w.get("floating") and not is_popup(w) and (w.get("workspace") or {}).get("id") == ws]
        if exprs:
            _ipc.dispatch_many(exprs)
        return True
    except Exception:
        return False


# Pan frames wait on the lock held by read-then-move scripts
_lock_fd = open(DESKTOP_LOCK_FILE, "a")


def try_desktop_lock():
    try:
        fcntl.flock(_lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except OSError:
        return False


def release_desktop_lock():
    try:
        fcntl.flock(_lock_fd, fcntl.LOCK_UN)
    except OSError:
        pass


def monitor_window_drag():
    """While Super+dragging a window against a monitor edge, pans the others the opposite way (plugin drag info, screen px)."""
    global mouse_rel_x, mouse_rel_y
    MARGIN = 10   # screen px, beyond the window's decorations
    ext = None    # decoration px per side (border + doubleborder), read per drag

    while True:
        try:
            with lock:
                is_dragging = drag_active()
                mouse_dx = mouse_rel_x
                mouse_dy = mouse_rel_y
                mouse_rel_x = 0
                mouse_rel_y = 0

            if not is_dragging:
                ext = None
                # sleep until a modifier or button changes instead of polling
                input_changed.wait()
                input_changed.clear()
                continue
            if not (mouse_dx or mouse_dy):
                time.sleep(0.008)
                continue

            st = canvas_state()
            if not st or not st.get("drag") or st.get("dragmode") != "move" or st.get("dragtiled"):
                time.sleep(0.016)
                continue
            if ext is None:
                ext = border_extent(_ipc)
            z = applied_zoom(st)
            x, y, w, h = st["dragbox"]
            mx, my, mw, mh = st["mon"]
            m = MARGIN + ext * z
            pan_dx = pan_dy = 0
            if (x + w >= mx + mw - m and mouse_dx > 0) or (x <= mx + m and mouse_dx < 0):
                pan_dx = -mouse_dx
            if (y + h >= my + mh - m and mouse_dy > 0) or (y <= my + m and mouse_dy < 0):
                pan_dy = -mouse_dy
            if pan_dx or pan_dy:
                # raw mouse counts ~ screen px; the plugin divides by the applied zoom
                pan_canvas(pan_dx, pan_dy, screen=True)
            time.sleep(0.008)
        except Exception:
            time.sleep(0.1)


def classify_device(path):
    """'mouse', 'keyboard' or None, from the device's capabilities (not its name)."""
    try:
        dev = InputDevice(path)
        caps = dev.capabilities()
        dev.close()
    except Exception:
        return None

    keys = set(caps.get(ecodes.EV_KEY, []))
    rels = set(caps.get(ecodes.EV_REL, []))

    if ecodes.REL_X in rels and ecodes.REL_Y in rels and ecodes.BTN_LEFT in keys:
        return 'mouse'

    # Full alphanumerics + Meta skips the consumer/system-control interfaces of 2.4G receivers
    if (ecodes.KEY_A in keys and ecodes.KEY_Z in keys and ecodes.KEY_LEFTSHIFT in keys
            and (ecodes.KEY_LEFTMETA in keys or ecodes.KEY_RIGHTMETA in keys)):
        return 'keyboard'

    return None


def scan_devices():
    keyboards, mice = [], []
    for path in list_devices():
        kind = classify_device(path)
        if kind == 'mouse':
            mice.append(path)
        elif kind == 'keyboard':
            keyboards.append(path)
    return keyboards, mice


def kbd_reader_device(path):
    global input_press_seq
    try:
        fd = open(path, 'rb')
    except Exception:
        return

    while True:
        try:
            data = fd.read(EVENT_SIZE)
        except Exception:
            break
        if not data or len(data) < EVENT_SIZE:
            break
        _, _, etype, code, value = struct.unpack('llHHi', data)
        if etype != EV_KEY or value == 2:
            continue

        with lock:
            # Any key press ends the glide (e.g. Super+D right after a pan)
            if value == 1:
                input_press_seq += 1
            name = MOD_KEYS.get(code)
            if name:
                if value == 1:
                    held.add(name)
                    input_event()
                else:
                    held.discard(name)
                    input_event()

    try:
        fd.close()
    except Exception:
        pass


def mouse_reader_device(path):
    global acc_x, acc_y, mouse_rel_x, mouse_rel_y, input_press_seq
    try:
        fd = open(path, 'rb')
    except Exception:
        return

    while True:
        try:
            data = fd.read(EVENT_SIZE)
        except Exception:
            break
        if not data or len(data) < EVENT_SIZE:
            break
        _, _, etype, code, value = struct.unpack('llHHi', data)

        # zoom gesture + wheel (up zooms in)
        if etype == EV_REL and code == REL_WHEEL:
            if g_held("zoom"):
                zoomer.add_steps(value)
            continue

        with lock:
            if etype == EV_KEY and code in (BTN_LEFT, BTN_RIGHT, BTN_MIDDLE):
                if value == 1:
                    buttons.add(code)
                    input_event()
                elif value == 0:
                    buttons.discard(code)
                    input_event()
                if code == BTN_LEFT and value == 1:
                    input_press_seq += 1
            elif etype == EV_REL:
                if code == REL_X:
                    mouse_rel_x += value
                elif code == REL_Y:
                    mouse_rel_y += value

                if g_button("pan"):
                    # screen px; the main loop converts them to world px at the current zoom
                    sign = -1 if read_inverted() else 1
                    if code == REL_X:
                        acc_x += value * pan_speed() * sign
                    elif code == REL_Y:
                        acc_y += value * pan_speed() * sign
                else:
                    acc_x = 0.0
                    acc_y = 0.0

    try:
        fd.close()
    except Exception:
        pass


# touchcanvas plugin: touchpad pan deltas (screen px) while the touch gesture is held, same path as the mouse
TOUCH_SOCK = os.path.join(RUNTIME_DIR, "infinite-canvas-touch.sock")

def touch_receiver():
    global acc_x, acc_y
    try:
        os.unlink(TOUCH_SOCK)
    except OSError:
        pass
    s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    s.bind(TOUCH_SOCK)
    while True:
        try:
            dx, dy = (float(v) for v in s.recv(128).split()[:2])
        except Exception:
            continue
        with lock:
            if g_held("touch"):
                sign = -1 if read_inverted() else 1
                acc_x += dx * pan_speed() * sign
                acc_y += dy * pan_speed() * sign


_active_kbd_threads = {}
_active_mouse_threads = {}

def _inotify_setup():
    try:
        import ctypes
        libc = ctypes.CDLL(None, use_errno=True)
        fd = libc.inotify_init1(os.O_NONBLOCK | os.O_CLOEXEC)
        if fd < 0:
            return -1
        IN_ATTRIB, IN_CLOSE_WRITE, IN_MOVED_TO, IN_CREATE, IN_DELETE = 0x4, 0x8, 0x80, 0x100, 0x200
        ok = libc.inotify_add_watch(fd, b"/dev/input", IN_CREATE | IN_DELETE | IN_ATTRIB) >= 0
        libc.inotify_add_watch(fd, os.path.dirname(canvas_config.PATH).encode(), IN_CLOSE_WRITE | IN_MOVED_TO)
        if not ok:
            os.close(fd)
            return -1
        return fd
    except Exception:
        return -1

_inotify_fd = _inotify_setup()


def device_manager():
    """Starts a reader per new or reconnected device; scans faster for 20 s since dongles enumerate late."""
    WARMUP_DURATION = 20.0
    WARMUP_INTERVAL = 0.5
    start_time = time.time()

    while True:
        try:
            keyboards, mice = scan_devices()
            for registry, paths, target, label in ((_active_kbd_threads, keyboards, kbd_reader_device, "keyboard"),
                                                   (_active_mouse_threads, mice, mouse_reader_device, "mouse")):
                for path in paths:
                    t = registry.get(path)
                    if t is None or not t.is_alive():
                        nt = threading.Thread(target=target, args=(path,), daemon=True)
                        nt.start()
                        registry[path] = nt
                        print(f"[+] {label}: {path}", flush=True)
        except Exception as e:
            print(f"device_manager error: {e}", flush=True)
        try:
            load_gestures()
        except Exception as e:
            print(f"gestures error: {e}", flush=True)

        elapsed = time.time() - start_time
        if elapsed < WARMUP_DURATION or _inotify_fd < 0:
            time.sleep(WARMUP_INTERVAL if elapsed < WARMUP_DURATION else DEVICE_RESCAN_INTERVAL)
        else:
            # after warmup: rescan only when /dev/input or the config change (60 s safety net)
            if select.select([_inotify_fd], [], [], 60)[0]:
                time.sleep(0.3)   # udev sets node permissions right after creating them
                try:
                    os.read(_inotify_fd, 65536)
                except OSError:
                    pass

# One daemon per session: a second start exits
_instance_fd = open(os.path.join(RUNTIME_DIR, "infinite-canvas-daemon.lock"), "a+")
try:
    fcntl.flock(_instance_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError:
    print("infinite canvas daemon already running", flush=True)
    sys.exit(0)
_instance_fd.seek(0); _instance_fd.truncate(); _instance_fd.write(str(os.getpid())); _instance_fd.flush()

# Must exist before the mouse threads start
zoomer = CanvasZoom()

threading.Thread(target=device_manager, daemon=True).start()
if canvas_config.flag("general", "auto_layout", True):
    import auto_layout_mode
    threading.Thread(target=auto_layout_mode.main, daemon=True).start()
threading.Thread(target=monitor_window_drag, daemon=True).start()
# touchcanvas handles pan directly when the daemon cannot read modifiers.
if not native_input and list_devices():
    threading.Thread(target=touch_receiver, daemon=True).start()
elif os.path.exists(TOUCH_SOCK):
    os.unlink(TOUCH_SOCK)
WindowMagnet(drag_active, _magnet_wakes[0]).start()
ResizeMagnet(lambda: g_button("win_resize"), _magnet_wakes[1]).start()
print("Infinite canvas running", flush=True)

# ── Main loop: desktop pan + release inertia ──
samples = []            # (t, dx, dy) in logical px while dragging
was_dragging = False
glide_vx = 0.0; glide_vy = 0.0
glide_active = False
glide_seq = 0
glide_friction = INERTIA_FRICTION
rem_x = 0.0; rem_y = 0.0   # sub-pixel remainder kept across frames
last_t = time.monotonic()

def stop_glide():
    global glide_active, glide_vx, glide_vy
    glide_active = False
    glide_vx = 0.0
    glide_vy = 0.0

main_wake = _magnet_wakes[2]

while True:
    # idle (no pan, no glide): sleep until a modifier/button changes
    if not was_dragging and not glide_active and not g_button("pan"):
        main_wake.wait()
        main_wake.clear()
        last_t = time.monotonic()
    time.sleep(0.016)
    now = time.monotonic()
    dt = min(max(now - last_t, 0.001), 0.05)
    last_t = now

    with lock:
        active_drag = g_button("pan")
        dx = acc_x
        dy = acc_y
        acc_x = 0.0
        acc_y = 0.0
        seq = input_press_seq

    if active_drag:
        stop_glide()
        was_dragging = True
        # screen -> world px with the current zoom (re-read every frame, it may be animating)
        if dx or dy:
            zf = applied_zoom(canvas_state())
            dx /= zf
            dy /= zf
        samples.append((now, dx, dy))
        while samples and now - samples[0][0] > INERTIA_SAMPLE:
            samples.pop(0)
    else:
        if was_dragging:
            was_dragging = False
            vx = sum(sm[1] for sm in samples if now - sm[0] <= INERTIA_SAMPLE) / INERTIA_SAMPLE
            vy = sum(sm[2] for sm in samples if now - sm[0] <= INERTIA_SAMPLE) / INERTIA_SAMPLE
            samples.clear()
            sp = math.hypot(vx, vy)
            icfg = read_inertia_config()
            if icfg['enabled'] and sp >= INERTIA_MIN_START:
                if sp > INERTIA_MAX_SPEED:
                    vx *= INERTIA_MAX_SPEED / sp; vy *= INERTIA_MAX_SPEED / sp; sp = INERTIA_MAX_SPEED
                # total glide = v / friction, capped to the monitor width
                glide_friction = icfg['friction']
                cst = canvas_state()
                mon_w = (cst or {}).get('mon', [0, 0, 1920, 1080])[2] / applied_zoom(cst)
                max_d = mon_w * icfg['maxDist']   # world px
                if sp / glide_friction > max_d:
                    k = max_d * glide_friction / sp
                    vx *= k; vy *= k
                glide_vx, glide_vy = vx, vy
                glide_active = True
                glide_seq = seq
        if not glide_active:
            continue
        if seq != glide_seq:
            stop_glide()
            continue
        # exact integral of the exponential decay over this frame
        f = math.exp(-glide_friction * dt)
        dx = glide_vx * (1 - f) / glide_friction
        dy = glide_vy * (1 - f) / glide_friction
        glide_vx *= f
        glide_vy *= f
        if math.hypot(glide_vx, glide_vy) < INERTIA_MIN_SPEED:
            stop_glide()

    # drag and glide share the remainder so windows travel exactly as far as the parallax
    rem_x += dx
    rem_y += dy
    idx = int(round(rem_x))
    idy = int(round(rem_y))
    if idx == 0 and idy == 0:
        continue
    # another script is mid read-then-move: keep the remainder, retry next frame
    if not try_desktop_lock():
        continue
    try:
        if pan_canvas(idx, idy):
            rem_x -= idx
            rem_y -= idy
    except Exception:
        pass
    finally:
        release_desktop_lock()
