#include <stdint.h>
#include <stddef.h>

#include "doomgeneric.h"
#include "doomkeys.h"
#include "i_video.h"
#include "m_controls.h"
#include "../common/usb_hid.h"
#include "doom_exit_policy.h"
#include "doom_frame_scaler.h"

#define CSR_BASE          0xff200000u
#define SYSMGR_MAILBOX    0xffd08094u
#define GLOBAL_TIMER_BASE 0xfffec200u
#define FB0_ADDR          0x20000000u
#define FB1_ADDR          0x20100000u
#define GAME_CONSOLE_ADDR 0x06000000u
#define EXIT_INJECT_ADDR  0x03feb010u
#define EXIT_INJECT_MAGIC 0x45584954u
#define EXIT_REASON_ADDR  0x03feb014u
#define INPUT_INJECT_ADDR 0x03feb000u
#define INPUT_INJECT_MAGIC 0x4a4e5049u
#define PROFILE_ADDR      0x03feb040u
#define EXIT_HOLD_TICKS   240000000u
#define FRAME_BYTES       (640u * 480u * 2u)
#define CACHE_LINE_BYTES  32u
#define PL310_BASE        0xfffef000u
#define PL310_CTRL        0x100u
#define PL310_CACHE_SYNC  0x730u
#define PL310_CLEAN_INV_PA 0x7f0u

#define REG_CONTROL       4u
#define REG_FAULT         5u
#define REG_FRONT_BUF    16u
#define REG_FRAME_COUNT  19u
#define REG_INPUT_STATE  52u

#define IN_FORWARD        (1u << 0)
#define IN_BACKWARD       (1u << 1)
#define IN_TURN_LEFT      (1u << 2)
#define IN_TURN_RIGHT     (1u << 3)
#define IN_FIRE           (1u << 4)
#define IN_USE            (1u << 5)
#define IN_ESCAPE         (1u << 6)
#define IN_ENTER          (1u << 7)
#define IN_STRAFE_LEFT    (1u << 8)
#define IN_STRAFE_RIGHT   (1u << 9)
#define IN_RUN            (1u << 10)
#define IN_TAB            (1u << 11)
#define IN_PAUSE          (1u << 12)
#define IN_SLOT1          (1u << 13)

#define L1_SECTION_NORMAL_WBWA  0x00011c0eu
#define L1_SECTION_NORMAL_WB    0x00010c0eu
#define L1_SECTION_NORMAL_NC_XN 0x00011c12u
#define L1_SECTION_DEVICE_XN    0x00010c16u

static volatile uint32_t *const csr = (volatile uint32_t *)CSR_BASE;
static volatile uint32_t *const timer =
    (volatile uint32_t *)GLOBAL_TIMER_BASE;
static volatile uint32_t *const mailbox =
    (volatile uint32_t *)SYSMGR_MAILBOX;
static volatile uint32_t *const profile =
    (volatile uint32_t *)(uintptr_t)PROFILE_ADDR;
static uint32_t l1_table[4096] __attribute__((aligned(16384)));
static uint16_t rgb565_palette[256] __attribute__((aligned(64)));
static uint32_t back_buffer = FB1_ADDR;
static uint32_t frames;
static uint32_t previous_inputs;
static uint32_t pending_inputs;
static uint32_t pending_snapshot;
static int scanout_armed;
static doom_exit_policy_t exit_policy;

