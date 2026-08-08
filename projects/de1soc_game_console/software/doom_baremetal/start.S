.syntax unified
.cpu cortex-a9
.arm
.section .text.start, "ax"
.global _start
.type _start, %function
_start:
    cpsid if
    /*
     * Resident applications jump to each other's raw entry points.  The
     * previous image's MMU may still reference a translation table stored in
     * that image's BSS.  Disable that memory system before clearing any BSS,
     * then let doom_baremetal_main build and install Doom's own table.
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

    /*
     * The raw resident image is loaded only once, so mutable .data would
     * otherwise survive across launches.  Preserve a pristine copy on the
     * first entry and restore it before every later entry.  This resets both
     * Doom globals and newlib's allocator state, including heap_cursor.
     */
    ldr r4, =0x03feb018
    ldr r5, =0x44525432          /* DRT2 */
    ldr r6, [r4]
    ldr r7, [r4, #4]
    mvn r8, r5
    cmp r6, r5
    cmpeq r7, r8
    beq 2f

    ldr r0, =__data_start__
    ldr r1, =__data_end__
    ldr r2, =0x07000000
1:
    cmp r0, r1
    ldrlo r3, [r0], #4
    strlo r3, [r2], #4
    blo 1b
    str r5, [r4]
    str r8, [r4, #4]
    dsb
    b 4f

2:
    ldr r0, =0x07000000
    ldr r1, =__data_start__
    ldr r2, =__data_end__
3:
    cmp r1, r2
    ldrlo r3, [r0], #4
    strlo r3, [r1], #4
    blo 3b
    dsb
4:
    ldr sp, =0x0ff00000
    ldr r0, =__bss_start__
    ldr r1, =__bss_end__
    mov r2, #0
0:
    cmp r0, r1
    strlo r2, [r0], #4
    blo 0b
    bl doom_baremetal_main
1:
    wfi
    b 1b
.size _start, . - _start
