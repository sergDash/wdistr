# mpv закрывается через секунду

Дата: 2026-12-02. Статус: решено. Первый диагноз — «виноват rtkit» —
оказался ошибочным; разбор ложной версии сохранён ниже, потому что она
выглядела убедительно и показывает, где именно пряталась подмена.

## Симптом

mpv открывает окно, показывает первый кадр и примерно через секунду
закрывается. Ни в терминале, ни в журнале нет ошибки: процесс просто
исчезает с кодом 137, то есть убит сигналом SIGKILL. Воспроизводится
устойчиво на разных файлах. При этом через `--ao=pulse` mpv работает,
а через `--ao=pipewire` и `--ao=alsa` (ALSA-плагин PipeWire) — нет.

## Что проверяли

`coredumpctl` по mpv пуст: SIGKILL не оставляет core. В журнале ядра
нет ни OOM, ни segfault, ни сброса GPU. Ограничения памяти в cgroup
отсутствуют, systemd-oomd выключен. Значит, сигнал пришёл от
пользовательского процесса либо от ядра по какому-то лимиту.

В `~/.cache/mpv` кэш шейдеров обновлялся, а в логе mpv последние
записи — инициализация звука через PipeWire. Это сузило поиск до
аудио-подсистемы. Дальше помогли лимиты потоков:

```
ps -L -p <PID mpv> -o tid,cls,rtprio,comm
# у одного из потоков CLS=RR, приоритет реального времени
grep -i realtime /proc/<PID>/task/*/limits
# Max realtime timeout 0 0
```

Поток в SCHED_RR с `RLIMIT_RTTIME = 0`: ядро на первом же
потреблении realtime-времени шлёт SIGXCPU, а затем SIGKILL. Через
`--ao=pulse` mpv подключается к pipewire-pulse и RT-поток не создаёт,
поэтому там дефект не проявляется.

## Ложная версия: «виноват rtkit»

PipeWire для клиентов берёт realtime-приоритет через rtkit-daemon и
вместе с приоритетом спрашивает `RTTimeUSecMax`. По системной шине
rtkit 0.14 отдаёт 200000 мкс, а в отладке PipeWire было видно:

```
mod.rt: initialized using RTKit
mod.rt: clamping rt.time.soft from 18446744073709551615 to 0 because of RTKit
```

Вывод, сделанный в тот момент: «PipeWire портит значение, полученное
от rtkit». rtkit убрали из состава дистрибутива, mpv ожил.

Что не сходилось: если rtkit отдаёт 200000, откуда ноль? Сверка с
исходником `src/modules/module-rt.c` версии 1.6.12 показала, что зажим
считается как `SPA_MIN(rlim_cur, RTTimeUSecMax)` — при 200000 он даёт
200000, а ноль получается только если само свойство пришло нулевым.
Значит спрашивали не у rtkit.

## Настоящая причина: портал Realtime с нулевыми свойствами

В `rtkit_get_bus()` PipeWire сначала пробует шину **сессии** и портал
`org.freedesktop.portal.Realtime`, и только если портала там нет —
берёт системную шину и rtkit. На Cinnamon портал есть
(`xdg-desktop-portal` 1.22.1), но бэкенды (`xdg-desktop-portal-xapp`
1.2.3, `-gtk` 1.15.3) интерфейс публикуют, а не реализуют. Свойства
возвращаются нулями:

```
$ busctl --user introspect org.freedesktop.portal.Desktop \
    /org/freedesktop/portal/desktop | grep -A4 Realtime
.MaxRealtimePriority    property  i  0
.MinNiceLevel           property  i  0
.RTTimeUSecMax          property  x  0
```

Сам rtkit при этом здоров — по системной шине отдаёт 20 / 200000:

```
busctl --system get-property org.freedesktop.RealtimeKit1 \
    /org/freedesktop/RealtimeKit1 org.freedesktop.RealtimeKit1 RTTimeUSecMax
# x 200000
```

Ноль из портала подставляется в `RLIMIT_RTTIME`, поток получает
`Max realtime timeout 0` и погибает. Приоритет тоже зажимается — в
отладке видно `between 1 and 1`.

Почему `systemctl disable rtkit-daemon` не выключал демон: юнит
объявлен как `Type=dbus` с `BusName=org.freedesktop.RealtimeKit1`, и
D-Bus поднимал его заново при первом запросе приоритета. Гасить нужно
`systemctl stop` и `systemctl mask`.

## Проверка настоящей причины

Клиенту достаточно выключить портал — тогда он идёт в rtkit:

```
module.rt.args = {
    rtportal.enabled = false
}
```

В отладке после этого: `Portal Realtime disabled`, затем
`acquired realtime priority 20 for thread ... using RTKit`, лимит
`Max realtime timeout 200000`. mpv переживает прогон с
`--ao=pipewire`, `--ao=alsa` и `--ao=pulse`.

## Решение

rtkit вернулся в состав: пакет — в `packages[]`, служба — в
`services[]`. Рядом едет клиентский конфиг
`/etc/pipewire/client.conf.d/10-rt-no-portal.conf` (исходник —
`install/files/pipewire-client.conf`), он выключает Realtime-портал у
клиентов PipeWire. Серверу это не нужно: в стоковом `pipewire.conf`
портал уже выключен. Проверка №53 в `iso/check-iso.sh` следит за
тремя частями: пакет, служба, конфиг.

## Чему это учит

Запрос уходил не тому адресату. В PipeWire два источника realtime —
портал на шине сессии и rtkit на системной, — и `busctl --system`
показывал здоровый rtkit, пока PipeWire спрашивал портал. Прежде чем
винить компонент, стоит проверить, к кому именно шёл запрос: отладка
`PIPEWIRE_DEBUG=4` показывает выбранный путь строкой
`rtkit_get_bus()`.

Второй урок: отрицательное лечение («убрать rtkit») убрало симптом и
оставило причину. Без демона RT не выдавался вообще, mpv выживал, но
звук оставался в SCHED_OTHER и трещал под нагрузкой — то есть проблема,
ради которой rtkit и ставили, вернулась. Подробности —
`Cards/Звук - Щелчки под нагрузкой и RT-приоритет.md`.
