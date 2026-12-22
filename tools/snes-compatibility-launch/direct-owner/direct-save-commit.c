#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-commit.h"
#include "direct-save-pair.h"
#include "mbedtls/sha256.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(HC_DIRECT_COMMIT_TESTING) && defined(__arm__)
#error "Commit check fault injection is host-only"
#endif
#ifdef HC_DIRECT_COMMIT_TESTING
extern int hc_direct_commit_test_close(int);
#define close_descriptor hc_direct_commit_test_close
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
static int same_dir(const struct stat *a,const struct stat *b){return S_ISDIR(a->st_mode)&&S_ISDIR(b->st_mode)&&a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_mode==b->st_mode&&a->st_uid==b->st_uid;}
static int same_file(const struct stat *a,const struct stat *b){return S_ISREG(a->st_mode)&&S_ISREG(b->st_mode)&&a->st_dev==b->st_dev&&a->st_ino==b->st_ino&&a->st_mode==b->st_mode&&a->st_uid==b->st_uid&&a->st_nlink==b->st_nlink&&a->st_size==b->st_size&&HC_MTIME(*a).tv_sec==HC_MTIME(*b).tv_sec&&HC_MTIME(*a).tv_nsec==HC_MTIME(*b).tv_nsec&&HC_CTIME(*a).tv_sec==HC_CTIME(*b).tv_sec&&HC_CTIME(*a).tv_nsec==HC_CTIME(*b).tv_nsec;}
static int close_owned(int *slot){if(*slot<0)return 0;int fd=*slot;*slot=-1;if(!close_descriptor(fd))return 0;int e=errno;errno=0;if(fcntl(fd,F_GETFD)!=-1||errno!=EBADF)*slot=fd;errno=e?e:EIO;return -1;}
int hc_direct_commit_close(HCDirectCommitCheck *s){if(!s){errno=EINVAL;return -1;}if(close_owned(&s->scan)||close_owned(&s->expected)||close_owned(&s->marker)||close_owned(&s->workspace))return -1;return 0;}
static int nonce_for_name(const char *s,uint8_t out[16]){
 if(!s||strnlen(s,44)!=43||memcmp(s,"checkpoint-",11))return -1;unsigned any=0;
 for(size_t i=0;i<16;i++){unsigned v=0;for(size_t j=0;j<2;j++){char c=s[11+2*i+j];if(c>='0'&&c<='9')v=(v<<4)+(unsigned)(c-'0');else if(c>='a'&&c<='f')v=(v<<4)+(unsigned)(c-'a'+10);else return -1;}out[i]=(uint8_t)v;any|=v;}
 return any?0:-1;
}
int hc_direct_commit_encode(const HCLaunchRequest *r,const uint8_t nonce[16],const void *bundle,size_t length,unsigned char out[HC_DIRECT_COMMIT_BYTES]){
 unsigned char result[HC_DIRECT_COMMIT_BYTES]={0};HCDirectSavePairView view={0};unsigned nonzero=0;
 if(!r||!nonce||!bundle||!out||hc_direct_pair_decode(bundle,length,r,&view)||view.request.epoch!=r->epoch||memcmp(view.request.session,r->session,16)){errno=EINVAL;return -1;}
 for(size_t i=0;i<16;i++)nonzero|=nonce[i];if(!nonzero){errno=EINVAL;return -1;}
 memcpy(result,"HCCMT1\0\0",8);memcpy(result+8,nonce,16);
 if(mbedtls_sha256(bundle,length,result+24,0)||mbedtls_sha256(result,56,result+56,0)){errno=EIO;return -1;}
 memcpy(out,result,sizeof result);return 0;
}
static int open_regular(int dir,const char *name,uid_t owner,dev_t device,off_t minimum,off_t maximum,int *slot,struct stat *held){
 struct stat named;if(fstatat(dir,name,&named,AT_SYMLINK_NOFOLLOW)||!S_ISREG(named.st_mode)||named.st_uid!=owner||(named.st_mode&0777)!=0600||named.st_nlink!=1||named.st_dev!=device||named.st_size<minimum||named.st_size>maximum){errno=EACCES;return -1;}
 *slot=openat(dir,name,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);if(*slot<0)return -1;
 if(fstat(*slot,held)||!same_file(&named,held)){errno=EIO;return -1;}return 0;
}
static int read_all(int fd,unsigned char *out,size_t n){for(size_t p=0;p<n;){ssize_t x=pread(fd,out+p,n-p,(off_t)p);if(x<0&&errno==EINTR)continue;if(x<=0){errno=EIO;return -1;}p+=(size_t)x;}return 0;}
int hc_direct_commit_check(HCDirectCommitCheck *s,HCDirectSaveBinding *binding,const char *workspace){
 struct stat root,named,dir,marker,expected,again,previous;uint8_t nonce[16];unsigned char marker_bytes[HC_DIRECT_COMMIT_BYTES],computed[HC_DIRECT_COMMIT_BYTES],*bundle=NULL;int result=-1,saved=0;size_t length=0;
 if(!s||s->workspace!=-1||s->marker!=-1||s->expected!=-1||s->scan!=-1||!binding||nonce_for_name(workspace,nonce)||hc_direct_save_parent_recheck(binding)){errno=EINVAL;return -1;}
 int parent=binding->dirs[4];if(fstat(parent,&root)||fstatat(parent,workspace,&named,AT_SYMLINK_NOFOLLOW)||!S_ISDIR(named.st_mode)||named.st_uid!=binding->owner||(named.st_mode&0077)||named.st_dev!=root.st_dev){errno=EACCES;return -1;}
 s->workspace=openat(parent,workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(s->workspace<0)return -1;
 if(fstat(s->workspace,&dir)||!same_dir(&dir,&named))return -1;
 s->scan=openat(s->workspace,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(s->scan<0)return -1;DIR *stream=fdopendir(s->scan);if(!stream)return -1;
 int scan_error=0;unsigned count=0;for(;;){errno=0;struct dirent *e=readdir(stream);if(!e){if(errno)scan_error=errno;break;}if(++count>16){scan_error=EOVERFLOW;break;}
  if(!strcmp(e->d_name,".")||!strcmp(e->d_name,"..")||!strcmp(e->d_name,"expected.bundle")||!strcmp(e->d_name,"commit.ok")||!strcmp(e->d_name,"previous"))continue;scan_error=EBUSY;break;}
 if(!closedir(stream))s->scan=-1;else{int e=errno?errno:EIO;errno=0;if(fcntl(s->scan,F_GETFD)==-1&&errno==EBADF)s->scan=-1;if(!scan_error)scan_error=e;}
 if(scan_error){errno=scan_error;return -1;}
 if(!fstatat(s->workspace,"previous",&previous,AT_SYMLINK_NOFOLLOW)){
  if(!S_ISREG(previous.st_mode)||previous.st_uid!=binding->owner||(previous.st_mode&0022)||previous.st_nlink!=1||previous.st_dev!=root.st_dev||previous.st_size<0||previous.st_size>HC_DIRECT_PAIR_MAX){errno=EACCES;return -1;}
 }else if(errno!=ENOENT)return -1;
 if(open_regular(s->workspace,"commit.ok",binding->owner,root.st_dev,HC_DIRECT_COMMIT_BYTES,HC_DIRECT_COMMIT_BYTES,&s->marker,&marker)||
    open_regular(s->workspace,"expected.bundle",binding->owner,root.st_dev,HC_DIRECT_PAIR_HEADER,HC_DIRECT_PAIR_MAX,&s->expected,&expected))return -1;
 length=(size_t)expected.st_size;bundle=malloc(length);if(!bundle)return -1;
 if(read_all(s->marker,marker_bytes,sizeof marker_bytes)||read_all(s->expected,bundle,length))goto out;
 HCDirectSavePairView view={0};if(hc_direct_pair_decode(bundle,length,&binding->request,&view)||hc_direct_commit_encode(&view.request,nonce,bundle,length,computed)||memcmp(marker_bytes,computed,sizeof computed))goto out;
 if(fstat(s->marker,&again)||!same_file(&marker,&again)||fstatat(s->workspace,"commit.ok",&named,AT_SYMLINK_NOFOLLOW)||!same_file(&marker,&named)||
    fstat(s->expected,&again)||!same_file(&expected,&again)||fstatat(s->workspace,"expected.bundle",&named,AT_SYMLINK_NOFOLLOW)||!same_file(&expected,&named)||
    fstat(s->workspace,&again)||!same_dir(&dir,&again)||fstatat(parent,workspace,&named,AT_SYMLINK_NOFOLLOW)||!same_dir(&dir,&named)||hc_direct_save_parent_recheck(binding)){errno=EIO;goto out;}
 result=0;
out:
 saved=errno;memset(bundle,0,length);free(bundle);errno=saved;return result;
}

/* The caller owns the hierarchy exclusively. Compare the current snapshot to
 * retained, validated evidence; matching an older checkpoint does not prove
 * that the filesystem has not rolled back. */
int hc_direct_commit_matches(HCDirectCommitCheck *check,const unsigned char *bytes,size_t length,int *matches){
 struct stat before,after,named;unsigned char buffer[4096];size_t offset=0;int equal=1;
 if(!check||!bytes||!matches){errno=EINVAL;return -1;}
 if(fstat(check->expected,&before)||!S_ISREG(before.st_mode)||before.st_size<0){errno=EIO;return -1;}
 if((size_t)before.st_size!=length)equal=0;
 while(equal&&offset<length){size_t want=length-offset;if(want>sizeof buffer)want=sizeof buffer;
  ssize_t n=pread(check->expected,buffer,want,(off_t)offset);if(n<0&&errno==EINTR)continue;if(n<=0){errno=EIO;return -1;}
  if(memcmp(buffer,bytes+offset,(size_t)n))equal=0;offset+=(size_t)n;
 }
 if(fstat(check->expected,&after)||!same_file(&before,&after)||
    fstatat(check->workspace,"expected.bundle",&named,AT_SYMLINK_NOFOLLOW)||!same_file(&before,&named)){errno=EIO;return -1;}
 if(equal)*matches=1;return 0;
}
