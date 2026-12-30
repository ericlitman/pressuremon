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

static_plugins='/usr/local/netdata/usr/libexec/netdata/plugins.d'
homebrew_plugins='/opt/homebrew/opt/netdata/libexec/netdata/plugins.d'

if [ -d "$static_plugins" ]; then
    if [ "$(id -u)" -ne 0 ]; then
        printf '%s\n' 'the static Netdata installation requires root; rerun with sudo' >&2
        exit 1
    fi

    install -m 0755 "$binary" "$static_plugins/apple-silicon-sensors.plugin"
    if dscl . -read /Groups/netdata >/dev/null 2>&1; then
        chown root:netdata "$static_plugins/apple-silicon-sensors.plugin"
        chmod 0750 "$static_plugins/apple-silicon-sensors.plugin"
    else
        chown root:wheel "$static_plugins/apple-silicon-sensors.plugin"
        chmod 0755 "$static_plugins/apple-silicon-sensors.plugin"
    fi
    launchctl kickstart -k system/com.github.netdata 2>/dev/null || \
        launchctl kickstart -k system/netdata 2>/dev/null || \
        launchctl kickstart -k system/com.netdata.netdata
    exit 0
fi

if [ -d "$homebrew_plugins" ]; then
    daemon_label=""
    for label in com.github.netdata netdata com.netdata.netdata; do
        if launchctl print "system/$label" >/dev/null 2>&1; then
            daemon_label="$label"
            break
        fi
    done

    if [ -n "$daemon_label" ] && [ "$(id -u)" -ne 0 ]; then
        printf '%s\n' "Netdata is managed by system/$daemon_label; rerun with sudo" >&2
        exit 1
    fi

    if [ -z "$daemon_label" ] && [ "$(id -u)" -eq 0 ]; then
        printf '%s\n' 'the Homebrew Netdata installation must run as the normal user; do not use sudo' >&2
        exit 1
    fi

    owner=$(stat -f '%Su:%Sg' "$homebrew_plugins")
    install -m 0755 "$binary" "$homebrew_plugins/apple-silicon-sensors.plugin"
    if [ "$(id -u)" -eq 0 ]; then
        chown "$owner" "$homebrew_plugins/apple-silicon-sensors.plugin"
    fi

    if [ -n "$daemon_label" ]; then
        launchctl kickstart -k "system/$daemon_label"
    else
        /opt/homebrew/bin/brew services restart netdata 2>/dev/null || brew services restart netdata
    fi
    exit 0
fi

printf '%s\n' 'could not find a Netdata plugins.d directory' >&2
exit 1
