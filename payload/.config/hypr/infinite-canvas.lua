-- Infinite canvas settings: Hyprland reloads when this file is saved, the scripts re-read it.
return {
    -- Window rules and binds added by the Hyprland glue
    general = {
        native_input = true,  -- use Hyprland for wheel and pan without evdev access (restart session after changing)
        all_floating = false, -- new windows use the regular Hyprland layout by default
        auto_layout = true,  -- new windows tile on workspaces where most windows are tiled
        mouse_binds = false,  -- add the window drag/resize mouse binds from `gestures` (false if you bind them yourself)
        hide_default_wallpaper = true,  -- no Hyprland logo/wallpaper peeking through while zooming
    },
    -- Modifiers held for each gesture (bind syntax, false = off); read by the daemon and the glue
    gestures = {
        pan = false,  -- disable modifier-only pan in older daemons
        pan_middle = 'SUPER',  -- hold the middle mouse button and move to pan
        zoom = 'SUPER',  -- mouse wheel zooms
        touch = 'SUPER ALT',  -- touchpad pan/pinch (touchcanvas)
        drag = 'SUPER',  -- left drag moves a window, pans at the monitor edge; on empty desktop = drawterm
        resize = 'SUPER',  -- right drag resizes a window
    },
    -- Keyboard binds (false = off)
    keys = {
        zoom_in = 'SUPER + ALT + X',
        zoom_out = 'SUPER + ALT + Z',
        zoom_reset = 'SUPER + ALT + C',
        tile_toggle = false,  -- handled by SUPER + CTRL + SHIFT + M in hyprland/keybinds.lua
        nav_left = false,  -- SUPER + arrows stay with the existing focus binds
        nav_right = false,
        nav_up = false,
        nav_down = false,
        move_left = false,  -- SUPER + SHIFT + arrows stay with the existing layout binds
        move_right = false,
        move_up = false,
        move_down = false,
        resize_left = false,  -- SUPER + CTRL + arrows stay with the existing workspace binds
        resize_right = false,
        resize_up = false,
        resize_down = false,
    },
    -- Canvas pan (infinite_desktop_core.py)
    canvas = {
        pan_speed = 1.6,  -- canvas px per mouse px
        invert_pan = false,  -- reverse the pan direction
        inertia = true,  -- glide on release
        inertia_time = 1.0,  -- s until the glide stops (0.3-2)
        inertia_max = 0.6,  -- max glide distance, fraction of the monitor width (0.2-1)
    },
    -- Floating windows snap together while dragging (window_magnet.py)
    magnet = {
        enabled = true,
        move = true,  -- while moving
        resize = true,  -- while resizing
        resnap = true,  -- a released edge may snap again right away
        align = true,  -- align edges with the neighbour
        no_anim = true,  -- no animation on the dragged window
        gap = 7,  -- px between snapped windows (0-30)
        snap = 16,  -- snap distance px (4-40)
        break_away = 22,  -- pull px to separate (5-80)
        break_into = 70,  -- push px to overlap (20-150)
    },
    -- canvaszoom plugin: render-side zoom of the windows
    canvaszoom = {
        wheel_speed = 1.0,  -- wheel zoom speed multiplier (0.25-3)
        key_speed = 1.0,  -- keyboard zoom speed multiplier (0.25-3)
        eat_wheel = true,  -- the zoom wheel does not scroll the window under the cursor
        step = 1.12,  -- zoom factor per wheel click
        min = 0.2,
        max = 10.0,
        speed = 16.0,  -- zoom animation, 1/s (higher = faster)
        tiled_speed = 9.0,  -- reset animation when a workspace becomes tiled, 1/s
        toggle_handoff = true,  -- tiled<->floating toggle keeps the windows' look
        pan_smooth = false,  -- avoid transient render and pointer transforms while panning
        pan_stiffness = 140.0,
        pan_damping = 16.0,
        blur_fix = false,  -- draw blur at the zoomed window box
    },
    -- doubleborder plugin: second border outside the normal one
    doubleborder = {
        enabled = false,
        border_size = 6,  -- px
        gap = 0,  -- px between both borders
        active_only = false,  -- only the focused window shows it (fades)
        active_color = 'rgba(ffffff88)',
        inactive_color = 'rgba(ffffff44)',
        gap_color = 'rgba(00000000)',  -- fill between the borders
    },
    -- livedrag plugin: tiled windows reflow live while dragging
    livedrag = {
        enabled = true,
        master_mode = 'shift',  -- "shift": the others slide one slot | "swap": trade places with the hovered one
        dwindle_mode = 'shift',
        resize = true,  -- dragged window takes the size of the slot it will land in
    },
    -- drawterm plugin: drag on the empty desktop (gestures.drag) draws a rectangle, a terminal opens in it
    drawterm = {
        enabled = true,
        command = 'kitty',  -- anything: "foot", "alacritty", "kitty --hold btop"...
        color = 'rgb(000000)',  -- rectangle colour
        opacity = 0.4,
        rounding = -1,  -- -1 = like the windows
        blur = false,
        min_size = 40,  -- smaller rectangles (px) open nothing
        inset = -1,  -- px kept for the border, -1 = general:border_size
        floating = true,  -- open floating exactly over the rectangle
    },
    -- touchcanvas plugin: touchpad pan/pinch on the canvas (gestures.touch)
    touchcanvas = {
        enabled = true,
        pan = true,  -- 1 finger moves the canvas
        scroll_pan = true,  -- 2-finger scroll moves it too
        pinch = true,  -- pinch zooms at the cursor
        pan_speed = 1.0,
        pinch_speed = 1.0,
        hud = true,  -- gesture box
        hud_position = 'bottom-right',  -- top-left, top-right, bottom-left, bottom-right, top-center, bottom-center
        hud_margin = 20,
        hud_scale = 1.0,
        hud_hold = 900,  -- ms the box stays after the last event
        color = 'rgb(000000)',
        opacity = 0.55,
        rounding = -1,  -- -1 = like the windows
        blur = false,
        fg = 'rgb(ffffff)',
    },
}
