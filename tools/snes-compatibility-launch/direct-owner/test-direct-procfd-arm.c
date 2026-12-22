#define _GNU_SOURCE
#include "direct-player-args.h"
#include "direct-trial-profile.h"
#include "ram-trial-owner.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr,"procfd test failed at line %d (errno %d)\n",__LINE__,errno); return 1; } } while (0)
static const char save_name[]="2e33d39c6d1e08f6be4001e8347a1b06d496d8529e709f965d2a21ca5b427a88.srm";
static const char clock_name[]="2e33d39c6d1e08f6be4001e8347a1b06d496d8529e709f965d2a21ca5b427a88.rtc";
static int put(int dir,const char *name,const char *value){
 int fd=openat(dir,name,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC,0600);if(fd<0)return -1;
 size_t n=strlen(value);int ok=write(fd,value,n)==(ssize_t)n&&!close(fd);return ok?0:-1;
}
static int equals(int dir,const char *name,const char *value){
 char bytes[8]={0};int fd=openat(dir,name,O_RDONLY|O_CLOEXEC);if(fd<0)return 0;
 ssize_t n=read(fd,bytes,sizeof bytes);int closed=close(fd);return !closed&&n==(ssize_t)strlen(value)&&!memcmp(bytes,value,(size_t)n);
}
static int fake_player(int argc,char **argv){
 CHECK(argc==9&&!strcmp(argv[1],"-c")&&!strcmp(argv[3],"-f")&&!strcmp(argv[4],"-L")&&!strcmp(argv[6],"-s"));
 const char *config_env=getenv("HC_TEST_CONFIG_FD");CHECK(config_env);char *end=NULL;
 long config_fd=strtol(config_env,&end,10);CHECK(end&&!*end&&config_fd>=3);
 char config[7]={0};CHECK(pread((int)config_fd,config,6,0)==6&&!memcmp(config,"CONFIG",6));
 char bytes[8]={0};int rom=open(argv[8],O_RDONLY|O_CLOEXEC);CHECK(rom>=0&&read(rom,bytes,sizeof bytes)==3&&!memcmp(bytes,"ROM",3)&&!close(rom));
 int save=open(argv[7],O_RDWR|O_CLOEXEC);CHECK(save>=0&&read(save,bytes,sizeof bytes)==3&&!memcmp(bytes,"OLD",3));
 CHECK(pwrite(save,"NEW",3,0)==3&&!fsync(save)&&!close(save));
 char rtc[160];CHECK(strlen(argv[7])<sizeof rtc);strcpy(rtc,argv[7]);memcpy(rtc+strlen(rtc)-4,".rtc",5);
 int clock=open(rtc,O_RDWR|O_CLOEXEC);CHECK(clock>=0&&read(clock,bytes,sizeof bytes)==3&&!memcmp(bytes,"RTC",3));
 CHECK(pwrite(clock,"CLK",3,0)==3&&!fsync(clock)&&!close(clock));return 0;
}
static int monitor(pid_t child,void *context){
 (void)context;int status;pid_t r;do{r=waitpid(child,&status,0);}while(r<0&&errno==EINTR);
 return r==child&&WIFEXITED(status)&&WEXITSTATUS(status)==0?2:-1;
}
static void after_stop(int status,void *context){(void)status;(void)context;}
int main(int argc,char **argv){
 if(argc==9&&!strcmp(argv[0],"retroarch"))return fake_player(argc,argv);
 CHECK(argc==1);
 char component[80];
 CHECK(!hc_direct_trial_profile_component("/tmp/swifthakchi-hakchi-game-12345678-1234-1234-1234-123456789ABC/profile",component,sizeof component));
 CHECK(!strcmp(component,"swifthakchi-hakchi-game-12345678-1234-1234-1234-123456789ABC"));
 CHECK(hc_direct_trial_profile_component("/var/lib/clover/profile",component,sizeof component)<0);
 CHECK(hc_direct_trial_profile_component("/tmp/swifthakchi-hakchi-game-12345678-1234-1234-1234-123456789ABC/../profile",component,sizeof component)<0);
 CHECK(hc_direct_trial_profile_component("/tmp/swifthakchi-hakchi-game-00000000-0000-0000-0000-000000000000/profile",component,sizeof component)<0);
 CHECK(!mkdir("/tmp/store",0700)&&!mkdir("/tmp/profile",0700));
 int store=open("/tmp/store",O_RDONLY|O_DIRECTORY|O_CLOEXEC),profile=open("/tmp/profile",O_RDONLY|O_DIRECTORY|O_CLOEXEC);
 CHECK(store>=0&&profile>=0&&put(store,"game.sfc","ROM")==0&&put(profile,save_name,"OLD")==0&&put(profile,clock_name,"RTC")==0);
 int rom=openat(store,"game.sfc",O_RDONLY|O_CLOEXEC),lock=openat(store,".",O_RDONLY|O_DIRECTORY|O_CLOEXEC);
 int pidfd=open("/tmp/player.pid",O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC,0600),input[2];
 int writer=open("/tmp/player.cfg",O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC,0600);
 CHECK(writer>=0&&write(writer,"CONFIG",6)==6&&!close(writer));
 int configfd=open("/tmp/player.cfg",O_RDONLY|O_CLOEXEC);CHECK(configfd>=3&&!unlink("/tmp/player.cfg"));
 char config_env[32];CHECK(snprintf(config_env,sizeof config_env,"%d",configfd)>0&&!setenv("HC_TEST_CONFIG_FD",config_env,1));
 CHECK(rom>=0&&lock>=0&&pidfd>=0&&!flock(lock,LOCK_EX|LOCK_NB)&&!pipe(input));
 HCCandidatePlayerArgs args={0};char invalid_name[69];memcpy(invalid_name,save_name,sizeof invalid_name);invalid_name[0]='G';
 CHECK(hc_direct_player_args(-1,profile,save_name,&args)<0&&!args.argv[0]);
 CHECK(hc_direct_player_args(rom,rom,save_name,&args)<0&&!args.argv[0]);
 CHECK(hc_direct_player_args(rom,profile,invalid_name,&args)<0&&!args.argv[0]);
 CHECK(!hc_direct_player_args(rom,profile,save_name,&args));
 HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;power.fd=input[0];pid_t unreaped=0;int eligible=0;
 CHECK(hc_ram_trial_owner_with_monitor_locked_config_capture(&power,"/probe/test",args.argv,pidfd,monitor,NULL,&unreaped,
          store,lock,rom,profile,profile,after_stop,NULL,&eligible)<0&&!unreaped&&!eligible);
 CHECK(hc_ram_trial_owner_with_monitor_locked_config_capture(&power,"/probe/test",args.argv,pidfd,monitor,NULL,&unreaped,
          store,lock,rom,profile,configfd,after_stop,NULL,&eligible)==2&&!unreaped&&eligible);
 CHECK(equals(profile,save_name,"NEW")&&equals(profile,clock_name,"CLK"));
 CHECK((fcntl(rom,F_GETFD)&FD_CLOEXEC)&&(fcntl(profile,F_GETFD)&FD_CLOEXEC));
 CHECK(!unsetenv("HC_TEST_CONFIG_FD")&&!close(configfd)&&!close(input[0])&&!close(input[1])&&!close(pidfd)&&!close(lock)&&!close(rom)&&!close(profile)&&!close(store));
 puts("DIRECT_PROCFD_ARM_PASS");return 0;
}
