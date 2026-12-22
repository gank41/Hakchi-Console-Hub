#define _GNU_SOURCE
#include "ram-menu-transition-args.h"
#include "ram-menu-term.h"
#include "ram-menu-lifecycle.h"
#include "ram-trial-owner.h"
#include "ram-trial-controls.h"
#include "ram-trial-power-state.h"
#include "ram-trial-failure-watch.h"
#include "stock-power-open.h"
#include "transitions.h"
#ifdef HC_RAM_PROCFD_TRIAL
#if !defined(HC_OWNER_LOCK_INHERIT) || defined(HC_DIRECT_SESSION_MONITOR_CANDIDATE) || defined(HC_DIRECT_SAVE_MONITOR_CANDIDATE)
#error "The disposable descriptor trial requires the separate RAM-only owner"
#endif
#include "direct-player-args.h"
#include "direct-player-config.h"
#include "direct-trial-profile.h"
#include "ram-profile-lock.h"
#include "verified-launch.h"
#include <stdlib.h>
#include <sys/file.h>
#endif
#if defined(HC_DIRECT_SAVE_MONITOR_CANDIDATE) && defined(HC_DIRECT_SESSION_MONITOR_CANDIDATE)
#error "Select only one direct-save monitor"
#endif
#ifdef HC_DIRECT_SESSION_MONITOR_CANDIDATE
#if defined(HC_DIRECT_MODULE_OWNER)
#if !defined(__linux__) || defined(HC_DIRECT_SESSION_MONITOR_TEST) || defined(HC_RAM_PROCFD_TRIAL)
#error "The installed entry requires Linux and the real session owner"
#endif
#elif !defined(HC_DIRECT_SESSION_MONITOR_TEST) || defined(__arm__)
#error "Use the checked module entry for an ARM persistent session"
#endif
#ifndef HC_OWNER_LOCK_INHERIT
#error "The direct-session candidate requires inherited save-lock support"
#endif
#include "direct-session.h"
#include "direct-player-args.h"
#include "direct-player-config.h"
#include "nonce-sequence.h"
#include "stock-entry-start.h"
#endif
#ifdef HC_DIRECT_SAVE_MONITOR_CANDIDATE
#if !defined(HC_DIRECT_SAVE_MONITOR_TEST) || defined(__arm__)
#error "The direct-save candidate has no authenticated console session setup yet"
#endif
#include "direct-save-monitor.h"
#endif
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

/* Disposable RAM trial only. Persistent saves and shutdown from gameplay are
 * not implemented or authorized by this experimental owner. */
