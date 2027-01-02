/*
 * Position-independent EL0 binary: R/programs/base/cd
 * Validates the target directory via sys_setwdir/sys_getwdir, then sends
 * CTRL_CHDIR back to the shell over ctrl_fd (x0).
 */
.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,     0x06
.equ SYS_WRITE,    0x12
.equ SYS_CLOSE,    0x13
.equ SYS_SETWDIR,  0x22
.equ SYS_GETWDIR,  0x27

.equ FD_PROG_ERR,  5
.equ CTRL_CHDIR,   1
.equ MIN_CTRL_FD,  6
.equ FRAME_SIZE,   0x90   // 8-byte header + 128-byte canonical path

.global __user_cd_start
.global __user_cd_end
__user_cd_start:
    sub     sp, sp, #FRAME_SIZE
    mov     x29, sp
    mov     x19, x0                 // ctrl_fd
    mov     x20, x1                 // args_va
    mov     x21, x2                 // args_len

    cbz     x20, .Lcd_usage
.Lcd_trim:
    cbz     x21, .Lcd_usage
    add     x9, x20, x21
    ldrb    w10, [x9, #-1]
    cmp     w10, #' '
    b.eq    .Lcd_trim_dec
    cmp     w10, #'\t'
    b.ne    .Lcd_validate
.Lcd_trim_dec:
    sub     x21, x21, #1
    b       .Lcd_trim

.Lcd_validate:
    mov     x0, x20
    mov     x1, x21
    mov     x8, #SYS_SETWDIR
    svc     #0
    cmp     x0, #0
    b.lt    .Lcd_err

    add     x0, x29, #8
    mov     x1, #128
    mov     x8, #SYS_GETWDIR
    svc     #0
    cmp     x0, #0
    b.le    .Lcd_err
    cmp     x0, #128
    b.hi    .Lcd_err
    mov     x22, x0                 // canonical path length

    cmp     x19, #MIN_CTRL_FD
    b.lo    .Lcd_no_ctrl

    str     xzr, [x29, #0]
    mov     w9, #CTRL_CHDIR
    strb    w9, [x29, #0]

    mov     x23, #0
    add     x24, x22, #8
.Lcd_wr:
    cmp     x23, x24
    b.hs    .Lcd_done
    mov     x0, x19
    add     x1, x29, x23
    sub     x2, x24, x23
    mov     x8, #SYS_WRITE
    svc     #0
    cmp     x0, #0
    b.le    .Lcd_err_close
    add     x23, x23, x0
    b       .Lcd_wr

.Lcd_done:
    mov     x0, x19
    mov     x8, #SYS_CLOSE
    svc     #0
    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lcd_usage:
    adr     x0, s_usage
    mov     x2, #7
    b       .Lcd_fail
.Lcd_no_ctrl:
    adr     x0, s_no_ctrl
    mov     x2, #9
    b       .Lcd_fail
.Lcd_err_close:
    mov     x0, x19
    mov     x8, #SYS_CLOSE
    svc     #0
.Lcd_err:
    adr     x0, s_err
    mov     x2, #5
.Lcd_fail:
    mov     x1, x0
    mov     x0, #FD_PROG_ERR
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

s_usage:   .ascii "usage\r\n"
s_no_ctrl: .ascii "no ctrl\r\n"
s_err:     .ascii "err\r\n"

.align 2
__user_cd_end:

USERPROG cd
