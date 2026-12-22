#ifndef HC_DIRECT_SAVE_COMMIT_H
#define HC_DIRECT_SAVE_COMMIT_H
#include "direct-save-binding.h"
#include "direct-save-load.h"
#include <stddef.h>
#include <stdint.h>
#define HC_DIRECT_COMMIT_BYTES 88u
/* The checksum is not authentication. Only a trusted publisher may create a
 * marker after the bundle and directories have been durably verified. Caller
 * holds exclusive ownership of the complete hierarchy and descriptor table. */
int hc_direct_commit_encode(const HCLaunchRequest *,const uint8_t nonce[16],const void *,size_t,unsigned char out[HC_DIRECT_COMMIT_BYTES]);
/* Returns 0 only for a verified local marker; any other result blocks startup.
 * Retained fds must be closed/retried with hc_direct_commit_close, including
 * after failure. A valid marker does not prove gameplay, prevent rollback or
 * authorize deleting the retained snapshot. */
int hc_direct_commit_check(HCDirectCommitCheck *,HCDirectSaveBinding *,const char *workspace);
/* Compare with the evidence held by a successful check. Accumulate a match
 * across the checked history without treating read errors as mismatches. */
int hc_direct_commit_matches(HCDirectCommitCheck *, const unsigned char *, size_t, int *matches);
int hc_direct_commit_close(HCDirectCommitCheck *);
#endif
