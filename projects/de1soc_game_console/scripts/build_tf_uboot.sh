#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 3 ]]; then
    echo "usage: $0 <qts-dir> <artifact-output-dir> <official-source.tar>" >&2
    exit 2
fi

qts_dir=$(realpath "$1")
artifact_dir=$(realpath -m "$2")
source_archive=$(realpath "$3")
project_root=$(cd "$(dirname "$0")/.." && pwd)
config_fragment="$project_root/software/tf_boot/uboot.config"
source_dir=/opt/codex-src/u-boot-socfpga-ACDS20.1STD-tf
build_dir=/opt/codex-build/de1soc-uboot-tf

rm -rf "$source_dir" "$build_dir"
mkdir -p "$source_dir" "$build_dir" "$artifact_dir"
tar -xf "$source_archive" -C "$source_dir"

# The vendor archive contains CRLF shell helpers. Normalize only text files in
# this disposable build tree.
while IFS= read -r text_file; do
    sed -i 's/\r$//' "$text_file"
done < <(grep -Ilr $'\r' "$source_dir")

mkdir -p "$source_dir/board/terasic/de1-soc/qts"
cp "$qts_dir"/*.h "$source_dir/board/terasic/de1-soc/qts/"
patch -d "$source_dir" -p1 \
    < "$project_root/software/tf_boot/u-boot-headless-console.patch"

make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon \
    socfpga_de1_soc_defconfig

"$source_dir/scripts/kconfig/merge_config.sh" -m -O "$build_dir" \
    "$build_dir/.config" "$config_fragment"

make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon olddefconfig

for setting in \
    CONFIG_TARGET_SOCFPGA_TERASIC_DE1_SOC=y \
    CONFIG_SPL_MMC_SUPPORT=y \
    CONFIG_MMC_DW=y \
    CONFIG_CMD_MMC=y \
    CONFIG_CMD_FAT=y \
    CONFIG_FAT_WRITE=y \
    CONFIG_CMD_TFTPBOOT=y \
    CONFIG_CMD_FPGA=y \
    CONFIG_CMD_GO=y \
    CONFIG_CMD_SOURCE=y \
    CONFIG_HASH_VERIFY=y \
    CONFIG_ENV_IS_NOWHERE=y \
    CONFIG_NULLDEV_SERIAL=y \
    CONFIG_MMC_BROKEN_CD=y \
    'CONFIG_BOOTCOMMAND="run fatscript"'
do
    grep -Fqx "$setting" "$build_dir/.config" || {
        echo "required U-Boot setting missing: $setting" >&2
        exit 1
    }
done

if grep -Fqx 'CONFIG_HW_WATCHDOG=y' "$build_dir/.config"; then
    echo "U-Boot watchdog must be disabled before entering the bare-metal console" >&2
    exit 1
fi

make -C "$source_dir" O="$build_dir" CROSS_COMPILE=arm-none-eabi- \
    HOSTCFLAGS+=-fcommon KCFLAGS=-fcommon \
    -j"$(nproc)" u-boot-with-spl.sfp tools

test -s "$build_dir/spl/u-boot-spl.sfp"
test -s "$build_dir/u-boot.img"
test -s "$build_dir/u-boot-with-spl.sfp"
test -x "$build_dir/tools/mkimage"

image_size=$(stat -c %s "$build_dir/u-boot-with-spl.sfp")
if (( image_size > 1048576 )); then
    echo "u-boot-with-spl.sfp does not fit the 1 MiB A2 partition" >&2
    exit 1
fi

cp "$build_dir/spl/u-boot-spl" \
   "$build_dir/spl/u-boot-spl.bin" \
   "$build_dir/spl/u-boot-spl.map" \
   "$build_dir/spl/u-boot-spl.sfp" \
   "$build_dir/u-boot" \
   "$build_dir/u-boot.bin" \
   "$build_dir/u-boot.img" \
   "$build_dir/u-boot.map" \
   "$build_dir/u-boot-with-spl.sfp" \
   "$build_dir/tools/mkimage" \
   "$build_dir/.config" \
   "$artifact_dir/"

for slot in 0 1 2 3; do
    dd if="$build_dir/u-boot-with-spl.sfp" \
       of="$artifact_dir/spl-slot-${slot}.sfp" \
       bs=65536 skip="$slot" count=1 status=none
    "$build_dir/tools/mkimage" -l "$artifact_dir/spl-slot-${slot}.sfp"
done

(
    cd "$artifact_dir"
    sha256sum .config mkimage spl-slot-*.sfp u-boot* > SHA256SUMS.txt
)

arm-none-eabi-size "$build_dir/spl/u-boot-spl" "$build_dir/u-boot"
echo "TF_UBOOT_BUILD_PASS bytes=$image_size"
