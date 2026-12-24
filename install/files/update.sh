#!/bin/sh
# wdistr-update — пульт обновлений дистрибутива: показ последних
# запусков, ручной запуск цепочки и включение/выключение таймеров.
#
#     wdistr-update                  состояние: даты запусков и таймеры
#     sudo wdistr-update start       прогнать цепочку прямо сейчас
#     sudo wdistr-update timers off  выключить таймеры (ручной режим)
#     sudo wdistr-update timers on   вернуть автообновление
#
# Чтение состояния работает от любого пользователя, изменение — от root
# (юниты системные). Обновления идут теми же юнитами, что и по таймерам:
# порядок «система → AUR → flatpak» задан After= в сервисах, очередь —
# flock /run/wdistr.lock, сбой поднимает повтор через 4 часа (OnFailure
# в сервисе — таймеры для повтора не нужны).
set -u

USER_HOME="$(getent passwd | awk -F: '$3 >= 1000 && $3 < 65534 { print $6; exit }')"
LOGDIR="$USER_HOME/install-log"
TIMERS_ENABLED=0
# Цепочка обновлений в порядке запуска: снимок Timeshift, затем система →
# AUR → flatpak (порядок после запуска задан After= в сервисах).
CHAIN_UNITS="wdistr-timeshift-snapshot.service wdistr-sys-update.service wdistr-aur-update.service wdistr-flatpak-update.service"

usage() {
    echo "использование: wdistr-update [start | timers on|off]" >&2
    exit 2
}

require_root() {
    if [ "$(id -u)" -ne 0 ]; then
        echo "нужен root: sudo wdistr-update $1" >&2
        exit 1
    fi
}

# Последний запуск компонента — по заголовку его лога. Каждый скрипт
# обновления открывает прогон строкой «== <название>: <ISO-дата> ==»
# (формат единый: дата — первое поле после двоеточия). Пусто — лога
# нет или обновление ещё ни разу не запускалось (свежая установка с
# выключенными таймерами).
last_run() {
    if [ ! -f "$1" ]; then
        return
    fi
    grep '^== ' "$1" | tail -n 1 \
        | sed -E 's/^== .*: ([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:+-]+) ==$/\1/'
}

show_last() {
    for item in "система:$LOGDIR/sys-update.log" \
                "AUR:$LOGDIR/aur-update.log" \
                "flatpak:$LOGDIR/flatpak-update.log"; do
        name="${item%%:*}"
        file="${item#*:}"
        ts="$(last_run "$file")"
        if [ -n "$ts" ]; then
            printf '%s: %s\n' "$name" "$ts"
        else
            printf '%s: ещё не запускалось\n' "$name"
        fi
    done
}

# Состояние трёх таймеров обновлений. Число включённых кладём в
# TIMERS_ENABLED — по нему подсказка внизу выбирает нужную команду
# (включить или выключить). Проверяем именно состояние таймеров:
# сервисы и шаблон повтора живут отдельно и в ручном режиме остаются.
show_timers() {
    TIMERS_ENABLED=0
    detail=""
    for item in "система:wdistr-sys-update.timer" \
                "AUR:wdistr-aur-update.timer" \
                "flatpak:wdistr-flatpak-update.timer"; do
        name="${item%%:*}"
        unit="${item#*:}"
        state="$(systemctl is-enabled "$unit" 2>/dev/null)"
        if [ "$state" = "enabled" ]; then
            TIMERS_ENABLED=$((TIMERS_ENABLED + 1))
            mark="вкл"
        else
            mark="выкл"
        fi
        if [ -z "$detail" ]; then
            detail="$name=$mark"
        else
            detail="$detail, $name=$mark"
        fi
    done
    if [ "$TIMERS_ENABLED" -eq 3 ]; then
        next="$(systemctl show -p NextElapseUSecRealtime --value wdistr-sys-update.timer 2>/dev/null)"
        if [ -n "$next" ]; then
            echo "таймеры: включены, следующий запуск: $next"
        else
            echo "таймеры: включены"
        fi
    elif [ "$TIMERS_ENABLED" -eq 0 ]; then
        echo "таймеры: выключены (ручной режим)"
    else
        echo "таймеры: включены не все ($detail)"
    fi
}

