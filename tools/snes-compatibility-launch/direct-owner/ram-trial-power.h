#ifndef HC_RAM_TRIAL_POWER_H
#define HC_RAM_TRIAL_POWER_H
#include "stock-power-input.h"
#include <sys/types.h>
/* RAM-only experiment: no persistent game data may depend on this child.
 * Caller must be the sole child reaper in a single-threaded supervisor. The
 * callback is invoked only after the owned child is reaped. */
int hc_ram_trial_power_step(HCStockPowerInput *, pid_t child,
                            int (*poweroff)(void *), void *context);
#endif
