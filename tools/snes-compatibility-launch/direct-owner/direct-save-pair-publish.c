#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-pair-publish.h"
#include "direct-save-pair.h"
#include "direct-save-commit.h"
#include "direct-save-bound.h"
#include "direct-pending-session.h"
#include "autosave_publish.h"
#include "owned_directory.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#if defined(HC_DIRECT_PAIR_PUBLISH_TESTING) && defined(__arm__)
#error "Pair publisher fault injection is host-only"
#endif
#ifdef HC_DIRECT_PAIR_PUBLISH_TESTING
extern int hc_direct_pair_test_evidence(int,uid_t,const void *,size_t);
extern int hc_direct_pair_test_close(int);
extern void hc_direct_pair_test_after_evidence_open(int);
extern void hc_direct_pair_test_after_prepare_open(int,int);
extern int hc_direct_pair_test_marker_write(int,uid_t,const void *,size_t);
extern int hc_direct_pair_test_marker_sync(int);
#define write_evidence hc_direct_pair_test_evidence
#define close_descriptor hc_direct_pair_test_close
#define write_marker hc_direct_pair_test_marker_write
#define sync_marker hc_direct_pair_test_marker_sync
#else
#define write_evidence hc_write_checkpoint_file
#define close_descriptor close
#define write_marker hc_write_checkpoint_file
#define sync_marker fsync
#endif
#if defined(__APPLE__)
#define HC_MTIME(x) ((x).st_mtimespec)
#define HC_CTIME(x) ((x).st_ctimespec)
#else
#define HC_MTIME(x) ((x).st_mtim)
#define HC_CTIME(x) ((x).st_ctim)
#endif
static int same_file(const struct stat *a,const struct stat *b){
 return S_ISREG(a->st_mode)&&S_ISREG(b->st_mode)&&a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_mode==b->st_mode&&a->st_uid==b->st_uid&&
  a->st_nlink==b->st_nlink&&a->st_size==b->st_size&&HC_MTIME(*a).tv_sec==HC_MTIME(*b).tv_sec&&HC_MTIME(*a).tv_nsec==HC_MTIME(*b).tv_nsec&&
  HC_CTIME(*a).tv_sec==HC_CTIME(*b).tv_sec&&HC_CTIME(*a).tv_nsec==HC_CTIME(*b).tv_nsec;
}
static int close_owned(int *slot){if(*slot<0)return 0;int fd=*slot;*slot=-1;if(!close_descriptor(fd))return 0;int e=errno;errno=0;if(fcntl(fd,F_GETFD)!=-1||errno!=EBADF)*slot=fd;errno=e?e:EIO;return -1;}
int hc_direct_pair_publish_close(HCDirectPairPublish *state){
 if(!state){errno=EINVAL;return -1;}
 if(close_owned(&state->old_save))return -1;
 if(close_owned(&state->marker))return -1;
 if(close_owned(&state->evidence))return -1;
 if(hc_direct_save_load_pair_close(&state->check))return -1;
 if(close_owned(&state->preparing_temp)||close_owned(&state->preparing_workspace))return -1;
 if(state->target.ready&&hc_autosave_target_close(&state->target))return -1;
 if(close_owned(&state->rtc)||close_owned(&state->sram))return -1;
 return 0;
}
static int read_region(int profile,const char *name,uid_t owner,int allow_empty,int *fd,unsigned char **bytes,size_t *length,struct stat *snapshot){
 struct stat named,held,after;
 if(fstatat(profile,name,&named,AT_SYMLINK_NOFOLLOW)){if(errno==ENOENT)return 1;return -1;}
 if(!S_ISREG(named.st_mode)||named.st_uid!=owner||(named.st_mode&0077)||named.st_nlink!=1||named.st_size<0||(!allow_empty&&!named.st_size)||named.st_size>HC_DIRECT_PAIR_REGION_MAX){errno=EACCES;return -1;}
 *fd=openat(profile,name,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);if(*fd<0)return -1;
 if(fstat(*fd,&held)||!same_file(&named,&held)){errno=EIO;return -1;}
 *length=(size_t)held.st_size;if(!*length){*snapshot=held;return 2;}*bytes=malloc(*length);if(!*bytes)return -1;
 for(size_t pos=0;pos<*length;){ssize_t n=pread(*fd,*bytes+pos,*length-pos,(off_t)pos);if(n<0&&errno==EINTR)continue;if(n<=0){errno=EIO;return -1;}pos+=(size_t)n;}
 if(fstat(*fd,&after)||!same_file(&held,&after)||fstatat(profile,name,&named,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&named)){errno=EIO;return -1;}
 *snapshot=held;return 0;
}
static int region_unchanged(int profile,const char *name,int fd,const struct stat *snapshot){
 struct stat held,named;
 if(fd<0){if(!fstatat(profile,name,&named,AT_SYMLINK_NOFOLLOW)||errno!=ENOENT){errno=EIO;return -1;}return 0;}
 if(fstat(fd,&held)||!same_file(snapshot,&held)||fstatat(profile,name,&named,AT_SYMLINK_NOFOLLOW)||!same_file(snapshot,&named)){errno=EIO;return -1;}return 0;
}
/* Retain descriptors immediately, including if later validation or sync
 * fails. The caller keeps exclusive control of the complete path hierarchy. */
