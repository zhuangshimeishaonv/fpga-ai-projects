#include <stdint.h>
#ifndef HOST_PREVIEW
#include "../common/usb_hid.h"
#endif
#ifdef HOST_PREVIEW
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#endif

#define SCREEN_W 640
#define SCREEN_H 480
#define FB0_ADDR 0x20000000u
#define FB1_ADDR 0x20100000u
#define CSR_BASE 0xff200000u
#define MAILBOX_BASE 0xffd08094u
#define REG_CONTROL 4u
#define REG_FAULT 5u
#define REG_FRONT_BUF 16u
#define REG_FRAME_COUNT 19u
#define REG_INPUT_STATE 52u

#define BTN_A     (1u << 0)
#define BTN_B     (1u << 1)
#define BTN_LEFT  (1u << 2)
#define BTN_RIGHT (1u << 3)
#define BTN_UP    (1u << 4)
#define BTN_DOWN  (1u << 5)
#define BTN_BACK  (BTN_LEFT | BTN_RIGHT)
#define SYSTEM_EXIT_HOLD_FRAMES 72u
#define GAME_COUNT 10

#define COLOR_BG       0x0842u
#define COLOR_PANEL    0x10c5u
#define COLOR_TEXT     0xef7du
#define COLOR_MUTED    0x8410u
#define COLOR_CYAN     0x07ffu
#define COLOR_MAGENTA  0xf81fu
#define COLOR_YELLOW   0xff60u
#define COLOR_GREEN    0x47e9u
#define COLOR_RED      0xf986u
#define COLOR_SURFACE  0x10a5u
#define COLOR_SURFACE2 0x18e7u
#define COLOR_LINE     0x294bu
#define COLOR_SOFT     0xb5b6u

#ifdef HOST_PREVIEW
static uint16_t host_fb[SCREEN_W * SCREEN_H];
static volatile uint32_t host_csr[64];
static volatile uint32_t host_mailbox[3];
static volatile uint32_t host_ui_diag[6];
static uint16_t *back_buffer = host_fb;
static volatile uint32_t *const csr = host_csr;
static volatile uint32_t *const mailbox = host_mailbox;
static volatile uint32_t *const ui_diag = host_ui_diag;
static uint32_t host_game_budget;
#else
static uint16_t *back_buffer = (uint16_t *)FB1_ADDR;
static uint32_t back_address = FB1_ADDR;
static uint32_t scanout_armed;
static volatile uint32_t *const csr = (volatile uint32_t *)CSR_BASE;
static volatile uint32_t *const mailbox =
    (volatile uint32_t *)MAILBOX_BASE;
/* Disabled unless a JTAG diagnostic explicitly writes the magic word. */
static volatile uint32_t *const input_inject =
    (volatile uint32_t *)(uintptr_t)0x03feb000u;
static volatile uint32_t *const ui_diag =
    (volatile uint32_t *)(uintptr_t)0x03feb020u;
static uint32_t l1_table[4096] __attribute__((aligned(16384)));
#endif

static uint32_t ui_frames;
static uint32_t system_exit_active;
static uint32_t system_exit_immediate;
static uint32_t rng_state = 0x31415926u;
static uint32_t high_scores[GAME_COUNT];
static uint32_t launches[GAME_COUNT];
static uint32_t total_game_frames;
static uint8_t color_theme;
static uint8_t motion_enabled = 1u;
static uint8_t scanlines_enabled;
static const uint8_t *mushroom_stage_asset;
static const uint8_t *mushroom_hero_asset;
static const uint8_t *mushroom_enemy_asset;
static const uint8_t *grand_prix_stage_asset;
static const uint8_t *grand_prix_cars_asset;

static void init_imagen_game_assets(void);
static void draw_imagen_stage(const uint8_t *asset);
static void draw_fspr_scaled(const uint8_t *asset, int frame, int x,
                             int ground, int mirror, int scale_num,
                             int scale_den, uint16_t flash);

static const uint8_t font_digits[10][5] = {
    {0x3e,0x51,0x49,0x45,0x3e}, {0x00,0x42,0x7f,0x40,0x00},
    {0x42,0x61,0x51,0x49,0x46}, {0x21,0x41,0x45,0x4b,0x31},
    {0x18,0x14,0x12,0x7f,0x10}, {0x27,0x45,0x45,0x45,0x39},
    {0x3c,0x4a,0x49,0x49,0x30}, {0x01,0x71,0x09,0x05,0x03},
    {0x36,0x49,0x49,0x49,0x36}, {0x06,0x49,0x49,0x29,0x1e}
};

static const uint8_t font_letters[26][5] = {
    {0x7e,0x11,0x11,0x11,0x7e}, {0x7f,0x49,0x49,0x49,0x36},
    {0x3e,0x41,0x41,0x41,0x22}, {0x7f,0x41,0x41,0x22,0x1c},
    {0x7f,0x49,0x49,0x49,0x41}, {0x7f,0x09,0x09,0x09,0x01},
    {0x3e,0x41,0x49,0x49,0x7a}, {0x7f,0x08,0x08,0x08,0x7f},
    {0x00,0x41,0x7f,0x41,0x00}, {0x20,0x40,0x41,0x3f,0x01},
    {0x7f,0x08,0x14,0x22,0x41}, {0x7f,0x40,0x40,0x40,0x40},
    {0x7f,0x02,0x0c,0x02,0x7f}, {0x7f,0x04,0x08,0x10,0x7f},
    {0x3e,0x41,0x41,0x41,0x3e}, {0x7f,0x09,0x09,0x09,0x06},
    {0x3e,0x41,0x51,0x21,0x5e}, {0x7f,0x09,0x19,0x29,0x46},
    {0x46,0x49,0x49,0x49,0x31}, {0x01,0x01,0x7f,0x01,0x01},
    {0x3f,0x40,0x40,0x40,0x3f}, {0x1f,0x20,0x40,0x20,0x1f},
    {0x3f,0x40,0x38,0x40,0x3f}, {0x63,0x14,0x08,0x14,0x63},
    {0x07,0x08,0x70,0x08,0x07}, {0x61,0x51,0x49,0x45,0x43}
};

static const uint8_t glyph_space[5] = {0,0,0,0,0};
static const uint8_t glyph_dash[5] = {0x08,0x08,0x08,0x08,0x08};
static const uint8_t glyph_colon[5] = {0,0x36,0x36,0,0};
static const uint8_t glyph_dot[5] = {0,0x60,0x60,0,0};
static const uint8_t glyph_slash[5] = {0x20,0x10,0x08,0x04,0x02};
static const uint8_t glyph_right[5] = {0x08,0x14,0x22,0x00,0x00};
static const uint8_t glyph_left[5] = {0x22,0x14,0x08,0x00,0x00};

static inline void dsb(void)
{
    __asm__ volatile("dsb sy" ::: "memory");
}

#ifndef HOST_PREVIEW
static inline void isb(void)
{
    __asm__ volatile("isb sy" ::: "memory");
}

static void enable_memory_system(void)
{
    uint32_t i;
    uint32_t ttbr0;
    uint32_t sctlr;

    __asm__ volatile("mrc p15, 0, %0, c1, c0, 0" : "=r"(sctlr));
    if ((sctlr & 0x1005u) == 0x1005u)
        return;

    for (i = 0; i < 4096u; ++i) {
        uint32_t descriptor = (i << 20) | 0x00010c16u;

        if (i < 0x400u)
            descriptor = (i << 20) | 0x00011c0eu;
        if (i == (FB0_ADDR >> 20) || i == (FB1_ADDR >> 20))
            descriptor = (i << 20) | 0x00011c12u;
        if (i == 0x03fu)
            descriptor = (i << 20) | 0x00011c12u;
        l1_table[i] = descriptor;
    }
    dsb();
    __asm__ volatile(
        "mov r0, #0\n"
        "mcr p15, 0, r0, c7, c5, 0\n"
        "mcr p15, 0, r0, c7, c5, 6\n"
        "mcr p15, 0, r0, c8, c7, 0\n"
        ::: "r0", "memory");
    dsb();
    isb();
    ttbr0 = ((uint32_t)l1_table & 0xffffc000u) | 0x4au;
    __asm__ volatile(
        "mcr p15, 0, %0, c2, c0, 0\n"
        "mov r0, #0\n"
        "mcr p15, 0, r0, c2, c0, 2\n"
        "mov r0, #3\n"
        "mcr p15, 0, r0, c3, c0, 0\n"
        :: "r"(ttbr0) : "r0", "memory");
    dsb();
    isb();
    sctlr |= 0x1005u;
    sctlr &= ~2u;
    __asm__ volatile("mcr p15, 0, %0, c1, c0, 0"
                     :: "r"(sctlr) : "memory");
    isb();
}
#endif

static uint16_t rgb565(uint32_t r, uint32_t g, uint32_t b)
{
    return (uint16_t)(((r & 0xf8u) << 8) | ((g & 0xfcu) << 3) | (b >> 3));
}

static uint32_t random32(void)
{
    uint32_t x = rng_state;

    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    rng_state = x;
    return x;
}

static void fill_rect(int x0, int y0, int x1, int y1, uint16_t color)
{
    int y;
    uint32_t pair = (uint32_t)color | ((uint32_t)color << 16);

    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 >= SCREEN_W) x1 = SCREEN_W - 1;
    if (y1 >= SCREEN_H) y1 = SCREEN_H - 1;
    for (y = y0; y <= y1; ++y) {
        uint16_t *pixel = back_buffer + y * SCREEN_W + x0;
        int remaining = x1 - x0 + 1;

        if (((uintptr_t)pixel & 3u) != 0u && remaining > 0) {
            *pixel++ = color;
            --remaining;
        }
        while (remaining >= 2) {
            *(uint32_t *)(void *)pixel = pair;
            pixel += 2;
            remaining -= 2;
        }
        if (remaining != 0)
            *pixel = color;
    }
}

static void clear_gradient(uint32_t top_r, uint32_t top_g, uint32_t top_b,
                           uint32_t bot_r, uint32_t bot_g, uint32_t bot_b)
{
    int y;

    for (y = 0; y < SCREEN_H; ++y) {
        uint32_t r = (top_r * (SCREEN_H - 1 - y) + bot_r * y) /
                     (SCREEN_H - 1);
        uint32_t g = (top_g * (SCREEN_H - 1 - y) + bot_g * y) /
                     (SCREEN_H - 1);
        uint32_t b = (top_b * (SCREEN_H - 1 - y) + bot_b * y) /
                     (SCREEN_H - 1);
        uint32_t pair = (uint32_t)rgb565(r, g, b);
        uint32_t *line = (uint32_t *)(void *)(back_buffer + y * SCREEN_W);
        int x;

        pair |= pair << 16;
        for (x = 0; x < SCREEN_W / 2; ++x)
            line[x] = pair;
    }
}

static const uint8_t *glyph_for(char c)
{
    if (c >= '0' && c <= '9')
        return font_digits[(uint32_t)(c - '0')];
    if (c >= 'A' && c <= 'Z')
        return font_letters[(uint32_t)(c - 'A')];
    if (c == '-') return glyph_dash;
    if (c == ':') return glyph_colon;
    if (c == '.') return glyph_dot;
    if (c == '/') return glyph_slash;
    if (c == '>') return glyph_right;
    if (c == '<') return glyph_left;
    return glyph_space;
}

static void draw_char(int x, int y, char c, int scale, uint16_t color)
{
    const uint8_t *glyph = glyph_for(c);
    int col;
    int row;

    for (col = 0; col < 5; ++col)
        for (row = 0; row < 7; ++row)
            if ((glyph[col] & (1u << row)) != 0u)
                fill_rect(x + col * scale, y + row * scale,
                          x + (col + 1) * scale - 1,
                          y + (row + 1) * scale - 1, color);
}

static int text_width(const char *text, int scale)
{
    int length = 0;
    while (*text++ != '\0')
        ++length;
    return length * 6 * scale - scale;
}

static void draw_text(int x, int y, const char *text, int scale,
                      uint16_t color)
{
    while (*text != '\0') {
        draw_char(x, y, *text++, scale, color);
        x += 6 * scale;
    }
}

static void draw_centered(int y, const char *text, int scale, uint16_t color)
{
    draw_text((SCREEN_W - text_width(text, scale)) / 2, y,
              text, scale, color);
}

static void draw_border(int x0, int y0, int x1, int y1,
                        int thickness, uint16_t color)
{
    fill_rect(x0, y0, x1, y0 + thickness - 1, color);
    fill_rect(x0, y1 - thickness + 1, x1, y1, color);
    fill_rect(x0, y0, x0 + thickness - 1, y1, color);
    fill_rect(x1 - thickness + 1, y0, x1, y1, color);
}

static void draw_number(int x, int y, uint32_t value, int digits,
                        int scale, uint16_t color)
{
    char text[11];
    int i;

    if (digits > 10)
        digits = 10;
    for (i = digits - 1; i >= 0; --i) {
        text[i] = (char)('0' + value % 10u);
        value /= 10u;
    }
    text[digits] = '\0';
    draw_text(x, y, text, scale, color);
}

static void draw_disc(int cx, int cy, int radius, uint16_t color)
{
    int y;
    int rr = radius * radius;

    for (y = -radius; y <= radius; ++y) {
        int x = radius;
        while (x > 0 && x * x + y * y > rr)
            --x;
        fill_rect(cx - x, cy + y, cx + x, cy + y, color);
    }
}

static uint16_t shade565(uint16_t color, uint32_t amount)
{
    uint32_t r = ((color >> 11) & 31u) * amount / 256u;
    uint32_t g = ((color >> 5) & 63u) * amount / 256u;
    uint32_t b = (color & 31u) * amount / 256u;

    if (r > 31u) r = 31u;
    if (g > 63u) g = 63u;
    if (b > 31u) b = 31u;
    return (uint16_t)((r << 11) | (g << 5) | b);
}

static int edge_x(int x0, int y0, int x1, int y1, int y)
{
    if (y0 == y1)
        return x0;
    return x0 + (int)(((int64_t)(x1 - x0) * (y - y0)) / (y1 - y0));
}

static void fill_triangle(int x0, int y0, int x1, int y1,
                          int x2, int y2, uint16_t color)
{
    int y;

#define SWAP_INT(a, b) do { int swap_value = (a); (a) = (b); (b) = swap_value; } while (0)
    if (y1 < y0) { SWAP_INT(y0, y1); SWAP_INT(x0, x1); }
    if (y2 < y0) { SWAP_INT(y0, y2); SWAP_INT(x0, x2); }
    if (y2 < y1) { SWAP_INT(y1, y2); SWAP_INT(x1, x2); }
#undef SWAP_INT

    if (y0 == y2) {
        int left = x0;
        int right = x0;
        if (x1 < left) left = x1;
        if (x2 < left) left = x2;
        if (x1 > right) right = x1;
        if (x2 > right) right = x2;
        fill_rect(left, y0, right, y0, color);
        return;
    }
    for (y = y0; y <= y2; ++y) {
        int xa = edge_x(x0, y0, x2, y2, y);
        int xb = y < y1 ? edge_x(x0, y0, x1, y1, y)
                        : edge_x(x1, y1, x2, y2, y);
        if (xa > xb) {
            int t = xa;
            xa = xb;
            xb = t;
        }
        fill_rect(xa, y, xb, y, color);
    }
}

