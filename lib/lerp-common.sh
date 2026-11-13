# Shared POSIX sh helpers for Lerp scripts.
# Sourced by bin/*, install.sh, scripts/export.sh, compositor/*, and hypr-lerp scripts.

# Locate lerp-dev: LERP_DEV > PATH/repo > optional build via tools/build-dev.sh.
# Usage: lerp_find_dev [repo_root] [auto_build=0] [prefer_repo=0]
lerp_find_dev() {
    _root=${1:-}
    _build=${2:-0}
    _prefer_repo=${3:-0}
    if [ -n "${LERP_DEV:-}" ]; then
        [ -x "$LERP_DEV" ] || return 1
        printf '%s' "$LERP_DEV"
        return 0
    fi
    if [ "$_prefer_repo" = 1 ] && [ -n "$_root" ] && [ -x "$_root/build/tools/lerp-dev" ]; then
        printf '%s' "$_root/build/tools/lerp-dev"
        return 0
    fi
    _found=$(command -v lerp-dev 2>/dev/null || true)
    if [ -n "$_found" ] && [ -x "$_found" ]; then
        printf '%s' "$_found"
        return 0
    fi
    if [ -n "$_root" ] && [ -x "$_root/build/tools/lerp-dev" ]; then
        printf '%s' "$_root/build/tools/lerp-dev"
        return 0
    fi
    if [ "$_build" = 1 ] && [ -n "$_root" ] && [ -x "$_root/tools/build-dev.sh" ]; then
        "$_root/tools/build-dev.sh" >/dev/null 2>&1 || return 1
        [ -x "$_root/build/tools/lerp-dev" ] || return 1
        printf '%s' "$_root/build/tools/lerp-dev"
        return 0
    fi
    return 1
}

# Read a scalar key from a simple TOML file, optionally scoped to [want_section]
# or root + [default_section].
# Usage: lerp_toml_get <file> <key> [want_section] [default_section]
lerp_toml_get() {
    _file=$1
    _key=$2
    _want=${3:-}
    _def=${4:-}
    [ -f "$_file" ] || return 1
    awk -v key="$_key" -v want="$_want" -v def="$_def" '
        BEGIN { section = "" }
        {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            if (line ~ /^#/ || line == "") next
            if (line ~ /^\[/) {
                sub(/[[:space:]]*#.*$/, "", line)
                sub(/[[:space:]]+$/, "", line)
                section = line
                next
            }
            if (want != "") {
                if (section != "[" want "]") next
            } else if (def != "") {
                if (section != "" && section != "[" def "]") next
            } else if (section != "") {
                next
            }
            if (match(line, "^" key "[[:space:]]*=")) {
                val = substr(line, RLENGTH + 1)
                sub(/^[[:space:]]+/, "", val)
                if (substr(val, 1, 1) == "\"") {
                    sub(/^"/, "", val)
                    sub(/".*$/, "", val)
                } else if (substr(val, 1, 1) == "\047") {
                    sub(/^\047/, "", val)
                    sub(/\047.*$/, "", val)
                } else {
                    sub(/[[:space:]]*#.*$/, "", val)
                    sub(/[[:space:]]+$/, "", val)
                }
                print val
                found = 1
                exit 0
            }
        }
        END { exit (found ? 0 : 1) }
    ' "$_file"
}

# Print the live Hyprland instance signature found under <runtime_dir>/hypr.
lerp_find_hypr_sig() {
    _rt=${1:-${XDG_RUNTIME_DIR:-/run/user/$(id -u)}}
    _found=""
    for _dir in "$_rt/hypr/"*; do
        [ -S "$_dir/.socket.sock" ] && _found=${_dir##*/}
    done
    [ -n "$_found" ] || return 1
    printf '%s' "$_found"
}

# Symlink <qml_root>/UI -> <ui_src> when <ui_src>/qmldir exists.
# If force=0, leaves an existing working <qml_root>/UI/qmldir untouched.
lerp_link_ui() {
    _src=$1
    _qml_root=$2
    _force=${3:-1}
    [ -f "$_src/qmldir" ] || return 1
    if [ "$_force" = 0 ] && [ -e "$_qml_root/UI/qmldir" ]; then
        return 0
    fi
    mkdir -p -- "$_qml_root" 2>/dev/null || return 1
    ln -sfn -- "$_src" "$_qml_root/UI"
}

# Start a command detached from the current session.
lerp_start_detached() {
    if command -v setsid >/dev/null 2>&1; then
        setsid "$@" </dev/null >/dev/null 2>&1 &
    else
        nohup "$@" </dev/null >/dev/null 2>&1 &
    fi
}

# Start awww-daemon if needed and wait until `awww query` responds.
# Usage: lerp_awww_wait [max_polls=10] [interval=0.3]
lerp_awww_wait() {
    _max=${1:-10}
    _interval=${2:-0.3}
    awww query >/dev/null 2>&1 && return 0
    if ! command -v pgrep >/dev/null 2>&1 || ! pgrep -x awww-daemon >/dev/null 2>&1; then
        lerp_start_detached awww-daemon
    fi
    _i=0
    while [ "$_i" -lt "$_max" ]; do
        sleep "$_interval"
        awww query >/dev/null 2>&1 && return 0
        _i=$((_i + 1))
    done
    return 1
}

# Resolve the sibling hyprlerp compositor checkout directory.
# Usage: lerp_find_hyprlerp <compositor_dir>
lerp_find_hyprlerp() {
    _here=$1
    if [ -n "${HYPRLERP_DIR:-}" ]; then
        printf '%s' "$HYPRLERP_DIR"
    elif [ -n "${HYPRLERP_SRC:-}" ]; then
        printf '%s' "$HYPRLERP_SRC"
    elif [ -d "$_here/../../hyprlerp" ] || [ ! -d "$HOME/git/lerp/hyprlerp" ]; then
        printf '%s' "$_here/../../hyprlerp"
    else
        printf '%s' "$HOME/git/lerp/hyprlerp"
    fi
}
