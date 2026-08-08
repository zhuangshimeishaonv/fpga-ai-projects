$ErrorActionPreference = 'Continue'
Get-NetAdapter | Select-Object Name, InterfaceDescription, Status, LinkSpeed, MacAddress, ifIndex
Get-NetIPAddress -AddressFamily IPv4 | Select-Object InterfaceAlias, IPAddress, PrefixLength
ping.exe -n 2 -w 500 192.168.1.3
arp.exe -a
Get-NetUDPEndpoint -LocalPort 69 | Select-Object LocalAddress, LocalPort, OwningProcess
Get-Process -Id (Get-NetUDPEndpoint -LocalPort 69).OwningProcess | Select-Object Id, ProcessName, Path, StartTime
