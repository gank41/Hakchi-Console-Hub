#define _POSIX_C_SOURCE 200809L
#include "ram-menu-lifecycle.h"
#include <errno.h>
#include <stddef.h>
#include <string.h>
#include <unistd.h>
int hc_ram_menu_lifecycle_record(int fd,HCRAMMenuLifecycleEvent event){
 static const char *const names[]={"OWNER_START\n","POWER_READY\n","WAIT_BEGIN\n","WAIT_DONE\n",
  "GAME_STARTED\n","SIGNAL_RECEIVED\n","TRANSITION_BEGIN\n","GAME_REAPED\n",
  "TRANSITION_FINISH\n","POWER_OFF\n","FAILURE\n","OWNER_RETURN\n",
  "ARGUMENTS_FAILED\n","TERM_SETUP_FAILED\n"};
 if(fd<3 || event<0 || (size_t)event>=sizeof names/sizeof names[0]){errno=EINVAL;return -1;}
 const char *s=names[event];size_t n=strlen(s),done=0;
 while(done<n){ssize_t k=write(fd,s+done,n-done);if(k<0&&errno==EINTR)continue;if(k<=0)return -1;done+=(size_t)k;}
 return 0;
}
