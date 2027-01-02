/*
 * Position-independent, stack-only EL0 shell dispatcher.
 * Zero built-ins: every command runs from R/programs/base/<cmd>
 * (or directly if <cmd> contains '/').
 *
 * Passes a simplex control pipe write_fd in x0 (sys_exec arg).
 * Commands that need to update shell state send an 8-byte-header packet:
 *   byte 0 = 1 (CTRL_CHDIR): bytes 8..end = canonical path (trailing '/')
 *   byte 0 = 2 (CTRL_EXIT):  bytes 8..15  = uint64 exit code
 */
.include "userprog.inc"
.section .text, "ax"
.align 2

.macro SYSCALL num
    mov     x8, #\num
    svc     #0
.endm

.equ SYS_FORK,       0x00
.equ SYS_EXEC,       0x01
.equ SYS_EXIT,       0x06
.equ SYS_WAIT,       0x0F
.equ SYS_READ,       0x11
.equ SYS_WRITE,      0x12
.equ SYS_CLOSE,      0x13
.equ SYS_SETWDIR,    0x22
.equ SYS_GETWDIR,    0x27
.equ SYS_SPXPIPE,    0x32

.equ FD_PROG_IN,     2
.equ FD_PROG_OUT,    3
.equ FD_PROG_ERR,    5

.equ CTRL_CHDIR,     1
.equ CTRL_EXIT,      2
.equ CTRL_MAX_LEN,   136    // 8-byte header + 128-byte Max_Path_Len

.equ OFF_LINE,       0x000  // 256 B: input line buffer
.equ OFF_WDIR,       0x100  // 128 B: sys_getwdir buffer
.equ OFF_PATH,       0x180  // 128 B: R/programs/base/<cmd> buffer
.equ OFF_STAT,       0x200  // 16 B:  sys_wait status
.equ OFF_PIPE,       0x210  // 16 B:  [read_fd, write_fd]
.equ OFF_CTRL,       0x220  // 144 B: control packet buffer (8-byte aligned)
.equ FRAME_SIZE,     0x2B0

.global __user_shell_start
.global __user_shell_end
__user_shell_start:
    sub     sp, sp, #FRAME_SIZE
    mov     x29, sp

    adr     x0, s_banner
    mov     x1, #FD_PROG_OUT
    bl      puts_fd_z

shell_loop:
    add     x0, x29, #OFF_WDIR
    mov     x1, #128
    SYSCALL SYS_GETWDIR
    cmp     x0, #0
    b.le    prompt_fb
    mov     x2, x0
    add     x1, x29, #OFF_WDIR
    mov     x0, #FD_PROG_OUT
    SYSCALL SYS_WRITE
    b       prompt_gt
prompt_fb:
    mov     w0, #'?'
    mov     x1, #FD_PROG_OUT
    bl      putc_fd
prompt_gt:
    adr     x0, s_prompt
    mov     x1, #FD_PROG_OUT
    bl      puts_fd_z

    mov     x0, #FD_PROG_IN
    add     x1, x29, #OFF_LINE
    mov     x2, #255
    SYSCALL SYS_READ
    cmp     x0, #0
    b.eq    shell_eof
    b.lt    shell_loop
    mov     x23, x0

    add     x19, x29, #OFF_LINE     // cmd start
    add     x24, x19, x23           // raw line end
