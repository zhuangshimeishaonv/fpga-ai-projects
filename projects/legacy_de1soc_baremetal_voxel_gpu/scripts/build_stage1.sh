#!/usr/bin/env bash
set -euo pipefail

root=${1:-/mnt/c/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu}
src="$root/software/stage1"
out="$src/build"
mkdir -p "$out"

arm-none-eabi-gcc -mcpu=cortex-a9 -marm -O2 -ffreestanding \
    -fno-builtin -fno-stack-protector -Wall -Wextra \
    -c "$src/start.S" -o "$out/start.o"
arm-none-eabi-gcc -mcpu=cortex-a9 -marm -O2 -ffreestanding \
    -fno-builtin -fno-stack-protector -Wall -Wextra \
    -c "$src/stage1.c" -o "$out/stage1.o"
arm-none-eabi-gcc -mcpu=cortex-a9 -marm -nostdlib \
    -Wl,-T,"$src/stage1.ld" -Wl,-Map,"$out/stage1.map" \
    "$out/start.o" "$out/stage1.o" -lgcc -o "$out/stage1.elf"
arm-none-eabi-objcopy -O binary "$out/stage1.elf" "$out/stage1.bin"
arm-none-eabi-size "$out/stage1.elf"
sha256sum "$out/stage1.elf" "$out/stage1.bin"

