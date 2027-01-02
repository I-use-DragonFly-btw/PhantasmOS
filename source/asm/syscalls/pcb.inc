.equ PCB_PID,         0x000
.equ PCB_PPID,        0x008
.equ PCB_STATE,       0x010
.equ PCB_EXIT_CODE,   0x018
.equ PCB_TTBR0_PA,    0x020
.equ PCB_KSTACK_TOP,  0x028
.equ PCB_USTACK_BASE, 0x030
.equ PCB_USTACK_TOP,  0x038
.equ PCB_USER_BRK,    0x040
.equ PCB_TRAP_FRAME,  0x050
.equ PCB_SIG_PENDING, 0x060
.equ PCB_SIG_MASK,    0x068
.equ PCB_FDS,         0x170

.equ PROC_UNUSED,     0
.equ PROC_RUNNABLE,   1
.equ PROC_RUNNING,    2
.equ PROC_BLOCKED,    3
.equ PROC_ZOMBIE,     4

.equ PCB_BRK_BASE,    0x2F0
.equ PCB_BRK_MAPPED,  0x2F8

.equ PCB_MAX_FDS,     16
.equ FD_ENTRY_SIZE,   24
.equ FD_KIND,         0x00

.equ FD_NONE,         0
.equ FD_DEV_IN,       1
.equ FD_DEV_OUT,      2
.equ FD_PROG_IN,      3
.equ FD_PROG_OUT,     4
.equ FD_DEV_ERR,      5
.equ FD_PROG_ERR,     6
.equ FD_VFS,          7
.equ FD_PIPE_R,       8
.equ FD_PIPE_W,       9
.equ FD_PIPE_DPX,     10
.equ FD_PIPE_LPB,     11

.equ PCB_WDIR_ID,     0x418
