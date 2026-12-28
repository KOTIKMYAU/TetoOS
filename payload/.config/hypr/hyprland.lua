local home   = os.getenv("HOME")
local config = os.getenv("XDG_CONFIG_HOME") or home .. "/.config"
local hypr   = config .. "/hypr"
package.path = package.path .. ";" .. hypr .. "/?.lua"

-- Copy src to dst, but only if dst doesn't already exist
local function maybe_copy(src, dst)
    local out = io.open(dst)
    if out then
        out:close()
        return
    end

    local input = io.open(src, "r")
    if not input then return end

    out = io.open(dst, "w")
    if out then
        out:write(input:read("*a"))
        out:close()
    end
    input:close()
end

-- Maybe set current colours to defaults
maybe_copy(hypr .. "/scheme/default.lua", hypr .. "/scheme/current.lua")

-- Let Hyprland choose the mode, position and scale for each connected output.
hl.monitor({
    output   = "",
    mode     = "preferred",
    position = "auto",
    scale    = "auto",
})

-- Keep about 1920x1080 logical pixels on built-in panels.
local function panel_scale(width, height)
    for _, scale in ipairs({ 4, 3, 2.5, 2, 1.6, 1.5, 4/3, 1.25, 1.2 }) do
        local w, h = width / scale, height / scale
        if w >= 1920 and h >= 1080 and w % 1 == 0 and h % 1 == 0 then
            return scale
        end
    end
    return 1
end

-- DRM card numbers can change when a discrete GPU is present.
local function configure_panel(output)
    for card = 0, 15 do
        local path = string.format("/sys/class/drm/card%d-%s/modes", card, output)
        local modes = io.open(path, "r")
        if modes then
            local mode = modes:read("*l") or ""
            modes:close()
            local width, height = mode:match("^(%d+)x(%d+)$")
            if width and height then
                hl.monitor({
                    output = output,
                    mode = "preferred",
                    position = "auto",
                    scale = panel_scale(tonumber(width), tonumber(height)),
                })
                return
            end
        end
    end
end

for _, output in ipairs({ "eDP-1", "eDP-2", "LVDS-1", "DSI-1" }) do
    configure_panel(output)
end

-- Configs
require("hyprland.env")
require("hyprland.general")
require("hyprland.input")
require("hyprland.misc")
require("hyprland.animations")
require("hyprland.decoration")
require("hyprland.group")
require("hyprland.execs")
require("hyprland.rules")
require("hyprland.gestures")
require("hyprland.keybinds")

-- Infinite canvas
dofile((os.getenv("XDG_DATA_HOME") or (os.getenv("HOME") .. "/.local/share")) .. "/infinite-canvas/canvas.lua")

-- Mouse settings panel
dofile(hypr .. "/mouse-panel.lua")

