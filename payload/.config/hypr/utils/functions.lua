local function wsaction(action, range, i)
    return function()
        local activews = hl.get_active_workspace()
        if activews then
            local id = activews.id
            local s  = (i - 1) * 10 + (id % 10)
            local t  = math.floor((id - 1) / 10) * 10 + i
            local z  = (range == "group") and s or t

            if action == "move" then
                return hl.dispatch(hl.dsp.window.move({ workspace = z }))
            else
                return hl.dispatch(hl.dsp.focus({ workspace = z }))
            end
        end
    end
end

local function resize_by_screen(x, y)
    local screen = hl.get_active_monitor()
    if screen and type(screen.width) == "number" and type(screen.height) == "number" then
        if not (x == 0 and y == 0) then
            local w = (x and x > 0) and math.floor(screen.width * x / 100) or screen.width
            local h = (y and y > 0) and math.floor(screen.height * y / 100) or screen.height
            return { x = w, y = h, relative = false }
        end
    end
end

local function resize_active_window(x, y)
    return function() -- returning the function so hl reloads everytime correctly
        local win = hl.get_active_window()
        if not (win and win.size) then
            return
        end

        local function delta(value, base)
            if not value or value == 0 then
                return 0
            end
            local pixels = math.max(1, math.floor(base * math.abs(value) / 100))
            return value < 0 and -pixels or pixels
        end

        if not win.floating then
            -- In the scrolling layout a window's width is its column width.
            -- colresize respects the column bounds even when the column sits on
            -- the edge of the viewport, where a relative window resize gets
            -- silently clamped.
            if x and x ~= 0 then
                hl.dispatch(hl.dsp.layout(string.format("colresize %+.2f", x / 200)))
            end

            -- Row height only exists when several windows share a column. In
            -- that case the layout handles a normal relative resize; with one
            -- window it is simply a no-op.
            if y and y ~= 0 then
                hl.dispatch(hl.dsp.window.resize({ x = 0, y = delta(y, win.size.y), relative = true }))
            end
            return
        end

        local dx = delta(x, win.size.x)
        local dy = delta(y, win.size.y)
        if dx == 0 and dy == 0 then
            return
        end

        hl.dispatch(hl.dsp.window.resize({ x = dx, y = dy, relative = true }))
    end
end

local function resizer(window, pattern, x_percent, y_percent, actions, exact, field)
    local value = window and window[field or "title"]
    if value and string.find(value, pattern, 1, exact) then
        local disp = (type(actions) == "table") and actions or { actions }
        for _, x in ipairs(disp) do
            hl.dispatch(x)
        end

        -- Target the matched window explicitly. Without window=, resize/set_prop
        -- act on the currently focused window instead, mangling whatever tiled
        -- window happened to be focused when this matched.
        local sz = resize_by_screen(x_percent, y_percent)
        if sz then
            sz.window = window
            hl.dispatch(hl.dsp.window.resize(sz))
        end
        hl.dispatch(hl.dsp.window.set_prop({ prop = "keep_aspect_ratio", value = "true", window = window }))
    end
end

local function move_actions(win)
    local screen = hl.get_active_monitor()

    if screen and screen.width and screen.height and win and win.size then
        local monitor_height = screen.height / screen.scale
        local monitor_width  = screen.width / screen.scale

        local scale_factor   = (monitor_height / 4) / win.size.y

        local target_width   = win.size.x * scale_factor
        local target_height  = win.size.y * scale_factor

        local x_resize       = math.floor(math.max(200, target_width))
        local y_resize       = math.floor(math.max(150, target_height))

        local offset         = math.min(monitor_width, monitor_height) * 0.03

        local move_x         = math.floor(screen.x + monitor_width - x_resize - offset)
        local move_y         = math.floor(screen.y + monitor_height - y_resize - offset)

        return {
            hl.dsp.window.resize({ x = x_resize, y = y_resize, relative = false, window = win }),
            hl.dsp.window.move({ x = move_x, y = move_y, relative = false, window = win }),
        }
    end
end

-- Toggle function
local home       = os.getenv("HOME")
local config_dir = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
local json       = require("utils.json") -- rxi's peak library

-- Default config
local function terminal_command()
    return { "sh", "-c", require("variables").terminal .. ' --title "Диспетчер задач" btop'  }
end

