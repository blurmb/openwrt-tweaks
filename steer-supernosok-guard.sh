#!/bin/sh
# Keep the adjacent patches across Zapret Manager and Steer updates on OpenWrt.
# Copy the script and steer-supernosok-*.patch, then run sh steer-supernosok-guard.sh install.
set -u
umask 077

dir=$(CDPATH= cd "$(dirname "$0")" && pwd) || exit 1
root=${NOSOK_ROOT:-}
modules=$root/opt/zapret-manager-luci/mod
select_module() {
    module=$modules/$1.sh
    case "$1" in
        steer1) patchfile=$dir/steer-supernosok-torrent.patch ;;
        steer2) patchfile=$dir/steer-supernosok-happ.patch ;;
        fw4-torrent)
            module=$root/usr/lib/steer/fw4-torrent
            patchfile=$dir/steer-supernosok-fw4.patch ;;
    esac
}
runtime=${NOSOK_RUNTIME:-$root/tmp/zm-nosok-guard}
interval=${NOSOK_INTERVAL:-30}
settle=${NOSOK_SETTLE:-2}
target=/usr/libexec/zm-nosok-guard
service=/etc/init.d/zm-nosok-guard
action=${1:-install}
pending= sleeper= applied=

busy() { [ -e "$root/tmp/zm_update_install.sh" ]; }
digest() {
    local sum
    sum=$(sha256sum "$1" 2>/dev/null) || return 1
    printf '%s\n' "${sum%% *}"
}
cleanup() {
    [ -z "$sleeper" ] || kill "$sleeper" 2>/dev/null
    [ -z "$pending" ] || rm -f "$pending"
    rm -f "$runtime/old" "$runtime/new" "$runtime/reject"
}
pause() {
    sleep "$1" 9>&- &
    sleeper=$!
    wait "$sleeper"
    sleeper=
}
compatible() {
    # Reverse dry run checks every hunk, including both request paths.
    patch -s -f -F0 -R --dry-run "$1" "$patchfile" >/dev/null 2>&1 &&
        sh -n "$1"
}
restore() {
    local old=$runtime/old new=$runtime/new
    busy && return 3
    [ -s "$module" ] || return 3
    [ ! -L "$module" ] || return 2
    cp -p "$module" "$old" || return 1
    if grep -qE '_st_nosok_|# zm-nosok-guard:' "$old"; then
        compatible "$old" || return 2
        applied=$(digest "$old") || return 1
        return 0
    fi
    # Only modify the known Steer helper. A new release may support ZM itself.
    if [ "${module##*/}" = fw4-torrent ]; then
        [ "$(digest "$old")" = ee73e7a2a3cb7443ba7ef15b863833ba20388545600426a38383b81b0d53b9b3 ] || return 2
    fi
    # Work on a snapshot. Never copy an old version over a manager update.
    patch -s -f -F0 -r "$runtime/reject" -o "$new" "$old" "$patchfile" || return 2
    compatible "$new" || return 2
    [ "$action" != check ] || return 0
    pause "$settle"
    busy && return 3
    cmp -s "$old" "$module" || return 3
    pending=$(mktemp "$module.nosok.XXXXXX") || return 1
    cp -p "$old" "$pending" && cat "$new" > "$pending" || return 1
    applied=$(digest "$new") || return 1
    busy && return 3
    [ ! -L "$module" ] && cmp -s "$old" "$module" || return 3
    mv -f "$old" "$runtime/last-${module##*/}" && mv -f "$pending" "$module" || return 1
    pending=
    echo "SuperNosok: restored patch in ${module##*/}"
}
once() {
    local rc=0
    restore || rc=$?
    cleanup
    pending=
    case "$rc" in
        1) echo 'SuperNosok: failed to stage the patch' >&2 ;;
        2) echo "SuperNosok: incompatible ${module##*/}, left unchanged" >&2 ;;
    esac
    return "$rc"
}
poll_module() {
    local signature
    select_module "$1"
    applied=$2
    if ! busy && signature=$(digest "$module") && [ "$signature" != "$2" ]; then
        if once; then return 0
        elif [ "$?" = 2 ]; then applied=$signature
        else applied=$2
        fi
    fi
}
has_fw4_guard() {
    [ -x "$root/usr/libexec/zm-steer-torrent-fw4" ] && [ -x "$root/usr/lib/steer/fw4-torrent" ]
}
watch() {
    local last1= last2= lastfw=
    echo "SuperNosok: checking Steer modules every ${interval}s"
    while :; do
        poll_module steer1 "$last1"; last1=$applied
        poll_module steer2 "$last2"; last2=$applied
        if has_fw4_guard; then
            poll_module fw4-torrent "$lastfw"; lastfw=$applied
        fi
        pause "$interval"
    done
}
write_init() {
    cat <<'INIT'
#!/bin/sh /etc/rc.common
START=99
STOP=10
USE_PROCD=1
start_service() {
    procd_open_instance
    procd_set_param command /usr/libexec/zm-nosok-guard/guard.sh watch
    procd_set_param respawn 3600 5 5
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_close_instance
}
INIT
}
install_service() (
    set -eu
    for cmd in patch sha256sum flock mktemp cmp; do
        command -v "$cmd" >/dev/null || { echo "Missing command: $cmd" >&2; exit 1; }
    done
    stage=$(mktemp -d /tmp/nosok-install.XXXXXX)
    trap 'rm -rf "$stage"' EXIT
    cp "$0" "$stage/guard.sh"
    cp "$dir/steer-supernosok-happ.patch" "$dir/steer-supernosok-torrent.patch" "$dir/steer-supernosok-fw4.patch" "$stage/"
    write_init > "$stage/init"
    sh -n "$stage/init"
    NOSOK_RUNTIME="$stage/check" sh "$stage/guard.sh" check
    mkdir -p "$target"
    [ ! -f "$service" ] || "$service" stop
    for name in guard.sh steer-supernosok-happ.patch steer-supernosok-torrent.patch steer-supernosok-fw4.patch; do
        cp "$stage/$name" "$target/$name.new"
        mv -f "$target/$name.new" "$target/$name"
    done
    chmod 755 "$target/guard.sh"
    cp "$stage/init" "$service.new"
    chmod 755 "$service.new"
    mv -f "$service.new" "$service"
    "$target/guard.sh" once
    "$service" enable
    "$service" start
    "$service" enabled
    sleep 1
    "$service" status
)

