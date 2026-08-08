# Full-FPGA Qwen host runtime

This directory is the thin host boundary for `qwen2g_generate`. The C program
owns XDMA file handles and AXI-Lite registers. Python owns only the Qwen chat
template, tokenization, and decoding. No Transformer layer is executed on the
host.

## Files

- `qwen_fpga.c`: SetupAPI enumeration, chunked C0 image loading, MIG status,
  prompt/result DMA, HLS register programming, completion polling, and status
  validation.
- `xdma_public.h`: the installed XDMA driver's device-interface GUID.
- `build.bat`: warning-clean x64 MSVC build.
- `chat.py`: image hash validation and single-turn/interactive tokenization.

## Build

```bat
build.bat
```

Expected output: `bin\qwen_fpga.exe`.

## Runtime layout

- Metadata: `metadata_q14_10_score22.bin` at `0x00000000`, 16 MiB.
- Model: `0x01000000`, 1,547,047,424 bytes.
- Prompt tokens: `0x79000000`.
- Result tokens: `0x79010000`.
- Qwen AXI-Lite: `0x100200000`.
- MIG status GPIO: `0x100300000`.

## Operation

After the user manually programs the accepted new bitstream and the PCIe
endpoint is enumerated:

```powershell
python .\chat.py info
python .\chat.py load
python .\chat.py ask --prompt "Hello" --max-new-tokens 64
python .\chat.py interactive --max-new-tokens 64
```

`load` verifies the 24-bit Q10 metadata and model SHA-256 values before
transferring approximately 1.55 GB. It is required once after every FPGA power
loss or reconfiguration. The old `metadata.bin` remains reserved for the old
16-bit bitstream and must not be mixed with the new image.
The generation path is deterministic argmax; it does not currently implement
temperature or sampling.

## Chat locally with the FPGA in the remote PC

The remote host keeps the XDMA driver, native runtime, and quantized image.
This PC keeps the tokenizer and sends only prompt/result token files over SSH.

```powershell
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\remote_chat.py info
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\remote_chat.py load
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\remote_chat.py ask --prompt "hello"
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\remote_chat.py interactive
```

Run `load_remote_model.bat` once after FPGA reconfiguration or DDR reset, then
launch `start_remote_chat.bat`. The defaults use remote host `192.168.1.143`,
user `viva`, the existing SSH key, and the local tokenizer at
`E:\accelerator\qwen2g\model`.

For the Windows graphical client, double-click `start_remote_gui.bat`. It can
check FPGA status, load the model, keep multi-turn chat history, show live
prefill/token progress, and display the raw hardware runtime log. Generation
stops when the model emits EOS; a hidden 32-token cap prevents runaway jobs. If
the FPGA reaches the cap without either Qwen end token, the GUI rejects the
result instead of displaying a potentially corrupted response.
It never programs the FPGA or reboots either PC.
