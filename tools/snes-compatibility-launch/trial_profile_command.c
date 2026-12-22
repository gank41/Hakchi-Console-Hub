#define _GNU_SOURCE
#include "trial_profile_inspector.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#ifndef HC_TRIAL_COMMAND_TESTING
#include <sys/vfs.h>
#elif defined(__linux__)
#error "The test-only temporary root must not be used in a console build"
#endif
#include <unistd.h>

/* This is a RAM-trial diagnostic only. The caller must check that the
 * emulator and all save writers have stopped and bind the result to the
 * live session. A successful observation is not a durable-save receipt. */
static int uuid(const char *s) {
 if(!s||strlen(s)!=36)return 0;
 for(size_t i=0;i<36;i++){
  if(i==8||i==13||i==18||i==23){if(s[i]!='-')return 0;}
  else if(!((s[i]>='0'&&s[i]<='9')||(s[i]>='A'&&s[i]<='F')))return 0;
 }
 return 1;
}
int main(int argc,char **argv) {
 bool descriptor_save = argc == 4 && strcmp(argv[3], "--descriptor-save") == 0;
 if((argc != 3 && !descriptor_save) || !uuid(argv[1]) || !uuid(argv[2]))return 2;
#ifdef HC_TRIAL_COMMAND_TESTING
 const char *root=getenv("HC_PROFILE_TEST_ROOT");uid_t owner=geteuid();
 if(!root)return 2;
#else
 const char *root="/tmp";uid_t owner=0;
 if(getuid()!=0||geteuid()!=0)return 2;
#endif
 int tmp=open(root,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
 struct stat s;HCTrialSRAMObservation o;
 if(tmp<0)return 2;
 if(fstat(tmp,&s)||!S_ISDIR(s.st_mode)||s.st_uid!=owner){close(tmp);return 2;}
#ifndef HC_TRIAL_COMMAND_TESTING
 struct statfs fs;
 if(fstatfs(tmp,&fs)||(unsigned long)fs.f_type!=0x01021994UL){close(tmp);return 2;}
#endif
 if(hc_trial_profile_inspect(tmp,argv[1],owner,descriptor_save,&o)){
  close(tmp);return 2;
 }
 if(close(tmp))return 2;
 char digest[65];static const char h[]="0123456789abcdef";
 for(size_t i=0;i<32;i++){digest[2*i]=h[o.sha256[i]>>4];digest[2*i+1]=h[o.sha256[i]&15];}digest[64]='\0';
 if(printf("SWIFTHAKCHI_TRIAL_SRAM_OBSERVATION_V1\nNONCE=%s\nCHALLENGE=%s\nPRESENT=%d\nSIZE=%zu\nSHA256=%s\nEND\n",
           argv[1],argv[2],o.present,o.size,o.present?digest:"-")<0||fflush(stdout))return 2;
 return 0;
}
