#!/usr/bin/env python3
"""Match new and moved windows to the destination workspace's layout."""
import sys, os, socket, subprocess, json, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from hypr_ipc import toggle_floating, desktop_lock, is_popup
from floating_tile_toggle import load_state

# Window classes that are never counted or toggled
IGNORE_CLASSES = set()


def participates_in_layout(window):
    return (
        window.get('class', '') not in IGNORE_CLASSES
        and not window.get('pinned')
        and not is_popup(window)
        and not (window.get('class') == 'org.quickshell'
                 and window.get('title', '').startswith('Виджет — '))
    )

RETRY_DELAYS = (0.0, 0.05, 0.15)  # retry if the event beats "clients -j"


def get_socket2_path():
    sig = os.environ.get('HYPRLAND_INSTANCE_SIGNATURE')
    runtime = os.environ.get('XDG_RUNTIME_DIR') or f'/run/user/{os.getuid()}'
    if not sig:
        raise RuntimeError("HYPRLAND_INSTANCE_SIGNATURE is not set")
    return f'{runtime}/hypr/{sig}/.socket2.sock'


def get_clients():
    try:
        r = subprocess.run(['hyprctl', 'clients', '-j'],
                            capture_output=True, text=True, timeout=1)
        return json.loads(r.stdout)
    except Exception:
        return []


def normalize_address(addr):
    addr = addr.strip()
    return addr if addr.startswith('0x') else f'0x{addr}'


def decide_and_apply(new_address, destination_id=None):
    # Wait for the window outside the lock, then toggle atomically vs Super+D
    new_win = None
    for delay in RETRY_DELAYS:
        if delay:
            time.sleep(delay)
        clients = get_clients()
        new_win = next((w for w in clients if w.get('address') == new_address), None)
        if new_win is not None and (
            destination_id is None or new_win.get('workspace', {}).get('id') == destination_id
        ):
            break
    else:
        return  # the window closed or has already moved elsewhere

    if not participates_in_layout(new_win):
        return

    with desktop_lock():
        # Re-read inside the lock: floating_tile_toggle.py may have run meanwhile
        clients = get_clients()
        new_win = next((w for w in clients if w.get('address') == new_address), None)
        if new_win is None or not participates_in_layout(new_win):
            return

        workspace = new_win.get('workspace', {})
        ws_id = workspace.get('id')
        ws_name = workspace.get('name', '')
        if ws_id is None or ws_name == 'special' or ws_name.startswith('special:'):
            return
        if destination_id is not None and ws_id != destination_id:
            return

        others = [w for w in clients
                  if w.get('address') != new_address
                  and w.get('workspace', {}).get('id') == ws_id
                  and participates_in_layout(w)]

        state = load_state()
        workspace_key = str(ws_id)
        mode = state.get('__modes__', {}).get(workspace_key)
        if mode is None and workspace_key in state:
            mode = 'tiled'  # saved floating geometry means the workspace was tiled
        if mode is None:
            floating_count = sum(1 for w in others if w.get('floating'))
            tiled_count = len(others) - floating_count
            if floating_count == tiled_count and destination_id is None:
                return  # keep the application's default when opening a window
            mode = 'floating' if floating_count > tiled_count else 'tiled'

        should_be_floating = mode == 'floating'
        is_floating = bool(new_win.get('floating', False))

        if should_be_floating != is_floating:
            toggle_floating(new_address)


def listen_loop():
    path = get_socket2_path()
    buf = ''
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.connect(path)
        print(f"[auto_layout_mode] connected to {path}", flush=True)
        while True:
            data = s.recv(4096)
            if not data:
                raise ConnectionError("socket2 closed the connection")
            buf += data.decode('utf-8', errors='ignore')
            while '\n' in buf:
                line, buf = buf.split('\n', 1)
                event, _, payload = line.partition('>>')
                if event not in ('openwindow', 'movewindowv2'):
                    continue
                addr_raw, _, rest = payload.partition(',')
                if not addr_raw:
                    continue
                try:
                    destination_id = int(rest.split(',', 1)[0]) if event == 'movewindowv2' else None
                    decide_and_apply(normalize_address(addr_raw), destination_id)
                except Exception as e:
                    print(f"[auto_layout_mode] error handling {line!r}: {e}", flush=True)


def main():
    # reconnect if socket2 drops (e.g. Hyprland restarted)
    while True:
        try:
            listen_loop()
        except Exception as e:
            print(f"[auto_layout_mode] disconnected ({e}), retrying in 2s...", flush=True)
            time.sleep(2)


if __name__ == '__main__':
    main()
