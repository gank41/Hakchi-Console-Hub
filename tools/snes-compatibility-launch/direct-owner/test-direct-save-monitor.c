#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-monitor.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

typedef struct {int parent,before,finish,clean,power,no_save;} Fixture;
static int trigger_fd=-1;
static int after_capture_fd=-1;
static int close_fault=0;
static int pair_calls=0;
static int unexpected_pair(void *ignored,int status){(void)ignored;(void)status;pair_calls++;return 0;}
static int unchanged_pair(void *ignored,int status){(void)ignored;assert(WIFEXITED(status)&&WEXITSTATUS(status)==0);pair_calls++;return 2;}
int hc_test_pre_rename_failure=0,hc_test_post_rename_failure=0;
int hc_direct_test_close_target(HCAutosaveTarget *target){if(close_fault==2){assert(target->temporary>=0&&!close(target->temporary));target->temporary=-1;errno=EIO;return -1;}if(close_fault){errno=EIO;return -1;}return hc_autosave_target_close(target);}
void hc_direct_test_after_capture(void){if(after_capture_fd>=0){unsigned char event[16]={0};event[8]=1;event[10]=116;assert(write(after_capture_fd,event,sizeof event)==sizeof event);after_capture_fd=-1;}}
static void quit_cleanly(int unused){(void)unused;_exit(0);}
static void quit_and_power_off(int unused){(void)unused;unsigned char event[16]={0};event[8]=1;event[10]=116;(void)write(trigger_fd,event,sizeof event);_exit(0);}
static int begin(void *v){Fixture *f=v;assert(!f->before && !f->finish);f->before=1;return 0;}
static int observe_finished(Fixture *f){
 char bytes[16]={0};assert(!f->finish);f->finish=1;
 int fd=openat(f->parent,"battery.srm",O_RDONLY|O_NOFOLLOW);assert(fd>=0);
 assert(read(fd,bytes,sizeof bytes)>0);assert(!close(fd));
 assert(!strcmp(bytes,f->clean&&(f->no_save==0||f->no_save==4||f->no_save==5||f->no_save==7)?"new":"old"));return 0;
}
static int finish(void *v){Fixture *f=v;assert(!f->power&&f->before);return observe_finished(f);}
static int off(void *v){Fixture *f=v;assert(f->power && (f->power==2||f->power==5||f->power==6?f->before:!f->before));return observe_finished(f);}
static void exercise(int clean,int power_off,int no_save){
 char root[]="/tmp/hc-monitor-XXXXXXXX";assert(mkdtemp(root));int parent=open(root,O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(parent>=0);
 assert(!mkdirat(parent,"profile",0700));int profile=openat(parent,"profile",O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(profile>=0);
 int fd=openat(parent,"battery.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0 && write(fd,"old",3)==3 && !close(fd));
 if(!no_save||no_save>=5){fd=openat(profile,"alien3.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0 && write(fd,"new",3)==3 && !close(fd));}
 else if(no_save==2)assert(!symlinkat("../battery.srm",profile,"alien3.srm"));
 else if(no_save==3)assert(!mkfifoat(profile,"alien3.srm",0600));
 else if(no_save==4){fd=openat(profile,"zelda.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0 && write(fd,"new",3)==3 && !close(fd));
  fd=openat(profile,"alien3.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0 && write(fd,"wrong",5)==5 && !close(fd));}
 int input[2],ready[2];assert(!pipe(input) && !pipe(ready));assert(!fcntl(input[0],F_SETFL,O_NONBLOCK));
 HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&power,input[0],1,116,0));
 if(power_off==1)power.triggered=1;
 pid_t child=fork();assert(child>=0);if(!child){close(ready[0]);trigger_fd=input[1];signal(SIGTERM,power_off==2?quit_and_power_off:(clean?quit_cleanly:SIG_DFL));assert(write(ready[1],"R",1)==1);if(power_off==3||power_off==6)_exit(clean?0:7);for(;;)pause();}
 close(ready[1]);char b;assert(read(ready[0],&b,1)==1);close(ready[0]);
 if(power_off==3||power_off==6){siginfo_t info;memset(&info,0,sizeof info);assert(!waitid(P_PID,child,&info,WEXITED|WNOWAIT));assert(info.si_pid==child);}
 char identity[1024];assert(snprintf(identity,sizeof identity,"%s/battery.srm",root)>0);
 Fixture f={.parent=parent,.clean=clean,.power=power_off==3?0:power_off,.no_save=no_save};HCDirectSaveMonitor monitor={.parent=parent,.profile=profile,.owner=geteuid(),.identity=identity,.source_name=no_save==4?"zelda.srm":"alien3.srm",
  .nonce={1},.before_reset=begin,.return_to_menu=finish,.poweroff=off,.publish_pair=no_save==8?unexpected_pair:no_save==9?unchanged_pair:NULL,.context=&f};int pending=0;
 if(power_off==5||power_off==6)after_capture_fd=input[1];
 if(power_off==0){assert(hc_direct_save_monitor_step(&monitor,&power,child,&pending,0)==0);assert(!monitor.finalized&&!f.before&&!f.finish);}
 close_fault=no_save==7?2:(no_save==5||no_save==6);hc_test_pre_rename_failure=no_save==6;
 assert(hc_direct_save_monitor_step(&monitor,&power,child,&pending,power_off==0||power_off==2||power_off==5)==(power_off==1||power_off==2||power_off==5||power_off==6?1:2));
 close_fault=0;hc_test_pre_rename_failure=0;
 assert(f.before==(power_off!=1) && f.finish && monitor.finalized);
 if(no_save==9)assert(monitor.save_result==2&&!monitor.save_errno&&!monitor.workspace[0]&&pair_calls==1);
 else if(no_save==1)assert(monitor.save_result==1 && !monitor.workspace[0]);
 else if(no_save==2||no_save==3)assert(monitor.save_result<0 && monitor.save_errno && !monitor.workspace[0]);
 else if(no_save==5||no_save==6||no_save==7){assert(monitor.save_result==(no_save==6?-3:-2)&&monitor.save_errno&&monitor.close_errno&&monitor.target.ready);
  if(no_save==7)assert(monitor.target.temporary==-1&&monitor.target.workspace>=0);
  assert(!hc_autosave_target_close(&monitor.target));int dir=openat(parent,monitor.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(dir>=0);
  assert(!unlinkat(dir,"previous",0));if(no_save==6)assert(!unlinkat(dir,"save.tmp",0));assert(!close(dir));assert(!unlinkat(parent,monitor.workspace,AT_REMOVEDIR));}
 else if(clean){assert(!monitor.save_result && monitor.workspace[0]);int dir=openat(parent,monitor.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(dir>=0);
  assert(!unlinkat(dir,"previous",0));assert(!close(dir));assert(!unlinkat(parent,monitor.workspace,AT_REMOVEDIR));}
 else assert(monitor.save_result<0 && !monitor.workspace[0]);
 if(no_save==8)assert(pair_calls==0);
 monitor.finalized=0;monitor.source_name="../battery.srm";
 assert(hc_direct_save_monitor_step(&monitor,&power,child,&pending,0)<0 && !monitor.finalized);
 assert(!close(input[0])&&!close(input[1]));if(no_save!=1)assert(!unlinkat(profile,"alien3.srm",0));if(no_save==4)assert(!unlinkat(profile,"zelda.srm",0));assert(!close(profile));
 assert(!unlinkat(parent,"profile",AT_REMOVEDIR));assert(!unlinkat(parent,"battery.srm",0));assert(!close(parent));assert(!rmdir(root));
}
/* A clean player exit must not discard its final save when the menu manager
 * rejects the transition that follows. The error still prevents handoff. */
static int fail_transition(void *context){(void)context;errno=EPROTO;return -1;}
static int fail_transition_without_errno(void *context){(void)context;return -1;}
static int broken_power_fd=-1;
static int break_power_after_transition(void *context){(void)context;assert(broken_power_fd>=0&&!close(broken_power_fd));broken_power_fd=-1;return 0;}
static void clean_exit_with_failed_transition(int failure_mode,int fail_publication){
 char root[]="/tmp/hc-transition-save-XXXXXXXX";assert(mkdtemp(root));
 int parent=open(root,O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(parent>=0);
 assert(!mkdirat(parent,"profile",0700));int profile=openat(parent,"profile",O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(profile>=0);
 int fd=openat(parent,"battery.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"old",3)==3&&!close(fd));
 fd=openat(profile,"alien3.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"new",3)==3&&!close(fd));
 int input[2];assert(!pipe(input)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));
 HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&power,input[0],1,116,0));
 pid_t child=fork();assert(child>=0);if(!child)_exit(0);
 siginfo_t info;memset(&info,0,sizeof info);assert(!waitid(P_PID,child,&info,WEXITED|WNOWAIT)&&info.si_pid==child);
 char identity[1024];assert(snprintf(identity,sizeof identity,"%s/battery.srm",root)>0);
 Fixture f={.parent=parent};HCDirectSaveMonitor monitor={.parent=parent,.profile=profile,.owner=geteuid(),.identity=identity,
  .source_name="alien3.srm",.nonce={2},.before_reset=failure_mode==1?break_power_after_transition:failure_mode==3?fail_transition_without_errno:fail_transition,.return_to_menu=finish,.poweroff=off,.context=&f};
 int pending=0;if(failure_mode==1)broken_power_fd=input[0];if(failure_mode==2)assert(!close(input[0]));
 hc_test_pre_rename_failure=fail_publication;errno=0;
 int expected_error=failure_mode==1||failure_mode==2?EBADF:failure_mode==3?EIO:EPROTO;
 assert(hc_direct_save_monitor_step(&monitor,&power,child,&pending,failure_mode==1)<0&&errno==expected_error);
 hc_test_pre_rename_failure=0;
 assert(monitor.finalized&&!f.finish);
 if(fail_publication)assert(monitor.save_result<0&&monitor.save_errno);
 else assert(monitor.save_result==0&&!monitor.save_errno);
 char bytes[4]={0};fd=openat(parent,"battery.srm",O_RDONLY|O_NOFOLLOW);
 assert(fd>=0&&read(fd,bytes,3)==3&&!strcmp(bytes,fail_publication?"old":"new")&&!close(fd));
 int checkpoint=openat(parent,monitor.workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(checkpoint>=0);
 memset(bytes,0,sizeof bytes);fd=openat(checkpoint,"previous",O_RDONLY|O_NOFOLLOW);assert(fd>=0&&read(fd,bytes,3)==3&&!strcmp(bytes,"old")&&!close(fd));
 if(fail_publication){
  memset(bytes,0,sizeof bytes);fd=openat(checkpoint,"save.tmp",O_RDONLY|O_NOFOLLOW);
  assert(fd>=0&&read(fd,bytes,3)==3&&!strcmp(bytes,"new")&&!close(fd));
  assert(!unlinkat(checkpoint,"save.tmp",0));
 }
 assert(!unlinkat(checkpoint,"previous",0)&&!close(checkpoint)&&!unlinkat(parent,monitor.workspace,AT_REMOVEDIR));
 if(failure_mode!=1&&failure_mode!=2)assert(!close(input[0]));assert(!close(input[1])&&!unlinkat(profile,"alien3.srm",0)&&!close(profile));
 assert(!unlinkat(parent,"profile",AT_REMOVEDIR)&&!unlinkat(parent,"battery.srm",0)&&!close(parent)&&!rmdir(root));
}
static void signaled_transition_without_errno_reports_io(void){
 int input[2];assert(!pipe(input)&&!fcntl(input[0],F_SETFL,O_NONBLOCK));
 HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&power,input[0],1,116,0));
 pid_t child=fork();assert(child>=0);if(!child)_exit(0);
 siginfo_t info;memset(&info,0,sizeof info);assert(!waitid(P_PID,child,&info,WEXITED|WNOWAIT));
 Fixture f={0};HCDirectSaveMonitor monitor={.parent=0,.profile=0,.owner=geteuid(),.identity="/unused/battery.srm",
  .source_name="alien3.srm",.nonce={1},.before_reset=fail_transition_without_errno,.return_to_menu=finish,.poweroff=off,.context=&f};
 int pending=0;errno=0;assert(hc_direct_save_monitor_step(&monitor,&power,child,&pending,1)<0&&errno==EIO&&!monitor.finalized);
 int status;assert(waitpid(child,&status,0)==child&&WIFEXITED(status));assert(!close(input[0])&&!close(input[1]));
}
int main(void){alarm(10);signaled_transition_without_errno_reports_io();clean_exit_with_failed_transition(0,0);clean_exit_with_failed_transition(1,0);clean_exit_with_failed_transition(0,1);clean_exit_with_failed_transition(2,0);clean_exit_with_failed_transition(3,0);exercise(1,0,0);exercise(0,0,0);exercise(1,1,0);exercise(0,1,0);exercise(1,0,1);exercise(1,2,0);exercise(1,0,2);exercise(1,0,3);exercise(1,0,4);exercise(1,3,0);exercise(0,3,0);exercise(1,0,5);exercise(1,0,6);exercise(1,5,0);exercise(1,0,7);exercise(1,6,0);exercise(0,0,8);exercise(1,0,9);return 0;}
