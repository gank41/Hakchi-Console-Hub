#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "trial_sram_observer.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static const unsigned char abc_sha[32] = {
 0xba,0x78,0x16,0xbf,0x8f,0x01,0xcf,0xea,0x41,0x41,0x40,0xde,0x5d,0xae,0x22,0x23,
 0xb0,0x03,0x61,0xa3,0x96,0x17,0x7a,0x9c,0xb4,0x10,0xff,0x61,0xf2,0x00,0x15,0xad
};
static const unsigned char boundary_sha[32] = {
 0xb4,0x4f,0xfb,0x72,0xfc,0xc2,0x59,0x67,0x6b,0xd8,0x04,0x95,0xfe,0xf1,0xb4,0x4b,
 0x80,0x8c,0xa8,0xf1,0xff,0xe1,0xb1,0x70,0x6a,0x4d,0x79,0x11,0xb0,0xe3,0x1f,0x11
};
#ifdef HC_TRIAL_SRAM_TEST_INJECT
static int hook_directory=-1,hook_mode=0;
void hc_trial_sram_test_hook(int stage) {
 if(stage==2 && hook_mode==1) {
  assert(renameat(hook_directory,"alien3.srm",hook_directory,"previous")==0);
  int fd=openat(hook_directory,"alien3.srm",O_WRONLY|O_CREAT|O_EXCL,0600);
  assert(fd>=0 && write(fd,"abc",3)==3 && close(fd)==0);
 } else if(stage==2 && hook_mode==2) {
  int fd=openat(hook_directory,"alien3.srm",O_WRONLY);
  assert(fd>=0 && pwrite(fd,"xyz",3,0)==3 && close(fd)==0);
 } else if(stage==1 && (hook_mode==3 || hook_mode==4)) {
  assert(renameat(hook_directory,"alien3.srm",hook_directory,"previous")==0);
  if(hook_mode==3) assert(mkfifoat(hook_directory,"alien3.srm",0600)==0);
  else assert(symlinkat("previous",hook_directory,"alien3.srm")==0);
 } else if(stage==3 && hook_mode==5) {
  int fd=openat(hook_directory,"alien3.srm",O_WRONLY|O_CREAT|O_EXCL,0600);
  assert(fd>=0 && write(fd,"abc",3)==3 && close(fd)==0);
 }
}
#endif
int main(void) {
 char path[]="/tmp/hc-trial-sram-XXXXXX"; assert(mkdtemp(path));
 int dir=open(path,O_RDONLY|O_DIRECTORY|O_CLOEXEC); assert(dir>=0);
 HCTrialSRAMObservation out={0};
 assert(hc_trial_sram_observe(dir,geteuid(),false,&out)==0 && !out.present);
 int fd=openat(dir,"alien3.srm",O_WRONLY|O_CREAT|O_EXCL,0600); assert(fd>=0 && write(fd,"abc",3)==3); assert(close(fd)==0);
 assert(hc_trial_sram_observe(dir,geteuid(),false,&out)==0 && out.present && out.size==3 && !memcmp(out.sha256,abc_sha,32));
 assert(hc_trial_sram_observe(dir,geteuid(),false,NULL)<0);
 assert(hc_trial_sram_observe(dir,(uid_t)(geteuid()+1),false,&out)<0);
 assert(fcntl(dir,F_SETFD,0)==0); assert(hc_trial_sram_observe(dir,geteuid(),false,&out)<0); assert(fcntl(dir,F_SETFD,FD_CLOEXEC)==0);
#ifdef HC_TRIAL_SRAM_TEST_INJECT
 hook_directory=dir; hook_mode=1;
 HCTrialSRAMObservation untouched={.present=99,.size=77};
 errno=ENOENT;
 assert(hc_trial_sram_observe(dir,geteuid(),false,&untouched)<0 && errno==ESTALE && untouched.present==99 && untouched.size==77);
 hook_mode=0; assert(unlinkat(dir,"alien3.srm",0)==0 && renameat(dir,"previous",dir,"alien3.srm")==0);
 hook_mode=2; assert(hc_trial_sram_observe(dir,geteuid(),false,&untouched)<0 && untouched.present==99);
 hook_mode=0;
 for(int mode=3;mode<=4;mode++) {
  hook_mode=mode; assert(hc_trial_sram_observe(dir,geteuid(),false,&untouched)<0 && untouched.present==99);
  hook_mode=0; assert(unlinkat(dir,"alien3.srm",0)==0 && renameat(dir,"previous",dir,"alien3.srm")==0);
 }
#endif
 assert(linkat(dir,"alien3.srm",dir,"hard",0)==0); assert(hc_trial_sram_observe(dir,geteuid(),false,&out)<0); assert(unlinkat(dir,"hard",0)==0);
 assert(unlinkat(dir,"alien3.srm",0)==0); assert(symlinkat("missing",dir,"alien3.srm")==0); assert(hc_trial_sram_observe(dir,geteuid(),false,&out)<0); assert(unlinkat(dir,"alien3.srm",0)==0);
 assert(mkfifoat(dir,"alien3.srm",0600)==0); assert(hc_trial_sram_observe(dir,geteuid(),false,&out)<0); assert(unlinkat(dir,"alien3.srm",0)==0);
#ifdef HC_TRIAL_SRAM_TEST_INJECT
 hook_mode=5; errno=0; assert(hc_trial_sram_observe(dir,geteuid(),false,&untouched)<0 && errno==ESTALE && untouched.present==99);
 hook_mode=0; assert(unlinkat(dir,"alien3.srm",0)==0);
#endif
 assert(chmod(path,0720)==0); assert(hc_trial_sram_observe(dir,geteuid(),false,&out)<0); assert(chmod(path,0700)==0);
 fd=openat(dir,"alien3.srm",O_WRONLY|O_CREAT|O_EXCL,0600); assert(fd>=0 && close(fd)==0); assert(hc_trial_sram_observe(dir,geteuid(),false,&out)<0);
 fd=openat(dir,"alien3.srm",O_WRONLY); assert(fd>=0); char block[4096]; memset(block,'a',sizeof block);
 for(int i=0;i<32;i++)assert(write(fd,block,sizeof block)==sizeof block); assert(close(fd)==0);
 assert(hc_trial_sram_observe(dir,geteuid(),false,&out)==0 && out.present && out.size==128*1024 && !memcmp(out.sha256,boundary_sha,32));
 fd=openat(dir,"alien3.srm",O_WRONLY); assert(fd>=0 && ftruncate(fd,128*1024+1)==0 && close(fd)==0); assert(hc_trial_sram_observe(dir,geteuid(),false,&out)<0);
 assert(unlinkat(dir,"alien3.srm",0)==0); assert(close(dir)==0); assert(rmdir(path)==0); return 0;
}
