# Architecture

> Implementation-source correction: the channel model is defined by the
> original Vitis application and Vivado Block Design, not by MATLAB-generated
> H/D tables. See
> [ORIGINAL_VITIS_IMPLEMENTATION_AUDIT.md](ORIGINAL_VITIS_IMPLEMENTATION_AUDIT.md).

## System dataflow

```text
Host MATLAB 192.168.10.1
        |
        | UDP 5005 / waveform, parameters, status and bulk results
        v
HPS Cortex-A9 bare metal
  - DesignWare GMAC + PHY
  - job/control validation
  - HPS I2C1 -> external LTC2607
  - KEY page/control state
        |
        +-- LWH2F CSR ------------------------------------+
        |                                                 |
        +-- HPS DDR <---- F2SDRAM DMA / VGA reads --------+
                                                          |
PL 100 MHz domain                          PL 200 MHz domain
  AD7928 SPI/tag FIFO                      40-lane convolver
  model microcode engine                   128-bit DDR DMA
  2D display/VGA scanout                   dual H banks
```

The analog loop is:

```text
LTC2607 A -> AD7928 ADC0 -> PL channel -> LTC2607 B -> AD7928 ADC1
```

ADC0 and ADC1 are sampled alternately. A complete two-channel cycle is 4 kHz
per channel. This is a time-stretched physical validation of the same
discrete delay/gain ordering used by the 100 MS/s digital mode.

The runtime continuously records 16384 tagged conversions in a DDR ring.
`GET_ADC_SAMPLES` freezes a chronological copy for CRC-protected UDP bulk
transfer. `De1SocChannelClient.setDac`, `clearAdcCapture` and
`getAdcSamples` provide the direct calibration/measurement path used by the
host-side analog loop checks.

## Clock domains

- HPS `h2f_user0_clk`: 100 MHz. It clocks the model engine, display control,
  VGA reader, and F2SDRAM fabric interface.
- `channel_pll`: 100-to-200 MHz PLL. It clocks the accelerator, ADC engine
  and its Avalon crossing fabric.
- VGA pixel clock: 25 MHz, derived by divide-by-four from the HPS fabric
  clock for 640x480 timing.
- HPS DDR PHY: vendor-generated hard-memory clocks and constraints.

`channel_simulator.sdc` explicitly runs `derive_pll_clocks`; release analysis
must show a 5.000 ns / 200 MHz `channel_pll` clock. A report without that clock
is invalid even if it reports no unconstrained ports.

## Convolution accelerator

`channel_parallel_convolver.sv` has 40 physical lanes. Samples and complex
coefficients are signed Q1.20 values. Each exact 21x21 product is decomposed
into a signed 16x16 high product plus two signed-16-by-unsigned-5 cross terms
and one unsigned 5x5 residual term. The 80 high products are issued through
DSPs per 200 MHz cycle; the residual terms use registered ALM shift/add logic.
Paths 0-39 and 40-79 execute on consecutive cycles, sustaining one accepted
sample every two cycles without discarding the five low bits.

Each lane owns a replicated 1024x21 history RAM. All 41x80 coefficient/delay
records are loaded once into a 52-bit PL snapshot store. A sequencer primes
both coefficient banks, then copies the following snapshot into the inactive
bank in 160 clocks while the active snapshot is running. At the programmed
sample boundary it commits after group 1 and accepts the next sample on the
immediately following cycle. Exact reconstructed products feed a six-level
registered reduction tree, two path-group sums feed a 49-bit accumulator, and
a separate final pipeline stage symmetrically rounds and saturates the complex
Q1.20 result.

The accelerator DMA reads six real Q1.20 samples from each 128-bit DDR beat
(126 payload bits) and writes three complex Q1.20 samples per beat (126
payload bits). Sixteen-entry input and output FIFOs decouple DDR arbitration.
Input and output bases must be 16-byte aligned.

The runtime submits the complete waveform as one DMA job. The PL sample
counter advances snapshots automatically, so the Cortex-A9 does not enter the
100 MS/s coefficient-switch path. A sticky prefetch error bit detects a
snapshot period that is too short for the 160-clock background copy.

## Model engine

The model engine has 256 32-bit microcode words, sixteen Q16.16 scalar
registers, two four-lane Q1.17 vector banks, a seeded xorshift32 generator and
registered math engines. Its current ISA includes:

| Opcode | Operation |
|---:|---|
| 0 | NOP |
| 1/2 | ADD/SUB |
| 3 | Q16.16 multiply |
| 4 | uniform RNG |
| 5 | 12-sample CLT Gaussian |
| 6 | integer/fixed-point square root |
| 7 | CORDIC sine/cosine |
| 8 | four-lane dot product |
| 9 | Q16.16 multiply-accumulate |
| A | Markov threshold/state update |
| F | halt |

These primitives are synthesizable and simulation-tested. A complete
instruction program matching every original MATLAB trajectory, Poisson,
truncated-Gaussian, exp/log/pow and H/D evolution stage is a remaining model
porting task; the released convolver uses the deterministic original H/D
vectors.

The direct 30-iteration CORDIC also has sixteen-entry input and result FIFOs.
The authoritative Vitis port submits each ten-ray group as a batch and retains
the scalar port only for diagnostics. Physical validation proves FIFO order,
count and Q1.30 accuracy, and the complete batch-generated 41x80 H/D result is
byte-identical to the accepted scalar result.

Model profiling is independent of UART. Original `CHDBG` boundaries are
hashed into DDR `0x03700000` and timestamped by the 25-MHz HPS OSC1 timer.
This identified the 200x200 9x9 LSP exponential filter as the next hardware
kernel: before equivalent coefficient caching it consumed 102.21 of 112.61
algorithm seconds.

## Display

The display master scans RGB565 pixels from HPS DDR and provides hardware
fill/line commands. The runtime uses two 640x480 buffers at `0x20000000` and
`0x20100000` and swaps only after a complete page is drawn.

- page 0: ADC0 input, ADC1 output, live PL-snapshot CIR and status;
- page 1: live 41x80 time-varying PDP heatmap read from PL snapshot RAM;
- page 2: live Tx/Rx track and generated cluster birth/death records;
- page 3: H magnitude and effective-delay statistics over 41 snapshots;
- page 4: 200--300 MHz frequency response calculated from current H/D;
- page 5: reproducible 2ASK input and real/imaginary PL convolution output;
- page 6: 64-symbol sample recovery and decision result;
- page 7: scenario selection, one-key run state, hashes and performance.

KEY0/KEY1 move forward/backward, KEY2 selects one of four deterministic model
conditions or the all-four suite, and KEY3 starts the selected model run.
Only press edges are actionable, so release bounce cannot repeat commands.

The page-0 CIR and page-1 PDP are calculated from accelerator CSR words 23
and 24 after selecting a snapshot/path with word 3. Word 25 must report
`0x52444231` (`RDB1`) before the runtime starts. No offline framebuffer image
or precomputed heatmap is used by these pages.
