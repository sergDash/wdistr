#!/usr/bin/env bash
# Проверка собранного ISO по чек-листу после сборки.
#
#     iso/check-iso.sh [путь-к.iso]      по умолчанию — свежий iso/out/wdistr-*.iso
#
# Что делает: извлекает из ISO squashfs, из него — только нужные проверке
# файлы, сверяет содержимое по чек-листу и печатает [OK]/[FAIL] построчно.
# Временные файлы снимаются через trap — хвостов не остаётся, в отличие
# от ручных распаковок, которые застревали в /tmp (опыт 2026-10-15:
# unsquashfs копирует права каталогов из архива, r-x не разбирался rm).
#
# Чек-лист растёт вместе с правками: новая существенная правка образа —
# новая проверка здесь.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ISO_FILE="${1:-$(ls -t "$REPO_DIR"/iso/out/wdistr-*.iso 2>/dev/null | head -1)}"

if [ ! -f "$ISO_FILE" ]; then
    echo "ОШИБКА: ISO не найден: $ISO_FILE" >&2
    exit 1
fi

TMP="$(mktemp -d)"
trap 'chmod -R u+w "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT

echo "Проверка: $ISO_FILE"
echo

# unsquashfs не читает ISO — сначала извлекаем из него squashfs xorriso
# (без монтирования и без root). Вывод xorriso глушим целиком: при сбое
# у нас свой текст ошибки, а его NOTE-шум ложится поверх отчёта
xorriso -indev "$ISO_FILE" -osirrox on \
    -extract /arch/x86_64/airootfs.sfs "$TMP/airootfs.sfs" >/dev/null 2>&1 \
    || { echo "ОШИБКА: из ISO не извлёкся airootfs.sfs" >&2; exit 1; }

SFS="$TMP/airootfs.sfs"
mkdir "$TMP/x"

# Текстовые файлы для проверок + симлинк opencode (бинарник НЕ распаковываем
# — 179 МиБ, для него достаточно листинга ниже)
unsquashfs -d "$TMP/x" -f "$SFS" \
    root/wdistr/archinstall-config.json \
    usr/local/bin/setup-continue \
    usr/local/share/wdistr/mirrorlist \
    etc/pacman.d/hooks/wdistr-gai.hook \
    etc/pacman.d/hooks/wdistr-mirrors.hook \
    etc/pacman.d/hooks/wdistr-ghostty.hook \
    etc/pacman.d/hooks/wdistr-cinnamon.hook \
    usr/local/share/wdistr/cinnamon-appmenu.css \
    usr/local/bin/opencode \
    usr/local/bin/keyd-toggle-layout >/dev/null

# Листинг всех файлов образа: права и состав без распаковки
unsquashfs -ll "$SFS" > "$TMP/list.txt"

python3 - "$TMP/x/root/wdistr/archinstall-config.json" \
         "$TMP/x/usr/local/bin/setup-continue" \
         "$TMP/x/usr/local/share/wdistr/mirrorlist" \
         "$TMP/x/usr/local/bin/opencode" \
         "$TMP/list.txt" \
         "$REPO_DIR/mirrors.txt" \
         "$TMP/x/etc/pacman.d/hooks/wdistr-gai.hook" \
         "$TMP/x/etc/pacman.d/hooks/wdistr-mirrors.hook" \
         "$TMP/x/etc/pacman.d/hooks/wdistr-ghostty.hook" \
         "$TMP/x/etc/pacman.d/hooks/wdistr-cinnamon.hook" \
         "$TMP/x/usr/local/share/wdistr/cinnamon-appmenu.css" \
         "$TMP/x/usr/local/bin/keyd-toggle-layout" <<'PYEOF'
import base64
import json
import os
import re
import sys

(cfg_path, setup_path, mirror_path, symlink_path, list_path,
 mirrors_path, gai_hook_path, mirrors_hook_path,
 ghostty_hook_path, cinnamon_hook_path,
 cinnamon_css_path, ktl_path) = sys.argv[1:13]

fails = 0

def ok(msg: str) -> None:
    print(f'  [OK]    {msg}')

def fail(msg: str) -> None:
    global fails
    fails += 1
    print(f'  [FAIL]  {msg}')

# 1. Остановка при недоступности зеркал (правка 2026-10-15):
# круги проб и выход до archinstall
setup = open(setup_path, encoding='utf-8').read()
if 'PROBE_ROUNDS' in setup and 'ни одно из зеркал' in setup and 'sys.exit(1)' in setup:
    ok('setup-continue: круги проб и остановка при недоступности всех зеркал')
else:
    fail('setup-continue: нет логики остановки (PROBE_ROUNDS / sys.exit(1))')

# Эталон состава — mirrors.txt репозитория (закрытый список): образ
# обязан совпадать с ним, а не с захардкоженным числом
expected = [l.strip() for l in open(mirrors_path, encoding='utf-8')
            if l.strip() and not l.lstrip().startswith('#')]

# 2. Локальный mirrorlist: регион по имени (по нему archinstall ищет
# зеркала при --offline) и состав ровно как в mirrors.txt
mirrorlist = open(mirror_path, encoding='utf-8').read()
# findall возвращает группу — уже сам URL без префикса "Server = ";
# срез по длине префикса вырезал бы из URL первые 9 символов
# (бага чек-листа 2026-10-15, внесена в aae8fe6: список в образе
# совпадал, а сравнение билось об усечённые строки)
servers = re.findall(r'^Server = (.+)$', mirrorlist, re.M)
if '## wdistr' in mirrorlist and servers == expected:
    ok(f'mirrorlist: регион ## wdistr, {len(servers)} зеркал — совпадает с mirrors.txt')
else:
    # при равных длинах показать первое расхождение — иначе провал
    # «12 против 12» не объясняет, чем именно списки различаются
    detail = ''
    if len(servers) == len(expected):
        for i, (got, want) in enumerate(zip(servers, expected)):
            if got != want:
                detail = f'; первое расхождение №{i}: в образе {got!r}, в mirrors.txt {want!r}'
                break
    fail(f'mirrorlist: регион = {"## wdistr" in mirrorlist}, зеркал в образе {len(servers)}, в mirrors.txt {len(expected)}{detail}')

cfg = json.load(open(cfg_path, encoding='utf-8'))
cmds = cfg.get('custom_commands', [])

# 3. Dispatcher NetworkManager: доставка ровно одной командой, с +x.
# Фикс 2026-10-19: диспетчер перезапускает ОБА сервиса — только
# ip-routing не восстанавливал таблицу port после перезапуска Amnezia
# (опыт: обход VPN по sport молча ломался, правила указывали в пустую
# таблицу)
disp = [c for c in cmds if '90-ip-routing-restart' in c]
disp_payload = ''
if len(disp) == 1:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)' \| base64 -d", disp[0])
    if m:
        disp_payload = base64.b64decode(m.group(1)).decode()
if (len(disp) == 1 and 'chmod 755' in disp[0]
        and 'port-routing.service' in disp_payload):
    ok('dispatcher 90-ip-routing-restart: доставка с chmod 755, перезапуск port-routing')
else:
    fail(f'dispatcher: команд {len(disp)}, chmod 755 = {"chmod 755" in (disp[0] if disp else "")}, port-routing в файле = {"port-routing.service" in disp_payload}')

# 4. Шаблон ip-routing: минус на ExecStop (игнор RTNETLINK «No such process»)
ipr = [c for c in cmds if 'ip-routing.service' in c and 'dispatcher' not in c]
payload = ''
if ipr:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)' \| base64 -d", ipr[0])
    if m:
        payload = base64.b64decode(m.group(1)).decode('utf-8', 'replace')
if '#ExecStop=-/sbin/ip route del' in payload:
    ok('ip-routing.service: ExecStop с минусом')
else:
    fail('ip-routing.service: на ExecStop нет минуса')

# 5. Иероглифы: семейство Noto в составе
if 'noto-fonts-cjk' in cfg.get('packages', []):
    ok('состав: noto-fonts-cjk (иероглифы)')
else:
    fail('состав: нет noto-fonts-cjk')

# 6. Зеркала в конфиге: имя региона и состав как в mirrors.txt (в закачке
# участвует mirrorlist, но ключ обязан совпадать с заголовком — иначе
# KeyError)
regions = cfg.get('mirror_config', {}).get('mirror_regions', {})
if regions.get('wdistr') == expected:
    ok(f'конфиг: регион wdistr, {len(expected)} зеркал — совпадает с mirrors.txt')
else:
    fail(f'конфиг: wdistr = {"wdistr" in regions}, зеркал в образе {len(regions.get("wdistr", []))}, в mirrors.txt {len(expected)}')

# 7. Часовой пояс (решение 2026-10-10)
if cfg.get('timezone') == 'Europe/Moscow':
    ok('конфиг: timezone Europe/Moscow')
else:
    fail(f'конфиг: timezone = {cfg.get("timezone")}')

# 8. opencode: симлинк резолвится в бинарник, бинарник исполняем
# (ловушка file_permissions: без 755 в лайве — permission denied)
listing = open(list_path, encoding='utf-8', errors='replace').read().splitlines()
target = None
try:
    target = os.readlink(symlink_path)
except OSError:
    pass
