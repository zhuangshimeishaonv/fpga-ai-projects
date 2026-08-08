# A2G VGA CIR playback fix (2026-08-02)

## User-visible faults

- Running the A2G baseline left the VGA frame counter at `1/41`.
- The CIR occupied only a small part of the plot width.

## Root causes

1. `run_selected_scenario_suite()` called `start_demo_convolution()` after
   `run_arm_model_job()`.  Model generation had already primed the generated
   H/D coefficient banks for analog, sample-clocked playback.  The extra call
   replaced it with a 512-sample digital demo while the snapshot boundary was
   still 2000 samples, so the transfer ended before the first frame switch.
2. The CIR plot selected coarse delay ceilings of 200, 500 or 1023 samples.
   The A2G baseline reaches about 223 samples, so it selected 500 and wasted
   more than half of the horizontal plot.
3. The trajectory contains 41 points but only 40 non-empty propagation
   intervals.  The terminal model row is intentionally empty, so the playback
   denominator must be 40, not 41.

## Fix

- Keep the H/D playback state established by `run_arm_model_job()`; do not
  start the short digital demo after a scenario run.
- Derive the display delay ceiling from the generated nonzero taps.  Values up
  to 500 round to the next 50 samples, larger values to the next 100 samples.
  The current A2G baseline therefore uses a 250-sample axis.
- Display the PDP delay label from the live axis (`sample * 10 ns`) instead of
  a hard-coded 2 us label.
- Report and play 40 valid CIR frames at the configured model rate of 2 Hz.

## Timing meaning

- The measured 0.875 s number is the one-time generation cost for a short
  four-frame test window; it is not a per-frame delay.
- Full A2G baseline generation (41 trajectory points / 40 intervals) was
  measured at 3.625 s on the Cortex-A9/PL runtime.
- After generation, playback is 2 frames/s.  A complete 40-frame evolution is
  therefore 20 s and repeats continuously.

## Verification

- Runtime build passed.
- Scenario hash regression and real-time window tests passed.
- JTAG opcode 5 executed scenario 0, the same path used by KEY3:
  `CHANNEL_SCENARIO_PASS selected=0`.
- UDP observation after that exact trigger saw consecutive frames
  `22,23,24,25,26,27,28,29,30` in four seconds with
  `total_frames=40`, `interval_samples=2000`, `model_rate_hz=2`, page 0 active,
  and monotonically increasing VGA refresh/scan counters.
- Runtime image SHA-256:
  `5113147E041C7A005A0069641C370C6B015231CCFC902581FA659E68252F667A`.

No Quartus resynthesis was needed; this correction is entirely in the bare-
metal runtime and plotting logic.
