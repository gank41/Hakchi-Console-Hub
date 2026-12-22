#define _DARWIN_C_SOURCE 1
#define _POSIX_C_SOURCE 200809L
#include "direct-save-binding.h"
#include "direct-save-load.h"
#include "direct-save-handoff.h"
#include "direct-save-inventory.h"
#include <assert.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
static int close_fault_fd=-1;
static int sync_fault=0,mkdir_fault_after=0;
static int inventory_fdopendir_fault=0,inventory_closedir_fault=0,inventory_close_fault=0;
int hc_direct_test_binding_close(int fd){if(fd==close_fault_fd){errno=EIO;return -1;}return close(fd);}
int hc_direct_test_binding_sync(int fd){if(sync_fault){sync_fault=0;errno=EIO;return -1;}return fsync(fd);}
int hc_direct_test_binding_mkdir(int fd,const char *name,mode_t mode){if(mkdir_fault_after&&!--mkdir_fault_after){errno=ENOSPC;return -1;}return mkdirat(fd,name,mode);}
DIR *hc_direct_test_inventory_fdopendir(int fd){if(inventory_fdopendir_fault){errno=EIO;return NULL;}return fdopendir(fd);}
int hc_direct_test_inventory_close(int fd){if(inventory_close_fault){errno=EIO;return -1;}return close(fd);}
int hc_direct_test_inventory_closedir(DIR *dir){int original=dirfd(dir),copy=-1;if(inventory_closedir_fault==2){copy=dup(original);assert(copy>=0);}int result=closedir(dir);
 if(inventory_closedir_fault){assert(!result);if(copy>=0){assert(dup2(copy,original)==original);assert(!close(copy));}errno=EIO;return -1;}return result;}

