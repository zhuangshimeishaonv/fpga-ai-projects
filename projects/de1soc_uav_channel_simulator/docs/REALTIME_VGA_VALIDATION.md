# Real-time board VGA validation

## Implemented behavior

The board, rather than the MATLAB UI, is the primary real-time display.
Control command 13 accepts a short duration/rate configuration and runs the
authoritative Vitis channel model on Cortex-A9 with PL math acceleration. The
model's terminal empty sentinel row is retained for transport compatibility
but is excluded from playback. The remaining physical H/D frames are loaded
into the PL snapshot store.

After generation completes, the runtime automatically:

1. selects VGA page 0;
2. starts the analog PL path;
3. programs `samples_per_snapshot = round(4000 / model_rate_hz)`;
4. advances H/D in the PL coefficient sequencer without a bank-switch bubble;
5. redraws the VGA channel view whenever the active PL snapshot changes.

At 2 Hz this is 2,000 accepted ADC0 samples per channel state, hence one new
state and one new VGA content frame every 0.5 s. VGA pages 0 through 4 update
from live board H/D: current CIR, progressive time-varying PDP, trajectory,
H/D statistics, and current frequency response. RGB565 scanout remains about
60 frames/s independently of the slower plot-content update rate.

`GET_REALTIME_STATUS` returns a text record containing `active_frame`,
`total_frames`, `interval_samples`, `model_rate_hz`, `vga_refreshes`,
`vga_scan_frames`, `current_page`, and `model_state`.

## 2026-08-02 hardware result

The final status-instrumented runtime SHA-256 is
`5C0EE983B4014A08E59E2ADA6F76F75E50CA3F2E5138EBB0B70602CAB725A64F`.

`scripts/verify_realtime_vga.py --duration 4 --rate 2` produced:

- model preparation: 26.407 s;
- eight physical H/D frames at 0.0, 0.5, ..., 3.5 s;
- PL active frame sequence: 0,1,2,3,4,5,6,7,0,1,2,3;
- `interval_samples=2000`, `model_rate_hz=2`;
- eleven observed transitions, each within the 0.5 s tolerance;
- one increment of `vga_refreshes` for every active-frame transition;
- continuously increasing VGA scan frame counter;
- 357 valid paths across the eight frames;
- board model hash `0x4e05bbe6`.

The captured board H/D was compared with a fresh PC run using the same model,
configuration, frozen random streams, pair-wise path compaction, hardware
CORDIC contract and PL math-pipeline contract:

```text
H_NMSE_DB=-156.869946867
D_MAX_SAMPLES=0.000000000
MASK_MISMATCHES=0
```

This exceeds the required -100 dB H threshold. The original large H/D error
was caused by the C port of `generateh()` omitting MATLAB's zero
initialization of the height array. ARM stack contents then added roughly one
metre to geometry and contaminated delay and carrier phase. The explicit
`memset(h, 0, sizeof(h))` fix removes that non-determinism.

The exact compared inputs are retained in
`verification/hardware/20260802_realtime_vga/board_realtime_hd_capture.bin`
(SHA-256 `8d74e4a75b772dee8d26bddc601f4e46052fa08b31e0c908356736758d462e85`)
and `pc_realtime_hd.bin`
(SHA-256 `fcabd2d9d5063f146c5a22d5f5be8c11f90e8dd16190de355aeec5c6b2367930`).

## Reproduction

From the Windows host connected to the board network:

```powershell
py -3 scripts\verify_realtime_vga.py --duration 4 --rate 2
```

Build and compare the PC reference:

```bash
bash scripts/dump_realtime_window.sh
python scripts/compare_realtime_capture.py \
  tmp/realtime_window_test/board_realtime_hd_capture.bin \
  tmp/realtime_window_test/pc_realtime_hd.bin
```

## Trajectory-sparse acceleration

The authoritative 200x200 random planes are still traversed in exactly the
same order, preserving every later random-stream index. Only the 9x9 input
neighbourhoods and altitude cells reachable by the configured transmitter
trajectory are evaluated. New PL opcodes perform those sparse filter and
altitude jobs while writing results to the original full-grid addresses.

ModelSim verifies full and sparse modes bit-for-bit. The optimized 4 s / 2 Hz
PC regression still produces SHA-256
`fcabd2d9d5063f146c5a22d5f5be8c11f90e8dd16190de355aeec5c6b2367930`,
identical to the previously board-compared H/D file.
