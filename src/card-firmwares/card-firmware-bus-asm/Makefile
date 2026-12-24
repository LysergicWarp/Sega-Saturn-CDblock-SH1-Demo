# Assembles the card firmware with the short DRAM cycle into build/card-firmware.bin, with the yaul
# image's SH binutils.

PREFIX ?= $(if $(YAUL_INSTALL_ROOT),$(YAUL_INSTALL_ROOT)/bin/)sh2eb-elf-
STOCK := ../card-firmware-asm

build/card-firmware.bin: build/card-firmware.elf
	$(PREFIX)objcopy -O binary $< $@

build/card-firmware.elf: card-firmware.s $(STOCK)/card-firmware.s $(STOCK)/card-firmware.ld
	mkdir -p build
	$(PREFIX)as --big --isa=sh -o build/card-firmware.o $<
	$(PREFIX)ld --no-relax -T $(STOCK)/card-firmware.ld -o $@ build/card-firmware.o

clean:
	rm -rf build

.PHONY: clean
