# Windows GEMV host test

`gemv_host.exe` controls the HLS accelerator through the XDMA H2C/C2H channels.
The AXI4-Lite register window starts at `0x100200000`; pointers are 64-bit and
the standard HLS `ap_ctrl_hs` bits are used (`ap_start` bit 0, `ap_done` bit 1).

Build with `build.bat`. Generate the real-model test vector with:

```powershell
C:\Users\minga\Desktop\vps\tiny-llm-fpga\.venv\Scripts\python.exe make_hardware_test.py
```

After loading the sparse DDR image and writing `input_i8.bin` to `0x81000000`:

```bat
bin\gemv_host.exe run --weights 0x00162000 --input 0x81000000 ^
  --output 0x85100000 --rows 384 --cols 128 ^
  --output-file actual_i32.bin --expected expected_i32.bin
```

Expected output is `GEMV PASSED` with exact element-by-element INT32 agreement.

For the complete remote acceptance flow, copy `02_memory/output` beside this
directory and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\deploy_and_test.ps1
```

This discovers XDMA, verifies both 2 GiB DDR channels including the
`0x7fffffff/0x80000000` boundary, runs two 256 MiB bandwidth tests, loads the
sparse model image, and performs the exact real-weight GEMV comparison.
