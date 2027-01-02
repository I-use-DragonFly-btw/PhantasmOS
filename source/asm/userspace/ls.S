.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,    0x06
.equ SYS_WRITE,   0x12
.equ SYS_DIRLIST, 0x26
.equ SYS_GETWDIR, 0x27
.equ FD_PROG_OUT, 3
.equ FD_PROG_ERR, 5
.equ DIR_ENT_SZ,  56
.equ DIR_MAX,     64
.equ OFF_WDIR,    0x000   // 128 B
.equ OFF_DIRBUF,  0x080   // 64 * 56 = 3584 B (0xE00), 8-byte aligned
.equ FRAME_SIZE,  0xE80

.global __user_ls_start
.global __user_ls_end
__user_ls_start:
    sub     sp, sp, #FRAME_SIZE
    mov     x29, sp
    mov     x19, x1                 // args_va
    mov     x20, x2                 // args_len

    cbz     x19, .Lls_use_wdir
.Lls_trim:
    cbz     x20, .Lls_use_wdir
    add     x9, x19, x20
    ldrb    w10, [x9, #-1]
    cmp     w10, #' '
    b.eq    .Lls_trim_dec
    cmp     w10, #'\t'
    b.ne    .Lls_check_roots
.Lls_trim_dec:
    sub     x20, x20, #1
    b       .Lls_trim

.Lls_use_wdir:
    add     x0, x29, #OFF_WDIR
    mov     x1, #128
    mov     x8, #SYS_GETWDIR
    svc     #0
    cmp     x0, #0
    b.le    .Lls_err
    mov     x1, x0
    add     x0, x29, #OFF_WDIR
    b       .Lls_call

.Lls_check_roots:
    cmp     x20, #5
    b.ne    .Lls_user_path
    adr     x10, .Lls_roots
    mov     x9, #0
1:  ldrb    w11, [x19, x9]
    ldrb    w12, [x10, x9]
    cmp     w11, w12
    b.ne    .Lls_user_path
    add     x9, x9, #1
    cmp     x9, #5
    b.lo    1b
    mov     x0, #0                  // (0, 0) lists top-level roots
    mov     x1, #0
    b       .Lls_call

.Lls_user_path:
    mov     x0, x19
    mov     x1, x20
.Lls_call:
    add     x2, x29, #OFF_DIRBUF
    mov     x3, #DIR_MAX
    mov     x8, #SYS_DIRLIST
    svc     #0
    cmp     x0, #0
    b.lt    .Lls_err

    mov     x20, x0                 // count
    mov     x21, #0                 // i
    add     x22, x29, #OFF_DIRBUF
.Lls_loop:
    cmp     x21, x20
    b.hs    .Lls_done
    ldr     w23, [x22, #0x00]       // Kind
    ldr     w24, [x22, #0x04]       // Mode

    mov     w0, #'?'
    cmp     w23, #1
    b.ne    .Lls_k2
    mov     w0, #'d'
    b       .Lls_kp
.Lls_k2:
    cmp     w23, #2
    b.ne    .Lls_k3
    mov     w0, #'f'
    b       .Lls_kp
.Lls_k3:
    cmp     w23, #3
    b.ne    .Lls_kp
    mov     w0, #'c'
.Lls_kp:
    bl      .Lls_putc
    mov     w0, #' '
    bl      .Lls_putc

    mov     w0, w24
    bl      .Lls_put_b32

    mov     w0, #' '
    bl      .Lls_putc
    ldr     x0, [x22, #0x08]        // Size
    bl      .Lls_put_u64
    mov     w0, #' '
    bl      .Lls_putc

    mov     x0, #FD_PROG_OUT
    add     x1, x22, #0x18          // Name
    ldr     w2, [x22, #0x10]        // Name_Len
    mov     x8, #SYS_WRITE
    svc     #0

    cmp     w23, #1
    b.ne    .Lls_nl
    mov     w0, #'/'
    bl      .Lls_putc
.Lls_nl:
    mov     x0, #FD_PROG_OUT
    adr     x1, .Lls_crlf
    mov     x2, #2
    mov     x8, #SYS_WRITE
    svc     #0

    add     x22, x22, #DIR_ENT_SZ
    add     x21, x21, #1
    b       .Lls_loop

.Lls_done:
    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lls_err:
    mov     x0, #FD_PROG_ERR
    adr     x1, .Lls_serr
    mov     x2, #5
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

.Lls_putc:
    sub     sp, sp, #16
    strb    w0, [sp]
    mov     x0, #FD_PROG_OUT
    mov     x1, sp
    mov     x2, #1
    mov     x8, #SYS_WRITE
    svc     #0
    add     sp, sp, #16
    ret

.Lls_put_u64:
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

.Lls_put_b32:
    sub     sp, sp, #16
    mov     w9, w0
    adr     x10, .Lls_b32_tab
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

.Lls_b32_tab: .ascii "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
.Lls_roots:   .ascii "roots"
.Lls_crlf:    .ascii "\r\n"
.Lls_serr:    .ascii "err\r\n"

.align 2
__user_ls_end:

USERPROG ls
