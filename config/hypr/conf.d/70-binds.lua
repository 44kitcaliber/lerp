-- Applications, windows, focus and workspaces. Shell bindings are in lerp.lua.

-- Wraps a POSIX sh script for exec. The scripts below contain no single quotes.
local function sh(script)
    return "sh -c '" .. script .. "'"
end

-- First installed terminal wins; $LERP_TERMINAL is tried first.
local terminal = [[for t in ${LERP_TERMINAL:-} kitty foot alacritty wezterm ghostty konsole; do
    [ -n "$t" ] && command -v "$t" >/dev/null 2>&1 && exec "$t"
done]]

local browser = [[for b in zen-browser zen firefox chromium google-chrome-stable brave; do
    command -v "$b" >/dev/null 2>&1 && exec "$b"
done]]

hl.bind("SUPER + W", hl.dsp.window.close())
hl.bind("SUPER + Q", hl.dsp.window.close())
hl.bind("SUPER + Return", hl.dsp.exec_cmd(sh(terminal)))

-- Needs the window plugin; without it hyprctl fails silently.
hl.bind("SUPER + T", hl.dsp.exec_cmd("hyprctl eval 'hl.plugin.hyprdecor.toggle_workspace_mode()'"))
hl.bind("SUPER + CTRL + T", hl.dsp.window.float({ action = "toggle" }))

hl.bind("SUPER + E", hl.dsp.exec_cmd(sh('xdg-open "$HOME"')))
hl.bind("SUPER + J", hl.dsp.layout("togglesplit"))
hl.bind("SUPER + H", hl.dsp.exec_cmd('bash -lc "${XDG_BIN_HOME:-$HOME/.local/bin}/nvim-help"'))
hl.bind("SUPER + B", hl.dsp.exec_cmd(sh(browser)))

for _, direction in ipairs({ "left", "right", "up", "down" }) do
    hl.bind("SUPER + " .. direction, hl.dsp.focus({ direction = direction }))
end

for i = 1, 10 do
    hl.bind("SUPER + " .. tostring(i % 10), hl.dsp.focus({ workspace = i }))
end

for i = 1, 10 do
    hl.bind("SUPER + SHIFT + " .. tostring(i % 10), hl.dsp.window.move({ workspace = i }))
end

hl.bind("SUPER + S", hl.dsp.workspace.toggle_special("magic"))
hl.bind("SUPER + SHIFT + S", hl.dsp.window.move({ workspace = "special:magic" }))

-- Wheel steps to the next or previous existing workspace on this monitor.
hl.bind("SUPER + mouse_down", hl.dsp.focus({ workspace = "e+1" }))
hl.bind("SUPER + mouse_up", hl.dsp.focus({ workspace = "e-1" }))

hl.bind("SUPER + mouse:272", hl.dsp.window.drag(), { mouse = true })
hl.bind("SUPER + mouse:273", hl.dsp.window.resize(), { mouse = true })
