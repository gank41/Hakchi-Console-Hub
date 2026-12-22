/* Runs only in the isolated ARM guest with a synthetic game and save. The
 * headless result does not establish the console graphics driver's behavior. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include "direct-player-config.h"
#include "direct-player-args.h"

int main(int argc,char **argv){
 if(argc!=5)return 10;int target=atoi(argv[1]),delay=atoi(argv[2]),seed=atoi(argv[3]),quit=atoi(argv[4]);
 int game=open("/probe/game.sfc",O_RDONLY|O_CLOEXEC);if(game<0){perror("game");return 1;}
 int rom=fcntl(game,F_DUPFD_CLOEXEC,target);if(rom!=target){perror("game fd");return 2;}
 int dir=open("/save",O_RDONLY|O_DIRECTORY|O_CLOEXEC),tmp=open("/config",O_RDONLY|O_DIRECTORY|O_CLOEXEC);
 if(dir<0||tmp<0){perror("dirs");return 3;}
 char save[32];snprintf(save,sizeof save,"%d.srm",rom);
 if(seed==1){int seeded=openat(dir,save,O_WRONLY|O_CREAT|O_TRUNC,0600);unsigned char blank[8192];memset(blank,0x11,sizeof blank);blank[101]=0x39;
 if(seeded<0||write(seeded,blank,sizeof blank)!=sizeof blank||close(seeded))return 9;}
 if(seed==2){int seeded=openat(dir,save,O_WRONLY);unsigned char marker[2]={0x11,0x39};
 if(seeded<0||pwrite(seeded,marker,2,100)!=2||close(seeded))return 11;}
 HCDirectPlayerConfig cfg=HC_DIRECT_PLAYER_CONFIG_INITIALIZER;unsigned char nonce[16]={1};
 if(hc_direct_player_config_prepare(&cfg,tmp,dir,nonce)){perror("config");return 4;}
 HCCandidatePlayerArgs args={0};if(hc_direct_player_session_args(rom,dir,cfg.fd,save,&args)){perror("args");return 5;}
 int control[2];if(pipe(control))return 12;int flags=fcntl(control[0],F_GETFL);
 if(flags<0||fcntl(control[0],F_SETFL,flags|O_NONBLOCK))return 13;
 pid_t child=fork();if(child<0)return 6;
 if(!child){
  close(control[1]);if(dup2(control[0],0)!=0)_exit(124);close(control[0]);
  if(fcntl(rom,F_SETFD,0)||fcntl(dir,F_SETFD,0)||fcntl(cfg.fd,F_SETFD,0))_exit(125);
  int log=open("/probe/player.log",O_WRONLY|O_CREAT|O_TRUNC,0600);if(log<0||dup2(log,1)<0||dup2(log,2)<0)_exit(126);
  setenv("HOME","/tmp",1);setenv("XDG_CONFIG_HOME","/tmp",1);setenv("XDG_CACHE_HOME","/tmp",1);setenv("XDG_DATA_HOME","/tmp",1);
  execv("/run/swifthakchi/compat/retroarch",args.argv);perror("exec");_exit(127);
 }
 close(control[0]);sleep(delay);int status=0;pid_t stopped=waitpid(child,&status,WNOHANG);
 if(stopped==0){int list[]={rom,dir,cfg.fd};for(int i=0;i<3;i++){char path[64],link[128];
  snprintf(path,sizeof path,"/proc/%d/fd/%d",(int)child,list[i]);ssize_t n=readlink(path,link,sizeof link-1);
  if(n>=0){link[n]=0;printf("CHILD_FD_%d=%s\n",list[i],link);}else printf("CHILD_FD_%d=MISSING errno=%d\n",list[i],errno);}}
 int was_running=stopped==0;
 if(stopped==0&&quit){if(write(control[1],"QUIT\n",5)!=5)perror("QUIT");
  for(int i=0;i<50&&stopped==0;i++){usleep(100000);stopped=waitpid(child,&status,WNOHANG);}}
 close(control[1]);
 if(stopped==0){kill(child,SIGTERM);if(waitpid(child,&status,0)!=child)return 7;}
 printf("PLAYER_PREMATURE=%d STATUS=%d\n",!was_running,status);
 struct stat st;if(fstatat(dir,save,&st,0))perror("SRAM");else{unsigned char marker[2]={0};int sf=openat(dir,save,O_RDONLY);
  if(sf>=0){pread(sf,marker,2,100);close(sf);}printf("SRAM_BYTES=%ld MARKER=%u NEXT=%u\n",(long)st.st_size,marker[0],marker[1]);}
 return was_running&&fstatat(dir,save,&st,0)==0&&st.st_size>0?0:8;
}
