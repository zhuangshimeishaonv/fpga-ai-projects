.syntax unified
.cpu cortex-a9
.arm
.section .text.start, "ax"
.global _start
.type _start, %function
_start:
    cpsid if
    ldr sp, =0x01800000
    ldr r0, =__bss_start__
    ldr r1, =__bss_end__
    mov r2, #0
0:  cmp r0, r1
    strlo r2, [r0], #4
    blo 0b
    bl stage1_main
1:  wfi
    b 1b
.size _start, . - _start
