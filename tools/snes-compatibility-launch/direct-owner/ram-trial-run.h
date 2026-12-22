#ifndef HC_RAM_TRIAL_RUN_H
#define HC_RAM_TRIAL_RUN_H
#include "stock-power-input.h"
#include <sys/types.h>
/* RAM-only, single-threaded sole reaper. Waits for power even after the child
 * exits. Returns 1 after the callback or -1 on an observation/shutdown failure.
 * On failure, the owner must check waitpid before signaling or reaping the child:
 * the child may already have been reaped by a failed callback. */
int hc_ram_trial_run(HCStockPowerInput *, pid_t child, int (*poweroff)(void *), void *context);
#endif
