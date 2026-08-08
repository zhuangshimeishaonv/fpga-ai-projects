#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
model="$root/software/channel_model_port"
frozen="$model/vitis_source_frozen"
out="$root/tmp/freestanding_native"
mkdir -p "$out/build/native"

gcc -O3 -ffreestanding -fno-builtin -fno-common -std=gnu11 \
  -Wall -Wextra -Wno-unused-function \
  -DCHANNEL_MODEL_FROZEN_RANDOM=1 \
  -I"$model" -I"$model/compat" -I"$frozen" \
  "$model/native_model_check.c" \
  "$model/uavground_port.c" \
  "$model/de1soc_vitis_compat.c" \
  "$model/random_streams_frozen.c" \
  "$frozen/randn_gen.c" "$frozen/rand_gen.c" \
  "$frozen/norx.c" "$frozen/nory.c" "$frozen/norz.c" "$frozen/P1.c" \
  -lm -o "$out/pc_model_frozen_freestanding"

cd "$out"
./pc_model_frozen_freestanding
mv build/native/frozen_float_h.bin build/native/freestanding_h.bin
mv build/native/frozen_float_d.bin build/native/freestanding_d.bin
echo "FREESTANDING_NATIVE_DIAGNOSTIC_PASS"
