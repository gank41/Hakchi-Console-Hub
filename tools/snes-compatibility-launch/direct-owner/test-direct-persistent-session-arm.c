#define _GNU_SOURCE
#include "direct-session.h"
#include "direct-pending-command.h"
#include "ram-trial-owner.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/wait.h>
#include <unistd.h>

/* Two independent owners with fresh runtime profiles, using only synthetic
 * files in the disposable guest. The second owner dies after player exec. */
static const char digest[] = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
static const char rom_name[] = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad.sfc";
static int missing_flock;
int __real_flock(int, int);
int __wrap_flock(int fd, int operation) {
    if (missing_flock) { errno = ENOSYS; return -1; }
    return __real_flock(fd, operation);
}

static int folder(int parent, const char *name) {
    assert(!mkdirat(parent, name, 0700));
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    assert(fd >= 3); return fd;
}
static void put(int parent, const char *name, const char *data) {
    int fd = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL, 0600);
    size_t n = strlen(data);
    assert(fd >= 0 && write(fd, data, n) == (ssize_t)n && !close(fd));
}
static void expect_bytes(int parent, const char *name, const char *data) {
    int fd = openat(parent, name, O_RDONLY | O_NOFOLLOW);
    char bytes[64];
    assert(fd >= 0 && read(fd, bytes, sizeof bytes) == (ssize_t)strlen(data));
    assert(!memcmp(bytes, data, strlen(data)) && !close(fd));
}
static void wait_for_file(int parent, const char *name) {
    for (int i = 0; i < 500; ++i) {
        if (!faccessat(parent, name, F_OK, 0)) return;
        assert(errno == ENOENT); usleep(10000);
    }
    assert(!"fixture timed out");
}
static int ok(void *unused) { (void)unused; return 0; }
static int abandon_after_exec(pid_t child, void *unused) {
    (void)child; (void)unused; _exit(0);
}
static void wait_ok(pid_t child) {
    int status;
    assert(child > 0 && waitpid(child, &status, 0) == child);
    assert(WIFEXITED(status) && WEXITSTATUS(status) == 0);
}
static void expect_preserved(int profiles, const char *root, int roms, int runtime, HCLaunchRequest *request) {
    uint8_t nonce[16] = {0x44};
    HCDirectSession blocked = HC_DIRECT_SESSION_INITIALIZER;
    assert(hc_direct_session_prepare(&blocked, profiles, root, roms, rom_name, request, runtime, nonce, NULL, ok, ok, ok) < 0);
    assert(!hc_direct_session_close(&blocked));
}
static int inventory(int profiles, const char *root, const HCLaunchRequest *request, unsigned char reply[128]) {
    int input[2], output[2];
    unsigned char bytes[HC_LAUNCH_REQUEST_SIZE];
    assert(!hc_launch_request_encode(request, bytes) && !pipe(input) && !pipe(output));
    assert(write(input[1], bytes, sizeof bytes) == sizeof bytes && !close(input[1]));
    HCDirectPendingCommand command = HC_DIRECT_PENDING_COMMAND_INITIALIZER;
    int result = hc_direct_pending_list(&command, profiles, root, input[0], output[1]);
    int error = errno;
    assert(!hc_direct_pending_command_close(&command) && !close(input[0]) && !close(output[1]));
    int count = (int)read(output[0], reply, 128);
    assert(count >= 0 && !close(output[0]));
    if (result) {
        assert(count == 0 && error == EWOULDBLOCK);
        return -1;
    }
    assert(count >= 10 && !memcmp(reply, "HCDPIN1\0", 8));
    return count;
}

/* Exercise RESET with a full-sized synthetic game and a separate profile
 * for every launch. A cooperative child models the player after its save
 * has been flushed. Timings are diagnostic only, never a hardware deadline. */
/* Link this wrapper into the guest test executable only. The real save
 * writer has already synced the recovery copy by the time it starts to
 * populate save.tmp. Exit here to make a fresh owner recover those bytes. */
