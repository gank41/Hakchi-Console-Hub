#define _GNU_SOURCE
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/file.h>
#include <sys/wait.h>
#include <unistd.h>
#include "direct-save-load.h"
#include "direct-save-binding.h"
#include "direct-save-bound.h"
#include "direct-save-pair.h"
#include "direct-save-pair-publish.h"
#include "direct-save-inventory.h"
#include "direct-save-pair-recovery.h"
#include "direct-pending-session.h"
#include "direct-pending-command.h"
#include "direct-save-commit.h"
#include "owned_directory.h"
#include "mbedtls/sha256.h"

static pid_t game;
static int save_parent;
static int save_profile;
static HCDirectSaveBinding *selected_binding;
static HCDirectPairPublish owner_save=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
int hc_test_pre_rename_failure=0,hc_test_post_rename_failure=0;
static int bound_writes=0,bound_fail_on=0;
static int pending_command_close_fail=0;
int hc_direct_pending_command_test_close(int fd){if(pending_command_close_fail){pending_command_close_fail=0;errno=EIO;return -1;}return close(fd);}
static int evidence_fail=0;
static int marker_write_fail=0,marker_file_sync_fail=0,marker_sync_fail=0,marker_crash=0;
int hc_direct_pair_test_marker_write(int fd,uid_t owner,const void *bytes,size_t size){
 if(marker_crash==1)_exit(77);
 if(marker_write_fail){assert(pwrite(fd,"x",1,0)==1);errno=ENOSPC;return -1;}
 if(marker_file_sync_fail){assert(pwrite(fd,bytes,size,0)==(ssize_t)size);errno=EIO;return -1;}
 return hc_write_checkpoint_file(fd,owner,bytes,size);
}
int hc_direct_pair_test_marker_sync(int fd){if(marker_crash==2)_exit(78);if(marker_sync_fail){errno=EIO;return -1;}return fsync(fd);}
static int evidence_invalid=0,evidence_close_fault=-1;
static int old_save_close_fault=0;
static int prepare_invalid=0,prepare_crash=0;
static int pending_sync_fail_fd=-1,pending_close_fail_fd=-1;
int hc_direct_test_pending_sync(int fd){if(fd==pending_sync_fail_fd){errno=EIO;return -1;}return fsync(fd);}
int hc_direct_test_pending_close(int fd){if(fd==pending_close_fail_fd){errno=EIO;return -1;}return close(fd);}
void hc_direct_pair_test_after_prepare_open(int fd,int stage){if(prepare_crash==stage)_exit(80+stage);if(prepare_invalid==stage){assert(!fchmod(fd,stage==1?0755:0644));evidence_close_fault=fd;}}
int hc_autosave_test_close_old(int fd){if(old_save_close_fault){errno=EIO;return -1;}return close(fd);}
int hc_direct_pair_test_evidence(int fd,uid_t owner,const void *bytes,size_t size){
 if(evidence_fail){assert(pwrite(fd,"x",1,0)==1);errno=ENOSPC;return -1;}
 return hc_write_checkpoint_file(fd,owner,bytes,size);
}
void hc_direct_pair_test_after_evidence_open(int fd){if(evidence_invalid){assert(!fchmod(fd,0644));evidence_close_fault=fd;}}
int hc_direct_pair_test_close(int fd){if(fd==evidence_close_fault){errno=EIO;return -1;}return close(fd);}
static int recovery_close_fault=-1;
static int commit_close_fail=0;
int hc_direct_commit_test_close(int fd){if(commit_close_fail){errno=EIO;return -1;}return close(fd);}
int hc_direct_pair_recovery_test_close(int fd){if(fd==recovery_close_fault){errno=EIO;return -1;}return close(fd);}
int hc_direct_bound_test_write(int fd,uid_t owner,const void *bytes,size_t size){
 bound_writes++;if(bound_fail_on==bound_writes){assert(pwrite(fd,"x",1,0)==1);errno=ENOSPC;return -1;}
 return hc_write_checkpoint_file(fd,owner,bytes,size);
}
static int pair_publish_result,pair_publish_errno,pair_close_errno;
static unsigned pair_publish_calls;
static int publish_pair(void *ignored,int status){
 (void)ignored;uint8_t nonce[16]={0};nonce[0]=pair_publish_calls++?0x74:8;
 pair_publish_result=hc_direct_pair_publish(&owner_save,selected_binding,save_profile,3|HC_DIRECT_SKIP_UNCHANGED,nonce,status);
 pair_publish_errno=pair_publish_result<0?(errno?errno:EIO):0;
 if(hc_direct_pair_publish_close(&owner_save))pair_close_errno=errno?errno:EIO;
 if(pair_publish_result<0){errno=pair_publish_errno;return pair_publish_result;}
 if(pair_close_errno){errno=pair_close_errno;return pair_publish_result==0?-2:-1;}
 return pair_publish_result;
}
static int folder(int parent,const char *name){assert(!mkdirat(parent,name,0700));int fd=openat(parent,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(fd>=0);return fd;}
static void make_completed(int parent,const HCLaunchRequest *request,const unsigned char *bundle,size_t length,unsigned index,char name[44]){
 uint8_t nonce[16]={0x40};nonce[1]=(uint8_t)index;
 assert(snprintf(name,44,"checkpoint-40%02x0000000000000000000000000000",index)==43);
 int dir=folder(parent,name),fd=openat(dir,"expected.bundle",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,bundle,length)==(ssize_t)length&&!close(fd));
 unsigned char marker[HC_DIRECT_COMMIT_BYTES];assert(!hc_direct_commit_encode(request,nonce,bundle,length,marker));
 fd=openat(dir,"commit.ok",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,marker,sizeof marker)==sizeof marker&&!close(fd)&&!close(dir));
}
static int hc_test_is_eventfd(int fd){return fd==14||fd==15||fd==16;}
static int hc_test_wait_counter(int fd,int timeout,uint64_t *v){assert(fd==14&&timeout==5000);*v=1;return 0;}
static int hc_test_notify_counter(int fd){
 if(fd==15){assert(kill(game,0)==0);return 0;}
 assert(fd==16 && waitpid(game,0,WNOHANG)==-1 && errno==ECHILD);
 unsigned char bytes[512];int saved=openat(save_parent,"battery.bundle",O_RDONLY|O_NOFOLLOW);assert(saved>=0);
 ssize_t n=read(saved,bytes,sizeof bytes);assert(n>0&&!close(saved));HCDirectSavePairView pair={0};
 assert(!hc_direct_pair_decode(bytes,(size_t)n,&selected_binding->request,&pair));
 assert(pair.sram_size==3&&!memcmp(pair.sram,"new",3)&&pair.rtc_size==8&&!memcmp(pair.rtc,"newclock",8));return 0;
}
#define HC_TRANSITION_TESTING 1
#include "transitions.c"
#define HC_DIRECT_SAVE_MONITOR_CANDIDATE 1
#define HC_DIRECT_SAVE_MONITOR_TEST 1
#define RB_POWER_OFF RB_HALT
#define reboot hc_test_reboot
#define main hc_uninvoked_save_owner_main
#include "ram-menu-signal-console-owner.c"
#undef main
#undef reboot
int hc_test_reboot(int howto){(void)howto;return 0;}
static void graceful(int ignored){(void)ignored;_exit(0);}
int main(void){
 static const char digest[]="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
 char root[]="/tmp/hc-owner-save-XXXXXXXX",canonical[1024];assert(mkdtemp(root)&&realpath(root,canonical));int profiles=open(canonical,O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(profiles>=0);
 int g=folder(profiles,"CLV-U-A0001"),h=folder(g,"hakchi"),e=folder(h,HC_DIRECT_SAVE_ENGINE),d=folder(e,digest);
 assert(!close(d)&&!close(e)&&!close(h)&&!close(g));int romdir=folder(profiles,"rom"),profile=folder(profiles,"profile");
 char rom_name[69];assert(snprintf(rom_name,sizeof rom_name,"%s.smc",digest)==68);
 int fd=openat(romdir,rom_name,O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"abc",3)==3&&!close(fd));
 HCLaunchRequest request={.game="CLV-U-A0001",.session={1},.epoch=1};memcpy(request.digest,digest,sizeof digest);
 HCDirectSaveBinding binding=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 assert(!hc_direct_save_binding_prepare(&binding,profiles,canonical,romdir,rom_name,&request,geteuid()));save_parent=binding.dirs[4];
 char expected_sram[69];assert(snprintf(expected_sram,sizeof expected_sram,"%d.srm",binding.rom_fd)>0);assert(!strcmp(binding.sram_name,expected_sram));
 fd=openat(save_parent,"battery.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"old",3)==3&&!close(fd));
 fd=openat(save_parent,"battery.rtc",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"rtc",3)==3&&!close(fd));
 HCDirectSaveLoadPair loaded=HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
 char original=binding.rtc_name[0];binding.rtc_name[0]=original=='0'?'1':'0';
 assert(hc_direct_save_load_bound(&loaded,&binding,profile)<0);
 struct stat missing;errno=0;assert(fstatat(profile,binding.sram_name,&missing,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
 binding.rtc_name[0]=original;
 assert(!hc_direct_save_load_bound(&loaded,&binding,profile));
 assert(loaded.sram_present&&loaded.clock_present);
 char initial[4]={0};assert(pread(loaded.sram.target,initial,3,0)==3&&!strcmp(initial,"old"));
 assert(pread(loaded.clock.target,initial,3,0)==3&&!strcmp(initial,"rtc"));assert(!hc_direct_save_load_pair_close(&loaded));
 fd=openat(profile,binding.sram_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"new",3)==3&&!close(fd));
 fd=openat(profile,binding.rtc_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"newclock",8)==8&&!close(fd));
 selected_binding=&binding;save_profile=profile;
 int input[2],ready[2];assert(!pipe(input)&&!pipe(ready));assert(!fcntl(input[0],F_SETFL,O_NONBLOCK));
 HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&power,input[0],1,116,0));
 char lifecycle[]="/tmp/hc-owner-lifecycle-XXXXXXXX";int logfd=mkstemp(lifecycle);assert(logfd>=3);unlink(lifecycle);
 Context c={.power=&power,.tracefd=logfd};c.save=(HCDirectSaveMonitor){.parent=save_parent,.profile=profile,.owner=geteuid(),.identity=binding.identity,.source_name=binding.sram_name,
  .nonce={1},.before_reset=begin_reset,.return_to_menu=finish_reset,.poweroff=poweroff_console,.publish_pair=publish_pair,.context=&c};
 assert(!hc_ram_menu_term_install());assert(!hc_transition_init(&c.transition,14,15,16));assert(!hc_transition_before_first_frame(&c.transition));
 assert(!hc_direct_save_binding_recheck(&binding));
 game=fork();assert(game>=0);if(!game){close(ready[0]);signal(SIGTERM,graceful);assert(write(ready[1],"R",1)==1);for(;;)pause();}
 close(ready[1]);char b;assert(read(ready[0],&b,1)==1);close(ready[0]);
 assert(!kill(getpid(),SIGTERM));assert(monitor(game,&c)==2);assert(c.transition.phase==HC_COMPLETE);
 assert(c.save.finalized&&!c.save.save_result&&owner_save.workspace[0]);
 /* The owner published both files before returning to the menu. */
 char pair_first[44];memcpy(pair_first,owner_save.workspace,sizeof pair_first);uint8_t nonce[16]={8};
 assert(!strncmp(pair_first,"checkpoint-",11));
 /* Exercise an unchanged save through the real monitor callback and menu
  * handoff, using synthetic files and a fresh child process. */
 owner_save=(HCDirectPairPublish)HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
 Context unchanged_context={.power=&power,.tracefd=logfd};
 unchanged_context.save=(HCDirectSaveMonitor){.parent=save_parent,.profile=profile,.owner=geteuid(),.identity=binding.identity,.source_name=binding.sram_name,
  .nonce={1},.before_reset=begin_reset,.return_to_menu=finish_reset,.poweroff=poweroff_console,.publish_pair=publish_pair,.context=&unchanged_context};
 assert(!hc_transition_init(&unchanged_context.transition,14,15,16)&&!hc_transition_before_first_frame(&unchanged_context.transition));
 assert(!pipe(ready));game=fork();assert(game>=0);
 if(!game){close(ready[0]);signal(SIGTERM,graceful);assert(write(ready[1],"R",1)==1);for(;;)pause();}
 close(ready[1]);assert(read(ready[0],&b,1)==1);close(ready[0]);
 assert(monitor(game,&unchanged_context)==2&&unchanged_context.transition.phase==HC_COMPLETE);
 assert(unchanged_context.save.finalized&&unchanged_context.save.save_result==2&&!owner_save.workspace[0]);
 HCDirectPairRecovery evidence=HC_DIRECT_PAIR_RECOVERY_INITIALIZER;unsigned char intended[512];size_t intended_size=0;
 assert(!hc_direct_pair_collect(&evidence,&binding,pair_first,2,intended,sizeof intended,&intended_size));
 assert(!hc_direct_pair_recovery_close(&evidence));
 unsigned char current_copy[512];size_t current_size=0;
 assert(!hc_direct_pair_collect(&evidence,&binding,pair_first,3,current_copy,sizeof current_copy,&current_size));
 assert(!hc_direct_pair_recovery_close(&evidence));assert(current_size==intended_size&&!memcmp(current_copy,intended,intended_size));
 fd=openat(save_parent,"battery.bundle",O_RDONLY|O_NOFOLLOW);assert(fd>=0);unsigned char bundle[512];ssize_t n=read(fd,bundle,sizeof bundle);assert(n>0&&!close(fd));
 assert((size_t)n==intended_size&&!memcmp(bundle,intended,intended_size));
 HCDirectSavePairView pairview={0};assert(!hc_direct_pair_decode(bundle,(size_t)n,&request,&pairview));
 assert(pairview.sram_size==3&&!memcmp(pairview.sram,"new",3)&&pairview.rtc_size==8&&!memcmp(pairview.rtc,"newclock",8));
 /* An unfinished pre-launch session must block a later launch even when it
  * has not yet produced a recovery checkpoint. */
 const char *pending_name="pending-11000000000000000000000000000000";
 int pending_dir=folder(save_parent,pending_name);assert(!close(pending_dir));
 int pending_profile=folder(profiles,"pending-check");HCDirectSaveLoadPair pending_load=HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
 assert(hc_direct_save_load_bound(&pending_load,&binding,pending_profile)<0&&!hc_direct_save_load_pair_close(&pending_load));
 assert(!close(pending_profile)&&!unlinkat(profiles,"pending-check",AT_REMOVEDIR));
 assert(!unlinkat(save_parent,pending_name,AT_REMOVEDIR));
 const char *unfinished_checkpoint="checkpoint-12000000000000000000000000000000";
 int unfinished_dir=folder(save_parent,unfinished_checkpoint);assert(!close(unfinished_dir));
 HCDirectPendingSession blocked_pending=HC_DIRECT_PENDING_SESSION_INITIALIZER;uint8_t blocked_nonce[16]={0x11};
 assert(hc_direct_pending_begin(&blocked_pending,&binding,blocked_nonce)<0&&!hc_direct_pending_close(&blocked_pending));
 assert(!unlinkat(save_parent,unfinished_checkpoint,AT_REMOVEDIR));
 HCDirectPendingSession pending_session=HC_DIRECT_PENDING_SESSION_INITIALIZER;uint8_t pending_nonce[16]={0x11};
 /* A startup interruption before the game is released must never advertise
  * an empty blocking record. A new owner gets a fresh nonce on restart. */
 uint8_t opening_nonce[16]={0x17};pid_t interrupted_open=fork();assert(interrupted_open>=0);
 if(!interrupted_open){
  HCDirectPendingSession opening=HC_DIRECT_PENDING_SESSION_INITIALIZER;
  pending_sync_fail_fd=save_parent;
  _exit(hc_direct_pending_begin(&opening,&binding,opening_nonce)<0&&opening.started&&!opening.ready?0:1);
 }
 int opening_status;assert(waitpid(interrupted_open,&opening_status,0)==interrupted_open&&WIFEXITED(opening_status)&&!WEXITSTATUS(opening_status));
 assert(!faccessat(save_parent,"opening-17000000000000000000000000000000",F_OK,0));
 assert(faccessat(save_parent,"pending-17000000000000000000000000000000",F_OK,0)<0&&errno==ENOENT);
 assert(!hc_direct_pending_begin(&pending_session,&binding,pending_nonce)&&pending_session.ready);
 assert(!unlinkat(save_parent,"opening-17000000000000000000000000000000",AT_REMOVEDIR));
 assert(!strcmp(pending_session.name,pending_name)&&!hc_direct_pending_recheck(&pending_session,&binding));
 /* Listing reports complete and incomplete records without reading saves. */
 int incomplete_pending=folder(save_parent,"pending-13000000000000000000000000000000");assert(!close(incomplete_pending));
 HCDirectPendingCommand list_state=HC_DIRECT_PENDING_COMMAND_INITIALIZER;unsigned char list_request[HC_LAUNCH_REQUEST_SIZE],listed[256];
 assert(!hc_launch_request_encode(&request,list_request));int list_in[2],list_out[2];assert(!pipe(list_in)&&!pipe(list_out));
 assert(write(list_in[1],list_request,sizeof list_request)==sizeof list_request&&!close(list_in[1]));
 assert(!hc_direct_pending_list(&list_state,profiles,canonical,list_in[0],list_out[1]));
 assert(!close(list_in[0])&&!close(list_out[1]));ssize_t listed_size=read(list_out[0],listed,sizeof listed);assert(!close(list_out[0]));
 assert(listed_size==96&&!memcmp(listed,"HCDPIN1\0",8)&&listed[8]==2&&!listed[9]);
 assert(!memcmp(listed+10,pending_name,40)&&listed[50]==1&&listed[51]==163&&!listed[52]);
 assert(!memcmp(listed+53,"pending-13000000000000000000000000000000",40)&&!listed[93]&&!listed[94]&&!listed[95]);
 const char *list_fixture=getenv("HC_DIRECT_PENDING_LIST_FIXTURE");
 if(list_fixture){int fixture=open(list_fixture,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
  assert(fixture>=0&&write(fixture,listed,(size_t)listed_size)==listed_size&&!close(fixture));}
 assert(!unlinkat(save_parent,"pending-13000000000000000000000000000000",AT_REMOVEDIR));
 /* A missing hierarchy cannot be locked against creation. Report unknown,
  * not empty, and do not create any directories. */
 HCLaunchRequest unseen=request;memcpy(unseen.game,"CLV-U-A0009",12);
 assert(!hc_launch_request_encode(&unseen,list_request));assert(!pipe(list_in)&&!pipe(list_out));
 assert(write(list_in[1],list_request,sizeof list_request)==sizeof list_request&&!close(list_in[1]));
 assert(!hc_direct_pending_list(&list_state,profiles,canonical,list_in[0],list_out[1]));
 assert(!close(list_in[0])&&!close(list_out[1]));listed_size=read(list_out[0],listed,sizeof listed);assert(!close(list_out[0]));
 assert(listed_size==10&&!memcmp(listed,"HCDPIN1\0",8)&&listed[8]==255&&listed[9]==255);
 struct stat unseen_stat;assert(fstatat(profiles,"CLV-U-A0009",&unseen_stat,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
 assert(!symlinkat("/",profiles,"CLV-U-A0009"));assert(!pipe(list_in)&&!pipe(list_out));
 assert(write(list_in[1],list_request,sizeof list_request)==sizeof list_request&&!close(list_in[1]));
 assert(hc_direct_pending_list(&list_state,profiles,canonical,list_in[0],list_out[1])<0);
 assert(!close(list_in[0])&&!close(list_out[1])&&read(list_out[0],listed,sizeof listed)==0&&!close(list_out[0]));
 assert(!hc_direct_pending_command_close(&list_state)&&!unlinkat(profiles,"CLV-U-A0009",0));
 /* Unrelated damaged saves and bad pending records remain visible rather than
  * preventing inspection of the other pending sessions. */
 int damaged=folder(save_parent,"pending-14000000000000000000000000000000");
 int oversized=openat(damaged,"session.pending",O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);assert(oversized>=0&&!ftruncate(oversized,164)&&!close(oversized));
 assert(!symlinkat("/",save_parent,"pending-15000000000000000000000000000000"));
 int junk=folder(save_parent,"checkpoint-invalid");assert(!close(junk));
 assert(!renameat(save_parent,"battery.bundle",save_parent,"held.bundle")&&!symlinkat("/",save_parent,"battery.bundle"));
 assert(!hc_launch_request_encode(&request,list_request));assert(!pipe(list_in)&&!pipe(list_out));
 assert(write(list_in[1],list_request,sizeof list_request)==sizeof list_request&&!close(list_in[1]));
 assert(!hc_direct_pending_list(&list_state,profiles,canonical,list_in[0],list_out[1]));
 assert(!close(list_in[0])&&!close(list_out[1]));listed_size=read(list_out[0],listed,sizeof listed);assert(!close(list_out[0]));
 assert(listed_size==139&&listed[8]==3&&!listed[9]&&listed[50]==1&&listed[93]==2&&!listed[94]&&!listed[95]&&listed[136]==2&&!listed[137]&&!listed[138]);
 assert(!unlinkat(save_parent,"battery.bundle",0)&&!renameat(save_parent,"held.bundle",save_parent,"battery.bundle"));
 assert(!unlinkat(save_parent,"checkpoint-invalid",AT_REMOVEDIR));
 assert(!unlinkat(save_parent,"pending-15000000000000000000000000000000",0));
 assert(!unlinkat(damaged,"session.pending",0)&&!close(damaged)&&!unlinkat(save_parent,"pending-14000000000000000000000000000000",AT_REMOVEDIR));
 /* Exercise the same bounded command the console executable will call, using
  * only this test's synthetic profile hierarchy and pipes. */
 unsigned char wire[HC_LAUNCH_REQUEST_SIZE+40],reply[HC_DIRECT_PENDING_BYTES];
 assert(!hc_launch_request_encode(&request,wire));memcpy(wire+HC_LAUNCH_REQUEST_SIZE,pending_name,40);
 HCDirectPendingCommand command_state=HC_DIRECT_PENDING_COMMAND_INITIALIZER;
 int command_in[2],command_out[2];assert(!pipe(command_in)&&!pipe(command_out));
 assert(write(command_in[1],wire,sizeof wire)==sizeof wire&&!close(command_in[1]));
 assert(!hc_direct_pending_observe(&command_state,profiles,canonical,command_in[0],command_out[1]));
 assert(!close(command_in[0])&&!close(command_out[1]));
 assert(read(command_out[0],reply,sizeof reply)==sizeof reply&&!memcmp(reply,pending_session.expected,sizeof reply)&&!close(command_out[0]));
 /* Incorrect input cannot produce a partial accepted record. */
 assert(!pipe(command_in)&&!pipe(command_out));wire[HC_LAUNCH_REQUEST_SIZE+8]='2';
 assert(write(command_in[1],wire,sizeof wire)==sizeof wire&&!close(command_in[1]));
 assert(hc_direct_pending_observe(&command_state,profiles,canonical,command_in[0],command_out[1])<0);
 assert(!close(command_in[0])&&!close(command_out[1])&&read(command_out[0],reply,sizeof reply)==0&&!close(command_out[0]));
 assert(!hc_direct_pending_command_close(&command_state));
 wire[HC_LAUNCH_REQUEST_SIZE+8]='1';
 int held_lock=openat(save_parent,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(held_lock>=0&&!flock(held_lock,LOCK_EX|LOCK_NB));
 assert(!pipe(command_in)&&!pipe(command_out));assert(write(command_in[1],wire,sizeof wire)==sizeof wire&&!close(command_in[1]));
 assert(hc_direct_pending_observe(&command_state,profiles,canonical,command_in[0],command_out[1])<0);
 assert(!close(command_in[0])&&!close(command_out[1])&&read(command_out[0],reply,sizeof reply)==0&&!close(command_out[0])&&!close(held_lock));
 assert(!hc_direct_pending_command_close(&command_state));
 assert(!pipe(command_in)&&!pipe(command_out));assert(write(command_in[1],wire,sizeof wire-1)==sizeof wire-1&&!close(command_in[1]));
 assert(hc_direct_pending_observe(&command_state,profiles,canonical,command_in[0],command_out[1])<0);
 assert(!close(command_in[0])&&!close(command_out[1])&&read(command_out[0],reply,sizeof reply)==0&&!close(command_out[0]));
 assert(!hc_direct_pending_command_close(&command_state));
 /* A retryable lock close keeps ownership, produces no record, and can be retried. */
 assert(!pipe(command_in)&&!pipe(command_out));assert(write(command_in[1],wire,sizeof wire)==sizeof wire&&!close(command_in[1]));
 pending_command_close_fail=1;assert(hc_direct_pending_observe(&command_state,profiles,canonical,command_in[0],command_out[1])<0&&command_state.lock>=0);
 assert(!close(command_in[0])&&!close(command_out[1])&&read(command_out[0],reply,sizeof reply)==0&&!close(command_out[0]));
 assert(!hc_direct_pending_command_close(&command_state)&&command_state.lock==-1);
 const char *pending_fixture=getenv("HC_DIRECT_PENDING_FIXTURE");
 if(pending_fixture){unsigned char frame[HC_DIRECT_PENDING_BYTES];
  assert(pread(pending_session.record,frame,sizeof frame,0)==sizeof frame);
  int fixture=open(pending_fixture,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
  assert(fixture>=0&&write(fixture,frame,sizeof frame)==sizeof frame&&!close(fixture));}
 /* The read-only collector must return the exact bound record and refuse
  * a corrupt record without changing the caller's output. */
 HCDirectPairRecovery pending_reader=HC_DIRECT_PAIR_RECOVERY_INITIALIZER;
 unsigned char observed_pending[HC_DIRECT_PENDING_BYTES];memset(observed_pending,0x5a,sizeof observed_pending);
 assert(!hc_direct_pending_collect(&pending_reader,&binding,pending_name,observed_pending));
 assert(!memcmp(observed_pending,pending_session.expected,sizeof observed_pending)&&!hc_direct_pair_recovery_close(&pending_reader));
 unsigned char old_pending_byte;assert(pread(pending_session.record,&old_pending_byte,1,25)==1);
 unsigned char invalid_pending_byte=(unsigned char)(old_pending_byte^1);assert(pwrite(pending_session.record,&invalid_pending_byte,1,25)==1);
 memset(observed_pending,0x5a,sizeof observed_pending);
 assert(hc_direct_pending_collect(&pending_reader,&binding,pending_name,observed_pending)<0);
 for(size_t i=0;i<sizeof observed_pending;i++)assert(observed_pending[i]==0x5a);
 assert(!hc_direct_pair_recovery_close(&pending_reader)&&pwrite(pending_session.record,&old_pending_byte,1,25)==1);
 /* Even a correctly checksummed frame for a different game is refused. */
 unsigned char forged_pending[HC_DIRECT_PENDING_BYTES];memcpy(forged_pending,pending_session.expected,sizeof forged_pending);
 forged_pending[26]='2';assert(!mbedtls_sha256(forged_pending,131,forged_pending+131,0));
 assert(pwrite(pending_session.record,forged_pending,sizeof forged_pending,0)==sizeof forged_pending);
 assert(hc_direct_pending_collect(&pending_reader,&binding,pending_name,observed_pending)<0&&!hc_direct_pair_recovery_close(&pending_reader));
 assert(pwrite(pending_session.record,pending_session.expected,HC_DIRECT_PENDING_BYTES,0)==HC_DIRECT_PENDING_BYTES);
 const char *wrong_pending_name="pending-12000000000000000000000000000000";
 int wrong_pending_dir=folder(save_parent,wrong_pending_name);
 int wrong_pending_file=openat(wrong_pending_dir,"session.pending",O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0600);
 assert(wrong_pending_file>=0&&write(wrong_pending_file,pending_session.expected,HC_DIRECT_PENDING_BYTES)==HC_DIRECT_PENDING_BYTES&&!close(wrong_pending_file));
 assert(hc_direct_pending_collect(&pending_reader,&binding,wrong_pending_name,observed_pending)<0);
 assert(!hc_direct_pair_recovery_close(&pending_reader)&&!unlinkat(wrong_pending_dir,"session.pending",0)&&!close(wrong_pending_dir));
 assert(!unlinkat(save_parent,wrong_pending_name,AT_REMOVEDIR));
 /* A linked record is never followed, even when its target has valid bytes. */
 assert(!renameat(pending_session.dir,"session.pending",pending_session.dir,"held.pending"));
 assert(!symlinkat("held.pending",pending_session.dir,"session.pending"));
 assert(hc_direct_pending_collect(&pending_reader,&binding,pending_name,observed_pending)<0&&!hc_direct_pair_recovery_close(&pending_reader));
 assert(!unlinkat(pending_session.dir,"session.pending",0)&&!renameat(pending_session.dir,"held.pending",pending_session.dir,"session.pending"));
 HCDirectSaveInventory pending_inventory=HC_DIRECT_SAVE_INVENTORY_INITIALIZER;
 HCDirectSaveCheckpoint pending_entries[8];HCDirectSaveInventorySummary pending_summary={0};size_t pending_count=0;int saw_pending=0;
 assert(!hc_direct_save_inventory(&pending_inventory,&binding,pending_entries,8,&pending_count,&pending_summary));
 for(size_t i=0;i<pending_count;i++)if(!strcmp(pending_entries[i].workspace,pending_name)){
  assert(pending_entries[i].is_pending_session&&pending_entries[i].pending_record_present&&pending_entries[i].pending_record_bytes==HC_DIRECT_PENDING_BYTES);saw_pending=1;}
 assert(saw_pending&&!hc_direct_save_inventory_close(&pending_inventory));
 int malformed_pending=folder(save_parent,"pending-invalid");assert(!close(malformed_pending));
 pending_count=73;assert(hc_direct_save_inventory(&pending_inventory,&binding,pending_entries,8,&pending_count,&pending_summary)<0&&pending_count==73);
 assert(!hc_direct_save_inventory_close(&pending_inventory)&&!unlinkat(save_parent,"pending-invalid",AT_REMOVEDIR));
 assert(!symlinkat(pending_name,save_parent,"pending-13000000000000000000000000000000"));
 pending_count=73;assert(hc_direct_save_inventory(&pending_inventory,&binding,pending_entries,8,&pending_count,&pending_summary)<0&&pending_count==73);
 assert(!hc_direct_save_inventory_close(&pending_inventory)&&!unlinkat(save_parent,"pending-13000000000000000000000000000000",0));
 HCDirectSaveLoadPair self_check=HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;int own_unchanged=0;
 assert(!hc_direct_save_current_unchanged_with_pending(&self_check,&binding,"new",3,"newclock",8,&pending_session,&own_unchanged)&&own_unchanged);
 assert(!hc_direct_save_load_pair_close(&self_check));
 HCDirectPairPublish own_publish=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;uint8_t own_nonce[16]={0x16};
 assert(hc_direct_pair_publish(&own_publish,&binding,profile,3|HC_DIRECT_SKIP_UNCHANGED,own_nonce,0)<0);
 assert(!hc_direct_pair_publish_close(&own_publish));
 assert(hc_direct_pair_publish_with_pending(&own_publish,&binding,profile,3|HC_DIRECT_SKIP_UNCHANGED,own_nonce,0,&pending_session)==2);
 assert(!hc_direct_pair_publish_close(&own_publish));
 int unrelated_pending_dir=folder(save_parent,"pending-14000000000000000000000000000000");assert(!close(unrelated_pending_dir));
 own_unchanged=77;assert(hc_direct_save_current_unchanged_with_pending(&self_check,&binding,"new",3,"newclock",8,&pending_session,&own_unchanged)<0&&own_unchanged==77);
 assert(!hc_direct_save_load_pair_close(&self_check));
 assert(hc_direct_pair_publish_with_pending(&own_publish,&binding,profile,3|HC_DIRECT_SKIP_UNCHANGED,own_nonce,0,&pending_session)<0);
 assert(!hc_direct_pair_publish_close(&own_publish));
 assert(hc_direct_pair_publish_with_pending(&own_publish,&binding,profile,3,own_nonce,0,&pending_session)<0&&!hc_direct_pair_publish_close(&own_publish));
 int empty_private=folder(profiles,"pending-empty");
 assert(hc_direct_pair_publish_with_pending(&own_publish,&binding,empty_private,0,own_nonce,0,&pending_session)<0&&!hc_direct_pair_publish_close(&own_publish));
 assert(!close(empty_private)&&!unlinkat(profiles,"pending-empty",AT_REMOVEDIR));
 assert(!unlinkat(save_parent,"pending-14000000000000000000000000000000",AT_REMOVEDIR));
 unrelated_pending_dir=folder(save_parent,"checkpoint-14000000000000000000000000000000");assert(!close(unrelated_pending_dir));
 assert(hc_direct_pair_publish_with_pending(&own_publish,&binding,profile,3,own_nonce,0,&pending_session)<0&&!hc_direct_pair_publish_close(&own_publish));
 assert(!unlinkat(save_parent,"checkpoint-14000000000000000000000000000000",AT_REMOVEDIR));
 pending_profile=folder(profiles,"pending-check");pending_load=(HCDirectSaveLoadPair)HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
 assert(hc_direct_save_load_bound(&pending_load,&binding,pending_profile)<0&&!hc_direct_save_load_pair_close(&pending_load));
 assert(!close(pending_profile)&&!unlinkat(profiles,"pending-check",AT_REMOVEDIR));
 HCDirectPendingSession duplicate_pending=HC_DIRECT_PENDING_SESSION_INITIALIZER;
 assert(hc_direct_pending_begin(&duplicate_pending,&binding,pending_nonce)<0&&!hc_direct_pending_close(&duplicate_pending));
 uint8_t second_nonce[16]={0x14};
 assert(hc_direct_pending_begin(&duplicate_pending,&binding,second_nonce)<0&&!hc_direct_pending_close(&duplicate_pending));
 unsigned char pending_first;assert(pread(pending_session.record,&pending_first,1,0)==1);unsigned char changed_first=(unsigned char)(pending_first^1);
 assert(pwrite(pending_session.record,&changed_first,1,0)==1&&hc_direct_pending_recheck(&pending_session,&binding)<0);
 assert(hc_direct_pending_clear(&pending_session,&binding)<0&&pwrite(pending_session.record,&pending_first,1,0)==1);
 int extra_pending=openat(pending_session.dir,"extra",O_WRONLY|O_CREAT|O_EXCL,0600);assert(extra_pending>=0&&!close(extra_pending));
 assert(hc_direct_pending_clear(&pending_session,&binding)<0&&!unlinkat(pending_session.dir,"extra",0));
 HCLaunchRequest wrong_request=request;wrong_request.session[0]=2;HCDirectSaveBinding wrong_pending_binding=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 assert(!hc_direct_save_binding_prepare(&wrong_pending_binding,profiles,canonical,romdir,rom_name,&wrong_request,geteuid()));
 /* A later request for the same game and ROM may inspect this historical session. */
 assert(!hc_direct_pending_collect(&pending_reader,&wrong_pending_binding,pending_name,observed_pending));
 assert(!memcmp(observed_pending,pending_session.expected,sizeof observed_pending)&&!hc_direct_pair_recovery_close(&pending_reader));
 const char *cleared_name="cleared-11000000000000000000000000000000";
 assert(!mkdirat(save_parent,cleared_name,0700));
 assert(hc_direct_pending_clear(&pending_session,&binding)<0&&errno==EEXIST&&!hc_direct_pending_recheck(&pending_session,&binding));
 assert(!unlinkat(save_parent,cleared_name,AT_REMOVEDIR));
 pending_sync_fail_fd=pending_session.dir;assert(hc_direct_pending_clear(&pending_session,&binding)<0&&pending_session.file_removed&&!pending_session.dir_removed);
 assert(!strcmp(pending_session.name,cleared_name)&&faccessat(save_parent,pending_name,F_OK,0)<0&&errno==ENOENT);
 pending_count=0;saw_pending=0;
 assert(!hc_direct_save_inventory(&pending_inventory,&binding,pending_entries,8,&pending_count,&pending_summary));
 for(size_t i=0;i<pending_count;i++)if(!strcmp(pending_entries[i].workspace,pending_name)){
  assert(pending_entries[i].is_pending_session&&!pending_entries[i].pending_record_present);saw_pending=1;}
 assert(!saw_pending&&!hc_direct_save_inventory_close(&pending_inventory));
 pending_sync_fail_fd=-1;assert(hc_direct_pending_clear(&pending_session,&wrong_pending_binding)<0);
 assert(!hc_direct_pending_clear(&pending_session,&binding));
 pending_close_fail_fd=pending_session.record;assert(hc_direct_pending_close(&pending_session)<0&&pending_session.record==pending_close_fail_fd);
 pending_close_fail_fd=-1;assert(!hc_direct_pending_close(&pending_session));
 HCDirectPendingSession sync_pending=HC_DIRECT_PENDING_SESSION_INITIALIZER;pending_nonce[0]=0x12;
 assert(!hc_direct_pending_begin(&sync_pending,&binding,pending_nonce));pending_sync_fail_fd=save_parent;
 assert(hc_direct_pending_clear(&sync_pending,&binding)<0&&!sync_pending.file_removed&&!sync_pending.dir_removed);
 assert(!strncmp(sync_pending.name,"cleared-",8)&&!faccessat(sync_pending.dir,"session.pending",F_OK,0));
 pending_sync_fail_fd=-1;assert(hc_direct_pending_clear(&sync_pending,&wrong_pending_binding)<0);
 assert(!hc_direct_pending_clear(&sync_pending,&binding)&&!hc_direct_pending_close(&sync_pending));
 assert(!hc_direct_save_binding_close(&wrong_pending_binding));
 pending_nonce[0]=0x13;pid_t lost_owner=fork();assert(lost_owner>=0);
 if(!lost_owner){HCDirectPendingSession lost=HC_DIRECT_PENDING_SESSION_INITIALIZER;_exit(hc_direct_pending_begin(&lost,&binding,pending_nonce)?1:0);}
 int lost_status;assert(waitpid(lost_owner,&lost_status,0)==lost_owner&&WIFEXITED(lost_status)&&!WEXITSTATUS(lost_status));
 pending_profile=folder(profiles,"pending-check");pending_load=(HCDirectSaveLoadPair)HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
 assert(hc_direct_save_load_bound(&pending_load,&binding,pending_profile)<0&&!hc_direct_save_load_pair_close(&pending_load));
 assert(!close(pending_profile)&&!unlinkat(profiles,"pending-check",AT_REMOVEDIR));
 int lost_dir=openat(save_parent,"pending-13000000000000000000000000000000",O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(lost_dir>=0);
 assert(!unlinkat(lost_dir,"session.pending",0)&&!close(lost_dir));
 assert(!unlinkat(save_parent,"pending-13000000000000000000000000000000",AT_REMOVEDIR));
 /* A signaled player can leave a periodic save, but it is not a verified
  * final save. Keep it as separate evidence without replacing the current
  * bundle, and require explicit recovery before another session. */
 pid_t aborted=fork();assert(aborted>=0);if(!aborted){signal(SIGTERM,SIG_DFL);raise(SIGTERM);_exit(90);}
 int abnormal_status;assert(waitpid(aborted,&abnormal_status,0)==aborted&&WIFSIGNALED(abnormal_status)&&WTERMSIG(abnormal_status)==SIGTERM);
 fd=openat(profile,binding.sram_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"maybe",5)==5&&!close(fd));
 HCDirectPairPublish unclean_fault=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;uint8_t fault_nonce[16]={0x5b};evidence_fail=1;
 assert(hc_direct_pair_retain_uncertain(&unclean_fault,&binding,profile,3,fault_nonce,abnormal_status)<0);evidence_fail=0;
 assert(!hc_direct_pair_publish_close(&unclean_fault));
 int fault_dir=openat(save_parent,unclean_fault.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(fault_dir>=0);
 assert(!unlinkat(fault_dir,"save.tmp",0)&&!unlinkat(fault_dir,"uncertain.bundle",0)&&!close(fault_dir));
 assert(!unlinkat(save_parent,unclean_fault.workspace,AT_REMOVEDIR));
 HCDirectPairPublish meta_fault=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;uint8_t meta_fault_nonce[16]={0x5e};marker_write_fail=1;
 assert(hc_direct_pair_retain_uncertain(&meta_fault,&binding,profile,3,meta_fault_nonce,abnormal_status)<0);marker_write_fail=0;
 assert(!hc_direct_pair_publish_close(&meta_fault));
 int fault_profile=folder(profiles,"fault-blocked");HCDirectSaveLoadPair fault_load=HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
 assert(hc_direct_save_load_bound(&fault_load,&binding,fault_profile)<0&&!hc_direct_save_load_pair_close(&fault_load));
 assert(!close(fault_profile)&&!unlinkat(profiles,"fault-blocked",AT_REMOVEDIR));
 unsigned char after_fault[512];fd=openat(save_parent,"battery.bundle",O_RDONLY|O_NOFOLLOW);assert(fd>=0);
 ssize_t after_fault_n=read(fd,after_fault,sizeof after_fault);assert(!close(fd)&&after_fault_n==n&&!memcmp(after_fault,bundle,(size_t)n));
 fault_dir=openat(save_parent,meta_fault.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(fault_dir>=0);
 assert(!unlinkat(fault_dir,"save.tmp",0)&&!unlinkat(fault_dir,"uncertain.bundle",0)&&!unlinkat(fault_dir,"uncertain.meta",0)&&!close(fault_dir));
 assert(!unlinkat(save_parent,meta_fault.workspace,AT_REMOVEDIR));
 for(int stage=0;stage<3;stage++){
  uint8_t crash_nonce[16]={(uint8_t)(0x70+stage)};pid_t crashed=fork();assert(crashed>=0);
  if(!crashed){HCDirectPairPublish temp=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
   if(!stage)prepare_crash=1;else marker_crash=stage;
   (void)hc_direct_pair_retain_uncertain(&temp,&binding,profile,3,crash_nonce,abnormal_status);_exit(99);}
  int crash_status;assert(waitpid(crashed,&crash_status,0)==crashed&&WIFEXITED(crash_status));
  assert(WEXITSTATUS(crash_status)==(stage==0?81:stage==1?77:78));
  fault_profile=folder(profiles,"fault-blocked");fault_load=(HCDirectSaveLoadPair)HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
  assert(hc_direct_save_load_bound(&fault_load,&binding,fault_profile)<0&&!hc_direct_save_load_pair_close(&fault_load));
  assert(!close(fault_profile)&&!unlinkat(profiles,"fault-blocked",AT_REMOVEDIR));
  fd=openat(save_parent,"battery.bundle",O_RDONLY|O_NOFOLLOW);assert(fd>=0);
  after_fault_n=read(fd,after_fault,sizeof after_fault);assert(!close(fd)&&after_fault_n==n&&!memcmp(after_fault,bundle,(size_t)n));
  char crash_workspace[44];assert(snprintf(crash_workspace,sizeof crash_workspace,"checkpoint-%02x000000000000000000000000000000",crash_nonce[0])==43);
  fault_dir=openat(save_parent,crash_workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(fault_dir>=0);
  if(stage){assert(!unlinkat(fault_dir,"save.tmp",0)&&!unlinkat(fault_dir,"uncertain.bundle",0)&&!unlinkat(fault_dir,"uncertain.meta",0));}
  assert(!close(fault_dir)&&!unlinkat(save_parent,crash_workspace,AT_REMOVEDIR));
 }
 HCDirectPairPublish unclean=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;uint8_t unclean_nonce[16]={0x5a};
 assert(hc_direct_pair_retain_uncertain(&unclean,&binding,profile,3,unclean_nonce,0)<0&&!unclean.workspace[0]);
 assert(hc_direct_pair_retain_uncertain(&unclean,&binding,profile,3,unclean_nonce,0x7f)<0&&!unclean.workspace[0]);
 assert(hc_direct_pair_retain_uncertain(&unclean,&binding,profile,3,unclean_nonce,abnormal_status)==0);
 assert(!hc_direct_pair_publish_close(&unclean));
 HCDirectPairPublish collision=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
 assert(hc_direct_pair_retain_uncertain(&collision,&binding,profile,3,unclean_nonce,abnormal_status)<0);
 assert(!hc_direct_pair_publish_close(&collision));
 HCDirectPairRecovery unclean_reader=HC_DIRECT_PAIR_RECOVERY_INITIALIZER;unsigned char uncertain_bytes[512];size_t uncertain_count=0;
 HCDirectUncertainView collected_view={0};
 assert(!hc_direct_uncertain_collect_pair(&unclean_reader,&binding,unclean.workspace,uncertain_bytes,sizeof uncertain_bytes,&uncertain_count,&collected_view));
 assert(collected_view.required==3&&collected_view.observed==3&&collected_view.signaled&&collected_view.code==SIGTERM);
 recovery_close_fault=unclean_reader.metadata;assert(recovery_close_fault>=0);
 assert(hc_direct_pair_recovery_close(&unclean_reader)<0&&unclean_reader.metadata==recovery_close_fault&&unclean_reader.workspace>=0);
 recovery_close_fault=-1;assert(!hc_direct_pair_recovery_close(&unclean_reader));HCDirectSavePairView uncertain_view={0};
 assert(!hc_direct_pair_decode(uncertain_bytes,uncertain_count,&request,&uncertain_view));
 assert(uncertain_view.sram_size==5&&!memcmp(uncertain_view.sram,"maybe",5)&&
        uncertain_view.rtc_size==8&&!memcmp(uncertain_view.rtc,"newclock",8));
 HCDirectSaveInventory uncertain_inventory=HC_DIRECT_SAVE_INVENTORY_INITIALIZER;HCDirectSaveCheckpoint uncertain_entries[8];
 HCDirectSaveInventorySummary uncertain_summary={0};size_t uncertain_entries_count=0;int saw_uncertain=0;
 assert(!hc_direct_save_inventory(&uncertain_inventory,&binding,uncertain_entries,8,&uncertain_entries_count,&uncertain_summary));
 for(size_t i=0;i<uncertain_entries_count;i++)if(!strcmp(uncertain_entries[i].workspace,unclean.workspace)){
  assert(uncertain_entries[i].uncertain_present&&uncertain_entries[i].uncertain_meta_present&&uncertain_entries[i].uncertain_bytes==uncertain_count&&!uncertain_entries[i].commit_present);saw_uncertain=1;}
 assert(saw_uncertain&&!hc_direct_save_inventory_close(&uncertain_inventory));
 fd=openat(save_parent,"battery.bundle",O_RDONLY|O_NOFOLLOW);assert(fd>=0);unsigned char preserved[512];ssize_t preserved_n=read(fd,preserved,sizeof preserved);
 assert(!close(fd)&&preserved_n==n&&!memcmp(preserved,bundle,(size_t)n));
 int uncertain_dir=openat(save_parent,unclean.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(uncertain_dir>=0);
 struct stat unclean_stat;assert(fstatat(uncertain_dir,"commit.ok",&unclean_stat,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
 unsigned char meta[HC_DIRECT_UNCERTAIN_BYTES];HCDirectUncertainView meta_view={0};
 fd=openat(uncertain_dir,"uncertain.meta",O_RDONLY|O_NOFOLLOW);
 assert(fd>=0&&read(fd,meta,sizeof meta)==sizeof meta&&!close(fd));
 assert(!hc_direct_uncertain_decode(meta,sizeof meta,&request,unclean_nonce,uncertain_bytes,uncertain_count,&meta_view));
 assert(meta_view.required==3&&meta_view.observed==3&&meta_view.signaled&&meta_view.code==SIGTERM);
 meta[131]^=1;assert(hc_direct_uncertain_decode(meta,sizeof meta,&request,unclean_nonce,uncertain_bytes,uncertain_count,&meta_view)<0);meta[131]^=1;
 fd=openat(uncertain_dir,"uncertain.meta",O_RDWR|O_NOFOLLOW);assert(fd>=0);
 unsigned char modified=(unsigned char)(meta[131]^1);assert(pwrite(fd,&modified,1,131)==1);size_t invalid_size=987;
 assert(hc_direct_pair_collect(&unclean_reader,&binding,unclean.workspace,4,uncertain_bytes,sizeof uncertain_bytes,&invalid_size)<0);
 assert(invalid_size==987&&!hc_direct_pair_recovery_close(&unclean_reader));
 assert(pwrite(fd,meta+131,1,131)==1&&!ftruncate(fd,100));invalid_size=987;
 assert(hc_direct_pair_collect(&unclean_reader,&binding,unclean.workspace,4,uncertain_bytes,sizeof uncertain_bytes,&invalid_size)<0);
 assert(invalid_size==987&&!hc_direct_pair_recovery_close(&unclean_reader));
 assert(pwrite(fd,meta,sizeof meta,0)==sizeof meta&&!close(fd));
 fd=openat(uncertain_dir,"uncertain.bundle",O_RDWR|O_NOFOLLOW);unsigned char original_byte,corrupt_byte;
 assert(fd>=0&&pread(fd,&original_byte,1,(off_t)uncertain_count-1)==1);corrupt_byte=(unsigned char)(original_byte^0xff);
 assert(pwrite(fd,&corrupt_byte,1,(off_t)uncertain_count-1)==1);size_t corrupt_size=987;
 assert(hc_direct_pair_collect(&unclean_reader,&binding,unclean.workspace,4,uncertain_bytes,sizeof uncertain_bytes,&corrupt_size)<0);
 assert(corrupt_size==987&&!hc_direct_pair_recovery_close(&unclean_reader));
 assert(pwrite(fd,&original_byte,1,(off_t)uncertain_count-1)==1&&!close(fd));
 assert(!renameat(uncertain_dir,"uncertain.bundle",uncertain_dir,"held.bundle"));
 assert(!symlinkat("held.bundle",uncertain_dir,"uncertain.bundle"));
 uncertain_count=987;uncertain_bytes[0]=0x5a;
 assert(hc_direct_pair_collect(&unclean_reader,&binding,unclean.workspace,4,uncertain_bytes,sizeof uncertain_bytes,&uncertain_count)<0);
 assert(uncertain_count==987&&uncertain_bytes[0]==0x5a&&!hc_direct_pair_recovery_close(&unclean_reader));
 assert(!unlinkat(uncertain_dir,"uncertain.bundle",0)&&!renameat(uncertain_dir,"held.bundle",uncertain_dir,"uncertain.bundle"));
 int blocked_profile=folder(profiles,"blocked");HCDirectSaveLoadPair blocked_load=HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
 assert(hc_direct_save_load_bound(&blocked_load,&binding,blocked_profile)<0&&!hc_direct_save_load_pair_close(&blocked_load));
 assert(!close(blocked_profile)&&!unlinkat(profiles,"blocked",AT_REMOVEDIR));
 assert(!unlinkat(uncertain_dir,"save.tmp",0)&&!unlinkat(uncertain_dir,"uncertain.bundle",0)&&!unlinkat(uncertain_dir,"uncertain.meta",0)&&!close(uncertain_dir));
 assert(!unlinkat(save_parent,unclean.workspace,AT_REMOVEDIR));
 /* No file after an abnormal exit is still an unresolved observation. */
 int absent_profile=folder(profiles,"absent");HCDirectPairPublish absent=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
 uint8_t absent_nonce[16]={0x5c};assert(!hc_direct_pair_retain_uncertain(&absent,&binding,absent_profile,0,absent_nonce,abnormal_status));
 assert(!hc_direct_pair_publish_close(&absent));uncertain_entries_count=0;saw_uncertain=0;
 assert(!hc_direct_save_inventory(&uncertain_inventory,&binding,uncertain_entries,8,&uncertain_entries_count,&uncertain_summary));
 for(size_t i=0;i<uncertain_entries_count;i++)if(!strcmp(uncertain_entries[i].workspace,absent.workspace)){
  assert(uncertain_entries[i].uncertain_meta_present&&!uncertain_entries[i].uncertain_present&&!uncertain_entries[i].commit_present);saw_uncertain=1;}
 assert(saw_uncertain&&!hc_direct_save_inventory_close(&uncertain_inventory));
 blocked_profile=folder(profiles,"blocked");blocked_load=(HCDirectSaveLoadPair)HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
 assert(hc_direct_save_load_bound(&blocked_load,&binding,blocked_profile)<0&&!hc_direct_save_load_pair_close(&blocked_load));
 assert(!close(blocked_profile)&&!unlinkat(profiles,"blocked",AT_REMOVEDIR));
 uncertain_dir=openat(save_parent,absent.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(uncertain_dir>=0);
 fd=openat(uncertain_dir,"uncertain.meta",O_RDONLY|O_NOFOLLOW);
 assert(fd>=0&&read(fd,meta,sizeof meta)==sizeof meta&&!close(fd));
 assert(!hc_direct_uncertain_decode(meta,sizeof meta,&request,absent_nonce,NULL,0,&meta_view));
 assert(!meta_view.required&&!meta_view.observed&&meta_view.signaled&&meta_view.code==SIGTERM);
 HCDirectPairRecovery empty_reader=HC_DIRECT_PAIR_RECOVERY_INITIALIZER;HCDirectUncertainView empty_view={0};
 assert(!hc_direct_uncertain_collect_empty(&empty_reader,&binding,absent.workspace,&empty_view));
 assert(!empty_view.observed&&!empty_view.required&&empty_view.signaled&&empty_view.code==SIGTERM);
 assert(!hc_direct_pair_recovery_close(&empty_reader));
 assert(!symlinkat("uncertain.meta",uncertain_dir,"uncertain.bundle"));empty_view.code=99;
 assert(hc_direct_uncertain_collect_empty(&empty_reader,&binding,absent.workspace,&empty_view)<0&&empty_view.code==99);
 assert(!hc_direct_pair_recovery_close(&empty_reader)&&!unlinkat(uncertain_dir,"uncertain.bundle",0));
 assert(!unlinkat(uncertain_dir,"save.tmp",0)&&!unlinkat(uncertain_dir,"uncertain.meta",0)&&!close(uncertain_dir));
 assert(!unlinkat(save_parent,absent.workspace,AT_REMOVEDIR)&&!close(absent_profile)&&!unlinkat(profiles,"absent",AT_REMOVEDIR));
 int partial_profile=folder(profiles,"partial");fd=openat(partial_profile,binding.sram_name,O_WRONLY|O_CREAT|O_EXCL,0600);
 assert(fd>=0&&write(fd,"partial",7)==7&&!close(fd));HCDirectPairPublish partial=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
 aborted=fork();assert(aborted>=0);if(!aborted)_exit(9);
 assert(waitpid(aborted,&abnormal_status,0)==aborted&&WIFEXITED(abnormal_status)&&WEXITSTATUS(abnormal_status)==9);
 uint8_t partial_nonce[16]={0x5d};assert(!hc_direct_pair_retain_uncertain(&partial,&binding,partial_profile,3,partial_nonce,abnormal_status));
 assert(!hc_direct_pair_publish_close(&partial));uncertain_count=0;
 assert(!hc_direct_pair_collect(&unclean_reader,&binding,partial.workspace,4,uncertain_bytes,sizeof uncertain_bytes,&uncertain_count));
 assert(!hc_direct_pair_recovery_close(&unclean_reader));memset(&uncertain_view,0,sizeof uncertain_view);
 assert(!hc_direct_pair_decode(uncertain_bytes,uncertain_count,&request,&uncertain_view));
 assert(uncertain_view.sram_size==7&&!memcmp(uncertain_view.sram,"partial",7)&&!uncertain_view.rtc_size);
 uncertain_dir=openat(save_parent,partial.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(uncertain_dir>=0);
 fd=openat(uncertain_dir,"uncertain.meta",O_RDONLY|O_NOFOLLOW);
 assert(fd>=0&&read(fd,meta,sizeof meta)==sizeof meta&&!close(fd));
 assert(!hc_direct_uncertain_decode(meta,sizeof meta,&request,partial_nonce,uncertain_bytes,uncertain_count,&meta_view));
 assert(meta_view.required==3&&meta_view.observed==1&&!meta_view.signaled&&meta_view.code==9);
 assert(!unlinkat(uncertain_dir,"save.tmp",0)&&!unlinkat(uncertain_dir,"uncertain.bundle",0)&&!unlinkat(uncertain_dir,"uncertain.meta",0)&&!close(uncertain_dir));
 assert(!unlinkat(save_parent,partial.workspace,AT_REMOVEDIR));
 assert(!unlinkat(partial_profile,binding.sram_name,0)&&!close(partial_profile)&&!unlinkat(profiles,"partial",AT_REMOVEDIR));
 /* An empty but present region differs from a missing region after a crash. */
 int zero_profile=folder(profiles,"zero-region");fd=openat(zero_profile,binding.sram_name,O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&!close(fd));
 fd=openat(zero_profile,binding.rtc_name,O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"clock",5)==5&&!close(fd));
 HCDirectPairPublish zero_observation=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;uint8_t zero_nonce[16]={0x5f};
 assert(!hc_direct_pair_retain_uncertain(&zero_observation,&binding,zero_profile,3,zero_nonce,abnormal_status));
 assert(!hc_direct_pair_publish_close(&zero_observation));uncertain_count=0;memset(&collected_view,0,sizeof collected_view);
 assert(!hc_direct_uncertain_collect_pair(&unclean_reader,&binding,zero_observation.workspace,uncertain_bytes,sizeof uncertain_bytes,&uncertain_count,&collected_view));
 assert(!hc_direct_pair_recovery_close(&unclean_reader));
 assert(collected_view.required==3&&collected_view.observed==2&&collected_view.empty==1&&collected_view.code==9);
 uncertain_dir=openat(save_parent,zero_observation.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(uncertain_dir>=0);
 assert(!unlinkat(uncertain_dir,"save.tmp",0)&&!unlinkat(uncertain_dir,"uncertain.bundle",0)&&!unlinkat(uncertain_dir,"uncertain.meta",0)&&!close(uncertain_dir));
 assert(!unlinkat(save_parent,zero_observation.workspace,AT_REMOVEDIR));
 fd=openat(zero_profile,binding.rtc_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&!close(fd));
 HCDirectPairPublish both_empty=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;uint8_t both_nonce[16]={0x60};
 assert(!hc_direct_pair_retain_uncertain(&both_empty,&binding,zero_profile,3,both_nonce,abnormal_status));
 assert(!hc_direct_pair_publish_close(&both_empty));memset(&empty_view,0,sizeof empty_view);
 assert(!hc_direct_uncertain_collect_empty(&empty_reader,&binding,both_empty.workspace,&empty_view));
 assert(!empty_view.observed&&empty_view.empty==3&&empty_view.required==3&&!hc_direct_pair_recovery_close(&empty_reader));
 uncertain_dir=openat(save_parent,both_empty.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(uncertain_dir>=0);
 fd=openat(uncertain_dir,"uncertain.meta",O_RDWR|O_NOFOLLOW);assert(fd>=0&&read(fd,meta,sizeof meta)==sizeof meta);
 modified=(unsigned char)(meta[131]^1);assert(pwrite(fd,&modified,1,131)==1);empty_view.code=99;
 assert(hc_direct_uncertain_collect_empty(&empty_reader,&binding,both_empty.workspace,&empty_view)<0&&empty_view.code==99);
 assert(!hc_direct_pair_recovery_close(&empty_reader)&&pwrite(fd,meta+131,1,131)==1&&!ftruncate(fd,100));empty_view.code=99;
 assert(hc_direct_uncertain_collect_empty(&empty_reader,&binding,both_empty.workspace,&empty_view)<0&&empty_view.code==99);
 assert(!hc_direct_pair_recovery_close(&empty_reader)&&!close(fd));
 assert(!unlinkat(uncertain_dir,"save.tmp",0)&&!unlinkat(uncertain_dir,"uncertain.meta",0)&&!close(uncertain_dir));
 assert(!unlinkat(save_parent,both_empty.workspace,AT_REMOVEDIR));
 assert(!unlinkat(zero_profile,binding.sram_name,0)&&!unlinkat(zero_profile,binding.rtc_name,0)&&!close(zero_profile)&&!unlinkat(profiles,"zero-region",AT_REMOVEDIR));
 fd=openat(profile,binding.sram_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"new",3)==3&&!close(fd));
 /* A verified completed checkpoint remains retained but does not block the
  * next session from loading the current pair. */
 int repeat_profile=folder(profiles,"repeat");HCDirectSaveLoadPair repeat=HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
 assert(!hc_direct_save_load_bound(&repeat,&binding,repeat_profile));
 char repeat_clock[9]={0};assert(pread(repeat.clock.target,repeat_clock,8,0)==8&&!strcmp(repeat_clock,"newclock"));
 assert(!hc_direct_save_load_pair_close(&repeat));
 assert(!unlinkat(repeat_profile,binding.sram_name,0)&&!unlinkat(repeat_profile,binding.rtc_name,0)&&!close(repeat_profile)&&!unlinkat(profiles,"repeat",AT_REMOVEDIR));
 /* A new launch must use a new session identity while retaining the same
  * game, ROM and core. The retained checkpoint belongs to the prior launch. */
 HCLaunchRequest next_request=request;next_request.session[0]=2;next_request.epoch=2;
 HCDirectSaveBinding next_binding=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 assert(!hc_direct_save_binding_prepare(&next_binding,profiles,canonical,romdir,rom_name,&next_request,geteuid()));
 repeat_profile=folder(profiles,"repeat");assert(!hc_direct_save_load_bound(&repeat,&next_binding,repeat_profile));
 char repeat_sram[4]={0};memset(repeat_clock,0,sizeof repeat_clock);
 assert(pread(repeat.sram.target,repeat_sram,3,0)==3&&!strcmp(repeat_sram,"new"));
 assert(pread(repeat.clock.target,repeat_clock,8,0)==8&&!strcmp(repeat_clock,"newclock"));
 assert(!hc_direct_save_load_pair_close(&repeat));
 /* No changed save bytes means no new checkpoint, after validating the
  * existing committed snapshot. */
 HCDirectPairPublish unchanged=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;uint8_t unchanged_nonce[16]={0x71};
 assert(hc_direct_pair_publish(&unchanged,&next_binding,repeat_profile,3|HC_DIRECT_SKIP_UNCHANGED,unchanged_nonce,0)==2);
 assert(!unchanged.workspace[0]&&!hc_direct_pair_publish_close(&unchanged));
 errno=0;assert(fstatat(save_parent,"checkpoint-71000000000000000000000000000000",&missing,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
 HCDirectSaveLoadPair compare=HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;int same=-1;
 assert(!hc_direct_save_current_unchanged(&compare,&next_binding,"old",3,"newclock",8,&same)&&same==0);
 assert(!hc_direct_save_load_pair_close(&compare));
 const char *unresolved="checkpoint-72000000000000000000000000000000";
 int unresolved_dir=folder(save_parent,unresolved);assert(!close(unresolved_dir));
 HCDirectPairPublish blocked=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
 assert(hc_direct_pair_publish(&blocked,&next_binding,repeat_profile,3|HC_DIRECT_SKIP_UNCHANGED,unchanged_nonce,0)<0);
 assert(!blocked.workspace[0]&&!hc_direct_pair_publish_close(&blocked));
 int empty_profile=folder(profiles,"empty");HCDirectPairPublish missing_publish=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
 assert(hc_direct_pair_publish(&missing_publish,&next_binding,empty_profile,HC_DIRECT_SKIP_UNCHANGED,unchanged_nonce,0)<0);
 assert(!missing_publish.workspace[0]&&!hc_direct_pair_publish_close(&missing_publish));
 assert(!unlinkat(save_parent,unresolved,AT_REMOVEDIR));
 HCDirectPairPublish no_files=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
 assert(hc_direct_pair_publish(&no_files,&next_binding,empty_profile,HC_DIRECT_SKIP_UNCHANGED,unchanged_nonce,0)==1);
 assert(!no_files.workspace[0]&&!hc_direct_pair_publish_close(&no_files));
 HCDirectPairPublish required_missing=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
 assert(hc_direct_pair_publish(&required_missing,&next_binding,empty_profile,1|HC_DIRECT_SKIP_UNCHANGED,unchanged_nonce,0)<0);
 assert(!required_missing.workspace[0]&&!hc_direct_pair_publish_close(&required_missing));
 assert(!close(empty_profile)&&!unlinkat(profiles,"empty",AT_REMOVEDIR));
 int corrupt_dir=openat(save_parent,pair_first,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(corrupt_dir>=0);
 fd=openat(corrupt_dir,"commit.ok",O_RDWR|O_NOFOLLOW);unsigned char saved_marker;
 assert(fd>=0&&pread(fd,&saved_marker,1,0)==1&&pwrite(fd,"X",1,0)==1&&!close(fd));
 HCDirectPairPublish corrupt_publish=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
 assert(hc_direct_pair_publish(&corrupt_publish,&next_binding,repeat_profile,3|HC_DIRECT_SKIP_UNCHANGED,unchanged_nonce,0)<0);
 assert(!corrupt_publish.workspace[0]&&!hc_direct_pair_publish_close(&corrupt_publish));
 fd=openat(corrupt_dir,"commit.ok",O_RDWR|O_NOFOLLOW);assert(fd>=0&&pwrite(fd,&saved_marker,1,0)==1&&!close(fd)&&!close(corrupt_dir));
 /* An unmarked legacy bundle is not proof of completion. Even identical
  * data must go through publication and produce a committed checkpoint. */
 assert(!renameat(save_parent,pair_first,save_parent,"held-checkpoint"));
 HCDirectPairPublish legacy_publish=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;uint8_t legacy_nonce[16]={0x73};
 assert(!hc_direct_pair_publish(&legacy_publish,&next_binding,repeat_profile,3|HC_DIRECT_SKIP_UNCHANGED,legacy_nonce,0));
 char legacy_checkpoint[44];memcpy(legacy_checkpoint,legacy_publish.workspace,sizeof legacy_checkpoint);
 assert(!hc_direct_pair_publish_close(&legacy_publish));
 int legacy_dir=openat(save_parent,legacy_checkpoint,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(legacy_dir>=0);
 assert(!renameat(legacy_dir,"previous",save_parent,"battery.bundle"));
 assert(!unlinkat(legacy_dir,"expected.bundle",0)&&!unlinkat(legacy_dir,"commit.ok",0)&&!close(legacy_dir));
 assert(!unlinkat(save_parent,legacy_checkpoint,AT_REMOVEDIR));
 assert(!renameat(save_parent,"held-checkpoint",save_parent,pair_first));
 /* Publish changes from the second session, then open them with a third
  * identity. Restore only this synthetic fixture for the following cases. */
 fd=openat(repeat_profile,next_binding.rtc_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);
 assert(fd>=0&&write(fd,"third",5)==5&&!close(fd));
 HCDirectPairPublish next_publish=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;uint8_t next_nonce[16]={0x70};
 assert(!hc_direct_pair_publish(&next_publish,&next_binding,repeat_profile,3|HC_DIRECT_SKIP_UNCHANGED,next_nonce,0));
 char next_checkpoint[44];memcpy(next_checkpoint,next_publish.workspace,sizeof next_checkpoint);
 assert(!hc_direct_pair_publish_close(&next_publish));
 unsigned char next_bytes[512];fd=openat(save_parent,"battery.bundle",O_RDONLY|O_NOFOLLOW);assert(fd>=0);
 ssize_t next_size=read(fd,next_bytes,sizeof next_bytes);assert(next_size>0&&!close(fd));
 HCDirectSavePairView next_view={0};assert(!hc_direct_pair_decode(next_bytes,(size_t)next_size,&next_request,&next_view));
 assert(next_view.request.epoch==next_request.epoch&&!memcmp(next_view.request.session,next_request.session,16));
 assert(!unlinkat(repeat_profile,next_binding.sram_name,0)&&!unlinkat(repeat_profile,next_binding.rtc_name,0)&&!close(repeat_profile)&&!unlinkat(profiles,"repeat",AT_REMOVEDIR));
 assert(!hc_direct_save_binding_close(&next_binding));
 HCLaunchRequest third_request=next_request;third_request.session[0]=3;third_request.epoch=3;
 HCDirectSaveBinding third_binding=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 assert(!hc_direct_save_binding_prepare(&third_binding,profiles,canonical,romdir,rom_name,&third_request,geteuid()));
 repeat_profile=folder(profiles,"repeat");assert(!hc_direct_save_load_bound(&repeat,&third_binding,repeat_profile));
 memset(repeat_sram,0,sizeof repeat_sram);assert(pread(repeat.sram.target,repeat_sram,3,0)==3&&!strcmp(repeat_sram,"new"));
 memset(repeat_clock,0,sizeof repeat_clock);assert(pread(repeat.clock.target,repeat_clock,5,0)==5&&!strcmp(repeat_clock,"third"));
 assert(!hc_direct_save_load_pair_close(&repeat));
 assert(!unlinkat(repeat_profile,third_binding.sram_name,0)&&!unlinkat(repeat_profile,third_binding.rtc_name,0)&&!close(repeat_profile)&&!unlinkat(profiles,"repeat",AT_REMOVEDIR));
 assert(!hc_direct_save_binding_close(&third_binding));
 int next_dir=openat(save_parent,next_checkpoint,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(next_dir>=0);
 assert(!renameat(next_dir,"previous",save_parent,"battery.bundle"));
 assert(!unlinkat(next_dir,"expected.bundle",0)&&!unlinkat(next_dir,"commit.ok",0)&&!close(next_dir));
 assert(!unlinkat(save_parent,next_checkpoint,AT_REMOVEDIR));
 /* A validly formatted save for this game is not enough: after a completed
  * checkpoint, the current bytes must match a retained committed snapshot. */
 unsigned char unrelated[512];size_t unrelated_size=0;
 assert(!hc_direct_pair_encode(&request,"other",5,"clock",5,unrelated,sizeof unrelated,&unrelated_size));
 assert(!renameat(save_parent,"battery.bundle",save_parent,"held-current"));
 fd=openat(save_parent,"battery.bundle",O_WRONLY|O_CREAT|O_EXCL,0600);
 assert(fd>=0&&write(fd,unrelated,unrelated_size)==(ssize_t)unrelated_size&&!close(fd));
 repeat_profile=folder(profiles,"repeat");assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);
 assert(!hc_direct_save_load_pair_close(&repeat));
 errno=0;assert(fstatat(repeat_profile,binding.sram_name,&missing,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
 assert(!close(repeat_profile)&&!unlinkat(profiles,"repeat",AT_REMOVEDIR));
 assert(!unlinkat(save_parent,"battery.bundle",0)&&!renameat(save_parent,"held-current",save_parent,"battery.bundle"));
 /* A corrupt marker or missing bundle must not select stale legacy saves. */
 int marker_dir=openat(save_parent,pair_first,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(marker_dir>=0);
 fd=openat(marker_dir,"commit.ok",O_RDWR|O_NOFOLLOW);assert(fd>=0);unsigned char old_byte;
 assert(pread(fd,&old_byte,1,0)==1&&pwrite(fd,"X",1,0)==1&&!close(fd));
 repeat_profile=folder(profiles,"repeat");assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);
 assert(!hc_direct_save_load_pair_close(&repeat));errno=0;assert(fstatat(repeat_profile,binding.sram_name,&missing,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
 fd=openat(marker_dir,"commit.ok",O_RDWR|O_NOFOLLOW);assert(fd>=0&&pwrite(fd,&old_byte,1,0)==1&&!close(fd));
 commit_close_fail=1;assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);commit_close_fail=0;
 assert(repeat.commit.expected>=0&&repeat.commit.marker>=0&&repeat.commit.workspace>=0);
 assert(!hc_direct_save_load_pair_close(&repeat));
 unsigned char marker_data[HC_DIRECT_COMMIT_BYTES];fd=openat(marker_dir,"commit.ok",O_RDWR|O_NOFOLLOW);
 assert(fd>=0&&pread(fd,marker_data,sizeof marker_data,0)==sizeof marker_data&&!ftruncate(fd,HC_DIRECT_COMMIT_BYTES-1)&&!close(fd));
 assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);assert(!hc_direct_save_load_pair_close(&repeat));
 fd=openat(marker_dir,"commit.ok",O_RDWR|O_NOFOLLOW);assert(fd>=0&&pwrite(fd,marker_data,sizeof marker_data,0)==sizeof marker_data&&!close(fd));
 uint8_t wrong_nonce[16]={9};unsigned char wrong_marker[HC_DIRECT_COMMIT_BYTES];
 assert(!hc_direct_commit_encode(&request,wrong_nonce,bundle,(size_t)n,wrong_marker));
 fd=openat(marker_dir,"commit.ok",O_RDWR|O_NOFOLLOW);assert(fd>=0&&pwrite(fd,wrong_marker,sizeof wrong_marker,0)==sizeof wrong_marker&&!close(fd));
 assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);assert(!hc_direct_save_load_pair_close(&repeat));
 fd=openat(marker_dir,"commit.ok",O_RDWR|O_NOFOLLOW);assert(fd>=0&&pwrite(fd,marker_data,sizeof marker_data,0)==sizeof marker_data&&!close(fd));
 fd=openat(marker_dir,"expected.bundle",O_RDWR|O_NOFOLLOW);assert(fd>=0&&pread(fd,&old_byte,1,0)==1&&pwrite(fd,"X",1,0)==1&&!close(fd));
 assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);assert(!hc_direct_save_load_pair_close(&repeat));
 fd=openat(marker_dir,"expected.bundle",O_RDWR|O_NOFOLLOW);assert(fd>=0&&pwrite(fd,&old_byte,1,0)==1&&!close(fd));
 assert(!renameat(marker_dir,"commit.ok",save_parent,"held-marker"));assert(!symlinkat("../held-marker",marker_dir,"commit.ok"));
 assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);assert(!hc_direct_save_load_pair_close(&repeat));
 assert(!unlinkat(marker_dir,"commit.ok",0)&&!renameat(save_parent,"held-marker",marker_dir,"commit.ok"));
 assert(!renameat(save_parent,"battery.bundle",save_parent,"hidden.bundle"));
 assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);assert(!hc_direct_save_load_pair_close(&repeat));
 errno=0;assert(fstatat(repeat_profile,binding.sram_name,&missing,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
 assert(!renameat(save_parent,"hidden.bundle",save_parent,"battery.bundle"));
 fd=openat(marker_dir,"unexpected",O_CREAT|O_WRONLY|O_EXCL,0600);assert(fd>=0&&!close(fd));
 assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);assert(!hc_direct_save_load_pair_close(&repeat));
 assert(!unlinkat(marker_dir,"unexpected",0)&&!close(marker_dir));
 assert(!close(repeat_profile)&&!unlinkat(profiles,"repeat",AT_REMOVEDIR));
 /* Reserve one inventory slot for a new checkpoint. Nothing is deleted by
  * the application; these synthetic fixtures are removed by the test. */
 char boundary_names[255][44];
 for(unsigned i=0;i<254;i++)make_completed(save_parent,&request,bundle,(size_t)n,i,boundary_names[i]);
 repeat_profile=folder(profiles,"repeat");assert(!hc_direct_save_load_bound(&repeat,&binding,repeat_profile));
 assert(!hc_direct_save_load_pair_close(&repeat));assert(!unlinkat(repeat_profile,binding.sram_name,0)&&!unlinkat(repeat_profile,binding.rtc_name,0));
 make_completed(save_parent,&request,bundle,(size_t)n,254,boundary_names[254]);
 assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);assert(!hc_direct_save_load_pair_close(&repeat));
 assert(!close(repeat_profile)&&!unlinkat(profiles,"repeat",AT_REMOVEDIR));
 for(unsigned i=0;i<255;i++){
  int dir=openat(save_parent,boundary_names[i],O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(dir>=0);
  assert(!unlinkat(dir,"expected.bundle",0)&&!unlinkat(dir,"commit.ok",0)&&!close(dir)&&!unlinkat(save_parent,boundary_names[i],AT_REMOVEDIR));
 }
 fd=openat(profile,binding.rtc_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"newer",5)==5&&!close(fd));
 HCDirectPairPublish pairpub2=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;nonce[0]=9;
 assert(!hc_direct_pair_publish(&pairpub2,&binding,profile,3,nonce,0));char pair_second[44];memcpy(pair_second,pairpub2.workspace,sizeof pair_second);
 assert(!hc_direct_pair_publish_close(&pairpub2));
 int pair_previous=openat(save_parent,pair_second,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(pair_previous>=0);
 fd=openat(pair_previous,"previous",O_RDONLY|O_NOFOLLOW);assert(fd>=0);n=read(fd,bundle,sizeof bundle);assert(n>0&&!close(fd));
 assert(!hc_direct_pair_decode(bundle,(size_t)n,&request,&pairview)&&pairview.rtc_size==8&&!memcmp(pairview.rtc,"newclock",8));
 HCDirectSaveInventory inventory=HC_DIRECT_SAVE_INVENTORY_INITIALIZER;HCDirectSaveCheckpoint entries[8];HCDirectSaveInventorySummary summary;size_t count=0;
 assert(!hc_direct_save_inventory(&inventory,&binding,entries,8,&count,&summary));
 assert(count==2&&summary.bundle_present&&summary.bundle_bytes>HC_DIRECT_PAIR_HEADER);
 assert(entries[0].intended_present&&entries[1].intended_present&&entries[0].intended_bytes==intended_size);
 assert(entries[0].commit_present&&entries[1].commit_present&&entries[0].commit_bytes==HC_DIRECT_COMMIT_BYTES);
 assert(entries[1].previous_present&&!entries[1].staged_present&&entries[1].previous_bytes==HC_DIRECT_PAIR_HEADER+11&&!entries[1].previous_is_bundle_current);
 /* Process interruption before and after marker-file sync. This does not
  * simulate loss of power or establish the console's filesystem behavior. */
 for(int stage=1;stage<=2;stage++){
  uint8_t crash_nonce[16]={(uint8_t)(19+stage)};pid_t interrupted=fork();assert(interrupted>=0);
  if(!interrupted){marker_crash=stage;HCDirectPairPublish crash=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;
   (void)hc_direct_pair_publish(&crash,&binding,profile,3,crash_nonce,0);_exit(99);}
  int crash_status;assert(waitpid(interrupted,&crash_status,0)==interrupted&&WIFEXITED(crash_status)&&WEXITSTATUS(crash_status)==76+stage);
  char crash_name[44];assert(snprintf(crash_name,sizeof crash_name,"checkpoint-%02x000000000000000000000000000000",crash_nonce[0])==43);
  repeat_profile=folder(profiles,"repeat");int reopened=hc_direct_save_load_bound(&repeat,&binding,repeat_profile);
  if(stage==1)assert(reopened<0);else{assert(!reopened);assert(!unlinkat(repeat_profile,binding.sram_name,0)&&!unlinkat(repeat_profile,binding.rtc_name,0));}
  assert(!hc_direct_save_load_pair_close(&repeat)&&!close(repeat_profile)&&!unlinkat(profiles,"repeat",AT_REMOVEDIR));
  int crash_dir=openat(save_parent,crash_name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(crash_dir>=0);
  assert(!unlinkat(crash_dir,"previous",0)&&!unlinkat(crash_dir,"expected.bundle",0)&&!unlinkat(crash_dir,"commit.ok",0)&&!close(crash_dir));
  assert(!unlinkat(save_parent,crash_name,AT_REMOVEDIR));
 }
 HCDirectPairPublish marker_failure=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;nonce[0]=18;marker_write_fail=1;
 assert(hc_direct_pair_publish(&marker_failure,&binding,profile,3,nonce,0)==-2);marker_write_fail=0;
 assert(!hc_direct_pair_publish_close(&marker_failure));
 repeat_profile=folder(profiles,"repeat");assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);
 assert(!hc_direct_save_load_pair_close(&repeat)&&!close(repeat_profile)&&!unlinkat(profiles,"repeat",AT_REMOVEDIR));
 int marker_failure_dir=openat(save_parent,marker_failure.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(marker_failure_dir>=0);
 assert(!unlinkat(marker_failure_dir,"previous",0)&&!unlinkat(marker_failure_dir,"expected.bundle",0)&&!unlinkat(marker_failure_dir,"commit.ok",0)&&!close(marker_failure_dir));
 assert(!unlinkat(save_parent,marker_failure.workspace,AT_REMOVEDIR));
 HCDirectPairPublish marker_uncertain=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;nonce[0]=19;marker_sync_fail=1;
 assert(hc_direct_pair_publish(&marker_uncertain,&binding,profile,3,nonce,0)==-2);marker_sync_fail=0;
 assert(!hc_direct_pair_publish_close(&marker_uncertain));
 repeat_profile=folder(profiles,"repeat");assert(!hc_direct_save_load_bound(&repeat,&binding,repeat_profile));
 memset(repeat_clock,0,sizeof repeat_clock);assert(pread(repeat.clock.target,repeat_clock,5,0)==5&&!strcmp(repeat_clock,"newer"));
 assert(!hc_direct_save_load_pair_close(&repeat));
 assert(!unlinkat(repeat_profile,binding.sram_name,0)&&!unlinkat(repeat_profile,binding.rtc_name,0)&&!close(repeat_profile)&&!unlinkat(profiles,"repeat",AT_REMOVEDIR));
 marker_failure_dir=openat(save_parent,marker_uncertain.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(marker_failure_dir>=0);
 assert(!unlinkat(marker_failure_dir,"previous",0)&&!unlinkat(marker_failure_dir,"expected.bundle",0)&&!unlinkat(marker_failure_dir,"commit.ok",0)&&!close(marker_failure_dir));
 assert(!unlinkat(save_parent,marker_uncertain.workspace,AT_REMOVEDIR));
 /* A complete marker whose own sync reports failure still refers to an
  * already verified publication. This host check does not model power loss. */
 HCDirectPairPublish marker_file_uncertain=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;nonce[0]=22;marker_file_sync_fail=1;
 assert(hc_direct_pair_publish(&marker_file_uncertain,&binding,profile,3,nonce,0)==-2);marker_file_sync_fail=0;
 assert(!hc_direct_pair_publish_close(&marker_file_uncertain));
 repeat_profile=folder(profiles,"repeat");assert(!hc_direct_save_load_bound(&repeat,&binding,repeat_profile));
 assert(!hc_direct_save_load_pair_close(&repeat));
 assert(!unlinkat(repeat_profile,binding.sram_name,0)&&!unlinkat(repeat_profile,binding.rtc_name,0)&&!close(repeat_profile)&&!unlinkat(profiles,"repeat",AT_REMOVEDIR));
 marker_failure_dir=openat(save_parent,marker_file_uncertain.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(marker_failure_dir>=0);
 assert(!unlinkat(marker_failure_dir,"previous",0)&&!unlinkat(marker_failure_dir,"expected.bundle",0)&&!unlinkat(marker_failure_dir,"commit.ok",0)&&!close(marker_failure_dir));
 assert(!unlinkat(save_parent,marker_file_uncertain.workspace,AT_REMOVEDIR));
 HCDirectPairPublish evidence_failure=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;nonce[0]=13;evidence_fail=1;
 assert(hc_direct_pair_publish(&evidence_failure,&binding,profile,3,nonce,0)<0);evidence_fail=0;
 assert(evidence_failure.evidence>=0&&evidence_failure.target.ready&&evidence_failure.workspace[0]);
 assert(!hc_direct_pair_publish_close(&evidence_failure));
 int evidence_dir=openat(save_parent,evidence_failure.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(evidence_dir>=0);
 assert(!unlinkat(evidence_dir,"save.tmp",0)&&!unlinkat(evidence_dir,"expected.bundle",0)&&!close(evidence_dir));
 assert(!unlinkat(save_parent,evidence_failure.workspace,AT_REMOVEDIR));
 HCDirectPairPublish validation_failure=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;nonce[0]=14;evidence_invalid=1;
 assert(hc_direct_pair_publish(&validation_failure,&binding,profile,3,nonce,0)<0);evidence_invalid=0;
 assert(validation_failure.evidence==evidence_close_fault&&validation_failure.evidence>=0);
 assert(hc_direct_pair_publish_close(&validation_failure)<0&&validation_failure.evidence==evidence_close_fault);
 evidence_close_fault=-1;assert(!hc_direct_pair_publish_close(&validation_failure));
 evidence_dir=openat(save_parent,validation_failure.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(evidence_dir>=0);
 assert(!unlinkat(evidence_dir,"save.tmp",0)&&!unlinkat(evidence_dir,"expected.bundle",0)&&!close(evidence_dir));
 assert(!unlinkat(save_parent,validation_failure.workspace,AT_REMOVEDIR));
 fd=openat(save_parent,"battery.bundle",O_RDONLY|O_NOFOLLOW);assert(fd>=0);n=read(fd,bundle,sizeof bundle);assert(n>0&&!close(fd));
 assert(!hc_direct_pair_decode(bundle,(size_t)n,&request,&pairview)&&pairview.rtc_size==5&&!memcmp(pairview.rtc,"newer",5));
 HCDirectPairPublish old_close=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;nonce[0]=15;old_save_close_fault=1;
 assert(hc_direct_pair_publish(&old_close,&binding,profile,3,nonce,0)<0);old_save_close_fault=0;
 assert(old_close.old_save>=0&&old_close.target.ready);
 evidence_close_fault=old_close.old_save;assert(hc_direct_pair_publish_close(&old_close)<0&&old_close.old_save==evidence_close_fault);
 evidence_close_fault=-1;assert(!hc_direct_pair_publish_close(&old_close));
 evidence_dir=openat(save_parent,old_close.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(evidence_dir>=0);
 assert(!unlinkat(evidence_dir,"save.tmp",0)&&!unlinkat(evidence_dir,"expected.bundle",0)&&!close(evidence_dir));
 assert(!unlinkat(save_parent,old_close.workspace,AT_REMOVEDIR));
 for(int stage=1;stage<=2;stage++){
  HCDirectPairPublish preparation=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;nonce[0]=(uint8_t)(15+stage);prepare_invalid=stage;
  assert(hc_direct_pair_publish(&preparation,&binding,profile,3,nonce,0)<0);prepare_invalid=0;
  int retained_fd=stage==1?preparation.preparing_workspace:preparation.preparing_temp;
  assert(retained_fd>=0&&retained_fd==evidence_close_fault);
  assert(hc_direct_pair_publish_close(&preparation)<0);
  evidence_close_fault=-1;assert(!hc_direct_pair_publish_close(&preparation));
  int pending_dir=openat(save_parent,preparation.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(pending_dir>=0);
  if(stage==2)assert(!unlinkat(pending_dir,"save.tmp",0));
  assert(!close(pending_dir)&&!unlinkat(save_parent,preparation.workspace,AT_REMOVEDIR));
 }
 /* Neither a failed snapshot rename nor an uncertain one is marked complete. */
 fd=openat(profile,binding.rtc_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"future",6)==6&&!close(fd));
 HCDirectPairPublish failed=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;nonce[0]=10;hc_test_pre_rename_failure=1;
 assert(hc_direct_pair_publish(&failed,&binding,profile,3,nonce,0)==-3);hc_test_pre_rename_failure=0;
 assert(!strncmp(failed.workspace,"checkpoint-",11)&&!hc_direct_pair_publish_close(&failed));
 repeat_profile=folder(profiles,"repeat");assert(hc_direct_save_load_bound(&repeat,&binding,repeat_profile)<0);
 assert(!hc_direct_save_load_pair_close(&repeat)&&!close(repeat_profile)&&!unlinkat(profiles,"repeat",AT_REMOVEDIR));
 assert(!hc_direct_save_inventory(&inventory,&binding,entries,8,&count,&summary)&&count==3);
 assert(entries[2].previous_present&&entries[2].staged_present&&entries[2].previous_is_bundle_current);
 HCDirectPairRecovery recovery=HC_DIRECT_PAIR_RECOVERY_INITIALIZER;unsigned char retained[512];size_t retained_size=0;
 assert(!hc_direct_pair_collect(&recovery,&binding,failed.workspace,0,retained,sizeof retained,&retained_size));
 assert(!hc_direct_pair_decode(retained,retained_size,&request,&pairview)&&pairview.rtc_size==5&&!memcmp(pairview.rtc,"newer",5));
 recovery_close_fault=recovery.file;assert(hc_direct_pair_recovery_close(&recovery)<0&&recovery.file==recovery_close_fault&&recovery.workspace>=0);
 recovery_close_fault=-1;
 assert(!hc_direct_pair_recovery_close(&recovery));
 assert(!hc_direct_pair_collect(&recovery,&binding,failed.workspace,1,retained,sizeof retained,&retained_size));
 assert(!hc_direct_pair_recovery_close(&recovery));
 assert(!hc_direct_pair_collect(&evidence,&binding,failed.workspace,2,intended,sizeof intended,&intended_size));assert(!hc_direct_pair_recovery_close(&evidence));
 assert(intended_size==retained_size&&!memcmp(intended,retained,intended_size));
 assert(!hc_direct_pair_collect(&evidence,&binding,failed.workspace,3,current_copy,sizeof current_copy,&current_size));assert(!hc_direct_pair_recovery_close(&evidence));
 assert(current_size!=intended_size||memcmp(current_copy,intended,current_size));
 int failed_dir=openat(save_parent,failed.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(failed_dir>=0);
 retained_size=987;retained[0]=0x5a;
 assert(hc_direct_pair_collect(&recovery,&binding,"../unsafe",0,retained,sizeof retained,&retained_size)<0&&retained_size==987&&retained[0]==0x5a);
 assert(hc_direct_pair_collect(&recovery,&binding,failed.workspace,0,retained,1,&retained_size)<0&&retained_size==987&&retained[0]==0x5a);
 assert(!hc_direct_pair_recovery_close(&recovery));
 fd=openat(failed_dir,"save.tmp",O_WRONLY|O_NOFOLLOW);assert(fd>=0&&pwrite(fd,"X",1,0)==1&&!close(fd));
 assert(hc_direct_pair_collect(&recovery,&binding,failed.workspace,1,retained,sizeof retained,&retained_size)<0&&retained_size==987&&retained[0]==0x5a);
 assert(!hc_direct_pair_recovery_close(&recovery));
 assert(!unlinkat(failed_dir,"previous",0)&&!unlinkat(failed_dir,"save.tmp",0)&&!unlinkat(failed_dir,"expected.bundle",0)&&!close(failed_dir));
 assert(!unlinkat(save_parent,failed.workspace,AT_REMOVEDIR));
 fd=openat(profile,binding.rtc_name,O_WRONLY|O_TRUNC|O_NOFOLLOW);assert(fd>=0&&write(fd,"newer",5)==5&&!close(fd));
 HCDirectPairPublish uncertain=HC_DIRECT_PAIR_PUBLISH_INITIALIZER;nonce[0]=11;hc_test_post_rename_failure=1;
 assert(hc_direct_pair_publish(&uncertain,&binding,profile,3,nonce,0)==-2);hc_test_post_rename_failure=0;
 assert(!strncmp(uncertain.workspace,"checkpoint-",11)&&!hc_direct_pair_publish_close(&uncertain));
 failed_dir=openat(save_parent,uncertain.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(failed_dir>=0);
 assert(!unlinkat(failed_dir,"previous",0)&&!unlinkat(failed_dir,"expected.bundle",0)&&!close(failed_dir));assert(!unlinkat(save_parent,uncertain.workspace,AT_REMOVEDIR));
 /* Unresolved checkpoints block startup before choosing a save source. */
 assert(!unlinkat(profile,binding.sram_name,0)&&!unlinkat(profile,binding.rtc_name,0));
 HCDirectSaveLoadPair reloaded=HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
 const char *pending="checkpoint-01000000000000000000000000000000";
 int incomplete=folder(save_parent,pending);assert(!close(incomplete));
 assert(hc_direct_save_load_bound(&reloaded,&binding,profile)<0);
 assert(!hc_direct_save_load_pair_close(&reloaded));
 assert(!unlinkat(save_parent,pending,AT_REMOVEDIR));
 assert(!unlinkat(pair_previous,"previous",0)&&!unlinkat(pair_previous,"expected.bundle",0)&&!unlinkat(pair_previous,"commit.ok",0)&&!close(pair_previous));assert(!unlinkat(save_parent,pair_second,AT_REMOVEDIR));
 int first_dir=openat(save_parent,pair_first,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(first_dir>=0&&!unlinkat(first_dir,"expected.bundle",0)&&!unlinkat(first_dir,"commit.ok",0)&&!close(first_dir));
 assert(!unlinkat(save_parent,pair_first,AT_REMOVEDIR));
 /* After resolution, load the newer bundle instead of stale legacy files. */
 assert(!hc_direct_save_load_bound(&reloaded,&binding,profile));
 char next[8]={0};assert(pread(reloaded.sram.target,next,3,0)==3&&!strcmp(next,"new"));
 memset(next,0,sizeof next);assert(pread(reloaded.clock.target,next,5,0)==5&&!strcmp(next,"newer"));assert(!hc_direct_save_load_pair_close(&reloaded));
 assert(!unlinkat(profile,binding.sram_name,0)&&!unlinkat(profile,binding.rtc_name,0));
 unsigned char before_failure[512];fd=openat(save_parent,"battery.bundle",O_RDONLY|O_NOFOLLOW);assert(fd>=0);
 ssize_t before_size=read(fd,before_failure,sizeof before_failure);assert(before_size>0&&!close(fd));
 bound_writes=0;bound_fail_on=2;
 assert(hc_direct_save_load_bound(&reloaded,&binding,profile)<0);bound_fail_on=0;
 assert(!hc_direct_save_load_pair_close(&reloaded));
 assert(reloaded.sram.source==-1&&reloaded.sram.target==-1&&reloaded.sram.scan==-1&&reloaded.clock.target==-1);
 fd=openat(save_parent,"battery.bundle",O_RDONLY|O_NOFOLLOW);assert(fd>=0);n=read(fd,bundle,sizeof bundle);assert(n>0&&!close(fd));
 assert(n==before_size&&!memcmp(bundle,before_failure,(size_t)n));
 assert(!hc_direct_pair_decode(bundle,(size_t)n,&request,&pairview)&&pairview.rtc_size==5&&!memcmp(pairview.rtc,"newer",5));
 assert(!unlinkat(profile,binding.sram_name,0)&&!unlinkat(profile,binding.rtc_name,0));
 fd=openat(save_parent,"battery.bundle",O_RDWR|O_NOFOLLOW);assert(fd>=0&&pwrite(fd,"X",1,0)==1&&!close(fd));
 assert(hc_direct_save_load_bound(&reloaded,&binding,profile)<0);assert(!hc_direct_save_load_pair_close(&reloaded));
 errno=0;assert(fstatat(profile,binding.sram_name,&missing,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
 char legacy[4]={0};fd=openat(save_parent,"battery.srm",O_RDONLY|O_NOFOLLOW);assert(fd>=0&&read(fd,legacy,3)==3&&!strcmp(legacy,"old")&&!close(fd));
 memset(legacy,0,sizeof legacy);fd=openat(save_parent,"battery.rtc",O_RDONLY|O_NOFOLLOW);assert(fd>=0&&read(fd,legacy,3)==3&&!strcmp(legacy,"rtc")&&!close(fd));
 assert(!unlinkat(save_parent,"battery.bundle",0));
 assert(!close(profile));assert(!unlinkat(profiles,"profile",AT_REMOVEDIR));
 assert(!unlinkat(save_parent,"battery.srm",0)&&!unlinkat(save_parent,"battery.rtc",0));assert(!hc_direct_save_binding_close(&binding));
 g=openat(profiles,"CLV-U-A0001",O_RDONLY|O_DIRECTORY|O_NOFOLLOW);h=openat(g,"hakchi",O_RDONLY|O_DIRECTORY|O_NOFOLLOW);e=openat(h,HC_DIRECT_SAVE_ENGINE,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);
 assert(g>=0&&h>=0&&e>=0);assert(!unlinkat(e,digest,AT_REMOVEDIR)&&!close(e)&&!unlinkat(h,HC_DIRECT_SAVE_ENGINE,AT_REMOVEDIR));
 assert(!close(h)&&!unlinkat(g,"hakchi",AT_REMOVEDIR)&&!close(g)&&!unlinkat(profiles,"CLV-U-A0001",AT_REMOVEDIR));
 assert(!unlinkat(romdir,rom_name,0)&&!close(romdir)&&!unlinkat(profiles,"rom",AT_REMOVEDIR)&&!close(profiles)&&!rmdir(root));
 assert(!close(logfd)&&!close(input[0])&&!close(input[1]));return 0;
}
