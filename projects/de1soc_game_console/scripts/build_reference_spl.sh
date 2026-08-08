#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 3 ]]; then
    echo "usage: $0 <fresh-qts-dir> <artifact-output-dir> <official-source.tar>" >&2
    exit 2
fi

qts_dir=$1
artifact_dir=$2
source_archive=$3
source_dir=/opt/codex-src/u-boot-socfpga-ACDS20.1STD-archive
build_dir=/opt/codex-build/de1soc-uboot-ref-v2

if [[ ! -d "$source_dir/.git" ]]; then
    mkdir -p /opt/codex-src /opt/codex-build
    if [[ ! -f "$source_dir/Makefile" ]]; then
        mkdir -p "$source_dir"
        tar -xf "$source_archive" -C "$source_dir"
    fi
fi

# The Altera ACDS20.1 tag contains CRLF shell helpers.  Normalize only files
# that grep classifies as text, and only in this disposable WSL build copy.
if [[ ! -f "$source_dir/.lf-normalized" ]]; then
    while IFS= read -r text_file; do
        sed -i 's/\r$//' "$text_file"
    done < <(grep -Ilr $'\r' "$source_dir")
    touch "$source_dir/.lf-normalized"
fi

mkdir -p "$source_dir/board/terasic/de1-soc/qts"
cp "$qts_dir"/*.h "$source_dir/board/terasic/de1-soc/qts/"

make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon \
    socfpga_de1_soc_defconfig
# This build is only a DDR/clock configuration compile oracle.  Disable FIT
# host tools; this vendor tag's image-host linkage is inconsistent when FIT
# signatures are off and is unrelated to the Gen5 DDR initialization path.
sed -i 's/^CONFIG_FIT=y$/# CONFIG_FIT is not set/' "$build_dir/.config"
make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon olddefconfig
make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon \
    -j8 spl/u-boot-spl

mkdir -p "$artifact_dir/spl"
cp "$build_dir/spl/u-boot-spl" \
   "$build_dir/spl/u-boot-spl.bin" \
   "$build_dir/spl/u-boot-spl.map" \
   "$artifact_dir/spl/"

arm-none-eabi-size "$build_dir/spl/u-boot-spl"
