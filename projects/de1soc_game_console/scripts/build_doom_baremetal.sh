#!/usr/bin/env bash
set -euo pipefail

root=${1:-/mnt/e/FPGA_Projects/de1soc_game_console}
src="$root/software/doom_baremetal"
engine="$src/engine"
out="$src/build"
mkdir -p "$out"
rm -f "$out"/*.o "$out"/doom_baremetal.{elf,bin,map}

"$root/scripts/test_doom_exit_policy.sh" "$root"
cc -O2 -Wall -Wextra -Werror \
  "$src/doom_frame_scaler.c" "$src/test_doom_frame_scaler.c" \
  -I"$src" -o "$out/test_doom_frame_scaler"
"$out/test_doom_frame_scaler"

common=(
  -mcpu=cortex-a9 -mtune=cortex-a9 -marm -O3 -flto -fipa-pta
  -fomit-frame-pointer -ffunction-sections -fdata-sections
  -fno-stack-protector -Wall -Wextra
  -DCMAP256 -DBAREMETAL_WAD -DDOOMGENERIC_RESX=320 -DDOOMGENERIC_RESY=200
  -I"$engine"
)

objects=()
sources=(
  dummy am_map doomdef doomstat dstrings d_event d_items d_iwad d_loop
  d_main d_mode d_net f_finale f_wipe g_game hu_lib hu_stuff info
  i_cdmus i_endoom i_joystick i_scale i_sound i_system i_timer memio
  m_argv m_bbox m_cheat m_config m_controls m_fixed m_menu m_misc m_random
  p_ceilng p_doors p_enemy p_floor p_inter p_lights p_map p_maputl p_mobj
  p_plats p_pspr p_saveg p_setup p_sight p_spec p_switch p_telept p_tick
  p_user r_bsp r_data r_draw r_main r_plane r_segs r_sky r_things sha1
  sounds statdump st_lib st_stuff s_sound tables v_video wi_stuff
  w_checksum w_file w_main w_wad z_zone w_file_stdc i_input i_video
  doomgeneric
)

arm-none-eabi-gcc "${common[@]}" -c "$src/start.S" -o "$out/start.o"
objects+=("$out/start.o")
for unit in "${sources[@]}"; do
  arm-none-eabi-gcc "${common[@]}" -c "$engine/$unit.c" -o "$out/$unit.o"
  objects+=("$out/$unit.o")
done
for unit in doom_frame_scaler doomgeneric_baremetal syscalls; do
  arm-none-eabi-gcc "${common[@]}" -c "$src/$unit.c" -o "$out/$unit.o"
  objects+=("$out/$unit.o")
done
arm-none-eabi-gcc "${common[@]}" -ffreestanding -fno-builtin \
  -c "$root/software/common/usb_hid.c" -o "$out/usb_hid.o"
objects+=("$out/usb_hid.o")

arm-none-eabi-gcc -mcpu=cortex-a9 -mtune=cortex-a9 -marm -flto -nostartfiles \
  -Wl,--gc-sections -Wl,-T,"$src/doom_baremetal.ld" \
  -Wl,-Map,"$out/doom_baremetal.map" \
  "${objects[@]}" -Wl,--start-group -lc -lm -lgcc -Wl,--end-group \
  -o "$out/doom_baremetal.elf"
arm-none-eabi-objcopy -O binary "$out/doom_baremetal.elf" \
  "$out/doom_baremetal.bin"
arm-none-eabi-size "$out/doom_baremetal.elf"
sha256sum "$out/doom_baremetal.elf" "$out/doom_baremetal.bin"
