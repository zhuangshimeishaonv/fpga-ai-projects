$ErrorActionPreference = 'Stop'

$sourceRoot = 'C:\FPGA\de1soc_doom_desktop\tftp'
$serverRoot = 'C:\FPGA\de1soc_linux\tftp'
$taskName = 'DE1SocTftpServer'
$openOcd = 'C:\FPGA\intelFPGA_lite\25.1\quartus\bin64\openocd.exe'
$jtagConfig = 'C:\FPGA\de1soc_doom_desktop\jtag_boot_restore_uboot.cfg'

foreach ($path in @($sourceRoot, $serverRoot, $openOcd, $jtagConfig,
    'C:\Users\viva\u-boot-spl-working.bin',
    'C:\FPGA\de1soc_linux\jtag\u-boot-autoprovision.bin')) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Missing deployment prerequisite: $path"
    }
}

Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
Copy-Item -LiteralPath (Get-ChildItem -LiteralPath $sourceRoot -File).FullName `
    -Destination $serverRoot -Force
Remove-Item 'C:\FPGA\de1soc_linux\tftp.log', `
    'C:\FPGA\de1soc_linux\tftp.err' -Force -ErrorAction SilentlyContinue
Start-ScheduledTask -TaskName $taskName
Start-Sleep -Seconds 3

$endpoint = Get-NetUDPEndpoint -LocalPort 69 -ErrorAction Stop
Write-Output "TFTP_READY pid=$($endpoint.OwningProcess) root=$serverRoot"
Get-NetIPAddress -AddressFamily IPv4 |
    Where-Object { $_.IPAddress -like '192.168.*' } |
    Sort-Object InterfaceIndex, IPAddress |
    ForEach-Object { Write-Output "IP_READY if=$($_.InterfaceAlias) address=$($_.IPAddress)/$($_.PrefixLength)" }

$ErrorActionPreference = 'Continue'
& $openOcd -f $jtagConfig 2>&1 | ForEach-Object { Write-Output $_.ToString() }
$ErrorActionPreference = 'Stop'
if ($LASTEXITCODE -ne 0) {
    throw "OpenOCD provisioning launch failed: $LASTEXITCODE"
}
Write-Output 'JTAG_PROVISION_LAUNCH_PASS'
