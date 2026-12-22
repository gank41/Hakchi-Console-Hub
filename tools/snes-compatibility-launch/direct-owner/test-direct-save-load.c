#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-load.h"
#include "owned_directory.h"
#include <assert.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
static int write_fault=0;
static int write_count=0,fail_write_on_call=0;
static int mutate_profile=-1;
static int close_fault_fd=-1;
static int fdopendir_fault=0,closedir_fault=0;
int hc_direct_test_load_write(int fd,uid_t owner,const void *data,size_t size){
 write_count++;if(write_fault||(fail_write_on_call&&write_count==fail_write_on_call)){(void)pwrite(fd,"partial",7,0);errno=ENOSPC;return -1;}
 int result=hc_write_checkpoint_file(fd,owner,data,size);
 if(!result&&mutate_profile>=0&&write_count==2){
  int other=openat(mutate_profile,"game.srm",O_WRONLY|O_NOFOLLOW);assert(other>=0&&pwrite(other,"X",1,0)==1);
  struct timespec stamp[2]={{.tv_sec=10},{.tv_sec=10}};assert(!futimens(other,stamp)&&!close(other));
 }
 return result;
}
int hc_direct_test_load_close(int fd){if(fd==close_fault_fd){errno=EIO;return -1;}return close(fd);}
DIR *hc_direct_test_load_fdopendir(int fd){if(fdopendir_fault){errno=EIO;return NULL;}return fdopendir(fd);}
int hc_direct_test_load_closedir(DIR *dir){int original=dirfd(dir),copy=-1;if(closedir_fault==2){copy=dup(original);assert(copy>=0);}int result=closedir(dir);
 if(closedir_fault){assert(!result);if(copy>=0){assert(dup2(copy,original)==original);assert(!close(copy));}errno=EIO;return -1;}return result;}

