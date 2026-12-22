#define _POSIX_C_SOURCE 200809L
#include "ram-trial-failure-watch.h"
#include <errno.h>
#include <time.h>
int hc_ram_failure_watch(HCStockPowerInput *input,int *pending,int(*read_switch)(void *),int(*poweroff)(void *),void *ctx){
 if((input && input->fd<3)||!pending||(*pending!=0&&*pending!=1)||!read_switch||!poweroff){errno=EINVAL;return -1;}
 int failed=input==NULL;const struct timespec interval={0,50000000};
 for(;;){
  if(!failed){int r=hc_stock_power_poll(input);if(r>0||input->triggered)*pending=1;if(r<0)failed=1;}
  if(!*pending){int state=read_switch(ctx);if(state==0)*pending=1;}
  if(*pending){errno=0;int r=poweroff(ctx);if(r&&errno==0)errno=EIO;return r? -1:0;}
  (void)nanosleep(&interval,0);
 }
}
