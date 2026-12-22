/* Isolated guest peer for the menu transition descriptors. */
#define _GNU_SOURCE
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#define MOD "/mnt/swifthakchi/hakchi-module"
static long now(void) {
    struct timespec t;
    assert(!clock_gettime(CLOCK_MONOTONIC, &t));
    return t.tv_sec * 1000L + t.tv_nsec/1000000;
}
static void counter(int fd, int timeout) {
    struct pollfd poller = {.fd = fd, .events = POLLIN};
    uint64_t value;
    assert(poll(&poller, 1, timeout) == 1);
    assert(read(fd, &value, 8) == 8 && value == 1);
}
int main(int argc, char **argv) {
    assert(argc == 3 && !access("/probe/active-reset-guest", F_OK));
    const char *object = strrchr(argv[1], '/');
    assert(object && strlen(++object) == 68);
    int wait = eventfd(1, EFD_NONBLOCK), start = eventfd(0, EFD_NONBLOCK), finish = eventfd(0, EFD_NONBLOCK);
    assert(wait >= 3 && start >= 3 && finish >= 3);
    int display[2];
    assert(!pipe(display));
    pid_t owner = fork();
    assert(owner >= 0);
    if (!owner) {
        assert(dup2(wait, 14) == 14 && dup2(start, 15) == 15 && dup2(finish, 16) == 16);
        assert(!close(wait) && !close(start) && !close(finish));
        assert(!close(display[0]));
        assert(dup2(display[1], 2) == 2 && !close(display[1]));
        char *args[] = {"/probe/owner", "CLV-U-R0001", (char *)object, MOD "/bin/direct-snes9x2010",
                        argv[1], "--wait-transition-fd", "14", "--start-transition-fd", "15",
                        "--finish-transition-fd", "16", "--video-mode", argv[2], "--rollback-mode", "record", NULL};
        char *env[] = {"HOME=" MOD "/libretro", "XDG_CONFIG_HOME=" MOD "/libretro/.config",
                       "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LANG=C", "LC_ALL=C",
                       "USER=root", "MALI_NOCLEAR=1", NULL};
        execve(args[0], args, env);
        _exit(127);
    }
    close(display[1]);
    FILE *log = fdopen(display[0], "r");
    assert(log);
    char line[1024];
    alarm(45);
    int active = 0;
    while (fgets(line, sizeof line, log)) {
        fputs(line, stderr);
        if (strstr(line, "GUEST_DISPLAY_ACTIVE")) {active = 1; break;}
    }
    assert(active && waitpid(owner, NULL, WNOHANG) == 0);
    uint64_t initial;
    assert(read(finish, &initial, 8) == -1 && errno == EAGAIN);
    long begin = now();
    assert(!kill(owner, SIGTERM));
    counter(start, 5000);
    long exiting = now();
    while (fgets(line, sizeof line, log)) fputs(line, stderr);
    assert(!fclose(log));
    int status;
    assert(waitpid(owner, &status, 0) == owner);
    printf("OWNER_STATUS=%d\n", status);
    int interrupted = access("/probe/interrupt", F_OK) == 0;
    assert(WIFEXITED(status) && WEXITSTATUS(status) == (interrupted ? 71 : 0));
    if (!interrupted) counter(finish, 1000);
    uint64_t value;
    assert(read(wait, &value, 8) == -1 && errno == EAGAIN);
    assert(read(start, &value, 8) == -1 && errno == EAGAIN);
    assert(read(finish, &value, 8) == -1 && errno == EAGAIN);
    alarm(0);
    if (interrupted) {
        puts("INTERRUPT_CONFIRMED");
        return 0;
    }
    printf("ACTIVE_RESET_PASS request=%ld ms exit=%ld ms\n", exiting - begin, now() - exiting);
    return 0;
}
