#!/bin/sh
# Bootstrap only. The subscription and the main WARP section belong to Zapret Manager.
set -eu
umask 077
dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=${NOSOK_ROOT:-}
base=$root/etc/zm-steer
sec=$base/sec
action=${1:-help}
die() { echo "$*" >&2; exit 1; }

setup_firewall() {
    [ -z "$root" ] || die 'Для fw4 нужен OpenWrt.'
    src=$dir/steer-torrent-fw4.sh
    dst=/usr/libexec/zm-steer-torrent-fw4
    key=firewall.zm_torrent_guard
    changes=$(uci changes firewall)
    [ -z "$changes" ] || die 'Есть несохранённые изменения firewall. Сначала разберитесь с ними в LuCI.'
    [ ! -L "$dst" ] && { [ ! -e "$dst" ] || cmp -s "$src" "$dst"; } ||
        die "Файл $dst уже занят или изменён."
    if uci -q get "$key" >/dev/null; then
        [ "$(uci -q get "$key")" = include ] && [ "$(uci -q get "$key.path")" = "$dst" ] &&
            [ "$(uci -q get "$key.type")" = script ] || die "Секция $key занята."
    fi
    if [ "$action" = remove-fw4 ]; then
        if uci -q get "$key" >/dev/null; then
            uci delete "$key"
            uci commit firewall
        fi
        rm -f "$dst"
        echo 'Подключение отключено. Действующее правило обновится при перезагрузке firewall.'
        return
    fi
    sh -n "$src"
    fw4 check
    if [ ! -e "$dst" ]; then
        tmp=$(mktemp "$dst.XXXXXX")
        cp "$src" "$tmp" && chmod 755 "$tmp" && mv "$tmp" "$dst" || die 'Не удалось установить скрипт fw4.'
    fi
    if ! (
        set -e
        uci set "$key=include" && uci set "$key.type=script" &&
        uci set "$key.path=$dst" && uci set "$key.fw4_compatible=1" &&
        uci set "$key.enabled=1" && fw4 check && uci commit firewall
    ); then
        uci -q revert "$key" || :
        die 'Настройка fw4 не прошла проверку.'
    fi
    sh "$dst"
    echo 'Обработчик fw4 включён. Проверьте текущее правило flow add в цепочке forward.'
}

case "$action" in
    happ|pools|services|fw4|remove-fw4) ;;
    *) echo "Usage: sh $0 happ|pools|services|fw4|remove-fw4" >&2; exit 2 ;;
esac
if [ -z "$root" ]; then
    [ "$(id -u)" = 0 ] && [ -x /sbin/procd ] || die 'Запустите от root на OpenWrt.'
fi
[ ! -e "$root/tmp/zm_update_install.sh" ] || die 'Дождитесь обновления Zapret Manager.'
case "$action" in fw4|remove-fw4) setup_firewall; exit 0 ;; esac

grep -q '^_st_nosok_sync()' "$root/opt/zapret-manager-luci/mod/steer2.sh" &&
    grep -q '^_st_nosok_srs()' "$root/opt/zapret-manager-luci/mod/steer1.sh" ||
    die 'Сначала установите обе правки через steer-supernosok-guard.sh.'
grep -qx vpn "$sec/s2/kind" && grep -qx s2 "$sec/list" && [ ! -L "$sec/s2" ] ||
    die 'Создайте первую дополнительную VPN-секцию s2 в Zapret Manager.'
# The stock panel enables Happ only after the first successful URL import.
if [ "$action" = happ ]; then
    if [ -s "$sec/s2/sub.url" ] || [ -s "$sec/s2/sub.txt" ]; then
        grep -q '^https://sub\.supernosok\.com/.' "$sec/s2/sub.url" ||
            die 'В s2 уже есть другая подписка или свои ссылки.'
    fi
    [ -f "$sec/s2/sub.url.happ" ] || : > "$sec/s2/sub.url.happ"
    echo 'Режим Happ включён для s2. Загрузите свою подписку SuperNosok через панель.'
    exit 0
