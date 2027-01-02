.include "pcb.inc"

.section ".text.exceptions"
.global exception_vector_table

.align 11
exception_vector_table:
    // Current EL with SP0
    .align 7
    b       unhandled_exception   // Synchronous
    .align 7
    b       unhandled_exception   // IRQ
    .align 7
    b       unhandled_exception   // FIQ
    .align 7
    b       unhandled_exception   // SError

    // Current EL with SPx
    .align 7
    b       sync_handler_spx      // Slot 4: Synchronous
    .align 7
    b       irq_handler_spx       // Slot 5: IRQ
    .align 7
    b       unhandled_exception   // Slot 6: FIQ
    .align 7
    b       unhandled_exception   // Slot 7: SError

    // Lower EL using AArch64
    .align 7
    b       sync_handler_el0      // Slot 8: Synchronous (SVC / faults)
    .align 7
    b       irq_handler_el0       // Slot 9: IRQ
    .align 7
    b       unhandled_exception   // Slot 10: FIQ
    .align 7
    b       unhandled_exception   // Slot 11: SError

    // Lower EL using AArch32
    .align 7
    b       unhandled_exception
    .align 7
    b       unhandled_exception
    .align 7
    b       unhandled_exception
    .align 7
    b       unhandled_exception


.section .text, "ax"
.align 2

/* Save full 0x120-byte Trap_Frame_Record and record it in PCB.Trap_Frame.
 * Preserves x0..x8 (syscall args and number) for SVC dispatch. */
