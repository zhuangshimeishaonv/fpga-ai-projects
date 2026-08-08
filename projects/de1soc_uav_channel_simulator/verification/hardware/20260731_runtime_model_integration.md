# Runtime ARM channel-model integration acceptance

Date: 2026-07-31

## Accepted image

- Runtime SHA-256:
  `35001C3C3168AB2F2ADA0FA58432CB1292957833A8F07F79140036868E55E50D`
- Runtime binary size: 303,728 bytes
- ARM ABI: Cortex-A9, NEON, softfp
- Configuration: `3 20 2 1 5 4 80 20 250000000`
- H export SHA-256:
  `96C0AE5B0773E7429F248A58E3A6D2D78C4A28C942A395B77D9C8CB0A8EEE373`
- D export SHA-256:
  `AA344CFF9A3DD70E16C47864C4D176C23626A906DB187D1C16934261F7F61498`

The exported evidence is stored in
`verification/hardware/20260731_integrated_model/`.

## Runtime gate

The image passed the combined runtime gate before the model was submitted:

```text
heartbeat: 660 -> 1799
ADC samples: 11980210 -> 12021230
VGA frames: 89149 -> 89455
CHANNEL_RUNTIME_ADC_DAC_GPU_NETWORK_STABLE_PASS
```

An absent or non-acknowledging external LTC2607 no longer stalls the runtime.
I2C polling is bounded, automatic writes are disabled after a failure, and a
direct UDP DAC command can retry initialization.

## Model generation and commit

The JTAG fallback mailbox queued the same model job exposed by UDP command 13
and `RUN_ARM_MODEL`. The Cortex-A9 completed the model in the permanent
runtime and the commit path returned:

```text
INTEGRATED_MODEL_POLL ack=4A41434B state=00000003 heartbeat=6096
INTEGRATED_MODEL_PL delay=67 coeff=96E23FF6
INTEGRATED_ARM_MODEL_RUNTIME_PL_PASS
```

All 6,560 H float components and all 3,280 D values are finite. Pairwise
validation and delay-depth filtering produced 1,517 usable paths over the
first 40 snapshots; the original model's ungenerated endpoint is the explicit
all-zero snapshot 40.

The generated-test-stream output has the same per-snapshot valid-path counts
as the accepted standalone generated-stream run. Minor float/libm differences
between toolchains can rotate carrier phase, so that generated test stream is
not used as the original-model numerical golden. The exact frozen-random
regression against `channel_hd_last.mat` remains the authoritative numerical
gate documented in `20260731_arm_model_hardware_acceptance.md`.

## PL store proof

`jtag_audit_arm_model_pl_store.cfg` checked valid first/tail paths and cleared
entries across snapshots 0, 5, 10, 20, 30, 39 and 40. All fourteen
delay/coefficient pairs matched the Q1.15 values calculated from the exported
DDR floats, including the empty final endpoint:

```text
ARM_MODEL_STORE selector=0000 delay=67 coefficient=96E23FF6
ARM_MODEL_STORE selector=2829 delay=125 coefficient=013FFD5B
ARM_MODEL_STORE selector=4E19 delay=98 coefficient=F1A109C6
ARM_MODEL_STORE selector=504F delay=0 coefficient=00000000
ARM_MODEL_PL_STORE_MULTI_SNAPSHOT_PASS
```

This proves that the runtime is no longer displaying or convolving only a
precomputed H/D table after model completion. The current model arithmetic
still executes on Cortex-A9; the next implementation phase replaces its
profiled bulk loops with PL kernels while keeping this accepted transaction
boundary.

## Ethernet source-switch proof

The remote Windows host queried the live board at `192.168.10.2:5005` after
the PL-store audit:

```text
UDP_PING=PING
UDP_META=snapshots=41 paths=80 row_stride=80 mode=de1soc_hw source=board_model model_generated=1 sample_rate=100000000 analog_rate=4000 delay_depth=1024
```

Thus the same accepted job is observable through the production Ethernet
interface, not only through JTAG.
