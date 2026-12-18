#!/bin/sh
# Patch the shared LuCI / standalone Steer view and its existing authenticated RPC.
set -eu
umask 077
dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=${WF_UI_ROOT:-}
backend=$root/opt/zapret-manager-luci/backend.sh
view=$root/www/luci-static/resources/view/zapret-manager/steer.js
update=$root/tmp/zm_update_install.sh
action=${1:-apply}
case "$action" in check|apply|remove) ;; *) echo "usage: $0 check|apply|remove" >&2; exit 1 ;; esac
[ ! -e "$update" ] || exit 3
for file in "$backend" "$view"; do
    [ -s "$file" ] && [ ! -L "$file" ] || exit 3
done
if [ "$action" = check ]; then
    grep -qxF '# BEGIN warp-fallback rpc' "$backend" &&
        grep -qxF '# END warp-fallback rpc' "$backend" &&
        grep -qxF '// END warp-fallback tab' "$view" &&
        grep -qxF '// END warp-fallback body' "$view" &&
        grep -qxF '// END warp-fallback hook' "$view"
    exit $?
fi

exec 9>"$root/tmp/warp-fallback-ui.lock"
flock -n 9 || exit 3
work=$(mktemp -d "$root/tmp/warp-fallback-ui.XXXXXX")
pending=
cleanup() {
    [ -z "$pending" ] || rm -f "$pending"
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
cp -p "$backend" "$work/backend.old"
cp -p "$view" "$work/view.old"
# Strip only our own complete blocks. Never guess where a truncated block ends.
strip() {
    awk '
        /^(#|\/\/) BEGIN warp-fallback / {
            if (end || $NF !~ /^(rpc|tab|body|hook)$/ || ++seen[$NF] > 1) exit 2
            end = $1 " END warp-fallback " $NF
            next
        }
        /^(#|\/\/) END warp-fallback / {
            if ($0 != end) exit 2
            end = ""
            next
        }
        !end { print }
        END { if (end) exit 2 }
    ' "$work/$1.old" > "$work/$1.clean"
}
strip backend
strip view
if [ "$action" = remove ]; then
    mv "$work/backend.clean" "$work/backend.new"
    mv "$work/view.clean" "$work/view.new"
else
    [ -s "$dir/ui.js" ] || exit 2
    cat > "$work/rpc" <<'RPC'
# BEGIN warp-fallback rpc
    case "$action" in
        wf_status|wf_mode|wf_probe)
            [ -x /usr/libexec/warp-fallback/ui-rpc ] || { echo '{"error":"Балансировщик не установлен"}'; return 1; }
            /usr/libexec/warp-fallback/ui-rpc "${action#wf_}" "$mode"
            return $? ;;
    esac
# END warp-fallback rpc
RPC
    awk -v file="$work/rpc" '
        { print }
        /^steer_action\(\) \{$/ { hook = NR + 1; next }
        NR == hook && /^[[:space:]]*local action="\$1" mode="\$2"/ {
            n++
            while ((getline line < file) > 0) print line
            close(file)
        }
        END { if (n != 1) exit 2 }
    ' "$work/backend.clean" > "$work/backend.new"
    awk -v file="$dir/ui.js" '
        /^var STEER_TABS = \[ .*\];$/ {
            tab++
            print
            print "// BEGIN warp-fallback tab"
            print "STEER_TABS.push({ id: \"wf\", label: \"Балансировщик\", common: true });"
            print "// END warp-fallback tab"
            next
        }
        /^[[:space:]]*var panes = \{ .*conn: .*set: .*\};$/ { panes++ }
        /^[[:space:]]*function renderTabs\(\) \{$/ {
            body++
            print "// BEGIN warp-fallback body"
            while ((getline line < file) > 0) print line
            close(file)
            print "// END warp-fallback body"
        }
        { print }
        /^[[:space:]]*Object.keys\(panes\).forEach.*tabsOn && k === tab/ {
            hook++
            print "// BEGIN warp-fallback hook"
            print "            wfTab(tabsOn && tab === \"wf\");"
            print "// END warp-fallback hook"
        }
        END { if (tab != 1 || body != 1 || hook != 1 || panes != 1) exit 2 }
    ' "$work/view.clean" > "$work/view.new"
fi
sh -n "$work/backend.new"
# Medved also patches backend.sh. Recheck both snapshots after staging and
# the individual target again immediately before its same-directory rename.
unchanged() {
    [ ! -e "$update" ] && [ ! -L "$1" ] && cmp -s "$1" "$work/$2.old" || exit 3
}
replace() {
    cmp -s "$work/$2.old" "$work/$2.new" && return 0
    pending=$(mktemp "$1.wf.XXXXXX")
    cp -p "$work/$2.old" "$pending"
    cat "$work/$2.new" > "$pending"
    unchanged "$1" "$2"
    mv -f "$pending" "$1"
    pending=
}
unchanged "$backend" backend
unchanged "$view" view
replace "$backend" backend
replace "$view" view
