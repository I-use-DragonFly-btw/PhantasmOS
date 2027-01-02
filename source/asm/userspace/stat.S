.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,     0x06
.equ SYS_WRITE,    0x12
.equ SYS_GETATTRS, 0x24
.equ FD_PROG_OUT,  3
.equ FD_PROG_ERR,  5
.equ FRAME_SIZE,   0x20   // 24-byte Attrs_Record (16-byte aligned)

.global __user_stat_start
.global __user_stat_end
__user_stat_start:
    sub     sp, sp, #FRAME_SIZE
    mov     x29, sp

    cbz     x1, .Lst_usage
1:  cbz     x2, .Lst_usage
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
    mov     x2, x29
    mov     x8, #SYS_GETATTRS
    svc     #0
    cmp     x0, #0
    b.lt    .Lst_err

    ldr     w20, [x29, #0x00]       // Kind
    ldr     w21, [x29, #0x04]       // Mode
    ldr     x22, [x29, #0x08]       // Size
    ldr     w23, [x29, #0x10]       // Owner
    ldr     w24, [x29, #0x14]       // Group

    adr     x0, .Lst_skind
    mov     x2, #5
    bl      .Lst_puts
    adr     x0, .Lst_kunk
    mov     x2, #1
    cmp     w20, #1
    b.ne    .Lst_k2
    adr     x0, .Lst_kdir
    mov     x2, #3
    b       .Lst_kp
.Lst_k2:
    cmp     w20, #2
    b.ne    .Lst_k3
    adr     x0, .Lst_kfile
    mov     x2, #4
    b       .Lst_kp
.Lst_k3:
    cmp     w20, #3
    b.ne    .Lst_kp
    adr     x0, .Lst_kdev
    mov     x2, #3
.Lst_kp:
    bl      .Lst_puts

    adr     x0, .Lst_smode
    mov     x2, #6
    bl      .Lst_puts
    mov     w0, w21
    bl      .Lst_put_b32

    adr     x0, .Lst_ssize
    mov     x2, #6
    bl      .Lst_puts
    mov     x0, x22
    bl      .Lst_put_u64

    adr     x0, .Lst_suid
    mov     x2, #5
    bl      .Lst_puts
    mov     x0, x23
    bl      .Lst_put_u64

    adr     x0, .Lst_sgid
    mov     x2, #5
    bl      .Lst_puts
    mov     x0, x24
    bl      .Lst_put_u64

    adr     x0, .Lst_crlf
    mov     x2, #2
    bl      .Lst_puts

    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lst_usage:
    adr     x1, .Lst_suse
    mov     x2, #7
    b       .Lst_fail
.Lst_err:
    adr     x1, .Lst_serr
    mov     x2, #5
.Lst_fail:
    mov     x0, #FD_PROG_ERR
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

.Lst_puts:
    mov     x1, x0
    mov     x0, #FD_PROG_OUT
    mov     x8, #SYS_WRITE
    svc     #0
    ret

.Lst_put_u64:
    sub     sp, sp, #32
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
    add     sp, sp, #32
    ret

/* w0 = 20-bit mode -> 4 Crockford Base32 chars (owner, group, other users, deamons) */
.Lst_put_b32:
    sub     sp, sp, #16
    mov     w9, w0
    adr     x10, .Lst_b32_tab
    mov     x12, #0
1:  and     w11, w9, #0x1F
    ldrb    w11, [x10, x11]
    strb    w11, [sp, x12]
    lsr     w9, w9, #5
    add     x12, x12, #1
    cmp     x12, #4
    b.lo    1b
    mov     x0, #FD_PROG_OUT
    mov     x1, sp
    mov     x2, #4
    mov     x8, #SYS_WRITE
    svc     #0
    add     sp, sp, #16
    ret

.Lst_b32_tab: .ascii "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
.Lst_skind:   .ascii "kind="
.Lst_smode:   .ascii " mode="
.Lst_ssize:   .ascii " size="
.Lst_suid:    .ascii " uid="
.Lst_sgid:    .ascii " gid="
.Lst_kdir:    .ascii "dir"
.Lst_kfile:   .ascii "file"
.Lst_kdev:    .ascii "dev"
.Lst_kunk:    .ascii "?"
.Lst_crlf:    .ascii "\r\n"
.Lst_suse:    .ascii "usage\r\n"
.Lst_serr:    .ascii "err\r\n"

.align 2
__user_stat_end:

USERPROG stat
