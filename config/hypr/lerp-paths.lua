-- XDG roots and path builders for the Lua config.
-- Unset env vars fall back to defaults; empty strings are preserved.

local home = os.getenv("HOME") or ""

local Paths = {
    home = home,
    config_home = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config"),
    data_home = os.getenv("XDG_DATA_HOME") or (home .. "/.local/share"),
    state_home = os.getenv("XDG_STATE_HOME") or (home .. "/.local/state"),
    cache_home = os.getenv("XDG_CACHE_HOME") or (home .. "/.cache"),
    bin_home = os.getenv("XDG_BIN_HOME") or (home .. "/.local/bin"),
}

for key, field in pairs({
    config = "config_home",
    data = "data_home",
    state = "state_home",
    cache = "cache_home",
    bin = "bin_home",
}) do
    Paths[key] = function(relative)
        return Paths[field] .. "/" .. relative
    end
end

return Paths
