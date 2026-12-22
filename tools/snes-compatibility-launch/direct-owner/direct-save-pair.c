#include "direct-save-pair.h"
#include "direct-save-binding.h"
#include "mbedtls/sha256.h"
#include <errno.h>
#include <stdint.h>
#include <string.h>
#include <sys/wait.h>

enum { CORE_OFFSET=115, SRAM_OFFSET=179, RTC_OFFSET=183, HASH_OFFSET=187 };
static void store32(unsigned char *p,uint32_t value){for(unsigned i=0;i<4;i++)p[i]=(unsigned char)(value>>(8*i));}
static uint32_t load32(const unsigned char *p){uint32_t v=0;for(unsigned i=0;i<4;i++)v|=(uint32_t)p[i]<<(8*i);return v;}
static int digest(const unsigned char *head,const void *a,size_t an,const void *b,size_t bn,unsigned char out[32]){
 mbedtls_sha256_context h;int bad;mbedtls_sha256_init(&h);
 bad=mbedtls_sha256_starts(&h,0)||mbedtls_sha256_update(&h,head,HASH_OFFSET);
 if(!bad&&an)bad=mbedtls_sha256_update(&h,a,an);
 if(!bad&&bn)bad=mbedtls_sha256_update(&h,b,bn);
 if(!bad)bad=mbedtls_sha256_finish(&h,out);
 mbedtls_sha256_free(&h);if(bad){errno=EIO;return -1;}return 0;
}
int hc_direct_pair_encode(const HCLaunchRequest *r,const void *sram,size_t sn,const void *rtc,size_t rn,void *out,size_t capacity,size_t *written){
 unsigned char head[HC_DIRECT_PAIR_HEADER]={0},sum[32];
 if(!r||!out||!written||(!sn&&!rn)||sn>HC_DIRECT_PAIR_REGION_MAX||rn>HC_DIRECT_PAIR_REGION_MAX||
    (sn&&!sram)||(rn&&!rtc)||capacity<HC_DIRECT_PAIR_HEADER+sn+rn){errno=EINVAL;return -1;}
 memcpy(head,"HCSPV1\0\0",8);if(hc_launch_request_encode(r,head+8))return -1;
 memcpy(head+CORE_OFFSET,HC_DIRECT_SAVE_CORE_SHA256,64);store32(head+SRAM_OFFSET,(uint32_t)sn);store32(head+RTC_OFFSET,(uint32_t)rn);
 if(digest(head,sram,sn,rtc,rn,sum))return -1;memcpy(head+HASH_OFFSET,sum,sizeof sum);
 unsigned char *dst=out;memcpy(dst,head,sizeof head);if(sn)memcpy(dst+sizeof head,sram,sn);if(rn)memcpy(dst+sizeof head+sn,rtc,rn);
 *written=sizeof head+sn+rn;return 0;
}
int hc_direct_pair_decode(const void *input,size_t length,const HCLaunchRequest *expected,HCDirectSavePairView *out){
 const unsigned char *p=input;HCLaunchRequest found;unsigned char canonical[HC_LAUNCH_REQUEST_SIZE],sum[32];HCDirectSavePairView result={0};
 if(!p||!out||!expected||length<HC_DIRECT_PAIR_HEADER||length>HC_DIRECT_PAIR_MAX||hc_launch_request_encode(expected,canonical)||
    memcmp(p,"HCSPV1\0\0",8)||hc_launch_request_decode(p+8,HC_LAUNCH_REQUEST_SIZE,&found)||
    strcmp(found.game,expected->game)||strcmp(found.digest,expected->digest)||memcmp(p+CORE_OFFSET,HC_DIRECT_SAVE_CORE_SHA256,64)){errno=EINVAL;return -1;}
 size_t sn=load32(p+SRAM_OFFSET),rn=load32(p+RTC_OFFSET);
 if((!sn&&!rn)||sn>HC_DIRECT_PAIR_REGION_MAX||rn>HC_DIRECT_PAIR_REGION_MAX||length!=HC_DIRECT_PAIR_HEADER+sn+rn){errno=EINVAL;return -1;}
 if(digest(p,p+HC_DIRECT_PAIR_HEADER,sn,p+HC_DIRECT_PAIR_HEADER+sn,rn,sum)||memcmp(sum,p+HASH_OFFSET,sizeof sum)){errno=EIO;return -1;}
 result.request=found;result.sram=sn?p+HC_DIRECT_PAIR_HEADER:NULL;result.rtc=rn?p+HC_DIRECT_PAIR_HEADER+sn:NULL;result.sram_size=sn;result.rtc_size=rn;*out=result;return 0;
}

