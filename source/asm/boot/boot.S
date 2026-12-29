.section .text.boot, "ax"
.align 2
.global _start
.type _start, %function

_start:
    /* Preserve QEMU DTB pointer before any register is clobbered */
    mov     x19, x0

    /* Park secondary cores (keep only Aff0 == 0) */
    mrs     x1, mpidr_el1
    tst     x1, #0xFF
    b.ne    .Lhalt

    /* Mask D, A, I, F and ensure SP_EL1 is selected */
    msr     daifset, #0xf
    msr     spsel, #1

    /* Set up 16-byte-aligned stack */
    adrp    x0, __stack_top
    add     x0, x0, :lo12:__stack_top
    mov     sp, x0

    /* Clear .bss before populating boot_dtb_info (8-byte fast path + byte tail) */
    adrp    x0, __bss_start
    add     x0, x0, :lo12:__bss_start
    adrp    x1, __bss_end
    add     x1, x1, :lo12:__bss_end
    tst     x0, #7
    b.ne    .Lbss_bytes
.Lbss_words:
    add     x2, x0, #8
    cmp     x2, x1
    b.hi    .Lbss_bytes
    str     xzr, [x0], #8
    b       .Lbss_words
.Lbss_bytes:
    cmp     x0, x1
    b.hs    .Lbss_done
    strb    wzr, [x0], #1
    b       .Lbss_bytes
.Lbss_done:

    /* Install EL1 exception vector table (2 KB aligned) */
    adrp    x0, exception_vector_table
    add     x0, x0, :lo12:exception_vector_table
    msr     vbar_el1, x0
    isb

    /* Parse DTB /memory node into boot_dtb_info */
    mov     x0, x19
    adrp    x1, boot_dtb_info
    add     x1, x1, :lo12:boot_dtb_info
    bl      dtb_parse_memory

    /* Enter Ada kernel */
    bl      kmain

.Lhalt:
    msr     daifset, #0xf
1:
    wfi
    b       1b

.size _start, .-_start
