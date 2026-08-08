# PL acceleration and PC/VGA numerical validation

## Data ownership

The PC reference, Cortex-A9 control plane and PL kernels use the same original
`uavground_port.c` model contract.  MATLAB or stored H/D files are never used
as input to the live board model.  Stored vectors are test oracles only.

## Current hardware partition

| Stage | Executor | Numeric contract |
|---|---|---|
| Uniform/Gaussian/Markov, sqrt, CORDIC and SIMD dot primitives | PL model engine | Existing fixed-point microcode contract |
| 9x9 normalized exponential LSP correlation | PL DDR batch pipeline | signed block-fixed samples, Q1.30 coefficients, 72-bit accumulation, one final symmetric rounding |
| 20-layer altitude interpolation | PL DDR batch pipeline | signed block-fixed samples, Q1.30 weights, exact 32x32 product, one final symmetric rounding |
| 80-path complex convolution | PL 40-lane accelerator | Q1.20 samples/coefficients, exact split 21x21 products, 49-bit accumulation and saturating output |
| ADC capture and tags | PL AD7928 engine | 12-bit sample plus channel tag |
| VGA scanout | PL display DMA | 640x480 RGB565 double buffer |
| Job validation, UDP and exception recovery | Cortex-A9 | control only |

The new batch pipeline removes the three LSP filter loops and the three
altitude-correlation loops from the ARM.  The accepted profile attributed
about 14.8 seconds of a 22.2 second job to those loops.  CPU fallback remains
compiled only as a safety path when the PL ID or transaction gate fails.

## Precision gates

`scripts/verify_model_pipeline_precision.py` compares the original float32
operation order with an exact software model of the RTL.  Every plane must be
better than -80 dB NMSE.  The current results are stored in
`verification/model_pipeline_precision.json` and range from -126.9 dB to
-144.3 dB.

`scripts/build_pc_model_reference.sh` builds and runs the original C model on
the PC with the same deterministic random streams used by the board.  It emits
packed 41x80 H/D arrays into `software/channel_model_port/build/native`.

After a board model run and the automatic 512-point PL convolution complete,
run:

```powershell
python .\scripts\compare_board_to_pc.py
```

The tool uses a deterministic waveform that is not constrained to the old
Q1.15 grid. It evaluates two separate quantities so implementation identity
cannot be mistaken for numerical accuracy:

1. fetches live H, D and PL convolution buffers from `192.168.10.2:5005`;
2. compares H and the final convolution against the independently executed
   floating-point PC model;
3. checks float-reference H NMSE <= -100 dB, float-reference convolution NMSE
   <= -100 dB, fixed-model-to-PL implementation NMSE <= -140 dB, maximum D
   error <= 0.5 sample and exact path-mask equality;
4. transfers only the measured metrics and CRC32 identities back to the board;
5. switches VGA to page 8, which displays the PC/PL PASS or FAIL result.

Thus the VGA plots remain derived from board data, while the comparison page
is explicitly marked as a PC-supplied validation result.

## Remaining migration boundary

Trajectory/geometry setup, cluster birth/death bookkeeping and final sparse
record packing remain scheduled by the ARM because they are branch-heavy and
account for a much smaller share of the accepted profile.  Their bulk inner
math already calls PL primitives.  Any future migration must preserve the
same stage dump boundary and pass PC comparison before the ARM fallback is
removed.
