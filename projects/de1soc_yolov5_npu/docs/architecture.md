# YOLOv5 tensor-engine architecture

## Fixed target

- Board: photographed pre-Rev.F Terasic DE1-SoC
- FPGA: `5CSEMA5F31C6`
- Tool: Quartus Prime Lite 25.1std.0 Build 1129
- Fabric clock: 100 MHz from HPS `h2f_user0_clk`
- Control: Cortex-A9 over the lightweight HPS-to-FPGA bridge
- Numeric format: signed INT8 operands and signed 32-bit accumulation

## Compute tile

The engine evaluates 29 output channels in parallel. Each output channel owns
three dot-3 units, and each issued K-group consumes nine activations and nine
weights:

```text
29 output channels × 3 dot-3 units × 3 multipliers = 261 INT8 MAC/cycle
```

Each of the 87 dot-3 units uses one Cyclone V DSP block for two signed 9×9
products and one pipelined ALM multiplier for the third product. This
deterministic mapping uses every physical DSP block while exploiting otherwise
available logic.

At 100 MHz:

- peak MAC rate: 26.1 GMAC/s
- peak operation rate: 52.2 GOPS when multiply and add count separately
- theoretical 64-element scalar-dot rate: 407.8 million results/s before data
  movement and command overhead

## Pipeline

The steady-state initiation interval is one K-group:

1. synchronous activation and weight SRAM read;
2. dual-DSP and ALM multiplication;
3. registered multiplier results and dot-3 reduction;
4. three dot-3 values reduced per output channel;
5. 29 signed 32-bit accumulations.

Command latency is `K_GROUPS + 4` clocks. The added register stage raises Fmax
without changing steady-state throughput.

## On-chip storage

- Activation tile: 256 groups × 9 INT8 = 2,304 bytes.
- Weight tile: 29 outputs × 256 groups × 9 INT8 = 66,816 bytes.
- Bias/result registers: 29 × signed 32-bit each.

Weights are organized as 87 independent 24-bit-wide banks. Every bank supplies
three weights per clock, so the compute array is not limited by a shared
single-port memory. The maximum resident K dimension is 2,304 elements, which
covers a 3×3 convolution with 256 input channels.

## YOLOv5 mapping

- 1×1 convolution maps to tiled GEMM.
- 3×3 convolution maps to nine-value K-groups.
- Output channels are processed in tiles of 29; ARM handles the final tail.
- Larger input-channel dimensions use multiple K tiles and accumulate partials.
- ReLU is implemented; YOLOv5 SiLU needs a later quantized LUT/piecewise stage.
- Concatenation, upsampling, detection decode, HPS-DDR DMA, and streaming
  window generation remain ARM-scheduled or future fabric stages.

The present proof covers compute, register ABI, physical fit, 100 MHz timing,
and ARM-controlled numerical correctness. It does not yet claim complete
YOLOv5 inference.
