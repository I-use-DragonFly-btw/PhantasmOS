.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,    0x06
.equ SYS_WRITE,   0x12
.equ SYS_CHATTRS, 0x23
.equ FD_PROG_ERR, 5
.equ FRAME_SIZE,  0x20    // 2 (ptr, len) pairs

.global __user_chmod_start
.global __user_chmod_end
__user_chmod_start:
    sub     sp, sp, #FRAME_SIZE
    mov     x29, sp

    cbz     x1, .Lch_usage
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
3:  cmp     x19, #2
    b.hs    .Lch_usage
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
4:  cmp     x19, #2
    b.ne    .Lch_usage

    ldp     x0, x1, [x29, #16]      // mode token
    bl      .Lch_parse_mode
    cbnz    x1, .Lch_err
    mov     x2, x0
    ldp     x0, x1, [x29, #0]       // path token
    mov     x8, #SYS_CHATTRS
    svc     #0
    cmp     x0, #0
    b.lt    .Lch_err

    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lch_usage:
    adr     x1, .Lch_suse
    mov     x2, #7
    b       .Lch_fail
.Lch_err:
    adr     x1, .Lch_serr
    mov     x2, #5
.Lch_fail:
    mov     x0, #FD_PROG_ERR
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

/*
 * x0 = ptr, x1 = len -> x0 = 20-bit mode, x1 = 0 (ok) or -1 (err)
 * Primary: 4-char Crockford Base32 (case-insensitive), char i -> bits [5*i .. 5*i+4]
 * Escape:  0x/0X hex bitmask
 */
.Lch_parse_mode:
    cmp     x1, #2
    b.lo    9f
    ldrb    w10, [x0, #0]
    cmp     w10, #'0'
    b.ne    .Lch_b32
    ldrb    w10, [x0, #1]
    orr     w10, w10, #0x20
    cmp     w10, #'x'
    b.ne    .Lch_b32

    /* 0x hex escape hatch */
    cmp     x1, #3
    b.lo    9f
    mov     x12, #0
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

.Lch_b32:
    cmp     x1, #4
    b.ne    9f
    adr     x15, .Lch_b32_tab
    mov     x12, #0
    mov     x9, #0                  // char index 0..3
.Lch_b32_char:
    ldrb    w11, [x0, x9]
    /* Fold lowercase 'a'..'z' to uppercase */
    cmp     w11, #'a'
    b.lo    2f
    cmp     w11, #'z'
    b.hi    2f
    sub     w11, w11, #0x20
2:  mov     x13, #0                 // alphabet index 0..31
.Lch_b32_find:
    ldrb    w14, [x15, x13]
    cmp     w14, w11
    b.eq    .Lch_b32_hit
    add     x13, x13, #1
    cmp     x13, #32
    b.lo    .Lch_b32_find
    b       9f
.Lch_b32_hit:
    mov     x14, #5
    mul     x14, x9, x14
    lsl     x13, x13, x14
    orr     x12, x12, x13
    add     x9, x9, #1
    cmp     x9, #4
    b.lo    .Lch_b32_char
8:  mov     x0, x12
    mov     x1, #0
    ret
9:  mov     x0, #0
    mov     x1, #-1
    ret

.Lch_b32_tab: .ascii "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
.Lch_suse:    .ascii "usage\r\n"
.Lch_serr:    .ascii "err\r\n"

.align 2
__user_chmod_end:

USERPROG chmod
