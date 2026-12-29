/* FDT header constants (Devicetree v0.4, big-endian on wire) */
.equ FDT_MAGIC_LO,         0xFEED
.equ FDT_MAGIC_HI,         0xD00D
.equ FDT_HDR_SIZE,         40
.equ FDT_MAX_COMP_VER,     17

.equ FDT_OFF_MAGIC,        0x00
.equ FDT_OFF_TOTALSIZE,    0x04
.equ FDT_OFF_DT_STRUCT,    0x08
.equ FDT_OFF_DT_STRINGS,   0x0C
.equ FDT_OFF_LAST_COMP,    0x18
.equ FDT_OFF_SIZE_STRINGS, 0x20
.equ FDT_OFF_SIZE_STRUCT,  0x24

/* Structure block tokens */
.equ FDT_BEGIN_NODE,       1
.equ FDT_END_NODE,         2
.equ FDT_PROP,             3
.equ FDT_NOP,              4
.equ FDT_END,              9

/* Output struct DTB_Info (40 bytes, 8-byte aligned) */
.equ DTB_INFO_FOUND,       0
.equ DTB_INFO_RAM_BASE,    8
.equ DTB_INFO_RAM_SIZE,    16
.equ DTB_INFO_DTB_ADDR,    24
.equ DTB_INFO_DTB_SIZE,    32
.equ DTB_INFO_SIZE,        40
