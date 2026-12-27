#!/usr/bin/env python3
"""Toggles the workspace between tiled (layout-aware order) and floating (saved geometry and zoom come back)."""

import subprocess
import json
import sys
import os
import fcntl
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hypr_ipc import (hyprctl_json, toggle_floating_lua, move_window_exact_lua,
                       resize_window_exact_lua, focus_window_lua, move_window_tiled_lua,
                       batch, desktop_lock, is_popup)
RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"  # per-user; /tmp is shared between users

LOCK_FILE  = os.path.join(RUNTIME_DIR, "floating_tile_toggle.lock")
STATE_FILE = os.path.join(RUNTIME_DIR, "floating_tile_state.json")

def load_state():
    try:
        with open(STATE_FILE) as f:
            return json.load(f)
    except Exception:
        return {}

def save_state(state):
    with tempfile.NamedTemporaryFile(mode="w", dir=RUNTIME_DIR, delete=False) as f:
        temporary_path = f.name
        try:
            json.dump(state, f, indent=2)
            f.close()
            os.replace(temporary_path, STATE_FILE)
        finally:
            if os.path.exists(temporary_path):
                os.unlink(temporary_path)

def clear_state(workspace_id):
    state = load_state()
    state.pop(str(workspace_id), None)
    state.get("__zoom__", {}).pop(str(workspace_id), None)
    state.setdefault("__modes__", {})[str(workspace_id)] = "floating"
    save_state(state)


# Floating positions are world px for one zoom: save it and restore via `canvaszoom handoff` in the same batch
def canvas_zoom_now():
    """Zoom drawn right now (1 when not applied), or None without the plugin."""
    try:
        r = subprocess.run(["hyprctl", "canvaszoom", "get"], capture_output=True, text=True, timeout=1)
        d = json.loads(r.stdout)
    except Exception:
        return None
    if not isinstance(d, dict) or "zoom" not in d:
        return None
    return float(d["zoom"]) if d.get("active") else 1.0


# True if the master stack comes out reversed (depends on master:new_on_top)
MASTER_STACK_REVERSE = False



def get_current_layout():
    info = hyprctl_json(["getoption", "general:layout"]) or {}
    return (info.get("str") or "dwindle").strip().lower()

def get_master_orientation():
    info = hyprctl_json(["getoption", "master:orientation"]) or {}
    return (info.get("str") or "left").strip().lower()


def _center(w):
    return (w["at"][0] + w["size"][0] / 2.0, w["at"][1] + w["size"][1] / 2.0)

