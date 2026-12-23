OUT ?= ../build/sw
CC   = clang --target=riscv32 -march=rv32e -mabi=ilp32e
all:
	mkdir -p $(OUT)
	$(CC) -Oz -ffreestanding -fno-builtin -nostdlib -fuse-ld=lld -Wno-everything -T link.ld start.S test.c -o $(OUT)/test.elf
	llvm-objcopy -O binary -j .text $(OUT)/test.elf $(OUT)/test.bin
	od -An -v -tx1 -w1 $(OUT)/test.bin > $(OUT)/test.hex
	cc -w -DHOST test.c -o $(OUT)/test_host
	$(OUT)/test_host > $(OUT)/expected.hex

# Update the copies used by the CI tests, which have no RISC-V compiler
install: all
	cp $(OUT)/test.hex $(OUT)/expected.hex ../test/
