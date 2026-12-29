AS        := aarch64-linux-gnu-as
CC        := aarch64-linux-gnu-gcc-14
LD        := aarch64-linux-gnu-ld
OBJCOPY   := aarch64-linux-gnu-objcopy
QEMU      := qemu-system-aarch64

BUILD     := build
SPECS     := source/specs
BODIES    := source/bodies
LDSCR     := source/ld/linker0.ld
SYMSCR    := scripts/gen_symtab.sh

ADAFLAGS  := -c -gnat2022 -gnatec=gnat.adc -I$(SPECS) \
             -O2 -fno-tree-loop-distribute-patterns \
             -fno-optimize-sibling-calls \
             -mcpu=cortex-a53 -mgeneral-regs-only

LDFLAGS   := -T $(LDSCR) -nostdlib
QEMUFLAGS := -M virt -cpu cortex-a53 -nographic -nic none

ADA_SRCS  := $(wildcard $(BODIES)/*.adb)
ADA_SPECS := $(wildcard $(SPECS)/*.ads)
ADA_OBJS  := $(patsubst $(BODIES)/%.adb,$(BUILD)/%.o,$(ADA_SRCS))

CORE_OBJS := $(BUILD)/boot.o $(BUILD)/dtb.o $(BUILD)/vectors.o $(ADA_OBJS)
BOOT_SHIM := $(BUILD)/img_header.o

.PHONY: all run clean rebuild

all: $(BUILD)/kernel.elf $(BUILD)/kernel.bin

run: $(BUILD)/kernel.bin
	$(QEMU) $(QEMUFLAGS) -kernel $<

rebuild: clean all

clean:
	rm -rf $(BUILD)

$(BUILD):
	mkdir -p $(BUILD)

$(BUILD)/boot.o: source/asm/boot/boot.S | $(BUILD)
	$(AS) $< -o $@
	
$(BUILD)/img_header.o: source/asm/boot/img_header.S | $(BUILD)
	$(AS) $< -o $@

$(BUILD)/dtb.o: source/asm/boot/dtb.S source/asm/boot/dtb.inc | $(BUILD)
	$(AS) -Isource/asm/boot $< -o $@

$(BUILD)/vectors.o: source/asm/exceptions/vectors.S | $(BUILD)
	$(AS) $< -o $@

$(BUILD)/symtab_empty.o: source/asm/symtab_empty.S | $(BUILD)
	$(AS) $< -o $@
	
$(BUILD)/swkt_switch.o: source/asm/tasks/swkt_switch.S | $(BUILD)
	$(AS) $< -o $@

$(BUILD)/swkt_atomics_asm.o: source/asm/tasks/swkt_atomics.S | $(BUILD)
	$(AS) $< -o $@

$(BUILD)/memset.o: source/asm/memset.S | $(BUILD)
	$(AS) $< -o $@

$(BUILD)/%.o: $(BODIES)/%.adb $(ADA_SPECS) gnat.adc | $(BUILD)
	$(CC) $(ADAFLAGS) $< -o $@

CORE_OBJS += $(BUILD)/swkt_switch.o $(BUILD)/swkt_atomics_asm.o $(BUILD)/memset.o

$(BUILD)/kernel_pass1.elf: $(BOOT_SHIM) $(CORE_OBJS) $(BUILD)/symtab_empty.o $(LDSCR) | $(BUILD)
	$(LD) $(LDFLAGS) $(BOOT_SHIM) $(CORE_OBJS) $(BUILD)/symtab_empty.o -o $@

$(BUILD)/kernel.elf: $(BOOT_SHIM) $(CORE_OBJS) $(BUILD)/symtab.o $(LDSCR) | $(BUILD)
	$(LD) $(LDFLAGS) $(BOOT_SHIM) $(CORE_OBJS) $(BUILD)/symtab.o -o $@

$(BUILD)/symtab.S: $(BUILD)/kernel_pass1.elf $(SYMSCR) | $(BUILD)
	./$(SYMSCR) $< $@

$(BUILD)/symtab.o: $(BUILD)/symtab.S | $(BUILD)
	$(AS) $< -o $@

$(BUILD)/kernel.bin: $(BUILD)/kernel.elf | $(BUILD)
	$(OBJCOPY) -O binary $< $@
