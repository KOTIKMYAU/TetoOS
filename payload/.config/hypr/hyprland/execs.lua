local fn = require("utils.functions")

hl.on("hyprland.start", function()
    -- Make the environment visible to systemd and bring up the graphical
    -- session target, so portals and other session services start correctly.
    hl.exec_cmd("sh -c 'systemctl --user import-environment "
        .. "WAYLAND_DISPLAY HYPRLAND_INSTANCE_SIGNATURE XDG_CURRENT_DESKTOP "
        .. "XDG_SESSION_TYPE XDG_SESSION_DESKTOP DISPLAY PATH XDG_RUNTIME_DIR; "
        .. "dbus-update-activation-environment --systemd WAYLAND_DISPLAY "
        .. "HYPRLAND_INSTANCE_SIGNATURE XDG_CURRENT_DESKTOP XDG_SESSION_TYPE "
        .. "XDG_SESSION_DESKTOP DISPLAY PATH XDG_RUNTIME_DIR || true; "
        .. "systemctl --user start hyprland-session.service'")

    hl.exec_cmd([[sh -c 'pgrep -x quickshell >/dev/null || quickshell -d']])

    -- Waybar as the main bar (Noctalia's own bar is disabled)
    hl.exec_cmd([[sh -c 'command -v waybar >/dev/null && (pgrep -x waybar >/dev/null || waybar -c "$HOME/.config/waybar/config.jsonc" -s "$HOME/.config/waybar/style.css")']])
end)

-- Resizer listeners
local function apply_resizer_rules(win)
    local float_center = {
        hl.dsp.window.float({ action = "on", window = win }),
        hl.dsp.window.center({ window = win }),
    }
    local pip_actions = fn.move_actions(win) or {}

    -- Bitwarden
    fn.resizer(win, "Bitwarden", 20, 54, float_center, true, "class")                                       -- Native app
    fn.resizer(win, "^Extension: %(Bitwarden Password Manager%) %- Bitwarden", 20, 54, float_center, false) -- Firefox
    fn.resizer(win, "nngceckbapebfimnlniiiahkandclblb", 20, 54, float_center, true, "class")                -- Chromium

    -- Picture in picture
    fn.resizer(win, "Picture[- ]in[- ][Pp]icture", 0, 0, pip_actions, false)
end

hl.on("window.title", apply_resizer_rules)
hl.on("window.open", apply_resizer_rules)
