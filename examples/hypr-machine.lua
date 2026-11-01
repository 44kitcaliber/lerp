-- Machine-specific Hyprland settings (example only; not installed).
--
-- Copy the snippets you need into ~/.config/hypr/conf.d/99-local.lua (created
-- once by install.sh, loaded last in conf.d) or into the preserved
-- `Lerp user block` at the end of hyprland.lua. Shared config never guesses
-- monitor names, serials, or touchpads.

-- A monitor rule keyed by make/model/serial wins over conf.d/00-monitors.lua.
-- hl.monitor({
--     output = "desc:Apple Computer Inc. Studio Display 0000000000",
--     mode = "5120x2880@60",
--     position = "0x0",
--     scale = 2,
--     bitdepth = 10,
--     cm = "srgb",
-- })

-- A second screen to the right, scaled for its pixel density.
-- hl.monitor({ output = "DP-2", mode = "highres", position = "auto-right", scale = 1.5 })

-- Per-device input tuning; device names come from `hyprctl devices -j`.
-- hl.device({
--     name = "logitech-mx-master-3s",
--     sensitivity = -0.2,
--     accel_profile = "adaptive",
-- })

-- hl.device({
--     name = "elan-touchpad",
--     natural_scroll = true,
--     tap_to_click = true,
--     scroll_factor = 0.7,
-- })

-- Keep a workspace pinned to one output.
-- hl.workspace_rule({ workspace = "10", monitor = "DP-2", default = true })

-- Notes:
-- - conf.d/60-input.lua uses a flat global pointer profile; the shell applies
--   adaptive acceleration to the touchpad it finds. A hl.device block overrides both.
-- - conf.d/00-monitors.lua runs every screen at its highest resolution/refresh
--   with scale = auto. A per-output rule pins scale reliably.
-- - The window plugin remembers floating size and tiled state per app in
--   ~/.local/state/hyprdecor/. Delete that file to forget every app.
-- - Title-bar state lives in ~/.local/state/hypr-titlebars; Super + Shift + W
--   toggles it and hypr-titlebars writes the new value.
