.syntax unified
.cpu cortex-a9
.arm

.section .text.startup, "ax", %progbits
.global _start
.type _start, %function
_start:
    cpsid   if
    ldr     sp, =_stack_top

    mrc     p15, 0, r0, c1, c0, 0
    bic     r0, r0, #(1 << 0)
    bic     r0, r0, #(1 << 2)
    bic     r0, r0, #(1 << 12)
    mcr     p15, 0, r0, c1, c0, 0
    isb
    mov     r0, #0
    mcr     p15, 0, r0, c7, c5, 0
    mcr     p15, 0, r0, c7, c5, 6
    mcr     p15, 0, r0, c8, c7, 0
    dsb
    isb

    ldr     r0, =__bss_start__
    ldr     r1, =__bss_end__
    mov     r2, #0
0:  cmp     r0, r1
    strlo   r2, [r0], #4
    blo     0b

    bl      main
1:  wfi
    b       1b
.size _start, . - _start
