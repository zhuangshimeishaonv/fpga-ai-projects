/*
 * High-detail static 3D still life for the DE1-SoC voxel GPU.
 *
 * The scene is built once as thousands of shaded screen-space triangles,
 * replayed through twenty 160x96 render tiles, flushed into a native 640x480
 * RGB565 DDR framebuffer, then presented by the PL scanout engine.
 */
#include <stdint.h>
#ifdef HOST_PREVIEW
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#endif

#define CSR_BASE       0xff200000u
#define RING_BASE      0x02000000u
#define RING_BYTES     0x00400000u
#define MAILBOX_BASE   0xffd08094u
#define FB_ADDR        0x20100000u
#define FB_STRIDE      1280u

#define REG_STATUS       3u
#define REG_CONTROL      4u
#define REG_FAULT        5u
#define REG_RING_SIZE    9u
#define REG_RING_HEAD   10u
#define REG_RING_TAIL   11u
#define REG_DOORBELL    12u
#define REG_FRONT_BUF   16u
#define REG_FRAME_COUNT 19u
#define REG_UNDERRUN    56u
#define STATUS_FLUSH_BUSY (1u << 3)

#define SCREEN_W 640
#define SCREEN_H 480
#define TILE_W   160
#define TILE_H   96
#define MAX_TRIS 12000
#define Z(value) ((value) / 2)

typedef struct {
    int16_t x0, y0, x1, y1, x2, y2;
    uint16_t depth;
    uint16_t color;
} tri_t;

static tri_t tris[MAX_TRIS];
static int32_t tri_count;
static uint32_t tail;

#ifdef HOST_PREVIEW
static volatile uint32_t host_ring[RING_BYTES / 4];
static volatile uint32_t *const ring = host_ring;
#else
static volatile uint32_t *const csr = (volatile uint32_t *)CSR_BASE;
static volatile uint32_t *const ring = (volatile uint32_t *)RING_BASE;
static volatile uint32_t *const mailbox = (volatile uint32_t *)MAILBOX_BASE;
#endif

static const int16_t circle_x[48] = {
    16384,16244,15826,15137,14189,12998,11585,9974,
    8192,6270,4240,2139,0,-2139,-4240,-6270,
    -8192,-9974,-11585,-12998,-14189,-15137,-15826,-16244,
    -16384,-16244,-15826,-15137,-14189,-12998,-11585,-9974,
    -8192,-6270,-4240,-2139,0,2139,4240,6270,
    8192,9974,11585,12998,14189,15137,15826,16244
};
static const int16_t circle_y[48] = {
    0,2139,4240,6270,8192,9974,11585,12998,
    14189,15137,15826,16244,16384,16244,15826,15137,
    14189,12998,11585,9974,8192,6270,4240,2139,
    0,-2139,-4240,-6270,-8192,-9974,-11585,-12998,
    -14189,-15137,-15826,-16244,-16384,-16244,-15826,-15137,
    -14189,-12998,-11585,-9974,-8192,-6270,-4240,-2139
};
static const int16_t sphere_nz[25] = {
    16384,16370,16327,16255,16155,16025,15864,15672,
    15447,15188,14894,14562,14189,13772,13308,12790,
    12212,11565,10837,10010,9057,7932,6548,4680,0
};

static uint16_t rgb565(int32_t r, int32_t g, int32_t b)
{
    if (r < 0) r = 0;
    if (r > 255) r = 255;
    if (g < 0) g = 0;
    if (g > 255) g = 255;
    if (b < 0) b = 0;
    if (b > 255) b = 255;
    return (uint16_t)(((uint32_t)r * 31 / 255) << 11 |
                      ((uint32_t)g * 63 / 255) << 5 |
                      ((uint32_t)b * 31 / 255));
}

static uint16_t lit_color(int32_t r, int32_t g, int32_t b, int32_t light)
{
    return rgb565(r * light / 256, g * light / 256, b * light / 256);
}

static void list_tri(int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                     int32_t x2, int32_t y2, int32_t depth, uint16_t color)
{
    int32_t area = (x1 - x0) * (y2 - y0) - (y1 - y0) * (x2 - x0);
    tri_t *t;

    if (!area || tri_count >= MAX_TRIS)
        return;
    if (depth < 1) depth = 1;
    if (depth > 65534) depth = 65534;
    t = &tris[tri_count++];
    t->x0 = (int16_t)x0; t->y0 = (int16_t)y0;
    t->x1 = (int16_t)x1; t->y1 = (int16_t)y1;
    t->x2 = (int16_t)x2; t->y2 = (int16_t)y2;
    t->depth = (uint16_t)depth;
    t->color = color;
}

