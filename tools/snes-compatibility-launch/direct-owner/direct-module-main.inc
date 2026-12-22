/* Entry linked only into the persistent module build. clover-mcp starts the
 * checked module dispatcher, which execs this process with the title and ROM
 * from the active, verified desktop. Native saves are never opened here. */
#include "direct-module-entry.h"
#include <dirent.h>
#include <stdlib.h>
#include <sys/prctl.h>
#include <sys/sysmacros.h>
#include <sys/vfs.h>
#include <linux/magic.h>

#define MODULE "/mnt/swifthakchi/hakchi-module"
#define PROFILES "/var/lib/clover/profiles/0"

static int module_manager(void) {
    char name[64], target[128];
    pid_t parent = getppid();
    if (parent <= 1) return 0;
    snprintf(name, sizeof(name), "/proc/%ld/exe", (long)parent);
    ssize_t size = readlink(name, target, sizeof(target));
    static const char manager[] = "/usr/bin/clover-mcp";
    return size == (ssize_t)(sizeof(manager)-1) && !memcmp(target, manager, sizeof(manager)-1)
        && getppid() == parent;
}

/* The owner is single-threaded and starts only the frontend. With the owner
 * registered as a subreaper, ECHILD after its exit covers any surviving
 * grandchildren too. A live writer leaves the recovery record intact. */
static int module_writers_stopped(void *unused) {
    (void)unused;
    int status;
    for (;;) {
        pid_t child = waitpid(-1, &status, WNOHANG);
        if (child > 0 || (child < 0 && errno == EINTR)) continue;
        if (child < 0 && errno == ECHILD) return 0;
        if (!child) errno = EBUSY;
        return -1;
    }
}

typedef struct {
    char path[sizeof("/tmp/hakchi-direct-XXXXXX")];
    int directory;
    int retain;
} ModuleWorkspace;

/* The only removable tree is our freshly created tmpfs directory, after all
 * writers have stopped. Never follow links or cross a mount. Bound traversal
 * even if the emulator has created unexpected cache entries. */
