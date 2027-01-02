.include "userprog.inc"
.section .text, "ax"
.align 2

.equ SYS_EXIT,    0x06
.equ SYS_WRITE,   0x12
.equ SYS_DIRLIST, 0x26
.equ FD_PROG_OUT, 3
.equ FD_PROG_ERR, 5
.equ DIR_ENT_SZ,  56
.equ DIR_MAX,     64
.equ FRAME_SIZE,  0xE00   // 64 * 56 = 3584 B (16-byte aligned)

.global __user_help_start
.global __user_help_end
__user_help_start:
    sub     sp, sp, #FRAME_SIZE
    mov     x29, sp

    adr     x0, .Lh_base
    mov     x1, #16
    mov     x2, x29
    mov     x3, #DIR_MAX
    mov     x8, #SYS_DIRLIST
    svc     #0
    cmp     x0, #0
    b.lt    .Lh_err

    mov     x20, x0                 // entry count
    mov     x21, #0                 // index
    mov     x22, x29                // current Dir_Entry
    mov     x23, #0                 // printed_any flag
.Lh_loop:
    cmp     x21, x20
    b.hs    .Lh_done
    ldr     w9, [x22, #0x00]        // Kind
    cmp     w9, #2                  // Node_File
    b.ne    .Lh_next
    ldr     w9, [x22, #0x04]        // Mode
    tst     w9, #4                  // Owner Perm_X
    b.eq    .Lh_next
    cbz     x23, .Lh_name
    mov     x0, #FD_PROG_OUT
    adr     x1, .Lh_sp
    mov     x2, #1
    mov     x8, #SYS_WRITE
    svc     #0
.Lh_name:
    mov     x23, #1
    mov     x0, #FD_PROG_OUT
    add     x1, x22, #0x18          // Name
    ldr     w2, [x22, #0x10]        // Name_Len
    mov     x8, #SYS_WRITE
    svc     #0
.Lh_next:
    add     x22, x22, #DIR_ENT_SZ
    add     x21, x21, #1
    b       .Lh_loop

.Lh_done:
    mov     x0, #FD_PROG_OUT
    adr     x1, .Lh_crlf
    mov     x2, #2
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #0
    mov     x8, #SYS_EXIT
    svc     #0

.Lh_err:
    mov     x0, #FD_PROG_ERR
    adr     x1, .Lh_serr
    mov     x2, #5
    mov     x8, #SYS_WRITE
    svc     #0
    mov     x0, #1
    mov     x8, #SYS_EXIT
    svc     #0

.Lh_base: .ascii "R/programs/base/"
.Lh_sp:   .ascii " "
.Lh_crlf: .ascii "\r\n"
.Lh_serr: .ascii "err\r\n"

.align 2
__user_help_end:

USERPROG help
