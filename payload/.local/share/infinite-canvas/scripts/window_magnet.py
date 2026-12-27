#!/usr/bin/env python3
"""Snap/align magnets between floating windows while Hyprland drags (WindowMagnet) or resizes (ResizeMagnet) them."""
import os
import json
import socket
import subprocess
import threading
import time

from hypr_ipc import move_window_exact_lua, resize_window_exact_lua
import canvas_config
RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"  # per-user; /tmp is shared between users

# Settings
GAP = 7  # visible px between snapped windows
GAP_INCLUDES_BORDER = True  # plus 2 x border_size so the VISIBLE gap is GAP

SNAP_DIST = 16  # px: snap zone (only while approaching)
BREAK_AWAY = 22  # px: pull needed to release
BREAK_INTO = 70  # px: push needed to go through the other window
REARM_DIST = 40  # px: distance before a released edge attracts again

ALIGN = True  # align edges with the snapped neighbour
ALIGN_SNAP = 10
ALIGN_BREAK = 28
ALIGN_REARM = 30

# True: a released edge may snap again right away; False: waits for REARM_DIST
RESNAP_ON_SEPARATE = True

NO_ANIM_WHILE_DRAG = True  # no_anim only on the dragged window

# config "magnet" section, re-read at drag start when changed; missing = defaults above
MOVE_ENABLED = True
RESIZE_ENABLED = True
_cfg_seen = None

# key -> (variables it sets, type, min, max)
_CFG_KEYS = {
    "move":       (("MOVE_ENABLED",), bool, None, None),
    "resize":     (("RESIZE_ENABLED",), bool, None, None),
    "gap":        (("GAP",), int, 0, 40),
    "snap":       (("SNAP_DIST", "R_SNAP_DIST"), int, 2, 60),
    "break_away": (("BREAK_AWAY", "R_BREAK_AWAY"), int, 2, 150),
    "break_into": (("BREAK_INTO", "R_BREAK_INTO"), int, 5, 300),
    "resnap":     (("RESNAP_ON_SEPARATE",), bool, None, None),
    "align":      (("ALIGN", "R_ALIGN"), bool, None, None),
    "no_anim":    (("NO_ANIM_WHILE_DRAG",), bool, None, None),
}


def reload_config():
    global _cfg_seen
    d = canvas_config.load().get("magnet", {})
    if d is _cfg_seen:
        return
    _cfg_seen = d
    d = dict(d)
    g = globals()
    if d.get("enabled") is False:
        g["MOVE_ENABLED"] = g["RESIZE_ENABLED"] = False
        d = {k: v for k, v in d.items() if k not in ("move", "resize")}
    for key, (names, typ, lo, hi) in _CFG_KEYS.items():
        v = d.get(key)
        if typ is bool:
            if not isinstance(v, bool):
                continue
        else:
            if isinstance(v, bool) or not isinstance(v, (int, float)):
                continue
            v = int(min(hi, max(lo, round(v))))
        for n in names:
            g[n] = v
            if n in _BASE:
                _BASE[n] = v
    if d.get("enabled") is True:
        g["MOVE_ENABLED"] = d.get("move", True) is not False
        g["RESIZE_ENABLED"] = d.get("resize", True) is not False
    log("config", {n: g[n] for ns, *_ in _CFG_KEYS.values() for n in ns})


# Canvas zoom: cursor maps to world px and thresholds are divided by z so the magnet feels the same
_ZOOMED_KEYS = ("SNAP_DIST", "BREAK_AWAY", "BREAK_INTO", "REARM_DIST", "ALIGN_SNAP", "ALIGN_BREAK", "ALIGN_REARM",
                "R_SNAP_DIST", "R_BREAK_AWAY", "R_BREAK_INTO", "R_REARM_DIST", "R_ALIGN_SNAP", "R_ALIGN_BREAK",
                "R_ALIGN_REARM", "R_ADJ_TOL")
_BASE = {}  # unscaled threshold values (defaults, then whatever the config sets)


def zoom_thresholds(z):
    g = globals()
    if not _BASE:
        for n in _ZOOMED_KEYS:
            _BASE[n] = g[n]
    z = z if z and z > 0 else 1.0
    for n in _ZOOMED_KEYS:
        g[n] = _BASE[n] / z


POLL = 0.003  # s between cursor reads while dragging
REFRESH_OTHERS = 0.05  # s between re-reads of the other windows (edge push moves them)
BEGIN_TRIES = 20  # ticks to find the dragged window
DEBUG = False


def log(*a):
    if DEBUG:
        print("[magnet]", *a, flush=True)


# Direct IPC over the Hyprland socket

def _opt(ipc, name, key):
    opt = ipc.j("getoption " + name)
    if isinstance(opt, dict) and isinstance(opt.get(key), (int, bool)):
        return opt[key]
    return None