static void draw_thick_line(int x0, int y0, int x1, int y1,
                            int radius, uint16_t color)
{
    int dx = x1 > x0 ? x1 - x0 : x0 - x1;
    int sx = x0 < x1 ? 1 : -1;
    int dy = y1 > y0 ? y0 - y1 : y1 - y0;
    int sy = y0 < y1 ? 1 : -1;
    int error = dx + dy;

    for (;;) {
        int twice_error;

        draw_disc(x0, y0, radius, color);
        if (x0 == x1 && y0 == y1)
            break;
        twice_error = error << 1;
        if (twice_error >= dy) {
            error += dy;
            x0 += sx;
        }
        if (twice_error <= dx) {
            error += dx;
            y0 += sy;
        }
    }
}

static void draw_ring(int cx, int cy, int outer, int inner,
                      uint16_t color, uint16_t center)
{
    draw_disc(cx, cy, outer, color);
    draw_disc(cx, cy, inner, center);
}

static void fill_round_rect(int x0, int y0, int x1, int y1,
                            int radius, uint16_t color)
{
    if (radius <= 0) {
        fill_rect(x0, y0, x1, y1, color);
        return;
    }
    fill_rect(x0 + radius, y0, x1 - radius, y1, color);
    fill_rect(x0, y0 + radius, x1, y1 - radius, color);
    draw_disc(x0 + radius, y0 + radius, radius, color);
    draw_disc(x1 - radius, y0 + radius, radius, color);
    draw_disc(x0 + radius, y1 - radius, radius, color);
    draw_disc(x1 - radius, y1 - radius, radius, color);
}

static void draw_status_pill(int x, int y, const char *label,
                             uint16_t dot, uint16_t surface)
{
    int width = text_width(label, 1) + 34;

    fill_round_rect(x, y, x + width, y + 22, 11, surface);
    draw_disc(x + 12, y + 11, 4, dot);
    draw_text(x + 23, y + 8, label, 1, COLOR_TEXT);
}

static void draw_soft_background(uint32_t phase)
{
    int i;

    if (color_theme == 1u)
        clear_gradient(20, 8, 28, 7, 7, 17);
    else if (color_theme == 2u)
        clear_gradient(3, 18, 23, 4, 7, 19);
    else
        clear_gradient(6, 11, 24, 3, 5, 14);

    /* Layered ambient glows give the flat RGB565 dashboard visual depth
     * without requiring alpha blending. */
    draw_disc(72, 116, 86, color_theme == 2u ? 0x0470u : 0x2810u);
    draw_disc(72, 116, 64, color_theme == 2u ? 0x03cdu : 0x1810u);
    draw_disc(570, 312, 112, color_theme == 1u ? 0x4812u : 0x0830u);
    draw_disc(570, 312, 82, color_theme == 1u ? 0x3010u : 0x0828u);

    for (i = 0; i < 18; ++i) {
        uint32_t h = (uint32_t)i * 0x9e3779b9u +
                     (motion_enabled ? phase >> 2 : 0u);
        int x = (int)((h ^ (h >> 13)) % SCREEN_W);
        int y = 70 + (int)(((h >> 7) ^ h) % 340u);
        fill_rect(x, y, x + 1, y + 1, 0x318au);
    }
}

static uint16_t accent_color(int game)
{
    static const uint16_t themes[3][5] = {
        {COLOR_RED, COLOR_GREEN, COLOR_YELLOW, COLOR_CYAN, 0x3ce8u},
        {0xfd20u, 0x9e7fu, 0x4fffu, 0xff9du, 0x87f0u},
        {0xfbe0u, 0x87f0u, 0x05ffu, 0xf81fu, 0x47e9u}
    };
    return themes[color_theme % 3u][game % 5];
}

static void apply_scanlines(void)
{
    int y;

    if (!scanlines_enabled)
        return;
    for (y = 1; y < SCREEN_H; y += 3) {
        int x;
        uint16_t *line = back_buffer + y * SCREEN_W;
        for (x = 0; x < SCREEN_W; ++x) {
            uint16_t c = line[x];
            line[x] = (uint16_t)(((c & 0xf7deu) >> 1) +
                                 ((c & 0xe79cu) >> 2));
        }
    }
}

static void present(void)
{
#ifndef HOST_PREVIEW
    uint32_t before = csr[REG_FRAME_COUNT];

    dsb();
    csr[REG_FRONT_BUF] = back_address;
    if (!scanout_armed) {
        csr[REG_CONTROL] = 2u;
        scanout_armed = 1u;
    }
    while (csr[REG_FRAME_COUNT] == before && csr[REG_FAULT] == 0u) {
    }
    back_address = back_address == FB0_ADDR ? FB1_ADDR : FB0_ADDR;
    back_buffer = (uint16_t *)(uintptr_t)back_address;
#endif
    mailbox[1] = ++ui_frames;
}

static uint32_t input_state(void)
{
    uint32_t physical = csr[REG_INPUT_STATE] & 15u;
    uint32_t input = physical;
    system_exit_active = physical == 15u;
    system_exit_immediate = 0u;
#ifndef HOST_PREVIEW
    uint32_t keys;
    int mouse_dx, mouse_dy, mouse_wheel;
    uint32_t mouse_buttons;
    usb_hid_poll();
    keys = usb_hid_key_mask();
    usb_hid_take_mouse(&mouse_dx, &mouse_dy, &mouse_wheel, &mouse_buttons);
    if (keys & USB_KEY_ESCAPE) {
        system_exit_active = 1u;
        system_exit_immediate = 1u;
    }
    if (keys & USB_KEY_UP)
        input |= BTN_UP;
    if (keys & (USB_KEY_LEFT | USB_KEY_STRAFE_L))
        input |= BTN_LEFT;
    if (keys & (USB_KEY_DOWN | USB_KEY_CROUCH))
        input |= BTN_DOWN;
    if (keys & (USB_KEY_RIGHT | USB_KEY_STRAFE_R))
        input |= BTN_RIGHT;
    if (keys & (USB_KEY_ENTER | USB_KEY_JUMP | USB_KEY_FIRE))
        input |= BTN_A;
    if (keys & USB_KEY_USE)
        input |= BTN_B;
    if (mouse_buttons & 1u) input |= BTN_A;
    if (mouse_buttons & 2u) input |= BTN_B;
    if (mouse_wheel > 0 || mouse_dx < -4 || mouse_dy < -4)
        input |= BTN_LEFT;
    if (mouse_wheel < 0 || mouse_dx > 4 || mouse_dy > 4)
        input |= BTN_RIGHT;
    if (input_inject[0] == 0x4a4e5049u) { /* "IPNJ" */
        uint32_t injected = input_inject[1] & 15u;
        input |= injected;
        if (injected == 15u)
            system_exit_active = 1u;
        if (input_inject[2] == 0x45534331u) { /* "ESC1" diagnostic */
            system_exit_active = 1u;
            system_exit_immediate = 1u;
            input_inject[2] = 0u;
        }
    }
#endif
    return input;
}

static void wait_release(void)
{
#ifndef HOST_PREVIEW
    while (input_state() != 0u) {
    }
#endif
}

static void draw_logo_mark(int x, int y)
{
    fill_rect(x, y + 8, x + 10, y + 42, COLOR_CYAN);
    fill_rect(x + 10, y, x + 32, y + 10, COLOR_CYAN);
    fill_rect(x + 10, y + 40, x + 32, y + 50, COLOR_MAGENTA);
    fill_rect(x + 30, y + 8, x + 42, y + 42, COLOR_MAGENTA);
    fill_rect(x + 14, y + 19, x + 28, y + 31, COLOR_YELLOW);
}

static const char *const game_names[GAME_COUNT] = {
    "DOOM FREEDOOM", "NEON SNAKE", "BRICK BLASTER", "STAR RACER",
    "VOXELCRAFT SURVIVAL", "FIGHTER 97", "TURBO KART",
    "MUGEN ULTRAMAN ARENA", "MUSHROOM QUEST",
    "NOVA GRAND PRIX"
};
static const char *const game_details[GAME_COUNT] = {
    "CLASSIC FPS  CAMPAIGN", "ARCADE  QUICK PLAY",
    "ARCADE  PADDLE ACTION", "DODGE  BOOST  SURVIVE",
    "TEXTURED WORLD  BUILD  EXPLORE", "BARE METAL ONE ON ONE FIGHT",
    "DRIFT  BOOST  CHAMPIONSHIP", "GIANT HERO SPECIAL BATTLE",
    "RUN  JUMP  COINS  CASTLE", "CIRCUIT  RIVALS  NITRO"
};

static int doom_available(void)
{
#ifdef HOST_PREVIEW
    return 1;
#else
    volatile const uint32_t *image =
        (volatile const uint32_t *)(uintptr_t)0x01000000u;
    return image[0] == 0xf10c00c0u;
#endif
}

static int voxelcraft_available(void)
{
#ifdef HOST_PREVIEW
    return 1;
#else
    volatile const uint32_t *image =
        (volatile const uint32_t *)(uintptr_t)0x06800000u;
    return image[0] == 0xf10c00c0u;
#endif
}

static void draw_stage_thumbnail(const uint8_t *asset, int x, int y,
                                 int width, int height)
{
    const uint16_t *source = (const uint16_t *)(const void *)asset;
    int py;

    for (py = 0; py < height; ++py) {
        int sy = py * SCREEN_H / height;
        int px;
        for (px = 0; px < width; ++px) {
            int sx = px * SCREEN_W / width;
            back_buffer[(y + py) * SCREEN_W + x + px] =
                source[sy * SCREEN_W + sx];
        }
    }
}

static void draw_game_preview(int game, int x, int y, uint32_t phase)
{
    uint16_t accent = accent_color(game);
    int i;

    fill_rect(x, y, x + 276, y + 190, 0x0863u);
    draw_border(x, y, x + 276, y + 190, 3, accent);
    if (game == 0) {
        fill_rect(x + 3, y + 3, x + 273, y + 82, 0x4800u);
        fill_rect(x + 3, y + 83, x + 273, y + 187, 0x28a2u);
        for (i = 0; i < 7; ++i) {
            int tower_x = x + 15 + i * 39;
            int height = 28 + (i * 13) % 52;
            fill_rect(tower_x, y + 94 - height, tower_x + 25, y + 115,
                      (i & 1) ? 0x8a24u : 0x69a3u);
            fill_rect(tower_x + 6, y + 104 - height,
                      tower_x + 10, y + 110 - height, COLOR_YELLOW);
        }
        draw_disc(x + 138, y + 135, 26, 0x4208u);
        fill_rect(x + 118, y + 126, x + 158, y + 168, 0xa304u);
        fill_rect(x + 124, y + 135, x + 133, y + 143, COLOR_RED);
        fill_rect(x + 144, y + 135, x + 153, y + 143, COLOR_RED);
    } else if (game == 1) {
        for (i = 0; i < 11; ++i) {
            int px = x + 34 + ((i * 19 + (int)(phase >> 2)) % 190);
            int py = y + 38 + ((i * 23) % 105);
            fill_rect(px, py, px + 15, py + 15,
                      i == 0 ? COLOR_YELLOW : accent);
        }
        draw_disc(x + 232, y + 66, 9, COLOR_MAGENTA);
        draw_border(x + 18, y + 18, x + 258, y + 172, 2, COLOR_CYAN);
    } else if (game == 2) {
        for (i = 0; i < 24; ++i) {
            int bx = x + 17 + (i % 6) * 42;
            int by = y + 22 + (i / 6) * 24;
            fill_rect(bx, by, bx + 34, by + 16, accent_color(i % 4));
        }
        fill_rect(x + 91, y + 161, x + 187, y + 169, COLOR_CYAN);
        draw_disc(x + 138 + (int)(phase % 45u) - 22,
                  y + 125, 7, COLOR_MAGENTA);
    } else if (game == 9) {
        init_imagen_game_assets();
        draw_stage_thumbnail(grand_prix_stage_asset, x + 3, y + 3,
                             270, 184);
        draw_fspr_scaled(grand_prix_cars_asset, 2, x + 138, y + 181,
                         0, 1, 1, 0u);
        draw_fspr_scaled(grand_prix_cars_asset, 9, x + 104, y + 127,
                         0, 1, 2, 0u);
        draw_fspr_scaled(grand_prix_cars_asset, 11, x + 178, y + 107,
                         0, 1, 2, 0u);
    } else if (game == 3 || game == 6) {
        fill_rect(x + 3, y + 3, x + 273, y + 187, 0x0011u);
        for (i = 0; i < 34; ++i) {
            uint32_t h = (uint32_t)i * 0x45d9f3bu + phase * 5u;
            int sx = x + 8 + (int)(h % 260u);
            int sy = y + 8 + (int)((h >> 9) % 174u);
            fill_rect(sx, sy, sx + (i & 1), sy + (i & 1), COLOR_TEXT);
        }
        fill_rect(x + 126, y + 116, x + 150, y + 161, accent);
        fill_rect(x + 112, y + 145, x + 164, y + 154, accent);
        fill_rect(x + 131, y + 104, x + 145, y + 119, COLOR_CYAN);
        for (i = 0; i < 4; ++i) {
            int lane_x = x + 35 + i * 68;
            fill_rect(lane_x, y + 177, lane_x + 2, y + 187, 0x7befu);
        }
    } else if (game == 4) {
        int col;

        /* Preview the same textured natural-survival scene as the resident
         * game: classic sky/clouds, layered grass and dirt, beach, water,
         * tree silhouettes, crosshair and hotbar. */
        fill_rect(x + 3, y + 3, x + 273, y + 100, 0x759fu);
        fill_rect(x + 24, y + 22, x + 82, y + 32, 0xffffu);
        fill_rect(x + 49, y + 16, x + 108, y + 26, 0xffffu);
        fill_rect(x + 166, y + 37, x + 225, y + 47, 0xffffu);
        fill_rect(x + 190, y + 31, x + 250, y + 41, 0xffffu);
        fill_rect(x + 3, y + 126, x + 273, y + 187, 0x3dffu);
        for (col = 0; col < 13; ++col) {
            int bx = x + 3 + col * 21;
            int top = y + 83 + ((col * 17 + col * col * 3) % 42);
            uint16_t grass = (col & 1) ? 0x45e8u : 0x4e49u;
            uint16_t dirt = (col & 1) ? 0x6aa5u : 0x7246u;
            int fleck;

            if (col > 9) {
                grass = 0xe69au;
                dirt = 0xd5f7u;
                top += 22;
            }
            fill_rect(bx, top, bx + 20, top + 6, grass);
            fill_rect(bx, top + 7, bx + 20, y + 187, dirt);
            for (fleck = 0; fleck < 5; ++fleck) {
                int fx = bx + 2 + (fleck * 7 + col * 3) % 17;
                int fy = top + 10 + (fleck * 11 + col * 5) % 43;
                fill_rect(fx, fy, fx + 1, fy + 2,
                          col > 9 ? 0xbd54u : 0x49c3u);
            }
        }
        for (i = 0; i < 3; ++i) {
            int tx = x + 37 + i * 68;
            int ty = y + 73 - i * 7;

            fill_rect(tx, ty, tx + 9, ty + 62, 0x7225u);
            fill_rect(tx - 17, ty - 18, tx + 27, ty + 18, 0x2d86u);
            fill_rect(tx - 11, ty - 27, tx + 20, ty + 8, 0x35e7u);
            fill_rect(tx - 6, ty - 22, tx - 2, ty - 18, 0x65ebu);
            fill_rect(tx + 14, ty - 8, tx + 18, ty - 4, 0x1ca5u);
        }
        fill_rect(x + 133, y + 89, x + 143, y + 91, COLOR_TEXT);
        fill_rect(x + 137, y + 85, x + 139, y + 95, COLOR_TEXT);
        fill_rect(x + 93, y + 168, x + 184, y + 186, 0x18c7u);
        for (i = 0; i < 7; ++i) {
            int hx = x + 97 + i * 12;
            fill_rect(hx, y + 171, hx + 9, y + 182,
                      i == 0 ? 0x47e9u : 0x294bu);
        }
    } else if (game == 8) {
        init_imagen_game_assets();
        draw_stage_thumbnail(mushroom_stage_asset, x + 3, y + 3,
                             270, 184);
        draw_fspr_scaled(mushroom_hero_asset,
                         2 + (int)((phase / 5u) % 4u),
                         x + 66, y + 181, 0, 1, 2, 0u);
        draw_fspr_scaled(mushroom_enemy_asset,
                         (int)((phase / 8u) & 1u),
                         x + 210, y + 181, 0, 1, 2, 0u);
    } else {
        int hero_x = game == 5 ? x + 72 : x + 66;
        int rival_x = game == 5 ? x + 188 : x + 198;
        uint16_t hero = game == 5 ? 0x047fu : 0xbdf7u;
        uint16_t rival = game == 5 ? 0xf986u : 0x79edu;

        fill_rect(x + 3, y + 3, x + 273, y + 112,
                  game == 5 ? 0x3009u : 0x0015u);
        fill_rect(x + 3, y + 113, x + 273, y + 187, 0x3186u);
        for (i = 0; i < 7; ++i) {
            int bx = x + 9 + i * 40;
            int bh = 20 + (i * 17) % 55;
            fill_rect(bx, y + 112 - bh, bx + 28, y + 112,
                      game == 5 ? 0x50e5u : 0x18a5u);
        }
        draw_disc(hero_x, y + 89, 15, hero);
        fill_rect(hero_x - 17, y + 104, hero_x + 17, y + 159, hero);
        fill_rect(hero_x - 29, y + 116, hero_x - 15, y + 132, hero);
        draw_disc(rival_x, y + 89, 15, rival);
        fill_rect(rival_x - 17, y + 104, rival_x + 17, y + 159, rival);
        fill_rect(rival_x + 15, y + 116, rival_x + 38, y + 129, rival);
        if (game == 7) {
            fill_rect(hero_x - 3, y + 87, hero_x + 3, y + 92,
                      COLOR_CYAN);
            fill_rect(hero_x + 18, y + 118,
                      hero_x + 92 + (int)(phase & 15u), y + 124,
                      COLOR_CYAN);
        }
    }
}

