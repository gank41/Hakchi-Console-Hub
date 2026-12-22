#ifndef HC_DIRECT_PENDING_SESSION_H
#define HC_DIRECT_PENDING_SESSION_H
#include "direct-save-binding.h"
#include "direct-save-commit.h"
#include <stdint.h>
#include <sys/stat.h>

#define HC_DIRECT_PENDING_BYTES 163u
typedef struct HCDirectPendingSession {
 int dir,record,scan,started,ready,file_removed,dir_removed;
 char name[41];unsigned char expected[HC_DIRECT_PENDING_BYTES];struct stat parent,directory;HCDirectCommitCheck check;
} HCDirectPendingSession;
#define HC_DIRECT_PENDING_SESSION_INITIALIZER {.dir=-1,.record=-1,.scan=-1,.check=HC_DIRECT_COMMIT_CHECK_INITIALIZER}
/* Candidate only. Caller authenticates the binding, has successfully loaded
 * the selected game's save with the existing recovery checks, and owns the per-game lock,
 * excludes all other directory and descriptor-table writers, and retains the
 * binding through every call. Begin syncs a unique blocking record before game
 * release. A failed begin can leave a record that needs recovery. The unkeyed
 * checksum detects corruption; it authenticates no session or game. */
int hc_direct_pending_begin(HCDirectPendingSession *,HCDirectSaveBinding *,const uint8_t nonce[16]);
int hc_direct_pending_recheck(HCDirectPendingSession *,HCDirectSaveBinding *);
/* Only after the caller independently proves no game was launched, or that
 * all writers stopped and final save publication is verified. Never clear on
 * an uncertain outcome. Retry a failed clear with the same binding and state.
 * The verified record is renamed intact and the parent synced before unlink.
 * A stopped cleanup can leave a nonblocking cleared directory. */
int hc_direct_pending_clear(HCDirectPendingSession *,HCDirectSaveBinding *);
/* Closing never removes the record. Retry close failures before reuse. */
int hc_direct_pending_close(HCDirectPendingSession *);
#endif
