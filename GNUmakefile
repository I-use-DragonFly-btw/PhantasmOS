AS        := aarch64-linux-gnu-as
CC        := aarch64-linux-gnu-gcc-14
LD        := aarch64-linux-gnu-ld
OBJCOPY   := aarch64-linux-gnu-objcopy
QEMU      := qemu-system-aarch64

BUILD     := build
SPECS     := source/specs
BODIES    := source/bodies
ASM_DIR   := source/asm
LDSCR     := source/ld/linker0.ld
SYMSCR    := scripts/gen_symtab.sh

ASFLAGS   := -Isource/asm/boot -Isource/asm/syscalls -Isource/asm/userspace
ADAFLAGS  := -c -gnat2022 -gnatec=gnat.adc -I$(SPECS) \
             -O2 -fno-tree-loop-distribute-patterns \
             -fno-optimize-sibling-calls \
             -mcpu=cortex-a53 -mgeneral-regs-only

LDFLAGS   := -T $(LDSCR) -nostdlib
QEMUFLAGS := -M virt -cpu cortex-a53 -nographic -nic none

# Ada sources -> build/ada_<name>.o (prevents collisions with .S files)
ADA_SRCS  := $(wildcard $(BODIES)/*.adb)
ADA_SPECS := $(wildcard $(SPECS)/*.ads)
ADA_OBJS  := $(patsubst $(BODIES)/%.adb,$(BUILD)/%.o,$(ADA_SRCS))

# Discover all .S files under source/asm/ (up to 2 levels deep)
ASM_ALL   := $(wildcard $(ASM_DIR)/*.S $(ASM_DIR)/*/*.S $(ASM_DIR)/*/*/*.S)
ASM_INCS  := $(wildcard $(ASM_DIR)/*.inc $(ASM_DIR)/*/*.inc $(ASM_DIR)/*/*/*.inc)

# Exclude special-position objects from CORE_OBJS
BOOT_SHIM_SRC := $(ASM_DIR)/boot/img_header.S
SYMTAB_EMPTY  := $(ASM_DIR)/symtab_empty.S
ASM_CORE_SRCS := $(filter-out $(BOOT_SHIM_SRC) $(SYMTAB_EMPTY),$(ASM_ALL))

# Mirror directory structure under build/asm/ to prevent filename collisions
ASM_OBJS      := $(patsubst $(ASM_DIR)/%.S,$(BUILD)/asm/%.o,$(ASM_CORE_SRCS))
BOOT_SHIM     := $(BUILD)/asm/boot/img_header.o
SYMTAB_EMPTY_O := $(BUILD)/asm/symtab_empty.o

CORE_OBJS := $(ASM_OBJS) $(ADA_OBJS)

.PHONY: all run clean rebuild

all: $(BUILD)/kernel.elf $(BUILD)/kernel.bin

run: $(BUILD)/kernel.bin
	$(QEMU) $(QEMUFLAGS) -kernel $<

rebuild: clean all

clean:
	rm -rf $(BUILD)

$(BUILD):
	mkdir -p $(BUILD)

# Generic assembly rule: mirrors subdirectories automatically
$(BUILD)/asm/%.o: $(ASM_DIR)/%.S $(ASM_INCS) | $(BUILD)
	@mkdir -p $(dir $@)
	$(AS) $(ASFLAGS) $< -o $@

# Generic Ada rule
$(BUILD)/%.o: $(BODIES)/%.adb $(ADA_SPECS) gnat.adc | $(BUILD)
	$(CC) $(ADAFLAGS) $< -o $@

$(BUILD)/kernel_pass1.elf: $(BOOT_SHIM) $(CORE_OBJS) $(SYMTAB_EMPTY_O) $(LDSCR) | $(BUILD)
	$(LD) $(LDFLAGS) $(BOOT_SHIM) $(CORE_OBJS) $(SYMTAB_EMPTY_O) -o $@

$(BUILD)/kernel.elf: $(BOOT_SHIM) $(CORE_OBJS) $(BUILD)/symtab.o $(LDSCR) | $(BUILD)
	$(LD) $(LDFLAGS) $(BOOT_SHIM) $(CORE_OBJS) $(BUILD)/symtab.o -o $@

$(BUILD)/symtab.S: $(BUILD)/kernel_pass1.elf $(SYMSCR) | $(BUILD)
	./$(SYMSCR) $< $@

$(BUILD)/symtab.o: $(BUILD)/symtab.S | $(BUILD)
	$(AS) $< -o $@

$(BUILD)/kernel.bin: $(BUILD)/kernel.elf | $(BUILD)
	$(OBJCOPY) -O binary $< $@
