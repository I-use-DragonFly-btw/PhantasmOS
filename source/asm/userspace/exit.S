/*
 * Position-independent EL0 binary: R/programs/base/exit
 * Sends CTRL_EXIT + uint64 status (decimal or 0x hex) over ctrl_fd (x0);
 * if invoked without a control pipe, exits directly with that status.
 */
.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,    0x06
.equ SYS_WRITE,   0x12
.equ SYS_CLOSE,   0x13

.equ FD_PROG_ERR, 5
.equ CTRL_EXIT,   2
.equ MIN_CTRL_FD, 6
.equ FRAME_SIZE,  0x10    // 8-byte header + 8-byte exit status

.global __user_exit_start
.global __user_exit_end
__user_exit_start:
    sub     sp, sp, #FRAME_SIZE
    mov     x29, sp
    mov     x19, x0                 // ctrl_fd
    mov     x20, #0                 // default status = 0

    cbz     x2, .Lexit_send
    cbz     x1, .Lexit_err
    mov     x0, x1
    mov     x1, x2
    bl      .Lparse_u64
    cbnz    x1, .Lexit_err
    mov     x20, x0

.Lexit_send:
    cmp     x19, #MIN_CTRL_FD
    b.lo    .Lexit_self

    str     xzr, [x29, #0]
    mov     w9, #CTRL_EXIT
    strb    w9, [x29, #0]
    str     x20, [x29, #8]

    mov     x21, #0
.Lexit_wr:
    cmp     x21, #16
    b.hs    .Lexit_done
    mov     x0, x19
    add     x1, x29, x21
    mov     x2, #16
    sub     x2, x2, x21
    mov     x8, #SYS_WRITE
    svc     #0
    cmp     x0, #0
    b.le    .Lexit_err_close
    add     x21, x21, x0
    b       .Lexit_wr

.Lexit_done:
    mov     x0, x19
    mov     x8, #SYS_CLOSE
    svc     #0
    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lexit_self:
    mov     x0, x20
    mov     x8, #SYS_EXIT
    svc     #0

.Lexit_err_close:
    mov     x0, x19
    mov     x8, #SYS_CLOSE
    svc     #0
.Lexit_err:
    mov     x0, #FD_PROG_ERR
    adr     x1, s_err
    mov     x2, #5
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

/* x0 = ptr, x1 = len -> x0 = value, x1 = 0 (ok) or -1 (err) */
.Lparse_u64:
    cbz     x1, 9f
    mov     x12, #0
    mov     x9, #0
    cmp     x1, #2
    b.lo    2f
    ldrb    w10, [x0, #0]
    cmp     w10, #'0'
    b.ne    2f
    ldrb    w10, [x0, #1]
    orr     w10, w10, #0x20
    cmp     w10, #'x'
    b.ne    2f
    cmp     x1, #3
    b.lo    9f
    mov     x9, #2
1:  cmp     x9, x1
    b.hs    8f
    ldrb    w11, [x0, x9]
    sub     w13, w11, #'0'
    cmp     w13, #9
    b.ls    4f
    orr     w14, w11, #0x20
    sub     w14, w14, #'a'
    cmp     w14, #5
    b.hi    9f
    add     w13, w14, #10
4:  lsl     x12, x12, #4
    orr     x12, x12, x13
    add     x9, x9, #1
    b       1b
2:  mov     x10, #10
3:  cmp     x9, x1
    b.hs    8f
    ldrb    w11, [x0, x9]
    sub     w13, w11, #'0'
    cmp     w13, #9
    b.hi    9f
    mul     x12, x12, x10
    add     x12, x12, x13
    add     x9, x9, #1
    b       3b
8:  mov     x0, x12
    mov     x1, #0
    ret
9:  mov     x0, #0
    mov     x1, #-1
    ret

s_err: .ascii "err\r\n"

.align 2
__user_exit_end:

USERPROG exit
