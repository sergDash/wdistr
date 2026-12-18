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
        # systemctl start блокируется до конца последнего юнита цепочки
        # (Type=oneshot), поэтому после него показаны свежие даты.
        echo "обновления: система → AUR → flatpak; логи — $LOGDIR"
        systemctl start wdistr-timeshift-snapshot.service \
            wdistr-sys-update.service \
            wdistr-aur-update.service \
            wdistr-flatpak-update.service
        RC=$?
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
