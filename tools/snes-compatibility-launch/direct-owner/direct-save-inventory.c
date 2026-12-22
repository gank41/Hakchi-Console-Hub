#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-inventory.h"
#include "direct-save-pair.h"
#include "direct-save-commit.h"
#include "direct-pending-session.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(HC_DIRECT_SAVE_INVENTORY_TESTING) && defined(__arm__)
#error "Save inventory fault injection is host-only"
#endif
#ifdef HC_DIRECT_SAVE_INVENTORY_TESTING
extern DIR *hc_direct_test_inventory_fdopendir(int);
extern int hc_direct_test_inventory_closedir(DIR *);
extern int hc_direct_test_inventory_close(int);
#define open_directory_stream hc_direct_test_inventory_fdopendir
#define close_directory_stream hc_direct_test_inventory_closedir
#define close_descriptor hc_direct_test_inventory_close
#else
#define open_directory_stream fdopendir
#define close_directory_stream closedir
#define close_descriptor close
#endif

enum { HC_MAX_CHECKPOINTS=256, HC_MAX_SAVE_BYTES=131072 };
static int close_owned(int *slot){if(*slot<0)return 0;int fd=*slot;*slot=-1;if(!close_descriptor(fd))return 0;int saved=errno;errno=0;if(fcntl(fd,F_GETFD)!=-1||errno!=EBADF)*slot=fd;errno=saved?saved:EIO;return -1;}
int hc_direct_save_inventory_close(HCDirectSaveInventory *s){if(!s){errno=EINVAL;return -1;}if(close_owned(&s->workspace)||close_owned(&s->scan))return -1;return 0;}
static int checkpoint_name(const char *s){
 if(strnlen(s,44)!=43||memcmp(s,"checkpoint-",11))return 0;int nonzero=0;
 for(size_t i=11;i<43;i++){char c=s[i];if(!((c>='0'&&c<='9')||(c>='a'&&c<='f')))return 0;if(c!='0')nonzero=1;}return nonzero;
}
static int pending_name(const char *s){
 if(strnlen(s,41)!=40||memcmp(s,"pending-",8))return 0;int nonzero=0;
 for(size_t i=8;i<40;i++){char c=s[i];if(!((c>='0'&&c<='9')||(c>='a'&&c<='f')))return 0;if(c!='0')nonzero=1;}return nonzero;
}
static int same_dir(const struct stat *a,const struct stat *b){return S_ISDIR(a->st_mode)&&S_ISDIR(b->st_mode)&&a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_uid==b->st_uid&&a->st_mode==b->st_mode;}
static int save_file(int dir,const char *name,uid_t owner,dev_t device,nlink_t max_links,off_t limit,struct stat *out,int *present){
 struct stat s;if(fstatat(dir,name,&s,AT_SYMLINK_NOFOLLOW)){if(errno==ENOENT){*present=0;return 0;}return -1;}
 if(!S_ISREG(s.st_mode)||s.st_uid!=owner||(s.st_mode&0022)||s.st_nlink<1||s.st_nlink>max_links||s.st_dev!=device||s.st_size<0||s.st_size>limit){errno=EACCES;return -1;}
 *present=1;*out=s;return 0;
}
static int order(const void *a,const void *b){return strcmp(((const HCDirectSaveCheckpoint *)a)->workspace,((const HCDirectSaveCheckpoint *)b)->workspace);}
static int order_pending(const void *a,const void *b){return strcmp(((const HCDirectPendingInventoryEntry *)a)->workspace,((const HCDirectPendingInventoryEntry *)b)->workspace);}
int hc_direct_pending_inventory(HCDirectSaveInventory *state,HCDirectSaveBinding *binding,HCDirectPendingInventoryEntry *out,size_t capacity,size_t *count){
 struct stat parent,named,held,record;size_t used=0,seen=0;int result=-1,saved=0;DIR *dir=NULL;
 HCDirectPendingInventoryEntry *entries=NULL;
 if(!state||state->scan!=-1||state->workspace!=-1||!binding||(!out&&capacity)||!count||capacity>HC_MAX_CHECKPOINTS||hc_direct_save_parent_recheck(binding)){errno=EINVAL;return -1;}
 int root=binding->dirs[4];if(fstat(root,&parent))return -1;
 entries=calloc(HC_MAX_CHECKPOINTS,sizeof *entries);if(!entries)return -1;
 state->scan=openat(root,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(state->scan<0)goto out_pending;
 dir=open_directory_stream(state->scan);if(!dir)goto out_pending;
 for(;;){errno=0;struct dirent *entry=readdir(dir);if(!entry){if(errno)goto out_pending;break;}
  if(++seen>4096){errno=EOVERFLOW;goto out_pending;}if(strncmp(entry->d_name,"pending-",8))continue;
  if(!pending_name(entry->d_name)){errno=EINVAL;goto out_pending;}if(used==HC_MAX_CHECKPOINTS){errno=EOVERFLOW;goto out_pending;}
  HCDirectPendingInventoryEntry *v=&entries[used++];memcpy(v->workspace,entry->d_name,41);
  if(fstatat(root,entry->d_name,&named,AT_SYMLINK_NOFOLLOW))goto out_pending;
  if(!S_ISDIR(named.st_mode)||named.st_uid!=binding->owner||(named.st_mode&0777)!=0700||named.st_dev!=parent.st_dev){v->record_state=2;continue;}
  state->workspace=openat(root,entry->d_name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(state->workspace<0)goto out_pending;
  if(fstat(state->workspace,&held)||!same_dir(&named,&held)){errno=EIO;goto out_pending;}
  if(fstatat(state->workspace,"session.pending",&record,AT_SYMLINK_NOFOLLOW)){
   if(errno!=ENOENT)goto out_pending;v->record_state=0;
  }else if(!S_ISREG(record.st_mode)||record.st_uid!=binding->owner||(record.st_mode&0777)!=0600||record.st_nlink!=1||record.st_dev!=parent.st_dev||record.st_size<0||record.st_size>HC_DIRECT_PENDING_BYTES){v->record_state=2;}
  else{v->record_state=1;v->record_bytes=(uint64_t)record.st_size;}
  if(fstatat(root,entry->d_name,&named,AT_SYMLINK_NOFOLLOW)||fstat(state->workspace,&held)||!same_dir(&named,&held)){errno=EIO;goto out_pending;}
  if(close_owned(&state->workspace))goto out_pending;
 }
 if(hc_direct_save_parent_recheck(binding))goto out_pending;
 if(used>capacity){errno=ENOSPC;goto out_pending;}qsort(entries,used,sizeof *entries,order_pending);result=0;
out_pending:
 saved=errno;if(state->workspace>=0&&close_owned(&state->workspace)&&!result){result=-1;saved=errno;}
 if(dir){if(!close_directory_stream(dir))state->scan=-1;else{int e=errno?errno:EIO;errno=0;if(fcntl(state->scan,F_GETFD)==-1&&errno==EBADF)state->scan=-1;if(!result){result=-1;saved=e;}}}
 if(!result){if(used)memcpy(out,entries,used*sizeof *out);*count=used;}free(entries);errno=saved;return result;
}
int hc_direct_save_inventory(HCDirectSaveInventory *state,HCDirectSaveBinding *binding,HCDirectSaveCheckpoint *out,size_t capacity,
                             size_t *count,HCDirectSaveInventorySummary *summary){
 struct stat parent,current,bundle,named,held,previous,stage,intended,uncertain,uncertain_meta,commit;int current_present=0,bundle_present=0,result=-1,saved=0;size_t used=0,seen=0;DIR *dir=NULL;
 HCDirectSaveInventorySummary value={0};HCDirectSaveCheckpoint *entries=NULL;
 if(!state||state->scan!=-1||state->workspace!=-1||!binding||(!out&&capacity)||!count||!summary||capacity>HC_MAX_CHECKPOINTS||hc_direct_save_parent_recheck(binding)){errno=EINVAL;return -1;}
 int parentfd=binding->dirs[4];if(fstat(parentfd,&parent)||save_file(parentfd,"battery.srm",binding->owner,parent.st_dev,2,HC_MAX_SAVE_BYTES,&current,&current_present)||
   save_file(parentfd,"battery.bundle",binding->owner,parent.st_dev,2,HC_DIRECT_PAIR_MAX,&bundle,&bundle_present))return -1;
 value.current_present=current_present;if(current_present)value.current_bytes=(uint64_t)current.st_size;
 value.bundle_present=bundle_present;if(bundle_present)value.bundle_bytes=(uint64_t)bundle.st_size;
 entries=calloc(HC_MAX_CHECKPOINTS,sizeof *entries);if(!entries)return -1;
 state->scan=openat(parentfd,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(state->scan<0)goto out;
 dir=open_directory_stream(state->scan);if(!dir)goto out;
 for(;;){errno=0;struct dirent *entry=readdir(dir);if(!entry){if(errno)goto out;break;}
  if(++seen>4096){errno=EOVERFLOW;goto out;}
  int is_pending=!strncmp(entry->d_name,"pending-",8);
  if(!is_pending&&strncmp(entry->d_name,"checkpoint",10))continue;
  if((is_pending&&!pending_name(entry->d_name))||(!is_pending&&!checkpoint_name(entry->d_name))){errno=EINVAL;goto out;}if(used==HC_MAX_CHECKPOINTS){errno=EOVERFLOW;goto out;}
  if(fstatat(parentfd,entry->d_name,&named,AT_SYMLINK_NOFOLLOW)||!S_ISDIR(named.st_mode)||named.st_uid!=binding->owner||(named.st_mode&0077)||named.st_dev!=parent.st_dev){errno=EACCES;goto out;}
  state->workspace=openat(parentfd,entry->d_name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(state->workspace<0)goto out;
  if(fstat(state->workspace,&held)||!same_dir(&named,&held)){errno=EIO;goto out;}
  if(is_pending){
   struct stat record;int present=0;
   if(save_file(state->workspace,"session.pending",binding->owner,parent.st_dev,1,HC_DIRECT_PENDING_BYTES,&record,&present))goto out;
   HCDirectSaveCheckpoint *v=&entries[used++];memcpy(v->workspace,entry->d_name,41);v->is_pending_session=1;v->pending_record_present=present;
   if(present)v->pending_record_bytes=(uint64_t)record.st_size;
   if(fstatat(parentfd,entry->d_name,&named,AT_SYMLINK_NOFOLLOW)||fstat(state->workspace,&held)||!same_dir(&named,&held)){errno=EIO;goto out;}
   if(close_owned(&state->workspace))goto out;continue;
  }
  int has_previous=0,has_stage=0,has_intended=0,has_uncertain=0,has_uncertain_meta=0,has_commit=0;
  if(save_file(state->workspace,"previous",binding->owner,parent.st_dev,2,HC_DIRECT_PAIR_MAX,&previous,&has_previous)||
     save_file(state->workspace,"save.tmp",binding->owner,parent.st_dev,1,HC_DIRECT_PAIR_MAX,&stage,&has_stage)||
     save_file(state->workspace,"expected.bundle",binding->owner,parent.st_dev,1,HC_DIRECT_PAIR_MAX,&intended,&has_intended)||
     save_file(state->workspace,"uncertain.bundle",binding->owner,parent.st_dev,1,HC_DIRECT_PAIR_MAX,&uncertain,&has_uncertain)||
     save_file(state->workspace,"uncertain.meta",binding->owner,parent.st_dev,1,HC_DIRECT_UNCERTAIN_BYTES,&uncertain_meta,&has_uncertain_meta)||
     save_file(state->workspace,"commit.ok",binding->owner,parent.st_dev,1,HC_DIRECT_COMMIT_BYTES,&commit,&has_commit)){goto out;}
  HCDirectSaveCheckpoint *v=&entries[used++];memcpy(v->workspace,entry->d_name,44);v->previous_present=has_previous;v->staged_present=has_stage;v->intended_present=has_intended;v->uncertain_present=has_uncertain;v->uncertain_meta_present=has_uncertain_meta;v->commit_present=has_commit;
  if(has_previous){v->previous_bytes=(uint64_t)previous.st_size;v->previous_is_current=current_present&&previous.st_dev==current.st_dev&&previous.st_ino==current.st_ino;}
  if(has_previous)v->previous_is_bundle_current=bundle_present&&previous.st_dev==bundle.st_dev&&previous.st_ino==bundle.st_ino;
  if(has_stage)v->staged_bytes=(uint64_t)stage.st_size;
  if(has_intended)v->intended_bytes=(uint64_t)intended.st_size;
  if(has_uncertain)v->uncertain_bytes=(uint64_t)uncertain.st_size;
  if(has_uncertain_meta)v->uncertain_meta_bytes=(uint64_t)uncertain_meta.st_size;
  if(has_commit)v->commit_bytes=(uint64_t)commit.st_size;
  if(fstatat(parentfd,entry->d_name,&named,AT_SYMLINK_NOFOLLOW)||fstat(state->workspace,&held)||!same_dir(&named,&held)){errno=EIO;goto out;}
  if(close_owned(&state->workspace))goto out;
 }
 if(hc_direct_save_parent_recheck(binding)){errno=EIO;goto out;}
 {int again_present=0;struct stat again;if(save_file(parentfd,"battery.srm",binding->owner,parent.st_dev,2,HC_MAX_SAVE_BYTES,&again,&again_present)||again_present!=current_present||
   (current_present&&(again.st_dev!=current.st_dev||again.st_ino!=current.st_ino||again.st_size!=current.st_size||again.st_nlink!=current.st_nlink))){errno=EIO;goto out;}}
 {int again_present=0;struct stat again;if(save_file(parentfd,"battery.bundle",binding->owner,parent.st_dev,2,HC_DIRECT_PAIR_MAX,&again,&again_present)||again_present!=bundle_present||
   (bundle_present&&(again.st_dev!=bundle.st_dev||again.st_ino!=bundle.st_ino||again.st_size!=bundle.st_size||again.st_nlink!=bundle.st_nlink))){errno=EIO;goto out;}}
 if(used>capacity){errno=ENOSPC;goto out;}qsort(entries,used,sizeof *entries,order);result=0;
out:
 saved=errno;if(state->workspace>=0&&close_owned(&state->workspace)&&!result){result=-1;saved=errno;}
 if(dir){if(!close_directory_stream(dir))state->scan=-1;else{int e=errno?errno:EIO;errno=0;if(fcntl(state->scan,F_GETFD)==-1&&errno==EBADF)state->scan=-1;if(!result){result=-1;saved=e;}}}
 if(!result){if(used)memcpy(out,entries,used*sizeof *out);*count=used;*summary=value;}
 free(entries);errno=saved;return result;
}
