ENTRY(_start)

KERNEL_PA_BASE = 0x40080000;
KERNEL_VA_BASE = 0xFFFFFFFC00000000;

PHDRS
{
    boot   PT_LOAD FLAGS(5); /* R | X (low PA = VA) */
    text   PT_LOAD FLAGS(5); /* R | X (higher-half) */
    rodata PT_LOAD FLAGS(4); /* R     (higher-half) */
    data   PT_LOAD FLAGS(6); /* R | W (higher-half) */
}

SECTIONS
{
    . = KERNEL_PA_BASE;
    __kernel_start_phys = .;
    __kernel_start = . + KERNEL_VA_BASE;

    .text.img_header : {
        KEEP(*(.text.img_header))
    } :boot

    /* Guard page (img_header + this page stay unmapped once MMU is on) */
    . = ALIGN(4096);
    . += 0x1000;

    .text.boot ALIGN(4096) : {
        __boot_start = .;
        *(.text.boot)
        . = ALIGN(4096);
        __boot_end = .;
    } :boot

    /* Guard page: .text.boot | X | .text.exceptions */
    . += 0x1000;

    __text_start_phys = .;
    . += KERNEL_VA_BASE;
    __text_start = .;

    .text.exceptions ALIGN(2048) : AT(ADDR(.text.exceptions) - KERNEL_VA_BASE) {
        *(.text.exceptions)
    } :text

    .text : AT(ADDR(.text) - KERNEL_VA_BASE) {
        *(.text*)
    } :text

    . = ALIGN(4096);
    __text_end = .;

    /* Guard page: .text | X | .rodata */
    . += 0x1000;

    .rodata ALIGN(4096) : AT(ADDR(.rodata) - KERNEL_VA_BASE) {
        __rodata_start = .;
        . = ALIGN(8);
    __userprogs_start = .;
    KEEP(*(.rodata.userprogs))
    __userprogs_end = .;
    *(.rodata.userprog_str)
        *(.rodata*)
        . = ALIGN(4096);
        __rodata_end = .;
    } :rodata

    /* Guard page: .rodata | X | .symtab_data */
    . += 0x1000;

    .symtab_data ALIGN(4096) : AT(ADDR(.symtab_data) - KERNEL_VA_BASE) {
        __symtab_start = .;
        *(.symtab_data)
        . = ALIGN(4096);
        __symtab_end = .;
    } :rodata

    /* Guard page: .symtab_data | X | .data */
    . += 0x1000;

    .data ALIGN(4096) : AT(ADDR(.data) - KERNEL_VA_BASE) {
        __data_start = .;
        *(.data .data.*)
        *(.got .got.*)
        *(.got.plt)
        . = ALIGN(4096);
        __data_end = .;
    } :data

    /* Guard page: .data | X | .bss */
    . += 0x1000;

    .bss ALIGN(4096) (NOLOAD) : AT(ADDR(.bss) - KERNEL_VA_BASE) {
        __bss_start = .;
        *(.bss*)
        *(COMMON)
        . = ALIGN(4096);
        __bss_end = .;
    } :data
    __bss_start_phys = __bss_start - KERNEL_VA_BASE;
    __bss_end_phys   = __bss_end   - KERNEL_VA_BASE;

    /* Guard page: .bss | X | .stack (stack overflow) */
    . += 0x1000;

    .stack ALIGN(4096) (NOLOAD) : AT(ADDR(.stack) - KERNEL_VA_BASE) {
        __stack_bottom = .;
        . += 0x4000; /* 16 KB stack */
        __stack_top = .;
    } :data
    __stack_top_phys = __stack_top - KERNEL_VA_BASE;

    /* Guard page: .stack | X | heap (stack underflow / backward overrun) */
    . = ALIGN(4096);
    . += 0x1000;

    __kernel_end = .;
    __kernel_end_phys = . - KERNEL_VA_BASE;
}
