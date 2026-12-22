#ifndef HC_DIRECT_TRIAL_PROFILE_H
#define HC_DIRECT_TRIAL_PROFILE_H
#include <errno.h>
#include <string.h>

/* Parse only the disposable profile layout used by the RAM-only trial. This
 * validates the name, not ownership, mounts, or directory identity. */
static inline int hc_direct_trial_profile_component(const char *path,char *out,size_t capacity){
 static const char prefix[]="/tmp/swifthakchi-hakchi-game-",suffix[]="/profile";
 const size_t before=sizeof prefix-1,after=sizeof suffix-1,uuid=36;
 if(!path||!out||strnlen(path,128)!=before+uuid+after||memcmp(path,prefix,before)||strcmp(path+before+uuid,suffix)||capacity<=before-5+uuid){errno=EINVAL;return -1;}
 int nonzero=0;
 for(size_t i=0;i<uuid;i++){
  char c=path[before+i];
  if(i==8||i==13||i==18||i==23){if(c!='-'){errno=EINVAL;return -1;}}
  else if(!((c>='0'&&c<='9')||(c>='a'&&c<='f')||(c>='A'&&c<='F'))){errno=EINVAL;return -1;}
  else if(c!='0')nonzero=1;
 }
 if(!nonzero){errno=EINVAL;return -1;}
 memcpy(out,path+5,before-5+uuid);out[before-5+uuid]=0;return 0;
}
#endif
