#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-pair-recovery.h"
#include "direct-save-pair.h"
#include "mbedtls/sha256.h"
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(HC_DIRECT_PAIR_RECOVERY_TESTING) && defined(__arm__)
#error "Pair recovery fault injection is host-only"
#endif
#ifdef HC_DIRECT_PAIR_RECOVERY_TESTING
extern int hc_direct_pair_recovery_test_close(int);
#define close_descriptor hc_direct_pair_recovery_test_close
#else
#define close_descriptor close
#endif
#if defined(__APPLE__)
#define HC_MTIME(x) ((x).st_mtimespec)
#define HC_CTIME(x) ((x).st_ctimespec)
#else
#define HC_MTIME(x) ((x).st_mtim)
#define HC_CTIME(x) ((x).st_ctim)
#endif
static int checkpoint_name(const char *s){
 if(!s||strnlen(s,44)!=43||memcmp(s,"checkpoint-",11))return 0;int nonzero=0;
 for(size_t i=11;i<43;i++){char c=s[i];if(!((c>='0'&&c<='9')||(c>='a'&&c<='f')))return 0;if(c!='0')nonzero=1;}return nonzero;
}
static int same_dir(const struct stat *a,const struct stat *b){return S_ISDIR(a->st_mode)&&S_ISDIR(b->st_mode)&&a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_mode==b->st_mode&&a->st_uid==b->st_uid;}
static int same_file(const struct stat *a,const struct stat *b){
 return S_ISREG(a->st_mode)&&S_ISREG(b->st_mode)&&a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_mode==b->st_mode&&a->st_uid==b->st_uid&&a->st_nlink==b->st_nlink&&a->st_size==b->st_size&&
  HC_MTIME(*a).tv_sec==HC_MTIME(*b).tv_sec&&HC_MTIME(*a).tv_nsec==HC_MTIME(*b).tv_nsec&&HC_CTIME(*a).tv_sec==HC_CTIME(*b).tv_sec&&HC_CTIME(*a).tv_nsec==HC_CTIME(*b).tv_nsec;
}
static int close_owned(int *slot){if(*slot<0)return 0;int fd=*slot;*slot=-1;if(!close_descriptor(fd))return 0;int e=errno;errno=0;if(fcntl(fd,F_GETFD)!=-1||errno!=EBADF)*slot=fd;errno=e?e:EIO;return -1;}
int hc_direct_pair_recovery_close(HCDirectPairRecovery *s){if(!s){errno=EINVAL;return -1;}if(close_owned(&s->metadata)||close_owned(&s->file)||close_owned(&s->workspace))return -1;return 0;}
static int pending_nonce(const char *name,unsigned char nonce[16]){
 if(!name||strnlen(name,41)!=40||memcmp(name,"pending-",8))return -1;unsigned any=0;
 for(size_t i=0;i<16;i++){
  unsigned value=0;for(size_t j=0;j<2;j++){char c=name[8+2*i+j];
   if(!((c>='0'&&c<='9')||(c>='a'&&c<='f')))return -1;
   value=(value<<4)|(unsigned)(c<='9'?c-'0':c-'a'+10);}
  nonce[i]=(unsigned char)value;any|=value;
 }return any?0:-1;
}
int hc_direct_pending_collect(HCDirectPairRecovery *s,HCDirectSaveBinding *binding,const char *workspace,unsigned char output[HC_DIRECT_PENDING_BYTES]){
 struct stat parent,named,dir,file,held,again;unsigned char nonce[16],bytes[HC_DIRECT_PENDING_BYTES],sum[32],canonical[HC_LAUNCH_REQUEST_SIZE];HCLaunchRequest found;
 if(!s||s->workspace!=-1||s->file!=-1||s->metadata!=-1||!binding||!output||pending_nonce(workspace,nonce)||
    hc_direct_save_parent_recheck(binding)||hc_launch_request_encode(&binding->request,canonical)){errno=EINVAL;return -1;}
 int root=binding->dirs[4];
 if(fstat(root,&parent)||fstatat(root,workspace,&named,AT_SYMLINK_NOFOLLOW)||!S_ISDIR(named.st_mode)||
    named.st_uid!=binding->owner||(named.st_mode&0777)!=0700||named.st_dev!=parent.st_dev){errno=EACCES;return -1;}
 s->workspace=openat(root,workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(s->workspace<0)return -1;
 if(fstat(s->workspace,&dir)||!same_dir(&named,&dir)||fstatat(s->workspace,"session.pending",&file,AT_SYMLINK_NOFOLLOW)||
    !S_ISREG(file.st_mode)||file.st_uid!=binding->owner||(file.st_mode&0777)!=0600||file.st_nlink!=1||
    file.st_dev!=parent.st_dev||file.st_size!=HC_DIRECT_PENDING_BYTES){errno=EACCES;return -1;}
 s->file=openat(s->workspace,"session.pending",O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);if(s->file<0)return -1;
 if(fstat(s->file,&held)||!same_file(&file,&held)){errno=EIO;return -1;}
 for(size_t pos=0;pos<sizeof bytes;){ssize_t n=pread(s->file,bytes+pos,sizeof bytes-pos,(off_t)pos);
  if(n<0&&errno==EINTR)continue;if(n<=0){errno=EIO;return -1;}pos+=(size_t)n;}
 if(memcmp(bytes,"HCPEND1\0",8)||hc_launch_request_decode(bytes+8,HC_LAUNCH_REQUEST_SIZE,&found)||
    strcmp(found.game,binding->request.game)||strcmp(found.digest,binding->request.digest)||memcmp(bytes+115,nonce,16)||
    mbedtls_sha256(bytes,131,sum,0)||memcmp(bytes+131,sum,32)||fstat(s->file,&again)||!same_file(&held,&again)||
    fstatat(s->workspace,"session.pending",&file,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&file)||
    fstat(s->workspace,&again)||!same_dir(&dir,&again)||fstatat(root,workspace,&named,AT_SYMLINK_NOFOLLOW)||!same_dir(&dir,&named)||
    hc_direct_save_parent_recheck(binding)){errno=EIO;return -1;}
 memcpy(output,bytes,sizeof bytes);return 0;
}
static int verify_uncertain(HCDirectPairRecovery *s,HCDirectSaveBinding *binding,const char *workspace,const void *bundle,size_t size,HCDirectUncertainView *result){
 unsigned char meta[HC_DIRECT_UNCERTAIN_BYTES],nonce[16];struct stat named,held,again,dir;HCDirectUncertainView view={0};
 for(size_t i=0;i<16;i++){char a=workspace[11+2*i],b=workspace[12+2*i];
  nonce[i]=(unsigned char)(((a<='9'?a-'0':a-'a'+10)<<4)|(b<='9'?b-'0':b-'a'+10));}
 if(fstat(s->workspace,&dir)||fstatat(s->workspace,"uncertain.meta",&named,AT_SYMLINK_NOFOLLOW)||!S_ISREG(named.st_mode)||named.st_uid!=binding->owner||
    (named.st_mode&0077)||named.st_nlink!=1||named.st_dev!=dir.st_dev||named.st_size!=HC_DIRECT_UNCERTAIN_BYTES){errno=EACCES;return -1;}
 s->metadata=openat(s->workspace,"uncertain.meta",O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);if(s->metadata<0)return -1;
 if(fstat(s->metadata,&held)||!same_file(&named,&held)){errno=EIO;return -1;}
 for(size_t pos=0;pos<sizeof meta;){ssize_t n=pread(s->metadata,meta+pos,sizeof meta-pos,(off_t)pos);
  if(n<0&&errno==EINTR)continue;if(n<=0){errno=EIO;return -1;}pos+=(size_t)n;}
 if(hc_direct_uncertain_decode(meta,sizeof meta,&binding->request,nonce,bundle,size,&view)||
    fstat(s->metadata,&again)||!same_file(&held,&again)||
    fstatat(s->workspace,"uncertain.meta",&named,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&named)){errno=EIO;return -1;}
 if(result)*result=view;return 0;
}
int hc_direct_uncertain_collect_empty(HCDirectPairRecovery *s,HCDirectSaveBinding *binding,const char *workspace,HCDirectUncertainView *out){
 struct stat parent,named,dir,again;HCDirectUncertainView view={0};
 if(!s||s->workspace!=-1||s->file!=-1||s->metadata!=-1||!binding||!checkpoint_name(workspace)||!out||hc_direct_save_parent_recheck(binding)){errno=EINVAL;return -1;}
 int root=binding->dirs[4];
 if(fstat(root,&parent)||fstatat(root,workspace,&named,AT_SYMLINK_NOFOLLOW)||!S_ISDIR(named.st_mode)||
    named.st_uid!=binding->owner||(named.st_mode&0077)||named.st_dev!=parent.st_dev){errno=EACCES;return -1;}
 s->workspace=openat(root,workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(s->workspace<0)return -1;
 if(fstat(s->workspace,&dir)||!same_dir(&named,&dir)){errno=EIO;return -1;}
 if(!fstatat(s->workspace,"uncertain.bundle",&named,AT_SYMLINK_NOFOLLOW)||errno!=ENOENT){errno=EIO;return -1;}
 if(verify_uncertain(s,binding,workspace,NULL,0,&view)||view.observed||
    fstat(s->workspace,&again)||!same_dir(&dir,&again)||fstatat(root,workspace,&named,AT_SYMLINK_NOFOLLOW)||!same_dir(&dir,&named)||
    hc_direct_save_parent_recheck(binding)){errno=EIO;return -1;}
 if(!fstatat(s->workspace,"uncertain.bundle",&named,AT_SYMLINK_NOFOLLOW)||errno!=ENOENT){errno=EIO;return -1;}
 *out=view;return 0;
}
static int collect_pair(HCDirectPairRecovery *s,HCDirectSaveBinding *binding,const char *workspace,int staged,void *output,size_t capacity,size_t *length,HCDirectUncertainView *observation){
 struct stat parent,named,dir,file,held,again;unsigned char *copy=NULL;int result=-1,saved=0;size_t size=0,pos=0;
 HCDirectUncertainView checked={0};
 if(!s||s->workspace!=-1||s->file!=-1||s->metadata!=-1||!binding||!checkpoint_name(workspace)||(staged<0||staged>4)||!output||!length||hc_direct_save_parent_recheck(binding)){errno=EINVAL;return -1;}
 int root=binding->dirs[4];const char *name=staged==4?"uncertain.bundle":staged==3?"battery.bundle":staged==2?"expected.bundle":staged==1?"save.tmp":"previous";
 if(fstat(root,&parent)||fstatat(root,workspace,&named,AT_SYMLINK_NOFOLLOW)||!S_ISDIR(named.st_mode)||named.st_uid!=binding->owner||(named.st_mode&0077)||named.st_dev!=parent.st_dev){errno=EACCES;return -1;}
 s->workspace=openat(root,workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(s->workspace<0)return -1;
 int source_dir=staged==3?root:s->workspace;
 if(fstat(s->workspace,&dir)||!same_dir(&named,&dir)||fstatat(source_dir,name,&file,AT_SYMLINK_NOFOLLOW)||!S_ISREG(file.st_mode)||file.st_uid!=binding->owner||
    (file.st_mode&0022)||file.st_nlink<1||file.st_nlink>((staged==1||staged==2||staged==4)?1:2)||file.st_dev!=parent.st_dev||file.st_size<HC_DIRECT_PAIR_HEADER||file.st_size>HC_DIRECT_PAIR_MAX){errno=EACCES;return -1;}
 size=(size_t)file.st_size;if(size>capacity){errno=ENOSPC;return -1;}
 s->file=openat(source_dir,name,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);if(s->file<0)return -1;
 if(fstat(s->file,&held)||!same_file(&file,&held)){errno=EIO;return -1;}
 copy=malloc(size);if(!copy)return -1;
 while(pos<size){ssize_t n=pread(s->file,copy+pos,size-pos,(off_t)pos);if(n<0&&errno==EINTR)continue;if(n<=0){errno=EIO;goto out;}pos+=(size_t)n;}
 HCDirectSavePairView view={0};
 if(hc_direct_pair_decode(copy,size,&binding->request,&view)||(staged==4&&verify_uncertain(s,binding,workspace,copy,size,&checked))||fstat(s->file,&again)||!same_file(&held,&again)||
    fstatat(source_dir,name,&file,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&file)||fstat(s->workspace,&again)||!same_dir(&dir,&again)||
    fstatat(root,workspace,&named,AT_SYMLINK_NOFOLLOW)||!same_dir(&dir,&named)||hc_direct_save_parent_recheck(binding)){errno=EIO;goto out;}
 memcpy(output,copy,size);*length=size;if(observation)*observation=checked;result=0;
out:
 saved=errno;memset(copy,0,size);free(copy);errno=saved;return result;
}
int hc_direct_pair_collect(HCDirectPairRecovery *s,HCDirectSaveBinding *binding,const char *workspace,int staged,void *output,size_t capacity,size_t *length){
 return collect_pair(s,binding,workspace,staged,output,capacity,length,NULL);
}
int hc_direct_uncertain_collect_pair(HCDirectPairRecovery *s,HCDirectSaveBinding *binding,const char *workspace,void *output,size_t capacity,size_t *length,HCDirectUncertainView *observation){
 if(!observation){errno=EINVAL;return -1;}
 return collect_pair(s,binding,workspace,4,output,capacity,length,observation);
}
