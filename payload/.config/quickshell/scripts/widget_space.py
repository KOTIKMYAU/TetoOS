"""Report the free left and right margins of each visible tiled workspace."""
import json
import os
import socket
import time

path = f"{os.environ['XDG_RUNTIME_DIR']}/hypr/{os.environ['HYPRLAND_INSTANCE_SIGNATURE']}/.socket.sock"


def request(command):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(1)
        sock.connect(path)
        sock.sendall(command.encode())
        with sock.makefile('rb') as stream:
            return stream.read().decode()


def margins(monitors, clients):
    result = {}
    for mon in monitors:
        workspace = mon["activeWorkspace"]["id"]
        width = round(mon["height" if mon["transform"] % 2 else "width"] / mon["scale"])
        left = right = width
        for win in clients:
            if (win["workspace"]["id"] != workspace or win["monitor"] != mon["id"]
                    or win["floating"] or win["hidden"] or not win["mapped"]):
                continue
            # Hyprland already reports window positions and sizes in logical pixels.
            x = win["at"][0] - mon["x"]
            end = x + win["size"][0]
            if end <= 0 or x >= width:
                continue
            left = min(left, max(0, x))
            right = min(right, max(0, width - end))
        if left != width:
            result[mon["name"]] = [left, right]
    return result


def snapshot():
    data = request("[[BATCH]]j/monitors;j/clients")
    monitors, end = json.JSONDecoder().raw_decode(data)
    return margins(monitors, json.loads(data[end:].strip()))


if __name__ == "__main__":
    previous = None
    while True:
        try:
            spaces = snapshot()
            if spaces != previous:
                print(json.dumps(spaces), flush=True)
                previous = spaces
        except (OSError, ValueError, KeyError, TypeError):
            pass
        time.sleep(.35)
