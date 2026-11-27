-- Minimal config for running hyprlerp nested inside the live session
-- (compositor/run-nested.sh). It starts no shell, no plugin and no user config,
-- so the nested compositor shows only what the compositor itself does.
--
-- The modifier is ALT, because the host session keeps SUPER.
hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1 })

hl.config({
    general = { gaps_in = 6, gaps_out = 12, border_size = 1, resize_on_border = true },
    decoration = { rounding = 12 },
    misc = { disable_hyprland_logo = true, disable_splash_rendering = true },
})

-- Floating by default: the behaviour under test.
hl.window_rule({ name = "float-everything", match = { class = ".*" }, float = true })

local mod = "ALT"
hl.bind(mod .. " + Return", hl.dsp.exec_cmd("sh -c 'for t in foot kitty ghostty alacritty; do command -v $t >/dev/null && exec $t; done'"))
hl.bind(mod .. " + Q", hl.dsp.window.close())
hl.bind(mod .. " + V", hl.dsp.window.float({ action = "toggle" }))
hl.bind(mod .. " + F", hl.dsp.window.fullscreen({ mode = "maximized" }))
hl.bind(mod .. " + SHIFT + E", hl.dsp.exit())
hl.bind(mod .. " + mouse:272", hl.dsp.window.drag(), { mouse = true })
hl.bind(mod .. " + mouse:273", hl.dsp.window.resize(), { mouse = true })