static int prepare_target(HCDirectPairPublish *state,HCDirectSaveBinding *binding,const char *identity){
 struct stat parent,named,held,temp;int root=binding->dirs[4];
 if(hc_direct_save_binding_recheck(binding)||fstat(root,&parent)||!S_ISDIR(parent.st_mode)||parent.st_uid!=binding->owner||(parent.st_mode&0777)!=0700){errno=EACCES;return -1;}
 if(mkdirat(root,state->workspace,0700)||fstatat(root,state->workspace,&named,AT_SYMLINK_NOFOLLOW)||!S_ISDIR(named.st_mode)||named.st_uid!=binding->owner||
    (named.st_mode&0777)!=0700||named.st_dev!=parent.st_dev){errno=EACCES;return -1;}
 state->preparing_workspace=openat(root,state->workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(state->preparing_workspace<0)return -1;
#ifdef HC_DIRECT_PAIR_PUBLISH_TESTING
 hc_direct_pair_test_after_prepare_open(state->preparing_workspace,1);
#endif
 if(fstat(state->preparing_workspace,&held)||!S_ISDIR(held.st_mode)||held.st_uid!=binding->owner||(held.st_mode&0777)!=0700||
    held.st_dev!=named.st_dev||held.st_ino!=named.st_ino||fsync(root)){errno=EIO;return -1;}
 state->preparing_temp=openat(state->preparing_workspace,"save.tmp",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(state->preparing_temp<0)return -1;
#ifdef HC_DIRECT_PAIR_PUBLISH_TESTING
 hc_direct_pair_test_after_prepare_open(state->preparing_temp,2);
#endif
 if(fstat(state->preparing_temp,&temp)||fstatat(state->preparing_workspace,"save.tmp",&named,AT_SYMLINK_NOFOLLOW)||
    !S_ISREG(temp.st_mode)||temp.st_uid!=binding->owner||(temp.st_mode&0777)!=0600||temp.st_nlink!=1||temp.st_size!=0||temp.st_dev!=parent.st_dev||
    !same_file(&temp,&named)||fsync(state->preparing_workspace)||hc_direct_save_binding_recheck(binding)||
    fstatat(root,state->workspace,&named,AT_SYMLINK_NOFOLLOW)||!S_ISDIR(named.st_mode)||named.st_dev!=held.st_dev||named.st_ino!=held.st_ino){errno=EIO;return -1;}
 HCAutosaveTarget target=HC_AUTOSAVE_TARGET_INITIALIZER;target.parent=root;target.workspace=state->preparing_workspace;target.temporary=state->preparing_temp;
 target.owner=binding->owner;target.ready=1;target.owns_fds=1;memcpy(target.identity,identity,strlen(identity)+1);
 memcpy(target.destination,"battery.bundle",15);memcpy(target.temp_name,"save.tmp",9);memcpy(target.workspace_name,state->workspace,44);
 state->target=target;state->preparing_workspace=-1;state->preparing_temp=-1;return 0;
}
static int pair_store(HCDirectPairPublish *state,HCDirectSaveBinding *binding,int profile,unsigned required,const uint8_t nonce[16],int status,int uncertain,HCDirectPendingSession *pending){
 struct stat dir,after,sram_snapshot,rtc_snapshot;unsigned char *sram=NULL,*rtc=NULL,*bundle=NULL;size_t sn=0,rn=0,length=0;int result=-1,saved=0,any=0;
 if(!state||state->target.ready||state->sram!=-1||state->rtc!=-1||state->evidence!=-1||state->marker!=-1||state->old_save!=-1||state->preparing_workspace!=-1||state->preparing_temp!=-1||state->workspace[0]||!binding||!nonce||required>7||
    (uncertain?(required>3||(!WIFSIGNALED(status)&&(!WIFEXITED(status)||WEXITSTATUS(status)==0))):(!WIFEXITED(status)||WEXITSTATUS(status)!=0))||
    hc_direct_save_binding_recheck(binding)||(pending&&hc_direct_pending_recheck(pending,binding))){errno=EINVAL;return -1;}
 int flags=fcntl(profile,F_GETFD);if(flags<0||!(flags&FD_CLOEXEC)||fstat(profile,&dir)||!S_ISDIR(dir.st_mode)||dir.st_uid!=binding->owner||(dir.st_mode&0077)){errno=EACCES;return -1;}
 for(size_t i=0;i<16;i++)any|=nonce[i];if(!any){errno=EINVAL;return -1;}
 int a=read_region(profile,binding->sram_name,binding->owner,uncertain,&state->sram,&sram,&sn,&sram_snapshot);if(a<0||(!uncertain&&(required&1)&&a))goto out;
 int b=read_region(profile,binding->rtc_name,binding->owner,uncertain,&state->rtc,&rtc,&rn,&rtc_snapshot);if(b<0||(!uncertain&&(required&2)&&b))goto out;
 unsigned observed=(a?0u:1u)|(b?0u:2u);
 unsigned empty=(a==2?1u:0u)|(b==2?2u:0u);
 if(!observed&&!uncertain&&!(required&HC_DIRECT_SKIP_UNCHANGED)&&!pending){result=1;goto out;}
 if(region_unchanged(profile,binding->sram_name,state->sram,&sram_snapshot)||region_unchanged(profile,binding->rtc_name,state->rtc,&rtc_snapshot)||
    fstat(profile,&after)||dir.st_dev!=after.st_dev||dir.st_ino!=after.st_ino||dir.st_mode!=after.st_mode||dir.st_uid!=after.st_uid||hc_direct_save_binding_recheck(binding))goto out;
 if((required&HC_DIRECT_SKIP_UNCHANGED)||pending){int unchanged=0;
  int checked=pending?hc_direct_save_current_unchanged_with_pending(&state->check,binding,sram,sn,rtc,rn,pending,&unchanged):
                      hc_direct_save_current_unchanged(&state->check,binding,sram,sn,rtc,rn,&unchanged);
  if(checked||
     region_unchanged(profile,binding->sram_name,state->sram,&sram_snapshot)||region_unchanged(profile,binding->rtc_name,state->rtc,&rtc_snapshot)||
     hc_direct_save_binding_recheck(binding))goto out;
  if(a&&b){result=1;goto out;}
  if(unchanged&&(required&HC_DIRECT_SKIP_UNCHANGED)){result=2;goto out;}
 }
 if(observed){bundle=malloc(HC_DIRECT_PAIR_MAX);if(!bundle)goto out;
  if(hc_direct_pair_encode(&binding->request,sram,sn,rtc,rn,bundle,HC_DIRECT_PAIR_MAX,&length))goto out;}
 char identity[1024];const char *slash=strrchr(binding->identity,'/');if(!slash){errno=EINVAL;goto out;}
 int n=snprintf(identity,sizeof identity,"%.*s/battery.bundle",(int)(slash-binding->identity),binding->identity);
 if(n<=0||(size_t)n>=sizeof identity){errno=ENAMETOOLONG;goto out;}
 static const char hex[]="0123456789abcdef";memcpy(state->workspace,"checkpoint-",11);
 for(size_t i=0;i<16;i++){state->workspace[11+2*i]=hex[nonce[i]>>4];state->workspace[12+2*i]=hex[nonce[i]&15];}state->workspace[43]=0;
 if(prepare_target(state,binding,identity))goto out;
 if(strcmp(state->workspace,state->target.workspace_name)){errno=EIO;goto out;}
 /* Keep the exact intended snapshot, independently of the temporary file
  * renamed into place. Recovery can compare bytes without inferring intent
  * from a missing temp file or trusting only an unkeyed checksum. */
 const char *evidence_name=uncertain?"uncertain.bundle":"expected.bundle";
 struct stat held,named,work;
 if(observed){state->evidence=openat(state->target.workspace,evidence_name,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(state->evidence<0)goto out;
#ifdef HC_DIRECT_PAIR_PUBLISH_TESTING
 hc_direct_pair_test_after_evidence_open(state->evidence);
#endif
 if(fstat(state->target.workspace,&work)||fstat(state->evidence,&held)||fstatat(state->target.workspace,evidence_name,&named,AT_SYMLINK_NOFOLLOW)||
    !S_ISREG(held.st_mode)||held.st_uid!=binding->owner||(held.st_mode&0777)!=0600||held.st_nlink!=1||held.st_size!=0||held.st_dev!=work.st_dev||!same_file(&held,&named)){errno=EACCES;goto out;}
 if(write_evidence(state->evidence,binding->owner,bundle,length)||fstat(state->evidence,&held)||
    fstatat(state->target.workspace,evidence_name,&named,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&named)||
    fsync(state->target.workspace)||hc_direct_save_binding_recheck(binding)||(pending&&hc_direct_pending_recheck(pending,binding))){errno=EIO;goto out;}}
 if(uncertain){unsigned char meta[HC_DIRECT_UNCERTAIN_BYTES];
  if(hc_direct_uncertain_encode(&binding->request,nonce,required,empty,status,bundle,length,meta))goto out;
  state->marker=openat(state->target.workspace,"uncertain.meta",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
  if(state->marker<0||write_marker(state->marker,binding->owner,meta,sizeof meta)||fstat(state->marker,&held)||
     fstatat(state->target.workspace,"uncertain.meta",&named,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&named)||
     sync_marker(state->target.workspace)||hc_direct_save_binding_recheck(binding)){errno=EIO;goto out;}
  result=0;goto out;}
 if(!state->target.ready||state->target.consumed||strcmp(state->target.identity,identity)){errno=EINVAL;goto out;}
 state->target.consumed=1;
 if(hc_write_checkpoint_file(state->target.temporary,binding->owner,bundle,length))goto out;
 result=hc_autosave_publish_owned(state->target.parent,state->target.destination,state->target.workspace,state->target.temp_name,
                                  state->target.temporary,binding->owner,bundle,length,&state->old_save);
 if(!result){
  unsigned char marker[HC_DIRECT_COMMIT_BYTES];
  /* Only verified publication can produce this marker. If any marker step
   * fails, leave the checkpoint and return an uncertain outcome. */
  if(hc_direct_save_binding_recheck(binding)||(pending&&hc_direct_pending_recheck(pending,binding))||hc_verify_checkpoint_file(state->evidence,binding->owner,bundle,length)||
     fstat(state->evidence,&held)||fstatat(state->target.workspace,"expected.bundle",&named,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&named)||
     hc_direct_commit_encode(&binding->request,nonce,bundle,length,marker)){result=-2;goto out;}
  state->marker=openat(state->target.workspace,"commit.ok",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
  if(state->marker<0||write_marker(state->marker,binding->owner,marker,sizeof marker)||fstat(state->marker,&held)||
     fstatat(state->target.workspace,"commit.ok",&named,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&named)||sync_marker(state->target.workspace)){result=-2;goto out;}
 }
out:
 saved=errno;if(sram){memset(sram,0,sn);free(sram);}if(rtc){memset(rtc,0,rn);free(rtc);}if(bundle){memset(bundle,0,length);free(bundle);}errno=saved?saved:EIO;return result;
}
int hc_direct_pair_publish(HCDirectPairPublish *state,HCDirectSaveBinding *binding,int profile,unsigned required,const uint8_t nonce[16],int status){
 return pair_store(state,binding,profile,required,nonce,status,0,NULL);
}
int hc_direct_pair_publish_with_pending(HCDirectPairPublish *state,HCDirectSaveBinding *binding,int profile,unsigned required,const uint8_t nonce[16],int status,HCDirectPendingSession *pending){
 if(!pending){errno=EINVAL;return -1;}return pair_store(state,binding,profile,required,nonce,status,0,pending);
}
int hc_direct_pair_retain_uncertain(HCDirectPairPublish *state,HCDirectSaveBinding *binding,int profile,unsigned required,const uint8_t nonce[16],int status){
 return pair_store(state,binding,profile,required,nonce,status,1,NULL);
}
