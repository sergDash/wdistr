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

Расписание Timeshift в wdistr не используется: `cronie` выключен, а
снимок перед обновлениями создаёт наш сервис `wdistr-timeshift-snapshot`
(`timeshift --create --scripted`) под общей блокировкой
`flock /run/wdistr.lock` — той же, что держат три сервиса автообновлений
(система, AUR, flatpak). Снимок идёт впереди цепочки (`Before=`),
поэтому не попадает в середину распаковки пакетов. С 2026-12-19
ежечасного таймера `wdistr-timeshift-check.timer` больше нет. Полный
разбор — в карточке
`Cards/Расписание - Конфликт таймеров обновлений и Timeshift.md`.

Если включить `cronie.service` по подсказке, оживёт ежечасная проверка
из файла `/etc/cron.d/timeshift-hourly` (этот файл при сохранении
настроек расписания создаёт сам Timeshift, он не относится к пакету).
Запуск из cron пойдёт **мимо** общей блокировки:

- снапшот снова сможет попасть в середину `pacman -Syu`;
- расписание Timeshift заработает неожиданно и параллельно нашим
  снимкам перед обновлениями.

## Что делать

Подсказку игнорировать: действий не требуется, снимки перед
обновлениями создаёт наш сервис `wdistr-timeshift-snapshot`.

Если `cronie.service` всё же был включён — вручную, по подсказке или
кем-то ещё — вернуть прежнее состояние:

    sudo systemctl disable --now cronie.service

Файл `/etc/cron.d/timeshift-hourly` удалять не нужно: без запущенного
cronie он ничего не делает, а Timeshift пересоздаст его при следующем
сохранении настроек расписания.