typedef struct { HCStockPowerInput *power; HCTransition transition; int pending, tracefd, signal_logged;
#ifdef HC_DIRECT_SESSION_MONITOR_CANDIDATE
 HCDirectSession session;HCDirectPlayerConfig *player_config;int terminal_outcome,capture_eligible;
 int (*quiesce_writers)(void *);void *writers_context;
#endif
#ifdef HC_DIRECT_SAVE_MONITOR_CANDIDATE
 HCDirectSaveMonitor save;
#endif
} Context;
#ifdef HC_RAM_PROCFD_TRIAL
static void ram_fd_trial_child_status(int status);
#endif
static void note(Context *c,HCRAMMenuLifecycleEvent event){if(c && c->tracefd>=3)(void)hc_ram_menu_lifecycle_record(c->tracefd,event);}
static int begin_reset(void *p){Context *c=p;note(c,HC_RAM_TRANSITION_BEGIN);return hc_transition_begin_exit(&c->transition);}
static int finish_reset(void *p){Context *c=p;note(c,HC_RAM_GAME_REAPED);int r=hc_transition_finish_exit(&c->transition);if(!r)note(c,HC_RAM_TRANSITION_FINISH);return r;}
static int poweroff_console(void *p){
 Context *c=p;note(c,HC_RAM_POWER_OFF);
 /* A power event can race a started RESET transition. The disposable game has
  * already been reaped when called from the monitor. Still prioritize OFF. */
 if(c && c->transition.phase==HC_EXITING && hc_transition_finish_exit(&c->transition))
  fputs("trial-menu: power during incomplete transition\n",stderr);
 return reboot(RB_POWER_OFF);
}
static int monitor(pid_t child,void *opaque){
 Context *c=opaque;note(c,HC_RAM_GAME_STARTED);
 for(;;){
  int status=-1;int signaled=hc_ram_menu_term_requested();
  if(signaled&&!c->signal_logged){note(c,HC_RAM_SIGNAL_RECEIVED);c->signal_logged=1;}
  int r;
#ifdef HC_DIRECT_SESSION_MONITOR_CANDIDATE
  (void)status;
  r=hc_direct_session_step(&c->session,c->power,child,&c->pending,signaled);
#elif defined(HC_DIRECT_SAVE_MONITOR_CANDIDATE)
  (void)status;
  r=hc_direct_save_monitor_step(&c->save,c->power,child,&c->pending,signaled);
#else
  r=hc_ram_trial_controls_step_with_signaled_reset(c->power,child,&c->pending,signaled,poweroff_console,begin_reset,finish_reset,c,&status);
#endif
  if(r!=0){
#ifdef HC_RAM_PROCFD_TRIAL
   if(status>=0)ram_fd_trial_child_status(status);
#endif
   return r;
  }
  struct pollfd f={.fd=c->power->fd,.events=POLLIN};
  int n=poll(&f,1,50);if(n<0&&errno!=EINTR)return -1;
  if(n>0&&(f.revents&POLLNVAL)){errno=EBADF;return -1;}
 }
}
#ifdef HC_DIRECT_SESSION_MONITOR_CANDIDATE
static int prepare_session(Context *c,int profiles,const char *root,int romdir,const char *name,
                           const HCLaunchRequest *request,int profile,const uint8_t nonce[16]){
 if(!c){errno=EINVAL;return -1;}
 if(hc_direct_session_prepare(&c->session,profiles,root,romdir,name,request,profile,nonce,c,
                              begin_reset,finish_reset,poweroff_console))return -1;
 return hc_direct_session_begin(&c->session);
}
/* Caller must first authenticate the manager-selected game, held directories,
 * frontend and core, and initialize nonces with the owned entropy API while
 * retaining its cleanup state. Fresh identifiers correlate records; they do
 * not authenticate selection or establish ordering across launches. */
static int prepare_selected_session(Context *c,int profiles,const char *root,int romdir,const char *name,
                                    const char *game,int profile,HCNonceSequence *nonces){
 HCLaunchRequest request={0};uint8_t nonce[16],frame[HC_LAUNCH_REQUEST_SIZE];
 if(!c||!c->quiesce_writers||!name||!game||!nonces||strnlen(game,sizeof request.game)!=11||strnlen(name,69)!=68||
    (strcmp(name+64,".sfc")&&strcmp(name+64,".smc"))){errno=EINVAL;return -1;}
 memcpy(request.game,game,11);memcpy(request.digest,name,64);request.epoch=1;request.session[0]=1;
 if(hc_launch_request_encode(&request,frame))return -1;
 if(hc_nonce_sequence_next(nonces,request.session)||hc_nonce_sequence_next(nonces,nonce))return -1;
 if(hc_direct_session_prepare(&c->session,profiles,root,romdir,name,&request,profile,nonce,c,
                              begin_reset,finish_reset,poweroff_console))return -1;
 return hc_direct_session_begin_protected(&c->session,c->quiesce_writers,c->writers_context);
}
/* Parse the menu's real game/ROM selection before creating a session. The
 * caller must authenticate the manager, menu, object directory and assets.
 * Save states, screenshots, play-time and display requests are not handled
 * by this candidate and must not be silently discarded. */
