# Frozen H/D viewer, convolution plot and 3-D scene fix

Date: 2026-08-02

## Correct experiment semantics

The original model returns 41 transport rows for a 20 s, 2 Hz trajectory.
Direct inspection of the generated binary proves that rows 1--40 contain
26--44 valid paths and row 41 contains zero valid paths.  The cluster-scene
builder likewise emits `time_points - 1`, or 40 physical channel states.

The UI therefore reports:

- 41 trajectory points;
- 40 valid H/D states;
- frozen manual browsing from frame 1/40 through 40/40.

The empty terminal row is not fabricated into a CIR frame.

## Root causes repaired

1. The heartbeat copied the PL sample sequencer into `snapshot_index`, so CIR,
   PDP, statistics, frequency response and cluster pages changed continually.
2. The trajectory editor changed `arm_model_config`, but the ordinary scenario
   action could overwrite it with a preset, making an edited run appear to have
   no effect.
3. Removing the old post-scenario digital demo fixed the frame-1 stall but left
   no guaranteed operation that populated `PL_BUFFER`; pages 5 and 6 could be
   empty.
4. The convolution graph used a fixed gain of 64, so small valid results looked
   like a flat line.
5. The cluster page discarded TX, RX and cluster Z values and marked only the
   final trajectory endpoints.
6. The PDP heat map blacked all frames later than the currently playing frame,
   which was wrong for a completed immutable experiment.

## Runtime changes

- A successful model job freezes the generated H/D bank at frame 1.
- Pages 0--4 use KEY2 for the previous state and KEY3 for the next state.
- The frame selection is clamped at the first and last valid state; it does not
  loop and is never overwritten by ADC or convolution activity.
- Control command 16 selects a frozen zero-based snapshot for automated tests.
- The trajectory editor marks modified parameters as `PARAMETERS PENDING` and
  changes to `PARAMETERS APPLIED` only after a successful model job.
- A new model automatically starts exactly one deterministic 512-point PL
  convolution. Pages 5 and 6 can rerun it with KEY3.
- The convolution graph independently auto-scales input and complex output and
  displays `CONV READY` only after 4096 output bytes are available.
- The PDP page renders all 40 states immediately instead of hiding future rows.
- The trajectory/cluster page uses an isometric XYZ projection. It draws full
  TX/RX paths, current positions, XYZ axes, normal/duct clusters, and distinct
  born/alive/dead markers and counters.
- `GET_REALTIME_STATUS` now reports `dataset_generation` and
  `playback=frozen`.

## Board controls

- KEY0: next page.
- KEY1: previous page.
- Pages 0--4, KEY2/KEY3: previous/next frozen H/D state.
- Pages 5--6, KEY3: rerun the PL convolution.
- Page 7, KEY2: select a preset scenario; KEY3: run it once.
- Page 9: edit RX/TX trajectory, duration, model rate, speeds and cluster count;
  select `RUN NEW MODEL` and press KEY3 to apply exactly those parameters.

## Verification evidence

- Bare-metal runtime compiled successfully.
- Four deterministic model scenario hashes remained unchanged:
  `2A2EE789`, `1FD55138`, `BD471206`, `237055B3`.
- Real-time model-window tests passed.
- Full RTL regression passed, including Q1.20 convolution, AD7928 capture,
  model engine, DMA/backpressure, display and IEEE float pipeline tests.
- Host data-set test:
  `FROZEN_UI_DATASET_PASS`, 40 valid rows, one empty terminal row, 1588 scene
  records, nonzero XYZ spans, 121 births and 86 deaths.
- Board edited-trajectory proof:
  baseline H CRC `67EBC7CC`, edited H CRC `FA7A1FD7`; cluster payload also
  changed.
- Board frozen-frame proof: frame 17 remained unchanged for two seconds; the
  final baseline was left at frame 1 and remained fixed for 39 status polls.
- Complete A2G manual sweep passed all 40 states with 1462 valid paths and model
  hash `786D3B3C`.
- PL convolution returned 4096 bytes with nonzero peaks `0.656518936` and
  `0.617720604` for the two tested trajectories.
- Board 3-D scene proof: 40 snapshots, 567 records, XYZ span
  `(351.0, 86.9932, 27.0251)`, 18 births and 80 deaths.
- Actual board RGB565 framebuffers were dumped, verified against DDR, converted
  to PNG and visually inspected:
  - `verification/hardware/20260802_frozen_ui/cir_page_frame1.png`
  - `verification/hardware/20260802_frozen_ui/convolution_page.png`
  - `verification/hardware/20260802_frozen_ui/visible_fb.png` (3-D page)

## Loaded artifact

- Runtime: `software/channel_runtime/build/channel_runtime.bin`
- SHA-256:
  `3AC3699443181DF3FC9529B3A84D53803622584FC64996F89F80422BB558BA52`
- Remote deployment:
  `C:\Users\viva\de1soc_uav_realtime_20260802\channel_runtime.bin`
- The existing SOF was not changed or recompiled.

The board is currently on page 0, frame 1/40, with the complete A2G baseline
data set frozen and ready for KEY2/KEY3 inspection.