def border_extent(ipc):
    """px a window's decorations stick out per side (border + doubleborder ring), mirroring its thickness()."""
    ext = max(0, _opt(ipc, "general:border_size", "int") or 0)
    if _opt(ipc, "plugin:doubleborder:enabled", "bool"):
        size = max(0, _opt(ipc, "plugin:doubleborder:border_size", "int") or 0)
        if size > 0:
            ext += size + max(0, _opt(ipc, "plugin:doubleborder:gap", "int") or 0)
    return ext

class HyprSocket:
    def __init__(self):
        rt = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
        sig = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE", "")
        self.path = f"{rt}/hypr/{sig}/.socket.sock"

    def request(self, msg):
        try:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.settimeout(0.25)
            s.connect(self.path)
            s.sendall(msg.encode())
            chunks = []
            while True:
                c = s.recv(65536)
                if not c:
                    break
                chunks.append(c)
            s.close()
            return b"".join(chunks).decode(errors="replace")
        except OSError:
            if msg.startswith("dispatch "):
                args = ["dispatch", msg[len("dispatch "):]]
            elif msg.startswith("j/"):
                args = msg[2:].split(" ", 1) + ["-j"]
            else:
                args = msg.split(" ", 1)
            try:
                r = subprocess.run(["hyprctl"] + args, capture_output=True, text=True, timeout=0.5)
                return r.stdout
            except Exception:
                return ""

    def j(self, cmd):
        out = self.request("j/" + cmd).strip()
        if not out or out[0] not in "[{":
            return None
        try:
            return json.loads(out)
        except ValueError:
            return None

    def dispatch(self, expr):
        return self.request("dispatch " + expr)

    def tiled_drag(self):
        # livedrag reports tiled windows being dragged; leave them alone (no_anim makes the drop jump)
        return "tiled_drag 1" in self.request("livedrag")

    # canvas zoom
    _zoom = None  # (z, tx, ty) or None when the plugin isn't loaded
    _zoom_t = 0.0
    _mons = []
    _mons_t = 0.0

    _zoom_anim = False
    canvas = None  # last full `canvaszoom get` dict

    def zoom_state(self, max_age=0.1):
        """(z, tx, ty) actually drawn, or None (no plugin or zoom not applied); never cached while animating."""
        now = time.monotonic()
        if self._zoom_anim or now - self._zoom_t > max_age:
            self._zoom_t = now
            z = None
            self._zoom_anim = False
            out = self.request("canvaszoom get").strip()
            if out.startswith("{"):
                try:
                    d = json.loads(out)
                    self.canvas = d
                    self._zoom_anim = bool(d.get("animating"))
                    if d.get("active"):
                        z = (float(d["zoom"]), float(d.get("tx", 0)), float(d.get("ty", 0)))
                except (ValueError, KeyError, TypeError):
                    z = None
            self._zoom = z
        return self._zoom

    def baked(self):
        """(bx, by): total px the plugin's bake() has moved windows by, or None."""
        self.zoom_state(0.0)
        d = self.canvas
        if not d or "bx" not in d:
            return None
        return (float(d["bx"]), float(d["by"]))

    # The plugin pins these edges (world px) during Hyprland's drag so the window never flickers
    def edge_lock(self, addr, l=None, t=None, r=None, b=None):
        f = lambda v: "-" if v is None else str(int(round(v)))
        out = self.request(f"canvaszoom lock {addr} {f(l)} {f(t)} {f(r)} {f(b)}").strip()
        return out == "ok"

    def edge_unlock(self):
        self.request("canvaszoom lock clear")

    def zoom(self):
        z = self.zoom_state(0.0)
        return z[0] if z else 1.0

    def cursor_world(self):
        """cursorpos mapped from screen to world px (identity without zoom)."""
        cur = self.j("cursorpos")
        if not cur:
            return cur
        z = self.zoom_state()
        if not z or (abs(z[0] - 1) < 1e-6 and abs(z[1]) < 1e-6 and abs(z[2]) < 1e-6):
            return cur
        now = time.monotonic()
        if now - self._mons_t > 2.0 or not self._mons:
            self._mons_t = now
            self._mons = [(m["x"], m["y"], m["width"] / (m.get("scale") or 1), m["height"] / (m.get("scale") or 1))
                          for m in (self.j("monitors") or [])]
        mx, my = 0, 0
        for (x, y, w, h) in self._mons:
            if x <= cur["x"] < x + w and y <= cur["y"] < y + h:
                mx, my = x, y
                break
        zz, tx, ty = z
        return {"x": mx + (cur["x"] - mx - tx) / zz, "y": my + (cur["y"] - my - ty) / zz}

    def dispatch_many(self, exprs):
        """Several commands in ONE request: Hyprland applies them in the same event."""
        if len(exprs) == 1:
            return self.dispatch(exprs[0])
        out = self.request("[[BATCH]]" + ";".join("dispatch " + e for e in exprs))
        if not out:
            for e in exprs:
                self.dispatch(e)
        return out


