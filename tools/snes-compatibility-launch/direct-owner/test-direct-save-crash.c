#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-handoff.h"
#include "direct-save-inventory.h"
#include <assert.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

/* The publisher invokes this test-only hook after rename but before directory
 * sync. Abrupt process exit is not a simulation of physical power loss. */
void hc_test_after_autosave_rename(int fd){(void)fd;_exit(77);}
#ifdef HC_DIRECT_CRASH_BEFORE_RENAME
int hc_direct_test_renameat(int olddir,const char *oldname,int newdir,const char *newname){(void)olddir;(void)oldname;(void)newdir;(void)newname;_exit(76);}
#endif
static void expect_file(int dir,const char *name,const char *expected){
 char b[32]={0};int fd=openat(dir,name,O_RDONLY|O_NOFOLLOW);assert(fd>=0);
 assert(read(fd,b,sizeof b-1)==(ssize_t)strlen(expected));assert(!strcmp(b,expected));assert(!close(fd));
}
static int folder(int parent,const char *name){assert(!mkdirat(parent,name,0700));int fd=openat(parent,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(fd>=0);return fd;}
int main(void){
 static const char digest[]="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
 char root[]="/tmp/hc-save-crash-XXXXXXXX",canonical[1024];assert(mkdtemp(root)&&realpath(root,canonical));int profiles=open(canonical,O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(profiles>=0);
 int game=folder(profiles,"CLV-U-ABCDE"),hakchi=folder(game,"hakchi"),engine=folder(hakchi,HC_DIRECT_SAVE_ENGINE),directory=folder(engine,digest);
 assert(!close(directory)&&!close(engine)&&!close(hakchi)&&!close(game));
 HCLaunchRequest request={.game="CLV-U-ABCDE",.session={1},.epoch=1};memcpy(request.digest,digest,sizeof digest);
 HCDirectSaveBinding binding=HC_DIRECT_SAVE_BINDING_INITIALIZER;assert(!hc_direct_save_parent_prepare(&binding,profiles,canonical,&request,geteuid()));int parent=binding.dirs[4];
 int fd=openat(parent,"battery.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"old",3)==3&&!close(fd));
 fd=openat(parent,"ram.srm",O_RDWR|O_CREAT|O_EXCL|O_CLOEXEC,0600);assert(fd>=0&&write(fd,"new",3)==3);
 uint8_t nonce[16]={1};
 pid_t child=fork();assert(child>=0);if(!child){HCAutosaveTarget target=HC_AUTOSAVE_TARGET_INITIALIZER;char workspace[44]={0};
  (void)hc_direct_save_handoff(parent,fd,geteuid(),binding.identity,nonce,0,&target,workspace);_exit(78);}
 int status;assert(waitpid(child,&status,0)==child && WIFEXITED(status));
 /* Reconstruct the game-specific parent from the retained request instead of
  * relying on the original process's directory binding. */
 assert(!hc_direct_save_binding_close(&binding));HCDirectSaveBinding recovery=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 assert(!hc_direct_save_parent_prepare(&recovery,profiles,canonical,&request,geteuid()));parent=recovery.dirs[4];
#ifdef HC_DIRECT_CRASH_BEFORE_RENAME
 assert(WEXITSTATUS(status)==76);expect_file(parent,"battery.srm","old");
#else
 assert(WEXITSTATUS(status)==77);expect_file(parent,"battery.srm","new");
#endif
 const char *workspace="checkpoint-01000000000000000000000000000000";
 int checkpoint=openat(parent,workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(checkpoint>=0);expect_file(checkpoint,"previous","old");
 HCDirectSaveInventory inventory=HC_DIRECT_SAVE_INVENTORY_INITIALIZER;HCDirectSaveCheckpoint record[1];HCDirectSaveInventorySummary summary;size_t count=0;
 assert(!hc_direct_save_inventory(&inventory,&recovery,record,1,&count,&summary)&&count==1&&summary.current_present);
 assert(!strcmp(record[0].workspace,workspace)&&record[0].previous_present&&record[0].previous_bytes==3);
#ifdef HC_DIRECT_CRASH_BEFORE_RENAME
 assert(record[0].previous_is_current&&record[0].staged_present&&record[0].staged_bytes==3);
 expect_file(checkpoint,"save.tmp","new");assert(!unlinkat(checkpoint,"save.tmp",0));
#else
 assert(!record[0].previous_is_current&&!record[0].staged_present);
#endif
 assert(!unlinkat(checkpoint,"previous",0)&&!close(checkpoint));assert(!unlinkat(parent,workspace,AT_REMOVEDIR));
 assert(!close(fd)&&!unlinkat(parent,"ram.srm",0)&&!unlinkat(parent,"battery.srm",0));assert(!hc_direct_save_binding_close(&recovery));
 game=openat(profiles,"CLV-U-ABCDE",O_RDONLY|O_DIRECTORY|O_NOFOLLOW);hakchi=openat(game,"hakchi",O_RDONLY|O_DIRECTORY|O_NOFOLLOW);engine=openat(hakchi,HC_DIRECT_SAVE_ENGINE,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);
 assert(game>=0&&hakchi>=0&&engine>=0);assert(!unlinkat(engine,digest,AT_REMOVEDIR)&&!close(engine)&&!unlinkat(hakchi,HC_DIRECT_SAVE_ENGINE,AT_REMOVEDIR));
 assert(!close(hakchi)&&!unlinkat(game,"hakchi",AT_REMOVEDIR)&&!close(game)&&!unlinkat(profiles,"CLV-U-ABCDE",AT_REMOVEDIR)&&!close(profiles)&&!rmdir(root));return 0;
}
