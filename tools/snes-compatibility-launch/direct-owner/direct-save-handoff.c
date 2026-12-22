#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-handoff.h"
#include "autosave_target.h"
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#if defined(HC_DIRECT_SAVE_HANDOFF_TESTING) && defined(__arm__)
#error "Save handoff fault injection is host-only"
#endif
#ifdef HC_DIRECT_SAVE_HANDOFF_TESTING
extern ssize_t hc_direct_test_handoff_pread(int,void *,size_t,off_t);
#define read_source hc_direct_test_handoff_pread
#else
#define read_source pread
#endif

enum { HC_MAX_SRAM_BYTES = 131072 };
#if defined(__APPLE__)
#define HC_MTIME(x) ((x).st_mtimespec)
#define HC_CTIME(x) ((x).st_ctimespec)
#else
#define HC_MTIME(x) ((x).st_mtim)
#define HC_CTIME(x) ((x).st_ctim)
#endif

int hc_direct_save_handoff(int parent,int source,uid_t owner,const char *identity,
                           const uint8_t nonce[16],int status,HCAutosaveTarget *target,char workspace[44]) {
 struct stat before,after,destination;unsigned char *bytes=NULL;int result=-1,saved=0,nonzero=0;
 if(!target || target->ready || !workspace || workspace[0] || !nonce || !identity || !WIFEXITED(status) || WEXITSTATUS(status)!=0) {errno=EINVAL;return -1;}
 for(size_t i=0;i<16;i++)nonzero|=nonce[i];
 if(!nonzero || fstat(source,&before) || !S_ISREG(before.st_mode) || before.st_uid!=owner ||
    (before.st_mode&0077) || before.st_nlink!=1 || before.st_size<=0 || before.st_size>HC_MAX_SRAM_BYTES) {errno=EINVAL;return -1;}
 if(!fstatat(parent,"battery.srm",&destination,AT_SYMLINK_NOFOLLOW)) {
  if(!S_ISREG(destination.st_mode) || (before.st_dev==destination.st_dev && before.st_ino==destination.st_ino)){errno=EINVAL;return -1;}
 } else if(errno!=ENOENT) return -1;
 size_t length=(size_t)before.st_size;bytes=malloc(length);if(!bytes)return -1;
 size_t pos=0;
 while(pos<length){ssize_t n=read_source(source,bytes+pos,length-pos,(off_t)pos);if(n<0&&errno==EINTR)continue;if(n<=0){if(!n)errno=EIO;goto out;}pos+=(size_t)n;}
 if(fstat(source,&after)||before.st_dev!=after.st_dev||before.st_ino!=after.st_ino||before.st_size!=after.st_size||
    before.st_mode!=after.st_mode||before.st_uid!=after.st_uid||before.st_nlink!=after.st_nlink||
    HC_MTIME(before).tv_sec!=HC_MTIME(after).tv_sec||HC_MTIME(before).tv_nsec!=HC_MTIME(after).tv_nsec||
    HC_CTIME(before).tv_sec!=HC_CTIME(after).tv_sec||HC_CTIME(before).tv_nsec!=HC_CTIME(after).tv_nsec){errno=EIO;goto out;}
 /* Preparation can fail after creating a directory. Report its deterministic
  * name even on failure so it cannot be mistaken for safe-to-delete clutter. */
 static const char hex[]="0123456789abcdef";memcpy(workspace,"checkpoint-",11);
 for(size_t i=0;i<16;i++){workspace[11+2*i]=hex[nonce[i]>>4];workspace[12+2*i]=hex[nonce[i]&15];}workspace[43]=0;
 if(hc_autosave_target_prepare(target,parent,owner,nonce,identity,"battery.srm"))goto out;
 if(strcmp(workspace,target->workspace_name)){errno=EIO;goto out;}
 result=hc_autosave_target_write(target,identity,bytes,length);
out:
 saved=errno;memset(bytes,0,length);free(bytes);errno=saved;return result;
}
