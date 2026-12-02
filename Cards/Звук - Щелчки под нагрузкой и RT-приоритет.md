type: инструкция
category: wdistr/Звук
title: Щелчки звука под нагрузкой и приоритет реального времени
summary:
  Причины потрескивания: аудио-потоки pipewire идут в обычном классе
  планирования без приоритета реального времени. RT выдаёт rtkit, но
  у клиентов PipeWire его перекрывает Realtime-портал xdg-desktop-portal
  с нулевыми свойствами — PipeWire ставит клиенту RLIMIT_RTTIME=0, и
  ядро убивает RT-поток SIGKILL (mpv: код 137 через ~1 с). Лечится
  выключением портала в клиентском конфиге (rtportal.enabled=false);
  rtkit остаётся в составе. Проверка симптома — класс потоков и
  счётчик ERR в pw-top.
date: 2026-12-02

## Симптом

Под нагрузкой (игра, сборка, компиляция) звук потрескивает: короткие
щелчки и провалы, чаще в играх и в редакторе звука. На простое всё
чисто. Причина не в железе и не в самой карте, а в планировщике:
поток, который обязан каждые несколько миллисекунд смешать звук и
отдать его в карту, стоит в общей очереди и опаздывает.

## Как проверить, что причина именно эта

Три независимых признака, все снимаются без root.

Класс планирования аудио-потоков. Нужен SCHED_FIFO (в колонке `CLS`
стоит `FF`, в `RTPRIO` — число). Если видно `TS`, `RTPRIO` — прочерк,
приоритета нет:

```
ps -L -p $(pgrep -x pipewire) -o tid,cls,rtprio,ni,comm
```

Ожидаемое при работающем rtkit — realtime-класс (`RR` или `FF`) у
`data-loop.0` и `module-rt`; без rtkit (состояние дистрибутива с
2026-12-02 по вечер того же дня) — `TS` и прочерк в `RTPRIO`.

Лог wireplumber. При отсутствии rtkit он на каждом старте пишет отказ:

```
journalctl --user -u wireplumber -b | grep -i rtkit
# mod.rt: RTKit error: org.freedesktop.DBus.Error.ServiceUnknown
# mod.rt: RTKit does not give us MaxRealtimePriority, using 1
```

Счётчик ошибок в графе. `ERR` на выходе и на потоке растущий — это и
есть щелчки; наблюдать удобно по колонкам `QUANT` (размер кванта в
кадрах) и `ERR`:

```
pw-top -b -n 10 | grep -E "^[RS] "
```

У нас 2026-12-02 при кванте 256 (5,33 мс при 48 кГц) и загрузке 5,9
на 16 ядрах `ERR` на `alsa_output.pci-0000_0f_00.6.analog-stereo`
вырос 315 → 317 за 10 секунд, у потока игры было 365.

## Починка: rtkit плюс выключенный Realtime-портал

`rtkit` — служба, которая по запросу через D-Bus выдаёт потоку
realtime-приоритет (SCHED_RR). Политика polkit в пакете —
`allow_active=yes` и `allow_inactive=yes`: любому пользователю в
локальной сессии приоритет выдаётся без пароля и без групп. У демона
есть сторож, ограничивающий время непрерывной работы RT-потока, чтобы
зависший звук не заблокировал машину.

Одного пакета мало: PipeWire сначала спрашивает Realtime-портал
`xdg-desktop-portal` и верит ему больше, чем rtkit'у, а портал отдаёт
нули (разбор — в разделе «Портал Realtime отдаёт нули»). Поэтому вместе
с rtkit нужен клиентский конфиг с выключенным порталом — в дистрибутиве
он едет как `/etc/pipewire/client.conf.d/10-rt-no-portal.conf`
(исходник — `install/files/pipewire-client.conf`).

Применение на работающей системе:

```
sudo pacman -S --needed rtkit
sudo systemctl enable --now rtkit-daemon
sudo install -Dm644 install/files/pipewire-client.conf \
    /etc/pipewire/client.conf.d/10-rt-no-portal.conf
systemctl --user restart pipewire wireplumber pipewire-pulse
```

Перезапуск сервисов пользователя обрывает звук на секунду — делать не
посреди игры или записи. Одной установки без перезапуска мало:
wireplumber спрашивает rtkit один раз при старте.

Проверено 2026-12-02 на рабочей машине (16 ядер, загрузка около 6,
игра и сборка одновременно). До: `data-loop.0` в `TS` без `RTPRIO`,
`ERR` на выходе карты 315 → 317 за десять секунд, у потока игры 365.
После: `data-loop.0` в `RR` с `RTPRIO 20`, главный поток `pipewire`
с `nice -11` (урезание вежливости приходит от того же rtkit), `ERR`
на выходе стоит на 2 и не растёт, у потока игры 0. Квант при этом
остался 256 — задержку не увеличивали, `WAIT` в pw-top 5–95 мкс при
`BUSY` 4–50 мкс. Пол кванта и `power_save` в этой ситуации не
понадобились.

Проверка после:

```
ps -L -p $(pgrep -x pipewire) -o tid,cls,rtprio,ni,comm
# data-loop.0 и module-rt в realtime-классе (RR или FF), RTPRIO 20 —
# столько выдаёт rtkit 0.14 по умолчанию
pw-top -b -n 10 | grep -E "^[RS] "
# ERR перестаёт расти при той же нагрузке
```

