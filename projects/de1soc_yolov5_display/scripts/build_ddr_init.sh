#!/usr/bin/env bash
set -euo pipefail

project=/mnt/e/FPGA_Projects/de1soc_yolov5_display
qts_dir="$project/software/ddr_init/qts"
entry="$project/software/ddr_init/ddr_init.c"
artifact_dir="$project/software/ddr_init/build"
archive=/mnt/e/FPGA_Projects/de1soc_game_console/official_sources/u-boot-socfpga-ACDS20.1STD.tar
source_dir=/opt/codex-src/u-boot-socfpga-ACDS20.1STD-yolov5-display
build_dir=/opt/codex-build/de1soc-yolov5-display-ddr-init

if [[ ! -f "$source_dir/Makefile" ]]; then
    mkdir -p "$source_dir" /opt/codex-build
    tar -xf "$archive" -C "$source_dir"
fi
if [[ ! -f "$source_dir/.lf-normalized" ]]; then
    while IFS= read -r text_file; do
        sed -i 's/\r$//' "$text_file"
    done < <(grep -Ilr $'\r' "$source_dir")
    touch "$source_dir/.lf-normalized"
fi

mkdir -p "$source_dir/board/terasic/de1-soc/qts"
cp "$qts_dir"/*.h "$source_dir/board/terasic/de1-soc/qts/"
cp "$entry" "$source_dir/arch/arm/mach-socfpga/spl_gen5.c"

make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon socfpga_de1_soc_defconfig
sed -i 's/^CONFIG_FIT=y$/# CONFIG_FIT is not set/' "$build_dir/.config"
make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon olddefconfig
make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon -j8 spl/u-boot-spl

mkdir -p "$artifact_dir"
cp "$build_dir/spl/u-boot-spl" "$artifact_dir/ddr_init.elf"
cp "$build_dir/spl/u-boot-spl.bin" "$artifact_dir/ddr_init.bin"
cp "$build_dir/spl/u-boot-spl.map" "$artifact_dir/ddr_init.map"
arm-none-eabi-size "$artifact_dir/ddr_init.elf"
sha256sum "$artifact_dir/ddr_init.elf" "$artifact_dir/ddr_init.bin"
echo DDR_INIT_BUILD_PASS
