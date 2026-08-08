.syntax unified
.cpu cortex-a9
.fpu neon
.arm
.section .text.start, "ax"
.global _start
.type _start, %function
_start:
    cpsid if
    /* Drop the previous resident image's MMU table before clearing BSS. */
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
    /* Enable CP10/CP11 and the VFP/NEON execution unit before C code. */
    mrc p15, 0, r0, c1, c0, 2
    ldr r1, =0x00f00000
    orr r0, r0, r1
    mcr p15, 0, r0, c1, c0, 2
    isb
    ldr r0, =0x40000000
    vmsr fpexc, r0
    ldr sp, =0x06f00000
    ldr r0, =__bss_start__
    ldr r1, =__bss_end__
    mov r2, #0
0:  cmp r0, r1
    strlo r2, [r0], #4
    blo 0b
    bl runtime_main
1:  wfi
    b 1b
.size _start, . - _start
