# Assembles the loader into build/loader.bin, and the disc extension that carries it into
# build/disc-loader.bin, with the yaul image's SH binutils. ../../tools/payload.py encodes them, on a
# host with Python: the first into a card ROM, the second into a disc's file.

PREFIX ?= $(if $(YAUL_INSTALL_ROOT),$(YAUL_INSTALL_ROOT)/bin/)sh2eb-elf-

all: build/loader.bin build/disc-loader.bin

build/%.bin: build/%.elf
	$(PREFIX)objcopy -O binary $< $@

build/disc-loader.elf: build/loader.bin

build/%.elf: %.s %.ld
	mkdir -p build
	$(PREFIX)as --big --isa=sh -I build -o build/$*.o $*.s
	$(PREFIX)ld --no-relax -T $*.ld -o $@ build/$*.o

clean:
	rm -rf build

.PHONY: all clean
.SECONDARY:
