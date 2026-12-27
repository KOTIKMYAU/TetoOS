#!/usr/bin/env python3
"""hyprctl helpers for Hyprland >= 0.55, where dispatch takes Lua hl.dsp.* expressions."""
import subprocess
import json
import fcntl
from contextlib import contextmanager
import os
RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"  # per-user; /tmp is shared between users


def _run(args, timeout=2):
    return subprocess.run(["hyprctl"] + args, capture_output=True, text=True, timeout=timeout)


def hyprctl_json(args, timeout=2):
    r = _run(args + ["-j"], timeout=timeout)
    return json.loads(r.stdout) if r.stdout.strip() else None


def is_popup(window):
    if any((window.get(field) or "").startswith("notificationtoasts")
           for field in ("title", "initialTitle")):
        return True
    # Hyprland appends '*' to tags assigned by a window rule.
    return any(tag.rstrip("*") == "xwl_popup" for tag in window.get("tags", []))


# canvaszoom: screen = mon + z * (world - mon) + t; use world_monitors() for visible-area math
def canvas_zoom(timeout=1):
    """{"zoom", "tx", "ty", "active", "monitor"} of the cursor's monitor, or None without the plugin."""
    try:
        r = subprocess.run(["hyprctl", "canvaszoom", "get"], capture_output=True, text=True, timeout=timeout)
        d = json.loads(r.stdout) if r.stdout.strip().startswith("{") else None
    except Exception:
        return None
    return d


def logical_size(m):
    """(width, height) of a `monitors -j` entry in logical px."""
    sc = m.get("scale") or 1.0
    return m["width"] / sc, m["height"] / sc


def world_monitors(monitors=None):
    """`hyprctl monitors -j` with the zoomed monitor's rect replaced by its visible world area."""
    mons = monitors if monitors is not None else (hyprctl_json(["monitors"]) or [])
    z = canvas_zoom()
    if not z or not z.get("active"):
        return mons
    k, tx, ty = float(z.get("zoom", 1) or 1), float(z.get("tx", 0)), float(z.get("ty", 0))
    if abs(k - 1) < 1e-6 and abs(tx) < 1e-6 and abs(ty) < 1e-6:
        return mons
    out = []
    for m in mons:
        if m.get("name") == z.get("monitor"):
            m = dict(m)
            sc = m.get("scale") or 1.0
            w, h = m["width"] / sc, m["height"] / sc
            m["x"] = int(round(m["x"] - tx / k))
            m["y"] = int(round(m["y"] - ty / k))
            # keep the physical/logical ratio callers expect from "width"
            m["width"] = int(round(w / k * sc))
            m["height"] = int(round(h / k * sc))
            m["canvasZoom"] = k
        out.append(m)
    return out


# Held for every read-then-move cycle so scripts never read each other's half-applied moves
DESKTOP_LOCK_FILE = os.path.join(RUNTIME_DIR, "infinite-canvas.lock")


@contextmanager
def desktop_lock():
    fd = open(DESKTOP_LOCK_FILE, "w")
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        fd.close()


def dispatch(lua_expr, timeout=2):
    """Runs hyprctl dispatch '<lua_expr>' (a full hl.dsp.*(...) call)."""
    return _run(["dispatch", lua_expr], timeout=timeout)


def dispatch_async(lua_expr):
    subprocess.Popen(["hyprctl", "dispatch", lua_expr],
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def batch(lua_exprs, timeout=5):
    cmd = " ; ".join(f"dispatch {e}" for e in lua_exprs)
    return subprocess.run(["hyprctl", "--batch", cmd], capture_output=True, timeout=timeout)


def batch_async(lua_exprs):
    if not lua_exprs:
        return
    cmd = " ; ".join(f"dispatch {e}" for e in lua_exprs)
    subprocess.Popen(["hyprctl", "--batch", cmd],
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def toggle_floating_lua(address=None):
    w = f', window = "address:{address}"' if address else ""
    return f'hl.dsp.window.float({{ action = "toggle"{w} }})'

def toggle_floating(address=None):
    return dispatch(toggle_floating_lua(address))


def focus_window_lua(address):
    return f'hl.dsp.focus({{ window = "address:{address}" }})'

def focus_window(address):
    return dispatch(focus_window_lua(address))


def move_focus_lua(direction_lud):  # 'l' | 'r' | 'u' | 'd'
    return f'hl.dsp.focus({{ direction = "{direction_lud}" }})'

def move_focus(direction_lud):
    return dispatch(move_focus_lua(direction_lud))


def move_window_tiled_lua(direction_lud):
    return f'hl.dsp.window.move({{ direction = "{direction_lud}" }})'

def move_window_tiled(direction_lud):
    return dispatch(move_window_tiled_lua(direction_lud))


def exec_cmd_lua(cmd):
    escaped = cmd.replace('\\', '\\\\').replace('"', '\\"')
    return f'hl.dsp.exec_cmd("{escaped}")'


def move_window_exact_lua(x, y, address):
    return (f'hl.dsp.window.move({{ window = "address:{address}", '
            f'x = {int(x)}, y = {int(y)}, relative = false }})')

def move_window_exact(x, y, address, timeout=2):
    return dispatch(move_window_exact_lua(x, y, address), timeout=timeout)

def move_window_exact_async(x, y, address):
    dispatch_async(move_window_exact_lua(x, y, address))


def resize_window_exact_lua(w, h, address):
    return (f'hl.dsp.window.resize({{ window = "address:{address}", '
            f'x = {int(w)}, y = {int(h)}, relative = false }})')

def resize_window_exact(w, h, address, timeout=2):
    return dispatch(resize_window_exact_lua(w, h, address), timeout=timeout)
