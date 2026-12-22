#ifndef HC_DIRECT_SAVE_BOUND_H
#define HC_DIRECT_SAVE_BOUND_H
#include "direct-save-binding.h"
#include "direct-save-load.h"
struct HCDirectPendingSession;

/* Offline candidate startup. The caller authenticates the menu selection,
 * core, profile and eventual player arguments and excludes all competing
 * writers and descriptor-table reuse. A failed call may retain descriptors
 * and partial profile files; do not launch with that profile. The caller
 * must close the pair, retrying close failures. This neither publishes changes
 * nor authorizes console installation or resolves interrupted recovery. */
int hc_direct_save_load_bound(HCDirectSaveLoadPair *,HCDirectSaveBinding *,int profile);
/* Verify the current bundle and all checkpoints without writing files. Set
 * unchanged only when a completed checkpoint supports the current bytes and
 * both data regions match. Missing or legacy-only data is not unchanged.
 * The same exclusive-access and retained-descriptor rules apply. */
int hc_direct_save_current_unchanged(HCDirectSaveLoadPair *,HCDirectSaveBinding *,const void *,size_t,const void *,size_t,int *);
/* As above, but one independently held and rechecked live-session marker may
 * be present. Every other pending or unresolved record still blocks. */
int hc_direct_save_current_unchanged_with_pending(HCDirectSaveLoadPair *,HCDirectSaveBinding *,const void *,size_t,const void *,size_t,struct HCDirectPendingSession *,int *);
#endif
