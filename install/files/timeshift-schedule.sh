#!/bin/sh
# Плановые снимки Timeshift (wdistr): ежечасная проверка расписания
# таймером wdistr-timeshift-schedule под общим flock. timeshift --check
# сам решает по timeshift.json, пора ли снимать (daily/weekly), и
# ротирует старые снимки по счётчику из настроек. С 2026-12-22 конфиг
# с дневным снимком (30, с @home) генерирует setup-continue при
# установке; на старых установках без конфига — rc!=0. Лог —
# install-log/timeshift-schedule.log.
set -u

USER_HOME="$(getent passwd | awk -F: '$3 >= 1000 && $3 < 65534 { print $6; exit }')"
LOGDIR="$USER_HOME/install-log"
LOG="$LOGDIR/timeshift-schedule.log"

mkdir -p "$LOGDIR"
echo "== плановый снимок Timeshift: $(date -Is) ==" >>"$LOG"
# Без timeshift.json (старая установка без конфига, или открыт
# timeshift-gtk и держит AppLock) команда вернёт rc!=0 — остаётся в
# логе. Подробности — Cards/Расписание - Конфликт таймеров обновлений и Timeshift.md.
timeshift --check --scripted >>"$LOG" 2>&1
echo "  rc=$?" >>"$LOG"
chown -R "$(stat -c %U:%G "$USER_HOME")" "$LOGDIR"
