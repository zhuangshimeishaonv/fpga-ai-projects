# Complete Tiny LLM runtime with FPGA GEMV

This runtime executes the complete exported decoder-only Transformer. Every
linear projection, including the tied LM head, runs on the FPGA INT8 GEMV IP.
Windows performs RMSNorm, RoPE, causal attention, softmax, SwiGLU, KV-cache
management, residual additions, tokenization, and sampling in NumPy.

The split is intentional: it provides an end-to-end deployable model before
the six fixed-point operators in `06_hls_ops` replace their CPU counterparts.
The numerical contract remains identical to `05_runtime --mode int8` because
the FPGA returns the exact INT32 accumulator and dequantization still uses the
manifest input scale and per-output-channel weight scales.

## Remote layout

```text
C:\Xilinx\XDMA\llm_runtime\
  hardware_cli.py
  hardware_runtime.py
  runtime.py
  model\manifest.json
  model\model.bin
  model\tokenizer.json
  gemv_host.exe
```

`model.bin` is loaded once at DDR address `0x00100000`. On this board, DDR
channel 1 does not calibrate even with the manufacturer's reference bitstream,
so the production defaults keep all active buffers in channel 0: the transient
INT8 input vector uses `0x01000000` and the INT32 output uses `0x01100000`.
Both addresses are above the 1.2 MiB model image and inside the channel 0
`0x00000000-0x7fffffff` window.

Startup validates the complete memory contract before touching XDMA: every
rank-2 INT8 tensor must be row-major and 16-byte aligned, its column count must
fit the 512-element HLS limit without row-padding ambiguity, and the model,
input, and maximum output regions must be non-overlapping and remain in C0.

The addresses can still be overridden explicitly:

```powershell
python .\hardware_cli.py --input-address 0x01000000 `
  --output-address 0x01100000 --prompt "Once upon a time" --max-new-tokens 2
```

The complete 4 GiB address map remains present in the FPGA design, but only the
lower 2 GiB channel is accepted for runtime use until the physical channel 1
fault is repaired.

## Run

```powershell
python hardware_cli.py --prompt "Once upon a time" --max-new-tokens 2
```

The acceptance prompt plus two generated tokens performs 18 token steps. Each
token uses 21 FPGA GEMV calls: five per Transformer block and one LM head, for
378 FPGA calls total. The acceptance script checks this count and compares a
real-weight GEMV result byte-for-byte before running complete inference.

For the complete hardware gate after programming the C0 fallback bitstream and
re-enumerating PCIe, run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\run_c0_acceptance.ps1
```

## Test without hardware

```powershell
python test_hardware_runtime.py
```

The test replaces only the device transaction with NumPy INT32 matrix
multiplication and verifies exact output equality for representative QKV, FFN,
and tied LM-head calls.
