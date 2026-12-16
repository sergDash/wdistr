/*
 * keyd-toggle-layout — переключение раскладки us/ru по тапу Shift.
 *
 * keyd запускает это на КАЖДЫЙ тап Shift (overload(shift, command(...))),
 * в любом месте: в TTY без X, в графической сессии, в TTY при живом X.
 * Это не демон, а короткоживущий процесс на одно срабатывание.
 *
 * Заменил shell-скрипт toggle-layout.sh (2026-12-16): тот на каждый тап
 * запускал getent|awk (~3-5 мс), setxkbmap (14-18 мс) и loadkeys по
 * готовой карте (~21 мс, замер 2026-09-27). Здесь то же самое по смыслу,
 * но без лишних процессов: домашний каталог пользователя читается из
 * /etc/passwd, setxkbmap и loadkeys — напрямую, плюс попытка RT.
 *
 * ПОЧЕМУ НЕ XkbLockGroup (опыт 2026-12-16): вариант с переключением
 * активной группы X (XkbLockGroup при однажды выставленной карте us,ru)
 * в Cinnamon не работает. X11-бэкенд Muffin (meta-backend-x11-cm.c)
 * на XkbStateNotify возвращает группу к своему внутреннему locked_group:
 * любой внешний XkbLockGroup откатывается назад (проверено: группа
 * держится, пока процесс cinnamon остановлен; его же переключение через
 * D-Bus ActivateInputSourceIndex занимает 4-30+ мс — не быстрее).
 * Поэтому раскладка X меняется прежним, проверенным способом —
 * setxkbmap с перестановкой раскладок местами (группа 0 — активная).
 * Карта X ставится setxkbmap'ом при каждом тапе, как и прежним скриптом;
 * Cinnamon её не откатывает.
 *
 * Если X не запущен (или не открылся) — setxkbmap завершится ошибкой
 * (stderr уходит в /dev/null у keyd), консоль переключится loadkeys.
 * Состояние us/ru ведём в /tmp/keyd-layout-state — тем же путём, что и
 * прежний скрипт: от него зависит консольная карта и совместимость с уже
 * установленными системами/живой средой.
 *
 * Запускает keyd от root (как и скрипт раньше), поэтому сразу можно
 * запросить RT (SCHED_FIFO): под загрузкой CPU процесс (и дочерние
 * setxkbmap/loadkeys, они наследуют политику) не ждёт планировщика.
 * Если привилегий нет (ручной запуск от пользователя) — ошибка
 * игнорируется, работа продолжается в CFS.
 */

#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#ifndef STATE_FILE
#define STATE_FILE "/tmp/keyd-layout-state"
#endif
#define MAP_DIR    "/usr/local/share/keyd"
#define SETXKBMAP  "/usr/bin/setxkbmap"
#define LOADKEYS   "/usr/bin/loadkeys"
#define LOG_FILE   "/tmp/keyd-lk.log"

/*
 * Домашний каталог первого обычного пользователя (uid 1000..65534) —
 * тем же правилом, что setup и прежний скрипт: имя пользователя
 * не захардкожено (архив дистрибутива ставится с любым именем, опыт
 * 2026-10-08). Нужен только для XAUTHORITY, когда его нет в окружении.
 * Возвращает 0, если пользователь найден.
 */
static int find_user_home(char *out, size_t outsz)
{
    FILE *f = fopen("/etc/passwd", "r");
    if (f == NULL) {
        return -1;
    }

    char line[512];
    while (fgets(line, sizeof(line), f) != NULL) {
        /* поля /etc/passwd: name:passwd:uid:gid:gecos:home:shell.
         * Разбираем вручную, а не strtok_r: у serg пустое поле gecos
         * ("1000:1000::/home/serg") — strtok_r склеивает пустые поля,
         * и home уезжал на /usr/bin/fish (опыт 2026-12-16: setxkbmap
         * не находил XAUTHORITY, раскладка не переключалась). */
        char *uid_s = NULL;
        char *home = NULL;
        int field = 0;
        char *tok = line;
        for (;;) {
            char *colon = strchr(tok, ':');
            if (colon != NULL) {
                *colon = '\0';
            }
            if (field == 2) {
                uid_s = tok;
            } else if (field == 5) {
                home = tok;
            }
            field++;
            if (colon == NULL) {
                break;
            }
            tok = colon + 1;
        }
        if (uid_s == NULL || home == NULL) {
            continue;
        }
        char *end = NULL;
        long uid = strtol(uid_s, &end, 10);
        if (end == uid_s || *end != '\0') {
            continue;
        }
        if (uid >= 1000 && uid < 65534) {
            if (strlen(home) >= outsz) {
                break;
            }
            strcpy(out, home);
            fclose(f);
            return 0;
        }
    }
    fclose(f);
    return -1;
}

