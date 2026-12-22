#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-binding.h"
#include "direct-save-bound.h"
#include "direct-save-pair-publish.h"
#include "direct-session.h"
#include "direct-player-config.h"
#include "direct-module-entry.h"
#include "ram-trial-owner.h"
#include "owned_directory.h"
#include "mbedtls/sha256.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
static int before_called,returned,off_called,reboot_called,off_fail_once,back_fail_once,before_fail;
static int inject_evidence_failure,inject_close_fd=-1,inject_lock_close_fd=-1,inject_lock_close_after=0,inject_lock_close_once=0;
int hc_direct_test_session_lock_close(int fd){if(fd==inject_lock_close_fd){if(inject_lock_close_after)assert(!close(fd));if(inject_lock_close_once){inject_lock_close_once=0;inject_lock_close_fd=-1;}errno=EIO;return -1;}return close(fd);}
static HCDirectSession *interrupt_after_evidence;
int hc_direct_pair_test_evidence(int fd,uid_t owner,const void *bytes,size_t size){
 if(inject_evidence_failure){errno=ENOSPC;return -1;}
 int result=hc_write_checkpoint_file(fd,owner,bytes,size);
 if(!result&&interrupt_after_evidence){
  /* Model an interrupted first save with an empty staging file. The
   * reloader will run after the disk has been detached and reattached. */
  HCAutosaveTarget *target=&interrupt_after_evidence->publish.target;
  struct stat temp;
  assert(!fstat(target->temporary,&temp)&&temp.st_size==0&&!fsync(target->workspace));
  _exit(71);
 }
 return result;
}
int hc_direct_pair_test_close(int fd){if(fd==inject_close_fd){errno=EIO;return -1;}return close(fd);}
void hc_direct_pair_test_after_evidence_open(int fd){if(inject_evidence_failure)inject_close_fd=fd;}
void hc_direct_pair_test_after_prepare_open(int fd,int stage){(void)fd;(void)stage;}
static int interrupt_receipt;
int hc_direct_pair_test_marker_write(int fd,uid_t owner,const void *bytes,size_t size){
 if(interrupt_receipt){
  assert(size==HC_DIRECT_COMMIT_BYTES&&write(fd,bytes,21)==21&&!fsync(fd));
  _exit(72);
 }
 return hc_write_checkpoint_file(fd,owner,bytes,size);
}
int hc_direct_pair_test_marker_sync(int fd){return fsync(fd);}
static HCDirectSession *reentrant;
static int before(void *v){(void)v;before_called++;if(before_fail){errno=EPROTO;return -1;}if(reentrant){assert(hc_direct_session_close(reentrant)<0&&reentrant->ready);reentrant=NULL;}return 0;}
static int back(void *v){(void)v;returned++;if(back_fail_once){back_fail_once=0;errno=0;return -1;}return 0;}
static int off(void *v){(void)v;off_called++;if(off_fail_once){off_fail_once=0;errno=0;return -1;}return 0;}
typedef struct {int release,done;} LateWriter;
static int fixture_no_writers(void *v){(void)v;return 0;}
static int fixture_quiesce_fails(void *v){(void)v;errno=EIO;return -1;}
static int fixture_join_late_writer(void *v){
 LateWriter *w=v;char done;assert(write(w->release,"W",1)==1);
 assert(read(w->done,&done,1)==1&&done=='D');return 0;
}
static void stop_cleanly(int n){(void)n;_exit(0);}
static int hc_test_is_eventfd(int fd){return fd==14||fd==15||fd==16;}
static int hc_test_wait_counter(int fd,int timeout,uint64_t *v){assert(fd==14&&timeout==5000);*v=1;return 0;}
static int hc_test_notify_counter(int fd){assert(fd==15||fd==16);return fd==15?before(NULL):back(NULL);}
#define HC_TRANSITION_TESTING 1
#include "transitions.c"
#define HC_DIRECT_SESSION_MONITOR_CANDIDATE 1
#define HC_DIRECT_SESSION_MONITOR_TEST 1
#define RB_POWER_OFF RB_HALT
#define reboot hc_test_reboot
#define main hc_uninvoked_console_main
#include "ram-menu-signal-console-owner.c"
#undef main
#undef reboot
int hc_test_reboot(int howto){assert(howto==RB_HALT);reboot_called++;return 0;}
typedef struct {Context *console;const char *ready;} OwnerFixture;
static int await_player(const char *path){
 struct stat st;const struct timespec delay={0,10000000};int found=0;
 for(unsigned i=0;i<500;i++){if(!stat(path,&st)){found=1;break;}(void)nanosleep(&delay,NULL);}
 if(!found){errno=ETIMEDOUT;return -1;}return 0;
}
static int owned_monitor(pid_t child,void *opaque){
 OwnerFixture *f=opaque;if(await_player(f->ready))return -1;
 assert(!kill(getpid(),SIGTERM));return monitor(child,f->console);
}
static int owned_failed_monitor(pid_t child,void *opaque){
 (void)child;OwnerFixture *f=opaque;if(await_player(f->ready))return -1;
 errno=EIO;return -1;
}
typedef struct {OwnerFixture owner;int power_write;} PowerOwnerFixture;
static int owned_power_monitor(pid_t child,void *opaque){
 PowerOwnerFixture *f=opaque;if(await_player(f->owner.ready))return -1;
 unsigned char event[16]={0};event[8]=1;event[10]=116;
 if(write(f->power_write,event,sizeof event)!=(ssize_t)sizeof event)return -1;
 return monitor(child,f->owner.console);
}

/* Consumes a synthetic request and object emitted by the Mac menu builder,
 * then publishes and reloads a save in a fresh synthetic session. This does
 * not start the actual player or operate on a console. */
static void read_module_desktop(char executable[128],char object_path[256],char code[12]) {
 const char *path=getenv("HC_SYNC_MODULE_DESKTOP");
 assert(path);
 FILE *desktop=fopen(path,"r");
 assert(desktop);
 char line[1024],entry_game[12]="",trailing;
 *executable=*object_path=*code=0;
 while(fgets(line,sizeof line,desktop)){
  if(!strncmp(line,"Exec=",5)){
   assert(!*executable&&sscanf(line+5,"%127s %11s %255s %c",executable,entry_game,object_path,&trailing)==3);
  }else if(!strncmp(line,"Code=",5)){
   assert(!*code&&sscanf(line+5,"%11s %c",code,&trailing)==1);
  }
 }
 assert(!ferror(desktop)&&!fclose(desktop)&&*executable&&*object_path&&*code&&!strcmp(entry_game,code));
}

/* Each invocation runs in a separate process with separate temporary
 * profiles. Only the console-style profile tree is on the remounted disk. */
