#!/bin/sh
# wdistr-update — ручной запуск обновлений дистрибутива и показ, когда
# они проходили в последний раз.
#
#     wdistr-update              когда последний раз запускались обновления
#     sudo wdistr-update start   прогнать всю цепочку прямо сейчас
#
# Чтение логов работает от любого пользователя, запуск — от root (юниты
# системные). Обновления идут теми же юнитами, что и по таймерам:
# порядок «система → AUR → flatpak» задан After= в сервисах, очередь —
# flock /run/wdistr.lock, сбой поднимает повтор через 4 часа (OnFailure
# в сервисе — таймеры для повтора не нужны).
set -u

USER_HOME="$(getent passwd | awk -F: '$3 >= 1000 && $3 < 65534 { print $6; exit }')"
LOGDIR="$USER_HOME/install-log"

usage() {
    echo "использование: wdistr-update [start]" >&2
    exit 2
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

if [ $# -gt 1 ]; then
    usage
fi

case "${1:-}" in
    "")
        show_last
        # Подсказка про запуск: без аргументов команда только смотрит
        # логи, сама обновления не запускает (и молчать об этом —
        # тупик для того, кто зовёт её впервые).
        if [ "$(id -u)" -eq 0 ]; then
            echo "запустить обновления сейчас: wdistr-update start"
        else
            echo "запустить обновления сейчас: sudo wdistr-update start"
        fi
        ;;
    start)
        if [ "$(id -u)" -ne 0 ]; then
            echo "нужен root: sudo wdistr-update start" >&2
            exit 1
        fi
        # Запускаем юниты, а не скрипты напрямую: очередь flock, повтор
        # при сбое и логи остаются теми же, что у таймерного запуска.
        # systemctl start блокируется до конца последнего юнита цепочки
        # (Type=oneshot), поэтому после него показаны свежие даты.
        echo "обновления: система → AUR → flatpak; логи — $LOGDIR"
        systemctl start wdistr-timeshift-check.service \
            wdistr-sys-update.service \
            wdistr-aur-update.service \
            wdistr-flatpak-update.service
        RC=$?
        echo "цепочка завершена: rc=$RC"
        show_last
        exit "$RC"
        ;;
    -h|--help)
        usage
        ;;
    *)
        usage
        ;;
esac