def _rect(at, size):
    return {"l": at[0], "t": at[1], "r": at[0] + size[0], "b": at[1] + size[1]}


# Per-window no_anim; value forms tried in order, the first accepted one is remembered
_NOANIM_VALUES = [("true", "false"), ("1", "0"), ('"on"', '"off"')]


def clear_stale_noanim(ipc):
    """Drops no_anim left on windows by a previous daemon (killed mid-drag): they would close without animation."""
    for c in ipc.j("clients") or []:
        addr = c.get("address")
        if addr and ipc.request(f"getprop address:{addr} no_anim").strip() == "true":
            ipc.dispatch(f'hl.dsp.window.set_prop({{ prop = "no_anim", value = 0, window = "address:{addr}" }})')
            print("[magnet] cleared stale no_anim on", addr, flush=True)


class NoAnim:
    def __init__(self, ipc):
        self.ipc = ipc
        self.variant = None  # index that worked
        self.broken = False
        self.on_addr = None
        self.pending_off = set()  # resets Hyprland didn't confirm (socket timeout); retried until accepted

    def _set(self, addr, value):
        expr = (f'hl.dsp.window.set_prop({{ prop = "no_anim", value = {value}, '
                f'window = "address:{addr}" }})')
        out = (self.ipc.dispatch(expr) or "").strip().lower()
        return out == "ok" or out.startswith("ok")

    def enable(self, addr):
        if self.on_addr and self.on_addr != addr:
            self.disable()
        if self.broken or not NO_ANIM_WHILE_DRAG:
            return
        tries = [self.variant] if self.variant is not None else range(len(_NOANIM_VALUES))
        for i in tries:
            if self._set(addr, _NOANIM_VALUES[i][0]):
                self.variant = i
                self.on_addr = addr
                log("no_anim active with", _NOANIM_VALUES[i][0])
                return
        self.broken = True
        print("[magnet] Hyprland rejected set_prop no_anim; the magnet still works "
              "but animated (may look jumpy).", flush=True)

    def disable(self):
        if self.on_addr and self.variant is not None:
            self.pending_off.add(self.on_addr)
        self.on_addr = None
        self.flush()

    def flush(self):
        if not self.pending_off:
            return
        for addr in list(self.pending_off):
            if self._set(addr, _NOANIM_VALUES[self.variant][1]):
                self.pending_off.discard(addr)
        if self.pending_off:
            # closed windows reject set_prop: stop retrying those
            alive = {c.get("address") for c in self.ipc.j("clients") or []}
            if alive:
                self.pending_off &= alive

def _idle_wait(self):
    # Sleeps until the next modifier/button change; polls while no_anim restores are pending
    if self.wake is not None and not self.noanim.pending_off:
        self.wake.wait()
        self.wake.clear()
    else:
        time.sleep(0.016)


