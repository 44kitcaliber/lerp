# Fish completion for lerp

set -l __lerp_commands config shell theme wallpaper screenshot record settings reload profile plugins doctor monitor window workspace keybinds appearance a11y share rice update restore version help

complete -c lerp -f

# Top-level commands
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a config -d "Read, write, export and apply desktop settings"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a shell -d "Inspect or switch the active Quickshell presentation"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a theme -d "Switch colour scheme, appearance mode, or accent colour"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a wallpaper -d "Manage still, video and light/dark pair wallpapers"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a screenshot -d "Capture a region, window, or full screen"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a record -d "Toggle screen recording"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a settings -d "Open or toggle the standalone Settings app"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a reload -d "Safely reload Hyprland while keeping the shell healthy"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a profile -d "Switch shell profile (full|lite)"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a plugins -d "Manage Lerp plugins"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a doctor -d "Run a read-only session health report"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a monitor -d "Inspect and switch Hyprland outputs"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a window -d "Live Hyprland window actions"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a workspace -d "Change the active workspace layout"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a keybinds -d "Print live Hyprland keybindings"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a appearance -d "Toggle Hyprland appearance options"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a a11y -d "Accessibility controls"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a share -d "Copy screenshots, text or files to the clipboard"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a rice -d "Inspect or validate the Lerp manifest"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a update -d "Update Lerp components"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a restore -d "Restore backups created by install.sh"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a version -d "Show Lerp version"
complete -c lerp -n "not __fish_seen_subcommand_from $__lerp_commands" -a help -d "Show help"

# config
complete -c lerp -n "__fish_seen_subcommand_from config; and not __fish_seen_subcommand_from get set reset list schema open export apply" -a "get set reset list schema open export apply"
complete -c lerp -n "__fish_seen_subcommand_from config; and __fish_seen_subcommand_from apply" -l dry-run -s n -d "Preview without writing"
complete -c lerp -n "__fish_seen_subcommand_from config; and __fish_seen_subcommand_from apply export" -F

# shell
complete -c lerp -n "__fish_seen_subcommand_from shell; and not __fish_seen_subcommand_from status list use" -a "status list use"
complete -c lerp -n "__fish_seen_subcommand_from shell; and __fish_seen_subcommand_from use" -l no-restart -d "Do not restart a running shell"
complete -c lerp -n "__fish_seen_subcommand_from shell; and __fish_seen_subcommand_from use" -a "(lerp shell list 2>/dev/null | awk '\$1 != \"no\" { print (\$1 == \"*\" ? \$2 : \$1) }')"

# theme
complete -c lerp -n "__fish_seen_subcommand_from theme; and not __fish_seen_subcommand_from dark light auto accent pack list use apply show current validate" -a "dark light auto accent pack list use apply show current validate"
complete -c lerp -n "__fish_seen_subcommand_from theme; and __fish_seen_subcommand_from pack; and not __fish_seen_subcommand_from list apply" -a "list apply"
complete -c lerp -n "__fish_seen_subcommand_from theme; and __fish_seen_subcommand_from pack; and __fish_seen_subcommand_from apply" -l dry-run -s n -d "Preview without applying"
complete -c lerp -n "__fish_seen_subcommand_from theme; and __fish_seen_subcommand_from pack; and __fish_seen_subcommand_from apply" -a "(lerp theme pack list 2>/dev/null | awk '\$1 != \"no\" { print \$1 }')"
complete -c lerp -n "__fish_seen_subcommand_from theme; and __fish_seen_subcommand_from pack; and __fish_seen_subcommand_from apply" -F

# wallpaper
complete -c lerp -n "__fish_seen_subcommand_from wallpaper; and not __fish_seen_subcommand_from set pair appearance list refresh toggle open close" -a "set pair appearance list refresh toggle open close"
complete -c lerp -n "__fish_seen_subcommand_from wallpaper; and __fish_seen_subcommand_from set pair list" -F
complete -c lerp -n "__fish_seen_subcommand_from wallpaper; and __fish_seen_subcommand_from appearance" -a "auto light dark dynamic"

# screenshot & record
complete -c lerp -n "__fish_seen_subcommand_from screenshot" -a "region window screen"
complete -c lerp -n "__fish_seen_subcommand_from record" -a "toggle"

# settings
complete -c lerp -n "__fish_seen_subcommand_from settings" -l toggle -d "Toggle Settings window"
complete -c lerp -n "__fish_seen_subcommand_from settings" -s p -l pane -d "Open specific pane"
complete -c lerp -n "__fish_seen_subcommand_from settings" -a "general appearance bar dock wallpaper displays sound network bluetooth keyboard mouse notifications privacy plugins about"

# reload & profile
complete -c lerp -n "__fish_seen_subcommand_from reload" -l full -d "Full Hyprland reload"
complete -c lerp -n "__fish_seen_subcommand_from reload" -l dry-run -d "Preview without reloading"
complete -c lerp -n "__fish_seen_subcommand_from profile" -a "full lite"

# plugins & helpers
complete -c lerp -n "__fish_seen_subcommand_from plugins" -a "list enable disable validate add update remove clone doctor"
complete -c lerp -n "__fish_seen_subcommand_from monitor" -a "list focused internal external-active external-only recover status"
complete -c lerp -n "__fish_seen_subcommand_from window" -a "pop unpop minimize restore-minimized show-minimized tiled-fullscreen transparency close-all state"
complete -c lerp -n "__fish_seen_subcommand_from workspace" -a "current set cycle list"
complete -c lerp -n "__fish_seen_subcommand_from keybinds" -l print -d "Aligned table"
complete -c lerp -n "__fish_seen_subcommand_from keybinds" -l json -d "JSON output"
complete -c lerp -n "__fish_seen_subcommand_from appearance" -a "status animations blur shadows reduce-motion gaps corners aspect"
complete -c lerp -n "__fish_seen_subcommand_from a11y" -a "status orca high-contrast reduce-motion"
complete -c lerp -n "__fish_seen_subcommand_from share; and not __fish_seen_subcommand_from screenshot text file" -a "screenshot text file"
complete -c lerp -n "__fish_seen_subcommand_from share; and __fish_seen_subcommand_from file" -F
complete -c lerp -n "__fish_seen_subcommand_from share; and __fish_seen_subcommand_from screenshot" -a "region window screen"
complete -c lerp -n "__fish_seen_subcommand_from rice" -a "doctor manifest list status"
complete -c lerp -n "__fish_seen_subcommand_from update" -l dry-run -d "Preview update"
complete -c lerp -n "__fish_seen_subcommand_from restore" -l list -d "List backups"
complete -c lerp -n "__fish_seen_subcommand_from restore" -l latest -d "Restore newest backup"
complete -c lerp -n "__fish_seen_subcommand_from restore" -l dry-run -d "Preview restore"
