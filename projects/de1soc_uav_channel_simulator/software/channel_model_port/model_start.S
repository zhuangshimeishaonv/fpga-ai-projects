.syntax unified
.cpu cortex-a9
.fpu neon
.arm
.section .text.start, "ax"
.global _start
.type _start, %function
_start:
    cpsid if

    /* Keep the model run deterministic and coherent: MMU and caches off. */
    mrc p15, 0, r3, c1, c0, 0
    bic r3, r3, #0x1000
    bic r3, r3, #0x7
    mcr p15, 0, r3, c1, c0, 0
    isb
    mov r3, #0
    mcr p15, 0, r3, c7, c5, 0
    mcr p15, 0, r3, c7, c5, 6
    mcr p15, 0, r3, c8, c7, 0
    dsb
    isb

    /* Enable the Cortex-A9 VFP/NEON unit used by the original Vitis model. */
    mrc p15, 0, r0, c1, c0, 2
    ldr r1, =0x00f00000
    orr r0, r0, r1
    mcr p15, 0, r0, c1, c0, 2
    isb
    ldr r0, =0x40000000
    vmsr fpexc, r0

    /*
     * The original model uses roughly 46 MB of data/BSS plus large local
     * arrays. Keep the stack well above it and below the 0x20000000 VGA
     * framebuffer.
     */
    ldr sp, =0x1f000000
    ldr r0, =__bss_start__
    ldr r1, =__bss_end__
    mov r2, #0
0:
    cmp r0, r1
    strlo r2, [r0], #4
    blo 0b
    bl stage1_main
1:
    wfi
    b 1b
.size _start, . - _start
