#!/bin/sh
# Medved Radio guard: self-contained installer for Zapret Manager on OpenWrt.
# Usage: sh medved-radio.sh install | status | uninstall
# Checks every 30 seconds; does not disable or change automatic updates.
# MEDVED_ROOT / MEDVED_RUNTIME / MEDVED_INTERVAL / MEDVED_SETTLE are for tests.
set -u
umask 077

root=${MEDVED_ROOT:-}
root=${root%/}
runtime=${MEDVED_RUNTIME:-$root/tmp/medved-radio-guard}
interval=${MEDVED_INTERVAL:-30}
settle=${MEDVED_SETTLE:-2}
app=$root/www/zm/app.js
backend=$root/opt/zapret-manager-luci/backend.sh
html=$root/www/zm-webui.html
work=
pending=
sleeper=
applied_signature=

cleanup_work() {
    [ -z "$pending" ] || rm -f "$pending"
    [ -z "$work" ] || rm -rf "$work"
    pending=; work=
}
cleanup() {
    [ -z "$sleeper" ] || kill "$sleeper" 2>/dev/null
    cleanup_work
}
pause() {
    sleep "$1" 9>&- &
    sleeper=$!
    wait "$sleeper"
    sleeper=
}
busy() { [ -e "$root/tmp/zm_update_install.sh" ]; }
fingerprint() {
    sha256sum "$@" 2>/dev/null | awk '{ print $1 } END { if (NR != 3) exit 1 }'
}
atomic_replace() {
    local path=$1 name=$2
    cmp -s "$path" "$work/$name.new" && return 0
    pending=$(mktemp "$path.medved.XXXXXX") || return 1
    cp -p "$path" "$pending" && cat "$work/$name.new" > "$pending" || return 1
    # Recheck after staging: an updater may have started meanwhile.
    busy && return 3
    cmp -s "$path" "$work/$name.old" || return 3
    mv -f "$pending" "$path" || return 1
    pending=
}
prepare_and_apply() {
    local before expected kind js_hash
    busy && return 3
    before=$(fingerprint "$app" "$backend" "$html") || return 3
    for kind in "$app" "$backend" "$html"; do
        if [ -L "$kind" ]; then
            echo "Medved: file symlink requires review: $kind" >&2
            return 2
        fi
    done
    work=$(mktemp -d "$runtime/work.XXXXXX") || return 1
    cp -p "$app" "$work/app.old" && cp -p "$backend" "$work/backend.old" &&
        cp -p "$html" "$work/html.old" || return 1
    [ "$(fingerprint "$work/app.old" "$work/backend.old" "$work/html.old")" = "$before" ] || return 3
    for kind in app backend; do
        awk -v kind="$kind" -f "$runtime/patch.awk" "$work/$kind.old" > "$work/$kind.new" || return 2
    done
    sh -n "$work/backend.new" || return 2
    js_hash=$(sha256sum "$work/app.new") || return 1
    js_hash=${js_hash%% *}
    awk -v kind=html -v js_hash="$js_hash" -f "$runtime/patch.awk" "$work/html.old" > "$work/html.new" || return 2
    expected=$(fingerprint "$work/app.new" "$work/backend.new" "$work/html.new") || return 1
    if [ "$action" = check ]; then
        echo 'Medved: dashboard layout is compatible; no dashboard files changed'
        return 0
    fi
    if [ "$before" != "$expected" ]; then
        pause "$settle"
        busy && return 3
        [ "$(fingerprint "$app" "$backend" "$html")" = "$before" ] || return 3
        # Keep the most recent originals in RAM, outside the manager's cleanup paths.
        mkdir -p "$runtime/last-original" || return 1
        cp -p "$work/"*.old "$runtime/last-original/" || return 1
        atomic_replace "$backend" backend || return $?
        atomic_replace "$app" app || return $?
        atomic_replace "$html" html || return $?
        echo "Medved: station, ICY metadata and browser cache version restored"
    fi
    applied_signature=$expected
}
patch_once() {
    local rc=0
    prepare_and_apply || rc=$?
    cleanup_work
    return "$rc"
}
watch() {
    local last= rejected= signature rc
    echo "Medved: watching every ${interval}s; waiting while the manager updater is active"
    while :; do
        if ! busy && signature=$(fingerprint "$app" "$backend" "$html"); then
            if [ "$signature" != "$last" ] && [ "$signature" != "$rejected" ]; then
                rc=0
                patch_once || rc=$?
                case "$rc" in
                    0) last=$applied_signature; rejected= ;;
                    2) rejected=$signature ;;
                    3) : ;; # Files are missing/changing or the updater is running: retry later.
                    *) echo "Medved: patch failed (status $rc); will retry" >&2 ;;
                esac
            fi
        fi
        pause "$interval"
    done
}


