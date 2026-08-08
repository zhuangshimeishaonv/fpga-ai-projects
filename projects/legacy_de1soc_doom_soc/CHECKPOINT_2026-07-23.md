# DE1-SoC Doom/Linux checkpoint — 2026-07-23 00:33 CST

## Verified today

- Remote Windows host: `192.168.1.143`, SSH user `viva`.
- USB-Blaster/JTAG chain is healthy:
  - HPS: `0x4BA00477` (`SOCVHPS`)
  - FPGA: `0x02D120DD` (Cyclone V)
- The corrected Cortex-A9 SPL reaches `board_init_r`.
- HPS DDR initialized successfully. A save/write/read/restore smoke test at
  `0x02000000` read back `0xD00DFEED`.
- The previous SPL panic was identified exactly as `No serial driver found`.
  `clock-frequency = <100000000>;` was added to the DE1-SoC UART0 DT node.
- Corrected SPL:
  - `build/soceds20.1/u-boot-socfpga-20.1-lf/spl/u-boot-spl-dtb.bin`
  - size: 62,182 bytes
  - SHA-256: `9A3B17D4EF46B58EDCF23DC659DA71F789E967D6995DC99DF89F146F75B7B1CA`
- Corrected combined SFP was built as
  `build/soceds20.1/release/u-boot-with-spl-doomgpu-uart-fixed.sfp`.
- Original U-Boot payload was loaded and verified at `0x01000040`. It relocated
  into high DDR (`PC 0x3ff9d164`, MMU/cache enabled), but did not automatically
  boot Linux; no board SSH address appeared.

## Board/card state

- Do not assume board IP is `192.168.1.3`; it did not answer after this test.
- TF partition 3 still contains the earlier broken experimental boot image.
- A verified original partition-3 backup exists at:
  `build/soceds20.1/mmcblk0p3-preloader.img`
  - size: 1,048,576 bytes
  - MD5: `5988cedb44887de247038f1cbea946e7`
  - CRC32: `160e3ffa`
- No restore write was performed tonight.

## Resume next time

1. Confirm remote host/JTAG availability; do not ask for UART (USB-Blaster only).
2. Run the corrected SPL through `scripts/jtag_halt_after_ddr.cfg` and confirm
   `DDR_SMOKE_TEST_PASS`.
3. Finish/package `build/soceds20.1/release/restore_original_p3.cmd` as a U-Boot
   script, temporarily serve it plus `mmcblk0p3-preloader.img` over TFTP.
4. JTAG-load the existing patched `u-boot-autoprovision.bin`, which can fetch and
   execute the restore script without a serial cable.
5. Restore only MMC partition 3, read it back, require CRC32 `160e3ffa`, then reset.
6. Discover the board IP on `192.168.1.0/24`, SSH with
   `de1soc_linux_deploy/build/access/de1soc_root_rsa`, and restore/verify the old
   FAT boot files before testing the new persistent DoomGPU image.

## Important scripts

- `scripts/jtag_halt_after_ddr.cfg`
- `scripts/jtag_start_original_uboot.cfg`
- `scripts/jtag_inspect_hps.cfg`
- `scripts/jtag_trace_spl_failure.cfg`
- `build/soceds20.1/release/restore_original_p3.cmd`
# Clean TF rebuild completed (2026-07-23 08:38 CST)

- Rewrote the full 1,945,317,376-byte official Terasic `DE1_SoC_FB.img` to the on-board TF card through JTAG-booted U-Boot and direct HPS Ethernet TFTP.
- Partition layout is the image's original MBR: FAT32, ext3 rootfs, and Cyclone V BootROM type `0xA2` preloader partition.
- Chunk 0 was read back and CRC checked. Per user request, chunks 1-57 used fast write-only mode.
- A host outage interrupted chunk 33; resumed exactly at sector `0x210000` and completed chunks 33-57.
- Completion proof: TFTP request and successful delivery of `provision_pass.marker`.
- Reapplied the 22-sector SSH/network overlay; completion proof: `root_patch_pass.marker`.
- Linux boots autonomously from TF. Verified over SSH:
  - Linux `3.12.0-00307-g507abb4-dirty`, ARMv7, two CPUs, Altera SOCFPGA.
  - Root filesystem `/dev/root`, ext3 read/write.
  - HPS Ethernet `eth0` at `192.168.1.3`.
  - HPS USB host enumerates hub `0424:2512` and device `1a2c:8fff`.
  - `/dev/fb0`: 1024x768, 32 bpp.
  - 3 MiB color-bar frame written successfully to `/dev/fb0`.
- Remote Windows wired NIC: `192.168.50.1/24` for provisioning and `192.168.1.2/24` plus host route to board `192.168.1.3/32` for SSH. Wi-Fi remains `192.168.1.143`.

