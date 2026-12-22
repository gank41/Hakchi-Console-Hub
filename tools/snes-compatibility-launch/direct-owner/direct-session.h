#ifndef HC_DIRECT_SESSION_H
#define HC_DIRECT_SESSION_H
#include "direct-save-binding.h"
#include "direct-save-load.h"
#include "direct-save-monitor.h"
#include "direct-save-pair-publish.h"
#include "direct-pending-session.h"
#include "direct-completed-session.h"

typedef struct {
 HCDirectSaveBinding binding;HCDirectSaveLoadPair load;HCDirectPairPublish publish;HCDirectSaveMonitor monitor;HCDirectPendingSession pending;
 HCDirectCompletedSession previous;
 int started,ready,active,stepping,profile,save_lock,publication_close_errno,power_requested,menu_requested,writers_quiesced;unsigned required;void *context,*quiesce_context;HCStockPowerInput *power;
 int (*before_reset)(void *),(*return_to_menu)(void *),(*poweroff)(void *);
 int (*quiesce_writers)(void *);
} HCDirectSession;
#define HC_DIRECT_SESSION_INITIALIZER {.binding=HC_DIRECT_SAVE_BINDING_INITIALIZER,.load=HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER,.publish=HC_DIRECT_PAIR_PUBLISH_INITIALIZER,.pending=HC_DIRECT_PENDING_SESSION_INITIALIZER,.previous=HC_DIRECT_COMPLETED_SESSION_INITIALIZER,.profile=-1,.save_lock=-1}
/* Candidate session owner. The caller authenticates the selected request,
 * player/core, its actual ROM and configuration, generates a fresh nonce,
 * exclusively controls the hierarchy and profile, and retains the borrowed
 * descriptors for the whole session. A game/core/ROM save-directory lock
 * excludes cooperating owners only; other writers still need exclusion.
 * Failure may retain descriptors or
 * partial private profile files; keep the state and retry close. No call
 * establishes console readiness or authorizes a sync or recovery write. */
int hc_direct_session_prepare(HCDirectSession *,int profiles,const char *root,int romdir,const char *rom_name,
                              const HCLaunchRequest *,int profile,const uint8_t nonce[16],void *context,
                              int (*before_reset)(void *),int (*return_to_menu)(void *),int (*poweroff)(void *));
/* Call begin before spawning the player and use session_step, never the
 * embedded monitor directly, while the caller owns that exact child. Do not
 * mutate the session or its callbacks during a step. Close refuses while the
 * child or a callback may be live.
 * The caller must inspect monitor.save_result and publication_close_errno,
 * retain uncertain records, and retry close failures before releasing state. */
int hc_direct_session_begin(HCDirectSession *);
/* Opt-in candidate: create durable recovery evidence before launching. The
 * caller must retain the game lock and exclude all other filesystem writers.
 * A failed begin may leave a blocking record and requires recovery. The
 * callback must return success only after all save writers, including child
 * descendants, have stopped and can no longer write. It is invoked before
 * the snapshot, while the session lock is still held. */
int hc_direct_session_begin_protected(HCDirectSession *,int (*quiesce_writers)(void *),void *context);
/* Call only when the caller has independently proved either that no player
 * was launched, or that every writer including descendants has stopped and
 * final publication succeeded after the quiescence callback succeeded. An
 * ordinary child exit is not such proof.
 * This does not implement or authorize an interrupted-session recovery. */
int hc_direct_session_clear_pending(HCDirectSession *);
int hc_direct_session_step(HCDirectSession *,HCStockPowerInput *,pid_t,int *,int);
/* Only after the caller has confirmed that no child was launched, or that
 * the child was stopped and reaped without a terminal monitor callback. The
 * caller must preserve any uncommitted profile data before releasing it. */
int hc_direct_session_abort_launch(HCDirectSession *);
int hc_direct_session_close(HCDirectSession *);
/* A step returning 2 requests menu return without invoking the callback. The
 * caller inspects the save result, preserves any unsaved profile and recovery
 * evidence, closes the session, then invokes this once while the borrowed
 * power-input object and descriptor remain alive and unchanged. It returns 1
 * if an observed late power event takes priority, 0 on menu handoff, or -1 on
 * error. The next owner must handle events after the final poll. A failed menu
 * callback is ambiguous and must be inspected; this API does not repeat it. */
int hc_direct_session_return_to_menu(HCDirectSession *);
/* A step returning 1 requests power-off without invoking the callback. The
 * caller first inspects the save result, preserves recovery evidence and
 * successfully closes the session, then calls this to power off. The power
 * callback must return failure only when it did not issue the power-off; a
 * reported failure leaves the request available for retry. */
int hc_direct_session_poweroff(HCDirectSession *);
#endif
