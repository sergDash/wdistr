#!/bin/sh
# Закрепление A-записей имён из /etc/hosts-ru в unbound (wdistr).
#
# Список ведёт пользователь (файл принадлежит ему); скрипт раз в сутки
# спрашивает имена через DNS физического интерфейса (enp6s0 и т.п.) —
# мимо туннеля AmneziaVPN. Причина: DNS ряда российских сайтов (GeoDNS)
# не отвечает запросам из-за границы (через VPN приходит NXDOMAIN, опыт
# 2026-12-20), а через провайдера адрес есть; перечень — заведомо
# разрешённые российские сайты, поэтому российский DNS для них корректен.
#
# Результат — /etc/unbound/conf.d/90-hosts-ru.conf с local-data и
# reload_keep_cache (основной кэш unbound не сбрасывается). На AAAA
# unbound отвечает NODATA локально — в туннель запрос не уходит.
# Запускается таймером раз в 5 минут, но работу делает только если
# /etc/hosts-ru изменился (mtime/размер) или прошли сутки с прошлого
# успешного прогона; иначе тихо выходит (состояние —
# /var/lib/wdistr/hosts-ru-update.state).
# Лог — install-log/hosts-ru-update.log.
set -u

LIST="/etc/hosts-ru"
TARGET="/etc/unbound/conf.d/90-hosts-ru.conf"
UNBOUND_CONF="/etc/unbound/unbound.conf"
STATE="/var/lib/wdistr/hosts-ru-update.state"

USER_HOME="$(getent passwd | awk -F: '$3 >= 1000 && $3 < 65534 { print $6; exit }')"
LOGDIR="$USER_HOME/install-log"
LOG="$LOGDIR/hosts-ru-update.log"
mkdir -p "$LOGDIR"

log() { printf '%s\n' "$*" >> "$LOG"; }

if [ ! -r "$LIST" ]; then
    exit 0
fi

# Нужен ли прогон: файл списка поправили (сменились mtime/размер),
# прошли сутки с прошлого прогона, или целевой конфиг отсутствует.
# Иначе тихо выходим — таймер частый, лог засорять нечем.
cur_mtime="$(stat -c %Y "$LIST" 2>/dev/null)" || exit 0
cur_size="$(stat -c %s "$LIST" 2>/dev/null)"
cur_stamp="$cur_mtime:$cur_size"
now="$(date +%s)"
prev_stamp=""
prev_updated=""
if [ -r "$STATE" ]; then
    prev_stamp="$(sed -n 's/^stamp=//p' "$STATE" | head -n1)"
    prev_updated="$(sed -n 's/^updated=//p' "$STATE" | head -n1)"
fi

due=0
if [ ! -s "$TARGET" ]; then
    due=1
fi
if [ "$cur_stamp" != "$prev_stamp" ]; then
    due=1
fi
case "$prev_updated" in
    ''|*[!0-9]*)
        due=1
        ;;
    *)
        if [ $((now - prev_updated)) -ge 86400 ]; then
            due=1
        fi
        ;;
esac
if [ "$due" -eq 0 ]; then
    exit 0
fi

save_state() {
    mkdir -p "$(dirname "$STATE")"
    printf 'stamp=%s\nupdated=%s\n' "$cur_stamp" "$now" > "$STATE"
}

# Физический интерфейс провайдера. Туннели AmneziaVPN (tun*, amn0,
# wg0, awg0) занимают маршруты 0.0.0.0/1 и 128.0.0.0/1 и default не
# перекрывают; если VPN всё же перекрыл default, берём первый
# не-туннельный дефолт. Если такого нет — скрипт пропустит обновление,
# сохранив прежние записи.
IFACE="$(ip -o route show default 2>/dev/null | awk '
    { dev = ""; for (i = 1; i <= NF; i++) if ($i == "dev") { dev = $(i + 1); break }
      if (dev != "" && dev !~ /^(tun|wg|awg|amn|utun|ppp)/) { print dev; exit } }')"

log "== hosts-ru: $(date -Is) =="
if [ -z "$IFACE" ]; then
    log "  нет физического интерфейса с маршрутом по умолчанию — пропуск, старые записи остаются"
    save_state
    exit 0
fi
log "  интерфейс: $IFACE; $(resolvectl dns "$IFACE" 2>/dev/null || echo "DNS линка не прочитан")"

WORK="$(mktemp -d /tmp/hosts-ru-update.XXXXXX)"
trap 'rm -rf "$WORK"; chown -R "$(stat -c %U:%G "$USER_HOME")" "$LOGDIR" 2>/dev/null || true' EXIT
OLD="$WORK/old"   # пары "имя ip" из предыдущего 90-hosts-ru.conf
NEW="$WORK/new"   # пары "имя ip" этого прогона
: > "$OLD"
: > "$NEW"