static void list_rect(int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                      int32_t depth, uint16_t color)
{
    list_tri(x0,y0,x1,y0,x1,y1,depth,color);
    list_tri(x0,y0,x1,y1,x0,y1,depth,color);
}

static void list_quad(int32_t x0,int32_t y0,int32_t x1,int32_t y1,
                      int32_t x2,int32_t y2,int32_t x3,int32_t y3,
                      int32_t depth,uint16_t color)
{
    list_tri(x0,y0,x1,y1,x2,y2,depth,color);
    list_tri(x0,y0,x2,y2,x3,y3,depth,color);
}

static void thick_line(int32_t x0, int32_t y0, int32_t x1, int32_t y1,
                       int32_t width, int32_t depth, uint16_t color)
{
    int32_t dx = x1 - x0, dy = y1 - y0;
    int32_t scale = (dx < 0 ? -dx : dx) + (dy < 0 ? -dy : dy);
    int32_t px, py;

    if (!scale) return;
    px = -dy * width / scale;
    py =  dx * width / scale;
    list_quad(x0+px,y0+py,x1+px,y1+py,x1-px,y1-py,x0-px,y0-py,
              depth,color);
}

static void add_shadow(int32_t cx, int32_t cy, int32_t rx, int32_t ry,
                       int32_t depth, uint16_t color)
{
    int32_t j;
    for (j = 0; j < 48; ++j) {
        int32_t k = (j + 1) % 48;
        list_tri(cx, cy,
                 cx + ((int32_t)circle_x[j] * rx >> 14),
                 cy + ((int32_t)circle_y[j] * ry >> 14),
                 cx + ((int32_t)circle_x[k] * rx >> 14),
                 cy + ((int32_t)circle_y[k] * ry >> 14),
                 depth, color);
    }
}

static uint16_t sphere_color(int32_t br, int32_t bg, int32_t bb,
                             int32_t nx, int32_t ny, int32_t nz)
{
    /* Directional key light from upper-left-front. */
    int32_t dot = (-nx * 5200 - ny * 7600 + nz * 13200) >> 14;
    int32_t light = 82;
    int32_t d, spec;

    if (dot > 0)
        light += dot * 164 / 16384;
    /* Broad studio highlight around normal (-0.32,-0.46,0.82). */
    d = (nx + 5200); if (d < 0) d = -d;
    spec = (ny + 7600); if (spec < 0) spec = -spec;
    d += spec;
    spec = nz - 13400; if (spec < 0) spec = -spec;
    d += spec;
    if (d < 9000)
        light += (9000 - d) * 110 / 9000;
    if (light > 350) light = 350;
    return lit_color(br,bg,bb,light);
}

static void add_sphere(int32_t cx, int32_t cy, int32_t radius,
                       int32_t center_depth, int32_t depth_span,
                       int32_t br, int32_t bg, int32_t bb)
{
    int32_t ring_index, j;

    for (ring_index = 0; ring_index < 24; ++ring_index) {
        int32_t r0 = ring_index, r1 = ring_index + 1;
        int32_t nz0 = sphere_nz[r0], nz1 = sphere_nz[r1];
        for (j = 0; j < 48; ++j) {
            int32_t k = (j + 1) % 48;
            int32_t nx00 = circle_x[j] * r0 / 24;
            int32_t ny00 = circle_y[j] * r0 / 24;
            int32_t nx01 = circle_x[k] * r0 / 24;
            int32_t ny01 = circle_y[k] * r0 / 24;
            int32_t nx10 = circle_x[j] * r1 / 24;
            int32_t ny10 = circle_y[j] * r1 / 24;
            int32_t nx11 = circle_x[k] * r1 / 24;
            int32_t ny11 = circle_y[k] * r1 / 24;
            int32_t x00 = cx + (nx00 * radius >> 14);
            int32_t y00 = cy + (ny00 * radius >> 14);
            int32_t x01 = cx + (nx01 * radius >> 14);
            int32_t y01 = cy + (ny01 * radius >> 14);
            int32_t x10 = cx + (nx10 * radius >> 14);
            int32_t y10 = cy + (ny10 * radius >> 14);
            int32_t x11 = cx + (nx11 * radius >> 14);
            int32_t y11 = cy + (ny11 * radius >> 14);
            int32_t z0 = center_depth - (depth_span * nz0 >> 14);
            int32_t z1 = center_depth - (depth_span * nz1 >> 14);
            uint16_t c0 = sphere_color(br,bg,bb,
                (nx00+nx10+nx11)/3,(ny00+ny10+ny11)/3,
                (nz0+nz1+nz1)/3);
            uint16_t c1 = sphere_color(br,bg,bb,
                (nx00+nx11+nx01)/3,(ny00+ny11+ny01)/3,
                (nz0+nz1+nz0)/3);

            list_tri(x00,y00,x10,y10,x11,y11,(z0+z1+z1)/3,c0);
            list_tri(x00,y00,x11,y11,x01,y01,(z0+z1+z0)/3,c1);
        }
    }
}

