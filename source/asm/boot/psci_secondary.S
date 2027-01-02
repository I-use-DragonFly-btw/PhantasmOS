.section .text.boot, "ax"
.align 2

/*
 * Secondary core entry point from PSCI CPU_ON (MMU off, PC = low PA).
 * x0 = physical pointer to Secondary_Boot_Args:
 *   [x0 +  0]: cpu_id      (u64)
 *   [x0 +  8]: stack_top   (u64, higher-half VA)
 *   [x0 + 16]: vbar_el1    (u64, higher-half VA)
 *   [x0 + 24]: mair_el1    (u64)
 *   [x0 + 32]: tcr_el1     (u64, EPD1=0, IRGN1/ORGN1/SH1 set)
 *   [x0 + 40]: ttbr0_el1   (u64, PA of boot_ttbr0_l1)
 *   [x0 + 48]: sctlr_el1   (u64, M, C, I, SA, WXN)
 *   [x0 + 56]: ttbr1_el1   (u64, PA of Kernel_L1_Table)
 */
.global secondary_entry
.type secondary_entry, %function
secondary_entry:
    mrs     x11, cpacr_el1
    bic     x11, x11, #(3 << 20)    /* FPEN = 0b00: trap FP/SIMD at EL0 and EL1 */
    msr     cpacr_el1, x11
    isb

    ldr     x1, [x0, #8]            /* stack_top (higher-half VA) */
    mov     sp, x1

    ldr     x2, [x0, #16]           /* vbar_el1 (higher-half VA) */
    msr     vbar_el1, x2

    ldr     x3, [x0, #24]           /* mair_el1 */
    msr     mair_el1, x3

    ldr     x4, [x0, #32]           /* tcr_el1 */
    msr     tcr_el1, x4

    ldr     x5, [x0, #40]           /* ttbr0_el1 (boot_ttbr0_l1 PA) */
    msr     ttbr0_el1, x5

    ldr     x7, [x0, #56]           /* ttbr1_el1 (Kernel_L1_Table PA) */
    msr     ttbr1_el1, x7
    isb

    tlbi    vmalle1
    ic      iallu
    dsb     sy
    isb

    ldr     x6, [x0, #48]           /* sctlr_el1 (load before clobbering x0) */
    ldr     x0, [x0, #0]            /* cpu_id */

    msr     sctlr_el1, x6
    isb

    /* Jump into higher-half text */
    ldr     x7, =.Lsec_high
    br      x7
.ltorg
.size secondary_entry, .-secondary_entry

.section .text, "ax"
.align 2

.Lsec_high:
    bl      swkt_secondary_main
1:
    wfi
    b       1b

/* int64_t psci_cpu_on_hvc(uint64_t target_mpidr, uint64_t entry_pa, uint64_t ctx_pa) */
.global psci_cpu_on_hvc
.type psci_cpu_on_hvc, %function
psci_cpu_on_hvc:
    mov     x3, x2                  /* x3 = context_id */
    mov     x2, x1                  /* x2 = entry_point_address */
    mov     x1, x0                  /* x1 = target_cpu (MPIDR affinity) */
    movz    x0, #0x0003
    movk    x0, #0xC400, lsl #16    /* PSCI_0_2_FN64_CPU_ON = 0xC4000003 */
    hvc     #0
    ret
.size psci_cpu_on_hvc, .-psci_cpu_on_hvc
