#!/usr/bin/env python3
# Infinite canvas settings in ~/.config/hypr/infinite-canvas.lua (reader + line-based writer)
import json
import os
import re
import sys
import time

PATH = os.environ.get("INFINITE_CANVAS_CONFIG") or os.path.expanduser("~/.config/hypr/infinite-canvas.lua")

# Defaults (and the order/comments of a freshly written file)
DEFAULTS = [
    ("general", "Window rules and binds added by the Hyprland glue", [
        ("all_floating", True, "every new window opens floating (the canvas only moves floating windows)"),
        ("auto_layout", True, "new windows tile on workspaces where most windows are tiled"),
        ("mouse_binds", True, "add the window drag/resize mouse binds from `gestures` (false if you bind them yourself)"),
        ("hide_default_wallpaper", True, "no Hyprland logo/wallpaper peeking through while zooming"),
    ]),
    ("gestures", "Modifiers held for each gesture (bind syntax, false = off); read by the daemon and the glue", [
        ("pan", "SUPER ALT", "mouse move pans the canvas"),
        ("zoom", "SUPER", "mouse wheel zooms"),
        ("touch", "SUPER ALT", "touchpad pan/pinch (touchcanvas)"),
        ("drag", "SUPER", "left drag moves a window, pans at the monitor edge; on empty desktop = drawterm"),
        ("resize", "SUPER", "right drag resizes a window"),
    ]),
    ("keys", "Keyboard binds (false = off)", [
        ("zoom_in", "SUPER + SPACE + X", None),
        ("zoom_out", "SUPER + SPACE + Z", None),
        ("zoom_reset", "SUPER + SPACE + C", None),
        ("tile_toggle", "SUPER + D", "tile / float the whole workspace (positions and zoom come back)"),
        ("nav_left", "SUPER + left", "pan to the next window in that direction"),
        ("nav_right", "SUPER + right", None),
        ("nav_up", "SUPER + up", None),
        ("nav_down", "SUPER + down", None),
        ("move_left", "SUPER + SHIFT + left", "move the window (floating) or swap it (tiled)"),
        ("move_right", "SUPER + SHIFT + right", None),
        ("move_up", "SUPER + SHIFT + up", None),
        ("move_down", "SUPER + SHIFT + down", None),
        ("resize_left", "SUPER + CTRL + left", "resize the floating window"),
        ("resize_right", "SUPER + CTRL + right", None),
        ("resize_up", "SUPER + CTRL + up", None),
        ("resize_down", "SUPER + CTRL + down", None),
    ]),
    ("canvas", "Canvas pan (infinite_desktop_core.py)", [
        ("pan_speed", 1.6, "canvas px per mouse px"),
        ("invert_pan", False, "reverse the pan direction"),
        ("inertia", True, "glide on release"),
        ("inertia_time", 1.0, "s until the glide stops (0.3-2)"),
        ("inertia_max", 0.6, "max glide distance, fraction of the monitor width (0.2-1)"),
    ]),
    ("magnet", "Floating windows snap together while dragging (window_magnet.py)", [
        ("enabled", True, None),
        ("move", True, "while moving"),
        ("resize", True, "while resizing"),
        ("resnap", True, "a released edge may snap again right away"),
        ("align", True, "align edges with the neighbour"),
        ("no_anim", True, "no animation on the dragged window"),
        ("gap", 7, "px between snapped windows (0-30)"),
        ("snap", 16, "snap distance px (4-40)"),
        ("break_away", 22, "pull px to separate (5-80)"),
        ("break_into", 70, "push px to overlap (20-150)"),
    ]),
    ("canvaszoom", "canvaszoom plugin: render-side zoom of the windows", [
        ("wheel_speed", 1.0, "wheel zoom speed multiplier (0.25-3)"),
        ("key_speed", 1.0, "keyboard zoom speed multiplier (0.25-3)"),
        ("eat_wheel", True, "the zoom wheel does not scroll the window under the cursor"),
        ("step", 1.12, "zoom factor per wheel click"),
        ("min", 0.2, None),
        ("max", 10.0, None),
        ("speed", 16.0, "zoom animation, 1/s (higher = faster)"),
        ("tiled_speed", 9.0, "reset animation when a workspace becomes tiled, 1/s"),
        ("toggle_handoff", True, "tiled<->floating toggle keeps the windows' look"),
        ("pan_smooth", True, "spring on canvas pans"),
        ("pan_stiffness", 140.0, None),
        ("pan_damping", 16.0, None),
        ("blur_fix", True, "draw blur at the zoomed window box"),
    ]),
    ("doubleborder", "doubleborder plugin: second border outside the normal one", [
        ("enabled", False, None),
        ("border_size", 6, "px"),
        ("gap", 0, "px between both borders"),
        ("active_only", False, "only the focused window shows it (fades)"),
        ("active_color", "rgba(ffffff88)", None),
        ("inactive_color", "rgba(ffffff44)", None),
        ("gap_color", "rgba(00000000)", "fill between the borders"),
    ]),
    ("livedrag", "livedrag plugin: tiled windows reflow live while dragging", [
        ("enabled", True, None),
        ("master_mode", "shift", '"shift": the others slide one slot | "swap": trade places with the hovered one'),
        ("dwindle_mode", "shift", None),
        ("resize", True, "dragged window takes the size of the slot it will land in"),
    ]),
    ("drawterm", "drawterm plugin: drag on the empty desktop (gestures.drag) draws a rectangle, a terminal opens in it", [
        ("enabled", True, None),
        ("command", "kitty", 'anything: "foot", "alacritty", "kitty --hold btop"...'),
        ("color", "rgb(000000)", "rectangle colour"),
        ("opacity", 0.4, None),
        ("rounding", -1, "-1 = like the windows"),
        ("blur", False, None),
        ("min_size", 40, "smaller rectangles (px) open nothing"),
        ("inset", -1, "px kept for the border, -1 = general:border_size"),
        ("floating", True, "open floating exactly over the rectangle"),
    ]),
    ("touchcanvas", "touchcanvas plugin: touchpad pan/pinch on the canvas (gestures.touch)", [
        ("enabled", True, None),
        ("pan", True, "1 finger moves the canvas"),
        ("scroll_pan", True, "2-finger scroll moves it too"),
        ("pinch", True, "pinch zooms at the cursor"),
        ("pan_speed", 1.0, None),
        ("pinch_speed", 1.0, None),
        ("hud", True, "gesture box"),
        ("hud_position", "bottom-right", "top-left, top-right, bottom-left, bottom-right, top-center, bottom-center"),
        ("hud_margin", 20, None),
        ("hud_scale", 1.0, None),
        ("hud_hold", 900, "ms the box stays after the last event"),
        ("color", "rgb(000000)", None),
        ("opacity", 0.55, None),
        ("rounding", -1, "-1 = like the windows"),
        ("blur", False, None),
        ("fg", "rgb(ffffff)", None),
    ]),
]


