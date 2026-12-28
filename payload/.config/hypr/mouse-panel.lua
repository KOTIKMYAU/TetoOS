local home = os.getenv("HOME")
local config = os.getenv("XDG_CONFIG_HOME") or home .. "/.config"
hl.bind("SUPER + H", hl.dsp.exec_cmd("qs ipc call shell panelToggle settings"), { description = "Настройки системы" })
hl.window_rule({match = { title = "Мышь и курсор" }, float = true, center = true })
local f = io.open(config .. "/hypr/mouse-panel.conf")
if not f then return end
local theme, size, speed, profile, scroll = f:read("l","n","n")
f:read("l")
profile, scroll = f:read("l","l")
local left_handed = f:read("l") == "true"
f:close()
if not (theme and size and speed and (profile == "adaptive" or profile == "flat")) then return end
hl.config({input = {sensitivity = speed, accel_profile = profile, natural_scroll = scroll == "true", left_handed = left_handed}})
hl.env("XCURSOR_THEME", theme)
hl.env("XCURSOR_SIZE", tostring(size))
hl.on("hyprland.start", function()
    hl.exec_cmd("hyprctl setcursor '" .. theme:gsub("'", "'\\''") .. "' " .. size)
end)
