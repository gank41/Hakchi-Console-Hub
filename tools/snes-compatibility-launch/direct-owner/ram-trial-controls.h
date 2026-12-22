#ifndef HC_RAM_TRIAL_CONTROLS_H
#define HC_RAM_TRIAL_CONTROLS_H
#include "stock-power-input.h"
#include "stock-reset-input.h"
#include <sys/types.h>
/* RAM-only prototype. Caller is single-threaded sole reaper and owns both
 * authenticated input streams. pending_power must start at 0 and is retained
 * on errors; caller must not discard it or abandon an unreaped child. A RESET
 * callback must independently coordinate the still-open power stream with its
 * next owner; a point-in-time check alone cannot make handoff safe.
 * Returns 0 for no action, 1 for power, 2 for RESET, -1 on uncertainty. */
/* On return from an action, status contains the actual reaped child wait
 * status. -1 means no status was collected; callers must check the result. */
int hc_ram_trial_controls_step_with_status(HCStockPowerInput *,HCStockResetInput *,pid_t,int *pending_power,
                                           int (*poweroff)(void *),int (*reset)(void *),void *,int *status);
int hc_ram_trial_controls_step(HCStockPowerInput *,HCStockResetInput *,pid_t,int *pending_power,
                               int (*poweroff)(void *),int (*reset)(void *),void *);
/* RAM trial only: begin the menu transition before stopping the game. If power
 * arrives after begin, poweroff owns the already-started transition. */
int hc_ram_trial_controls_step_with_reset_transition(HCStockPowerInput *,HCStockResetInput *,pid_t,int *,
                                                      int (*poweroff)(void *),int (*begin_reset)(void *),
                                                      int (*finish_reset)(void *),void *,int *status);
/* RESET is requested by the parent manager's SIGTERM, rather than by a second
 * reader of the physical RESET button. A queued power-off still takes priority. */
int hc_ram_trial_controls_step_with_signaled_reset(HCStockPowerInput *,pid_t,int *,int requested,
                                                   int (*poweroff)(void *),int (*begin_reset)(void *),
                                                   int (*finish_reset)(void *),void *,int *status);
#endif
