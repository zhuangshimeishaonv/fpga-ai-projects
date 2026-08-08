$ErrorActionPreference = 'Stop'
$root = 'C:\FPGA\de1soc_linux\tftp'
$python = 'C:\Users\viva\AppData\Local\Programs\Python\Python312\python.exe'
$server = 'C:\FPGA\de1soc_linux\tftp_readonly_server.py'
$log = 'C:\FPGA\de1soc_linux\tftp.log'

foreach ($path in @(
    $root,
    $python,
    $server,
    "$root\restore_original_p3.env",
    "$root\mmcblk0p3-preloader.img",
    "$root\restore.marker"
)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Missing required restore input: $path"
    }
}

$existingBootEnv = "$root\boot.env"
$savedBootEnv = "$root\boot.env.full-provision.bak"
if ((Test-Path -LiteralPath $existingBootEnv) -and
    -not (Test-Path -LiteralPath $savedBootEnv)) {
    Copy-Item -LiteralPath $existingBootEnv -Destination $savedBootEnv
}
Copy-Item -LiteralPath "$root\restore_original_p3.env" -Destination $existingBootEnv -Force

$markers = @(
    'restore_mmc_dev_pass.marker', 'restore_mmc_dev_fail.marker',
    'restore_mmc_rescan_pass.marker', 'restore_mmc_rescan_fail.marker',
    'restore_p3_start_pass.marker', 'restore_p3_start_fail.marker',
    'restore_p3_tftp_fail.marker', 'restore_p3_size_fail.marker',
    'restore_p3_write_fail.marker', 'restore_p3_read_fail.marker',
    'restore_p3_crc_pass.marker', 'restore_p3_crc_fail.marker'
)
foreach ($name in $markers) {
    Copy-Item -LiteralPath "$root\restore.marker" -Destination "$root\$name" -Force
}

Get-CimInstance Win32_Process |
    Where-Object { $_.CommandLine -like '*tftp_readonly_server.py*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

if (Test-Path -LiteralPath $log) {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    Move-Item -LiteralPath $log -Destination "$log.$stamp.bak"
}

$arguments = @(
    '-u', $server, $root,
    '--bind', '192.168.1.143', '--port', '69'
)
Start-Process -FilePath $python -ArgumentList $arguments -WindowStyle Hidden -RedirectStandardOutput $log -RedirectStandardError 'C:\FPGA\de1soc_linux\tftp.err'
Start-Sleep -Seconds 2

$udp = Get-NetUDPEndpoint -LocalAddress 192.168.1.143 -LocalPort 69 -ErrorAction SilentlyContinue
if (-not $udp) {
    throw 'TFTP server did not bind UDP 192.168.1.143:69'
}

Get-FileHash -Algorithm SHA256 $existingBootEnv, "$root\mmcblk0p3-preloader.img", $server |
    Select-Object Path, Hash
Get-Content -LiteralPath $log
Write-Output 'REMOTE_P3_RESTORE_READY'
