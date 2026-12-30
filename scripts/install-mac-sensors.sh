#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source_dir="$script_dir/../Tools/apple-silicon-sensors"
binary="$source_dir/apple-silicon-sensors.plugin"

update_netdata_conf_script='
set -eu
config=$1
target_group=${2:-}
config_dir=$(dirname -- "$config")
if [ -L "$config" ] || [ -d "$config" ]; then
    printf "%s\n" "refusing to replace non-file: $config" >&2
    exit 1
fi
if [ -e "$config" ]; then
    mode=$(stat -f "%Lp" "$config")
    owner=$(stat -f "%Su" "$config")
    group=$(stat -f "%Sg" "$config")
else
    mode=0644
    owner=$(id -un)
    group=$(id -gn)
    if [ -n "$target_group" ]; then
        owner=root
        group=$target_group
    fi
fi

tmp=$(mktemp "$config_dir/.netdata.conf.XXXXXX")
trap "rm -f \"\$tmp\"" EXIT INT TERM
if [ -e "$config" ]; then
    awk "
        function is_header(line) {
            return line ~ /^[[:space:]]*\[[^][]+\][[:space:]]*\$/
        }
        function is_target(line) {
            return line ~ /^[[:space:]]*\[plugin:apple-silicon-sensors\][[:space:]]*\$/
        }
        function is_update(line) {
            return line ~ /^[[:space:]]*#?[[:space:]]*update[[:space:]]+every[[:space:]]*=/
        }
        {
            if (is_header(\$0)) {
                if (in_target && !found_update) {
                    print \"\tupdate every = 5\"
                }
                in_target = is_target(\$0)
                if (in_target) {
                    found_section = 1
                    found_update = 0
                }
            }
            if (in_target && is_update(\$0)) {
                if (!found_update) {
                    print \"\tupdate every = 5\"
                }
                found_update = 1
                next
            }
            print \$0
            last_line = \$0
        }
        END {
            if (in_target && !found_update) {
                print \"\tupdate every = 5\"
            }
            if (!found_section) {
                if (NR > 0 && last_line != \"\") {
                    print \"\"
                }
                print \"[plugin:apple-silicon-sensors]\"
                print \"\tupdate every = 5\"
            }
        }
    " "$config" > "$tmp"
else
    printf "[plugin:apple-silicon-sensors]\n\tupdate every = 5\n" > "$tmp"
fi
chmod "$mode" "$tmp"
if [ -n "$target_group" ]; then
    chown "$owner:$group" "$tmp"
fi
mv -f "$tmp" "$config"
trap - EXIT INT TERM
'

make -C "$source_dir" apple-silicon-sensors.plugin

if [ "${1:-}" = "--build-only" ]; then
    printf '%s\n' "$binary"
    exit 0
fi

static_etc='/usr/local/netdata/etc/netdata'
static_plugins="$static_etc/custom-plugins.d"
static_legacy_plugin='/usr/local/netdata/usr/libexec/netdata/plugins.d/apple-silicon-sensors.plugin'
homebrew_etc='/opt/homebrew/etc/netdata'
homebrew_plugins="$homebrew_etc/custom-plugins.d"
homebrew_legacy_plugin='/opt/homebrew/opt/netdata/libexec/netdata/plugins.d/apple-silicon-sensors.plugin'
daemon_label=''
daemon_info=''
fallback_label=''
fallback_info=''
for label in com.github.netdata homebrew.mxcl.netdata netdata com.netdata.netdata; do
    if candidate_info=$(launchctl print "system/$label" 2>/dev/null); then
        if printf '%s\n' "$candidate_info" | awk -F'= ' '$1 ~ /^[[:space:]]*state[[:space:]]*$/ && $2 == "running" { found=1; exit } END { exit !found }'; then
            daemon_label="$label"
            daemon_info="$candidate_info"
            break
        fi
        if [ -z "$fallback_label" ]; then
            fallback_label="$label"
            fallback_info="$candidate_info"
        fi
    fi
done
if [ -z "$daemon_label" ] && [ -n "$fallback_label" ]; then
    daemon_label="$fallback_label"
    daemon_info="$fallback_info"
fi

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
    printf '%s\n' 'static Netdata found, but no supported LaunchDaemon is loaded; cannot restart Netdata' >&2
    exit 1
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
        rm -f "$static_legacy_plugin"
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
        owner_user=$(stat -f '%Su' /opt/homebrew 2>/dev/null || true)
        if [ ! -d "$homebrew_etc" ]; then
            printf '%s\n' "missing Homebrew Netdata config directory: $homebrew_etc" >&2
            exit 1
        fi
        if [ "$(id -u)" -eq 0 ]; then
            if [ -z "$owner_user" ] || [ "$(id -u "$owner_user")" -eq 0 ]; then
                printf '%s\n' 'Homebrew prefix is owned by root; refusing privileged install' >&2
                exit 1
            fi
            sudo -u "$owner_user" sh -c '
                set -eu
                mkdir -p "$1"
                tmp=$(mktemp "$1/.apple-silicon-sensors.plugin.XXXXXX")
                trap '\''rm -f "$tmp"'\'' EXIT INT TERM
                cat > "$tmp"
                chmod 0755 "$tmp"
                mv -f "$tmp" "$1/apple-silicon-sensors.plugin"
                trap - EXIT INT TERM
                rm -f "$2"
            ' _ "$homebrew_plugins" "$homebrew_legacy_plugin" < "$binary"
        else
            mkdir -p "$homebrew_plugins"
            install -m 0755 "$binary" "$homebrew_plugins/apple-silicon-sensors.plugin"
            rm -f "$homebrew_legacy_plugin"
        fi
        ;;
    *)
        printf '%s\n' 'could not find a Netdata installation' >&2
        exit 1
        ;;
esac

case "$install_kind" in
    static)
        sh -c "$update_netdata_conf_script" _ "$static_etc/netdata.conf" "$group"
        ;;
    homebrew)
        if [ "$(id -u)" -eq 0 ]; then
            sudo -u "$owner_user" sh -c "$update_netdata_conf_script" _ "$homebrew_etc/netdata.conf"
        else
            sh -c "$update_netdata_conf_script" _ "$homebrew_etc/netdata.conf"
        fi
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
else
    printf '%s\n' 'Netdata was installed, but could not be restarted' >&2
    exit 1
fi
