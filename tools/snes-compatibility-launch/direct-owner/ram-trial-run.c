#define _POSIX_C_SOURCE 200809L
#include "ram-trial-run.h"
#include "ram-trial-power.h"
#include <errno.h>
#include <poll.h>
#include <sys/wait.h>
int hc_ram_trial_run(HCStockPowerInput *input,pid_t child,int (*poweroff)(void *),void *context) {
 if(!input || input->fd<3 || child<2 || !poweroff){errno=EINVAL;return -1;}
 for(;;){
  int outcome=hc_ram_trial_power_step(input,child,poweroff,context);
  if(outcome!=0) return outcome;
  struct pollfd fd={.fd=input->fd,.events=POLLIN,.revents=0};
  int rc=poll(&fd,1,50);
  if(rc<0 && errno!=EINTR) return -1;
  if(rc>0 && (fd.revents & POLLNVAL)){errno=EBADF;return -1;}
 }
}
