#!/bin/sh
# Exercise the installer against small local fixtures, never the live router.
set -eu
cd "$(dirname "$0")"
WF_UI_ROOT=$(mktemp -d)
export WF_UI_ROOT
trap 'rm -rf "$WF_UI_ROOT"' EXIT
be=$WF_UI_ROOT/opt/zapret-manager-luci/backend.sh
js=$WF_UI_ROOT/www/luci-static/resources/view/zapret-manager/steer.js
mkdir -p "$WF_UI_ROOT/tmp" "$(dirname "$be")" "$(dirname "$js")"
cat > "$be" <<'BE'
#!/bin/sh
steer_action() {
    local action="$1" mode="$2" w d
    echo original
}
steer_action "$@"
BE
chmod 755 "$be"
cat > "$js" <<'JS'
var STEER_TABS = [ { id: 'set' } ];
var panes = { conn: E('div', {}), set: E('div', {}) };
function renderTabs() {
    Object.keys(panes).forEach(function(k) { panes[k].style.display = tabsOn && k === tab ? '' : 'none'; });
}
JS
cp "$be" "$be.orig"
cp "$js" "$js.orig"
! ./ui.sh check
./ui.sh apply
./ui.sh check
node --check "$js"
cp "$be" "$be.first"
cp "$js" "$js.first"
./ui.sh apply
cmp "$be" "$be.first"
cmp "$js" "$js.first"
printf '%s\n' '# Medved' >> "$be"
printf '%s\n' '# Medved' >> "$be.orig"
./ui.sh remove
cmp "$be" "$be.orig"
cmp "$js" "$js.orig"
# A busy updater or an incompatible view must leave the backend untouched.
touch "$WF_UI_ROOT/tmp/zm_update_install.sh"
if ./ui.sh apply; then exit 1; else [ "$?" = 3 ]; fi
rm "$WF_UI_ROOT/tmp/zm_update_install.sh"
echo 'function renderTabs() {' >> "$js"
if ./ui.sh apply; then exit 1; else [ "$?" = 2 ]; fi
cmp "$be" "$be.orig"
cp "$js.orig" "$js"
./ui.sh apply
cp "$be.orig" "$be"
if ./ui.sh check; then exit 1; fi
./ui.sh apply
./ui.sh check
cmp "$js" "$js.first"
# Simulate the command dispatcher in a separate script using a harmless stub.
printf '%s\n' '#!/bin/sh' 'printf "%s|%s\\n" "$1" "$2"' > "$WF_UI_ROOT/stub"
chmod 755 "$WF_UI_ROOT/stub"
sed "s|/usr/libexec/warp-fallback/ui-rpc|$WF_UI_ROOT/stub|g" "$be" > "$be.test"
[ "$(sh "$be.test" wf_status '')" = 'status|' ]
[ "$(sh "$be.test" wf_mode 's2|auto')" = 'mode|s2|auto' ]
[ "$(sh "$be.test" wf_probe all)" = 'probe|all' ]
[ "$(sh "$be.test" wf_other '')" = original ]
echo 'Zapret Manager UI tests passed'
