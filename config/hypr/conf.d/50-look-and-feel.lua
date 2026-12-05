-- Layout, decoration, animations and render switches.
local home = os.getenv("HOME") or ""
local config_home = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
local hypr_dir = os.getenv("LERP_HYPR_CONFIG_DIR") or (config_home .. "/hypr")
local Paths = dofile(hypr_dir .. "/lerp-paths.lua")
local fx = not Paths.is_vm

hl.config({
    general = {
        gaps_in = 3,
        gaps_out = 6,
        border_size = 1,
        ["col.active_border"] = "rgba(ffffff2a)",
        ["col.inactive_border"] = "rgba(ffffff1c)",
        resize_on_border = true,
        layout = "dwindle",
    },
    decoration = {
        rounding = 22,
        rounding_power = 2,
        shadow = {
            enabled = fx,
            range = 18,
            render_power = 2,
            offset = { 0, 4 },
            color = "rgba(00000038)",
        },
        blur = {
            enabled = fx,
            size = 7,
            passes = 2,
            new_optimizations = true,
            vibrancy = 0.1696,
        },
    },
    animations = {
        enabled = fx,
    },
    render = {
        -- Color management is disabled; per-monitor cm options are omitted.
        cm_enabled = false,
        cm_auto_hdr = 0,
        -- Let fullscreen games and video bypass compositing for lower latency and GPU usage.
        direct_scanout = 1,
    },
    dwindle = {
        preserve_split = true,
    },
    misc = {
        -- A reload replaces screencopy sources and can kill the shell's capture; use lerp-reload.
        disable_autoreload = true,
    },
    debug = {
        -- Variable refresh keeps idle CPU low.
        vfr = true,
    },
})

hl.curve("easeOutQuint", { type = "bezier", points = { { 0.23, 1 }, { 0.32, 1 } } })
hl.curve("linear", { type = "bezier", points = { { 0, 0 }, { 1, 1 } } })
hl.curve("almostLinear", { type = "bezier", points = { { 0.5, 0.5 }, { 0.75, 1 } } })
hl.curve("quick", { type = "bezier", points = { { 0.15, 0 }, { 0.1, 1 } } })
hl.curve("easeOutQuad", { type = "bezier", points = { { 0.25, 0.46 }, { 0.45, 0.94 } } })

-- windowsMove is the GNOME-like slide used for maximize, restore and tiling moves.
local animations = {
    -- leaf, speed, bezier, style
    { "global", 10, "default" },
    { "border", 5.39, "easeOutQuint" },
    { "windows", 4.79, "easeOutQuint" },
    { "windowsIn", 4.1, "easeOutQuint", "popin 87%" },
    { "windowsMove", 2.5, "easeOutQuad" },
    { "windowsOut", 1.49, "linear", "popin 87%" },
    { "fadeIn", 1.73, "almostLinear" },
    { "fadeOut", 1.46, "almostLinear" },
    { "fade", 3.03, "quick" },
    { "layers", 3.81, "easeOutQuint" },
    { "layersIn", 4, "easeOutQuint", "fade" },
    { "layersOut", 1.5, "linear", "fade" },
    { "fadeLayersIn", 1.79, "almostLinear" },
    { "fadeLayersOut", 1.39, "almostLinear" },
    { "workspaces", 3.0, "easeOutQuint", "slide" },
    { "workspacesIn", 3.0, "easeOutQuint", "slide" },
    { "workspacesOut", 3.0, "easeOutQuint", "slide" },
    { "zoomFactor", 7, "quick" },
}

for _, row in ipairs(animations) do
    hl.animation({
        leaf = row[1],
        enabled = true,
        speed = row[2],
        bezier = row[3],
        style = row[4],
    })
end
