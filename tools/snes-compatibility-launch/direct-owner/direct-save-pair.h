#ifndef HC_DIRECT_SAVE_PAIR_H
#define HC_DIRECT_SAVE_PAIR_H
#include "launch-request.h"
#include <stddef.h>

/* Candidate format: one integrity-checked snapshot for a selected game/ROM
 * and pinned core. It is not authorization, a recovery journal, or proof
 * that the player completed its final write. Input/output buffers must not
 * overlap. The unkeyed SHA-256 detects corruption; it authenticates nothing.
 * Decode matches game and ROM against the expected request, but the stored
 * session/epoch are historical and may differ from the current request.
 * A successful decode returns views into the supplied immutable buffer;
 * callers retain the buffer. At least one region must be present. */
#define HC_DIRECT_PAIR_HEADER 219u
#define HC_DIRECT_PAIR_REGION_MAX 131072u
#define HC_DIRECT_PAIR_MAX (HC_DIRECT_PAIR_HEADER + 2u*HC_DIRECT_PAIR_REGION_MAX)
typedef struct {HCLaunchRequest request;const unsigned char *sram,*rtc;size_t sram_size,rtc_size;} HCDirectSavePairView;
int hc_direct_pair_encode(const HCLaunchRequest *,const void *,size_t,const void *,size_t,void *,size_t,size_t *);
int hc_direct_pair_decode(const void *,size_t,const HCLaunchRequest *,HCDirectSavePairView *);

/* Integrity-only metadata for a retained abnormal-exit observation. Observed
 * marks nonempty regions; empty marks existing zero-byte regions, and a bit
 * absent from both was not found. The masks must not overlap. The
 * supplied nonce must be the checkpoint's authenticated name. SHA-256 binds
 * the metadata and optional pair but does not authenticate either record. */
#define HC_DIRECT_UNCERTAIN_BYTES 199u
typedef struct {HCLaunchRequest request;unsigned required,observed,empty;int signaled,code;} HCDirectUncertainView;
int hc_direct_uncertain_encode(const HCLaunchRequest *,const unsigned char nonce[16],unsigned required,unsigned empty,int wait_status,
                               const void *bundle,size_t bundle_size,unsigned char out[HC_DIRECT_UNCERTAIN_BYTES]);
int hc_direct_uncertain_decode(const void *,size_t,const HCLaunchRequest *,const unsigned char nonce[16],
                               const void *bundle,size_t bundle_size,HCDirectUncertainView *);
#endif