# Ждём, пока задания цепочки уйдут из очереди systemd. Каждый опрос —
# отдельное короткое соединение с шиной: daemon-reexec (его делает
# скриплет пакета systemd при обновлении systemd посреди pacman -Syu,
# опыт 2026-12-24) рвёт соединение `systemctl start`, ждущего задания,
# и тот выходит с «D-Bus connection terminated while waiting for jobs» —
# хотя задания systemd переживают перезапуск. Опрос переживает reexec
# сам: оборванный запрос повторяется, а не трактуется как «заданий нет».
wait_chain() {
    fails=0
    while :; do
        jobs="$(systemctl list-jobs --full --no-legend --no-pager 2>/dev/null)"
        RC_LIST=$?
        if [ "$RC_LIST" -ne 0 ]; then
            fails=$((fails + 1))
            if [ "$fails" -ge 60 ]; then
                echo "не удалось получить список заданий systemd (list-jobs)" >&2
                return 1
            fi
            sleep 1
            continue
        fi
        fails=0
        pending=0
        for unit in $CHAIN_UNITS; do
            if printf '%s\n' "$jobs" | grep -q " $unit "; then
                pending=1
            fi
        done
        if [ "$pending" -eq 0 ]; then
            return 0
        fi
        sleep 5
    done
}

# Итог юнита — из его состояния в systemd (переживает reexec): юнит
# должен быть загружен (у несуществующего Result по умолчанию тоже
# success), Result=success → 0, иначе фактический код выхода
# ExecMainStatus; если кода нет (timeout и прочие не-выйти исходы) — 1.
unit_rc() {
    load="$(systemctl show -p LoadState --value "$1" 2>/dev/null)"
    if [ "$load" != "loaded" ]; then
        return 1
    fi
    result="$(systemctl show -p Result --value "$1" 2>/dev/null)"
    if [ -z "$result" ]; then
        return 1
    fi
    if [ "$result" = "success" ]; then
        return 0
    fi
    code="$(systemctl show -p ExecMainStatus --value "$1" 2>/dev/null)"
    case "$code" in
        ''|*[!0-9]*) return 1 ;;
    esac
    if [ "$code" -eq 0 ]; then
        return 1
    fi
    return "$code"
}

if [ $# -gt 2 ]; then
    usage
fi

case "${1:-}" in
    "")
        show_last
        show_timers
        # Подсказка про запуск и переключатель таймеров: без аргументов
        # команда только смотрит состояние, ничего не меняет.
        if [ "$(id -u)" -eq 0 ]; then
            PREFIX=""
        else
            PREFIX="sudo "
        fi
        echo "запустить обновления сейчас: ${PREFIX}wdistr-update start"
        if [ "$TIMERS_ENABLED" -eq 3 ]; then
            echo "выключить таймеры (ручной режим): ${PREFIX}wdistr-update timers off"
        else
            echo "включить таймеры (автообновление): ${PREFIX}wdistr-update timers on"
        fi
        ;;
    start)
        require_root start
        # Запускаем юниты, а не скрипты напрямую: очередь flock, повтор
        # при сбое и логи остаются теми же, что у таймерного запуска.
        # --no-block: соединение с systemd живёт только на постановку в
        # очередь, ожидание идёт опросом list-jobs. Блокирующий
        # `systemctl start` не годится: он держит соединение, пока ждёт
        # задания, и при daemon-reexec (обновление systemd посреди
        # pacman -Syu, опыт 2026-12-24) рвётся с «D-Bus connection
        # terminated while waiting for jobs» — пульт показывал ложный
        # rc=1, хотя цепочка шла дальше. Итог юнитов берём из их
        # состояния (Result, ExecMainStatus), а не из кода возврата
        # ожидающего клиента.
        echo "обновления: система → AUR → flatpak; логи — $LOGDIR"
        systemctl start --no-block $CHAIN_UNITS
        RC_START=$?
        if [ "$RC_START" -ne 0 ]; then
            echo "не удалось поставить цепочку в очередь: rc=$RC_START" >&2
            exit "$RC_START"
        fi
        if ! wait_chain; then
            exit 1
        fi
        RC=0
        for unit in $CHAIN_UNITS; do
            unit_rc "$unit"
            URC=$?
            if [ "$URC" -ne 0 ] && [ "$RC" -eq 0 ]; then
                RC="$URC"
            fi
        done
        echo "цепочка завершена: rc=$RC"
        show_last
        exit "$RC"
        ;;
    timers)
        case "${2:-}" in
            on)
                require_root "timers on"
                systemctl enable --now wdistr-sys-update.timer \
                    wdistr-aur-update.timer wdistr-flatpak-update.timer
                RC=$?
                show_timers
                exit "$RC"
                ;;
            off)
                require_root "timers off"
                systemctl disable --now wdistr-sys-update.timer \
                    wdistr-aur-update.timer wdistr-flatpak-update.timer
                RC=$?
                show_timers
                exit "$RC"
                ;;
            *)
                usage
                ;;
        esac
        ;;
    -h|--help)
        usage
        ;;
    *)
        usage
        ;;
esac
