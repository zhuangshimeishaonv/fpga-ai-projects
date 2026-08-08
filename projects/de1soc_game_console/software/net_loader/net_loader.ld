ENTRY(_start)
SECTIONS
{
    . = 0x03000000;
    .text : { KEEP(*(.text.start)) *(.text*) }
    .rodata : { *(.rodata*) }
    .data : { *(.data*) }
    .bss : {
        __bss_start__ = .;
        *(.bss*) *(COMMON)
        __bss_end__ = .;
    }
    /DISCARD/ : { *(.comment*) *(.note*) *(.ARM.attributes*) }
}