class WindowMagnet:
    def __init__(self, is_dragging, wake=None):
        self.is_dragging = is_dragging
        self.wake = wake  # threading.Event set on input changes; None = poll
        self.ipc = HyprSocket()
        self.noanim = NoAnim(self.ipc)
        self._reset()

    def start(self):
        threading.Thread(target=lambda: (clear_stale_noanim(self.ipc), self._run()), daemon=True).start()
        return self

    _idle = _idle_wait

    def _disarm(self, key):
        if not RESNAP_ON_SEPARATE:
            self.disarmed.add(key)

    # state
    def _reset(self):
        self.active = False
        self.gave_up = False
        self.tries = 0
        self.addr = None
        self.ws = None
        self.w = self.h = 0
        self.grab = (0, 0)
        self.gap = GAP
        self.others = []
        self.others_t = 0.0
        self.snap = {"x": None, "y": None}  # snapped candidate per axis
        self.prev_s = {}  # key -> signed distance on the previous tick
        self.disarmed = set()  # keys that don't attract until moved away
        self.last_intended = None
        self.last_target = None
        self.use_lock = True  # plugin edge lock; False = fallback (dispatch moves)
        self.last_lock = None
        self.locked_ever = False
        self.baked0 = None

    def _run(self):
        while True:
            try:
                if self.is_dragging():
                    if not self.active and not self.gave_up:
                        self._begin()
                    if self.active:
                        self._tick()
                    time.sleep(POLL)
                else:
                    if self.active or self.gave_up:
                        try:
                            self._end()
                        finally:
                            if self.active or self.gave_up:  # _end raised: never leave no_anim on
                                self.noanim.disable()
                                self._reset()
                    self.noanim.flush()
                    self._idle()
            except Exception as e:
                log("error:", e)
                time.sleep(0.05)

    # drag start
    def _begin(self):
        if self.tries == 0:
            reload_config()
            zoom_thresholds(self.ipc.zoom())
            if not MOVE_ENABLED:
                self.gave_up = True
                return
        self.tries += 1
        if self.tries > BEGIN_TRIES:
            self.gave_up = True
            return
        cur = self.ipc.cursor_world()
        aw = self.ipc.j("activewindow")
        if not cur or not aw or not aw.get("address"):
            return
        if not aw.get("floating") or aw.get("fullscreen") or self.ipc.tiled_drag():
            self.gave_up = True
            return
        r = _rect(aw["at"], aw["size"])
        m = 12 / self.ipc.zoom()
        if not (r["l"] - m <= cur["x"] <= r["r"] + m and r["t"] - m <= cur["y"] <= r["b"] + m):
            return

        self.gap = GAP + 2 * border_extent(self.ipc) if GAP_INCLUDES_BORDER else GAP

        self.addr = aw["address"]
        self.ws = (aw.get("workspace") or {}).get("id")
        self.w, self.h = aw["size"]
        self.grab = (cur["x"] - aw["at"][0], cur["y"] - aw["at"][1])
        self._refresh_others()

        # Edges already snapped don't hold the window when pulling it away.
        x0, y0 = aw["at"]
        for axis, val in (("x", x0), ("y", y0)):
            for c in self._gap_cands(axis, x0, y0):
                s = (val - c["pos"]) * c["out"]
                if abs(s) <= SNAP_DIST:
                    self._disarm(c["key"])
                self.prev_s[c["key"]] = s
            for c in self._align_cands(axis, None):
                if abs(val - c["pos"]) <= ALIGN_SNAP:
                    self._disarm(c["key"])

        self.baked0 = self.ipc.baked()
        self.noanim.enable(self.addr)
        self.active = True
        log("drag", self.addr, "gap", self.gap, "desarmados", self.disarmed)

    def _refresh_others(self):
        self.others_t = time.monotonic()
        out = []
        for c in self.ipc.j("clients") or []:
            if c.get("address") == self.addr:
                continue
            if not c.get("floating") or not c.get("mapped", True) or c.get("hidden"):
                continue
            if (c.get("workspace") or {}).get("id") != self.ws:
                continue
            rr = _rect(c["at"], c["size"])
            rr["addr"] = c["address"]
            out.append(rr)
        self.others = out

    # candidates
    def _gap_cands(self, axis, ix, iy):
        """Edges to snap to with GAP. 'out' = direction away from the neighbour."""
        w, h, g, S = self.w, self.h, self.gap, SNAP_DIST
        res = []
        for o in self.others:
            a = o["addr"]
            if axis == "x":
                if iy < o["b"] + S and iy + h > o["t"] - S:  # share a vertical band
                    res.append({"pos": o["l"] - g - w, "out": -1, "key": (a, "L"), "o": a})
                    res.append({"pos": o["r"] + g,     "out": +1, "key": (a, "R"), "o": a})
            else:
                if ix < o["r"] + S and ix + w > o["l"] - S:  # share a horizontal band
                    res.append({"pos": o["t"] - g - h, "out": -1, "key": (a, "T"), "o": a})
                    res.append({"pos": o["b"] + g,     "out": +1, "key": (a, "B"), "o": a})
        return res

    def _align_cands(self, axis, only_addr):
        w, h = self.w, self.h
        res = []
        for o in self.others:
            if only_addr is not None and o["addr"] != only_addr:
                continue
            a = o["addr"]
            if axis == "x":
                res.append({"pos": o["l"],     "key": (a, "aL")})
                res.append({"pos": o["r"] - w, "key": (a, "aR")})
            else:
                res.append({"pos": o["t"],     "key": (a, "aT")})
                res.append({"pos": o["b"] - h, "key": (a, "aB")})
        return res

    # gap magnet axis (snap / release)
    def _gap_axis(self, axis, value, cands):
        prev = self.prev_s
        new_prev = {}
        snap = self.snap[axis]
        result = None

        for c in cands:
            s = (value - c["pos"]) * c["out"]
            new_prev[c["key"]] = s
            if c["key"] in self.disarmed and abs(s) > REARM_DIST:
                self.disarmed.discard(c["key"])

        # still snapped?
        if snap is not None and snap.get("kind") == "gap":
            cur = next((c for c in cands if c["key"] == snap["key"]), None)
            if cur is not None:
                s = new_prev[cur["key"]]
                if -BREAK_INTO <= s <= BREAK_AWAY:
                    result = dict(cur, kind="gap")
                else:
                    self._disarm(cur["key"])  # released: doesn't attract again
                    log(axis, "suelta", cur["key"], "s=", s)
            # cur is None: slid off the edge, release without disarming

        # snap to something new? only while approaching
        if result is None:
            best, bd = None, None
            for c in cands:
                k = c["key"]
                if k in self.disarmed or k not in prev:
                    continue
                s, ps = new_prev[k], prev[k]
                approaching = RESNAP_ON_SEPARATE or s < ps
                in_zone = -SNAP_DIST <= s <= SNAP_DIST
                crossed = ps > 0 and s <= 0 and s >= -BREAK_INTO
                if approaching and (in_zone or crossed):
                    d = abs(s)
                    if bd is None or d < bd:
                        best, bd = c, d
            if best is not None:
                result = dict(best, kind="gap")
                log(axis, "pega", best["key"])

        # update this axis' distances (keep the other axis')
        for k in [k for k in prev if k[1] in (("L", "R") if axis == "x" else ("T", "B"))]:
            if k not in new_prev:
                del prev[k]
        prev.update(new_prev)
        return result

    # alignment axis (only next to the neighbour snapped on the other axis)
    def _align_axis(self, axis, value, neighbor):
        snap = self.snap[axis]
        cands = self._align_cands(axis, neighbor) if (ALIGN and neighbor) else []

        for c in self._align_cands(axis, None):
            if c["key"] in self.disarmed and abs(value - c["pos"]) > ALIGN_REARM:
                self.disarmed.discard(c["key"])

        if snap is not None and snap.get("kind") == "align":
            cur = next((c for c in cands if c["key"] == snap["key"]), None)
            if cur is not None:
                if abs(value - cur["pos"]) <= ALIGN_BREAK:
                    return dict(cur, kind="align")
                self._disarm(cur["key"])
        best, bd = None, None
        for c in cands:
            if c["key"] in self.disarmed:
                continue
            d = abs(value - c["pos"])
            if d <= ALIGN_SNAP and (bd is None or d < bd):
                best, bd = c, d
        return dict(best, kind="align") if best else None

    # every drag tick
    def _tick(self):
        cur = self.ipc.cursor_world()
        if not cur:
            return
        ix = int(round(cur["x"] - self.grab[0]))
        iy = int(round(cur["y"] - self.grab[1]))

        if time.monotonic() - self.others_t > REFRESH_OTHERS:
            self._refresh_others()

        was_snapped = self.snap["x"] is not None or self.snap["y"] is not None

        gx = self._gap_axis("x", ix, self._gap_cands("x", ix, iy))
        gy = self._gap_axis("y", iy, self._gap_cands("y", ix, iy))

        # Align on the axis without a gap snap, only with the neighbour snapped on the other axis.
        sx = gx if gx else self._align_axis("x", ix, gy["o"] if gy else None)
        sy = gy if gy else self._align_axis("y", iy, gx["o"] if gx else None)
        self.snap["x"], self.snap["y"] = sx, sy

        fx = sx["pos"] if sx else ix
        fy = sy["pos"] if sy else iy
        snapped = sx is not None or sy is not None
        target = (int(fx), int(fy))

        if self.use_lock:
            key = (sx["pos"] if sx else None, sy["pos"] if sy else None)
            if snapped:
                if key != self.last_lock:
                    if self.ipc.edge_lock(self.addr, l=key[0], t=key[1]):
                        self.last_lock = key
                        self.locked_ever = True
                    else:
                        self.use_lock = False  # old plugin: fall back below
            elif self.last_lock is not None:
                self.ipc.edge_unlock()
                self.last_lock = None
            if self.use_lock:
                self.last_target = target if snapped else None
                self.last_intended = (ix, iy)
                return

        if snapped:
            if (ix, iy) != self.last_intended or target != self.last_target:
                self.ipc.dispatch(move_window_exact_lua(target[0], target[1], self.addr))
            self.last_target = target
        else:
            if was_snapped:
                self.ipc.dispatch(move_window_exact_lua(ix, iy, self.addr))
            self.last_target = None
        self.last_intended = (ix, iy)

    # drag end
    def _end(self):
        # The plugin lock already drops on the snap; fallback re-applies, shifted by any bake() on release
        if self.active and self.last_target is not None and not self.locked_ever:
            t, addr = self.last_target, self.addr
            time.sleep(0.03)
            b0, b1 = self.baked0, self.ipc.baked()
            if b0 and b1:
                t = (t[0] + b1[0] - b0[0], t[1] + b1[1] - b0[1])
            self.ipc.dispatch(move_window_exact_lua(t[0], t[1], addr))
            log("drop pegada en", t)
        self.noanim.disable()
        self._reset()


