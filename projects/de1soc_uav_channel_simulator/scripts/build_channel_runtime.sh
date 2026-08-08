#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
src="$root/software/channel_runtime"
model="$root/software/channel_model_port"
frozen="$model/vitis_source_frozen"
out="$src/build"
mkdir -p "$out"

arm-none-eabi-gcc -mcpu=cortex-a9 -marm -mfpu=neon -mfloat-abi=softfp \
  -ffreestanding -fno-builtin -fno-common -mno-unaligned-access \
  -O3 -Wall -Wextra \
  -ffunction-sections -fdata-sections -c "$src/start.S" -o "$out/start.o"
arm-none-eabi-gcc -mcpu=cortex-a9 -marm -mfpu=neon -mfloat-abi=softfp \
  -ffreestanding -fno-builtin -fno-common -mno-unaligned-access \
  -O3 -Wall -Wextra \
  -ffunction-sections -fdata-sections -c "$src/channel_runtime.c" \
  -o "$out/channel_runtime.o"
model_sources=(
  "$model/uavground_port.c"
  "$model/de1soc_vitis_compat.c"
  "$model/random_streams_frozen.c"
  "$frozen/randn_gen.c"
  "$frozen/rand_gen.c"
  "$frozen/norx.c"
  "$frozen/nory.c"
  "$frozen/norz.c"
  "$frozen/P1.c"
)
model_objects=()
for source in "${model_sources[@]}"; do
  object="$out/$(basename "${source%.c}").o"
  arm-none-eabi-gcc -mcpu=cortex-a9 -marm -mfpu=neon -mfloat-abi=softfp \
    -ffreestanding -fno-builtin -fno-common -mno-unaligned-access \
    -O3 -Wall -Wextra -Wno-unused-function \
    -DDE1SOC_MODEL_HW_CORDIC=1 -DDE1SOC_MODEL_PL_PIPELINE=1 \
    -ffunction-sections -fdata-sections \
    -I"$model" -I"$model/compat" -I"$frozen" \
    -c "$source" -o "$object"
  model_objects+=("$object")
done
arm-none-eabi-gcc -mcpu=cortex-a9 -marm -mfpu=neon -mfloat-abi=softfp \
  -nostdlib -Wl,--gc-sections \
  -Wl,-Map,"$out/channel_runtime.map" -T "$src/stage1.ld" \
  "$out/start.o" "$out/channel_runtime.o" "${model_objects[@]}" \
  -Wl,--start-group -lm -lc -lgcc -lnosys -Wl,--end-group \
  -o "$out/channel_runtime.elf"
arm-none-eabi-objcopy -O binary "$out/channel_runtime.elf" \
  "$out/channel_runtime.bin"
arm-none-eabi-size "$out/channel_runtime.elf"
