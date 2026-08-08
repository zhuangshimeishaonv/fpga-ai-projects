#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 4 ]]; then
    echo "usage: $0 <project-root> <official-source.tar> <qts-dir> <output-dir>" >&2
    exit 2
fi

root=$(realpath "$1")
source_archive=$(realpath "$2")
qts_dir=$(realpath "$3")
output_dir=$(realpath -m "$4")
source_dir=/opt/codex-src/u-boot-socfpga-ACDS20.1STD-archive
build_dir=/opt/codex-build/de1soc-tf-network-flasher

if [[ ! -f "$source_dir/Makefile" ]]; then
    mkdir -p "$source_dir" /opt/codex-build
    tar -xf "$source_archive" -C "$source_dir"
fi

if [[ ! -f "$source_dir/.lf-normalized" ]]; then
    while IFS= read -r text_file; do
        sed -i 's/\r$//' "$text_file"
    done < <(grep -Ilr $'\r' "$source_dir")
    touch "$source_dir/.lf-normalized"
fi

mkdir -p "$source_dir/board/terasic/de1-soc/qts"
cp "$qts_dir"/*.h "$source_dir/board/terasic/de1-soc/qts/"
cp "$root/software/tf_flasher/stage0_tf_flasher.c" \
    "$source_dir/arch/arm/mach-socfpga/spl_gen5.c"
cp "$root/software/tf_flasher/tf_flasher.c" \
    "$source_dir/arch/arm/mach-socfpga/tf_flasher.c"

makefile="$source_dir/arch/arm/mach-socfpga/Makefile"
sed -i '/^obj-y += tf_flasher.o$/d' "$makefile"
printf '\nobj-y += tf_flasher.o\n' >> "$makefile"

rm -rf "$build_dir"
make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon socfpga_de1_soc_defconfig
sed -i 's/^CONFIG_FIT=y$/# CONFIG_FIT is not set/' "$build_dir/.config"
if grep -q '^# CONFIG_SPL_MMC_WRITE is not set$' "$build_dir/.config"; then
    sed -i 's/^# CONFIG_SPL_MMC_WRITE is not set$/CONFIG_SPL_MMC_WRITE=y/' \
        "$build_dir/.config"
else
    printf '\nCONFIG_SPL_MMC_WRITE=y\n' >> "$build_dir/.config"
fi
make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon olddefconfig
make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon -j8 spl/u-boot-spl

mkdir -p "$output_dir"
cp "$build_dir/spl/u-boot-spl" "$output_dir/tf_flasher.elf"
cp "$build_dir/spl/u-boot-spl.bin" "$output_dir/tf_flasher.bin"
cp "$build_dir/spl/u-boot-spl.map" "$output_dir/tf_flasher.map"
cp "$build_dir/.config" "$output_dir/tf_flasher.config"

bytes=$(stat -c %s "$output_dir/tf_flasher.bin")
if (( bytes > 65536 )); then
    echo "TF flasher exceeds Cyclone V OCRAM/SPL 64 KiB slot: $bytes" >&2
    exit 1
fi

arm-none-eabi-size "$output_dir/tf_flasher.elf"
sha256sum "$output_dir/tf_flasher.elf" "$output_dir/tf_flasher.bin"
echo "TF_FLASHER_BUILD_PASS bytes=$bytes output=$output_dir"
