#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 5 ]]; then
    echo "usage: $0 <fresh-qts-dir> <stage0-c> <artifact-output-dir> <official-source.tar> <build-id>" >&2
    exit 2
fi

qts_dir=$1
stage0_c=$2
artifact_dir=$3
source_archive=$4
build_id=$5
source_dir=/opt/codex-src/u-boot-socfpga-ACDS20.1STD-archive
build_dir="/opt/codex-build/de1soc-ddr-stage0-${build_id}"

if [[ ! -f "$source_dir/Makefile" ]]; then
    mkdir -p "$source_dir" /opt/codex-build
    tar -xf "$source_archive" -C "$source_dir"
fi

# Normalize only the disposable WSL copy of the vendor source package.
if [[ ! -f "$source_dir/.lf-normalized" ]]; then
    while IFS= read -r text_file; do
        sed -i 's/\r$//' "$text_file"
    done < <(grep -Ilr $'\r' "$source_dir")
    touch "$source_dir/.lf-normalized"
fi

mkdir -p "$source_dir/board/terasic/de1-soc/qts"
cp "$qts_dir"/*.h "$source_dir/board/terasic/de1-soc/qts/"

# Replace the entry point only in the disposable WSL source copy.  All clock,
# IOCSR and DDR implementation files remain the exact official tag sources.
cp "$stage0_c" "$source_dir/arch/arm/mach-socfpga/spl_gen5.c"

make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon \
    socfpga_de1_soc_defconfig
sed -i 's/^CONFIG_FIT=y$/# CONFIG_FIT is not set/' "$build_dir/.config"
make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon olddefconfig
make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon \
    -j8 spl/u-boot-spl

mkdir -p "$artifact_dir"
cp "$build_dir/spl/u-boot-spl" "$artifact_dir/ddr_stage0.elf"
cp "$build_dir/spl/u-boot-spl.bin" "$artifact_dir/ddr_stage0.bin"
cp "$build_dir/spl/u-boot-spl.map" "$artifact_dir/ddr_stage0.map"

arm-none-eabi-size "$artifact_dir/ddr_stage0.elf"
arm-none-eabi-objdump -h "$artifact_dir/ddr_stage0.elf"
sha256sum "$artifact_dir/ddr_stage0.elf" "$artifact_dir/ddr_stage0.bin"
