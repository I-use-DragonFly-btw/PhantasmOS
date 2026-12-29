.section .text, "ax"
.align 2

/* void *memset(void *dst, int c, size_t n) */
.global memset
.type memset, %function
memset:
    mov     x3, x0
    cbz     x2, 2f
1:
    strb    w1, [x3], #1
    subs    x2, x2, #1
    b.ne    1b
2:
    ret
.size memset, .-memset
