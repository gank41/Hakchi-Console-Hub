#ifndef HC_DIRECT_SAVE_HANDOFF_H
#define HC_DIRECT_SAVE_HANDOFF_H
#include <stdint.h>
#include <sys/types.h>
#include "autosave_target.h"

/* Candidate for a stopped direct-player session. The caller must authenticate
 * the selected game and ROM, hold exclusive access to its private directory,
 * prove all player writers have stopped, and supply a fresh random nonce.
 * The opened source must be that session's SRAM, not a suspend state. This
 * function does not authenticate those facts or resolve old recovery records.
 * The old save is retained in workspace/previous. A nonempty workspace output
 * can remain on any failure after preparation and must not be silently removed.
 * On successful preparation, the caller owns target and must close it; a close
 * failure retains the target for retry. Success means byte-verified publication,
 * not proof of gameplay correctness. */
int hc_direct_save_handoff(int parent, int source, uid_t owner,
                           const char *identity, const uint8_t nonce[16],
                           int wait_status, HCAutosaveTarget *target, char workspace[44]);
#endif
