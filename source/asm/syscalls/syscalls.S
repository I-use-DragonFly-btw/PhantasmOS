.include "pcb.inc"
.section .text, "ax"
.align 2

/* void enter_el0(uint64_t entry, uint64_t user_sp, uint64_t arg) */
.global enter_el0
.type enter_el0, %function
enter_el0:
    msr     sp_el0,   x1            // User stack pointer
    msr     elr_el1,  x0            // User entry PC
    mov     x3,       #0x0          // SPSR_EL1: EL0t, DAIF unmasked
    msr     spsr_el1, x3
    mov     x0,       x2            // First argument to user entry
    eret
.size enter_el0, .-enter_el0

/*
 * 0x00: sys_fork()
 * Returns child PID in parent, 0 in child, -1 on error.
 */
.global sys_fork
.type sys_fork, %function
sys_fork:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x0, x10
    b       sys_fork_impl
1:
    mov     x0, #-1
    ret
.size sys_fork, .-sys_fork

/*
 * 0x01: sys_exec(path_va, path_len, entry_off, arg, args_va, args_len)
 * Returns arg in x0 on success (child gets args_va in x1, args_len in x2),
 * or -1 on error (caller address space unchanged).
 */
.global sys_exec
.type sys_exec, %function
sys_exec:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x6, x5                  // args_len
    mov     x5, x4                  // args_va
    mov     x4, x3                  // arg
    mov     x3, x2                  // entry_off
    mov     x2, x1                  // path_len
    mov     x1, x0                  // path_va
    mov     x0, x10                 // proc_addr
    b       sys_exec_impl
1:
    mov     x0, #-1
    ret
.size sys_exec, .-sys_exec

/*
 * 0x0A: sys_sig(target_pid, sig_num)
 * Returns 0 on success, -1 on invalid PID or signal number.
 */
.global sys_sig
.type sys_sig, %function
sys_sig:
    b       sys_sig_impl
.size sys_sig, .-sys_sig

/* 0x0C: sys_sigreg(sig_num, handler) */
.global sys_sigreg
.type sys_sigreg, %function
sys_sigreg:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x2, x1                  // handler
    mov     x1, x0                  // sig_num
    mov     x0, x10                 // proc_addr
    b       sys_sigreg_impl
1:
    mov     x0, #-1
    ret
.size sys_sigreg, .-sys_sigreg

/* 0x0D: sys_sigret() */
.global sys_sigret
.type sys_sigret, %function
sys_sigret:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x0, x10
    b       sys_sigret_impl
1:
    mov     x0, #-1
    ret
.size sys_sigret, .-sys_sigret

/* 0x0E: sys_sigqueue(target_pid, sig_num, value) */
.global sys_sigqueue
.type sys_sigqueue, %function
sys_sigqueue:
    b       sys_sigqueue_impl
.size sys_sigqueue, .-sys_sigqueue

/*
 * 0x0F: sys_wait(target_pid, status_ptr, options)
 *   x0 = target_pid (0 = any child)
 *   x1 = pointer to int64_t exit status (0 = ignore)
 *   x2 = options (bit 0 = Wait_NoHang)
 * Returns reaped child PID, 0 if NoHang and none zombie yet, or -1 on error.
 */
.global sys_wait
.type sys_wait, %function
sys_wait:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x3, x2                  // options
    mov     x2, x1                  // status_ptr
    mov     x1, x0                  // target_pid
    mov     x0, x10                 // proc_addr
    b       sys_wait_impl
1:
    mov     x0, #-1
    ret
.size sys_wait, .-sys_wait

/*
 * 0x08: sys_getpid()
 * Returns current process PID in x0, or 0 if no PCB is attached.
 */
