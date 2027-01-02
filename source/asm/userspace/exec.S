.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_FORK,    0x00
.equ SYS_EXEC,    0x01
.equ SYS_EXIT,    0x06
.equ SYS_WAIT,    0x0F
.equ SYS_WRITE,   0x12
.equ FD_PROG_OUT, 3
.equ FD_PROG_ERR, 5
.equ OFF_STAT,    0x30
.equ FRAME_SIZE,  0x40    // 3 (ptr, len) pairs + 16 B wait status

.global __user_exec_start
.global __user_exec_end
__user_exec_start:
    sub     sp, sp, #FRAME_SIZE
    mov     x29, sp

    cbz     x1, .Lex_usage
    mov     x9, x1
    add     x10, x1, x2
    mov     x11, x29
    mov     x19, #0
1:  cmp     x9, x10
    b.hs    4f
    ldrb    w12, [x9]
    cmp     w12, #' '
    b.eq    2f
    cmp     w12, #'\t'
    b.ne    3f
2:  add     x9, x9, #1
    b       1b
3:  cmp     x19, #3
    b.hs    .Lex_usage
    mov     x12, x9
5:  cmp     x9, x10
    b.hs    6f
    ldrb    w13, [x9]
    cmp     w13, #' '
    b.eq    6f
    cmp     w13, #'\t'
    b.eq    6f
    add     x9, x9, #1
    b       5b
6:  sub     x13, x9, x12
    str     x12, [x11, #0]
    str     x13, [x11, #8]
    add     x11, x11, #16
    add     x19, x19, #1
    b       1b
4:  cbz     x19, .Lex_usage

    mov     x21, #0                 // entry_off
    mov     x22, #0                 // arg
    cmp     x19, #2
    b.lo    .Lex_fork
    ldp     x0, x1, [x29, #16]
    bl      .Lex_parse_u64
    cbnz    x1, .Lex_err
    mov     x21, x0
    cmp     x19, #3
    b.lo    .Lex_fork
    ldp     x0, x1, [x29, #32]
    bl      .Lex_parse_u64
    cbnz    x1, .Lex_err
    mov     x22, x0

.Lex_fork:
    mov     x8, #SYS_FORK
    svc     #0
    cmp     x0, #0
    b.lt    .Lex_err
    cbnz    x0, .Lex_parent

    ldp     x0, x1, [x29, #0]       // path_va, path_len
    mov     x2, x21                 // entry_off
    mov     x3, x22                 // arg
    mov     x4, #0                  // args_va
    mov     x5, #0                  // args_len
    mov     x8, #SYS_EXEC
    svc     #0
    mov     x0, #FD_PROG_ERR
    adr     x1, .Lex_serr
    mov     x2, #5
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #127
    mov     x8, #SYS_EXIT
    svc     #0

.Lex_parent:
    add     x1, x29, #OFF_STAT
    mov     x2, #0
    mov     x8, #SYS_WAIT
    svc     #0
    cmp     x0, #0
    b.lt    .Lex_err

    mov     x0, #FD_PROG_OUT
    adr     x1, .Lex_sexit
    mov     x2, #5
    mov     x8, #SYS_WRITE
    svc     #0

    ldr     x20, [x29, #OFF_STAT]
    tbz     x20, #63, .Lex_pos
    sub     sp, sp, #16
    mov     w9, #'-'
    strb    w9, [sp]
    mov     x0, #FD_PROG_OUT
    mov     x1, sp
    mov     x2, #1
    mov     x8, #SYS_WRITE
    svc     #0
    add     sp, sp, #16
    neg     x20, x20
.Lex_pos:
    mov     x0, x20
    bl      .Lex_put_u64

    mov     x0, #FD_PROG_OUT
    adr     x1, .Lex_crlf
    mov     x2, #2
    mov     x8, #SYS_WRITE
    svc     #0

    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lex_usage:
    adr     x1, .Lex_suse
    mov     x2, #7
    b       .Lex_fail
.Lex_err:
    adr     x1, .Lex_serr
    mov     x2, #5
.Lex_fail:
    mov     x0, #FD_PROG_ERR
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

.Lex_put_u64:
    sub     sp, sp, #32
    mov     x9, x0
    add     x13, sp, #32
    mov     x10, #10
1:  udiv    x11, x9, x10
    msub    x12, x11, x10, x9
    add     w12, w12, #'0'
    sub     x13, x13, #1
    strb    w12, [x13]
    mov     x9, x11
    cbnz    x9, 1b
    mov     x0, #FD_PROG_OUT
    mov     x1, x13
    add     x2, sp, #32
    sub     x2, x2, x13
    mov     x8, #SYS_WRITE
    svc     #0
    add     sp, sp, #32
    ret

.Lex_parse_u64:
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

.Lex_sexit: .ascii "exit="
.Lex_crlf:  .ascii "\r\n"
.Lex_suse:  .ascii "usage\r\n"
.Lex_serr:  .ascii "err\r\n"

.align 2
__user_exec_end:

USERPROG exec
