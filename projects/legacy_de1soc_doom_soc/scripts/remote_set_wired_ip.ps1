$ErrorActionPreference = 'Stop'
$interfaceIndex = 6
$address = '192.168.50.1'
$boardSubnetAddress = '192.168.1.2'

Get-NetIPAddress -InterfaceIndex $interfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -eq $address } |
    Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
New-NetIPAddress -InterfaceIndex $interfaceIndex -IPAddress $address -PrefixLength 24 -AddressFamily IPv4 | Out-Null
if (-not (Get-NetIPAddress -InterfaceIndex $interfaceIndex -IPAddress $boardSubnetAddress -ErrorAction SilentlyContinue)) {
    New-NetIPAddress -InterfaceIndex $interfaceIndex -IPAddress $boardSubnetAddress -PrefixLength 24 -AddressFamily IPv4 | Out-Null
}
Get-NetRoute -DestinationPrefix '192.168.1.3/32' -ErrorAction SilentlyContinue | Remove-NetRoute -Confirm:$false
New-NetRoute -DestinationPrefix '192.168.1.3/32' -InterfaceIndex $interfaceIndex -NextHop '0.0.0.0' -RouteMetric 1 | Out-Null
Write-Output "WIRED_STATIC_IP_READY ifIndex=$interfaceIndex addresses=$address/24,$boardSubnetAddress/24 board_route=192.168.1.3/32"