static int prepare_manager_selected_session(Context *c,int profiles,const char *root,int romdir,const char *name,
                                            int argc,const char *const argv[],int profile,HCNonceSequence *nonces,
                                            HCCompatibilityMenuCommand *selected){
 HCCompatibilityMenuCommand command={0};
 if(!selected||!name||hc_parse_compatibility_menu_command(argc,argv,&command)||strcmp(command.rom_name,name)){errno=EINVAL;return -1;}
 if(!hc_stock_entry_command_supported(&command)||
    (command.manager.present&((1u<<HC_VIDEO)|(1u<<HC_FRAME)))){errno=ENOTSUP;return -1;}
 if(prepare_selected_session(c,profiles,root,romdir,name,command.game,profile,nonces))return -1;
 *selected=command;return 0;
}
/* The console bootstrap must authenticate tmpfs and exclude other writers.
 * Retain a partially prepared config in Context so its caller can retry safe
 * cleanup after a startup failure; the nonce is unique within this sequence. */
static int prepare_candidate_config(Context *c,int temporary_dir,HCNonceSequence *nonces,HCDirectPlayerConfig *config){
 uint8_t nonce[16];
 if(!c||!nonces||!config||c->player_config||config->started||!c->session.ready||!c->session.active||
    hc_direct_save_binding_recheck(&c->session.binding)){errno=EINVAL;return -1;}
 if(hc_nonce_sequence_next(nonces,nonce))return -1;
 c->player_config=config;
 int result=hc_direct_player_config_prepare(config,temporary_dir,c->session.profile,nonce),saved=errno;
 memset(nonce,0,sizeof nonce);
 if(result&&!config->started)c->player_config=NULL;
 errno=saved;return result;
}
/* Keep the session and its private profile when the save was uncertain. A
 * future console recovery path must decide how to preserve that evidence.
 * A failed power-input poll also needs external recovery: retrying this helper
 * cannot reset a failed input stream. */
static int complete_session(Context *c,int outcome){
 if(!c||(outcome!=1&&outcome!=2)||!c->session.monitor.finalized){errno=EINVAL;return -1;}
 if(c->session.monitor.save_result<0||c->session.publication_close_errno){
  errno=c->session.monitor.save_errno?c->session.monitor.save_errno:EIO;return -1;
 }
 if(c->player_config&&c->player_config->started&&hc_direct_player_config_close(c->player_config))return -1;
 if(c->session.pending.ready&&hc_direct_session_clear_pending(&c->session))return -1;
 if(c->session.started&&hc_direct_session_close(&c->session))return -1;
 if(outcome==2&&c->session.menu_requested){int result=hc_direct_session_return_to_menu(&c->session);if(result<0)return -1;if(!result)return 2;}
 if(!c->session.power_requested){errno=EALREADY;return -1;}
 return hc_direct_session_poweroff(&c->session)?-1:1;
}
/* Keep the original terminal outcome until cleanup and handoff succeed. The
 * caller may retry close failures; an uncertain save still requires recovery. */
static int resume_candidate_completion(Context *c){
 if(!c||(c->terminal_outcome!=1&&c->terminal_outcome!=2)){errno=EINVAL;return -1;}
 int result=complete_session(c,c->terminal_outcome);if(result>0)c->terminal_outcome=0;return result;
}
/* Construct arguments from the held session. The caller must also bind the
 * pinned frontend configuration to the session's private save directory;
 * arguments alone neither establish that binding nor authorize a launch. */
static int candidate_player_args(Context *c,HCCandidatePlayerArgs *a){
 if(!c||!a||!c->player_config||c->player_config->profile!=c->session.profile||
    hc_direct_player_config_recheck(c->player_config)||!c->session.ready||!c->session.active||c->session.profile<3||
    hc_direct_save_binding_recheck(&c->session.binding)){errno=EINVAL;return -1;}
 struct stat profile;int flags=fcntl(c->session.profile,F_GETFD);
 if(flags<0||!(flags&FD_CLOEXEC)||fstat(c->session.profile,&profile)||!S_ISDIR(profile.st_mode)||
    profile.st_uid!=geteuid()||(profile.st_mode&0077)){errno=EACCES;return -1;}
 return hc_direct_player_session_args(c->session.binding.rom_fd,c->session.profile,c->player_config->fd,c->session.binding.sram_name,a);
}
/* A terminal monitor result is not a completed menu or power handoff. Keep
 * the session and power input alive through save inspection and cleanup. */
