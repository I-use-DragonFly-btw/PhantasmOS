.equ KERNEL_VA_BASE,      0xFFFFFFFC00000000
.equ MAIR_BOOT_VALUE,     0x000000000000FF00   /* Attr0=Device-nGnRnE, Attr1=Normal WB */
.equ TCR_BOOT_LOW,        0xB51E351E           /* T0SZ=T1SZ=30, TG0=TG1=4K, EPD1=0, WB/IS */

/* L1 1 GB block descriptor flags */
.equ BOOT_ID_RO_X_FLAGS,  0x0040000000000785   /* Normal, EL1 RO+X, IS, AF, UXN */
.equ BOOT_HI_DEV_FLAGS,   0x0060000000000601   /* Device-nGnRnE, EL1 RW, OS, AF, PXN, UXN */
.equ BOOT_HI_RAM_FLAGS,   0x0040000000000705   /* Normal, EL1 RW+X (temp until MMU.Init), IS, AF, UXN */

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

    /* Temporary physical stack until higher-half jump */
    ldr     x0, =__stack_top_phys
    mov     sp, x0

    /* Clear .bss via physical addresses (also zeros boot_ttbr0_l1 / boot_ttbr1_l1) */
    ldr     x0, =__bss_start_phys
    ldr     x1, =__bss_end_phys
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

    /* Derive 1 GB-aligned RAM base and L1 index (bits [33:30]) from _start */
    adrp    x2, _start
    movz    x3, #0xC000, lsl #16        /* 0x0000_0003_C000_0000 */
    movk    x3, #0x0003, lsl #32
    and     x4, x2, x3                  /* x4 = 1 GB-aligned PA (0x4000_0000) */
    lsr     x5, x4, #30                 /* x5 = L1 index (1) */

    ldr     x6, =KERNEL_VA_BASE
    ldr     x7, =boot_ttbr0_l1
    sub     x7, x7, x6                  /* x7 = boot_ttbr0_l1 PA */
    ldr     x8, =boot_ttbr1_l1
    sub     x8, x8, x6                  /* x8 = boot_ttbr1_l1 PA */

    /* TTBR0 identity entry: Normal, EL1 RO+X */
    ldr     x9, =BOOT_ID_RO_X_FLAGS
    orr     x9, x4, x9
    str     x9, [x7, x5, lsl #3]

    /* TTBR1 entry 0: Device-nGnRnE at PA 0x0000_0000 (GIC/UART window) */
    ldr     x9, =BOOT_HI_DEV_FLAGS
    str     x9, [x8, #0]

    /* TTBR1 RAM entry: Normal, EL1 RW+X (tightened + WXN enabled in MMU.Init) */
    ldr     x9, =BOOT_HI_RAM_FLAGS
    orr     x9, x4, x9
    str     x9, [x8, x5, lsl #3]

    /* Configure MAIR_EL1 and TCR_EL1 (IPS clamped to 5 from PARange) */
    ldr     x1, =MAIR_BOOT_VALUE
    msr     mair_el1, x1

    mrs     x2, id_aa64mmfr0_el1
    and     x2, x2, #0xF
    cmp     x2, #5
    b.ls    1f
    mov     x2, #5
1:
    ldr     x1, =TCR_BOOT_LOW
    orr     x1, x1, x2, lsl #32
    msr     tcr_el1, x1

    msr     ttbr0_el1, x7
    msr     ttbr1_el1, x8
    isb
    tlbi    vmalle1
    ic      iallu
    dsb     sy
    isb

    /* Enable M, C, SA, I (leave WXN off until MMU.Init installs RO+X/RW+NX tables) */
    mrs     x1, sctlr_el1
    movz    x2, #0x100D
    orr     x1, x1, x2
    msr     sctlr_el1, x1
    isb

    /* Jump into higher-half text */
    ldr     x0, =.Lhigh_entry
    br      x0

.Lhalt:
    msr     daifset, #0xf
2:
    wfi
    b       2b

.ltorg
.size _start, .-_start

.section .text, "ax"
.align 2
.Lhigh_entry:
    /* Reload SP with higher-half stack */
    ldr     x0, =__stack_top
    mov     sp, x0

    /* Install higher-half EL1 exception vector table (2 KB aligned) */
    ldr     x0, =exception_vector_table
    msr     vbar_el1, x0
    isb

    /* Convert DTB PA to higher-half VA (leave NULL as NULL) and parse /memory */
    mov     x0, x19
    cbz     x0, 1f
    ldr     x1, =KERNEL_VA_BASE
    add     x0, x0, x1
1:
    ldr     x1, =boot_dtb_info
    bl      dtb_parse_memory

    /* Enter Ada kernel */
    bl      kmain

    msr     daifset, #0xf
2:
    wfi
    b       2b

.section .bss, "aw", %nobits
.balign 4096
.global boot_ttbr0_l1
boot_ttbr0_l1:
    .skip 4096
.balign 4096
.global boot_ttbr1_l1
boot_ttbr1_l1:
    .skip 4096
