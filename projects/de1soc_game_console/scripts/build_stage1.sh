#!/usr/bin/env bash
set -euo pipefail

root=${1:-/mnt/e/FPGA_Projects/de1soc_game_console}
src="$root/software/stage1"
out="$src/build"
mkdir -p "$out"

arm-none-eabi-gcc -mcpu=cortex-a9 -marm -mfpu=neon -mfloat-abi=softfp \
    -O2 -ffreestanding \
    -fno-builtin -fno-stack-protector -Wall -Wextra \
    -c "$src/start.S" -o "$out/start.o"
arm-none-eabi-gcc -mcpu=cortex-a9 -marm -mfpu=neon -mfloat-abi=softfp \
    -O2 -ffreestanding \
    -fno-builtin -fno-stack-protector -Wall -Wextra \
    -c "$src/stage1.c" -o "$out/stage1.o"
arm-none-eabi-gcc -mcpu=cortex-a9 -marm -mfpu=neon -mfloat-abi=softfp \
    -O2 -ffreestanding \
    -fno-builtin -fno-stack-protector -Wall -Wextra \
    -c "$root/software/common/usb_hid.c" -o "$out/usb_hid.o"
arm-none-eabi-gcc -mcpu=cortex-a9 -marm -mfpu=neon -mfloat-abi=softfp \
    -nostdlib \
    -Wl,-T,"$src/stage1.ld" -Wl,-Map,"$out/stage1.map" \
    "$out/start.o" "$out/stage1.o" "$out/usb_hid.o" -lgcc -o "$out/stage1.elf"
arm-none-eabi-objcopy -O binary "$out/stage1.elf" "$out/stage1.bin"
arm-none-eabi-size "$out/stage1.elf"
sha256sum "$out/stage1.elf" "$out/stage1.bin"
