#ifndef HC_RAM_TRIAL_OWNER_H
#define HC_RAM_TRIAL_OWNER_H
#include "stock-power-input.h"
#include <sys/types.h>
/* RAM-only, single-threaded sole child owner. A -2 result leaves *unreaped
 * set to an owned PID that has not been confirmed reaped: the caller must stay
 * alive and retain ownership, never hand it to an unrelated reaper. For 1 or
 * -1, *unreaped is zero. The supplied PID file is fresh and private. */
/* For a single-threaded post-fork child, preserve only standard descriptors
 * and the specified exec-handshake writer. */
int hc_ram_trial_close_extra_fds(int preserve);
/* monitor must not fork any additional children. It must return 1 or 2 only
 * after reaping the supplied game child; a later menu launch must occur after
 * the owner returns, while the caller continues owning the power stream. */
int hc_ram_trial_owner_with_monitor(HCStockPowerInput *,const char *,char *const [],int,
                                    int (*monitor)(pid_t,void *),void *,pid_t *);
#ifdef HC_OWNER_LOCK_INHERIT
/* The caller retains the locked directory and its matching CLOEXEC lock fd.
 * The child inherits the same lock across exec; this protects against owner
 * death only while the player keeps that descriptor open. It does not prove
 * the real player or its descendants retain it, or authorize console use. */
int hc_ram_trial_owner_with_monitor_locked(HCStockPowerInput *,const char *,char *const [],int,
                                           int (*monitor)(pid_t,void *),void *,pid_t *,int,int);
/* On failure after a completed exec handshake, report only a status this
 * owner actually reaped. The callback runs under the held save lock before
 * returning the original error; it must not claim a successful handoff. The
 * output records handshake completion only, not player authentication. The
 * caller must separately ensure every profile writer, including descendants,
 * has stopped before publishing; a clean direct-child exit is insufficient. */
int hc_ram_trial_owner_with_monitor_locked_capture(HCStockPowerInput *,const char *,char *const [],int,
                                           int (*monitor)(pid_t,void *),void *,pid_t *,int,int,void (*after_stop)(int,void *),void *after_context,int *capture_eligible);
/* The borrowed, read-only ROM and private profile directory descriptors stay
 * open across child exec. The caller authenticates the ROM, ensures the player
 * consumes it and uses the profile, and retains the binding and lock. */
int hc_ram_trial_owner_with_monitor_locked_rom_capture(HCStockPowerInput *,const char *,char *const [],int,
                                           int (*monitor)(pid_t,void *),void *,pid_t *,int,int,int,int,void (*after_stop)(int,void *),void *after_context,int *capture_eligible);
/* Additionally preserve a verified, private, read-only unlinked config file.
 * The caller authenticates its bytes and holds it until the child is reaped. */
int hc_ram_trial_owner_with_monitor_locked_config_capture(HCStockPowerInput *,const char *,char *const [],int,
                                           int (*monitor)(pid_t,void *),void *,pid_t *,int,int,int,int,int,void (*after_stop)(int,void *),void *after_context,int *capture_eligible);
#endif
int hc_ram_trial_owner(HCStockPowerInput *, const char *program, char *const argv[],
                       int pidfd, int (*poweroff)(void *), void *context, pid_t *unreaped);
#endif
