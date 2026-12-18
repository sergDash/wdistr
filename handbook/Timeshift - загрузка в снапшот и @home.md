# Timeshift: загрузка в снапшот и что при этом с /home и /boot

## Что делает grub-btrfs

Пакет `grub-btrfs` (extra) добавляет в меню GRUB подменю со снимками
btrfs. Демон `grub-btrfsd` следит за созданием и удалением снимков и
перегенерирует `grub.cfg` (`grub-mkconfig`). Для Timeshift >= 22.06
демон запускают с `--timeshift-auto`: снапшоты монтируются в
`/run/timeshift/$PID/backup`, где PID меняется от запуска к запуску, и
без этого флага демон смотрит в `/.snapshots` (структура Snapper).
Нужен также `inotify-tools`.

В wdistr пакеты `grub-btrfs` и `inotify-tools` входят в `packages[]`,
drop-in `install/files/grub-btrfsd-override.conf` меняет `ExecStart` на
`/usr/bin/grub-btrfsd --syslog --timeshift-auto`, юнит включается
`regen-custom-commands.py`. Карточка —
`Cards/Timeshift - Загрузка в снапшот через GRUB.md`.

## «Система старая, а home новый» — да, так и будет

В нашем btrfs-профиле `/` и `/home` — отдельные подтомы `@` и `@home`,
fstab монтирует `subvol=/@home`. Пункт GRUB для снимка подменяет только
корневой подтом (`rootflags=...,subvol=.../@`), а `/home` остаётся
текущим. Timeshift-снимок при этом может содержать и копию `@home`
(`include_btrfs_home_for_backup: true`), но пункт GRUB её не
подключает — старые файлы из `@home` снимка достают монтированием
подтома read-only или из `timeshift-gtk`.

Для восстановления системы Timeshift с `include_btrfs_home_for_restore:
false` (по умолчанию) тоже восстанавливает только `@`, не задевая
домашние файлы. Это сделано намеренно: данные пользователя не должны
откатываться к прошлому без явного выбора.

## Ловушка с /boot

`/boot` в wdistr — отдельный раздел vfat (ESP), btrfs-снимком он не
покрывается. Поэтому при загрузке старого снимка GRUB берёт текущее
ядро и initramfs с `/boot`, а модули — из `/usr/lib/modules` снимка.
После обновления ядра они расходятся, и загрузка может закончиться
emergency mode (ArchWiki описывает ту же ловушку для восстановления
снимка при отдельном ESP). Для восстановления из снимка надо
сгенерировать initramfs в восстановленном подтоме (`mkinitcpio -P`) до
перезагрузки; для загрузки произвольного старого снимка это не
автоматизируется.

## Как достать старый файл без загрузки

Смонтировать нужный подтом снимка read-only, например:

    sudo mount -o ro,subvol=/timeshift-btrfs/snapshots/<дата>/@home /dev/<диск> /mnt

(путь уточнять в `timeshift --list` и `btrfs subvolume list /`). Это не
трогает систему и не зависит от совпадения ядра и модулей.
