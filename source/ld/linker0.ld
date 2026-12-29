ENTRY(_start)

PHDRS
{
    text   PT_LOAD FLAGS(5); /* R | X */
    rodata PT_LOAD FLAGS(4); /* R */
    data   PT_LOAD FLAGS(6); /* R | W */
}

SECTIONS
{
    . = 0x40080000;
    __kernel_start = .;

    .text.img_header : {
        KEEP(*(.text.img_header))
    } :text

    /* Guard page (img_header + this page stay unmapped once MMU is on) */
    . = ALIGN(4096);
    . += 0x1000;

    __text_start = .;
    .text.boot : {
        *(.text.boot)
    } :text

    .text.exceptions : ALIGN(2048) {
        *(.text.exceptions)
    } :text

    .text : {
        *(.text*)
    } :text

    . = ALIGN(4096);
    __text_end = .;

    /* Guard page: .text | X | .rodata */
    . += 0x1000;

    .rodata : ALIGN(4096) {
        __rodata_start = .;
        *(.rodata*)
        . = ALIGN(4096);
        __rodata_end = .;
    } :rodata

    /* Guard page: .rodata | X | .symtab_data */
    . += 0x1000;

    .symtab_data : ALIGN(4096) {
        __symtab_start = .;
        *(.symtab_data)
        . = ALIGN(4096);
        __symtab_end = .;
    } :rodata

    /* Guard page: .symtab_data | X | .data */
    . += 0x1000;

    .data : ALIGN(4096) {
        __data_start = .;
        *(.data*)
        . = ALIGN(4096);
        __data_end = .;
    } :data

    /* Guard page: .data | X | .bss */
    . += 0x1000;

    .bss (NOLOAD) : ALIGN(4096) {
        __bss_start = .;
        *(.bss*)
        *(COMMON)
        . = ALIGN(4096);
        __bss_end = .;
    } :data

    /* Guard page: .bss | X | .stack (stack overflow) */
    . += 0x1000;

    .stack (NOLOAD) : ALIGN(4096) {
        __stack_bottom = .;
        . += 0x4000; /* 16 KB stack */
        __stack_top = .;
    } :data

    /* Guard page: .stack | X | heap (stack underflow / backward overrun) */
    . = ALIGN(4096);
    . += 0x1000;

    __kernel_end = .;
}
