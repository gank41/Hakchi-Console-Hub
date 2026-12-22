#ifndef HC_DIRECT_SAVE_NAME_H
#define HC_DIRECT_SAVE_NAME_H
#include <stddef.h>
#include <string.h>
static inline int hc_direct_save_name_valid(const char *name){
 if(!name)return 0;size_t length=strnlen(name,128);
 if(length<5||length>=128||strcmp(name+length-4,".srm")||strstr(name,".."))return 0;
 for(size_t n=0;n<length;n++){unsigned char c=(unsigned char)name[n];
  if(!((c>='A'&&c<='Z')||(c>='a'&&c<='z')||(c>='0'&&c<='9')||c=='_'||c=='-'||c=='.'))return 0;}
 return 1;
}
#endif