.global sys_getpid
.type sys_getpid, %function
sys_getpid:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF           // x9 = CPU index (Aff0)
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]  // x10 = current_pcbs[cpu]
    cbz     x10, 1f
    ldr     x0, [x10, #PCB_PID]
    ret
1:
    mov     x0, #0
    ret
.size sys_getpid, .-sys_getpid

/*
 * 0x06: sys_exit(status)
 *   x0 = exit code
 */
.global sys_exit
.type sys_exit, %function
sys_exit:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    mov     x1, x0                  // exit_code
    mov     x0, x10                 // proc_addr (may be NULL)
    b       sys_exit_impl
.size sys_exit, .-sys_exit

/*
 * 0x11: sys_read(fd, buf, count)
 *   x0 = fd, x1 = user buffer VA, x2 = byte count
 * Returns bytes read, 0 on EOF, or -1 on error.
 */
.global sys_read
.type sys_read, %function
sys_read:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x3, x2                  // count
    mov     x2, x1                  // buf_va
    mov     x1, x0                  // fd
    mov     x0, x10                 // proc_addr
    b       sys_read_impl
1:
    mov     x0, #-1
    ret
.size sys_read, .-sys_read

/*
 * 0x12: sys_write(fd, buf, count)
 *   x0 = fd, x1 = user buffer VA, x2 = byte count
 * Returns bytes written, or -1 on error / broken pipe.
 */
.global sys_write
.type sys_write, %function
sys_write:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x3, x2                  // count
    mov     x2, x1                  // buf_va
    mov     x1, x0                  // fd
    mov     x0, x10                 // proc_addr
    b       sys_write_impl
1:
    mov     x0, #-1
    ret
.size sys_write, .-sys_write

/*
 * 0x13: sys_close(fd)
 * Returns 0 on success, -1 on invalid or already-closed FD.
 */
.global sys_close
.type sys_close, %function
sys_close:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x1, x0                  // fd
    mov     x0, x10                 // proc_addr
    b       sys_close_impl
1:
    mov     x0, #-1
    ret
.size sys_close, .-sys_close

/*
 * 0x15: sys_dup(old_fd)
 * Returns new FD in x0, or -1 on error.
 */
.global sys_dup
.type sys_dup, %function
sys_dup:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x1, x0                  // old_fd
    mov     x0, x10                 // proc_addr
    b       sys_dup_impl
1:
    mov     x0, #-1
    ret
.size sys_dup, .-sys_dup

/*
 * 0x16: sys_dedup(keep_fd)
 * Collapses other FD slots referencing the same descriptor; returns count or -1.
 */
.global sys_dedup
.type sys_dedup, %function
sys_dedup:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x1, x0                  // keep_fd
    mov     x0, x10                 // proc_addr
    b       sys_dedup_impl
1:
    mov     x0, #-1
    ret
.size sys_dedup, .-sys_dedup

/*
 * 0x30: sys_setheap(new_end)
 *   x0 = requested new user heap end (0 = query current end)
 */
.global sys_setheap
.type sys_setheap, %function
sys_setheap:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x1, x0
    mov     x0, x10
    b       sys_setheap_impl
1:
    mov     x0, #0
    ret
.size sys_setheap, .-sys_setheap

/*
 * 0x32: sys_spxpipe(fds_ptr)
 * Writes [read_fd, write_fd] (2 x uint64_t) to fds_ptr; returns 0 or -1.
 */
.global sys_spxpipe
.type sys_spxpipe, %function
sys_spxpipe:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x1, x0                  // fds_ptr
    mov     x0, x10                 // proc_addr
    b       sys_spxpipe_impl
1:
    mov     x0, #-1
    ret
.size sys_spxpipe, .-sys_spxpipe

/*
 * 0x33: sys_dpxpipe(fds_ptr)
 * Writes [fd_a, fd_b] (2 x uint64_t) to fds_ptr; returns 0 or -1.
 */
.global sys_dpxpipe
.type sys_dpxpipe, %function
sys_dpxpipe:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x1, x0                  // fds_ptr
    mov     x0, x10                 // proc_addr
    b       sys_dpxpipe_impl
1:
    mov     x0, #-1
    ret
.size sys_dpxpipe, .-sys_dpxpipe

/*
 * 0x34: sys_lpbpipe()
 * Returns single loopback FD in x0, or -1 on error.
 */
.global sys_lpbpipe
.type sys_lpbpipe, %function
sys_lpbpipe:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x0, x10                 // proc_addr
    b       sys_lpbpipe_impl
1:
    mov     x0, #-1
    ret
.size sys_lpbpipe, .-sys_lpbpipe

.global sys_open
.type sys_open, %function
sys_open:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     x0, x10
    b       sys_open_impl
1:  mov     x0, #-1
    ret
.size sys_open, .-sys_open

.global sys_lseek
.type sys_lseek, %function
sys_lseek:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     x0, x10
    b       sys_lseek_impl
1:  mov     x0, #-1
    ret
.size sys_lseek, .-sys_lseek

.global sys_mkdir
.type sys_mkdir, %function
sys_mkdir:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     x0, x10
    b       sys_mkdir_impl
1:  mov     x0, #-1
    ret
.size sys_mkdir, .-sys_mkdir

.global sys_mkfil
.type sys_mkfil, %function
sys_mkfil:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     x0, x10
    b       sys_mkfil_impl
1:  mov     x0, #-1
    ret
.size sys_mkfil, .-sys_mkfil

.global sys_setwdir
.type sys_setwdir, %function
sys_setwdir:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x2, x1
    mov     x1, x0
    mov     x0, x10
    b       sys_setwdir_impl
1:  mov     x0, #-1
    ret
.size sys_setwdir, .-sys_setwdir

.global sys_chattrs
.type sys_chattrs, %function
sys_chattrs:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     x0, x10
    b       sys_chattrs_impl
1:  mov     x0, #-1
    ret
.size sys_chattrs, .-sys_chattrs

.global sys_getattrs
.type sys_getattrs, %function
sys_getattrs:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    mov     x0, x10
    b       sys_getattrs_impl
1:  mov     x0, #-1
    ret
.size sys_getattrs, .-sys_getattrs

.global sys_unlink
.type sys_unlink, %function
sys_unlink:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x2, x1
    mov     x1, x0
    mov     x0, x10
    b       sys_unlink_impl
1:  mov     x0, #-1
    ret
.size sys_unlink, .-sys_unlink

/*
 * 0x26: sys_dirlist(path_va, path_len, buf_va, max_entries)
 * (0, 0) lists top-level roots; max_entries = 0 returns total child count.
 */
.global sys_dirlist
.type sys_dirlist, %function
sys_dirlist:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x4, x3                  // max_entries
    mov     x3, x2                  // buf_va
    mov     x2, x1                  // path_len
    mov     x1, x0                  // path_va
    mov     x0, x10                 // proc_addr
    b       sys_dirlist_impl
1:  mov     x0, #-1
    ret
.size sys_dirlist, .-sys_dirlist

/*
 * 0x27: sys_getwdir(buf_va, buf_len)
 * Writes canonical WDir path (trailing '/', no leading '/'); returns length or -1.
 */
.global sys_getwdir
.type sys_getwdir, %function
sys_getwdir:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x2, x1                  // buf_len
    mov     x1, x0                  // buf_va
    mov     x0, x10                 // proc_addr
    b       sys_getwdir_impl
1:  mov     x0, #-1
    ret
.size sys_getwdir, .-sys_getwdir

/*
 * 0x28: sys_regfs(path_va, path_len, fs_kind, mode, flags)
 * Registers VFS/PFS/RAM/custom FS root or mount; returns Node_Id or -1.
 */
.global sys_regfs
.type sys_regfs, %function
sys_regfs:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x5, x4                  // flags
    mov     x4, x3                  // mode
    mov     x3, x2                  // fs_kind
    mov     x2, x1                  // path_len
    mov     x1, x0                  // path_va
    mov     x0, x10                 // proc_addr
    b       sys_regfs_impl
1:  mov     x0, #-1
    ret
.size sys_regfs, .-sys_regfs

/*
 * 0x40: sys_shutdown()
 * Powers off the machine via PSCI_SYSTEM_OFF.
 * Returns -1 only if shutdown fails or no PCB is attached.
 */
.global sys_shutdown
.type sys_shutdown, %function
sys_shutdown:
    mrs     x9, mpidr_el1
    and     x9, x9, #0xFF
    ldr     x10, =current_pcbs
    ldr     x10, [x10, x9, lsl #3]
    cbz     x10, 1f
    mov     x0, x10                 // proc_addr
    b       sys_shutdown_impl
1:  mov     x0, #-1
    ret
.size sys_shutdown, .-sys_shutdown

.section .rodata
.align 3

.global syscall_table
syscall_table:
    /* 0x00..0x0F: Process lifecycle & control */
    .quad sys_fork                 // 0x00: sys_fork
    .quad sys_exec                 // 0x01: sys_exec
    .quad 0                        // 0x02: sys_parsusp
    .quad 0                        // 0x03: sys_chldsusp
    .quad 0                        // 0x04: sys_parres
    .quad 0                        // 0x05: sys_chldres
    .quad sys_exit                 // 0x06: sys_exit
    .quad 0                        // 0x07: sys_abort
    .quad sys_getpid               // 0x08: sys_getpid
    .quad 0                        // 0x09: sys_getpvars
    .quad sys_sig                  // 0x0A: sys_sig
    .quad 0                        // 0x0B: sys_sigdes
    .quad sys_sigreg               // 0x0C: sys_sigreg
    .quad sys_sigret               // 0x0D: sys_sigret
    .quad sys_sigqueue             // 0x0E: sys_sigqueue
    .quad sys_wait                 // 0x0F: sys_wait

    /* 0x10..0x1F: File descriptors & I/O */
    .quad sys_open                 // 0x10: sys_open
    .quad sys_read                 // 0x11: sys_read
    .quad sys_write                // 0x12: sys_write
    .quad sys_close                // 0x13: sys_close
    .quad sys_lseek                // 0x14: sys_lseek
    .quad sys_dup                  // 0x15: sys_dup
    .quad sys_dedup                // 0x16: sys_dedup
    .space 9 * 8, 0                // 0x17..0x1F: reserved

    /* 0x20..0x2F: Filesystem & namespace */
    .quad sys_mkdir                // 0x20: sys_mkdir
    .quad sys_mkfil                // 0x21: sys_mkfil
    .quad sys_setwdir              // 0x22: sys_setwdir
    .quad sys_chattrs              // 0x23: sys_chattrs
    .quad sys_getattrs             // 0x24: sys_getattrs
    .quad sys_unlink               // 0x25: sys_unlink
    .quad sys_dirlist              // 0x26: sys_dirlist
    .quad sys_getwdir              // 0x27: sys_getwdir
    .quad sys_regfs                // 0x28: sys_regfs
    .space 7 * 8, 0                // 0x29..0x2F: reserved

    /* 0x30..0x3F: Memory & pipes */
    .quad sys_setheap              // 0x30: sys_setheap
    .quad 0                        // 0x31: sys_mapvmem
    .quad sys_spxpipe              // 0x32: sys_spxpipe
    .quad sys_dpxpipe              // 0x33: sys_dpxpipe
    .quad sys_lpbpipe              // 0x34: sys_lpbpipe
    .space 11 * 8, 0               // 0x35..0x3F: reserved

    /* 0x40..0x4F: System & power */
    .quad sys_shutdown             // 0x40: sys_shutdown
syscall_table_end:

.global syscall_table_count
syscall_table_count:
    .quad (syscall_table_end - syscall_table) / 8
