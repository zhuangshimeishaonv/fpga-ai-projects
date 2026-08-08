ENTRY(_start)
MEMORY
{
    OCRAM (rwx) : ORIGIN = 0xFFFF0000, LENGTH = 56K
}
SECTIONS
{
    . = ORIGIN(OCRAM);
    .text : {
        KEEP(*(.text.startup))
        *(.text*)
        *(.rodata*)
    } > OCRAM
    .data : { *(.data*) } > OCRAM
    .bss (NOLOAD) : {
        __bss_start__ = .;
        *(.bss*)
        *(COMMON)
        __bss_end__ = .;
    } > OCRAM
    .mailbox 0xFFFFC000 (NOLOAD) : {
        KEEP(*(.mailbox))
    }
    . = ALIGN(8);
    _image_end = .;
    _stack_top = 0xFFFFDFF0;
    ASSERT(__bss_end__ < 0xFFFFC000, "self-test image overlaps mailbox")
}