static HCDirectPairPublish *interrupt_first_write;
enum { STOPPED_AT_STAGE = 71 };
int __real_hc_write_checkpoint_file(int, uid_t, const void *, size_t);
int __wrap_hc_write_checkpoint_file(int fd, uid_t owner, const void *bytes, size_t size) {
    if (interrupt_first_write && interrupt_first_write->target.temporary == fd) {
        struct stat temp, copy;
        assert(!fstat(fd, &temp) && temp.st_size == 0);
        assert(!fstat(interrupt_first_write->evidence, &copy) && copy.st_size == (off_t)size);
        _exit(STOPPED_AT_STAGE);
    }
    return __real_hc_write_checkpoint_file(fd, owner, bytes, size);
}
static void clean_exit(int signo) { (void)signo; _exit(0); }
static int no_writers(void *unused) {
    (void)unused;
    int status;
    return waitpid(-1, &status, WNOHANG) < 0 && errno == ECHILD ? 0 : -1;
}
static int count_callback(void *context) { ++*(int *)context; return 0; }
static long milliseconds(void) {
    struct timespec ts;
    assert(!clock_gettime(CLOCK_MONOTONIC, &ts));
    return (long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}
static void reset_and_reload(int profiles, const char *root, int roms, int interrupted) {
    HCLaunchRequest request = {.game = "CLV-U-R0001", .session = {1}, .epoch = 1,
        .digest = "f6dd7fec8584ad00219a447071c1fa368a1caee4d9c146083d233713ddccd2c0"};
    char name[69];
    assert(snprintf(name, sizeof name, "%s.smc", request.digest) == 68);
    if (interrupted) request.game[10] = '2';
    else {
        int fd = openat(roms, name, O_WRONLY | O_CREAT | O_EXCL, 0600);
        unsigned char block[4096];
        assert(fd >= 0);
        for (size_t i = 0; i < sizeof block; ++i) block[i] = (unsigned char)i;
        for (int i = 0; i < 768; ++i) assert(write(fd, block, sizeof block) == sizeof block);
        assert(!close(fd));
    }
    int callbacks = 0;
    unsigned char saved[2048];
    memset(saved, 0x4c, sizeof saved);
    for (int pass = 0; pass < 4; ++pass, ++request.epoch, ++request.session[0]) {
        char path[32];
        snprintf(path, sizeof path, "reset-%d-%d", interrupted, pass);
        int runtime = folder(profiles, path);
        uint8_t nonce[16] = {(uint8_t)(1 + pass)};
        HCDirectSession s = HC_DIRECT_SESSION_INITIALIZER;
        if (!pass && interrupted) {
            pid_t owner = fork();
            assert(owner >= 0);
            if (owner) {
                int status;
                assert(waitpid(owner, &status, 0) == owner && WIFEXITED(status));
                assert(WEXITSTATUS(status) == STOPPED_AT_STAGE && !close(runtime));
                continue;
            }
            interrupt_first_write = &s.publish;
        }
        assert(!hc_direct_session_prepare(&s, profiles, root, roms, name, &request, runtime, nonce,
                                          &callbacks, count_callback, count_callback, ok));
        assert(s.required == (pass ? 1u : 0u));
        if (pass) {
            int fd = openat(runtime, s.binding.sram_name, O_RDONLY | O_NOFOLLOW);
            unsigned char got[sizeof saved + 1];
            assert(fd >= 0 && read(fd, got, sizeof got) == sizeof saved);
            assert(!memcmp(got, saved, sizeof saved) && !close(fd));
        }
        if (pass == 3) {
            assert(!hc_direct_session_close(&s) && !close(runtime));
            break;
        }
        assert(!hc_direct_session_begin_protected(&s, no_writers, NULL));
        int input[2], ready[2];
        assert(!pipe(input) && !pipe(ready) && !fcntl(input[0], F_SETFL, O_NONBLOCK));
        HCStockPowerInput power = HC_STOCK_POWER_INPUT_INITIALIZER;
        assert(!hc_stock_power_init(&power, input[0], 1, 116, 0));
        if (pass == 2) ++saved[sizeof saved - 1];
        pid_t player = fork(); assert(player >= 0);
        if (!player) {
            assert(!close(ready[0]) && signal(SIGTERM, clean_exit) != SIG_ERR);
            int fd = openat(runtime, s.binding.sram_name, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
            assert(fd >= 0 && write(fd, saved, sizeof saved) == sizeof saved && !close(fd));
            assert(write(ready[1], "R", 1) == 1);
            for (;;) pause();
        }
        char ch;
        assert(!close(ready[1]) && read(ready[0], &ch, 1) == 1 && ch == 'R' && !close(ready[0]));
        long start = milliseconds();
        int pending = 0, previous = callbacks;
        assert(hc_direct_session_step(&s, &power, player, &pending, 1) == 2);
        assert(!interrupt_first_write);
        assert(s.monitor.finalized && s.writers_quiesced && !s.publication_close_errno);
        assert(s.monitor.save_result == (pass == 1 ? 2 : 0));
        assert(callbacks == previous + 1 && !hc_direct_session_clear_pending(&s));
        assert(!hc_direct_session_close(&s) && !hc_direct_session_return_to_menu(&s));
        assert(callbacks == previous + 2 && !close(input[0]) && !close(input[1]) && !close(runtime));
        printf("RESET + save handoff (recovered=%d pass=%d) %ld ms\n", interrupted, pass, milliseconds() - start);
    }
}

int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1], "--player")) {
        int runtime = open(argv[2], O_RDONLY | O_DIRECTORY);
        assert(runtime >= 3);
        put(runtime, "ready", "1");
        wait_for_file(runtime, "release");
        return 0;
    }
    assert(argc == 2);
    missing_flock = !strcmp(argv[1], "--stock-kernel");
    assert(missing_flock || !strcmp(argv[1], "--file-locks"));
    char root[] = "/tmp/persistent-XXXXXX";
    assert(mkdtemp(root));
    int profiles = open(root, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    int roms = folder(profiles, "roms"), first = folder(profiles, "first");
    reset_and_reload(profiles, root, roms, 0);
    reset_and_reload(profiles, root, roms, 1);
    put(roms, rom_name, "abc");
    HCLaunchRequest request = {.game = "CLV-U-A0002", .session = {1}, .epoch = 1};
    memcpy(request.digest, digest, sizeof digest);
    uint8_t nonce[16] = {1};
    unsigned char reply[128];
    pid_t first_owner = fork(); assert(first_owner >= 0);
    if (!first_owner) {
        HCDirectSession session = HC_DIRECT_SESSION_INITIALIZER;
        assert(!hc_direct_session_prepare(&session, profiles, root, roms, rom_name, &request, first, nonce, NULL, ok, ok, ok));
        assert(!session.required && !hc_direct_session_begin_protected(&session, ok, NULL));
        assert(inventory(profiles, root, &request, reply) == -1);
        pid_t writer = fork(); assert(writer >= 0);
        if (!writer) {
            put(first, session.binding.sram_name, "saved game");
            put(first, session.binding.rtc_name, "saved clock");
            _exit(0);
        }
        int status; assert(waitpid(writer, &status, 0) == writer && WIFEXITED(status) && !WEXITSTATUS(status));
        assert(!hc_direct_save_monitor_capture_reaped(&session.monitor, status) && session.monitor.save_result == 0);
        /* Stop after durable publication, before normal pending-record cleanup. */
        _exit(0);
    }
    wait_ok(first_owner);
    assert(inventory(profiles, root, &request, reply) == 53 && reply[8] == 1);
    char parent_path[256];
    assert(snprintf(parent_path, sizeof parent_path, "%s/hakchi/%s/%s", request.game, HC_DIRECT_SAVE_ENGINE, digest) < (int)sizeof parent_path);
    int parent = openat(profiles, parent_path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    assert(parent >= 3);
    const char *pending_name = "pending-01000000000000000000000000000000";
    const char *finished_name = "finished-01000000000000000000000000000000";
    int pending_dir = openat(parent, pending_name, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    assert(pending_dir >= 3);
    int second = folder(profiles, "second");
    request.session[0]++; request.epoch++; nonce[0]++;
    put(pending_dir, "unknown", "keep");
    expect_preserved(profiles, root, roms, second, &request);
    expect_bytes(pending_dir, "unknown", "keep");
    assert(!unlinkat(pending_dir, "unknown", 0));
    assert(!mkdirat(parent, finished_name, 0700));
    expect_preserved(profiles, root, roms, second, &request);
    assert(!unlinkat(parent, finished_name, AT_REMOVEDIR));
    /* Even a checksum-valid save for the same game and identical progress
     * cannot retire a record from a different session. */
    unsigned char other[512]; size_t other_size = 0;
    assert(!hc_direct_pair_encode(&request, "saved game", 10, "saved clock", 11, other, sizeof other, &other_size));
    assert(!renameat(parent, "battery.bundle", parent, "held.bundle"));
    int mismatch = openat(parent, "battery.bundle", O_WRONLY | O_CREAT | O_EXCL, 0600);
    assert(mismatch >= 3 && write(mismatch, other, other_size) == (ssize_t)other_size && !close(mismatch));
    expect_preserved(profiles, root, roms, second, &request);
    /* Matching session metadata alone is insufficient if progress differs. */
    HCLaunchRequest earlier = request;
    earlier.session[0] = 1;
    earlier.epoch = 1;
    assert(!hc_direct_pair_encode(&earlier, "saved game", 10, "other clock", 11, other, sizeof other, &other_size));
    mismatch = openat(parent, "battery.bundle", O_WRONLY | O_TRUNC | O_NOFOLLOW);
    assert(mismatch >= 3 && write(mismatch, other, other_size) == (ssize_t)other_size && !close(mismatch));
    expect_preserved(profiles, root, roms, second, &request);
    assert(!unlinkat(parent, "battery.bundle", 0) && !renameat(parent, "held.bundle", parent, "battery.bundle"));
    assert(inventory(profiles, root, &request, reply) == 53 && reply[8] == 1);
    pid_t owner = fork(); assert(owner >= 0);
    if (!owner) {
        HCDirectSession next = HC_DIRECT_SESSION_INITIALIZER;
        assert(!hc_direct_session_prepare(&next, profiles, root, roms, rom_name, &request, second, nonce, NULL, ok, ok, ok));
        assert(next.required == 3);
        expect_bytes(second, next.binding.sram_name, "saved game");
        expect_bytes(second, next.binding.rtc_name, "saved clock");
        assert(!hc_direct_session_begin_protected(&next, ok, NULL));
        int input[2], pidfd = openat(second, "pid", O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
        assert(pidfd >= 3 && !pipe(input));
        HCStockPowerInput power = HC_STOCK_POWER_INPUT_INITIALIZER; power.fd = input[0];
        char *player[] = {"/probe/persistent", "--player", root, NULL};
        pid_t unreaped;
        hc_ram_trial_owner_with_monitor_locked(&power, player[0], player, pidfd, abandon_after_exec, NULL,
                                               &unreaped, next.binding.dirs[4], next.save_lock);
        _exit(1);
    }
    wait_ok(owner);
    wait_for_file(profiles, "ready");
    struct stat old_record, retained;
    assert(faccessat(parent, pending_name, F_OK, 0) < 0 && errno == ENOENT);
    assert(!fstat(pending_dir, &old_record) && !fstatat(parent, finished_name, &retained, AT_SYMLINK_NOFOLLOW));
    assert(old_record.st_dev == retained.st_dev && old_record.st_ino == retained.st_ino);
    assert(inventory(profiles, root, &request, reply) == -1);
    if (!missing_flock) {
        char path[256];
        int n = snprintf(path, sizeof path, "%s/hakchi/%s/%s", request.game, HC_DIRECT_SAVE_ENGINE, digest);
        assert(n > 0 && (size_t)n < sizeof path);
        int directory = openat(profiles, path, O_RDONLY | O_DIRECTORY);
        assert(directory >= 3 && flock(directory, LOCK_EX | LOCK_NB) < 0 && errno == EWOULDBLOCK && !close(directory));
    }
    put(profiles, "release", "1");
    int size = -1;
    for (int i = 0; i < 500 && size < 0; ++i) {
        size = inventory(profiles, root, &request, reply);
        if (size < 0) usleep(10000);
    }
    assert(size == 53 && reply[8] == 1 && reply[9] == 0);
    assert(!memcmp(reply + 10, "pending-02000000000000000000000000000000", 40));
    assert(reply[50] == 1 && reply[51] == HC_DIRECT_PENDING_BYTES && reply[52] == 0);
    int third = folder(profiles, "third");
    HCDirectSession interrupted = HC_DIRECT_SESSION_INITIALIZER; nonce[0]++;
    assert(hc_direct_session_prepare(&interrupted, profiles, root, roms, rom_name, &request, third, nonce, NULL, ok, ok, ok) < 0);
    assert(!hc_direct_session_close(&interrupted));
    assert(inventory(profiles, root, &request, reply) == 53);
    printf("DIRECT_PERSISTENT_PASS %s\n", argv[1]); return 0;
}