def defaults():
    return {sec: {k: v for k, v, _ in keys} for sec, _, keys in DEFAULTS}


# ── Lua data subset: return { key = value, ["k"] = v, { array }, "str", 'str', 1.5, true, false, nil } ──
_TOK = re.compile(r"""\s+|--\[(=*)\[.*?\]\1\]|--[^\n]*|(?P<s>"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')|(?P<n>-?(?:0x[0-9a-fA-F]+|\d+\.?\d*(?:[eE][-+]?\d+)?|\.\d+))|(?P<w>[A-Za-z_]\w*)|(?P<p>[{}\[\]=,;])""", re.S)


def _tokens(text):
    pos, out = 0, []
    while pos < len(text):
        m = _TOK.match(text, pos)
        if not m:
            raise ValueError(f"bad char at {pos}")
        pos = m.end()
        if m.group("s") is not None:
            out.append(("s", _unquote(m.group("s"))))
        elif m.group("n") is not None:
            t = m.group("n")
            out.append(("v", int(t, 16) if t.lower().startswith(("0x", "-0x")) else (float(t) if any(c in t for c in ".eE") else int(t))))
        elif m.group("w") is not None:
            w = m.group("w")
            out.append(("v", {"true": True, "false": False, "nil": None}[w]) if w in ("true", "false", "nil") else ("w", w))
        elif m.group("p") is not None:
            out.append(("p", m.group("p")))
    return out


def _unquote(s):
    body = s[1:-1]
    return re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), body)


def _parse_value(toks, i):
    kind, val = toks[i]
    if kind == "p" and val == "{":
        return _parse_table(toks, i + 1)
    if kind in ("s", "v"):
        return val, i + 1
    raise ValueError(f"unexpected {val!r}")


def _parse_table(toks, i):
    d, arr = {}, []
    while True:
        kind, val = toks[i]
        if kind == "p" and val == "}":
            return (d if d or not arr else arr), i + 1
        if kind == "w" and toks[i + 1] == ("p", "="):
            v, i = _parse_value(toks, i + 2)
            d[val] = v
        elif kind == "p" and val == "[":
            k, i = _parse_value(toks, i + 1)
            if toks[i] != ("p", "]") or toks[i + 1] != ("p", "="):
                raise ValueError("bad [key]")
            v, i = _parse_value(toks, i + 2)
            d[k] = v
        else:
            v, i = _parse_value(toks, i)
            arr.append(v)
        if toks[i][0] == "p" and toks[i][1] in (",", ";"):
            i += 1


def parse(text):
    toks = _tokens(text)
    if not toks or toks[0] != ("w", "return"):
        raise ValueError("expected `return {`")
    v, _ = _parse_value(toks, 1)
    if not isinstance(v, dict):
        raise ValueError("expected a table")
    return v


_cache = {"key": None, "data": None, "checked": 0.0}
RECHECK = 0.25  # s between stat() calls in long-running daemons


