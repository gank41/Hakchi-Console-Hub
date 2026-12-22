#ifndef HC_RAM_TRIAL_FAILURE_WATCH_H
#define HC_RAM_TRIAL_FAILURE_WATCH_H
#include "stock-power-input.h"
/* RAM-only fallback: caller has stopped/reaped its owned foreground children,
 * and the surrounding startup has verified that all mutable game/menu data
 * resides in RAM. An OFF latch is never cleared. read_switch returns 0 for
 * verified OFF, 1 for ON, or -1 when unknown. input may be NULL
 * when the input device could not be opened; sysfs remains the fallback. */
int hc_ram_failure_watch(HCStockPowerInput *,int *pending,int (*read_switch)(void *),int (*poweroff)(void *),void *);
#endif
