#ifndef HC_TRIAL_PROFILE_INSPECTOR_H
#define HC_TRIAL_PROFILE_INSPECTOR_H
#include "trial_sram_observer.h"
/* Diagnostic only: caller must establish tmpfs ancestry and stop writers.
 * Neither this observation nor a matching hash permits publishing a save. */
int hc_trial_profile_inspect(int tempfd, const char *nonce, uid_t owner, bool descriptor_save, HCTrialSRAMObservation *out);
#endif