static void render_menu(int selected)
{
    static const char *const short_names[GAME_COUNT] = {
        "DOOM", "SNAKE", "BRICKS", "RACER", "VOXEL", "FIGHT 97",
        "KART", "ULTRAMAN", "MUSHROOM", "GRAND PRIX"
    };
    static const char *const game_kinds[GAME_COUNT] = {
        "ACTION", "ARCADE", "ARCADE", "RACING", "SURVIVAL", "FIGHTING",
        "RACING", "FIGHTING", "PLATFORM", "RACING"
    };
    int i;
    uint32_t phase = motion_enabled ? ui_frames : 0u;
    uint16_t accent = accent_color(selected);
    int available = selected == 0 ? doom_available() :
                    (selected == 4 ? voxelcraft_available() : 1);

    draw_soft_background(phase);

    /* Compact top bar: brand on the left, live hardware state on the right. */
    draw_logo_mark(24, 10);
    draw_text(80, 14, "NOVA PLAY", 3, COLOR_TEXT);
    draw_text(82, 42, "DE1-SOC BARE METAL CONSOLE", 1, COLOR_MUTED);
    draw_status_pill(494, 19, csr[REG_FAULT] == 0u ? "GPU READY" : "GPU FAULT",
                     csr[REG_FAULT] == 0u ? COLOR_GREEN : COLOR_RED,
                     COLOR_SURFACE2);

    /* Featured-game hero card. */
    fill_round_rect(24, 74, 616, 340, 14, 0x0884u);
    fill_round_rect(31, 81, 609, 333, 11, COLOR_SURFACE);
    fill_round_rect(48, 99, 142, 124, 12, 0x294bu);
    draw_text(64, 108, "FEATURED", 1, COLOR_SOFT);
    draw_text(48, 143, game_names[selected], 2, COLOR_TEXT);
    draw_text(48, 171, game_details[selected], 1, COLOR_MUTED);
    draw_status_pill(48, 198, game_kinds[selected], accent, 0x2129u);
    draw_status_pill(154, 198, available ? "INSTALLED" : "MISSING",
                     available ? COLOR_GREEN : COLOR_RED, 0x2129u);

    fill_round_rect(48, 246, 266, 296, 12,
                    available ? accent : 0x3186u);
    draw_text(76, 264, available ? "ENTER / CLICK  PLAY" : "CONTENT MISSING",
              2, available ? COLOR_BG : COLOR_MUTED);
    draw_text(48, 314, "PLAYED", 1, COLOR_MUTED);
    draw_number(100, 310, launches[selected], 4, 1, COLOR_TEXT);
    draw_text(170, 314, "BEST", 1, COLOR_MUTED);
    draw_number(209, 310, high_scores[selected], 6, 1, COLOR_TEXT);

    fill_round_rect(316, 94, 602, 302, 10, 0x0022u);
    draw_game_preview(selected, 321, 102, phase);
    fill_round_rect(407, 310, 591, 328, 9, 0x2129u);
    draw_text(424, 316, "640 X 480  RGB565", 1, COLOR_SOFT);

    /* Horizontal game library keeps every title one press away. */
    draw_text(28, 356, "GAME LIBRARY", 2, COLOR_TEXT);
    draw_text(510, 360, "A D / ARROWS", 1, COLOR_MUTED);
    for (i = 0; i < 5; ++i) {
        int game = (selected + i + GAME_COUNT - 2) % GAME_COUNT;
        int x = 28 + i * 118;
        uint16_t card = game == selected ? 0x294du : 0x10a5u;

        fill_round_rect(x, 380, x + 108, 430, 8, card);
        if (game == selected)
            fill_round_rect(x + 5, 385, x + 13, 425, 4,
                            accent_color(game));
        draw_text(x + 21, 391, short_names[game], 1,
                  game == selected ? COLOR_TEXT : COLOR_SOFT);
        draw_text(x + 21, 410, game == selected ? "SELECTED" : "GAME", 1,
                  game == selected ? accent_color(game) : COLOR_MUTED);
    }

    fill_rect(0, 442, SCREEN_W - 1, SCREEN_H - 1, 0x0843u);
    draw_text(28, 455, "ENTER  PLAY", 1, COLOR_TEXT);
    draw_text(150, 455, "ESC  SYSTEM", 1, COLOR_TEXT);
    draw_text(306, 455, "ARROWS / WHEEL", 1, COLOR_TEXT);
    draw_text(500, 455, "USB HID READY", 1, COLOR_CYAN);
    apply_scanlines();
}

static void render_dashboard(int page, int setting)
{
    uint32_t gpu_frames = csr[REG_FRAME_COUNT];
    uint32_t fault = csr[REG_FAULT];
    int i;

    draw_soft_background(ui_frames);
    draw_logo_mark(24, 10);
    draw_text(80, 14, "SYSTEM", 3, COLOR_TEXT);
    draw_text(82, 42, "CONSOLE CONTROL CENTER", 1, COLOR_MUTED);
    draw_status_pill(502, 19, "KEY1 BACK", COLOR_CYAN, COLOR_SURFACE2);

    fill_round_rect(24, 76, 616, 424, 14, 0x0884u);
    fill_round_rect(31, 83, 609, 417, 11, COLOR_SURFACE);
    fill_round_rect(48, 99, 188, 132, 10,
                    page == 0 ? 0x294du : 0x18c7u);
    fill_round_rect(196, 99, 376, 132, 10,
                    page == 1 ? 0x294du : 0x18c7u);
    draw_text(74, 111, "OVERVIEW", 1,
              page == 0 ? COLOR_TEXT : COLOR_MUTED);
    draw_text(222, 111, "PERSONALIZE", 1,
              page == 1 ? COLOR_TEXT : COLOR_MUTED);
    draw_text(500, 111, "KEY0 NEXT", 1, COLOR_CYAN);

    if (page == 0) {
        fill_round_rect(48, 151, 292, 239, 10, 0x18c7u);
        draw_text(66, 168, "GPU STATUS", 1, COLOR_MUTED);
        draw_text(66, 196, fault == 0u ? "READY" : "FAULT", 3,
                  fault == 0u ? COLOR_GREEN : COLOR_RED);
        draw_status_pill(194, 194, "VGX3", COLOR_CYAN, 0x2129u);

        fill_round_rect(304, 151, 592, 239, 10, 0x18c7u);
        draw_text(322, 168, "DISPLAY", 1, COLOR_MUTED);
        draw_text(322, 194, "640 X 480", 3, COLOR_TEXT);
        draw_text(497, 211, "RGB565", 1, COLOR_CYAN);

        fill_round_rect(48, 253, 592, 332, 10, 0x18c7u);
        draw_text(66, 269, "LIVE TELEMETRY", 1, COLOR_MUTED);
        draw_text(66, 296, "GPU FRAMES", 1, COLOR_SOFT);
        draw_number(154, 292, gpu_frames, 8, 1, COLOR_TEXT);
        draw_text(304, 296, "UI FRAMES", 1, COLOR_SOFT);
        draw_number(386, 292, ui_frames, 8, 1, COLOR_TEXT);
        draw_text(502, 296, "FAULT", 1, COLOR_SOFT);
        draw_number(548, 292, fault, 4, 1,
                    fault == 0u ? COLOR_GREEN : COLOR_RED);

        fill_round_rect(48, 347, 592, 397, 10, 0x1026u);
        draw_text(68, 365, "BARE METAL  HPS PLUS PL  INSTANT PLAY",
                  2, COLOR_CYAN);
    } else {
        static const char *const setting_names[3] = {
            "COLOR THEME", "BACKGROUND MOTION", "CRT SCANLINES"
        };
        for (i = 0; i < 3; ++i) {
            int y = 151 + i * 72;
            uint16_t card = i == setting ? 0x294du : 0x18c7u;

            fill_round_rect(48, y, 592, y + 56, 10, card);
            if (i == setting)
                fill_round_rect(55, y + 8, 63, y + 48, 4, COLOR_CYAN);
            draw_text(82, y + 20, setting_names[i], 2, COLOR_TEXT);
            if (i == 0) {
                draw_text(456, y + 20,
                          color_theme == 0u ? "NEON" :
                          (color_theme == 1u ? "PLASMA" : "AQUA"),
                          2, accent_color(3));
            } else {
                uint8_t enabled = i == 1 ? motion_enabled : scanlines_enabled;
                draw_status_pill(482, y + 16, enabled ? "ON" : "OFF",
                                 enabled ? COLOR_GREEN : COLOR_RED, 0x2129u);
            }
        }
        fill_round_rect(48, 377, 592, 401, 11, 0x1026u);
        draw_centered(386, "KEY2 KEY3 SELECT   KEY0 CHANGE",
                      1, COLOR_CYAN);
    }
    fill_rect(0, 442, SCREEN_W - 1, SCREEN_H - 1, 0x0843u);
    draw_centered(455, "KEY1 BACK   KEY0 TAB OR CHANGE", 1, COLOR_TEXT);
    apply_scanlines();
}

static int system_exit_hold(uint32_t *hold)
{
    if (system_exit_immediate)
        return 1;
    if (system_exit_active) {
        if (++*hold >= SYSTEM_EXIT_HOLD_FRAMES)
            return 1;
    } else {
        *hold = 0u;
    }
    return 0;
}

static void run_snake(void)
{
    int16_t sx[256];
    int16_t sy[256];
    int length = 5;
    int direction = 1;
    int food_x = 24;
    int food_y = 12;
    int score = 0;
    uint32_t previous = 0;
    uint32_t back_hold = 0;
    uint32_t divider = 0;
    int game_over = 0;
    int i;

    mailbox[0] = 0x534e4b31u; /* SNK1 */
    for (i = 0; i < length; ++i) {
        sx[i] = (int16_t)(14 - i);
        sy[i] = 10;
    }
    wait_release();
    for (;;) {
        uint32_t input = input_state();
        uint32_t pressed = input & ~previous;

        if (system_exit_hold(&back_hold))
            return;
        ++total_game_frames;
        if (!game_over && ++divider >= ((input & BTN_A) ? 3u : 6u)) {
            int nx;
            int ny;

            divider = 0;
            if (pressed & BTN_LEFT) direction = (direction + 3) & 3;
            if (pressed & BTN_RIGHT) direction = (direction + 1) & 3;
            nx = sx[0] + (direction == 1) - (direction == 3);
            ny = sy[0] + (direction == 2) - (direction == 0);
            if (nx < 0 || nx >= 32 || ny < 0 || ny >= 22)
                game_over = 1;
            for (i = 1; i < length && !game_over; ++i)
                if (sx[i] == nx && sy[i] == ny)
                    game_over = 1;
            if (!game_over) {
                for (i = length - 1; i > 0; --i) {
                    sx[i] = sx[i - 1];
                    sy[i] = sy[i - 1];
                }
                sx[0] = (int16_t)nx;
                sy[0] = (int16_t)ny;
                if (nx == food_x && ny == food_y) {
                    if (length < 255)
                        ++length;
                    ++score;
                    if ((uint32_t)score > high_scores[1])
                        high_scores[1] = (uint32_t)score;
                    food_x = (int)(random32() % 32u);
                    food_y = (int)(random32() % 22u);
                }
            }
        }
        if (game_over && (pressed & BTN_A)) {
            length = 5;
            direction = 1;
            score = 0;
            game_over = 0;
            for (i = 0; i < length; ++i) {
                sx[i] = (int16_t)(14 - i);
                sy[i] = 10;
            }
        }
        previous = input;

        clear_gradient(1, 16, 21, 4, 5, 18);
        draw_centered(18, "NEON SNAKE", 4, COLOR_GREEN);
        draw_text(52, 64, "SCORE", 2, COLOR_MUTED);
        draw_number(130, 64, (uint32_t)score, 4, 2, COLOR_TEXT);
        draw_border(62, 96, 578, 452, 3, COLOR_CYAN);
        for (i = 0; i < length; ++i) {
            int x = 64 + sx[i] * 16;
            int y = 98 + sy[i] * 16;
            uint16_t c = i == 0 ? COLOR_YELLOW : COLOR_GREEN;
            fill_rect(x + 2, y + 2, x + 13, y + 13, c);
        }
        fill_rect(64 + food_x * 16 + 3, 98 + food_y * 16 + 3,
                  64 + food_x * 16 + 12, 98 + food_y * 16 + 12,
                  COLOR_MAGENTA);
        if (game_over) {
            fill_rect(146, 210, 494, 286, 0x1848u);
            draw_border(146, 210, 494, 286, 3, COLOR_RED);
            draw_centered(224, "GAME OVER", 4, COLOR_RED);
            draw_centered(263, "KEY0 RETRY", 1, COLOR_TEXT);
        }
        apply_scanlines();
        present();
#ifdef HOST_PREVIEW
        if (host_game_budget != 0u && --host_game_budget == 0u)
            return;
#endif
    }
}

