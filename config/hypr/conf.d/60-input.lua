hl.config({
    input = {
        kb_layout = "us,ara",
        kb_variant = "",
        kb_model = "",
        kb_options = "grp:alt_shift_toggle",
        kb_rules = "",
        follow_mouse = 1,
        sensitivity = 0,
        accel_profile = "flat",
        touchpad = {
            natural_scroll = true,
            tap_to_click = true,
            tap_and_drag = true,
            disable_while_typing = true,
        },
    },
    gestures = {
        workspace_swipe_distance = 700,
        workspace_swipe_min_speed_to_force = 60,
    },
})

hl.gesture({ fingers = 3, direction = "horizontal", action = "workspace" })
