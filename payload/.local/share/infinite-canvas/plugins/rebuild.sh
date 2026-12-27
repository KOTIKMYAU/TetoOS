#!/bin/bash
# Rebuilds the plugins against the installed Hyprland: rebuild.sh [--if-needed] [--load] (see README)
set -u
here="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
state="${XDG_DATA_HOME:-$HOME/.local/share}/infinite-canvas"
log="${XDG_CACHE_HOME:-$HOME/.cache}/infinite-canvas-build.log"
mkdir -p "$state" "$(dirname "$log")"

if_needed=0; load=0
for a in "$@"; do
    case "$a" in
        --if-needed) if_needed=1 ;;
        --load) load=1 ;;
    esac
done

# Headers/ABI the plugins compile against (works on any distro, -git builds included)
stamp="$(for p in hyprland hyprutils aquamarine hyprlang hyprgraphics hyprcursor hyprwire; do
    echo "$p $(pkg-config --modversion "$p" 2>/dev/null)"; done; Hyprland --version 2>/dev/null | head -1)"

notify() {  # notify <color> <msg>: Hyprland toast when a session is reachable
    echo "$2"
    if [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
        hyprctl notify -1 8000 "$1" "$2" >/dev/null 2>&1 || true
    fi
}

if (( if_needed )) && [ -f "$state/stamp" ] && [ "$(cat "$state/stamp")" = "$stamp" ]; then
    exit 0
fi

: > "$log"
fail=() built=()
for dir in "$here"/*/; do
    name="$(basename "$dir")"
    grep -qs '^install:' "$dir/Makefile" || continue
    echo "== $name" >> "$log"
    # -B: the Makefiles only depend on main.cpp, new headers alone would not trigger a build
    if make -B -C "$dir" install DEST="$state/lib" >> "$log" 2>&1 && make -C "$dir" clean >> "$log" 2>&1; then
        built+=("$name")
    else
        fail+=("$name")
    fi
done

if (( ${#fail[@]} )); then
    notify "rgb(ff5555)" "Infinite canvas: plugin build failed (${fail[*]}), see $log"
    exit 1
fi
printf '%s\n' "$stamp" > "$state/stamp"
echo "Plugins built: ${built[*]:-none}"

if (( load )) && (( ${#built[@]} )) && [ -n "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]; then
    hyprctl reload >/dev/null 2>&1 && notify "rgb(88cc88)" "Infinite canvas: plugins rebuilt and loaded"
fi
exit 0
