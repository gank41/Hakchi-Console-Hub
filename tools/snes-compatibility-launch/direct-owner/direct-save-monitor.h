#ifndef HC_DIRECT_SAVE_MONITOR_H
#define HC_DIRECT_SAVE_MONITOR_H
#include <stdint.h>
#include <sys/types.h>
#include "stock-power-input.h"
#include "autosave_target.h"

/* Offline candidate. Caller authenticates the selected game and ROM and
 * exclusively owns both opened directories through the entire session. The
 * profile must be private and the source name must be authenticated as this
 * session's SRAM filename. A fresh nonce
 * and absolute identity bind the persistent target. No console installation,
 * source authentication, interrupted-record recovery or user notification is
 * supplied by this bridge. Failure is recorded while the menu handoff proceeds
 * so that an earlier good save is not sacrificed to a shutdown error.
 * save_result is 0 for a published save, 1 when no save file was present,
 * 2 when a paired callback verified unchanged data, or negative on failure;
 * save_errno and workspace explain failures. Caller
 * excludes descriptor-table reuse throughout capture and cleanup. If
 * close_errno is nonzero, retain this object and retry closing its target. */
typedef struct {
 int parent,profile;uid_t owner;const char *identity,*source_name;uint8_t nonce[16];
 int finalized,save_result,save_errno,close_errno;char workspace[44];HCAutosaveTarget target;
 /* Optional candidate callback owns its own publication state and retryable
  * descriptors. The caller must authenticate it and retain its evidence. */
 int (*publish_pair)(void *,int wait_status);
 int (*before_reset)(void *),(*return_to_menu)(void *),(*poweroff)(void *);void *context;
} HCDirectSaveMonitor;

int hc_direct_save_monitor_step(HCDirectSaveMonitor *,HCStockPowerInput *,pid_t,int *,int);
/* After the caller itself reaps the owned player, record its real wait status
 * without reporting a menu handoff. Retain the profile on any save error. */
int hc_direct_save_monitor_capture_reaped(HCDirectSaveMonitor *,int);
#endif
