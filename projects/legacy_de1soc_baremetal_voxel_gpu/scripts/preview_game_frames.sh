#!/usr/bin/env bash
# Build the HOST_PREVIEW harness and export a fixed set of gameplay frames
# as raw GPU command streams for tools/rasterize_commands.py.
set -euo pipefail

root=${1:-/mnt/c/Users/minga/Desktop/vps/de1soc_baremetal_voxel_gpu}
out=${2:-$root/tmp/preview}
host="/tmp/stage1_host_game_$$"
trap 'rm -f "$host"' EXIT

mkdir -p "$out"
gcc -O2 -DHOST_PREVIEW -o "$host" "$root/software/stage1/stage1.c"

run() {
    local name=$1
    shift
    "$host" "$out/$name.bin" "$@"
}

run spawn
run walk 1:30
run backward 2:30
run turn_left 4:40
run turn_right 8:40
run fire 13:6
run use 2c:6

ls -l "$out"
