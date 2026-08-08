param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_yolov5_npu',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus'
)
$ErrorActionPreference = 'Stop'
$cfg = Join-Path $DeployDir 'jtag_halt_verify.cfg'
$jtagConfig = Join-Path $QuartusRoot 'bin64\jtagconfig.exe'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'
$evidence = Join-Path $DeployDir 'halt_evidence.txt'
$saved = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$chain = (& $jtagConfig 2>&1 | Out-String)
$jtagExit = $LASTEXITCODE
$ErrorActionPreference = $saved
if ($jtagExit -ne 0 -or $chain -notmatch '4BA00477' -or
        $chain -notmatch '02D120DD') { throw 'DE1-SoC JTAG chain mismatch.' }
if (Test-Path -LiteralPath $evidence) { Remove-Item -LiteralPath $evidence -Force }
$ErrorActionPreference = 'Continue'
$log = (& $openOcd -f $cfg 2>&1 | Out-String)
$exitCode = $LASTEXITCODE
$ErrorActionPreference = $saved
$log
if ($exitCode -ne 0 -or $log -notmatch 'HPS_HALT_VERIFIED' -or
        $log -match '(?m)^Error:') {
    throw 'CPU0 halt was not proven; refusing FPGA reconfiguration.'
}
@('HPS_HALT_VERIFIED', "timestamp_utc=$((Get-Date).ToUniversalTime().ToString('o'))", $log) |
    Set-Content -LiteralPath $evidence -Encoding UTF8
'NPU_HALT_PHASE_PASS'
