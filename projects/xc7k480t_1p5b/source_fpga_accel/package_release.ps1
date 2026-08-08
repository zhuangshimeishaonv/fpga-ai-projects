[CmdletBinding()]
param(
    [string]$OutputDir = 'C:\Users\minga\Desktop\vps\release\xc7k480t_tiny_llm'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$fpga = $PSScriptRoot
$model = Join-Path $root 'tiny_llm\artifacts\int8_export'
$buildRoot = 'E:\accelerator\project_1_c0_fallback'
$bit = Join-Path $buildRoot 'output\design_1_wrapper_c0_fallback_gemv_x4.bit'
$releaseRoot = [System.IO.Path]::GetFullPath((Join-Path $root 'release'))
$resolvedOutput = [System.IO.Path]::GetFullPath($OutputDir)
if (-not $resolvedOutput.StartsWith($releaseRoot + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "OutputDir must stay under $releaseRoot"
}
$OutputDir = $resolvedOutput

if (Test-Path -LiteralPath $OutputDir) {
    Remove-Item -LiteralPath $OutputDir -Recurse -Force
}

$dirs = @(
    $OutputDir,
    (Join-Path $OutputDir 'bitstream'),
    (Join-Path $OutputDir 'bitstream\reports'),
    (Join-Path $OutputDir 'ddr_tool'),
    (Join-Path $OutputDir 'host'),
    (Join-Path $OutputDir 'host\test_vector'),
    (Join-Path $OutputDir 'model'),
    (Join-Path $OutputDir 'runtime')
)
foreach ($dir in $dirs) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
}

Copy-Item -LiteralPath $bit -Destination (Join-Path $OutputDir 'bitstream')
Copy-Item -LiteralPath (Join-Path $fpga '03_vivado\mig_reset_cdc.xdc') -Destination (Join-Path $OutputDir 'bitstream')
foreach ($report in @(
    'final_timing_summary.rpt',
    'final_drc.rpt',
    'final_utilization.rpt',
    'final_clock_interaction.rpt'
)) {
    Copy-Item -LiteralPath (Join-Path $buildRoot "reports\$report") `
        -Destination (Join-Path $OutputDir 'bitstream\reports')
}
foreach ($report in @(
    'design_1_wrapper_route_status.rpt',
    'design_1_wrapper_bus_skew_postroute_physopted.rpt'
)) {
    Copy-Item -LiteralPath (Join-Path $buildRoot "project_1_c0_fallback.runs\impl_1\$report") `
        -Destination (Join-Path $OutputDir 'bitstream\reports')
}
Copy-Item -LiteralPath (Join-Path $fpga '04_host\deploy_and_test.ps1') -Destination (Join-Path $OutputDir 'host')
Copy-Item -LiteralPath (Join-Path $fpga '04_host\gemv_host.c') -Destination (Join-Path $OutputDir 'host')
Copy-Item -LiteralPath (Join-Path $fpga '04_host\xdma_public.h') -Destination (Join-Path $OutputDir 'host')
Copy-Item -LiteralPath (Join-Path $fpga '04_host\build.bat') -Destination (Join-Path $OutputDir 'host')
Copy-Item -Path (Join-Path $fpga '04_host\test_vector\*') -Destination (Join-Path $OutputDir 'host\test_vector')
Copy-Item -Path (Join-Path $fpga '02_memory\output\*') -Destination (Join-Path $OutputDir 'model')
Copy-Item -LiteralPath (Join-Path $fpga 'RELEASE_README.md') -Destination (Join-Path $OutputDir 'README.md')
Copy-Item -LiteralPath (Join-Path $fpga 'HARDWARE_ACCEPTANCE.md') -Destination $OutputDir

$runtimeModel = Join-Path $OutputDir 'runtime\model'
New-Item -ItemType Directory -Force -Path $runtimeModel | Out-Null
foreach ($name in @('manifest.json', 'model.bin', 'tokenizer.json')) {
    Copy-Item -LiteralPath (Join-Path $model $name) -Destination $runtimeModel
}
Copy-Item -LiteralPath (Join-Path $fpga '05_runtime\runtime.py') -Destination (Join-Path $OutputDir 'runtime')
Copy-Item -LiteralPath (Join-Path $fpga '07_host_runtime\hardware_runtime.py') -Destination (Join-Path $OutputDir 'runtime')
Copy-Item -LiteralPath (Join-Path $fpga '07_host_runtime\hardware_cli.py') -Destination (Join-Path $OutputDir 'runtime')
Copy-Item -LiteralPath (Join-Path $fpga '07_host_runtime\run_c0_acceptance.ps1') -Destination (Join-Path $OutputDir 'runtime')
Copy-Item -LiteralPath (Join-Path $fpga '07_host_runtime\README.md') -Destination (Join-Path $OutputDir 'runtime')
New-Item -ItemType Directory -Force -Path (Join-Path $OutputDir 'runtime\test_vector') | Out-Null
Copy-Item -Path (Join-Path $fpga '04_host\test_vector\*') -Destination (Join-Path $OutputDir 'runtime\test_vector')
Copy-Item -LiteralPath (Join-Path $fpga '05_runtime\requirements.txt') -Destination (Join-Path $OutputDir 'runtime')
Copy-Item -LiteralPath (Join-Path $root 'xdma_ddr_tool\xdma_ddr.c') -Destination (Join-Path $OutputDir 'ddr_tool')
Copy-Item -LiteralPath (Join-Path $root 'xdma_ddr_tool\xdma_public.h') -Destination (Join-Path $OutputDir 'ddr_tool')
Copy-Item -LiteralPath (Join-Path $root 'xdma_ddr_tool\build.bat') -Destination (Join-Path $OutputDir 'ddr_tool')

$timingReport = Get-Content -LiteralPath (Join-Path $buildRoot 'reports\final_timing_summary.rpt')
$summaryHeader = $timingReport | Select-String '^\s+WNS\(ns\)\s+TNS\(ns\)' | Select-Object -First 1
if (-not $summaryHeader) {
    throw 'Unable to find final timing summary header'
}
$summaryLine = $timingReport[($summaryHeader.LineNumber)..($summaryHeader.LineNumber + 4)] |
    Select-String '^\s+-?\d+\.\d+\s+-?\d+\.\d+\s+\d+\s+' |
    Select-Object -First 1
if (-not $summaryLine) {
    throw 'Unable to parse final timing summary'
}
$timingFields = $summaryLine.Line.Trim() -split '\s+'
$wns = [double]$timingFields[0]
$whs = [double]$timingFields[4]
$bitHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $bit).Hash.ToLowerInvariant()
$modelHash = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $model 'model.bin')).Hash.ToLowerInvariant()
$acceptance = [ordered]@{
    format = 'xc7k480t_tiny_llm_acceptance_v2'
    bitstream = [ordered]@{
        file = 'bitstream/design_1_wrapper_c0_fallback_gemv_x4.bit'
        sha256 = $bitHash
        vivado = '2022.2'
        part = 'xc7k480tffg1156-2'
        pcie = 'Gen2 x4'
        setup_wns_ns = $wns
        hold_whs_ns = $whs
        drc_errors = 0
        bus_skew_violations = 0
        no_clock_pins = 0
    }
    model = [ordered]@{
        parameter_count = 1115264
        file = 'runtime/model/model.bin'
        sha256 = $modelHash
        quantization = 'symmetric INT8 weights and activations, INT32 GEMV accumulation'
    }
    offline_tests = @(
        'six golden runtime tests passed',
        'complete simulated XDMA generation matched tokens and logits',
        'all four layer KV caches matched exactly',
        'packaged remote layout imported successfully'
    )
    hardware_smoke_expected = [ordered]@{
        prompt = 'Once upon a time'
        max_new_tokens = 2
        decoded_text = 'Once upon a time t'
        fpga_gemv_calls = 378
    }
    memory_status = [ordered]@{
        complete_address_map = '0x00000000-0xffffffff'
        accepted_runtime_window = '0x00000000-0x7fffffff'
        channel_0 = 'working'
        channel_1 = 'physical calibration failure reproduced with manufacturer bitstream'
        model_base = '0x00100000'
        input_buffer = '0x01000000'
        output_buffer = '0x01100000'
    }
    hardware_validation = [ordered]@{
        date = '2026-07-19'
        endpoint = 'VEN_10EE&DEV_7024'
        mig_status = '0xcd'
        c0_landmarks = @('0x00000000', '0x40000000', '0x7ffff000')
        bulk_verify_bytes = 67108864
        benchmark_region_bytes = 268435456
        benchmark_iterations = 5
        h2c_mib_per_second = 1316.15
        c2h_mib_per_second = 621.61
        c2h_verified = $true
        real_weight_gemv = '384x128 exact INT32 comparison passed'
        decoded_text = 'Once upon a time t'
        fpga_gemv_calls = 378
        inference_seconds = 20.185
    }
    pending_hardware_tests = @()
    forbidden_automatic_actions = @(
        'FPGA programming',
        'reboot or shutdown',
        'PCIe rescan',
        'device restart'
    )
}
$acceptance | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $OutputDir 'ACCEPTANCE.json') -Encoding utf8

$hashes = Get-ChildItem -LiteralPath $OutputDir -Recurse -File |
    Sort-Object FullName |
    ForEach-Object {
        $hash = Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName
        [pscustomobject]@{
            Path = $_.FullName.Substring($OutputDir.Length + 1).Replace('\', '/')
            Size = $_.Length
            SHA256 = $hash.Hash.ToLowerInvariant()
        }
    }
$hashes | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath (Join-Path $OutputDir 'SHA256SUMS.json') -Encoding utf8

Write-Host "RELEASE_DIR=$OutputDir"
Write-Host "RELEASE_FILES=$($hashes.Count)"