static void capture_stopped_candidate(int status,void *opaque){
 Context *c=opaque;
 if(c&&c->session.ready&&c->session.active&&!c->session.stepping&&!c->session.monitor.finalized)
  (void)hc_direct_save_monitor_capture_reaped(&c->session.monitor,status);
}
static int run_candidate_game(Context *c,const char *program,char *const args[],int pidfd,
                              int (*watch)(pid_t,void *),void *opaque,pid_t *unreaped){
 if(!unreaped){errno=EINVAL;return -1;}*unreaped=0;
 if(!c||!c->power||!c->session.ready||!c->session.active||c->terminal_outcome){errno=EINVAL;return -1;}
 if(hc_direct_save_binding_recheck(&c->session.binding))return -1;
 int result;
 if(c->player_config){
  if(c->player_config->profile!=c->session.profile||hc_direct_player_config_recheck(c->player_config))return -1;
  result=hc_ram_trial_owner_with_monitor_locked_config_capture(c->power,program,args,pidfd,watch,opaque,unreaped,
          c->session.binding.dirs[4],c->session.save_lock,c->session.binding.rom_fd,c->session.profile,c->player_config->fd,capture_stopped_candidate,c,&c->capture_eligible);
 }else result=hc_ram_trial_owner_with_monitor_locked_rom_capture(c->power,program,args,pidfd,watch,opaque,unreaped,
                                                   c->session.binding.dirs[4],c->session.save_lock,c->session.binding.rom_fd,c->session.profile,capture_stopped_candidate,c,&c->capture_eligible);
 if(result>0){
  c->terminal_outcome=result;result=resume_candidate_completion(c);
  /* A partially closed session can safely retry once; a failed power
   * callback is retryable only under its documented no-power-issued rule.
   * Never retry an uncertain publication or an ambiguous menu callback. */
  if(result<0&&c->session.monitor.save_result>=0&&!c->session.publication_close_errno&&
     ((c->session.started&&!c->session.ready)||(!c->session.started&&c->session.power_requested)))
   result=resume_candidate_completion(c);
 }
 return result;
}
#endif
static int safe_directory(const char *path){
 int fd=open(path,O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW);struct stat s;
 if(fd<0)return -1;
 if(fstat(fd,&s)||!S_ISDIR(s.st_mode)||s.st_uid!=0||(s.st_mode&0022)){int e=errno?errno:EPERM;close(fd);errno=e;return -1;}
 return fd;
}
#ifdef HC_RAM_PROCFD_TRIAL
/* Diagnostic only: a reaped child is not necessarily a clean exit. */
static void ram_fd_trial_child_status(int status){
 int saved=errno,d=-1,fd=-1,n;char line[32];
 if(WIFEXITED(status))n=snprintf(line,sizeof line,"EXIT=%d\n",WEXITSTATUS(status));
 else if(WIFSIGNALED(status))n=snprintf(line,sizeof line,"SIGNAL=%d\n",WTERMSIG(status));
 else goto out;
 if(n<=0||(size_t)n>=sizeof line)goto out;
 d=safe_directory("/run/swifthakchi");if(d<0)goto out;
 fd=openat(d,"trial-child-status",O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0600);
 if(fd>=0&&!fchmod(fd,0600))(void)write(fd,line,(size_t)n);
out:
 if(fd>=0)(void)close(fd);if(d>=0)(void)close(d);errno=saved;
}
/* This variant can only use the reviewed ROM in /run and an existing private
 * profile beneath /tmp. The caller also verifies both are RAM-backed. */
/* A fixed inherited descriptor gives repeat launches the same private save
 * basename. It must be free; never overwrite a manager-owned descriptor. */