Отдельный случай — `wireplumber`. У него свой блок `module-rt` в
`wireplumber.conf`, и портал там остаётся включённым: ключ
`module.rt.args` из каталога `wireplumber.conf.d` до контекста не
доходит, поэтому в `/proc/<pid>/limits` у него `Max realtime timeout 0`,
а realtime-потоки имеют приоритет 1. На практике это не стреляет: под
нагрузкой на всех ядрах (16 потоков `yes`) wireplumber прогон
переживает — его RT-потоки почти не исполняются. Если однажды начнёт
падать, разбирать через переопределение `context.modules` в
`/etc/wireplumber/wireplumber.conf.d/`.

## Почему не realtime-privileges

Пакет `realtime-privileges` даёт то же самое без демона: файл
`/etc/security/limits.d/99-realtime-privileges.conf` с `@realtime -
rtprio 98`, `memlock unlimited`, `nice -11`, применяется при входе через
`pam_limits`. Отклонён по двум причинам: пользователя надо вручную
добавлять в группу `realtime` (поле `groups` в creds archinstall группу
не назначает, пришлось бы повторять паттерн `usermod -aG` как у docker
и input), и выдача шире — `nice -11` и `memlock unlimited` касаются всех
процессов пользователя, а не только звука.

## Портал Realtime отдаёт нули (разобрано 2026-12-02, вечер)

`clamping rt.time.soft ... to 0` в отладке PipeWire — реальный факт,
но виноват не rtkit. PipeWire берёт свойства не у демона, а у
Realtime-портала `org.freedesktop.portal.Realtime`: в `rtkit_get_bus()`
первым делом пробуется шина сессии, и если портал там есть, rtkit даже
не спрашивается. На Cinnamon портал есть, но его бэкенды
(`xdg-desktop-portal-xapp` 1.2.3, `-gtk` 1.15.3) интерфейс только
публикуют, а не реализуют — свойства возвращаются нулями:

```
$ busctl --user introspect org.freedesktop.portal.Desktop \
    /org/freedesktop/portal/desktop | grep -A4 Realtime
.MaxRealtimePriority    property  i  0
.MinNiceLevel           property  i  0
.RTTimeUSecMax          property  x  0
```

Дальше в `do_rtkit_setup()` ноль подставляется в `RLIMIT_RTTIME`
(код: `SPA_MIN(rlim_cur, RTTimeUSecMax)`), RT-поток получает
`Max realtime timeout 0`, ядро на первом потреблении realtime-времени
шлёт SIGXCPU, затем SIGKILL — код 137 через секунду после старта.
Приоритет при этом тоже зажимается: `between 1 and 1`.

Сам rtkit здоров: по системной шине он отдаёт `MaxRealtimePriority 20`,
`RTTimeUSecMax 200000` (тип int64) и `MinNiceLevel -15`:

```
busctl --system get-property org.freedesktop.RealtimeKit1 \
    /org/freedesktop/RealtimeKit1 org.freedesktop.RealtimeKit1 RTTimeUSecMax
```

Поэтому удаление rtkit «лечило» симптом окольным путём: без демона
общий путь тоже не работал, mpv выживал, но аудио оставалось в
SCHED_OTHER и трещало. Настоящее лечение — выключить портал у
клиентов:

```
module.rt.args = {
    rtportal.enabled = false
}
```

Серверу PipeWire этого не нужно: в стоковом `pipewire.conf` портал уже
выключен, страдают только клиенты (`client.conf`). С выключенным
порталом отладка показывает `Portal Realtime disabled`, затем
`acquired realtime priority 20 ... using RTKit`, лимит 200000 мкс;
mpv с `--ao=pipewire`, `--ao=alsa` и `--ao=pulse` переживает прогон.

Проверка на живом процессе:

```
ps -L -p <PID mpv> -o tid,cls,rtprio,comm
# у RT-потока realtime-класс; в /proc/<PID>/limits
# «Max realtime timeout 200000 200000 us»
```

Что осталось верным из первого разбора: `systemctl disable rtkit-daemon`
не выключает службу — юнит объявлен как `Type=dbus` с
`BusName=org.freedesktop.RealtimeKit1`, и D-Bus поднимает демон при
первом запросе. Гасить нужно `stop` + `mask`.

`iso/check-iso.sh` (проверка №53) теперь следит за тремя частями:
пакет `rtkit`, служба `rtkit-daemon` и клиентский конфиг с
`rtportal.enabled = false`.

## Ручки на случай остаточных щелчков

Если RT есть, а редкие щелчки остались, следующий по важности рычаг —
размер кванта. Граф опускается до минимального кванта, который запросил
клиент: у нас игра просит 256 при дефолте `clock.quantum = 1024`. Пол
задаётся файлом `/etc/pipewire/pipewire.conf.d/`, например
`clock.min-quantum = 512` (10,7 мс вместо 5,33) — запас вдвое, но и
задержка вдвое. В дистрибутив по умолчанию не закладываем: при записи
звука в редакторе задержка важнее.

Второй рычаг — засыпание карты: `snd_hda_intel power_save = 10`
(`/sys/module/snd_hda_intel/parameters/power_save`) даёт щелчок при
первом звуке после простоя. Убирается `options snd_hda_intel
power_save=0` в `/etc/modprobe.d/`, ценой того, что карта не засыпает.

Квант на время проверки меняется и без правки файлов:

```
pw-metadata -n settings 0 clock.min-quantum 512
# вернуть: pw-metadata -n settings 0 clock.min-quantum 32
```