enum { UNCERTAIN_NONCE=115,UNCERTAIN_FLAGS=131,UNCERTAIN_BUNDLE_HASH=135,UNCERTAIN_HASH=167 };
static int hash_bytes(const void *bytes,size_t length,unsigned char out[32]){
 mbedtls_sha256_context h;mbedtls_sha256_init(&h);int bad=mbedtls_sha256_starts(&h,0);
 if(!bad&&length)bad=mbedtls_sha256_update(&h,bytes,length);
 if(!bad)bad=mbedtls_sha256_finish(&h,out);mbedtls_sha256_free(&h);
 if(bad){errno=EIO;return -1;}return 0;
}
static int uncertain_bundle(const HCLaunchRequest *r,const void *bundle,size_t length,unsigned *observed,unsigned char sum[32]){
 memset(sum,0,32);*observed=0;if(!bundle&&!length)return 0;
 if(!bundle||!length){errno=EINVAL;return -1;}HCDirectSavePairView view={0};
 if(hc_direct_pair_decode(bundle,length,r,&view))return -1;
 if(memcmp(view.request.session,r->session,16)||view.request.epoch!=r->epoch){errno=EIO;return -1;}
 *observed=(view.sram_size?1u:0u)|(view.rtc_size?2u:0u);return hash_bytes(bundle,length,sum);
}
int hc_direct_uncertain_encode(const HCLaunchRequest *r,const unsigned char nonce[16],unsigned required,unsigned empty,int status,
                               const void *bundle,size_t length,unsigned char out[HC_DIRECT_UNCERTAIN_BYTES]){
 unsigned char frame[HC_DIRECT_UNCERTAIN_BYTES]={0},sum[32];unsigned observed=0,any=0;int type=0,code=0;
 if(!r||!nonce||!out||required>3||empty>3){errno=EINVAL;return -1;}for(size_t i=0;i<16;i++)any|=nonce[i];
 if(WIFSIGNALED(status)){type=2;code=WTERMSIG(status);}
 else if(WIFEXITED(status)&&WEXITSTATUS(status)!=0){type=1;code=WEXITSTATUS(status);}
 if(!any||!type||code<1||code>255||(type==2&&code>127)){errno=EINVAL;return -1;}
 memcpy(frame,"HCUV1\0\0\0",8);if(hc_launch_request_encode(r,frame+8)||uncertain_bundle(r,bundle,length,&observed,sum))return -1;
 if(empty&observed){errno=EINVAL;return -1;}
 memcpy(frame+UNCERTAIN_NONCE,nonce,16);frame[UNCERTAIN_FLAGS]=(unsigned char)required;frame[UNCERTAIN_FLAGS+1]=(unsigned char)(observed|(empty<<2));
 frame[UNCERTAIN_FLAGS+2]=(unsigned char)type;frame[UNCERTAIN_FLAGS+3]=(unsigned char)code;memcpy(frame+UNCERTAIN_BUNDLE_HASH,sum,32);
 if(hash_bytes(frame,UNCERTAIN_HASH,sum))return -1;memcpy(frame+UNCERTAIN_HASH,sum,32);memcpy(out,frame,sizeof frame);return 0;
}
int hc_direct_uncertain_decode(const void *input,size_t length,const HCLaunchRequest *expected,const unsigned char nonce[16],
                               const void *bundle,size_t bundle_size,HCDirectUncertainView *out){
 const unsigned char *p=input;unsigned char sum[32],bundle_sum[32],canonical[HC_LAUNCH_REQUEST_SIZE];unsigned observed=0,any=0;
 HCDirectUncertainView view={0};
 if(!p||length!=HC_DIRECT_UNCERTAIN_BYTES||!expected||!nonce||!out||hc_launch_request_encode(expected,canonical)||
    memcmp(p,"HCUV1\0\0\0",8)||hc_launch_request_decode(p+8,HC_LAUNCH_REQUEST_SIZE,&view.request)||
    strcmp(view.request.game,expected->game)||strcmp(view.request.digest,expected->digest)||memcmp(p+UNCERTAIN_NONCE,nonce,16)){errno=EINVAL;return -1;}
 for(size_t i=0;i<16;i++)any|=nonce[i];view.required=p[UNCERTAIN_FLAGS];view.observed=p[UNCERTAIN_FLAGS+1]&3u;view.empty=p[UNCERTAIN_FLAGS+1]>>2;
 int type=p[UNCERTAIN_FLAGS+2];view.code=p[UNCERTAIN_FLAGS+3];view.signaled=type==2;
 if(!any||view.required>3||view.empty>3||(view.observed&view.empty)||(type!=1&&type!=2)||view.code<1||(type==2&&view.code>127)||
    hash_bytes(p,UNCERTAIN_HASH,sum)||memcmp(sum,p+UNCERTAIN_HASH,32)||
    uncertain_bundle(&view.request,bundle,bundle_size,&observed,bundle_sum)||observed!=view.observed||
    memcmp(bundle_sum,p+UNCERTAIN_BUNDLE_HASH,32)){errno=EIO;return -1;}
 *out=view;return 0;
}