static inline void dsb(void)
{
    __asm__ volatile("dsb sy" ::: "memory");
}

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
    {
        return;
    }

    for (i = 0; i < 4096u; ++i)
    {
        uint32_t descriptor = (i << 20) | L1_SECTION_DEVICE_XN;

        if (i < 0x400u)
        {
            descriptor = (i << 20) | L1_SECTION_NORMAL_WBWA;
        }
        if (i == 0x200u || i == 0x201u)
        {
            /*
             * Framebuffers are overwritten sequentially and never sampled
             * by the CPU.  Write-back without write allocation avoids
             * fetching old DDR cache lines before replacing them.
             */
            descriptor = (i << 20) | L1_SECTION_NORMAL_WB;
        }
        if (i == 0x03fu)
        {
            descriptor = (i << 20) | L1_SECTION_NORMAL_NC_XN;
        }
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

    __asm__ volatile("mrc p15, 0, %0, c1, c0, 0" : "=r"(sctlr));
    /*
     * Enable instruction cache, dynamic branch prediction, data cache and
     * the MMU.  Doom's BSP traversal and column renderer are branch-heavy;
     * leaving SCTLR.Z clear costs a substantial amount of CPU time.
     */
    sctlr |= (1u << 12) | (1u << 11) | (1u << 2) | 1u;
    __asm__ volatile("mcr p15, 0, %0, c1, c0, 0"
                     :: "r"(sctlr) : "memory");
    isb();
}

static uint64_t timer_ticks(void)
{
    uint32_t hi0;
    uint32_t lo;
    uint32_t hi1;

    do
    {
        hi0 = timer[1];
        lo = timer[0];
        hi1 = timer[1];
    } while (hi0 != hi1);
    return ((uint64_t)hi1 << 32) | lo;
}

static void flush_framebuffer(uint32_t address)
{
    uintptr_t line;
    uintptr_t end = (uintptr_t)address + FRAME_BYTES;
    volatile uint32_t *const pl310 =
        (volatile uint32_t *)(uintptr_t)PL310_BASE;

    /*
     * The FPGA F2SDRAM master is not coherent with either Cortex-A9 cache.
     * Clean and invalidate L1 first so dirty lines reach the PL310, then
     * clean/invalidate the same physical range from PL310 to DDR.
     */
    for (line = address; line < end; line += CACHE_LINE_BYTES)
    {
        __asm__ volatile("mcr p15, 0, %0, c7, c14, 1"
                         :: "r"(line) : "memory");
    }
    dsb();

    if (pl310[PL310_CTRL / 4u] & 1u)
    {
        for (line = address; line < end; line += CACHE_LINE_BYTES)
        {
            pl310[PL310_CLEAN_INV_PA / 4u] = (uint32_t)line;
        }
        pl310[PL310_CACHE_SYNC / 4u] = 0u;
        dsb();
    }
}

static __attribute__((noreturn)) void return_to_console(uint32_t reason)
{
    void (*entry)(void) =
        (void (*)(void))(uintptr_t)GAME_CONSOLE_ADDR;
    volatile uint32_t *const exit_inject =
        (volatile uint32_t *)(uintptr_t)EXIT_INJECT_ADDR;
    volatile uint32_t *const exit_reason =
        (volatile uint32_t *)(uintptr_t)EXIT_REASON_ADDR;
    uint32_t zero = 0;

    *exit_inject = 0;
    *exit_reason = reason;
    mailbox[0] = 0x47435331u; /* GCS1 */
    mailbox[1] = 0;
    mailbox[2] = 0;
    dsb();
    __asm__ volatile(
        "mcr p15, 0, %0, c7, c5, 0\n"
        "mcr p15, 0, %0, c7, c5, 6\n"
        :: "r"(zero) : "memory");
    dsb();
    isb();
    entry();
    for (;;)
    {
    }
}

void DG_Init(void)
{
    (void)usb_hid_init();
    mousebfire = 0;
    mousebuse = 1;
    mousebprevweapon = 3;
    mousebnextweapon = 4;
    csr[REG_CONTROL] = 4u;
    timer[2] = 0;
    timer[0] = 0;
    timer[1] = 0;
    timer[2] = 1;
    mailbox[0] = 0x444f4f31u; /* DOO1 */
    mailbox[1] = 0;
    mailbox[2] = 0;
    exit_policy.active = 0;
    exit_policy.started_at = 0;
    *(volatile uint32_t *)(uintptr_t)EXIT_REASON_ADDR = 0;
    profile[0] = 0x44504631u; /* DPF1 */
    profile[1] = 0u;
    profile[2] = 0u;
    profile[3] = 0u;
    profile[4] = 0u;
    profile[5] = 0u;
}

