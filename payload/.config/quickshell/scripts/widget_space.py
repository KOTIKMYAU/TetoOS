"""Measure the active floating window in screen coordinates, including Canvas zoom."""
import json
import os
import socket
import sys
import time

path = f"{os.environ['XDG_RUNTIME_DIR']}/hypr/{os.environ['HYPRLAND_INSTANCE_SIGNATURE']}/.socket.sock"


def request(command):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(1)
        sock.connect(path)
        sock.sendall(command.encode())
        with sock.makefile('rb') as stream:
            return stream.read().decode()


def geometry():
    result = request("[[BATCH]]j/activewindow;canvaszoom get")
    win, end = json.JSONDecoder().raw_decode(result)
    if not win.get("floating") or win.get("fullscreen") or win.get("pinned"):
        return None
    canvas = result[end:].strip()
    state = json.loads(canvas) if canvas.startswith("{") else {}
    mon = next((m for m in monitors if m["id"] == win["monitor"]), None)
    if not mon:
        return None
    if not state.get("active") or state["monitor"] != mon["name"]:
        state = {}
    z = state.get("zoom", 1)
    x = (win["at"][0] - mon["x"]) * z + state.get("tx", 0)
    return win, mon, z, state, x, win["size"][0] * z


def center(normalize):
    info = geometry()
    if not info:
        return
    win, mon, z, state, _, _ = info
    w, h = mon["width"], mon["height"]
    if mon["transform"] % 2:
        w, h = h, w
    w, h = w/mon["scale"], h/mon["scale"]
    top, bottom = mon["reserved"][1::2]
    width, height = win["size"]
    if normalize:
        width, height = round(.55*w/z), round(.70*h/z)
    else:
        width = min(width, int((w - 2*min(340, .22*w))/z))
    x = round(mon["x"] + (w/2-state.get("tx", 0))/z-width/2)
    y = round(mon["y"] + ((h+top-bottom)/2-state.get("ty", 0))/z-height/2)
    selector = 'window = "address:' + win["address"] + '", relative = false'
    cmds = []
    if [width, height] != win["size"]:
        cmds.append(f'dispatch hl.dsp.window.resize({{ {selector}, x = {width}, y = {height} }})')
    cmds.append(f'dispatch hl.dsp.window.move({{ {selector}, x = {x}, y = {y} }})')
    request("[[BATCH]]" + ";".join(cmds))


if __name__ == "__main__":
    monitors = json.loads(request("j/monitors"))
    if len(sys.argv) > 1:
        center(sys.argv[1] == "normalize")
    else:
        previous = None
        refresh = time.monotonic() + 10
        while True:
            try:
                if time.monotonic() >= refresh:
                    monitors = json.loads(request("j/monitors"))
                    refresh = time.monotonic() + 10
                info = geometry()
                rect = [info[1]["name"], round(info[4]), round(info[5])] if info else []
                if previous != rect:
                    print(json.dumps(rect), flush=True)
                    previous = rect
            except (OSError, ValueError, KeyError):
                pass
            time.sleep(.35)
