.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,    0x06
.equ SYS_WRITE,   0x12
.equ SYS_UNLINK,  0x25
.equ FD_PROG_ERR, 5

.global __user_rm_start
.global __user_rm_end
__user_rm_start:
    cbz     x1, .Lrm_usage
1:  cbz     x2, .Lrm_usage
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
    mov     x8, #SYS_UNLINK
    svc     #0
    cmp     x0, #0
    b.lt    .Lrm_err
    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lrm_usage:
    adr     x1, .Lrm_suse
    mov     x2, #7
    b       .Lrm_fail
.Lrm_err:
    adr     x1, .Lrm_serr
    mov     x2, #5
.Lrm_fail:
    mov     x0, #FD_PROG_ERR
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

.Lrm_suse: .ascii "usage\r\n"
.Lrm_serr: .ascii "err\r\n"

.align 2
__user_rm_end:

USERPROG rm
