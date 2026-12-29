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
    b       irq_handler_spx       // Slot 5: IRQ  <-- make sure this is irq_handler_spx
    .align 7
    b       unhandled_exception   // Slot 6: FIQ
    .align 7
    b       unhandled_exception   // Slot 7: SError

    // Lower EL using AArch64
    .align 7
    b       unhandled_exception
    .align 7
    b       unhandled_exception
    .align 7
    b       unhandled_exception
    .align 7
    b       unhandled_exception

    // Lower EL using AArch32
    .align 7
    b       unhandled_exception
    .align 7
    b       unhandled_exception
    .align 7
    b       unhandled_exception
    .align 7
    b       unhandled_exception
    

irq_handler_spx:
    // Save caller-saved registers (16-byte aligned stack)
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

    bl      handle_irq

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
    mrs     x0, esr_el1   // Exception Syndrome Register (why it happened)
    mrs     x1, elr_el1   // Exception Link Register (address of faulting instruction)
    mrs     x2, far_el1   // Fault Address Register (bad memory address, if any)
    bl      handle_sync_exception
    b       .

unhandled_exception:
    msr     daifset, #0xf
1:  wfi
    b       1b
