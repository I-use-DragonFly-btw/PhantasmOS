.section .text.img_header, "ax"
.align 2
.global _img_header

_img_header:
    /* ARM64 Image header (64 bytes) for QEMU -kernel and U-Boot booti */
    b       _start                      /* 0x00: code0 (jump to kernel entry) */
    .long   0                           /* 0x04: code1 */
    .quad   0x80000                     /* 0x08: text_offset (0x40000000 + 0x80000) */
    .quad   __kernel_end_phys - _img_header  /* 0x10: image_size (includes .bss and stack) */
    .quad   0                           /* 0x18: flags (little-endian) */
    .quad   0                           /* 0x20: res2 */
    .quad   0                           /* 0x28: res3 */
    .quad   0                           /* 0x30: res4 */
    .byte   0x41, 0x52, 0x4d, 0x64      /* 0x38: magic "ARM\x64" */
    .long   0                           /* 0x3c: res5 */

.size _img_header, .-_img_header
