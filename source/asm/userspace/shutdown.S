.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,     0x06
.equ SYS_WRITE,    0x12
.equ SYS_SHUTDOWN, 0x40
.equ FD_PROG_OUT,  3
.equ FD_PROG_ERR,  5

.global __user_shutdown_start
.global __user_shutdown_end
__user_shutdown_start:
    mov     x0, #FD_PROG_OUT
    adr     x1, .Lsd_msg
    mov     x2, #18
    mov     x8, #SYS_WRITE
    svc     #0

    mov     x0, #0
    mov     x8, #SYS_SHUTDOWN
    svc     #0

    /* Only reached if sys_shutdown fails or returns */
    mov     x0, #FD_PROG_ERR
    adr     x1, .Lsd_err
    mov     x2, #5
    mov     x8, #SYS_WRITE
    svc     #0

    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

.Lsd_msg: .ascii "shutting down...\r\n"
.Lsd_err: .ascii "err\r\n"

.align 2
__user_shutdown_end:

USERPROG shutdown
