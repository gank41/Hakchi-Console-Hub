#ifndef HC_DIRECT_SAVE_PAIR_RECOVERY_H
#define HC_DIRECT_SAVE_PAIR_RECOVERY_H
#include "direct-save-binding.h"
#include "direct-save-pair.h"
#include "direct-pending-session.h"
#include <stddef.h>

typedef struct {int workspace,file,metadata;} HCDirectPairRecovery;
#define HC_DIRECT_PAIR_RECOVERY_INITIALIZER {-1,-1,-1}
/* Read-only evidence, not authorization or a selection of an authoritative
 * copy. Caller authenticates the game/ROM binding, owns the directory and
 * excludes all competing writers and descriptor-table reuse. Only a named
 * checkpoint's previous (staged=0), save.tmp (staged=1), candidate intended
 * snapshot (staged=2), the current bundle (staged=3), or the unverified
 * post-abnormal-exit observation (staged=4) is read. For staged=4, the
 * checksummed metadata must match the checkpoint nonce and returned bundle.
 * An empty observation has no bundle and uses the separate API below. The
 * snapshot's checksum and game/ROM identity are checked, but its transaction/session correlation
 * is not authenticated. The output
 * and length change only on success and must not overlap each other, state,
 * binding, or workspace. Descriptors belong to state after every call,
 * including success; close state after each call and retry close failures
 * before destroying or reusing it. */
int hc_direct_pair_collect(HCDirectPairRecovery *,HCDirectSaveBinding *,const char *workspace,int staged,void *output,size_t capacity,size_t *length);
/* Read a nonempty abnormal-exit observation and its validated metadata.
 * Neither output is changed on failure. */
int hc_direct_uncertain_collect_pair(HCDirectPairRecovery *,HCDirectSaveBinding *,const char *workspace,void *output,size_t capacity,size_t *length,HCDirectUncertainView *);
/* Return metadata for an observation without a bundle. Caller retains the
 * same exclusions and retries descriptor close exactly as for pair collection.
 * No output is changed on failure; this is not authorization to restore. */
int hc_direct_uncertain_collect_empty(HCDirectPairRecovery *,HCDirectSaveBinding *,const char *workspace,HCDirectUncertainView *);
/* Read one complete pending-session record, bound to the selected game and
 * ROM and to the nonce in its directory name. Historical session IDs may
 * differ. The caller supplies a 163-byte output and the same exclusive
 * ownership and close-retry guarantees as the other collectors. A checksum
 * is not authentication or permission to restore/delete a save. Incomplete
 * records remain visible through inventory but cannot be read with this API. */
int hc_direct_pending_collect(HCDirectPairRecovery *,HCDirectSaveBinding *,const char *workspace,unsigned char output[HC_DIRECT_PENDING_BYTES]);
int hc_direct_pair_recovery_close(HCDirectPairRecovery *);
#endif
