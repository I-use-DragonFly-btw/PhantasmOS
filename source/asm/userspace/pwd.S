.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,    0x06
.equ SYS_WRITE,   0x12
.equ SYS_GETWDIR, 0x27
.equ FD_PROG_OUT, 3
.equ FD_PROG_ERR, 5
.equ FRAME_SIZE,  0x80    // 128 B (Max_Path_Len)

.global __user_pwd_start
.global __user_pwd_end
__user_pwd_start:
    sub     sp, sp, #FRAME_SIZE
    mov     x0, sp
    mov     x1, #128
    mov     x8, #SYS_GETWDIR
    svc     #0
    cmp     x0, #0
    b.le    .Lpwd_err

    mov     x2, x0
    mov     x1, sp
    mov     x0, #FD_PROG_OUT
    mov     x8, #SYS_WRITE
    svc     #0

    mov     x0, #FD_PROG_OUT
    adr     x1, .Lpwd_crlf
    mov     x2, #2
    mov     x8, #SYS_WRITE
    svc     #0

    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lpwd_err:
    mov     x0, #FD_PROG_ERR
    adr     x1, .Lpwd_serr
    mov     x2, #5
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

.Lpwd_crlf: .ascii "\r\n"
.Lpwd_serr: .ascii "err\r\n"

.align 2
__user_pwd_end:

USERPROG pwd
