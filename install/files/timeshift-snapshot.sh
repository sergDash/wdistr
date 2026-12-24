#!/bin/sh
# Снимок Timeshift перед обновлениями (wdistr): запускается сервисом
# wdistr-timeshift-snapshot впереди цепочки обновлений под общим flock.
# Снимок фиксирует состояние ДО pacman -Syu — эталон для отката.
# --create, а не --check: снимок нужен при каждом обновлении независимо
# от расписания Timeshift. Лог — install-log/timeshift-snapshot.log.
# Свои снимки держим не больше 7 (решение 2026-12-22): Timeshift их не
# ротирует — auto_remove() снимает теги только у scheduled-уровней
# (hourly/daily/weekly/monthly/boot), а снимки с описанием пропускает
# явно («don't delete snapshots with comments» в SnapshotRepo.vala):
# наши снимки тегируются ondemand и имеют --comments, поэтому копятся
# бесконечно. Старые убираем здесь сами после создания.
set -u

MARKER="wdistr: перед обновлением"
KEEP=7

# Версия ядра в описании: снимок несёт свой /boot в @ (перенос
# 2026-12-19), по описанию видно, какое ядро загрузится из снимка.
# Источник — установленный пакет linux (его файлы pacman кладёт в /boot),
# а не uname -r: после обновления ядра до перезагрузки они расходятся,
# а снимок сохраняет установленное ядро. Нет pacman/пакета — откат на
# uname -r. MARKER остаётся префиксом описания — по нему ниже
# отбираются свои снимки при ротации.
KERNEL="$(pacman -Q linux 2>/dev/null | awk '{print $2}')"
if [ -z "$KERNEL" ]; then
    KERNEL="$(uname -r)"
fi
COMMENT="$MARKER (ядро $KERNEL)"

USER_HOME="$(getent passwd | awk -F: '$3 >= 1000 && $3 < 65534 { print $6; exit }')"
LOGDIR="$USER_HOME/install-log"
LOG="$LOGDIR/timeshift-snapshot.log"

mkdir -p "$LOGDIR"
echo "== снимок Timeshift: $(date -Is) ==" >>"$LOG"
echo "  описание: $COMMENT" >>"$LOG"
# Без настроенного timeshift.json (старые установки до 2026-12-22 —
# с новым ISO конфиг генерирует setup-continue; или при открытом GUI с
# AppLock) команда вернёт rc!=0 и ничего не создаст — это остаётся в
# логе, обновление идёт дальше (решение пользователя 2026-12-19).
timeshift --create --scripted --comments "$COMMENT" >>"$LOG" 2>&1
echo "  rc=$?" >>"$LOG"

# Ротация своих снимков: оставляем KEEP самых новых. Строка таблицы
# timeshift --list: num > name tags description (print_grid, столбцы
# через два пробела); снимки идут по дате, старые первыми. Описание
# содержит пробелы, поэтому имя — третье поле, отбор по точной
# подстроке MARKER в строке. --list требует root — сервис от root.
NAMES="$(timeshift --list --scripted 2>/dev/null \
    | awk -v m="$MARKER" 'index($0, m) && $1 ~ /^[0-9]+$/ && $2 == ">" { print $3 }')"
TOTAL=0
for n in $NAMES; do TOTAL=$((TOTAL + 1)); done
DROP=$((TOTAL - KEEP))
if [ "$DROP" -gt 0 ]; then
    for n in $NAMES; do
        if [ "$DROP" -le 0 ]; then
            break
        fi
        echo "+ удаление старого снимка: $n (сверх $KEEP)" >>"$LOG"
        timeshift --delete --snapshot "$n" --scripted >>"$LOG" 2>&1
        echo "  rc=$?" >>"$LOG"
        DROP=$((DROP - 1))
    done
fi

chown -R "$(stat -c %U:%G "$USER_HOME")" "$LOGDIR"
# Код не пробрасываем намеренно: сбой снимка не должен останавливать
# обновление (Timeshift не настроен по умолчанию).
exit 0
