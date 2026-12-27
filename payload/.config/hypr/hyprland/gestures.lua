local vars = require("variables")

hl.config({
    gestures = {
        workspace_swipe_distance                 = 700,
        workspace_swipe_cancel_ratio             = 0.15,
        workspace_swipe_min_speed_to_force       = 5,
        workspace_swipe_direction_lock           = false,
        workspace_swipe_direction_lock_threshold = 10,
        workspace_swipe_create_new               = false,
        workspace_swipe_invert                   = true,
        scrolling = {
            move_snap_to_grid = true,
            move_snap_cursor  = false,
        },
    },
})

-- The scrolling layout owns these two bindings.
hl.gesture({ fingers = vars.gestureFingers, direction = "horizontal", action = "scroll_move" })
hl.gesture({ fingers = vars.workspaceSwipeFingers, direction = "vertical", action = "workspace" })

-- Overview via rofi window switcher
hl.gesture({
    fingers   = vars.gestureFingersMore,
    direction = "up",
    action    = function()
        hl.dispatch(hl.dsp.exec_cmd("rofi -show window"))
    end,
})

hl.gesture({
    fingers   = vars.gestureFingersMore,
    direction = "down",
    action    = function()
        hl.dispatch(hl.dsp.exec_cmd("pkill -x rofi"))
    end,
})
