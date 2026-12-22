#ifndef HC_DIRECT_PENDING_COMMAND_H
#define HC_DIRECT_PENDING_COMMAND_H
#include "direct-save-pair-recovery.h"
#include "direct-save-inventory.h"

typedef struct { HCDirectSaveBinding binding; HCDirectPairRecovery recovery; HCDirectSaveInventory inventory; int lock,started; } HCDirectPendingCommand;
#define HC_DIRECT_PENDING_COMMAND_INITIALIZER {.binding=HC_DIRECT_SAVE_BINDING_INITIALIZER,.recovery=HC_DIRECT_PAIR_RECOVERY_INITIALIZER,.inventory=HC_DIRECT_SAVE_INVENTORY_INITIALIZER,.lock=-1}
/* Read exactly one request and workspace, then write one validated record.
 * The caller authenticates the profile root and excludes competing writers;
 * the lock excludes cooperating owners only. No files are created, changed
 * or deleted. Evidence does not authorize recovery or game launch. After any
 * error the caller retains state and retries close before destroying it. */
int hc_direct_pending_observe(HCDirectPendingCommand *,int profiles,const char *root,int input,int output);
/* Read one request and enumerate only pending-session names and record sizes.
 * Count 0xffff means unknown: the hierarchy was absent or disappeared and
 * absence could not be locked against creation. It is never an empty list.
 * Output is bounded and does not establish record contents or authority. */
int hc_direct_pending_list(HCDirectPendingCommand *,int profiles,const char *root,int input,int output);
int hc_direct_pending_command_close(HCDirectPendingCommand *);
#endif