void DG_DrawFrame(void)
{
    uint64_t frame_start = timer_ticks();
    uint64_t scale_done;
    uint64_t flush_done;
    uint64_t present_done;

    uint32_t i;

    for (i = 0; i < 256u; ++i)
    {
        struct color c = colors[i];
        rgb565_palette[i] =
            (uint16_t)(((uint16_t)(c.r & 0xf8u) << 8)
                     | ((uint16_t)(c.g & 0xfcu) << 3)
                     | ((uint16_t)c.b >> 3));
    }
    doom_scale_320x200_to_640x480(
        (uint16_t *)(uintptr_t)back_buffer,
        DG_ScreenBuffer, rgb565_palette);
    scale_done = timer_ticks();

    flush_framebuffer(back_buffer);
    flush_done = timer_ticks();
    csr[REG_FRONT_BUF] = back_buffer;
    if (!scanout_armed)
    {
        csr[REG_CONTROL] = 2u;
        scanout_armed = 1;
    }
    else
    {
        uint32_t frame_before = csr[REG_FRAME_COUNT];
        while (csr[REG_FRAME_COUNT] == frame_before && csr[REG_FAULT] == 0)
        {
        }
    }
    present_done = timer_ticks();
    back_buffer = back_buffer == FB0_ADDR ? FB1_ADDR : FB0_ADDR;
    mailbox[1] = ++frames;
    mailbox[2] = csr[REG_FAULT];
    profile[1] = (uint32_t)(present_done - frame_start);
    profile[2] = (uint32_t)(scale_done - frame_start);
    profile[3] = (uint32_t)(flush_done - scale_done);
    profile[4] = (uint32_t)(present_done - flush_done);
    profile[5] = frames;
}

void DG_SleepMs(uint32_t ms)
{
    uint64_t deadline = timer_ticks() + (uint64_t)ms * 200000u;

    while (timer_ticks() < deadline)
    {
    }
}

uint32_t DG_GetTicksMs(void)
{
    return (uint32_t)(timer_ticks() / 200000u);
}

