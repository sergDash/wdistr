#!/bin/sh
# Плановые снимки Timeshift (wdistr): ежечасная проверка расписания
# таймером wdistr-timeshift-schedule под общим flock. timeshift --check
# сам решает по timeshift.json, пора ли снимать (daily/weekly), и
# ротирует старые снимки по счётчику из настроек. Лог —
# install-log/timeshift-schedule.log.
set -u

USER_HOME="$(getent passwd | awk -F: '$3 >= 1000 && $3 < 65534 { print $6; exit }')"
LOGDIR="$USER_HOME/install-log"
LOG="$LOGDIR/timeshift-schedule.log"

mkdir -p "$LOGDIR"
echo "== плановый снимок Timeshift: $(date -Is) ==" >>"$LOG"
# Без настроенного timeshift.json (или при открытом GUI с AppLock)
# команда вернёт rc!=0 — это остаётся в логе, расписание не работает
# до первой настройки в timeshift-gtk (ожидаемо, не поломка).
timeshift --check --scripted >>"$LOG" 2>&1
echo "  rc=$?" >>"$LOG"
chown -R "$(stat -c %U:%G "$USER_HOME")" "$LOGDIR"
