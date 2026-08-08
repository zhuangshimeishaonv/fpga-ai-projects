ENTRY(_start)

SECTIONS
{
    . = 0x06800000;
    .text : {
        KEEP(*(.text.start))
        *(.text*)
    }
    .rodata : { *(.rodata*) }
    .data : { *(.data*) }
    . = ALIGN(64);
    .bss : {
        __bss_start__ = .;
        *(.bss*)
        *(COMMON)
        __bss_end__ = .;
    }
    __image_end__ = .;
    /DISCARD/ : {
        *(.comment*)
        *(.note*)
        *(.ARM.attributes*)
    }
}

ASSERT(__image_end__ < 0x10000000,
       "channel model image overlaps high DDR workspace")
