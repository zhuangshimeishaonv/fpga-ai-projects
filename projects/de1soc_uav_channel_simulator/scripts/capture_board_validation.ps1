param(
    [string]$BoardAddress = '192.168.10.2',
    [int]$Port = 5005,
    [string]$OutputDirectory = 'C:\Users\viva\de1soc_uav_channel\validation',
    [string]$SourceQ20File = 'C:\Users\viva\de1soc_uav_channel\source_q20.bin'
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

function Receive-Bulk(
    [System.Net.Sockets.UdpClient]$Client,
    [System.Net.IPEndPoint]$Board,
    [string]$Command,
    [uint16]$ExpectedType
) {
    $request = [Text.Encoding]::ASCII.GetBytes($Command)
    [void]$Client.Send($request, $request.Length, $Board)
    $chunks = @{}
    $packetCount = -1
    [uint32]$session = 0
    $haveSession = $false
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while ($packetCount -lt 0 -or $chunks.Count -ne $packetCount) {
        if ([DateTime]::UtcNow -ge $deadline) {
            throw "Bulk timeout for $Command ($($chunks.Count)/$packetCount packets)"
        }
        try {
            $sender = New-Object System.Net.IPEndPoint(
                [System.Net.IPAddress]::Any, 0)
            [byte[]]$packet = $Client.Receive([ref]$sender)
        } catch [System.Net.Sockets.SocketException] {
            continue
        }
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
        if ($magic -ne 0x43485445 -or $version -ne 1 -or
            $kind -ne $ExpectedType -or $packet.Length -ne 32 + $length) {
            continue
        }
        [byte[]]$body = New-Object byte[] $length
        [Array]::Copy($packet, 32, $body, 0, $length)
        if ((Get-Crc32 $body) -ne $crc) { continue }
        if (-not $haveSession) {
            $session = $packetSession
            $packetCount = $count
            $haveSession = $true
        }
        if ($packetSession -eq $session -and $count -eq $packetCount) {
            $chunks[[int]$index] = [pscustomobject]@{
                Offset = [int]$offset
                Body = $body
            }
        }
    }
    $total = 0
    foreach ($chunk in $chunks.Values) {
        $total = [Math]::Max($total, $chunk.Offset + $chunk.Body.Length)
    }
    [byte[]]$result = New-Object byte[] $total
    foreach ($chunk in $chunks.Values) {
        [Array]::Copy($chunk.Body, 0, $result, $chunk.Offset,
            $chunk.Body.Length)
    }
    return ,$result
}

function Send-Control(
    [System.Net.Sockets.UdpClient]$Client,
    [System.Net.IPEndPoint]$Board,
    [uint16]$Command,
    [uint16]$Sequence,
    [byte[]]$Payload
) {
    $stream = New-Object IO.MemoryStream
    $writer = New-Object IO.BinaryWriter($stream)
    $writer.Write([Text.Encoding]::ASCII.GetBytes('UAVC'))
    $writer.Write([uint16]1)
    $writer.Write($Command)
    $writer.Write($Sequence)
    $writer.Write([uint16]$Payload.Length)
    $writer.Write([uint32](Get-Crc32 $Payload))
    $writer.Write($Payload)
    $packet = $stream.ToArray()
    $writer.Dispose()
    $stream.Dispose()
    [void]$Client.Send($packet, $packet.Length, $Board)

    $deadline = [DateTime]::UtcNow.AddSeconds(3)
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $sender = New-Object System.Net.IPEndPoint(
                [System.Net.IPAddress]::Any, 0)
            [byte[]]$reply = $Client.Receive([ref]$sender)
        } catch [System.Net.Sockets.SocketException] {
            continue
        }
        if ($reply.Length -lt 16) { continue }
        if ([Text.Encoding]::ASCII.GetString($reply, 0, 4) -ne 'UAVR') {
            continue
        }
        $version = [BitConverter]::ToUInt16($reply, 4)
        $replyCommand = [BitConverter]::ToUInt16($reply, 6)
        $replySequence = [BitConverter]::ToUInt16($reply, 8)
        $length = [BitConverter]::ToUInt16($reply, 10)
        $crc = [BitConverter]::ToUInt32($reply, 12)
        if ($reply.Length -ne 16 + $length) { continue }
        [byte[]]$body = New-Object byte[] $length
        [Array]::Copy($reply, 16, $body, 0, $length)
        if ($version -eq 1 -and $replyCommand -eq $Command -and
            $replySequence -eq $Sequence -and (Get-Crc32 $body) -eq $crc) {
            return
        }
    }
    throw "Control timeout for command $Command"
}

$crcCheck = Get-Crc32 ([Text.Encoding]::ASCII.GetBytes('123456789'))
if ($crcCheck -ne [uint32]3421780262) { throw 'CRC32 self-test failed.' }
if (-not (Test-Path -LiteralPath $SourceQ20File)) {
    throw "Missing deterministic source: $SourceQ20File"
}
[byte[]]$sourceBytes = [IO.File]::ReadAllBytes($SourceQ20File)
if ($sourceBytes.Length -ne 512 * 4) {
    throw "Expected 512 Q20 words, got $($sourceBytes.Length / 4)"
}

New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$board = New-Object System.Net.IPEndPoint(
    [System.Net.IPAddress]::Parse($BoardAddress), $Port)
$client = New-Object System.Net.Sockets.UdpClient
$client.Client.ReceiveTimeout = 1000
try {
    [byte[]]$h = Receive-Bulk $client $board 'GET_H' 2
    [byte[]]$d = Receive-Bulk $client $board 'GET_D' 3
    for ($offset = 0; $offset -lt 512; $offset += 128) {
        $count = [Math]::Min(128, 512 - $offset)
        $stream = New-Object IO.MemoryStream
        $writer = New-Object IO.BinaryWriter($stream)
        $writer.Write([uint32]$offset)
        $writer.Write([uint16]$count)
        $writer.Write($sourceBytes, $offset * 4, $count * 4)
        [byte[]]$payload = $stream.ToArray()
        $writer.Dispose()
        $stream.Dispose()
        Send-Control $client $board 15 ([uint16](20 + $offset / 128)) $payload
    }
    [byte[]]$startPayload = @(1, 0, 0, 2)
    Send-Control $client $board 1 10 $startPayload
    [byte[]]$pl = Receive-Bulk $client $board 'GET_PL_CONV' 5
    if ($pl.Length -lt 512 * 2 * 4) {
        throw "Incomplete PL convolution: $($pl.Length) bytes"
    }
    [IO.File]::WriteAllBytes((Join-Path $OutputDirectory 'board_h.bin'), $h)
    [IO.File]::WriteAllBytes((Join-Path $OutputDirectory 'board_d.bin'), $d)
    [IO.File]::WriteAllBytes((Join-Path $OutputDirectory 'board_pl_conv.bin'), $pl)
    "BOARD_CAPTURE_PASS H=$($h.Length) D=$($d.Length) PL=$($pl.Length)"
} finally {
    $client.Dispose()
}
