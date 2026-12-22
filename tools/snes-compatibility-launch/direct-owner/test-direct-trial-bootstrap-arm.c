#define HC_RAM_PROCFD_TRIAL 1
#define main hc_unused_trial_main
#include "ram-menu-signal-console-owner.c"
#undef main

/* Runs only in the throwaway ARM guest, as root. No real game data is used. */
int __wrap_flock(int fd, int operation) {
 (void)fd; (void)operation; errno=ENOSYS; return -1;
}

static int test_reservation_lifetime(int directory, int unrelated) {
 int lock=hc_ram_lock_acquire(directory), release[2];
 if(lock<0 || hc_ram_lock_check(directory,lock) || hc_ram_lock_check(unrelated,lock)==0 || pipe(release))return -1;
 pid_t child=fork();
 if(child<0)return -1;
 if(!child){
  char value;
  close(release[1]);
  _exit(read(release[0],&value,1)==0 ? 0 : 1);
 }
 close(release[0]);
 close(lock);
 int duplicate=hc_ram_lock_acquire(directory), blocked=duplicate<0 && errno==EADDRINUSE;
 if(duplicate>=0)close(duplicate);
 close(release[1]);
 int status;
 if(waitpid(child,&status,0)!=child || !WIFEXITED(status) || WEXITSTATUS(status) || !blocked)return -1;
 lock=hc_ram_lock_acquire(directory);
 return lock<0 ? -1 : close(lock);
}