bin_lines = [l for l in listing if target and l.endswith('usr/local/bin/' + target)]
# С 2026-12-04 в образе одна линейка — OpenCode 2; симлинк на v1 или на
# сборку без версии означает, что в профиль положили не тот бинарник.
if target and re.fullmatch(r'opencode-2\.\d+\.\d+', target) and bin_lines and bin_lines[0].startswith('-rwx'):
    ok(f'opencode: симлинк → {target}, бинарник 755')
else:
    fail(f'opencode: симлинк = {target} (ожидался opencode-2.x.y), бинарник в листинге: {len(bin_lines)}, права: {(bin_lines[0][:10] if bin_lines else "—")}')

# 9. Windows-шрифты: полный состав (доставка копированием из лайва)
winfonts = [l for l in listing if 'usr/share/fonts/winfonts/' in l]
if len(winfonts) == 143:
    ok('winfonts: 143 файла')
else:
    fail(f'winfonts: в листинге {len(winfonts)}, ожидалось 143')

# 10. Системный mimeapps.list: папки → Nemo, почта → Thunderbird,
# картинки → Viewnior, документы → WordCraft, таблицы → GridCraft,
# PDF → Okular (решение 2026-10-16), исходный текст и простой текст →
# VSCodium (пожелание 2026-10-18); без inode/directory codium
# открывал диск в редакторе (опыт 2026-10-15); .ai → VectorCraft
# (пожелание 2026-10-23); .drawio → drawio (пожелание 2026-10-23)
mm = [c for c in cmds if '/etc/xdg/mimeapps.list' in c]
payload = ''
if mm:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)' \| base64 -d", mm[0])
    if m:
        payload = base64.b64decode(m.group(1)).decode('utf-8', 'replace')
checks = {
    'inode/directory=nemo.desktop': 'Nemo-папки',
    # Браузер по умолчанию — Brave (решение 2027-01-02): четыре типа,
    # которые читает и ставит Cinnamon «Предпочтительные приложения → Web»
    'x-scheme-handler/http=brave-browser.desktop;firefox.desktop': 'Brave-http',
    'x-scheme-handler/https=brave-browser.desktop;firefox.desktop': 'Brave-https',
    'text/html=brave-browser.desktop;firefox.desktop': 'Brave-html',
    'application/xhtml+xml=brave-browser.desktop;firefox.desktop': 'Brave-xhtml',
    'message/rfc822=org.mozilla.Thunderbird.desktop': 'Thunderbird',
    'image/png=viewnior.desktop': 'Viewnior',
    # webp — формат веб-изображений, по умолчанию открывался браузером
    # (пожелание 2026-10-20)
    'image/webp=viewnior.desktop': 'Viewnior-webp',
    'application/msword=ai.storyteller.wordcraft.desktop': 'WordCraft',
    # application/msexcel — легаси-тип, который Cinnamon читает в строке
    # «Таблица» (cs_default.py); без него GUI показывал LibreOffice Calc
    # (опыт установки 2026-10-19)
    'application/msexcel=ai.storyteller.gridcraft.desktop': 'GridCraft-легаси',
    'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet=ai.storyteller.gridcraft.desktop': 'GridCraft',
    'application/pdf=okularApplication_pdf.desktop': 'Okular',
    'text/x-python=codium.desktop': 'VSCodium-исходный',
    'text/plain=codium.desktop': 'VSCodium-текст',
    # .ai открывает VectorCraft; тип объявляет глоб freedesktop, не пакет
    'application/illustrator=ai.storyteller.vectorcraft.desktop': 'VectorCraft-.ai',
    # .eps открывает VectorCraft; тип image/x-eps — тот же глоб
    # freedesktop, что и *.ai (пожелание 2026-10-23)
    'image/x-eps=ai.storyteller.vectorcraft.desktop': 'VectorCraft-.eps',
    # .drawio открывает drawio; тип объявляет mime-файл самого пакета
    'application/vnd.jgraph.mxfile=drawio-desktop.desktop': 'drawio-.drawio',
    # mpv — вторичный обработчик папок («Открыть с помощью» для
    # каталогов, пожелание 2026-10-26); дефолт в [Default Applications]
    # остаётся Nemo, mpv.desktop тип inode/directory не объявляет
    'inode/directory=mpv.desktop': 'mpv-папки',
    # Архивы → xarchiver (решение 2026-12-08): file-roller убран, ZIP
    # открывается в xarchiver, который распаковывает через unzip
    'application/zip=xarchiver.desktop': 'xarchiver-zip',
    'application/x-7z-compressed=xarchiver.desktop': 'xarchiver-7z',
    'application/vnd.rar=xarchiver.desktop': 'xarchiver-rar',
}
missing = [name for key, name in checks.items() if key not in payload]
if len(mm) == 1 and not missing:
    ok(f'mimeapps.list: Nemo/Brave-веб/Thunderbird/Viewnior/WordCraft/GridCraft/Okular/VSCodium/VectorCraft(.ai,.eps)/drawio/mpv-папки/xarchiver-архивы')
else:
    fail(f'mimeapps.list: команд {len(mm)}, отсутствует: {missing or "—"}')

# 11. Съёмные носители: «Спрашивать или запускать» — выключен
# (autorun-never=true) в системном dconf-дефолте и в форсе первого
# входа; оба места обязательны по паттерну тем/шрифтов
dc = [c for c in cmds if '10-wdistr-desktop' in c]
dc_payload = ''
if dc:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)' \| base64 -d", dc[0])
    if m:
        dc_payload = base64.b64decode(m.group(1)).decode('utf-8', 'replace')
cd = [c for c in cmds if '/usr/local/bin/wdistr-cinnamon-defaults' in c]
cd_payload = ''
if cd:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)' \| base64 -d", cd[0])
    if m:
        cd_payload = base64.b64decode(m.group(1)).decode('utf-8', 'replace')
sys_ok = 'autorun-never=true' in dc_payload
force_ok = 'autorun-never true' in cd_payload
if sys_ok and force_ok:
    ok('съёмные носители: autorun-never=true в системном дефолте и в форсе первого входа')
else:
    fail(f'съёмные носители: системный дефолт = {sys_ok}, форс первого входа = {force_ok}')

# 23. Терминал по умолчанию — Ghostty с ЯВНЫМ --gtk-single-instance=false
# (решение 2026-10-17). При single-instance «Открыть в терминале» из Nemo
# уходил через D-Bus работающему процессу, окно рисовал первичный процесс
# и брало каталог последнего окна вместо папки Nemo. Просто убрать =true
# недостаточно: дефолт gtk-single-instance=detect при работающем основном
# процессе всё равно делегирует ему. Обе точки (системный дефолт + форс
# первого входа) обязаны держать --gtk-single-instance=false.
# Проверяем сами строки exec: значения должны быть ровно
# '/usr/bin/ghostty --gtk-single-instance=false'; упоминание флага в
# комментариях допустимо.
term_sys = re.search(
    r"^\s*exec='/usr/bin/ghostty --gtk-single-instance=false'\s*$",
    dc_payload, re.M)
term_force = re.search(
    r"^\s*gsettings set org\.cinnamon\.desktop\.default-applications\.terminal exec '/usr/bin/ghostty --gtk-single-instance=false'\s*$",
    cd_payload, re.M)
if term_sys and term_force:
    ok('терминал: Ghostty --gtk-single-instance=false в системном дефолте и форсе')
else:
    fail(f'терминал: системный дефолт = {bool(term_sys)}, форс = {bool(term_force)}')

# 12. AUR-список first-boot: свежие добавления на месте (emote — 2026-10-15,
# beekeeper-studio — 2026-10-15, craft-пакеты — 2026-10-16,
# drawio-desktop-bin — 2026-10-23, brave-bin — 2027-01-02); список уходит
# в образ base64-командой
fb = [c for c in cmds if '/usr/local/bin/wdistr-first-boot' in c]
fb_payload = ''
if fb:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)' \| base64 -d", fb[0])
    if m:
        fb_payload = base64.b64decode(m.group(1)).decode('utf-8', 'replace')
m = re.search(r'AUR_PACKAGES="\n(.*?)\n"', fb_payload, re.S)
aur_list = m.group(1).split() if m else []
missing = [p for p in ('emote', 'beekeeper-studio', 'photocraft',
                       'vectorcraft', 'wordcraft', 'gridcraft',
                       'drawio-desktop-bin', 'brave-bin')
           if p not in aur_list]
if not missing and len(aur_list) >= 15:
    ok(f'first-boot: AUR-список — {len(aur_list)} пакетов, emote/beekeeper/craft/drawio/brave входят')
else:
    fail(f'first-boot: AUR-список пакетов {len(aur_list)}, не хватает: {missing or "—"}')

# 13. Консольные утилиты второй волны (решение 2026-10-15): pv
# добавлен следом за bc/httrack/time/bind; sticky — заметки (2026-10-16);
# man-db + man-pages + man-pages-ru — man-страницы (2026-10-17: без
# man-db в составе pacman спрашивал поставщика молча ставить всё);
# cups + system-config-printer — печать (2026-10-20: иконка printers
# в панели есть всегда, клик запускает system-config-printer, статус
# читает lpstat из cups)
utils = cfg.get('packages', [])
missing = [p for p in ('bc', 'bind', 'httrack', 'time', 'pv', 'sticky',
                       'man-db', 'man-pages', 'man-pages-ru',
                       'cups', 'system-config-printer')
           if p not in utils]
