.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,    0x06
.equ SYS_OPEN,    0x10
.equ SYS_WRITE,   0x12
.equ SYS_CLOSE,   0x13
.equ FD_PROG_ERR, 5
.equ OPEN_WR_NEW, 0x0E   // Open_Write | Open_Create | Open_Trunc

.global __user_write_start
.global __user_write_end
__user_write_start:
    cbz     x1, .Lwr_usage
    cbz     x2, .Lwr_usage
    mov     x19, x1                 // path start
    add     x24, x1, x2             // raw args end

    mov     x9, x19
1:  cmp     x9, x24
    b.hs    2f
    ldrb    w10, [x9]
    cmp     w10, #' '
    b.eq    2f
    cmp     w10, #'\t'
    b.eq    2f
    add     x9, x9, #1
    b       1b
2:  sub     x22, x9, x19            // path_len
    cbz     x22, .Lwr_usage

3:  cmp     x9, x24
    b.hs    4f
    ldrb    w10, [x9]
    cmp     w10, #' '
    b.eq    5f
    cmp     w10, #'\t'
    b.ne    4f
5:  add     x9, x9, #1
    b       3b
4:  mov     x21, x9                 // text start (preserves internal spaces)

    mov     x0, x19
    mov     x1, x22
    mov     x2, #OPEN_WR_NEW
    mov     x8, #SYS_OPEN
    svc     #0
    cmp     x0, #0
    b.lt    .Lwr_err
    mov     x20, x0                 // fd

    sub     x2, x24, x21            // text_len
    cbz     x2, .Lwr_nl
    mov     x0, x20
    mov     x1, x21
    mov     x8, #SYS_WRITE
    svc     #0
    cmp     x0, #0
    b.lt    .Lwr_close_err

.Lwr_nl:
    mov     x0, x20
    adr     x1, .Lwr_lf
    mov     x2, #1
    mov     x8, #SYS_WRITE
    svc     #0
    cmp     x0, #0
    b.lt    .Lwr_close_err

    mov     x0, x20
    mov     x8, #SYS_CLOSE
    svc     #0
    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lwr_close_err:
    mov     x0, x20
    mov     x8, #SYS_CLOSE
    svc     #0
    b       .Lwr_err
.Lwr_usage:
    adr     x1, .Lwr_suse
    mov     x2, #7
    b       .Lwr_fail
.Lwr_err:
    adr     x1, .Lwr_serr
    mov     x2, #5
.Lwr_fail:
    mov     x0, #FD_PROG_ERR
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

.Lwr_lf:   .ascii "\n"
.Lwr_suse: .ascii "usage\r\n"
.Lwr_serr: .ascii "err\r\n"

.align 2
__user_write_end:

USERPROG write