# Прошлые закрепления: нужны, чтобы при сбое резолва не потерять
# запись имени, которое сегодня не разрешилось (оставляем как было).
if [ -r "$TARGET" ]; then
    sed -n 's/^[[:space:]]*local-data: "\([^" ]*\) IN A \([0-9.]*\)"[[:space:]]*$/\1 \2/p' "$TARGET" \
        | sed 's/\. / /' > "$OLD"
fi

count_names=0
count_ips=0
errors=0

while IFS= read -r raw || [ -n "$raw" ]; do
    # Комментарий и лишние пробелы отрезаем; берём первое поле строки.
    line="${raw%%#*}"
    name="$(printf '%s' "$line" | awk '{print $1}')"
    [ -n "$name" ] || continue
    name="${name%.}"
    case "$name" in
        *[!A-Za-z0-9._-]*)
            log "  пропуск (не похоже на имя): $name"
            errors=$((errors + 1))
            continue
            ;;
    esac

    old_ips="$(awk -v n="$name" '$1 == n { printf "%s ", $2 }' "$OLD")"
    old_norm="$(printf '%s\n' $old_ips | sort | tr '\n' ' ' | sed 's/ *$//')"

    # Спрашиваем через link-specific resolved: --interface заставляет
    # resolved взять DNS-серверы физического линка (мимо tun2).
    out="$(resolvectl query --interface="$IFACE" --legend=no --type=A "$name" 2>/dev/null)" || out=""
    ips="$(printf '%s\n' "$out" | sed -n 's/.* IN A \([0-9.]*\).*/\1/p' | sort -u)"

    good=""
    for ip in $ips; do
        # Заглушки блокировок (0.0.0.0, loopback) не закрепляем.
        case "$ip" in
            0.0.0.0|127.*) continue ;;
        esac
        good="$good$ip "
    done
    good="$(printf '%s\n' $good | sort -u | tr '\n' ' ' | sed 's/ *$//')"

    if [ -z "$good" ]; then
        log "  $name: не разрешилось через $IFACE, оставляю ${old_norm:-пусто}"
        for ip in $old_ips; do
            printf '%s %s\n' "$name" "$ip" >> "$NEW"
        done
        errors=$((errors + 1))
        continue
    fi

    if [ "$old_norm" != "$good" ]; then
        log "  $name: ${old_norm:-нет} -> $good"
    fi
    for ip in $good; do
        printf '%s %s\n' "$name" "$ip" >> "$NEW"
        count_ips=$((count_ips + 1))
    done
    count_names=$((count_names + 1))
done < "$LIST"

# Собираем конфиг: local-data без local-zone — unbound сам создаёт
# прозрачную локальную зону на каждое имя: A отвечается локально,
# AAAA получает локальный NODATA, остальные имена зоны идут наружу.
NEW_TMP="$WORK/target.conf"
{
    echo "# Файл создан wdistr-hosts-ru-update из /etc/hosts-ru."
    echo "# Не редактировать вручную: правится /etc/hosts-ru, таймер перезапишет."
    echo "# AAAA не указан намеренно: на AAAA unbound отвечает NODATA локально."
    if [ -s "$NEW" ]; then
        echo "server:"
        sort -u "$NEW" | while read -r name ip; do
            printf '    local-data: "%s. IN A %s"\n' "$name" "$ip"
        done
    fi
} > "$NEW_TMP"

if [ -f "$TARGET" ] && cmp -s "$NEW_TMP" "$TARGET"; then
    log "  без изменений (имён: $count_names, A-записей: $count_ips, ошибок: $errors)"
    save_state
    exit 0
fi

# Ставим новый конфиг с откатом, если unbound-checkconf не примет.
if [ -f "$TARGET" ]; then
    cp -f "$TARGET" "$WORK/prev"
fi
cp -f "$NEW_TMP" "$TARGET"
chmod 644 "$TARGET"
if ! unbound-checkconf "$UNBOUND_CONF" >>"$LOG" 2>&1; then
    log "  unbound-checkconf не принял конфиг — откат"
    if [ -f "$WORK/prev" ]; then
        cp -f "$WORK/prev" "$TARGET"
    else
        rm -f "$TARGET"
    fi
    save_state
    exit 1
fi

if unbound-control -c "$UNBOUND_CONF" reload_keep_cache >>"$LOG" 2>&1; then
    # reload_keep_cache сохраняет кэш, в том числе старые отрицательные
    # ответы по этим именам; сбрасываем их, чтобы local-data заработало
    # сразу (сам local-data сбросом не затрагивается).
    awk '{ print $1 }' "$NEW" | sort -u | while read -r name; do
        unbound-control -c "$UNBOUND_CONF" flush "$name" >>"$LOG" 2>&1 || true
    done
    log "  обновлено (имён: $count_names, A-записей: $count_ips, ошибок: $errors)"
else
    log "  конфиг записан, но reload_keep_cache не удался — применён будет при рестарте unbound"
fi
save_state
exit 0
