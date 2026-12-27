#!/usr/bin/env python3
"""Centers a floating window by panning its workspace (or focuses a tiled one) for bars/launchers. Usage: focus_window.py <address>"""

import sys
import os
import socket

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hypr_ipc import world_monitors, logical_size, hyprctl_json, move_window_exact_lua, batch, focus_window, dispatch, desktop_lock
RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"

# Optional parallax hook (see infinite_desktop_core.py)
PARALLAX_SOCK = os.path.join(RUNTIME_DIR, "infinite-canvas-parallax.sock")


def notify_parallax(dx, dy):
    if dx == 0 and dy == 0:
        return
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
        s.setblocking(False)
        s.sendto(f"{dx} {dy}".encode(), PARALLAX_SOCK)
        s.close()
    except OSError:
        pass


def get_monitor_center():
    for m in world_monitors() or []:
        if m.get("focused"):
            w, h = logical_size(m)
            return int(m["x"] + w / 2), int(m["y"] + h / 2)
    return 960, 540


def focus_keeping_cursor(address, exprs=None, after_pan=None):
    # Hyprland warps the cursor on focus: put it back afterwards
    pos = hyprctl_json(["cursorpos"])
    try:
        if exprs:
            batch(exprs)
        if after_pan:
            after_pan()
        focus_window(address)
    finally:
        if pos:
            dispatch(f'hl.dsp.cursor.move({{ x = {int(pos["x"])}, y = {int(pos["y"])} }})')


def main():
    if len(sys.argv) < 2 or not sys.argv[1]:
        print("Usage: focus_window.py <address> [--no-pan]")
        sys.exit(1)
    address = sys.argv[1]
    if not address.startswith("0x"):
        address = "0x" + address

    with desktop_lock():
        clients = hyprctl_json(["clients"]) or []
        target = next((w for w in clients if w.get("address") == address), None)
        if not target or not target.get("floating") or "--no-pan" in sys.argv[2:]:
            focus_keeping_cursor(address)
            return

        ws_id = target.get("workspace", {}).get("id")
        floating = [w for w in clients if w.get("floating") and w.get("workspace", {}).get("id") == ws_id]

        cx, cy = get_monitor_center()
        dx = cx - (target["at"][0] + target["size"][0] // 2)
        dy = cy - (target["at"][1] + target["size"][1] // 2)
        exprs = [move_window_exact_lua(w["at"][0] + dx, w["at"][1] + dy, w["address"]) for w in floating]

        # parallax only for the visible workspace
        same_ws = (hyprctl_json(["activeworkspace"]) or {}).get("id") == ws_id
        focus_keeping_cursor(address, exprs, (lambda: notify_parallax(dx, dy)) if same_ws else None)


if __name__ == "__main__":
    main()