usage() {
    cat <<'HELP'
Medved Radio for Zapret Manager (OpenWrt)
Usage: sh medved-radio.sh [install|status|uninstall|check|once|watch]
  install    Install/update the guard, enable autostart and start it (default).
  status     Show service state and recent logs.
  uninstall  Remove the guard service; leave the current radio catalogue alone.
  check      Validate compatibility without changing dashboard files.
  once       Restore Medved once (the service must be stopped).
  watch      Run the guard in the foreground (normally managed by procd).
The guard waits for manager updates, then adds only Medved to the new files.
Unknown layouts are left untouched and logged. Firmware sysupgrade is not covered.
HELP
}
require_openwrt() {
    [ "$(id -u)" = 0 ] || { echo 'Run as root on the OpenWrt router.' >&2; return 1; }
    [ -z "$root" ] || { echo 'Installation is unavailable with MEDVED_ROOT set.' >&2; return 1; }
    [ -f /etc/rc.common ] && [ -x /sbin/procd ] || { echo 'OpenWrt with procd is required.' >&2; return 1; }
}
owned_service() {
    [ ! -e /etc/init.d/zm-medved-guard ] ||
        grep -qF 'procd_set_param command /usr/libexec/zm-medved-guard/guard.sh watch' /etc/init.d/zm-medved-guard
}
install_service() (
    set -eu
    require_openwrt
    owned_service || { echo 'An unrelated service uses the name zm-medved-guard.' >&2; exit 1; }
    for command in awk sha256sum flock mktemp cmp cp mv chmod grep sleep; do
        command -v "$command" >/dev/null || { echo "Missing command: $command" >&2; exit 1; }
    done
    for file in "$app" "$backend" "$html"; do
        [ -s "$file" ] || { echo "Zapret Manager file not found: $file" >&2; exit 1; }
    done
    target=/usr/libexec/zm-medved-guard
    service=/etc/init.d/zm-medved-guard
    if [ -e "$target/guard.sh" ]; then
        grep -qF -e '# Medved Radio guard: self-contained installer for Zapret Manager on OpenWrt.' \
            -e '# Install alongside patch.awk in /usr/libexec/zm-medved-guard/ on OpenWrt.' "$target/guard.sh" || {
            echo 'An unrelated script uses the guard path.' >&2; exit 1;
        }
    fi
    stage=$(mktemp -d /tmp/medved-install.XXXXXX)
    changed=0; success=0; was_enabled=0; was_running=0
    finish_install() {
        if [ "$changed" = 1 ] && [ "$success" = 0 ]; then
            "$service" stop 2>/dev/null || :
            "$service" disable 2>/dev/null || :
            if [ -f "$stage/old-guard" ]; then cp -p "$stage/old-guard" "$target/guard.sh"; else rm -f "$target/guard.sh"; fi
            if [ -f "$stage/old-init" ]; then cp -p "$stage/old-init" "$service"; else rm -f "$service"; fi
            [ "$was_enabled" = 0 ] || "$service" enable
            [ "$was_running" = 0 ] || "$service" start
            echo 'Installation failed; previous service restored.' >&2
        fi
        rm -rf "$stage"
    }
    trap finish_install EXIT
    trap 'exit 1' INT TERM HUP
    cp "$0" "$stage/guard.sh"
    chmod 755 "$stage/guard.sh"
    sh -n "$stage/guard.sh"
    write_init > "$stage/init"
    chmod 755 "$stage/init"
    sh -n "$stage/init"
    # Validate before stopping an existing guard or installing any persistent files.
    MEDVED_RUNTIME="$stage/check" sh "$stage/guard.sh" check
    [ ! -f "$target/guard.sh" ] || cp -p "$target/guard.sh" "$stage/old-guard"
    if [ -f "$service" ]; then
        cp -p "$service" "$stage/old-init"
        "$service" enabled >/dev/null 2>&1 && was_enabled=1
        "$service" status >/dev/null 2>&1 && was_running=1
    fi
    changed=1
    [ ! -f "$service" ] || "$service" stop
    mkdir -p "$target"
    chmod 755 "$target"
    cp "$stage/guard.sh" "$target/guard.sh.new"
    chmod 755 "$target/guard.sh.new"
    mv -f "$target/guard.sh.new" "$target/guard.sh"
    cp "$stage/init" "$service.new"
    chmod 755 "$service.new"
    mv -f "$service.new" "$service"
    "$target/guard.sh" once
    "$service" enable
    "$service" start
    "$service" enabled
    # procd registers instances asynchronously; give it a moment to start the process.
    sleep 1
    "$service" status
    success=1
    echo 'Installed. Refresh Zapret Manager: Radio -> Different stations -> Радио Medved.'
    echo 'Updates remain enabled. Logs: logread -e Medved'
)
uninstall_service() (
    set -eu
    require_openwrt
    owned_service || { echo 'Refusing to remove an unrelated service.' >&2; exit 1; }
    service=/etc/init.d/zm-medved-guard
    target=/usr/libexec/zm-medved-guard/guard.sh
    if [ -e "$target" ]; then
        grep -qF '# Medved Radio guard: self-contained installer for Zapret Manager on OpenWrt.' "$target" || {
            echo 'Refusing to remove an unrecognized guard script.' >&2; exit 1;
        }
    fi
    if [ -f "$service" ]; then "$service" stop; "$service" disable; fi
    rm -f "$service" "$target"
    rmdir /usr/libexec/zm-medved-guard 2>/dev/null || :
    echo 'Guard removed. The current radio catalogue has not been changed.'
)
show_status() {
    if [ ! -x /etc/init.d/zm-medved-guard ]; then echo 'Medved guard is not installed.'; return 1; fi
    /etc/init.d/zm-medved-guard status
    if /etc/init.d/zm-medved-guard enabled; then echo 'Autostart: enabled'; else echo 'Autostart: disabled'; fi
    logread -e Medved | tail -n 10
}

