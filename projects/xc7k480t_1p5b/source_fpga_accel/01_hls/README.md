# INT8 GEMV accelerator

This Vitis HLS 2022.2 project implements `y = W*x` with signed INT8 inputs and
weights and signed INT32 outputs. One 128-bit DDR word contains 16 consecutive
INT8 values in little-lane order: bits `[7:0]` are lane 0 and bits `[127:120]`
are lane 15. Every matrix row is padded independently to 16 columns.

The core loads the input vector into an on-chip partitioned buffer, then uses 16
independent multiply-accumulate lanes. `gmem_w` reads packed matrix rows;
`gmem_io` reads the vector and writes INT32 results. The control interface is
AXI4-Lite. Maximum input width is 512 columns; row count is runtime-configurable.

Run:

```bat
E:\vivado\Vitis_HLS\2022.2\bin\vitis_hls.bat -f build_hls.tcl
```

Expected outputs:

- C simulation passes five shapes, including a non-multiple-of-16 tail.
- Synthesis reports are under `int8_gemv_prj\solution1\syn\report`.
- Exported IP is `output\int8_gemv_accel.zip`.

The core intentionally stops at INT32 GEMV. Bias addition, requantization,
RMSNorm, RoPE, Softmax, and nonlinear activation remain separate operators so
each numerical boundary can be verified independently.
