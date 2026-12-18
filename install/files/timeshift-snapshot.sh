#!/bin/sh
# Снимок Timeshift перед обновлениями (wdistr): запускается сервисом
# wdistr-timeshift-snapshot впереди цепочки обновлений под общим flock.
# Снимок фиксирует состояние ДО pacman -Syu — эталон для отката.
# --create, а не --check: снимок нужен при каждом обновлении независимо
# от расписания Timeshift (расписание не используется: cronie выключен,
# ежечасный таймер проверки убран — решение 2026-12-19). Лог —
# install-log/timeshift-snapshot.log.
set -u

USER_HOME="$(getent passwd | awk -F: '$3 >= 1000 && $3 < 65534 { print $6; exit }')"
LOGDIR="$USER_HOME/install-log"
LOG="$LOGDIR/timeshift-snapshot.log"

mkdir -p "$LOGDIR"
echo "== снимок Timeshift: $(date -Is) ==" >>"$LOG"
# Без настроенного timeshift.json (или при открытом GUI, держащем
# AppLock) команда вернёт rc!=0 и ничего не создаст — это остаётся в
# логе, а обновление идёт дальше (решение пользователя 2026-12-19).
timeshift --create --scripted --comments "wdistr: перед обновлением" >>"$LOG" 2>&1
echo "  rc=$?" >>"$LOG"
chown -R "$(stat -c %U:%G "$USER_HOME")" "$LOGDIR"
# Код не пробрасываем намеренно: сбой снимка не должен останавливать
# обновление (Timeshift не настроен по умолчанию).
exit 0
