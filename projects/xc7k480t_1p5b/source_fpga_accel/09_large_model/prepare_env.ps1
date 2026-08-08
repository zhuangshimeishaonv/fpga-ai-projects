$ErrorActionPreference = "Stop"

$Python = "C:\Users\minga\.cache\codex-runtimes\codex-primary-runtime\dependencies\python\python.exe"
$Root = "E:\accelerator\qwen2g"
$Venv = Join-Path $Root ".venv"
$env:HF_HOME = Join-Path $Root "hf_cache"
$env:HF_DATASETS_CACHE = Join-Path $env:HF_HOME "datasets"
$env:PIP_CACHE_DIR = Join-Path $Root "pip_cache"
$env:TEMP = Join-Path $Root "tmp"
$env:TMP = $env:TEMP
$TorchWheel = Join-Path $Root "downloads\torch-2.11.0+cu128-cp312-cp312-win_amd64.whl"
$TorchUrl = "https://mirrors.aliyun.com/pytorch-wheels/cu128/torch-2.11.0%2Bcu128-cp312-cp312-win_amd64.whl"
$TorchSha256 = "7c78215c3af4f62e63f2b2e360f1722fc719b0853c7ac22666483d9810613a4c"

New-Item -ItemType Directory -Force -Path $Root, $env:HF_HOME, $env:PIP_CACHE_DIR, $env:TEMP, (Split-Path $TorchWheel) | Out-Null
if (-not (Test-Path $Venv)) {
    & $Python -m venv $Venv
}

$Py = Join-Path $Venv "Scripts\python.exe"
& $Py -m ensurepip --upgrade
if ((-not (Test-Path $TorchWheel)) -or ((Get-FileHash $TorchWheel -Algorithm SHA256).Hash.ToLowerInvariant() -ne $TorchSha256)) {
    & curl.exe -L --fail --retry 20 --retry-all-errors --connect-timeout 30 --continue-at - --output $TorchWheel $TorchUrl
    if ($LASTEXITCODE -ne 0) { throw "Torch wheel download failed with exit code $LASTEXITCODE" }
}
$ActualTorchHash = (Get-FileHash $TorchWheel -Algorithm SHA256).Hash.ToLowerInvariant()
if ($ActualTorchHash -ne $TorchSha256) {
    throw "Torch wheel SHA256 mismatch: $ActualTorchHash"
}
& $Py -m pip install --timeout 600 --retries 20 $TorchWheel
& $Py -m pip install --timeout 600 --retries 20 -r (Join-Path $PSScriptRoot "requirements.txt")
& $Py -c "import torch; assert torch.cuda.is_available(); print('CUDA_ENV_READY', torch.__version__, torch.cuda.get_device_name(0))"
