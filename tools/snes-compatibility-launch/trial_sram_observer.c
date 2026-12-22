#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "trial_sram_observer.h"
#include "mbedtls/sha256.h"
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#if defined(__APPLE__)
#define MT(x) ((x).st_mtimespec)
#define CT(x) ((x).st_ctimespec)
#else
#define MT(x) ((x).st_mtim)
#define CT(x) ((x).st_ctim)
#endif
#if defined(HC_TRIAL_SRAM_TEST_INJECT) && defined(__arm__)
#error "Test hooks cannot be used on the console"
#endif

static int same(const struct stat *a,const struct stat *b) {
 return a->st_dev==b->st_dev && a->st_ino==b->st_ino && a->st_size==b->st_size &&
  a->st_mode==b->st_mode && a->st_uid==b->st_uid && a->st_nlink==b->st_nlink &&
  MT(*a).tv_sec==MT(*b).tv_sec && MT(*a).tv_nsec==MT(*b).tv_nsec &&
  CT(*a).tv_sec==CT(*b).tv_sec && CT(*a).tv_nsec==CT(*b).tv_nsec;
}
static int digest(int fd,off_t size,uint8_t out[32]) {
 mbedtls_sha256_context h; unsigned char buf[4096]; off_t offset=0; int ok=1;
 mbedtls_sha256_init(&h); if(mbedtls_sha256_starts(&h,0))ok=0;
 while(ok && offset<size) {
  size_t want=(size_t)(size-offset); if(want>sizeof buf)want=sizeof buf;
  ssize_t n=pread(fd,buf,want,offset); if(n<0 && errno==EINTR)continue;
  if(n<=0 || mbedtls_sha256_update(&h,buf,(size_t)n))ok=0; else offset+=(off_t)n;
 }
 if(ok && mbedtls_sha256_finish(&h,out))ok=0;
 mbedtls_sha256_free(&h); if(!ok)errno=EIO; return ok?0:-1;
}
int hc_trial_sram_observe(int profile,uid_t owner, bool descriptor_save, HCTrialSRAMObservation *out) {
 const char *save_name = descriptor_save ? "200.srm" : "alien3.srm";
 struct stat dir,dir_after,before,held,after,named; HCTrialSRAMObservation result={0};
 uint8_t second[32]; int fd=-1,flags=fcntl(profile,F_GETFD),saved=0;
 if(!out || owner!=geteuid() || flags<0 || !(flags&FD_CLOEXEC) || fstat(profile,&dir) ||
    !S_ISDIR(dir.st_mode) || dir.st_uid!=owner || (dir.st_mode&0022)) { errno=EINVAL; return -1; }
 if(fstatat(profile,save_name,&before,AT_SYMLINK_NOFOLLOW)) {
  if(errno!=ENOENT) return -1;
#ifdef HC_TRIAL_SRAM_TEST_INJECT
  {extern void hc_trial_sram_test_hook(int);hc_trial_sram_test_hook(3);}
#endif
  if(fstatat(profile,save_name,&named,AT_SYMLINK_NOFOLLOW)==0 || errno!=ENOENT ||
     fstat(profile,&dir_after) || !same(&dir,&dir_after)) { errno=ESTALE; return -1; }
  *out=result; return 0;
 }
 if(!S_ISREG(before.st_mode) || before.st_uid!=owner || before.st_nlink!=1 || (before.st_mode&0022) ||
    before.st_dev!=dir.st_dev || before.st_size<=0 || before.st_size>128*1024) { errno=EINVAL; return -1; }
#ifdef HC_TRIAL_SRAM_TEST_INJECT
 {extern void hc_trial_sram_test_hook(int);hc_trial_sram_test_hook(1);}
#endif
 fd=openat(profile,save_name,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC); if(fd<0){if(errno==ENOENT)errno=ESTALE;return -1;}
 if(fstat(fd,&held))goto fail;
 if(!same(&before,&held)){errno=ESTALE;goto fail;}
 if(digest(fd,held.st_size,result.sha256))goto fail;
#ifdef HC_TRIAL_SRAM_TEST_INJECT
 {extern void hc_trial_sram_test_hook(int);hc_trial_sram_test_hook(2);}
#endif
 if(digest(fd,held.st_size,second))goto fail;
 if(memcmp(result.sha256,second,32)){errno=ESTALE;goto fail;}
 if(fstat(fd,&after))goto fail;
 if(fstatat(profile,save_name,&named,AT_SYMLINK_NOFOLLOW)){if(errno==ENOENT)errno=ESTALE;goto fail;}
 if(fstat(profile,&dir_after))goto fail;
 if(!same(&held,&after) || !same(&held,&named) || !same(&dir,&dir_after)){errno=ESTALE;goto fail;}
 result.present=1; result.size=(size_t)held.st_size;
 if(close(fd))return -1;
 *out=result; return 0;
fail: saved=errno; close(fd); errno=saved?saved:EIO; return -1;
}