static int mounted_session(const char *operation,const char *profiles_path,const char *objects_path,
                           const char *private_path){
 char executable[128],object_path[256],game[12],native[96];
 read_module_desktop(executable,object_path,game);
 assert(snprintf(native,sizeof native,"/var/lib/clover/profiles/0/%s/cartridge.sram",game)>0);
 const char *args[]={executable,object_path,"--title-code",game,"--save-data-backing-file",native,
  "--wait-transition-fd","14","--start-transition-fd","15","--finish-transition-fd","16",
  "--video-mode","keep-aspect-ratio","--rollback-mode","record"};
 const char *object=strrchr(object_path,'/');assert(object&&*++object);
 int profiles=open(profiles_path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
 int objects=open(objects_path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
 int profile=open(private_path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
 assert(profiles>=3&&objects>=3&&profile>=3);
 HCNonceSequence sequence=HC_NONCE_SEQUENCE_INITIALIZER;
 HCNonceEntropyOwner entropy=HC_NONCE_ENTROPY_OWNER_INITIALIZER;
 HCDirectModuleEntry selected;
 HCDirectSession session=HC_DIRECT_SESSION_INITIALIZER;
 assert(!hc_nonce_sequence_init_owned(&sequence,&entropy));
 int prepared=hc_direct_module_prepare(&session,(int)(sizeof args/sizeof *args),args,game,object,profiles,
         profiles_path,objects,profile,&sequence,NULL,before,back,off,&selected);
 if(!strcmp(operation,"--mounted-block")){
  assert(prepared<0&& !hc_direct_session_close(&session));
  assert(!hc_nonce_sequence_destroy(&sequence)&&!hc_nonce_entropy_close(&entropy));
  assert(!close(profile)&&!close(objects)&&!close(profiles));
  return 0;
 }
 assert(!prepared);
 assert(!hc_nonce_sequence_destroy(&sequence)&&!hc_nonce_entropy_close(&entropy));
 unsigned char expected[8192],actual[sizeof expected];
 for(size_t n=0;n<sizeof expected;n++)expected[n]=(unsigned char)(n*37+19);
 char clock[]="test clock";
 interrupt_receipt=!strcmp(operation,"--mounted-replace");
 if(interrupt_receipt||!strcmp(operation,"--mounted-updated")){
  expected[68]^=0x55;
  clock[3]='2';
 }
 if(!strcmp(operation,"--mounted-stage"))interrupt_after_evidence=&session;
 if(!strcmp(operation,"--mounted-save")||interrupt_after_evidence||interrupt_receipt){
  assert(session.required==(interrupt_receipt?3u:0u));
  assert(!hc_direct_session_begin_protected(&session,fixture_no_writers,NULL));
  pid_t child=fork();assert(child>=0);
  if(!child){
   int flags=O_WRONLY|O_NOFOLLOW|(interrupt_receipt?O_TRUNC:O_CREAT|O_EXCL);
   int s=openat(profile,session.binding.sram_name,flags,0600);
   int c=openat(profile,session.binding.rtc_name,flags,0600);
   assert(s>=0&&c>=0&&write(s,expected,sizeof expected)==sizeof expected&&write(c,clock,sizeof clock)==sizeof clock);
   assert(!close(s)&&!close(c));_exit(0);
  }
  int status;assert(waitpid(child,&status,0)==child&&WIFEXITED(status)&&!WEXITSTATUS(status));
  assert(!hc_direct_save_monitor_capture_reaped(&session.monitor,status)&&!session.monitor.save_result);
  /* Exit between durable publication and retiring its recovery record. */
  _exit(0);
 }
 assert((!strcmp(operation,"--mounted-load")||!strcmp(operation,"--mounted-updated"))&&session.required==3);
 int s=openat(profile,session.binding.sram_name,O_RDONLY|O_NOFOLLOW);
 int c=openat(profile,session.binding.rtc_name,O_RDONLY|O_NOFOLLOW);
 assert(s>=0&&c>=0&&read(s,actual,sizeof actual)==sizeof actual&&!memcmp(actual,expected,sizeof actual));
 assert(!read(s,actual,1)&&read(c,actual,sizeof actual)==sizeof clock&&!memcmp(actual,clock,sizeof clock));
 assert(!read(c,actual,1)&&!close(c)&&!close(s));
 assert(!hc_direct_session_close(&session)&&!close(profile)&&!close(objects)&&!close(profiles));
 puts("Remounted game save and clock verified.");
 return 0;
}
/* Reproduce an interrupted first save without any personal game data. Each
 * case uses a new game identity and the same app-generated ROM object. */
static void interrupted_first_save(int profiles, const char *root, int romdir, const char *name,
                                   HCLaunchRequest request, int fault) {
    char runtime[32], checkpoint[44], finished[42];
    snprintf(runtime, sizeof runtime, "first-profile-%d", fault);
    snprintf(request.game, sizeof request.game, "CLV-U-F%04d", fault);
    assert(!mkdirat(profiles, runtime, 0700));
    int profile = openat(profiles, runtime, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    assert(profile >= 0);
    HCDirectSession first = HC_DIRECT_SESSION_INITIALIZER;
    uint8_t nonce[16] = {0x94};
    assert(!hc_direct_session_prepare(&first, profiles, root, romdir, name, &request, profile, nonce,
                                      NULL, fixture_no_writers, back, off));
    assert(!first.required && !hc_direct_session_begin_protected(&first, fixture_no_writers, NULL));
    int game = dup(first.binding.dirs[4]);
    assert(game >= 0);
    snprintf(checkpoint, sizeof checkpoint, "checkpoint-%s", first.pending.name + 8);
    snprintf(finished, sizeof finished, "finished-%s", first.pending.name + 8);
    assert(!mkdirat(game, checkpoint, 0700));
    int stage = openat(game, checkpoint, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    assert(stage >= 0);
    unsigned char pair[HC_DIRECT_PAIR_HEADER + 10];
    size_t length = 0;
    if (fault == 4) request.epoch++;
    assert(!hc_direct_pair_encode(&request, "saved", 5, "clock", 5, pair, sizeof pair, &length));
    int fd = hc_create_checkpoint_file(stage, geteuid(), "expected.bundle");
    assert(fd >= 0 && !hc_write_checkpoint_file(fd, geteuid(), pair, length) && !close(fd));
    fd = hc_create_checkpoint_file(stage, geteuid(), "save.tmp");
    assert(fd >= 0);
    if (fault == 1) assert(write(fd, pair, 43) == 43);
    if (fault == 2 || fault == 5) {
        assert(write(fd, pair, length) == (ssize_t)length);
        if (fault == 5) assert(pwrite(fd, "!", 1, length - 1) == 1);
        assert(!linkat(stage, "save.tmp", game, "battery.bundle", 0));
    }
    if (fault == 3) assert(write(fd, "wrong", 5) == 5);
    assert(!fsync(fd) && !close(fd) && !fsync(stage));
    if (fault == 6) {
        fd = hc_create_checkpoint_file(game, geteuid(), "battery.bundle");
        assert(fd >= 0 && write(fd, "prior", 5) == 5 && !close(fd));
    }
    assert(!hc_direct_session_abort_launch(&first) && !hc_direct_session_close(&first));
    request.epoch++; request.session[0] ^= 0x55; nonce[0]++;
    HCDirectSession next = HC_DIRECT_SESSION_INITIALIZER;
    int result = hc_direct_session_prepare(&next, profiles, root, romdir, name, &request, profile, nonce,
                                          NULL, fixture_no_writers, back, off);
    struct stat st;
    if (fault <= 2) {
        assert(!result && next.required == 3);
        const char *names[] = {next.binding.sram_name, next.binding.rtc_name};
        const char *bytes[] = {"saved", "clock"};
        for (int i = 0; i < 2; i++) {
            char region[6];
            fd = openat(profile, names[i], O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
            assert(fd >= 0 && read(fd, region, sizeof region) == 5 && !memcmp(region, bytes[i], 5) && !close(fd));
        }
        assert(!fstatat(game, finished, &st, AT_SYMLINK_NOFOLLOW) && S_ISDIR(st.st_mode));
        assert(fstatat(stage, "save.tmp", &st, AT_SYMLINK_NOFOLLOW) && errno == ENOENT);
        assert(!fstatat(stage, "commit.ok", &st, AT_SYMLINK_NOFOLLOW));
    } else {
        assert(result < 0 && !fstatat(stage, "save.tmp", &st, AT_SYMLINK_NOFOLLOW));
        assert(fstatat(game, finished, &st, AT_SYMLINK_NOFOLLOW) && errno == ENOENT);
        assert(fstatat(stage, "commit.ok", &st, AT_SYMLINK_NOFOLLOW) && errno == ENOENT);
        if (fault == 6) {
            char original[6];
            fd = openat(game, "battery.bundle", O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
            assert(fd >= 0 && read(fd, original, sizeof original) == 5 && !memcmp(original, "prior", 5) && !close(fd));
        }
    }
    assert(!hc_direct_session_close(&next) && !close(stage) && !close(game) && !close(profile));
}

int main(int argc,char **argv){
 if(argc==5&&(!strcmp(argv[1],"--mounted-save")||!strcmp(argv[1],"--mounted-stage")||!strcmp(argv[1],"--mounted-load")||
              !strcmp(argv[1],"--mounted-replace")||!strcmp(argv[1],"--mounted-updated")||
              !strcmp(argv[1],"--mounted-block")))return mounted_session(argv[1],argv[2],argv[3],argv[4]);
 if(argc==9&&!strcmp(argv[0],"retroarch")){
  assert(!strcmp(argv[1],"-c")&&!strcmp(argv[3],"-f")&&!strcmp(argv[4],"-L")&&!strcmp(argv[6],"--appendconfig"));
  const char *prefix="/proc/self/fd/";size_t n=strlen(prefix);char *end=NULL;
  assert(!strncmp(argv[8],prefix,n));long rom=strtol(argv[8]+n,&end,10);assert(end&&!*end&&rom>=3);
  const char *profile_env=getenv("HC_DIRECT_FAKE_PROFILE_FD");assert(profile_env);
  long profile=strtol(profile_env,&end,10);assert(end&&!*end&&profile>=3);
  assert(!strncmp(argv[7],prefix,n));long config=strtol(argv[7]+n,&end,10);assert(end&&!*end&&config>=3);
  char config_text[256]={0},profile_setting[80];assert(pread((int)config,config_text,sizeof config_text-1,0)>0);
  assert(snprintf(profile_setting,sizeof profile_setting,"savefile_directory = \"/proc/self/fd/%ld\"",profile)>0&&strstr(config_text,profile_setting));
  char save[69],rtc_name[69];assert(snprintf(save,sizeof save,"%ld.srm",rom)>0);
  assert(snprintf(rtc_name,sizeof rtc_name,"%ld.rtc",rom)>0);
  unsigned char buf[8192],hash[32];char actual[65];static const char hex[]="0123456789abcdef";
  mbedtls_sha256_context digest;mbedtls_sha256_init(&digest);assert(!mbedtls_sha256_starts(&digest,0));
  off_t at=0;for(;;){ssize_t count=pread((int)rom,buf,sizeof buf,at);assert(count>=0);if(!count)break;
   assert(!mbedtls_sha256_update(&digest,buf,(size_t)count));at+=count;}
  assert(at>0&&!mbedtls_sha256_finish(&digest,hash));mbedtls_sha256_free(&digest);
  for(size_t i=0;i<32;i++){actual[2*i]=hex[hash[i]>>4];actual[2*i+1]=hex[hash[i]&15];}actual[64]=0;
  const char *expected=getenv("HC_DIRECT_FAKE_ROM_SHA256");assert(expected&&!strcmp(actual,expected));
  int saved=openat((int)profile,save,O_RDWR|O_NOFOLLOW);assert(saved>=0&&read(saved,buf,5)==5&&!memcmp(buf,"after",5));
  assert(pwrite(saved,"front",5,0)==5&&!fsync(saved)&&!close(saved));
  int clock_fd=openat((int)profile,rtc_name,O_RDONLY|O_NOFOLLOW);
  assert(clock_fd>=0&&read(clock_fd,buf,5)==5&&!memcmp(buf,"clock",5)&&!close(clock_fd));
  const char *ready=getenv("HC_DIRECT_FAKE_READY");assert(ready);signal(SIGTERM,stop_cleanly);
  int ready_fd=open(ready,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);assert(ready_fd>=0&&!close(ready_fd));for(;;)pause();
 }
 if(argc==5&&!strcmp(argv[1],"--fake-player-rom")){
  char *end=NULL;long fd=strtol(argv[3],&end,10);assert(end&&!*end&&fd>=3);
  unsigned char buf[8192],hash[32];char actual[65];static const char hex[]="0123456789abcdef";
  mbedtls_sha256_context digest;mbedtls_sha256_init(&digest);assert(!mbedtls_sha256_starts(&digest,0));
  off_t at=0;for(;;){ssize_t n=pread((int)fd,buf,sizeof buf,at);assert(n>=0);if(!n)break;
   assert(!mbedtls_sha256_update(&digest,buf,(size_t)n));at+=n;}
  assert(at>0&&!mbedtls_sha256_finish(&digest,hash));mbedtls_sha256_free(&digest);
  for(size_t i=0;i<32;i++){actual[2*i]=hex[hash[i]>>4];actual[2*i+1]=hex[hash[i]&15];}actual[64]=0;
  assert(!strcmp(actual,argv[4]));signal(SIGTERM,stop_cleanly);
  int ready_fd=open(argv[2],O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);assert(ready_fd>=0&&!close(ready_fd));for(;;)pause();
 }
 if(argc==3&&(!strcmp(argv[1],"--fake-player")||!strcmp(argv[1],"--fake-player-dies"))){
  signal(SIGTERM,!strcmp(argv[1],"--fake-player")?stop_cleanly:SIG_DFL);int ready=open(argv[2],O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);assert(ready>=0&&!close(ready));for(;;)pause();
 }
 assert(argc==5);char root[1024];assert(realpath(argv[1],root));
 int profiles=open(root,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
 int romdir=open(argv[2],O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);
 int framefd=open(argv[3],O_RDONLY|O_CLOEXEC|O_NOFOLLOW);assert(profiles>=0&&romdir>=0&&framefd>=0);
 unsigned char frame[HC_LAUNCH_REQUEST_SIZE],extra;size_t used=0;
 while(used<sizeof frame){ssize_t n=read(framefd,frame+used,sizeof frame-used);assert(n>0);used+=(size_t)n;}
 assert(read(framefd,&extra,1)==0&&!close(framefd));HCLaunchRequest request={0};
 assert(!hc_launch_request_decode(frame,sizeof frame,&request));assert(!strcmp(request.game,"CLV-U-A0001"));
 for(int fault=0;fault<=6;fault++) interrupted_first_save(profiles,root,romdir,argv[4],request,fault);
 HCDirectSaveBinding binding=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 assert(!hc_direct_save_binding_prepare(&binding,profiles,root,romdir,argv[4],&request,geteuid()));
 char expected[69];assert(snprintf(expected,sizeof expected,"%d.srm",binding.rom_fd)>0);
 assert(!strcmp(binding.sram_name,expected)&&!hc_direct_save_binding_recheck(&binding));
 assert(snprintf(expected,sizeof expected,"%d.rtc",binding.rom_fd)>0);
 assert(!strcmp(binding.rtc_name,expected));
 assert(!mkdirat(profiles,"runtime-one",0700));int one=openat(profiles,"runtime-one",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(one>=0);
 HCDirectSaveLoadPair load=HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
 assert(!hc_direct_save_load_bound(&load,&binding,one)&&!load.sram_present&&!load.clock_present);
 assert(!hc_direct_save_load_pair_close(&load));
 int fd=openat(one,binding.sram_name,O_CREAT|O_EXCL|O_WRONLY|O_NOFOLLOW|O_CLOEXEC,0600);
 assert(fd>=0&&write(fd,"saved",5)==5&&!close(fd));
 fd=openat(one,binding.rtc_name,O_CREAT|O_EXCL|O_WRONLY|O_NOFOLLOW|O_CLOEXEC,0600);
 assert(fd>=0&&write(fd,"clock",5)==5&&!close(fd));
 HCDirectPairPublish pub=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;uint8_t nonce[16]={0x45};
 assert(!hc_direct_pair_publish(&pub,&binding,one,0|HC_DIRECT_SKIP_UNCHANGED,nonce,0));
 assert(pub.workspace[0]&&!hc_direct_pair_publish_close(&pub));
 int old_rom_fd=binding.rom_fd;char old_identity[sizeof binding.identity],old_sram[sizeof binding.sram_name];
 strcpy(old_identity,binding.identity);strcpy(old_sram,binding.sram_name);
 assert(!hc_direct_save_binding_close(&binding));
 /* Force the next session to receive a different ROM descriptor. The
  * temporary filename changes, but the durable game/ROM save does not. */
 int reserve=fcntl(romdir,F_DUPFD_CLOEXEC,old_rom_fd);assert(reserve>=old_rom_fd);
 request.session[0]=request.session[0]==0x46?0x47:0x46;request.epoch++;
 HCDirectSaveBinding next=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 assert(!hc_direct_save_binding_prepare(&next,profiles,root,romdir,argv[4],&request,geteuid()));
 assert(next.rom_fd!=old_rom_fd&&strcmp(next.sram_name,old_sram)&&!strcmp(next.identity,old_identity));
 assert(!mkdirat(profiles,"runtime-two",0700));int two=openat(profiles,"runtime-two",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(two>=0);
 assert(!hc_direct_save_load_bound(&load,&next,two)&&load.sram_present&&load.clock_present);
 char sram[6]={0},rtc[6]={0};assert(pread(load.sram.target,sram,5,0)==5&&!strcmp(sram,"saved"));
 assert(pread(load.clock.target,rtc,5,0)==5&&!strcmp(rtc,"clock"));
 assert(!hc_direct_save_load_pair_close(&load)&&!hc_direct_save_binding_close(&next)&&!close(reserve));
 /* Drive the candidate session owner with the actual app-generated game and
  * ROM, then exercise its real monitor and unchanged-save callback. */
 request.session[0]=0x48;request.epoch++;
 assert(!mkdirat(profiles,"runtime-three",0700));int three=openat(profiles,"runtime-three",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(three>=0);
 Context console={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};HCDirectSession *session=&console.session;uint8_t session_nonce[16]={0x49};
 HCNonceSequence startup_nonces=HC_NONCE_SEQUENCE_INITIALIZER;HCNonceEntropyOwner startup_entropy=HC_NONCE_ENTROPY_OWNER_INITIALIZER;
 assert(!hc_nonce_sequence_init_owned(&startup_nonces,&startup_entropy));
 assert(prepare_selected_session(&console,profiles,root,romdir,argv[4],request.game,three,&startup_nonces)<0&&errno==EINVAL);
 assert(!console.session.started&&!startup_nonces.counter);
 console.quiesce_writers=fixture_no_writers;
 assert(prepare_selected_session(&console,profiles,root,romdir,argv[4],"bad-game",three,&startup_nonces)<0);
 assert(!console.session.started&&startup_nonces.counter==0);
 assert(prepare_selected_session(&console,profiles,root,romdir,"bad-rom",request.game,three,&startup_nonces)<0);
 assert(!console.session.started&&startup_nonces.counter==0);
 char bad_name[69];memcpy(bad_name,argv[4],sizeof bad_name);bad_name[0]='g';
 assert(prepare_selected_session(&console,profiles,root,romdir,bad_name,request.game,three,&startup_nonces)<0);
 memcpy(bad_name,argv[4],sizeof bad_name);memcpy(bad_name+64,".zip",5);
 assert(prepare_selected_session(&console,profiles,root,romdir,bad_name,request.game,three,&startup_nonces)<0);
 assert(!console.session.started&&startup_nonces.counter==0);
 HCNonceSequence inactive=HC_NONCE_SEQUENCE_INITIALIZER;
 assert(prepare_selected_session(&console,profiles,root,romdir,argv[4],request.game,three,&inactive)<0);
 assert(!console.session.started);
 HCNonceSequence exhausted=HC_NONCE_SEQUENCE_INITIALIZER;HCNonceEntropyOwner exhausted_entropy=HC_NONCE_ENTROPY_OWNER_INITIALIZER;
 assert(!hc_nonce_sequence_init_owned(&exhausted,&exhausted_entropy));exhausted.counter=UINT32_MAX-1;
 assert(prepare_selected_session(&console,profiles,root,romdir,argv[4],request.game,three,&exhausted)<0);
 assert(!console.session.started&&exhausted.counter==UINT32_MAX&&!hc_nonce_sequence_destroy(&exhausted)&&!hc_nonce_entropy_close(&exhausted_entropy));
 const char *entry_path=getenv("HC_SYNC_DIRECT_ENTRY");assert(entry_path);
 FILE *entry_file=fopen(entry_path,"rb");assert(entry_file);char entry_bytes[512];size_t entry_size=fread(entry_bytes,1,sizeof entry_bytes-1,entry_file);
 assert(entry_size>0&&entry_size<sizeof entry_bytes-1&&fgetc(entry_file)==EOF&&!ferror(entry_file)&&!fclose(entry_file));entry_bytes[entry_size]=0;
 char *entry_args[5],*split=NULL,*token=strtok_r(entry_bytes," ",&split);size_t entry_count=0;
 while(token&&entry_count<5){entry_args[entry_count++]=token;token=strtok_r(NULL," ",&split);}
 assert(!token&&entry_count==5&&!strcmp(entry_args[0],"/mnt/swifthakchi/hc-snes-superv")&&!strcmp(entry_args[1],"--game")&&!strcmp(entry_args[3],"--rom"));
 char manager_sram[256];assert(snprintf(manager_sram,sizeof manager_sram,"/var/lib/clover/profiles/0/%s/cartridge.sram",entry_args[2])>0);
 const char *menu_args[]={entry_args[1],entry_args[2],entry_args[3],entry_args[4],"--title-code",entry_args[2],
  "--save-data-backing-file",manager_sram,
  "--wait-transition-fd","14","--start-transition-fd","15","--finish-transition-fd","16"};
 HCCompatibilityMenuCommand selected={.game="CLV-U-ZZZZZ"};
 const char *bad_title[]={entry_args[1],entry_args[2],entry_args[3],entry_args[4],"--title-code","CLV-U-A0002",
  "--save-data-backing-file",manager_sram,
  "--wait-transition-fd","14","--start-transition-fd","15","--finish-transition-fd","16"};
 assert(prepare_manager_selected_session(&console,profiles,root,romdir,argv[4],14,bad_title,three,&startup_nonces,&selected)<0);
 assert(!strcmp(selected.game,"CLV-U-ZZZZZ"));
 char other_rom[69];memcpy(other_rom,argv[4],sizeof other_rom);other_rom[0]=other_rom[0]=='0'?'1':'0';
 assert(prepare_manager_selected_session(&console,profiles,root,romdir,other_rom,14,menu_args,three,&startup_nonces,&selected)<0&&errno==EINVAL);
 assert(!strcmp(selected.game,"CLV-U-ZZZZZ"));
 const char *unsupported[]={entry_args[1],entry_args[2],entry_args[3],entry_args[4],"--title-code",entry_args[2],
  "--save-data-backing-file",manager_sram,
  "--wait-transition-fd","14","--start-transition-fd","15","--finish-transition-fd","16",
  "--save-screenshot-on-quit","/var/cache/clover/volatile/CLV-U-A0001/state.png"};
 assert(prepare_manager_selected_session(&console,profiles,root,romdir,argv[4],16,unsupported,three,&startup_nonces,&selected)<0&&errno==ENOTSUP);
 assert(!strcmp(selected.game,"CLV-U-ZZZZZ"));
 const char *display[]={entry_args[1],entry_args[2],entry_args[3],entry_args[4],"--title-code",entry_args[2],
  "--save-data-backing-file",manager_sram,"--wait-transition-fd","14","--start-transition-fd","15","--finish-transition-fd","16",
  "--video-mode","pixel-perfect"};
 assert(prepare_manager_selected_session(&console,profiles,root,romdir,argv[4],16,display,three,&startup_nonces,&selected)<0&&errno==ENOTSUP);
 assert(!strcmp(selected.game,"CLV-U-ZZZZZ"));
 const char *frame_args[]={entry_args[1],entry_args[2],entry_args[3],entry_args[4],"--title-code",entry_args[2],
  "--save-data-backing-file",manager_sram,"--wait-transition-fd","14","--start-transition-fd","15","--finish-transition-fd","16",
  "--decorative-frame-path","/usr/share/backgrounds/frame.png"};
 assert(prepare_manager_selected_session(&console,profiles,root,romdir,argv[4],16,frame_args,three,&startup_nonces,&selected)<0&&errno==ENOTSUP);
 assert(!strcmp(selected.game,"CLV-U-ZZZZZ"));
 assert(!console.session.started&&startup_nonces.counter==0);
 /* A failure after parsing must also leave the selected output untouched and
  * retain the partially prepared session until the caller closes it. */
 assert(prepare_manager_selected_session(&console,profiles,root,romdir,argv[4],14,menu_args,-1,&startup_nonces,&selected)<0);
 assert(!strcmp(selected.game,"CLV-U-ZZZZZ")&&console.session.started&&startup_nonces.counter==2);
 assert(!hc_direct_session_close(&console.session));console.session=(HCDirectSession)HC_DIRECT_SESSION_INITIALIZER;
 /* Consume the actual module desktop produced by normal Mac sync. Clover
  * appends the same per-launch options used by the fixture manager. */
 char executable[128],object_path[256],code[12];
 read_module_desktop(executable,object_path,code);
 assert(!strcmp(code,request.game));
 const char *module_args[12]={executable,object_path};
 memcpy(module_args+2,menu_args+4,10*sizeof(*module_args));
 HCDirectModuleEntry module={0};
 assert(hc_direct_module_entry(12,module_args,"CLV-U-A0002",argv[4],&module)<0);
 assert(hc_direct_module_entry(12,module_args,code,other_rom,&module)<0);
 module_args[5]="/var/lib/clover/profiles/0/CLV-U-A0002/cartridge.sram";
 assert(hc_direct_module_entry(12,module_args,code,argv[4],&module)<0);
 module_args[5]=manager_sram;
 const char *without_hints[]={executable,object_path,"--wait-transition-fd","14","--start-transition-fd","15","--finish-transition-fd","16"};
 assert(!hc_direct_module_entry(8,without_hints,code,argv[4],&module));
 assert(!strcmp(module.game,code)&&!strcmp(module.object,argv[4]));
 assert(!hc_direct_module_prepare(session,12,module_args,code,argv[4],profiles,root,romdir,three,
                                  &startup_nonces,&console,begin_reset,finish_reset,poweroff_console,&module));
 assert(!hc_direct_session_begin_protected(session,console.quiesce_writers,console.writers_context));
 assert(!strcmp(module.game,request.game)&&!strcmp(module.object,argv[4]));
 assert(module.manager.wait_fd==14&&module.manager.start_fd==15&&module.manager.finish_fd==16);
 assert(!strcmp(session->binding.request.game,request.game)&&!strcmp(session->binding.request.digest,request.digest));
 assert(memcmp(session->binding.request.session,session->monitor.nonce,16)!=0&&!hc_nonce_sequence_destroy(&startup_nonces)&&!hc_nonce_entropy_close(&startup_entropy));
 assert(session->ready&&session->required==3&&session->pending.ready);
 /* The same game's save directory may have only one active owner. A second
  * session must fail before it loads or changes its private profile. */
 assert(!mkdirat(profiles,"runtime-competing",0700));
 int competing_profile=openat(profiles,"runtime-competing",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(competing_profile>=0);
 HCDirectSession competing=HC_DIRECT_SESSION_INITIALIZER;uint8_t competing_nonce[16]={0x39};
 assert(hc_direct_session_prepare(&competing,profiles,root,romdir,argv[4],&request,competing_profile,competing_nonce,NULL,before,back,off)<0);
 assert((errno==EAGAIN||errno==EWOULDBLOCK)&&competing.started&&!competing.ready);
 assert(!hc_direct_session_close(&competing));
 assert(faccessat(competing_profile,session->binding.sram_name,F_OK,0)<0&&errno==ENOENT);
 pid_t lock_probe=fork();assert(lock_probe>=0);
 if(!lock_probe){
  if(close(session->save_lock))_exit(1);
  int lock_fd=openat(session->binding.dirs[4],".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
  if(lock_fd<0)_exit(2);int result=flock(lock_fd,LOCK_EX|LOCK_NB);
  _exit(result<0&&(errno==EAGAIN||errno==EWOULDBLOCK)?0:3);
 }
 int lock_status=0;assert(waitpid(lock_probe,&lock_status,0)==lock_probe&&WIFEXITED(lock_status)&&!WEXITSTATUS(lock_status));
 /* A separate game remains independent, even if it has the same ROM. */
 assert(!mkdirat(profiles,"runtime-other-game",0700));
 int other_profile=openat(profiles,"runtime-other-game",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(other_profile>=0);
 HCLaunchRequest other_game=request;memcpy(other_game.game,"CLV-U-A0002",12);
 HCDirectSession other=HC_DIRECT_SESSION_INITIALIZER;uint8_t other_nonce[16]={0x3a};
 assert(!hc_direct_session_prepare(&other,profiles,root,romdir,argv[4],&other_game,other_profile,other_nonce,NULL,before,back,off));
 assert(!other.required&&!hc_direct_session_begin_protected(&other,fixture_no_writers,NULL));
 /* No game was started in this fixture. A caller may only clear the record
  * after independently establishing that there are no live writers. */
 assert(other.pending.ready&&hc_direct_session_clear_pending(&other)<0);
 assert(!hc_direct_session_abort_launch(&other));
 assert(!hc_direct_session_clear_pending(&other));
 assert(!hc_direct_session_close(&other)&&!close(other_profile));
 /* A failure to establish writer quiescence must keep the record and block
  * another launch for that game, even after this owner is closed. */
 memcpy(other_game.game,"CLV-U-A0003",12);
 assert(!mkdirat(profiles,"runtime-quiesce-fail",0700));
 int fail_profile=openat(profiles,"runtime-quiesce-fail",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(fail_profile>=0);
 HCDirectSession fail_session=HC_DIRECT_SESSION_INITIALIZER;uint8_t fail_nonce[16]={0x3b};
 assert(!hc_direct_session_prepare(&fail_session,profiles,root,romdir,argv[4],&other_game,fail_profile,fail_nonce,NULL,fixture_no_writers,back,off));
 assert(!hc_direct_session_begin_protected(&fail_session,fixture_quiesce_fails,NULL));
 int fail_input[2],fail_ready[2];assert(!pipe(fail_input)&&!pipe(fail_ready)&&!fcntl(fail_input[0],F_SETFL,O_NONBLOCK));
 HCStockPowerInput fail_power=HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&fail_power,fail_input[0],1,116,0));
 pid_t fail_child=fork();assert(fail_child>=0);
 if(!fail_child){close(fail_ready[0]);signal(SIGTERM,stop_cleanly);assert(write(fail_ready[1],"R",1)==1);for(;;)pause();}
 close(fail_ready[1]);char fail_byte;assert(read(fail_ready[0],&fail_byte,1)==1&&!close(fail_ready[0]));int fail_pending=0;
 assert(hc_direct_session_step(&fail_session,&fail_power,fail_child,&fail_pending,1)==2);
 assert(fail_session.monitor.finalized&&fail_session.monitor.save_result<0&&!fail_session.writers_quiesced);
 assert(hc_direct_session_clear_pending(&fail_session)<0&&!hc_direct_session_close(&fail_session));
 HCDirectSession fail_retry=HC_DIRECT_SESSION_INITIALIZER;fail_nonce[0]++;
 assert(hc_direct_session_prepare(&fail_retry,profiles,root,romdir,argv[4],&other_game,fail_profile,fail_nonce,NULL,fixture_no_writers,back,off)<0);
 assert(!hc_direct_session_close(&fail_retry)&&!close(fail_profile)&&!close(fail_input[0])&&!close(fail_input[1]));
 assert(hc_direct_session_close(session)<0&&session->ready);
 fd=openat(three,session->binding.sram_name,O_RDONLY|O_NOFOLLOW);assert(fd>=0);
 memset(sram,0,sizeof sram);assert(read(fd,sram,5)==5&&!strcmp(sram,"saved")&&!close(fd));
 int input[2],ready[2];assert(!pipe(input)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));
 HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&power,input[0],1,116,0));
 console.power=&power;assert(!hc_transition_init(&console.transition,14,15,16)&&!hc_transition_before_first_frame(&console.transition));
 assert(!hc_ram_menu_term_install());
 char ready_path[1100];assert(snprintf(ready_path,sizeof ready_path,"%s/player-ready",root)>0);
 int pidfile=openat(profiles,"player.pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);assert(pidfile>=0);
 char *player_args[]={argv[0],"--fake-player",ready_path,NULL};OwnerFixture owner={.console=&console,.ready=ready_path};pid_t unreaped=0;
 reentrant=session;inject_lock_close_fd=session->save_lock;errno=0;
 /* The console entry must perform the post-player completion itself. A
  * failure to release the save lock must prevent the menu handoff. */
 assert(run_candidate_game(&console,argv[0],player_args,pidfile,owned_monitor,&owner,&unreaped)<0&&errno==EIO&&!unreaped);
 assert(!close(pidfile));
 assert(console.terminal_outcome==2);
 assert(session->writers_quiesced&&!session->pending.ready);
 assert(before_called==1&&!returned&&session->monitor.finalized&&session->monitor.save_result==2&&console.transition.phase==HC_EXITING);
 assert(hc_direct_session_return_to_menu(session)<0&&!returned);
 assert(session->save_lock==inject_lock_close_fd&&!returned);
 competing=(HCDirectSession)HC_DIRECT_SESSION_INITIALIZER;
 assert(hc_direct_session_prepare(&competing,profiles,root,romdir,argv[4],&request,competing_profile,competing_nonce,NULL,before,back,off)<0);
 assert((errno==EAGAIN||errno==EWOULDBLOCK)&&!hc_direct_session_close(&competing));
 /* If the OS already closed the descriptor despite reporting an error, do
  * not retry-close a number that may later be reused for something else. */
 inject_lock_close_after=1;
 assert(resume_candidate_completion(&console)<0&&errno==EIO&&session->save_lock==-1&&!returned&&console.terminal_outcome==2);
 inject_lock_close_fd=-1;
 assert(!session->publish.workspace[0]&&resume_candidate_completion(&console)==2);
 assert(returned==1&&console.transition.phase==HC_COMPLETE&&!console.terminal_outcome);
 /* Once the first owner is fully closed, another session can load the save. */
 competing=(HCDirectSession)HC_DIRECT_SESSION_INITIALIZER;
 assert(!hc_direct_session_prepare(&competing,profiles,root,romdir,argv[4],&request,competing_profile,competing_nonce,NULL,before,back,off));
 assert(!hc_direct_session_close(&competing)&&!close(competing_profile));
 assert(hc_direct_session_return_to_menu(session)<0&&returned==1);
 assert(!close(input[0])&&!close(input[1])&&!close(three));
 /* Exercise the entry's actual power callback with a simulated power event. */
 request.session[0]=0x60;request.epoch++;
 assert(!mkdirat(profiles,"runtime-entry-power",0700));int entry_profile=openat(profiles,"runtime-entry-power",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(entry_profile>=0);
 Context power_entry={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};session_nonce[0]=0x61;
 assert(!prepare_session(&power_entry,profiles,root,romdir,argv[4],&request,entry_profile,session_nonce));
 int power_pipe[2];assert(!pipe(power_pipe)&&!fcntl(power_pipe[0],F_SETFL,O_NONBLOCK));
 HCStockPowerInput physical_power=HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&physical_power,power_pipe[0],1,116,0));
 power_entry.power=&physical_power;assert(!hc_transition_init(&power_entry.transition,14,15,16)&&!hc_transition_before_first_frame(&power_entry.transition));
 char power_ready_path[1100];assert(snprintf(power_ready_path,sizeof power_ready_path,"%s/power-player-ready",root)>0);
 int power_pid=openat(profiles,"power-player.pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);assert(power_pid>=0);
 char *power_args[]={argv[0],"--fake-player",power_ready_path,NULL};
 PowerOwnerFixture power_owner={.owner={.console=&power_entry,.ready=power_ready_path},.power_write=power_pipe[1]};
 inject_lock_close_after=0;inject_lock_close_fd=power_entry.session.save_lock;unreaped=0;errno=0;
 assert(run_candidate_game(&power_entry,argv[0],power_args,power_pid,owned_power_monitor,&power_owner,&unreaped)<0&&errno==EIO&&!unreaped);
 assert(power_entry.session.monitor.finalized&&power_entry.terminal_outcome==1&&!reboot_called);
 inject_lock_close_fd=-1;
 assert(resume_candidate_completion(&power_entry)==1&&!power_entry.terminal_outcome&&reboot_called==1&&returned==1);
 assert(!close(power_pid)&&!close(power_pipe[0])&&!close(power_pipe[1])&&!close(entry_profile));
 /* A later session can publish changed SRAM and another session reload it. */
 request.session[0]=0x4a;request.epoch++;
 assert(!mkdirat(profiles,"runtime-four",0700));int four=openat(profiles,"runtime-four",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(four>=0);
 HCDirectSession changed=HC_DIRECT_SESSION_INITIALIZER;session_nonce[0]=0x4b;
 assert(!hc_direct_session_prepare(&changed,profiles,root,romdir,argv[4],&request,four,session_nonce,NULL,before,back,off));
 int late_release[2],late_done[2];assert(!pipe(late_release)&&!pipe(late_done));
 LateWriter late_writer={.release=late_release[1],.done=late_done[0]};
 assert(!hc_direct_session_begin_protected(&changed,fixture_join_late_writer,&late_writer));
 fd=openat(four,changed.binding.sram_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"later",5)==5&&!close(fd));
 assert(!pipe(input)&&!pipe(ready)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;
 assert(!hc_stock_power_init(&power,input[0],1,116,0));pid_t child=fork();assert(child>=0);
 if(!child){
  close(ready[0]);pid_t late=fork();assert(late>=0);
  if(!late){char go;close(late_release[1]);close(late_done[0]);
   assert(read(late_release[0],&go,1)==1);int save=openat(four,changed.binding.sram_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);
   assert(save>=0&&write(save,"after",5)==5&&!close(save));assert(write(late_done[1],"D",1)==1);_exit(0);}
  signal(SIGTERM,stop_cleanly);assert(write(ready[1],"R",1)==1);for(;;)pause();}
 close(late_release[0]);close(late_done[1]);
 close(ready[1]);char signal_ready;assert(read(ready[0],&signal_ready,1)==1&&!close(ready[0]));int pending=0;
 assert(hc_direct_session_step(&changed,&power,child,&pending,1)==2);
 assert(before_called==2&&returned==1&&changed.monitor.save_result==0&&changed.publish.workspace[0]);
 /* The callback waited for the fixture descendant's final write. */
 assert(!hc_direct_session_clear_pending(&changed));
 assert(!hc_direct_session_close(&changed)&&!hc_direct_session_return_to_menu(&changed)&&returned==2);
 assert(!close(late_release[1])&&!close(late_done[0])&&!close(input[0])&&!close(input[1])&&!close(four));
 request.session[0]=0x4c;request.epoch++;
 assert(!mkdirat(profiles,"runtime-five",0700));int five=openat(profiles,"runtime-five",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(five>=0);
 HCDirectSession reloaded=HC_DIRECT_SESSION_INITIALIZER;session_nonce[0]=0x4d;
 assert(!hc_direct_session_prepare(&reloaded,profiles,root,romdir,argv[4],&request,five,session_nonce,NULL,before,back,off));
 fd=openat(five,reloaded.binding.sram_name,O_RDONLY|O_NOFOLLOW);memset(sram,0,sizeof sram);
 assert(fd>=0&&read(fd,sram,5)==5&&!strcmp(sram,"after")&&!close(fd));
 fd=openat(five,reloaded.binding.rtc_name,O_RDONLY|O_NOFOLLOW);memset(rtc,0,sizeof rtc);
 assert(fd>=0&&read(fd,rtc,5)==5&&!strcmp(rtc,"clock")&&!close(fd));
 /* A failed pre-launch attempt can be cancelled only after the caller has
  * established that no game process remains. */
 assert(!hc_direct_session_begin(&reloaded));assert(hc_direct_session_close(&reloaded)<0&&reloaded.ready);
 assert(!hc_direct_session_abort_launch(&reloaded));
 assert(!hc_direct_session_close(&reloaded)&&!close(five));
 /* A required save disappearing must be reported before the menu handoff;
  * the private profile remains available for the caller to preserve. */
 request.session[0]=0x52;request.epoch++;
 assert(!mkdirat(profiles,"runtime-save-error",0700));int error_profile=openat(profiles,"runtime-save-error",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(error_profile>=0);
 Context error_console={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};HCDirectSession *save_error=&error_console.session;session_nonce[0]=0x53;
 assert(!hc_direct_session_prepare(save_error,profiles,root,romdir,argv[4],&request,error_profile,session_nonce,NULL,before,back,off));
 assert(!hc_direct_session_begin(save_error));assert(!unlinkat(error_profile,save_error->binding.sram_name,0));
 assert(!pipe(input)&&!pipe(ready)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;
 assert(!hc_stock_power_init(&power,input[0],1,116,0));child=fork();assert(child>=0);
 if(!child){close(ready[0]);signal(SIGTERM,stop_cleanly);assert(write(ready[1],"R",1)==1);for(;;)pause();}
 close(ready[1]);assert(read(ready[0],&signal_ready,1)==1&&!close(ready[0]));pending=0;
 assert(hc_direct_session_step(save_error,&power,child,&pending,1)==2&&save_error->monitor.save_result<0&&returned==2);
 assert(complete_session(&error_console,2)<0&&save_error->ready&&save_error->started&&returned==2);
 assert(hc_direct_session_return_to_menu(save_error)<0&&returned==2);
 fd=openat(error_profile,save_error->binding.rtc_name,O_RDONLY|O_NOFOLLOW);assert(fd>=0&&!close(fd));
 assert(!hc_direct_session_close(save_error));back_fail_once=1;errno=0;
 assert(hc_direct_session_return_to_menu(save_error)<0&&errno==EIO&&returned==3);
 assert(hc_direct_session_return_to_menu(save_error)<0&&returned==3);
 assert(!close(input[0])&&!close(input[1])&&!close(error_profile));
 assert(!mkdirat(profiles,"runtime-invalid",0700));int invalid=openat(profiles,"runtime-invalid",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(invalid>=0);
 HCDirectSession invalid_session=HC_DIRECT_SESSION_INITIALIZER;uint8_t zero_nonce[16]={0};
 assert(hc_direct_session_prepare(&invalid_session,profiles,root,romdir,argv[4],&request,invalid,zero_nonce,NULL,before,back,off)<0);
 assert(!invalid_session.started&&!invalid_session.ready&&!close(invalid));
 /* Power-off is requested by the monitor but must wait until the owner has
  * inspected the result and released its descriptors. */
 request.session[0]=0x50;request.epoch++;
 assert(!mkdirat(profiles,"runtime-power",0700));int power_profile=openat(profiles,"runtime-power",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(power_profile>=0);
 HCDirectSession power_session=HC_DIRECT_SESSION_INITIALIZER;session_nonce[0]=0x51;
 assert(!hc_direct_session_prepare(&power_session,profiles,root,romdir,argv[4],&request,power_profile,session_nonce,NULL,before,back,off));
 fd=openat(power_profile,power_session.binding.sram_name,O_RDONLY|O_NOFOLLOW);memset(sram,0,sizeof sram);
 assert(fd>=0&&read(fd,sram,5)==5&&!strcmp(sram,"after")&&!close(fd));
 assert(!hc_direct_session_begin(&power_session));assert(!pipe(input)&&!pipe(ready)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));
 power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&power,input[0],1,116,0));power.triggered=1;
 child=fork();assert(child>=0);if(!child){close(ready[0]);signal(SIGTERM,stop_cleanly);assert(write(ready[1],"R",1)==1);for(;;)pause();}
 close(ready[1]);assert(read(ready[0],&signal_ready,1)==1&&!close(ready[0]));pending=0;
 assert(hc_direct_session_step(&power_session,&power,child,&pending,0)==1);
 assert(!off_called&&power_session.monitor.finalized&&power_session.monitor.save_result==2);
 assert(hc_direct_session_poweroff(&power_session)<0&&!off_called);
 assert(!hc_direct_session_close(&power_session));off_fail_once=1;
 errno=0;assert(hc_direct_session_poweroff(&power_session)<0&&errno==EIO&&off_called==1);
 assert(!hc_direct_session_poweroff(&power_session)&&off_called==2);
 assert(hc_direct_session_poweroff(&power_session)<0&&off_called==2);
 assert(!close(input[0])&&!close(input[1])&&!close(power_profile));
 /* A power press arriving while RESET cleanup is finishing takes priority
  * over the deferred menu callback. */
 request.session[0]=0x54;request.epoch++;
 assert(!mkdirat(profiles,"runtime-late-power",0700));int late_profile=openat(profiles,"runtime-late-power",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(late_profile>=0);
 Context late_console={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};HCDirectSession *late=&late_console.session;session_nonce[0]=0x55;
 assert(!hc_direct_session_prepare(late,profiles,root,romdir,argv[4],&request,late_profile,session_nonce,NULL,before,back,off));
 assert(!hc_direct_session_begin(late)&&!pipe(input)&&!pipe(ready)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));
 power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&power,input[0],1,116,0));
 child=fork();assert(child>=0);if(!child){close(ready[0]);signal(SIGTERM,stop_cleanly);assert(write(ready[1],"R",1)==1);for(;;)pause();}
 close(ready[1]);assert(read(ready[0],&signal_ready,1)==1&&!close(ready[0]));pending=0;
 assert(hc_direct_session_step(late,&power,child,&pending,1)==2&&returned==3);
 unsigned char event[16]={0};event[8]=1;event[10]=116;
 assert(write(input[1],event,sizeof event)==sizeof event);
 off_fail_once=1;errno=0;
 assert(complete_session(&late_console,2)<0&&errno==EIO&&returned==3&&off_called==3);
 assert(!late->started&&late->power_requested);
 assert(complete_session(&late_console,2)==1&&returned==3&&off_called==4);
 assert(!close(input[0])&&!close(input[1])&&!close(late_profile));
 /* When publication and descriptor close both fail, keep the session and
  * evidence until close can be retried; do not run the menu callback early. */
 request.session[0]=0x56;request.epoch++;
 assert(!mkdirat(profiles,"runtime-close-error",0700));int close_profile=openat(profiles,"runtime-close-error",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(close_profile>=0);
 HCDirectSession close_error=HC_DIRECT_SESSION_INITIALIZER;session_nonce[0]=0x57;
 assert(!hc_direct_session_prepare(&close_error,profiles,root,romdir,argv[4],&request,close_profile,session_nonce,NULL,before,back,off));
 fd=openat(close_profile,close_error.binding.sram_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"fault",5)==5&&!close(fd));
 assert(!hc_direct_session_begin(&close_error)&&!pipe(input)&&!pipe(ready)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));
 power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&power,input[0],1,116,0));
 child=fork();assert(child>=0);if(!child){close(ready[0]);signal(SIGTERM,stop_cleanly);assert(write(ready[1],"R",1)==1);for(;;)pause();}
 close(ready[1]);assert(read(ready[0],&signal_ready,1)==1&&!close(ready[0]));pending=0;inject_evidence_failure=1;
 assert(hc_direct_session_step(&close_error,&power,child,&pending,1)==2);
 assert(close_error.monitor.save_result<0&&close_error.publication_close_errno==EIO&&close_error.publish.evidence==inject_close_fd);
 assert(hc_direct_session_close(&close_error)<0&&close_error.started&&hc_direct_session_return_to_menu(&close_error)<0);
 inject_evidence_failure=0;inject_close_fd=-1;
 assert(!hc_direct_session_close(&close_error)&&!hc_direct_session_return_to_menu(&close_error));
 fd=openat(close_profile,close_error.binding.sram_name,O_RDONLY|O_NOFOLLOW);memset(sram,0,sizeof sram);
 assert(fd>=0&&read(fd,sram,5)==5&&!strcmp(sram,"fault")&&!close(fd));
 /* Only the test fixture removes its synthetic failed record, after checking
  * it survived, so the next independent interrupted-record case is isolated. */
 HCDirectSaveBinding failure_record=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 assert(!hc_direct_save_binding_prepare(&failure_record,profiles,root,romdir,argv[4],&request,geteuid()));
 int failure_dir=openat(failure_record.dirs[4],close_error.publish.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(failure_dir>=0);
 assert(!unlinkat(failure_dir,"save.tmp",0)&&!unlinkat(failure_dir,"expected.bundle",0)&&!close(failure_dir));
 assert(!unlinkat(failure_record.dirs[4],close_error.publish.workspace,AT_REMOVEDIR)&&!hc_direct_save_binding_close(&failure_record));
 assert(!close(input[0])&&!close(input[1])&&!close(close_profile));
 /* An uncertain publication through the entry must preserve the session
  * and its profile; neither the automatic nor manual retry may return to
  * the menu while this result remains unresolved. */
 assert(!mkdirat(profiles,"runtime-entry-uncertain",0700));
 int uncertain_profile=openat(profiles,"runtime-entry-uncertain",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(uncertain_profile>=0);
 Context uncertain={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};session_nonce[0]=0x5b;
 assert(!prepare_session(&uncertain,profiles,root,romdir,argv[4],&request,uncertain_profile,session_nonce));
 HCDirectPlayerConfig uncertain_config=HC_DIRECT_PLAYER_CONFIG_INITIALIZER;uint8_t uncertain_config_nonce[16]={0xb1};
 assert(!hc_direct_player_config_prepare(&uncertain_config,profiles,uncertain_profile,uncertain_config_nonce));
 uncertain.player_config=&uncertain_config;
 fd=openat(uncertain_profile,uncertain.session.binding.sram_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"fault",5)==5&&!close(fd));
 assert(!pipe(input)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;
 assert(!hc_stock_power_init(&power,input[0],1,116,0));uncertain.power=&power;
 assert(!hc_transition_init(&uncertain.transition,14,15,16)&&!hc_transition_before_first_frame(&uncertain.transition));
 char uncertain_ready[1100];assert(snprintf(uncertain_ready,sizeof uncertain_ready,"%s/player-uncertain",root)>0);
 int uncertain_pid=openat(profiles,"player-uncertain.pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);assert(uncertain_pid>=0);
 char *uncertain_args[]={argv[0],"--fake-player",uncertain_ready,NULL};OwnerFixture uncertain_owner={.console=&uncertain,.ready=uncertain_ready};
 int before_uncertain_return=returned;inject_evidence_failure=1;unreaped=0;
 assert(run_candidate_game(&uncertain,argv[0],uncertain_args,uncertain_pid,owned_monitor,&uncertain_owner,&unreaped)<0&&!unreaped);
 assert(uncertain.terminal_outcome==2&&uncertain.session.monitor.save_result<0&&uncertain.session.started&&uncertain_config.started&&returned==before_uncertain_return);
 assert(resume_candidate_completion(&uncertain)<0&&uncertain.terminal_outcome==2&&returned==before_uncertain_return);
 fd=openat(uncertain_profile,uncertain.session.binding.sram_name,O_RDONLY|O_NOFOLLOW);memset(sram,0,sizeof sram);
 assert(fd>=0&&read(fd,sram,5)==5&&!strcmp(sram,"fault")&&!close(fd));
 inject_evidence_failure=0;inject_close_fd=-1;assert(!hc_direct_player_config_close(&uncertain_config)&&!hc_direct_session_close(&uncertain.session));
 HCDirectSaveBinding uncertain_record=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 assert(!hc_direct_save_binding_prepare(&uncertain_record,profiles,root,romdir,argv[4],&request,geteuid()));
 int uncertain_dir=openat(uncertain_record.dirs[4],uncertain.session.publish.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(uncertain_dir>=0);
 assert(!unlinkat(uncertain_dir,"save.tmp",0)&&!unlinkat(uncertain_dir,"expected.bundle",0)&&!close(uncertain_dir));
 assert(!unlinkat(uncertain_record.dirs[4],uncertain.session.publish.workspace,AT_REMOVEDIR)&&!hc_direct_save_binding_close(&uncertain_record));
 assert(!close(uncertain_pid)&&!close(input[0])&&!close(input[1])&&!close(uncertain_profile));
 /* The real entry helper must finish a successful save and menu handoff,
  * without requiring a separate caller to invoke completion afterward. */
 assert(!mkdirat(profiles,"runtime-entry-success",0700));
 int success_profile=openat(profiles,"runtime-entry-success",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(success_profile>=0);
 Context success={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};session_nonce[0]=0x59;
 assert(!prepare_session(&success,profiles,root,romdir,argv[4],&request,success_profile,session_nonce));
 assert(!pipe(input)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));
 power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&power,input[0],1,116,0));
 success.power=&power;assert(!hc_transition_init(&success.transition,14,15,16)&&!hc_transition_before_first_frame(&success.transition));
 char ready_again[1100];assert(snprintf(ready_again,sizeof ready_again,"%s/player-ready-again",root)>0);
 int success_pid=openat(profiles,"player-success.pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);assert(success_pid>=0);
 HCDirectPlayerConfig config=HC_DIRECT_PLAYER_CONFIG_INITIALIZER;
 HCNonceSequence config_nonces=HC_NONCE_SEQUENCE_INITIALIZER;HCNonceEntropyOwner config_entropy=HC_NONCE_ENTROPY_OWNER_INITIALIZER;
 assert(!hc_nonce_sequence_init_owned(&config_nonces,&config_entropy));
 assert(prepare_candidate_config(&success,success_profile,&config_nonces,&config)<0&&!success.player_config&&!config.started);
 assert(!prepare_candidate_config(&success,profiles,&config_nonces,&config)&&success.player_config==&config);
 assert(!hc_nonce_sequence_destroy(&config_nonces)&&!hc_nonce_entropy_close(&config_entropy));
 HCCandidatePlayerArgs rejected_args={0};config.profile=profiles;
 assert(candidate_player_args(&success,&rejected_args)<0&&!rejected_args.argv[0]);config.profile=success_profile;
 HCCandidatePlayerArgs success_args={0};assert(!candidate_player_args(&success,&success_args));
 char expected_config[64];assert(snprintf(expected_config,sizeof expected_config,"/proc/self/fd/%d",config.fd)>0);
 assert(!strcmp(success_args.save,expected_config)&&!strcmp(success_args.argv[6],"--appendconfig")&&success_args.argv[8]==success_args.content&&!success_args.argv[9]);
 char profile_fd_env[32];assert(snprintf(profile_fd_env,sizeof profile_fd_env,"%d",success_profile)>0);
 assert(!setenv("HC_DIRECT_FAKE_READY",ready_again,1)&&!setenv("HC_DIRECT_FAKE_PROFILE_FD",profile_fd_env,1)&&!setenv("HC_DIRECT_FAKE_ROM_SHA256",request.digest,1));
 OwnerFixture success_owner={.console=&success,.ready=ready_again};
 int before_was=before_called,returned_was=returned;unreaped=0;
 /* One transient close error should be retried before menu handoff. */
 inject_lock_close_after=0;inject_lock_close_fd=success.session.save_lock;inject_lock_close_once=1;
 assert(run_candidate_game(&success,argv[0],success_args.argv,success_pid,owned_monitor,&success_owner,&unreaped)==2&&!unreaped);
 assert(!unsetenv("HC_DIRECT_FAKE_READY")&&!unsetenv("HC_DIRECT_FAKE_PROFILE_FD")&&!unsetenv("HC_DIRECT_FAKE_ROM_SHA256"));
 assert(!inject_lock_close_once&&inject_lock_close_fd==-1);
 assert(!config.started);
 assert(before_called==before_was+1&&returned==returned_was+1&&success.transition.phase==HC_COMPLETE&&!success.session.started&&!success.terminal_outcome&&success.session.monitor.save_result==0);
 assert(!close(success_pid)&&!close(input[0])&&!close(input[1])&&!close(success_profile));
 /* A failed exec must not return to the menu as if a player had run, and
  * must leave the prepared profile for the caller to inspect or preserve. */
 assert(!mkdirat(profiles,"runtime-exec-failure",0700));
 int exec_profile=openat(profiles,"runtime-exec-failure",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(exec_profile>=0);
 Context exec_failure={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};session_nonce[0]=0x5a;
 assert(!prepare_session(&exec_failure,profiles,root,romdir,argv[4],&request,exec_profile,session_nonce));
 assert(!pipe(input)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;
 assert(!hc_stock_power_init(&power,input[0],1,116,0));exec_failure.power=&power;
 int exec_pid=openat(profiles,"exec-failure.pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);assert(exec_pid>=0);
 char *exec_args[]={"missing-player",NULL};int returned_before=returned;unreaped=0;errno=0;
 assert(run_candidate_game(&exec_failure,"/no-such-hakchi-player",exec_args,exec_pid,monitor,&exec_failure,&unreaped)<0&&errno==ENOENT&&!unreaped);
 assert(exec_failure.session.started&&exec_failure.session.ready&&exec_failure.session.active&&!exec_failure.terminal_outcome&&returned==returned_before);
 fd=openat(exec_profile,exec_failure.session.binding.sram_name,O_RDONLY|O_NOFOLLOW);memset(sram,0,sizeof sram);
 assert(fd>=0&&read(fd,sram,5)==5&&!strcmp(sram,"front")&&!close(fd));
 assert(!hc_direct_session_abort_launch(&exec_failure.session)&&!hc_direct_session_close(&exec_failure.session));
 assert(!close(exec_pid)&&!close(input[0])&&!close(input[1])&&!close(exec_profile));
 /* A failed menu transition after a clean exit still publishes both save
  * regions; a fresh session must recover the new SRAM and unchanged clock. */
 request.session[0]=0x70;request.epoch++;
 assert(!mkdirat(profiles,"runtime-transition-error",0700));
 int transition_profile=openat(profiles,"runtime-transition-error",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(transition_profile>=0);
 HCDirectSession transition_error=HC_DIRECT_SESSION_INITIALIZER;session_nonce[0]=0x71;
 assert(!hc_direct_session_prepare(&transition_error,profiles,root,romdir,argv[4],&request,transition_profile,session_nonce,NULL,before,back,off));
 fd=openat(transition_profile,transition_error.binding.sram_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"proof",5)==5&&!close(fd));
 assert(!hc_direct_session_begin(&transition_error)&&!pipe(input)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));
 power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&power,input[0],1,116,0));
 child=fork();assert(child>=0);if(!child)_exit(0);
 siginfo_t transition_info;memset(&transition_info,0,sizeof transition_info);
 assert(!waitid(P_PID,child,&transition_info,WEXITED|WNOWAIT)&&transition_info.si_pid==child);
 int returns_before=returned;pending=0;before_fail=1;errno=0;
 assert(hc_direct_session_step(&transition_error,&power,child,&pending,0)<0&&errno==EPROTO);before_fail=0;
 assert(transition_error.monitor.finalized&&transition_error.monitor.save_result==0&&!transition_error.monitor.save_errno&&returned==returns_before);
 assert(!hc_direct_session_close(&transition_error)&&!close(input[0])&&!close(input[1])&&!close(transition_profile));
 request.session[0]=0x72;request.epoch++;session_nonce[0]=0x73;
 assert(!mkdirat(profiles,"runtime-transition-reload",0700));
 int transition_reload=openat(profiles,"runtime-transition-reload",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(transition_reload>=0);
 HCDirectSession transition_restored=HC_DIRECT_SESSION_INITIALIZER;
 assert(!hc_direct_session_prepare(&transition_restored,profiles,root,romdir,argv[4],&request,transition_reload,session_nonce,NULL,before,back,off));
 fd=openat(transition_reload,transition_restored.binding.sram_name,O_RDONLY|O_NOFOLLOW);memset(sram,0,sizeof sram);
 assert(fd>=0&&read(fd,sram,5)==5&&!strcmp(sram,"proof")&&!close(fd));
 fd=openat(transition_reload,transition_restored.binding.rtc_name,O_RDONLY|O_NOFOLLOW);memset(rtc,0,sizeof rtc);
 assert(fd>=0&&read(fd,rtc,5)==5&&!strcmp(rtc,"clock")&&!close(fd));
 assert(!hc_direct_session_close(&transition_restored)&&!close(transition_reload));
 /* If the monitor fails while the player is alive, the owner stops and
  * reaps it. A confirmed clean stop must still publish the real save pair. */
 request.session[0]=0x74;request.epoch++;session_nonce[0]=0x75;
 assert(!mkdirat(profiles,"runtime-owner-error",0700));
 int owner_profile=openat(profiles,"runtime-owner-error",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(owner_profile>=0);
 Context owner_error={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};
 assert(!prepare_session(&owner_error,profiles,root,romdir,argv[4],&request,owner_profile,session_nonce));
 fd=openat(owner_profile,owner_error.session.binding.sram_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"abort",5)==5&&!close(fd));
 assert(!pipe(input)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;
 assert(!hc_stock_power_init(&power,input[0],1,116,0));owner_error.power=&power;
 char owner_ready[1100];assert(snprintf(owner_ready,sizeof owner_ready,"%s/player-owner-error",root)>0);
 int owner_pid=openat(profiles,"player-owner-error.pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);assert(owner_pid>=0);
 char *owner_args[]={argv[0],"--fake-player",owner_ready,NULL};OwnerFixture owner_fixture={.console=&owner_error,.ready=owner_ready};
 int previous_returns=returned;unreaped=0;errno=0;
 assert(run_candidate_game(&owner_error,argv[0],owner_args,owner_pid,owned_failed_monitor,&owner_fixture,&unreaped)<0&&errno==EIO&&!unreaped);
 assert(owner_error.session.monitor.finalized&&owner_error.session.monitor.save_result==0&&returned==previous_returns);
 assert(!hc_direct_session_close(&owner_error.session)&&!close(owner_pid)&&!close(input[0])&&!close(input[1])&&!close(owner_profile));
 request.session[0]=0x76;request.epoch++;session_nonce[0]=0x77;
 assert(!mkdirat(profiles,"runtime-owner-reload",0700));
 int owner_reload=openat(profiles,"runtime-owner-reload",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(owner_reload>=0);
 HCDirectSession owner_restored=HC_DIRECT_SESSION_INITIALIZER;
 assert(!hc_direct_session_prepare(&owner_restored,profiles,root,romdir,argv[4],&request,owner_reload,session_nonce,NULL,before,back,off));
 fd=openat(owner_reload,owner_restored.binding.sram_name,O_RDONLY|O_NOFOLLOW);memset(sram,0,sizeof sram);
 assert(fd>=0&&read(fd,sram,5)==5&&!strcmp(sram,"abort")&&!close(fd));
 fd=openat(owner_reload,owner_restored.binding.rtc_name,O_RDONLY|O_NOFOLLOW);memset(rtc,0,sizeof rtc);
 assert(fd>=0&&read(fd,rtc,5)==5&&!strcmp(rtc,"clock")&&!close(fd));
 assert(!hc_direct_session_close(&owner_restored)&&!close(owner_reload));
 /* A forced or abnormal stop cannot authenticate a final save; retain the
  * private profile and report uncertainty without changing the prior save. */
 request.session[0]=0x78;request.epoch++;session_nonce[0]=0x79;
 assert(!mkdirat(profiles,"runtime-owner-abnormal",0700));
 int abnormal_profile=openat(profiles,"runtime-owner-abnormal",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(abnormal_profile>=0);
 Context abnormal={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};
 assert(!prepare_session(&abnormal,profiles,root,romdir,argv[4],&request,abnormal_profile,session_nonce));
 fd=openat(abnormal_profile,abnormal.session.binding.sram_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"crash",5)==5&&!close(fd));
 assert(!pipe(input)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;
 assert(!hc_stock_power_init(&power,input[0],1,116,0));abnormal.power=&power;
 char abnormal_ready[1100];assert(snprintf(abnormal_ready,sizeof abnormal_ready,"%s/player-owner-abnormal",root)>0);
 int abnormal_pid=openat(profiles,"player-owner-abnormal.pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);assert(abnormal_pid>=0);
 char *abnormal_args[]={argv[0],"--fake-player-dies",abnormal_ready,NULL};OwnerFixture abnormal_fixture={.console=&abnormal,.ready=abnormal_ready};
 previous_returns=returned;unreaped=0;errno=0;
 assert(run_candidate_game(&abnormal,argv[0],abnormal_args,abnormal_pid,owned_failed_monitor,&abnormal_fixture,&unreaped)<0&&errno==EIO&&!unreaped);
 assert(abnormal.session.monitor.finalized&&abnormal.session.monitor.save_result<0&&returned==previous_returns);
 fd=openat(abnormal_profile,abnormal.session.binding.sram_name,O_RDONLY|O_NOFOLLOW);memset(sram,0,sizeof sram);
 assert(fd>=0&&read(fd,sram,5)==5&&!strcmp(sram,"crash")&&!close(fd));
 assert(!hc_direct_session_close(&abnormal.session)&&!close(abnormal_pid)&&!close(input[0])&&!close(input[1])&&!close(abnormal_profile));
 request.session[0]=0x7a;request.epoch++;session_nonce[0]=0x7b;
 assert(!mkdirat(profiles,"runtime-abnormal-reload",0700));
 int abnormal_reload=openat(profiles,"runtime-abnormal-reload",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(abnormal_reload>=0);
 HCDirectSession abnormal_restored=HC_DIRECT_SESSION_INITIALIZER;
 assert(!hc_direct_session_prepare(&abnormal_restored,profiles,root,romdir,argv[4],&request,abnormal_reload,session_nonce,NULL,before,back,off));
 fd=openat(abnormal_reload,abnormal_restored.binding.sram_name,O_RDONLY|O_NOFOLLOW);memset(sram,0,sizeof sram);
 assert(fd>=0&&read(fd,sram,5)==5&&!strcmp(sram,"abort")&&!close(fd));
 assert(!hc_direct_session_close(&abnormal_restored)&&!close(abnormal_reload));
 /* If the owner temporarily cannot reap a child, the eventual blocking
  * reap must still use the confirmed wait status to capture its save. */
 request.session[0]=0x7c;request.epoch++;session_nonce[0]=0x7d;
 assert(!mkdirat(profiles,"runtime-late-reap",0700));
 int late_reap_profile=openat(profiles,"runtime-late-reap",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(late_reap_profile>=0);
 Context late_reap={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};
 assert(!prepare_session(&late_reap,profiles,root,romdir,argv[4],&request,late_reap_profile,session_nonce));
 fd=openat(late_reap_profile,late_reap.session.binding.sram_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"reapt",5)==5&&!close(fd));
 child=fork();assert(child>=0);if(!child)_exit(0);
 late_reap.capture_eligible=1;assert(!retain_unreaped_candidate(&late_reap,child));
 assert(late_reap.session.monitor.finalized&&late_reap.session.monitor.save_result==0);
 assert(!hc_direct_session_close(&late_reap.session)&&!close(late_reap_profile));
 /* A late abnormal exit is reaped, but its final save is uncertain and
  * must be reported separately from the original owner error. */
 request.session[0]=0x82;request.epoch++;session_nonce[0]=0x83;
 assert(!mkdirat(profiles,"runtime-late-abnormal",0700));
 int late_abnormal_profile=openat(profiles,"runtime-late-abnormal",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(late_abnormal_profile>=0);
 Context late_abnormal={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};
 assert(!prepare_session(&late_abnormal,profiles,root,romdir,argv[4],&request,late_abnormal_profile,session_nonce));
 child=fork();assert(child>=0);if(!child)_exit(7);late_abnormal.capture_eligible=1;errno=0;
 assert(retain_unreaped_candidate(&late_abnormal,child)==1&&errno==EIO&&late_abnormal.session.monitor.finalized&&late_abnormal.session.monitor.save_result<0);
 assert(!hc_direct_session_close(&late_abnormal.session)&&!close(late_abnormal_profile));
 /* A child that outlives an unconfirmed exec handshake is reaped but its
  * clean status is not sufficient to publish a save. */
 request.session[0]=0x80;request.epoch++;session_nonce[0]=0x81;
 assert(!mkdirat(profiles,"runtime-unconfirmed-exec",0700));
 int unconfirmed_profile=openat(profiles,"runtime-unconfirmed-exec",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(unconfirmed_profile>=0);
 Context unconfirmed={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};
 assert(!prepare_session(&unconfirmed,profiles,root,romdir,argv[4],&request,unconfirmed_profile,session_nonce));
 child=fork();assert(child>=0);if(!child)_exit(0);errno=0;
 assert(retain_unreaped_candidate(&unconfirmed,child)==1&&errno==EPERM&&!unconfirmed.session.monitor.finalized);
 assert(!hc_direct_session_abort_launch(&unconfirmed.session)&&!hc_direct_session_close(&unconfirmed.session)&&!close(unconfirmed_profile));
 /* If another actor reaped the child, no wait status is available and no
  * save capture or handoff can be claimed. */
 request.session[0]=0x7e;request.epoch++;session_nonce[0]=0x7f;
 assert(!mkdirat(profiles,"runtime-unknown-reap",0700));
 int unknown_profile=openat(profiles,"runtime-unknown-reap",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(unknown_profile>=0);
 Context unknown_reap={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};
 assert(!prepare_session(&unknown_reap,profiles,root,romdir,argv[4],&request,unknown_profile,session_nonce));
 unknown_reap.capture_eligible=1;errno=0;assert(retain_unreaped_candidate(&unknown_reap,child)<0&&errno==ECHILD&&!unknown_reap.session.monitor.finalized);
 assert(!hc_direct_session_abort_launch(&unknown_reap.session)&&!hc_direct_session_close(&unknown_reap.session)&&!close(unknown_profile));
 /* A selection that no longer names the held ROM must fail before fork;
  * no PID or player can be created from an outdated session binding. */
 request.session[0]=0x84;request.epoch++;session_nonce[0]=0x85;
 assert(!mkdirat(profiles,"runtime-changed-rom",0700));
 int changed_rom_profile=openat(profiles,"runtime-changed-rom",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(changed_rom_profile>=0);
 Context changed_rom={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};
 assert(!prepare_session(&changed_rom,profiles,root,romdir,argv[4],&request,changed_rom_profile,session_nonce));
 assert(!pipe(input)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));power=(HCStockPowerInput)HC_STOCK_POWER_INPUT_INITIALIZER;
 assert(!hc_stock_power_init(&power,input[0],1,116,0));changed_rom.power=&power;
 int changed_rom_pid=openat(profiles,"player-changed-rom.pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);assert(changed_rom_pid>=0);
 assert(!renameat(romdir,argv[4],romdir,"hidden-rom"));
 char *changed_rom_args[]={argv[0],"--fake-player",ready_again,NULL};unreaped=9;errno=0;
 assert(run_candidate_game(&changed_rom,argv[0],changed_rom_args,changed_rom_pid,owned_monitor,&success_owner,&unreaped)<0&&errno==EIO&&!unreaped);
 struct stat pidstat;assert(!fstat(changed_rom_pid,&pidstat)&&pidstat.st_size==0);
 assert(!renameat(romdir,"hidden-rom",romdir,argv[4]));
 assert(!hc_direct_session_abort_launch(&changed_rom.session)&&!hc_direct_session_close(&changed_rom.session));
 assert(!close(changed_rom_pid)&&!close(input[0])&&!close(input[1])&&!close(changed_rom_profile));
 /* An unfinished checkpoint stops preparation without authorizing gameplay. */
 assert(!mkdirat(profiles,"runtime-control",0700));int control=openat(profiles,"runtime-control",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(control>=0);
 Context clean_control={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};session_nonce[0]=0x58;
 assert(!prepare_session(&clean_control,profiles,root,romdir,argv[4],&request,control,session_nonce));
 assert(!hc_direct_session_abort_launch(&clean_control.session));
 assert(!hc_direct_session_close(&clean_control.session)&&!close(control));
 HCDirectSaveBinding inspect=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 assert(!hc_direct_save_binding_prepare(&inspect,profiles,root,romdir,argv[4],&request,geteuid()));
 assert(!mkdirat(inspect.dirs[4],"checkpoint-4e000000000000000000000000000000",0700));
 assert(!hc_direct_save_binding_close(&inspect));
 assert(!mkdirat(profiles,"runtime-blocked",0700));int blocked=openat(profiles,"runtime-blocked",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(blocked>=0);
 Context interrupted={.tracefd=-1,.session=HC_DIRECT_SESSION_INITIALIZER};session_nonce[0]=0x4f;
 assert(prepare_session(&interrupted,profiles,root,romdir,argv[4],&request,blocked,session_nonce)<0);
 assert(interrupted.session.started&&!interrupted.session.ready&&!interrupted.session.active);
 assert(!hc_direct_session_close(&interrupted.session)&&!close(blocked));
 assert(!close(one)&&!close(two)&&!close(romdir)&&!close(profiles));return 0;
}