static int folder(int parent,const char *name){assert(!mkdirat(parent,name,0700));int fd=openat(parent,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);assert(fd>=0);return fd;}
static void expect_file(int parent,const char *name,const char *expected){char bytes[32]={0};int fd=openat(parent,name,O_RDONLY|O_NOFOLLOW);assert(fd>=0&&read(fd,bytes,sizeof bytes)==(ssize_t)strlen(expected)&&!strcmp(bytes,expected)&&!close(fd));}
static void make_game(int root,const char *game,const char *digest){
 int a=folder(root,game),b=folder(a,"hakchi"),c=folder(b,HC_DIRECT_SAVE_ENGINE),d=folder(c,digest);
 assert(!close(d)&&!close(c)&&!close(b)&&!close(a));
}
static void remove_game(int root,const char *game,const char *digest){
 int a=openat(root,game,O_RDONLY|O_DIRECTORY|O_NOFOLLOW),b=openat(a,"hakchi",O_RDONLY|O_DIRECTORY|O_NOFOLLOW);
 int c=openat(b,HC_DIRECT_SAVE_ENGINE,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(a>=0&&b>=0&&c>=0);
 assert(!unlinkat(c,digest,AT_REMOVEDIR)&&!close(c)&&!unlinkat(b,HC_DIRECT_SAVE_ENGINE,AT_REMOVEDIR));
 assert(!close(b)&&!unlinkat(a,"hakchi",AT_REMOVEDIR)&&!close(a)&&!unlinkat(root,game,AT_REMOVEDIR));
}
int main(void){
 static const char digest[]="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
 char root[]="/tmp/hc-binding-XXXXXXXX",canonical[1024];assert(mkdtemp(root)&&realpath(root,canonical));int profiles=open(canonical,O_RDONLY|O_DIRECTORY|O_CLOEXEC);assert(profiles>=0);
 make_game(profiles,"CLV-U-ABCDE",digest);make_game(profiles,"CLV-U-A0002",digest);
 char rom_name[69];assert(snprintf(rom_name,sizeof rom_name,"%s.sfc",digest)==68);
 int romdir=folder(profiles,"rom");int fd=openat(romdir,rom_name,O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"abc",3)==3&&!close(fd));
 HCLaunchRequest request={.game="CLV-U-ABCDE",.session={1},.epoch=1};memcpy(request.digest,digest,sizeof digest);
 /* A newly selected game has no save hierarchy yet. Preparing it should
  * create the hierarchy without requiring a separate manual setup step. */
 HCLaunchRequest fresh=request;memcpy(fresh.game,"CLV-U-A0003",12);
 HCDirectSaveBinding fresh_binding=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 struct stat fresh_stat;
 assert(hc_direct_save_parent_prepare(&fresh_binding,profiles,canonical,&fresh,geteuid())<0);
 if(fresh_binding.started)assert(!hc_direct_save_binding_close(&fresh_binding));
 assert(fstatat(profiles,fresh.game,&fresh_stat,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
 fd=openat(romdir,rom_name,O_WRONLY|O_TRUNC);assert(fd>=0&&write(fd,"bad",3)==3&&!close(fd));
 assert(hc_direct_save_binding_prepare(&fresh_binding,profiles,canonical,romdir,rom_name,&fresh,geteuid())<0);
 assert(fresh_binding.started&&!hc_direct_save_binding_close(&fresh_binding));
 assert(fstatat(profiles,fresh.game,&fresh_stat,AT_SYMLINK_NOFOLLOW)<0&&errno==ENOENT);
 fd=openat(romdir,rom_name,O_WRONLY|O_TRUNC);assert(fd>=0&&write(fd,"abc",3)==3&&!close(fd));
 /* An interrupted setup can leave a prefix; retry should complete it. */
 int partial=folder(profiles,fresh.game);assert(!close(partial));
 assert(!hc_direct_save_binding_prepare(&fresh_binding,profiles,canonical,romdir,rom_name,&fresh,geteuid()));
 assert(!hc_direct_save_binding_recheck(&fresh_binding));
 /* Matching metadata alone must never let a changed game through. Force
  * matching metadata to isolate the cached and streaming content checks. */
 assert(fresh_binding.verified_rom);
 struct HCDirectVerifiedROM *snapshot=fresh_binding.verified_rom;
 fd=openat(romdir,rom_name,O_WRONLY|O_NOFOLLOW);
 assert(fd>=0&&pwrite(fd,"!",1,2)==1&&!fstat(fd,&fresh_binding.rom_snapshot));
 assert(hc_direct_save_binding_recheck(&fresh_binding)<0);
 fresh_binding.verified_rom=NULL;
 assert(hc_direct_save_binding_recheck(&fresh_binding)<0);
 assert(pwrite(fd,"c",1,2)==1&&!fstat(fd,&fresh_binding.rom_snapshot)&&!close(fd));
 assert(!hc_direct_save_binding_recheck(&fresh_binding));
 fresh_binding.verified_rom=snapshot;
 assert(!hc_direct_save_binding_recheck(&fresh_binding));
 fd=openat(fresh_binding.dirs[4],"battery.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"keep",4)==4&&!close(fd));
 assert(!hc_direct_save_binding_close(&fresh_binding));
 assert(!hc_direct_save_binding_prepare(&fresh_binding,profiles,canonical,romdir,rom_name,&fresh,geteuid()));
 expect_file(fresh_binding.dirs[4],"battery.srm","keep");assert(!unlinkat(fresh_binding.dirs[4],"battery.srm",0)&&!hc_direct_save_binding_close(&fresh_binding));
 remove_game(profiles,fresh.game,digest);
 /* If the filesystem cannot make the new directory durable, retain the
  * partial setup and allow the next attempt to finish it safely. */
 memcpy(fresh.game,"CLV-U-A0004",12);sync_fault=1;
 assert(hc_direct_save_binding_prepare(&fresh_binding,profiles,canonical,romdir,rom_name,&fresh,geteuid())<0&&errno==EIO);
 assert(!sync_fault&&fresh_binding.started&&!hc_direct_save_binding_close(&fresh_binding));
 assert(!hc_direct_save_binding_prepare(&fresh_binding,profiles,canonical,romdir,rom_name,&fresh,geteuid()));
 assert(!hc_direct_save_binding_close(&fresh_binding));remove_game(profiles,fresh.game,digest);
 memcpy(fresh.game,"CLV-U-A0005",12);
 assert(!hc_direct_save_binding_prepare(&fresh_binding,profiles,canonical,romdir,rom_name,&fresh,geteuid()));
 assert(!hc_direct_save_binding_close(&fresh_binding));remove_game(profiles,fresh.game,digest);
 memcpy(fresh.game,"CLV-U-A0006",12);mkdir_fault_after=3;
 assert(hc_direct_save_binding_prepare(&fresh_binding,profiles,canonical,romdir,rom_name,&fresh,geteuid())<0&&errno==ENOSPC);
 assert(!mkdir_fault_after&&fresh_binding.started&&!hc_direct_save_binding_close(&fresh_binding));
 assert(!hc_direct_save_binding_prepare(&fresh_binding,profiles,canonical,romdir,rom_name,&fresh,geteuid()));
 assert(!hc_direct_save_binding_close(&fresh_binding));remove_game(profiles,fresh.game,digest);
 const char *frame_path=getenv("HC_BINDING_REQUEST_FRAME");
 if(frame_path){unsigned char frame[HC_LAUNCH_REQUEST_SIZE],extra;int framefd=open(frame_path,O_RDONLY|O_NOFOLLOW);assert(framefd>=0);
  size_t used=0;while(used<sizeof frame){ssize_t n=read(framefd,frame+used,sizeof frame-used);assert(n>0);used+=(size_t)n;}
  assert(!read(framefd,&extra,1)&&!close(framefd)&&!hc_launch_request_decode(frame,sizeof frame,&request));
  assert(!strcmp(request.game,"CLV-U-ABCDE")&&!strcmp(request.digest,digest)&&request.session[0]==7&&request.epoch==4);
  for(size_t i=1;i<sizeof request.session;i++)assert(!request.session[i]);}
 HCDirectSaveBinding first=HC_DIRECT_SAVE_BINDING_INITIALIZER,second=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 int alternate=folder(profiles,"real");make_game(alternate,request.game,digest);assert(!symlinkat(".",profiles,"alias"));
 char alias_path[1024];assert(snprintf(alias_path,sizeof alias_path,"%s/alias/real",canonical)>0);
 HCDirectSaveBinding alias=HC_DIRECT_SAVE_BINDING_INITIALIZER;int alias_result=hc_direct_save_binding_prepare(&alias,alternate,alias_path,romdir,rom_name,&request,geteuid());
 if(alias.started)assert(!hc_direct_save_binding_close(&alias));remove_game(alternate,request.game,digest);
 assert(!close(alternate)&&!unlinkat(profiles,"real",AT_REMOVEDIR)&&!unlinkat(profiles,"alias",0));assert(alias_result<0);
 char traversal[1024];assert(snprintf(traversal,sizeof traversal,"%s/..",canonical)>0);
 assert(hc_direct_save_binding_prepare(&first,profiles,traversal,romdir,rom_name,&request,geteuid())<0&&!first.started);
 assert(hc_direct_save_binding_prepare(&first,profiles,canonical,romdir,"../alien3.smc",&request,geteuid())<0&&!first.started);
 char wrong_name[69];memcpy(wrong_name,rom_name,sizeof wrong_name);wrong_name[0]=wrong_name[0]=='a'?'b':'a';
 assert(hc_direct_save_binding_prepare(&first,profiles,canonical,romdir,wrong_name,&request,geteuid())<0&&!first.started);
 memcpy(wrong_name,rom_name,sizeof wrong_name);memcpy(wrong_name+64,".zip",5);
 assert(hc_direct_save_binding_prepare(&first,profiles,canonical,romdir,wrong_name,&request,geteuid())<0&&!first.started);
 assert(!renameat(romdir,rom_name,romdir,"real-rom"));assert(!symlinkat("real-rom",romdir,rom_name));
 assert(hc_direct_save_binding_prepare(&first,profiles,canonical,romdir,rom_name,&request,geteuid())<0&&first.started);
 assert(!hc_direct_save_binding_close(&first));assert(!unlinkat(romdir,rom_name,0));assert(!renameat(romdir,"real-rom",romdir,rom_name));
 assert(!hc_direct_save_binding_prepare(&first,profiles,canonical,romdir,rom_name,&request,geteuid()));
 assert(first.ready&&strstr(first.identity,"/CLV-U-ABCDE/hakchi/")&&strstr(first.identity,digest));assert(!hc_direct_save_binding_recheck(&first));
 /* RetroArch 1.7 uses the basename of /proc/self/fd/N when its save
  * directory is configured. The temporary names must follow that descriptor;
  * the persistent identity above remains bound to the game and ROM digest. */
 char expected_sram[69],expected_rtc[69];
 assert(snprintf(expected_sram,sizeof expected_sram,"%d.srm",first.rom_fd)>0);
 assert(snprintf(expected_rtc,sizeof expected_rtc,"%d.rtc",first.rom_fd)>0);
 assert(!strcmp(first.sram_name,expected_sram)&&!strcmp(first.rtc_name,expected_rtc));
 first.rom_name[0]='0';assert(hc_direct_save_binding_recheck(&first)<0);first.rom_name[0]=rom_name[0];assert(!hc_direct_save_binding_recheck(&first));
 size_t sram_dot=strlen(first.sram_name)-4,rtc_dot=strlen(first.rtc_name)-4;
 first.sram_name[sram_dot]='_';assert(hc_direct_save_binding_recheck(&first)<0);first.sram_name[sram_dot]='.';assert(!hc_direct_save_binding_recheck(&first));
 first.rtc_name[rtc_dot]='_';assert(hc_direct_save_binding_recheck(&first)<0);first.rtc_name[rtc_dot]='.';assert(!hc_direct_save_binding_recheck(&first));
 HCDirectSaveInventory inventory=HC_DIRECT_SAVE_INVENTORY_INITIALIZER;HCDirectSaveCheckpoint records[4];HCDirectSaveInventorySummary summary;size_t count=0;
 count=99;summary.current_bytes=99;inventory_fdopendir_fault=1;
 assert(hc_direct_save_inventory(&inventory,&first,records,4,&count,&summary)<0&&count==99&&summary.current_bytes==99&&inventory.scan>=0);
 inventory_fdopendir_fault=0;assert(!hc_direct_save_inventory_close(&inventory));
 inventory_closedir_fault=1;assert(hc_direct_save_inventory(&inventory,&first,records,4,&count,&summary)<0&&inventory.scan==-1);inventory_closedir_fault=0;
 inventory_closedir_fault=2;assert(hc_direct_save_inventory(&inventory,&first,records,4,&count,&summary)<0&&inventory.scan>=0);inventory_closedir_fault=0;
 inventory_close_fault=1;assert(hc_direct_save_inventory_close(&inventory)<0&&inventory.scan>=0);inventory_close_fault=0;assert(!hc_direct_save_inventory_close(&inventory));
 assert(!hc_direct_save_inventory(&inventory,&first,records,4,&count,&summary)&&count==0&&!summary.current_present);
 char moved_root[1024];assert(snprintf(moved_root,sizeof moved_root,"%s-moved",canonical)>0);
 assert(!rename(canonical,moved_root));assert(hc_direct_save_binding_recheck(&first)<0);
 assert(!rename(moved_root,canonical));assert(!hc_direct_save_binding_recheck(&first));
 size_t identity_length=strlen(first.identity);first.identity[identity_length-1]='x';assert(hc_direct_save_binding_recheck(&first)<0);first.identity[identity_length-1]='m';
 memcpy(request.game,"CLV-U-A0002",12);assert(!hc_direct_save_binding_prepare(&second,profiles,canonical,romdir,rom_name,&request,geteuid()));
 assert(strcmp(first.identity,second.identity));
 static const char alternate_digest[]="3608bca1e44ea6c4d268eb6db02260269892c0b42b86bbf1e77a6fa16c3c9282";
 int alternate_save=folder(first.dirs[3],alternate_digest);assert(!close(alternate_save));int alternate_rom=folder(profiles,"rom2");
 char alternate_name[69];assert(snprintf(alternate_name,sizeof alternate_name,"%s.smc",alternate_digest)==68);
 fd=openat(alternate_rom,alternate_name,O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"xyz",3)==3&&!close(fd));
 HCLaunchRequest revised=first.request;memcpy(revised.digest,alternate_digest,sizeof alternate_digest);
 HCDirectSaveBinding third=HC_DIRECT_SAVE_BINDING_INITIALIZER;assert(!hc_direct_save_binding_prepare(&third,profiles,canonical,alternate_rom,alternate_name,&revised,geteuid()));
 assert(strcmp(first.identity,third.identity));fd=openat(third.dirs[4],"battery.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"revision",8)==8&&!close(fd));
 assert(!renameat(profiles,"CLV-U-A0002",profiles,"moved"));assert(hc_direct_save_binding_recheck(&second)<0);
 assert(!renameat(profiles,"moved",profiles,"CLV-U-A0002"));assert(!hc_direct_save_binding_recheck(&second));
 fd=openat(first.dirs[4],"battery.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"game A",6)==6&&!close(fd));
 fd=openat(second.dirs[4],"battery.srm",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"game B",6)==6&&!close(fd));
 int profile=folder(profiles,"profile");HCDirectSaveLoad loaded=HC_DIRECT_SAVE_LOAD_INITIALIZER;
 assert(!hc_direct_load_sram(&loaded,first.dirs[4],profile,geteuid(),"alien3.srm"));assert(!hc_direct_save_load_close(&loaded));expect_file(profile,"alien3.srm","game A");
 fd=openat(profile,"alien3.srm",O_RDWR|O_TRUNC|O_NOFOLLOW|O_CLOEXEC);assert(fd>=0&&write(fd,"A updated",9)==9);
 HCAutosaveTarget target=HC_AUTOSAVE_TARGET_INITIALIZER;char workspace[44]={0};uint8_t nonce[16]={2};
 assert(!hc_direct_save_handoff(first.dirs[4],fd,geteuid(),first.identity,nonce,0,&target,workspace));assert(!hc_autosave_target_close(&target)&&!close(fd));
 expect_file(first.dirs[4],"battery.srm","A updated");expect_file(second.dirs[4],"battery.srm","game B");expect_file(third.dirs[4],"battery.srm","revision");
 int checkpoint=openat(first.dirs[4],workspace,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);assert(checkpoint>=0);expect_file(checkpoint,"previous","game A");
 assert(!hc_direct_save_inventory(&inventory,&first,records,4,&count,&summary));
 assert(count==1&&summary.current_present&&summary.current_bytes==9&&!strcmp(records[0].workspace,workspace));
 assert(records[0].previous_present&&!records[0].staged_present&&!records[0].previous_is_current&&records[0].previous_bytes==6);
 count=99;inventory_close_fault=1;assert(hc_direct_save_inventory(&inventory,&first,records,4,&count,&summary)<0&&count==99&&inventory.workspace>=0);
 inventory_close_fault=0;assert(!hc_direct_save_inventory_close(&inventory));
 count=99;summary.current_bytes=99;assert(hc_direct_save_inventory(&inventory,&first,records,0,&count,&summary)<0&&count==99&&summary.current_bytes==99);
 const char *interrupted="checkpoint-03000000000000000000000000000000";int pending=folder(first.dirs[4],interrupted);
 assert(!linkat(first.dirs[4],"battery.srm",pending,"previous",0));fd=openat(pending,"save.tmp",O_WRONLY|O_CREAT|O_EXCL,0600);assert(fd>=0&&write(fd,"next",4)==4&&!close(fd));
 assert(!hc_direct_save_inventory(&inventory,&first,records,4,&count,&summary)&&count==2);
 HCDirectSaveCheckpoint *staged=!strcmp(records[0].workspace,interrupted)?&records[0]:&records[1];
 assert(!strcmp(staged->workspace,interrupted)&&staged->previous_present&&staged->previous_is_current&&staged->staged_present&&staged->staged_bytes==4);
 assert(!unlinkat(pending,"previous",0)&&!symlinkat("/tmp",pending,"previous"));count=99;
 assert(hc_direct_save_inventory(&inventory,&first,records,4,&count,&summary)<0&&count==99);
 assert(!unlinkat(pending,"previous",0)&&!unlinkat(pending,"save.tmp",0)&&!close(pending)&&!unlinkat(first.dirs[4],interrupted,AT_REMOVEDIR));
 assert(!unlinkat(profile,"alien3.srm",0));assert(!hc_direct_load_sram(&loaded,second.dirs[4],profile,geteuid(),"alien3.srm"));
 assert(!hc_direct_save_load_close(&loaded));expect_file(profile,"alien3.srm","game B");assert(!unlinkat(profile,"alien3.srm",0)&&!close(profile)&&!unlinkat(profiles,"profile",AT_REMOVEDIR));
 assert(!unlinkat(checkpoint,"previous",0)&&!close(checkpoint)&&!unlinkat(first.dirs[4],workspace,AT_REMOVEDIR));
 assert(!unlinkat(first.dirs[4],"battery.srm",0)&&!unlinkat(second.dirs[4],"battery.srm",0)&&!unlinkat(third.dirs[4],"battery.srm",0));
 assert(!hc_direct_save_binding_close(&third));assert(!unlinkat(first.dirs[3],alternate_digest,AT_REMOVEDIR));
 assert(!unlinkat(alternate_rom,alternate_name,0)&&!close(alternate_rom)&&!unlinkat(profiles,"rom2",AT_REMOVEDIR));assert(!hc_direct_save_binding_close(&second));
 int a=openat(profiles,"CLV-U-A0002",O_RDONLY|O_DIRECTORY|O_NOFOLLOW),b=openat(a,"hakchi",O_RDONLY|O_DIRECTORY|O_NOFOLLOW),engine=openat(b,HC_DIRECT_SAVE_ENGINE,O_RDONLY|O_DIRECTORY|O_NOFOLLOW);
 assert(a>=0&&b>=0&&engine>=0);assert(!unlinkat(engine,digest,AT_REMOVEDIR));assert(!symlinkat("/tmp",engine,digest));
 assert(hc_direct_save_binding_prepare(&second,profiles,canonical,romdir,rom_name,&request,geteuid())<0 && second.started);assert(!hc_direct_save_binding_close(&second));
 assert(!unlinkat(engine,digest,0)&&!mkdirat(engine,digest,0700)&&!close(engine)&&!close(b)&&!close(a));
 fd=openat(romdir,rom_name,O_WRONLY|O_TRUNC);assert(fd>=0&&write(fd,"bad",3)==3&&!close(fd));
 assert(hc_direct_save_binding_recheck(&first)<0);
 assert(hc_direct_save_binding_prepare(&second,profiles,canonical,romdir,rom_name,&request,geteuid())<0&&second.started&&second.rom_fd>=0);
 int failed_rom_fd=second.rom_fd;close_fault_fd=failed_rom_fd;
 assert(hc_direct_save_binding_close(&second)<0&&second.started&&second.rom_fd==failed_rom_fd);
 close_fault_fd=-1;assert(!hc_direct_save_binding_close(&second));errno=0;assert(fcntl(failed_rom_fd,F_GETFD)<0&&errno==EBADF);
 assert(!hc_direct_save_binding_close(&first));
 assert(!unlinkat(romdir,rom_name,0));HCDirectSaveBinding recovery=HC_DIRECT_SAVE_BINDING_INITIALIZER;
 assert(!hc_direct_save_parent_prepare(&recovery,profiles,canonical,&first.request,geteuid()));
 assert(recovery.parent_ready&&!recovery.ready&&!strcmp(recovery.identity,first.identity)&&!hc_direct_save_parent_recheck(&recovery));
 assert(!hc_direct_save_inventory(&inventory,&recovery,records,4,&count,&summary)&&count==0&&!summary.current_present);
 assert(hc_direct_save_binding_recheck(&recovery)<0);assert(!hc_direct_save_binding_close(&recovery));
 assert(!close(romdir)&&!unlinkat(profiles,"rom",AT_REMOVEDIR));
 remove_game(profiles,"CLV-U-ABCDE",digest);remove_game(profiles,"CLV-U-A0002",digest);assert(!close(profiles)&&!rmdir(root));return 0;
}
