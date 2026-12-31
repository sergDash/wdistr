#!/usr/bin/fish
# Сборка OpenCode из тега и установка единственной версией.
#
# Версия обязательна: opencode.fish 2.7.0
# Патчи из ~/bin/opencode-patch-<версия>-<номер>.patch накладываются после очистки
# рабочей копии. Версия в имени — последний тег, под который серию правили: пока
# патчи без изменений ложатся на более новые теги, имя серии не меняется, а версию
# поднимают только вместе с правкой патчей. Сборка берёт самую свежую серию с
# версией не выше собираемого тега. Родословная серии — v2.6.4, серия 2.6.7
# проверена на v2.6.7, серия 2.7.0 — на v2.7.0. Опыт 2026-12-12: на теге 2.4.4 первые
# четыре ложатся, а пятый падает на packages/tui/src/context/data.tsx:24 — там ещё нет
# transcriptMedia(), вокруг которого строится контекст патча. Опыт 2026-12-30: серия
# 2.6.7 на v2.7.0 падает в usage-limits.ts — в v2.7.0 переписан разбор входа в Console
# (SignedOutError). При переходе на новый тег сначала проверять текущую серию; если
# git apply проходит для всех файлов (а не только для usage-limits.ts), серию не
# переименовывать, иначе заводить новую с версией тега.
#
# Сборка идёт в ~/src/opencode: перед каждым тегом каталог сбрасывается через
# switch -f и clean -fd, поэтому постоянных правок в нём нет. Готовый бинарник
# кладётся в ~/bin/opencode-<версия>, а симлинк ~/bin/opencode указывает на него. Обёртки нет: приложение работает
# со стандартными путями (~/.config/opencode, ~/.local/share/opencode,
# ~/.local/state/opencode, ~/.cache/opencode).
#
# Вместе с бинарником для текущей машины всегда собирается версия под Windows:
# ~/bin/opencode-<версия>.exe.

set VER $argv[1]

if test -z "$VER"; or string match -q -- '-*' $VER
    echo "Укажите версию первым аргументом: opencode.fish <версия>" >&2
    echo "Например: opencode.fish 2.5.1" >&2
    exit 1
end

function fail
    echo "Ошибка: команда завершилась с кодом $status" >&2
    exit 1
end

set SRC ~/src/opencode

# Каталог сборки — обычный клон, а не связанная рабочая копия: объектов и
# настроек достаточно в нём самом.
if not test -e $SRC/.git
    git clone https://github.com/sst/opencode.git $SRC; or fail
end

# Опыт 2026-12-05: каталог с исходниками уехал в корзину, а рабочая копия
# ~/src/opencode-v2 осталась со ссылкой в пустоту. Файл .git при этом на месте,
# поэтому проверка на существование его пропускала, и скрипт падал на git fetch
# с кодом 128 и невнятным «gitfile does not point to a valid repository».
# Проверяем, что git действительно открывает каталог, и говорим об этом прямо.
if not git -C $SRC rev-parse --git-dir >/dev/null 2>&1
    echo "Репозиторий $SRC непригоден: git не открывает его служебный каталог." >&2
    echo "Удалите каталог и запустите снова — он будет склонирован заново." >&2
    exit 1
end

cd $SRC; or fail

git fetch origin tag v$VER; or fail
git switch -f --detach v$VER; or fail
git clean -fd; or fail

# Патчи лежат вне репозитория: switch -f и clean сбрасывают рабочую копию,
# поэтому единственный источник правок — файлы ~/bin/opencode-patch-<версия>-*.patch.
# Версия в имени означает, под какой тег патчи правили в последний раз; для нового
# тега берётся старшая серия не новее него, пока сама серия не переименована.
set series_versions
for patch in ~/bin/opencode-patch-*.patch
    test -e $patch; or continue
    set match (string match -r 'opencode-patch-([0-9]+\.[0-9]+\.[0-9]+)-[^/]+\.patch$' $patch)
    if test (count $match) -ge 2
        set -a series_versions $match[2]
    end
end
if test (count $series_versions) -gt 0
    set series_versions (printf '%s\n' $series_versions | sort -V -u)
end
set chosen ""
for candidate in $series_versions
    if printf '%s\n%s\n' $candidate $VER | sort -V -C
        set chosen $candidate
    end
end
if test -z "$chosen"
    echo "Нет патчей для версии $VER: нужна серия ~/bin/opencode-patch-<версия>-*.patch с версией не выше $VER" >&2
    exit 1
end
set patches ~/bin/opencode-patch-$chosen-*.patch
for patch in $patches
    git apply $patch; or fail
end

# Окна пикового тарифа в патче — последние известные; models.dev отдаёт Go-модели без
# множителей, а эндпоинт лимитов — только метры, так что в рантайме их взять неоткуда.
# Здесь сборка перезаписывает таблицу свежими значениями из каталога Go. Ключ скрипт
# берёт из таблицы credential в ~/.local/share/opencode/opencode.db. Если спросить каталог
# не удалось (нет сети или ключа), остаются значения, которые нёс патч.
# Ту же сверку можно повесить на пользовательский таймер (в дистрибутив он не входит).
bun ~/bin/opencode-peaks.ts --write $SRC; or fail

bun install --frozen-lockfile; or fail

# v2.6.3+ встраивает в CLI Rune Web bundle из packages/desktop/target/web: без него
# бинарник собирается только с --skip-web-ui и не отдаёт web-UI (мобильный браузер).
# Сборка bundle требует pwsh (AUR powershell-bin), rustup с целью wasm32 и
# wasm-bindgen ровно версии из Cargo.lock (сейчас 0.2.129).
cd packages/desktop; or fail
OPENCODE_VERSION=$VER pwsh scripts/web.ps1 -NoServe; or fail
cd $SRC; or fail

# v2 собирает CLI из packages/cli, а не из packages/opencode.
# --single собирает только хост-платформу и проверяет бинарник.
OPENCODE_VERSION=$VER bun run ./packages/cli/script/build.ts --single; or fail
install -m 0755 ./packages/cli/dist/cli-linux-x64/bin/opencode ~/bin/opencode-$VER; or fail
ln -sfn opencode-$VER ~/bin/opencode; or fail

# OPENCODE_TARGET фильтрует цели штатно, копировать build.ts не нужно.
OPENCODE_VERSION=$VER OPENCODE_TARGET=windows-x64 bun run ./packages/cli/script/build.ts; or fail
install -m 0644 ./packages/cli/dist/cli-windows-x64/bin/opencode.exe ~/bin/opencode-$VER.exe; or fail

echo "Собрано: ~/bin/opencode-$VER"
echo "Собрано: ~/bin/opencode-$VER.exe"
echo "Запуск: opencode"
