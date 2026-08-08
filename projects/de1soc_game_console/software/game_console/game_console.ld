ENTRY(_start)
SECTIONS
{
    . = 0x06000000;
    .text : { KEEP(*(.text.start)) *(.text*) }
    .rodata ALIGN(4) : { *(.rodata*) }
    .data : { *(.data*) }
    .bss : {
        __bss_start__ = .;
        *(.bss*) *(COMMON)
        __bss_end__ = .;
    }
    /DISCARD/ : { *(.comment*) *(.note*) *(.ARM.attributes*) }
}
