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
            clickfinger_behavior = true,
            disable_while_typing = true,
            drag_lock = 0,
            drag_3fg = 0,
        },
    },
    gestures = {
        workspace_swipe_distance = 700,
        workspace_swipe_min_speed_to_force = 60,
        workspace_swipe_invert = false,
    },
})

-- hyprlerp-only option; stock Hyprland ignores it via pcall.
pcall(hl.config, { input = { touchpad = { disable_on_external_mouse = false } } })

-- Unified Lerp trackpad gesture profile (macOS core + Windows 11 complementary).
-- HyprConfigService updates this live via _G.lerp_apply_gestures(opts).
_G.lerp_gesture_slots = _G.lerp_gesture_slots or {}
_G.lerp_apps_grid_open = _G.lerp_apps_grid_open or false

local function dispatch_global(name)
    if hl.global_shortcut_registered and not hl.global_shortcut_registered("lerp", name) then
        return false
    end
    hl.dispatch(hl.dsp.global("lerp:" .. name))
    return true
end

local function register_gesture(spec)
    local ok = pcall(hl.gesture, spec)
    if ok then
        _G.lerp_gesture_slots[#_G.lerp_gesture_slots + 1] = {
            fingers = spec.fingers,
            direction = spec.direction,
        }
    end
end

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

