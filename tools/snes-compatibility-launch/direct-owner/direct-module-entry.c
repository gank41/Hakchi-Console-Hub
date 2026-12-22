#define _POSIX_C_SOURCE 200809L
#include "direct-module-entry.h"
#include <errno.h>
#include <stdio.h>
#include <string.h>

int hc_direct_module_entry(int argc, const char *const argv[], const char *game,
                          const char *object, HCDirectModuleEntry *out) {
    if (!out || !argv || argc < 2 || argc > 2 + 2 * HC_OPTION_COUNT ||
        !argv[0] || strcmp(argv[0], HC_MODULE_PLAYER) || !argv[1] || !game || strnlen(game,12) != 11 || !object || ((argc-2) % 2) ||
        strnlen(object, 69) != 68) {
        errno = EINVAL;
        return -1;
    }
    /* Share the existing ROM-name, manager option, profile and collision
     * checks. The old supervisor's derived save paths belong to another core
     * and are deliberately not passed to the direct player. */
    const char *args[4 + 2 * HC_OPTION_COUNT] = {"--game", game, "--rom", argv[1]};
    memcpy(args + 4, argv + 2, (size_t)(argc - 2) * sizeof(*argv));
    int used = argc + 2, have_title = 0, have_sram = 0;
    char native[96];
    snprintf(native, sizeof(native), "/var/lib/clover/profiles/0/%s/cartridge.sram", game);
    for (int i = 2; i < argc; i += 2) {
        if (!argv[i]) { errno = EINVAL; return -1; }
        have_title |= !strcmp(argv[i], "--title-code");
        have_sram |= !strcmp(argv[i], "--save-data-backing-file");
    }
    const int capacity = (int)(sizeof(args)/sizeof(*args));
    if (used + 2 * (!have_title + !have_sram) > capacity) { errno = EINVAL; return -1; }
    /* The verified menu is the source of identity. Some Clover launches
     * omit native save hints. Supply canonical metadata to the shared parser
     * only when absent. An explicit mismatch still fails before any I/O. */
    if (!have_title) { args[used++] = "--title-code"; args[used++] = game; }
    if (!have_sram) { args[used++] = "--save-data-backing-file"; args[used++] = native; }
    HCCompatibilityMenuCommand command;
    if (hc_parse_compatibility_menu_command(used, args, &command) ||
        strcmp(command.rom_name, object)) {
        errno = EINVAL;
        return -1;
    }
    if (strcmp(native, command.manager.values[HC_SRAM])) {
        errno = EINVAL;
        return -1;
    }
    HCDirectModuleEntry entry = {.manager = command.manager};
    memcpy(entry.game, command.game, sizeof(entry.game));
    memcpy(entry.object, command.rom_name, sizeof(entry.object));
    *out = entry;
    return 0;
}

int hc_direct_module_prepare(HCDirectSession *session, int argc, const char *const argv[],
                            const char *game, const char *object, int profiles, const char *root,
                            int objects, int profile, HCNonceSequence *nonces, void *context,
                            int (*before)(void *), int (*back)(void *), int (*off)(void *),
                            HCDirectModuleEntry *selected) {
    HCDirectModuleEntry entry;
    HCLaunchRequest request = {.epoch = 1};
    uint8_t nonce[16];
    if (!session || !selected || !nonces || !before || !back || !off) {
        errno = EINVAL;
        return -1;
    }
    if (hc_direct_module_entry(argc, argv, game, object, &entry)) return -1;
    memcpy(request.game, entry.game, sizeof(request.game));
    memcpy(request.digest, entry.object, 64);
    if (hc_nonce_sequence_next(nonces, request.session) || hc_nonce_sequence_next(nonces, nonce) ||
        hc_direct_session_prepare(session, profiles, root, objects, entry.object, &request,
                                  profile, nonce, context, before, back, off)) return -1;
    *selected = entry;
    return 0;
}
