# Dual-channel DDR layout

Run:

```powershell
C:\Users\minga\Desktop\vps\tiny-llm-fpga\.venv\Scripts\python.exe test_ddr_image.py
```

The output is a sparse load plan rather than a 4 GiB zero-filled file. Channel
0 stores metadata and immutable model tensors. Channel 1 stores KV cache,
activations, commands, results, and workspace. Tensor starts in `model.bin` are
64-byte aligned; every INT8 matrix row has a column count divisible by 16, so a
128-bit AXI beat always carries exactly 16 signed operands.

The 4 KiB header points to a fixed-size binary tensor table. Each 64-byte tensor
descriptor contains a 64-bit FNV-1a name hash, data address, size, dtype, rank,
four dimensions, float scale address, Q31 scale address, and flags. FPGA logic
uses this table; JSON copies are retained only for host tooling and debugging.

Expected output files are under `output` and are loaded at the hexadecimal
addresses embedded in each filename. The accelerator AXI4-Lite control window
is at `0x100200000`, outside the complete 4 GiB DDR range.