local function default_config()
    return {
        music = {
            ncspot = {
                enable  = true,
                match   = { { class = "ncspot" }, { initial_title = "ncspot" } },
                command = { "kitty", "--class", "ncspot", "ncspot" },
                move    = true,
            },
        },
        sysmon = {
            btop = {
                enable  = true,
                match   = { { workspace = { name = "special:sysmon" } } },
                command = terminal_command(),
            },
        },
        todo = {
            todoist = { enable = false, match = { { class = "todoist" } }, command = { "todoist" }, move = true },
        },
    }
end

local function merge(default_conf, user_conf)
    for category, apps in pairs(user_conf) do
        default_conf[category] = default_conf[category] or {}

        for app_name, options in pairs(apps) do
            default_conf[category][app_name] = default_conf[category][app_name] or {}

            for key, value in pairs(options) do
                default_conf[category][app_name][key] = value
            end
        end
    end
end

-- Get a field from an object. Allows mapping camelCase to snake_case fields.
local function get_field(obj, key)
    local value = obj[key]
    if value == nil and type(key) == "string" then
        value = obj[(key:gsub("(%u)", "_%1")):lower()] -- Try convert camelCase to snake_case
    end
    return value
end

local function deep_match(actual, expected)
    if type(expected) == "table" then
        if type(actual) ~= "table" and type(actual) ~= "userdata" then
            return false
        end

        for key, sub_expected in pairs(expected) do
            if not deep_match(get_field(actual, key), sub_expected) then
                return false
            end
        end
        return true
    else
        return actual and string.find(tostring(actual), tostring(expected), 1, true)
    end
end

-- "if the client is running" etc function
local function get_clients(clients, app_config, target_special)
    local matched_clients = {}
    if app_config and app_config.match then
        for _, window in ipairs(clients) do
            for _, rule in ipairs(app_config.match) do
                local is_a_match = true
                for key, expected_value in pairs(rule) do
                    if not deep_match(get_field(window, key), expected_value) then
                        is_a_match = false
                        break
                    end
                end
                if is_a_match then
                    local client_workspace = window.workspace and window.workspace.name
                    table.insert(matched_clients, {
                        window = window,
                        is_in_place = (client_workspace == "special:" .. target_special),
                    })
                    break
                end
            end
        end
        return #matched_clients > 0, matched_clients
    end
    return false, matched_clients
end

