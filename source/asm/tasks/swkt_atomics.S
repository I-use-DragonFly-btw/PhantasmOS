.section .text, "ax"
.align 2

/* uint32_t swkt_load_acquire_u32(const uint32_t *addr) */
.global swkt_load_acquire_u32
.type swkt_load_acquire_u32, %function
swkt_load_acquire_u32:
    ldar    w0, [x0]
    ret
.size swkt_load_acquire_u32, .-swkt_load_acquire_u32

/* void swkt_store_release_u32(uint32_t *addr, uint32_t val) */
.global swkt_store_release_u32
.type swkt_store_release_u32, %function
swkt_store_release_u32:
    stlr    w1, [x0]
    ret
.size swkt_store_release_u32, .-swkt_store_release_u32

/* uint64_t swkt_load_acquire_u64(const uint64_t *addr) */
.global swkt_load_acquire_u64
.type swkt_load_acquire_u64, %function
swkt_load_acquire_u64:
    ldar    x0, [x0]
    ret
.size swkt_load_acquire_u64, .-swkt_load_acquire_u64

/* void swkt_store_release_u64(uint64_t *addr, uint64_t val) */
.global swkt_store_release_u64
.type swkt_store_release_u64, %function
swkt_store_release_u64:
    stlr    x1, [x0]
    ret
.size swkt_store_release_u64, .-swkt_store_release_u64

/* uint32_t swkt_cas_u64(uint64_t *addr, uint64_t expected, uint64_t desired) */
.global swkt_cas_u64
.type swkt_cas_u64, %function
swkt_cas_u64:
1:
    ldaxr   x3, [x0]
    cmp     x3, x1
    b.ne    2f
    stlxr   w4, x2, [x0]
    cbnz    w4, 1b
    mov     w0, #1
    ret
2:
    clrex
    mov     w0, #0
    ret
.size swkt_cas_u64, .-swkt_cas_u64

/* uint64_t swkt_fetch_or_u64(uint64_t *addr, uint64_t mask) */
.global swkt_fetch_or_u64
.type swkt_fetch_or_u64, %function
swkt_fetch_or_u64:
1:
    ldaxr   x2, [x0]
    orr     x3, x2, x1
    stlxr   w4, x3, [x0]
    cbnz    w4, 1b
    mov     x0, x2
    ret
.size swkt_fetch_or_u64, .-swkt_fetch_or_u64

/* uint64_t swkt_fetch_and_u64(uint64_t *addr, uint64_t mask) */
.global swkt_fetch_and_u64
.type swkt_fetch_and_u64, %function
swkt_fetch_and_u64:
1:
    ldaxr   x2, [x0]
    and     x3, x2, x1
    stlxr   w4, x3, [x0]
    cbnz    w4, 1b
    mov     x0, x2
    ret
.size swkt_fetch_and_u64, .-swkt_fetch_and_u64

/* uint32_t swkt_fetch_add_u32(uint32_t *addr, uint32_t delta) */
.global swkt_fetch_add_u32
.type swkt_fetch_add_u32, %function
swkt_fetch_add_u32:
1:
    ldaxr   w2, [x0]
    add     w3, w2, w1
    stlxr   w4, w3, [x0]
    cbnz    w4, 1b
    mov     w0, w2
    ret
.size swkt_fetch_add_u32, .-swkt_fetch_add_u32

/* uint32_t swkt_ctz_u64(uint64_t val) -- caller ensures val != 0 */
.global swkt_ctz_u64
.type swkt_ctz_u64, %function
swkt_ctz_u64:
    rbit    x0, x0
    clz     x0, x0
    ret
.size swkt_ctz_u64, .-swkt_ctz_u64
