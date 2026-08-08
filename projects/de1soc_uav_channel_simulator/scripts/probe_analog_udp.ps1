param(
    [string]$LocalIp = '192.168.10.1',
    [string]$BoardIp = '192.168.10.2',
    [int]$Port = 5005,
    [int]$TimeoutMilliseconds = 6000
)

$ErrorActionPreference = 'Stop'
$localEndpoint = New-Object System.Net.IPEndPoint(
    [System.Net.IPAddress]::Parse($LocalIp), $Port)
$boardEndpoint = New-Object System.Net.IPEndPoint(
    [System.Net.IPAddress]::Parse($BoardIp), $Port)
$udp = New-Object System.Net.Sockets.UdpClient($localEndpoint)
$udp.Client.ReceiveBufferSize = 4 * 1024 * 1024
$udp.Client.ReceiveTimeout = 250

try {
    $request = [System.Text.Encoding]::ASCII.GetBytes('GET_ADC_SAMPLES')
    [void]$udp.Send($request, $request.Length, $boardEndpoint)
    $packets = @{}
    $session = $null
    $packetCount = $null
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    while ($watch.ElapsedMilliseconds -lt $TimeoutMilliseconds) {
        try {
            $sender = New-Object System.Net.IPEndPoint(
                [System.Net.IPAddress]::Any, 0)
            $datagram = $udp.Receive([ref]$sender)
        } catch [System.Net.Sockets.SocketException] {
            if ($null -ne $packetCount -and
                $packets.Count -eq $packetCount) { break }
            continue
        }
        if ($sender.Address.ToString() -ne $BoardIp -or
            $sender.Port -ne $Port -or $datagram.Length -lt 32) { continue }
        $magic = [BitConverter]::ToUInt32($datagram, 0)
        $version = [BitConverter]::ToUInt16($datagram, 4)
        $type = [BitConverter]::ToUInt16($datagram, 6)
        $headerBytes = [BitConverter]::ToUInt16($datagram, 10)
        $packetSession = [BitConverter]::ToUInt32($datagram, 12)
        $sequence = [BitConverter]::ToUInt16($datagram, 16)
        $total = [BitConverter]::ToUInt16($datagram, 18)
        $offset = [BitConverter]::ToUInt32($datagram, 20)
        $length = [BitConverter]::ToUInt16($datagram, 24)
        if ($magic -ne 0x43485445 -or $version -ne 1 -or $type -ne 7 -or
            $headerBytes -ne 32 -or $datagram.Length -ne 32 + $length) {
            continue
        }
        if ($null -eq $session) {
            $session = $packetSession
            $packetCount = [int]$total
        }
        if ($packetSession -ne $session -or $total -ne $packetCount) {
            continue
        }
        $payload = New-Object byte[] $length
        [Array]::Copy($datagram, 32, $payload, 0, $length)
        $packets[[int]$sequence] = @([int]$offset, $payload)
        if ($packets.Count -eq $packetCount) { break }
    }
    if ($null -eq $packetCount) { throw 'No ADC bulk packets received.' }
    $missing = @(0..($packetCount - 1) |
        Where-Object { -not $packets.ContainsKey($_) })
    if ($missing.Count -ne 0) {
        throw "Missing ADC packets: $($missing -join ',')"
    }
    $totalBytes = 0
    foreach ($item in $packets.Values) {
        $end = $item[0] + $item[1].Length
        if ($end -gt $totalBytes) { $totalBytes = $end }
    }
    $data = New-Object byte[] $totalBytes
    foreach ($item in $packets.Values) {
        [Array]::Copy($item[1], 0, $data, $item[0], $item[1].Length)
    }
    $channels = @(
        (New-Object 'System.Collections.Generic.List[int]'),
        (New-Object 'System.Collections.Generic.List[int]'))
    for ($offset = 0; $offset -lt $data.Length; $offset += 4) {
        $word = [BitConverter]::ToUInt32($data, $offset)
        $channel = ($word -shr 12) -band 7
        if ($channel -le 1) {
            $channels[$channel].Add([int]($word -band 0xFFF))
        }
    }
    "ADC_CAPTURE bytes=$totalBytes packets=$packetCount"
    foreach ($channel in 0..1) {
        $values = $channels[$channel]
        if ($values.Count -eq 0) {
            "ADC$channel count=0"
            continue
        }
        $stats = $values | Measure-Object -Minimum -Maximum -Average
        $sumSquares = 0.0
        foreach ($value in $values) {
            $delta = $value - $stats.Average
            $sumSquares += $delta * $delta
        }
        $std = [Math]::Sqrt($sumSquares / $values.Count)
        $unique = @($values | Sort-Object -Unique).Count
        $firstRecent = [Math]::Max(0, $values.Count - 16)
        $recent = @($values.GetRange($firstRecent,
            $values.Count - $firstRecent)) -join ','
        "ADC$channel count=$($values.Count) min=$($stats.Minimum) " +
            "max=$($stats.Maximum) span=$($stats.Maximum-$stats.Minimum) " +
            "mean=$('{0:F2}' -f $stats.Average) " +
            "std=$('{0:F2}' -f $std) unique=$unique recent=$recent"
    }
} finally {
    $udp.Dispose()
}
