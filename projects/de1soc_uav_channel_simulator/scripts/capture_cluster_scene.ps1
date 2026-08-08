param(
    [string]$BoardAddress = '192.168.10.2',
    [int]$Port = 5005,
    [string]$OutputFile = 'C:\Users\viva\de1soc_uav_channel\validation\board_cluster_scene.bin'
)

$ErrorActionPreference = 'Stop'

function Get-Crc32([byte[]]$Data) {
    [uint32]$crc = [uint32]::MaxValue
    foreach ($value in $Data) {
        $crc = [uint32]($crc -bxor [uint32]$value)
        for ($bit = 0; $bit -lt 8; $bit++) {
            if (($crc -band 1) -ne 0) {
                $crc = [uint32](($crc -shr 1) -bxor [uint32]3988292384)
            } else {
                $crc = [uint32]($crc -shr 1)
            }
        }
    }
    return [uint32]($crc -bxor [uint32]::MaxValue)
}

$board = [System.Net.IPEndPoint]::new(
    [System.Net.IPAddress]::Parse($BoardAddress), $Port)
$client = [System.Net.Sockets.UdpClient]::new()
$client.Client.ReceiveTimeout = 1000
$request = [Text.Encoding]::ASCII.GetBytes('GET_CLUSTER_SCENE')
[void]$client.Send($request, $request.Length, $board)
$chunks = @{}
$packetCount = -1
[uint32]$session = 0
$deadline = [DateTime]::UtcNow.AddSeconds(15)
try {
    while ($packetCount -lt 0 -or $chunks.Count -ne $packetCount) {
        if ([DateTime]::UtcNow -ge $deadline) {
            throw "Cluster capture timeout ($($chunks.Count)/$packetCount packets)"
        }
        try {
            $sender = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
            [byte[]]$packet = $client.Receive([ref]$sender)
        } catch [System.Net.Sockets.SocketException] { continue }
        if ($packet.Length -lt 32) { continue }
        $magic = [BitConverter]::ToUInt32($packet, 0)
        $version = [BitConverter]::ToUInt16($packet, 4)
        $kind = [BitConverter]::ToUInt16($packet, 6)
        $packetSession = [BitConverter]::ToUInt32($packet, 12)
        $index = [BitConverter]::ToUInt16($packet, 16)
        $count = [BitConverter]::ToUInt16($packet, 18)
        $offset = [BitConverter]::ToUInt32($packet, 20)
        $length = [BitConverter]::ToUInt16($packet, 24)
        $crc = [BitConverter]::ToUInt32($packet, 28)
        if ($magic -ne 0x43485445 -or $version -ne 1 -or $kind -ne 6 -or
            $packet.Length -ne 32 + $length) { continue }
        [byte[]]$body = [byte[]]::new($length)
        [Array]::Copy($packet, 32, $body, 0, $length)
        if ((Get-Crc32 $body) -ne $crc) { continue }
        if ($packetCount -lt 0) {
            $session = $packetSession
            $packetCount = $count
        }
        if ($packetSession -eq $session -and $count -eq $packetCount) {
            $chunks[[int]$index] = [pscustomobject]@{Offset=[int]$offset; Body=$body}
        }
    }
} finally { $client.Dispose() }

$total = 0
foreach ($chunk in $chunks.Values) {
    $total = [Math]::Max($total, $chunk.Offset + $chunk.Body.Length)
}
[byte[]]$result = [byte[]]::new($total)
foreach ($chunk in $chunks.Values) {
    [Array]::Copy($chunk.Body, 0, $result, $chunk.Offset, $chunk.Body.Length)
}
$parent = Split-Path -Parent $OutputFile
New-Item -ItemType Directory -Force -Path $parent | Out-Null
[IO.File]::WriteAllBytes($OutputFile, $result)
"CLUSTER_CAPTURE_PASS bytes=$total packets=$packetCount file=$OutputFile"
