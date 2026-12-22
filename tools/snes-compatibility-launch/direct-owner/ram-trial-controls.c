#define _POSIX_C_SOURCE 200809L
#include "ram-trial-controls.h"
#include <errno.h>
#include <signal.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
static int observe_power(HCStockPowerInput *input,int *off){int r=hc_stock_power_poll(input);if(r>0 || input->triggered)*off=1;if(r<0)return -1;return 0;}
static int controls_step(HCStockPowerInput *power,HCStockResetInput *reset,pid_t child,int *pending,int signaled,int (*poweroff)(void *),int (*before_reset)(void *),int (*back)(void *),void *context,int *exit_status){
 if(!power||child<2||!pending||!exit_status||(*pending!=0 && *pending!=1)||(signaled!=0 && signaled!=1)||!poweroff||!back){errno=EINVAL;return -1;}
 *exit_status=-1;
 struct sigaction action;if(sigaction(SIGCHLD,0,&action)||action.sa_handler!=SIG_DFL||(action.sa_flags&SA_NOCLDWAIT)){errno=EBUSY;return -1;}
 if(observe_power(power,pending))return -1;
 int pressed=signaled;if(!*pending && reset){int input=hc_stock_reset_poll(reset);if(input<0)return -1;if(input>0)pressed=1;}
 if(!*pending && !pressed)return 0;
 if(observe_power(power,pending))return -1;
 if(!*pending && before_reset && before_reset(context))return -1;
 int status;pid_t observed;unsigned interrupted=0;
 do{observed=waitpid(child,&status,WNOHANG);}while(observed<0 && errno==EINTR && ++interrupted<200);
 if(observed<0)return -1;
 if(observed==0){
  if(kill(child,SIGTERM) && errno!=ESRCH)return -1;
  const struct timespec interval={0,10000000};
  for(unsigned i=0;i<400;i++){
   if(observe_power(power,pending))return -1;
   observed=waitpid(child,&status,WNOHANG);if(observed==child)break;if(observed<0 && errno!=EINTR)return -1;
   if(i==199 && kill(child,SIGKILL) && errno!=ESRCH)return -1;
   (void)nanosleep(&interval,0);
  }
  if(observed!=child){errno=ETIMEDOUT;return -1;}
 }
 *exit_status=status;
 if(observe_power(power,pending))return -1;
 errno=0;int callback=*pending?poweroff(context):back(context);if(callback){if(!errno)errno=EIO;return -1;}return *pending?1:2;
}

int hc_ram_trial_controls_step_with_status(HCStockPowerInput *power,HCStockResetInput *reset,pid_t child,int *pending,int (*poweroff)(void *),int (*back)(void *),void *context,int *exit_status){
 if(!reset){errno=EINVAL;return -1;}
 return controls_step(power,reset,child,pending,0,poweroff,0,back,context,exit_status);
}
int hc_ram_trial_controls_step_with_reset_transition(HCStockPowerInput *power,HCStockResetInput *reset,pid_t child,int *pending,int (*poweroff)(void *),int (*before_reset)(void *),int (*back)(void *),void *context,int *exit_status){
 if(!reset||!before_reset){errno=EINVAL;return -1;}
 return controls_step(power,reset,child,pending,0,poweroff,before_reset,back,context,exit_status);
}
int hc_ram_trial_controls_step_with_signaled_reset(HCStockPowerInput *power,pid_t child,int *pending,int requested,int (*poweroff)(void *),int (*before_reset)(void *),int (*back)(void *),void *context,int *exit_status){
 if(!before_reset){errno=EINVAL;return -1;}
 return controls_step(power,0,child,pending,requested,poweroff,before_reset,back,context,exit_status);
}
int hc_ram_trial_controls_step(HCStockPowerInput *power,HCStockResetInput *reset,pid_t child,int *pending,int (*poweroff)(void *),int (*back)(void *),void *context){int status;return hc_ram_trial_controls_step_with_status(power,reset,child,pending,poweroff,back,context,&status);}
