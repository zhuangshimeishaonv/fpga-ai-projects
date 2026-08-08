// SPDX-License-Identifier: MIT
// Tiny 8-bit fbdev desktop for the DE1-SoC DoomGPU display.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <linux/input.h>
#include <linux/kd.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define W 320
#define H 200
#define MAX_INPUT_DEVICES 16

static uint8_t *fb;
static int fbfd = -1, ttyfd = -1;
static int input[MAX_INPUT_DEVICES], ninput;
static int mouse_x = 25, mouse_y = 55;
static int info_open;

static const char glyph_chars[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.:/+";
static const uint8_t glyphs[][7] = {
 {14,17,17,31,17,17,17},{30,17,17,30,17,17,30},{14,17,16,16,16,17,14},
 {30,17,17,17,17,17,30},{31,16,16,30,16,16,31},{31,16,16,30,16,16,16},
 {14,17,16,23,17,17,15},{17,17,17,31,17,17,17},{31,4,4,4,4,4,31},
 {7,2,2,2,18,18,12},{17,18,20,24,20,18,17},{16,16,16,16,16,16,31},
 {17,27,21,21,17,17,17},{17,25,21,19,17,17,17},{14,17,17,17,17,17,14},
 {30,17,17,30,16,16,16},{14,17,17,17,21,18,13},{30,17,17,30,20,18,17},
 {15,16,16,14,1,1,30},{31,4,4,4,4,4,4},{17,17,17,17,17,17,14},
 {17,17,17,17,17,10,4},{17,17,17,21,21,21,10},{17,17,10,4,10,17,17},
 {17,17,10,4,4,4,4},{31,1,2,4,8,16,31},
 {14,17,19,21,25,17,14},{4,12,4,4,4,4,14},{14,17,1,2,4,8,31},
 {30,1,1,14,1,1,30},{2,6,10,18,31,2,2},{31,16,30,1,1,17,14},
 {6,8,16,30,17,17,14},{31,1,2,4,8,8,8},{14,17,17,14,17,17,14},
 {14,17,17,15,1,2,12},{0,0,0,31,0,0,0},{0,4,0,0,4,0,0},
 {0,0,0,0,0,12,12},{2,2,4,4,8,8,16},{0,4,4,31,4,4,0},{4,4,31,4,31,4,4}
};

static void pixel(int x, int y, uint8_t c) {
    if ((unsigned)x < W && (unsigned)y < H) fb[y * W + x] = c;
}
static void rect(int x, int y, int w, int h, uint8_t c) {
    int yy;
    if (x < 0 || y < 0 || x + w > W || y + h > H) return;
    for (yy = 0; yy < h; ++yy) memset(fb + (y + yy) * W + x, c, w);
}
static void frame(int x, int y, int w, int h, uint8_t c) {
    rect(x,y,w,1,c); rect(x,y+h-1,w,1,c); rect(x,y,1,h,c); rect(x+w-1,y,1,h,c);
}
static const uint8_t *glyph(char ch) {
    const char *p;
    if (ch >= 'a' && ch <= 'z') ch -= 32;
    p = strchr(glyph_chars, ch);
    return p ? glyphs[p - glyph_chars] : NULL;
}
static void text(int x, int y, const char *s, uint8_t c) {
    for (; *s; ++s, x += 6) {
        const uint8_t *g = glyph(*s); int yy, xx;
        if (!g) continue;
        for (yy=0; yy<7; ++yy) for (xx=0; xx<5; ++xx)
            if (g[yy] & (16 >> xx)) pixel(x+xx,y+yy,c);
    }
}
static void palette(void) {
    uint16_t r[256]={0},g[256]={0},b[256]={0}; struct fb_cmap cm; int i;
    const uint8_t base[][3]={{8,15,31},{17,30,58},{29,47,82},{43,66,107},
      {10,10,14},{235,239,247},{62,180,137},{244,174,70},{222,80,86},
      {97,154,232},{174,112,230},{80,90,110},{25,28,38},{196,204,220}};
    for(i=0;i<14;i++){r[i]=base[i][0]*257;g[i]=base[i][1]*257;b[i]=base[i][2]*257;}
    memset(&cm,0,sizeof(cm)); cm.len=256; cm.red=r; cm.green=g; cm.blue=b;
    ioctl(fbfd, FBIOPUTCMAP, &cm);
}
static void icon(int x,int y,uint8_t color,const char *label,int kind) {
    rect(x,y,52,45,4); frame(x,y,52,45,11); rect(x+15,y+5,22,22,color);
    if(kind==0){ frame(x+19,y+9,14,14,5); text(x+21,y+12,"D",5); }
    if(kind==1){ frame(x+18,y+9,16,13,5); text(x+20,y+12,">",5); }
    if(kind==2){ rect(x+19,y+10,14,3,5); rect(x+19,y+16,14,3,5); }
    text(x+4,y+33,label,5);
}
static int eth_up(void) {
    char s[16]={0}; int fd=open("/sys/class/net/eth0/operstate",O_RDONLY);
    if(fd<0)return 0; read(fd,s,sizeof(s)-1); close(fd); return !strncmp(s,"up",2);
}
static void draw(void) {
    int y; char host[32]="DE1SOC";
    for(y=0;y<H;y++) rect(0,y,W,1,(y<80)?1:(y<150?2:3));
    rect(0,0,W,18,12); text(7,6,"DE1-SOC LINUX",5); text(233,6,eth_up()?"ETH0:UP":"ETH0:DOWN",eth_up()?6:8);
    icon(18,35,8,"DOOM",0); icon(82,35,9,"SHELL",1); icon(146,35,10,"SYSTEM",2);
    rect(0,181,W,19,12); text(7,187,"F1 DOOM  F2 SHELL  F3 INFO",13);
    gethostname(host,sizeof(host)-1); text(210,165,host,13);
    if(info_open){rect(45,92,230,65,4);frame(45,92,230,65,13);text(56,102,"SYSTEM INFORMATION",5);
      text(56,116,"CPU: DUAL CORTEX-A9",13);text(56,127,"VIDEO: DOOMGPU 320X200X8",13);
      text(56,138,"USB + ETHERNET + SSH READY",13);}
    frame(mouse_x-2,mouse_y-2,5,5,5); pixel(mouse_x,mouse_y,8);
}
static void mode(int graphics){if(ttyfd>=0)ioctl(ttyfd,KDSETMODE,graphics?KD_GRAPHICS:KD_TEXT);}
static void run_child(char *const argv[], int shell) {
    pid_t p; mode(0); p=fork();
    if(p==0){ if(shell) execl("/bin/sh","sh",NULL); else execv(argv[0],argv); _exit(127); }
    if(p>0) while(waitpid(p,NULL,0)<0&&errno==EINTR){} mode(1); palette(); draw();
}
static void launch_doom(void) {
    char *a[]={"/usr/games/doom","-iwad","/usr/share/games/doom/freedoom1.wad",NULL}; run_child(a,0);
}
static void action(int a){if(a==1)launch_doom();else if(a==2){char *x[]={NULL};run_child(x,1);}else if(a==3){info_open=!info_open;draw();}}
static void open_inputs(void) {
    DIR *d=opendir("/dev/input"); struct dirent *e; char p[128];
    if(!d)return; while((e=readdir(d))&&ninput<MAX_INPUT_DEVICES) if(!strncmp(e->d_name,"event",5)){
      snprintf(p,sizeof(p),"/dev/input/%s",e->d_name); input[ninput]=open(p,O_RDONLY|O_NONBLOCK); if(input[ninput]>=0)ninput++;}
    closedir(d);
}
int main(void) {
    struct fb_var_screeninfo v; struct fb_fix_screeninfo f; struct pollfd pf[MAX_INPUT_DEVICES];
    fbfd=open("/dev/fb0",O_RDWR); if(fbfd<0)return 1;
    if(ioctl(fbfd,FBIOGET_VSCREENINFO,&v)||ioctl(fbfd,FBIOGET_FSCREENINFO,&f)||v.xres!=W||v.yres!=H||v.bits_per_pixel!=8)return 2;
    fb=mmap(NULL,W*H,PROT_READ|PROT_WRITE,MAP_SHARED,fbfd,0); if(fb==MAP_FAILED)return 3;
    ttyfd=open("/dev/tty1",O_RDWR); mode(1); palette(); open_inputs(); draw();
    for(;;){int i,n;for(i=0;i<ninput;i++){pf[i].fd=input[i];pf[i].events=POLLIN;} n=poll(pf,ninput,250);
      if(n<=0)continue;for(i=0;i<ninput;i++)if(pf[i].revents&POLLIN){struct input_event ev[16];int k=read(input[i],ev,sizeof(ev))/sizeof(ev[0]),j;
        for(j=0;j<k;j++){if(ev[j].type==EV_REL){if(ev[j].code==REL_X)mouse_x+=ev[j].value;if(ev[j].code==REL_Y)mouse_y+=ev[j].value;
          if(mouse_x<2)mouse_x=2;if(mouse_x>W-3)mouse_x=W-3;if(mouse_y<20)mouse_y=20;if(mouse_y>H-3)mouse_y=H-3;draw();}
          if(ev[j].type==EV_KEY&&ev[j].value==1){int a=0;if(ev[j].code==KEY_F1)a=1;else if(ev[j].code==KEY_F2)a=2;else if(ev[j].code==KEY_F3)a=3;
            else if(ev[j].code==BTN_LEFT){if(mouse_y>=35&&mouse_y<80){if(mouse_x<70)a=1;else if(mouse_x<134)a=2;else if(mouse_x<198)a=3;}}
            if(a)action(a);}}
      }}
}