static void add_pink_box(void)
{
    int32_t band;
    /* Front face: fine vertical studio-light gradient. */
    for (band = 0; band < 32; ++band) {
        int32_t y0 = 172 + band * 240 / 32;
        int32_t y1 = 172 + (band + 1) * 240 / 32;
        int32_t light = 300 - band * 2;
        list_rect(92,y0,275,y1,Z(33000),lit_color(239,142,166,light));
    }
    list_quad(275,172,302,192,302,412,275,412,Z(32000),
              rgb565(213,112,142));
    list_quad(92,172,275,172,302,192,118,192,Z(32500),
              rgb565(255,179,194));
}

static void add_rough_column(void)
{
    int32_t ix, iy;
    uint32_t hash = 0x12345678u;

    /* Front broken-stone face as many color facets. */
    for (iy = 0; iy < 8; ++iy)
        for (ix = 0; ix < 6; ++ix) {
            int32_t x0 = 512 + ix * 17;
            int32_t y0 = 298 + iy * 18;
            int32_t light0, light1;
            hash = hash * 1664525u + 1013904223u;
            light0 = 210 + (int32_t)((hash >> 27) & 31);
            hash = hash * 1664525u + 1013904223u;
            light1 = 204 + (int32_t)((hash >> 27) & 31);
            list_tri(x0,y0,x0+17,y0,x0+17,y0+18,Z(11500),
                     lit_color(213,204,182,light0));
            list_tri(x0,y0,x0+17,y0+18,x0,y0+18,Z(11501),
                     lit_color(205,196,177,light1));
        }
    list_quad(614,298,638,310,638,442,614,442,Z(10800),
              rgb565(177,169,151));
    list_quad(512,298,614,298,638,310,535,310,Z(11000),
              rgb565(238,231,208));
}

static void build_scene(void)
{
    int32_t band, i;
    static const int16_t arch_x[] =
        {342,350,363,380,401,425,450,474,495,511,522};
    static const int16_t arch_y[] =
        {329,281,233,190,153,132,147,183,231,278,326};

    tri_count = 0;

    /* Teal studio back wall with a fine light falloff. */
    for (band = 0; band < 60; ++band) {
        int32_t y0 = band * 7;
        int32_t light = 282 - band;
        list_rect(0,y0,639,y0+7,Z(62000),lit_color(71,173,181,light));
    }
    /* Dark right wall return and its narrow contact seam. */
    list_rect(590,0,639,418,Z(61000),rgb565(25,104,116));
    list_rect(584,0,592,418,Z(60500),rgb565(35,129,139));

    /* Floor plane: brighter toward camera, plus a soft horizon strip. */
    for (band = 0; band < 16; ++band) {
        int32_t y0 = 408 + band * 5;
        list_rect(0,y0,639,y0+5,Z(58000),
                  lit_color(88,193,194,225 + band * 4));
    }
    list_rect(0,405,639,414,Z(57500),rgb565(97,202,201));

    /* Soft contact shadows, back-to-front. */
    add_shadow(452,432,150,19,Z(47000),rgb565(42,112,112));
    add_shadow(178,438,116,15,Z(46000),rgb565(50,126,126));
    add_shadow(335,442,80,12,Z(45000),rgb565(55,132,132));
    add_shadow(555,446,78,11,Z(44000),rgb565(48,117,117));

    add_pink_box();

    /* Beige arch behind the spheres, built from thick projected segments. */
    for (i = 0; i < 10; ++i) {
        thick_line(arch_x[i],arch_y[i],arch_x[i+1],arch_y[i+1],
                   7,Z(29000),rgb565(225,201,157));
        thick_line(arch_x[i]+2,arch_y[i]-2,arch_x[i+1]+2,arch_y[i+1]-2,
                   2,Z(28500),rgb565(255,233,190));
    }

    /* Back sphere, hero sphere, then near pink spheres. */
    add_sphere(350,322,82,Z(27000),Z(2300),57,211,213);
    add_sphere(475,320,124,Z(20500),Z(3500),255,209,43);
    add_sphere(175,384,70,Z(15500),Z(2200),246,151,176);
    add_sphere(310,397,55,Z(14200),Z(1800),239,137,166);
    add_rough_column();
}

