# Trajectory-sparse realtime checkpoint (2026-08-02)

## Outcome

The VGA remains the primary realtime display. After a model job completes,
the board advances H/D at the configured physical interval and redraws the
active VGA page at each channel-frame transition.

The model now avoids evaluating unused LSP grid locations. It preserves the
original full random-stream traversal, evaluates only 9x9 neighbourhoods
reachable by the configured transmitter trajectory, and uses new PL sparse
filter/altitude opcodes. Output addresses retain the original full-grid ABI.

## Verification

- ModelSim: full and sparse IEEE-754 filter/altitude operations bit-exact.
- Native 4 s / 2 Hz H/D SHA-256:
  `fcabd2d9d5063f146c5a22d5f5be8c11f90e8dd16190de355aeec5c6b2367930`.
- Hardware run after a full board power cycle: Stage0 DDR/bridge release passed,
  runtime ping was 3/3 with zero loss, and the 4 s / 2 Hz model job completed in
  7.36 s.
- PL pipeline telemetry after the job: core ID `0x4d504633`, sparse-filter
  attempts/completions `12/12`, sparse-altitude attempts/completions `6/6`,
  failures `0`.
- VGA telemetry crossed 11 active-channel-frame transitions while scan-frame
  and redraw counters continued advancing. Eight generated H/D frames were
  returned by the runtime.
- Board/PC comparison: H NMSE `-156.869946867 dB`, D maximum error
  `0.000000000` samples, path-mask mismatches `0`. This exceeds the requested
  `-100 dB` numerical target.
- Quartus Fitter: successful.
- Resource use: 26,109/32,070 ALMs (81%), 87/87 DSPs (100%),
  296/397 RAM blocks (75%), 1,636,352/4,065,280 RAM bits (40%).
- Standard corner `Slow 1100mV 85C`: 28 setup violations in 11 structural
  groups, zero hold violations. Full grouping is in
  `verification/timing/standard_corner_all_violations_grouped.md`.

## Artifacts

- SOF SHA-256:
  `9e9b651f5a83b27cfc7b47f2c8029c36d58e2ae3837ba716aa27995526ac41d2`.
- Runtime SHA-256:
  `f62029e01aab40d121405e6903ae659a0022b77ecd478e87d0ec33af3878fedf`.
- Captured board H/D SHA-256:
  `8d74e4a75b772dee8d26bddc601f4e46052fa08b31e0c908356736758d462e85`.
- Captured board H/D:
  `verification/hardware/20260802_realtime_vga/sparse_realtime_hd_capture_v2.bin`.
- Remote staging directory:
  `C:\Users\viva\de1soc_uav_realtime_20260802`.
- Staged filenames: `channel_simulator_sparse.sof` and
  `channel_runtime_sparse.bin`.

## Remaining work

The current result is correct and the VGA refresh path is live, but model
generation still takes 7.36 s for a 4 s window. It therefore generates the
window first and then replays its H/D frames at the requested 2 Hz. Further PL
parallelization is required before claiming continuous online regeneration at
the 500 ms snapshot boundary.

The current standard timing corner is not closed: it has 28 setup violations
and zero hold violations. These are tracked as all 11 structural path groups,
not only as the single worst path. The current bitstream passed this laboratory
hardware test, but those violations remain an explicit engineering risk.
