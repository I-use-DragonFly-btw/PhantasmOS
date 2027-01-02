/*
 * Position-independent EL0 binary: R/programs/base/echo
 * Startup contract: x0 = ctrl_fd (ignored), x1 = args_va, x2 = args_len.
 */
.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,    0x06
.equ SYS_WRITE,   0x12
.equ FD_PROG_OUT, 3

.global __user_echo_start
.global __user_echo_end
__user_echo_start:
    cbz     x2, .Lecho_nl
    cbz     x1, .Lecho_nl
    mov     x0, #FD_PROG_OUT
    mov     x8, #SYS_WRITE
    svc     #0

.Lecho_nl:
    mov     x0, #FD_PROG_OUT
    adr     x1, s_crlf
    mov     x2, #2
    mov     x8, #SYS_WRITE
    svc     #0

    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

s_crlf:
    .ascii "\r\n"

.align 2
__user_echo_end:

USERPROG echo
