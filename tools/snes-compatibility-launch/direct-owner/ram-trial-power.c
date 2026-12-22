#define _POSIX_C_SOURCE 200809L
#include "ram-trial-power.h"
#include <errno.h>
#include <signal.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
int hc_ram_trial_power_step(HCStockPowerInput *input, pid_t child,
                            int (*poweroff)(void *), void *context) {
    if (!input || child < 2 || !poweroff) { errno=EINVAL; return -1; }
    struct sigaction action;
    if (sigaction(SIGCHLD,0,&action) || action.sa_handler!=SIG_DFL || (action.sa_flags & SA_NOCLDWAIT)) { errno=EBUSY; return -1; }
    int result=hc_stock_power_poll(input);
    if (result<=0) return result;
    /* Only an unreaped child is eligible; its PID cannot be recycled. */
    int status; pid_t observed;
    unsigned interruptions=0;
    do { observed=waitpid(child,&status,WNOHANG); } while (observed<0 && errno==EINTR && ++interruptions<200);
    if (observed==child) return poweroff(context)==0 ? 1 : -1;
    if (observed<0) return -1;
    if (kill(child,SIGTERM)) return -1;
    const struct timespec interval={0,10000000};
    for (unsigned i=0;i<200;i++) {
        observed=waitpid(child,&status,WNOHANG);
        if (observed==child) return poweroff(context)==0 ? 1 : -1;
        if (observed<0 && errno!=EINTR) return -1;
        (void)nanosleep(&interval,0);
    }
    /* The trial uses volatile state only, so a stuck child can be terminated. */
    if (kill(child,SIGKILL) && errno!=ESRCH) return -1;
    for (unsigned i=0;i<200;i++) {
        observed=waitpid(child,&status,WNOHANG);
        if (observed==child) return poweroff(context)==0 ? 1 : -1;
        if (observed<0 && errno!=EINTR) return -1;
        (void)nanosleep(&interval,0);
    }
    errno=ETIMEDOUT; return -1;
}
