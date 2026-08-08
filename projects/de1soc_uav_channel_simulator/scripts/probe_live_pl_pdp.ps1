param(
    [ValidateSet('Inject', 'Restore')][string]$Mode,
    [string]$LocalIp = '192.168.10.1',
    [string]$BoardIp = '192.168.10.2',
    [int]$Port = 5005
)

$ErrorActionPreference = 'Stop'
$sequence = [uint16]0

function Get-Crc32([byte[]]$Data) {
    [uint32]$crc = [uint32]::MaxValue
    [uint32]$polynomial = [uint32]::Parse(
        'EDB88320', [Globalization.NumberStyles]::HexNumber)
    foreach ($byte in $Data) {
        $crc = $crc -bxor [uint32]$byte
        for ($bit = 0; $bit -lt 8; ++$bit) {
            $crc = if (($crc -band 1) -ne 0) {
                [uint32](($crc -shr 1) -bxor $polynomial)
            } else { [uint32]($crc -shr 1) }
        }
    }
    [uint32]($crc -bxor [uint32]::MaxValue)
}

function Invoke-Control([Net.Sockets.UdpClient]$Udp, [uint16]$Command,
                        [byte[]]$Payload,
                        [Net.IPEndPoint]$Target) {
    $script:sequence = [uint16]($script:sequence + 1)
    $packet = New-Object byte[] (16 + $Payload.Length)
    [Array]::Copy([Text.Encoding]::ASCII.GetBytes('UAVC'), 0, $packet, 0, 4)
    [Array]::Copy([BitConverter]::GetBytes([uint16]1), 0, $packet, 4, 2)
    [Array]::Copy([BitConverter]::GetBytes($Command), 0, $packet, 6, 2)
    [Array]::Copy([BitConverter]::GetBytes($script:sequence), 0, $packet, 8, 2)
    [Array]::Copy([BitConverter]::GetBytes([uint16]$Payload.Length), 0,
                  $packet, 10, 2)
    [Array]::Copy([BitConverter]::GetBytes((Get-Crc32 $Payload)), 0,
                  $packet, 12, 4)
    if ($Payload.Length) {
        [Array]::Copy($Payload, 0, $packet, 16, $Payload.Length)
    }
    [void]$Udp.Send($packet, $packet.Length, $Target)
    $sender = New-Object Net.IPEndPoint([Net.IPAddress]::Any, 0)
    $reply = $Udp.Receive([ref]$sender)
    if ($reply.Length -lt 56 -or
        [Text.Encoding]::ASCII.GetString($reply, 0, 4) -ne 'UAVR' -or
        [BitConverter]::ToUInt16($reply, 6) -ne $Command) {
        throw "Invalid response for command $Command"
    }
}

$udp = New-Object Net.Sockets.UdpClient(
    (New-Object Net.IPEndPoint([Net.IPAddress]::Parse($LocalIp), 0)))
$udp.Client.ReceiveTimeout = 5000
$target = New-Object Net.IPEndPoint([Net.IPAddress]::Parse($BoardIp), $Port)
try {
    # Snapshot 0, path 79 is intentionally unused in the golden set.  Adding
    # a full-scale path at 1.50 us must create a visible live-PDP feature.
    $payload = New-Object byte[] 8
    $payload[0] = 0
    $payload[1] = 79
    $delay = if ($Mode -eq 'Inject') { [uint16]150 } else { [uint16]0 }
    $real = if ($Mode -eq 'Inject') { [uint16]32767 } else { [uint16]0 }
    [Array]::Copy([BitConverter]::GetBytes($delay), 0, $payload, 2, 2)
    [Array]::Copy([BitConverter]::GetBytes($real), 0, $payload, 4, 2)
    [Array]::Copy([BitConverter]::GetBytes([uint16]0), 0, $payload, 6, 2)
    Invoke-Control $udp 2 $payload $target
    Invoke-Control $udp 3 ([byte[]]@()) $target
    Invoke-Control $udp 5 ([byte[]]@(1)) $target
    "LIVE_PL_PDP_$($Mode.ToUpper())_PASS snapshot=0 path=79 delay=$delay re=$real"
} finally {
    $udp.Dispose()
}
