.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,    0x06
.equ SYS_OPEN,    0x10
.equ SYS_READ,    0x11
.equ SYS_WRITE,   0x12
.equ SYS_CLOSE,   0x13
.equ FD_PROG_OUT, 3
.equ FD_PROG_ERR, 5
.equ OPEN_READ,   0x01
.equ BUF_SIZE,    256

.global __user_cat_start
.global __user_cat_end
__user_cat_start:
    sub     sp, sp, #BUF_SIZE
    mov     x29, sp

    cbz     x1, .Lcat_usage
1:  cbz     x2, .Lcat_usage
    add     x9, x1, x2
    ldrb    w10, [x9, #-1]
    cmp     w10, #' '
    b.eq    2f
    cmp     w10, #'\t'
    b.ne    3f
2:  sub     x2, x2, #1
    b       1b
3:  mov     x0, x1
    mov     x1, x2
    mov     x2, #OPEN_READ
    mov     x8, #SYS_OPEN
    svc     #0
    cmp     x0, #0
    b.lt    .Lcat_err
    mov     x20, x0                 // fd

.Lcat_loop:
    mov     x0, x20
    mov     x1, x29
    mov     x2, #BUF_SIZE
    mov     x8, #SYS_READ
    svc     #0
    cmp     x0, #0
    b.eq    .Lcat_done
    b.lt    .Lcat_close_err
    mov     x2, x0
    mov     x1, x29
    mov     x0, #FD_PROG_OUT
    mov     x8, #SYS_WRITE
    svc     #0
    b       .Lcat_loop

.Lcat_done:
    mov     x0, x20
    mov     x8, #SYS_CLOSE
    svc     #0
    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lcat_close_err:
    mov     x0, x20
    mov     x8, #SYS_CLOSE
    svc     #0
    b       .Lcat_err
.Lcat_usage:
    adr     x1, .Lcat_suse
    mov     x2, #7
    b       .Lcat_fail
.Lcat_err:
    adr     x1, .Lcat_serr
    mov     x2, #5
.Lcat_fail:
    mov     x0, #FD_PROG_ERR
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

.Lcat_suse: .ascii "usage\r\n"
.Lcat_serr: .ascii "err\r\n"

.align 2
__user_cat_end:

USERPROG cat
