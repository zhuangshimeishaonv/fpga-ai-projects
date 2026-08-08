#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 3 ]]; then
    echo "usage: $0 <u-boot-with-spl.sfp> <system-dir> <output.img>" >&2
    exit 2
fi

boot_payload=$(realpath "$1")
system_dir=$(realpath "$2")
output_image=$(realpath -m "$3")

sector_size=512
image_sectors=524288       # 256 MiB
a2_start=2048             # 1 MiB alignment
a2_sectors=2048           # 1 MiB Cyclone V boot partition
fat_start=32768           # 16 MiB alignment
fat_sectors=$((image_sectors - fat_start))

required_files=(
    U-BOOT.SCR
    GPU_A.RBF
    MENU_A.BIN
    DOOM_A.BIN
    VOXEL_A.BIN
    FREEDOOM.WAD
)

for path in "$boot_payload" "${required_files[@]/#/$system_dir/}"; do
    [[ -s "$path" ]] || {
        echo "missing or empty input: $path" >&2
        exit 1
    }
done

payload_size=$(stat -c %s "$boot_payload")
if (( payload_size > a2_sectors * sector_size )); then
    echo "boot payload is larger than the A2 partition" >&2
    exit 1
fi

mkdir -p "$(dirname "$output_image")"
rm -f "$output_image"
truncate -s $((image_sectors * sector_size)) "$output_image"

sfdisk "$output_image" <<EOF
label: dos
unit: sectors

1 : start=$fat_start, size=$fat_sectors, type=c
3 : start=$a2_start, size=$a2_sectors, type=a2
EOF

dd if="$boot_payload" of="$output_image" bs=$sector_size seek=$a2_start \
    conv=notrunc status=none

loop_device=""
mount_dir=$(mktemp -d)
cleanup() {
    if mountpoint -q "$mount_dir"; then
        umount "$mount_dir"
    fi
    if [[ -n "$loop_device" ]]; then
        losetup -d "$loop_device" 2>/dev/null || true
    fi
    rmdir "$mount_dir" 2>/dev/null || true
}
trap cleanup EXIT

loop_device=$(losetup --find --show \
    --offset $((fat_start * sector_size)) \
    --sizelimit $((fat_sectors * sector_size)) \
    "$output_image")
mkfs.vfat -F 32 -S "$sector_size" -n DE1GAME "$loop_device"
mount "$loop_device" "$mount_dir"

for name in "${required_files[@]}"; do
    cp "$system_dir/$name" "$mount_dir/$name"
done

(
    cd "$mount_dir"
    sha256sum "${required_files[@]}" > SYSTEM.SHA
)
cat > "$mount_dir/README.TXT" <<'EOF'
DE1-SoC bare-metal game console

The immutable factory slot uses files ending in _A.
Normal boot is fully local and does not wait for Ethernet.
To request a one-shot network update, create an empty UPDATE.EN file in the
FAT root. U-Boot will then check 192.168.1.2 for de1soc/UPDATE.SCR.
A verified network update is installed into slot B and committed last.
If slot B is absent, incomplete, or corrupt, boot automatically uses slot A.
EOF
sync
umount "$mount_dir"

fsck.vfat -n "$loop_device"
mount -o ro "$loop_device" "$mount_dir"
(
    cd "$mount_dir"
    sha256sum -c SYSTEM.SHA
)
umount "$mount_dir"
losetup -d "$loop_device"
loop_device=""

dd if="$output_image" of="$output_image.a2.readback" \
    bs=$sector_size skip=$a2_start count=$a2_sectors status=none
cmp -n "$payload_size" "$boot_payload" "$output_image.a2.readback"
rm -f "$output_image.a2.readback"

sfdisk --dump "$output_image" > "$output_image.sfdisk"
sha256sum "$output_image" > "$output_image.sha256"
echo "TF_IMAGE_BUILD_PASS image=$output_image bytes=$(stat -c %s "$output_image")"