if not missing:
    ok(f'состав: утилиты bc/bind/httrack/time/pv/sticky/man и печать cups/system-config-printer (всего {len(utils)} пакетов)')
else:
    fail(f'состав: в packages[] {len(utils)}, не хватает: {missing}')

# 14. Сервисы в services[]: bluetooth (иначе GUI blueman есть, а демон
# disabled — опыт 2026-10-15 на рабочей машине), smartd (мониторинг
# SMART дисков — пакет ставится, сервис без включения молчит),
# systemd-resolved (локальный кэширующий резолвер — опыт 2026-10-16),
# vboxservice (Guest Additions: без сервиса гость не получает режимы
# от хоста — lightdm сидит в 1280x800, setvideomodehint не применяется;
# опыт 2026-10-18 на тестовой; пакет guest-utils в составе намеренно)
# и cups (печать: иконка printers@cinnamon.org в панели есть всегда,
# без запущенного cupsd она молчит — пожелание 2026-10-20).
# rtkit-daemon — выдача RT-приоритета (2026-12-02, второй заход):
# без службы PipeWire сидит в SCHED_OTHER и под нагрузкой трещит.
# Юнит Type=dbus, оживает по первому запросу, но держим включённым.
services = cfg.get('services', [])
svc_missing = [s for s in ('bluetooth', 'smartd', 'systemd-resolved', 'unbound', 'rtkit-daemon', 'vboxservice', 'cups') if s not in services]
if not svc_missing:
    ok(f'сервисы: bluetooth, smartd, systemd-resolved, unbound, rtkit-daemon, vboxservice, cups включены ({", ".join(services)})')
else:
    fail(f'сервисы: нет {svc_missing}, services[] = {services}')

# 15. DNS-цепочка unbound -> resolved (решение 2026-12-19). resolv.conf
# целевой — обычный файл nameserver 127.0.0.1 (unbound), не симлинк на
# stub resolved; nsswitch.conf без resolve в hosts (иначе glibc ходит в
# resolved по D-Bus мимо unbound). Обе правки — в setup-continue после
# archinstall, напрямую в /mnt: custom_commands идут через arch-chroot,
# который bind-монтирует resolv.conf хоста поверх /mnt (опыт 2026-10-16).
if ('nameserver 127.0.0.1' in setup and 'options edns0' in setup
        and 'rm -f /mnt/etc/resolv.conf' in setup):
    ok('unbound: resolv.conf — статический файл 127.0.0.1 пишет setup-continue')
else:
    fail('unbound: setup-continue не пишет статический resolv.conf 127.0.0.1')
if '/run/systemd/resolve/stub-resolv.conf' in setup:
    fail('resolved: в setup-continue остался старый симлинк resolv.conf -> stub')
if 'hosts: mymachines files myhostname dns' in setup and '/mnt/etc/nsswitch.conf' in setup:
    ok('unbound: nsswitch.conf — resolve убран из hosts (setup-continue)')
else:
    fail('unbound: setup-continue не правит hosts в nsswitch.conf')
if any('/etc/resolv.conf' in c for c in cmds):
    fail('unbound: /etc/resolv.conf упомянут в custom_commands — arch-chroot bind-монтирует его')
else:
    ok('unbound: resolv.conf в custom_commands не трогают (правильно)')

# 16. gai.conf: хук ищет НЕЗАКОММЕНТИРОВАННУЮ строку (^[^#]) — наивный
# grep -q матчит закомментированный пример стокового файла и пропускает
# echo (опыт чистой установки 2026-10-16: precedence не добавился)
gai_hook = open(gai_hook_path).read()
if re.search(r"\[\^#\]\*precedence", gai_hook):
    ok('gai: хук ищет precedence с ^[^#] (не матчит комментарий)')
else:
    fail('gai: хук без ^[^#] — на чистой системе precedence не добавится')
if any("^[^#]*precedence" in c for c in cmds):
    ok('gai: custom_commands с ^[^#]-проверкой')
else:
    fail('gai: в custom_commands grep без ^[^#] — строка не добавится')

# 17. Хук зеркал: безопасен при установке в цель — pacman с --root читает
# хуки живой, но источника /usr/local/share/wdistr/mirrorlist в цели нет
# (cp падал с cannot stat, опыт 2026-10-16); test -f || exit 0
mirrors_hook = open(mirrors_hook_path).read()
if 'test -f' in mirrors_hook and 'exit 0' in mirrors_hook:
    ok('зеркала: хук с test -f || exit 0 (безопасен в цели)')
else:
    fail('зеркала: хук без test -f — при установке cp упадёт с cannot stat')

# 18. Автозапуск: AmneziaVPN, CopyQ и Flameshot доставлены в
# /etc/xdg/autostart/ (решение 2026-10-16, 2026-10-17). Sticky Notes
# включён иначе — ключом org.x.sticky autostart (проверка 30): пакет
# ставит свой autostart-файл с флагом --autostart, файл оживляет
# ключ. emote отключён хуком (проверка 19)
autostart = [c for c in cmds if '/etc/xdg/autostart/' in c]
names = set()
for c in autostart:
    m = re.search(r"/etc/xdg/autostart/([A-Za-z0-9._-]+\.desktop)", c)
    if m:
        names.add(m.group(1))
need_autostart = {'AmneziaVPN.desktop', 'copyq.desktop'}
missing = need_autostart - names
if not missing:
    ok(f'автозапуск: AmneziaVPN/copyq в /etc/xdg/autostart (всего {len(names)} файлов)')
else:
    fail(f'автозапуск: не хватает {sorted(missing)}, найдено {sorted(names)}')
# Flameshot в системном автозапуске НЕТ по решению 2026-10-19: его
# галка «Запускать в фоне при старте» видит только собственный
# ~/.config/autostart/Flameshot.desktop (с большой буквы), чужой
# системный файл давал запуск при снятой галке
if 'flameshot.desktop' not in names:
    ok('автозапуск: flameshot НЕ в /etc/xdg/autostart (собственный механизм)')
else:
    fail('автозапуск: flameshot остался в системном автозапуске — убрать')

# 19. emote: автозапуск отключён хуком (решение 2026-10-17: пакет AUR
# при установке/обновлении кладёт свой autostart-файл, окно при входе
# лишнее). Хук доставляется custom_commands в
# /etc/pacman.d/hooks/wdistr-emote.hook; проверяем и саму доставку, и
# содержимое (Hidden=true, Trigger на пакет emote) — payload base64
hook_cmds = [c for c in cmds if 'wdistr-emote.hook' in c]
if not hook_cmds:
    fail('emote: хук wdistr-emote.hook не доставляется в цель')
else:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)'", hook_cmds[0])
    if not m:
        fail('emote: команда доставки хука без base64-payload')
    else:
        hook_text = base64.b64decode(m.group(1)).decode()
        if 'Hidden=true' in hook_text and 'Target = emote' in hook_text:
            ok('emote: хук отключения автозапуска доставляется (Hidden=true)')
        else:
            fail('emote: хук без Hidden=true или без Target = emote')

# 20. Своп в first-boot (решение 2026-10-17): Rust-сборки AUR упираются
# в потолок памяти (OOM на librepcb с 8 ГБ, на vectorcraft с 16 ГБ) —
# шаг создаёт /swapfile 8G→4G→пропуск, NOCOW для btrfs, fstab.
# На машинах с памятью больше 64 ГиБ своп пропускается (2026-10-17):
# потолок не пробивается, файл 8 ГиБ не нужен
swap_ok = ('chattr +C /swapfile' in fb_payload
           and '/swapfile none swap' in fb_payload
           and '67108864' in fb_payload)
if swap_ok:
    ok('first-boot: своп с фолбэком, NOCOW и пропуском при памяти >64 ГиБ')
else:
    fail('first-boot: нет шага свопа или условия по памяти (>64 ГиБ)')

# 21. VirtualBox: обход апстрим-бага #397 (сегфолт при пробуждении
# экрана хоста) — переменная в /etc/environment через custom_commands
# (решение 2026-10-17)
if any('VBOX_DESKTOPWATCHDOGPOLICY_SYNTHTEST=' in c and '/etc/environment' in c
       for c in cmds):
    ok('virtualbox: обход бага #397 — переменная доставляется в /etc/environment')
else:
    fail('virtualbox: нет строки VBOX_DESKTOPWATCHDOGPOLICY_SYNTHTEST в /etc/environment')

# 22. Иконки игр Steam (Steam - Иконка игры на панели Cinnamon.md): у
# каждого steam_app_<appid>.desktop в /usr/share/applications должна быть
# парная иконка в hicolor — иначе панель откатывается к иконке Steam
icon_cmds = [c for c in cmds if '/usr/share/icons/hicolor/' in c and 'steam_app' in c]
icon_ids = set(re.findall(r'steam_app_(\d+)\.png', ' '.join(icon_cmds)))
desk_ids = set(re.findall(r'steam_app_(\d+)\.desktop', ' '.join(cmds)))
missing = desk_ids - icon_ids
if desk_ids and not missing:
    ok(f'игры Steam: {len(desk_ids)} .desktop, у всех есть иконка в hicolor')
else:
    fail(f'игры Steam: иконки не хватает для appid: {sorted(missing) or "нет desktop-файлов"}')

