$ErrorActionPreference = 'Continue'

Write-Output '=== TFTP ==='
Get-ChildItem 'C:\FPGA\de1soc_linux\tftp' -File -ErrorAction SilentlyContinue |
    Select-Object Name, Length, LastWriteTime

Write-Output '=== ROOT ==='
Get-ChildItem 'C:\FPGA\de1soc_linux' -File -ErrorAction SilentlyContinue |
    Select-Object Name, Length, LastWriteTime

Write-Output '=== PROCESSES ==='
Get-Process python, openocd -ErrorAction SilentlyContinue |
    Select-Object Id, ProcessName, StartTime, Path

Write-Output '=== TFTP LOG ==='
Get-Content 'C:\FPGA\de1soc_linux\tftp.log' -Tail 40 -ErrorAction SilentlyContinue