write_patch() {
    cat <<'MEDVED_PATCH_AWK'
# Only add the station to the known catalogue/ICY function; never restore old code.
function fail(message) {
    print "Medved: unsupported " kind " layout: " message > "/dev/stderr"
    exit 2
}
{ lines[NR] = $0 }
END {
    url = "https://air.radiomedved.ru/rm320_main"
    if (kind == "app") {
        for (i = 1; i <= NR; i++) {
            if (lines[i] == "var RADIO = [") { start = i; starts++ }
            if (start && !end && lines[i] == "];") end = i
        }
        if (starts != 1 || !end) fail("RADIO array")
        for (i = 1; i <= NR; i++) {
            if (index(lines[i], "\047o_medved\047")) {
                found++
                if (i <= start || i >= end || !index(lines[i], "\047" url "\047")) fail("existing station")
            } else if (index(lines[i], "radiomedved.ru")) fail("unrecognized Medved entry")
        }
        if (found > 1) fail("duplicate station")
        insert = start
        entry = "\t[ \047o_medved\047, \047Радио Medved\047, \047" url "\047, \047dance\047 ],"
    } else if (kind == "backend") {
        for (i = 1; i <= NR; i++) {
            if (lines[i] == "_ui_icy_url() {") { start = i; starts++ }
            if (start && !end && lines[i] == "}") end = i
        }
        if (starts != 1 || !end) fail("ICY function")
        for (i = start + 1; i < end; i++) {
            if (lines[i] ~ /^[[:space:]]*case "\$1" in$/) { insert = i; cases++ }
            if (lines[i] ~ /^[[:space:]]*esac$/) esacs++
            if (lines[i] ~ /^[[:space:]]*o_medved\)/) {
                found++
                if (lines[i] !~ /;;[[:space:]]*$/ || !index(lines[i], "\"" url "\"")) fail("existing ICY entry")
            } else if (index(lines[i], "radiomedved.ru")) fail("unrecognized ICY entry")
        }
        if (cases != 1 || esacs != 1 || found > 1) fail("ICY case block")
        entry = "\t\to_medved) echo \"" url "\" ;;"
    } else if (kind == "html") {
        for (i = 1; i <= NR; i++) {
            if (lines[i] ~ /^[[:space:]]*<script src="\/zm\/app[.]js([?][^"]*)?"><\/script>[[:space:]]*$/) {
                scripts++
                split(lines[i], parts, "\"")
                src = parts[2]
                gsub(/(&amp;|&)medved=[^&]*/, "", src)
                src = src (index(src, "?") ? "&amp;" : "?") "medved=" js_hash
                lines[i] = "<script src=\"" src "\"></script>"
            }
        }
        if (scripts != 1) fail("app.js script tag")
    } else fail("unknown file kind")
    for (i = 1; i <= NR; i++) {
        print lines[i]
        if (i == insert && !found) print entry
    }
}
MEDVED_PATCH_AWK
}

write_init() {
    cat <<'MEDVED_PROCD_INIT'
#!/bin/sh /etc/rc.common
# Install as /etc/init.d/zm-medved-guard, then enable and start it.
START=99
STOP=10
USE_PROCD=1

start_service() {
    procd_open_instance
    procd_set_param command /usr/libexec/zm-medved-guard/guard.sh watch
    procd_set_param respawn 3600 5 5
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_close_instance
}
MEDVED_PROCD_INIT
}

action=${1:-install}
case "$action" in
    install) install_service; exit $? ;;
    uninstall) uninstall_service; exit $? ;;
    status) show_status; exit $? ;;
    help|-h|--help) usage; exit 0 ;;
    once|check|watch) ;;
    *) usage >&2; exit 1 ;;
esac
case "$interval:$settle" in *[!0-9:]*|:*|*:) exit 1 ;; esac
[ "$interval" -gt 0 ] || exit 1
mkdir -p "$runtime" || exit 1
exec 9>"$runtime/lock"
flock -n 9 || { echo 'Medved: another guard is already running' >&2; exit 3; }
trap cleanup EXIT
trap 'exit 0' INT TERM
trap 'exit 1' HUP
write_patch > "$runtime/patch.awk" || exit 1
case "$action" in once|check) patch_once ;; watch) watch ;; esac
