#ifndef HC_DIRECT_SAVE_LOAD_H
#define HC_DIRECT_SAVE_LOAD_H
#include <sys/types.h>

/* Candidate startup only. Caller authenticates the game, ROM, private parent,
 * profile and SRAM filename, and excludes writers for the entire operation.
 * Copies the held game's battery.srm into an empty private runtime profile:
 * 0 means copied and verified; 1 means no prior save; -1 is failure. Never
 * overwrites the source or an existing profile file. On failure a newly made
 * partial profile file may remain; do not start gameplay using that profile.
 * The caller excludes concurrent descriptor-table reuse throughout loading,
 * close and retries, and retains the state until hc_direct_save_load_close succeeds; an
 * unsuccessful close leaves any still-owned descriptor available for retry.
 * This does not resolve interrupted workspaces or authenticate its caller. */
typedef struct {int source,target,scan;} HCDirectSaveLoad;
#define HC_DIRECT_SAVE_LOAD_INITIALIZER {-1,-1,-1}
int hc_direct_load_sram(HCDirectSaveLoad *,int parent,int profile,uid_t owner,const char *source_name);
int hc_direct_save_load_close(HCDirectSaveLoad *);

typedef struct {int workspace,marker,expected,scan;} HCDirectCommitCheck;
#define HC_DIRECT_COMMIT_CHECK_INITIALIZER {-1,-1,-1,-1}
typedef struct {HCDirectSaveLoad sram,clock;int sram_present,clock_present;HCDirectCommitCheck commit;} HCDirectSaveLoadPair;
#define HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER {HC_DIRECT_SAVE_LOAD_INITIALIZER,HC_DIRECT_SAVE_LOAD_INITIALIZER,0,0,HC_DIRECT_COMMIT_CHECK_INITIALIZER}
/* Candidate startup only, with the same authentication, exclusive-writer and
 * descriptor-table obligations as hc_direct_load_sram. The two output names
 * must have the same basename and .srm/.rtc suffixes. It copies battery.srm
 * and battery.rtc independently into an initially empty private profile.
 * A return of 0 includes the valid cases where either or both files are absent;
 * the presence fields describe the copies made. A failure can leave partial
 * files and owned descriptors: never start the player with that profile, keep
 * this state, and retry close until it succeeds before handling the profile.
 * This function does not publish or recover a matched pair, or prove that
 * existing SRAM and clock files came from the same game session. */
int hc_direct_load_pair(HCDirectSaveLoadPair *,int parent,int profile,uid_t owner,const char *sram_name,const char *clock_name);
int hc_direct_save_load_pair_close(HCDirectSaveLoadPair *);
#endif