# 24. Ghostty: .desktop пакета приведён к --gtk-single-instance=false
# (решение 2026-10-17). В настройках Cinnamon терминал сверяет dconf-ключ
# exec со строкой Exec .desktop (cs_default.py) — штатный =true не давал
# ghostty отмечаться в списке, хотя работал. Хук на пакет + немедленный
# sed в custom_commands (пакет уже установлен archinstall'ом до
# custom_commands). Проверяем обе стороны и содержимое хука
ghostty_hook = open(ghostty_hook_path).read()
if 'Target = ghostty' in ghostty_hook and '--gtk-single-instance=false' in ghostty_hook:
    ok('ghostty: хук на пакет приводит .desktop к --gtk-single-instance=false')
else:
    fail('ghostty: хук без Target = ghostty или без замены флага')
if any("com.mitchellh.ghostty.desktop" in c and '--gtk-single-instance=false' in c
       for c in cmds):
    ok('ghostty: немедленный sed .desktop в custom_commands')
else:
    fail('ghostty: нет немедленного sed .desktop в custom_commands')

# 25. Конфиг Ghostty в домашней папке первого пользователя (решение
# 2026-10-17): ghostty читает ТОЛЬКО ~/.config/ghostty/config —
# XDG_CONFIG_DIRS (/etc/xdg) он игнорирует (опыт 2026-10-17:
# системный файл доехал в цель, но +show-config его не видел,
# конфиг оставался пустым). Рамка server, темы, хоткеи
gh_cfg = [c for c in cmds if '/home/$U/.config/ghostty/config' in c]
gh_payload = ''
if gh_cfg:
    # В команде посева несколько echo-payload — ищем тот, что
    # декодируется в конфиг ghostty (по ключевой строке)
    for m in re.finditer(r"echo '([A-Za-z0-9+/=]+)'", gh_cfg[0]):
        decoded = base64.b64decode(m.group(1)).decode()
        if 'window-decoration' in decoded:
            gh_payload = decoded
            break
if 'window-decoration = server' in gh_payload and 'theme = Andromeda' in gh_payload:
    ok('ghostty: конфиг в ~/.config/ghostty/config первого пользователя')
else:
    fail('ghostty: конфиг не доставлен в домашнюю папку или неполон')

# 26. Системная рамка окна у craft-приложений (решение 2026-10-17) и
# масштаб колесом мыши в photocraft (решение 2026-10-18): photocraft/
# vectorcraft по умолчанию рисуют свою (CSD) — минимальные пользовательские
# конфиги пишутся до установки пакетов (она в first-boot), guard от
# затирания при повторе
craft_ok = ('"interface":{"systemTitleBar":true}' in ' '.join(cmds)
            and '"engine_prefs":{"systemTitleBar":true}' in ' '.join(cmds))
if craft_ok:
    ok('craft: photocraft/vectorcraft — systemTitleBar=true в конфигах')
else:
    fail('craft: нет минимальных конфигов systemTitleBar=true')
if '"general":{"zoomWithScrollWheel":true}' in ' '.join(cmds):
    ok('photocraft: масштаб колесом мыши включён (zoomWithScrollWheel)')
else:
    fail('photocraft: нет zoomWithScrollWheel=true в конфиге')

# 27. Группировка окон на панели отменена (решение 2026-10-17): ключ
# group-apps=false в JSON-патче applet'а (cinnamon-defaults) И посев
# готового 2.json при установке — applet не перечитывает JSON на лету,
# и без посева первая сессия после установки оставалась сгруппированной
# (опыт 2026-10-17)
if "d['group-apps']['value'] = False" in cd_payload:
    ok('панель: группировка окон отменена (group-apps=false) в форсе')
else:
    fail('панель: нет group-apps=False в cinnamon-defaults')
# Instance меню :5 + посев 5.json (опыт 2026-10-18, установки
# user2/user3/user4): «Reloading applet» настройки не перечитывает,
# перенос между зонами не пересоздаёт — надёжное пересоздание даёт
# только новый instance id с готовым файлом JSON
if ('menu@cinnamon.org:5' in cd_payload
        and 'menu@cinnamon.org/5.json' in cd_payload):
    ok('панель: меню instance :5 с посевом 5.json в cinnamon-defaults')
else:
    fail('панель: нет instance :5/посева 5.json в cinnamon-defaults')
gwl_seed = [c for c in cmds
            if 'grouped-window-list@cinnamon.org/2.json' in c]
# В команде несколько echo-payload (ghostty + этот JSON) — ищем тот,
# что декодируется в JSON с group-apps
gwl_payload = ''
if gwl_seed:
    for m in re.finditer(r"echo '([A-Za-z0-9+/=]+)'", gwl_seed[0]):
        try:
            text = base64.b64decode(m.group(1)).decode()
        except Exception:
            continue
        if '"group-apps"' in text:
            gwl_payload = text
            break
if '"group-apps"' in gwl_payload and '"value": false' in gwl_payload:
    ok('панель: посев 2.json с group-apps=false в домашней папке')
else:
    fail('панель: посева 2.json с group-apps=false нет в custom_commands')
# Посев 13.json calendar — тот же паттерн (опыт 2026-10-18: формат
# даты не применялся в первую сессию, applet создавал файл с дефолтами
# после патча cinnamon-defaults)
cal_seed = [c for c in cmds if 'calendar@cinnamon.org/13.json' in c]
cal_payload = ''
if cal_seed:
    for m in re.finditer(r"echo '([A-Za-z0-9+/=]+)'", cal_seed[0]):
        try:
            text = base64.b64decode(m.group(1)).decode()
        except Exception:
            continue
        if 'use-custom-format' in text:
            cal_payload = text
            break
if '"value": true' in cal_payload and '%a, %e %b' in cal_payload:
    ok('панель: посев 13.json календаря с кастомным форматом даты')
else:
    fail('панель: посева 13.json календаря нет в custom_commands')

# 28. Перетаскивание окон — Win, не Alt (решение 2026-10-17): ключ в
# системном dconf-дефолте и в форсе первого входа (паттерн тем/шрифтов)
wm_sys = re.search(
    r"^\s*mouse-button-modifier='<Super>'\s*$", dc_payload, re.M)
wm_force = re.search(
    r"^\s*gsettings set org\.cinnamon\.desktop\.wm\.preferences mouse-button-modifier '<Super>'\s*$",
    cd_payload, re.M)
if wm_sys and wm_force:
    ok('окна: перетаскивание Win (<Super>) в системном дефолте и форсе')
else:
    fail(f'окна: системный дефолт = {bool(wm_sys)}, форс = {bool(wm_force)}')

# 29. Значки на кнопках окон — выключены (решение 2026-10-17): ключ
# xsettings-схемы в обоих местах (паттерн тем/шрифтов)
icons_sys = re.search(
    r"^\s*buttons-have-icons=false\s*$", dc_payload, re.M)
icons_force = re.search(
    r"^\s*gsettings set org\.cinnamon\.settings-daemon\.plugins\.xsettings buttons-have-icons false\s*$",
    cd_payload, re.M)
if icons_sys and icons_force:
    ok('окна: значки на кнопках выключены в системном дефолте и форсе')
else:
    fail(f'окна: системный дефолт = {bool(icons_sys)}, форс = {bool(icons_force)}')

# 30. Sticky Notes: автозапуск через ключ org.x.sticky autostart
# (решение 2026-10-17). Пакет ставит свой autostart-файл с флагом
# --autostart: программа при старте сверяет ключ и выходит, если
# false (дефолт схемы) — ключ в системном dconf-дефолте оживляет
# штатный файл. Дубль в форсе не нужен: схема приложенная, Cinnamon
# её не перебивает
sticky_key = re.search(
    r"^\s*\[org/x/sticky\]\s*$", dc_payload, re.M)
sticky_val = re.search(
    r"^\s*autostart=true\s*$", dc_payload, re.M)
if sticky_key and sticky_val:
    ok('sticky: ключ org.x.sticky autostart=true в системном дефолте')
else:
    fail(f'sticky: ключ = {bool(sticky_key)}, autostart=true = {bool(sticky_val)}')

# 31. setup-continue при провале archinstall печатает ГОТОВУЮ команду
# продолжения с параметрами пользователя (запрос 2026-10-17: «повторите
# с теми же аргументами» путало — не было видно, что повторять)
if ('Попробуйте продолжить командой' in setup
        and 'setup-continue $1 $2 $3' in setup):
    ok('setup-continue: при провале archinstall печатается готовая команда')
else:
    fail('setup-continue: нет готовой команды продолжения в сообщении об ошибке')

# 32. Flameshot: системный дефолт /etc/xdg/flameshot/flameshot.ini —
# устаревший X11-снимок, захват активного монитора (запрос 2026-10-17)
# и автозапуск (решение 2026-10-19: startupLaunch=true + посев
# ~/.config/autostart/Flameshot.desktop первого пользователя — галка
# «Запускать в фоне при старте» включена и отражает реальность).
# QSettings в UserScope падает к системному скоупу, личный файл
# пользователя дефолт перекрывает
fh = [c for c in cmds if '/etc/xdg/flameshot/flameshot.ini' in c]
fh_payload = ''
if fh:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)'", fh[0])
    if m:
        fh_payload = base64.b64decode(m.group(1)).decode()
