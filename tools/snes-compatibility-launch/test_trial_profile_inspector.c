#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "trial_profile_inspector.h"
#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef HC_TRIAL_PROFILE_TEST_INJECT
static int replace_profile=-1;
void hc_trial_profile_test_hook(void) {
 if(replace_profile<0)return;
 assert(renameat(replace_profile,"profile",replace_profile,"original-profile")==0);
 assert(mkdirat(replace_profile,"profile",0700)==0);
}
#endif
int main(void) {
 const char *nonce="01234567-89AB-CDEF-0123-456789ABCDEF";
 char path[]="/tmp/hc-trial-profile-XXXXXX"; assert(mkdtemp(path));
 int root=open(path,O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(root>=0);
 char game[100];assert(snprintf(game,sizeof game,"swifthakchi-hakchi-game-%s",nonce)>0);
 assert(mkdirat(root,game,0700)==0);
 int g=openat(root,game,O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(g>=0);
 assert(mkdirat(g,"profile",0700)==0);
 int p=openat(g,"profile",O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(p>=0);
 int f=openat(p,"alien3.srm",O_CREAT|O_EXCL|O_WRONLY|O_CLOEXEC,0600);
 assert(f>=0 && write(f,"abc",3)==3 && close(f)==0);
 HCTrialSRAMObservation out={0};
 assert(hc_trial_profile_inspect(root,nonce,geteuid(),false,&out)==0 && out.present && out.size==3);
#ifdef HC_TRIAL_PROFILE_TEST_INJECT
 replace_profile=g;out.present=17;
 assert(hc_trial_profile_inspect(root,nonce,geteuid(),false,&out)<0 && out.present==17);
 replace_profile=-1;
 assert(unlinkat(g,"profile",AT_REMOVEDIR)==0 && renameat(g,"original-profile",g,"profile")==0);
#endif
 assert(hc_trial_profile_inspect(root,"../../bad",geteuid(),false,&out)<0);
 assert(hc_trial_profile_inspect(root,"01234567-89ab-cdef-0123-456789abcdef",geteuid(),false,&out)<0);
 assert(fchmod(p,0777)==0 && hc_trial_profile_inspect(root,nonce,geteuid(),false,&out)<0 && fchmod(p,0700)==0);
 assert(unlinkat(p,"alien3.srm",0)==0 && close(p)==0 && unlinkat(g,"profile",AT_REMOVEDIR)==0);
 assert(symlinkat("/tmp",g,"profile")==0 && hc_trial_profile_inspect(root,nonce,geteuid(),false,&out)<0);
 assert(unlinkat(g,"profile",0)==0 && close(g)==0 && unlinkat(root,game,AT_REMOVEDIR)==0);
 assert(close(root)==0 && rmdir(path)==0); return 0;
}
