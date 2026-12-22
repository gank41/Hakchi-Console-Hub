#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-monitor.h"
#include "direct-save-handoff.h"
#include "direct-save-name.h"
#include "ram-trial-controls.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#if defined(HC_DIRECT_SAVE_MONITOR_TESTING) && defined(__arm__)
#error "Save monitor fault injection is host-only"
#endif
#ifdef HC_DIRECT_SAVE_MONITOR_TESTING
extern int hc_direct_test_close_target(HCAutosaveTarget *);
extern void hc_direct_test_after_capture(void);
#define close_target hc_direct_test_close_target
#else
#define close_target hc_autosave_target_close
#endif

typedef struct {HCDirectSaveMonitor *monitor;HCStockPowerInput *power;int *pending,status;} Invocation;

/* Called by the tested control loop only after waitpid has reaped the player.
 * The loop sets status before calling either of its terminal callbacks. */
static void capture(Invocation *inv) {
 HCDirectSaveMonitor *m=inv->monitor;struct stat profile;int source=-1;
 m->finalized=1;m->save_result=-1;m->save_errno=0;
 if(m->publish_pair){
  if(!WIFEXITED(inv->status)||WEXITSTATUS(inv->status)!=0){m->save_errno=EIO;return;}
  m->save_result=m->publish_pair(m->context,inv->status);if(m->save_result<0)m->save_errno=errno?errno:EIO;return;
 }
 if(fstat(m->profile,&profile)){m->save_errno=errno?errno:EIO;return;}
 if(!S_ISDIR(profile.st_mode)||profile.st_uid!=m->owner||(profile.st_mode&0077)){m->save_errno=EACCES;return;}
 source=openat(m->profile,m->source_name,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);
 if(source<0){if(errno==ENOENT){m->save_result=1;return;}m->save_errno=errno;return;}
 m->save_result=hc_direct_save_handoff(m->parent,source,m->owner,m->identity,m->nonce,inv->status,&m->target,m->workspace);
 if(m->save_result)m->save_errno=errno?errno:EIO;
 if(m->target.ready && close_target(&m->target)){
  m->close_errno=errno?errno:EIO;
  if(!m->save_result){m->save_result=-2;m->save_errno=m->close_errno;}
 }
 if(close(source) && !m->save_result){m->save_result=-1;m->save_errno=errno?errno:EIO;}
}
int hc_direct_save_monitor_capture_reaped(HCDirectSaveMonitor *m,int status){
 if(!m||m->finalized||m->parent<0||m->profile<0||!m->identity||!m->source_name||!hc_direct_save_name_valid(m->source_name)){errno=EINVAL;return -1;}
 unsigned nonzero=0;for(size_t i=0;i<sizeof m->nonce;i++)nonzero|=m->nonce[i];if(!nonzero){errno=EINVAL;return -1;}
 Invocation invocation={.monitor=m,.status=status};capture(&invocation);
 if(m->save_result<0){errno=m->save_errno?m->save_errno:EIO;return -1;}return 0;
}
static int before(void *p){Invocation *i=p;errno=0;int result=i->monitor->before_reset(i->monitor->context);if(result&&!errno)errno=EIO;return result;}
static int back(void *p){
 Invocation *i=p;capture(i);
#ifdef HC_DIRECT_SAVE_MONITOR_TESTING
 hc_direct_test_after_capture();
#endif
 int event=hc_stock_power_poll(i->power);if(event<0)return -1;
 if(event>0||i->power->triggered)*i->pending=1;
 return *i->pending?i->monitor->poweroff(i->monitor->context):i->monitor->return_to_menu(i->monitor->context);
}
static int off(void *p){Invocation *i=p;capture(i);return i->monitor->poweroff(i->monitor->context);}

int hc_direct_save_monitor_step(HCDirectSaveMonitor *m,HCStockPowerInput *power,pid_t child,int *pending,int signaled){
 int nonzero=0;
 if(!m||!power||!pending||child<2||(*pending!=0&&*pending!=1)||(signaled!=0&&signaled!=1)||m->finalized||m->parent<0||m->profile<0||!m->identity||!m->source_name||!m->before_reset||!m->return_to_menu||!m->poweroff){errno=EINVAL;return -1;}
 if(!hc_direct_save_name_valid(m->source_name)){errno=EINVAL;return -1;}
 for(size_t n=0;n<sizeof m->nonce;n++)nonzero|=m->nonce[n];if(!nonzero){errno=EINVAL;return -1;}
 Invocation i={.monitor=m,.power=power,.pending=pending,.status=-1};
 /* The game can also exit without a RESET or power event. Reap it once,
  * then perform the same save-before-manager handoff. Power remains the
  * priority if it arrives while that handoff is in progress. */
 if(!signaled && !*pending){
  struct sigaction action;if(sigaction(SIGCHLD,0,&action)||action.sa_handler!=SIG_DFL||(action.sa_flags&SA_NOCLDWAIT)){errno=EBUSY;return -1;}
  int power_event=hc_stock_power_poll(power);
  if(power_event<0){
   int power_error=errno?errno:EIO;pid_t observed;unsigned interrupted=0;
   /* Do not signal a running player here. If it already exited, retain its
    * real status and capture before reporting the input failure. */
   do{observed=waitpid(child,&i.status,WNOHANG);}while(observed<0&&errno==EINTR&&++interrupted<200);
   if(observed==child)capture(&i);errno=power_error;return -1;
  }
  if(power_event>0||power->triggered)*pending=1;
  if(!*pending){
   pid_t observed;unsigned interrupted=0;
   do{observed=waitpid(child,&i.status,WNOHANG);}while(observed<0&&errno==EINTR&&++interrupted<200);
   if(observed<0)return -1;
   if(observed==child){
    power_event=hc_stock_power_poll(power);
    if(power_event<0){int power_error=errno?errno:EIO;capture(&i);errno=power_error;return -1;}
    if(power_event>0||power->triggered)*pending=1;
    errno=0;
    if(!*pending && before(&i)){
     /* The child was already reaped. Preserve its final save even though a
      * failed manager transition prevents a successful menu handoff. */
     int transition_error=errno?errno:EIO;capture(&i);errno=transition_error;return -1;
    }
    capture(&i);
#ifdef HC_DIRECT_SAVE_MONITOR_TESTING
    hc_direct_test_after_capture();
#endif
    power_event=hc_stock_power_poll(power);if(power_event<0)return -1;if(power_event>0||power->triggered)*pending=1;
    errno=0;int r=*pending?m->poweroff(m->context):m->return_to_menu(m->context);
    if(r){if(!errno)errno=EIO;return -1;}return *pending?1:2;
   }
  }
 }
 int result=hc_ram_trial_controls_step_with_signaled_reset(power,child,pending,signaled,off,before,back,&i,&i.status);
 if(result<0&&i.status!=-1&&!m->finalized){
  /* A failed power read after waitpid must not skip the final save. The
   * control error still prevents the caller from reporting a handoff. */
  int control_error=errno?errno:EIO;capture(&i);errno=control_error;
 }
 return result;
}
