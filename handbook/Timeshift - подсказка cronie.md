# Timeshift: подсказка про cronie

## Симптом

При установке или обновлении пакета `timeshift` pacman печатает в конце
вывода:

    TimeShift scheduled backups require the cronie.service to be running.
    Try:
      systemctl enable --now cronie.service

Это не ошибка установки и не требование pacman. Подсказку печатает
install-скрипт самого пакета (`timeshift.install`, функции
`post_install` и `post_upgrade`): он проверяет `systemctl is-enabled
cronie.service` и, если сервис выключен, советует его включить.

## Почему в wdistr её выполнять не надо

В нашей системе расписание Timeshift живёт не в cron, а в своём
таймере: `wdistr-timeshift-schedule.timer` (ежечасно) запускает
`timeshift --check --scripted` под общей блокировкой
`flock /run/wdistr.lock` — той же, что держат три сервиса автообновлений
(система, AUR, flatpak). Благодаря этому плановый снапшот никогда не
попадает в середину распаковки пакетов. Отдельно перед каждым
обновлением сервис `wdistr-timeshift-snapshot` делает
`timeshift --create --scripted` (гарантированный снимок-эталон). Полный
разбор — в карточке
`Cards/Расписание - Конфликт таймеров обновлений и Timeshift.md`.

Если включить `cronie.service` по подсказке, оживёт ежечасная проверка
из файла `/etc/cron.d/timeshift-hourly` (этот файл при сохранении
настроек расписания создаёт сам Timeshift, он не относится к пакету).
Запуск из cron пойдёт **мимо** общей блокировки:

- снапшот снова сможет попасть в середину `pacman -Syu`;
- проверка расписания будет выполняться дважды — нашим таймером и cron.

## Что делать

Подсказку игнорировать: действий не требуется, плановые снимки создаёт
наш таймер `wdistr-timeshift-schedule`, он виден в
`systemctl list-timers` вместе с остальными.

Если `cronie.service` всё же был включён — вручную, по подсказке или
кем-то ещё — вернуть прежнее состояние:

    sudo systemctl disable --now cronie.service

Файл `/etc/cron.d/timeshift-hourly` удалять не нужно: без запущенного
cronie он ничего не делает, а Timeshift пересоздаст его при следующем
сохранении настроек расписания.
