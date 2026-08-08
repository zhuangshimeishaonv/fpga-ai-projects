# Qwen2.5 1.5B model for the 2 GiB DDR target

The deployment target is `Qwen/Qwen2.5-1.5B-Instruct`, followed by a small LoRA
continuation on SmolTalk everyday conversations. Starting from an instruction
model provides basic dialogue before local training; the local run adapts it
without attempting an infeasible from-scratch 1.5B pretraining job on an 8 GiB
GPU.

The model has 1,543,569,408 embedding and matrix parameters. Symmetric INT8
packing plus per-output scale records, QKV biases, RMS weights, and descriptors
fits in the 1.5 GiB model region. A 128 MiB INT16 KV region supports 4096 tokens
with 28 layers, two KV heads, and head dimension 128.

## Capacity check

```powershell
python .\capacity_plan.py
```

Expected output: `CAPACITY_PLAN_PASS` and `capacity_report.json`.

## CUDA environment

```powershell
powershell -ExecutionPolicy Bypass -File .\prepare_env.ps1
powershell -ExecutionPolicy Bypass -File .\download_model.ps1
powershell -ExecutionPolicy Bypass -File .\download_dataset.ps1
```

The environment and Hugging Face cache are placed under `E:\accelerator\qwen2g`
because the C drive does not have enough free space.
The model downloader resumes partial files and verifies the official LFS byte
count and SHA-256 before training is allowed to start.
The SmolTalk train and test Parquet files are also pinned by byte count and
official LFS SHA-256, then loaded locally by the trainer.

## LoRA training

```powershell
$env:HF_HOME='E:\accelerator\qwen2g\hf_cache'
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\train_lora.py
```

## 29-layer near-capacity model

The 29-layer path is kept separate from the validated 28-layer runtime. It adds
one residual-identity initialized transformer block, then trains LoRA adapters
on a deterministic English/Chinese basic-dialogue mixture.

```powershell
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\expand_to_29_layers.py
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\prepare_bilingual_dataset.py
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\train_lora.py `
  --target .\target_29.json
```

Expected separate outputs are `E:\accelerator\qwen29\model`,
`E:\accelerator\qwen29\dataset\bilingual-basic`, and
`E:\accelerator\qwen29\lora`. The 29-layer INT8 image estimate is
1,593,942,528 bytes, leaving 16,670,208 bytes in the 1.5 GiB model region.
It requires a matching 29-layer layout, metadata file, HLS loop bound, and
bitstream after the current 28-layer Q14.10 hardware is validated.

If a run is interrupted after a numbered checkpoint has been written, resume
the newest checkpoint without repeating completed optimizer steps:

```powershell
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\train_lora.py --resume
```

The final evaluation defaults to 32 held-out conversations and records loss
only. This avoids retaining the full 151936-logit tensor for every validation
token and avoids the former duplicate epoch-end plus post-training evaluation.

After training, run deterministic basic-dialogue validation:

```powershell
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\validate_dialogue.py
```

It saves all prompts, generated token IDs, and responses to
`E:\accelerator\qwen2g\lora\dialogue_test.json`.

`finalize_training_report.py` validates that the final adapter is byte-for-byte
identical to the completed checkpoint and rewrites `training_result.json` with
the full optimizer-step and loss history.

The trainer reads `E:\accelerator\qwen2g\model` with
`local_files_only=True`, so training does not depend on live model downloads.

Expected output: `E:\accelerator\qwen2g\lora\final_adapter` and
`training_result.json`. The completed run reached 142/142 optimizer steps,
with loss 2.1082 at the first recorded step, 0.6583 at the last step, and
evaluation loss 0.60660356. `validate_dialogue.py` passed Chinese
self-introduction, encouragement, and simple arithmetic prompts.

## Quantized export

```powershell
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\export_quantized.py
E:\accelerator\qwen2g\.venv\Scripts\python.exe .\verify_quantized.py
```

The exporter merges the final adapter, performs symmetric per-row INT8
quantization, stores each scale as a 19-bit value in a 32-bit Q0.24 record,
tiles every matrix in 4x16 order, and writes the C0 DDR image. It rejects a
scale that cannot be represented instead of silently truncating it.

After export, `verify_quantized.py` independently checks hashes, load addresses,
all 113 matrix regions, and three decoded rows from every matrix against the
merged source model.

The accepted output is `E:\accelerator\qwen2g\quantized\model.bin`,
1,547,047,424 bytes, SHA-256
`ade906fe0d2430037ae24482ba00a589873580d5ffbb4d173ff55e1a546f3440`.
The maximum sampled dequantization error is 0.001560211.