trim_end:
    cmp     x24, x19
    b.ls    shell_loop
    ldrb    w9, [x24, #-1]
    cmp     w9, #'\n'
    b.eq    trim_end_dec
    cmp     w9, #'\r'
    b.ne    skip_lead
trim_end_dec:
    sub     x24, x24, #1
    b       trim_end

skip_lead:
    cmp     x19, x24
    b.hs    shell_loop
    ldrb    w9, [x19]
    cmp     w9, #' '
    b.eq    skip_lead_inc
    cmp     w9, #'\t'
    b.ne    find_cmd_end
skip_lead_inc:
    add     x19, x19, #1
    b       skip_lead

find_cmd_end:
    mov     x9, x19
1:  cmp     x9, x24
    b.hs    2f
    ldrb    w10, [x9]
    cmp     w10, #' '
    b.eq    2f
    cmp     w10, #'\t'
    b.eq    2f
    add     x9, x9, #1
    b       1b
2:  sub     x20, x9, x19            // x20 = cmd_len
3:  cmp     x9, x24
    b.hs    4f
    ldrb    w10, [x9]
    cmp     w10, #' '
    b.eq    5f
    cmp     w10, #'\t'
    b.ne    4f
5:  add     x9, x9, #1
    b       3b
4:  mov     x21, x9                 // x21 = args_va
    sub     x22, x24, x9            // x22 = args_len
    cbnz    x22, resolve_path
    mov     x21, #0                 // args_va must be 0 when args_len == 0

resolve_path:
    mov     x9, #0
1:  cmp     x9, x20
    b.hs    build_base_path
    ldrb    w10, [x19, x9]
    cmp     w10, #'/'
    b.eq    use_direct_path
    add     x9, x9, #1
    b       1b

use_direct_path:
    mov     x25, x19
    mov     x26, x20
    b       do_fork_exec

build_base_path:
    add     x9, x20, #16
    cmp     x9, #128
    b.hi    do_err
    add     x25, x29, #OFF_PATH
    adr     x10, s_base_dir
    mov     x11, #0
2:  cmp     x11, #16
    b.hs    3f
    ldrb    w12, [x10, x11]
    strb    w12, [x25, x11]
    add     x11, x11, #1
    b       2b
3:  mov     x11, #0
4:  cmp     x11, x20
    b.hs    5f
    ldrb    w12, [x19, x11]
    add     x13, x11, #16
    strb    w12, [x25, x13]
    add     x11, x11, #1
    b       4b
5:  add     x26, x20, #16

do_fork_exec:
    add     x0, x29, #OFF_PIPE
    SYSCALL SYS_SPXPIPE
    cmp     x0, #0
    b.lt    do_err

    SYSCALL SYS_FORK
    cmp     x0, #0
    b.lt    fork_fail
    cbnz    x0, exec_parent

    /* Child: close read_fd, pass write_fd as sys_exec arg (delivered in x0) */
    ldr     x0, [x29, #(OFF_PIPE + 0)]
    SYSCALL SYS_CLOSE
    mov     x0, x25                 // path_va
    mov     x1, x26                 // path_len
    mov     x2, #0                  // entry_off
    ldr     x3, [x29, #(OFF_PIPE + 8)] // ctrl_fd (write end)
    mov     x4, x21                 // args_va
    mov     x5, x22                 // args_len
    SYSCALL SYS_EXEC
    ldr     x0, [x29, #(OFF_PIPE + 8)]
    SYSCALL SYS_CLOSE
    adr     x0, s_not_found
    mov     x1, #FD_PROG_ERR
    bl      puts_fd_z
    mov     x0, #127
    SYSCALL SYS_EXIT

fork_fail:
    ldr     x0, [x29, #(OFF_PIPE + 0)]
    SYSCALL SYS_CLOSE
    ldr     x0, [x29, #(OFF_PIPE + 8)]
    SYSCALL SYS_CLOSE
    b       do_err

exec_parent:
    mov     x27, x0                 // child PID
    ldr     x0, [x29, #(OFF_PIPE + 8)]
    SYSCALL SYS_CLOSE

    mov     x0, x27
    add     x1, x29, #OFF_STAT
    mov     x2, #0
    SYSCALL SYS_WAIT
    cmp     x0, #0
    b.lt    wait_fail

    /* Drain optional control packet from read_fd until EOF */
    ldr     x20, [x29, #(OFF_PIPE + 0)]
    add     x21, x29, #OFF_CTRL
    mov     x22, #0
ctrl_read_loop:
    mov     x9, #CTRL_MAX_LEN
    sub     x2, x9, x22
    cbz     x2, ctrl_read_done
    mov     x0, x20
    add     x1, x21, x22
    SYSCALL SYS_READ
    cmp     x0, #0
    b.le    ctrl_read_done
    add     x22, x22, x0
    b       ctrl_read_loop
ctrl_read_done:
    mov     x0, x20
    SYSCALL SYS_CLOSE

    cbz     x22, check_status
    cmp     x22, #8
    b.lo    do_err
    ldrb    w9, [x21, #0]
    cmp     w9, #CTRL_CHDIR
    b.eq    ctrl_chdir
    cmp     w9, #CTRL_EXIT
    b.eq    ctrl_exit
    b       do_err

ctrl_chdir:
    cmp     x22, #8
    b.ls    do_err
    add     x0, x21, #8
    sub     x1, x22, #8
    SYSCALL SYS_SETWDIR
    cmp     x0, #0
    b.lt    do_err
    b       check_status

ctrl_exit:
    cmp     x22, #16
    b.ne    do_err
    ldr     x0, [x21, #8]
    SYSCALL SYS_EXIT

wait_fail:
    ldr     x0, [x29, #(OFF_PIPE + 0)]
    SYSCALL SYS_CLOSE
    b       do_err

check_status:
    ldr     x20, [x29, #OFF_STAT]
    cbz     x20, shell_loop
    adr     x0, s_exit_eq
    mov     x1, #FD_PROG_ERR
    bl      puts_fd_z
    tbz     x20, #63, 1f
    mov     w0, #'-'
    mov     x1, #FD_PROG_ERR
    bl      putc_fd
    neg     x20, x20
1:  mov     x0, x20
    mov     x1, #FD_PROG_ERR
    bl      put_u64_fd
    adr     x0, s_crlf
    mov     x1, #FD_PROG_ERR
    bl      puts_fd_z
    b       shell_loop

shell_eof:
    adr     x0, s_crlf
    mov     x1, #FD_PROG_OUT
    bl      puts_fd_z
    mov     x0, #0
    SYSCALL SYS_EXIT

do_err:
    adr     x0, s_err
    mov     x1, #FD_PROG_ERR
    bl      puts_fd_z
    b       shell_loop

/* ---- Helpers (preserve x19..x29) ---- */

puts_fd_z:
    mov     x2, #0
1:  ldrb    w9, [x0, x2]
    cbz     w9, 2f
    add     x2, x2, #1
    b       1b
2:  cbz     x2, 3f
    mov     x9, x0
    mov     x0, x1
    mov     x1, x9
    SYSCALL SYS_WRITE
3:  ret

putc_fd:
    sub     sp, sp, #16
    strb    w0, [sp]
    mov     x0, x1
    mov     x1, sp
    mov     x2, #1
    SYSCALL SYS_WRITE
    add     sp, sp, #16
    ret

put_u64_fd:
    sub     sp, sp, #32
    mov     x14, x1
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
    add     x2, sp, #32
    sub     x2, x2, x13
    mov     x1, x13
    mov     x0, x14
    SYSCALL SYS_WRITE
    add     sp, sp, #32
    ret

s_banner:    .asciz "shell ready\r\n"
s_prompt:    .asciz "> "
s_crlf:      .asciz "\r\n"
s_err:       .asciz "err\r\n"
s_not_found: .asciz "not found\r\n"
s_exit_eq:   .asciz "exit="
s_base_dir:  .asciz "R/programs/base/"

.align 2
__user_shell_end:

USERPROG shell
