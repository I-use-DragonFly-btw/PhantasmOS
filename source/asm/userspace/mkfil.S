.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,    0x06
.equ SYS_WRITE,   0x12
.equ SYS_MKFIL,   0x21
.equ FD_PROG_ERR, 5

.global __user_mkfil_start
.global __user_mkfil_end
__user_mkfil_start:
    cbz     x1, .Lmkf_usage
1:  cbz     x2, .Lmkf_usage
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
    mov     x2, #0                  // Default_File_Mode
    mov     x8, #SYS_MKFIL
    svc     #0
    cmp     x0, #0
    b.lt    .Lmkf_err
    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lmkf_usage:
    adr     x1, .Lmkf_suse
    mov     x2, #7
    b       .Lmkf_fail
.Lmkf_err:
    adr     x1, .Lmkf_serr
    mov     x2, #5
.Lmkf_fail:
    mov     x0, #FD_PROG_ERR
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

.Lmkf_suse: .ascii "usage\r\n"
.Lmkf_serr: .ascii "err\r\n"

.align 2
__user_mkfil_end:

USERPROG mkfil
