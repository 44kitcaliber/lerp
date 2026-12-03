-- Lerp session startup, shell shortcuts, hardware keys and lock.
-- Installer-owned. Runs after conf.d/*.lua (00..99) and unbinds/binds XF86
-- hardware/media chords; XF86 or post-lerp.lua overrides belong in the
-- Lerp user block at the end of hyprland.lua (other local bindings fit
-- conf.d/99-local.lua).

local home = os.getenv("HOME") or ""
local config_home = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
local state_home = os.getenv("XDG_STATE_HOME") or (home .. "/.local/state")

local hypr_dir = os.getenv("LERP_HYPR_CONFIG_DIR") or (config_home .. "/hypr")
local Paths = dofile(hypr_dir .. "/lerp-paths.lua")
assert(type(Paths) == "table"
    and type(Paths.config) == "function"
    and type(Paths.bin) == "function",
    "lerp-paths.lua must provide config() and bin()")

local function quote(value)
    return "'" .. value:gsub("'", "'\\''") .. "'"
end

local autostart_log = state_home .. "/lerp/autostart.log"

-- Run the service with combined output captured. Failure appends one record
-- and sends one notification; success stays silent.
local wrapper = [[mkdir -p "${1%/*}" 2>/dev/null || :
out=$(/bin/sh -c "$2" 2>&1); code=$?
if [ "$code" -eq 0 ]; then exit 0; fi
ts=$(date -Iseconds 2>/dev/null) || ts=$(date 2>/dev/null) || ts=
printf "%s autostart: %s failed (exit %s): %s\n" "$ts" "$0" "$code" "$out" >> "$1" 2>/dev/null || :
if command -v notify-send >/dev/null 2>&1; then notify-send -a Lerp "Autostart: $0 failed" "$out" >/dev/null 2>&1 || :; fi
exit "$code"]]

local function autostart(name, command)
    hl.exec_cmd("sh -c " .. quote(wrapper)
        .. " " .. quote(name)
        .. " " .. quote(autostart_log)
        .. " " .. quote(command))
end

hl.on("hyprland.start", function()
    autostart("scale-fix", "sh " .. quote(Paths.bin("lerp-scale-fix")))
    -- Long-lived daemons run directly so autostart's output-capture shell does not linger.
    hl.exec_cmd("awww-daemon")
    autostart("fcitx5", "command -v fcitx5 >/dev/null 2>&1 || exit 0; fcitx5 -d >/dev/null 2>&1")
    autostart("sleep-lock-hook", "sh " .. quote(Paths.config("quickshell/LerpLock/enable-sleep-lock.sh")))
    hl.exec_cmd("sh " .. quote(Paths.bin("lerp-start")))
end)

-- Shell shortcuts; the shell registers these names after it starts.
hl.bind("SUPER + Z", hl.dsp.global("lerp:settings"))
hl.bind("SUPER + V", hl.dsp.global("lerp:clipboard"))
hl.bind("SUPER + period", hl.dsp.global("lerp:emoji"))
hl.bind("SUPER + Space", hl.dsp.global("lerp:spotlight"))
hl.bind("ALT + TAB", hl.dsp.global("lerp:switcher-next"))
hl.bind("ALT + SHIFT + TAB", hl.dsp.global("lerp:switcher-prev"))
hl.bind("CTRL + ALT + W", hl.dsp.global("lerp:wallpapers"))
hl.bind("PRINT", hl.dsp.global("lerp:screenshot-region"))
hl.bind("SUPER + ALT + Escape", hl.dsp.global("lerp:force-quit"))

-- Releasing left Alt commits the switcher and still reaches the focused client.
hl.bind("ALT_L", hl.dsp.global("lerp:switcher-commit"),
    { release = true, non_consuming = true })

hl.bind("SUPER + L", hl.dsp.exec_cmd("sh "
    .. quote(Paths.config("quickshell/LerpLock/lock-via-ipc.sh"))))

local function hardware(chord, name, action, fallback, repeating)
    pcall(hl.unbind, chord)

    local options = { locked = true }
    if repeating then options.repeating = true end

    hl.bind(chord, function()
        local query = hl.global_shortcut_registered
        if query then
            if query("lerp", name) then
                hl.dispatch(hl.dsp.global("lerp:" .. name))
            else
                hl.dispatch(hl.dsp.exec_cmd(fallback))
            end
            return
        end

        local cmd = "qs -c Lerp ipc call hardware " .. action
            .. " >/dev/null 2>&1 || " .. fallback
        hl.dispatch(hl.dsp.exec_cmd("sh -c " .. quote(cmd)))
    end, options)
end

hardware("XF86AudioRaiseVolume", "hardware-volume-up", "volumeUp",
    "wpctl set-volume -l 1 @DEFAULT_AUDIO_SINK@ 5%+", true)
hardware("XF86AudioLowerVolume", "hardware-volume-down", "volumeDown",
    "wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-", true)
hardware("XF86AudioMute", "hardware-mute", "mute",
    "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle", false)
hardware("XF86AudioMicMute", "hardware-mic-mute", "micMute",
    "wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle", false)
hardware("XF86MonBrightnessUp", "hardware-brightness-up", "brightnessUp",
    "brightnessctl -q -c backlight set 5%+ 2>/dev/null || ddcutil setvcp 10 + 5", true)
hardware("XF86MonBrightnessDown", "hardware-brightness-down", "brightnessDown",
    "brightnessctl -q -n1 -c backlight set 5%- 2>/dev/null || ddcutil setvcp 10 - 5", true)
hardware("XF86KbdBrightnessUp", "hardware-keyboard-up", "keyboardUp",
    "brightnessctl -q -d '*kbd_backlight*' set 10%+", true)
hardware("XF86KbdBrightnessDown", "hardware-keyboard-down", "keyboardDown",
    "brightnessctl -q -d '*kbd_backlight*' set 10%-", true)

local function media(chord, name)
    pcall(hl.unbind, chord)
    hl.bind(chord, hl.dsp.global("lerp:" .. name), { locked = true })
end

media("XF86AudioPlay", "media-play-pause")
media("XF86AudioPause", "media-pause")
media("XF86AudioNext", "media-next")
media("XF86AudioPrev", "media-previous")