def load(path=PATH):
    # Defaults merged with the file; the last good read is kept while the file is broken or mid-write.
    now = time.monotonic()
    if _cache["data"] is not None and now - _cache["checked"] < RECHECK:
        return _cache["data"]
    _cache["checked"] = now
    try:
        st = os.stat(path)
        key = (st.st_mtime_ns, st.st_size)
    except OSError:
        key = None
    if _cache["data"] is not None and key == _cache["key"]:
        return _cache["data"]
    data = defaults()
    if key is not None:
        try:
            with open(path, encoding="utf-8") as f:
                user = parse(f.read())
        except (OSError, ValueError, IndexError, KeyError):
            return _cache["data"] if _cache["data"] is not None else data
        for sec, vals in user.items():
            if isinstance(vals, dict):
                data.setdefault(sec, {}).update(vals)
    _cache.update(key=key, data=data)
    return data


def get(section, key, default=None):
    return load().get(section, {}).get(key, default)


def number(section, key, default, lo=None, hi=None):
    v = get(section, key, default)
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        v = default
    if lo is not None:
        v = max(lo, v)
    if hi is not None:
        v = min(hi, v)
    return v


def flag(section, key, default):
    v = get(section, key, default)
    return v if isinstance(v, bool) else default


# ── Writing: values are replaced line by line, comments and unknown keys stay ──
def lua_value(v):
    if isinstance(v, bool):
        return "true" if v else "false"
    if v is None:
        return "nil"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, float):
        return repr(round(v, 6))
    s = str(v).replace("\\", "\\\\").replace("'", "\\'").replace("\n", "\\n")
    return f"'{s}'"


def _line(indent, key, value, comment):
    return f"{indent}{key} = {lua_value(value)},{'  -- ' + comment if comment else ''}"


def template():
    out = ["-- Infinite canvas settings: Hyprland reloads when this file is saved, the scripts re-read it.",
           "return {"]
    for sec, desc, keys in DEFAULTS:
        out.append(f"    -- {desc}")
        out.append(f"    {sec} = {{")
        out += [_line("        ", k, v, c) for k, v, c in keys]
        out.append("    },")
    out.append("}")
    return "\n".join(out) + "\n"


def _depth_delta(line):
    code = re.sub(r"""--.*$|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'""", "", line)
    return code.count("{") - code.count("}")


def apply_updates(text, updates):
    lines = text.split("\n")
    for sec, vals in updates.items():
        start = end = None
        depth = 0
        for i, ln in enumerate(lines):
            if depth == 1 and start is None and re.match(rf"\s*{re.escape(sec)}\s*=\s*{{", ln):
                start = i
            depth += _depth_delta(ln)
            if start is not None and i > start and depth == 1:
                end = i
                break
            if start == i and depth == 1:  # one-line section
                end = i
                break
        if start is None:
            close = max(i for i, ln in enumerate(lines) if ln.strip().startswith("}"))
            new = [f"    {sec} = {{"] + [_line("        ", k, v, None) for k, v in vals.items()] + ["    },"]
            lines[close:close] = new
            continue
        if end == start:  # expand `sec = { ... },` to lines
            raise ValueError(f"section {sec} is on one line; split it into lines first")
        for k, v in vals.items():
            pat = re.compile(rf"^(\s*){re.escape(k)}(\s*=\s*)(?:\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'|[^,]*?)(\s*,?\s*(?:--.*)?)$")
            for j in range(start + 1, end):
                m = pat.match(lines[j])
                if m:
                    tail = m.group(3) if "," in m.group(3) else "," + m.group(3)
                    lines[j] = f"{m.group(1)}{k}{m.group(2)}{lua_value(v)}{tail}"
                    break
            else:
                lines[end:end] = [_line("        ", k, v, None)]
                end += 1
    return "\n".join(lines)


def write_updates(updates, path=PATH):
    # Returns True if the file changed. Written in place: Hyprland's watcher follows the inode.
    try:
        with open(path, encoding="utf-8") as f:
            old = f.read()
    except FileNotFoundError:
        old = None
    base = old if old is not None else template()
    new = apply_updates(base, updates)
    parse(new)  # never write something Hyprland can't load
    if new == old:
        return False
    with open(path, "w", encoding="utf-8") as f:
        f.write(new)
    return True


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else "get"
    if cmd == "get":
        print(json.dumps(load(), separators=(",", ":")))
    elif cmd == "set" and len(sys.argv) > 2:
        upd = json.loads(sys.argv[2])
        if not isinstance(upd, dict):
            sys.exit("set: expected {section: {key: value}}")
        print("changed" if write_updates({s: v for s, v in upd.items() if isinstance(v, dict)}) else "same")
    elif cmd == "init":
        if not os.path.exists(PATH):
            write_updates({})
            print("created")
    else:
        sys.exit("usage: canvas_config.py get | set '{\"section\": {\"key\": value}}' | init")


if __name__ == "__main__":
    main()
