# C1 DDR3 calibration diagnosis

## Proven boundary

The host-visible MIG status is `0xCD`:

- C0 `init_calib_complete = 1`
- C1 `init_calib_complete = 0`
- C0/C1 `mmcm_locked = 1/1`
- C0/C1 `ui_clk_sync_rst = 0/0`
- C0/C1 AXI resets are released

C1 therefore receives its 200 MHz reference clock and leaves reset, but fails
inside DDR3 PHY training. XDMA, AXI address assignment, and the Qwen engine are
downstream of this state and cannot cause `init_calib_complete` to remain low.
The vendor reference bitstream also reproduced the C1 timeout.

## Controller comparison

C0 and C1 use the same MIG parameters:

- MT41K256M8XX-125
- 2 GiB per controller
- 72-bit physical interface, 64 data bits plus 8 ECC bits
- ECC enabled
- 200 MHz differential input clock
- 1875 ps DDR clock period
- 4:1 PHY ratio
- 15 row, 10 column, and 3 bank address bits
- DDR3 1.5 V and VCCAUX_IO 1.8 V

The channels use separate FPGA I/O banks and pins:

- C0: banks 11, 12, and 13; SYS_CLK at AH27/AH28
- C1: banks 16, 17, and 18; SYS_CLK at G25/G26

The authoritative generated configuration is:

`E:\accelerator\project_1\project_1.gen\sources_1\bd\design_1\ip\design_1_mig_7series_0_0\design_1_mig_7series_0_0\mig.prj`

An old generated file under `project_1.ip_user_files\mem_init_files\board.prj`
still describes one controller. It is not part of the accepted dual-MIG
implementation, but must not be used to regenerate the IP.

## Cause ranking

1. C1 power, termination, reset, clock/command, memory device, or PCB channel
   fault.
2. C1 pin map does not match the exact PCB revision.
3. One x8 byte lane is faulty, including the ninth ECC byte lane.
4. C1 reference clock locks the MMCM but has insufficient DDR PHY signal
   quality.
5. DDR power-up or reset-release timing is marginal.
6. Cross-clock timing methodology warnings need cleanup, but do not explain a
   single PHY failing before AXI traffic.

## Minimum diagnostic image

Build a separate C1-only image; do not replace the accepted Qwen image.

- Keep only C1 MIG and its current pins/parameters.
- Enable MIG Native Debug.
- Add ILA probes for calibration stage, failing byte lane, write leveling,
  read leveling, MMCM lock, UI reset, and calibration complete.
- Add VIO control of MIG reset so training can be repeated without rebooting
  the host.
- Add sticky MMCM-unlock, UI-clock-alive, calibration-timeout, and selectable
  reset-delay registers.

Do not probe the external high-speed DQ/DQS pins directly with ILA.

## Experiment order

1. Current parameters with C1 Native Debug: identify fail stage and byte lane.
2. C1-only with unchanged pins: separate integration from board/pin faults.
3. Repeat at DDR3-800: success indicates SI or timing margin.
4. Sweep reset release over 0.2, 1, 10, and 100 ms.
5. If debug identifies byte 8, test x64 with ECC disabled.
6. Compare cold boot with VIO-triggered recalibration.

At the failing hardware, measure C1 VDD, VTT near 0.75 V, VREF near 0.75 V,
RESET_n, differential CK, CKE, and CS. The exact root cause is not proven until
the Native Debug stage/lane result or an electrical measurement identifies it.
