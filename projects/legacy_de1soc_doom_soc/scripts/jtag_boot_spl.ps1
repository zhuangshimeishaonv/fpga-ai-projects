param(
    [string]$OpenOcd = 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe',
    [string]$Config = 'C:\Users\viva\openocd_cyclone5_hps.cfg',
    [string]$Spl = 'C:\Users\viva\u-boot-spl-dtb.bin'
)

$ErrorActionPreference = 'Stop'

foreach ($path in @($OpenOcd, $Config, $Spl)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required file not found: $path"
    }
}

$splForOpenOcd = $Spl -replace '\\', '/'
$commands = @(
    'init'
    'halt'
    "load_image $splForOpenOcd 0xffff0000 bin"
    "verify_image $splForOpenOcd 0xffff0000 bin"
    'reg pc 0xffff0000'
    'resume'
    'sleep 2000'
    'shutdown'
) -join '; '

$ErrorActionPreference = 'Continue'
& $OpenOcd -f $Config -c $commands 2>&1 | ForEach-Object {
    Write-Output $_.ToString()
}
$openOcdExit = $LASTEXITCODE
if ($openOcdExit -ne 0) {
    throw "OpenOCD failed with exit code $openOcdExit"
}

Write-Output 'SPL loaded, verified, and started at 0xffff0000.'
