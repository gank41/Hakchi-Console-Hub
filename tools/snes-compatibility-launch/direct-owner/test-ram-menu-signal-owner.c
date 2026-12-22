#define _GNU_SOURCE
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
static pid_t game;
static int hc_test_is_eventfd(int fd){return fd==14||fd==15||fd==16;}
static int hc_test_wait_counter(int fd,int timeout,uint64_t *v){assert(fd==14&&timeout==5000);*v=1;return 0;}
static int hc_test_notify_counter(int fd){if(fd==15)assert(kill(game,0)==0);else{assert(fd==16);assert(waitpid(game,0,WNOHANG)==-1&&errno==ECHILD);}return 0;}
#define HC_TRANSITION_TESTING 1
#include "transitions.c"
#define RB_POWER_OFF RB_HALT
#define reboot hc_test_reboot
#define main hc_uninvoked_trial_main
#include "ram-menu-signal-console-owner.c"
#undef main
#undef reboot
int hc_test_reboot(int howto){(void)howto;return 0;}
int main(void){
 int p[2],ready[2];assert(!pipe(p)&&!pipe(ready));assert(!fcntl(p[0],F_SETFL,O_NONBLOCK));
 HCStockPowerInput power=HC_STOCK_POWER_INPUT_INITIALIZER;assert(!hc_stock_power_init(&power,p[0],1,116,0));
 char path[]="/tmp/hc-owner-events-XXXXXX";int logfd=mkstemp(path);assert(logfd>=3);unlink(path);
 Context context={.power=&power,.tracefd=logfd};assert(!hc_ram_menu_term_install());
 assert(!hc_transition_init(&context.transition,14,15,16));assert(!hc_transition_before_first_frame(&context.transition));
 game=fork();assert(game>=0);if(!game){close(ready[0]);signal(SIGTERM,SIG_DFL);assert(write(ready[1],"R",1)==1);close(ready[1]);for(;;)pause();}
 close(ready[1]);char byte;assert(read(ready[0],&byte,1)==1&&byte=='R');close(ready[0]);
 assert(!kill(getpid(),SIGTERM));assert(monitor(game,&context)==2);assert(context.transition.phase==HC_COMPLETE);
 assert(lseek(logfd,0,SEEK_SET)==0);char log[256]={0};ssize_t n=read(logfd,log,sizeof log);assert(n>0);
 assert(strstr(log,"GAME_STARTED\nSIGNAL_RECEIVED\nTRANSITION_BEGIN\nGAME_REAPED\nTRANSITION_FINISH\n"));
 close(logfd);close(p[0]);close(p[1]);return 0;
}
