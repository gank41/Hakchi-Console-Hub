#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-load.h"
#include "direct-save-name.h"
#include "owned_directory.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(HC_DIRECT_SAVE_LOAD_TESTING) && defined(__arm__)
#error "Save loading fault injection is host-only"
#endif
#ifdef HC_DIRECT_SAVE_LOAD_TESTING
extern int hc_direct_test_load_write(int,uid_t,const void *,size_t);
extern int hc_direct_test_load_close(int);
extern DIR *hc_direct_test_load_fdopendir(int);
extern int hc_direct_test_load_closedir(DIR *);
#define write_checkpoint hc_direct_test_load_write
#define close_descriptor hc_direct_test_load_close
#define open_directory_stream hc_direct_test_load_fdopendir
#define close_directory_stream hc_direct_test_load_closedir
#else
#define write_checkpoint hc_write_checkpoint_file
#define close_descriptor close
#define open_directory_stream fdopendir
#define close_directory_stream closedir
#endif

enum { HC_MAX_SRAM_BYTES = 131072 };
#if defined(__APPLE__)
#define HC_MTIME(x) ((x).st_mtimespec)
#define HC_CTIME(x) ((x).st_ctimespec)
#else
#define HC_MTIME(x) ((x).st_mtim)
#define HC_CTIME(x) ((x).st_ctim)
#endif
static int private_directory(int fd,uid_t owner,struct stat *out){
 int flags=fcntl(fd,F_GETFD);return flags>=0&&(flags&FD_CLOEXEC)&&!fstat(fd,out)&&S_ISDIR(out->st_mode)&&out->st_uid==owner&&(out->st_mode&0077)==0;
}
static int safe_save(const struct stat *st,uid_t owner){
 return S_ISREG(st->st_mode)&&st->st_uid==owner&&(st->st_mode&0077)==0&&st->st_nlink==1&&st->st_size>0&&st->st_size<=HC_MAX_SRAM_BYTES;
}
static int same_file(const struct stat *a,const struct stat *b){
 return a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_size==b->st_size&&a->st_mode==b->st_mode&&a->st_uid==b->st_uid&&a->st_nlink==b->st_nlink&&
  HC_MTIME(*a).tv_sec==HC_MTIME(*b).tv_sec&&HC_MTIME(*a).tv_nsec==HC_MTIME(*b).tv_nsec&&
  HC_CTIME(*a).tv_sec==HC_CTIME(*b).tv_sec&&HC_CTIME(*a).tv_nsec==HC_CTIME(*b).tv_nsec;
}
static int checked_profile(HCDirectSaveLoad *state,int profile,int allowed_fd,const char *allowed_name,uid_t owner){
 state->scan=openat(profile,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(state->scan<0)return -1;
 DIR *dir=open_directory_stream(state->scan);if(!dir)return -1;
 int ok=1,saved=0,seen=0;for(;;){errno=0;struct dirent *item=readdir(dir);if(!item){if(errno){ok=0;saved=errno;}break;}
  if(!strcmp(item->d_name,".")||!strcmp(item->d_name,".."))continue;
  if(allowed_fd<0||!allowed_name||strcmp(item->d_name,allowed_name)||seen++){ok=0;saved=EEXIST;break;}
  struct stat held,named;if(fstat(allowed_fd,&held)||fstatat(profile,allowed_name,&named,AT_SYMLINK_NOFOLLOW)||!safe_save(&held,owner)||!same_file(&held,&named)){ok=0;saved=EIO;break;}}
 if(ok&&allowed_fd>=0&&!seen){ok=0;saved=EIO;}
 if(!close_directory_stream(dir))state->scan=-1;
 else {int close_error=errno?errno:EIO;errno=0;if(fcntl(state->scan,F_GETFD)==-1&&errno==EBADF)state->scan=-1;if(ok){ok=0;saved=close_error;}}
 if(!ok){errno=saved?saved:EIO;return -1;}return 0;
}
static int close_owned(int *slot){
 if(*slot<0)return 0;int fd=*slot;*slot=-1;if(!close_descriptor(fd))return 0;
 int saved=errno;errno=0;if(fcntl(fd,F_GETFD)!=-1||errno!=EBADF)*slot=fd;errno=saved?saved:EIO;return -1;
}
int hc_direct_save_load_close(HCDirectSaveLoad *state){
 if(!state){errno=EINVAL;return -1;}if(close_owned(&state->target)||close_owned(&state->source)||close_owned(&state->scan))return -1;return 0;
}
static int load_part(HCDirectSaveLoad *state,int parent,int profile,uid_t owner,const char *name,const char *source_name,int allowed_fd,const char *allowed_name){
 struct stat p,q,entry,held,again;int result=-1,saved=0;unsigned char *bytes=NULL;size_t length=0;
 if(!state||state->source!=-1||state->target!=-1||state->scan!=-1||!name||!source_name||!private_directory(parent,owner,&p)||!private_directory(profile,owner,&q)||
    (p.st_dev==q.st_dev&&p.st_ino==q.st_ino)){errno=EINVAL;return -1;}
 if(checked_profile(state,profile,allowed_fd,allowed_name,owner))return -1;
 if(fstatat(parent,source_name,&entry,AT_SYMLINK_NOFOLLOW)){if(errno==ENOENT)return 1;return -1;}
 if(!safe_save(&entry,owner)){errno=EACCES;return -1;}
 state->source=openat(parent,source_name,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);if(state->source<0)return -1;
 if(fstat(state->source,&held)||!same_file(&entry,&held)||!safe_save(&held,owner)){errno=EIO;goto out;}
 length=(size_t)held.st_size;bytes=malloc(length);if(!bytes)goto out;
 for(size_t pos=0;pos<length;){ssize_t n=pread(state->source,bytes+pos,length-pos,(off_t)pos);if(n<0&&errno==EINTR)continue;if(n<=0){if(!n)errno=EIO;goto out;}pos+=(size_t)n;}
 if(fstat(state->source,&again)||!same_file(&held,&again)||fstatat(parent,source_name,&entry,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&entry)){errno=EIO;goto out;}
 state->target=openat(profile,name,O_RDWR|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(state->target<0)goto out;
 if(fchmod(state->target,0600)||write_checkpoint(state->target,owner,bytes,length)||fstat(state->target,&again)||
    fstatat(profile,name,&entry,AT_SYMLINK_NOFOLLOW)||!same_file(&again,&entry)||fsync(profile)){errno=EIO;goto out;}
 if(fstat(state->source,&again)||!same_file(&held,&again)||fstatat(parent,source_name,&entry,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&entry)){errno=EIO;goto out;}
 if(!private_directory(parent,owner,&again)||again.st_dev!=p.st_dev||again.st_ino!=p.st_ino||again.st_mode!=p.st_mode||
    !private_directory(profile,owner,&again)||again.st_dev!=q.st_dev||again.st_ino!=q.st_ino||again.st_mode!=q.st_mode){errno=EIO;goto out;}
 result=0;
out:
 saved=errno;
 if(bytes){memset(bytes,0,length);free(bytes);}errno=saved;return result;
}
int hc_direct_load_sram(HCDirectSaveLoad *state,int parent,int profile,uid_t owner,const char *name){
 if(!hc_direct_save_name_valid(name)){errno=EINVAL;return -1;}
 return load_part(state,parent,profile,owner,name,"battery.srm",-1,NULL);
}
static int names_match(const char *sram,const char *clock){
 if(!hc_direct_save_name_valid(sram)||!clock)return 0;size_t length=strnlen(sram,128);
 return strnlen(clock,128)==length&&!memcmp(sram,clock,length-4)&&!strcmp(clock+length-4,".rtc");
}
int hc_direct_load_pair(HCDirectSaveLoadPair *pair,int parent,int profile,uid_t owner,const char *sram_name,const char *clock_name){
 struct stat saved_sram,saved_target,again,entry;int sram,clock;
 if(!pair||!names_match(sram_name,clock_name)||pair->sram_present||pair->clock_present||pair->commit.workspace!=-1||pair->commit.marker!=-1||pair->commit.expected!=-1||pair->commit.scan!=-1||pair->sram.source!=-1||pair->sram.target!=-1||pair->sram.scan!=-1||
    pair->clock.source!=-1||pair->clock.target!=-1||pair->clock.scan!=-1){errno=EINVAL;return -1;}
 sram=load_part(&pair->sram,parent,profile,owner,sram_name,"battery.srm",-1,NULL);if(sram<0)return -1;
 if(!sram&&(fstat(pair->sram.source,&saved_sram)||fstat(pair->sram.target,&saved_target)))return -1;
 clock=load_part(&pair->clock,parent,profile,owner,clock_name,"battery.rtc",sram? -1:pair->sram.target,sram?NULL:sram_name);if(clock<0)return -1;
 if(!sram&&(fstat(pair->sram.source,&again)||!same_file(&saved_sram,&again)||fstatat(parent,"battery.srm",&entry,AT_SYMLINK_NOFOLLOW)||!same_file(&saved_sram,&entry)||
    fstat(pair->sram.target,&again)||!same_file(&saved_target,&again)||fstatat(profile,sram_name,&entry,AT_SYMLINK_NOFOLLOW)||!same_file(&saved_target,&entry))){errno=EIO;return -1;}
 pair->sram_present=!sram;pair->clock_present=!clock;return 0;
}
int hc_direct_save_load_pair_close(HCDirectSaveLoadPair *pair){
 if(!pair){errno=EINVAL;return -1;}
 if(close_owned(&pair->commit.scan)||close_owned(&pair->commit.expected)||close_owned(&pair->commit.marker)||close_owned(&pair->commit.workspace)||
    hc_direct_save_load_close(&pair->clock)||hc_direct_save_load_close(&pair->sram))return -1;
 pair->sram_present=pair->clock_present=0;return 0;
}
