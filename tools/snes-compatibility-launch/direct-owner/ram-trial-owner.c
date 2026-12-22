#define _POSIX_C_SOURCE 200809L
#include "ram-trial-owner.h"
#include "ram-trial-run.h"
#include <errno.h>
#include <dirent.h>
#include <stdlib.h>
#include <limits.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#ifdef HC_OWNER_LOCK_INHERIT
#include <sys/file.h>
#endif
#ifdef HC_RAM_PROCFD_TRIAL
#include "ram-profile-lock.h"
#elif defined(HC_OWNER_LOCK_INHERIT) && defined(__linux__)
#include "direct-save-lock.h"
#endif
#if defined(HC_OWNER_LOCK_TESTING) && (defined(__arm__) || !defined(HC_OWNER_LOCK_INHERIT))
#error "Owner fault injection is restricted to host tests"
#endif
#ifdef HC_OWNER_LOCK_TESTING
extern int hc_test_owner_sweep_close(int);
#define sweep_close hc_test_owner_sweep_close
#else
#define sweep_close close
#endif
#ifndef HC_OWNER_HANDSHAKE_MS
#define HC_OWNER_HANDSHAKE_MS 5000
#elif defined(__arm__)
#error "Test handshake override cannot be used on the console"
#endif
static int reaped(pid_t child) {
 int status;pid_t result;
 result=waitpid(child,&status,WNOHANG);
 if(result==child || (result<0 && errno==ECHILD)) return 1;
 return result==0 ? 0 : -1;
}
static int stop_owned(pid_t child) {
 int state=reaped(child);if(state!=0)return state==1 ? 0 : -1;
 if(kill(child,SIGTERM) && errno!=ESRCH)return -1;
 const struct timespec interval={0,10000000};
 for(unsigned i=0;i<200;i++){state=reaped(child);if(state!=0)return state==1 ? 0 : -1;(void)nanosleep(&interval,0);}
 if(kill(child,SIGKILL) && errno!=ESRCH)return -1;
 for(unsigned i=0;i<200;i++){state=reaped(child);if(state!=0)return state==1 ? 0 : -1;(void)nanosleep(&interval,0);}
 errno=ETIMEDOUT;return -1;
}
static int64_t milliseconds(void){struct timespec t;if(clock_gettime(CLOCK_MONOTONIC,&t))return -1;return (int64_t)t.tv_sec*1000+t.tv_nsec/1000000;}
#ifdef HC_OWNER_LOCK_INHERIT
static int close_extra_fds(int preserve,int locked,int content,int profile,int config,int legacy_dir) {
#else
int hc_ram_trial_close_extra_fds(int preserve) {
#endif
 DIR *dir=opendir("/proc/self/fd");if(!dir)dir=opendir("/dev/fd");if(!dir)return -1;
 int own=dirfd(dir);struct dirent *entry;errno=0;
 while((entry=readdir(dir))){
  char *end;errno=0;long fd=strtol(entry->d_name,&end,10);
  if(*entry->d_name && !*end && errno==0 && fd>=3 && fd<=INT_MAX && fd!=own && fd!=preserve
#ifdef HC_OWNER_LOCK_INHERIT
     && fd!=locked && fd!=content && fd!=profile && fd!=config && fd!=legacy_dir
#endif
     ){
#ifdef HC_OWNER_LOCK_INHERIT
   if(sweep_close((int)fd)&&errno!=EBADF){if(!errno)errno=EIO;break;}
#else
   (void)close((int)fd);
#endif
  }
  errno=0;
 }
 int saved=errno;if(closedir(dir) && !saved)saved=errno;if(saved){errno=saved;return -1;}return 0;
}
#ifdef HC_OWNER_LOCK_INHERIT
/* Stop one owned child and retain its wait status only if this owner actually
 * reaped it. ECHILD cannot establish whether the exit was clean. */
static int stop_owned_status(pid_t child,int *status,int *known){
 const struct timespec interval={0,10000000};pid_t r;*known=0;
 do{r=waitpid(child,status,WNOHANG);}while(r<0&&errno==EINTR);
 if(r==child){*known=1;return 0;}if(r<0)return errno==ECHILD?0:-1;
 if(kill(child,SIGTERM)&&errno!=ESRCH)return -1;
 for(unsigned i=0;i<400;i++){
  do{r=waitpid(child,status,WNOHANG);}while(r<0&&errno==EINTR);
  if(r==child){*known=1;return 0;}if(r<0)return errno==ECHILD?0:-1;
  if(i==199&&kill(child,SIGKILL)&&errno!=ESRCH)return -1;
  (void)nanosleep(&interval,0);
 }
 errno=ETIMEDOUT;return -1;
}
int hc_ram_trial_close_extra_fds(int preserve){return close_extra_fds(preserve,-1,-1,-1,-1,-1);}
static int owner_impl(HCStockPowerInput *input,const char *program,char *const argv[],int pidfd,int (*monitor)(pid_t,void *),void *context,pid_t *unreaped,int save_dir,int save_lock,int content_fd,int profile_fd,int config_fd,void (*after_stop)(int,void *),void *after_context,int *capture_eligible) {
#else
int hc_ram_trial_owner_with_monitor(HCStockPowerInput *input,const char *program,char *const argv[],int pidfd,int (*monitor)(pid_t,void *),void *context,pid_t *unreaped) {
#endif
 struct stat file;struct sigaction action;int flags;
 if(!unreaped){errno=EINVAL;return -1;}*unreaped=0;
 if(!input || input->fd<3 || !program || program[0]!='/' || !argv || !argv[0] || !monitor || pidfd<3 ||
    fstat(pidfd,&file) || !S_ISREG(file.st_mode) || file.st_uid!=getuid() || (file.st_mode&0077) || file.st_size!=0 ||
    (flags=fcntl(pidfd,F_GETFL))<0 || (flags&O_ACCMODE)==O_RDONLY || sigaction(SIGCHLD,0,&action) || action.sa_handler!=SIG_DFL || (action.sa_flags&SA_NOCLDWAIT)) {errno=EINVAL;return -1;}
 for(int fd=0;fd<3;fd++){int flags=fcntl(fd,F_GETFD);if(flags<0 || (flags&FD_CLOEXEC)){errno=EBADF;return -1;}}
#ifdef HC_OWNER_LOCK_INHERIT
 int legacy_dir=-1;
 if(save_lock>=0){
  if(save_lock==pidfd||save_lock==input->fd){errno=EINVAL;return -1;}
#ifdef HC_RAM_PROCFD_TRIAL
  if(hc_ram_lock_check(save_dir,save_lock)<0)return -1;
#else
  struct stat directory,locked;int fdflags=fcntl(save_lock,F_GETFD),access=fcntl(save_lock,F_GETFL);
  if(fstat(save_lock,&locked))return -1;
#ifdef __linux__
  if(S_ISSOCK(locked.st_mode)){
   if(hc_ram_lock_check(save_dir,save_lock))return -1;
   int supported=hc_direct_legacy_flock(save_dir);
   if(supported<0)return -1;
   /* An orphaned player must continue to exclude older recovery readers
    * on kernels where their directory lock works. */
   if(supported)legacy_dir=save_dir;
  }else
#endif
  {
   if(save_lock<3||save_dir<3||fdflags<0||!(fdflags&FD_CLOEXEC)||
      access<0||(access&O_ACCMODE)!=O_RDONLY||fstat(save_dir,&directory)||
      !S_ISDIR(directory.st_mode)||!S_ISDIR(locked.st_mode)||directory.st_dev!=locked.st_dev||directory.st_ino!=locked.st_ino||
      directory.st_uid!=getuid()||locked.st_uid!=directory.st_uid||(directory.st_mode&0777)!=0700||locked.st_mode!=directory.st_mode){errno=EINVAL;return -1;}
   if(flock(save_lock,LOCK_EX|LOCK_NB))return -1;
  }
#endif
 }else if(save_dir!=-1){errno=EINVAL;return -1;}
 if(content_fd>=0){
  struct stat content;int fdflags=fcntl(content_fd,F_GETFD),access=fcntl(content_fd,F_GETFL);
  if(content_fd<3||content_fd==pidfd||content_fd==input->fd||content_fd==save_dir||content_fd==save_lock||
     fdflags<0||!(fdflags&FD_CLOEXEC)||access<0||(access&O_ACCMODE)!=O_RDONLY||
     fstat(content_fd,&content)||!S_ISREG(content.st_mode)||content.st_uid!=getuid()||content.st_nlink!=1||
     (content.st_mode&0022)||content.st_size<=0||content.st_size>4*1024*1024+512){errno=EINVAL;return -1;}
  unsigned char probe;ssize_t n;unsigned tries=0;
  do{n=pread(content_fd,&probe,1,0);}while(n<0&&errno==EINTR&&++tries<200);
  if(n!=1){errno=EIO;return -1;}
 }
 if(profile_fd>=0){
  struct stat profile,save;int fdflags=fcntl(profile_fd,F_GETFD),access=fcntl(profile_fd,F_GETFL);
  if(content_fd<3||profile_fd<3||profile_fd==pidfd||profile_fd==input->fd||profile_fd==save_dir||profile_fd==save_lock||profile_fd==content_fd||
     fdflags<0||!(fdflags&FD_CLOEXEC)||access<0||(access&O_ACCMODE)!=O_RDONLY||fstat(profile_fd,&profile)||fstat(save_dir,&save)||
     !S_ISDIR(profile.st_mode)||profile.st_uid!=getuid()||(profile.st_mode&0077)||
     (profile.st_dev==save.st_dev&&profile.st_ino==save.st_ino)){errno=EINVAL;return -1;}
 }
 if(config_fd>=0){
  struct stat config;int fdflags=fcntl(config_fd,F_GETFD),access=fcntl(config_fd,F_GETFL);
  if(profile_fd<3||config_fd<3||config_fd==pidfd||config_fd==input->fd||config_fd==save_dir||config_fd==save_lock||
     config_fd==content_fd||config_fd==profile_fd||fdflags<0||!(fdflags&FD_CLOEXEC)||access<0||
     (access&O_ACCMODE)!=O_RDONLY||fstat(config_fd,&config)||!S_ISREG(config.st_mode)||
     config.st_uid!=getuid()||(config.st_mode&0077)||config.st_nlink!=0||config.st_size<=0||config.st_size>4096){errno=EINVAL;return -1;}
 }
#endif
 int pipefd[2]; if(pipe(pipefd)) return -1;
 if(fcntl(pipefd[1],F_SETFD,FD_CLOEXEC)) {int saved=errno;close(pipefd[0]);close(pipefd[1]);errno=saved;return -1;}
 pid_t child=fork(); if(child<0) {int saved=errno;close(pipefd[0]);close(pipefd[1]);errno=saved;return -1;}
 if(child==0) {close(pipefd[0]);
#ifdef HC_OWNER_LOCK_INHERIT
  int child_flags=save_lock>=0?fcntl(save_lock,F_GETFD):0;
  int content_flags=content_fd>=0?fcntl(content_fd,F_GETFD):0;
  int profile_flags=profile_fd>=0?fcntl(profile_fd,F_GETFD):0;
  int config_flags=config_fd>=0?fcntl(config_fd,F_GETFD):0;
  if((save_lock>=0&&(child_flags<0||fcntl(save_lock,F_SETFD,child_flags&~FD_CLOEXEC)))||
     (legacy_dir>=0&&fcntl(legacy_dir,F_SETFD,0)<0)||
     (content_fd>=0&&(content_flags<0||fcntl(content_fd,F_SETFD,content_flags&~FD_CLOEXEC)))||
     (profile_fd>=0&&(profile_flags<0||fcntl(profile_fd,F_SETFD,profile_flags&~FD_CLOEXEC)))||
     (config_fd>=0&&(config_flags<0||fcntl(config_fd,F_SETFD,config_flags&~FD_CLOEXEC)))||
     close_extra_fds(pipefd[1],save_lock,content_fd,profile_fd,config_fd,legacy_dir)){
#else
  if(hc_ram_trial_close_extra_fds(pipefd[1])){
#endif
   int saved=errno;(void)write(pipefd[1],&saved,sizeof saved);_exit(127);}
  execv(program,argv);int saved=errno;(void)write(pipefd[1],&saved,sizeof saved);_exit(127);}
 *unreaped=child;close(pipefd[1]); int child_error=0;ssize_t n=-1;int failure=0;
 int64_t start=milliseconds(); if(start<0) failure=errno;
 while(!failure){
  int64_t now=milliseconds();if(now<0){failure=errno;break;}int64_t remaining=HC_OWNER_HANDSHAKE_MS-(now-start);
  if(remaining<=0){failure=ETIMEDOUT;break;}
  struct pollfd f={.fd=pipefd[0],.events=POLLIN,.revents=0};int rc=poll(&f,1,(int)remaining);
  if(rc<0 && errno==EINTR)continue;if(rc<0){failure=errno;break;}if(rc==0){failure=ETIMEDOUT;break;}
  if(f.revents&POLLNVAL){failure=EBADF;break;}
  n=read(pipefd[0],&child_error,sizeof child_error);if(n<0 && errno==EINTR)continue;
  if(n==0)break;failure=n==(ssize_t)sizeof child_error && child_error>0 ? child_error : EIO;
 }
 close(pipefd[0]);
#ifdef HC_OWNER_LOCK_INHERIT
 int exec_completed=!failure;
 if(capture_eligible)*capture_eligible=exec_completed;
#endif
 if(!failure){char pid[32];int length=snprintf(pid,sizeof pid,"%ld\n",(long)child);
  if(length<=0 || (size_t)length>=sizeof pid)failure=EOVERFLOW;
  size_t written=0;while(!failure && written<(size_t)length){n=write(pidfd,pid+written,(size_t)length-written);if(n<0 && errno==EINTR)continue;if(n<=0){failure=errno ? errno : EIO;break;}written+=(size_t)n;}
 }
 int outcome=-1;if(!failure){errno=0;outcome=monitor(child,context);if(outcome!=1 && outcome!=2)failure=errno ? errno : EIO;else {int status;pid_t checked;unsigned tries=0;do{checked=waitpid(child,&status,WNOHANG);}while(checked<0 && errno==EINTR && ++tries<200);if(checked==-1 && errno==ECHILD)*unreaped=0;else if(checked==child){*unreaped=0;failure=EPROTO;
#ifdef HC_OWNER_LOCK_INHERIT
  if(after_stop&&exec_completed)after_stop(status,after_context);
#endif
 }else failure=EPROTO;}}
 if(failure){
#ifdef HC_OWNER_LOCK_INHERIT
  if(*unreaped&&after_stop&&exec_completed){int status=0,known=0;
   if(stop_owned_status(child,&status,&known)){errno=failure;return -2;}
   if(known)after_stop(status,after_context);
  }else
#endif
  if(*unreaped&&stop_owned(child)){errno=failure;return -2;}
  *unreaped=0;errno=failure;return -1;
 }
 return outcome;
}
#ifdef HC_OWNER_LOCK_INHERIT
int hc_ram_trial_owner_with_monitor(HCStockPowerInput *input,const char *program,char *const argv[],int pidfd,int (*monitor)(pid_t,void *),void *context,pid_t *unreaped){
 return owner_impl(input,program,argv,pidfd,monitor,context,unreaped,-1,-1,-1,-1,-1,NULL,NULL,NULL);
}
int hc_ram_trial_owner_with_monitor_locked(HCStockPowerInput *input,const char *program,char *const argv[],int pidfd,int (*monitor)(pid_t,void *),void *context,pid_t *unreaped,int save_dir,int save_lock){
 if(save_dir<3||save_lock<3){if(unreaped)*unreaped=0;errno=EINVAL;return -1;}
 return owner_impl(input,program,argv,pidfd,monitor,context,unreaped,save_dir,save_lock,-1,-1,-1,NULL,NULL,NULL);
}
int hc_ram_trial_owner_with_monitor_locked_capture(HCStockPowerInput *input,const char *program,char *const argv[],int pidfd,int (*monitor)(pid_t,void *),void *context,pid_t *unreaped,int save_dir,int save_lock,void (*after_stop)(int,void *),void *after_context,int *capture_eligible){
 if(capture_eligible)*capture_eligible=0;
 if(save_dir<3||save_lock<3||!after_stop||!capture_eligible){if(unreaped)*unreaped=0;errno=EINVAL;return -1;}
 return owner_impl(input,program,argv,pidfd,monitor,context,unreaped,save_dir,save_lock,-1,-1,-1,after_stop,after_context,capture_eligible);
}
int hc_ram_trial_owner_with_monitor_locked_rom_capture(HCStockPowerInput *input,const char *program,char *const argv[],int pidfd,int (*monitor)(pid_t,void *),void *context,pid_t *unreaped,int save_dir,int save_lock,int content_fd,int profile_fd,void (*after_stop)(int,void *),void *after_context,int *capture_eligible){
 if(capture_eligible)*capture_eligible=0;
 if(save_dir<3||save_lock<3||content_fd<3||profile_fd<3||!after_stop||!capture_eligible){if(unreaped)*unreaped=0;errno=EINVAL;return -1;}
 return owner_impl(input,program,argv,pidfd,monitor,context,unreaped,save_dir,save_lock,content_fd,profile_fd,-1,after_stop,after_context,capture_eligible);
}
int hc_ram_trial_owner_with_monitor_locked_config_capture(HCStockPowerInput *input,const char *program,char *const argv[],int pidfd,int (*monitor)(pid_t,void *),void *context,pid_t *unreaped,int save_dir,int save_lock,int content_fd,int profile_fd,int config_fd,void (*after_stop)(int,void *),void *after_context,int *capture_eligible){
 if(capture_eligible)*capture_eligible=0;
 if(save_dir<3||save_lock<3||content_fd<3||profile_fd<3||config_fd<3||!after_stop||!capture_eligible){if(unreaped)*unreaped=0;errno=EINVAL;return -1;}
 return owner_impl(input,program,argv,pidfd,monitor,context,unreaped,save_dir,save_lock,content_fd,profile_fd,config_fd,after_stop,after_context,capture_eligible);
}
#endif

struct power_monitor_context {HCStockPowerInput *input;int (*poweroff)(void *);void *context;};
static int power_monitor(pid_t child,void *arg){struct power_monitor_context *c=arg;return hc_ram_trial_run(c->input,child,c->poweroff,c->context);}
int hc_ram_trial_owner(HCStockPowerInput *input,const char *program,char *const argv[],int pidfd,int (*poweroff)(void *),void *context,pid_t *unreaped){
 if(!poweroff){errno=EINVAL;return -1;}struct power_monitor_context c={input,poweroff,context};return hc_ram_trial_owner_with_monitor(input,program,argv,pidfd,power_monitor,&c,unreaped);
}
