# DE1-SoC UAV Channel Simulator

Independent Quartus implementation of the original
`E:\UAV_Channel_Simulator_Package` channel simulator for the pre-Rev.F
DE1-SoC (`5CSEMA5F31C6`). The original Vivado, VexRiscv and MATLAB project is
treated as read-only.

The design boots without Linux:

1. JTAG programs `channel_simulator.sof`.
2. a small OCRAM Stage0 configures HPS clocks, pin mux, DDR and bridges;
3. JTAG loads the bare-metal runtime to HPS DDR at `0x06800000`;
4. the Cortex-A9 runs Ethernet/I2C/control while PL performs ADC capture,
   fixed-point channel convolution, model primitives and VGA scanout.

Key implemented datapaths:

- 40-lane, 80-path complex channel convolution at a 200 MHz PL clock:
  two path groups per real Q1.15 input, target throughput 100 MS/s;
- 1024-sample history, 48-bit accumulation, symmetric rounding and Q1.15
  saturation;
- 128-bit F2SDRAM DMA with input/output FIFOs and continuous 41-snapshot
  hardware sequencing;
- AD7928 ADC0/ADC1 alternating capture and tagged FIFO;
- HPS I2C control of the external dual-channel LTC2607;
- 640x480 RGB565 DDR framebuffer, line/rectangle/text/heatmap rendering and
  nine double-buffered dashboard pages;
- UDP/IPv4 control at `192.168.10.2:5005`;
- startup fallback to test-only deterministic H/D playback vectors;
- the mechanically ported original Vitis channel model, callable through
  UDP or JTAG, with atomic H/D plus cluster-scene commit into the live
  runtime and PL snapshot store;
- microcoded model engine with fixed-point arithmetic, RNG, CLT Gaussian,
  square root, CORDIC sin/cos, vector dot product and Markov primitives.

The current post-fit build uses 50% of ALMs and 74% of DSP blocks. At the
formal `Slow 1100mV 85C` release corner, every setup/hold path group passes,
all unconstrained-path counts are zero, and an unlimited all-endpoint query
finds zero setup and zero hold violations. See
`verification/timing/standard_corner_all_violations_grouped.md` for the
machine-generated evidence.

Start with [BUILD_AND_RUN.md](docs/BUILD_AND_RUN.md). Hardware organization is
in [ARCHITECTURE.md](docs/ARCHITECTURE.md), addresses and protocols in
[REGISTER_MAP.md](docs/REGISTER_MAP.md), and measured acceptance evidence in
[VALIDATION.md](docs/VALIDATION.md). The short-window PL/VGA streaming result
and -156.87 dB board/reference comparison are recorded in
[REALTIME_VGA_VALIDATION.md](docs/REALTIME_VGA_VALIDATION.md).

## Current boundary

The deterministic H/D dataset from the original project is usable only as a
PL-convolver and display/UDP regression vector. It is not evidence of a
running channel model. The authoritative channel evolution algorithm is the
original Vitis `uavground.c` implementation; MATLAB is an upper-computer,
plotting and numeric-reference environment.

The complete original Vitis model has a permanent
`CHANNEL_MODEL_SOURCE_ARM` runtime path. On 2026-07-31 the integrated
Cortex-A9 image generated 41x80 H/D entries, rejected invalid paths as H/D
pairs, copied the generated cluster scene, committed all snapshots to the PL
store and switched `GET_META`, `GET_H`, `GET_D` and the dashboard atomically
to the board-generated source. The model job remains reachable by UDP while
it runs and can also be started through the JTAG fallback mailbox. See
`verification/hardware/20260731_arm_model_hardware_acceptance.md` and
`verification/hardware/20260731_runtime_model_integration.md` and
`docs/ORIGINAL_VITIS_IMPLEMENTATION_AUDIT.md`.
Hardware-in-the-loop analog accuracy and the ten-minute endurance gate require
the connected DE1-SoC, LTC2607 and loopback wiring and therefore remain
physical-board acceptance steps.

All 41x80 H/D entries are preloaded into a PL M10K snapshot store. A hardware
sequencer copies the next snapshot into the inactive coefficient bank while
the current one runs and commits after the second 40-path group of the final
sample. Digital mode therefore uses one continuous DMA job with no
coefficient-switch bubble.

The CIR and PDP dashboard plots are not pre-rendered assets. The Cortex-A9
selects each snapshot/path through the accelerator CSR readback port, reads
the delay and complex coefficient directly from the PL M10K snapshot store,
and derives the displayed power values at runtime. On boot the PL store uses
the deterministic fallback vectors; after a successful model job it uses the
newly generated snapshots and `GET_META` reports
`source=board_model model_generated=1`.
