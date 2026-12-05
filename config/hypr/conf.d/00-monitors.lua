-- Every output. Machine-specific rules keyed by desc: go in 99-local.lua.
local home = os.getenv("HOME") or ""
local config_home = os.getenv("XDG_CONFIG_HOME") or (home .. "/.config")
local hypr_dir = os.getenv("LERP_HYPR_CONFIG_DIR") or (config_home .. "/hypr")
local Paths = dofile(hypr_dir .. "/lerp-paths.lua")

-- Virtual GPUs (QEMU/virtio, VMware, VirtualBox) advertise oversized EDID modes up to 5K;
-- prefer the VM window's native mode at 1x scale unless overridden in Displays settings.
hl.monitor({
    output = "",
    mode = Paths.is_vm and "preferred" or "highres",
    position = "auto",
    scale = Paths.is_vm and 1 or "auto",
    bitdepth = 8,
})
