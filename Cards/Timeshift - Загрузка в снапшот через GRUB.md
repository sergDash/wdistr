type: инструкция
category: wdistr/Расписание
title: Загрузка в снапшот Timeshift из GRUB и что при этом с /home и /boot
summary:
  grub-btrfs добавляет снимки Timeshift в меню GRUB; демон включён с
  --timeshift-auto. При загрузке снимка корневой подтом берётся из
  снимка, а /home остаётся текущим (@home отдельный); /boot на vfat в
  снимки не входит, поэтому текущее ядро и старые модули снимка могут
  не сойтись. Для вытаскивания старых файлов надёжнее монтировать
  подтом снимка read-only, а не загружаться.
date: 2026-12-19

## Состав и настройка (решение 2026-12-19)

- В `packages[]` добавлены `grub-btrfs` (репозиторий extra) и
  `inotify-tools` (нужен демону).
- `grub-btrfs` кладёт `/etc/grub.d/41_snapshots-btrfs`: при
  `grub-mkconfig -o /boot/grub/grub.cfg` в меню появляется подменю со
  снимками.
- Демон `grub-btrfsd` доставляет drop-in
  `/etc/systemd/system/grub-btrfsd.service.d/override.conf` (исходник
  `install/files/grub-btrfsd-override.conf`): `ExecStart` заменён на
  `/usr/bin/grub-btrfsd --syslog --timeshift-auto`. Без
  `--timeshift-auto` он смотрит в `/.snapshots` (Snapper), а Timeshift
  >= 22.06 монтирует снапшоты в `/run/timeshift/$PID/backup` с новым
  PID при каждом запуске. Юнит включается в `regen-custom-commands.py`
  (109 команд).
- Демон перегенерирует меню при создании и удалении снимков —
  покрывает и наши `timeshift --create/--check`, и ручные операции из
  `timeshift-gtk`.

## Что получится при загрузке в снимок

- **Корень** — `@` из снимка (пункт GRUB передаёт
  `rootflags=...,subvol=.../snapshot/@`). Всё, что лежит в `@` (система,
  `/etc`, `/usr`, `/var`), — из прошлого.
- **`/home` — текущий, а не из снимка.** `/home` у нас отдельный подтом
  `@home`, и `/etc/fstab` монтирует `subvol=/@home`; grub-btrfs меняет
  только корневой подтом. Так что да, возможна картина «система старая,
  home новый» — штатно и безопасно для данных, но старые конфиги в
  home будут уже другими.
- **Старые файлы `/home` всё же в снимке**, если в `timeshift-gtk`
  включено «Include @home subvolume in backup»
  (`include_btrfs_home_for_backup: true` в `/etc/timeshift/timeshift.json`;
  на рабочей машине 2026-12-19 — `true`). Тогда снимок содержит
  подтом `@home`, но пункт GRUB его не подключает: смонтировать его
  можно отдельно, например
  `sudo mount -o ro,subvol=/timeshift-btrfs/snapshots/<дата>/@home /dev/<устройство> /mnt`
  (точный путь смотреть по `btrfs subvolume list /` или через
  `timeshift --list`).
- **`/boot` в снимок не входит**: ESP на vfat (`/boot` — отдельный
  раздел) btrfs-снимком не покрывается. grub-btrfs использует ядро и
  initramfs с текущего `/boot`, а модули — из старого
  `/usr/lib/modules` снимка. После обновления ядра запуск старого
  снимка может закончиться emergency mode (та же ловушка, что
  ArchWiki описывает для восстановления снимка при отдельном ESP).
  Обходной путь при восстановлении системы — `mkinitcpio -P` из
  восстановленного подтома до перезагрузки; для загрузки снимка
  надёжного автоматического обхода нет.

## Для «выковырять старую версию файла» загрузка не нужна

Смонтировать подтом снимка read-only (например,
`subvol=/timeshift-btrfs/snapshots/<дата>/@` или `@home`) или открыть
через `timeshift-gtk` — это не трогает систему и не зависит от
совпадения ядра/модулей. Загрузка из GRUB нужна, когда система не
стартует и нужна рабочая оболочка, а не как основная машина времени.
