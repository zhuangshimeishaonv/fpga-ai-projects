#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
model="$root/software/channel_model_port"
frozen="$model/vitis_source_frozen"
out="$root/tmp/cluster_diag"
result="$root/verification/hardware/20260801_hd_root_cause/native_cluster_scene.bin"
mkdir -p "$out" "$(dirname "$result")"

gcc -O3 -std=gnu11 -Wall -Wextra -Wno-unused-function \
  -DCHANNEL_MODEL_FROZEN_RANDOM=1 \
  -I"$model" -I"$model/compat" -I"$frozen" \
  "$model/native_cluster_scene_dump.c" \
  "$model/uavground_port.c" \
  "$model/de1soc_vitis_compat.c" \
  "$model/random_streams_frozen.c" \
  "$frozen/randn_gen.c" "$frozen/rand_gen.c" \
  "$frozen/norx.c" "$frozen/nory.c" "$frozen/norz.c" "$frozen/P1.c" \
  -lm -o "$out/native_cluster_scene_dump"

"$out/native_cluster_scene_dump" "$result"
