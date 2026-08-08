param(
    [string]$LocalIp = '192.168.10.1',
    [string]$BoardIp = '192.168.10.2',
    [int]$Port = 5005,
    [string]$CaptureScript = 'C:\Users\viva\de1soc_uav_channel\probe_analog_udp.ps1'
)

$ErrorActionPreference = 'Stop'
$sequence = [uint16]0
$localEndpoint = New-Object System.Net.IPEndPoint(
    [System.Net.IPAddress]::Parse($LocalIp), 0)
$boardEndpoint = New-Object System.Net.IPEndPoint(
    [System.Net.IPAddress]::Parse($BoardIp), $Port)
$udp = New-Object System.Net.Sockets.UdpClient($localEndpoint)
$udp.Client.ReceiveTimeout = 3000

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

function Copy-Bytes([byte[]]$Source, [byte[]]$Destination, [int]$Offset) {
    [Array]::Copy($Source, 0, $Destination, $Offset, $Source.Length)
}

function Invoke-Control([uint16]$Command, [byte[]]$Payload) {
    $script:sequence = [uint16]($script:sequence + 1)
    $packet = New-Object byte[] (16 + $Payload.Length)
    Copy-Bytes ([Text.Encoding]::ASCII.GetBytes('UAVC')) $packet 0
    Copy-Bytes ([BitConverter]::GetBytes([uint16]1)) $packet 4
    Copy-Bytes ([BitConverter]::GetBytes($Command)) $packet 6
    Copy-Bytes ([BitConverter]::GetBytes($script:sequence)) $packet 8
    Copy-Bytes ([BitConverter]::GetBytes([uint16]$Payload.Length)) $packet 10
    Copy-Bytes ([BitConverter]::GetBytes((Get-Crc32 $Payload))) $packet 12
    if ($Payload.Length -ne 0) { Copy-Bytes $Payload $packet 16 }
    [void]$udp.Send($packet, $packet.Length, $boardEndpoint)
    $sender = New-Object System.Net.IPEndPoint(
        [System.Net.IPAddress]::Any, 0)
    $reply = $udp.Receive([ref]$sender)
    if ($reply.Length -lt 56 -or
        [Text.Encoding]::ASCII.GetString($reply, 0, 4) -ne 'UAVR' -or
        [BitConverter]::ToUInt16($reply, 6) -ne $Command -or
        [BitConverter]::ToUInt16($reply, 8) -ne $script:sequence) {
        throw "Invalid response for control command $Command"
    }
    return [pscustomobject]@{
        DacErrors = [BitConverter]::ToUInt32($reply, 28)
        AdcSamples = [BitConverter]::ToUInt32($reply, 20)
    }
}

function Set-Dac([byte]$Channel, [uint16]$Code) {
    $payload = New-Object byte[] 3
    $payload[0] = $Channel
    Copy-Bytes ([BitConverter]::GetBytes($Code)) $payload 1
    $status = Invoke-Control 11 $payload
    "DAC_SET channel=$Channel code=$Code errors=$($status.DacErrors)"
}

function Capture-Step([byte]$Channel, [uint16]$Code, [string]$Label) {
    Set-Dac $Channel $Code
    [void](Invoke-Control 12 ([byte[]]@()))
    Start-Sleep -Milliseconds 500
    "DAC_STEP label=$Label channel=$Channel code=$Code"
    & $CaptureScript -LocalIp $LocalIp -BoardIp $BoardIp -Port $Port
}

try {
    [void](Invoke-Control 1 ([byte[]](0, 0, 0, 0)))
    Capture-Step 0 4096 'A_LOW'
    Capture-Step 0 57344 'A_HIGH'
    Capture-Step 1 4096 'B_LOW'
    Capture-Step 1 57344 'B_HIGH'
} finally {
    try {
        [void](Invoke-Control 1 ([byte[]](1, 1, 0, 2)))
        'DAC_STEP_ANALOG_MODE_RESTORED'
    } finally {
        $udp.Dispose()
    }
}