fi
grep -q '^https://sub\.supernosok\.com/.' "$sec/s2/sub.url" &&
    [ -f "$sec/s2/sub.url.happ" ] && [ -s "$sec/s2/sub.txt" ] ||
    die 'Сначала загрузите свою подписку SuperNosok в VPN-секцию s2 в режиме Happ.'
[ ! -e "$sec/s9" ] && [ ! -L "$sec/s9" ] || die 's9 занята. Нужна ручная настройка.'
[ ! -s "$base/torrent.mode" ] || grep -qx direct "$base/torrent.mode" ||
    die 'Для этого шаблона укажите в менеджере прямой выход торрентов.'
stage=$(mktemp -d "$sec/.setup.XXXXXX")
trap 'rm -rf "$stage"' EXIT
trap 'exit 1' HUP TERM INT
cp "$sec/list" "$stage/list"
while read -r id pool name; do
    d=$sec/$id
    if [ -e "$d" ] || [ -L "$d" ]; then
        [ ! -L "$d" ] && grep -qx vpn "$d/kind" &&
            grep -qE "^$pool( |$)" "$d/nosok.pool" && grep -qx "$id" "$sec/list" ||
            die "$id уже занята. Существующую секцию не меняем."
        continue
    fi
    [ "$action" = pools ] || die 'Сначала создайте пулы.'
    mkdir "$stage/$id"
    printf '%s\n' "$name" > "$stage/$id/name"
    echo vpn > "$stage/$id/kind"
    echo vpn > "$stage/$id/exit"
    echo real > "$stage/$id/lat.mode"
    echo "$pool" > "$stage/$id/nosok.pool"
    grep -qx "$id" "$stage/list" || echo "$id" >> "$stage/list"
done <<'POOLS'
s3 gaming Игровой
s4 america Америка
s5 europe Европа
s6 asia Азия
s7 russia Россия
s8 torrent Торренты
POOLS

if [ "$action" = services ]; then
    [ -f "$sec/s2/nosok.source" ] || die 'Сначала создайте пулы.'
    while read -r id services; do
        case "$id" in s[2-7]) ;; *) die 'Неверный номер секции в примере.' ;; esac
        [ -s "$sec/$id/sub.txt" ] || die "Сначала обновите подписку. Пул $id пуст."
        printf '%s\n' "$services" | tr ' ' '\n' > "$stage/$id.services"
        if grep -qvE '^[a-z0-9_-]+$' "$stage/$id.services"; then die 'Некорректное имя сервиса.'; fi
        [ ! -s "$sec/$id/services" ] || cmp -s "$stage/$id.services" "$sec/$id/services" ||
            die "В $id уже есть свои сервисы. Выберите нужные в панели вручную."
    done < "$dir/examples/services.txt"
    for file in "$stage"/s?.services; do
        id=${file##*/}; id=${id%.services}
        [ -s "$sec/$id/services" ] || mv "$file" "$sec/$id/services"
    done
    echo 'Проверьте доступность сервисов по каталогу менеджера, затем примените настройки в панели.'
    exit 0
fi

[ -f "$sec/s2/nosok.source" ] || : > "$sec/s2/nosok.source"
[ -s "$sec/s2/lat.mode" ] || echo real > "$sec/s2/lat.mode"
[ -s "$base/torrent.mode" ] || echo direct > "$base/torrent.mode"
for d in "$stage"/s?; do
    [ -d "$d" ] || continue
    [ ! -e "$sec/${d##*/}" ] || die 'Секции изменились во время установки.'
    mv "$d" "$sec/"
done
cmp -s "$stage/list" "$sec/list" || mv "$stage/list" "$sec/list"
echo 'В менеджере обновите подписку s2 и проверьте списки узлов в s3–s8.'
