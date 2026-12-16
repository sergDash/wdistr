/*
 * keyd-toggle-layout — переключение раскладки us/ru по тапу Shift.
 *
 * keyd запускает это на КАЖДЫЙ тап Shift (overload(shift, command(...))),
 * в любом месте: в TTY без X, в графической сессии, в TTY при живом X.
 * Это не демон, а короткоживущий процесс на одно срабатывание.
 *
 * Заменил shell-скрипт toggle-layout.sh (опыт 2026-12-16): тот на каждый
 * тап запускал getent|awk (~3-5 мс), setxkbmap (пересборка XKB-карты,
 * 14-18 мс) и loadkeys по готовой карте (~21 мс, замер 2026-09-27).
 * Под нагрузкой процессоры вставали в общую очередь CFS, и первая буква
 * после отпускания Shift успевала уйти в старую раскладку.
 *
 * Здесь X-раскладка меняется через XkbLockGroup: карта XKB
 * (us,ru — ставится один раз при старте X, см. xorg.conf.d
 * 99-wdistr-keyboard.conf) не пересобирается, группа 0 = us, 1 = ru.
 * XkbLockGroup — это смена номера активной группы в состоянии
 * клавиатуры X-сервера, единицы миллисекунд.
 *
 * Если X не запущен (или не открылся) — X-часть молча пропускается,
 * переключается только консоль. Состояние us/ru хранится в
 * /tmp/keyd-layout-state тем же путём, что и у прежнего скрипта:
 * от него зависит консольная карта и совместимость с уже установленными
 * системами/живой средой.
 *
 * Запускает keyd от root (как и скрипт раньше), поэтому сразу можно
 * запросить RT (SCHED_FIFO): под загрузкой CPU процесс не ждёт
 * планировщика. Если привилегий нет (ручной запуск от пользователя) —
 * ошибка игнорируется, работа продолжается в CFS.
 */

#define _GNU_SOURCE

#include <X11/XKBlib.h>
#include <X11/Xlib.h>
#include <errno.h>
#include <fcntl.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#ifndef STATE_FILE
#define STATE_FILE "/tmp/keyd-layout-state"
#endif
#define MAP_DIR    "/usr/local/share/keyd"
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
        /* поля /etc/passwd: name:passwd:uid:gid:gecos:home:shell */
        char *uid_s = NULL;
        char *home = NULL;
        int field = 0;
        char *save = NULL;
        for (char *tok = strtok_r(line, ":\n", &save); tok != NULL;
             tok = strtok_r(NULL, ":\n", &save)) {
            if (field == 2) {
                uid_s = tok;
            } else if (field == 5) {
                home = tok;
            }
            field++;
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
     * не мешает. Приоритет 20 — как у RT-потоков аудио. */
    struct sched_param sp = { .sched_priority = 20 };
    (void)sched_setscheduler(0, SCHED_FIFO, &sp);

    /* Состояние: файл — единственный источник истины и для X-группы,
     * и для консольной карты (так же было в скрипте). Нет файла или
     * мусор — начинаем с us. */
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
    if (strcmp(state, "us") == 0) {
        target = "ru";
    } else if (strcmp(state, "ru") == 0) {
        target = "us";
    } else {
        return 1; /* неизвестное состояние — не трогаем ни X, ни консоль */
    }

    /*
     * X-часть. keyd работает от root без пользовательского окружения,
     * поэтому дисплей и XAUTHORITY задаём сами; если они уже в окружении
     * (ручной запуск/тест) — уважаем их.
     */
    const char *display = getenv("DISPLAY");
    if (display == NULL || *display == '\0') {
        display = ":0";
        setenv("DISPLAY", display, 1);
    }
    if (getenv("XAUTHORITY") == NULL) {
        char home[256];
        if (find_user_home(home, sizeof(home)) == 0) {
            char xauth[320];
            snprintf(xauth, sizeof(xauth), "%s/.Xauthority", home);
            setenv("XAUTHORITY", xauth, 1);
        }
    }

    Display *dpy = XOpenDisplay(display);
    if (dpy != NULL) {
        /* Карта us,ru: группа 0 = us, группа 1 = ru */
        unsigned int group = (strcmp(target, "ru") == 0) ? 1 : 0;
        XkbLockGroup(dpy, XkbUseCoreKbd, group);
        XSync(dpy, False);
        XCloseDisplay(dpy);
    }
    /* dpy == NULL (X не запущен, нет авторизации) — идём на консоль */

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
     * следует за X-группой и в X-ввод не попадает (keyd команду не ждёт,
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
