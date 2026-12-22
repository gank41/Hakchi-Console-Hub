/* Hardware fixture linked only into a disposable ARM Linux test executable.
 * The guest places the synthetic profile on tmpfs and has no power switch.
 * Exercise the real session owner, save writer and menu event descriptors. */
#define _GNU_SOURCE
#include "stock-power-open.h"
#include <errno.h>
#include <fcntl.h>
#include <linux/magic.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/vfs.h>
#include <unistd.h>

#ifndef HC_GUEST_SAVE_BYTES
#define HC_GUEST_SAVE_BYTES 2048
#endif
_Static_assert(HC_GUEST_SAVE_BYTES == 2048 || HC_GUEST_SAVE_BYTES == 8192,
               "Unsupported synthetic save size");

static int guest(void) {
    return access("/probe/active-reset-guest", F_OK) == 0;
}

int __real_fstatfs(int fd, struct statfs *fs);
int __wrap_fstatfs(int fd, struct statfs *fs) {
    int result = __real_fstatfs(fd, fs);
    struct stat named, held;
    if (!result && fs->f_type == TMPFS_MAGIC && guest() &&
        !stat("/var/lib/clover/profiles/0", &named) && !fstat(fd, &held) &&
        named.st_dev == held.st_dev && named.st_ino == held.st_ino)
        fs->f_type = EXT2_SUPER_MAGIC;
    return result;
}
int __wrap_hc_stock_power_open_named(HCStockOpenedPower *p, int dir, uid_t uid,
                                     const char *name, uint16_t code, uint32_t value) {
    int pipefd[2];
    if (!guest() || dir < 3 || uid || strcmp(name, "sunxi-knob") || code != 116 || value ||
        pipe2(pipefd, O_CLOEXEC | O_NONBLOCK)) return -1;
    p->owned = pipefd[0];
    return hc_stock_power_init(&p->input, pipefd[0], 1, code, value);
}

/* Mimic a lost process after the complete recovery copy was flushed but
 * before writing either the staging file or the final commit record. No failure hooks
 * are present in the module distributed by the app. */
int __real_hc_write_checkpoint_file(int, uid_t, const void *, size_t);
int __wrap_hc_write_checkpoint_file(int fd, uid_t uid, const void *bytes, size_t size) {
    if (guest() && access("/probe/interrupt", F_OK) == 0) {
        char path[64], file[512];
        snprintf(path, sizeof path, "/proc/self/fd/%d", fd);
        ssize_t n = readlink(path, file, sizeof file - 1);
        if (n > 0 && n < (ssize_t)sizeof file - 1) {
            file[n] = 0;
            const char *leaf = strrchr(file, '/');
            struct stat st;
            int marker = access("/probe/marker", F_OK) == 0;
            if (leaf && !strcmp(leaf, marker ? "/commit.ok" : "/save.tmp") &&
                size == (marker ? 88 : 219 + HC_GUEST_SAVE_BYTES) &&
                !fstat(fd, &st) && S_ISREG(st.st_mode) && !st.st_size)
                _exit(71);
        }
    }
    return __real_hc_write_checkpoint_file(fd, uid, bytes, size);
}
