#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
model="$root/software/channel_model_port"
frozen="$model/vitis_source_frozen"
out="$root/tmp/generateh_init_regression"
mkdir -p "$out/build/native"

gcc -O3 -std=gnu11 \
  -DCHANNEL_MODEL_FROZEN_RANDOM=1 \
  -DCHANNEL_MODEL_POISON_STACK=1 \
  -I"$model" -I"$model/compat" -I"$frozen" \
  "$model/native_model_check.c" \
  "$model/uavground_port.c" \
  "$model/de1soc_vitis_compat.c" \
  "$model/random_streams_frozen.c" \
  "$frozen/randn_gen.c" "$frozen/rand_gen.c" \
  "$frozen/norx.c" "$frozen/nory.c" "$frozen/norz.c" "$frozen/P1.c" \
  -lm -o "$out/model_pattern_stack"

(
  cd "$out"
  ./model_pattern_stack
)

cmp "$out/build/native/frozen_float_h.bin" \
    "$model/build/native/frozen_float_h.bin"
cmp "$out/build/native/frozen_float_d.bin" \
    "$model/build/native/frozen_float_d.bin"

echo "GENERATEH_INITIALIZATION_REGRESSION_PASS"