local function shell_join(argv) -- uhh praise danny for this
    local quoted = {}
    for i, arg in ipairs(argv) do
        quoted[i] = "'" .. tostring(arg):gsub("'", [['"'"']]) .. "'"
    end
    return table.concat(quoted, " ")
end

-- Merge user config with defaults
local function load_toggle_config()
    local config = default_config()

    local user_file = io.open(config_dir .. "/hypr/cli.json", "r") -- optional local override
    if not user_file then
        return config
    end

    local content = user_file:read("*a")
    user_file:close()

    local recognized, conf_or_error = pcall(json.decode, content)
    if recognized and type(conf_or_error) == "table" then
        merge(config, conf_or_error.toggles or {})
    end

    return config
end

-- Ensure every configured app is present on the special workspace: spawn it if
-- it isn't running, otherwise move any stray clients onto the workspace.
local function place_apps(apps, special_workspace)
    local target = "special:" .. special_workspace
    local clients = hl.get_windows() or {}

    for _, app in pairs(apps) do
        if app.enable then
            local is_running, target_clients = get_clients(clients, app, special_workspace)

            if not is_running then
                if app.command then
                    hl.dispatch(hl.dsp.exec_cmd(shell_join(app.command), { workspace = target }))
                end
            elseif app.move then
                for _, target_client in ipairs(target_clients) do
                    if not target_client.is_in_place then
                        hl.dispatch(hl.dsp.window.move({ window = target_client.window, workspace = target, follow = false }))
                    end
                end
            end
        end
    end
end

local function toggle(special_workspace)
    return function()
        local active_workspace = hl.get_active_special_workspace()

        -- Generic special workspace toggle: close if any is open, or open "special"
        if special_workspace == "specialws" then
            local target = active_workspace and active_workspace.name:gsub("^special:", "") or "special"
            return hl.dispatch(hl.dsp.workspace.toggle_special(target))
        end

        local on_correct_ws = active_workspace and active_workspace.name == "special:" .. special_workspace

        -- Focus workspace before apps
        if not on_correct_ws then
            hl.dispatch(hl.dsp.focus({ workspace = "special:" .. special_workspace }))
        end

        local apps = load_toggle_config()[special_workspace]
        if apps then
            place_apps(apps, special_workspace)
        end

        -- Hide workspace if already active
        if on_correct_ws then
            hl.dispatch(hl.dsp.workspace.toggle_special(special_workspace))
        end
    end
end

-- Free canvas ("infinite desktop") mode
--
-- Every window on a canvas workspace floats and can be dragged anywhere.
-- Window geometry is remembered per window address, so toggling the mode off
-- and on (or reloading the config) puts everything back where it was. The
-- wheel pans the whole canvas. The list of canvas workspaces and the saved
-- geometry live in a small JSON file in the runtime directory.
local canvas_runtime = (os.getenv("XDG_RUNTIME_DIR") or "/tmp")
    .. "/hypr-canvas-" .. (os.getenv("HYPRLAND_INSTANCE_SIGNATURE") or "0") .. ".json"

local canvas_step = 160

local function canvas_load()
    local data = { workspaces = {}, geometry = {} }
    local file = io.open(canvas_runtime, "r")
    if not file then return data end
    local ok, decoded = pcall(json.decode, file:read("*a"))
    file:close()
    if ok and type(decoded) == "table" then
        if type(decoded.workspaces) == "table" then data.workspaces = decoded.workspaces end
        if type(decoded.geometry) == "table" then data.geometry = decoded.geometry end
    end
    return data
end

local function canvas_save(data)
    local file = io.open(canvas_runtime, "w")
    if not file then return end
    file:write(json.encode(data))
    file:close()
end

local function canvas_windows(workspace)
    local windows = {}
    for _, window in ipairs(hl.get_windows() or {}) do
        if window.mapped and window.workspace and window.workspace.id == workspace.id then
            windows[#windows + 1] = window
        end
    end
    return windows
end

local function canvas_notify(text)
    hl.dispatch(hl.dsp.exec_cmd("hyprctl notify -1 1500 'rgb(137,180,250)' '" .. text .. "'"))
end

local function canvas_active()
    local workspace = hl.get_active_workspace()
    return workspace ~= nil and canvas_load().workspaces[tostring(workspace.id)] == true
end

-- Shift every floating window on the canvas by dx/dy. Relative moves keep the
-- pan exact even while a move animation is still running.
local function canvas_pan(dx, dy)
    local workspace = hl.get_active_workspace()
    if not workspace then return end

    if canvas_load().workspaces[tostring(workspace.id)] ~= true then return end

    for _, window in ipairs(canvas_windows(workspace)) do
        if window.floating then
            hl.dispatch(hl.dsp.window.move({ window = window, x = dx, y = dy, relative = true }))
        end
    end
end

local function canvas_mode()
    local workspace = hl.get_active_workspace()
    if not workspace then return end

    local data = canvas_load()
    local key = tostring(workspace.id)
    local enable = data.workspaces[key] ~= true

    for _, window in ipairs(canvas_windows(workspace)) do
        if enable then
            if not window.floating then
                hl.dispatch(hl.dsp.window.float({ window = window, action = "enable" }))
            end

            local geometry = data.geometry[window.address]
            if geometry then
                hl.dispatch(hl.dsp.window.resize({ window = window, x = geometry.w, y = geometry.h, relative = false }))
                hl.dispatch(hl.dsp.window.move({ window = window, x = geometry.x, y = geometry.y, relative = false }))
            end
        elseif window.floating then
            data.geometry[window.address] = { x = window.at.x, y = window.at.y, w = window.size.x, h = window.size.y }
            hl.dispatch(hl.dsp.window.float({ window = window, action = "disable" }))
        end
    end

    if enable then
        data.workspaces[key] = true
    else
        data.workspaces[key] = nil
    end
    canvas_save(data)

    canvas_notify(enable and "Canvas: free desktop ON" or "Canvas: free desktop OFF")
end

-- New windows on a canvas workspace open floating.
hl.on("window.open", function(window)
    if not window or window.floating then return end
    local workspace = window.workspace
    if workspace and canvas_load().workspaces[tostring(workspace.id)] == true then
        hl.dispatch(hl.dsp.window.float({ window = window, action = "enable" }))
    end
end)

-- Drop saved geometry when a window closes.
hl.on("window.close", function(window)
    if not window then return end
    local data = canvas_load()
    if data.geometry[window.address] then
        data.geometry[window.address] = nil
        canvas_save(data)
    end
end)

return {
    resizer              = resizer,
    resize_by_screen     = resize_by_screen,
    resize_active_window = resize_active_window,
    wsaction             = wsaction,
    move_actions         = move_actions,
    toggle               = toggle,
    canvas_mode          = canvas_mode,
    canvas_pan           = canvas_pan,
    canvas_active        = canvas_active,
    canvas_step          = canvas_step,
}
