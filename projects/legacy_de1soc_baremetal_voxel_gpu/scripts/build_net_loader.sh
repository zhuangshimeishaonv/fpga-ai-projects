#!/usr/bin/env bash
set -euo pipefail

root=${1:-/mnt/c/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu}
src="$root/software/net_loader"
out="$src/build"
mkdir -p "$out"
rm -f "$out"/net_loader.{elf,bin,map} "$out"/*.o

flags=(
  -mcpu=cortex-a9 -marm -O2 -ffreestanding -fno-builtin
  -fno-stack-protector -ffunction-sections -fdata-sections
  -Wall -Wextra -Werror
)
arm-none-eabi-gcc "${flags[@]}" -c "$src/start.S" -o "$out/start.o"
arm-none-eabi-gcc "${flags[@]}" -c "$src/net_loader.c" -o "$out/net_loader.o"
arm-none-eabi-gcc -mcpu=cortex-a9 -marm -nostdlib \
  -Wl,--gc-sections -Wl,-T,"$src/net_loader.ld" \
  -Wl,-Map,"$out/net_loader.map" \
  "$out/start.o" "$out/net_loader.o" -lgcc -o "$out/net_loader.elf"
arm-none-eabi-objcopy -O binary "$out/net_loader.elf" "$out/net_loader.bin"
arm-none-eabi-size "$out/net_loader.elf"
sha256sum "$out/net_loader.elf" "$out/net_loader.bin"
