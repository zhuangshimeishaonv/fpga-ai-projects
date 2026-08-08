# Hardware validation - 2026-07-30

## Scope

- Board: DE1-SoC, Cyclone V `5CSEMA5F31C6`
- Tool: Quartus Prime Lite 25.1
- Display mode: 640x480 RGB565, VGA
- NPU fabric clock: HPS user0, 80 MHz
- GPU fabric clock: HPS user1, 100 MHz
- VGA pixel clock: 25 MHz (800x525 totals, 59.52 Hz)
- Deployment: USB-Blaster JTAG through remote host
- Persistence: volatile only; no SD/MMC or flash access

The earlier game-console and standalone NPU projects were not modified. Only
the GPU RTL was reused in this new project.

## Build result

Quartus full compilation completed with zero errors:

| Resource | Used | Available | Utilization |
|---|---:|---:|---:|
| ALMs | 21,183 | 32,070 | 66% |
| Registers | 19,267 | - | - |
| Block memory bits | 2,856,160 | 4,065,280 | 70% |
| RAM blocks | 382 | 397 | 96% |
| DSP blocks | 71 | 87 | 82% |

Worst named-clock timing across all analyzed corners:

| Check | Slack |
|---|---:|
| Setup | +0.815 ns |
| Hold | +0.034 ns |

The clock report confirms a 12.500 ns HPS user0 NPU clock, a 10.000 ns HPS
user1 GPU clock, and a 40.000 ns VGA pixel-clock constraint. The RTL clock
test independently measured 25 MHz.

## Hardware clock correction

The first dual-clock SOF was timed correctly, but the initially deployed HPS
software handoff still programmed `S2FUSER1CLK_CNT=511`. With the 1 GHz
peripheral PLL, that produced only 1.953125 MHz on user1 and approximately
0.488 MHz after the VGA divide-by-four. A correct 100 MHz user1 clock requires
`S2FUSER1CLK_CNT=9`.

The handoff generator now has an exact content gate for this value. After
rebuilding the OCRAM DDR initializer and redeploying, the GPU reported 1,785
frames instead of 35 over the comparable deployment interval. This 51-fold
increase agrees with the clock correction, while the GPU fault register
remained zero.

## JTAG-only DDR initialization

The current Platform Designer HPS handoff generated the PLL, IOCSR, pinmux,
and SDRAM parameters for `software/ddr_init`. The binary was loaded into OCRAM
at `0xFFFF0000`, calibrated DDR, probed address `0x00200000`, then released the
FPGA bridges.

Observed gates:

```text
DDR_INIT_MAILBOX magic=0x44445249 status=0x600D600D detail=0x00200000
FPGA_BRIDGE_PREFLIGHT gpu=0x56475833 npu=0x4E504431
caps=0x030A0A1E peak=30
JTAG_ONLY_DDR_INIT_PASS
```

## Inference and VGA result

The model and runtime both passed JTAG read-back verification. The ARM
scheduler completed all 85 scheduled graph operations and reported:

```text
YOLOV5_PROGRESS stage=4 layer=84 detections=5
cycles=33543232 error=0x00000000
YOLOV5_GPU id=0x56475833 fault=0x00000000
front=0x20000000 frames=1785
YOLOV5_FPGA_INFERENCE_DISPLAY_PASS
REMOTE_YOLOV5_DEPLOYMENT_PASS
```

The five detections are four `PERSON` boxes and one `BUS` box. The framebuffer
is exactly 614,400 bytes (`640 * 480 * 2`). The gray side area is intentional
letterbox padding for the square model input.

## Artifact identities

```text
FAE9AD4BF7A8911FF6C0FD64C4BE023B72987E4108ACD1892E0D9EEF8E1EBE9F  yolov5_display.sof
683B786715277616029D292569AEF518F004B1FCBEBF2545D106DF2ABF9863BA  ddr_init.bin
AE79CF23243C6717F90EDD3D6FFADB29D85868BB1CAAC14627948334B751A0B1  runtime.bin
9C41C138927806D87286C24DDCD132A3DEA5940702411BB8BBE1240D81BEBD70  yolov5n_int8.bin
AFDCF63F5102A4604AB77F4AD19A854260A13393523569AA2C9BC7949BF80038  final_frame.rgb565
A6BC301F365C7A04165E90BB8E271226B0092FC3C188B796BBAA7DA3152E9F2E  final_frame.png
```

The corrected SOF and DDR initializer were programmed through USB-Blaster,
then the complete inference/display flow was executed through JTAG. No SD/MMC
or flash was used.

## Next step

The functional gate is complete. The next performance iteration should enable
safe ARM caches with explicit FPGA/CPU cache maintenance, move im2col and
remaining graph operators into FPGA streaming blocks, and refine overlapping
label placement in the 640x480 overlay.
