#include "ram-trial-power-state.h"
#include <errno.h>
#include <unistd.h>
int hc_ram_trial_power_state(int fd){
 char b[4];ssize_t n;unsigned attempts=0;
 do{n=read(fd,b,sizeof b);}while(n<0 && errno==EINTR && ++attempts<200);
 if((n==1 || (n==2 && b[1]=='\n')) && (b[0]=='0'||b[0]=='1'))return b[0]-'0';
 if(n>=0)errno=EINVAL;return -1;
}