static void write_word(uint32_t offset, uint32_t value)
{
    ring[(offset & (RING_BYTES - 1u)) >> 2] = value;
}

static uint32_t pack_xy(int32_t x, int32_t y)
{
    return ((uint32_t)(y & 0xffff) << 16) | (uint32_t)(x & 0xffff);
}

static void emit_clear(uint16_t color)
{
    write_word(tail+0,0x00010003u);
    write_word(tail+4,0xffff0000u|color);
    write_word(tail+8,0); write_word(tail+12,0);
    tail=(tail+16)&(RING_BYTES-1);
}

static void emit_tri(const tri_t *t, int32_t ox, int32_t oy)
{
    write_word(tail+0,0x00020020u);
    write_word(tail+4,pack_xy(t->x0-ox,t->y0-oy));
    write_word(tail+8,pack_xy(t->x1-ox,t->y1-oy));
    write_word(tail+12,pack_xy(t->x2-ox,t->y2-oy));
    write_word(tail+16,(uint32_t)t->depth<<16);
    write_word(tail+20,0); write_word(tail+24,0);
    write_word(tail+28,t->color);
    tail=(tail+32)&(RING_BYTES-1);
}

static void emit_flush(uint32_t destination)
{
    write_word(tail+0,0x00010030u);
    write_word(tail+4,destination);
    write_word(tail+8,FB_STRIDE);
    write_word(tail+12,0);
    tail=(tail+16)&(RING_BYTES-1);
}

static void submit_scene(void)
{
    int32_t tx,ty,i;
    for (ty=0;ty<SCREEN_H/TILE_H;++ty)
        for(tx=0;tx<SCREEN_W/TILE_W;++tx) {
        int32_t ox=tx*TILE_W, oy=ty*TILE_H;
        emit_clear(rgb565(73,175,182));
        for(i=0;i<tri_count;++i) {
            const tri_t *t=&tris[i];
            int32_t minx=t->x0,maxx=t->x0,miny=t->y0,maxy=t->y0;
            if(t->x1<minx)minx=t->x1;
            if(t->x2<minx)minx=t->x2;
            if(t->x1>maxx)maxx=t->x1;
            if(t->x2>maxx)maxx=t->x2;
            if(t->y1<miny)miny=t->y1;
            if(t->y2<miny)miny=t->y2;
            if(t->y1>maxy)maxy=t->y1;
            if(t->y2>maxy)maxy=t->y2;
            if(maxx<ox||minx>ox+TILE_W-1||
               maxy<oy||miny>oy+TILE_H-1)continue;
            emit_tri(t,ox,oy);
        }
        emit_flush(FB_ADDR+(uint32_t)(oy*FB_STRIDE+ox*2));
    }
}

#ifndef HOST_PREVIEW
void stage1_main(void)
{
    uint32_t before, spin=0;

    mailbox[0]=0x5354494cu; /* STIL */
    mailbox[1]=0; mailbox[2]=0;
    csr[REG_CONTROL]=4; /* disarm scanout while rendering */
    tail=csr[REG_RING_HEAD]&(RING_BYTES-1);
    csr[REG_RING_SIZE]=RING_BYTES;
    build_scene();
    submit_scene();
    csr[REG_RING_TAIL]=tail;
    csr[REG_DOORBELL]=1;
    while((csr[REG_RING_HEAD]!=tail||
          (csr[REG_STATUS]&STATUS_FLUSH_BUSY))&&csr[REG_FAULT]==0)
        if(++spin==0xffffffffu)break;
    if(csr[REG_FAULT]) { mailbox[2]=csr[REG_FAULT]; for(;;){} }
    csr[REG_FRONT_BUF]=FB_ADDR;
    before=csr[REG_FRAME_COUNT];
    csr[REG_CONTROL]=2;
    while(csr[REG_FRAME_COUNT]==before){}
    mailbox[1]=(uint32_t)tri_count;
    mailbox[2]=csr[REG_UNDERRUN];
    for(;;) __asm__ volatile("wfi");
}
#else
int main(int argc,char **argv)
{
    FILE *f;
    if(argc!=2){fprintf(stderr,"usage: %s <commands.bin>\n",argv[0]);return 2;}
    tail=0; build_scene(); submit_scene();
    f=fopen(argv[1],"wb");if(!f)return 3;
    if(fwrite((const void*)host_ring,1,tail,f)!=tail){fclose(f);return 4;}
    fclose(f);
    fprintf(stderr,"STILL_LIFE_HOST_PASS triangles=%d command_bytes=%u\n",
            (int)tri_count,tail);
    return 0;
}
#endif
