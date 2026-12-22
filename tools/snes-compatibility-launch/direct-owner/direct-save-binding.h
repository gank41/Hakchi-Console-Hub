#ifndef HC_DIRECT_SAVE_BINDING_H
#define HC_DIRECT_SAVE_BINDING_H
#include "launch-request.h"
#include <sys/stat.h>

/* A separate namespace for the pinned Hakchi 1.1d Snes9x 2010 core; it must
 * not silently reuse saves associated with a different compatibility core. */
#define HC_DIRECT_SAVE_CORE_SHA256 "1f591a28ed57bc9ccee389a8468991878be481fdd1abffe3b40f52cae2deb0e7"
#define HC_DIRECT_SAVE_ENGINE "hakchi-snes9x2010-1.1d-" HC_DIRECT_SAVE_CORE_SHA256
typedef struct {
 int started,parent_ready,ready,dirs[5],ancestors[64],rom_fd,rom_dir;size_t ancestor_count;uid_t owner;HCLaunchRequest request;
 struct stat rom_snapshot;char ancestor_names[63][256],rom_name[69],sram_name[69],rtc_name[69];
 char profiles_path[1024],identity[1024];
 struct HCDirectVerifiedROM *verified_rom;
} HCDirectSaveBinding;
#define HC_DIRECT_SAVE_BINDING_INITIALIZER {.dirs={-1,-1,-1,-1,-1},.rom_fd=-1,.rom_dir=-1}

/* Candidate only. Caller authenticates the game selected by the menu, checks
 * the running core against HC_DIRECT_SAVE_CORE_SHA256, and ensures the held
 * ROM is the exact file the player will consume. rom_name must be the
 * request's lowercase SHA-256 followed by .sfc or .smc, as in sync storage.
 * In the frontend's private save directory, sram_name and rtc_name use the
 * held ROM descriptor number as their basename. The durable save parent is
 * still bound to the selected game and ROM digest. The caller must configure
 * the frontend to save in that private directory and preserve that descriptor.
 * Caller
 * owns/excludes writers from these directories, their ancestors, and the
 * descriptor table throughout use and cleanup.
 * After verifying the ROM, this creates missing game save directories without
 * replacing existing entries. An interrupted preparation may leave empty
 * directories; a later attempt checks and syncs them again. All retained
 * descriptors remain in binding on failure and must be closed
 * with hc_direct_save_binding_close, retrying any failed close. This does not
 * initialize a console session, resolve recovery or authorize a launch. */
int hc_direct_save_binding_prepare(HCDirectSaveBinding *,int profiles,const char *profiles_path,
                                   int rom_directory,const char *rom_name,const HCLaunchRequest *,uid_t);
/* Read-only game/ROM-scoped directory binding for recovery after the staged
 * ROM has gone away. The request and profiles root still require independent
 * authentication; this is evidence, not permission to restore or delete. */
int hc_direct_save_parent_prepare(HCDirectSaveBinding *,int profiles,const char *profiles_path,const HCLaunchRequest *,uid_t);
int hc_direct_save_parent_recheck(HCDirectSaveBinding *);
int hc_direct_save_binding_recheck(HCDirectSaveBinding *);
int hc_direct_save_binding_close(HCDirectSaveBinding *);
#endif