.macro save_el0_frame
    sub     sp, sp, #0x120
    stp     x0,  x1,  [sp, #0x000]
    stp     x2,  x3,  [sp, #0x010]
    stp     x4,  x5,  [sp, #0x020]
    stp     x6,  x7,  [sp, #0x030]
    stp     x8,  x9,  [sp, #0x040]
    stp     x10, x11, [sp, #0x050]
    stp     x12, x13, [sp, #0x060]
    stp     x14, x15, [sp, #0x070]
    stp     x16, x17, [sp, #0x080]
    stp     x18, x19, [sp, #0x090]
    stp     x20, x21, [sp, #0x0A0]
    stp     x22, x23, [sp, #0x0B0]
    stp     x24, x25, [sp, #0x0C0]
    stp     x26, x27, [sp, #0x0D0]
    stp     x28, x29, [sp, #0x0E0]
    str     x30,      [sp, #0x0F0]
    mrs     x9,  sp_el0
    mrs     x10, elr_el1
    mrs     x11, spsr_el1
    str     x9,       [sp, #0x0F8]
    str     x10,      [sp, #0x100]
    str     x11,      [sp, #0x108]
    stp     xzr, xzr, [sp, #0x110]

    mrs     x9,  mpidr_el1
    and     x9,  x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, .Lsave_el0_no_pcb_\@
    mov     x11, sp
    str     x11, [x10, #PCB_TRAP_FRAME]
.Lsave_el0_no_pcb_\@:
.endm


/* void restore_el0_frame(const Trap_Frame_Record *tf, uint64_t kstack_top)
 *   x0 = pointer to 0x120-byte Trap_Frame_Record (stored in the PCB page)
 *   x1 = 16-byte-aligned top of child's kernel stack (assigned to SP_EL1)
 */
.global restore_el0_frame
.type restore_el0_frame, %function
restore_el0_frame:
    msr     daifset, #0xF           // Keep D/A/I/F masked through eret
    mov     sp, x1                  // Reset SP_EL1 to the top of the kernel stack

    ldr     x2, [x0, #0x0F8]        // SP_EL0
    msr     sp_el0, x2
    ldr     x3, [x0, #0x100]        // ELR_EL1
    msr     elr_el1, x3
    ldr     x4, [x0, #0x108]        // SPSR_EL1
    msr     spsr_el1, x4

    ldr     x30, [x0, #0x0F0]
    ldp     x28, x29, [x0, #0x0E0]
    ldp     x26, x27, [x0, #0x0D0]
    ldp     x24, x25, [x0, #0x0C0]
    ldp     x22, x23, [x0, #0x0B0]
    ldp     x20, x21, [x0, #0x0A0]
    ldp     x18, x19, [x0, #0x090]
    ldp     x16, x17, [x0, #0x080]
    ldp     x14, x15, [x0, #0x070]
    ldp     x12, x13, [x0, #0x060]
    ldp     x10, x11, [x0, #0x050]
    ldp     x8,  x9,  [x0, #0x040]
    ldp     x6,  x7,  [x0, #0x030]
    ldp     x4,  x5,  [x0, #0x020]
    ldp     x2,  x3,  [x0, #0x010]
    ldp     x0,  x1,  [x0, #0x000]
    eret
.size restore_el0_frame, .-restore_el0_frame


irq_handler_spx:
    // Save caller-saved registers + ELR_EL1/SPSR_EL1 (16-byte aligned stack)
    stp     x0,  x1,  [sp, #-16]!
    stp     x2,  x3,  [sp, #-16]!
    stp     x4,  x5,  [sp, #-16]!
    stp     x6,  x7,  [sp, #-16]!
    stp     x8,  x9,  [sp, #-16]!
    stp     x10, x11, [sp, #-16]!
    stp     x12, x13, [sp, #-16]!
    stp     x14, x15, [sp, #-16]!
    stp     x16, x17, [sp, #-16]!
    stp     x18, x30, [sp, #-16]!
    mrs     x0,  elr_el1
    mrs     x1,  spsr_el1
    stp     x0,  x1,  [sp, #-16]!

    bl      handle_irq

    ldp     x0,  x1,  [sp], #16
    msr     elr_el1,  x0
    msr     spsr_el1, x1
    ldp     x18, x30, [sp], #16
    ldp     x16, x17, [sp], #16
    ldp     x14, x15, [sp], #16
    ldp     x12, x13, [sp], #16
    ldp     x10, x11, [sp], #16
    ldp     x8,  x9,  [sp], #16
    ldp     x6,  x7,  [sp], #16
    ldp     x4,  x5,  [sp], #16
    ldp     x2,  x3,  [sp], #16
    ldp     x0,  x1,  [sp], #16
    eret

sync_handler_spx:
    // Save caller-saved registers + ELR_EL1/SPSR_EL1 so EC=0x07 can return via eret
    stp     x0,  x1,  [sp, #-16]!
    stp     x2,  x3,  [sp, #-16]!
    stp     x4,  x5,  [sp, #-16]!
    stp     x6,  x7,  [sp, #-16]!
    stp     x8,  x9,  [sp, #-16]!
    stp     x10, x11, [sp, #-16]!
    stp     x12, x13, [sp, #-16]!
    stp     x14, x15, [sp, #-16]!
    stp     x16, x17, [sp, #-16]!
    stp     x18, x30, [sp, #-16]!
    mrs     x0,  esr_el1          // Arg 0: Exception Syndrome Register
    mrs     x1,  elr_el1          // Arg 1: Exception Link Register
    mrs     x2,  far_el1          // Arg 2: Fault Address Register
    mrs     x3,  spsr_el1
    stp     x1,  x3,  [sp, #-16]!

    bl      handle_sync_exception

    ldp     x1,  x3,  [sp], #16
    msr     elr_el1,  x1
    msr     spsr_el1, x3
    ldp     x18, x30, [sp], #16
    ldp     x16, x17, [sp], #16
    ldp     x14, x15, [sp], #16
    ldp     x12, x13, [sp], #16
    ldp     x10, x11, [sp], #16
    ldp     x8,  x9,  [sp], #16
    ldp     x6,  x7,  [sp], #16
    ldp     x4,  x5,  [sp], #16
    ldp     x2,  x3,  [sp], #16
    ldp     x0,  x1,  [sp], #16
    eret

sync_handler_el0:
    save_el0_frame

    mrs     x9,  esr_el1
    lsr     x10, x9, #26           // EC = ESR_EL1[31:26]
    cmp     x10, #0x15             // SVC from AArch64
    b.ne    .Lsync_el0_fault

    ldr     x10, =syscall_table_count
    ldr     x10, [x10]
    cmp     x8,  x10
    b.hs    .Lsync_el0_invalid

    ldr     x10, =syscall_table
    ldr     x9,  [x10, x8, lsl #3]
    cbz     x9,  .Lsync_el0_invalid

    blr     x9
    str     x0,  [sp, #0x000]      // Patch saved x0 slot
    b       .Lel0_return

.Lsync_el0_invalid:
    mov     x0,  #-1
    str     x0,  [sp, #0x000]
    b       .Lel0_return

.Lsync_el0_fault:
    mrs     x0,  esr_el1
    mrs     x1,  elr_el1
    mrs     x2,  far_el1
    mrs     x3,  spsr_el1
    bl      handle_el0_fault
    b       .Lel0_return

irq_handler_el0:
    save_el0_frame
    bl      handle_irq

.Lel0_return:
    msr     daifset, #0xF

    mrs     x9,  mpidr_el1
    and     x9,  x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, .Lel0_restore
    mov     x0,  x10
    bl      check_pending_signals

    mrs     x9,  mpidr_el1
    and     x9,  x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, .Lel0_restore
    str     xzr, [x10, #PCB_TRAP_FRAME]

.Lel0_restore:
    ldr     x9,  [sp, #0x0F8]      // SP_EL0
    msr     sp_el0, x9
    ldr     x10, [sp, #0x100]      // ELR_EL1
    msr     elr_el1, x10
    ldr     x11, [sp, #0x108]      // SPSR_EL1
    msr     spsr_el1, x11
    ldp     x0,  x1,  [sp, #0x000]
    ldp     x2,  x3,  [sp, #0x010]
    ldp     x4,  x5,  [sp, #0x020]
    ldp     x6,  x7,  [sp, #0x030]
    ldp     x8,  x9,  [sp, #0x040]
    ldp     x10, x11, [sp, #0x050]
    ldp     x12, x13, [sp, #0x060]
    ldp     x14, x15, [sp, #0x070]
    ldp     x16, x17, [sp, #0x080]
    ldp     x18, x19, [sp, #0x090]
    ldp     x20, x21, [sp, #0x0A0]
    ldp     x22, x23, [sp, #0x0B0]
    ldp     x24, x25, [sp, #0x0C0]
    ldp     x26, x27, [sp, #0x0D0]
    ldp     x28, x29, [sp, #0x0E0]
    ldr     x30,      [sp, #0x0F0]
    add     sp, sp, #0x120
    eret

unhandled_exception:
    msr     daifset, #0xf
1:  wfi
    b       1b
