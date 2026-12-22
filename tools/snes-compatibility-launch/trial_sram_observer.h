#ifndef HC_TRIAL_SRAM_OBSERVER_H
#define HC_TRIAL_SRAM_OBSERVER_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

/* Read-only diagnostic. The caller must authenticate the open profile
 * directory, its tmpfs ancestry and the game session, and exclude writers.
 * This result does not authorize recovery or save publication. */
typedef struct { int present; size_t size; uint8_t sha256[32]; } HCTrialSRAMObservation;
int hc_trial_sram_observe(int profile, uid_t owner, bool descriptor_save, HCTrialSRAMObservation *out);
#endif
