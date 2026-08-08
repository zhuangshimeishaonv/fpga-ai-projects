#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
model="$root/software/channel_model_port"
frozen="$model/vitis_source_frozen"
out="$model/build/native"
mkdir -p "$out"

gcc -O3 -std=gnu11 -Wall -Wextra -Wno-unused-function \
  -I"$model" -I"$model/compat" -I"$frozen" \
  "$model/test_channel_scenarios.c" \
  "$model/uavground_port.c" \
  "$model/de1soc_vitis_compat.c" \
  "$model/random_streams_generated.c" \
  "$frozen/norx.c" "$frozen/nory.c" "$frozen/norz.c" "$frozen/P1.c" \
  -lm -o "$out/test_channel_scenarios"

cd "$model"
"$out/test_channel_scenarios"