if ('useX11LegacyScreenshot=true' in fh_payload
        and 'captureActiveMonitor=true' in fh_payload
        and 'startupLaunch=true' in fh_payload
        and 'showDesktopNotification=false' in fh_payload
        and 'showAbortNotification=false' in fh_payload
        and 'showStartupLaunchMessage=false' in fh_payload):
    ok('flameshot: системный дефолт — X11-снимок, активный монитор, startupLaunch, уведомления off')
else:
    fail('flameshot: нет /etc/xdg/flameshot/flameshot.ini или ключей')
fh_ast = [c for c in cmds if '/home/$U/.config/autostart/Flameshot.desktop' in c]
fh_ast_payload = ''
if fh_ast:
    for m in re.finditer(r"echo '([A-Za-z0-9+/=]+)'", fh_ast[0]):
        decoded = base64.b64decode(m.group(1)).decode()
        if 'Flameshot' in decoded or 'flameshot' in decoded:
            fh_ast_payload = decoded
            break
if ('Exec=flameshot' in fh_ast_payload
        and 'X-GNOME-Autostart-enabled=true' in fh_ast_payload):
    ok('flameshot: посев ~/.config/autostart/Flameshot.desktop первого пользователя')
else:
    fail('flameshot: нет посева пользовательского автозапуска Flameshot.desktop')

# 33. Audacity: тема тёмная (решение 2026-10-18). Панели Audacity
# рисуются собственной системой тем classic/light/dark — GTK/dconf
# приложение не читает, без ключа Theme действует светлый classic
# (опыт установки 2026-10-18). Посев минимального audacity.cfg в
# ~/.config первого пользователя (паттерн ghostty), guard test -f
aud_cfg = [c for c in cmds if '/home/$U/.config/audacity/audacity.cfg' in c]
aud_payload = ''
if aud_cfg:
    # В команде посева несколько echo-payload (ghostty + audacity +
    # JSON applet'ов) — ищем тот, что декодируется в audacity.cfg
    for m in re.finditer(r"echo '([A-Za-z0-9+/=]+)'", aud_cfg[0]):
        decoded = base64.b64decode(m.group(1)).decode()
        if 'Theme=' in decoded:
            aud_payload = decoded
            break
if '[GUI]' in aud_payload and 'Theme=dark' in aud_payload:
    ok('audacity: посев audacity.cfg с Theme=dark в домашнюю папку')
else:
    fail('audacity: нет посева audacity.cfg или ключа Theme=dark')

# 34. Меню Пуск — квадратное, скроллбары квадратные (решение
# 2026-10-18). cinnamon.css — файл пакета, сток затирает правки при
# обновлениях: хук на пакет cinnamon добивает блок, немедленная
# команда в custom_commands чинит цель сразу (пакет установлен до
# custom_commands, хук при pacstrap не сработал — источник в цели
# ещё не доставлен, паттерн gai). Три стороны: хук, источник, команда
# На старых ISO файлов ещё нет — os.path.exists, не open (иначе
# traceback вместо FAIL)
cin_hook = open(cinnamon_hook_path).read() if os.path.exists(cinnamon_hook_path) else ''
cin_css = open(cinnamon_css_path).read() if os.path.exists(cinnamon_css_path) else ''
if 'Target = cinnamon' in cin_hook and 'wdistr-appmenu' in cin_hook:
    ok('меню: хук на пакет cinnamon дописывает wdistr-appmenu')
else:
    fail('меню: хук без Target = cinnamon или без wdistr-appmenu')
if 'wdistr-appmenu' in cin_css and 'border-color: #999999' in cin_css:
    ok('меню: источник cinnamon-appmenu.css в /usr/local/share/wdistr/')
else:
    fail('меню: нет cinnamon-appmenu.css или нет рамки #999999')
if any('wdistr-appmenu' in c and 'cinnamon-appmenu.css' in c
       and '>> /usr/share/cinnamon/theme/cinnamon.css' in c
       for c in cmds):
    ok('меню: немедленное дописывание блока в custom_commands')
else:
    fail('меню: нет немедленного append блока в custom_commands')

# 35. Session: автообновление отключено (решение 2026-10-18) — дистрибутив
# обновляется своими средствами (та же pacman -Syu по таймеру), приложение
# само себя не тянет. Посев минимального config.json в ~/.config первого
# пользователя (паттерн ghostty), guard test -f
ses_cfg = [c for c in cmds if '/home/$U/.config/Session/config.json' in c]
ses_payload = ''
if ses_cfg:
    for m in re.finditer(r"echo '([A-Za-z0-9+/=]+)'", ses_cfg[0]):
        decoded = base64.b64decode(m.group(1)).decode()
        if 'autoUpdate' in decoded:
            ses_payload = decoded
            break
if '"autoUpdate": false' in ses_payload:
    ok('session: посев config.json с autoUpdate=false в домашнюю папку')
else:
    fail('session: нет посева config.json или ключа autoUpdate=false')

# 36. VSCodium: системная рамка окна (решение 2026-10-18) — titleBarStyle
# native, своя кастомная панель не рисуется. Посев settings.json в
# ~/.config/VSCodium/User первого пользователя, guard test -f
cod_cfg = [c for c in cmds if '/home/$U/.config/VSCodium/User/settings.json' in c]
cod_payload = ''
if cod_cfg:
    for m in re.finditer(r"echo '([A-Za-z0-9+/=]+)'", cod_cfg[0]):
        decoded = base64.b64decode(m.group(1)).decode()
        if 'titleBarStyle' in decoded:
            cod_payload = decoded
            break
if '"window.titleBarStyle": "native"' in cod_payload:
    ok('codium: посев settings.json с системной рамкой (titleBarStyle native)')
else:
    fail('codium: нет посева settings.json или ключа titleBarStyle native')

# 37. Java в составе (запрос 2026-10-19): дефолтная тулчейн-версия
# (jdk-openjdk) и LTS 25 (jdk25-openjdk) — обе из extra, в packages[];
# github-cli (gh) — CLI GitHub для релизов (запрос 2026-10-19)
if 'jdk-openjdk' in utils and 'jdk25-openjdk' in utils:
    ok('состав: java — jdk-openjdk (дефолт) и jdk25-openjdk (LTS)')
else:
    fail('состав: в packages[] нет jdk-openjdk и/или jdk25-openjdk')
if 'github-cli' in utils:
    ok('состав: github-cli (gh) в packages[]')
else:
    fail('состав: в packages[] нет github-cli')

# 38. Меню: иконки (пожелание 2026-10-20). Символьные иконки категорий
# отключены и размер боковой панели (32 px) — всегда; размеры иконок
# категорий (32) и приложений (48) — только на экранах выше 1500 px.
# Ключи в JSON-патче cinnamon-defaults (applet-JSON, не dconf)
menu_icon_keys = [
    "d['symbolic-category-icons']['value'] = False",
    "d['sidebar-icon-size']['value'] = 32",
    "d['category-icon-size']['value'] = 32",
    "d['application-icon-size']['value'] = 48",
]
missing_keys = [k for k in menu_icon_keys if k not in cd_payload]
if not missing_keys:
    ok('меню: символьные иконки откл, боковая панель 32, категории/приложения 32/48 (>1500)')
else:
    fail(f'меню: в cinnamon-defaults нет ключей: {missing_keys}')

# 39. Подсказки панели и превью окон — квадрат, рамка 1px #999999
# (решение 2026-10-21). Тот же cinnamon-appmenu.css (проверка 34),
# второй блок с маркером wdistr-tooltip — в источнике из образа
if 'wdistr-tooltip' in cin_css and '#Tooltip {' in cin_css \
        and '.grouped-window-list-thumbnail-menu {' in cin_css \
        and 'border: 1px solid #999999' in cin_css:
    ok('подсказки: блок wdistr-tooltip (#Tooltip, превью) в источнике CSS')
else:
    fail('подсказки: в cinnamon-appmenu.css нет блока wdistr-tooltip')

# 40. Vulkan-драйверы AMD (2026-10-21): vulkan-radeon — RADV-ICD для
# Godot/Vulkan-приложений (без него err != VK_SUCCESS, ERR_CANT_CREATE);
# lib32-vulkan-radeon — 32-бит для Steam/Proton из multilib
if 'vulkan-radeon' in utils and 'lib32-vulkan-radeon' in utils:
    ok('состав: vulkan-radeon и lib32-vulkan-radeon (Vulkan AMD) в packages[]')
else:
    fail(f'состав: в packages[] нет vulkan-radeon и/или lib32-vulkan-radeon')

# 41. Drawio: автообновлящик отключён (пожелание 2026-10-23) — ключ
# dontCheckUpdates electron-store, посев ~/.config/draw.io/config.json
# первого пользователя (паттерн Session, guard test -f); сам пакет
# поставляет mime-файл для .drawio — ассоциация проверена в №10
dwr_cfg = [c for c in cmds if '/home/$U/.config/draw.io/config.json' in c]
if dwr_cfg and '"dontCheckUpdates": true' in dwr_cfg[0]:
    ok('drawio: посев config.json с dontCheckUpdates=true в домашнюю папку')
else:
    fail(f'drawio: команд с посевом {len(dwr_cfg)}, ключ dontCheckUpdates=true '
         f'{"есть" if dwr_cfg and "dontCheckUpdates" in dwr_cfg[0] else "отсутствует"}')

