#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-binding.h"
#include "mbedtls/sha256.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(HC_DIRECT_BINDING_TESTING) && defined(__arm__)
#error "Binding fault injection is host-only"
#endif
#ifdef HC_DIRECT_BINDING_TESTING
extern int hc_direct_test_binding_close(int);
extern int hc_direct_test_binding_sync(int);
extern int hc_direct_test_binding_mkdir(int,const char *,mode_t);
#define close_descriptor hc_direct_test_binding_close
#define sync_directory hc_direct_test_binding_sync
#define create_directory hc_direct_test_binding_mkdir
#else
#define close_descriptor close
#define sync_directory fsync
#define create_directory mkdirat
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
static int valid_dir(const struct stat *s,uid_t owner,int private){return S_ISDIR(s->st_mode)&&s->st_uid==owner&&!(s->st_mode&(private?0077:0022));}
static int close_owned(int *slot){if(*slot<0)return 0;int fd=*slot;*slot=-1;if(!close_descriptor(fd))return 0;int saved=errno;errno=0;if(fcntl(fd,F_GETFD)!=-1||errno!=EBADF)*slot=fd;errno=saved?saved:EIO;return -1;}
static int clean_root(const char *path,size_t length){
 if(length<2||path[0]!='/'||path[length-1]=='/')return 0;
 size_t start=1;for(size_t i=1;i<=length;i++){unsigned char c=(unsigned char)path[i];
  if(c && (c<32||c==127))return 0;
  if(c=='/'||!c){size_t n=i-start;if(!n||(n==1&&path[start]=='.')||(n==2&&path[start]=='.'&&path[start+1]=='.'))return 0;start=i+1;}}
 return 1;
}
struct HCDirectVerifiedROM {
 size_t length;
 char digest[65];
 unsigned char bytes[];
};

static int verify_rom_hash(int fd,off_t length,const char *expected,struct HCDirectVerifiedROM *snapshot){
 mbedtls_sha256_context hash;unsigned char buffer[8192],digest[32];off_t offset=0;int ok=1;static const char hex[]="0123456789abcdef";char actual[65];
 mbedtls_sha256_init(&hash);if(mbedtls_sha256_starts(&hash,0))ok=0;
 while(ok&&offset<length){size_t want=(size_t)(length-offset);if(want>sizeof buffer)want=sizeof buffer;
  ssize_t n=pread(fd,buffer,want,offset);if(n<0&&errno==EINTR)continue;if(n<=0||mbedtls_sha256_update(&hash,buffer,(size_t)n))ok=0;
  else {if(snapshot)memcpy(snapshot->bytes+(size_t)offset,buffer,(size_t)n);offset+=n;}}
 if(ok&&mbedtls_sha256_finish(&hash,digest))ok=0;mbedtls_sha256_free(&hash);if(!ok){errno=EIO;return -1;}
 for(size_t i=0;i<32;i++){actual[2*i]=hex[digest[i]>>4];actual[2*i+1]=hex[digest[i]&15];}actual[64]=0;
 if(strcmp(actual,expected)){errno=EIO;return -1;}
 if(snapshot){snapshot->length=(size_t)length;memcpy(snapshot->digest,actual,sizeof actual);}
 return 0;
}

/* Compare every byte with the exact data hashed at launch. The cached copy
 * resides only in the owner; the frontend execs into a separate address space.
 * Continue checking the held descriptor and its directory entry on both sides
 * of the read. A low-memory launch keeps the original streaming hash path. */
