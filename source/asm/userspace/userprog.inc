/*
 * Registers a position-independent EL0 binary in the linker-collected
 * boot manifest. Invoke AFTER __user_<name>_end (switches sections).
 * Installs __user_<name>_start..__user_<name>_end to R/programs/base/<name>.
 */
.macro USERPROG name
    .section .rodata.userprog_str, "a", %progbits
.L_up_path_\name:
    .asciz "R/programs/base/\name"

    .section .rodata.userprogs, "a", %progbits
    .align 3
    .quad .L_up_path_\name
    .quad __user_\name\()_start
    .quad __user_\name\()_end
.endm
