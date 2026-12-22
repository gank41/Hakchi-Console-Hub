#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "trial_profile_inspector.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#if defined(HC_TRIAL_PROFILE_TEST_INJECT) && defined(__arm__)
#error "Test hooks cannot be used on the console"
#endif

static int nonce_valid(const char *s) {
 if(!s || strlen(s)!=36)return 0;
 for(size_t i=0;i<36;i++) {
  if(i==8 || i==13 || i==18 || i==23){if(s[i]!='-')return 0;}
  else if(!((s[i]>='0'&&s[i]<='9')||(s[i]>='A'&&s[i]<='F')))return 0;
 }
 return 1;
}
static int equal_directory(const struct stat *held,const struct stat *named,uid_t owner,dev_t device) {
 return S_ISDIR(held->st_mode) && S_ISDIR(named->st_mode) && held->st_dev==device &&
  held->st_dev==named->st_dev && held->st_ino==named->st_ino &&
  held->st_uid==owner && named->st_uid==owner && held->st_mode==named->st_mode &&
  !(held->st_mode&0022);
}
static int open_checked_child(int parent,const char *name,uid_t owner,dev_t device) {
 int child=openat(parent,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
 if(child<0)return -1;
 struct stat held,named;
 if(fstat(child,&held)||fstatat(parent,name,&named,AT_SYMLINK_NOFOLLOW)){
  int saved=errno;close(child);errno=saved;return -1;
 }
 if(!equal_directory(&held,&named,owner,device)){close(child);errno=ESTALE;return -1;}
 return child;
}
int hc_trial_profile_inspect(int tempfd, const char *nonce, uid_t owner, bool descriptor_save, HCTrialSRAMObservation *out) {
 struct stat base,g,p,named;int game=-1,profile=-1,result=-1,saved;
 HCTrialSRAMObservation observation;char name[80];
 int flags=fcntl(tempfd,F_GETFD);
 if(!out || owner!=geteuid() || !nonce_valid(nonce) || flags<0 || !(flags&FD_CLOEXEC) ||
    fstat(tempfd,&base) || !S_ISDIR(base.st_mode)){errno=EINVAL;return -1;}
 int n=snprintf(name,sizeof name,"swifthakchi-hakchi-game-%s",nonce);
 if(n<=0 || (size_t)n>=sizeof name){errno=EINVAL;return -1;}
 game=open_checked_child(tempfd,name,owner,base.st_dev);if(game<0)goto done;
 profile=open_checked_child(game,"profile",owner,base.st_dev);if(profile<0)goto done;
 if(hc_trial_sram_observe(profile,owner,descriptor_save,&observation))goto done;
#ifdef HC_TRIAL_PROFILE_TEST_INJECT
 {extern void hc_trial_profile_test_hook(void);hc_trial_profile_test_hook();}
#endif
 if(fstat(game,&g)||fstat(profile,&p)||fstatat(tempfd,name,&named,AT_SYMLINK_NOFOLLOW))goto done;
 if(!equal_directory(&g,&named,owner,base.st_dev)){errno=ESTALE;goto done;}
 if(fstatat(game,"profile",&named,AT_SYMLINK_NOFOLLOW))goto done;
 if(!equal_directory(&p,&named,owner,base.st_dev)){errno=ESTALE;goto done;}
 result=0;
done:
 saved=result ? errno : 0;
 if(profile>=0 && close(profile)){if(!saved)saved=errno;result=-1;}
 if(game>=0 && close(game)){if(!saved)saved=errno;result=-1;}
 if(result==0)*out=observation;else errno=saved?saved:EIO;
 return result;
}
