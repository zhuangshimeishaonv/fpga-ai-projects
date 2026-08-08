# Board/MATLAB evidence checkpoint — 2026-08-02

## Outcome

- Corrected the cluster-scene visualization model. Cluster global coordinates
  are now calculated once from the birth-time initial position, azimuth,
  elevation and radius. The cluster velocity used by the original model is
  zero, so surviving clusters remain stationary; only birth/death state
  changes between snapshots.
- Cluster-scene header flag bit 0 now means: fixed global coordinates in metres.
- Added explicit units to the VGA plots and changed the CIR panel to a
  MATLAB-like white canvas, light grid and MATLAB default blue stem trace.
- Loaded and verified the final runtime on the live DE1-SoC.

## Final runtime

- File: `software/channel_runtime/build/channel_runtime.bin`
- SHA-256: `7E607EA3982651754EFF3999DF2F0A0D6A1D6C22CFBA2014096DE69FA0BBE4E9`
- JTAG result: `CHANNEL_RUNTIME_ADC_DAC_GPU_NETWORK_STABLE_PASS`
- Board restored to VGA page 0 after validation.

## Fresh hardware evidence

Configuration: `[3,20,2,1,5,4,80,20,250000000]`

- 40 physical snapshots, 80 paths per snapshot.
- Board generation time: 3.609 s for the evidence capture.
- Board H/D CRC32: `3CFED032`; repeated after the final runtime load with the
  same result.
- Raw evidence directory:
  `verification/hardware/20260802_board_matlab_evidence/a2g_41/`

MATLAB test result (`BoardMatlabEvidenceTest`):

- 4 Passed, 0 Failed, 0 Incomplete.
- H NMSE: -157.510009502 dB.
- Maximum H absolute error: 1.6660004687e-8.
- Maximum D error: 0 sample at 100 MS/s.
- Valid path masks: identical; 1462 valid H/D entries.
- Maximum board cluster drift during lifetime: 0 m.
- Birth events: 103; death events: 86; scene records: 1588.

## Deliverables

- PDF: `output/pdf/DE1SOC_板端与MATLAB信道数据一致性报告.pdf`
- MATLAB/CSV/raw exports: `output/data/20260802_board_matlab_evidence/`
- MATLAB figures: `output/pdf/20260802_board_matlab_evidence_assets/`
- Export function: `host/matlab/exportBoardMatlabEvidence.m`
- Unit tests: `host/matlab/tests/BoardMatlabEvidenceTest.m`
- PDF generator: `tools/generate_board_matlab_pdf.py`

The PDF was rendered through Poppler and all ten pages were visually checked.
The final PDF SHA-256 is
`13939878ECE7C279FD60A9B6BB69B9811F75F5B10E117AA686F740CB8BB8FE44`.
