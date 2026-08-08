#!/usr/bin/env bash
set -euo pipefail

root=${1:-/mnt/e/FPGA_Projects/de1soc_game_console}
out="$root/software/doom_baremetal/build/doom_exit_policy_test"

mkdir -p "$(dirname "$out")"
cc -std=c11 -O2 -Wall -Wextra -Werror \
  -I"$root/software/doom_baremetal" \
  "$root/software/doom_baremetal/test_doom_exit_policy.c" \
  -o "$out"
"$out"
