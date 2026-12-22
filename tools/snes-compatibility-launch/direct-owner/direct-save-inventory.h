#ifndef HC_DIRECT_SAVE_INVENTORY_H
#define HC_DIRECT_SAVE_INVENTORY_H
#include "direct-save-binding.h"
#include <stddef.h>
#include <stdint.h>

typedef struct {
 char workspace[44];int previous_present,staged_present,intended_present,uncertain_present,uncertain_meta_present,commit_present,previous_is_current,previous_is_bundle_current;
 uint64_t previous_bytes,staged_bytes,intended_bytes,uncertain_bytes,uncertain_meta_bytes,commit_bytes;
 int is_pending_session,pending_record_present;uint64_t pending_record_bytes;
} HCDirectSaveCheckpoint;
typedef struct {int current_present,bundle_present;uint64_t current_bytes,bundle_bytes;} HCDirectSaveInventorySummary;
typedef struct {int scan,workspace;} HCDirectSaveInventory;
typedef struct {char workspace[41];int record_state;uint64_t record_bytes;} HCDirectPendingInventoryEntry;
#define HC_DIRECT_SAVE_INVENTORY_INITIALIZER {-1,-1}

/* Read-only metadata about candidate checkpoints in an authenticated game's
 * held directory. The caller authenticates the game/ROM binding and excludes
 * concurrent writers and descriptor-table reuse throughout the call and any
 * close retry. Results are not a complete inventory of each workspace, proof
 * of file contents, record type or durability, or permission to restore/delete
 * anything. Pending workspace payloads can be legacy SRAM or a paired bundle;
 * the metadata does not decide which one is authoritative. An
 * uncertain.bundle records only a stable observation after an abnormal exit;
 * its presence does not establish a complete or newer save.
 * A pending-session entry reports only the name and metadata, including a
 * missing record from an interrupted creation or cleanup. It does not verify
 * the record's contents or establish which save, if any, can be restored.
 * Output buffers and state must not overlap. Neither output nor count is
 * changed on failure. Any still-owned descriptor
 * remains in state and must be closed with hc_direct_save_inventory_close. */
int hc_direct_save_inventory(HCDirectSaveInventory *,HCDirectSaveBinding *,HCDirectSaveCheckpoint *,size_t,
                             size_t *,HCDirectSaveInventorySummary *);
int hc_direct_save_inventory_close(HCDirectSaveInventory *);
/* Read-only pending-name discovery independent of unrelated save/checkpoint
 * contents. State 0 is a missing record, 1 is a regular bounded record, and 2
 * is an unsafe or oversized entry. No state authorizes recovery. The same
 * exclusive-writer and retained-descriptor rules above apply. */
int hc_direct_pending_inventory(HCDirectSaveInventory *,HCDirectSaveBinding *,HCDirectPendingInventoryEntry *,size_t,size_t *);
#endif
