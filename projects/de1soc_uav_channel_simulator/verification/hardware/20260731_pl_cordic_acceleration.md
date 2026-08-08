# PL CORDIC acceleration checkpoint

Date: 2026-07-31

## Implemented

- Added a direct Q3.29 phase to Q1.30 sine/cosine CSR interface to the PL
  channel-model engine.
- Replaced the temporary ARM `cos`/`sin` emulation behind the original Vitis
  AXI-DMA API with that PL interface.
- Added accepted-sample transaction counting so posted lightweight-bridge
  writes cannot return a previous result.
- Increased the direct engine from 16 to 30 shift/add iterations and retained
  the Q3.29 angle LSB in iterations 16 through 29.
- Added an independent physical-board angle-grid audit and a packed-run
  comparison tool.

## Build identity

- SOF SHA-256:
  `D9487921A9B9A101AEFC38BF10624F12C2E89851E1F5DEE8CF7D78F89CAA41DD`
- Runtime SHA-256:
  `4AD96C5B08EE98DC7F637EE61DBE62B24680FEA4DE619FC5E103CC4FBBD7DAF5`
- Reverse paired-validation runtime SHA-256:
  `49A817DEAE648CB2C4BBCC6293EACB52FEF9152D1A166AC6701790CD8D07D02F`
- H dump SHA-256:
  `C04F0C33AFD0740936D256B2412A17C48A0CF0A678BC35BED9FCAE83319C0EAF`
- D dump SHA-256:
  `8A98E2114195FFB7608FF48769D9674FA961EF361562D00213C7DDA0C108F089`

The corresponding binaries and dumps are archived in
`verification/hardware/20260731_hw_cordic30`.

## RTL, timing and resources

- Icarus regression: convolver, ADC, model engine, DDR DMA all pass.
- Full Quartus compilation: 0 errors.
- Standard corner: Slow 1100 mV, 85 C.
- All standard-corner setup violations: 0.
- All standard-corner hold violations: 0.
- Unconstrained paths: 0.
- ALMs: 16,159 / 32,070 (50%).
- Registers: 32,667.
- RAM blocks: 239 / 397 (60%).
- DSP blocks: 64 / 87 (74%).

## Physical-board result

The 12-point direct angle grid passed at 0, +/-0.1, -0.3, +/-1, 1.56,
+/-2, +/-3 and +/-pi radians. The largest observed Q1.30 error was 8 LSB;
the previous 16-iteration implementation reached 25,437 LSB.

The integrated 41-by-80 model completed and committed paired H/D data to the
PL coefficient store:

```text
INTEGRATED_MODEL_PL delay=67 coeff=96E23FF6
INTEGRATED_ARM_MODEL_RUNTIME_PL_PASS
elapsed=123.070 seconds
```

All 6,560 H components and 3,280 D values are finite. The path mask is
unchanged and contains 1,517 generated-test-stream paths.

## Numerical status

Comparing this run to the earlier ARM-libm runtime run gives:

```text
raw H NMSE                 = -20.957169 dB
delay-aligned H NMSE       = -79.968910 dB
maximum delay error        = 1.09889697342 ns
maximum delay error        = 0.109889697 sample at 100 MS/s
path mask equal            = true
```

That cross-build comparison did not qualify for the formal gate because its D
arrays were different.

A same-binary paired test was then added. Running libm first and PL second
still exposed a cold-reference state effect: the first-pass D hash was
`8F60219D...`, while the second-pass D hash was the repeatable
`8A98E211...`. Reversing the order isolated that effect. The PL-first pass and
the following libm pass produced bit-identical D arrays and the following
unaligned H result:

```text
valid paths                  = 1517
raw H NMSE                   = -154.561050 dB
delay-aligned H NMSE         = -154.561050 dB
maximum delay error          = 0 seconds
maximum delay error          = 0 samples
path mask equal              = true
```

The formal CORDIC H coefficient gate is therefore **accepted**. This result
does not use delay alignment to pass the raw metric. The accepted evidence is
archived in `verification/hardware/20260731_dual_cordic_reverse`.

The next performance task is a batched or streaming phase interface;
single-sample lightweight-bridge transactions reduced the complete model time
only from roughly 129 seconds to 123 seconds.

## Reproduction

```powershell
python .\scripts\compare_cordic_model_runs.py `
  .\verification\hardware\20260731_dual_cordic_reverse\reference `
  .\verification\hardware\20260731_dual_cordic_reverse\hardware
```

The direct-board grid uses:

```text
scripts/jtag_audit_direct_cordic.cfg
```

The accepted same-binary test uses JTAG command 4:

```text
scripts/jtag_run_dual_cordic_model_reverse.cfg
```