case "$action" in
    install|uninstall)
        [ -z "$root" ] && [ "$(id -u)" = 0 ] && [ -x /sbin/procd ] || exit 1
        if [ -e "$service" ]; then
            grep -qF "procd_set_param command $target/guard.sh watch" "$service" || exit 1
        fi
        if [ "$action" = install ]; then install_service; exit $?; fi
        # Leave the currently patched module and subscription in place.
        [ -x "$service" ] || exit 1
        "$service" stop && "$service" disable || exit 1
        rm -f "$service" "$target/guard.sh" "$target/steer-supernosok-happ.patch" "$target/steer-supernosok-torrent.patch" "$target/steer-supernosok-fw4.patch"
        rmdir "$target"
        exit $? ;;
    status)
        "$service" status || exit 1
        "$service" enabled && echo 'Autostart enabled'
        logread -e SuperNosok | tail -n 10
        exit ;;
    check|once|watch) ;;
    *) echo "Usage: $0 [install|status|uninstall|check|once|watch]" >&2; exit 1 ;;
esac
[ -s "$dir/steer-supernosok-happ.patch" ] && [ -s "$dir/steer-supernosok-torrent.patch" ] && [ -s "$dir/steer-supernosok-fw4.patch" ] || exit 1
[ "$interval" -gt 0 ] && [ "$settle" -ge 0 ] || exit 1
mkdir -p "$runtime" || exit 1
exec 9>"$runtime/lock"
flock -n 9 || exit 3
trap cleanup EXIT
trap 'exit 0' INT TERM
trap 'exit 1' HUP
case "$action" in
    watch) watch ;;
    *) select_module steer1; once || exit $?
       select_module steer2; once || exit $?
       if has_fw4_guard; then
           select_module fw4-torrent
           once || { rc=$?; [ "$rc" = 2 ] || exit "$rc"; }
       fi ;;
esac
