#ifndef HC_DIRECT_MODULE_ENTRY_H
#define HC_DIRECT_MODULE_ENTRY_H
#include "arguments.h"
#include "nonce-sequence.h"
#include "direct-session.h"

#define HC_MODULE_PLAYER "/mnt/swifthakchi/hakchi-module/bin/direct-snes9x2010"
#define HC_MODULE_OBJECTS "/var/lib/swifthakchi/snes-v2/objects"

/* The caller supplies the game and object from the verified, active menu
 * placement, independently of the argument vector received from clover-mcp. */
typedef struct {
    char game[12], object[69];
    HCLaunchArguments manager;
} HCDirectModuleEntry;

int hc_direct_module_entry(int argc, const char *const argv[], const char *game,
                          const char *object, HCDirectModuleEntry *out);
/* Open the selected ROM and its isolated, durable save. Leave the session in
 * the caller's hands on failure. No pending record is claimed until the
 * caller has set up the player and called hc_direct_session_begin_protected. */
int hc_direct_module_prepare(HCDirectSession *session, int argc, const char *const argv[],
                            const char *game, const char *object, int profiles, const char *root,
                            int objects, int profile, HCNonceSequence *nonces, void *context,
                            int (*before)(void *), int (*back)(void *), int (*off)(void *),
                            HCDirectModuleEntry *selected);
#endif
