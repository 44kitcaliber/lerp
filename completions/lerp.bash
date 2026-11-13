# Bash completion for lerp

_lerp_installed_shells() {
    lerp shell list 2>/dev/null | awk 'NR >= 1 && $1 != "no" { print ($1 == "*" ? $2 : $1) }'
}

_lerp_theme_packs() {
    lerp theme pack list 2>/dev/null | awk 'NR >= 1 && $1 != "no" { print $1 }'
}

_lerp_complete() {
    local cur prev cmd sub
    cur="${COMP_WORDS[COMP_CWORD]}"
    prev="${COMP_WORDS[COMP_CWORD-1]}"

    local top_cmds="config shell theme wallpaper screenshot record settings reload profile plugins doctor monitor window workspace keybinds appearance a11y share rice update restore version help"

    if (( COMP_CWORD == 1 )); then
        COMPREPLY=( $(compgen -W "$top_cmds --help --version" -- "$cur") )
        return 0
    fi

    cmd="${COMP_WORDS[1]}"
    sub="${COMP_WORDS[2]:-}"

    case "$cmd" in
        config)
            if (( COMP_CWORD == 2 )); then
                COMPREPLY=( $(compgen -W "get set reset list schema open export apply" -- "$cur") )
            elif [[ "$sub" == "export" ]]; then
                COMPREPLY=( $(compgen -f -- "$cur") )
            elif [[ "$sub" == "apply" ]]; then
                if [[ "$cur" == -* ]]; then
                    COMPREPLY=( $(compgen -W "--dry-run -n" -- "$cur") )
                else
                    COMPREPLY=( $(compgen -f -- "$cur") )
                fi
            fi
            ;;
        shell)
            if (( COMP_CWORD == 2 )); then
                COMPREPLY=( $(compgen -W "status list use" -- "$cur") )
            elif [[ "$sub" == "use" ]]; then
                if [[ "$cur" == -* ]]; then
                    COMPREPLY=( $(compgen -W "--no-restart" -- "$cur") )
                else
                    COMPREPLY=( $(compgen -W "$(_lerp_installed_shells)" -- "$cur") )
                fi
            fi
            ;;
        theme)
            if (( COMP_CWORD == 2 )); then
                COMPREPLY=( $(compgen -W "dark light auto accent pack list use apply show current validate" -- "$cur") )
            elif [[ "$sub" == "pack" ]]; then
                if (( COMP_CWORD == 3 )); then
                    COMPREPLY=( $(compgen -W "list apply" -- "$cur") )
                elif [[ "${COMP_WORDS[3]:-}" == "apply" ]]; then
                    if [[ "$cur" == -* ]]; then
                        COMPREPLY=( $(compgen -W "--dry-run -n" -- "$cur") )
                    else
                        COMPREPLY=( $(compgen -W "$(_lerp_theme_packs)" -- "$cur") $(compgen -d -- "$cur") )
                    fi
                fi
            fi
            ;;
        wallpaper)
            if (( COMP_CWORD == 2 )); then
                COMPREPLY=( $(compgen -W "set pair appearance list refresh toggle open close" -- "$cur") )
            else
                case "$sub" in
                    set|pair) COMPREPLY=( $(compgen -f -- "$cur") ) ;;
                    list) COMPREPLY=( $(compgen -d -- "$cur") ) ;;
                    appearance) COMPREPLY=( $(compgen -W "auto light dark dynamic" -- "$cur") ) ;;
                esac
            fi
            ;;
        screenshot)
            (( COMP_CWORD == 2 )) && COMPREPLY=( $(compgen -W "region window screen" -- "$cur") )
            ;;
        record)
            (( COMP_CWORD == 2 )) && COMPREPLY=( $(compgen -W "toggle" -- "$cur") )
            ;;
        settings)
            if [[ "$cur" == -* ]]; then
                COMPREPLY=( $(compgen -W "--toggle --pane -p" -- "$cur") )
            else
                COMPREPLY=( $(compgen -W "general appearance bar dock wallpaper displays sound network bluetooth keyboard mouse notifications privacy plugins about" -- "$cur") )
            fi
            ;;
        reload)
            COMPREPLY=( $(compgen -W "--full --dry-run" -- "$cur") )
            ;;
        profile)
            (( COMP_CWORD == 2 )) && COMPREPLY=( $(compgen -W "full lite" -- "$cur") )
            ;;
        plugins|plugin)
            (( COMP_CWORD == 2 )) && COMPREPLY=( $(compgen -W "list enable disable validate add update remove clone doctor" -- "$cur") )
            ;;
        monitor)
            (( COMP_CWORD == 2 )) && COMPREPLY=( $(compgen -W "list focused internal external-active external-only recover status" -- "$cur") )
            ;;
        window)
            (( COMP_CWORD == 2 )) && COMPREPLY=( $(compgen -W "pop unpop minimize restore-minimized show-minimized tiled-fullscreen transparency close-all state" -- "$cur") )
            ;;
        workspace)
            (( COMP_CWORD == 2 )) && COMPREPLY=( $(compgen -W "current set cycle list" -- "$cur") )
            ;;
        keybinds)
            COMPREPLY=( $(compgen -W "--print --json --help" -- "$cur") )
            ;;
        appearance)
            (( COMP_CWORD == 2 )) && COMPREPLY=( $(compgen -W "status animations blur shadows reduce-motion gaps corners aspect" -- "$cur") )
            ;;
        a11y)
            (( COMP_CWORD == 2 )) && COMPREPLY=( $(compgen -W "status orca high-contrast reduce-motion" -- "$cur") )
            ;;
        share)
            if (( COMP_CWORD == 2 )); then
                COMPREPLY=( $(compgen -W "screenshot text file" -- "$cur") )
            elif [[ "$sub" == "file" ]]; then
                COMPREPLY=( $(compgen -f -- "$cur") )
            elif [[ "$sub" == "screenshot" ]]; then
                COMPREPLY=( $(compgen -W "region window screen" -- "$cur") )
            fi
            ;;
        rice)
            (( COMP_CWORD == 2 )) && COMPREPLY=( $(compgen -W "doctor manifest list status" -- "$cur") )
            ;;
        update)
            COMPREPLY=( $(compgen -W "--dry-run --yes --help" -- "$cur") )
            ;;
        restore)
            COMPREPLY=( $(compgen -W "--list --latest --dry-run --yes --help" -- "$cur") )
            ;;
    esac
}

complete -F _lerp_complete lerp
