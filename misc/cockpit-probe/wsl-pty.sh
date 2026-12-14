#!/usr/bin/env bash
# Helper shell for misc/cockpit-probe.l.  See native-pty.ps1.
if [ "${1:-}" = output ]; then
    printf 'CPATTACH\n'
    sleep 4
    exit 0
fi

while IFS= read -r line; do
    line=${line%$'\r'}
    case $line in
        SIZE)
            size=$(stty size 2>/dev/null || printf unknown)
            case $size in
                *' '*)
                    # stty prints "rows cols"; use the same AxA shape as the
                    # native PowerShell helper so both contexts measure the
                    # same marker.
                    printf 'SIZE:%sx%s\n' "${size%% *}" "${size##* }"
                    ;;
                *) printf 'SIZE:%s\n' "$size" ;;
            esac
            ;;
        ANSI)
            printf '\033[2;5HXY\033[?1h'
            ;;
        UNICODE)
            printf '日本語😀\n'
            ;;
        *)
            printf 'ECHO:%s\n' "$line"
            ;;
    esac
done
