#ifndef HC_DIRECT_PLAYER_ARGS_H
#define HC_DIRECT_PLAYER_ARGS_H
#include <errno.h>
#include <stdio.h>
#include <string.h>

/* Build only paths and argv for an offline candidate. The caller authenticates
 * and holds both descriptors, frontend/core/config, and selected session.
 * IMPORTANT: real RetroArch 1.7 host tests show that -s with a file can be
 * ignored for descriptor-backed content. This is not a working save contract
 * and must not be used for persistent sync until corrected and verified. */
typedef struct {char content[64],save[160];char *argv[10];} HCCandidatePlayerArgs;
static inline int hc_direct_player_args(int rom_fd,int profile_fd,const char *sram_name,HCCandidatePlayerArgs *a){
 if(!a||rom_fd<3||profile_fd<3||rom_fd==profile_fd||!sram_name||strnlen(sram_name,69)!=68||strcmp(sram_name+64,".srm")){errno=EINVAL;return -1;}
 for(size_t i=0;i<64;i++)if(!((sram_name[i]>='0'&&sram_name[i]<='9')||(sram_name[i]>='a'&&sram_name[i]<='f'))){errno=EINVAL;return -1;}
 HCCandidatePlayerArgs result={0};
 int cn=snprintf(result.content,sizeof result.content,"/proc/self/fd/%d",rom_fd);
 int sn=snprintf(result.save,sizeof result.save,"/proc/self/fd/%d/%s",profile_fd,sram_name);
 if(cn<=0||(size_t)cn>=sizeof result.content||sn<=0||(size_t)sn>=sizeof result.save){errno=EOVERFLOW;return -1;}
 *a=result;
 a->argv[0]="retroarch";a->argv[1]="-c";a->argv[2]="/run/swifthakchi/compat/retroarch.cfg";
 a->argv[3]="-f";a->argv[4]="-L";a->argv[5]="/run/swifthakchi/compat/snes9x2010_libretro.so";
 a->argv[6]="-s";a->argv[7]=a->save;a->argv[8]=a->content;a->argv[9]=NULL;return 0;
}

/* Session candidate: the caller must authenticate the base configuration and
 * the held unlinked append-config that selects the private profile descriptor.
 * The tested host and headless ARM RetroArch 1.7 builds use the content
 * descriptor number as the basename. Real console behavior remains unverified.
 * No -s filename is passed: the real host player ignores that override.
 * The console bootstrap and the player's actual configuration are not yet
 * authenticated or connected by this argument builder. */
static inline int hc_direct_player_session_args(int rom_fd,int profile_fd,int config_fd,const char *sram_name,HCCandidatePlayerArgs *a){
 char expected[69];if(!a||rom_fd<3||profile_fd<3||config_fd<3||rom_fd==profile_fd||rom_fd==config_fd||profile_fd==config_fd||!sram_name){errno=EINVAL;return -1;}
 int e=snprintf(expected,sizeof expected,"%d.srm",rom_fd);
 if(e<=0||(size_t)e>=sizeof expected||strcmp(sram_name,expected)){errno=EINVAL;return -1;}
 HCCandidatePlayerArgs result={0};
 int cn=snprintf(result.content,sizeof result.content,"/proc/self/fd/%d",rom_fd);
 int pn=snprintf(result.save,sizeof result.save,"/proc/self/fd/%d",config_fd);
 if(cn<=0||(size_t)cn>=sizeof result.content||pn<=0||(size_t)pn>=sizeof result.save){errno=EOVERFLOW;return -1;}
 *a=result;
 a->argv[0]="retroarch";a->argv[1]="-c";a->argv[2]="/run/swifthakchi/compat/retroarch.cfg";
 a->argv[3]="-f";a->argv[4]="-L";a->argv[5]="/run/swifthakchi/compat/snes9x2010_libretro.so";
 a->argv[6]="--appendconfig";a->argv[7]=a->save;a->argv[8]=a->content;a->argv[9]=NULL;return 0;
}
#endif
