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

local function detect_vm()
    local env = os.getenv("LERP_VM")
    if env == "1" then return true end
    if env == "0" then return false end

    local function read_lower(path)
        local f = io.open(path, "r")
        if not f then return "" end
        local text = (f:read("a") or ""):lower()
        f:close()
        return text
    end

    local dmi = read_lower("/sys/class/dmi/id/product_name")
        .. " " .. read_lower("/sys/class/dmi/id/sys_vendor")
        .. " " .. read_lower("/sys/class/dmi/id/board_vendor")
    for _, marker in ipairs({
        "qemu", "kvm", "bochs", "vmware", "virtualbox", "vbox",
        "parallels", "xen", "hyper-v", "virtual machine", "bhyve",
        "utm", "apple virtualization",
    }) do
        if dmi:find(marker, 1, true) then return true end
    end

    local cpuinfo = read_lower("/proc/cpuinfo")
    if cpuinfo:find("flags%s*:[^\n]*%f[%w]hypervisor%f[%W]") then
        return true
    end
    return false
end

Paths.is_vm = detect_vm()

return Paths
