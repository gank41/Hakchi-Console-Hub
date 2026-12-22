#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-bound.h"
#include "direct-save-pair.h"
#include "direct-save-commit.h"
#include "direct-pending-session.h"
#include "owned_directory.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(HC_DIRECT_BOUND_TESTING) && defined(__arm__)
#error "Bound loader fault injection is host-only"
#endif
#ifdef HC_DIRECT_BOUND_TESTING
extern int hc_direct_bound_test_write(int,uid_t,const void *,size_t);
#define write_checkpoint hc_direct_bound_test_write
#else
#define write_checkpoint hc_write_checkpoint_file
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
/* Keep the descriptor in the pair if fdopendir/closedir fails. Caller owns
 * it until pair cleanup, and excludes concurrent descriptor-table reuse. */
static int scan(HCDirectSaveLoadPair *pair,HCDirectSaveBinding *binding,int parent,int expect_empty,unsigned *committed,
                const unsigned char *bytes,size_t length,int *matches,HCDirectPendingSession *pending){
 HCDirectSaveLoad *state=&pair->sram;
 if(state->scan!=-1){errno=EINVAL;return -1;}
 state->scan=openat(parent,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(state->scan<0)return -1;
 DIR *d=fdopendir(state->scan);if(!d)return -1;
 int result=0,saved=0,saw_pending=0;size_t seen=0;
 for(;;){errno=0;struct dirent *entry=readdir(d);if(!entry){if(errno){result=-1;saved=errno;}break;}
  if(++seen>4096){result=-1;saved=EOVERFLOW;break;}
  if(!strcmp(entry->d_name,".")||!strcmp(entry->d_name,".."))continue;
  if(expect_empty){result=-1;saved=EEXIST;break;}
  /* A prior session may have stopped before it could create a checkpoint. */
  if(!strncmp(entry->d_name,"pending-",8)){
   if(!pending||!binding||saw_pending||strcmp(entry->d_name,pending->name)||hc_direct_pending_recheck(pending,binding)){result=-1;saved=EBUSY;break;}
   saw_pending=1;continue;}
  if(!strncmp(entry->d_name,"checkpoint",10)){
   /* Leave room for the next session's checkpoint in the bounded recovery
    * inventory. No retained evidence is automatically deleted. */
   if(!binding||!committed||*committed>=255||hc_direct_commit_check(&pair->commit,binding,entry->d_name)){result=-1;saved=EBUSY;break;}
   if(bytes&&hc_direct_commit_matches(&pair->commit,bytes,length,matches)){result=-1;saved=errno?errno:EIO;break;}
   if(hc_direct_commit_close(&pair->commit)){result=-1;saved=errno?errno:EIO;break;}(*committed)++;
  }}
 if(!result&&pending&&!saw_pending){result=-1;saved=EBUSY;}
 if(!closedir(d))state->scan=-1;
 else{int e=errno?errno:EIO;errno=0;if(fcntl(state->scan,F_GETFD)==-1&&errno==EBADF)state->scan=-1;if(!result){result=-1;saved=e;}}
 if(result)errno=saved?saved:EIO;return result;
}
static int safe_directory(int fd,uid_t owner,struct stat *out){int flags=fcntl(fd,F_GETFD);return flags>=0&&(flags&FD_CLOEXEC)&&!fstat(fd,out)&&S_ISDIR(out->st_mode)&&out->st_uid==owner&&!(out->st_mode&0077);}
static int current_unchanged(HCDirectSaveLoadPair *pair,HCDirectSaveBinding *binding,const void *sram,size_t sn,const void *rtc,size_t rn,HCDirectPendingSession *pending,int *unchanged){
 struct stat parent,named,held,after;unsigned char *bytes=NULL;size_t size=0,pos=0;unsigned committed=0,again=0;int matches=0,result=-1,saved=0,value=0;
 if(!pair||!binding||!unchanged||(sn&&!sram)||(rn&&!rtc)||sn>HC_DIRECT_PAIR_REGION_MAX||rn>HC_DIRECT_PAIR_REGION_MAX||
    pair->sram.source!=-1||pair->sram.target!=-1||pair->sram.scan!=-1||pair->clock.source!=-1||pair->clock.target!=-1||pair->clock.scan!=-1||
    pair->sram_present||pair->clock_present||pair->commit.workspace!=-1||pair->commit.marker!=-1||pair->commit.expected!=-1||pair->commit.scan!=-1||
    !binding->ready||hc_direct_save_binding_recheck(binding)||!safe_directory(binding->dirs[4],binding->owner,&parent)){errno=EINVAL;return -1;}
 if(fstatat(binding->dirs[4],"battery.bundle",&named,AT_SYMLINK_NOFOLLOW)){
  if(errno!=ENOENT)return -1;
  if(scan(pair,binding,binding->dirs[4],0,&committed,NULL,0,NULL,pending)||committed){errno=EBUSY;return -1;}
  if(!fstatat(binding->dirs[4],"battery.bundle",&named,AT_SYMLINK_NOFOLLOW)||errno!=ENOENT||hc_direct_save_binding_recheck(binding)){errno=EIO;return -1;}
  *unchanged=0;return 0;
 }
 if(!S_ISREG(named.st_mode)||named.st_uid!=binding->owner||(named.st_mode&0077)||named.st_nlink!=1||named.st_dev!=parent.st_dev||named.st_size<HC_DIRECT_PAIR_HEADER||named.st_size>HC_DIRECT_PAIR_MAX){errno=EACCES;return -1;}
 pair->sram.source=openat(binding->dirs[4],"battery.bundle",O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);if(pair->sram.source<0)return -1;
 if(fstat(pair->sram.source,&held)||!same_file(&named,&held)){errno=EIO;return -1;}
 size=(size_t)held.st_size;bytes=malloc(size);if(!bytes)return -1;
 while(pos<size){ssize_t n=pread(pair->sram.source,bytes+pos,size-pos,(off_t)pos);if(n<0&&errno==EINTR)continue;if(n<=0){errno=EIO;goto out;}pos+=(size_t)n;}
 HCDirectSavePairView view={0};
 if(hc_direct_pair_decode(bytes,size,&binding->request,&view)||scan(pair,binding,binding->dirs[4],0,&committed,bytes,size,&matches,pending)||
    (committed&&!matches)||fstat(pair->sram.source,&after)||!same_file(&held,&after)||
    fstatat(binding->dirs[4],"battery.bundle",&named,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&named)||
    scan(pair,binding,binding->dirs[4],0,&again,NULL,0,NULL,pending)||again!=committed||hc_direct_save_binding_recheck(binding)||
    fstat(pair->sram.source,&after)||!same_file(&held,&after)||
    fstatat(binding->dirs[4],"battery.bundle",&named,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&named)){errno=EIO;goto out;}
 value=committed&&view.sram_size==sn&&view.rtc_size==rn&&(!sn||!memcmp(view.sram,sram,sn))&&(!rn||!memcmp(view.rtc,rtc,rn));result=0;
out:
 saved=errno;memset(bytes,0,size);free(bytes);if(!result)*unchanged=value;errno=saved;return result;
}
int hc_direct_save_current_unchanged(HCDirectSaveLoadPair *pair,HCDirectSaveBinding *binding,const void *sram,size_t sn,const void *rtc,size_t rn,int *unchanged){
 return current_unchanged(pair,binding,sram,sn,rtc,rn,NULL,unchanged);
}
int hc_direct_save_current_unchanged_with_pending(HCDirectSaveLoadPair *pair,HCDirectSaveBinding *binding,const void *sram,size_t sn,const void *rtc,size_t rn,HCDirectPendingSession *pending,int *unchanged){
 if(!pending||!binding||hc_direct_pending_recheck(pending,binding)){errno=EINVAL;return -1;}
 return current_unchanged(pair,binding,sram,sn,rtc,rn,pending,unchanged);
}
static int copy_region(int profile,const char *name,uid_t owner,const unsigned char *bytes,size_t size,int *target){
 if(!size)return 0;
 *target=openat(profile,name,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(*target<0)return -1;
 struct stat held,named;if(fchmod(*target,0600)||write_checkpoint(*target,owner,bytes,size)||fstat(*target,&held)||
   fstatat(profile,name,&named,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&named)){errno=EIO;return -1;}return 0;
}
/* 1 means no bundle. Invalid, linked, changed or incomplete bundles are
 * errors, never a reason to fall back to the older separate files. */
static int load_bundle(HCDirectSaveLoadPair *pair,HCDirectSaveBinding *binding,int profile,unsigned *committed){
 struct stat parent,dir,entry,held,again;unsigned char *bytes=NULL;int result=-1,saved=0;size_t pos=0;
 if(!safe_directory(binding->dirs[4],binding->owner,&parent)||!safe_directory(profile,binding->owner,&dir)||
    (parent.st_dev==dir.st_dev&&parent.st_ino==dir.st_ino)){errno=EINVAL;return -1;}
 if(fstatat(binding->dirs[4],"battery.bundle",&entry,AT_SYMLINK_NOFOLLOW)){if(errno==ENOENT)return 1;return -1;}
 if(!S_ISREG(entry.st_mode)||entry.st_uid!=binding->owner||(entry.st_mode&0077)||entry.st_nlink!=1||entry.st_size<HC_DIRECT_PAIR_HEADER||entry.st_size>HC_DIRECT_PAIR_MAX){errno=EACCES;return -1;}
 pair->sram.source=openat(binding->dirs[4],"battery.bundle",O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);if(pair->sram.source<0)return -1;
 if(fstat(pair->sram.source,&held)||!same_file(&entry,&held)){errno=EIO;return -1;}
 size_t length=(size_t)held.st_size;bytes=malloc(length);if(!bytes)return -1;
 while(pos<length){ssize_t n=pread(pair->sram.source,bytes+pos,length-pos,(off_t)pos);if(n<0&&errno==EINTR)continue;if(n<=0){errno=EIO;goto out;}pos+=(size_t)n;}
 HCDirectSavePairView view={0};
 if(hc_direct_pair_decode(bytes,length,&binding->request,&view)||fstat(pair->sram.source,&again)||!same_file(&held,&again)||
    fstatat(binding->dirs[4],"battery.bundle",&entry,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&entry)||scan(pair,NULL,profile,1,NULL,NULL,0,NULL,NULL))goto out;
 int matches=0;
 if(scan(pair,binding,binding->dirs[4],0,committed,bytes,length,&matches,NULL)||(*committed&&!matches)){errno=EIO;goto out;}
 if(copy_region(profile,binding->sram_name,binding->owner,view.sram,view.sram_size,&pair->sram.target)||
    copy_region(profile,binding->rtc_name,binding->owner,view.rtc,view.rtc_size,&pair->clock.target)||fsync(profile)||
    fstat(pair->sram.source,&again)||!same_file(&held,&again)||fstatat(binding->dirs[4],"battery.bundle",&entry,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&entry)||
    !safe_directory(profile,binding->owner,&again)||dir.st_dev!=again.st_dev||dir.st_ino!=again.st_ino||dir.st_mode!=again.st_mode){errno=EIO;goto out;}
 pair->sram_present=view.sram_size!=0;pair->clock_present=view.rtc_size!=0;result=0;
out:
 saved=errno;memset(bytes,0,length);free(bytes);errno=saved;return result;
}

int hc_direct_save_load_bound(HCDirectSaveLoadPair *pair,HCDirectSaveBinding *binding,int profile){
 if(!pair||!binding||!binding->ready||hc_direct_save_binding_recheck(binding)){errno=EINVAL;return -1;}
 if(pair->sram.source!=-1||pair->sram.target!=-1||pair->sram.scan!=-1||pair->clock.source!=-1||pair->clock.target!=-1||pair->clock.scan!=-1||pair->sram_present||pair->clock_present||
    pair->commit.workspace!=-1||pair->commit.marker!=-1||pair->commit.expected!=-1||pair->commit.scan!=-1){errno=EINVAL;return -1;}
 unsigned committed=0;int result=load_bundle(pair,binding,profile,&committed);
 if(result<0)return -1;
 if(result==1&&scan(pair,binding,binding->dirs[4],0,&committed,NULL,0,NULL,NULL))return -1;
 if(result==1&&committed){errno=EBUSY;return -1;}
 if(result==1&&hc_direct_load_pair(pair,binding->dirs[4],profile,binding->owner,binding->sram_name,binding->rtc_name))return -1;
 unsigned again=0;if(scan(pair,binding,binding->dirs[4],0,&again,NULL,0,NULL,NULL)||again!=committed){errno=EIO;return -1;}
 /* The caller must keep using this binding and independently verify that the
  * player consumes its held ROM. Do not launch if this recheck fails. */
 if(hc_direct_save_binding_recheck(binding)){errno=EIO;return -1;}
 return 0;
}
