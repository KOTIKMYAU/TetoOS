#!/bin/sh
# Отдельные обои для экрана блокировки Hyprlock.
# Использование: set-lock-wallpaper.sh /путь/к/картинке [ШИРИНАxВЫСОТА]
# По умолчанию берётся разрешение текущего (сфокусированного) монитора.
set -eu

src="${1:?usage: set-lock-wallpaper.sh /path/to/image [WIDTHxHEIGHT]}"
[ -f "$src" ] || { echo "set-lock-wallpaper: not a file: $src" >&2; exit 1; }

target="${2:-}"
if [ -z "$target" ]; then
    target=$(hyprctl monitors -j 2>/dev/null | python3 -c '
import json, sys
try:
    monitors = json.load(sys.stdin)
except Exception:
    monitors = []
m = next((m for m in monitors if m.get("focused")), monitors[0] if monitors else None)
print("%sx%s" % (m["width"], m["height"]) if m else "2560x1440")
' 2>/dev/null) || target="2560x1440"
fi
[ -n "$target" ] || target="2560x1440"

out="$HOME/.config/hypr/assets/lock-wallpaper.png"
tmp="$out.tmp.$$"
trap 'rm -f -- "$tmp"' EXIT
mkdir -p "$(dirname "$out")"

if command -v magick >/dev/null 2>&1; then
    magick "$src" -auto-orient -resize "${target}^" -gravity center \
        -background '#d4e6a8' -extent "$target" -strip "png:$tmp"
else
    convert "$src" -auto-orient -resize "${target}^" -gravity center \
        -background '#d4e6a8' -extent "$target" -strip "png:$tmp"
fi

mv "$tmp" "$out"
chmod 644 "$out"

state="$HOME/.local/state/quickshell/lock-wallpaper-state.txt"
mkdir -p "$(dirname "$state")"
printf '%s' "$src" > "$state"

palette_script="$(dirname "$0")/lock-palette.sh"
if ! sh "$palette_script" "$out"; then
    echo "set-lock-wallpaper: keeping the previous lock-screen palette" >&2
fi

echo "Lock wallpaper updated: $out ($target)"
