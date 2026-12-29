.include "dtb.inc"

.text
.align 2
.global dtb_parse_memory
.type dtb_parse_memory, %function

/*
 * uint64_t dtb_parse_memory(uint64_t dtb_addr, DTB_Info *out)
 *   x0 = physical address of FDT header (from QEMU entry x0)
 *   x1 = pointer to 8-byte-aligned DTB_Info (40 bytes)
 * Returns:
 *   x0 = 1 if /memory reg was parsed successfully, 0 otherwise
 */
dtb_parse_memory:
    /* Validate output pointer (non-null, 8-byte aligned) and zero it */
    cbz     x1, .Lfail_no_out
    tst     x1, #7
    b.ne    .Lfail_no_out
    mov     x10, x1                  /* x10 = out */
    str     xzr, [x10, #DTB_INFO_FOUND]
    str     xzr, [x10, #DTB_INFO_RAM_BASE]
    str     xzr, [x10, #DTB_INFO_RAM_SIZE]
    str     xzr, [x10, #DTB_INFO_DTB_ADDR]
    str     xzr, [x10, #DTB_INFO_DTB_SIZE]

    /* Validate DTB base pointer (non-null, 4-byte aligned) */
    cbz     x0, .Lfail
    tst     x0, #3
    b.ne    .Lfail
    str     x0, [x10, #DTB_INFO_DTB_ADDR]

    /* Check FDT magic (0xD00DFEED, big-endian) */
    ldr     w11, [x0, #FDT_OFF_MAGIC]
    rev     w11, w11
    movz    w12, #FDT_MAGIC_LO
    movk    w12, #FDT_MAGIC_HI, lsl #16
    cmp     w11, w12
    b.ne    .Lfail

    /* Read and validate totalsize */
    ldr     w11, [x0, #FDT_OFF_TOTALSIZE]
    rev     w11, w11                 /* x11 = totalsize (zero-extended) */
    cmp     w11, #FDT_HDR_SIZE
    b.lo    .Lfail
    str     x11, [x10, #DTB_INFO_DTB_SIZE]

    /* Check last_comp_version <= 17 */
    ldr     w12, [x0, #FDT_OFF_LAST_COMP]
    rev     w12, w12
    cmp     w12, #FDT_MAX_COMP_VER
    b.hi    .Lfail

    /* Compute and bounds-check structure block [x2, x3) */
    ldr     w12, [x0, #FDT_OFF_DT_STRUCT]
    rev     w12, w12
    tst     w12, #3
    b.ne    .Lfail
    ldr     w13, [x0, #FDT_OFF_SIZE_STRUCT]
    rev     w13, w13
    add     x14, x12, x13            /* 64-bit add prevents u32 overflow */
    cmp     x14, x11
    b.hi    .Lfail
    add     x2, x0, x12              /* x2 = struct_cur */
    add     x3, x2, x13              /* x3 = struct_end */

    /* Compute and bounds-check strings block [x4, x5) */
    ldr     w12, [x0, #FDT_OFF_DT_STRINGS]
    rev     w12, w12
    ldr     w13, [x0, #FDT_OFF_SIZE_STRINGS]
    rev     w13, w13
    add     x14, x12, x13
    cmp     x14, x11
    b.hi    .Lfail
    add     x4, x0, x12              /* x4 = strings_base */
    add     x5, x4, x13              /* x5 = strings_end */

    /* Traversal state (spec defaults: #address-cells = 2, #size-cells = 1) */
    mov     x6, xzr                  /* x6 = depth (root = 1, /memory = 2) */
    mov     x7, #2                   /* x7 = #address-cells */
    mov     x8, #1                   /* x8 = #size-cells */
    mov     x9, xzr                  /* x9 = in_memory flag */

.Ltoken_loop:
    add     x11, x2, #4
    cmp     x11, x3
    b.hi    .Lfail

    ldr     w12, [x2], #4
    rev     w12, w12

    cmp     w12, #FDT_BEGIN_NODE
    b.eq    .Lbegin_node
    cmp     w12, #FDT_END_NODE
    b.eq    .Lend_node
    cmp     w12, #FDT_PROP
    b.eq    .Lprop
    cmp     w12, #FDT_NOP
    b.eq    .Ltoken_loop
    b       .Lfail                   /* FDT_END reached or unknown token */

.Lbegin_node:
    add     x6, x6, #1
    mov     x13, x2                  /* x13 = node name start */

.Lscan_name:
    cmp     x2, x3
    b.hs    .Lfail
    ldrb    w14, [x2], #1
    cbnz    w14, .Lscan_name

    /* Advance past NUL to 4-byte boundary */
    add     x2, x2, #3
    bic     x2, x2, #3
    cmp     x2, x3
    b.hi    .Lfail

    /* Match direct children of root (depth == 2) only */
    cmp     x6, #2
    b.ne    .Ltoken_loop
    mov     x9, xzr

    /* Match "memory" followed by '\0' or '@' */
    adrp    x14, .Lstr_memory
    add     x14, x14, :lo12:.Lstr_memory
.Lcmp_mem:
    ldrb    w15, [x14], #1
    cbz     w15, .Lcmp_mem_end
    ldrb    w16, [x13], #1
    cmp     w16, w15
    b.ne    .Ltoken_loop
    b       .Lcmp_mem

.Lcmp_mem_end:
    ldrb    w16, [x13]
    cbz     w16, .Lmark_memory
    cmp     w16, #'@'
    b.ne    .Ltoken_loop

.Lmark_memory:
    mov     x9, #1
    b       .Ltoken_loop

.Lend_node:
    cbz     x6, .Lfail
    cmp     x6, #2
    b.ne    1f
    mov     x9, xzr
1:
    sub     x6, x6, #1
    b       .Ltoken_loop

.Lprop:
    add     x11, x2, #8
    cmp     x11, x3
    b.hi    .Lfail

    ldr     w11, [x2], #4
    rev     w11, w11                 /* x11 = prop_len */
    ldr     w12, [x2], #4
    rev     w12, w12                 /* x12 = nameoff */

    mov     x13, x2                  /* x13 = prop value ptr (4-byte aligned) */
    add     x14, x11, #3
    bic     x14, x14, #3
    add     x2, x13, x14             /* x2 = next token */
    cmp     x2, x3
    b.hi    .Lfail

    add     x15, x4, x12             /* x15 = prop name ptr */
    cmp     x15, x5
    b.hs    .Lfail

    cmp     x6, #1
    b.eq    .Lcheck_root_prop

    cmp     x6, #2
    b.ne    .Ltoken_loop
    cbz     x9, .Ltoken_loop
    b       .Lcheck_mem_reg

.Lcheck_root_prop:
    cmp     x11, #4
    b.ne    .Ltoken_loop

    /* Check "#address-cells" */
    mov     x12, x15
    adrp    x16, .Lstr_addr_cells
    add     x16, x16, :lo12:.Lstr_addr_cells
2:
    cmp     x12, x5
    b.hs    3f
    ldrb    w14, [x12], #1
    ldrb    w17, [x16], #1
    cmp     w14, w17
    b.ne    3f
    cbnz    w14, 2b
    ldr     w14, [x13]
    rev     w14, w14
    cmp     w14, #1
    b.eq    4f
    cmp     w14, #2
    b.ne    .Lfail
4:
    mov     x7, x14
    b       .Ltoken_loop

3:
    /* Check "#size-cells" */
    mov     x12, x15
    adrp    x16, .Lstr_size_cells
    add     x16, x16, :lo12:.Lstr_size_cells
5:
    cmp     x12, x5
    b.hs    .Ltoken_loop
    ldrb    w14, [x12], #1
    ldrb    w17, [x16], #1
    cmp     w14, w17
    b.ne    .Ltoken_loop
    cbnz    w14, 5b
    ldr     w14, [x13]
    rev     w14, w14
    cmp     w14, #1
    b.eq    6f
    cmp     w14, #2
    b.ne    .Lfail
6:
    mov     x8, x14
    b       .Ltoken_loop

.Lcheck_mem_reg:
    /* Check "reg" */
    mov     x12, x15
    adrp    x16, .Lstr_reg
    add     x16, x16, :lo12:.Lstr_reg
7:
    cmp     x12, x5
    b.hs    .Ltoken_loop
    ldrb    w14, [x12], #1
    ldrb    w17, [x16], #1
    cmp     w14, w17
    b.ne    .Ltoken_loop
    cbnz    w14, 7b

    /* Need at least (addr_cells + size_cells) * 4 bytes */
    add     x12, x7, x8
    lsl     x12, x12, #2
    cmp     x11, x12
    b.lo    .Lfail

    /* Read RAM_Base cell-by-cell (safe for 4-byte-aligned reg with MMU off) */
    ldr     w14, [x13], #4
    rev     w14, w14
    cmp     x7, #1
    b.eq    .Lbase_done
    ldr     w16, [x13], #4
    rev     w16, w16
    orr     x14, x16, x14, lsl #32
.Lbase_done:

    /* Read RAM_Size cell-by-cell */
    ldr     w15, [x13], #4
    rev     w15, w15
    cmp     x8, #1
    b.eq    .Lsize_done
    ldr     w16, [x13], #4
    rev     w16, w16
    orr     x15, x16, x15, lsl #32
.Lsize_done:

    /* Reject empty bank or base + size overflow */
    cbz     x15, .Lfail
    adds    x16, x14, x15
    b.cs    .Lfail

    mov     x16, #1
    str     x16, [x10, #DTB_INFO_FOUND]
    str     x14, [x10, #DTB_INFO_RAM_BASE]
    str     x15, [x10, #DTB_INFO_RAM_SIZE]
    mov     x0, #1
    ret

.Lfail:
.Lfail_no_out:
    mov     x0, xzr
    ret

.size dtb_parse_memory, .-dtb_parse_memory

.section .rodata, "a"
.Lstr_memory:     .asciz "memory"
.Lstr_addr_cells: .asciz "#address-cells"
.Lstr_size_cells: .asciz "#size-cells"
.Lstr_reg:        .asciz "reg"

.bss
.align 3
.global boot_dtb_info
boot_dtb_info:
    .skip DTB_INFO_SIZE