static int fake_player(int argc,char **argv){
 const char *inherited=getenv("HC_TEST_INHERITED_LOCK");
 int directory=open("/run/swifthakchi/compat",O_RDONLY|O_DIRECTORY|O_CLOEXEC);
 if(!inherited || directory<0)return 60;
 int lock=atoi(inherited), copy=fcntl(lock,F_DUPFD_CLOEXEC,3);
 if(fcntl(lock,F_GETFD)!=0 || copy<0 || hc_ram_lock_check(directory,copy) || close(copy) || close(directory))return 61;
 char value[4]={0};
 if(argc!=9||strcmp(argv[6],"--appendconfig")||strcmp(argv[8],"/proc/self/fd/200"))return 10;
 int rom=open(argv[8],O_RDONLY);if(rom<0||read(rom,value,3)!=3||memcmp(value,"ROM",3)||close(rom))return 11;
 char config[256]={0},savepath[80];int configfd=open(argv[7],O_RDONLY),profilefd=-1;
 if(configfd<0||read(configfd,config,sizeof config-1)<=0||close(configfd)||
    sscanf(config,"savefile_directory = \"/proc/self/fd/%d\"",&profilefd)!=1||profilefd<3||
    snprintf(savepath,sizeof savepath,"/proc/self/fd/%d/200.srm",profilefd)<=0)return 16;
 int save=open(savepath,O_RDWR);if(save<0||read(save,value,3)!=3||memcmp(value,"OLD",3)||pwrite(save,"NEW",3,0)!=3||close(save))return 12;
 return 0;
}
static int test_monitor(pid_t child,void *context){
 (void)context;int status;pid_t result;do{result=waitpid(child,&status,0);}while(result<0&&errno==EINTR);
 return result==child&&WIFEXITED(status)&&WEXITSTATUS(status)==0?2:-1;
}
static void test_after_stop(int status,void *context){(void)status;(void)context;}
int main(int argc,char **argv){
 if(argc==9&&!strcmp(argv[0],"retroarch"))return fake_player(argc,argv);
 const char *base="/tmp/swifthakchi-hakchi-game-12345678-1234-1234-1234-123456789abc";
 const char *profile="/tmp/swifthakchi-hakchi-game-12345678-1234-1234-1234-123456789abc/profile";
 const char *hash="2e33d39c6d1e08f6be4001e8347a1b06d496d8529e709f965d2a21ca5b427a88";
 if(mkdir("/run",0700)||mkdir("/run/swifthakchi",0700)||mkdir("/run/swifthakchi/compat",0700)||mkdir(base,0700)||mkdir(profile,0700))return 1;
 int scope=open("/run/swifthakchi/compat",O_RDONLY|O_DIRECTORY|O_CLOEXEC);
 int other=open(profile,O_RDONLY|O_DIRECTORY|O_CLOEXEC);
 if(scope<0 || other<0 || test_reservation_lifetime(scope,other) || close(other) || close(scope))return 62;
 /* Diagnostic tracing must not take the player's reserved descriptor. */
 pid_t trace_child=fork();if(trace_child<0)return 26;
 if(!trace_child){int filler=open("/dev/null",O_RDONLY);if(filler<0)_exit(27);
  for(int i=3;i<199;i++)if(i!=filler&&dup2(filler,i)!=i)_exit(28);
  close(200);ram_fd_progress(1);errno=0;
  _exit(fcntl(200,F_GETFD)==-1&&errno==EBADF?0:29);}
 int trace_status;if(waitpid(trace_child,&trace_status,0)!=trace_child||!WIFEXITED(trace_status)||WEXITSTATUS(trace_status))return 30;
 if(unlink("/run/swifthakchi/trial-fd-progress"))return 31;
 trace_child=fork();if(trace_child<0)return 36;
 if(!trace_child){int filler=open("/dev/null",O_RDONLY);if(filler<0)_exit(37);
  for(int i=3;i<198;i++)if(i!=filler&&dup2(filler,i)!=i)_exit(38);
  close(198);close(199);ram_fd_progress(1);errno=0;
  if(fcntl(198,F_GETFD)!=-1||errno!=EBADF)_exit(39);errno=0;
  _exit(fcntl(199,F_GETFD)==-1&&errno==EBADF?0:40);}
 if(waitpid(trace_child,&trace_status,0)!=trace_child||!WIFEXITED(trace_status)||WEXITSTATUS(trace_status))return 41;
 if(unlink("/run/swifthakchi/trial-fd-progress"))return 42;
 trace_child=fork();if(trace_child<0)return 43;
 if(!trace_child){ram_fd_progress(1);
  if(rename("/run/swifthakchi/trial-fd-progress","/run/swifthakchi/trial-fd-original"))_exit(44);
  int replacement=open("/run/swifthakchi/trial-fd-progress",O_WRONLY|O_CREAT|O_EXCL,0600);
  if(replacement<0||write(replacement,"KEEP",4)!=4||close(replacement))_exit(45);
  ram_fd_progress(2);_exit(0);}
 if(waitpid(trace_child,&trace_status,0)!=trace_child||!WIFEXITED(trace_status)||WEXITSTATUS(trace_status))return 46;
 char replacement_data[5]={0};int replacement=open("/run/swifthakchi/trial-fd-progress",O_RDONLY);
 if(replacement<0||read(replacement,replacement_data,4)!=4||close(replacement)||strcmp(replacement_data,"KEEP")||
    unlink("/run/swifthakchi/trial-fd-progress")||unlink("/run/swifthakchi/trial-fd-original"))return 47;
 int oldtrace=open("/run/swifthakchi/trial-fd-progress",O_WRONLY|O_CREAT|O_EXCL,0600);
 if(oldtrace<0||write(oldtrace,"KEEP",4)!=4||close(oldtrace))return 32;
 trace_child=fork();if(trace_child<0)return 33;
 if(!trace_child){ram_fd_progress(1);_exit(0);}
 if(waitpid(trace_child,&trace_status,0)!=trace_child||!WIFEXITED(trace_status)||WEXITSTATUS(trace_status))return 34;
 char prior[5]={0};oldtrace=open("/run/swifthakchi/trial-fd-progress",O_RDONLY);
 if(oldtrace<0||read(oldtrace,prior,4)!=4||close(oldtrace)||strcmp(prior,"KEEP")||unlink("/run/swifthakchi/trial-fd-progress"))return 35;
 int fd=open("/run/swifthakchi/compat/alien3.smc",O_WRONLY|O_CREAT|O_EXCL,0600);
 if(fd<0||write(fd,"ROM",3)!=3||close(fd)||setenv("XDG_CACHE_HOME",profile,1)||setenv("HC_TRIAL_ROM_SHA256",hash,1))return 2;
 /* Reserving the fixed content slot must never overwrite a manager-owned
  * descriptor. A collision fails before the game starts and preserves it. */
 int guard=open("/tmp/trial-guard",O_RDWR|O_CREAT|O_EXCL,0600);
 if(guard<0||write(guard,"KEEP",4)!=4||fcntl(200,F_GETFD)!=-1||errno!=EBADF||dup2(guard,200)!=200)return 17;
 HCRAMFDTrial blocked=HC_RAM_FD_TRIAL_INITIALIZER;errno=0;
 if(!ram_fd_trial_prepare(&blocked)||blocked.phase!=7||errno!=EBUSY)return 18;
 char progress[128]={0};int trace=open("/run/swifthakchi/trial-fd-progress",O_RDONLY|O_NOFOLLOW);
 if(trace<0||read(trace,progress,sizeof progress-1)<=0||close(trace)||strcmp(progress,"PHASE=1\nPHASE=2\nPHASE=3\nPHASE=4\nPHASE=5\nPHASE=6\nPHASE=7\n"))return 25;
 if(ram_fd_trial_close(&blocked))return 20;char protected_bytes[5]={0};
 if(pread(200,protected_bytes,4,0)!=4||memcmp(protected_bytes,"KEEP",4)||close(200)||close(guard)||unlink("/tmp/trial-guard"))return 19;
 HCRAMFDTrial trial=HC_RAM_FD_TRIAL_INITIALIZER;
 if(ram_fd_trial_prepare(&trial)||!trial.rom.ready||trial.profile<0||strcmp(trial.args.argv[6],"--appendconfig"))return 3;
 const char *name="200.srm";
 fd=openat(trial.profile,name,O_WRONLY|O_CREAT|O_EXCL,0600);
 if(fd<0||write(fd,"OLD",3)!=3||close(fd))return 8;
 int input[2];if(pipe(input))return 9;
 int pidfd=open("/tmp/trial-bootstrap.pid",O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC,0600);
 if(pidfd<0)return 13;
 HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;power.fd=input[0];pid_t child=0;int eligible=0;
 char inherited[24];
 if(snprintf(inherited,sizeof inherited,"%d",trial.lock)<=0 || setenv("HC_TEST_INHERITED_LOCK",inherited,1))return 63;
 if(hc_ram_trial_owner_with_monitor_locked_config_capture(&power,"/probe/bootstrap",trial.args.argv,pidfd,test_monitor,NULL,&child,
       trial.compat,trial.lock,trial.player_rom,trial.profile,trial.config.fd,test_after_stop,NULL,&eligible)!=2||child||!eligible)return 14;
 char saved[4]={0};fd=openat(trial.profile,name,O_RDONLY);
 if(fd<0||read(fd,saved,3)!=3||memcmp(saved,"NEW",3)||close(fd)||unlinkat(trial.profile,name,0)||close(pidfd)||close(input[0])||close(input[1]))return 15;
 if(ram_fd_trial_close(&trial))return 21;
 if(setenv("HC_TRIAL_ROM_SHA256","0000000000000000000000000000000000000000000000000000000000000000",1))return 4;
 HCRAMFDTrial wrong=HC_RAM_FD_TRIAL_INITIALIZER;
 if(!ram_fd_trial_prepare(&wrong))return 5;
 if(ram_fd_trial_close(&wrong))return 22;
 if(setenv("HC_TRIAL_ROM_SHA256",hash,1)||rmdir(profile)||symlink("/tmp",profile))return 6;
 HCRAMFDTrial link=HC_RAM_FD_TRIAL_INITIALIZER;
 if(!ram_fd_trial_prepare(&link))return 7;
 if(ram_fd_trial_close(&link))return 23;
 ram_fd_trial_failure(13,EIO);
 char failure[80]={0};fd=open("/run/swifthakchi/trial-fd-failure",O_RDONLY|O_NOFOLLOW);
 if(fd<0||read(fd,failure,sizeof failure-1)<=0||close(fd)||strcmp(failure,"PHASE=13 ERRNO=5\n"))return 24;
 ram_fd_trial_child_status(7<<8);ram_fd_trial_child_status(SIGTERM);
 char exit_record[40]={0};fd=open("/run/swifthakchi/trial-child-status",O_RDONLY|O_NOFOLLOW);
 if(fd<0||read(fd,exit_record,sizeof exit_record-1)<=0||close(fd)||strcmp(exit_record,"EXIT=7\n"))return 48;
 if(unlink("/run/swifthakchi/trial-child-status"))return 49;
 pid_t outcome=fork();if(outcome<0)return 50;if(!outcome)_exit(0);
 int exit_status;if(waitpid(outcome,&exit_status,0)!=outcome||!WIFEXITED(exit_status))return 51;
 ram_fd_trial_child_status(exit_status);memset(exit_record,0,sizeof exit_record);
 fd=open("/run/swifthakchi/trial-child-status",O_RDONLY|O_NOFOLLOW);
 if(fd<0||read(fd,exit_record,sizeof exit_record-1)<=0||close(fd)||strcmp(exit_record,"EXIT=0\n")||unlink("/run/swifthakchi/trial-child-status"))return 52;
 outcome=fork();if(outcome<0)return 53;if(!outcome){raise(SIGTERM);_exit(54);}
 if(waitpid(outcome,&exit_status,0)!=outcome||!WIFSIGNALED(exit_status))return 55;
 ram_fd_trial_child_status(exit_status);memset(exit_record,0,sizeof exit_record);
 fd=open("/run/swifthakchi/trial-child-status",O_RDONLY|O_NOFOLLOW);
 if(fd<0||read(fd,exit_record,sizeof exit_record-1)<=0||close(fd)||strcmp(exit_record,"SIGNAL=15\n"))return 56;
 puts("DIRECT_TRIAL_BOOTSTRAP_ARM_PASS");return 0;
}
