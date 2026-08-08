ENTRY(_start)
SECTIONS
{
    . = 0x06800000;
    .text : { KEEP(*(.text.start)) *(.text*) }
    .rodata : { *(.rodata*) }
    .data : { *(.data*) }
    .model_bss (NOLOAD) : {
        __model_bss_start__ = .;
        *uavground_port.o(.bss* .sbss*)
        *de1soc_vitis_compat.o(.bss* .sbss*)
        *random_streams_generated.o(.bss* .sbss*)
        *norx.o(.bss* .sbss*)
        *nory.o(.bss* .sbss*)
        *norz.o(.bss* .sbss*)
        *P1.o(.bss* .sbss*)
        __model_bss_end__ = .;
    }
    .bss : { __bss_start__ = .; *(.bss*) *(COMMON); __bss_end__ = .; }
    /DISCARD/ : { *(.comment*) *(.note*) *(.ARM.attributes*) }
}
