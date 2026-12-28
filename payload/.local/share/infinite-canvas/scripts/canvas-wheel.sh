#!/usr/bin/env bash
case "$(hyprctl canvaszoom step "$1")" in
    *"tiled workspace"*)
        # Limit the hint to once per scroll burst.
        exec 9>"${XDG_RUNTIME_DIR:?}/canvas-wheel-hint.lock"
        flock -n 9 || exit 0
        notify-send -t 3000 "Infinite Canvas" "Для масштабирования включи плавающие окна — Win+Ctrl+Shift+M"
        sleep 4 ;;
esac
