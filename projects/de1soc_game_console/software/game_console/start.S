.syntax unified
.cpu cortex-a9
.arm
.section .text.start, "ax"
.global _start
.type _start, %function
_start:
    cpsid if
    /*
     * Never clear BSS while the old application is still using a page table
     * located there.  Return to physical identity execution first; C startup
     * will create a fresh console translation table.
     */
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
    ldr sp, =0x06f00000
    ldr r0, =__bss_start__
    ldr r1, =__bss_end__
    mov r2, #0
0:
    cmp r0, r1
    strlo r2, [r0], #4
    blo 0b
    bl game_console_main
1:
    wfi
    b 1b
.size _start, . - _start
