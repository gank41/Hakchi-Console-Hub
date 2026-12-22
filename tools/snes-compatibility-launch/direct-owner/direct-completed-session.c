#define _POSIX_C_SOURCE 200809L
#include "direct-completed-session.h"
#include "owned_directory.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int hc_direct_completed_close(HCDirectCompletedSession *s) {
    if (!s) { errno = EINVAL; return -1; }
    if (s->scan >= 0) {
        if (close(s->scan) < 0) {
            int error = errno;
            if (fcntl(s->scan, F_GETFD) == -1 && errno == EBADF) s->scan = -1;
            errno = error;
            return -1;
        }
        s->scan = -1;
    }
    if (hc_direct_commit_close(&s->commit) || hc_direct_pair_recovery_close(&s->current) ||
        hc_direct_pair_recovery_close(&s->prior) || hc_direct_pair_recovery_close(&s->record) ||
        hc_direct_save_inventory_close(&s->inventory)) return -1;
    return 0;
}

static int same_entry(int parent, const char *name, int fd) {
    struct stat held, named;
    if (fstat(fd, &held) < 0 || fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) < 0) return -1;
    if (held.st_dev != named.st_dev || held.st_ino != named.st_ino || held.st_mode != named.st_mode ||
        held.st_uid != named.st_uid) { errno = EIO; return -1; }
    return 0;
}

/* Older checkpoints are allowed only when completing a receipt for a
 * replacement already on disk. Check every one, including the one that
 * must match the preserved predecessor. Never guess which save is newer. */
typedef struct {
    HCDirectSaveBinding *binding;
    unsigned char *bytes;
    size_t length;
    unsigned checkpoints, finished;
    int matched;
} PriorSave;

static int check_history(HCDirectCompletedSession *s, PriorSave *prior, const char *name) {
    HCDirectSaveBinding *binding = prior->binding;
    char checkpoint[44];
    int retired = !strncmp(name, "finished-", 9);
    if (retired) {
        struct stat st;
        if (++prior->finished > 255 || strlen(name) != 41 ||
            fstatat(binding->dirs[4], name, &st, AT_SYMLINK_NOFOLLOW) ||
            !S_ISDIR(st.st_mode) || st.st_uid != binding->owner || (st.st_mode & 07777) != 0700)
            return -1;
        /* Retired records stay untouched. Only accept one for a verified
         * historical checkpoint, never for the incomplete transaction. */
        snprintf(checkpoint, sizeof checkpoint, "checkpoint-%s", name + 9);
        name = checkpoint;
    } else if (++prior->checkpoints > 254) return -1;
    if (hc_direct_commit_check(&s->commit, binding, name)) return -1;
    if (!retired && hc_direct_commit_matches(&s->commit, prior->bytes, prior->length, &prior->matched))
        return -1;
    return hc_direct_commit_close(&s->commit);
}

static int directory_entries(HCDirectCompletedSession *s, int directory,
                             const char *const names[], size_t count, unsigned *present, PriorSave *prior) {
    s->scan = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (s->scan < 0) return -1;
    DIR *dir = fdopendir(s->scan);
    if (!dir) return -1;
    unsigned found = 0;
    int error = 0;
    for (;;) {
        errno = 0;
        struct dirent *entry = readdir(dir);
        if (!entry) { error = errno; break; }
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        size_t index = 0;
        while (index < count && strcmp(entry->d_name, names[index])) ++index;
        if (index == count && prior && !check_history(s, prior, entry->d_name)) continue;
        if (index == count || (found & (1u << index))) { error = EBUSY; break; }
        found |= 1u << index;
    }
    if (!closedir(dir)) s->scan = -1;
    else {
        int close_error = errno;
        if (fcntl(s->scan, F_GETFD) < 0 && errno == EBADF) s->scan = -1;
        if (!error) error = close_error ? close_error : EIO;
    }
    if (error) { errno = error; return -1; }
    *present = found;
    return 0;
}

