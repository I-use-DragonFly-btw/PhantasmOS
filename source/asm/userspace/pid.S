.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,    0x06
.equ SYS_GETPID,  0x08
.equ SYS_WRITE,   0x12
.equ FD_PROG_OUT, 3

.global __user_pid_start
.global __user_pid_end
__user_pid_start:
    sub     sp, sp, #32
    mov     x8, #SYS_GETPID
    svc     #0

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

    mov     x0, #FD_PROG_OUT
    adr     x1, .Lpid_crlf
    mov     x2, #2
    mov     x8, #SYS_WRITE
    svc     #0

    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lpid_crlf: .ascii "\r\n"

.align 2
__user_pid_end:

USERPROG pid
