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
    /* Cortex-A9 L1 D-cache is 4-way, 256 sets, 32-byte lines.  A prior
     * resident runtime may have left valid tags behind; disabling SCTLR.C
     * does not invalidate them. */
    mov r1, #4
9:
    subs r1, r1, #1
    mov r2, #256
8:
    subs r2, r2, #1
    mov r0, r1, lsl #30
    orr r0, r0, r2, lsl #5
    mcr p15, 0, r0, c7, c6, 2
    bne 8b
    cmp r1, #0
    bne 9b
    dsb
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
    /* The authoritative channel model owns BSS through about 0x09000000. */
    ldr sp, =0x1f000000
    ldr r0, =__bss_start__
    ldr r1, =__bss_end__
    mov r2, #0
0:  cmp r0, r1
    strlo r2, [r0], #4
    blo 0b
    bl enable_identity_mmu_caches
    bl stage1_main
1:  wfi
    b 1b
.size _start, . - _start

/* Identity-map the 1-GiB HPS DDR with write-back/write-allocate caching while
 * keeping all FPGA/GMAC/VGA shared windows non-cacheable.  The translation
 * table lives in the reserved 0x067f0000..0x067f3fff window immediately below
 * the stage-1 image.  PL job boundaries explicitly clean/invalidate any
 * cacheable model arrays that are shared with F2SDRAM DMA. */
.type enable_identity_mmu_caches, %function
enable_identity_mmu_caches:
    push {r4-r8, lr}
    ldr r4, =0x067f0000
    mov r5, #0
    ldr r7, =0x00010c12       /* section, full access, shared device, XN */
1:
    mov r6, r5, lsl #20
    orr r8, r6, r7
    str r8, [r4, r5, lsl #2]
    add r5, r5, #1
    cmp r5, #4096
    blo 1b

    /* Cache normal DDR sections 0x000..0x3ff. */
    mov r5, #0
    ldr r7, =0x00011c0e       /* normal WB/WA, shared, full access */
2:
    mov r6, r5, lsl #20
    orr r8, r6, r7
    str r8, [r4, r5, lsl #2]
    add r5, r5, #1
    cmp r5, #1024
    blo 2b

    /* Normal, shared, non-cacheable DDR windows. */
    ldr r7, =0x00011c02
    mov r5, #0x030            /* H/D, waveform, captures, PDP scratch */
    mov r6, #0x040
3:
    mov r8, r5, lsl #20
    orr r8, r8, r7
    str r8, [r4, r5, lsl #2]
    add r5, r5, #1
    cmp r5, r6
    blo 3b
    mov r5, #0x067            /* page table and JTAG mailbox section */
    mov r8, r5, lsl #20
    orr r8, r8, r7
    str r8, [r4, r5, lsl #2]
    mov r5, #0x0f0            /* Ethernet descriptors and buffers */
    mov r6, #0x100
4:
    mov r8, r5, lsl #20
    orr r8, r8, r7
    str r8, [r4, r5, lsl #2]
    add r5, r5, #1
    cmp r5, r6
    blo 4b
    mov r5, #0x200            /* VGA double buffers */
    mov r6, #0x202
5:
    mov r8, r5, lsl #20
    orr r8, r8, r7
    str r8, [r4, r5, lsl #2]
    add r5, r5, #1
    cmp r5, r6
    blo 5b

    dsb
    mov r0, #0
    mcr p15, 0, r0, c8, c7, 0    /* invalidate unified TLB */
    mcr p15, 0, r0, c7, c5, 0    /* invalidate I-cache */
    mcr p15, 0, r0, c7, c5, 6    /* invalidate branch predictor */
    ldr r0, =0x067f0000
    mcr p15, 0, r0, c2, c0, 0    /* TTBR0 */
    mov r0, #0
    mcr p15, 0, r0, c2, c0, 2    /* TTBCR: all addresses through TTBR0 */
    mov r0, #1
    mcr p15, 0, r0, c3, c0, 0    /* domain 0 client */
    mrc p15, 0, r0, c1, c0, 0
    orr r0, r0, #0x0001          /* MMU */
    orr r0, r0, #0x0004          /* D-cache */
    orr r0, r0, #0x0800          /* branch prediction */
    orr r0, r0, #0x1000          /* I-cache */
    mcr p15, 0, r0, c1, c0, 0
    dsb
    isb
    pop {r4-r8, pc}
.size enable_identity_mmu_caches, . - enable_identity_mmu_caches
