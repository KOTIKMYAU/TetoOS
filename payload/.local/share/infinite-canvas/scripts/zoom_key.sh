#!/usr/bin/env bash
# Keyboard canvas zoom: zoom_key.sh in|out|reset (plain bash, binds repeat ~25/s)
conf="${INFINITE_CANVAS_CONFIG:-$HOME/.config/hypr/infinite-canvas.lua}"

# 0.2 wheel clicks per key event, times canvaszoom.key_speed
BASE=0.2
mult=$(sed -n 's/^[[:space:]]*key_speed[[:space:]]*=[[:space:]]*\([0-9.]*\).*/\1/p' "$conf" 2>/dev/null | head -1)
STEP=$(awk -v b="$BASE" -v m="${mult:-1}" 'BEGIN { if (m <= 0) m = 1; printf "%.4f", b * m }')

case "$1" in
    in)    hyprctl canvaszoom step "$STEP"  >/dev/null ;;
    out)   hyprctl canvaszoom step "-$STEP" >/dev/null ;;
    reset) hyprctl canvaszoom reset >/dev/null ;;
    *) echo "usage: zoom_key.sh in|out|reset" >&2; exit 1 ;;
esac