enum { HC_RAM_TRIAL_CONTENT_FD=200 };
typedef struct {int tmp,game,profile,compat,lock,player_rom,phase;HCVerifiedLaunch rom;HCDirectPlayerConfig config;HCCandidatePlayerArgs args;} HCRAMFDTrial;
#define HC_RAM_FD_TRIAL_INITIALIZER {.tmp=-1,.game=-1,.profile=-1,.compat=-1,.lock=-1,.player_rom=-1,.rom=HC_VERIFIED_LAUNCH_INITIALIZER,.config=HC_DIRECT_PLAYER_CONFIG_INITIALIZER}
/* A best-effort breadcrumb survives a hang. It never changes launch results,
 * contains only stage numbers, and does not replace a prior trial's record. */
static void ram_fd_progress(int phase){
 static int available=-1,next=1;static dev_t device;static ino_t inode;
 int saved=errno,fd=-1,d=-1;struct stat st;
 if(phase!=next||phase<1||phase>12)goto out;
 if(available==0)goto finished;
 d=safe_directory("/run/swifthakchi");if(d<0)goto disabled;
 fd=openat(d,"trial-fd-progress",O_WRONLY|O_NOFOLLOW|O_CLOEXEC|
           (available<0?(O_CREAT|O_EXCL):O_APPEND),0600);
 if(fd<0)goto disabled;
 if((available<0&&fchmod(fd,0600))||fstat(fd,&st)||!S_ISREG(st.st_mode)||
    st.st_uid!=0||st.st_nlink!=1||(st.st_mode&0777)!=0600||
    (available>0&&(st.st_dev!=device||st.st_ino!=inode)))goto disabled;
 if(available<0){device=st.st_dev;inode=st.st_ino;available=1;}
 {char line[16];int n=snprintf(line,sizeof line,"PHASE=%d\n",phase);ssize_t written;
  do{written=write(fd,line,(size_t)n);}while(written<0&&errno==EINTR);
  if(written!=n)goto disabled;}
 goto finished;
disabled: available=0;
finished:
 if(fd>=0)(void)close(fd);if(d>=0)(void)close(d);
 next++;
out: errno=saved;
}
static void ram_fd_set_phase(HCRAMFDTrial *s,int phase){s->phase=phase;ram_fd_progress(phase);}
static int ram_fd_close_owned(int *slot){
 if(*slot<0)return 0;int fd=*slot;*slot=-1;if(!close(fd))return 0;
 int saved=errno;errno=0;if(fcntl(fd,F_GETFD)!=-1||errno!=EBADF)*slot=fd;
 errno=saved?saved:EIO;return -1;
}
static int ram_fd_trial_close(HCRAMFDTrial *s){
 if(!s){errno=EINVAL;return -1;}
 if(s->config.started&&hc_direct_player_config_close(&s->config))return -1;
 if(ram_fd_close_owned(&s->player_rom))return -1;
 if(s->rom.ready&&hc_verified_launch_close(&s->rom))return -1;
 if(ram_fd_close_owned(&s->lock)||ram_fd_close_owned(&s->compat)||
    ram_fd_close_owned(&s->profile)||ram_fd_close_owned(&s->game)||ram_fd_close_owned(&s->tmp))return -1;
 return 0;
}
static int ram_fd_trial_prepare(HCRAMFDTrial *s){
 char component[80],save[32];uint8_t nonce[16]={0};struct stat tmp,game,profile,named,verified,duplicate;
 const char *path=getenv("XDG_CACHE_HOME"),*hash=getenv("HC_TRIAL_ROM_SHA256");
 if(!s||!hash||strnlen(hash,65)!=64||hc_direct_trial_profile_component(path,component,sizeof component)){errno=EINVAL;return -1;}
 /* The checked UUID identifies this one disposable trial. It is used only
  * for an exclusive temporary filename, never to authenticate a session. */
 const char *uuid=component+strlen("swifthakchi-hakchi-game-");size_t j=0;int high=-1;
 for(size_t i=0;i<36;i++){char ch=uuid[i];if(ch=='-')continue;
  int digit=ch>='0'&&ch<='9'?ch-'0':ch>='a'&&ch<='f'?ch-'a'+10:ch-'A'+10;
  if(high<0)high=digit;else{if(j>=sizeof nonce){errno=EINVAL;return -1;}nonce[j++]=(uint8_t)((high<<4)|digit);high=-1;}}
 if(j!=sizeof nonce||high>=0){errno=EINVAL;return -1;}
 ram_fd_set_phase(s,1);
 s->tmp=open("/tmp",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
 if(s->tmp<0||fstat(s->tmp,&tmp)||!S_ISDIR(tmp.st_mode)||tmp.st_uid!=0)return -1;
 ram_fd_set_phase(s,2);
 s->game=openat(s->tmp,component,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
 if(s->game<0||fstat(s->game,&game)||fstatat(s->tmp,component,&named,AT_SYMLINK_NOFOLLOW)||
    !S_ISDIR(game.st_mode)||game.st_uid!=0||(game.st_mode&0077)||game.st_dev!=tmp.st_dev||game.st_dev!=named.st_dev||game.st_ino!=named.st_ino){errno=EACCES;return -1;}
 ram_fd_set_phase(s,3);s->profile=openat(s->game,"profile",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
 if(s->profile<0||fstat(s->profile,&profile)||fstatat(s->game,"profile",&named,AT_SYMLINK_NOFOLLOW)||
    !S_ISDIR(profile.st_mode)||profile.st_uid!=0||(profile.st_mode&0077)||profile.st_dev!=tmp.st_dev||profile.st_dev!=named.st_dev||profile.st_ino!=named.st_ino){errno=EACCES;return -1;}
 ram_fd_set_phase(s,4);s->compat=safe_directory("/run/swifthakchi/compat");if(s->compat<0)return -1;
 ram_fd_set_phase(s,5);
 s->lock=hc_ram_lock_acquire(s->compat);
 if(s->lock<0)return -1;
 ram_fd_set_phase(s,6);if(hc_verified_rom_open(&s->rom,s->compat,"alien3.smc",0,hash))return -1;
 ram_fd_set_phase(s,7);s->player_rom=fcntl(s->rom.rom_fd,F_DUPFD_CLOEXEC,HC_RAM_TRIAL_CONTENT_FD);
 if(s->player_rom<0)return -1;
 if(s->player_rom!=HC_RAM_TRIAL_CONTENT_FD){errno=EBUSY;return -1;}
 if(fstat(s->rom.rom_fd,&verified)||fstat(s->player_rom,&duplicate))return -1;
 if(verified.st_dev!=duplicate.st_dev||verified.st_ino!=duplicate.st_ino){errno=EIO;return -1;}
 ram_fd_set_phase(s,8);if(hc_direct_player_config_prepare(&s->config,s->compat,s->profile,nonce))return -1;
 ram_fd_set_phase(s,9);if(hc_verified_launch_recheck(&s->rom)||hc_direct_player_config_recheck(&s->config)||
    snprintf(save,sizeof save,"%d.srm",s->player_rom)<=0||
    hc_direct_player_session_args(s->player_rom,s->profile,s->config.fd,save,&s->args))return -1;
 ram_fd_set_phase(s,10);return 0;
}
static void ram_fd_trial_after_stop(int status,void *opaque){(void)status;(void)opaque;}
/* Best-effort diagnostic, in the already-verified RAM runtime only. Never
 * overwrite an existing record, and never include a save or game contents. */
static void ram_fd_trial_failure(int phase,int error){
 int d=safe_directory("/run/swifthakchi");if(d<0)return;
 int fd=openat(d,"trial-fd-failure",O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);close(d);if(fd<0)return;
 char line[80];int n=snprintf(line,sizeof line,"PHASE=%d ERRNO=%d\n",phase,error>0?error:EIO);
 if(n>0&&(size_t)n<sizeof line)(void)write(fd,line,(size_t)n);(void)close(fd);
}
#endif
static int read_switch(void *unused){
 (void)unused;int fd=open("/sys/devices/knob/power_switch",O_RDONLY|O_CLOEXEC|O_NOFOLLOW);
 if(fd<0)return -1;int state=hc_ram_trial_power_state(fd);close(fd);return state;
}
static int supervise_failure(Context *c){
 note(c,HC_RAM_FAILURE);fputs("trial-menu: stopped; switch OFF or unplug if needed\n",stderr);
 if(hc_ram_failure_watch(c->power,&c->pending,read_switch,poweroff_console,c))for(;;)pause();
 return 0;
}
#ifdef HC_DIRECT_SESSION_MONITOR_CANDIDATE
/* After a timed-out stop, keep owning the session and lock until the actual
 * child has been reaped. ECHILD is uncertain and never authorizes capture. */
static int retain_unreaped_candidate(Context *c,pid_t child){
 if(!c||child<2){errno=EINVAL;return -1;}int status;pid_t r;
 do{r=waitpid(child,&status,0);}while(r<0&&errno==EINTR);
 if(r!=child){if(r>=0)errno=ECHILD;return -1;}
 if(!c->capture_eligible){errno=EPERM;return 1;}
 capture_stopped_candidate(status,c);
 if(!c->session.monitor.finalized||c->session.monitor.save_result<0||c->session.publication_close_errno){
  errno=c->session.publication_close_errno?c->session.publication_close_errno:
        c->session.monitor.save_errno?c->session.monitor.save_errno:EIO;
  return 1;
 }
 return 0;
}
#else
static void retain_unreaped(pid_t child){
 if(child<2)return;int status;pid_t r;do{r=waitpid(child,&status,0);}while(r<0&&errno==EINTR);
 if(r!=child && !(r<0&&errno==ECHILD))for(;;)pause();
}
#endif
#ifdef HC_DIRECT_MODULE_OWNER
#include "direct-module-main.inc"
#else
int main(int argc,char **argv){
 int waitfd,startfd,finishfd;
 int invalid=getuid()!=0||geteuid()!=0||hc_ram_menu_transition_args(argc,(const char *const *)argv,&waitfd,&startfd,&finishfd);
 int signal_failed=invalid ? 0 : hc_ram_menu_term_install();
 Context context={.tracefd=-1}; HCStockOpenedPower power=HC_STOCK_OPENED_POWER_INITIALIZER;
 int runtime=safe_directory("/run/swifthakchi");if(runtime<0){perror("trial-menu: runtime");return 1;}
 context.tracefd=openat(runtime,"trial-owner-lifecycle",O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0600);
 if(context.tracefd<0){close(runtime);perror("trial-menu: lifecycle");return 1;}
 note(&context,HC_RAM_OWNER_START);
 if(invalid){note(&context,HC_RAM_ARGUMENTS_FAILED);close(context.tracefd);close(runtime);return 1;}
 if(signal_failed){note(&context,HC_RAM_TERM_SETUP_FAILED);close(context.tracefd);close(runtime);return 1;}
 int dir=safe_directory("/dev/input");if(dir<0){perror("trial-menu: input directory");return supervise_failure(&context);}
 if(hc_stock_power_open_named(&power,dir,0,"sunxi-knob",116,0)){close(dir);perror("trial-menu: power input");return supervise_failure(&context);}context.power=&power.input;note(&context,HC_RAM_POWER_READY);
 close(dir);
 int state=read_switch(0);if(state<0){perror("trial-menu: switch");return supervise_failure(&context);}if(!state)return poweroff_console(&context);
 note(&context,HC_RAM_WAIT_BEGIN);
 if(hc_transition_init(&context.transition,waitfd,startfd,finishfd)||hc_transition_before_first_frame(&context.transition)){
  fputs("trial-menu: manager transition unavailable\n",stderr);return supervise_failure(&context);
 }
 note(&context,HC_RAM_WAIT_DONE);
 int queued=hc_stock_power_poll(&power.input);if(queued<0){perror("trial-menu: power check");return supervise_failure(&context);}
 if(queued>0 || power.input.triggered)return poweroff_console(&context);
 /* If the manager requested RESET before game startup, complete the handoff
  * without starting an emulator that no longer has an active game session. */
 if(hc_ram_menu_term_requested()){
  note(&context,HC_RAM_SIGNAL_RECEIVED);
  if(begin_reset(&context)||hc_transition_finish_exit(&context.transition))return supervise_failure(&context);
  note(&context,HC_RAM_TRANSITION_FINISH);
  note(&context,HC_RAM_OWNER_RETURN);return 0;
 }
 int pidfd=openat(runtime,"trial-emulator.pid",O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0600);close(runtime);
 if(pidfd<0){perror("trial-menu: pid");return supervise_failure(&context);}
#if !defined(HC_RAM_PROCFD_TRIAL) && (!defined(HC_OWNER_LOCK_INHERIT) || !defined(HC_DIRECT_SESSION_MONITOR_CANDIDATE))
 char *gameargs[]={"retroarch","-c","/run/swifthakchi/compat/retroarch.cfg","-f","-L","/run/swifthakchi/compat/snes9x2010_libretro.so","/run/swifthakchi/compat/alien3.smc",NULL};
#endif
 pid_t game=0;
#if defined(HC_RAM_PROCFD_TRIAL)
 HCRAMFDTrial trial=HC_RAM_FD_TRIAL_INITIALIZER;int eligible=0;
 if(ram_fd_trial_prepare(&trial)){
  int saved=errno,phase=trial.phase;if(ram_fd_trial_close(&trial)){saved=errno;phase=13;}
  ram_fd_trial_failure(phase,saved);close(pidfd);errno=saved;return supervise_failure(&context);
 }
 ram_fd_progress(11);
 int result=hc_ram_trial_owner_with_monitor_locked_config_capture(&power.input,"/run/swifthakchi/compat/retroarch",trial.args.argv,pidfd,monitor,&context,&game,
                                      trial.compat,trial.lock,trial.player_rom,trial.profile,trial.config.fd,ram_fd_trial_after_stop,NULL,&eligible);
 ram_fd_progress(12);
 int trial_failure_phase=result<0?(eligible?12:11):0,trial_failure_errno=errno;
#elif defined(HC_OWNER_LOCK_INHERIT) && defined(HC_DIRECT_SESSION_MONITOR_CANDIDATE)
 HCCandidatePlayerArgs selected_args={0};
 if(candidate_player_args(&context,&selected_args)){close(pidfd);return supervise_failure(&context);}
 int result=run_candidate_game(&context,"/run/swifthakchi/compat/retroarch",selected_args.argv,pidfd,monitor,&context,&game);
#else
 int result=hc_ram_trial_owner_with_monitor(&power.input,"/run/swifthakchi/compat/retroarch",gameargs,pidfd,monitor,&context,&game);
#endif
#ifdef HC_DIRECT_SESSION_MONITOR_CANDIDATE
 int failure_error=errno;
#endif
 if(result==-2){fputs("trial-menu: waiting for game; unplug if stuck\n",stderr);
#ifdef HC_DIRECT_SESSION_MONITOR_CANDIDATE
  int late=retain_unreaped_candidate(&context,game);
  if(late<0)for(;;)pause();
  if(late>0)fputs("trial-menu: save could not be confirmed; profile retained\n",stderr);
#else
  retain_unreaped(game);
#endif
 }
#ifdef HC_DIRECT_SESSION_MONITOR_CANDIDATE
 errno=failure_error;
#endif
#ifdef HC_RAM_PROCFD_TRIAL
 {int saved=errno;if(ram_fd_trial_close(&trial)){saved=errno;trial_failure_phase=13;trial_failure_errno=saved;result=-1;}
  if(trial_failure_phase)ram_fd_trial_failure(trial_failure_phase,trial_failure_errno);errno=saved;}
#endif
 if(result<0){perror("trial-menu: game or transition");close(pidfd);return supervise_failure(&context);}
 close(pidfd);hc_stock_power_close_named(&power);
 if(result==2 && context.transition.phase==HC_COMPLETE)note(&context,HC_RAM_OWNER_RETURN);
 /* Returning ends this launcher; the original manager remains the menu owner. */
 return result==2 && context.transition.phase==HC_COMPLETE ? 0 : 1;
}
#endif
