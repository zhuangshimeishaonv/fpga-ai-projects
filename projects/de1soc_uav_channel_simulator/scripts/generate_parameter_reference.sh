#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
model="$root/software/channel_model_port"
frozen="$model/vitis_source_frozen"
out="$root/tmp/parameter_reference"
mkdir -p "$out"

gcc -O3 -std=gnu11 -Wall -Wextra -Wno-unused-function \
  -DCHANNEL_MODEL_FROZEN_RANDOM=1 \
  -I"$model" -I"$model/compat" -I"$frozen" \
  "$model/dump_realtime_window.c" \
  "$model/uavground_port.c" "$model/de1soc_vitis_compat.c" \
  "$model/random_streams_frozen.c" \
  "$frozen/randn_gen.c" "$frozen/rand_gen.c" \
  "$frozen/norx.c" "$frozen/nory.c" "$frozen/norz.c" "$frozen/P1.c" \
  -lm -o "$out/dump_parameter_reference"

if [[ $# -ne 10 ]]; then
  echo "usage: $0 output.bin rx_type duration rate rx_speed tx_speed tx_type paths clusters carrier_hz" >&2
  exit 2
fi

"$out/dump_parameter_reference" "$@"
