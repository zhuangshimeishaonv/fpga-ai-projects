param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_gpu_gate',
    [string]$QuartusRoot = 'C:\FPGA\intelFPGA_lite\25.1\quartus',
    [string]$BoardAddress = '192.168.1.255',
    [string]$BindAddress = '192.168.1.2',
    [switch]$SkipWad
)

$ErrorActionPreference = 'Stop'

$openOcd = Join-Path $QuartusRoot 'bin64\openocd.exe'
$loaderCfg = Join-Path $DeployDir 'jtag_start_net_loader.cfg'
$wadVerifyCfg = Join-Path $DeployDir 'jtag_verify_wad_resident.cfg'
$sender = Join-Path $DeployDir 'udp_loader_send.py'
$wad = Join-Path $DeployDir 'freedoom1.wad'
$doom = Join-Path $DeployDir 'doom_console.bin'
$voxelcraft = Join-Path $DeployDir 'voxelcraft.bin'
$console = Join-Path $DeployDir 'game_console.bin'

$required = @($openOcd, $loaderCfg, $sender, $doom, $voxelcraft, $console)
if ($SkipWad) { $required += $wadVerifyCfg }
else { $required += $wad }
foreach ($file in $required) {
    if (-not (Test-Path -LiteralPath $file)) {
        throw "Missing required file: $file"
    }
}

# This launcher deliberately does not reprogram the FPGA. DDR calibration and
# the verified GPU SOF must already be active. Reprogramming a live HPS/FPGA
# bridge without the halt gate can wedge the Cortex-A9.
$env:DE1SOC_DEPLOY_DIR = $DeployDir.Replace('\', '/')
& $openOcd -f $loaderCfg
if ($LASTEXITCODE -ne 0) { throw "JTAG network-loader start failed: $LASTEXITCODE" }

# Skipping the 28 MiB WAD upload is safe only while its DDR header is still
# intact. Check it after the network loader has taken over CPU0, when the MMU
# and caches are disabled; probing an arbitrary running game here can disturb
# its restored debug state.
if ($SkipWad) {
    & $openOcd -f $wadVerifyCfg
    if ($LASTEXITCODE -ne 0) {
        Write-Warning 'Resident WAD validation failed; forcing a full WAD upload.'
        $SkipWad = $false
        if (-not (Test-Path -LiteralPath $wad)) {
            throw "Missing required file for WAD recovery: $wad"
        }
    }
}

$sendCommon = @(
    $sender,
    '--host', $BoardAddress,
    '--bind-ip', $BindAddress,
    '--chunk', '1400',
    '--timeout', '0.25',
    '--retries', '40'
)

if (-not $SkipWad) {
    & py -3 @sendCommon $wad '--destination' '0x10000000'
    if ($LASTEXITCODE -ne 0) { throw "FreeDoom WAD transfer failed: $LASTEXITCODE" }
}

& py -3 @sendCommon $doom '--destination' '0x01000000'
if ($LASTEXITCODE -ne 0) { throw "Doom transfer failed: $LASTEXITCODE" }

& py -3 @sendCommon $voxelcraft '--destination' '0x06800000'
if ($LASTEXITCODE -ne 0) { throw "VoxelCraft transfer failed: $LASTEXITCODE" }

& py -3 @sendCommon $console '--destination' '0x06000000' '--execute'
if ($LASTEXITCODE -ne 0) { throw "Console transfer/start failed: $LASTEXITCODE" }

"GAME_CONSOLE_START_PASS menu=0x06000000 voxelcraft=0x06800000 doom=0x01000000 wad=0x10000000"
