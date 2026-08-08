param(
    [ValidateRange(0, 6)][int]$Page,
    [string]$LocalIp = '192.168.10.1',
    [string]$BoardIp = '192.168.10.2',
    [int]$Port = 5005
)

$ErrorActionPreference = 'Stop'

function Get-Crc32([byte[]]$Data) {
    [uint32]$crc = [uint32]::MaxValue
    [uint32]$polynomial = [uint32]::Parse(
        'EDB88320', [Globalization.NumberStyles]::HexNumber)
    foreach ($byte in $Data) {
        $crc = $crc -bxor [uint32]$byte
        for ($bit = 0; $bit -lt 8; ++$bit) {
            if (($crc -band 1) -ne 0) {
                $crc = [uint32](($crc -shr 1) -bxor $polynomial)
            } else {
                $crc = [uint32]($crc -shr 1)
            }
        }
    }
    return [uint32]($crc -bxor [uint32]::MaxValue)
}

$payload = [byte[]]@([byte]$Page)
$packet = New-Object byte[] 17
[Array]::Copy([Text.Encoding]::ASCII.GetBytes('UAVC'), 0, $packet, 0, 4)
[Array]::Copy([BitConverter]::GetBytes([uint16]1), 0, $packet, 4, 2)
[Array]::Copy([BitConverter]::GetBytes([uint16]5), 0, $packet, 6, 2)
[Array]::Copy([BitConverter]::GetBytes([uint16]1), 0, $packet, 8, 2)
[Array]::Copy([BitConverter]::GetBytes([uint16]1), 0, $packet, 10, 2)
[Array]::Copy([BitConverter]::GetBytes((Get-Crc32 $payload)), 0,
              $packet, 12, 4)
$packet[16] = [byte]$Page

$udp = New-Object Net.Sockets.UdpClient(
    (New-Object Net.IPEndPoint([Net.IPAddress]::Parse($LocalIp), 0)))
$udp.Client.ReceiveTimeout = 5000
try {
    $target = New-Object Net.IPEndPoint(
        [Net.IPAddress]::Parse($BoardIp), $Port)
    [void]$udp.Send($packet, $packet.Length, $target)
    $sender = New-Object Net.IPEndPoint([Net.IPAddress]::Any, 0)
    $reply = $udp.Receive([ref]$sender)
    if ($reply.Length -lt 56 -or
        [Text.Encoding]::ASCII.GetString($reply, 0, 4) -ne 'UAVR' -or
        [BitConverter]::ToUInt16($reply, 6) -ne 5) {
        throw 'Invalid display-page response.'
    }
    "DISPLAY_PAGE_SET page=$Page"
} finally {
    $udp.Dispose()
}
