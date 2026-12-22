#ifndef HC_DIRECT_SAVE_LOCK_H
#define HC_DIRECT_SAVE_LOCK_H

#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __linux__
#include "ram-profile-lock.h"

/* Older helpers use flock. Keep excluding them wherever the kernel provides
 * it. On the stock kernel they cannot acquire the directory at all. */
static inline int hc_direct_legacy_flock(int directory) {
    if (flock(directory, LOCK_EX | LOCK_NB) == 0) return 1;
    return errno == ENOSYS ? 0 : -1;
}
#endif

/* The binding owns a freshly opened directory for the entire operation.
 * Both the game and the recovery reader call this before accessing saves.
 * On failure the caller still owns any descriptor placed in *reservation. */
static inline int hc_direct_save_reserve(int directory, int *reservation) {
    struct stat parent;
    if (!reservation || *reservation != -1 || directory < 3) {
        errno = EINVAL;
        return -1;
    }
    int flags = fcntl(directory, F_GETFD);
    if (flags < 0 || fstat(directory, &parent) < 0) return -1;
    if (!(flags & FD_CLOEXEC) || !S_ISDIR(parent.st_mode) ||
        parent.st_uid != geteuid() || (parent.st_mode & 07777) != 0700) {
        errno = EINVAL;
        return -1;
    }
#ifdef __linux__
    /* One socket lock domain for all new Linux readers and writers,
     * including on kernels with working file locks. */
    *reservation = hc_ram_lock_acquire(directory);
    if (*reservation < 0) {
        if (errno == EADDRINUSE) errno = EWOULDBLOCK;
        return -1;
    }
    return hc_direct_legacy_flock(directory) < 0 ? -1 : 0;
#else
    struct stat held;
    *reservation = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (*reservation < 0 || fstat(*reservation, &held) < 0) return -1;
    if (held.st_dev != parent.st_dev || held.st_ino != parent.st_ino ||
        held.st_mode != parent.st_mode || held.st_uid != parent.st_uid) {
        errno = EIO;
        return -1;
    }
    return flock(*reservation, LOCK_EX | LOCK_NB);
#endif
}
#endif