# Resize magnet (Super+right drag): only moving edges snap, same rules as moving

R_SNAP_DIST = 16
R_BREAK_AWAY = 22
R_BREAK_INTO = 70
R_REARM_DIST = 40
R_ALIGN = True
R_ALIGN_SNAP = 10
R_ALIGN_BREAK = 28
R_ALIGN_REARM = 30
R_MIN_SIZE = 40  # minimum px never crossed when correcting
R_ADJ_TOL = 3  # px to count two windows as side by side


class ResizeMagnet:
    def __init__(self, is_resizing, wake=None):
        self.is_resizing = is_resizing
        self.wake = wake  # threading.Event set on input changes; None = poll
        self.ipc = HyprSocket()
        self.noanim = NoAnim(self.ipc)
        self._reset()

    def start(self):
        threading.Thread(target=self._run, daemon=True).start()
        return self

    _idle = _idle_wait

    def _disarm(self, key):
        if not RESNAP_ON_SEPARATE:
            self.disarmed.add(key)

    def _reset(self):
        self.active = False
        self.gave_up = False
        self.tries = 0
        self.addr = None
        self.ws = None
        self.r0 = None  # rectangle at start
        self.c0 = (0, 0)  # cursor at start
        self.ex = self.ey = None  # moving edges: "l"/"r" and "t"/"b"
        self.gap = GAP
        self.others = []
        self.others_t = 0.0
        self.snap = {"x": None, "y": None}
        self.prev_s = {}
        self.disarmed = set()
        self.last_cursor = None
        self.last_rect = None
        self.use_lock = True
        self.last_lock = None
        self.locked_ever = False
        self.baked0 = None

    def _run(self):
        while True:
            try:
                if self.is_resizing():
                    if not self.active and not self.gave_up:
                        self._begin()
                    if self.active:
                        self._tick()
                    time.sleep(POLL)
                else:
                    if self.active or self.gave_up:
                        try:
                            self._end()
                        finally:
                            if self.active or self.gave_up:  # _end raised: never leave no_anim on
                                self.noanim.disable()
                                self._reset()
                    self.noanim.flush()
                    self._idle()
            except Exception as e:
                log("resize error:", e)
                time.sleep(0.05)

    # start
    def _begin(self):
        if self.tries == 0:
            reload_config()
            zoom_thresholds(self.ipc.zoom())
            if not RESIZE_ENABLED:
                self.gave_up = True
                return
        self.tries += 1
        if self.tries > BEGIN_TRIES:
            self.gave_up = True
            return
        cur = self.ipc.cursor_world()
        aw = self.ipc.j("activewindow")
        if not cur or not aw or not aw.get("address"):
            return
        if not aw.get("floating") or aw.get("fullscreen"):
            self.gave_up = True
            return
        r = _rect(aw["at"], aw["size"])
        m = 12 / self.ipc.zoom()
        if not (r["l"] - m <= cur["x"] <= r["r"] + m and r["t"] - m <= cur["y"] <= r["b"] + m):
            return

        self.gap = GAP + 2 * border_extent(self.ipc) if GAP_INCLUDES_BORDER else GAP

        # general:resize_corner: 0 = nearest the cursor, 1 TL, 2 TR, 3 BR, 4 BL
        corner = 0
        opt = self.ipc.j("getoption general:resize_corner")
        if isinstance(opt, dict) and isinstance(opt.get("int"), int):
            corner = opt["int"]
        if corner == 1:
            self.ex, self.ey = "l", "t"
        elif corner == 2:
            self.ex, self.ey = "r", "t"
        elif corner == 3:
            self.ex, self.ey = "r", "b"
        elif corner == 4:
            self.ex, self.ey = "l", "b"
        else:
            cx = (r["l"] + r["r"]) / 2
            cy = (r["t"] + r["b"]) / 2
            self.ex = "l" if cur["x"] < cx else "r"
            self.ey = "t" if cur["y"] < cy else "b"

        self.addr = aw["address"]
        self.ws = (aw.get("workspace") or {}).get("id")
        self.r0 = dict(r)
        self.c0 = (cur["x"], cur["y"])
        self._refresh_others()

        # Edges already snapped/aligned don't hold when pulling away.
        for axis, edge in (("x", self.ex), ("y", self.ey)):
            val = r[edge]
            for c in self._gap_cands(edge, r):
                sd = (val - c["pos"]) * c["out"]
                self.prev_s[c["key"]] = sd
                if abs(sd) <= R_SNAP_DIST:
                    self._disarm(c["key"])
            for c in self._align_cands(edge, None):
                if abs(val - c["pos"]) <= R_ALIGN_SNAP:
                    self._disarm(c["key"])

        self.baked0 = self.ipc.baked()
        self.noanim.enable(self.addr)
        self.active = True
        log("resize", self.addr, "esquina", self.ex, self.ey, "desarmados", self.disarmed)

    def _refresh_others(self):
        self.others_t = time.monotonic()
        out = []
        for c in self.ipc.j("clients") or []:
            if c.get("address") == self.addr:
                continue
            if not c.get("floating") or not c.get("mapped", True) or c.get("hidden"):
                continue
            if (c.get("workspace") or {}).get("id") != self.ws:
                continue
            rr = _rect(c["at"], c["size"])
            rr["addr"] = c["address"]
            out.append(rr)
        self.others = out

    # rectangle the user wants
    def _intended(self, cur):
        dx = cur["x"] - self.c0[0]
        dy = cur["y"] - self.c0[1]
        r = dict(self.r0)
        if self.ex == "r":
            r["r"] = max(r["l"] + R_MIN_SIZE, self.r0["r"] + dx)
        else:
            r["l"] = min(r["r"] - R_MIN_SIZE, self.r0["l"] + dx)
        if self.ey == "b":
            r["b"] = max(r["t"] + R_MIN_SIZE, self.r0["b"] + dy)
        else:
            r["t"] = min(r["b"] - R_MIN_SIZE, self.r0["t"] + dy)
        return {k: int(round(v)) for k, v in r.items()}

    # candidates for a moving edge
    def _gap_cands(self, edge, r):
        """edge: 'l','r','t','b'. 'out' = direction in which the gap grows."""
        g, S = self.gap, R_SNAP_DIST
        res = []
        for o in self.others:
            a = o["addr"]
            if edge in ("l", "r"):
                if not (r["t"] < o["b"] + S and r["b"] > o["t"] - S):
                    continue
                if edge == "r" and r["l"] < o["l"]:
                    res.append({"pos": o["l"] - g, "out": -1, "key": (a, "rL"), "o": a})
                if edge == "l" and r["r"] > o["r"]:
                    res.append({"pos": o["r"] + g, "out": +1, "key": (a, "lR"), "o": a})
            else:
                if not (r["l"] < o["r"] + S and r["r"] > o["l"] - S):
                    continue
                if edge == "b" and r["t"] < o["t"]:
                    res.append({"pos": o["t"] - g, "out": -1, "key": (a, "bT"), "o": a})
                if edge == "t" and r["b"] > o["b"]:
                    res.append({"pos": o["b"] + g, "out": +1, "key": (a, "tB"), "o": a})
        return res

    def _align_cands(self, edge, neighbors):
        res = []
        for o in self.others:
            if neighbors is not None and o["addr"] not in neighbors:
                continue
            res.append({"pos": o[edge], "key": (o["addr"], "a" + edge)})
        return res

    def _side_neighbors(self, axis, r):
        """Neighbours snapped side by side for the aligned axis ('y': left/right ones, 'x': above/below ones)."""
        g, T = self.gap, R_ADJ_TOL
        res = set()
        for o in self.others:
            if axis == "y":
                if (abs(r["l"] - (o["r"] + g)) <= T or abs(r["r"] - (o["l"] - g)) <= T) \
                        and r["t"] < o["b"] and r["b"] > o["t"]:
                    res.add(o["addr"])
            else:
                if (abs(r["t"] - (o["b"] + g)) <= T or abs(r["b"] - (o["t"] - g)) <= T) \
                        and r["l"] < o["r"] and r["r"] > o["l"]:
                    res.add(o["addr"])
        return res

    # snap / release on one edge
    def _gap_edge(self, axis, value, cands):
        prev = self.prev_s
        new_prev = {}
        snap = self.snap[axis]
        result = None
        for c in cands:
            sd = (value - c["pos"]) * c["out"]
            new_prev[c["key"]] = sd
            if c["key"] in self.disarmed and abs(sd) > R_REARM_DIST:
                self.disarmed.discard(c["key"])

        if snap is not None and snap.get("kind") == "gap":
            cur = next((c for c in cands if c["key"] == snap["key"]), None)
            if cur is not None:
                sd = new_prev[cur["key"]]
                if -R_BREAK_INTO <= sd <= R_BREAK_AWAY:
                    result = dict(cur, kind="gap")
                else:
                    self._disarm(cur["key"])

        if result is None:
            best, bd = None, None
            for c in cands:
                k = c["key"]
                if k in self.disarmed or k not in prev:
                    continue
                sd, ps = new_prev[k], prev[k]
                approaching = RESNAP_ON_SEPARATE or sd < ps
                in_zone = -R_SNAP_DIST <= sd <= R_SNAP_DIST
                crossed = ps > 0 and sd <= 0 and sd >= -R_BREAK_INTO
                if approaching and (in_zone or crossed):
                    if bd is None or abs(sd) < bd:
                        best, bd = c, abs(sd)
            if best is not None:
                result = dict(best, kind="gap")
                log("resize", axis, "pega", best["key"])

        mine = ("rL", "lR") if axis == "x" else ("bT", "tB")
        for k in [k for k in prev if k[1] in mine and k not in new_prev]:
            del prev[k]
        prev.update(new_prev)
        return result

    # align an edge with the side neighbour
    def _align_edge(self, axis, edge, value, neighbors):
        snap = self.snap[axis]
        cands = self._align_cands(edge, neighbors) if (R_ALIGN and neighbors) else []
        for c in self._align_cands(edge, None):
            if c["key"] in self.disarmed and abs(value - c["pos"]) > R_ALIGN_REARM:
                self.disarmed.discard(c["key"])
        if snap is not None and snap.get("kind") == "align":
            cur = next((c for c in cands if c["key"] == snap["key"]), None)
            if cur is not None:
                if abs(value - cur["pos"]) <= R_ALIGN_BREAK:
                    return dict(cur, kind="align")
                self._disarm(cur["key"])
        best, bd = None, None
        for c in cands:
            if c["key"] in self.disarmed:
                continue
            d = abs(value - c["pos"])
            if d <= R_ALIGN_SNAP and (bd is None or d < bd):
                best, bd = c, d
        return dict(best, kind="align") if best else None

    # every tick
    def _tick(self):
        cur = self.ipc.cursor_world()
        if not cur:
            return
        if time.monotonic() - self.others_t > REFRESH_OTHERS:
            self._refresh_others()

        want = self._intended(cur)
        was_snapped = self.snap["x"] is not None or self.snap["y"] is not None

        gx = self._gap_edge("x", want[self.ex], self._gap_cands(self.ex, want))
        gy = self._gap_edge("y", want[self.ey], self._gap_cands(self.ey, want))

        rect = dict(want)
        if gx:
            rect[self.ex] = gx["pos"]
        if gy:
            rect[self.ey] = gy["pos"]

        sx = gx or self._align_edge("x", self.ex, want[self.ex], self._side_neighbors("x", rect))
        if sx:
            rect[self.ex] = sx["pos"]
        sy = gy or self._align_edge("y", self.ey, want[self.ey], self._side_neighbors("y", rect))
        if sy:
            rect[self.ey] = sy["pos"]
        self.snap["x"], self.snap["y"] = sx, sy

        # never smaller than the minimum
        if rect["r"] - rect["l"] < R_MIN_SIZE or rect["b"] - rect["t"] < R_MIN_SIZE:
            rect = want
            sx = sy = None
            self.snap["x"] = self.snap["y"] = None

        snapped = sx is not None or sy is not None
        ckey = (int(cur["x"]), int(cur["y"]))
        if self.use_lock:
            edges = {}
            if sx is not None:
                edges[self.ex] = rect[self.ex]
            if sy is not None:
                edges[self.ey] = rect[self.ey]
            key = tuple(sorted(edges.items()))
            if snapped:
                if key != self.last_lock:
                    if self.ipc.edge_lock(self.addr, **edges):
                        self.last_lock = key
                        self.locked_ever = True
                    else:
                        self.use_lock = False
            elif self.last_lock is not None:
                self.ipc.edge_unlock()
                self.last_lock = None
            if self.use_lock:
                self.last_rect = rect if snapped else None
                self.last_cursor = ckey
                return
        if snapped:
            if ckey != self.last_cursor or rect != self.last_rect:
                self._apply(rect)
            self.last_rect = rect
        else:
            if was_snapped:
                self._apply(want)
            self.last_rect = None
        self.last_cursor = ckey

    def _apply(self, r):
        w, h = r["r"] - r["l"], r["b"] - r["t"]
        # Pin top-left too: outside a drag Hyprland resizes around the center
        exprs = [resize_window_exact_lua(w, h, self.addr),
                 move_window_exact_lua(r["l"], r["t"], self.addr)]
        self.ipc.dispatch_many(exprs)

    def _end(self):
        if self.active and self.last_rect is not None and not self.locked_ever:
            r = dict(self.last_rect)
            time.sleep(0.03)
            b0, b1 = self.baked0, self.ipc.baked()
            if b0 and b1:
                dx, dy = b1[0] - b0[0], b1[1] - b0[1]
                r = {"l": r["l"] + dx, "r": r["r"] + dx, "t": r["t"] + dy, "b": r["b"] + dy}
            self._apply(r)
            log("resize suelta pegada en", r)
        self.noanim.disable()
        self._reset()


if __name__ == "__main__":
    print("This module is started from infinite_desktop_core.py (see docstring).")