#include "ram-menu-transition-args.h"
#include <stddef.h>
static int number(const char *s){
 if(!s || !*s || (*s=='0' && s[1]))return -1;
 int value=0;unsigned n=0;
 while(*s){if(*s<'0'||*s>'9'||++n>3)return -1;value=value*10+(*s++-'0');}
 return value>=3 && value<=255 ? value : -1;
}
int hc_ram_menu_transition_args(int argc,const char *const argv[],int *wait_fd,int *start_fd,int *finish_fd){
 if(argc!=4 || !argv || !argv[0] || !wait_fd || !start_fd || !finish_fd || wait_fd==start_fd || wait_fd==finish_fd || start_fd==finish_fd)return -1;
 int w=number(argv[1]),s=number(argv[2]),f=number(argv[3]);
 if(w<0 || s<0 || f<0 || w==s || w==f || s==f)return -1;
 *wait_fd=w;*start_fd=s;*finish_fd=f;return 0;
}