static void expect_file(int dir,const char *name,const char *expected){
 char bytes[32]={0};int f=openat(dir,name,O_RDONLY|O_NOFOLLOW);assert(f>=0);
 assert(read(f,bytes,sizeof bytes-1)==(ssize_t)strlen(expected));assert(!strcmp(bytes,expected));assert(!close(f));
}
int main(void){
 char root[]="/tmp/hc-save-load-XXXXXXXX";assert(mkdtemp(root));int parent=open(root,O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(parent>=0);
 assert(!mkdirat(parent,"profile",0700));int profile=openat(parent,"profile",O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(profile>=0);
 HCDirectSaveLoad state=HC_DIRECT_SAVE_LOAD_INITIALIZER;
 fdopendir_fault=1;assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm")<0 && state.scan>=0);fdopendir_fault=0;
 assert(!hc_direct_save_load_close(&state)&&state.scan==-1);
 closedir_fault=1;assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm")<0 && state.scan==-1);closedir_fault=0;
 closedir_fault=2;assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm")<0 && state.scan>=0);closedir_fault=0;
 assert(!hc_direct_save_load_close(&state)&&state.scan==-1);
 int extra=openat(profile,"other.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(extra>=0&&!close(extra));
 assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm")<0);assert(!unlinkat(profile,"other.srm",0));
 assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm")==1);
 int f=openat(parent,"battery.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(f>=0&&write(f,"saved",5)==5&&!close(f));
 assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"../escape.srm")<0);
 assert(hc_direct_load_sram(&state,parent,parent,geteuid(),"game.srm")<0);
 assert(!hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm"));
 assert(state.source>=0 && state.target>=0);assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"other.srm")<0);
 close_fault_fd=state.target;assert(hc_direct_save_load_close(&state)<0 && state.target==close_fault_fd && state.source>=0);
 close_fault_fd=state.source;assert(hc_direct_save_load_close(&state)<0 && state.target==-1 && state.source==close_fault_fd);
 close_fault_fd=-1;assert(!hc_direct_save_load_close(&state));
 expect_file(profile,"game.srm","saved");expect_file(parent,"battery.srm","saved");
 assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm")<0);expect_file(profile,"game.srm","saved");
 assert(!unlinkat(profile,"game.srm",0));
 write_fault=1;assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm")<0);write_fault=0;
 assert(state.source>=0 && state.target>=0);assert(!hc_direct_save_load_close(&state));
 expect_file(parent,"battery.srm","saved");expect_file(profile,"game.srm","partial");assert(!unlinkat(profile,"game.srm",0));
 assert(!symlinkat("missing",profile,"game.srm"));assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm")<0);assert(!unlinkat(profile,"game.srm",0));
 assert(!linkat(parent,"battery.srm",parent,"another-link",0));assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm")<0);assert(!unlinkat(parent,"another-link",0));
 assert(!unlinkat(parent,"battery.srm",0));
 assert(!symlinkat("missing",parent,"battery.srm"));assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm")<0);
 assert(!unlinkat(parent,"battery.srm",0));assert(!mkfifoat(parent,"battery.srm",0600));
 assert(hc_direct_load_sram(&state,parent,profile,geteuid(),"game.srm")<0);assert(!unlinkat(parent,"battery.srm",0));
 HCDirectSaveLoadPair pair=HC_DIRECT_SAVE_LOAD_PAIR_INITIALIZER;
 assert(!hc_direct_load_pair(&pair,parent,profile,geteuid(),"game.srm","game.rtc"));
 assert(!pair.sram_present&&!pair.clock_present);assert(!hc_direct_save_load_pair_close(&pair));
 f=openat(parent,"battery.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(f>=0&&write(f,"saved",5)==5&&!close(f));
 f=openat(parent,"battery.rtc",O_WRONLY|O_CREAT|O_EXCL,0600);assert(f>=0&&write(f,"clock",5)==5&&!close(f));
 assert(hc_direct_load_pair(&pair,parent,profile,geteuid(),"game.srm","other.rtc")<0);
 assert(!hc_direct_load_pair(&pair,parent,profile,geteuid(),"game.srm","game.rtc"));
 assert(pair.sram_present&&pair.clock_present);expect_file(profile,"game.srm","saved");expect_file(profile,"game.rtc","clock");
 assert(!hc_direct_save_load_pair_close(&pair));assert(!unlinkat(profile,"game.srm",0)&&!unlinkat(profile,"game.rtc",0));
 write_count=0;fail_write_on_call=2;assert(hc_direct_load_pair(&pair,parent,profile,geteuid(),"game.srm","game.rtc")<0);fail_write_on_call=0;
 expect_file(parent,"battery.srm","saved");expect_file(parent,"battery.rtc","clock");
 assert(!hc_direct_save_load_pair_close(&pair));assert(!unlinkat(profile,"game.srm",0)&&!unlinkat(profile,"game.rtc",0));
 write_count=0;mutate_profile=profile;assert(hc_direct_load_pair(&pair,parent,profile,geteuid(),"game.srm","game.rtc")<0);mutate_profile=-1;
 expect_file(parent,"battery.srm","saved");expect_file(parent,"battery.rtc","clock");
 assert(!hc_direct_save_load_pair_close(&pair));assert(!unlinkat(profile,"game.srm",0)&&!unlinkat(profile,"game.rtc",0));
 assert(!unlinkat(parent,"battery.rtc",0));assert(!symlinkat("missing",parent,"battery.rtc"));
 assert(hc_direct_load_pair(&pair,parent,profile,geteuid(),"game.srm","game.rtc")<0);
 expect_file(parent,"battery.srm","saved");assert(!hc_direct_save_load_pair_close(&pair));assert(!unlinkat(profile,"game.srm",0));
 assert(!unlinkat(parent,"battery.rtc",0));
 assert(!hc_direct_load_pair(&pair,parent,profile,geteuid(),"game.srm","game.rtc"));
 assert(pair.sram_present&&!pair.clock_present);expect_file(profile,"game.srm","saved");
 assert(!hc_direct_save_load_pair_close(&pair));assert(!unlinkat(profile,"game.srm",0));
 f=openat(parent,"battery.rtc",O_WRONLY|O_CREAT|O_EXCL,0600);assert(f>=0&&write(f,"clock",5)==5&&!close(f));
 assert(!unlinkat(parent,"battery.srm",0));
 assert(!hc_direct_load_pair(&pair,parent,profile,geteuid(),"game.srm","game.rtc"));
 assert(!pair.sram_present&&pair.clock_present);expect_file(profile,"game.rtc","clock");
 assert(!hc_direct_save_load_pair_close(&pair));assert(!unlinkat(profile,"game.rtc",0));assert(!unlinkat(parent,"battery.rtc",0));
 assert(!close(profile)&&!unlinkat(parent,"profile",AT_REMOVEDIR)&&!close(parent)&&!rmdir(root));return 0;
}
