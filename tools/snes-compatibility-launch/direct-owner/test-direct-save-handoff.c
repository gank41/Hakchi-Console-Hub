#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-handoff.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

int hc_test_pre_rename_failure=0, hc_test_post_rename_failure=0;
static int mutate_during_read=0;
ssize_t hc_direct_test_handoff_pread(int fd,void *data,size_t count,off_t offset) {
 ssize_t n=pread(fd,data,count,offset);
 if(n>0 && mutate_during_read){
  mutate_during_read=0;
  assert(pwrite(fd,"X",1,0)==1);
  struct timespec times[2]={{.tv_sec=10},{.tv_sec=10}};
  assert(!futimens(fd,times));
 }
 return n;
}

static int ended(int success) {
 pid_t pid=fork();assert(pid>=0);
 if(!pid){if(success)_exit(0);raise(SIGTERM);_exit(99);}
 int status;assert(waitpid(pid,&status,0)==pid);return status;
}
static void expect_file(int directory,const char *name,const char *value) {
 char contents[32]={0};int fd=openat(directory,name,O_RDONLY|O_NOFOLLOW);assert(fd>=0);
 assert(read(fd,contents,sizeof contents-1)==(ssize_t)strlen(value));
 assert(!strcmp(contents,value));assert(!close(fd));
}
int main(void) {
 char path[]="/tmp/hc-direct-save-XXXXXXXX";assert(mkdtemp(path));
 int parent=open(path,O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(parent>=0);
 int prior=openat(parent,"battery.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(prior>=0);
 assert(write(prior,"old",3)==3);assert(!close(prior));
 int source=openat(parent,"ram.srm",O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC,0600);assert(source>=0);
 assert(write(source,"new progress",12)==12);
 char identity[1024],workspace[44]={0};HCAutosaveTarget target=HC_AUTOSAVE_TARGET_INITIALIZER;assert(snprintf(identity,sizeof identity,"%s/battery.srm",path)>0);
 uint8_t nonce[16]={1};
 errno=0;assert(hc_direct_save_handoff(parent,source,geteuid(),identity,nonce,ended(0),&target,workspace)<0);
 expect_file(parent,"battery.srm","old");assert(!workspace[0]);
 prior=openat(parent,"battery.srm",O_RDONLY|O_CLOEXEC);assert(prior>=0);
 assert(hc_direct_save_handoff(parent,prior,geteuid(),identity,nonce,ended(1),&target,workspace)<0);
 assert(!close(prior));expect_file(parent,"battery.srm","old");assert(!workspace[0]);
 assert(!fchmod(source,0644));assert(hc_direct_save_handoff(parent,source,geteuid(),identity,nonce,ended(1),&target,workspace)<0);
 assert(!fchmod(source,0600));assert(!workspace[0]);
 assert(!ftruncate(source,131073));assert(hc_direct_save_handoff(parent,source,geteuid(),identity,nonce,ended(1),&target,workspace)<0);
 assert(!ftruncate(source,12));assert(!workspace[0]);
 mutate_during_read=1;
 assert(hc_direct_save_handoff(parent,source,geteuid(),identity,nonce,ended(1),&target,workspace)<0);
 expect_file(parent,"battery.srm","old");assert(!workspace[0]);
 assert(pwrite(source,"new progress",12,0)==12);
 char incorrect[1024];assert(snprintf(incorrect,sizeof incorrect,"%s/other.srm",path)>0);
 assert(hc_direct_save_handoff(parent,source,geteuid(),incorrect,nonce,ended(1),&target,workspace)<0);
 expect_file(parent,"battery.srm","old");memset(workspace,0,sizeof workspace);
 nonce[0]=2;hc_test_pre_rename_failure=1;
 assert(hc_direct_save_handoff(parent,source,geteuid(),identity,nonce,ended(1),&target,workspace)==-3);
 hc_test_pre_rename_failure=0;expect_file(parent,"battery.srm","old");
 assert(target.ready && !hc_autosave_target_close(&target));
 int recovery=openat(parent,workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(recovery>=0);
 expect_file(recovery,"previous","old");expect_file(recovery,"save.tmp","new progress");
 assert(!unlinkat(recovery,"previous",0));assert(!unlinkat(recovery,"save.tmp",0));assert(!close(recovery));
 assert(!unlinkat(parent,workspace,AT_REMOVEDIR));memset(workspace,0,sizeof workspace);nonce[0]=1;
 assert(!hc_direct_save_handoff(parent,source,geteuid(),identity,nonce,ended(1),&target,workspace));
 assert(target.ready);target.busy=1;assert(hc_autosave_target_close(&target)<0 && target.ready);
 target.busy=0;assert(!hc_autosave_target_close(&target) && !target.ready);
 expect_file(parent,"battery.srm","new progress");
 assert(!strncmp(workspace,"checkpoint-",11));
 recovery=openat(parent,workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(recovery>=0);
 expect_file(recovery,"previous","old");
 char first_workspace[44];memcpy(first_workspace,workspace,sizeof first_workspace);assert(!close(recovery));
 memset(workspace,0,sizeof workspace);nonce[0]=3;assert(!ftruncate(source,0));assert(pwrite(source,"latest",6,0)==6);
 hc_test_post_rename_failure=1;
 assert(hc_direct_save_handoff(parent,source,geteuid(),identity,nonce,ended(1),&target,workspace)==-2);
 hc_test_post_rename_failure=0;expect_file(parent,"battery.srm","latest");
 assert(target.ready && !hc_autosave_target_close(&target));
 recovery=openat(parent,workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(recovery>=0);
 expect_file(recovery,"previous","new progress");
 assert(!unlinkat(recovery,"previous",0));assert(!close(recovery));assert(!unlinkat(parent,workspace,AT_REMOVEDIR));
 recovery=openat(parent,first_workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(recovery>=0);
 expect_file(recovery,"previous","old");assert(!unlinkat(recovery,"previous",0));assert(!close(recovery));
 assert(!unlinkat(parent,first_workspace,AT_REMOVEDIR));
 assert(!close(source));assert(!unlinkat(parent,"ram.srm",0));assert(!unlinkat(parent,"battery.srm",0));
 assert(!close(parent));assert(!rmdir(path));return 0;
}
