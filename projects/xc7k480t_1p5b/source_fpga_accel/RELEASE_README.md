# XC7K480T Tiny LLM hardware release

This release contains a timing-clean Gen2 x4 XDMA design, two 2 GiB DDR3
address windows, an INT8 GEMV accelerator, the quantized 1.115M-parameter
model, Windows host tools, and the complete hybrid inference runtime.

The installed card has a physical DDR channel 1 fault: channel 1 does not
calibrate with either this design or the manufacturer's reference bitstream.
The FPGA still exposes the complete 4 GiB address map, while the accepted model
runtime uses the working channel 0 window (`0x00000000-0x7fffffff`) only.

## Safety boundary

The supplied scripts never program the FPGA, reboot Windows, rescan PCIe, or
restart a device. Program the bitstream manually in Vivado Hardware Manager.

## Manual sequence

1. Program `bitstream/design_1_wrapper_c0_fallback_gemv_x4.bit` manually.
2. Manually reboot Windows without removing FPGA power so PCIe enumerates the
   newly programmed endpoint. No supplied script performs this reboot.
3. Build or copy `xdma_ddr.exe` and `gemv_host.exe` into their expected remote
   directories.
4. Run `runtime/run_c0_acceptance.ps1`. It checks the endpoint, C0 calibration,
   C0 DDR, a real exported-weight GEMV, and complete model inference.
5. The acceptance command must end with
   `C0 HARDWARE AND TINY LLM ACCEPTANCE PASSED`.

```powershell
python runtime\hardware_cli.py --prompt "Once upon a time" --max-new-tokens 2
```

The FPGA executes every model linear projection and tied LM head as signed
INT8 x INT8 GEMV with exact INT32 accumulation. Windows executes RMSNorm,
RoPE, causal attention, softmax, KV-cache management, SwiGLU, residuals,
dequantization, tokenization, and sampling.

## Accepted hardware result

The C0 fallback build was accepted on the physical card on 2026-07-19:

- PCIe endpoint `VEN_10EE&DEV_7024`, H2C0 and C2H0 available.
- MIG status `0xcd`: C0 calibrated and released; C1 not calibrated.
- C0 landmarks `0x00000000`, `0x40000000`, and `0x7ffff000` passed.
- A 64 MiB C0 region passed complete write/read byte comparison.
- A 256 MiB region over five iterations reached 1316.15 MiB/s H2C and
  621.61 MiB/s C2H, with C2H data verified.
- A real 384 x 128 exported-weight GEMV matched all 384 INT32 outputs.
- Complete inference produced `Once upon a time t`, issued 378 FPGA GEMV
  operations, and completed in 20.185 seconds.
