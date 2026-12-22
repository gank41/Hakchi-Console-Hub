#include "direct-session.h"
#include "direct-save-bound.h"
#include "direct-save-lock.h"
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(HC_DIRECT_SESSION_TESTING) && defined(__arm__)
#error "Session fault injection is host-only"
#endif
#ifdef HC_DIRECT_SESSION_TESTING
extern int hc_direct_test_session_lock_close(int);
#define close_lock_descriptor hc_direct_test_session_lock_close
#else
#define close_lock_descriptor close
#endif
static int close_save_lock(HCDirectSession *s){
 if(s->save_lock<0)return 0;int fd=s->save_lock;s->save_lock=-1;
 if(!close_lock_descriptor(fd))return 0;int saved=errno?errno:EIO;errno=0;
 if(fcntl(fd,F_GETFD)!=-1||errno!=EBADF)s->save_lock=fd;
 errno=saved;return -1;
}
static int before_reset(void *context){HCDirectSession *s=context;return s->before_reset(s->context);}
static int return_to_menu(void *context){HCDirectSession *s=context;if(s->menu_requested||s->power_requested){errno=EBUSY;return -1;}s->menu_requested=1;return 0;}
static int poweroff(void *context){HCDirectSession *s=context;if(s->power_requested||s->menu_requested){errno=EBUSY;return -1;}s->power_requested=1;return 0;}
int hc_direct_session_begin(HCDirectSession *s){
 if(!s||!s->ready||s->active||s->stepping||s->monitor.finalized||s->pending.started){errno=EINVAL;return -1;}s->active=1;return 0;
}
int hc_direct_session_begin_protected(HCDirectSession *s,int (*quiesce)(void *),void *context){
 if(!s||!s->ready||s->active||s->stepping||s->monitor.finalized||s->pending.started||s->save_lock<0||!quiesce){errno=EINVAL;return -1;}
 if(hc_direct_pending_begin(&s->pending,&s->binding,s->monitor.nonce))return -1;
 s->quiesce_writers=quiesce;s->quiesce_context=context;
 s->active=1;return 0;
}
int hc_direct_session_clear_pending(HCDirectSession *s){
 if(!s||!s->ready||s->stepping||!s->pending.ready||s->save_lock<0||
    (s->active&&!s->monitor.finalized)||
    (s->monitor.finalized&&(!s->writers_quiesced||s->monitor.save_result<0||s->publication_close_errno))){errno=EBUSY;return -1;}
 return hc_direct_pending_clear(&s->pending,&s->binding);
}
int hc_direct_session_step(HCDirectSession *s,HCStockPowerInput *p,pid_t child,int *pending,int signal){
 if(!s||!s->ready||!s->active||s->stepping||s->monitor.finalized||!p||(s->power&&s->power!=p)){errno=EINVAL;return -1;}
 s->power=p;
 s->stepping=1;int result=hc_direct_save_monitor_step(&s->monitor,p,child,pending,signal);int saved=errno;
 s->stepping=0;errno=saved;return result;
}
int hc_direct_session_abort_launch(HCDirectSession *s){
 if(!s||!s->ready||!s->active||s->stepping||s->monitor.finalized){errno=EINVAL;return -1;}s->active=0;return 0;
}
int hc_direct_session_return_to_menu(HCDirectSession *s){
 if(!s||s->started||s->ready||s->active||s->stepping||!s->menu_requested||s->power_requested||!s->return_to_menu||!s->power){errno=EBUSY;return -1;}
 int event=hc_stock_power_poll(s->power);if(event<0)return -1;
 if(event>0||s->power->triggered){s->menu_requested=0;s->power_requested=1;return 1;}
 s->menu_requested=0;errno=0;int result=s->return_to_menu(s->context);if(result){if(!errno)errno=EIO;return -1;}return 0;
}
int hc_direct_session_poweroff(HCDirectSession *s){
 if(!s||s->started||s->ready||s->active||s->stepping||!s->power_requested||!s->poweroff){errno=EBUSY;return -1;}
 s->power_requested=0;errno=0;int result=s->poweroff(s->context);if(result){s->power_requested=1;if(!errno)errno=EIO;return -1;}return 0;
}
static int publish(void *context,int status){
 HCDirectSession *s=context;
 if(!s||!s->ready){errno=EINVAL;return -1;}
 if(s->pending.ready){
  if(!s->quiesce_writers){errno=EINVAL;return -1;}
  errno=0;if(s->quiesce_writers(s->quiesce_context)){if(!errno)errno=EIO;return -1;}
  s->writers_quiesced=1;
 }
 int result=s->pending.ready?
  hc_direct_pair_publish_with_pending(&s->publish,&s->binding,s->profile,s->required|HC_DIRECT_SKIP_UNCHANGED,s->monitor.nonce,status,&s->pending):
  hc_direct_pair_publish(&s->publish,&s->binding,s->profile,s->required|HC_DIRECT_SKIP_UNCHANGED,s->monitor.nonce,status);
 int saved=errno;
 if(hc_direct_pair_publish_close(&s->publish)){
  int close_error=errno?errno:EIO;
  s->publication_close_errno=close_error;
  if(result>=0){errno=close_error;return -2;}
 }
 errno=saved;return result;
}
int hc_direct_session_prepare(HCDirectSession *s,int profiles,const char *root,int romdir,const char *name,
                              const HCLaunchRequest *request,int profile,const uint8_t nonce[16],void *context,
                              int (*before)(void *),int (*back)(void *),int (*off)(void *)){
 unsigned any=0;if(!s||s->started||s->ready||s->profile!=-1||s->save_lock!=-1||!nonce||!before||!back||!off){errno=EINVAL;return -1;}
 for(size_t i=0;i<16;i++)any|=nonce[i];if(!any){errno=EINVAL;return -1;}
 s->started=1;s->profile=profile;s->context=context;s->before_reset=before;s->return_to_menu=back;s->poweroff=off;
 if(hc_direct_save_binding_prepare(&s->binding,profiles,root,romdir,name,request,geteuid())||
    hc_direct_save_reserve(s->binding.dirs[4],&s->save_lock)||
    hc_direct_finish_committed(&s->previous,&s->binding)||hc_direct_completed_close(&s->previous)||
    hc_direct_save_load_bound(&s->load,&s->binding,profile))return -1;
 s->required=(s->load.sram_present?1u:0u)|(s->load.clock_present?2u:0u);
 if(hc_direct_save_load_pair_close(&s->load)||hc_direct_save_binding_recheck(&s->binding))return -1;
 HCDirectSaveMonitor monitor={.parent=s->binding.dirs[4],.profile=profile,.owner=s->binding.owner,
  .identity=s->binding.identity,.source_name=s->binding.sram_name,.target=HC_AUTOSAVE_TARGET_INITIALIZER,
  .publish_pair=publish,.before_reset=before_reset,.return_to_menu=return_to_menu,.poweroff=poweroff,.context=s};
 memcpy(monitor.nonce,nonce,16);s->monitor=monitor;s->ready=1;return 0;
}
int hc_direct_session_close(HCDirectSession *s){
 if(!s||!s->started){errno=EINVAL;return -1;}
 if(s->stepping||(s->active&&!s->monitor.finalized)){errno=EBUSY;return -1;}s->ready=0;
 if(hc_direct_pair_publish_close(&s->publish))return -1;s->publication_close_errno=0;
 if(hc_direct_save_load_pair_close(&s->load))return -1;
 if(hc_direct_pending_close(&s->pending))return -1;
 if(hc_direct_completed_close(&s->previous))return -1;
 if(close_save_lock(s))return -1;
 if(s->binding.started&&hc_direct_save_binding_close(&s->binding))return -1;
 s->started=0;s->active=0;return 0;
}
