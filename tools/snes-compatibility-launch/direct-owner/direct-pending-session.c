#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-pending-session.h"
#include "owned_directory.h"
#include "mbedtls/sha256.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#if defined(HC_DIRECT_PENDING_TESTING) && defined(__arm__)
#error "Pending-session fault injection is host-only"
#endif
#ifdef HC_DIRECT_PENDING_TESTING
extern int hc_direct_test_pending_sync(int);
extern int hc_direct_test_pending_close(int);
#define sync_directory hc_direct_test_pending_sync
#define close_descriptor hc_direct_test_pending_close
#else
#define sync_directory fsync
#define close_descriptor close
#endif
static int close_owned(int *slot){
 if(*slot<0)return 0;int fd=*slot;*slot=-1;if(!close_descriptor(fd))return 0;
 int saved=errno;errno=0;if(fcntl(fd,F_GETFD)!=-1||errno!=EBADF)*slot=fd;errno=saved?saved:EIO;return -1;
}
int hc_direct_pending_close(HCDirectPendingSession *s){
 if(!s){errno=EINVAL;return -1;}
 if(close_owned(&s->scan)||hc_direct_commit_close(&s->check)||close_owned(&s->record)||close_owned(&s->dir))return -1;
 *s=(HCDirectPendingSession)HC_DIRECT_PENDING_SESSION_INITIALIZER;return 0;
}
static int frame(const HCLaunchRequest *request,const uint8_t nonce[16],unsigned char out[HC_DIRECT_PENDING_BYTES]){
 unsigned any=0;if(!request||!nonce||!out){errno=EINVAL;return -1;}
 for(size_t i=0;i<16;i++)any|=nonce[i];if(!any){errno=EINVAL;return -1;}
 unsigned char bytes[HC_DIRECT_PENDING_BYTES]={0};memcpy(bytes,"HCPEND1\0",8);
 if(hc_launch_request_encode(request,bytes+8))return -1;memcpy(bytes+115,nonce,16);
 if(mbedtls_sha256(bytes,131,bytes+131,0)){errno=EIO;return -1;}memcpy(out,bytes,sizeof bytes);return 0;
}
static int same_dir(const struct stat *a,const struct stat *b){
 return S_ISDIR(a->st_mode)&&S_ISDIR(b->st_mode)&&a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_mode==b->st_mode&&a->st_uid==b->st_uid;
}
static int binding_matches(HCDirectPendingSession *s,HCDirectSaveBinding *binding){
 struct stat parent;unsigned char expected[HC_DIRECT_PENDING_BYTES];
 if(!s||!binding||!s->started||hc_direct_save_binding_recheck(binding)||fstat(binding->dirs[4],&parent)||
    !same_dir(&s->parent,&parent)||frame(&binding->request,s->expected+115,expected)||memcmp(expected,s->expected,sizeof expected)){errno=EIO;return -1;}
 return 0;
}
static int check_dir(HCDirectPendingSession *s,HCDirectSaveBinding *binding){
 struct stat held,named;if(!s||!binding||binding_matches(s,binding)||s->dir<0||
    fstat(s->dir,&held)||fstatat(binding->dirs[4],s->name,&named,AT_SYMLINK_NOFOLLOW)||
    !same_dir(&s->directory,&held)||!same_dir(&held,&named)){errno=EIO;return -1;}return 0;
}
static int no_pending(HCDirectPendingSession *s,HCDirectSaveBinding *binding,int root){
 if(s->scan!=-1){errno=EBUSY;return -1;}s->scan=openat(root,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(s->scan<0)return -1;
 DIR *stream=fdopendir(s->scan);if(!stream)return -1;int error=0;unsigned count=0,committed=0;
 for(;;){errno=0;struct dirent *e=readdir(stream);if(!e){error=errno;break;}
  if(++count>4096){error=EOVERFLOW;break;}if(!strncmp(e->d_name,"pending-",8)){error=EBUSY;break;}
  if(!strncmp(e->d_name,"checkpoint",10)){
   if(committed>=255||hc_direct_commit_check(&s->check,binding,e->d_name)){error=EBUSY;break;}
   if(hc_direct_commit_close(&s->check)){error=errno?errno:EIO;break;}committed++;}}
 if(!closedir(stream))s->scan=-1;else{int e=errno?errno:EIO;errno=0;if(fcntl(s->scan,F_GETFD)==-1&&errno==EBADF)s->scan=-1;if(!error)error=e;}
 if(error){errno=error;return -1;}return 0;
}
int hc_direct_pending_begin(HCDirectPendingSession *s,HCDirectSaveBinding *binding,const uint8_t nonce[16]){
 struct stat parent,named,record;unsigned char expected[HC_DIRECT_PENDING_BYTES];static const char hex[]="0123456789abcdef";
 if(!s||s->started||s->dir!=-1||s->record!=-1||s->scan!=-1||s->check.workspace!=-1||s->check.marker!=-1||s->check.expected!=-1||s->check.scan!=-1||!binding||hc_direct_save_binding_recheck(binding)||
    frame(&binding->request,nonce,expected)){errno=EINVAL;return -1;}
 int root=binding->dirs[4];if(fstat(root,&parent)||!S_ISDIR(parent.st_mode)||parent.st_uid!=binding->owner||(parent.st_mode&0777)!=0700){errno=EACCES;return -1;}
 if(no_pending(s,binding,root)||hc_direct_save_binding_recheck(binding))return -1;
 memcpy(s->name,"opening-",8);for(size_t i=0;i<16;i++){s->name[8+2*i]=hex[nonce[i]>>4];s->name[9+2*i]=hex[nonce[i]&15];}s->name[40]=0;
 if(mkdirat(root,s->name,0700))return -1;s->started=1;s->parent=parent;memcpy(s->expected,expected,sizeof expected);
 if(fstatat(root,s->name,&named,AT_SYMLINK_NOFOLLOW)||!S_ISDIR(named.st_mode)||named.st_uid!=binding->owner||
    (named.st_mode&0777)!=0700||named.st_dev!=parent.st_dev){errno=EACCES;return -1;}
 s->dir=openat(root,s->name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(s->dir<0)return -1;
 if(fstat(s->dir,&s->directory)||!same_dir(&named,&s->directory)||sync_directory(root)){errno=EIO;return -1;}
 s->record=openat(s->dir,"session.pending",O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(s->record<0)return -1;
 if(fchmod(s->record,0600)||hc_write_checkpoint_file(s->record,binding->owner,expected,sizeof expected)||
    fstat(s->record,&record)||fstatat(s->dir,"session.pending",&named,AT_SYMLINK_NOFOLLOW)||
    !S_ISREG(record.st_mode)||record.st_uid!=binding->owner||(record.st_mode&0777)!=0600||record.st_nlink!=1||
    record.st_dev!=parent.st_dev||record.st_dev!=named.st_dev||record.st_ino!=named.st_ino||
    sync_directory(s->dir)||check_dir(s,binding)){errno=EIO;return -1;}
 /* Gameplay only starts after the complete, synced record is visible as
  * pending. A crash while building it cannot block a later launch. */
 char pending[sizeof s->name];memcpy(pending,s->name,sizeof pending);memcpy(pending,"pending-",8);
 if(!fstatat(root,pending,&named,AT_SYMLINK_NOFOLLOW)){errno=EEXIST;return -1;}
 if(errno!=ENOENT||renameat(root,s->name,root,pending))return -1;
 memcpy(s->name,pending,sizeof s->name);
 if(sync_directory(root)||check_dir(s,binding))return -1;
 s->ready=1;return 0;
}
static int recheck_record(HCDirectPendingSession *s,HCDirectSaveBinding *binding){
 struct stat held,named;unsigned char bytes[HC_DIRECT_PENDING_BYTES],expected[HC_DIRECT_PENDING_BYTES];
 if(!s||!binding||!s->ready||s->file_removed||s->dir_removed||s->record<0||check_dir(s,binding)||
    frame(&binding->request,s->expected+115,expected)||memcmp(expected,s->expected,sizeof expected)||
    fstat(s->record,&held)||fstatat(s->dir,"session.pending",&named,AT_SYMLINK_NOFOLLOW)||
    !S_ISREG(held.st_mode)||held.st_uid!=binding->owner||(held.st_mode&0777)!=0600||held.st_nlink!=1||
    held.st_size!=HC_DIRECT_PENDING_BYTES||held.st_dev!=s->directory.st_dev||held.st_dev!=named.st_dev||held.st_ino!=named.st_ino||
    pread(s->record,bytes,sizeof bytes,0)!=sizeof bytes||memcmp(bytes,expected,sizeof bytes)){errno=EIO;return -1;}
 return 0;
}
int hc_direct_pending_recheck(HCDirectPendingSession *s,HCDirectSaveBinding *binding){
 if(!s||strncmp(s->name,"pending-",8)){errno=EINVAL;return -1;}
 return recheck_record(s,binding);
}
static int only_record(HCDirectPendingSession *s,int present){
 if(s->scan!=-1){errno=EBUSY;return -1;}s->scan=openat(s->dir,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(s->scan<0)return -1;
 DIR *stream=fdopendir(s->scan);if(!stream)return -1;int error=0,seen=0;
 for(;;){errno=0;struct dirent *e=readdir(stream);if(!e){error=errno;break;}
  if(!strcmp(e->d_name,".")||!strcmp(e->d_name,".."))continue;
  if(!present||strcmp(e->d_name,"session.pending")||seen++){error=EBUSY;break;}}
 if(present&&!seen&&!error)error=EIO;
 if(!closedir(stream))s->scan=-1;else{int e=errno?errno:EIO;errno=0;if(fcntl(s->scan,F_GETFD)==-1&&errno==EBADF)s->scan=-1;if(!error)error=e;}
 if(error){errno=error;return -1;}return 0;
}
int hc_direct_pending_clear(HCDirectPendingSession *s,HCDirectSaveBinding *binding){
 struct stat named;if(!s||!binding||!s->ready||s->scan!=-1||binding_matches(s,binding)){errno=EINVAL;return -1;}
 int root=binding->dirs[4];
 /* Retire the intact record before deleting anything. A later launch sees
  * either the original blocking record or the completed cleanup. Syncing
  * the rename first prevents an empty pending directory after a reboot. */
 if(!strncmp(s->name,"pending-",8)){
  char cleared[sizeof s->name];memcpy(cleared,s->name,sizeof cleared);memcpy(cleared,"cleared-",8);
  if(hc_direct_pending_recheck(s,binding)||only_record(s,1)||check_dir(s,binding))return -1;
  if(!fstatat(root,cleared,&named,AT_SYMLINK_NOFOLLOW)){errno=EEXIST;return -1;}
  if(errno!=ENOENT||renameat(root,s->name,root,cleared))return -1;
  memcpy(s->name,cleared,sizeof s->name);
 }
 if(strncmp(s->name,"cleared-",8)){errno=EINVAL;return -1;}
 if(!s->file_removed){if(check_dir(s,binding)||sync_directory(root)||recheck_record(s,binding)||only_record(s,1))return -1;
  if(unlinkat(s->dir,"session.pending",0))return -1;s->file_removed=1;}
 if(!s->dir_removed){
  if(check_dir(s,binding)||only_record(s,0)||sync_directory(s->dir))return -1;
  if(unlinkat(root,s->name,AT_REMOVEDIR))return -1;s->dir_removed=1;
 }
 if(!fstatat(root,s->name,&named,AT_SYMLINK_NOFOLLOW)||errno!=ENOENT||sync_directory(root)||binding_matches(s,binding)){errno=EIO;return -1;}
 s->ready=0;return 0;
}
