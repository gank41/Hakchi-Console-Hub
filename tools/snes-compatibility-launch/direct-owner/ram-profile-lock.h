#ifndef HC_RAM_PROFILE_LOCK_H
#define HC_RAM_PROFILE_LOCK_H

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

/* One descriptor-trial player per runtime directory in the console's Linux
 * network namespace. Binding is atomic. An inherited descriptor keeps the
 * reservation alive until the last holder exits, even if the owner dies.
 * The socket never listens and creates no file in a game or save directory. */
static inline int hc_ram_lock_address(int directory, struct sockaddr_un *address, socklen_t *size) {
    struct stat st;
    int flags = fcntl(directory, F_GETFD);
    if (flags < 0 || fstat(directory, &st) < 0) return -1;
    if (directory < 3 || !(flags & FD_CLOEXEC) || !S_ISDIR(st.st_mode) ||
        st.st_uid != geteuid() || (st.st_mode & 07777) != 0700) {
        errno = EINVAL;
        return -1;
    }
    memset(address, 0, sizeof *address);
    address->sun_family = AF_UNIX;
    int length = snprintf(address->sun_path + 1, sizeof address->sun_path - 1,
                          "swifthakchi-ram-player-%" PRIxMAX "-%" PRIxMAX,
                          (uintmax_t)st.st_dev, (uintmax_t)st.st_ino);
    if (length < 1 || (size_t)length >= sizeof address->sun_path - 1) {
        errno = EOVERFLOW;
        return -1;
    }
    *size = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + 1 + (size_t)length);
    return 0;
}

static inline int hc_ram_lock_acquire(int directory) {
    struct sockaddr_un address;
    socklen_t size;
    if (hc_ram_lock_address(directory, &address, &size) < 0) return -1;
    int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;
    if (bind(fd, (const struct sockaddr *)&address, size) == 0) return fd;
    int error = errno;
    close(fd);
    errno = error;
    return -1;
}

static inline int hc_ram_lock_check(int directory, int lock) {
    struct sockaddr_un expected, actual;
    socklen_t size, actual_size = sizeof actual;
    int type = 0, flags = fcntl(lock, F_GETFD);
    socklen_t type_size = sizeof type;
    if (flags < 0 || hc_ram_lock_address(directory, &expected, &size) < 0 ||
        getsockopt(lock, SOL_SOCKET, SO_TYPE, &type, &type_size) < 0 ||
        getsockname(lock, (struct sockaddr *)&actual, &actual_size) < 0) return -1;
    if (lock < 3 || !(flags & FD_CLOEXEC) || type_size != sizeof type ||
        type != SOCK_STREAM || actual_size != size || memcmp(&actual, &expected, size) != 0) {
        errno = EINVAL;
        return -1;
    }
    return 0;
}
#endif