int DG_GetKey(int *pressed, unsigned char *key)
{
    static const uint32_t masks[22] = {
        IN_FORWARD, IN_BACKWARD, IN_TURN_LEFT,
        IN_TURN_RIGHT, IN_FIRE, IN_USE, IN_ESCAPE, IN_ENTER,
        IN_STRAFE_LEFT, IN_STRAFE_RIGHT, IN_RUN, IN_TAB, IN_PAUSE,
        IN_SLOT1 << 0, IN_SLOT1 << 1, IN_SLOT1 << 2,
        IN_SLOT1 << 3, IN_SLOT1 << 4, IN_SLOT1 << 5,
        IN_SLOT1 << 6, IN_SLOT1 << 7, IN_SLOT1 << 8
    };
    static const unsigned char keys[22] = {
        KEY_UPARROW, KEY_DOWNARROW, KEY_LEFTARROW,
        KEY_RIGHTARROW, KEY_FIRE, KEY_USE, KEY_ESCAPE, KEY_ENTER,
        KEY_STRAFE_L, KEY_STRAFE_R, KEY_RSHIFT, KEY_TAB, KEY_PAUSE,
        '1', '2', '3', '4', '5', '6', '7', '8', '9'
    };
    uint32_t current;
    uint32_t i;

    if (pending_inputs == 0)
    {
        uint32_t usb;
        uint32_t physical;
        uint32_t mouse_buttons;
        int exit_gesture;
        uint32_t exit_reason;
        int slot;
        volatile uint32_t *const input_inject =
            (volatile uint32_t *)(uintptr_t)INPUT_INJECT_ADDR;
        usb_hid_poll();
        usb = usb_hid_key_mask();
        mouse_buttons = usb_hid_state()->mouse_buttons;
        physical = csr[REG_INPUT_STATE] & 0x3fu;
        if (input_inject[0] == INPUT_INJECT_MAGIC)
        {
            physical |= input_inject[1] & 0x3fffu;
            if (input_inject[2] == 0x45534331u)
            {
                input_inject[2] = 0u;
                return_to_console(3u);
            }
        }
        exit_reason = (usb & USB_KEY_ESCAPE) != 0 ? 2u :
                      ((physical & 0x0fu) == 0x0fu ? 4u : 0u);
        exit_gesture = exit_reason != 0;
        if (*(volatile uint32_t *)(uintptr_t)EXIT_INJECT_ADDR ==
                EXIT_INJECT_MAGIC)
        {
            return_to_console(1u);
        }
        if (doom_exit_policy_update(&exit_policy, exit_gesture,
                                    timer_ticks(), EXIT_HOLD_TICKS))
        {
            return_to_console(exit_reason);
        }
        current = physical;
        if (usb & USB_KEY_UP) current |= IN_FORWARD;
        if (usb & USB_KEY_DOWN) current |= IN_BACKWARD;
        if (usb & USB_KEY_LEFT)
            current |= IN_TURN_LEFT;
        if (usb & USB_KEY_RIGHT)
            current |= IN_TURN_RIGHT;
        if (usb & USB_KEY_FIRE) current |= IN_FIRE;
        if ((usb & (USB_KEY_USE | USB_KEY_JUMP)) ||
            (mouse_buttons & 2u))
            current |= IN_USE;
        if ((usb_hid_modifiers() & 0x11u) || (mouse_buttons & 1u))
            current |= IN_FIRE;
        if (usb & USB_KEY_ESCAPE) current |= IN_ESCAPE;
        if (usb & USB_KEY_ENTER) current |= IN_ENTER;
        if (usb & USB_KEY_STRAFE_L) current |= IN_STRAFE_LEFT;
        if (usb & USB_KEY_STRAFE_R) current |= IN_STRAFE_RIGHT;
        if (usb & USB_KEY_SPRINT) current |= IN_RUN;
        if (usb & USB_KEY_TAB) current |= IN_TAB;
        if (usb & USB_KEY_PAUSE) current |= IN_PAUSE;
        for (slot = 0; slot < 9; ++slot)
            if (usb & (USB_KEY_SLOT1 << slot))
                current |= IN_SLOT1 << slot;
        if (physical & IN_FIRE)
        {
            current &= ~(IN_FORWARD | IN_BACKWARD);
        }
        if (physical & IN_USE)
        {
            current &= ~(IN_TURN_LEFT | IN_TURN_RIGHT);
        }
        pending_inputs = current ^ previous_inputs;
        pending_snapshot = current;
        previous_inputs = current;
    }
    for (i = 0; i < 22u; ++i)
    {
        if (pending_inputs & masks[i])
        {
            pending_inputs &= ~masks[i];
            *pressed = (pending_snapshot & masks[i]) != 0;
            *key = keys[i];
            return 1;
        }
    }
    return 0;
}

int DG_GetMouse(int *buttons, int *dx, int *dy, int *wheel)
{
    static uint32_t previous_buttons;
    int x;
    int y;
    int w;
    uint32_t b;

    usb_hid_take_mouse(&x, &y, &w, &b);
    if (w > 0)
        b |= 1u << 3;
    else if (w < 0)
        b |= 1u << 4;
    *buttons = (int)(b & 7u);
    *dx = x;
    *dy = y;
    *wheel = w;
    if (x != 0 || y != 0 || w != 0 || b != previous_buttons)
    {
        previous_buttons = b;
        return 1;
    }
    return 0;
}

void DG_SetWindowTitle(const char *title)
{
    (void)title;
}

void doom_baremetal_main(void)
{
    static char *argv[] = {
        "doom",
        "-iwad", "freedoom1.wad",
        "-warp", "1", "1",
        "-skill", "3",
        "-nosound", "-nomusic", "-nogui",
        "-mb", "24"
    };
    int argc = (int)(sizeof(argv) / sizeof(argv[0]));

    enable_memory_system();
    doomgeneric_Create(argc, argv);
    for (;;)
    {
        doomgeneric_Tick();
    }
}