static void run_breakout(void)
{
    int paddle = 270;
    int ball_x = 320 << 8;
    int ball_y = 360 << 8;
    int vx = 430;
    int vy = -390;
    uint8_t bricks[8 * 5];
    int remaining = 40;
    int score = 0;
    int lives = 3;
    uint32_t back_hold = 0;
    int i;

    mailbox[0] = 0x42524b31u; /* BRK1 */
    for (i = 0; i < 40; ++i)
        bricks[i] = 1;
    wait_release();
    for (;;) {
        uint32_t input = input_state();
        int bx;
        int by;
        int row;
        int col;

        if (system_exit_hold(&back_hold))
            return;
        ++total_game_frames;
        if (input & BTN_LEFT) paddle -= 7;
        if (input & BTN_RIGHT) paddle += 7;
        if (paddle < 44) paddle = 44;
        if (paddle > 496) paddle = 496;

        ball_x += vx;
        ball_y += vy;
        bx = ball_x >> 8;
        by = ball_y >> 8;
        if (bx <= 35 || bx >= 605) {
            vx = -vx;
            ball_x += vx;
        }
        if (by <= 78) {
            vy = -vy;
            ball_y += vy;
        }
        if (by >= 404 && by <= 420 && bx >= paddle && bx <= paddle + 100
            && vy > 0) {
            vy = -vy;
            vx += (bx - (paddle + 50)) * 5;
        }
        row = by >= 104 ? (by - 104) / 34 : -1;
        col = bx >= 48 ? (bx - 48) / 68 : -1;
        if (row >= 0 && row < 5 && col >= 0 && col < 8
            && bricks[row * 8 + col]) {
            bricks[row * 8 + col] = 0;
            --remaining;
            ++score;
            if ((uint32_t)score > high_scores[2])
                high_scores[2] = (uint32_t)score;
            vy = -vy;
        }
        if (by > 470 || remaining == 0) {
            ball_x = 320 << 8;
            ball_y = 360 << 8;
            vx = 430;
            vy = -390;
            if (remaining == 0) {
                for (i = 0; i < 40; ++i)
                    bricks[i] = 1;
                remaining = 40;
            } else {
                if (--lives == 0) {
                    score = 0;
                    lives = 3;
                    for (i = 0; i < 40; ++i)
                        bricks[i] = 1;
                    remaining = 40;
                }
            }
        }

        clear_gradient(8, 5, 31, 1, 20, 27);
        draw_centered(20, "BRICK BLASTER", 4, COLOR_YELLOW);
        draw_text(24, 62, "SCORE", 1, COLOR_MUTED);
        draw_number(65, 62, (uint32_t)score, 3, 1, COLOR_TEXT);
        draw_text(536, 62, "LIVES", 1, COLOR_MUTED);
        draw_number(588, 62, (uint32_t)lives, 1, 1, COLOR_TEXT);
        for (row = 0; row < 5; ++row)
            for (col = 0; col < 8; ++col)
                if (bricks[row * 8 + col]) {
                    uint16_t c = accent_color((row + col) % 4);
                    int x = 48 + col * 68;
                    int y = 104 + row * 34;
                    fill_rect(x, y, x + 60, y + 24, c);
                    fill_rect(x + 4, y + 4, x + 56, y + 8, COLOR_TEXT);
                }
        fill_rect(paddle, 414, paddle + 100, 426, COLOR_CYAN);
        fill_rect(bx - 6, by - 6, bx + 6, by + 6, COLOR_MAGENTA);
        apply_scanlines();
        present();
#ifdef HOST_PREVIEW
        if (host_game_budget != 0u && --host_game_budget == 0u)
            return;
#endif
    }
}

static int road_center(uint32_t distance, int y)
{
    uint32_t phase = (distance >> 2) & 255u;
    int wave = phase < 128u ? (int)phase - 64 : 192 - (int)phase;
    int depth = y - 92;

    if (depth < 0)
        depth = 0;
    return 320 + wave * depth / 760;
}

static int road_half_width(int y)
{
    int depth = y - 92;

    if (depth < 0)
        depth = 0;
    return 70 + depth * 105 / 378;
}

static int road_lane_x(uint32_t distance, int y, int lane)
{
    int half = road_half_width(y);
    return road_center(distance, y) +
           ((lane * 2 - 3) * half) / 4;
}

static void draw_trackside_world(uint32_t distance)
{
    int i;

    /* Layered mountains, tree line and city silhouettes establish a real
     * horizon instead of leaving the road suspended in a flat background. */
    fill_triangle(0, 174, 92, 94, 194, 174, 0x3288u);
    fill_triangle(126, 174, 254, 78, 362, 174, 0x2a47u);
    fill_triangle(306, 174, 424, 102, 530, 174, 0x3268u);
    fill_triangle(452, 174, 570, 86, 639, 174, 0x29e7u);
    fill_rect(0, 174, 639, 194, 0x2627u);
    for (i = 0; i < 18; ++i) {
        int x = (i * 71 + 33) % 660 - 10;
        int h = 18 + (i * 13) % 27;
        uint16_t foliage = (i & 1) ? 0x25c8u : 0x1d67u;
        fill_rect(x + 5, 185 - h / 3, x + 8, 201, 0x5a83u);
        fill_triangle(x - h / 3, 190, x + 7, 190 - h,
                      x + h / 2, 190, foliage);
    }
    for (i = 0; i < 9; ++i) {
        int phase = (int)((distance >> 3) + (uint32_t)i * 73u);
        int y = 204 + (phase % 250);
        int half = road_half_width(y);
        int center = road_center(distance, y);
        int side = (i & 1) ? 1 : -1;
        int x = center + side * (half + 18 + (y - 190) / 12);
        int scale = 3 + (y - 190) / 34;

        fill_rect(x - scale / 2, y - scale * 5, x + scale / 2,
                  y + scale, 0x51e4u);
        fill_triangle(x - scale * 3, y - scale * 3,
                      x, y - scale * 9,
                      x + scale * 3, y - scale * 3,
                      (i & 2) ? 0x2e49u : 0x2608u);
    }
}

static void draw_kart(int x, int y, int scale, uint16_t body,
                      uint16_t accent, int player)
{
    int w = scale;
    int h = scale * 3 / 2;
    uint16_t dark = shade565(body, 120);
    uint16_t light = shade565(body, 330);

    /* Wheels sit behind a shaded trapezoidal chassis. */
    draw_disc(x - w, y + h - 3, scale / 3 + 2, 0x1082u);
    draw_disc(x + w, y + h - 3, scale / 3 + 2, 0x1082u);
    fill_triangle(x - w, y + h, x - w * 3 / 4, y + h / 3,
                  x + w * 3 / 4, y + h / 3, dark);
    fill_triangle(x - w, y + h, x + w * 3 / 4, y + h / 3,
                  x + w, y + h, body);
    fill_rect(x - w * 3 / 4, y + h / 2,
              x + w * 3 / 4, y + h * 4 / 5, light);
    fill_rect(x - w / 2, y + h / 3, x + w / 2,
              y + h / 2, accent);
    draw_disc(x, y + h / 4, scale / 2, player ? 0xff40u : accent);
    fill_rect(x - scale / 3, y + h / 4, x + scale / 3,
              y + h / 4 + scale / 5, player ? 0x055fu : 0xffffu);
    fill_rect(x - w - 2, y + h - 4, x - w + scale / 3,
              y + h + 1, 0xffc0u);
    fill_rect(x + w - scale / 3, y + h - 4, x + w + 2,
              y + h + 1, 0xffc0u);
}

static void run_racer(int score_slot, int kart_mode)
{
    int player_lane = 1;
    int target_lane = 1;
    int obstacle_lane[8];
    int obstacle_y[8];
    uint32_t previous = 0;
    uint32_t back_hold = 0;
    uint32_t distance = 0;
    int speed = 5;
    int lives = 3;
    int flash = 0;
    int drift_charge = 0;
    int boost_timer = 0;
    int i;

    mailbox[0] = kart_mode == 2 ? 0x47505231u : 0x52414331u;
    for (i = 0; i < 8; ++i) {
        obstacle_lane[i] = (int)(random32() % 4u);
        obstacle_y[i] = -i * 70 - 30;
    }
    wait_release();
    for (;;) {
        uint32_t input = input_state();
        uint32_t pressed = input & ~previous;
        int player_x;

        if (system_exit_hold(&back_hold))
            return;
        ++total_game_frames;
        if (pressed & BTN_LEFT)
            target_lane = target_lane > 0 ? target_lane - 1 : 0;
        if (pressed & BTN_RIGHT)
            target_lane = target_lane < 3 ? target_lane + 1 : 3;
        if (player_lane < target_lane)
            ++player_lane;
        if (player_lane > target_lane)
            --player_lane;
        if (kart_mode && (input & BTN_B) &&
            (input & (BTN_LEFT | BTN_RIGHT))) {
            if (drift_charge < 100)
                drift_charge += 2;
        } else if (kart_mode && (previous & BTN_B) && drift_charge > 20) {
            boost_timer = drift_charge / 2;
            drift_charge = 0;
        }
        if (boost_timer > 0) {
            speed = kart_mode == 2 ? 16 : 13;
            --boost_timer;
        } else if (input & BTN_A) {
            speed = kart_mode == 2 ? 12 : (kart_mode ? 10 : 9);
        }
        else
            speed = (kart_mode == 2 ? 7 : 5) +
                    (int)(distance / 1200u);
        if (speed > (kart_mode == 2 ? 16 : (kart_mode ? 13 : 11)))
            speed = kart_mode == 2 ? 16 : (kart_mode ? 13 : 11);

        for (i = 0; i < 8; ++i) {
            obstacle_y[i] += speed;
            if (obstacle_y[i] > 500) {
                obstacle_y[i] = -45 - (int)(random32() % 170u);
                obstacle_lane[i] = (int)(random32() % 4u);
            }
            if (obstacle_y[i] > 368 && obstacle_y[i] < 438 &&
                obstacle_lane[i] == player_lane && flash == 0) {
                flash = 24;
                if (--lives == 0) {
                    if (distance > high_scores[score_slot])
                        high_scores[score_slot] = distance;
                    distance = 0;
                    lives = 3;
                }
            }
        }
        ++distance;
        if (distance > high_scores[score_slot])
            high_scores[score_slot] = distance;
        if (flash > 0)
            --flash;
        previous = input;

        if (kart_mode == 2) {
            init_imagen_game_assets();
            draw_imagen_stage(grand_prix_stage_asset);
        } else {
            clear_gradient(34, 154, 222, 183, 226, 244);
            draw_disc(520, 74, 33, 0xff8au);
            draw_trackside_world(distance);
            for (i = 194; i <= 470; i += 4) {
                int center = road_center(distance, i);
                int half = road_half_width(i);
                uint16_t verge = ((i / 8 + (int)(distance >> 3)) & 1)
                               ? 0xf9c4u : 0xffffu;
                uint16_t asphalt = ((i / 8) & 1) ? 0x4208u : 0x4a49u;
                int lane;

                fill_rect(0, i, center - half - 1, i + 5,
                          kart_mode ? 0x3e0au : 0x13a8u);
                fill_rect(center + half + 1, i, SCREEN_W - 1, i + 5,
                          kart_mode ? 0x3e0au : 0x13a8u);
                fill_rect(center - half - 9, i, center - half, i + 5,
                          verge);
                fill_rect(center - half + 1, i, center + half - 1, i + 5,
                          asphalt);
                fill_rect(center + half, i, center + half + 9, i + 5,
                          verge);
                for (lane = 1; lane < 4; ++lane) {
                    int lx = center + ((lane * 2 - 4) * half) / 4;
                    if (((i + (int)distance) / 24) & 1)
                        fill_rect(lx - 1, i, lx + 1, i + 5, 0xdedbu);
                }
            }
        }
        for (i = 0; i < 8; ++i) {
            int y = obstacle_y[i];
            int scale = y < 194 ? 6 : 9 + (y - 194) / 15;
            int x = road_lane_x(distance, y, obstacle_lane[i]);

            if (y >= 184) {
                if (kart_mode == 2)
                    draw_fspr_scaled(grand_prix_cars_asset, 8 + i,
                                     x, y + scale, 0,
                                     y < 290 ? 1 : 1,
                                     y < 290 ? 2 : 1, 0u);
                else
                    draw_kart(x, y, scale, kart_mode ? accent_color(i) :
                              COLOR_MAGENTA, accent_color(i + 2), 0);
            }
        }
        player_x = road_lane_x(distance, 422, player_lane);
        if (flash == 0 || (flash & 2)) {
            if (kart_mode == 2) {
                int steer_frame = target_lane < player_lane ? 0 :
                                  (target_lane > player_lane ? 4 : 2);
                if (boost_timer > 0)
                    steer_frame = 6;
                draw_fspr_scaled(grand_prix_cars_asset, steer_frame,
                                 player_x, 451, 0, 3, 2, 0u);
            } else {
                draw_kart(player_x, 386, 28,
                          kart_mode ? 0x067fu : COLOR_CYAN,
                          kart_mode ? 0xff80u : COLOR_TEXT, 1);
            }
        }
        /* KartRider-like readable race HUD: placement, lap/time and speed
         * occupy separate corners and never cover the racing line. */
        fill_round_rect(16, 14, 154, 82, 10, 0x18c3u);
        draw_number(26, 20, 1u, 1, 5, COLOR_YELLOW);
        draw_text(64, 23, "ST", 2, COLOR_TEXT);
        draw_text(67, 54, "OF 8", 1, COLOR_SOFT);
        fill_round_rect(470, 14, 624, 82, 10, 0x18c3u);
        draw_text(486, 24, "LAP", 1, COLOR_SOFT);
        draw_number(528, 18, 1u + distance / 5000u, 1, 3, COLOR_TEXT);
        draw_text(558, 28, "/3", 2, COLOR_MUTED);
        draw_text(488, 57, "TIME", 1, COLOR_SOFT);
        draw_number(532, 53, distance / 6u, 4, 1, COLOR_TEXT);
        draw_ring(568, 404, 54, 43, 0xdedbu, 0x18c3u);
        draw_number(535, 389, (uint32_t)(speed * 18), 3, 2, COLOR_TEXT);
        draw_text(548, 417, "KMH", 1, COLOR_SOFT);
        if (boost_timer > 0)
            draw_centered(108, "N2O TURBO", 2, COLOR_YELLOW);
        if (kart_mode) {
            int meter_y = kart_mode == 2 ? 88 : 438;
            fill_round_rect(232, meter_y, 408, meter_y + 30,
                            12, 0x18c3u);
            draw_text(246, meter_y + 10,
                      kart_mode == 2 ? "NITRO" : "DRIFT",
                      1, COLOR_SOFT);
            fill_rect(300, meter_y + 11, 390, meter_y + 19, 0x3186u);
            fill_rect(300, meter_y + 11,
                      300 + drift_charge * 9 / 10, meter_y + 19,
                      drift_charge > 70 ? COLOR_YELLOW : COLOR_MAGENTA);
        }
        apply_scanlines();
        present();
#ifdef HOST_PREVIEW
        if (host_game_budget != 0u && --host_game_budget == 0u)
            return;
#endif
    }
}

typedef struct {
    int x;
    int y;
    int w;
} quest_platform_t;

static const quest_platform_t quest_platforms[] = {
    {430, 322, 128}, {720, 274, 96}, {1010, 326, 160},
    {1320, 252, 96}, {1580, 305, 128}, {1900, 235, 128},
    {2240, 310, 160}, {2600, 268, 96}, {2920, 205, 128},
    {3260, 292, 160}, {3650, 246, 96}, {3970, 315, 128},
    {4320, 255, 160}, {4690, 198, 128}
};

