#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
model="$root/software/channel_model_port"
frozen="$model/vitis_source_frozen"
out="$model/build/native"
mkdir -p "$out"

gcc -O3 -std=gnu11 -Wall -Wextra -Wno-unused-function \
  -DCHANNEL_MODEL_GENERATED_RANDOM=1 \
  -I"$model" -I"$model/compat" -I"$frozen" \
  "$model/native_model_check.c" \
  "$model/uavground_port.c" \
  "$model/de1soc_vitis_compat.c" \
  "$model/random_streams_generated.c" \
  "$frozen/norx.c" "$frozen/nory.c" "$frozen/norz.c" "$frozen/P1.c" \
  -lm -o "$out/pc_model_reference"

cd "$model"
"$out/pc_model_reference"

gcc -O3 -std=gnu11 -Wall -Wextra -Wno-unused-function \
  -DCHANNEL_MODEL_GENERATED_RANDOM=1 \
  -DCHANNEL_MODEL_PL_REFERENCE=1 \
  -DDE1SOC_MODEL_PL_PIPELINE=1 \
  -DDE1SOC_MODEL_PL_PIPELINE_EMULATE=1 \
  -I"$model" -I"$model/compat" -I"$frozen" \
  "$model/native_model_check.c" \
  "$model/uavground_port.c" \
  "$model/de1soc_vitis_compat.c" \
  "$model/random_streams_generated.c" \
  "$frozen/norx.c" "$frozen/nory.c" "$frozen/norz.c" "$frozen/P1.c" \
  -lm -o "$out/pc_model_mpl2_reference"

"$out/pc_model_mpl2_reference"

gcc -O3 -std=gnu11 -Wall -Wextra -Wno-unused-function \
  -DCHANNEL_MODEL_FROZEN_RANDOM=1 \
  -I"$model" -I"$model/compat" -I"$frozen" \
  "$model/native_model_check.c" \
  "$model/uavground_port.c" \
  "$model/de1soc_vitis_compat.c" \
  "$model/random_streams_frozen.c" \
  "$frozen/randn_gen.c" "$frozen/rand_gen.c" \
  "$frozen/norx.c" "$frozen/nory.c" "$frozen/norz.c" "$frozen/P1.c" \
  -lm -o "$out/pc_model_frozen_float_reference"

"$out/pc_model_frozen_float_reference"

gcc -O3 -std=gnu11 -Wall -Wextra -Wno-unused-function \
  -DCHANNEL_MODEL_FROZEN_RANDOM=1 \
  -DCHANNEL_MODEL_PL_REFERENCE=1 \
  -DDE1SOC_MODEL_PL_PIPELINE=1 \
  -DDE1SOC_MODEL_PL_PIPELINE_EMULATE=1 \
  -I"$model" -I"$model/compat" -I"$frozen" \
  "$model/native_model_check.c" \
  "$model/uavground_port.c" \
  "$model/de1soc_vitis_compat.c" \
  "$model/random_streams_frozen.c" \
  "$frozen/randn_gen.c" "$frozen/rand_gen.c" \
  "$frozen/norx.c" "$frozen/nory.c" "$frozen/norz.c" "$frozen/P1.c" \
  -lm -o "$out/pc_model_frozen_mpl2_reference"

"$out/pc_model_frozen_mpl2_reference"
echo "PC_MODEL_REFERENCE_PASS FLOAT_H=$out/generated_h.bin FLOAT_D=$out/generated_d.bin MPL2_H=$out/generated_mpl2_h.bin MPL2_D=$out/generated_mpl2_d.bin FROZEN_FLOAT_H=$out/frozen_float_h.bin FROZEN_FLOAT_D=$out/frozen_float_d.bin FROZEN_MPL2_H=$out/frozen_mpl2_h.bin FROZEN_MPL2_D=$out/frozen_mpl2_d.bin"