function _G.lerp_apply_gestures(opts)
    opts = opts or {}
    local function on(key)
        return opts[key] ~= false
    end

    for _, slot in ipairs(_G.lerp_gesture_slots) do
        pcall(hl.gesture, { fingers = slot.fingers, direction = slot.direction, action = "unset" })
    end
    _G.lerp_gesture_slots = {}

    local drag3 = opts.three_finger_drag == true
    local core_fingers = drag3 and 4 or 3

    if on("spaces") then
        register_gesture({ fingers = core_fingers, direction = "horizontal", action = "workspace" })
    end

    if on("mission_control") or on("app_expose") then
        local want_mission = on("mission_control")
        local want_expose = on("app_expose")
        local dy, last_step, mode, last_progress, fired = 0, 0, "none", 0.0, false
        local SCRUB_DIST = 180.0
        local FLICK_STEP = 10.0

        register_gesture({
            fingers = core_fingers,
            direction = "vertical",
            action = {
                start = function()
                    dy, last_step, mode, last_progress, fired = 0, 0, "none", 0.0, false
                end,
                update = function(e)
                    local stepY = (e.delta and e.delta.y) or 0
                    dy = dy + stepY
                    last_step = stepY

                    -- Native hyprlerp Mission Control 1:1 gesture scrubbing.
                    if hl.mission_control then
                        if mode == "none" then
                            if math.abs(dy) < 6 then return end
                            local active = hl.mission_control("active")
                            local cur_mode = hl.mission_control("mode")

                            if active and cur_mode == "mission" and dy > 0 then
                                if hl.mission_control("begin", "mission") then
                                    mode = "mc_close"
                                    last_progress = 1.0
                                end
                            elseif active and cur_mode == "expose" and dy < 0 then
                                if hl.mission_control("begin", "expose") then
                                    mode = "ex_close"
                                    last_progress = 1.0
                                end
                            elseif not active and dy < 0 and want_mission then
                                if hl.mission_control("begin", "mission") then
                                    mode = "mc_open"
                                    last_progress = 0.0
                                end
                            elseif not active and dy > 0 and want_expose then
                                if hl.mission_control("begin", "expose") then
                                    mode = "ex_open"
                                    last_progress = 0.0
                                end
                            end
                        end

                        if mode == "mc_open" then
                            last_progress = clamp(-dy / SCRUB_DIST, 0.0, 1.15)
                            hl.mission_control("progress", last_progress)
                        elseif mode == "mc_close" then
                            last_progress = clamp(1.0 - (dy / SCRUB_DIST), 0.0, 1.0)
                            hl.mission_control("progress", last_progress)
                        elseif mode == "ex_open" then
                            last_progress = clamp(dy / SCRUB_DIST, 0.0, 1.15)
                            hl.mission_control("progress", last_progress)
                        elseif mode == "ex_close" then
                            last_progress = clamp(1.0 - (-dy / SCRUB_DIST), 0.0, 1.0)
                            hl.mission_control("progress", last_progress)
                        end
                        return
                    end

                    -- Fallback for stock Hyprland without native Mission Control.
                    if fired then return end
                    if dy <= -48 then
                        fired = true
                        if want_mission then dispatch_global("mission-control") end
                    elseif dy >= 48 then
                        fired = true
                        if want_expose then dispatch_global("app-expose") end
                    end
                end,
                finish = function()
                    if hl.mission_control then
                        if mode == "mc_open" then
                            hl.mission_control("finish", last_progress >= 0.25 or last_step <= -FLICK_STEP)
                        elseif mode == "ex_open" then
                            hl.mission_control("finish", last_progress >= 0.25 or last_step >= FLICK_STEP)
                        elseif mode == "mc_close" then
                            hl.mission_control("finish", last_progress > 0.75 and last_step < FLICK_STEP)
                        elseif mode == "ex_close" then
                            hl.mission_control("finish", last_progress > 0.75 and last_step > -FLICK_STEP)
                        end
                    end
                    dy, last_step, mode, last_progress, fired = 0, 0, "none", 0.0, false
                end,
            },
        })
    end

    -- Complementary 4-finger swipes stay active whenever Three-Finger Drag isn't claiming 4-finger swipes.
    if not drag3 then
        if on("switcher") then
            local dx, opened = 0, false
            register_gesture({
                fingers = 4,
                direction = "horizontal",
                action = {
                    start = function()
                        dx, opened = 0, false
                    end,
                    update = function(e)
                        dx = dx + ((e.delta and e.delta.x) or 0)
                        local step = opened and 75 or 35
                        while dx >= step do
                            dx = dx - step
                            opened = true
                            step = 75
                            dispatch_global("switcher-next")
                        end
                        while dx <= -step do
                            dx = dx + step
                            opened = true
                            step = 75
                            dispatch_global("switcher-prev")
                        end
                    end,
                    finish = function()
                        if opened then dispatch_global("switcher-commit-now") end
                        dx, opened = 0, false
                    end,
                },
            })
        end

        if on("volume") then
            local dy = 0
            local step = 26
            register_gesture({
                fingers = 4,
                direction = "vertical",
                action = {
                    start = function()
                        dy = 0
                    end,
                    update = function(e)
                        dy = dy + ((e.delta and e.delta.y) or 0)
                        while dy <= -step do
                            dy = dy + step
                            dispatch_global("gesture-volume-up")
                        end
                        while dy >= step do
                            dy = dy - step
                            dispatch_global("gesture-volume-down")
                        end
                    end,
                    finish = function()
                        dy = 0
                    end,
                },
            })
        end
    end

    if on("show_desktop") or on("apps_grid") then
        local want_desktop = on("show_desktop")
        local want_apps = on("apps_grid")
        local mode, last_scale, last_progress, fired = "none", 1.0, 0.0, false

        register_gesture({
            fingers = 4,
            direction = "pinch",
            action = {
                start = function(e)
                    local scale = (e and e.scale) or 1.0
                    last_scale, last_progress, mode, fired = scale, 0.0, "none", false

                    if hl.show_desktop and hl.show_desktop("active") and scale < 1.0 then
                        if hl.show_desktop("begin") then
                            mode = "sd_close"
                            last_progress = 1.0
                        end
                    elseif scale > 1.0 then
                        if _G.lerp_apps_grid_open then
                            mode = "apps_close"
                        elseif want_desktop and hl.show_desktop and hl.show_desktop("begin") then
                            mode = "sd_open"
                        end
                    elseif scale < 1.0 and want_apps then
                        mode = "apps_open"
                    end
                end,
                update = function(e)
                    local scale = (e and e.scale) or last_scale
                    last_scale = scale

                    if mode == "sd_open" then
                        last_progress = clamp((scale - 1.08) / 0.48, 0.0, 1.0)
                        hl.show_desktop("progress", last_progress)
                    elseif mode == "sd_close" then
                        last_progress = 1.0 - clamp((0.92 - scale) / 0.32, 0.0, 1.0)
                        hl.show_desktop("progress", last_progress)
                    elseif mode == "apps_open" and not fired and scale <= 0.80 then
                        fired = true
                        dispatch_global("apps-grid")
                    elseif mode == "apps_close" and not fired and scale >= 1.20 then
                        fired = true
                        dispatch_global("apps-grid-close")
                    end
                end,
                finish = function()
                    if mode == "sd_open" then
                        hl.show_desktop("finish", last_progress >= 0.25)
                    elseif mode == "sd_close" then
                        hl.show_desktop("finish", last_progress > 0.75)
                    elseif mode == "apps_open" and not fired and last_scale <= 0.86 then
                        dispatch_global("apps-grid")
                    elseif mode == "apps_close" and not fired and last_scale >= 1.14 then
                        dispatch_global("apps-grid-close")
                    end
                    mode = "none"
                end,
            },
        })
    end

    if on("notifications") then
        register_gesture({
            fingers = 4,
            direction = "tap",
            action = function()
                dispatch_global("notifications-toggle")
            end,
        })
    end

    if opts.three_finger_tap == "spotlight" then
        register_gesture({
            fingers = 3,
            direction = "tap",
            action = function()
                dispatch_global("spotlight")
            end,
        })
    end
end

_G.lerp_apply_gestures({})
