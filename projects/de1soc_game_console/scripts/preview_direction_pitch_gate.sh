#!/usr/bin/env bash
# ABI v2 input gate: export host-preview frames proving the four physical
# pushbutton actions and two chord actions behave deterministically.
set -euo pipefail

root=${1:-/mnt/e/FPGA_Projects/de1soc_game_console}
out=${2:-$root/tmp/preview}
host="/tmp/stage1_host_gate_$$"
trap 'rm -f "$host"' EXIT

mkdir -p "$out"
gcc -O2 -DHOST_PREVIEW -o "$host" "$root/software/stage1/stage1.c"
"$host" --selftest

run() {
    local name=$1
    shift
    echo "== $name"
    "$host" "$out/$name.bin" "$@"
}

run forward 1:30
run backward 2:40
run turn_left 4:40
run turn_right 8:40
run fire 13:2
run use 2c:2
run look_up 5:12
run look_down a:12
run jump 9:1
run next_block 6:1
