#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "ram-trial-owner.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifdef HC_OWNER_LOCK_TESTING
static int fail_sweep_fd=-1;
int hc_test_owner_sweep_close(int fd){if(fd==fail_sweep_fd){errno=EIO;return -1;}return close(fd);}
static int stop_child(pid_t child,void *context){
 (void)context;int status=0;(void)kill(child,SIGKILL);
 if(waitpid(child,&status,0)!=child)return -1;return 2;
}
static int false_success(pid_t child,void *context){
 (void)context;siginfo_t info;memset(&info,0,sizeof info);
 assert(!waitid(P_PID,child,&info,WEXITED|WNOWAIT)&&info.si_pid==child);return 2;
}
static void remember_reaped(int status,void *context){int *result=context;*result=status;}
static void test_incorrect_monitor_result_preserves_status(const char *program){
 char path[]="/tmp/hc-owner-status-XXXXXXXX";assert(mkdtemp(path));
 int dir=open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC),input[2];assert(dir>=0&&!pipe(input));
 int lock=openat(dir,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(lock>=0&&!flock(lock,LOCK_EX|LOCK_NB));
 int pidfd=openat(dir,"pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);assert(pidfd>=0);
 HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;power.fd=input[0];pid_t unreaped=0;int status=-1,eligible=0;
 char *args[]={(char *)program,"--exit-clean",NULL};errno=0;
 assert(hc_ram_trial_owner_with_monitor_locked_capture(&power,program,args,pidfd,false_success,NULL,&unreaped,dir,lock,remember_reaped,&status,&eligible)<0&&errno==EPROTO&&!unreaped&&eligible);
 assert(status!=-1&&WIFEXITED(status)&&WEXITSTATUS(status)==0);
 assert(!close(pidfd)&&!close(lock)&&!close(input[0])&&!close(input[1]));
 assert(!unlinkat(dir,"pid",0)&&!close(dir)&&!rmdir(path));
}
static void test_failed_descriptor_cleanup(const char *program){
 char path[]="/tmp/hc-orphan-close-XXXXXXXX";assert(mkdtemp(path));
 int dir=open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC),input[2];assert(dir>=0&&!pipe(input));
 int lock=openat(dir,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(lock>=0&&!flock(lock,LOCK_EX|LOCK_NB));
 int pidfd=openat(dir,"pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);assert(pidfd>=0);
 HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;power.fd=input[0];pid_t unreaped=0;
 char *args[]={(char *)program,"--player",NULL};fail_sweep_fd=input[1];errno=0;
 int result=hc_ram_trial_owner_with_monitor_locked(&power,program,args,pidfd,stop_child,NULL,&unreaped,dir,lock);
 int saved=errno;fail_sweep_fd=-1;struct stat st;assert(!fstat(pidfd,&st));
 close(pidfd);close(lock);close(input[0]);close(input[1]);unlinkat(dir,"pid",0);close(dir);rmdir(path);
 assert(result<0&&saved==EIO&&!unreaped&&st.st_size==0);
}
static void test_wrong_lock_is_refused(const char *program){
 char path[]="/tmp/hc-orphan-wrong-XXXXXXXX";assert(mkdtemp(path));
 int dir=open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC),input[2];assert(dir>=0&&!pipe(input));
 assert(!mkdirat(dir,"other",0700));int other=openat(dir,"other",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(other>=0);
 int lock=openat(dir,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(lock>=0&&!flock(lock,LOCK_EX|LOCK_NB));
 int pidfd=openat(dir,"pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);assert(pidfd>=0);
 HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;power.fd=input[0];pid_t unreaped=9;
 char *args[]={(char *)program,"--player",NULL};
 assert(hc_ram_trial_owner_with_monitor_locked(&power,program,args,pidfd,stop_child,NULL,&unreaped,other,lock)<0&&errno==EINVAL&&!unreaped);
 assert(!fcntl(lock,F_SETFD,0));unreaped=9;
 assert(hc_ram_trial_owner_with_monitor_locked(&power,program,args,pidfd,stop_child,NULL,&unreaped,dir,lock)<0&&errno==EINVAL&&!unreaped);
 struct stat st;assert(!fstat(pidfd,&st)&&st.st_size==0);
 close(pidfd);close(lock);close(other);close(input[0]);close(input[1]);unlinkat(dir,"pid",0);unlinkat(dir,"other",AT_REMOVEDIR);close(dir);rmdir(path);
}
#endif
#ifndef HC_OWNER_LOCK_INHERIT
/* Red-phase comparison: the existing owner drops the lock in its child. */
static int locked_owner(HCStockPowerInput *p,const char *file,char *const args[],int pidfd,
                        int (*monitor)(pid_t,void *),void *context,pid_t *unreaped,int directory,int lock){
 (void)directory;(void)lock;return hc_ram_trial_owner_with_monitor(p,file,args,pidfd,monitor,context,unreaped);
}
#else
#define locked_owner hc_ram_trial_owner_with_monitor_locked
#endif

static int report_child(pid_t player,void *context){
 int fd=*(int *)context;if(write(fd,&player,sizeof player)!=(ssize_t)sizeof player)return -1;
 for(;;)pause();
}
int main(int argc,char **argv){
 if(argc==2&&!strcmp(argv[1],"--exit-clean"))return 0;
 if(argc==2&&!strcmp(argv[1],"--player")){alarm(10);for(;;)pause();}
#ifdef HC_OWNER_LOCK_TESTING
 test_incorrect_monitor_result_preserves_status(argv[0]);
 test_failed_descriptor_cleanup(argv[0]);
 test_wrong_lock_is_refused(argv[0]);
#endif
 alarm(15);char root[]="/tmp/hc-orphan-XXXXXXXX";assert(mkdtemp(root));
 int directory=open(root,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC),report[2],input[2];
 assert(directory>=0&&!pipe(report)&&!pipe(input));
 pid_t owner=fork();assert(owner>=0);
 if(!owner){
  close(report[0]);int lock=openat(directory,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
  if(lock<0||flock(lock,LOCK_EX|LOCK_NB))_exit(21);
  int pidfd=openat(directory,"player.pid",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
  if(pidfd<0)_exit(22);
  HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;power.fd=input[0];pid_t unreaped=0;
  char *args[]={argv[0],"--player",NULL};
  (void)locked_owner(&power,argv[0],args,pidfd,report_child,&report[1],&unreaped,directory,lock);
  _exit(23);
 }
 close(report[1]);struct pollfd ready={.fd=report[0],.events=POLLIN};pid_t player=0;
 int received=poll(&ready,1,5000)>0&&read(report[0],&player,sizeof player)==(ssize_t)sizeof player&&player>1;
 (void)kill(owner,SIGKILL);int status=0;(void)waitpid(owner,&status,0);
 int probe=openat(directory,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);int blocked=0,released=0;
 if(probe>=0&&received){errno=0;blocked=flock(probe,LOCK_EX|LOCK_NB)<0&&(errno==EAGAIN||errno==EWOULDBLOCK);}
 if(received)(void)kill(player,SIGTERM);
 struct timespec delay={0,10000000};
 if(probe>=0)for(int i=0;i<500;i++){if(!flock(probe,LOCK_EX|LOCK_NB)){released=1;break;}(void)nanosleep(&delay,NULL);}
 if(probe>=0)close(probe);close(report[0]);close(input[0]);close(input[1]);
 (void)unlinkat(directory,"player.pid",0);close(directory);(void)rmdir(root);
 assert(received&&blocked&&released);return 0;
}
