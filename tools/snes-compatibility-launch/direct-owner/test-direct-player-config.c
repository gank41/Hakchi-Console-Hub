#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-player-config.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifdef HC_DIRECT_CONFIG_TESTING
static int fail_unlink_once,fail_chmod_once;
int hc_direct_test_config_unlink(int dir,const char *name,int flags){
 if(fail_unlink_once){fail_unlink_once=0;errno=EIO;return -1;}return unlinkat(dir,name,flags);
}
int hc_direct_test_config_fchmod(int fd,mode_t mode){
 if(fail_chmod_once){fail_chmod_once=0;errno=EIO;return -1;}return fchmod(fd,mode);
}
#endif
int main(void){
 char root[]="/tmp/hc-player-config-XXXXXXXX";assert(mkdtemp(root));
 int parent=open(root,O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(parent>=3);
 assert(!mkdirat(parent,"temp",0700)&&!mkdirat(parent,"profile",0700)&&!mkdirat(parent,"other",0700));
 int temp=openat(parent,"temp",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
 int profile=openat(parent,"profile",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
 int other=openat(parent,"other",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(temp>=3&&profile>=3&&other>=3);
 uint8_t zero[16]={0},nonce[16]={1};HCDirectPlayerConfig c=HC_DIRECT_PLAYER_CONFIG_INITIALIZER;
 assert(hc_direct_player_config_prepare(&c,temp,profile,zero)<0&&!c.started);
 assert(hc_direct_player_config_prepare(&c,temp,temp,nonce)<0&&!c.started);
 const char *collision="hc-ra-cfg-01000000000000000000000000000000";
 int existing=openat(temp,collision,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0600);
 assert(existing>=0&&write(existing,"keep",4)==4&&!close(existing));
 assert(hc_direct_player_config_prepare(&c,temp,profile,nonce)<0&&errno==EEXIST&&c.started);
 assert(!hc_direct_player_config_close(&c));
 existing=openat(temp,collision,O_RDONLY|O_NOFOLLOW|O_CLOEXEC);char data[256]={0};
 assert(existing>=0&&read(existing,data,4)==4&&!memcmp(data,"keep",4)&&!close(existing)&&!unlinkat(temp,collision,0));
#ifdef HC_DIRECT_CONFIG_TESTING
 /* A crash-like cleanup failure retains the owned file. A substituted name
  * must never cause cleanup to delete somebody else's file or symlink. */
 c=(HCDirectPlayerConfig)HC_DIRECT_PLAYER_CONFIG_INITIALIZER;fail_unlink_once=1;
 assert(hc_direct_player_config_prepare(&c,temp,profile,nonce)<0&&errno==EIO&&c.named&&c.started);
 assert(!renameat(temp,collision,temp,"owned-config")&&!symlinkat("../other",temp,collision));
 assert(hc_direct_player_config_close(&c)<0&&c.started&&c.named);
 struct stat link;assert(!fstatat(temp,collision,&link,AT_SYMLINK_NOFOLLOW)&&S_ISLNK(link.st_mode));
 assert(!unlinkat(temp,collision,0)&&!renameat(temp,"owned-config",temp,collision));
 assert(!hc_direct_player_config_close(&c)&&!c.started);
#endif
 /* A restrictive inherited umask must not strand an owned temporary file. */
 c=(HCDirectPlayerConfig)HC_DIRECT_PLAYER_CONFIG_INITIALIZER;
 mode_t prior=umask(0777);int prepared=hc_direct_player_config_prepare(&c,temp,profile,nonce);umask(prior);
 assert(!prepared&&c.ready&&!hc_direct_player_config_close(&c));
#ifdef HC_DIRECT_CONFIG_TESTING
 c=(HCDirectPlayerConfig)HC_DIRECT_PLAYER_CONFIG_INITIALIZER;fail_chmod_once=1;prior=umask(0777);
 prepared=hc_direct_player_config_prepare(&c,temp,profile,nonce);umask(prior);
 assert(prepared<0&&c.named&&c.started&&!hc_direct_player_config_close(&c));
 struct stat absent;assert(fstatat(temp,collision,&absent,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
#endif
 c=(HCDirectPlayerConfig)HC_DIRECT_PLAYER_CONFIG_INITIALIZER;
 assert(!hc_direct_player_config_prepare(&c,temp,profile,nonce)&&c.ready&&!c.named);
 struct stat s;assert(!fstat(c.fd,&s)&&s.st_nlink==0&&(fcntl(c.fd,F_GETFD)&FD_CLOEXEC));
 assert((fcntl(c.fd,F_GETFL)&O_ACCMODE)==O_RDONLY);
 errno=0;assert(pwrite(c.fd,"x",1,0)<0&&errno==EBADF);
 assert(pread(c.fd,data,sizeof data-1,0)>0);
 char expected[64];assert(snprintf(expected,sizeof expected,"savefile_directory = \"/proc/self/fd/%d\"",profile)>0);
 assert(strstr(data,expected)&&strstr(data,"savefiles_in_content_dir = \"false\"")&&strstr(data,"sort_savefiles_enable = \"false\""));
 assert(!hc_direct_player_config_recheck(&c));
 c.profile=other;assert(hc_direct_player_config_recheck(&c)<0);c.profile=profile;assert(!hc_direct_player_config_recheck(&c));
 assert(!fchmod(c.fd,0644)&&hc_direct_player_config_recheck(&c)<0&&!fchmod(c.fd,0600)&&!hc_direct_player_config_recheck(&c));
 assert(fstatat(temp,collision,&s,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
 assert(!hc_direct_player_config_close(&c)&&!c.started);
 assert(!close(other)&&!close(profile)&&!close(temp));
 assert(!unlinkat(parent,"other",AT_REMOVEDIR)&&!unlinkat(parent,"profile",AT_REMOVEDIR)&&!unlinkat(parent,"temp",AT_REMOVEDIR)&&!close(parent)&&!rmdir(root));
 puts("DIRECT_PLAYER_CONFIG_PASS");return 0;
}
