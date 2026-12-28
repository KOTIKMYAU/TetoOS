-- Infinite canvas for Hyprland (Lua config): plugins, binds and daemon; dofile() it from hyprland.lua
local HOME    = os.getenv("HOME")
local ROOT    = (os.getenv("XDG_DATA_HOME") or (HOME .. "/.local/share")) .. "/infinite-canvas"
local SCRIPTS = ROOT .. "/scripts"
local CONF    = os.getenv("INFINITE_CANVAS_CONFIG") or (HOME .. "/.config/hypr/infinite-canvas.lua")

-- require() so Hyprland reloads when the settings file is saved
local ok, cfg = pcall(require, CONF)
if not ok or type(cfg) ~= "table" then cfg = {} end

local function sec(name) return type(cfg[name]) == "table" and cfg[name] or {} end
-- value from the settings when it has the default's type, else the default
local function pick(v, def)
    if v == nil or type(v) ~= type(def) then return def end
    return v
end
local function exists(p)
    local f = io.open(p, "r")
    if f then f:close() return true end
    return false
end
local function q(p) return "'" .. p:gsub("'", "'\\''") .. "'" end

-- "SUPER ALT" / "SUPER + ALT" -> parts; combo() for binds, plain() for plugin mods
local function parts(m)
    local t = {}
    for w in m:gmatch("[^%s+]+") do t[#t + 1] = w:upper() end
    return t
end
local function combo(m) return table.concat(parts(m), " + ") end
local function plain(m) return table.concat(parts(m), " ") end

local gen, gest, keys = sec("general"), sec("gestures"), sec("keys")
local function mods(id, def)
    local v = gest[id]
    if v == false then return nil end
    if type(v) == "string" and v ~= "" then return v end
    return def
end
local drag_mods, resize_mods = mods("drag", "SUPER"), mods("resize", "SUPER")
local touch_mods, zoom_mods  = mods("touch", "SUPER ALT"), mods("zoom", "SUPER")

local function load_plugin(name, settings)
    local so = ROOT .. "/lib/" .. name .. ".so"
    if not exists(so) then return end
    pcall(hl.plugin.load, so)
    for _, plugin in ipairs(hl.get_loaded_plugins()) do
        if plugin.name == name then
            hl.config({ plugin = { [name] = settings } })
            return
        end
    end
end

-- Plugins
local cz = sec("canvaszoom")
local native_input = pick(gen.native_input, true)
load_plugin("canvaszoom", {
    step           = pick(cz.step, 1.12),
    min            = pick(cz.min, 0.2),
    max            = pick(cz.max, 10.0),
    speed          = pick(cz.speed, 16.0),
    tiled_speed    = pick(cz.tiled_speed, 9.0),
    pan_stiffness  = pick(cz.pan_stiffness, 140.0),
    pan_damping    = pick(cz.pan_damping, 16.0),
    eat_wheel      = not native_input and pick(cz.eat_wheel, true) and zoom_mods ~= nil,
    wheel_mods     = plain(zoom_mods or "SUPER"),
    pan_smooth     = pick(cz.pan_smooth, true),
    toggle_handoff = pick(cz.toggle_handoff, true),
    blur_fix       = pick(cz.blur_fix, true),
})

local db = sec("doubleborder")
if pick(db.enabled, false) then
    load_plugin("doubleborder", {
        enabled        = true,
        border_size    = pick(db.border_size, 6),
        gap            = pick(db.gap, 0),
        part_of_window = true,
        active_only    = pick(db.active_only, false),
        col = {
            active_border   = pick(db.active_color, "rgba(ffffff88)"),
            inactive_border = pick(db.inactive_color, "rgba(ffffff44)"),
            gap             = pick(db.gap_color, "rgba(00000000)"),
        },
    })
end

local ld = sec("livedrag")
if pick(ld.enabled, true) then
    load_plugin("livedrag", {
        enabled      = true,
        master_mode  = pick(ld.master_mode, "shift"),
        dwindle_mode = pick(ld.dwindle_mode, "shift"),
        resize       = pick(ld.resize, true),
    })
end

local dt = sec("drawterm")
if pick(dt.enabled, true) and drag_mods then
    load_plugin("drawterm", {
        enabled  = true,
        mods     = plain(drag_mods),
        button   = 272,
        command  = pick(dt.command, "kitty"),
        color    = pick(dt.color, "rgb(000000)"),
        opacity  = pick(dt.opacity, 0.4),
        rounding = pick(dt.rounding, -1),
        blur     = pick(dt.blur, false),
        min_size = pick(dt.min_size, 40),
        inset    = pick(dt.inset, -1),
        floating = pick(dt.floating, true),
    })
end

local tc = sec("touchcanvas")
if pick(tc.enabled, true) and touch_mods then
    load_plugin("touchcanvas", {
        enabled      = true,
        mods         = plain(touch_mods),
        pan          = pick(tc.pan, true),
        scroll_pan   = pick(tc.scroll_pan, true),
        pinch        = pick(tc.pinch, true),
        pan_speed    = pick(tc.pan_speed, 1.0),
        pinch_speed  = pick(tc.pinch_speed, 1.0),
        hud          = pick(tc.hud, true),
        hud_position = pick(tc.hud_position, "bottom-right"),
        hud_margin   = pick(tc.hud_margin, 20),
        hud_scale    = pick(tc.hud_scale, 1.0),
        hud_hold     = pick(tc.hud_hold, 900),
        color        = pick(tc.color, "rgb(000000)"),
        opacity      = pick(tc.opacity, 0.55),
        rounding     = pick(tc.rounding, -1),
        blur         = pick(tc.blur, false),
        fg           = pick(tc.fg, "rgb(ffffff)"),
        invert       = pick(sec("canvas").invert_pan, false),
    })
end

-- Rules
if pick(gen.all_floating, true) then
    hl.window_rule({ name = "infinite-canvas-float", match = { class = ".*" }, float = true })
end
if pick(gen.hide_default_wallpaper, true) then
    hl.config({ misc = { force_default_wallpaper = 0, disable_hyprland_logo = true } })
end

-- Hyprland owns pointer input, no raw input permissions required.
if native_input and zoom_mods then
    local speed = math.max(0.25, math.min(3, pick(cz.wheel_speed, 1.0)))
    for direction, step in pairs({ mouse_down = -speed, mouse_up = speed }) do
        hl.bind(combo(zoom_mods) .. " + " .. direction,
            hl.dsp.exec_cmd("bash " .. q(SCRIPTS .. "/canvas-wheel.sh") .. " " .. tostring(step)),
            { description = "Canvas zoom " .. direction, non_consuming = not pick(cz.eat_wheel, true) })
    end
end

local middle = mods("pan_middle", "SUPER")
if native_input and middle then
    local previous, timer, ticks
    local speed = pick(sec("canvas").pan_speed, 1.6)
    if sec("canvas").invert_pan then speed = -speed end
    local function stop()
        previous = nil
        if timer then timer:set_enabled(false) end
    end
    local function move()
        ticks = ticks + 1
        local pos = hl.get_cursor_pos()
        if not previous or not pos or ticks > 1800 then return stop() end
        local x, y = pos.x - previous.x, pos.y - previous.y
        previous = pos
        if x ~= 0 or y ~= 0 then
            hl.exec_cmd(string.format("hyprctl canvaszoom pan %.3f %.3f screen", x*speed, y*speed))
        end
    end
    local button = combo(middle) .. " + mouse:274"
    hl.bind(button, function()
        previous, ticks = hl.get_cursor_pos(), 0
        if not timer then timer = hl.timer(move, { timeout = 16, type = "repeat" }) end
        timer:set_enabled(true)
    end)
    hl.bind(button, stop, { release = true })
end

-- Binds
if pick(gen.mouse_binds, true) then
    if drag_mods then pcall(hl.bind, combo(drag_mods) .. " + mouse:272", hl.dsp.window.drag(), { mouse = true }) end
    if resize_mods then pcall(hl.bind, combo(resize_mods) .. " + mouse:273", hl.dsp.window.resize(), { mouse = true }) end
end

local function key(id, def, cmd, opts)
    local c = keys[id]
    if c == false then return end
    if type(c) ~= "string" or c == "" then c = def end
    pcall(hl.bind, c, hl.dsp.exec_cmd(cmd), opts)
end
local function py(script, arg) return "python3 " .. q(SCRIPTS .. "/" .. script) .. (arg and (" " .. arg) or "") end
local rep = { repeating = true }

key("zoom_in", "SUPER + SPACE + X", q(SCRIPTS .. "/zoom_key.sh") .. " in", rep)
key("zoom_out", "SUPER + SPACE + Z", q(SCRIPTS .. "/zoom_key.sh") .. " out", rep)
key("zoom_reset", "SUPER + SPACE + C", q(SCRIPTS .. "/zoom_key.sh") .. " reset")
key("tile_toggle", "SUPER + D", py("floating_tile_toggle.py"))
for _, d in ipairs({ "left", "right", "up", "down" }) do
    key("nav_" .. d, "SUPER + " .. d, py("navigate_windows.py", d))
    key("move_" .. d, "SUPER + SHIFT + " .. d, py("move_window_tiled.py", d), rep)
    key("resize_" .. d, "SUPER + CTRL + " .. d, py("resize_window.py", d), rep)
end

-- Daemon (one instance per session) + plugin rebuild after Hyprland updates
hl.on("hyprland.start", function()
    hl.exec_cmd("bash " .. q(ROOT .. "/plugins/rebuild.sh") .. " --if-needed --load")
    hl.exec_cmd(py("infinite_desktop_core.py") .. ' > "$XDG_RUNTIME_DIR/infinite-canvas.log" 2>&1')
end)
