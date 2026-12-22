#define _POSIX_C_SOURCE 200809L
#include "direct-pending-command.h"
#include "direct-save-lock.h"
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

#if defined(HC_DIRECT_PENDING_COMMAND_TESTING) && defined(__arm__)
#error "Pending command fault injection is host-only"
#endif
#ifdef HC_DIRECT_PENDING_COMMAND_TESTING
extern int hc_direct_pending_command_test_close(int);
#define close_descriptor hc_direct_pending_command_test_close
#else
#define close_descriptor close
#endif
static int read_exact(int fd,unsigned char *data,size_t size){
 size_t offset=0;while(offset<size){ssize_t n=read(fd,data+offset,size-offset);
  if(n<0&&errno==EINTR)continue;if(n<=0){if(!n)errno=EIO;return -1;}offset+=(size_t)n;}return 0;
}
static int write_exact(int fd,const unsigned char *data,size_t size){
 size_t offset=0;while(offset<size){ssize_t n=write(fd,data+offset,size-offset);
  if(n<0&&errno==EINTR)continue;if(n<=0){if(!n)errno=EIO;return -1;}offset+=(size_t)n;}return 0;
}
static int close_owned(int *slot){
 if(*slot<0)return 0;int fd=*slot;*slot=-1;if(!close_descriptor(fd))return 0;
 int error=errno?errno:EIO;errno=0;if(fcntl(fd,F_GETFD)!=-1||errno!=EBADF)*slot=fd;errno=error;return -1;
}
int hc_direct_pending_command_close(HCDirectPendingCommand *s){
 if(!s){errno=EINVAL;return -1;}
 if(hc_direct_save_inventory_close(&s->inventory)||hc_direct_pair_recovery_close(&s->recovery)||close_owned(&s->lock))return -1;
 if(s->binding.started&&hc_direct_save_binding_close(&s->binding))return -1;
 s->started=0;return 0;
}
static int ready(HCDirectPendingCommand *s,int profiles,const char *root,int input,int output){
 if(!s||s->started||s->lock!=-1||s->binding.started||s->recovery.workspace!=-1||s->recovery.file!=-1||s->recovery.metadata!=-1||
    s->inventory.scan!=-1||s->inventory.workspace!=-1||profiles<3||input<0||output<0||input==output||profiles==input||profiles==output||!root){errno=EINVAL;return -1;}
 s->started=1;return 0;
}
static int bind_and_lock(HCDirectPendingCommand *s,int profiles,const char *root,const HCLaunchRequest *request){
 if(hc_direct_save_parent_prepare(&s->binding,profiles,root,request,geteuid()))return errno==ENOENT?1:-1;
 return hc_direct_save_reserve(s->binding.dirs[4],&s->lock);
}
int hc_direct_pending_observe(HCDirectPendingCommand *s,int profiles,const char *root,int input,int output){
 unsigned char request_bytes[HC_LAUNCH_REQUEST_SIZE+40],record[HC_DIRECT_PENDING_BYTES];
 HCLaunchRequest request;char workspace[41];int result=-1,error=0;
 if(ready(s,profiles,root,input,output))return -1;
 if(read_exact(input,request_bytes,sizeof request_bytes)||hc_launch_request_decode(request_bytes,HC_LAUNCH_REQUEST_SIZE,&request))goto done;
 memcpy(workspace,request_bytes+HC_LAUNCH_REQUEST_SIZE,40);workspace[40]=0;
 if(bind_and_lock(s,profiles,root,&request)||hc_direct_pending_collect(&s->recovery,&s->binding,workspace,record)||
    hc_direct_save_parent_recheck(&s->binding))goto done;
 result=0;
done:
 error=errno;
 if(hc_direct_pending_command_close(s))return -1;
 if(!result&&write_exact(output,record,sizeof record)){result=-1;error=errno;}
 if(result)errno=error?error:EIO;return result;
}
int hc_direct_pending_list(HCDirectPendingCommand *s,int profiles,const char *root,int input,int output){
 unsigned char request_bytes[HC_LAUNCH_REQUEST_SIZE],reply[10+256*43];HCDirectPendingInventoryEntry entries[256];
 HCLaunchRequest request;size_t count=0,used=0;int result=-1,error=0;
 if(ready(s,profiles,root,input,output))return -1;
 if(read_exact(input,request_bytes,sizeof request_bytes)||hc_launch_request_decode(request_bytes,sizeof request_bytes,&request))goto done;
 int bound=bind_and_lock(s,profiles,root,&request);if(bound<0)goto done;
 /* A missing hierarchy cannot be locked against concurrent creation. Report
  * unknown rather than claiming there are no outstanding sessions. */
 if(bound>0){memcpy(reply,"HCDPIN1\0",8);reply[8]=reply[9]=255;result=0;goto done;}
 if(hc_direct_pending_inventory(&s->inventory,&s->binding,entries,256,&count)||
    hc_direct_save_parent_recheck(&s->binding))goto done;
 memcpy(reply,"HCDPIN1\0",8);
 for(size_t i=0;i<count;i++){
  size_t offset=10+used*43;memcpy(reply+offset,entries[i].workspace,40);
  reply[offset+40]=(unsigned char)entries[i].record_state;
  reply[offset+41]=(unsigned char)entries[i].record_bytes;reply[offset+42]=(unsigned char)(entries[i].record_bytes>>8);used++;
 }
 reply[8]=(unsigned char)used;reply[9]=(unsigned char)(used>>8);result=0;
done:
 error=errno;if(hc_direct_pending_command_close(s))return -1;
 if(!result&&write_exact(output,reply,10+used*43)){result=-1;error=errno;}
 if(result)errno=error?error:EIO;return result;
}
