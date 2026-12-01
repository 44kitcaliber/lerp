-- Hyprland entry point: conf.d/*.lua, window plugin, lerp.lua, user block last.

local home = os.getenv("HOME") or ""
local config_home = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
local Paths = dofile(config_home .. "/hypr/lerp-paths.lua")

require(Paths.config("hypr/conf.d/*.lua"))

local function read_file(path)
    local file = io.open(path, "r")
    if not file then return nil end
    local text = file:read("a") or ""
    file:close()
    return text
end

local function version_at_least(version, want)
    local function parse(s)
        if type(s) ~= "string" then return 0, 0, 0 end
        local a, b, c = s:gsub("^v", ""):match("^(%d+)%.?(%d*)%.?(%d*)")
        return tonumber(a) or 0, tonumber(b) or 0, tonumber(c) or 0
    end
    local a1, b1, c1 = parse(version)
    local a2, b2, c2 = parse(want)
    if a1 ~= a2 then return a1 > a2 end
    if b1 ~= b2 then return b1 > b2 end
    return c1 >= c2
end

local function plugin_loaded(name)
    for _, plugin in ipairs(hl.get_loaded_plugins() or {}) do
        if plugin.name == name then return true end
    end
    return false
end

-- Recovery switch: HYPRDECOR_DISABLE=1 or flag file turns the plugin off.
local windows_disabled = os.getenv("HYPRDECOR_DISABLE") == "1"
    or read_file(Paths.state("hyprdecor-disabled")) ~= nil

if not windows_disabled and version_at_least(hl.version(), "0.57.0") then
    hl.on("hyprland.start", function()
        hl.exec_cmd("systemd-cat -t hyprdecor '"
            .. Paths.bin("build-hyprdecor") .. "' --if-stale")
    end)
end

require(Paths.config("hypr/lerp.lua"))

-- Keep units and formats en_US without touching LANG or message catalogues.
for _, name in ipairs({
    "LC_TIME", "LC_NUMERIC", "LC_MONETARY", "LC_MEASUREMENT", "LC_PAPER",
    "LC_NAME", "LC_ADDRESS", "LC_TELEPHONE", "LC_IDENTIFICATION",
}) do
    hl.env(name, "en_US.UTF-8")
end

hl.exec_cmd("gsettings set org.gnome.desktop.wm.preferences button-layout ':minimize,maximize,close'")

if plugin_loaded("hyprdecor") then
    hl.exec_cmd("sh '" .. Paths.bin("hyprdecor-apply"):gsub("'", "'\\''") .. "'")
end

hl.bind("SUPER + SHIFT + W", hl.dsp.exec_cmd("sh '" .. Paths.bin("hypr-titlebars"):gsub("'", "'\\''") .. "'"))
hl.bind("SUPER + SHIFT + B", hl.dsp.global("lerp:bar-toggle"))

hl.config({
    cursor = {
        no_warps = true,
        no_hardware_cursors = true,
    },
    misc = {
        focus_on_activate = true,
    },
})

-- Only hyprlerp exposes this key; stock Hyprland returns nil.
local liquid = hl.get_config("decoration.lerp_liquid.enabled") ~= nil
if liquid then
    local liquid_cfg = {
        bezel_width = 36,
        dispersion = 0.09,
    }
    if hl.get_config("decoration.lerp_liquid.splay") ~= nil then
        liquid_cfg.splay = 0.55
    end
    hl.config({ decoration = { lerp_liquid = liquid_cfg } })
end

local function glassLayerRule(rule)
    if liquid then rule.liquid = true end
    hl.layer_rule(rule)
end

glassLayerRule({ name = "lerp-dock", match = { namespace = "lerp-dock" }, blur = true, ignore_alpha = 0.21, no_anim = true })
glassLayerRule({ name = "lerp-spotlight", match = { namespace = "lerp-spotlight" }, blur = true, ignore_alpha = 0.09, no_anim = true })
glassLayerRule({ name = "lerp-bar", match = { namespace = "lerp-bar" }, blur = true, ignore_alpha = 0.06, no_anim = true })
glassLayerRule({ name = "lerp-osd", match = { namespace = "lerp-osd" }, blur = true, ignore_alpha = 0.05, no_anim = true })
glassLayerRule({ name = "lerp-switcher", match = { namespace = "lerp-switcher" }, blur = true, ignore_alpha = 0.12, no_anim = true })
glassLayerRule({ name = "lerp-wallpaper", match = { namespace = "lerp-wallpaper" }, blur = true, ignore_alpha = 0.10, no_anim = true })
glassLayerRule({ name = "lerp-polkit", match = { namespace = "lerp-polkit" }, blur = true, ignore_alpha = 0.06, no_anim = true })
glassLayerRule({ name = "lerp-globalshortcuts", match = { namespace = "lerp-globalshortcuts" }, blur = true, ignore_alpha = 0.06, no_anim = true })
glassLayerRule({ name = "lerp-plugins", match = { namespace = "^lerp-plugin-(menu|overlay)-" }, blur = true, ignore_alpha = 0.06, no_anim = true })
hl.layer_rule({ name = "lerp-desktop", match = { namespace = "lerp-desktop" }, blur = true, ignore_alpha = 0.21, no_anim = true })

for _, name in ipairs({ "lerp-bar-bg", "lerp-screenshot", "lerp-dialog", "selection", "hyprpicker" }) do
    hl.layer_rule({ name = name, match = { namespace = name }, no_anim = true })
end

if not (liquid and pcall(hl.layer_rule, { name = "lerp-notif-bg", match = { namespace = "lerp-notif-bg" }, blur = true, blur_mask = 0.22, no_anim = true })) then
    hl.layer_rule({ name = "lerp-notif-bg", match = { namespace = "lerp-notif-bg" }, no_anim = true })
end

hl.bind("SUPER + comma", hl.dsp.global("lerp:settings"))

-- User shortcut overrides managed by Lerp Settings.
pcall(dofile, Paths.config("lerp/shortcuts.lua"))

-- >>> Lerp user block >>>
-- Runs last and survives installer updates. Keep machine overrides here or in conf.d/99-local.lua.
-- hl.monitor({ output = "desc:Vendor Model Serial", mode = "2560x1440@144", position = "0x0", scale = 1 })
-- hl.bind("SUPER + F12", hl.dsp.exec_cmd("kitty"))
-- <<< Lerp user block <<<
