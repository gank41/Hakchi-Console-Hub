#ifndef HC_DIRECT_SAVE_PAIR_PUBLISH_H
#define HC_DIRECT_SAVE_PAIR_PUBLISH_H
#include "direct-save-binding.h"
#include "direct-save-load.h"
#include "autosave_target.h"
struct HCDirectPendingSession;

typedef struct {HCAutosaveTarget target;int sram,rtc,evidence,marker,old_save,preparing_workspace,preparing_temp;char workspace[44];HCDirectSaveLoadPair check;} HCDirectPairPublish;
#define HC_DIRECT_PAIR_PUBLISH_INITIALIZER {HC_AUTOSAVE_TARGET_INITIALIZER,-1,-1,-1,-1,-1,-1,-1,{0},HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER}
#define HC_DIRECT_SKIP_UNCHANGED 4u
/* Offline candidate. The caller authenticates the session, the core, the
 * selected ROM actually consumed by the player, and the two profile filenames;
 * proves all writers stopped; handles every older ambiguous recovery record;
 * supplies a fresh cryptographically random nonce, and exclusively controls
 * the directories, paths and descriptor table.
 * required_mask says which files existed on session load (1 SRAM, 2 RTC): a
 * missing required file is failure. A clean process exit is not evidence of
 * a complete player save. HC_DIRECT_SKIP_UNCHANGED optionally avoids a new
 * checkpoint only if both regions match a validated committed snapshot.
 * 0 means published and verified, 1 means no files, 2 means unchanged,
 * and negative values preserve any prior snapshot and report uncertainty as
 * in hc_autosave_publish. After verified publication a synced local marker
 * allows validated repeat sessions; all older checkpoint files are retained.
 * `workspace` reports its name and must be retained for inspection.
 * Keep the state and retry close on failure; never silently delete evidence.
 * The candidate-specific preparation and publication paths retain acquired
 * descriptors for retry. This is not a production or console-tested path.
 * Legacy battery.srm/rtc remain untouched and are not a recovery decision. */
int hc_direct_pair_publish(HCDirectPairPublish *,HCDirectSaveBinding *,int profile,unsigned required_mask,const uint8_t nonce[16],int wait_status);
/* A live owner may publish while holding exactly its own verified pending
 * record. Other pending or unresolved records remain blockers. */
int hc_direct_pair_publish_with_pending(HCDirectPairPublish *,HCDirectSaveBinding *,int profile,unsigned required_mask,const uint8_t nonce[16],int wait_status,struct HCDirectPendingSession *);
/* Retain stable observed regions after a reaped abnormal exit. This writes an
 * checksummed uncertain.meta with the session, nonce, required/observed masks,
 * exit outcome and optional bundle digest, plus an uncertain.bundle when
 * data exists; it never changes battery.bundle or commits it. The checksum
 * detects corruption and is not authentication.
 * The caller must prove all writers stopped and keep the profile if this
 * fails. The retained bytes are not proof of a completed game save. The
 * caller's recovery flow must inspect and resolve the checkpoint explicitly.
 * The required mask records what was loaded; missing regions are recorded, not
 * silently treated as complete. 0 means the observation record was retained,
 * including an observation with no files; negative means failure.
 * Keep state for retryable close exactly as for normal publication. */
int hc_direct_pair_retain_uncertain(HCDirectPairPublish *,HCDirectSaveBinding *,int profile,unsigned required_mask,const uint8_t nonce[16],int wait_status);
int hc_direct_pair_publish_close(HCDirectPairPublish *);
#endif
