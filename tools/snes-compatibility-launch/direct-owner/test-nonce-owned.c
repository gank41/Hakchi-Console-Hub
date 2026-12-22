#define _DARWIN_C_SOURCE 1
#include "nonce-sequence.h"
#include <assert.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#ifdef __linux__
#include <sys/sysmacros.h>
#endif
#include <unistd.h>

static int close_mode,read_failure,stat_failure,last_fd=-1,opens;
long hc_test_kernel_random(void *out,size_t size,unsigned flags){(void)out;(void)size;(void)flags;errno=ENOSYS;return -1;}
int hc_test_kernel_open(const char *name,int flags){
 assert(!strcmp(name,"/dev/random")&&(flags&O_NONBLOCK)&&(flags&O_CLOEXEC));int p[2];assert(!pipe(p));assert(!close(p[1]));opens++;last_fd=p[0];return p[0];
}
int hc_test_kernel_fstat(int fd,struct stat *st){assert(fd==last_fd);if(stat_failure){errno=EACCES;return -1;}memset(st,0,sizeof *st);st->st_mode=S_IFCHR|0600;st->st_rdev=makedev(1,8);return 0;}
ssize_t hc_test_kernel_read(int fd,void *out,size_t size){assert(fd==last_fd);if(read_failure){errno=EAGAIN;return -1;}memset(out,0x42,size);return (ssize_t)size;}
int hc_test_kernel_close(int fd){assert(fd==last_fd);if(close_mode==1){errno=EIO;return -1;}if(close_mode==2){assert(!close(fd));errno=EIO;return -1;}return close(fd);}

int main(void){
 HCNonceSequence seq=HC_NONCE_SEQUENCE_INITIALIZER;HCNonceEntropyOwner owner=HC_NONCE_ENTROPY_OWNER_INITIALIZER;
 close_mode=1;errno=0;assert(hc_nonce_sequence_init_owned(&seq,&owner)<0&&errno==EIO);
 assert(!seq.active&&owner.fd==last_fd&&owner.close_errno==EIO&&fcntl(last_fd,F_GETFD)>=0);
 int count=opens;assert(hc_nonce_sequence_init_owned(&seq,&owner)<0&&opens==count);
 assert(hc_nonce_entropy_close(&owner)<0&&owner.fd==last_fd);
 int retained=owner.fd;close_mode=0;assert(!hc_nonce_entropy_close(&owner)&&owner.fd==-1);
 errno=0;assert(fcntl(retained,F_GETFD)<0&&errno==EBADF);
 close_mode=2;errno=0;assert(hc_nonce_sequence_init_owned(&seq,&owner)<0&&errno==EIO);
 assert(!seq.active&&owner.fd==-1&&owner.close_errno==EIO);assert(!hc_nonce_entropy_close(&owner));
 close_mode=1;stat_failure=1;errno=0;assert(hc_nonce_sequence_init_owned(&seq,&owner)<0&&errno==EACCES);
 assert(!seq.active&&owner.fd==last_fd&&owner.close_errno==EIO);
 close_mode=0;stat_failure=0;assert(!hc_nonce_entropy_close(&owner));
 close_mode=1;read_failure=1;errno=0;assert(hc_nonce_sequence_init_owned(&seq,&owner)<0&&errno==EAGAIN);
 assert(!seq.active&&owner.fd==last_fd&&owner.close_errno==EIO);
 close_mode=0;read_failure=0;assert(!hc_nonce_entropy_close(&owner));
 assert(!hc_nonce_sequence_init_owned(&seq,&owner)&&seq.active&&owner.fd==-1);
 uint8_t a[16],b[16];assert(!hc_nonce_sequence_next(&seq,a)&&!hc_nonce_sequence_next(&seq,b)&&memcmp(a,b,16));
 assert(!hc_nonce_sequence_destroy(&seq)&&!hc_nonce_entropy_close(&owner));return 0;
}