# 42. Xephyr — вложенный X-сервер (пожелание 2026-10-23): тесты
# приложений в изолированном дисплее; пакет extra, в packages[]
if 'xorg-server-xephyr' in utils:
    ok('состав: xorg-server-xephyr (вложенный X-сервер) в packages[]')
else:
    fail('состав: в packages[] нет xorg-server-xephyr')

# 43. Nemo, компактный вид: исходный масштаб 150% (пожелание 2026-10-23)
# — default-zoom-level large ('large' = 150%: уровни enum smallest..
# largest отображаются процентами 33/50/66/100/150/200/400). Строка
# обязана лежать ВНУТРИ блока if >1500 px (отступ 4 пробела, как у панели
# и масштаба текста) — иначе ключ применится и на маленьких экранах,
# где дефолт схемы 'standard' (100%) не трогаем
zoom_line = 'gsettings set org.nemo.compact-view default-zoom-level large'
zi = cd_payload.find(zoom_line)
zoom_ok = False
if zi != -1:
    zoom_ok = cd_payload.startswith('    ', cd_payload.rfind('\n', 0, zi) + 1)
if zoom_ok:
    ok('nemo: компактный вид — исходный масштаб 150% (large) под условие >1500')
else:
    fail('nemo: нет default-zoom-level large в блоке if >1500 (cinnamon-defaults)')

# 44. Вид папок по умолчанию — компактный (пожелание 2026-10-23): ключ
# default-folder-viewer в системном dconf-дефолте и в форсе первого
# входа (паттерн тем/шрифтов); дефолт схемы Nemo — icon-view, без
# записи в обоих местах компактный вид не включился бы
fv_sys = re.search(
    r"^\s*default-folder-viewer='compact-view'\s*$", dc_payload, re.M)
fv_force = re.search(
    r"^\s*gsettings set org\.nemo\.preferences default-folder-viewer 'compact-view'\s*$",
    cd_payload, re.M)
if fv_sys and fv_force:
    ok('nemo: компактный вид по умолчанию в системном дефолте и форсе')
else:
    fail(f'nemo: вид по умолчанию — системный дефолт = {bool(fv_sys)}, форс = {bool(fv_force)}')

# 45. evtest и xarchiver в составе (пожелание 2026-10-26; архиватор
# заменён 2026-12-08): evtest — просмотр событий ввода, читает
# /dev/input/event* (нужна группа input, проверка 47); xarchiver —
# штатный архиватор дистрибутива вместо file-roller: ZIP у него идёт
# через unzip, который правильно читает кириллицу cp866, а пункты
# контекстного меню Nemo дают свои действия (проверка 57)
missing = [p for p in ('evtest', 'xarchiver') if p not in utils]
if not missing:
    ok('состав: evtest и xarchiver в packages[]')
else:
    fail(f'состав: в packages[] нет: {missing}')

# 46. steamcmd: обёртка в ~/bin первого пользователя (пожелание
# 2026-10-26). Симлинк не работает — steamcmd.sh ищет STEAMROOT
# через dirname "$0"; обёртка cd'ит в каталог flatpak-Steam и
# exec'ит оттуда. Проверка на машине: steamcmd +quit (rc=0)
sc = [c for c in cmds if '/home/$U/bin/steamcmd' in c]
sc_payload = ''
if sc:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)'", sc[0])
    if m:
        sc_payload = base64.b64decode(m.group(1)).decode()
if (len(sc) == 1 and 'chmod 755' in sc[0]
        and 'cd ~/.var/app/com.valvesoftware.Steam' in sc_payload
        and 'exec ./steamcmd.sh' in sc_payload):
    ok('steamcmd: обёртка в ~/bin первого пользователя (cd + exec, 755)')
else:
    fail(f'steamcmd: команд {len(sc)}, chmod 755 = {"chmod 755" in (sc[0] if sc else "")}, '
         f'cd/exec в файле = {"cd ~/.var" in sc_payload and "exec ./steamcmd.sh" in sc_payload}')

# 47. Группа input у первого пользователя (пожелание 2026-10-26):
# evtest без неё не читает /dev/input/event*; та же схема с getent,
# что у docker (поле groups в archinstall-creds не назначает)
if any('usermod -aG input' in c for c in cmds):
    ok('ввод: usermod -aG input первого пользователя в custom_commands')
else:
    fail('ввод: нет usermod -aG input в custom_commands')

# 48. Игры со своим WM_CLASS: StartupWMClass = фактический class-части
# WM_CLASS окна (опыт 2026-10-26). Steam-конвенция steam_app_<appid>
# выполняется не всегда: у Java-игры PZ класс собственный ("Project
# Zomboid"), у Godot-игр class — имя игры (instance — имя движка),
# у нативной Linux-версии Terraria — имя исполняемого файла. При
# несовпадении панель приписывает окно Steam и рисует второй значок
# Steam вместо иконки игры (Steam - Иконка игры на панели Cinnamon.md).
# Имя файла и Icon= остаются steam_app_<appid> — связь с иконкой hicolor.
wmclass_games = {
    'steam_app_105600.desktop': 'Terraria.bin.x86_64',
    'steam_app_108600.desktop': 'Project Zomboid',
    'steam_app_4602430.desktop': 'Out of the Ashes',
    'steam_app_863330.desktop': 'RPG in a Box (Demo Version)',
}
for desk_name, wm_class in wmclass_games.items():
    g = [c for c in cmds if desk_name in c]
    payload = ''
    if g:
        m = re.search(r"echo '([A-Za-z0-9+/=]+)'", g[0])
        if m:
            payload = base64.b64decode(m.group(1)).decode()
    if g and f'StartupWMClass={wm_class}' in payload:
        ok(f'{wm_class}: StartupWMClass = фактический WM_CLASS окна')
    else:
        fail(f'{wm_class}: команд {len(g)}, '
             f'StartupWMClass={wm_class} = {f"StartupWMClass={wm_class}" in payload}')

# 49. faillock: мягкая блокировка sudo (2026-10-30) — агент opencode
# делал несколько неудачных попыток sudo подряд и упирался в стоковую
# блокировку (deny=3). Доставка /etc/security/faillock.conf с нашими
# значениями; файл в backup-массиве pam, хук не нужен
fl_cfg = [c for c in cmds if '/etc/security/faillock.conf' in c]
fl_payload = ''
if fl_cfg:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)'", fl_cfg[0])
    if m:
        fl_payload = base64.b64decode(m.group(1)).decode()
if ('deny = 10' in fl_payload
        and 'fail_interval = 300' in fl_payload
        and 'unlock_time = 300' in fl_payload):
    ok('faillock: доставка faillock.conf (deny=10, fail_interval=300, unlock_time=300)')
else:
    fail(f'faillock: команд с faillock.conf {len(fl_cfg)}, '
         f'значения = {("deny = 10" in fl_payload, "fail_interval = 300" in fl_payload, "unlock_time = 300" in fl_payload)}')

# 50. Flatpak-список first-boot: keet (io.keet.Keet) — решение 2026-11-02,
# в AUR только AppImage с отставшей версией, на Flathub официальная
# сборка. Список уходит в образ той же base64-командой, что и AUR
# (проверка 12), fb_payload уже разобран там.
m = re.search(r'FLATPAK_APPS="\n(.*?)\n"', fb_payload, re.S)
fp_list = m.group(1).split() if m else []
missing = [p for p in ('com.valvesoftware.Steam', 'com.ktechpit.whatsie',
                       'net.xmind.XMind', 'org.dash.dash-core',
                       'io.keet.Keet')
           if p not in fp_list]
if not missing and len(fp_list) >= 5:
    ok(f'first-boot: flatpak-список — {len(fp_list)} позиций, steam/whatsie/xmind/dash/keet входят')
else:
    fail(f'first-boot: flatpak-список {len(fp_list)}, не хватает: {missing or "—"}')

# 52. Рецепт opencode в ~/bin первого пользователя (2026-12-04): одна
# линейка v2 — скрипт сборки и патчи, без обёртки. С 2026-12-30 (v2.7.0)
# патчи — именованные серии opencode-patch-<версия>-<номер>.patch; скрипт
# обязан искать серии по маске ~/bin/opencode-patch-*.patch и брать старшую
# не выше собираемого тега (без подходящей — выходить с ошибкой), доставка
# кладёт семь файлов текущей серии 2.7.0. Шаблон доставки бинарника в
# setup-continue — покрывать симлинк opencode вместе с opencode-<версия>.
oc_cmd = [c for c in cmds if '/home/$U/bin/opencode.fish' in c]
oc_files = {}
if len(oc_cmd) == 1:
    for b64, dst in re.findall(r"echo '([A-Za-z0-9+/=\n]+)' \| base64 -d > ([^ &]+)", oc_cmd[0]):
        oc_files[dst.rsplit('/', 1)[-1]] = base64.b64decode(b64)
need = ['opencode.fish', 'opencode-peaks.ts'] + [
    f'opencode-patch-2.7.0-{n}.patch' for n in range(1, 8)]