static int remove_temporary_contents(int fd, dev_t device, unsigned depth, unsigned *remaining) {
    if (depth > 8) { errno = ELOOP; return -1; }
    int copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (copy < 0) return -1;
    DIR *stream = fdopendir(copy);
    if (!stream) { close(copy); return -1; }
    int result = -1;
    for (;;) {
        errno = 0;
        struct dirent *entry = readdir(stream);
        if (!entry) { result = errno ? -1 : 0; break; }
        const char *name = entry->d_name;
        if (!strcmp(name,".") || !strcmp(name,"..")) continue;
        if (!*remaining) { errno = E2BIG; break; }
        --*remaining;
        struct stat st;
        if (fstatat(fd,name,&st,AT_SYMLINK_NOFOLLOW) || st.st_dev != device) break;
        if (S_ISDIR(st.st_mode)) {
            int child = openat(fd,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
            if (child < 0) break;
            struct stat held;
            int checked = fstat(child,&held) == 0 && held.st_dev == device && held.st_ino == st.st_ino;
            int error = checked ? remove_temporary_contents(child,device,depth+1,remaining) : -1;
            if (close(child) || error || unlinkat(fd,name,AT_REMOVEDIR)) break;
        } else if (unlinkat(fd,name,0)) break;
    }
    int saved = errno;
    if (closedir(stream)) return -1;
    errno = saved;
    return result;
}

static int module_run(int argc, char **argv, ModuleWorkspace *work) {
    if (argc < 5 || !module_manager() || getuid() || geteuid()) { errno=EACCES; return -1; }
    const char *game = argv[1], *object = argv[2];
    const char *const *args = (const char *const *)(argv + 3);
    HCDirectModuleEntry selected;
    if (hc_direct_module_entry(argc-3, args, game, object, &selected)) return -1;
    /* The direct desktop advertises zero Clover suspend slots. Clover still
     * passes output hints on a fresh launch. Never consume a resume request
     * as a fresh game or write dummy suspend data to the native profile. */
    unsigned resume = (1u<<HC_LOAD)|(1u<<HC_LOAD_TIME)|(1u<<HC_ROLLBACK_IN);
    if (selected.manager.present & resume) { errno=ENOTSUP; return -1; }
    if (hc_ram_menu_term_install() || prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0)) return -1;
    HCStockOpenedPower power = HC_STOCK_OPENED_POWER_INITIALIZER;
    Context ctx = {.power=&power.input, .tracefd=-1, .session=HC_DIRECT_SESSION_INITIALIZER};
    int input = safe_directory("/dev/input");
    if (input < 0 || hc_stock_power_open_named(&power, input, 0, "sunxi-knob", 116, 0)) return -1;
    if (close(input) || hc_transition_init(&ctx.transition, selected.manager.wait_fd,
            selected.manager.start_fd, selected.manager.finish_fd) || hc_transition_before_first_frame(&ctx.transition)) return -1;
    int state = read_switch(NULL);
    if (state < 0) return -1;
    if (!state) return poweroff_console(&ctx);
    if (hc_ram_menu_term_requested()) return begin_reset(&ctx) || finish_reset(&ctx) ? -1 : 0;

    umask(077);
    char *runtime = work->path;
    struct statfs fs;
    if (statfs("/tmp",&fs) || fs.f_type != TMPFS_MAGIC) {errno=EINVAL; return -1;}
    if (!mkdtemp(runtime)) return -1;
    int dir = work->directory = safe_directory(runtime);
    if (dir<0 || mkdirat(dir,"profile",0700)) return -1;
    int profile=openat(dir,"profile",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    int pidfile=openat(dir,"player.pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
    int profiles=safe_directory(PROFILES), objects=safe_directory(HC_MODULE_OBJECTS);
    struct statfs persistent, temporary;
    struct stat profile_stat, object_stat;
    if (profile<0 || pidfile<0 || profiles<0 || objects<0 || unlinkat(dir,"player.pid",0) ||
        fstatfs(profiles,&persistent) || fstatfs(profile,&temporary) || persistent.f_type != EXT2_SUPER_MAGIC ||
        temporary.f_type != TMPFS_MAGIC || fstat(profiles,&profile_stat) || fstat(objects,&object_stat) ||
        profile_stat.st_dev != object_stat.st_dev ||
        setenv("XDG_CACHE_HOME",runtime,1) || setenv("XDG_DATA_HOME",runtime,1)) return -1;

    HCNonceSequence nonces=HC_NONCE_SEQUENCE_INITIALIZER;
    HCNonceEntropyOwner entropy=HC_NONCE_ENTROPY_OWNER_INITIALIZER;
    HCDirectPlayerConfig config=HC_DIRECT_PLAYER_CONFIG_INITIALIZER;
    if (hc_nonce_sequence_init_owned(&nonces,&entropy) ||
        hc_direct_module_prepare(&ctx.session,argc-3,args,game,object,profiles,PROFILES,
                                 objects,profile,&nonces,&ctx,begin_reset,finish_reset,poweroff_console,&selected)) return -1;
    uint8_t nonce[16];
    if (hc_nonce_sequence_next(&nonces,nonce) || hc_direct_player_config_prepare(&config,dir,profile,nonce) ||
        hc_nonce_sequence_destroy(&nonces) || hc_nonce_entropy_close(&entropy)) return -1;
    ctx.player_config=&config;
    HCCandidatePlayerArgs player;
    pid_t child=0;
    if (hc_direct_player_config_recheck(&config) || hc_direct_save_binding_recheck(&ctx.session.binding) ||
        hc_direct_player_session_args(ctx.session.binding.rom_fd, profile, config.fd, ctx.session.binding.sram_name, &player)) return -1;
    const char *video = selected.manager.values[HC_VIDEO];
    if (!*video) player.argv[2]=MODULE "/bin/direct.cfg";
    else if (!strcmp(video,"pixel-perfect")) player.argv[2]=MODULE "/bin/direct-pixel-perfect.cfg";
    else if (!strcmp(video,"keep-aspect-ratio")) player.argv[2]=MODULE "/bin/direct-keep-aspect-ratio.cfg";
    else if (!strcmp(video,"crt-filter")) player.argv[2]=MODULE "/bin/direct-crt-filter.cfg";
    else {errno=EINVAL; return -1;}
    player.argv[5]=MODULE "/libretro/core/snes9x2010_libretro.so";
    /* The runtime filename is based on the held ROM descriptor and may vary
     * between launches. The persistent game's identity is independent of it. */
    if (hc_direct_session_begin_protected(&ctx.session,module_writers_stopped,NULL)) return -1;
    work->retain = 1;
    int result=run_candidate_game(&ctx,MODULE "/bin/retroarch",player.argv,pidfile,monitor,&ctx,&child);
    if (result == -2 && child > 1) (void)retain_unreaped_candidate(&ctx,child);
    /* A failed handshake can be ambiguous. Preserve its pending record for
     * the recovery reader instead of removing the last known save evidence. */
    if (result!=2 || ctx.transition.phase!=HC_COMPLETE) return -1;
    work->retain = 0;
    return 0;
}
int main(int argc,char **argv) {
    ModuleWorkspace work = {.path="/tmp/hakchi-direct-XXXXXX", .directory=-1};
    int result = module_run(argc,argv,&work);
    if (result) perror("Hakchi game session");
    if (work.directory >= 0 && !work.retain) {
        struct stat held, named;
        unsigned remaining = 256;
        if (fstat(work.directory,&held) || lstat(work.path,&named) ||
            held.st_dev != named.st_dev || held.st_ino != named.st_ino ||
            remove_temporary_contents(work.directory,held.st_dev,0,&remaining) || rmdir(work.path))
            fputs("Hakchi could not remove the temporary game folder.\n",stderr);
    }
    return result ? 1 : 0;
}
