# Same-binary reverse-order CORDIC acceptance

Date: 2026-07-31

This directory contains the accepted physical-board comparison between the
30-iteration PL CORDIC and the ARM libm reference.

The validation runtime executes the PL path first, completely clears the
ported model BSS and random streams, then executes the libm path. This order
avoids the cold-reference first-pass state effect discovered by the forward
paired test.

Results:

```text
valid_paths=1517
raw_h_nmse_db=-154.561050
delay_aligned_h_nmse_db=-154.561050
max_delay_error_seconds=0
max_delay_error_samples=0
path_mask_equal=True
```

Identities:

```text
SOF
D9487921A9B9A101AEFC38BF10624F12C2E89851E1F5DEE8CF7D78F89CAA41DD

validation runtime
49A817DEAE648CB2C4BBCC6293EACB52FEF9152D1A166AC6701790CD8D07D02F

hardware H
C04F0C33AFD0740936D256B2412A17C48A0CF0A678BC35BED9FCAE83319C0EAF

hardware D
8A98E2114195FFB7608FF48769D9674FA961EF361562D00213C7DDA0C108F089

reference H
C0D386BD174C1CB29598E437487370C446C3785022963B7F46A246C212ECF182

reference D
8A98E2114195FFB7608FF48769D9674FA961EF361562D00213C7DDA0C108F089
```

Reproduce the numerical comparison with:

```powershell
python .\scripts\compare_cordic_model_runs.py `
  .\verification\hardware\20260731_dual_cordic_reverse\reference `
  .\verification\hardware\20260731_dual_cordic_reverse\hardware
```
