param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_ddr_stage0',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus',
    [Parameter(Mandatory=$true)][string]$ExpectedSofSha256,
    [Parameter(Mandatory=$true)][string]$ExpectedBinSha256
)

$ErrorActionPreference = 'Stop'
$sof = Join-Path $DeployDir 'hps_ddr_bringup.sof'
$bin = Join-Path $DeployDir 'ddr_stage0.bin'
$cfg = Join-Path $DeployDir 'jtag_run_ddr_stage0.cfg'
$jtagConfig = Join-Path $QuartusRoot 'bin64\jtagconfig.exe'
$quartusPgm = Join-Path $QuartusRoot 'bin64\quartus_pgm.exe'
$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'

foreach ($file in @($sof, $bin, $cfg, $jtagConfig, $quartusPgm, $openOcd)) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Missing required file: $file" }
}

$sofHash = (Get-FileHash -LiteralPath $sof -Algorithm SHA256).Hash
$binHash = (Get-FileHash -LiteralPath $bin -Algorithm SHA256).Hash
if ($sofHash -ne $ExpectedSofSha256) {
    throw "SOF hash mismatch: expected=$ExpectedSofSha256 actual=$sofHash"
}
if ($binHash -ne $ExpectedBinSha256) {
    throw "stage0 hash mismatch: expected=$ExpectedBinSha256 actual=$binHash"
}

$savedPreference = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$chain = (& $jtagConfig 2>&1 | Out-String)
$jtagExit = $LASTEXITCODE
$ErrorActionPreference = $savedPreference
$chain
if ($jtagExit -ne 0) { throw "jtagconfig failed: $jtagExit" }
if (($chain -notmatch '4BA00477') -or ($chain -notmatch '02D120DD')) {
    throw 'Expected DE1-SoC HPS and FPGA JTAG IDs were not both detected'
}

& $quartusPgm -c 1 -m JTAG -o "p;$sof@2"
if ($LASTEXITCODE -ne 0) { throw "SOF programming failed: $LASTEXITCODE" }

& $openOcd -f $cfg
if ($LASTEXITCODE -ne 0) { throw "DDR stage0 JTAG test failed: $LASTEXITCODE" }

"DDR_STAGE0_REMOTE_RUN_PASS sof_sha256=$sofHash bin_sha256=$binHash"
