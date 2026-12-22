/* Display-only fixture for the isolated ARM guest. No framebuffer, sound,
 * input handling, signal handling, game data or storage behavior is emulated
 * by this library. The real frontend decides when to exit and flush SRAM. */
#include <errno.h>
#include <linux/fb.h>
#include <stdarg.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
typedef unsigned int U;
typedef int I;
typedef void *Handle;
static U next = 20;
static Handle context;
/* The guest has no framebuffer device. Only supply its display dimensions. */
int ioctl(int fd, unsigned long op, ...) {
    (void)fd;
    if (op != FBIOGET_VSCREENINFO) { errno = ENOTTY; return -1; }
    va_list args;
    va_start(args, op);
    struct fb_var_screeninfo *info = va_arg(args, struct fb_var_screeninfo *);
    va_end(args);
    memset(info, 0, sizeof *info);
    info->xres = 1280; info->yres = 720; info->bits_per_pixel = 32;
    return 0;
}
Handle eglGetDisplay(Handle d) { (void)d; return (Handle)1; }
U eglInitialize(Handle d, I *major, I *minor) {
    (void)d; *major=1; *minor=4; return 1;
}
U eglChooseConfig(Handle d, const I *attrs, Handle *cfg, I n, I *count) {
    (void)d; (void)attrs;
    if (n > 0 && cfg) *cfg=(Handle)2;
    *count=1; return 1;
}
Handle eglCreateContext(Handle d, Handle cfg, Handle parent, const I *attrs) {
    (void)d; (void)cfg; (void)parent; (void)attrs; return (Handle)3;
}
Handle eglCreateWindowSurface(Handle d, Handle cfg, Handle window, const I *attrs) {
    (void)d; (void)cfg; (void)window; (void)attrs; return (Handle)4;
}
U eglMakeCurrent(Handle d,Handle draw,Handle read,Handle ctx) {
    (void)d; (void)draw; (void)read; context=ctx; return 1;
}
Handle eglGetCurrentContext(void) {return context;}
I eglGetError(void) {return 0x3000;}
const char *eglQueryString(Handle d, I name){(void)d; (void)name; return "";}
Handle eglGetProcAddress(const char *name) {(void)name;return 0;}
U eglQuerySurface(Handle d, Handle s, I key, I *value) {
    (void)d; (void)s; *value=(key==0x3057 ? 1280 : 720);return 1;
}
U eglGetConfigAttrib(Handle d, Handle cfg, I key, I *value) {
    (void)d;(void)cfg;(void)key;*value=8;return 1;
}
U eglSwapBuffers(Handle d, Handle surface) {
    static U count;
    (void)d;(void)surface;
    if (++count == 20) {
        const char msg[]="GUEST_DISPLAY_ACTIVE\n";
        (void)write(2,msg,sizeof msg-1);
    }
    usleep(16000); return 1;
}
const char *glGetString(U key) {
    if (key==0x1f02) return "OpenGL ES 2.0";
    if (key==0x1f03) return "";
    if (key==0x8b8c) return "OpenGL ES GLSL ES 1.00";
    return "Guest display";
}
void glGetIntegerv(U key,I *value){*value=key==0x0d33 ? 4096:8;}
void glGetShaderiv(U id,U key,I *value){(void)id;*value=(key==0x8b81);}
void glGetProgramiv(U id,U key,I *value){(void)id;*value=(key==0x8b82);}
U glCheckFramebufferStatus(U what){(void)what;return 0x8cd5;}
U glCreateShader(U what){(void)what;return next++;}
U glCreateProgram(void){return next++;}
I glGetUniformLocation(U id,const char *name){(void)id;(void)name;return -1;}
I glGetAttribLocation(U id,const char *name){(void)id;(void)name;return -1;}
void glGenTextures(I n,U *out){while(n-->0)*out++=next++;}
void glGenBuffers(I n,U *out){glGenTextures(n,out);}
void glGenFramebuffers(I n,U *out){glGenTextures(n,out);}
void glGenRenderbuffers(I n,U *out){glGenTextures(n,out);}
/* Only the result is consumed by this ARM guest. These entry points never
 * draw to a device or dereference arguments. */
#define STUB(f) U f(void){return 1;}
STUB(eglDestroySurface) STUB(eglDestroyContext) STUB(eglSwapInterval) STUB(eglTerminate)
STUB(glIsProgram) STUB(glActiveTexture) STUB(glUniform1fv) STUB(glGetProgramInfoLog)
STUB(glBlendFunc) STUB(glUniform2fv) STUB(glDrawArrays) STUB(glRenderbufferStorage)
STUB(glUniform1f) STUB(glClear) STUB(glBufferData) STUB(glUniformMatrix4fv)
STUB(glTexParameteri) STUB(glDisableVertexAttribArray) STUB(glBindFramebuffer)
STUB(glTexImage2D) STUB(glEnable) STUB(glUseProgram) STUB(glGenerateMipmap)
STUB(glPixelStorei) STUB(glFramebufferTexture2D) STUB(glShaderSource) STUB(glUniform3f)
STUB(glBindBuffer) STUB(glVertexAttribPointer) STUB(glDeleteShader) STUB(glUniform3fv)
STUB(glFinish) STUB(glClearColor) STUB(glUniform4fv) STUB(glBlendEquation)
STUB(glUniform2f) STUB(glFlush) STUB(glCompileShader) STUB(glReadPixels) STUB(glUniform1i)
STUB(glDeleteBuffers) STUB(glEnableVertexAttribArray) STUB(glUniform4f) STUB(glTexSubImage2D)
STUB(glAttachShader) STUB(glBindRenderbuffer) STUB(glDeleteTextures) STUB(glBindTexture)
STUB(glFramebufferRenderbuffer) STUB(glLinkProgram) STUB(glDisable) STUB(glGetShaderInfoLog)
STUB(glViewport) STUB(glDeleteFramebuffers) STUB(glDeleteRenderbuffers) STUB(glDeleteProgram)
