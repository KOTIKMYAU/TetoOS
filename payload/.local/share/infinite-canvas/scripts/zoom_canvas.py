#!/usr/bin/env python3
"""Canvas zoom via the canvaszoom plugin. Usage: zoom_canvas.py in|out|reset|get|+N|-N"""
import os
import sys
import time
import json
import threading
import subprocess

import canvas_config

RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")

_plugin_cache = None
_plugin_checked = 0.0


_SOCK = os.path.join(RUNTIME_DIR, "hypr", os.environ.get("HYPRLAND_INSTANCE_SIGNATURE", ""), ".socket.sock")


def _hypr(cmd):
    """Raw Hyprland IPC request (no hyprctl process per wheel step)."""
    import socket
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(1)
            s.connect(_SOCK)
            s.sendall(cmd.encode())
            out = b""
            while True:
                c = s.recv(65536)
                if not c:
                    break
                out += c
        return out.decode(errors="replace")
    except OSError:
        r = subprocess.run(["hyprctl"] + cmd.split(" "), capture_output=True, text=True, timeout=1)
        return r.stdout


def plugin_state():
    """{"zoom", "target", ...} from `canvaszoom get`, or None if not loaded."""
    try:
        d = json.loads(_hypr("canvaszoom get"))
        return d if isinstance(d, dict) and "zoom" in d else None
    except Exception:
        return None


def plugin_available():
    global _plugin_cache, _plugin_checked
    now = time.monotonic()
    if _plugin_cache is None or now - _plugin_checked > 5.0:
        _plugin_cache = plugin_state() is not None
        _plugin_checked = now
    return _plugin_cache


def plugin_cmd(*args):
    try:
        return _hypr("canvaszoom " + " ".join(map(str, args))).strip()
    except Exception:
        return ""


def plugin_zoom(current=True):
    d = plugin_state()
    if not d:
        return 1.0
    return float(d["zoom"] if current else d["target"])


def wheel_speed():
    return canvas_config.number("canvaszoom", "wheel_speed", 1.0, 0.1, 4.0)


def _fmt(v):
    return f"{v:.4f}".rstrip("0").rstrip(".")


class CanvasZoom:
    """Wheel zoom: only queues steps, the mouse thread must never wait on hyprctl."""
    def __init__(self):
        self._cv = threading.Condition()
        self._clicks = 0
        threading.Thread(target=self._run, daemon=True).start()

    def add_steps(self, clicks):
        if not clicks:
            return
        with self._cv:
            self._clicks += clicks
            self._cv.notify()

    def _run(self):
        while True:
            with self._cv:
                while not self._clicks:
                    self._cv.wait()
                n, self._clicks = self._clicks, 0
            try:
                if not plugin_available():
                    continue
                plugin_cmd("step", _fmt(n * wheel_speed()))
            except Exception:
                pass


if __name__ == "__main__":
    arg = sys.argv[1] if len(sys.argv) > 1 else "get"
    if not plugin_available():
        print("canvaszoom plugin not loaded", file=sys.stderr)
        sys.exit(1)
    if arg == "in":
        plugin_cmd("step", 1)
    elif arg == "out":
        plugin_cmd("step", -1)
    elif arg == "reset":
        plugin_cmd("reset")
    elif arg != "get":
        try:
            plugin_cmd("step", _fmt(float(arg)))
        except ValueError:
            print("usage: zoom_canvas.py in | out | reset | get | <+N/-N>")
            sys.exit(1)
    print(_fmt(plugin_zoom(current=False)))
