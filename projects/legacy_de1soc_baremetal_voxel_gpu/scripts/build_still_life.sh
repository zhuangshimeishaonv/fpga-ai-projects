#!/usr/bin/env bash
set -euo pipefail

root=${1:-/mnt/c/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu}
src="$root/software/still_life"
common="$root/software/stage1"
out="$src/build"
mkdir -p "$out"

arm-none-eabi-gcc -mcpu=cortex-a9 -marm -O2 -ffreestanding \
    -fno-builtin -fno-stack-protector -Wall -Wextra \
    -c "$common/start.S" -o "$out/start.o"
arm-none-eabi-gcc -mcpu=cortex-a9 -marm -O2 -ffreestanding \
    -fno-builtin -fno-stack-protector -Wall -Wextra \
    -c "$src/still_life.c" -o "$out/still_life.o"
arm-none-eabi-gcc -mcpu=cortex-a9 -marm -nostdlib \
    -Wl,-T,"$common/stage1.ld" -Wl,-Map,"$out/still_life.map" \
    "$out/start.o" "$out/still_life.o" -lgcc -o "$out/still_life.elf"
arm-none-eabi-objcopy -O binary "$out/still_life.elf" "$out/still_life.bin"
arm-none-eabi-size "$out/still_life.elf"
sha256sum "$out/still_life.elf" "$out/still_life.bin"