static void draw_quest_world(int camera, int player_x, int player_y,
                             int facing, int airborne, int hearts,
                             int coins, uint32_t phase, int flash,
                             uint32_t enemy_alive, int moving)
{
    int i;

    init_imagen_game_assets();
    draw_imagen_stage(mushroom_stage_asset);
    for (i = 0; i < (int)(sizeof(quest_platforms) /
                           sizeof(quest_platforms[0])); ++i) {
        int x = quest_platforms[i].x - camera;
        int y = quest_platforms[i].y;
        int bx;
        if (x > SCREEN_W || x + quest_platforms[i].w < 0)
            continue;
        for (bx = 0; bx < quest_platforms[i].w; bx += 32) {
            fill_rect(x + bx, y, x + bx + 29, y + 27, 0xdac3u);
            draw_border(x + bx, y, x + bx + 29, y + 27, 2, 0x8200u);
            fill_rect(x + bx + 5, y + 5, x + bx + 10, y + 10,
                      0xff67u);
        }
    }
    for (i = 0; i < 5; ++i) {
        int pipe_world = 880 + i * 920;
        int x = pipe_world - camera;
        int h = 54 + (i & 1) * 28;
        if (x > -50 && x < SCREEN_W + 20) {
            fill_rect(x, 398 - h, x + 38, 397, 0x07e5u);
            fill_rect(x - 7, 398 - h, x + 45, 410 - h, 0x2fe7u);
            fill_rect(x + 7, 402 - h, x + 13, 393, 0x87efu);
        }
    }
    for (i = 0; i < 20; ++i) {
        int wx = 350 + i * 238;
        int x = wx - camera;
        int y = 244 - (i % 3) * 36;
        if (x > -12 && x < SCREEN_W + 12) {
            draw_ring(x, y, 9, 5, COLOR_YELLOW, 0xffc0u);
            fill_rect(x - 1, y - 6, x + 1, y + 6, 0xffffu);
        }
    }
    for (i = 0; i < 12; ++i) {
        int wx = 610 + i * 390;
        int x = wx - camera;
        if ((enemy_alive & (1u << i)) && x > -30 && x < SCREEN_W + 30)
            draw_fspr_scaled(mushroom_enemy_asset,
                             (int)((phase / 7u + (uint32_t)i) & 1u),
                             x, 398, 0, 1, 1, 0u);
    }
    draw_fspr_scaled(mushroom_hero_asset,
                     flash ? 12 :
                     (airborne ? 7 + (int)((phase / 4u) % 3u) :
                      (moving ? 2 + (int)((phase / 3u) % 4u) :
                       (int)((phase / 18u) & 1u))),
                     player_x - camera, player_y + 60, facing < 0,
                     1, 1, flash ? COLOR_TEXT : 0u);

    fill_round_rect(14, 13, 203, 55, 10, 0x18a4u);
    draw_text(27, 25, "MUSHROOM QUEST", 1, COLOR_TEXT);
    draw_text(27, 43, "COINS", 1, COLOR_SOFT);
    draw_number(82, 38, (uint32_t)coins, 3, 2, COLOR_YELLOW);
    fill_round_rect(488, 13, 624, 55, 10, 0x18a4u);
    draw_text(501, 25, "LIFE", 1, COLOR_SOFT);
    for (i = 0; i < 3; ++i)
        draw_disc(559 + i * 19, 34, 7,
                  i < hearts ? COLOR_RED : 0x3186u);
    apply_scanlines();
}

static void run_platformer(int score_slot)
{
    int player_x = 96;
    int player_y = 338;
    int velocity_y = 0;
    int camera = 0;
    int facing = 1;
    int grounded = 1;
    int hearts = 3;
    int coins = 0;
    int flash = 0;
    uint32_t previous = 0;
    uint32_t back_hold = 0;
    uint32_t enemy_alive = 0xfffu;
    uint32_t collected = 0u;

    mailbox[0] = 0x504c5431u; /* PLT1 */
    wait_release();
    for (;;) {
        uint32_t input = input_state();
        uint32_t pressed = input & ~previous;
        int previous_bottom = player_y + 60;
        int i;

        if (system_exit_hold(&back_hold))
            return;
        ++total_game_frames;
        if (input & BTN_LEFT) {
            player_x -= 4;
            facing = -1;
        }
        if (input & BTN_RIGHT) {
            player_x += 4;
            facing = 1;
        }
        if (player_x < 20)
            player_x = 20;
        if ((pressed & BTN_A) && grounded) {
            velocity_y = -14;
            grounded = 0;
        }
        player_y += velocity_y;
        if (velocity_y < 13)
            ++velocity_y;
        grounded = 0;
        if (player_y + 60 >= 398) {
            player_y = 338;
            velocity_y = 0;
            grounded = 1;
        }
        if (velocity_y >= 0) {
            for (i = 0; i < (int)(sizeof(quest_platforms) /
                                   sizeof(quest_platforms[0])); ++i) {
                const quest_platform_t *p = &quest_platforms[i];
                if (player_x + 12 >= p->x && player_x - 12 <= p->x + p->w &&
                    previous_bottom <= p->y && player_y + 60 >= p->y) {
                    player_y = p->y - 60;
                    velocity_y = 0;
                    grounded = 1;
                }
            }
        }
        for (i = 0; i < 20; ++i) {
            int coin_x = 350 + i * 238;
            int coin_y = 244 - (i % 3) * 36;
            if (!(collected & (1u << i)) &&
                player_x > coin_x - 22 && player_x < coin_x + 22 &&
                player_y + 45 > coin_y - 12 && player_y < coin_y + 12) {
                collected |= 1u << i;
                ++coins;
            }
        }
        for (i = 0; i < 12; ++i) {
            int enemy_x = 610 + i * 390;
            if (!(enemy_alive & (1u << i)))
                continue;
            if (player_x + 13 > enemy_x - 18 &&
                player_x - 13 < enemy_x + 18 &&
                player_y + 60 > 365 && player_y < 398) {
                if (velocity_y > 0 && previous_bottom <= 374) {
                    enemy_alive &= ~(1u << i);
                    velocity_y = -9;
                    coins += 2;
                } else if (flash == 0) {
                    flash = 45;
                    if (--hearts == 0) {
                        hearts = 3;
                        player_x = player_x > 600 ? player_x - 500 : 96;
                        player_y = 338;
                        velocity_y = 0;
                    }
                }
            }
        }
        if (flash > 0)
            --flash;
        if (player_x > 5050) {
            if ((uint32_t)coins > high_scores[score_slot])
                high_scores[score_slot] = (uint32_t)coins;
            player_x = 96;
            camera = 0;
            collected = 0;
            enemy_alive = 0xfffu;
        }
        if ((uint32_t)coins > high_scores[score_slot])
            high_scores[score_slot] = (uint32_t)coins;
        if (player_x - camera > 238)
            camera = player_x - 238;
        if (camera < 0)
            camera = 0;
        previous = input;
        draw_quest_world(camera, player_x, player_y, facing, !grounded,
                         hearts, coins, total_game_frames,
                         flash != 0 && (flash & 2), enemy_alive,
                         (input & (BTN_LEFT | BTN_RIGHT)) != 0u);
        present();
#ifdef HOST_PREVIEW
        if (host_game_budget != 0u && --host_game_budget == 0u)
            return;
#endif
    }
}

static int facing_x(int x, int facing, int offset)
{
    return x + facing * offset;
}

static const uint8_t *fighter_stage_asset;
static const uint8_t *fighter_player_asset;
static const uint8_t *fighter_enemy_asset;
static const uint8_t *ultra_stage_asset;
static const uint8_t *ultra_player_asset;
static const uint8_t *ultra_enemy_asset;

#ifndef HOST_PREVIEW
extern const uint8_t _binary_sunset_stage_rgb565_start[];
extern const uint8_t _binary_kai_ren_fspr_start[];
extern const uint8_t _binary_ryu_kage_fspr_start[];
extern const uint8_t _binary_harbor_city_stage_rgb565_start[];
extern const uint8_t _binary_ultra_nova_fspr_start[];
extern const uint8_t _binary_kaiju_fspr_start[];
extern const uint8_t _binary_mushroom_stage_rgb565_start[];
extern const uint8_t _binary_mushroom_hero_fspr_start[];
extern const uint8_t _binary_mushroom_enemy_fspr_start[];
extern const uint8_t _binary_grand_prix_stage_rgb565_start[];
extern const uint8_t _binary_grand_prix_cars_fspr_start[];
#else
static uint8_t *load_host_asset(const char *path, uint32_t expected_size)
{
    FILE *stream = fopen(path, "rb");
    uint8_t *data;
    long size;

    if (stream == NULL) {
        fprintf(stderr, "fighter asset missing: %s\n", path);
        exit(2);
    }
    if (fseek(stream, 0, SEEK_END) != 0) {
        fclose(stream);
        exit(2);
    }
    size = ftell(stream);
    if (size < 0 || (uint32_t)size != expected_size ||
        fseek(stream, 0, SEEK_SET) != 0) {
        fprintf(stderr, "fighter asset size mismatch: %s\n", path);
        fclose(stream);
        exit(2);
    }
    data = (uint8_t *)malloc((size_t)size);
    if (data == NULL || fread(data, 1u, (size_t)size, stream) !=
        (size_t)size) {
        fclose(stream);
        exit(2);
    }
    fclose(stream);
    return data;
}
#endif

