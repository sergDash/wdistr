type: инструкция
category: wdistr/Разметка
title: Перенос /boot в btrfs и ESP в /efi
summary:
  Чтобы снимки Timeshift содержали ядро и initramfs и грузились из GRUB
  после обновления ядра, /boot перенесён внутрь подтома @; vfat ESP
  монтируется отдельно в /efi только под EFI-бинарники GRUB. В
  установщике это уже сделано; на существующей машине — команды миграции
  ниже (сделано на рабочей машине 2026-12-19).
date: 2026-12-19

## Зачем

`/boot` на отдельном vfat-разделе в btrfs-снимок не попадает. При
загрузке старого снимка grub-btrfs брал текущее ядро с `/boot`, а
модули — из старого `/usr/lib/modules` снимка; после обновления ядра
снимок уходил в emergency mode. Теперь `/boot` — каталог внутри `@`
(ядра, initramfs, `amd-ucode.img`, `grub/`), снимок несёт всё своё;
vfat ESP остался под EFI-бинарники и смонтирован в `/efi`.

Резервное ядро 7.2.15 не переносилось: `/reserve/` и `/amd-ucode.img`
остались на ESP, запись `40_custom` ищет ESP по UUID и продолжает
работать (см. `Cards/Ядро - Заморозка резервной версии.md`).

## Что поменяно в установщике

- `iso/airootfs/usr/local/bin/setup`: описание разметки; размеры и
  сабволюмы `@`/`@home` те же.
- `iso/airootfs/usr/local/bin/setup-continue`: `/mnt/boot` создаётся
  как каталог в `@` (не монтируется), ESP монтируется в `/mnt/efi`;
  `umount` в конце — `/mnt/home /mnt/efi /mnt`.
- `install/archinstall-config.json`: в `disk_config` у vfat-раздела
  `mountpoint` заменён `/boot` → `/efi` (при установке конфиг всё равно
  заменяется на `pre_mounted_config`, но конфиг держим честным).

## Миграция существующей машины (UEFI)

Исходные данные рабочей машины 2026-12-19: ESP `/dev/nvme0n1p1`, UUID
`9F04-1CED`, смонтирован в `/boot`; корень — btrfs `@`/`@home` на
`/dev/nvme0n1p2`. Команды — из рабочей системы; до перезагрузки не
спешить.

1. Копируем нужное из vfat `/boot` в каталог на btrfs (EFI и reserve
   на ESP не копируем — они остаются на месте):

   ```sh
   sudo mkdir -p /boot.new
   sudo cp -a /boot/vmlinuz-linux /boot/initramfs-linux.img \
       /boot/amd-ucode.img /boot/grub /boot.new/
   sudo cmp /boot/vmlinuz-linux /boot.new/vmlinuz-linux
   sudo cmp /boot/initramfs-linux.img /boot.new/initramfs-linux.img
   ```

2. Отмонтируем ESP, подменяем каталог `/boot` (в `@` он пустой) и
   переносим строку fstab на `/efi`:

   ```sh
   sudo umount /boot
   sudo mv /boot /boot.btrfs-old
   sudo mv /boot.new /boot
   sudo cp /etc/fstab /etc/fstab.bak-boot
   sudo sed -i -E 's#^(UUID=9F04-1CED[[:space:]]+)/boot([[:space:]]+vfat)#\1/efi\2#' /etc/fstab
   grep '/efi' /etc/fstab
   ```

3. Монтируем ESP в `/efi`, проверяем, что на месте EFI-бинарник и
   резерв, переустанавливаем GRUB (он кладёт EFI-бинарник на ESP, а
   `grub.cfg` и модули — в `/boot/grub` на btrfs) и генерируем меню:

   ```sh
   sudo mkdir -p /efi
   sudo mount /efi
   ls /efi/EFI/GRUB/grubx64.efi /efi/reserve/vmlinuz /efi/amd-ucode.img
   sudo grub-install --target=x86_64-efi --efi-directory=/efi --bootloader-id=GRUB
   sudo grub-mkconfig -o /boot/grub/grub.cfg
   ```

   На BIOS (тестовая VM) вместо `grub-install --target=...` —
   `sudo grub-install --target=i386-pc /dev/<диск>`.

4. После перезагрузки проверить, что `/boot` больше не отдельный
   раздел (`findmnt /boot` должен показать корень btrfs, а
   `findmnt /efi` — vfat), и убрать мусор: `sudo rmdir
   /boot.btrfs-old`; на ESP старые копии ядра и `grub/` больше не
   нужны — `sudo rm -f /efi/vmlinuz-linux /efi/initramfs-linux.img` и
   `sudo rm -rf /efi/grub`. **Не удалять** `/efi/EFI`, `/efi/reserve` и
   `/efi/amd-ucode.img` (ими пользуется резервная запись GRUB).

## Проверка

- `findmnt /boot` — корень btrfs (`subvol=/@`), отдельного vfat нет.
- `findmnt /efi` — vfat ESP.
- `sudo grub-mkconfig -o /boot/grub/grub.cfg` проходит без ошибок;
  в меню GRUB есть обычные записи, резерв 7.2.15 и подменю снимков.
- Новый снимок после переноса содержит `/boot` (можно проверить,
  смонтировав подтом снимка read-only).
