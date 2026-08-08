#!/usr/bin/env bash
set -euo pipefail

root=/mnt/e/FPGA_Projects/de1soc_yolov5_display
src="$root/software/runtime"
out="$src/build"
mkdir -p "$out"
common=(
  -mcpu=cortex-a9 -marm -mfpu=neon -mfloat-abi=softfp
  -O3 -ffreestanding -fno-builtin -fno-stack-protector
  -Wall -Wextra -Werror
)
arm-none-eabi-gcc "${common[@]}" -c "$src/start.S" -o "$out/start.o"
arm-none-eabi-gcc "${common[@]}" -c "$src/runtime.c" -o "$out/runtime.o"
arm-none-eabi-gcc \
  -mcpu=cortex-a9 -marm -mfpu=neon -mfloat-abi=softfp -nostdlib \
  -Wl,-T,"$src/runtime.ld" -Wl,-Map,"$out/runtime.map" \
  "$out/start.o" "$out/runtime.o" -lgcc -o "$out/runtime.elf"
arm-none-eabi-objcopy -O binary "$out/runtime.elf" "$out/runtime.bin"
arm-none-eabi-size "$out/runtime.elf"
