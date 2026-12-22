#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-player-config.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(HC_DIRECT_CONFIG_TESTING) && defined(__arm__)
#error "Configuration fault injection is host-only"
#endif
#ifdef HC_DIRECT_CONFIG_TESTING
extern int hc_direct_test_config_unlink(int,const char *,int);
extern int hc_direct_test_config_fchmod(int,mode_t);
#define unlink_owned hc_direct_test_config_unlink
#define chmod_owned hc_direct_test_config_fchmod
#else
#define unlink_owned unlinkat
#define chmod_owned fchmod
#endif
static int private_dir(int fd,struct stat *s){
 int descriptor=fcntl(fd,F_GETFD),flags=fcntl(fd,F_GETFL);
 return fd>=3&&descriptor>=0&&(descriptor&FD_CLOEXEC)&&flags>=0&&
  (flags&O_ACCMODE)==O_RDONLY&&!fstat(fd,s)&&S_ISDIR(s->st_mode)&&
  s->st_uid==geteuid()&&(s->st_mode&0777)==0700;
}
static int same_inode(const struct stat *a,const struct stat *b){
 return a->st_dev==b->st_dev&&a->st_ino==b->st_ino;
}
static int contents(int profile,char *bytes,size_t capacity){
 return snprintf(bytes,capacity,
  "savefile_directory = \"/proc/self/fd/%d\"\n"
  "savefiles_in_content_dir = \"false\"\n"
  "sort_savefiles_enable = \"false\"\n"
  "auto_overrides_enable = \"false\"\n"
  "config_save_on_exit = \"false\"\n",profile);
}
static int owned_close(int *slot){
 if(*slot<0)return 0;int fd=*slot;*slot=-1;if(!close(fd))return 0;
 int saved=errno;errno=0;if(fcntl(fd,F_GETFD)!=-1||errno!=EBADF)*slot=fd;
 errno=saved?saved:EIO;return -1;
}
int hc_direct_player_config_prepare(HCDirectPlayerConfig *s,int temporary_dir,int profile,const uint8_t nonce[16]){
 struct stat temp,prof,entry;char bytes[256];int any=0;
 if(!s||s->started||!nonce||!private_dir(temporary_dir,&temp)||!private_dir(profile,&prof)||same_inode(&temp,&prof)){errno=EINVAL;return -1;}
 for(size_t i=0;i<16;i++)any|=nonce[i];if(!any){errno=EINVAL;return -1;}
 int n=snprintf(bytes,sizeof bytes,"hc-ra-cfg-");
 if(n!=10){errno=EIO;return -1;}static const char hex[]="0123456789abcdef";
 memcpy(s->name,bytes,10);for(size_t i=0;i<16;i++){s->name[10+2*i]=hex[nonce[i]>>4];s->name[11+2*i]=hex[nonce[i]&15];}s->name[42]=0;
 s->started=1;s->profile=profile;s->profile_snapshot=prof;s->temp_snapshot=temp;
 s->dir=fcntl(temporary_dir,F_DUPFD_CLOEXEC,3);if(s->dir<0)return -1;
 if(fstat(s->dir,&entry)||!same_inode(&temp,&entry)){errno=EIO;return -1;}
 s->writer=openat(s->dir,s->name,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);if(s->writer<0)return -1;s->named=1;
 if(chmod_owned(s->writer,0600)||fstat(s->writer,&s->created)||!S_ISREG(s->created.st_mode)||s->created.st_uid!=geteuid()||
    (s->created.st_mode&0777)!=0600||s->created.st_nlink!=1){errno=EIO;return -1;}
 int length=contents(profile,bytes,sizeof bytes);if(length<=0||(size_t)length>=sizeof bytes){errno=EOVERFLOW;return -1;}
 size_t pos=0;while(pos<(size_t)length){ssize_t written=write(s->writer,bytes+pos,(size_t)length-pos);
  if(written<0&&errno==EINTR)continue;if(written<=0){if(!written)errno=EIO;return -1;}pos+=(size_t)written;}
 if(fsync(s->writer)||fstatat(s->dir,s->name,&entry,AT_SYMLINK_NOFOLLOW)||!same_inode(&entry,&s->created)||
    !S_ISREG(entry.st_mode)||entry.st_uid!=geteuid()||entry.st_nlink!=1||(entry.st_mode&0777)!=0600){errno=EIO;return -1;}
 s->fd=openat(s->dir,s->name,O_RDONLY|O_NOFOLLOW|O_CLOEXEC);if(s->fd<0)return -1;
 if(fstat(s->fd,&entry)||!same_inode(&entry,&s->created)||owned_close(&s->writer)||
    fstatat(s->dir,s->name,&entry,AT_SYMLINK_NOFOLLOW)||!same_inode(&entry,&s->created)){errno=EIO;return -1;}
 if(unlink_owned(s->dir,s->name,0))return -1;s->named=0;
 s->ready=1;if(hc_direct_player_config_recheck(s)){s->ready=0;return -1;}return 0;
}
int hc_direct_player_config_recheck(HCDirectPlayerConfig *s){
 struct stat f,dir,profile;char expected[256],actual[256];int flags,access;
 if(!s||!s->ready||s->named||!private_dir(s->dir,&dir)||!same_inode(&dir,&s->temp_snapshot)||!private_dir(s->profile,&profile)||same_inode(&dir,&profile)||
    !same_inode(&profile,&s->profile_snapshot)||(flags=fcntl(s->fd,F_GETFD))<0||!(flags&FD_CLOEXEC)||
    (access=fcntl(s->fd,F_GETFL))<0||(access&O_ACCMODE)!=O_RDONLY||fstat(s->fd,&f)||!same_inode(&f,&s->created)||
    !S_ISREG(f.st_mode)||f.st_uid!=geteuid()||(f.st_mode&0777)!=0600||f.st_nlink!=0){errno=EIO;return -1;}
 int length=contents(s->profile,expected,sizeof expected);if(length<=0||(size_t)length>=sizeof expected||f.st_size!=length||
    pread(s->fd,actual,(size_t)length,0)!=length||memcmp(actual,expected,(size_t)length)){errno=EIO;return -1;}return 0;
}
int hc_direct_player_config_close(HCDirectPlayerConfig *s){
 if(!s||!s->started){errno=EINVAL;return -1;}s->ready=0;
 if(s->named){
  int owned=s->fd>=0?s->fd:s->writer;struct stat held,named,dir;if(!private_dir(s->dir,&dir)||!same_inode(&dir,&s->temp_snapshot)||
     fstat(owned,&held)||fstatat(s->dir,s->name,&named,AT_SYMLINK_NOFOLLOW)||
     !S_ISREG(held.st_mode)||!same_inode(&held,&named)||held.st_uid!=geteuid()||
     held.st_nlink!=1){errno=EIO;return -1;}
  if(unlink_owned(s->dir,s->name,0))return -1;s->named=0;
 }
 if(owned_close(&s->writer)||owned_close(&s->fd)||owned_close(&s->dir))return -1;
 s->started=0;return 0;
}
