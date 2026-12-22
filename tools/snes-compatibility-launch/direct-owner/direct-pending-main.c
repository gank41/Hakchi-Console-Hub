#define _POSIX_C_SOURCE 200809L
#include "direct-pending-command.h"
#include <fcntl.h>
#include <string.h>
#include <unistd.h>
/* The executable accepts no arbitrary paths. It only observes one selected
 * session beneath the standard profile root; no console state is modified. */
int main(int argc,char **argv){
 if(argc!=2||(strcmp(argv[1],"--observe-pending")&&strcmp(argv[1],"--list-pending")))return 2;
 const char *root="/var/lib/clover/profiles/0";
 int profiles=open(root,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(profiles<0)return 1;
 HCDirectPendingCommand state=HC_DIRECT_PENDING_COMMAND_INITIALIZER;
 int result=!strcmp(argv[1],"--list-pending")?hc_direct_pending_list(&state,profiles,root,STDIN_FILENO,STDOUT_FILENO):
  hc_direct_pending_observe(&state,profiles,root,STDIN_FILENO,STDOUT_FILENO);
 if(hc_direct_pending_command_close(&state)||close(profiles))return 1;return result?1:0;
}
