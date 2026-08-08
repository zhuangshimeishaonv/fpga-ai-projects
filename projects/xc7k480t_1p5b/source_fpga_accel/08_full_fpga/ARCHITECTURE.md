# Hardware architecture contract

Target device: `xc7k480tffg1156-2`, Vivado/Vitis HLS 2022.2.

Target model: Qwen2.5-1.5B-Instruct-compatible decoder, 28 layers, hidden size
1536, 12 query heads, 2 KV heads, head dimension 128, FFN size 8960, and tied
151936 by 1536 token embeddings.

## Datapath

The engine is a persistent command processor, not a host-dispatched collection
of software-like kernels. A request causes the following hardware sequence for
each token and layer:

1. Read and dequantize the token embedding into the residual buffer.
2. RMSNorm the residual with a parallel reduction tree.
3. Run fused QKV projection through the 4x16 linear tile engine.
4. Apply RoPE and append K/V directly to the DDR KV cache.
5. Run GQA score, online stable softmax, and value accumulation.
6. Run the attention output projection and residual add.
7. RMSNorm, interleaved Gate/Up projection, and fused SwiGLU.
8. Run Down projection and residual add.
9. After the last layer, run final RMSNorm and stream the tied LM head through
   an on-chip top-k/argmax reducer without materializing all vocabulary logits.

Intermediate tensors use ping-pong BRAM buffers. DDR traffic is reserved for
streamed weights, the KV cache, prompt/result queues, and checkpoints. No PCIe
transaction is required between layers.

## Parallel linear tile

`M_PAR=4` and `K_PAR=16` produce 64 products per cycle. Input values are read
once from sixteen partitioned banks and broadcast to four output accumulators.
The 512-bit weight word is consumed once and never reread. The reduction tree
is balanced rather than a serial accumulator chain.

The choice is bandwidth-derived. One working DDR3 channel presents 64 useful
bytes per user beat. At batch one, every model weight is consumed once per
token, so more than 64 INT8 products per memory beat cannot remain busy without
a second calibrated memory channel or compressed weights.

Prefill adds `T_PAR=8`: one 4x16 weight tile is broadcast to eight independent
token accumulators, producing 512 MACs per weight beat. Decode calls the same
physical block with one active token, so there is no second scalar linear IP to
duplicate resources. Only 64 of those MACs carry useful decode data; the full
array exists for prefill weight reuse. RMSNorm, residual, SwiGLU, and Attention
instead instantiate four token lanes and process an eight-token block in two
groups because their operands do not receive the same eight-way weight reuse.

## Numeric contract

- Matrix and embedding weights: symmetric INT8, zero point 0.
- Linear accumulator: signed INT32.
- Residual, normalized activations, Q/K/V, FFN activation, and QKV bias: signed
  Q6.10.
- Linear input: dynamically quantized INT8 per token vector.
- Per-output weight scale: unsigned Q0.24.
- RMS weights: signed Q2.14. RoPE sine/cosine: signed Q1.15.
- Softmax probabilities: unsigned Q0.16.
- Linear output: INT32 accumulation followed by integer rescaling to Q6.10.

Every boundary must have a bit-exact host reference before integration. The
accepted 16-lane GEMV bitstream remains the recovery image throughout this work.

## Control model

The AXI-Lite register file contains 64-bit pointers for weights, scales,
fixed-point parameters, KV cache, prompt tokens, and result tokens, followed by
prompt length, maximum new tokens, EOS token ID, start/done control, status,
and generated count. Generation currently uses deterministic argmax. The fixed
Qwen shape and generated
`qwen2g_layout.h` provide all layer offsets; `model_layout.json` is the matching
host-side contract. The host never submits one command per matrix.

## Clock and reset

The compute engine runs in the calibrated C0 MIG UI clock domain. AXI-Lite
control crosses from the XDMA user clock through SmartConnect. Reset release is
synchronous to `c0_ui_clk` and gated by C0 MMCM lock and calibration complete.
