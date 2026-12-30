#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source_dir="$script_dir/../Tools/apple-silicon-sensors"
binary="$source_dir/apple-silicon-sensors.plugin"

make -C "$source_dir" apple-silicon-sensors.plugin

if [ "${1:-}" = "--build-only" ]; then
    printf '%s\n' "$binary"
    exit 0
fi

static_etc='/usr/local/netdata/etc/netdata'
static_plugins="$static_etc/custom-plugins.d"
homebrew_etc='/opt/homebrew/etc/netdata'
homebrew_plugins="$homebrew_etc/custom-plugins.d"
daemon_label=''
daemon_info=''
for label in com.github.netdata homebrew.mxcl.netdata netdata com.netdata.netdata; do
    if daemon_info=$(launchctl print "system/$label" 2>/dev/null); then
        daemon_label="$label"
        break
    fi
done

install_kind=''
if [ -n "$daemon_label" ]; then
    daemon_program=$(printf '%s\n' "$daemon_info" | awk -F'= ' '$1 ~ /^[[:space:]]*program[[:space:]]*$/ {print $2; exit}')
    case "$daemon_program" in
        /opt/homebrew/*)
            install_kind='homebrew'
            ;;
        /usr/local/netdata/*)
            install_kind='static'
            ;;
        *)
            printf '%s\n' 'could not determine the active Netdata installation' >&2
            exit 1
            ;;
    esac
elif [ -d "$homebrew_etc" ]; then
    install_kind='homebrew'
elif [ -d "$static_etc" ]; then
    install_kind='static'
fi

case "$install_kind" in
    static)
        if [ "$(id -u)" -ne 0 ]; then
            printf '%s\n' 'the static Netdata installation requires root; rerun with sudo' >&2
            exit 1
        fi
        install -d -m 0755 "$static_plugins"
        group='wheel'
        mode='0755'
        if dscl . -read /Groups/netdata >/dev/null 2>&1; then
            group='netdata'
            mode='0750'
        fi
        install -o root -g "$group" -m "$mode" "$binary" \
            "$static_plugins/apple-silicon-sensors.plugin"
        ;;
    homebrew)
        if [ -n "$daemon_label" ] && [ "$(id -u)" -ne 0 ]; then
            printf '%s\n' "Netdata is managed by system/$daemon_label; rerun with sudo" >&2
            exit 1
        fi
        if [ -z "$daemon_label" ] && [ "$(id -u)" -eq 0 ]; then
            printf '%s\n' 'the Homebrew Netdata installation must run as the normal user; do not use sudo' >&2
            exit 1
        fi
        if [ ! -d "$homebrew_etc" ]; then
            printf '%s\n' "missing Homebrew Netdata config directory: $homebrew_etc" >&2
            exit 1
        fi
        owner_user=$(stat -f '%Su' "$homebrew_etc")
        if [ "$(id -u)" -eq 0 ]; then
            sudo -u "$owner_user" sh -c 'mkdir -p "$1" && install -m 0755 "$2" "$1/apple-silicon-sensors.plugin"' _ \
                "$homebrew_plugins" "$binary"
        else
            mkdir -p "$homebrew_plugins"
            install -m 0755 "$binary" "$homebrew_plugins/apple-silicon-sensors.plugin"
        fi
        ;;
    *)
        printf '%s\n' 'could not find a Netdata installation' >&2
        exit 1
        ;;
esac

if [ -n "$daemon_label" ]; then
    launchctl kickstart -k "system/$daemon_label"
elif [ "$install_kind" = 'homebrew' ]; then
    if [ -x /opt/homebrew/bin/brew ]; then
        brew_bin='/opt/homebrew/bin/brew'
    else
        brew_bin='brew'
    fi
    "$brew_bin" services restart netdata
fi
