.section .text, "ax"
.align 2

/* void swkt_context_switch(uint64_t *old_sp_slot, uint64_t new_sp) */
.global swkt_context_switch
.type swkt_context_switch, %function
swkt_context_switch:
    sub     sp, sp, #96
    stp     x19, x20, [sp, #0]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    stp     x29, x30, [sp, #80]

    mov     x2, sp
    str     x2, [x0]
    mov     sp, x1

    ldp     x19, x20, [sp, #0]
    ldp     x21, x22, [sp, #16]
    ldp     x23, x24, [sp, #32]
    ldp     x25, x26, [sp, #48]
    ldp     x27, x28, [sp, #64]
    ldp     x29, x30, [sp, #80]
    add     sp, sp, #96
    ret
.size swkt_context_switch, .-swkt_context_switch

/* Initial return target for spawned tasks (x19 = entry, x20 = arg) */
.global swkt_task_trampoline
.type swkt_task_trampoline, %function
swkt_task_trampoline:
    bl      swkt_post_switch_new_task
    msr     daifclr, #2         /* unmask IRQ (PSTATE.I = 0) */
    mov     x0, x20
    blr     x19
    bl      swkt_exit_current
1:
    wfi
    b       1b
.size swkt_task_trampoline, .-swkt_task_trampoline

/* void swkt_run_on_stack(uint64_t stack_top, uint64_t fn, uint64_t arg) */
.global swkt_run_on_stack
.type swkt_run_on_stack, %function
swkt_run_on_stack:
    stp     x29, x30, [sp, #-16]!
    mov     x29, sp
    mov     sp, x0
    mov     x0, x2
    blr     x1
    mov     sp, x29
    ldp     x29, x30, [sp], #16
    ret
.size swkt_run_on_stack, .-swkt_run_on_stack

/* void swkt_fp_save(void *buf_528) */
.global swkt_fp_save
.type swkt_fp_save, %function
swkt_fp_save:
    stp     q0,  q1,  [x0, #0]
    stp     q2,  q3,  [x0, #32]
    stp     q4,  q5,  [x0, #64]
    stp     q6,  q7,  [x0, #96]
    stp     q8,  q9,  [x0, #128]
    stp     q10, q11, [x0, #160]
    stp     q12, q13, [x0, #192]
    stp     q14, q15, [x0, #224]
    stp     q16, q17, [x0, #256]
    stp     q18, q19, [x0, #288]
    stp     q20, q21, [x0, #320]
    stp     q22, q23, [x0, #352]
    stp     q24, q25, [x0, #384]
    stp     q26, q27, [x0, #416]
    stp     q28, q29, [x0, #448]
    stp     q30, q31, [x0, #480]
    add     x3, x0, #512        /* X-register STP imm max is +504 */
    mrs     x1, fpcr
    mrs     x2, fpsr
    stp     x1, x2, [x3]
    ret
.size swkt_fp_save, .-swkt_fp_save

/* void swkt_fp_restore(const void *buf_528) */
.global swkt_fp_restore
.type swkt_fp_restore, %function
swkt_fp_restore:
    ldp     q0,  q1,  [x0, #0]
    ldp     q2,  q3,  [x0, #32]
    ldp     q4,  q5,  [x0, #64]
    ldp     q6,  q7,  [x0, #96]
    ldp     q8,  q9,  [x0, #128]
    ldp     q10, q11, [x0, #160]
    ldp     q12, q13, [x0, #192]
    ldp     q14, q15, [x0, #224]
    ldp     q16, q17, [x0, #256]
    ldp     q18, q19, [x0, #288]
    ldp     q20, q21, [x0, #320]
    ldp     q22, q23, [x0, #352]
    ldp     q24, q25, [x0, #384]
    ldp     q26, q27, [x0, #416]
    ldp     q28, q29, [x0, #448]
    ldp     q30, q31, [x0, #480]
    add     x3, x0, #512
    ldp     x1, x2, [x3]
    msr     fpcr, x1
    msr     fpsr, x2
    ret
.size swkt_fp_restore, .-swkt_fp_restore
