#!/usr/bin/env bash
set -euo pipefail

root=${1:-/mnt/e/FPGA_Projects/de1soc_game_console}
src="$root/software/game_console"
out="$src/build"
assets="$root/art/fighter97_v2/generated"
ultra_assets="$root/art/ultraman_v2/generated"
imagen_assets="$root/art/imagen_games_v2/generated"
mkdir -p "$out"
rm -f "$out"/game_console.{elf,bin,map} "$out"/*.o \
      "$out"/game_console_preview "$out"/*.ppm

for asset in sunset_stage.rgb565 kai_ren.fspr ryu_kage.fspr; do
  test -s "$assets/$asset"
  cp "$assets/$asset" "$out/$asset"
done
for asset in harbor_city_stage.rgb565 ultra_nova.fspr kaiju.fspr; do
  test -s "$ultra_assets/$asset"
  cp "$ultra_assets/$asset" "$out/$asset"
done
for asset in mushroom_stage.rgb565 mushroom_hero.fspr \
             mushroom_enemy.fspr grand_prix_stage.rgb565 \
             grand_prix_cars.fspr; do
  test -s "$imagen_assets/$asset"
  cp "$imagen_assets/$asset" "$out/$asset"
done

flags=(
  -mcpu=cortex-a9 -marm -O2 -ffreestanding -fno-builtin
  -fno-stack-protector -ffunction-sections -fdata-sections
  -Wall -Wextra -Werror
)
arm-none-eabi-gcc "${flags[@]}" -c "$src/start.S" -o "$out/start.o"
arm-none-eabi-gcc "${flags[@]}" -c "$src/game_console.c" \
  -o "$out/game_console.o"
arm-none-eabi-gcc "${flags[@]}" -c "$root/software/common/usb_hid.c" \
  -o "$out/usb_hid.o"
(
  cd "$assets"
  arm-none-eabi-objcopy -I binary -O elf32-littlearm -B arm \
    --rename-section .data=.rodata,alloc,load,readonly,data,contents \
    sunset_stage.rgb565 "$out/fighter_stage_asset.o"
  arm-none-eabi-objcopy -I binary -O elf32-littlearm -B arm \
    --rename-section .data=.rodata,alloc,load,readonly,data,contents \
    kai_ren.fspr "$out/kai_ren_asset.o"
  arm-none-eabi-objcopy -I binary -O elf32-littlearm -B arm \
    --rename-section .data=.rodata,alloc,load,readonly,data,contents \
    ryu_kage.fspr "$out/ryu_kage_asset.o"
)
(
  cd "$ultra_assets"
  arm-none-eabi-objcopy -I binary -O elf32-littlearm -B arm \
    --rename-section .data=.rodata,alloc,load,readonly,data,contents \
    harbor_city_stage.rgb565 "$out/ultra_stage_asset.o"
  arm-none-eabi-objcopy -I binary -O elf32-littlearm -B arm \
    --rename-section .data=.rodata,alloc,load,readonly,data,contents \
    ultra_nova.fspr "$out/ultra_nova_asset.o"
  arm-none-eabi-objcopy -I binary -O elf32-littlearm -B arm \
    --rename-section .data=.rodata,alloc,load,readonly,data,contents \
    kaiju.fspr "$out/kaiju_asset.o"
)
(
  cd "$imagen_assets"
  arm-none-eabi-objcopy -I binary -O elf32-littlearm -B arm \
    --rename-section .data=.rodata,alloc,load,readonly,data,contents \
    mushroom_stage.rgb565 "$out/mushroom_stage_asset.o"
  arm-none-eabi-objcopy -I binary -O elf32-littlearm -B arm \
    --rename-section .data=.rodata,alloc,load,readonly,data,contents \
    mushroom_hero.fspr "$out/mushroom_hero_asset.o"
  arm-none-eabi-objcopy -I binary -O elf32-littlearm -B arm \
    --rename-section .data=.rodata,alloc,load,readonly,data,contents \
    mushroom_enemy.fspr "$out/mushroom_enemy_asset.o"
  arm-none-eabi-objcopy -I binary -O elf32-littlearm -B arm \
    --rename-section .data=.rodata,alloc,load,readonly,data,contents \
    grand_prix_stage.rgb565 "$out/grand_prix_stage_asset.o"
  arm-none-eabi-objcopy -I binary -O elf32-littlearm -B arm \
    --rename-section .data=.rodata,alloc,load,readonly,data,contents \
    grand_prix_cars.fspr "$out/grand_prix_cars_asset.o"
)
arm-none-eabi-gcc -mcpu=cortex-a9 -marm -nostdlib \
  -Wl,--gc-sections -Wl,-T,"$src/game_console.ld" \
  -Wl,-Map,"$out/game_console.map" \
  "$out/start.o" "$out/game_console.o" "$out/usb_hid.o" \
  "$out/fighter_stage_asset.o" "$out/kai_ren_asset.o" \
  "$out/ryu_kage_asset.o" "$out/ultra_stage_asset.o" \
  "$out/ultra_nova_asset.o" "$out/kaiju_asset.o" \
  "$out/mushroom_stage_asset.o" "$out/mushroom_hero_asset.o" \
  "$out/mushroom_enemy_asset.o" "$out/grand_prix_stage_asset.o" \
  "$out/grand_prix_cars_asset.o" -lgcc \
  -o "$out/game_console.elf"
arm-none-eabi-objcopy -O binary "$out/game_console.elf" \
  "$out/game_console.bin"
arm-none-eabi-size "$out/game_console.elf"
sha256sum "$out/game_console.elf" "$out/game_console.bin"

cc -O2 -Wall -Wextra -Werror -DHOST_PREVIEW \
  "$src/game_console.c" -o "$out/game_console_preview"
(
  cd "$out"
  ./game_console_preview menu.ppm 0
  ./game_console_preview fighter97.ppm fighter
  ./game_console_preview turbo_kart.ppm kart
  ./game_console_preview ultraman_arena.ppm ultraman
  ./game_console_preview mushroom_quest.ppm platform
  ./game_console_preview nova_grand_prix.ppm grandprix
  ./game_console_preview --selftest
)
sha256sum "$out"/*.ppm