static int verify_held_rom(const HCDirectSaveBinding *b,off_t length) {
 const struct HCDirectVerifiedROM *snapshot=b->verified_rom;
 if(!snapshot)return verify_rom_hash(b->rom_fd,length,b->request.digest,NULL);
 if(length<=0||(size_t)length!=snapshot->length||strcmp(snapshot->digest,b->request.digest)){errno=EIO;return -1;}
 unsigned char chunk[16384];
 for(size_t offset=0;offset<snapshot->length;){
  size_t size=snapshot->length-offset;if(size>sizeof chunk)size=sizeof chunk;
  ssize_t read_bytes=pread(b->rom_fd,chunk,size,(off_t)offset);
  if(read_bytes<0&&errno==EINTR)continue;
  if(read_bytes<=0||memcmp(chunk,snapshot->bytes+offset,(size_t)read_bytes)){errno=EIO;return -1;}
  offset+=(size_t)read_bytes;
 }
 return 0;
}
static int open_ancestors(HCDirectSaveBinding *b,const char *root,size_t length){
 struct stat named,opened;int fd=open("/",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(fd<0)return -1;
 b->ancestors[b->ancestor_count++]=fd;size_t start=1;
 for(size_t i=1;i<=length;i++)if(root[i]=='/'||!root[i]){
  size_t size=i-start;if(size>=sizeof b->ancestor_names[0]||b->ancestor_count>=64){errno=ENAMETOOLONG;return -1;}
  char *name=b->ancestor_names[b->ancestor_count-1];memcpy(name,root+start,size);name[size]=0;
  if(fstatat(b->ancestors[b->ancestor_count-1],name,&named,AT_SYMLINK_NOFOLLOW)||!S_ISDIR(named.st_mode)){errno=EACCES;return -1;}
  fd=openat(b->ancestors[b->ancestor_count-1],name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(fd<0)return -1;
  b->ancestors[b->ancestor_count++]=fd;
  if(fstat(fd,&opened)||!same_dir(&named,&opened)){errno=EACCES;return -1;}start=i+1;
 }
 return 0;
}
static int open_rom(HCDirectSaveBinding *b,int directory){
 struct stat dir,named,opened,again;int flags=fcntl(directory,F_GETFD);
 if(flags<0||!(flags&FD_CLOEXEC)||fstat(directory,&dir)||!valid_dir(&dir,b->owner,0)||
    fstatat(directory,b->rom_name,&named,AT_SYMLINK_NOFOLLOW)||!S_ISREG(named.st_mode)||named.st_uid!=b->owner||
    named.st_nlink!=1||(named.st_mode&0022)||named.st_size<=0||named.st_size>4*1024*1024+512){errno=EINVAL;return -1;}
 b->rom_fd=openat(directory,b->rom_name,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC);if(b->rom_fd<0)return -1;
 b->verified_rom=malloc(sizeof *b->verified_rom+(size_t)named.st_size);
 if(fstat(b->rom_fd,&opened)||!same_file(&named,&opened)||verify_rom_hash(b->rom_fd,opened.st_size,b->request.digest,b->verified_rom)||
    fstat(b->rom_fd,&again)||!same_file(&opened,&again)||fstatat(directory,b->rom_name,&named,AT_SYMLINK_NOFOLLOW)||!same_file(&opened,&named)){errno=EIO;return -1;}
 b->rom_dir=fcntl(directory,F_DUPFD_CLOEXEC,3);if(b->rom_dir<0)return -1;b->rom_snapshot=opened;return 0;
}

static int parent_inputs(int profiles,const char *root,const HCLaunchRequest *request,uid_t owner,struct stat *supplied,size_t *length){
 unsigned char frame[HC_LAUNCH_REQUEST_SIZE];int flags;
 if(!root||root[0]!='/'||owner!=geteuid()||!request||hc_launch_request_encode(request,frame)||
    (flags=fcntl(profiles,F_GETFD))<0||!(flags&FD_CLOEXEC)||fstat(profiles,supplied)||!valid_dir(supplied,owner,0)){errno=EINVAL;return -1;}
 *length=strnlen(root,sizeof ((HCDirectSaveBinding *)0)->profiles_path);
 if(*length>=sizeof ((HCDirectSaveBinding *)0)->profiles_path||!clean_root(root,*length)){errno=EINVAL;return -1;}return 0;
}
static int prepare_parent(HCDirectSaveBinding *b,int profiles,const char *root,const HCLaunchRequest *request,uid_t owner,int create,int preopened){
 struct stat supplied,opened,named;size_t length;
 if(!b||(preopened?!b->started:b->started)||parent_inputs(profiles,root,request,owner,&supplied,&length)){errno=EINVAL;return -1;}
 b->started=1;b->owner=owner;b->request=*request;memcpy(b->profiles_path,root,length+1);
 int n=snprintf(b->identity,sizeof b->identity,"%s/%s/hakchi/%s/%s/battery.srm",root,request->game,HC_DIRECT_SAVE_ENGINE,request->digest);
 if(n<0||(size_t)n>=sizeof b->identity){errno=ENAMETOOLONG;return -1;}
 if(open_ancestors(b,root,length))return -1;
 if(fstat(b->ancestors[b->ancestor_count-1],&opened)||!same_dir(&supplied,&opened)){errno=EACCES;return -1;}
 b->dirs[0]=fcntl(profiles,F_DUPFD_CLOEXEC,3);if(b->dirs[0]<0)return -1;
 if(fstat(b->dirs[0],&opened)||!same_dir(&supplied,&opened)||!valid_dir(&opened,owner,0)){errno=EACCES;return -1;}
 const char *parts[]={request->game,"hakchi",HC_DIRECT_SAVE_ENGINE,request->digest};
 for(size_t i=0;i<4;i++){
  if(create&&create_directory(b->dirs[i],parts[i],0700)&&errno!=EEXIST)return -1;
  if(fstatat(b->dirs[i],parts[i],&named,AT_SYMLINK_NOFOLLOW)){if(errno!=ENOENT)errno=EACCES;return -1;}
  if(!valid_dir(&named,owner,i!=0)){errno=EACCES;return -1;}
  b->dirs[i+1]=openat(b->dirs[i],parts[i],O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(b->dirs[i+1]<0)return -1;
  if(fstat(b->dirs[i+1],&opened)||!same_dir(&named,&opened)||!valid_dir(&opened,owner,i!=0)){errno=EACCES;return -1;}
  /* Sync even existing components: a previous attempt may have stopped
   * after mkdir but before syncing its parent. */
  if(create&&(sync_directory(b->dirs[i+1])||sync_directory(b->dirs[i])))return -1;
 }
 b->parent_ready=1;if(hc_direct_save_parent_recheck(b)){b->parent_ready=0;return -1;}return 0;
}
int hc_direct_save_parent_prepare(HCDirectSaveBinding *b,int profiles,const char *root,const HCLaunchRequest *request,uid_t owner){
 return prepare_parent(b,profiles,root,request,owner,0,0);
}
static int valid_rom_name(const char *name,const HCLaunchRequest *request){
 return name&&request&&strnlen(name,69)==68&&!memcmp(name,request->digest,64)&&
  (!strcmp(name+64,".sfc")||!strcmp(name+64,".smc"));
}
/* RetroArch derives the private filenames from the content-path basename.
 * The held descriptor can change between sessions; the persistent parent
 * and recovery identity remain scoped by the authenticated ROM digest. */
static int player_names(int fd,char sram[69],char rtc[69]){
 if(fd<3){errno=EINVAL;return -1;}
 int a=snprintf(sram,69,"%d.srm",fd),b=snprintf(rtc,69,"%d.rtc",fd);
 if(a<=0||a>=69||b<=0||b>=69){errno=EOVERFLOW;return -1;}return 0;
}
int hc_direct_save_binding_prepare(HCDirectSaveBinding *b,int profiles,const char *root,int romdir,const char *name,const HCLaunchRequest *request,uid_t owner){
 struct stat supplied;size_t length;
 if(!b||b->started||!valid_rom_name(name,request)||parent_inputs(profiles,root,request,owner,&supplied,&length)){errno=EINVAL;return -1;}
 b->started=1;b->owner=owner;b->request=*request;
 memcpy(b->rom_name,name,sizeof b->rom_name);
 /* Verify the selected ROM before creating any persistent directories. */
 if(open_rom(b,romdir)||player_names(b->rom_fd,b->sram_name,b->rtc_name)||
    prepare_parent(b,profiles,root,request,owner,1,1)){b->parent_ready=0;return -1;}
 b->ready=1;if(hc_direct_save_binding_recheck(b)){b->ready=0;b->parent_ready=0;return -1;}return 0;
}
int hc_direct_save_parent_recheck(HCDirectSaveBinding *b){
 struct stat held,named;unsigned char frame[HC_LAUNCH_REQUEST_SIZE];char identity[1024];
 if(!b||!b->parent_ready||hc_launch_request_encode(&b->request,frame)){errno=EINVAL;return -1;}
 int n=snprintf(identity,sizeof identity,"%s/%s/hakchi/%s/%s/battery.srm",b->profiles_path,b->request.game,HC_DIRECT_SAVE_ENGINE,b->request.digest);
 if(n<0||(size_t)n>=sizeof identity||strcmp(identity,b->identity)||!b->ancestor_count||b->ancestor_count>64){errno=EIO;return -1;}
 if(lstat("/",&named)||fstat(b->ancestors[0],&held)||!same_dir(&held,&named)){errno=EIO;return -1;}
 for(size_t i=1;i<b->ancestor_count;i++)if(fstatat(b->ancestors[i-1],b->ancestor_names[i-1],&named,AT_SYMLINK_NOFOLLOW)||fstat(b->ancestors[i],&held)||!same_dir(&held,&named)){errno=EIO;return -1;}
 if(fstat(b->ancestors[b->ancestor_count-1],&named)||fstat(b->dirs[0],&held)||!same_dir(&held,&named)||!valid_dir(&held,b->owner,0)){errno=EIO;return -1;}
 const char *parts[]={b->request.game,"hakchi",HC_DIRECT_SAVE_ENGINE,b->request.digest};
 for(size_t i=0;i<4;i++)if(fstatat(b->dirs[i],parts[i],&named,AT_SYMLINK_NOFOLLOW)||fstat(b->dirs[i+1],&held)||
    !same_dir(&held,&named)||!valid_dir(&held,b->owner,i!=0)){errno=EIO;return -1;}
 return 0;
}
int hc_direct_save_binding_recheck(HCDirectSaveBinding *b){
 struct stat held,named;char sram[69],rtc[69];if(!b||!b->ready||!valid_rom_name(b->rom_name,&b->request)||
   player_names(b->rom_fd,sram,rtc)||strcmp(b->sram_name,sram)||strcmp(b->rtc_name,rtc)||
   hc_direct_save_parent_recheck(b)){errno=EINVAL;return -1;}
 if(fstat(b->rom_fd,&held)||!same_file(&b->rom_snapshot,&held)||fstatat(b->rom_dir,b->rom_name,&named,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&named)||
    verify_held_rom(b,held.st_size)||fstat(b->rom_fd,&named)||!same_file(&held,&named)||
    fstatat(b->rom_dir,b->rom_name,&named,AT_SYMLINK_NOFOLLOW)||!same_file(&held,&named)){errno=EIO;return -1;}return 0;
}
int hc_direct_save_binding_close(HCDirectSaveBinding *b){
 if(!b||!b->started){errno=EINVAL;return -1;}b->ready=0;b->parent_ready=0;
 free(b->verified_rom);b->verified_rom=NULL;
 if(close_owned(&b->rom_fd)||close_owned(&b->rom_dir))return -1;
 for(int i=4;i>=0;i--)if(close_owned(&b->dirs[i]))return -1;
 while(b->ancestor_count){if(close_owned(&b->ancestors[b->ancestor_count-1]))return -1;b->ancestor_count--;}
 b->started=0;return 0;
}
