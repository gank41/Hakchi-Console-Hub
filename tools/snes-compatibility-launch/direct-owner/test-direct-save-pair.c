#define _POSIX_C_SOURCE 200809L
#include "direct-save-pair.h"
#include <assert.h>
#include <stdint.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void write_fixture(const char *suffix,const void *bytes,size_t size){
 const char *base=getenv("HC_DIRECT_PAIR_FIXTURE");if(!base)return;
 char name[4096];int length=snprintf(name,sizeof name,"%s%s",base,suffix);
 assert(length>0&&(size_t)length<sizeof name);FILE *out=fopen(name,"wb");
 assert(out&&fwrite(bytes,1,size,out)==size&&!fclose(out));
}
int main(void){
 HCLaunchRequest request={.game="CLV-U-ABCDE",.digest="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",.session={7},.epoch=4};
 unsigned char *encoded=malloc(HC_DIRECT_PAIR_MAX);assert(encoded);size_t size=999;
 assert(!hc_direct_pair_encode(&request,"save",4,"clock",5,encoded,HC_DIRECT_PAIR_MAX,&size));
 write_fixture("",encoded,size);
 HCDirectSavePairView pair={0};assert(!hc_direct_pair_decode(encoded,size,&request,&pair));
 assert(pair.sram_size==4&&pair.rtc_size==5&&!memcmp(pair.sram,"save",4)&&!memcmp(pair.rtc,"clock",5));
 HCLaunchRequest later=request;later.epoch=8;later.session[0]=9;
 assert(!hc_direct_pair_decode(encoded,size,&later,&pair));
 later.game[6]='Z';assert(hc_direct_pair_decode(encoded,size,&later,&pair)<0);
 later=request;later.digest[0]='0';assert(hc_direct_pair_decode(encoded,size,&later,&pair)<0);
 unsigned char *mutated=malloc(size);assert(mutated);
 for(size_t i=0;i<4;i++){
  static const size_t positions[]={115,179,187,219};memcpy(mutated,encoded,size);mutated[positions[i]]^=1;
  HCDirectSavePairView unchanged=pair;assert(hc_direct_pair_decode(mutated,size,&request,&pair)<0&&!memcmp(&pair,&unchanged,sizeof pair));
 }
 free(mutated);
 assert(hc_direct_pair_decode(encoded,size-1,&request,&pair)<0);
 assert(hc_direct_pair_encode(&request,NULL,0,NULL,0,encoded,HC_DIRECT_PAIR_MAX,&size)<0);
 size_t unchanged_size=size;unsigned char first_byte=encoded[0];
 assert(hc_direct_pair_encode(&request,"save",4,NULL,0,encoded,4,&size)<0&&size==unchanged_size&&encoded[0]==first_byte);
 assert(!hc_direct_pair_encode(&request,"save",4,NULL,0,encoded,HC_DIRECT_PAIR_MAX,&size));
 write_fixture(".sram",encoded,size);
 assert(!hc_direct_pair_decode(encoded,size,&request,&pair)&&pair.sram_size==4&&pair.rtc_size==0);
 assert(!hc_direct_pair_encode(&request,NULL,0,"clock",5,encoded,HC_DIRECT_PAIR_MAX,&size));
 write_fixture(".clock",encoded,size);
 assert(!hc_direct_pair_decode(encoded,size,&request,&pair)&&pair.sram_size==0&&pair.rtc_size==5);
 unsigned char nonce[16]={4},meta[HC_DIRECT_UNCERTAIN_BYTES],damaged[HC_DIRECT_UNCERTAIN_BYTES];
 HCDirectUncertainView observation={0};
 assert(!hc_direct_uncertain_encode(&request,nonce,3,1,SIGTERM,encoded,size,meta));
 assert(!hc_direct_uncertain_decode(meta,sizeof meta,&request,nonce,encoded,size,&observation));
 assert(observation.required==3&&observation.observed==2&&observation.empty==1&&observation.signaled&&observation.code==SIGTERM);
 for(size_t i=0;i<sizeof meta;i++){memcpy(damaged,meta,sizeof meta);damaged[i]^=1;HCDirectUncertainView before=observation;
  assert(hc_direct_uncertain_decode(damaged,sizeof damaged,&request,nonce,encoded,size,&observation)<0&&!memcmp(&before,&observation,sizeof before));}
 unsigned char wrong_nonce[16]={5};assert(hc_direct_uncertain_decode(meta,sizeof meta,&request,wrong_nonce,encoded,size,&observation)<0);
 assert(hc_direct_uncertain_decode(meta,sizeof meta,&request,nonce,encoded,size-1,&observation)<0);
 assert(hc_direct_uncertain_encode(&request,nonce,3,2,SIGTERM,encoded,size,meta)<0);
 assert(!hc_direct_uncertain_encode(&request,nonce,3,3,SIGTERM,NULL,0,meta));
 assert(!hc_direct_uncertain_decode(meta,sizeof meta,&request,nonce,NULL,0,&observation)&&!observation.observed&&observation.empty==3);
 unsigned char *maximum=calloc(HC_DIRECT_PAIR_REGION_MAX,1);assert(maximum);
 assert(!hc_direct_pair_encode(&request,maximum,HC_DIRECT_PAIR_REGION_MAX,maximum,HC_DIRECT_PAIR_REGION_MAX,encoded,HC_DIRECT_PAIR_MAX,&size));
 write_fixture(".maximum",encoded,size);
 assert(size==HC_DIRECT_PAIR_MAX&&!hc_direct_pair_decode(encoded,size,&request,&pair));
 assert(pair.sram_size==HC_DIRECT_PAIR_REGION_MAX&&pair.rtc_size==HC_DIRECT_PAIR_REGION_MAX);
 assert(hc_direct_pair_encode(&request,maximum,HC_DIRECT_PAIR_REGION_MAX+1,NULL,0,encoded,HC_DIRECT_PAIR_MAX,&size)<0);free(maximum);
 free(encoded);return 0;
}
