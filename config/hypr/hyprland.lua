-- Hyprland entry point: conf.d/*.lua, window plugin, lerp.lua, user block last.

local home = os.getenv("HOME") or ""
local config_home = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
local hypr_dir = os.getenv("LERP_HYPR_CONFIG_DIR") or (config_home .. "/hypr")
local Paths = dofile(hypr_dir .. "/lerp-paths.lua")

require(hypr_dir .. "/conf.d/*.lua")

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
        local runtime_dir = os.getenv("LERP_RUNTIME_DIR") or "/opt/lerp/current"
        local prebuilt = runtime_dir .. "/lib/hyprdecor/hyprdecor.so"
        local f = io.open(prebuilt, "r")
        if f then
            f:close()
            hl.exec_cmd("hyprctl plugin load '" .. prebuilt:gsub("'", "'\\''")
                .. "' && sh '" .. Paths.bin("hyprdecor-apply"):gsub("'", "'\\''") .. "'")
        else
            hl.exec_cmd("sh '" .. Paths.bin("build-hyprdecor"):gsub("'", "'\\''") .. "' --if-stale")
        end
    end)
end

require(hypr_dir .. "/lerp.lua")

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
        no_hardware_cursors = Paths.is_vm and true or 2, -- software cursor in VMs; auto on bare metal
    },
    misc = {
        focus_on_activate = true,
        disable_hyprland_logo = true,
        disable_splash_rendering = true,
        force_default_wallpaper = 0,
        disable_hyprland_guiutils_check = true,
        enable_anr_dialog = false,
    },
    ecosystem = {
        no_update_news = true,
        no_donation_nag = true,
    },
})

-- Only hyprlerp exposes this key; skip heavy Liquid Glass refraction passes inside VMs.
local liquid = (not Paths.is_vm) and hl.get_config("decoration.lerp_liquid.enabled") ~= nil
if liquid then
    local liquid_cfg = {
        bezel_width = 36,
        dispersion = 0.09,
    }
    if hl.get_config("decoration.lerp_liquid.splay") ~= nil then
        liquid_cfg.splay = 0.55
    end
    hl.config({
        decoration = { lerp_liquid = liquid_cfg },
        -- Safe on hyprlerp: dead-locker recovery only (live locks cannot be hijacked).
        misc = { allow_session_lock_restore = true },
    })
end

local function glassLayerRule(rule)
    if liquid then rule.liquid = true end
    local ok = pcall(hl.layer_rule, rule)
    if not ok and rule.blur_input_region then
        rule.blur_input_region = nil
        hl.layer_rule(rule)
    end
end

glassLayerRule({ name = "lerp-dock", match = { namespace = "lerp-dock" }, blur = true, ignore_alpha = 0.21, blur_input_region = true, no_anim = true })
glassLayerRule({ name = "lerp-spotlight", match = { namespace = "lerp-spotlight" }, blur = true, ignore_alpha = 0.09, blur_input_region = true, no_anim = true })
glassLayerRule({ name = "lerp-bar", match = { namespace = "lerp-bar" }, blur = true, ignore_alpha = 0.06, blur_input_region = true, no_anim = true })
glassLayerRule({ name = "lerp-osd", match = { namespace = "lerp-osd" }, blur = true, ignore_alpha = 0.05, no_anim = true })
glassLayerRule({ name = "lerp-switcher", match = { namespace = "lerp-switcher" }, blur = true, ignore_alpha = 0.12, blur_input_region = true, no_anim = true })
hl.layer_rule({ name = "lerp-overview", match = { namespace = "lerp-overview" }, no_anim = true })
glassLayerRule({ name = "lerp-wallpaper", match = { namespace = "lerp-wallpaper" }, blur = true, ignore_alpha = 0.10, blur_input_region = true, no_anim = true })
-- Rule regexes must match the whole namespace (RE2 FullMatch): end prefixes with ".*".
glassLayerRule({ name = "lerp-plugins", match = { namespace = "^lerp-plugin-(menu|overlay)-.*" }, blur = true, ignore_alpha = 0.06, blur_input_region = true, no_anim = true })

for _, name in ipairs({
    "lerp-desktop", "lerp-polkit", "lerp-globalshortcuts",
    "lerp-bar-bg", "lerp-bar-strip", "lerp-bar-dismiss",
    "lerp-spotlight-dismiss", "lerp-switcher-dismiss", "lerp-wallpaper-dismiss",
    "lerp-plugin-dismiss",
    "lerp-screenshot", "lerp-screenshot-status", "lerp-dock-drag",
    "lerp-dialog", "selection", "hyprpicker",
}) do
    hl.layer_rule({ name = name, match = { namespace = name }, no_anim = true })
end

if not (liquid and pcall(hl.layer_rule, { name = "lerp-notif-bg", match = { namespace = "lerp-notif-bg" }, blur = true, blur_mask = 0.22, no_anim = true })) then
    hl.layer_rule({ name = "lerp-notif-bg", match = { namespace = "lerp-notif-bg" }, no_anim = true })
end

hl.bind("SUPER + comma", hl.dsp.global("lerp:settings"))

-- User shortcut overrides managed by Lerp Settings.
pcall(dofile, Paths.config("lerp/shortcuts.lua"))

-- Persisted display rules saved by Lerp Settings (before the user block so manual overrides still win).
local function parse_json(src)
    if type(src) ~= "string" then return nil end
    local i, n = 1, #src
    local function skip_ws()
        local _, e = src:find("^[ \t\r\n]*", i)
        i = (e or (i - 1)) + 1
    end
    local parse_val
    local function parse_str()
        i = i + 1
        local out = {}
        while i <= n do
            local c = src:sub(i, i)
            if c == '"' then i = i + 1; return table.concat(out) end
            if c == "\\" then
                i = i + 1
                local esc = src:sub(i, i)
                local map = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
                if map[esc] then
                    out[#out + 1] = map[esc]
                    i = i + 1
                elseif esc == "u" then
                    local hex = src:sub(i + 1, i + 4)
                    if not hex:match("^%x%x%x%x$") then return nil end
                    local cp = tonumber(hex, 16)
                    if utf8 and cp and (cp < 0xD800 or cp > 0xDFFF) then
                        out[#out + 1] = utf8.char(cp)
                    end
                    i = i + 5
                else
                    return nil
                end
            else
                local s, e = src:find('^[^"\\]+', i)
                if not s then return nil end
                out[#out + 1] = src:sub(s, e)
                i = e + 1
            end
        end
        return nil
    end
    local function parse_num()
        local s, e = src:find("^%-?%d+%.?%d*[eE]?[%+%-]?%d*", i)
        if not s then return nil end
        local raw = src:sub(s, e)
        local v = tonumber(raw)
        if v == nil then return nil end
        i = e + 1
        return v
    end
    local function parse_arr()
        i = i + 1
        local out = {}
        skip_ws()
        if src:sub(i, i) == "]" then i = i + 1; return out end
        while i <= n do
            local v, ok = parse_val()
            if not ok then return nil end
            out[#out + 1] = v
            skip_ws()
            local c = src:sub(i, i)
            if c == "]" then i = i + 1; return out end
            if c ~= "," then return nil end
            i = i + 1
            skip_ws()
        end
        return nil
    end
    local function parse_obj()
        i = i + 1
        local out = {}
        skip_ws()
        if src:sub(i, i) == "}" then i = i + 1; return out end
        while i <= n do
            if src:sub(i, i) ~= '"' then return nil end
            local k = parse_str()
            if k == nil then return nil end
            skip_ws()
            if src:sub(i, i) ~= ":" then return nil end
            i = i + 1
            skip_ws()
            local v, ok = parse_val()
            if not ok then return nil end
            out[k] = v
            skip_ws()
            local c = src:sub(i, i)
            if c == "}" then i = i + 1; return out end
            if c ~= "," then return nil end
            i = i + 1
            skip_ws()
        end
        return nil
    end
    parse_val = function()
        skip_ws()
        local c = src:sub(i, i)
        if c == '"' then local s = parse_str(); return s, s ~= nil end
        if c == "{" then local o = parse_obj(); return o, o ~= nil end
        if c == "[" then local a = parse_arr(); return a, a ~= nil end
        if src:sub(i, i + 3) == "true" then i = i + 4; return true, true end
        if src:sub(i, i + 4) == "false" then i = i + 5; return false, true end
        if src:sub(i, i + 3) == "null" then i = i + 4; return nil, true end
        local num = parse_num()
        if num ~= nil then return num, true end
        return nil, false
    end
    local val, ok = parse_val()
    if not ok then return nil end
    skip_ws()
    if i <= n then return nil end
    return val
end

local function normalize_display_mode(raw)
    if type(raw) ~= "string" then return nil end
    local trimmed = raw:match("^%s*(.-)%s*$")
    local lower = trimmed:lower()
    if lower == "preferred" or lower == "highres" or lower == "highrr" or lower == "auto" then
        return trimmed
    end
    local stripped = trimmed:gsub("[Hh][Zz]$", "")
    local w, h, rr = stripped:match("^(%d+)x(%d+)@(%d+%.%d+)$")
    if not w then
        w, h, rr = stripped:match("^(%d+)x(%d+)@(%d+)$")
    end
    if not w then return nil end
    local rate = tonumber(rr)
    if not rate or rate <= 0 then return nil end
    return string.format("%sx%s@%.2f", w, h, rate)
end

local function apply_saved_displays()
    local text = read_file(Paths.config("lerp/displays.json"))
    if not text or text == "" then return end
    local data = parse_json(text)
    if type(data) ~= "table" or type(data.modes) ~= "table" then return end
    local geometries = type(data.geometry) == "table" and data.geometry or {}
    local options = type(data.options) == "table" and data.options or {}
    local valid_cm = {
        auto = true, srgb = true, wide = true, hdr = true,
        hdredid = true, dcip3 = true, dp3 = true, adobe = true,
    }
    local outputs = {}
    for output in pairs(data.modes) do
        if type(output) == "string" and output ~= "" then
            outputs[#outputs + 1] = output
        end
    end
    table.sort(outputs)
    for _, output in ipairs(outputs) do
        local mode = normalize_display_mode(data.modes[output])
        if mode then
            local g = type(geometries[output]) == "table" and geometries[output] or {}
            local pos = type(g.pos) == "string" and g.pos:match("^%s*(.-)%s*$") or ""
            if pos ~= "auto" and not pos:match("^%-?%d+x%-?%d+$") then
                pos = "auto"
            end
            local scale = type(g.scale) == "number" and g.scale == g.scale and g.scale > 0 and g.scale < math.huge and g.scale or 1
            local spec = { output = output, mode = mode, position = pos, scale = scale }
            local o = type(options[output]) == "table" and options[output] or nil
            if o then
                if o.bitdepth == 8 or o.bitdepth == 10 then
                    spec.bitdepth = o.bitdepth
                end
                if type(o.cm) == "string" then
                    local cm = o.cm:match("^%s*(.-)%s*$"):lower()
                    if valid_cm[cm] then
                        spec.cm = cm
                    end
                end
                if o.vrr == 0 or o.vrr == 1 or o.vrr == 2 then
                    spec.vrr = o.vrr
                end
            end
            pcall(hl.monitor, spec)
        end
    end
end

pcall(apply_saved_displays)

-- >>> Lerp user block >>>
-- Runs last and survives installer updates. Keep machine overrides here or in conf.d/99-local.lua.
-- hl.monitor({ output = "desc:Vendor Model Serial", mode = "2560x1440@144", position = "0x0", scale = 1 })
-- hl.bind("SUPER + F12", hl.dsp.exec_cmd("kitty"))
-- <<< Lerp user block <<<