def _dist2(a, b):
    return (a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2

# "reading" (rows by Y, left to right in each row) or "proximity" (nearest-neighbour chain)
DWINDLE_ORDER_STRATEGY = "reading"

# Max Y distance between centers to share a row (fraction of average height)
DWINDLE_ROW_TOLERANCE_FRAC = 0.6


def order_by_proximity(windows):
    """Greedy nearest-neighbour chain starting at the top-left window."""
    if not windows:
        return []
    remaining = list(windows)
    remaining.sort(key=lambda w: (_center(w)[0], _center(w)[1]))
    ordered = [remaining.pop(0)]
    while remaining:
        last_c = _center(ordered[-1])
        idx = min(range(len(remaining)), key=lambda i: _dist2(last_c, _center(remaining[i])))
        ordered.append(remaining.pop(idx))
    return ordered


def order_by_reading(windows, row_tolerance_frac=DWINDLE_ROW_TOLERANCE_FRAC):
    """Groups windows into rows by center Y, rows top to bottom, each row left to right."""
    if not windows:
        return []
    if len(windows) == 1:
        return list(windows)

    heights = [w["size"][1] for w in windows if w["size"][1] > 0]
    avg_h = (sum(heights) / len(heights)) if heights else 100
    threshold = avg_h * row_tolerance_frac

    rows = []
    for w in sorted(windows, key=lambda w: _center(w)[1]):
        cy = _center(w)[1]
        for row in rows:
            row_avg_y = row["y_sum"] / len(row["members"])
            if abs(cy - row_avg_y) <= threshold:
                row["members"].append(w)
                row["y_sum"] += cy
                break
        else:
            rows.append({"members": [w], "y_sum": cy})

    rows.sort(key=lambda row: row["y_sum"] / len(row["members"]))

    ordered = []
    for row in rows:
        row["members"].sort(key=lambda w: _center(w)[0])
        ordered.extend(row["members"])
    return ordered


def order_for_dwindle(windows):
    if DWINDLE_ORDER_STRATEGY == "proximity":
        return order_by_proximity(windows)
    return order_by_reading(windows)


DWINDLE_CORRECTION_PASS = False  # optional dwindle order fix with swaps (slow: extra hyprctl round trips)

def _swap_direction(w_from, w_to):
    """Direction (l/r/u/d) to move w_from towards w_to."""
    ca, cb = _center(w_from), _center(w_to)
    dx, dy = cb[0] - ca[0], cb[1] - ca[1]
    if abs(dx) >= abs(dy):
        return "r" if dx > 0 else "l"
    return "d" if dy > 0 else "u"

def correct_dwindle_order(workspace_id, desired_addrs):
    """Fixes the dwindle order with swaps, re-reading the real state after each one."""
    desired_index = {addr: i for i, addr in enumerate(desired_addrs)}
    n = len(desired_addrs)
    max_swaps = n * (n - 1)

    for _ in range(max_swaps):
        tiled = get_tiled_windows(workspace_id)
        actual = order_by_reading([w for w in tiled if w["address"] in desired_index])
        actual_addrs = [w["address"] for w in actual]

        swapped = False
        for i in range(len(actual) - 1):
            a_addr, b_addr = actual_addrs[i], actual_addrs[i + 1]
            if desired_index[a_addr] > desired_index[b_addr]:
                wa, wb = actual[i], actual[i + 1]
                direction = _swap_direction(wa, wb)
                batch([focus_window_lua(a_addr), move_window_tiled_lua(direction)], timeout=3)
                swapped = True
                break  # re-read real positions before comparing again

        if not swapped:
            print(f"  dwindle order fixed and consistent ({len(actual_addrs)} windows)")
            return
    print(f"  warning: hit the {max_swaps} swap cap without fully converging, check the result")


# Master: the window closest to the master side goes first, the rest form the stack

def order_for_master(windows, orientation):
    if len(windows) <= 1:
        return list(windows)

    cx = lambda w: _center(w)[0]
    cy = lambda w: _center(w)[1]

    if orientation in ("right",):
        master_key, master_reverse = cx, True  # master on the right: rightmost first
        stack_key = cy  # stack top to bottom
    elif orientation in ("top",):
        master_key, master_reverse = cy, False  # master on top: topmost first
        stack_key = cx  # stack left to right
    elif orientation in ("bottom",):
        master_key, master_reverse = cy, True  # master at the bottom: bottommost first
        stack_key = cx
    else:  # "left" (Hyprland default), "center" approximated
        master_key, master_reverse = cx, False  # master on the left: leftmost first
        stack_key = cy

    by_master_side = sorted(windows, key=master_key, reverse=master_reverse)
    master_w = by_master_side[0]
    stack_ws = [w for w in windows if w is not master_w]
    stack_ws.sort(key=stack_key, reverse=MASTER_STACK_REVERSE)

    return [master_w] + stack_ws



def get_active_workspace():
    ws = hyprctl_json(["activeworkspace"])
    return ws["id"] if ws else None

def get_floating_windows(workspace_id):
    clients = hyprctl_json(["clients"]) or []
    return [
        w for w in clients
        if w.get("floating") and not is_popup(w)
        and w.get("workspace", {}).get("id") == workspace_id
    ]

def get_tiled_windows(workspace_id):
    """Tiled regular windows on the workspace."""
    clients = hyprctl_json(["clients"]) or []
    return [
        w for w in clients
        if not w.get("floating") and not is_popup(w)
        and w.get("workspace", {}).get("id") == workspace_id
    ]

def saved_geometry(window, positions):
    position = positions.get(window["address"])
    if not position:
        return None
    if position.get("pid") is not None and position["pid"] != window.get("pid"):
        return None
    if "initialClass" in position:
        window_class = window.get("initialClass") or window.get("class", "")
        if position["initialClass"] != window_class:
            return None
    elif position.get("class") != window.get("class", ""):
        return None
    return position


def tile_floating_windows(workspace_id):
    """Saves geometry and tiles every floating window, all inside desktop_lock."""
    with desktop_lock():
        windows = get_floating_windows(workspace_id)
        if not windows:
            print("No floating windows on the active workspace.")
            return False

        positions = {}
        for w in windows:
            positions[w["address"]] = {
                "x": w["at"][0],
                "y": w["at"][1],
                "w": w["size"][0],
                "h": w["size"][1],
                "class": w.get("class", ""),
                "initialClass": w.get("initialClass") or w.get("class", ""),
                "pid": w.get("pid"),
            }

        state = load_state()
        state[str(workspace_id)] = positions
        state.setdefault("__modes__", {})[str(workspace_id)] = "tiled"
        z = canvas_zoom_now()
        if z is not None:
            state.setdefault("__zoom__", {})[str(workspace_id)] = z
        save_state(state)

        # each window is focused right before its toggle
        layout = get_current_layout()
        if layout == "master":
            orientation = get_master_orientation()
            ordered = order_for_master(windows, orientation)
            print(f"Layout master (orientation={orientation}). Tiling in order: "
                  + " -> ".join(w.get("class") or w["address"] for w in ordered))
        else:
            ordered = order_for_dwindle(windows)
            print(f"Layout {layout} (order={DWINDLE_ORDER_STRATEGY}). Saved {len(positions)} windows. "
                  f"Tiling in order: " + " -> ".join(w.get("class") or w["address"] for w in ordered))

        exprs = []
        for w in ordered:
            exprs.append(focus_window_lua(w["address"]))
            exprs.append(toggle_floating_lua(w["address"]))

        # Capture geometry and zoom before resetting the canvas view for tiling.
        if z is not None:
            subprocess.run(["hyprctl", "canvaszoom", "handoff", "1.0"], capture_output=True, timeout=2)
        batch(exprs, timeout=5).check_returncode()

        if layout != "master" and DWINDLE_CORRECTION_PASS and len(ordered) > 1:
            correct_dwindle_order(workspace_id, [w["address"] for w in ordered])

        return True


def restore_floating_windows(workspace_id):
    """Floats every tiled window, restoring saved geometry or keeping the current one."""
    with desktop_lock():
        state = load_state()
        saved_positions = state.get(str(workspace_id), {})
        saved_zoom = state.get("__zoom__", {}).get(str(workspace_id))

        tiled = get_tiled_windows(workspace_id)

        if not tiled:
            print("No tiled windows to restore.")
            clear_state(workspace_id)
            return False

        positions = {}
        for w in tiled:
            position = saved_geometry(w, saved_positions)
            if position:
                positions[w["address"]] = position

        with_saved = len(positions)
        print(f"Restoring {len(tiled)} windows to floating "
              f"({with_saved} with their saved position, {len(tiled) - with_saved} "
              f"keeping their tiled geometry)...")

        # Step 1: float all in one batch at the zoom the positions belong to (saved, or 1 for tiled geometry)
        toggle_exprs = [toggle_floating_lua(w["address"]) for w in tiled]
        want_zoom = None
        if canvas_zoom_now() is not None:
            if positions and saved_zoom:
                want_zoom = saved_zoom
            elif not positions:
                want_zoom = 1.0
        if want_zoom is None:
            batch(toggle_exprs, timeout=5).check_returncode()
        else:
            cmd = " ; ".join([f"dispatch {e}" for e in toggle_exprs] + [f"canvaszoom handoff {want_zoom:.6f}"])
            subprocess.run(["hyprctl", "--batch", cmd], capture_output=True, check=True, timeout=5)
            print(f"canvas zoom -> {want_zoom:.3f}")

        # Step 2: resize, then move, in separate batches so the final position is exact
        resize_exprs = []
        move_exprs = []
        for w in tiled:
            addr = w["address"]
            pos = positions.get(addr)
            if pos:
                x, y = pos["x"], pos["y"]
                w2, h2 = pos.get("w"), pos.get("h")
                source = "saved"
            else:
                x, y = w["at"][0], w["at"][1]
                w2, h2 = w["size"][0], w["size"][1]
                source = "tiled"
            if w2 and h2:
                resize_exprs.append(resize_window_exact_lua(w2, h2, addr))
            move_exprs.append(move_window_exact_lua(x, y, addr))
            print(f"  {pos.get('class', addr) if pos else w.get('class', addr)} "
                  f"-> ({x}, {y}) [{w2}x{h2}] ({source})")

        if resize_exprs:
            batch(resize_exprs, timeout=5).check_returncode()
        if move_exprs:
            batch(move_exprs, timeout=5).check_returncode()

        clear_state(workspace_id)
        return True


def main():
    # Lock file: exit quietly if another instance is running
    lock_fd = open(LOCK_FILE, "w")
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("Another instance is already running, ignoring.")
        sys.exit(0)

    try:
        workspace_id = get_active_workspace()
        if workspace_id is None:
            print("Error: could not get the active workspace.")
            sys.exit(1)

        # Any floating window means tile them all; otherwise float the tiled ones
        floating = get_floating_windows(workspace_id)
        if floating:
            tile_floating_windows(workspace_id)
        else:
            tiled = get_tiled_windows(workspace_id)
            if tiled:
                restore_floating_windows(workspace_id)
            else:
                print("No windows on the active workspace.")
    finally:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
        lock_fd.close()

if __name__ == "__main__":
    main()
