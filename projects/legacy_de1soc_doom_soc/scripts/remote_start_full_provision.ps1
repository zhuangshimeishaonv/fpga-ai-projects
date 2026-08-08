$ErrorActionPreference = 'Stop'
$root = 'C:\FPGA\de1soc_linux'
$tftp = Join-Path $root 'tftp'

# Restore the full-image command environment after the one-partition recovery run.
Copy-Item (Join-Path $tftp 'boot.env.full-provision.bak') (Join-Path $tftp 'boot.env') -Force

Get-Process python -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.ToLowerInvariant().Contains('python') } |
    Stop-Process -Force -ErrorAction SilentlyContinue

$stdout = Join-Path $root 'tftp.log'
$stderr = Join-Path $root 'tftp.err'
Remove-Item $stdout, $stderr -Force -ErrorAction SilentlyContinue
$python = 'C:\Users\viva\AppData\Local\Programs\Python\Python312\python.exe'
Start-Process -FilePath $python `
    -ArgumentList @((Join-Path $root 'tftp_readonly_server.py'), $tftp, '--bind', '192.168.1.143', '--port', '69') `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr -WindowStyle Hidden
Start-Sleep -Seconds 2

$udp = Get-NetUDPEndpoint -LocalAddress '192.168.1.143' -LocalPort 69 -ErrorAction Stop
Write-Output "FULL_PROVISION_ENV_READY bytes=$((Get-Item (Join-Path $tftp 'boot.env')).Length)"
Write-Output "TFTP_READY pid=$($udp.OwningProcess)"
