param(
    [string]$ReleaseName = ('de1soc_uav_channel_' +
        (Get-Date -Format 'yyyyMMdd_HHmmss'))
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
& (Join-Path $PSScriptRoot 'analyze_standard_corner.ps1')
$allViolationResult =
    & (Join-Path $PSScriptRoot 'analyze_all_standard_corner_violations.ps1')
if ($allViolationResult.SetupViolations -ne 0 -or
    $allViolationResult.HoldViolations -ne 0) {
    throw ("All-endpoint timing gate failed: setup={0}, hold={1}" -f
        $allViolationResult.SetupViolations,
        $allViolationResult.HoldViolations)
}

$releaseRoot = Join-Path $projectRoot 'release'
$destination = Join-Path $releaseRoot $ReleaseName
if (Test-Path -LiteralPath $destination) {
    throw "Release directory already exists: $destination"
}
New-Item -ItemType Directory -Path $destination | Out-Null

$files = @(
    'hardware\quartus\output_files\channel_simulator.sof',
    'hardware\quartus\output_files\channel_simulator.fit.rpt',
    'hardware\quartus\output_files\channel_simulator.fit.summary',
    'hardware\quartus\output_files\channel_simulator.sta.rpt',
    'hardware\quartus\output_files\channel_simulator.sta.summary',
    'hardware\channel_system\channel_system.sopcinfo',
    'software\stage0\build\ddr_stage0.bin',
    'software\stage0\build\ddr_stage0.elf',
    'software\channel_runtime\build\channel_runtime.bin',
    'software\channel_runtime\build\channel_runtime.elf',
    'scripts\jtag_halt_verify.cfg',
    'scripts\jtag_run_channel_stage0.cfg',
    'scripts\jtag_run_channel_stage0_raw.cfg',
    'scripts\jtag_load_channel_runtime.cfg',
    'scripts\jtag_load_channel_runtime_cpu.cfg',
    'scripts\jtag_read_model_pipeline_raw.cfg',
    'scripts\jtag_audit_channel_runtime.cfg',
    'scripts\jtag_run_integrated_arm_model.cfg',
    'scripts\jtag_verify_integrated_arm_model.cfg',
    'scripts\jtag_audit_arm_model_pl_store.cfg',
    'scripts\halt_and_verify_hps.ps1',
    'scripts\program_channel_sof_and_stage0.ps1',
    'scripts\load_channel_runtime.ps1',
    'scripts\verify_realtime_vga.py',
    'scripts\dump_realtime_window.sh',
    'scripts\compare_realtime_capture.py',
    'host\matlab\De1SocChannelClient.m',
    'host\matlab\RealtimeChannelDashboardApp.m',
    'host\matlab\ChannelConvolutionEthApp.m',
    'verification\golden\numerical_contracts.json',
    'verification\golden\source_provenance.json',
    'verification\simulation\modelsim_throughput.log',
    'verification\lint\iverilog_wall.log',
    'verification\lint\rtl_lint_summary.md',
    'verification\timing\standard_corner_all_groups.json',
    'verification\timing\standard_corner_all_groups.md',
    'verification\timing\standard_corner_all_setup_violations.tsv',
    'verification\timing\standard_corner_all_hold_violations.tsv',
    'verification\timing\standard_corner_all_setup_violations.rpt',
    'verification\timing\standard_corner_all_hold_violations.rpt',
    'verification\timing\standard_corner_all_violation_counts.txt',
    'verification\timing\standard_corner_all_violations_grouped.md',
    'verification\hardware\20260730_reboot_bringup.txt',
    'verification\hardware\20260731_arm_model_hardware_acceptance.md',
    'verification\hardware\20260731_runtime_model_integration.md',
    'verification\hardware\20260731_integrated_model\integrated_model_h.bin',
    'verification\hardware\20260731_integrated_model\integrated_model_d.bin',
    'verification\hardware\20260731_integrated_model\channel_runtime_accepted.bin',
    'verification\hardware\20260802_realtime_vga\board_realtime_hd_capture.bin',
    'verification\hardware\20260802_realtime_vga\pc_realtime_hd.bin',
    'README.md',
    'docs\ARCHITECTURE.md',
    'docs\BUILD_AND_RUN.md',
    'docs\REGISTER_MAP.md',
    'docs\VALIDATION.md',
    'docs\REALTIME_VGA_VALIDATION.md',
    'docs\SPARSE_REALTIME_CHECKPOINT_20260802.md'
)

foreach ($relative in $files) {
    $source = Join-Path $projectRoot $relative
    if (-not (Test-Path -LiteralPath $source)) {
        throw "Missing release input: $source"
    }
    $target = Join-Path $destination $relative
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) |
        Out-Null
    Copy-Item -LiteralPath $source -Destination $target
}

$deploy = Join-Path $destination 'deploy'
New-Item -ItemType Directory -Path $deploy | Out-Null
$flatDeployFiles = [ordered]@{
    'channel_simulator.sof' =
        'hardware\quartus\output_files\channel_simulator.sof'
    'ddr_stage0.bin' = 'software\stage0\build\ddr_stage0.bin'
    'channel_runtime.bin' =
        'software\channel_runtime\build\channel_runtime.bin'
    'jtag_halt_verify.cfg' = 'scripts\jtag_halt_verify.cfg'
    'jtag_run_channel_stage0.cfg' = 'scripts\jtag_run_channel_stage0.cfg'
    'jtag_run_channel_stage0_raw.cfg' =
        'scripts\jtag_run_channel_stage0_raw.cfg'
    'jtag_load_channel_runtime.cfg' =
        'scripts\jtag_load_channel_runtime.cfg'
    'jtag_load_channel_runtime_cpu.cfg' =
        'scripts\jtag_load_channel_runtime_cpu.cfg'
    'jtag_read_model_pipeline_raw.cfg' =
        'scripts\jtag_read_model_pipeline_raw.cfg'
    'jtag_audit_channel_runtime.cfg' =
        'scripts\jtag_audit_channel_runtime.cfg'
    'jtag_run_integrated_arm_model.cfg' =
        'scripts\jtag_run_integrated_arm_model.cfg'
    'jtag_verify_integrated_arm_model.cfg' =
        'scripts\jtag_verify_integrated_arm_model.cfg'
    'jtag_audit_arm_model_pl_store.cfg' =
        'scripts\jtag_audit_arm_model_pl_store.cfg'
    'halt_and_verify_hps.ps1' = 'scripts\halt_and_verify_hps.ps1'
    'program_channel_sof_and_stage0.ps1' =
        'scripts\program_channel_sof_and_stage0.ps1'
    'load_channel_runtime.ps1' = 'scripts\load_channel_runtime.ps1'
}
foreach ($name in $flatDeployFiles.Keys) {
    Copy-Item -LiteralPath (Join-Path $projectRoot $flatDeployFiles[$name]) `
        -Destination (Join-Path $deploy $name)
}

$manifest = foreach ($file in
    (Get-ChildItem -LiteralPath $destination -File -Recurse |
     Sort-Object FullName)) {
    $relative = $file.FullName.Substring($destination.Length + 1)
    $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    "$hash  $relative"
}
$manifest | Set-Content -LiteralPath (Join-Path $destination 'SHA256SUMS.txt') `
    -Encoding ascii

$archive = "$destination.zip"
Compress-Archive -LiteralPath $destination -DestinationPath $archive
Write-Output "RELEASE_DIRECTORY=$destination"
Write-Output "RELEASE_ARCHIVE=$archive"
Get-FileHash -LiteralPath $archive -Algorithm SHA256