static int open_private_file(int parent, const char *name, int flags, uid_t owner, nlink_t links) {
    struct stat dir, named;
    if (fstat(parent,&dir) || fstatat(parent,name,&named,AT_SYMLINK_NOFOLLOW)) return -1;
    if (!S_ISREG(named.st_mode) || (named.st_mode & 07777) != 0600 ||
        named.st_dev != dir.st_dev || named.st_uid != owner || named.st_nlink != links) {
        errno=EACCES;
        return -1;
    }
    int fd=openat(parent,name,flags|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);
    if (fd >= 0 && same_entry(parent,name,fd)) { int error=errno; close(fd); errno=error; return -1; }
    return fd;
}

static int verify_prefix(int fd,const unsigned char *expected,size_t length) {
    for (size_t offset=0; offset<length;) {
        unsigned char chunk[4096];
        size_t amount=length-offset;
        if (amount>sizeof chunk) amount=sizeof chunk;
        ssize_t n=pread(fd,chunk,amount,(off_t)offset);
        if (n<0 && errno==EINTR) continue;
        if (n<=0 || memcmp(chunk,expected+offset,(size_t)n)) { errno=EIO; return -1; }
        offset+=(size_t)n;
    }
    return 0;
}

/* Only extend a private staging file whose existing bytes are an exact prefix.
 * A torn or unrelated file is left intact. A complete file is verified again. */