missing_oc = [n for n in need if n not in oc_files]
recipe = oc_files.get('opencode.fish', b'')
patches_glob = b'~/bin/opencode-patch-*.patch' in recipe
patches_series = 'Нет патчей для версии'.encode() in recipe
no_wrapper = b'opencode2' not in recipe
bin_glob = '/usr/local/bin/opencode*' in setup
if not missing_oc and patches_glob and patches_series and no_wrapper and bin_glob:
    ok(f'opencode: в ~/bin {len(oc_files)} файлов (рецепт, 7 патчей серии 2.7.0, '
       f'opencode-peaks.ts), рецепт берёт серии opencode-patch-*.patch, '
       f'обёртки нет, setup-continue копирует /usr/local/bin/opencode*')
else:
    fail(f'opencode: файлов {len(oc_files)}, не хватает {missing_oc or "—"}, '
         f'маска серий = {patches_glob}, отказ без серии = {patches_series}, '
         f'обёртка отсутствует = {no_wrapper}, шаблон копирования = {bin_glob}')

# 53. Звук: rtkit в составе, Realtime-портал выключен у клиентов
# (решение 2026-12-02, второй заход). rtkit 0.14 невиновен: свойства
# Realtime-портала отдают нулями фронтенд xdg-desktop-portal 1.22 с
# бэкендами xapp/gtk (интерфейс публикуется, а не реализуется),
# PipeWire предпочитает портал rtkit'у и ставит клиентскому процессу
# RLIMIT_RTTIME=0 — ядро убивает RT-поток SIGKILL (mpv: код 137
# через ~1 с). Проверяем три части: пакет, служба, клиентский конфиг
# с выключенным порталом.
rtkit_in_pkg = 'rtkit' in cfg.get('packages', [])
rtkit_svc = 'rtkit-daemon' in services
pw_cfg = [c for c in cmds if '/etc/pipewire/client.conf.d/10-rt-no-portal.conf' in c]
pw_payload = ''
if pw_cfg:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)'", pw_cfg[0])
    if m:
        pw_payload = base64.b64decode(m.group(1)).decode()
pw_off = 'rtportal.enabled = false' in pw_payload
if rtkit_in_pkg and rtkit_svc and pw_off:
    ok('звук: rtkit в packages[] и services[], у клиентов PipeWire выключен Realtime-портал')
else:
    fail(f'звук: rtkit в packages[] = {rtkit_in_pkg}, rtkit-daemon в services[] = {rtkit_svc}, '
         f'rtportal.enabled = false в конфиге клиента = {pw_off}')

# 54. Одна линейка opencode (решение 2026-12-04): в образе только
# сборка 2.x и симлинк opencode, без бинарника v1 и без обёртки v2.
# Проверка ловит возврат старых файлов при обновлении профиля.
oc_names = set()
for line in listing:
    m = re.search(r'usr/local/bin/(opencode[^\s>]*)', line)
    if m:
        oc_names.add(m.group(1))
oc_bins = sorted(n for n in oc_names if re.fullmatch(r'opencode-\d+\.\d+\.\d+', n))
legacy = sorted(n for n in oc_names if n.startswith('opencode2') or n.startswith('opencode-1.'))
if target in oc_names and len(oc_bins) == 1 and oc_bins[0] == target and not legacy:
    ok(f'opencode: одна линейка — {target} и симлинк opencode, без v1 и обёртки')
else:
    fail(f'opencode: бинарники {oc_bins or "—"}, симлинк {target or "—"}, '
         f'старые файлы: {legacy or "нет"}')

# 55. AUR: pragtical ставится исходным пакетом от разработчика, а не
# -bin (опыт 2026-12-06). У pragtical-bin 3.16.0 неверный b2sum
# desktop-файла: суммы архива и логотипа для 3.16.0 пересчитали, а
# dev.pragtical.Pragtical.desktop оставили от 3.15.0 — в нём появилась
# строка StartupNotify=true (коммит апстрима 01b54a73), сборка падает
# на проверке целостности; запись в AUR не правилась с 2026-11-25,
# флаг «устарел» не выставлен. Проверка ловит возврат -bin при правках
# списка.
pg_src = 'pragtical' in aur_list
pg_bin = 'pragtical-bin' in aur_list
if pg_src and not pg_bin:
    ok('AUR: pragtical — исходный пакет от разработчика, pragtical-bin в списке нет')
else:
    fail(f'AUR: pragtical в списке = {pg_src}, pragtical-bin в списке = {pg_bin}')

# 56. Архиваторы в составе (опыт 2026-12-08). Кириллица в
# Windows-архивах: имена лежат в cp866 без флага UTF-8, и конвертировать
# их умеет только unzip — при локали ru_RU.UTF-8 он берёт OEM-страницу
# из локали, принудительно — `-O cp866` / `-O cp1251`. Остальные пути
# ломаются: file-roller для ZIP уходит в 7z (так решает его код: при
# наличии 7z бэкенд libarchive уступает, а 7z при распаковке пишет
# сырые байты), PeaZip на Linux тоже отдаёт распаковку в 7z и передаёт
# свою настройку кодировки через -mcp, который при распаковке не
# действует. Проверка держит в составе сами пакеты: без unzip не
# работает ни CLI, ни GUI на его бэкенде (xarchiver, engrampa).
arch_tools = ('zip', 'unzip', 'unrar', 'cabextract')
missing_arch = [p for p in arch_tools if p not in utils]
if not missing_arch:
    ok('архиваторы: zip, unzip, unrar, cabextract в packages[]')
else:
    fail(f'архиваторы: в packages[] нет: {missing_arch}')

# 57. Контекстное меню Nemo для архивов (решение 2026-12-08): два
# действия в /usr/share/nemo/actions — «Распаковать здесь» (xarchiver
# -x %P %F, распаковка в текущую папку) и «Упаковать в архив…»
# (xarchiver -c %F). Заменяют пункты nemo-fileroller, снятого из
# состава вместе с file-roller. Обе команды доставляются, обе зовут
# xarchiver, file-roller в составе нет — иначе вернётся ломающий
# кириллицу путь через 7z.
na_cmds = [c for c in cmds if '/usr/share/nemo/actions/' in c]
na_files = {}
for c in na_cmds:
    m = re.search(r"> (/usr/share/nemo/actions/[^\s]+)", c)
    p = re.search(r"echo '([A-Za-z0-9+/=]+)' \| base64 -d", c)
    if m and p:
        na_files[m.group(1).rsplit('/', 1)[-1]] = base64.b64decode(p.group(1)).decode('utf-8', 'replace')
extract_ok = any('Exec=xarchiver -x %P %F' in v for v in na_files.values())
# «Упаковать» запускается через sh -c с переходом в текущую папку Nemo:
# диалог создания архива в xarchiver берёт каталог из g_get_current_dir(),
# а Nemo стартует действие с CWD = домашняя папка (опыт 2026-12-08:
# архивы уезжали в ~)
pack_ok = any('sh -c' in v and 'xarchiver -c "$@"' in v and '_ %P %F' in v
              for v in na_files.values())
# Extensions=any обязателен для «Упаковать»: при пустых Extensions и
# Mimetypes Nemo действие не показывает (опыт 2026-12-08)
pack_ext_ok = any('Extensions=any;' in v and 'xarchiver -c "$@"' in v
                  for v in na_files.values())
has_xarchiver = 'xarchiver' in utils
has_roller = 'file-roller' in utils
has_nfr = 'nemo-fileroller' in utils
if (len(na_files) == 2 and extract_ok and pack_ok and pack_ext_ok
        and has_xarchiver and not has_roller and not has_nfr):
    ok('Nemo: действия «Распаковать здесь» и «Упаковать в архив…» через xarchiver, file-roller в составе нет')
else:
    fail(f'Nemo: действий {sorted(na_files)}, распаковка = {extract_ok}, упаковка = {pack_ok}, '
         f'Extensions=any = {pack_ext_ok}, '
         f'в packages[]: xarchiver = {has_xarchiver}, file-roller = {has_roller}, '
         f'nemo-fileroller = {has_nfr}')

# 58. Состав: telegram-desktop из extra в packages[] (решение 2026-12-13) —
# родной бинарный пакет, ставится pacstrap, не AUR-сборка
if 'telegram-desktop' in utils:
    ok('состав: telegram-desktop в packages[]')
else:
    fail('состав: в packages[] нет telegram-desktop')

# 59. Переключатель раскладки keyd: скрипт заменён утилитой (решение
# 2026-12-16). Утилита без лишних процессов (домашний каталог из
# /etc/passwd, setxkbmap и loadkeys напрямую, RT), но X-раскладку
# меняет ПРЕЖНИМ способом — setxkbmap с перестановкой раскладок.
# Вариант с XkbLockGroup отклонён по опыту 2026-12-16: X11-бэкенд
# Muffin (meta-backend-x11-cm.c) на XkbStateNotify откатывает внешнюю
# группу к своему locked_group (запрос — группа держится, пока процесс
# cinnamon остановлен; его же переключение через D-Bus — 4-30+ мс).
# Проверяем: в образе и в доставке бинарник ELF (не shell-скрипт),
# а xorg-конфиг 99-wdistr-keyboard.conf в доставку не вернулся.
ktl_cmds = [c for c in cmds if '/usr/local/bin/keyd-toggle-layout' in c]
xk_cmds = [c for c in cmds if '/etc/X11/xorg.conf.d/99-wdistr-keyboard.conf' in c]
ktl_elf_img = False
try:
    with open(ktl_path, 'rb') as fh:
        ktl_elf_img = fh.read(4) == b'\x7fELF'
