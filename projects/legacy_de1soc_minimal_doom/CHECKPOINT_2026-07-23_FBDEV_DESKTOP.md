# DE1-SoC DoomGPU desktop checkpoint — 2026-07-23

## Final target

- DE1-SoC Rev.H, hard Cortex-A9 HPS; no Nios.
- Fresh TF-card Linux image built locally, then uploaded to remote Windows host over SSH.
- One DoomGPU platform device and one kernel driver exposing:
  - `/dev/fb0` for Linux console and the lightweight framebuffer desktop.
  - `/dev/doomgpu` for validated accelerated Doom commands.
- VGA, USB keyboard/mouse, HPS Ethernet, SSH and Doom.
- Compact but complete system, not a Doom-only appliance.

## Proven hardware facts

- VGA DAC/pins/cable/display are good: `de1_soc_vga_cube/output_files/vga_cube.sof`
  produced a visible test image on the real board.
- HPS and lightweight bridge are good: with the production SOF loaded, ARM read
  DoomGPU ID `0x44475055` and sysid `0x44504731`.
- Production design hierarchy is correct:
  `doomgpu_de1soc_top -> soc_system -> doomgpu_platform_component`.
- Production artifacts:
  - `D:\CodexBuild\de1soc_doom\quartus_production_251\output_files\de1soc_doom.sof`
  - `D:\CodexBuild\de1soc_doom\quartus_production_251\output_files\de1soc_doom.rbf`
- Root cause of the previous black screen is now concrete: Linux wrote DDR while
  VGA reads DoomGPU's mixed-clock M10K framebuffer mirror. CPU framebuffer writes
  did not automatically populate that mirror.

## Driver work completed

Modified:

- `C:\Users\minga\Desktop\vps\de1soc_doom_soc\linux\driver\doomgpu_drv.c`
- `C:\Users\minga\Desktop\vps\de1soc_doom_soc\linux\Makefile`

Implemented:

- Standard 320x200x8 pseudocolor fbdev registration (`/dev/fb0`).
- `FBIOPUTCMAP` palette path into DoomGPU palette CSRs.
- mmap of the coherent front buffer.
- 30 Hz fbdev refresh: copy DDR front buffer to staging, then issue a DoomGPU
  `COPY_RECT` staging-to-front command. GPU writes therefore update both DDR and
  the M10K VGA scanout mirror.
- Refresh yields while `/dev/doomgpu` is exclusively open, so accelerated Doom
  commands and desktop refresh cannot collide.
- Driver starts GPU at probe and automatically restarts framebuffer service after
  an accelerated client closes.

Local ARM module compilation succeeded with Linaro GCC 4.8.2:

- `C:\Users\minga\Desktop\vps\de1soc_doom_soc\linux\doomgpu.ko`

The module build needs explicit `-marm -march=armv7-a` in the external-module
Makefile because the old Linux 3.12 cc-option probe is unreliable under MSYS2.

## Local toolchain

- ARM Linux GCC:
  `C:\Users\minga\Desktop\vps\de1soc_doom_soc\build\linux-3.12\toolchain\gcc-linaro-arm-linux-gnueabihf-4.8-2013.08_win32\bin`
- MSYS2:
  `C:\Users\minga\Desktop\vps\de1soc_doom_soc\build\linux-3.12\msys64`
- Kernel tree/config:
  `C:\Users\minga\Desktop\vps\de1soc_doom_soc\build\linux-3.12\linux-socfpga-507abb469931ebf60cc12b48dbd13611c11d2af3`
- Zig 0.13 zip downloaded under `de1soc_minimal_doom/tools`; extraction was
  interrupted/corrupt and is not currently needed because the Linaro Linux
  compiler is present.

## Userspace sources downloaded

- BusyBox 1.36.1: `de1soc_minimal_doom/src/busybox`
- Dropbear 2024.86: `de1soc_minimal_doom/src/dropbear`
- DoomGeneric: `de1soc_minimal_doom/src/doomgeneric`

The DoomGeneric Linux-VT backend was modified to send its 256-color Doom palette
through `FBIOPUTCMAP`; intended compile mode is `CMAP256`, 320x200.

## Current blocker / exact resume point

BusyBox source was checked out with CRLF; all tracked text files were mechanically
converted to LF. Kconfig then worked. The build reached target compilation but
MSYS2 host process `applets/applets.o` ended with error 139. No build is currently
running.

Resume by diagnosing the error-139 host step. Likely fastest approaches:

1. Re-run BusyBox with `make -j1 V=1` to capture the exact crashing command.
2. If MSYS host helper remains unstable, compile a smaller fixed BusyBox config
   or use the already available Zig/Linaro compiler for a minimal init/userland.
3. Build Dropbear static, the lightweight framebuffer desktop, DoomGeneric and a
   FreeDoom WAD.
4. Build a clean ext2/ext4 root partition and assemble the full TF image with the
   existing local SPL/U-Boot, kernel/DTB and production RBF.
5. Offline-check partitions and hashes, then SSH only final artifacts to
   `viva@192.168.1.143` using
   `C:\Users\minga\.ssh\id_ed25519_codex_192_168_1_143`.

## Remote/board access retained

- Remote Windows host: `192.168.1.143`, user `viva`, password `1937`.
- Board prior address: `192.168.1.3`; it may change after reboot.
- Board root password previously set to `1937`.
- Board root key:
  `C:\Users\minga\Desktop\vps\de1soc_linux_deploy\build\access\de1soc_root_rsa`.
- User does not want UART and does not want Computer Use; USB-Blaster only for
  JTAG/FPGA programming.

## 12:09 hardware boot test and corrected image

- The original-preloader image boots the Cortex-A9 Linux kernel; Ethernet
  responds at `192.168.1.3`.
- JTAG proved Linux 3.12 leaves `RSTMGR.BRGMODRST=0x00000007`, so all FPGA
  bridges are reset after Linux starts. Qsys access then data-aborts, directly
  explaining the black VGA output.
- `doomgpu_drv.c` now performs the complete Cyclone V bridge sequence before
  its first CSR access. It parks both Cortex-A9 CPUs with `stop_machine()`,
  applies F2SDRAM static configuration from one warmed I-cache line, releases
  bridge resets, and enables the L3 remap.
- Removed fb helper references not exported by this Linux 3.12 kernel.
- Rebuilt Dropbear dynamically and included hard-float glibc/NSS libraries,
  fixing the static-glibc `getpwnam()` failure that rejected password and key
  authentication. A direct-link recovery shell is also available on TCP 2323.
- Final image: `image/DE1SOC_DOOM_DESKTOP_FIXED.img`
  - size: 209715200 bytes
  - SHA256:
    `22D8520F6D5528DCF47898D31ABDCB6A6F0132DC9E933DFC554A176A773BBA1E`