static uint16_t read_le16(const uint8_t *p)
{
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static int16_t read_les16(const uint8_t *p)
{
    return (int16_t)read_le16(p);
}

static uint32_t read_le32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void init_fighter_assets(void)
{
    if (fighter_stage_asset != (const uint8_t *)0)
        return;
#ifdef HOST_PREVIEW
    fighter_stage_asset = load_host_asset("sunset_stage.rgb565", 614400u);
    fighter_player_asset = load_host_asset("kai_ren.fspr", 761858u);
    fighter_enemy_asset = load_host_asset("ryu_kage.fspr", 786916u);
    ultra_stage_asset = load_host_asset("harbor_city_stage.rgb565", 614400u);
    ultra_player_asset = load_host_asset("ultra_nova.fspr", 892738u);
    ultra_enemy_asset = load_host_asset("kaiju.fspr", 1548652u);
#else
    fighter_stage_asset = _binary_sunset_stage_rgb565_start;
    fighter_player_asset = _binary_kai_ren_fspr_start;
    fighter_enemy_asset = _binary_ryu_kage_fspr_start;
    ultra_stage_asset = _binary_harbor_city_stage_rgb565_start;
    ultra_player_asset = _binary_ultra_nova_fspr_start;
    ultra_enemy_asset = _binary_kaiju_fspr_start;
#endif
}

static void init_imagen_game_assets(void)
{
    if (mushroom_stage_asset != (const uint8_t *)0)
        return;
#ifdef HOST_PREVIEW
    mushroom_stage_asset =
        load_host_asset("mushroom_stage.rgb565", 614400u);
    mushroom_hero_asset =
        load_host_asset("mushroom_hero.fspr", 150544u);
    mushroom_enemy_asset =
        load_host_asset("mushroom_enemy.fspr", 117128u);
    grand_prix_stage_asset =
        load_host_asset("grand_prix_stage.rgb565", 614400u);
    grand_prix_cars_asset =
        load_host_asset("grand_prix_cars.fspr", 104726u);
#else
    mushroom_stage_asset = _binary_mushroom_stage_rgb565_start;
    mushroom_hero_asset = _binary_mushroom_hero_fspr_start;
    mushroom_enemy_asset = _binary_mushroom_enemy_fspr_start;
    grand_prix_stage_asset = _binary_grand_prix_stage_rgb565_start;
    grand_prix_cars_asset = _binary_grand_prix_cars_fspr_start;
#endif
}

static void draw_imagen_stage(const uint8_t *asset)
{
    uint32_t *destination = (uint32_t *)(void *)back_buffer;
    const uint32_t *source = (const uint32_t *)(const void *)asset;
    uint32_t i;

    for (i = 0; i < (uint32_t)(SCREEN_W * SCREEN_H / 2); ++i)
        destination[i] = source[i];
}

static void draw_fighter_stage_asset(int giant_mode)
{
    uint32_t *destination = (uint32_t *)(void *)back_buffer;
    const uint32_t *source =
        (const uint32_t *)(const void *)(giant_mode ?
                                        ultra_stage_asset :
                                        fighter_stage_asset);
    uint32_t i;

    for (i = 0; i < (uint32_t)(SCREEN_W * SCREEN_H / 2); ++i)
        destination[i] = source[i];
}

static uint16_t argb1555_to_rgb565(uint16_t pixel)
{
    uint16_t r = (pixel >> 10) & 31u;
    uint16_t g = (pixel >> 5) & 31u;
    uint16_t b = pixel & 31u;

    return (uint16_t)((r << 11) | (((g << 1) | (g >> 4)) << 5) | b);
}

static void draw_fighter_sprite(const uint8_t *asset, int frame,
                                int x, int ground, int mirror,
                                uint16_t flash)
{
    uint16_t frame_count = read_le16(asset + 6);
    const uint8_t *entry;
    if (frame_count == 0u)
        return;
    entry = asset + 8 + (frame % frame_count) * 12;
    {
    uint16_t width = read_le16(entry);
    uint16_t height = read_le16(entry + 2);
    int16_t anchor_x = read_les16(entry + 4);
    int16_t anchor_y = read_les16(entry + 6);
    const uint16_t *pixels = (const uint16_t *)(const void *)
                             (asset + read_le32(entry + 8));
    int y;

    for (y = 0; y < (int)height; ++y) {
        int screen_y = ground - anchor_y + y;
        int px;

        if (screen_y < 0 || screen_y >= SCREEN_H)
            continue;
        for (px = 0; px < (int)width; ++px) {
            uint16_t source = pixels[(uint32_t)y * width + px];
            int screen_x;

            if ((source & 0x8000u) == 0u)
                continue;
            screen_x = mirror ? x + anchor_x - px : x - anchor_x + px;
            if (screen_x < 0 || screen_x >= SCREEN_W)
                continue;
            back_buffer[screen_y * SCREEN_W + screen_x] =
                flash != 0u ? flash : argb1555_to_rgb565(source);
        }
    }
    }
}

static void draw_fspr_scaled(const uint8_t *asset, int frame, int x,
                             int ground, int mirror, int scale_num,
                             int scale_den, uint16_t flash)
{
    uint16_t frame_count = read_le16(asset + 6);
    const uint8_t *entry;
    uint16_t width;
    uint16_t height;
    int16_t anchor_x;
    int16_t anchor_y;
    const uint16_t *pixels;
    int output_w;
    int output_h;
    int oy;

    if (frame_count == 0u || scale_num <= 0 || scale_den <= 0)
        return;
    entry = asset + 8 + (frame % frame_count) * 12;
    width = read_le16(entry);
    height = read_le16(entry + 2);
    anchor_x = read_les16(entry + 4);
    anchor_y = read_les16(entry + 6);
    pixels = (const uint16_t *)(const void *)
             (asset + read_le32(entry + 8));
    output_w = ((int)width * scale_num + scale_den - 1) / scale_den;
    output_h = ((int)height * scale_num + scale_den - 1) / scale_den;

    for (oy = 0; oy < output_h; ++oy) {
        int sy = oy * scale_den / scale_num;
        int screen_y = ground -
            ((int)anchor_y * scale_num / scale_den) + oy;
        int ox;

        if (sy >= (int)height || screen_y < 0 || screen_y >= SCREEN_H)
            continue;
        for (ox = 0; ox < output_w; ++ox) {
            int sx = ox * scale_den / scale_num;
            uint16_t source;
            int anchor_scaled;
            int screen_x;

            if (sx >= (int)width)
                continue;
            source = pixels[(uint32_t)sy * width + sx];
            if ((source & 0x8000u) == 0u)
                continue;
            anchor_scaled = (int)anchor_x * scale_num / scale_den;
            screen_x = mirror ? x + anchor_scaled - ox :
                                x - anchor_scaled + ox;
            if (screen_x < 0 || screen_x >= SCREEN_W)
                continue;
            back_buffer[screen_y * SCREEN_W + screen_x] =
                flash != 0u ? flash : argb1555_to_rgb565(source);
        }
    }
}

static void draw_fighting_stage(int ultraman, uint32_t phase)
{
    int i;

    if (!ultraman) {
        (void)phase;
        draw_fighter_stage_asset(0);
    } else {
        clear_gradient(4, 18, 47, 96, 55, 72);
        draw_disc(78, 82, 31, 0xc69fu);
        draw_disc(68, 73, 31, 0x318au);
        /* Giant-scale harbor city. Window density and parallax provide the
         * scale cues missing from the old flat arena. */
        for (i = 0; i < 16; ++i) {
            int x = i * 43 - 14;
            int h = 55 + (i * 37) % 132;
            uint16_t wall = (i & 1) ? 0x2128u : 0x2989u;
            int wx;
            int wy;
            fill_rect(x, 348 - h, x + 38, 356, wall);
            for (wy = 358 - h; wy < 338; wy += 18)
                for (wx = x + 6; wx < x + 34; wx += 13)
                    if (((wx + wy + i) & 3) != 0)
                        fill_rect(wx, wy, wx + 4, wy + 7,
                                  ((wx + i) & 1) ? 0xff47u : 0x4e5fu);
        }
        fill_rect(0, 350, 639, 479, 0x2947u);
        for (i = 0; i < 9; ++i) {
            int x = i * 86 - 32;
            fill_triangle(x, 480, x + 43, 350, x + 84, 480, 0x31a8u);
            draw_thick_line(x + 43, 350, x + 43, 480, 1, 0x4228u);
        }
        fill_rect(0, 350, 639, 357, 0x5a69u);
    }
}

static void draw_fighter(int x, int ground, uint16_t suit, int facing,
                         int attack, int ultraman)
{
    uint16_t outline = 0x1082u;
    uint16_t dark = shade565(suit, 135);
    uint16_t light = shade565(suit, 330);
    int shoulder_y = ground - (ultraman ? 112 : 94);
    int hip_y = ground - 49;
    int hand_x = facing_x(x, facing, attack ? 61 : 28);
    int hand_y = shoulder_y + (attack ? 2 : 27);

    if (ultraman == 2) {
        /* Original horned kaiju silhouette: layered torso, tail, claws,
         * face and highlights are independently animated. */
        draw_thick_line(x, ground - 48, facing_x(x, facing, -68),
                        ground - 20, 12, 0x3265u);
        fill_triangle(x - 31, ground - 41, x - 22, ground - 118,
                      x + 24, ground - 112, 0x3265u);
        fill_triangle(x - 31, ground - 41, x + 24, ground - 112,
                      x + 35, ground - 40, 0x42c7u);
        draw_disc(x, ground - 132, 25, 0x42c7u);
        fill_triangle(x - 21, ground - 145, x - 32, ground - 178,
                      x - 5, ground - 151, 0xd6b0u);
        fill_triangle(x + 8, ground - 151, x + 31, ground - 174,
                      x + 22, ground - 142, 0xd6b0u);
        draw_disc(facing_x(x, facing, 10), ground - 137, 4, 0xff60u);
        draw_thick_line(x - 19, ground - 103,
                        facing_x(x, facing, attack ? 54 : 31),
                        ground - 82, 9, 0x42c7u);
        draw_disc(hand_x, ground - 80, 10, 0xd6b0u);
        draw_thick_line(x - 15, ground - 43, x - 25, ground, 11, 0x3265u);
        draw_thick_line(x + 15, ground - 43, x + 27, ground, 11, 0x42c7u);
        return;
    }

    /* Back limbs first, then a shaded torso and foreground limbs, producing
     * a readable animated character rather than stacked rectangles. */
    draw_thick_line(x - facing * 9, hip_y, x - 18, ground - 3,
                    ultraman ? 9 : 8, dark);
    draw_thick_line(x + facing * 8, hip_y, x + 22, ground - 3,
                    ultraman ? 9 : 8, outline);
    draw_disc(x - 20, ground - 2, 10, outline);
    draw_disc(x + 24, ground - 2, 10, outline);

    fill_triangle(x - 23, hip_y, x - 20, shoulder_y,
                  x + 21, shoulder_y, dark);
    fill_triangle(x - 23, hip_y, x + 21, shoulder_y,
                  x + 25, hip_y, suit);
    fill_triangle(x - 10, hip_y, x + 1, shoulder_y,
                  x + 11, hip_y, light);

    draw_thick_line(x - facing * 14, shoulder_y + 7,
                    facing_x(x, facing, -28), shoulder_y + 31,
                    ultraman ? 8 : 7, dark);
    draw_thick_line(x + facing * 13, shoulder_y + 7,
                    hand_x, hand_y, ultraman ? 8 : 7, suit);
    draw_disc(hand_x, hand_y, ultraman ? 8 : 7,
              ultraman ? 0xdedbu : 0xf5acu);

    draw_disc(x, shoulder_y - 26, ultraman ? 22 : 18,
              ultraman ? 0xdedbu : 0xf5acu);
    if (ultraman) {
        fill_triangle(x - 20, shoulder_y - 31, x, shoulder_y - 55,
                      x + 20, shoulder_y - 31, 0xdedbu);
        fill_triangle(x - 21, shoulder_y - 10, x, shoulder_y + 12,
                      x + 20, shoulder_y - 10, 0xf926u);
        fill_triangle(x - 18, shoulder_y + 1, x, hip_y - 4,
                      x + 2, shoulder_y + 5, 0xdedbu);
        fill_triangle(x + 18, shoulder_y + 1, x, hip_y - 4,
                      x - 2, shoulder_y + 5, 0xf926u);
        fill_triangle(x - 17, shoulder_y - 33, x - 3, shoulder_y - 28,
                      x - 15, shoulder_y - 22, COLOR_CYAN);
        fill_triangle(x + 17, shoulder_y - 33, x + 3, shoulder_y - 28,
                      x + 15, shoulder_y - 22, COLOR_CYAN);
        draw_disc(x, shoulder_y + 7, 5, COLOR_CYAN);
    } else {
        fill_triangle(x - 19, shoulder_y - 35, x - 5, shoulder_y - 52,
                      x + 4, shoulder_y - 38, 0x1082u);
        fill_triangle(x - 5, shoulder_y - 41, x + 17, shoulder_y - 48,
                      x + 18, shoulder_y - 27, 0x1082u);
        fill_rect(x - 22, shoulder_y + 4, x - 12, shoulder_y + 31,
                  0xffffu);
        draw_disc(facing_x(x, facing, 7), shoulder_y - 27, 2, outline);
    }
}

enum arcade_fighter_state {
    AF_IDLE,
    AF_WALK,
    AF_CROUCH,
    AF_JUMP,
    AF_PUNCH,
    AF_KICK,
    AF_SPECIAL,
    AF_HIT,
    AF_KNOCKDOWN,
    AF_BLOCK,
    AF_WIN
};

typedef struct arcade_fighter {
    int x;
    int y;
    int vx;
    int vy;
    int hp;
    int meter;
    int state;
    int timer;
    int facing;
    int attack_connected;
    int combo;
    int combo_window;
    int rounds;
} arcade_fighter_t;

static int arcade_sprite_frame(const arcade_fighter_t *fighter)
{
    switch (fighter->state) {
    case AF_IDLE:
        return (fighter->timer / 10) & 1;
    case AF_WALK:
        return 2 + ((fighter->timer / 4) & 1);
    case AF_CROUCH:
    case AF_BLOCK:
        return 4;
    case AF_JUMP:
        return fighter->vy < -3 ? 5 : (fighter->vy < 4 ? 6 : 7);
    case AF_PUNCH:
        return fighter->timer < 4 ? 8 :
               (fighter->timer <= 7 ? 9 : 10);
    case AF_SPECIAL:
        return fighter->timer < 8 ? 8 :
               (fighter->timer <= 17 ? 9 : 10);
    case AF_KICK:
        return fighter->timer < 6 ? 11 :
               (fighter->timer <= 11 ? 12 : 13);
    case AF_HIT:
        return 14;
    case AF_KNOCKDOWN:
        return 15;
    case AF_WIN:
        return 0;
    default:
        return 0;
    }
}

static void arcade_set_state(arcade_fighter_t *fighter, int state)
{
    fighter->state = state;
    fighter->timer = 0;
    fighter->attack_connected = 0;
}

static int arcade_is_attacking(const arcade_fighter_t *fighter)
{
    return fighter->state == AF_PUNCH || fighter->state == AF_KICK ||
           fighter->state == AF_SPECIAL;
}

static int arcade_attack_active(const arcade_fighter_t *fighter)
{
    if (fighter->state == AF_PUNCH)
        return fighter->timer >= 4 && fighter->timer <= 7;
    if (fighter->state == AF_KICK)
        return fighter->timer >= 6 && fighter->timer <= 10;
    if (fighter->state == AF_SPECIAL)
        return fighter->timer >= 9 && fighter->timer <= 16;
    return 0;
}

static int arcade_attack_range(const arcade_fighter_t *fighter)
{
    if (fighter->state == AF_PUNCH)
        return 72;
    if (fighter->state == AF_KICK)
        return 112;
    return 168;
}

static int arcade_attack_damage(const arcade_fighter_t *fighter)
{
    if (fighter->state == AF_PUNCH)
        return 5;
    if (fighter->state == AF_KICK)
        return 9;
    return 17;
}

static void arcade_step_actor(arcade_fighter_t *fighter)
{
    ++fighter->timer;
    if (fighter->combo_window > 0)
        --fighter->combo_window;
    else
        fighter->combo = 0;

    if (fighter->state == AF_JUMP) {
        fighter->y += fighter->vy;
        fighter->vy += 1;
        fighter->x += fighter->vx;
        if (fighter->y >= 0) {
            fighter->y = 0;
            fighter->vy = 0;
            fighter->vx = 0;
            arcade_set_state(fighter, AF_IDLE);
        }
    } else if (fighter->state == AF_HIT) {
        fighter->x += fighter->vx;
        fighter->vx = fighter->vx * 3 / 4;
        if (fighter->timer >= 13)
            arcade_set_state(fighter, AF_IDLE);
    } else if (fighter->state == AF_KNOCKDOWN) {
        fighter->x += fighter->vx;
        fighter->vx = fighter->vx * 3 / 4;
    } else if (fighter->state == AF_PUNCH && fighter->timer >= 13) {
        arcade_set_state(fighter, AF_IDLE);
    } else if (fighter->state == AF_KICK && fighter->timer >= 19) {
        arcade_set_state(fighter, AF_IDLE);
    } else if (fighter->state == AF_SPECIAL && fighter->timer >= 28) {
        arcade_set_state(fighter, AF_IDLE);
    } else if ((fighter->state == AF_BLOCK || fighter->state == AF_CROUCH) &&
               fighter->timer >= 3) {
        arcade_set_state(fighter, AF_IDLE);
    }

    if (fighter->x < 52)
        fighter->x = 52;
    if (fighter->x > 588)
        fighter->x = 588;
}

static void arcade_apply_hit(arcade_fighter_t *attacker,
                             arcade_fighter_t *victim, int blocked,
                             int *hitstop, int *impact_timer)
{
    int damage = arcade_attack_damage(attacker);

    attacker->attack_connected = 1;
    if (blocked) {
        damage = damage / 4 + 1;
        victim->hp -= damage;
        arcade_set_state(victim, AF_BLOCK);
        victim->vx = attacker->facing * 2;
        *hitstop = 2;
    } else {
        victim->hp -= damage;
        victim->vx = attacker->facing *
                     (attacker->state == AF_SPECIAL ? 10 : 6);
        arcade_set_state(victim, victim->hp <= 0 ? AF_KNOCKDOWN : AF_HIT);
        attacker->combo = attacker->combo_window > 0 ?
                          attacker->combo + 1 : 1;
        attacker->combo_window = 45;
        *hitstop = attacker->state == AF_SPECIAL ? 7 : 4;
    }
    attacker->meter += attacker->state == AF_SPECIAL ? 2 : 7;
    victim->meter += blocked ? 3 : 5;
    if (attacker->meter > 100)
        attacker->meter = 100;
    if (victim->meter > 100)
        victim->meter = 100;
    *impact_timer = 9;
}

static void draw_arcade_hud(const arcade_fighter_t *player,
                            const arcade_fighter_t *enemy,
                            int round_timer, int intro_timer, int ko_timer,
                            int giant_mode)
{
    int player_bar = player->hp > 0 ? player->hp * 230 / 100 : 0;
    int enemy_bar = enemy->hp > 0 ? enemy->hp * 230 / 100 : 0;
    int i;

    fill_rect(0, 0, 639, 8, 0x0841u);
    fill_triangle(12, 13, 286, 13, 270, 49, 0x18a4u);
    fill_triangle(628, 13, 354, 13, 370, 49, 0x18a4u);
    fill_rect(26, 22, 256, 39, 0x3186u);
    fill_rect(384, 22, 614, 39, 0x3186u);
    fill_rect(26, 22, 26 + player_bar, 39,
              player->hp < 25 ? 0xf980u : 0xff80u);
    fill_rect(614 - enemy_bar, 22, 614, 39,
              enemy->hp < 25 ? 0xf980u : 0xff80u);
    draw_text(27, 48, giant_mode ? "ULTRA NOVA" : "KAI REN",
              1, COLOR_TEXT);
    draw_text(giant_mode ? 542 : 541, 48,
              giant_mode ? "MAGMA REX" : "RYU KAGE", 1, COLOR_TEXT);
    draw_disc(320, 34, 26, 0xe6b6u);
    draw_disc(320, 34, 21, 0x1082u);
    draw_number(303, 23, (uint32_t)round_timer, 2, 3, COLOR_TEXT);

    fill_rect(18, 443, 228, 454, 0x1082u);
    fill_rect(412, 443, 622, 454, 0x1082u);
    fill_rect(20, 445, 20 + player->meter * 2, 452, 0x55ffu);
    fill_rect(620 - enemy->meter * 2, 445, 620, 452, 0xf81fu);
    draw_text(18, 460, "ADV", 1, COLOR_YELLOW);
    draw_text(592, 460, "ADV", 1, COLOR_YELLOW);
    for (i = 0; i < 3; ++i) {
        draw_disc(58 + i * 17, 464, 5,
                  i < player->rounds ? COLOR_YELLOW : 0x3186u);
        draw_disc(582 - i * 17, 464, 5,
                  i < enemy->rounds ? COLOR_YELLOW : 0x3186u);
    }
    if (player->combo > 1) {
        draw_number(42, 100, (uint32_t)player->combo, 2, 4, COLOR_YELLOW);
        draw_text(91, 120, "HITS", 2, COLOR_TEXT);
    }
    if (enemy->combo > 1) {
        draw_number(520, 100, (uint32_t)enemy->combo, 2, 4, COLOR_YELLOW);
        draw_text(481, 120, "HITS", 2, COLOR_TEXT);
    }
    if (intro_timer > 0) {
        draw_centered(176, intro_timer > 25 ? "ROUND 1" : "FIGHT",
                      4, intro_timer > 25 ? COLOR_TEXT : COLOR_YELLOW);
    }
    if (ko_timer > 0)
        draw_centered(176, "K.O.", 5, COLOR_YELLOW);
}

static void run_arcade_fighter(int score_slot, int giant_mode)
{
    arcade_fighter_t player = {150, 0, 0, 0, 100, 0, AF_IDLE,
                               0, 1, 0, 0, 0, 0};
    arcade_fighter_t enemy = {490, 0, 0, 0, 100, 0, AF_IDLE,
                              0, -1, 0, 0, 0, 0};
    uint32_t previous = 0;
    uint32_t back_hold = 0;
    uint32_t ai_clock = 0;
    int round_frames = 60 * 60;
    int intro_timer = 42;
    int ko_timer = 0;
    int hitstop = 0;
    int impact_timer = 0;
    int impact_x = 320;
    int impact_y = 270;

    init_fighter_assets();
    mailbox[0] = giant_mode ? 0x554c5432u : 0x46393732u;
    wait_release();
    for (;;) {
        uint32_t input = input_state();
        uint32_t pressed = input & ~previous;
        int distance;
        int player_block;
        int enemy_block;

        if (system_exit_hold(&back_hold))
            return;
        ++total_game_frames;
        ++ai_clock;
        player.facing = player.x <= enemy.x ? 1 : -1;
        enemy.facing = -player.facing;
        distance = player.x > enemy.x ? player.x - enemy.x :
                   enemy.x - player.x;
        player_block = (input & (player.facing > 0 ? BTN_LEFT : BTN_RIGHT))
                       != 0u && !arcade_is_attacking(&player);
        enemy_block = distance > 70 && distance < 150 &&
                      ((ai_clock / 17u) & 3u) == 0u;

        if (intro_timer > 0) {
            --intro_timer;
        } else if (ko_timer > 0) {
            --ko_timer;
            if (ko_timer == 0) {
                if (enemy.hp <= 0) {
                    ++player.rounds;
                    if ((uint32_t)player.rounds > high_scores[score_slot])
                        high_scores[score_slot] = (uint32_t)player.rounds;
                } else {
                    ++enemy.rounds;
                }
                player.x = 150;
                enemy.x = 490;
                player.y = enemy.y = 0;
                player.vx = enemy.vx = 0;
                player.hp = enemy.hp = 100;
                arcade_set_state(&player, AF_IDLE);
                arcade_set_state(&enemy, AF_IDLE);
                round_frames = 60 * 60;
                intro_timer = 42;
            }
        } else if (hitstop > 0) {
            --hitstop;
        } else {
            if (round_frames > 0)
                --round_frames;
            if (player.state == AF_IDLE || player.state == AF_WALK) {
                if (pressed & BTN_UP) {
                    arcade_set_state(&player, AF_JUMP);
                    player.vy = -14;
                    player.vx = (input & BTN_LEFT) ? -4 :
                                ((input & BTN_RIGHT) ? 4 : 0);
                } else if (input & BTN_DOWN) {
                    arcade_set_state(&player, AF_CROUCH);
                } else if ((input & (BTN_A | BTN_B)) == (BTN_A | BTN_B) &&
                           player.meter >= 50) {
                    player.meter -= 50;
                    arcade_set_state(&player, AF_SPECIAL);
                } else if (pressed & BTN_A) {
                    arcade_set_state(&player, AF_PUNCH);
                } else if (pressed & BTN_B) {
                    arcade_set_state(&player, AF_KICK);
                } else if (input & (BTN_LEFT | BTN_RIGHT)) {
                    int direction = (input & BTN_LEFT) ? -1 : 1;
                    if (player.state != AF_WALK)
                        arcade_set_state(&player, AF_WALK);
                    player.x += direction * (giant_mode ? 4 : 5);
                } else if (player.state == AF_WALK) {
                    arcade_set_state(&player, AF_IDLE);
                }
            } else if (player.state == AF_CROUCH && !(input & BTN_DOWN)) {
                arcade_set_state(&player, AF_IDLE);
            }
            if (player_block && player.state == AF_IDLE)
                arcade_set_state(&player, AF_BLOCK);

            if (enemy.state == AF_IDLE || enemy.state == AF_WALK) {
                if (distance > 112) {
                    if (enemy.state != AF_WALK)
                        arcade_set_state(&enemy, AF_WALK);
                    enemy.x += enemy.facing * (giant_mode ? 2 : 3);
                } else if ((ai_clock % 71u) == 0u && enemy.meter >= 50) {
                    enemy.meter -= 50;
                    arcade_set_state(&enemy, AF_SPECIAL);
                } else if ((ai_clock % 43u) == 0u) {
                    arcade_set_state(&enemy,
                                     (ai_clock & 64u) ? AF_KICK : AF_PUNCH);
                } else if ((ai_clock % 157u) == 0u) {
                    arcade_set_state(&enemy, AF_JUMP);
                    enemy.vy = -13;
                    enemy.vx = enemy.facing * 3;
                } else if (enemy.state == AF_WALK) {
                    arcade_set_state(&enemy, AF_IDLE);
                }
            }
            if (enemy_block && enemy.state == AF_IDLE)
                arcade_set_state(&enemy, AF_BLOCK);

            if (arcade_attack_active(&player) &&
                !player.attack_connected &&
                distance < arcade_attack_range(&player) &&
                enemy.state != AF_KNOCKDOWN) {
                arcade_apply_hit(&player, &enemy, enemy_block,
                                 &hitstop, &impact_timer);
                impact_x = enemy.x - enemy.facing * 25;
                impact_y = 272 + enemy.y;
            }
            if (arcade_attack_active(&enemy) &&
                !enemy.attack_connected &&
                distance < arcade_attack_range(&enemy) &&
                player.state != AF_KNOCKDOWN) {
                arcade_apply_hit(&enemy, &player, player_block,
                                 &hitstop, &impact_timer);
                impact_x = player.x - player.facing * 25;
                impact_y = 272 + player.y;
            }

            arcade_step_actor(&player);
            arcade_step_actor(&enemy);
            if (player.x + 54 > enemy.x && player.x < enemy.x) {
                player.x -= 2;
                enemy.x += 2;
            }
            if (player.hp <= 0 || enemy.hp <= 0 || round_frames == 0) {
                if (round_frames == 0 && player.hp == enemy.hp)
                    enemy.hp = 0;
                if (player.hp > enemy.hp)
                    enemy.hp = 0;
                else
                    player.hp = 0;
                arcade_set_state(player.hp <= 0 ? &player : &enemy,
                                 AF_KNOCKDOWN);
                arcade_set_state(player.hp > 0 ? &player : &enemy, AF_WIN);
                ko_timer = 120;
            }
        }
        if (impact_timer > 0)
            --impact_timer;
        previous = input;

        draw_fighter_stage_asset(giant_mode);
        draw_fighter_sprite(giant_mode ? ultra_player_asset :
                            fighter_player_asset,
                            arcade_sprite_frame(&player), player.x,
                            422 + player.y, player.facing < 0,
                            hitstop > 0 && player.state == AF_HIT ?
                            COLOR_TEXT : 0u);
        draw_fighter_sprite(giant_mode ? ultra_enemy_asset :
                            fighter_enemy_asset,
                            arcade_sprite_frame(&enemy), enemy.x,
                            422 + enemy.y, enemy.facing < 0,
                            hitstop > 0 && enemy.state == AF_HIT ?
                            COLOR_TEXT : 0u);
        if (!giant_mode && player.state == AF_SPECIAL && player.timer >= 7 &&
            player.timer <= 19) {
            draw_disc(player.x + player.facing * (45 + player.timer * 5),
                      310 + player.y, 18 + (player.timer & 3),
                      0x05ffu);
            draw_ring(player.x + player.facing * (45 + player.timer * 5),
                      310 + player.y, 27, 21, COLOR_TEXT, 0x05ffu);
        }
        if (!giant_mode && enemy.state == AF_SPECIAL && enemy.timer >= 7 &&
            enemy.timer <= 19) {
            draw_disc(enemy.x + enemy.facing * (45 + enemy.timer * 5),
                      310 + enemy.y, 18 + (enemy.timer & 3),
                      0xf81fu);
        }
        if (giant_mode && player.state == AF_SPECIAL &&
            player.timer >= 7 && player.timer <= 20) {
            int beam_y = 286 + player.y;
            int beam_end = enemy.x - 36;
            fill_triangle(player.x + 25, beam_y - 7, beam_end,
                          beam_y - 14, beam_end, beam_y + 14, 0x05ffu);
            fill_triangle(player.x + 25, beam_y - 3, beam_end,
                          beam_y - 6, beam_end, beam_y + 6, COLOR_TEXT);
            draw_ring(beam_end, beam_y, 28, 18, COLOR_CYAN, COLOR_TEXT);
        }
        if (giant_mode && enemy.state == AF_SPECIAL &&
            enemy.timer >= 7 && enemy.timer <= 20) {
            int blast_x = enemy.x + enemy.facing *
                          (38 + enemy.timer * 5);
            draw_disc(blast_x, 292 + enemy.y, 22, 0xfb20u);
            draw_ring(blast_x, 292 + enemy.y, 32, 24,
                      COLOR_YELLOW, 0xf980u);
        }
        if (impact_timer > 0) {
            draw_ring(impact_x, impact_y, 10 + impact_timer * 3,
                      5 + impact_timer * 2, COLOR_TEXT, COLOR_YELLOW);
            draw_thick_line(impact_x - impact_timer * 4, impact_y,
                            impact_x + impact_timer * 4, impact_y,
                            2, COLOR_YELLOW);
            draw_thick_line(impact_x, impact_y - impact_timer * 3,
                            impact_x, impact_y + impact_timer * 3,
                            2, COLOR_TEXT);
        }
        draw_arcade_hud(&player, &enemy, round_frames / 60,
                        intro_timer, ko_timer, giant_mode);
        apply_scanlines();
        present();
#ifdef HOST_PREVIEW
        if (host_game_budget != 0u && --host_game_budget == 0u)
            return;
#endif
    }
}

static void run_fighter(int score_slot, int ultraman_mode)
{
    int player_x = 150;
    int enemy_x = 490;
    int player_hp = 100;
    int enemy_hp = 100;
    int player_attack = 0;
    int player_attack_kind = 0;
    int enemy_attack = 0;
    int player_stun = 0;
    int enemy_stun = 0;
    int combo = 0;
    int combo_timer = 0;
    int energy = 0;
    uint32_t previous = 0;
    uint32_t back_hold = 0;
    uint32_t rounds = 0;
    uint32_t ai_clock = 0;

    run_arcade_fighter(score_slot, ultraman_mode);
    return;
    mailbox[0] = ultraman_mode ? 0x554c5452u : 0x46393731u;
    wait_release();
    for (;;) {
        uint32_t input = input_state();
        uint32_t pressed = input & ~previous;
        int separation;

        if (system_exit_hold(&back_hold))
            return;
        ++total_game_frames;
        ++ai_clock;
        if ((input & BTN_LEFT) && player_x > 48 && player_stun == 0)
            player_x -= 5;
        if ((input & BTN_RIGHT) && player_x < enemy_x - 48 &&
            player_stun == 0)
            player_x += 5;
        if ((pressed & BTN_A) && !(input & BTN_B) &&
            player_attack == 0 && player_stun == 0) {
            player_attack = 14;
            player_attack_kind = 1;
        }
        if ((pressed & BTN_B) && !(input & BTN_A) &&
            player_attack == 0 && player_stun == 0) {
            if (ultraman_mode && energy >= 40) {
                player_attack = 28;
                player_attack_kind = 3;
                energy -= 40;
            } else {
                player_attack = 20;
                player_attack_kind = 2;
            }
        }

        separation = enemy_x - player_x;
        if (separation > 74 && (ai_clock & 3u) == 0u && enemy_stun == 0)
            enemy_x -= 2 + ultraman_mode;
        if (separation < 61)
            enemy_x += 2;
        if (separation < 105 && enemy_attack == 0 &&
            (ai_clock % (ultraman_mode ? 53u : 67u)) == 0u)
            enemy_attack = 16;

        if (player_attack > 0) {
            int hit_frame = player_attack_kind == 1 ? 8 :
                            (player_attack_kind == 2 ? 11 : 18);
            int hit_range = player_attack_kind == 1 ? 112 :
                            (player_attack_kind == 2 ? 132 : 640);
            int damage = player_attack_kind == 1 ? 7 :
                         (player_attack_kind == 2 ? 11 : 16);

            if (player_attack == hit_frame && separation < hit_range &&
                enemy_stun == 0) {
                enemy_hp -= damage;
                enemy_stun = 9;
                combo = combo_timer != 0 ? combo + 1 : 1;
                combo_timer = 55;
                if (energy < 95)
                    energy += 5;
            }
            --player_attack;
        }
        if (enemy_attack > 0) {
            if (enemy_attack == 8 && separation < 100 &&
                player_stun == 0) {
                int guarding = (input & (BTN_A | BTN_B)) ==
                               (BTN_A | BTN_B);
                player_hp -= guarding ? 2 : (ultraman_mode ? 9 : 6);
                player_stun = guarding ? 3 : 8;
            }
            --enemy_attack;
        }
        if (player_stun > 0)
            --player_stun;
        if (enemy_stun > 0)
            --enemy_stun;
        if (combo_timer > 0)
            --combo_timer;
        else
            combo = 0;
        if (energy < 100)
            ++energy;

        if (enemy_hp <= 0 || player_hp <= 0) {
            if (enemy_hp <= 0) {
                ++rounds;
                if (rounds > high_scores[score_slot])
                    high_scores[score_slot] = rounds;
            } else {
                rounds = 0;
            }
            player_x = 150;
            enemy_x = 490;
            player_hp = 100;
            enemy_hp = 100 + (int)(rounds > 5u ? 25u : rounds * 5u);
            player_attack = 0;
            player_attack_kind = 0;
            enemy_attack = 0;
            player_stun = 0;
            enemy_stun = 0;
            combo = 0;
        }
        previous = input;

        draw_fighting_stage(ultraman_mode, ui_frames);
        /* Arcade fighting HUD: names, timer medallion, beveled health bars,
         * power stocks and combo callouts follow the reference composition. */
        fill_round_rect(14, 12, 626, 91, 10, 0x1082u);
        draw_text(28, 20, ultraman_mode ? "ULTRA NOVA" : "KAI REN",
                  2, COLOR_TEXT);
        draw_text(ultraman_mode ? 462 : 484, 20,
                  ultraman_mode ? "GOMORA X" : "RYU KAGE",
                  2, COLOR_TEXT);
        fill_triangle(26, 49, 292, 49, 278, 74, 0x2945u);
        fill_triangle(26, 49, 278, 74, 26, 74, 0x3186u);
        fill_triangle(614, 49, 348, 49, 362, 74, 0x2945u);
        fill_triangle(614, 49, 362, 74, 614, 74, 0x3186u);
        fill_triangle(29, 52, 29 + player_hp * 256 / 100, 52,
                      29 + player_hp * 246 / 100, 70,
                      player_hp < 30 ? COLOR_RED : COLOR_YELLOW);
        fill_triangle(611, 52,
                      611 - enemy_hp * 256 /
                      (100 + (int)(rounds > 5u ? 25u : rounds * 5u)), 52,
                      611 - enemy_hp * 246 /
                      (100 + (int)(rounds > 5u ? 25u : rounds * 5u)), 70,
                      enemy_hp < 30 ? COLOR_RED : 0x4f5fu);
        draw_disc(320, 59, 29, 0xdedbu);
        draw_disc(320, 59, 24, 0x2124u);
        draw_number(303, 46, 99u - (ui_frames / 60u) % 99u,
                    2, 3, COLOR_TEXT);
        fill_rect(30, 80, 230, 87, 0x2945u);
        fill_rect(30, 80, 30 + energy * 2, 87,
                  ultraman_mode ? COLOR_CYAN : COLOR_MAGENTA);
        draw_fighter(player_x, ultraman_mode ? 423 : 409,
                     ultraman_mode ? 0xf926u : 0x087fu, 1,
                     player_attack != 0, ultraman_mode ? 1 : 0);
        draw_fighter(enemy_x, ultraman_mode ? 423 : 409,
                     ultraman_mode ? 0x42c7u : 0xd821u, -1,
                     enemy_attack != 0, ultraman_mode ? 2 : 0);
        if (ultraman_mode && player_attack_kind == 3 &&
            player_attack >= 15) {
            int beam_y = 285;
            fill_triangle(player_x + 31, beam_y - 6, enemy_x - 28,
                          beam_y - 15, enemy_x - 28, beam_y + 15,
                          0x04ffu);
            fill_triangle(player_x + 31, beam_y - 3, enemy_x - 28,
                          beam_y - 8, enemy_x - 28, beam_y + 8,
                          COLOR_TEXT);
            draw_disc(enemy_x - 26, beam_y, 20, COLOR_CYAN);
        }
        fill_round_rect(18, 445, 212, 470, 10, 0x1082u);
        draw_text(31, 454, "A LIGHT  B HEAVY", 1, COLOR_SOFT);
        fill_round_rect(492, 445, 622, 470, 10, 0x1082u);
        draw_text(505, 454, "WINS", 1, COLOR_SOFT);
        draw_number(557, 450, rounds, 3, 1, COLOR_TEXT);
        if (combo > 1) {
            fill_round_rect(242, 108, 398, 157, 12, 0x18c3u);
            draw_number(258, 116, (uint32_t)combo, 2, 3, COLOR_YELLOW);
            draw_text(320, 127, "RUSH HITS", 1, COLOR_TEXT);
        }
        apply_scanlines();
        present();
#ifdef HOST_PREVIEW
        if (host_game_budget != 0u && --host_game_budget == 0u)
            return;
#endif
    }
}

#ifndef HOST_PREVIEW
static __attribute__((noreturn)) void launch_doom(void)
{
    void (*entry)(void) = (void (*)(void))(uintptr_t)0x01000000u;

    wait_release();
    mailbox[0] = 0x47414d45u; /* GAME */
    mailbox[2] = 0u;
    dsb();
    entry();
    for (;;) {
    }
}

static __attribute__((noreturn)) void launch_voxelcraft(void)
{
    void (*entry)(void) = (void (*)(void))(uintptr_t)0x06800000u;

    wait_release();
    mailbox[0] = 0x564f584cu; /* VOXL */
    mailbox[2] = 4u;
    dsb();
    entry();
    for (;;) {
    }
}
#endif

void game_console_main(void)
{
    int selected = 0;
    int dashboard_page = 0;
    int setting = 0;
    int screen = 0;
    uint32_t previous = 0;

#ifndef HOST_PREVIEW
    enable_memory_system();
    (void)usb_hid_init();
#endif
    mailbox[0] = 0x47435331u; /* GCS1 */
    mailbox[1] = 0u;
    mailbox[2] = 0u;
    wait_release();

    for (;;) {
        uint32_t input = input_state();
        uint32_t pressed = input & ~previous;
        int launch_now = 0;

        if (screen == 0) {
            if ((pressed & BTN_LEFT) && input == BTN_LEFT)
                selected = (selected + GAME_COUNT - 1) % GAME_COUNT;
            if ((pressed & BTN_RIGHT) && input == BTN_RIGHT)
                selected = (selected + 1) % GAME_COUNT;
            if ((pressed & BTN_B) && input == BTN_B) {
                screen = 1;
                dashboard_page = 0;
            }
            if (pressed & BTN_A)
                launch_now = 1;
        } else {
            if (pressed & BTN_B) {
                if (dashboard_page == 1)
                    dashboard_page = 0;
                else
                    screen = 0;
            }
            if (dashboard_page == 0) {
                if (pressed & BTN_A)
                    dashboard_page = 1;
            } else {
                if (pressed & BTN_LEFT)
                    setting = (setting + 2) % 3;
                if (pressed & BTN_RIGHT)
                    setting = (setting + 1) % 3;
                if (pressed & BTN_A) {
                    if (setting == 0)
                        color_theme = (uint8_t)((color_theme + 1u) % 3u);
                    else if (setting == 1)
                        motion_enabled ^= 1u;
                    else
                        scanlines_enabled ^= 1u;
                }
            }
        }
        if (screen == 0 && launch_now) {
            mailbox[2] = (uint32_t)selected;
            ++launches[selected];
            if (selected == 0) {
#ifndef HOST_PREVIEW
                if (doom_available())
                    launch_doom();
#endif
            } else if (selected == 1) {
                run_snake();
                mailbox[0] = 0x47435331u; /* GCS1 */
                wait_release();
            } else if (selected == 2) {
                run_breakout();
                mailbox[0] = 0x47435331u; /* GCS1 */
                wait_release();
            } else if (selected == 3) {
                run_racer(3, 0);
                mailbox[0] = 0x47435331u; /* GCS1 */
                wait_release();
            } else if (selected == 4) {
#ifndef HOST_PREVIEW
                if (voxelcraft_available())
                    launch_voxelcraft();
#endif
            } else if (selected == 5) {
                run_fighter(5, 0);
                mailbox[0] = 0x47435331u;
                wait_release();
            } else if (selected == 6) {
                run_racer(6, 1);
                mailbox[0] = 0x47435331u;
                wait_release();
            } else if (selected == 7) {
                run_fighter(7, 1);
                mailbox[0] = 0x47435331u;
                wait_release();
            } else if (selected == 8) {
                run_platformer(8);
                mailbox[0] = 0x47435331u;
                wait_release();
            } else {
                run_racer(9, 2);
                mailbox[0] = 0x47435331u;
                wait_release();
            }
            previous = 0u;
        } else {
            previous = input;
        }
        ui_diag[0] = 0x55494431u; /* UID1 */
        ui_diag[1] = (uint32_t)screen;
        ui_diag[2] = (uint32_t)selected;
        ui_diag[3] = (uint32_t)dashboard_page;
        ui_diag[4] = (uint32_t)setting;
        ui_diag[5] = (uint32_t)color_theme |
                     ((uint32_t)motion_enabled << 8) |
                     ((uint32_t)scanlines_enabled << 16);
        if (screen == 0)
            render_menu(selected);
        else
            render_dashboard(dashboard_page, setting);
        present();
    }
}

#ifdef HOST_PREVIEW
static int host_arcade_fighter_logic_selftest(void)
{
    arcade_fighter_t attacker = {150, 0, 0, 0, 100, 0, AF_PUNCH,
                                 5, 1, 0, 0, 0, 0};
    arcade_fighter_t victim = {215, 0, 0, 0, 100, 0, AF_IDLE,
                               0, -1, 0, 0, 0, 0};
    int hitstop = 0;
    int impact = 0;

    if (!arcade_attack_active(&attacker) ||
        arcade_attack_range(&attacker) != 72)
        return 30;
    arcade_apply_hit(&attacker, &victim, 0, &hitstop, &impact);
    if (victim.hp != 95 || victim.state != AF_HIT || hitstop != 4 ||
        attacker.combo != 1 || attacker.meter != 7)
        return 31;

    attacker.state = AF_KICK;
    attacker.timer = 7;
    attacker.attack_connected = 0;
    victim.hp = 100;
    victim.state = AF_IDLE;
    arcade_apply_hit(&attacker, &victim, 1, &hitstop, &impact);
    if (victim.hp != 97 || victim.state != AF_BLOCK || hitstop != 2) {
        fprintf(stderr, "FIGHTER_BLOCK_TEST_FAIL hp=%d state=%d stop=%d\n",
                victim.hp, victim.state, hitstop);
        return 32;
    }

    attacker.state = AF_SPECIAL;
    attacker.timer = 10;
    attacker.attack_connected = 0;
    attacker.combo = 1;
    attacker.combo_window = 30;
    victim.hp = 17;
    victim.state = AF_IDLE;
    arcade_apply_hit(&attacker, &victim, 0, &hitstop, &impact);
    if (victim.hp != 0 || victim.state != AF_KNOCKDOWN ||
        attacker.combo != 2 || hitstop != 7)
        return 33;

    attacker.state = AF_IDLE;
    attacker.timer = 0;
    if (arcade_sprite_frame(&attacker) != 0)
        return 34;
    attacker.timer = 10;
    if (arcade_sprite_frame(&attacker) != 1)
        return 35;
    attacker.state = AF_WALK;
    attacker.timer = 0;
    if (arcade_sprite_frame(&attacker) != 2)
        return 36;
    attacker.timer = 4;
    if (arcade_sprite_frame(&attacker) != 3)
        return 37;
    attacker.state = AF_PUNCH;
    attacker.timer = 2;
    if (arcade_sprite_frame(&attacker) != 8)
        return 38;
    attacker.timer = 5;
    if (arcade_sprite_frame(&attacker) != 9)
        return 39;
    attacker.timer = 10;
    if (arcade_sprite_frame(&attacker) != 10)
        return 40;
    attacker.state = AF_KICK;
    attacker.timer = 2;
    if (arcade_sprite_frame(&attacker) != 11)
        return 41;
    attacker.timer = 8;
    if (arcade_sprite_frame(&attacker) != 12)
        return 42;
    attacker.timer = 15;
    if (arcade_sprite_frame(&attacker) != 13)
        return 43;
    return 0;
}

static int host_builtin_games_selftest(void)
{
    uint32_t before = total_game_frames;
    uint32_t immediate_hold = 0u;
    int fighter_logic = host_arcade_fighter_logic_selftest();

    if (fighter_logic != 0)
        return fighter_logic;
    system_exit_immediate = 1u;
    if (!system_exit_hold(&immediate_hold))
        return 9;
    system_exit_immediate = 0u;

    host_csr[REG_INPUT_STATE] = BTN_RIGHT;
    host_game_budget = 48;
    run_snake();
    if (total_game_frames != before + 48u)
        return 10;

    before = total_game_frames;
    host_csr[REG_INPUT_STATE] = BTN_LEFT;
    host_game_budget = 48;
    run_breakout();
    if (total_game_frames != before + 48u)
        return 11;

    before = total_game_frames;
    host_csr[REG_INPUT_STATE] = BTN_A;
    host_game_budget = 48;
    run_racer(3, 0);
    if (total_game_frames != before + 48u)
        return 12;

    before = total_game_frames;
    host_csr[REG_INPUT_STATE] = BTN_A;
    host_game_budget = 48;
    run_fighter(5, 0);
    if (total_game_frames != before + 48u)
        return 13;

    before = total_game_frames;
    host_csr[REG_INPUT_STATE] = BTN_A;
    host_game_budget = 48;
    run_racer(6, 1);
    if (total_game_frames != before + 48u)
        return 14;

    before = total_game_frames;
    host_csr[REG_INPUT_STATE] = BTN_B;
    host_game_budget = 48;
    run_fighter(7, 1);
    if (total_game_frames != before + 48u)
        return 15;

    before = total_game_frames;
    host_csr[REG_INPUT_STATE] = BTN_RIGHT | BTN_A;
    host_game_budget = 48;
    run_platformer(8);
    if (total_game_frames != before + 48u)
        return 16;

    before = total_game_frames;
    host_csr[REG_INPUT_STATE] = BTN_A;
    host_game_budget = 48;
    run_racer(9, 2);
    if (total_game_frames != before + 48u)
        return 17;

    before = total_game_frames;
    host_csr[REG_INPUT_STATE] = 15u;
    host_game_budget = 0;
    run_snake();
    if (total_game_frames != before + SYSTEM_EXIT_HOLD_FRAMES - 1u)
        return 20;

    before = total_game_frames;
    run_breakout();
    if (total_game_frames != before + SYSTEM_EXIT_HOLD_FRAMES - 1u)
        return 21;

    before = total_game_frames;
    run_racer(3, 0);
    if (total_game_frames != before + SYSTEM_EXIT_HOLD_FRAMES - 1u)
        return 22;

    host_csr[REG_INPUT_STATE] = 0;
    fprintf(stderr,
            "GAME_CONSOLE_BUILTIN_SELFTEST_PASS "
            "snake=48 breakout=48 racer=48 fighter=48 kart=48 "
            "ultraman=48 platform=48 grandprix=48 "
            "fighter_logic=pass esc_immediate=pass exit_hold=%u frames=%u\n",
            SYSTEM_EXIT_HOLD_FRAMES,
            total_game_frames);
    return 0;
}

int main(int argc, char **argv)
{
    FILE *output;
    int x;
    int y;
    int selected = 0;
    int dashboard = -1;
    int scene = 0;

    if (argc == 2 && strcmp(argv[1], "--selftest") == 0)
        return host_builtin_games_selftest();
    if (argc != 2 && argc != 3) {
        fprintf(stderr,
                "usage: %s <preview.ppm> "
                "[selected|fighter|kart|ultraman|platform|grandprix]\n",
                argv[0]);
        return 2;
    }
    if (argc == 3 && strcmp(argv[2], "fighter") == 0)
        scene = 1;
    else if (argc == 3 && strcmp(argv[2], "kart") == 0)
        scene = 2;
    else if (argc == 3 && strcmp(argv[2], "ultraman") == 0)
        scene = 3;
    else if (argc == 3 && strcmp(argv[2], "platform") == 0)
        scene = 4;
    else if (argc == 3 && strcmp(argv[2], "grandprix") == 0)
        scene = 5;
    else if (argc == 3)
        selected = argv[2][0] - '0';
    if (scene != 0) {
        host_game_budget = scene == 1 ? 90u :
                           (scene == 3 ? 18u : 48u);
        host_csr[REG_INPUT_STATE] =
            scene == 4 ? (BTN_RIGHT | BTN_A) :
            (scene == 3 ? BTN_B : BTN_A);
        if (scene == 1)
            run_fighter(5, 0);
        else if (scene == 2)
            run_racer(6, 1);
        else if (scene == 3)
            run_fighter(7, 1);
        else if (scene == 4)
            run_platformer(8);
        else
            run_racer(9, 2);
    } else if (selected >= GAME_COUNT) {
        dashboard = selected - GAME_COUNT;
        render_dashboard(dashboard != 0, 0);
    } else {
        selected %= GAME_COUNT;
        render_menu(selected);
    }
    output = fopen(argv[1], "wb");
    if (!output)
        return 3;
    fprintf(output, "P6\n%d %d\n255\n", SCREEN_W, SCREEN_H);
    for (y = 0; y < SCREEN_H; ++y)
        for (x = 0; x < SCREEN_W; ++x) {
            uint16_t c = host_fb[y * SCREEN_W + x];
            fputc(((c >> 11) & 31) * 255 / 31, output);
            fputc(((c >> 5) & 63) * 255 / 63, output);
            fputc((c & 31) * 255 / 31, output);
        }
    fclose(output);
    fprintf(stderr,
            "GAME_CONSOLE_PREVIEW_PASS selected=%d dashboard=%d scene=%d\n",
            selected, dashboard, scene);
    return 0;
}
#endif