except OSError:
    pass
ktl_elf_cmd = False
for c in ktl_cmds:
    m = re.search(r"echo '([A-Za-z0-9+/=]+)' \| base64 -d", c)
    if m and base64.b64decode(m.group(1))[:4] == b'\x7fELF':
        ktl_elf_cmd = True
if ktl_elf_img and ktl_elf_cmd and not xk_cmds:
    ok('keyd: переключатель — ELF-утилита (в образе и доставке), без xorg-конфига XkbLockGroup')
else:
    fail(f'keyd: ELF в образе = {ktl_elf_img}, ELF в доставке = {ktl_elf_cmd}, '
         f'лишний xorg-конфиг доставлен = {bool(xk_cmds)}')

# 60. Сборка opencode (обновление 2026-12-19, версия 2.7.0 с 2026-12-31): v2.6.3+ встраивает
# в CLI Rune Web bundle из packages/desktop/target/web — сборкой
# scripts/web.ps1 (PowerShell) с wasm-целью Rust и wasm-bindgen ровно
# версии из Cargo.lock. Зависимости: powershell-bin — в AUR-списке
# первого запуска, rustup и binaryen (wasm-opt) — в packages[];
# рецепт в ~/bin зовёт pwsh scripts/web.ps1 и opencode-peaks.ts.
# wasm-bindgen-cli 0.2.129 ставится `cargo install` вручную (пакет
# wasm-bindgen из extra отстаёт — версия сверяется строго).
build_deps_ok = ('rustup' in utils and 'binaryen' in utils
                 and 'powershell-bin' in aur_list)
recipe = oc_files.get('opencode.fish', b'')
web_ok = b'scripts/web.ps1' in recipe and b'opencode-peaks.ts' in recipe
if build_deps_ok and web_ok:
    ok('opencode: сборка 2.7.0 — rustup/binaryen в packages[], '
       'powershell-bin в AUR-списке, рецепт зовёт web.ps1 и opencode-peaks.ts')
else:
    fail(f'opencode 2.7.0: rustup = {"rustup" in utils}, '
         f'binaryen = {"binaryen" in utils}, '
         f'powershell-bin в AUR = {"powershell-bin" in aur_list}, '
         f'рецепт: web.ps1 = {b"scripts/web.ps1" in recipe}, '
         f'opencode-peaks.ts = {b"opencode-peaks.ts" in recipe}')

# 61. Пульт обновлений wdistr-update (решение 2026-12-18): обёртка
# доставляется в /usr/local/bin с 755; без аргументов показывает
# последние запуски по логам и состояние таймеров, `start` запускает
# юниты цепочкой (timeshift-snapshot → система → AUR → flatpak), `timers
# on|off` включает/выключает три таймера. Очередь flock и повтор при
# сбое (OnFailure) остаются прежними. Таймеры в дистрибутиве остаются;
# отключение — по желанию, в карточке.
upd_cmds = [c for c in cmds if '/usr/local/bin/wdistr-update' in c]
upd_script = ''
upd_mode = False
if upd_cmds:
    upd_mode = 'chmod 755 /usr/local/bin/wdistr-update' in upd_cmds[0]
    for m in re.finditer(r"echo '([A-Za-z0-9+/=]+)'", upd_cmds[0]):
        decoded = base64.b64decode(m.group(1)).decode('utf-8', 'replace')
        if 'last_run' in decoded:
            upd_script = decoded
            break
upd_units = ['wdistr-timeshift-snapshot.service', 'wdistr-sys-update.service',
             'wdistr-aur-update.service', 'wdistr-flatpak-update.service']
upd_missing = [u for u in upd_units if u not in upd_script]
upd_timer_marks = ['systemctl is-enabled', 'systemctl enable --now',
                   'systemctl disable --now', 'wdistr-sys-update.timer']
upd_timer_missing = [m for m in upd_timer_marks if m not in upd_script]
if (len(upd_cmds) == 1 and upd_mode and upd_script
        and not upd_missing and not upd_timer_missing
        and 'systemctl start' in upd_script):
    ok('обновления: wdistr-update доставлен (755) — даты запусков, '
       'таймеры on/off, start зовёт юниты цепочкой')
else:
    fail(f'обновления: команд wdistr-update {len(upd_cmds)}, 755 = {upd_mode}, '
         f'скрипт найден = {bool(upd_script)}, '
         f'нет юнитов: {upd_missing or "—"}, '
         f'нет меток таймеров: {upd_timer_missing or "—"}')

# 62. Локальный кэш unbound перед resolved (решение 2026-12-19):
# AmneziaVPN перезапускает resolved и обнуляет кэш; unbound слушает
# 127.0.0.1:53, форвардит в stub resolved 127.0.0.53:53, отдаёт
# просроченное и сохраняет кэш на диск. Файлы доставляются в цель
# custom_commands, ключи управления генерируются там же в chroot.
def ub_payload(marker_path):
    for c in cmds:
        if marker_path in c:
            m = re.search(r"echo '([A-Za-z0-9+/=]+)' \| base64 -d", c)
            if m:
                return base64.b64decode(m.group(1)).decode('utf-8', 'replace')
    return ''

ub_local = ub_payload('/etc/unbound/conf.d/local.conf')
ub_persist = ub_payload('/etc/systemd/system/unbound.service.d/cache-persist.conf')
ub_resolved = ub_payload('/etc/systemd/resolved.conf.d/10-ignore-foreign-resolv.conf')
ub_nm = ub_payload('/etc/NetworkManager/conf.d/90-unbound-dns.conf')
ub_local_ok = all(x in ub_local for x in (
    'interface: 127.0.0.1', 'forward-addr: 127.0.0.53',
    'serve-expired: yes', 'remote-control:'))
ub_persist_ok = 'dump_cache' in ub_persist and 'load_cache' in ub_persist
ub_resolved_ok = 'DNS=' in ub_resolved
ub_nm_ok = 'dns=none' in ub_nm
ub_include_ok = any('include-toplevel' in c and '/etc/unbound/conf.d/*.conf' in c for c in cmds)
ub_keys_ok = any('unbound-control-setup' in c for c in cmds)
ub_check_ok = any('unbound-checkconf' in c for c in cmds)
if ('unbound' in utils and ub_local_ok and ub_persist_ok and ub_resolved_ok
        and ub_nm_ok and ub_include_ok and ub_keys_ok and ub_check_ok):
    ok('unbound: пакет/служба, local.conf (127.0.0.1 -> 127.0.0.53), дамп кэша, '
       'drop-in resolved/NM, include-toplevel, ключи и unbound-checkconf')
else:
    fail(f'unbound: пакет = {"unbound" in utils}, local.conf = {ub_local_ok}, '
         f'cache-persist = {ub_persist_ok}, resolved DNS= = {ub_resolved_ok}, '
         f'NM dns=none = {ub_nm_ok}, include-toplevel = {ub_include_ok}, '
         f'unbound-control-setup = {ub_keys_ok}, checkconf = {ub_check_ok}')

# 63. Расписание Timeshift по умолчанию (решение 2026-12-22):
# setup-continue генерирует /mnt/etc/timeshift/timeshift.json (UUID
# корня, btrfs, daily 30, @home, без перезаписи), а снимок перед
# обновлением держит не больше 7: Timeshift ondemand-снимки с
# описанием не ротирует — старые удаляет сам скрипт.
ts_cfg_ok = all(x in setup for x in (
    '/mnt/etc/timeshift/timeshift.json',
    '"backup_device_uuid" : "$TS_UUID"',
    '"btrfs_mode" : "true"',
    '"include_btrfs_home_for_backup" : "true"',
    '"schedule_daily" : "true"',
    '"count_daily" : "30"',
    '"do_first_run" : "false"',
    'findmnt -no UUID /mnt',
    'if [ -f "$TS_JSON" ]',
    'mv -f "$TS_JSON.new" "$TS_JSON"'))
ts_snap = ''
for c in cmds:
    if '/usr/local/bin/wdistr-timeshift-snapshot' in c:
        m = re.search(r"echo '([A-Za-z0-9+/=]+)' \| base64 -d", c)
        if m:
            ts_snap = base64.b64decode(m.group(1)).decode('utf-8', 'replace')
            break
ts_snap_ok = all(x in ts_snap for x in (
    'MARKER="wdistr: перед обновлением"', 'KEEP=7',
    'pacman -Q linux', 'COMMENT="$MARKER (ядро $KERNEL)"',
    'timeshift --create --scripted --comments "$COMMENT"',
    'timeshift --list --scripted',
    'timeshift --delete --snapshot "$n" --scripted'))
if ts_cfg_ok and ts_snap_ok:
    ok('Timeshift: конфиг по умолчанию (UUID корня, daily 30, @home, '
       'без перезаписи) + снимки перед обновлением не больше 7, '
       'в описании версия ядра')
else:
    fail(f'Timeshift: конфиг в setup-continue = {ts_cfg_ok}, '
         f'ротация снимков/версия ядра в описании = {ts_snap_ok}')

print()
print(f'  инфо:   custom_commands — {len(cmds)} команд')
print(f'Итог: провалов — {fails}')
sys.exit(1 if fails else 0)
PYEOF