static int complete_prefix(int parent, const char *name, int fd, uid_t owner,
                           const unsigned char *expected, size_t length) {
    struct stat file, directory;
    if (fstat(fd,&file) || fstat(parent,&directory) || same_entry(parent,name,fd) ||
        !S_ISREG(file.st_mode) || (file.st_mode & 07777) != 0600 || file.st_uid != owner ||
        file.st_dev != directory.st_dev || file.st_nlink != 1 ||
        file.st_size < 0 || (uintmax_t)file.st_size > length) { errno = EIO; return -1; }
    size_t offset=(size_t)file.st_size;
    if (verify_prefix(fd,expected,offset)) return -1;
    while (offset < length) {
        ssize_t n = pwrite(fd,expected+offset,length-offset,(off_t)offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { if (!n) errno = EIO; return -1; }
        offset += (size_t)n;
    }
    if (hc_verify_checkpoint_file(fd,owner,expected,length)) return -1;
    return same_entry(parent,name,fd);
}

/* Written only after a clean player exit. Under the game lock, finish a
 * first publication or verify the current bytes of an existing publication
 * before completing its receipt. Do not overwrite or roll back any progress. */
static int finish_publication(HCDirectCompletedSession *s, HCDirectSaveBinding *binding,
                             const char *pending_name, const unsigned char *pending,
                             const char *checkpoint) {
    if (hc_direct_commit_close(&s->commit)) return -1;
    int root = binding->dirs[4], result = -1;
    unsigned at_root = 0, at_checkpoint = 0;
    const char *root_names[] = {pending_name, checkpoint, "battery.bundle"};
    const char *checkpoint_names[] = {"expected.bundle", "save.tmp", "commit.ok", "previous"};
    enum { has_pending = 1u, has_checkpoint = 2u, has_battery = 4u };
    enum { has_expected = 1u, has_stage = 2u, has_marker = 4u, has_previous = 8u };
    PriorSave prior = {.binding = binding};
    unsigned char *bundle = malloc(HC_DIRECT_PAIR_MAX);
    if (!bundle) return -1;
    size_t length = 0;
    unsigned char marker[HC_DIRECT_COMMIT_BYTES];
    HCLaunchRequest request;
    if (hc_direct_pair_collect(&s->current,binding,checkpoint,2,bundle,HC_DIRECT_PAIR_MAX,&length) ||
        memcmp(pending+8,bundle+8,HC_LAUNCH_REQUEST_SIZE) ||
        hc_launch_request_decode(pending+8,HC_LAUNCH_REQUEST_SIZE,&request) ||
        hc_direct_commit_encode(&request,pending+115,bundle,length,marker)) goto done;
    int work = s->current.workspace;
    if (directory_entries(s, work, checkpoint_names, 4, &at_checkpoint, NULL)) goto done;
    if (at_checkpoint & has_previous) {
        /* A remaining stage could still be an unpublished replacement. */
        if (at_checkpoint & has_stage) { errno = EBUSY; goto done; }
        prior.bytes = malloc(HC_DIRECT_PAIR_MAX);
        if (!prior.bytes ||
            hc_direct_pair_collect(&s->prior, binding, checkpoint, 0, prior.bytes,
                                   HC_DIRECT_PAIR_MAX, &prior.length)) goto done;
        if (!memcmp(pending + 8, prior.bytes + 8, HC_LAUNCH_REQUEST_SIZE)) {
            errno = EBUSY; goto done;
        }
    }
    if (directory_entries(s, root, root_names, 3, &at_root, prior.bytes ? &prior : NULL)) goto done;
    if ((at_root & (has_pending | has_checkpoint)) != (has_pending | has_checkpoint)) {
        errno = EBUSY; goto done;
    }
    if (prior.bytes) {
        if (!(at_root & has_battery) || !prior.matched ||
            same_entry(work, "previous", s->prior.file) ||
            hc_verify_checkpoint_file(s->prior.file, binding->owner, prior.bytes, prior.length)) {
            errno = EBUSY; goto done;
        }
        at_checkpoint &= ~has_previous;
    }
    if (hc_verify_checkpoint_file(s->current.file,binding->owner,bundle,length) ||
        hc_verify_checkpoint_file(s->record.file,binding->owner,pending,HC_DIRECT_PENDING_BYTES) ||
        same_entry(root,checkpoint,work) || same_entry(work,"expected.bundle",s->current.file) ||
        same_entry(root,pending_name,s->record.workspace) ||
        same_entry(s->record.workspace,"session.pending",s->record.file) ||
        fsync(work) || hc_direct_save_binding_recheck(binding)) goto done;

    int published = (at_root & has_battery) != 0;
    if (!published) {
        if (at_checkpoint != (has_expected|has_stage)) { errno = EBUSY; goto done; }
        s->commit.expected = open_private_file(work,"save.tmp",O_RDWR,binding->owner,1);
        if (s->commit.expected < 0 ||
            complete_prefix(work,"save.tmp",s->commit.expected,binding->owner,bundle,length)) goto done;
        /* A new name cannot overwrite an existing save. If interrupted after
         * linking, the next attempt recognizes the two names of this inode. */
        if (linkat(work,"save.tmp",root,"battery.bundle",0)) goto done;
    } else if (at_checkpoint != has_expected && at_checkpoint != (has_expected|has_stage) &&
               at_checkpoint != (has_expected|has_marker)) {
        errno = EBUSY; goto done;
    }
    if (at_checkpoint & has_stage) {
        struct stat dest, temp;
        if (fstatat(root,"battery.bundle",&dest,AT_SYMLINK_NOFOLLOW) ||
            fstatat(work,"save.tmp",&temp,AT_SYMLINK_NOFOLLOW) ||
            !S_ISREG(dest.st_mode) || (dest.st_mode & 07777) != 0600 || dest.st_uid != binding->owner ||
            dest.st_dev != temp.st_dev || dest.st_ino != temp.st_ino || dest.st_nlink != 2 ||
            dest.st_size != (off_t)length) { errno = EBUSY; goto done; }
        if (s->commit.expected < 0)
            s->commit.expected = open_private_file(work,"save.tmp",O_RDONLY,binding->owner,2);
        if (s->commit.expected < 0 || same_entry(work,"save.tmp",s->commit.expected) ||
            same_entry(root,"battery.bundle",s->commit.expected)) goto done;
        /* On retry verify both links' shared contents before removing the
         * staging name. hc_verify_checkpoint_file expects one link. */
        if (verify_prefix(s->commit.expected,bundle,length)) goto done;
        if (fsync(root) || unlinkat(work,"save.tmp",0) || fsync(work)) goto done;
    }
    if (s->commit.expected < 0)
        s->commit.expected=open_private_file(root,"battery.bundle",O_RDONLY,binding->owner,1);
    if (s->commit.expected < 0 || same_entry(root,"battery.bundle",s->commit.expected) ||
        hc_verify_checkpoint_file(s->commit.expected,binding->owner,bundle,length) ||
        fsync(root) || fsync(work)) goto done;
    if (at_checkpoint & has_marker)
        s->commit.marker=open_private_file(work,"commit.ok",O_RDWR,binding->owner,1);
    else
        s->commit.marker=hc_create_checkpoint_file(work,binding->owner,"commit.ok");
    if (s->commit.marker < 0 ||
        complete_prefix(work,"commit.ok",s->commit.marker,binding->owner,marker,sizeof marker) ||
        fsync(work) || hc_direct_save_binding_recheck(binding)) goto done;
    result=0;
done: {
        int error=errno;
        free(prior.bytes);
        free(bundle);
        if (hc_direct_pair_recovery_close(&s->prior) || hc_direct_commit_close(&s->commit) || hc_direct_pair_recovery_close(&s->current)) return -1;
        errno=error;
        return result;
    }
}

int hc_direct_finish_committed(HCDirectCompletedSession *s, HCDirectSaveBinding *binding) {
    HCDirectPendingInventoryEntry entry;
    size_t count = 0;
    if (!s || !binding || !binding->ready || s->scan != -1 || s->record.workspace != -1 ||
        s->current.workspace != -1 || s->prior.workspace != -1 || s->commit.workspace != -1) { errno = EINVAL; return -1; }
    if (hc_direct_pending_inventory(&s->inventory, binding, &entry, 1, &count)) return -1;
    if (!count) return 0;
    if (entry.record_state != 1 || entry.record_bytes != HC_DIRECT_PENDING_BYTES) { errno = EBUSY; return -1; }
    unsigned char pending[HC_DIRECT_PENDING_BYTES];
    const char *record_names[] = {"session.pending"};
    unsigned records = 0;
    if (hc_direct_pending_collect(&s->record, binding, entry.workspace, pending) ||
        directory_entries(s, s->record.workspace, record_names, 1, &records, NULL)) return -1;
    if (records != 1) { errno = EBUSY; return -1; }
    /* The collector has verified the 32-hex nonce in the name against the record. */
    char checkpoint[44], finished[42];
    snprintf(checkpoint, sizeof checkpoint, "checkpoint-%s", entry.workspace + 8);
    snprintf(finished, sizeof finished, "finished-%s", entry.workspace + 8);
    if (hc_direct_commit_check(&s->commit, binding, checkpoint)) {
        if (finish_publication(s,binding,entry.workspace,pending,checkpoint) ||
            hc_direct_commit_check(&s->commit,binding,checkpoint)) return -1;
    }
    unsigned char *bundle = malloc(HC_DIRECT_PAIR_MAX);
    if (!bundle) return -1;
    size_t length = 0;
    int root = binding->dirs[4], result = -1;
    struct stat existing;
    if (hc_direct_pair_collect(&s->current, binding, checkpoint, 3, bundle, HC_DIRECT_PAIR_MAX, &length)) goto done;
    /* Both formats carry the complete launch frame at offset 8. A checkpoint
     * for a different session of this very same ROM is insufficient. */
    if (memcmp(pending + 8, bundle + 8, HC_LAUNCH_REQUEST_SIZE)) { errno = EBUSY; goto done; }
    if (hc_verify_checkpoint_file(s->commit.expected, binding->owner, bundle, length) ||
        hc_verify_checkpoint_file(s->current.file, binding->owner, bundle, length) ||
        hc_verify_checkpoint_file(s->record.file, binding->owner, pending, sizeof pending) ||
        same_entry(root, "battery.bundle", s->current.file) ||
        same_entry(root, checkpoint, s->commit.workspace) ||
        same_entry(s->commit.workspace, "expected.bundle", s->commit.expected) ||
        same_entry(s->commit.workspace, "commit.ok", s->commit.marker) ||
        same_entry(root, entry.workspace, s->record.workspace) ||
        same_entry(s->record.workspace, "session.pending", s->record.file) ||
        hc_direct_save_binding_recheck(binding)) goto done;
    if (fstatat(root, finished, &existing, AT_SYMLINK_NOFOLLOW) == 0) { errno = EEXIST; goto done; }
    if (errno != ENOENT) goto done;
    /* All cooperating actors share the private parent lock. One rename keeps
     * the complete evidence together on either side of a crash. A fresh open
     * syncs the parent before reading it again. No save bytes are replaced. */
    if (fsync(s->commit.marker) || fsync(s->commit.workspace) || fsync(root) ||
        renameat(root, entry.workspace, root, finished) || fsync(root) ||
        same_entry(root, finished, s->record.workspace)) goto done;
    result = 0;
done: {
        int error = errno;
        free(bundle);
        errno = error;
        return result;
    }
}