int main(void)
{
    /* RT: под нагрузкой CPU (наблюдение 2026-12-16: первая буква после
     * тапа уходила в старую раскладку) переключатель не должен ждать
     * общей очереди. Привилегия есть у root (keyd); без неё — EPERM,
     * не мешает. Политика наследуется потомками setxkbmap/loadkeys.
     * Приоритет 20 — как у RT-потоков аудио. */
    struct sched_param sp = { .sched_priority = 20 };
    (void)sched_setscheduler(0, SCHED_FIFO, &sp);

    /* Состояние: файл — единственный источник истины и для X, и для
     * консольной карты (так же было в скрипте). Нет файла — начинаем
     * с us. */
    char state[8] = "us";
    FILE *f = fopen(STATE_FILE, "r");
    if (f != NULL) {
        if (fgets(state, sizeof(state), f) != NULL) {
            char *nl = strchr(state, '\n');
            if (nl != NULL) {
                *nl = '\0';
            }
        }
        fclose(f);
    }

    const char *target;
    const char *layout; /* порядок: активная раскладка — первой (группа 0) */
    if (strcmp(state, "us") == 0) {
        target = "ru";
        layout = "ru,us";
    } else if (strcmp(state, "ru") == 0) {
        target = "us";
        layout = "us,ru";
    } else {
        return 1; /* неизвестное состояние — не трогаем ни X, ни консоль */
    }

    /*
     * X-часть: setxkbmap ставит карту с активной раскладкой в группе 0.
     * keyd работает от root без пользовательского окружения, поэтому
     * дисплей и XAUTHORITY задаём сами; если они уже в окружении
     * (ручной запуск/тест) — уважаем их.
     */
    const char *display = getenv("DISPLAY");
    if (display == NULL || *display == '\0') {
        setenv("DISPLAY", ":0", 1);
    }
    if (getenv("XAUTHORITY") == NULL) {
        char home[256];
        if (find_user_home(home, sizeof(home)) == 0) {
            char xauth[320];
            snprintf(xauth, sizeof(xauth), "%s/.Xauthority", home);
            setenv("XAUTHORITY", xauth, 1);
        }
    }

    pid_t pid = fork();
    if (pid == 0) {
        execl(SETXKBMAP, "setxkbmap", "-layout", layout, (char *)NULL);
        _exit(127);
    }
    if (pid > 0) {
        /* ждём setxkbmap — консоль не должна опережать X (как в скрипте) */
        waitpid(pid, NULL, 0);
    }
    /* X не запущен/не открылся — setxkbmap вышел с ошибкой, идём на консоль */

    f = fopen(STATE_FILE, "w");
    if (f != NULL) {
        fprintf(f, "%s\n", target);
        fclose(f);
    }

    /*
     * Консольная часть: готовые карты ckbcomp лежат в MAP_DIR
     * (21 мс против ~150 мс при loadkeys по имени — замер 2026-09-27).
     * Если файла карты нет — fallback на loadkeys по имени.
     * Скрипт выполнял loadkeys ПОСЛЕ setxkbmap; здесь так же: консоль
     * следует за X и в X-ввод не попадает (keyd команду не ждёт,
     * ввод не блокируется). stderr — в тот же /tmp/keyd-lk.log, что
     * писал скрипт.
     */
    char map[320];
    snprintf(map, sizeof(map), "%s/%s.txt", MAP_DIR, target);
    if (access(map, R_OK) != 0) {
        snprintf(map, sizeof(map), "%s", target);
    }
    int logfd = open(LOG_FILE, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (logfd >= 0) {
        dup2(logfd, STDERR_FILENO);
        close(logfd);
    }
    execl(LOADKEYS, "loadkeys", map, NULL);
    /* нагрузка не запустилась — фиксируем причину в логе и выходим */
    fprintf(stderr, "exec %s: %s\n", LOADKEYS, strerror(errno));
    return 1;
}
