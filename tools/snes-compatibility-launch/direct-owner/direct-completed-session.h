#ifndef HC_DIRECT_COMPLETED_SESSION_H
#define HC_DIRECT_COMPLETED_SESSION_H
#include "direct-save-inventory.h"
#include "direct-save-pair-recovery.h"

typedef struct {
    HCDirectSaveInventory inventory;
    HCDirectPairRecovery record, current, prior;
    HCDirectCommitCheck commit;
    int scan;
} HCDirectCompletedSession;

#define HC_DIRECT_COMPLETED_SESSION_INITIALIZER { .inventory=HC_DIRECT_SAVE_INVENTORY_INITIALIZER, \
    .record=HC_DIRECT_PAIR_RECOVERY_INITIALIZER, .prior=HC_DIRECT_PAIR_RECOVERY_INITIALIZER, .current=HC_DIRECT_PAIR_RECOVERY_INITIALIZER, \
    .commit=HC_DIRECT_COMMIT_CHECK_INITIALIZER, .scan=-1 }

/* Called under the exclusive game lock with the verified ROM and a private
 * save directory. May complete a first save from its verified checkpoint.
 * May also complete a missing receipt for an already published update whose
 * predecessor is intact and previously committed. Never replaces a save.
 * Retires only a sole, fully committed pending session.
 * The caller owns all retained descriptors even on error. */
int hc_direct_finish_committed(HCDirectCompletedSession *, HCDirectSaveBinding *);
int hc_direct_completed_close(HCDirectCompletedSession *);
#endif
