# Register and protocol map

All LWH2F addresses are byte addresses. RTL `avs_address` values are 32-bit
word indices.

| Block | Address | ID |
|---|---:|---:|
| display | `0xff200000` | `0x44324431` (`D2D1`) |
| AD7928 | `0xff201000` | `0x41447932` (`ADy2`) |
| accelerator | `0xff202000` | `0x55415631` (`UAV1`) |
| model engine | `0xff203000` | `0x4d4f4431` (`MOD1`) |

## Accelerator

| Word | Access | Meaning |
|---:|---|---|
| 0 | R | core ID |
| 1 | R/W | bit0 enable, bit1 analog mode; bit2 primes snapshot sequencer |
| 2 | R | active mode/bank, coefficient-ready/prefetch-error and DMA state |
| 3 | R/W | snapshot `[14:9]`, legacy bank bit8, path `[6:0]` |
| 4 | R/W | 10-bit delay |
| 5 | W | selected coefficient real component, signed Q1.20 in bits `[20:0]` |
| 6 | W | one real Q1.20 streaming input in bits `[20:0]` |
| 7 | R | real Q1.20 output sign-extended to 32 bits, or `0x80000000` when empty |
| 8 | R | accepted sample count |
| 9 | R | input stall count |
| 10 | R | output count |
| 11 | R | output overrun count |
| 12 | R | ADC drop count |
| 13 | R/W | samples per snapshot |
| 14 | R/W | snapshot count, 1..41 |
| 15 | R | sequencer busy/ready/error, active snapshot and preload path |
| 16 | R/W | DMA input DDR base |
| 17 | R/W | DMA output DDR base |
| 18 | R/W | DMA sample length |
| 19 | R/W | DMA status; `0xc35a0001` starts, `2` stops |
| 20 | R | DMA output samples |
| 21 | R | DMA read beats |
| 22 | R | DMA write beats |
| 23 | R | selected PL snapshot-store delay `[9:0]` |
| 24 | R | selected PL snapshot-store real coefficient, signed Q1.20 |
| 25 | R | snapshot readback capability ID `0x52444231` (`RDB1`) |
| 26 | W/R | write selected coefficient imaginary Q1.20 and commit record / read selected stored imaginary Q1.20 |
| 27 | R | imaginary Q1.20 output sign-extended to 32 bits |

Words 23/24/26 are an independent observation port into the actual PL snapshot
store selected by word 3. A coefficient record is committed when word 26 is
written, after its real component has been staged through word 5. These words
do not use the ARM-side H/D mirror and do not stall or redirect the
convolution prefetch port.

## Model engine

| Word | Access | Meaning |
|---:|---|---|
| 0 | R | core ID |
| 1 | R/W | run/done/error; write bit0 to start |
| 2 | R | PC and state |
| 3 | R/W | RNG seed |
| 4 | R/W | program index |
| 5 | R/W | program word |
| 6 | R/W | `{end_pc,start_pc}` |
| 7 | R/W | scalar register index |
| 8 | R/W | selected scalar register |
| 9 | R/W | vector bank/index |
| 10 | R/W | selected signed vector element |
| 11/12 | R | 64-bit dot result low/high |
| 13 | R | cycle count |
| 15 | W | submit one signed Q3.29 phase to the direct CORDIC port |
| 16 | R | direct CORDIC status: bit0 busy, bit1 result valid |
| 17 | R | direct CORDIC cosine, signed Q1.30 |
| 18 | R | direct CORDIC sine, signed Q1.30 |
| 19 | R | accepted direct CORDIC sample count |
| 20 | W | enqueue one signed Q3.29 phase in the 16-entry batch FIFO |
| 21 | R | bit16 engine busy, bits12:8 result count, bits4:0 phase count |
| 22 | R | cosine at the batch result FIFO head, signed Q1.30 |
| 23 | R/pop | sine at the batch FIFO head; completing this read pops the pair |
| 24 | W | bit0 clears both batch FIFOs while the engine is idle |

The direct engine performs 30 shift/add iterations, retaining the Q3.29 angle
LSB through the final iteration. Software must treat word 19 as a transaction
tag: read it before writing word 15, then accept words 17/18 only after word
19 changes and word 16 bit 1 is set. Waiting on `valid` alone can consume a
previous result through a posted lightweight-bridge write.

Words 15-24 are independent of the microcode sequencer. They implement the
phase/result contract used by the original Vitis CORDIC DMA path, including
quadrant reduction over `[-pi,+pi]`. The production runtime submits each
ten-ray model group through words 20-23, so it crosses the lightweight bridge
without a status round trip for every individual ray. Words 15-19 remain the
single-sample diagnostic interface.

## DDR layout

