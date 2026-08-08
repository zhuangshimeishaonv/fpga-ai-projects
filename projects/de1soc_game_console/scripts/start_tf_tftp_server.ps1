param(
    [string]$DeployDir = 'C:\Users\viva\de1soc_tf_provision',
    [string]$BindAddress = '192.168.1.2',
    [int]$Port = 69
)

$ErrorActionPreference = 'Stop'

$server = Join-Path $DeployDir 'tftp_read_server.py'
$root = Join-Path $DeployDir 'tftp'
$stdout = Join-Path $DeployDir 'tftp.stdout.log'
$stderr = Join-Path $DeployDir 'tftp.stderr.log'
$pidFile = Join-Path $DeployDir 'tftp.pid'

foreach ($path in @($server, $root)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Missing TFTP input: $path"
    }
}

$existing = Get-NetUDPEndpoint -LocalPort $Port -ErrorAction SilentlyContinue |
    Where-Object { $_.LocalAddress -in @($BindAddress, '0.0.0.0', '::') }
if ($existing) {
    throw "UDP port $Port is already in use on $BindAddress"
}

$python = (Get-Command py.exe -ErrorAction Stop).Source
$arguments = @(
    '-3',
    '-u',
    $server,
    '--root', $root,
    '--bind', $BindAddress,
    '--port', $Port
)
$process = Start-Process -FilePath $python -ArgumentList $arguments `
    -WorkingDirectory $DeployDir -WindowStyle Hidden -PassThru `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr

Start-Sleep -Seconds 2
if ($process.HasExited) {
    $details = if (Test-Path -LiteralPath $stderr) {
        Get-Content -LiteralPath $stderr -Raw
    } else {
        'no error log'
    }
    throw "TFTP server exited immediately: $details"
}

$process.Id | Out-File -LiteralPath $pidFile -Encoding ascii
"TF_TFTP_SERVER_PASS pid=$($process.Id) bind=${BindAddress}:$Port root=$root"