| Address | Use |
|---:|---|
| `0x03000000` | H complex float bulk buffer |
| `0x03100000` | D float bulk buffer |
| `0x03200000` | legacy PS complex result |
| `0x03300000` | PL complex Q1.20 result, three samples per 128-bit beat |
| `0x03400000` | PL complex float compatibility result |
| `0x03600000` | original cluster-scene payload |
| `0x03700000` | 784-byte no-UART model-stage profile (`PRF1`) |
| `0x03800000` | uploaded real Q1.20 waveform, six samples per 128-bit beat |
| `0x03a00000` | 16384-word tagged ADC capture ring |
| `0x03b00000` | chronological ADC bulk-transfer snapshot |
| `0x06800000` | runtime image |
| `0x0f000000` | GMAC descriptors/buffers |
| `0x20000000` | framebuffer A |
| `0x20100000` | framebuffer B |

The profile header is four little-endian words: magic `0x50524631`, entry
count, timer frequency and reserved. Each following entry is the FNV-1a hash
of an original Vitis `CHDBG` stage string followed by a 64-bit accumulated
timer value (low word, high word). `scripts/decode_model_profile.py` resolves
the hashes against the authoritative source.

## UDP

Legacy ASCII requests remain:

`PING`, `GET_META`, `GET_H`, `GET_D`, `GET_PS_CONV`, `GET_PL_CONV`,
`GET_CLUSTER_SCENE`, `GET_ADC_SAMPLES`.

`GET_FRAMEBUFFER` returns bulk type 10 containing the exact currently visible
640x480 RGB565 VGA framebuffer (614400 bytes).  This path is intended for
operation recording and does not halt Cortex-A9 or use JTAG.

Real-time requests are:

- `GET_HD_FRAME <index>`: bulk type 8 with one compacted 80-path H/D frame;
- `GET_REALTIME_STATUS`: active PL frame, real frame count, interval samples,
  model rate, VGA content-refresh count, VGA scan count, page and model state.

The type-8 payload begins with a 32-byte little-endian `HDF1` header: magic
`0x31464448`, version/header bytes, response sequence, snapshot u16, path
count u16, simulation time in microseconds, model hash, model source and total
real-time frame count. It is followed by `path_count` float32 triples
`{H.real, H.imag, delay_seconds}`.

Runtime model control additionally accepts:

- `RUN_ARM_MODEL`: queue one generation job using the current configuration;
- `GET_MODEL_STATUS`: returns `MODEL_IDLE`, `MODEL_QUEUED`,
  `MODEL_RUNNING`, `MODEL_DONE` or `MODEL_ERROR`.

### PL channel-model pipeline extension

- Opcode 1: full 2-D exponential filter.
- Opcode 2: full altitude interpolation.
- Opcode 3: trajectory-sparse 2-D exponential filter.
- Opcode 4: trajectory-sparse altitude interpolation.
- CSR 18: sparse index-list DDR base address.
- CSR 19: sparse index count.

Each sparse-list word packs `{row[15:0], col[15:0]}`. Sparse outputs retain
their original full-grid DDR indices, so later model stages need no alternate
addressing. `GET_PIPELINE_STATUS` exposes the core ID, attempts, completions,
failures, status, cycles and output count.

After `MODEL_DONE`, `GET_META` reports
`source=board_model model_generated=1`; `GET_H`, `GET_D`, dashboard CIR/PDP
and the PL convolution snapshot store all refer to that generated result.

`GET_ADC_SAMPLES` returns bulk type 7. Each little-endian 32-bit word is
`{sequence[15:0], reserved, channel[2:0], adc_code[11:0]}`. The runtime
copies the circular capture into chronological order before transmitting it,
so MATLAB never has to repair a wrap boundary.

Bulk response header is 32 bytes, little-endian:

| Offset | Field |
|---:|---|
| 0 | magic `0x43485445` |
| 4 | version u16 |
| 6 | type u16 |
| 8 | flags/reserved u16 |
| 10 | header bytes u16 |
| 12 | session u32 |
| 16 | packet sequence u16 |
| 18 | packet count u16 |
| 20 | byte offset u32 |
| 24 | payload length u16 |
| 28 | payload CRC32 u32 |

Control requests start with `UAVC`, followed by version u16, command u16,
sequence u16, payload length u16, payload CRC32 and payload. Responses start
with `UAVR`.

| Command | Purpose |
|---:|---|
| 1 | start/stop and choose digital/analog mode |
| 2 | write one coefficient/delay |
| 3 | commit the inactive coefficient bank |
| 4 | upload a waveform chunk |
| 5 | select VGA page |
| 6 | read status |
| 7 | write one microcode word |
| 8 | write a model scalar register |
| 9 | start model PC range |
| 10 | write one vector element |
| 11 | write one LTC2607 channel directly: channel u8, code u16 |
| 12 | clear the ADC capture ring |
| 13 | queue the authoritative ARM channel model; an optional 36-byte payload contains nine little-endian signed configuration words in `channel_model_config` order; after completion, the board automatically starts timed PL playback and VGA refresh |

Control responses contain ten little-endian status words: accelerator status,
accepted samples, ADC FIFO status, DAC errors, model status/cycles, valid ADC
capture samples, DMA output samples, output overruns and ADC drops.

The JTAG fallback mailbox begins at `0x067ff000`. Words 8..11 are command
magic, opcode, argument and result/state. Opcode 2 queues the ARM model; its
states are 0 idle, 1 queued, 2 running, 3 done and `0x80000000|detail` error.
