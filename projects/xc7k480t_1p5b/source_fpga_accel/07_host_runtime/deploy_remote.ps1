[CmdletBinding()]
param(
    [string]$RemoteHost = '192.168.1.143',
    [string]$RemoteUser = 'viva',
    [string]$SshKey = (Join-Path $env:USERPROFILE '.ssh\fpga_reboot_ed25519')
)

$ErrorActionPreference = 'Stop'

$here = $PSScriptRoot
$repoRoot = (Resolve-Path (Join-Path $here '..\..')).Path
$modelSource = Join-Path $repoRoot 'tiny_llm\artifacts\int8_export'
$runtimeSource = Join-Path $repoRoot 'fpga_accel\05_runtime\runtime.py'
$hostSource = Join-Path $repoRoot 'fpga_accel\04_host'
$remoteArchive = 'C:/Users/viva/AppData/Local/Temp/llm_runtime_deploy.zip'
$remoteRoot = 'C:\Xilinx\XDMA\llm_runtime'
$pythonRoot = 'C:\Users\viva\AppData\Local\Programs\Python\Python312'
$expectedModelSha256 = 'AA0EB9AB8C9A195A94DDECC9CC05531E75779C5E07B6CB6C095EBD927CB63D21'

function Invoke-NativeChecked {
    param([string]$Program, [string[]]$Arguments)
    Write-Host ('> {0} {1}' -f $Program, ($Arguments -join ' '))
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Program failed with exit code $LASTEXITCODE"
    }
}

foreach ($path in @(
    $SshKey,
    $runtimeSource,
    (Join-Path $here 'hardware_cli.py'),
    (Join-Path $here 'hardware_runtime.py'),
    (Join-Path $here 'run_c0_acceptance.ps1'),
    (Join-Path $modelSource 'manifest.json'),
    (Join-Path $modelSource 'model.bin'),
    (Join-Path $modelSource 'tokenizer.json'),
    (Join-Path $hostSource 'gemv_host.c'),
    (Join-Path $hostSource 'xdma_public.h'),
    (Join-Path $hostSource 'build.bat')
)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Required path does not exist: $path"
    }
}

$actualModelSha256 = (Get-FileHash -LiteralPath (Join-Path $modelSource 'model.bin') -Algorithm SHA256).Hash
if ($actualModelSha256 -ne $expectedModelSha256) {
    throw "model.bin SHA256 mismatch: $actualModelSha256"
}

$stage = Join-Path $env:TEMP ('llm_runtime_' + [guid]::NewGuid().ToString('N'))
$archive = "$stage.zip"
try {
    New-Item -ItemType Directory -Path (Join-Path $stage 'model') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $stage 'test_vector') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $here 'hardware_cli.py') -Destination $stage
    Copy-Item -LiteralPath (Join-Path $here 'hardware_runtime.py') -Destination $stage
    Copy-Item -LiteralPath (Join-Path $here 'run_c0_acceptance.ps1') -Destination $stage
    Copy-Item -LiteralPath $runtimeSource -Destination $stage
    Copy-Item -LiteralPath (Join-Path $hostSource 'gemv_host.c') -Destination $stage
    Copy-Item -LiteralPath (Join-Path $hostSource 'xdma_public.h') -Destination $stage
    Copy-Item -LiteralPath (Join-Path $hostSource 'build.bat') -Destination $stage
    foreach ($name in @('manifest.json', 'model.bin', 'tokenizer.json', 'quant_config.json')) {
        Copy-Item -LiteralPath (Join-Path $modelSource $name) -Destination (Join-Path $stage 'model')
    }
    foreach ($name in @('job.json', 'input_i8.bin', 'expected_i32.bin')) {
        $vectorSource = Join-Path (Join-Path $hostSource 'test_vector') $name
        Copy-Item -LiteralPath $vectorSource -Destination (Join-Path $stage 'test_vector')
    }
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $archive -CompressionLevel Optimal

    Invoke-NativeChecked 'ssh.exe' @(
        '-i', $SshKey, '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10',
        "$RemoteUser@$RemoteHost", 'echo SSH_READY'
    )
    Invoke-NativeChecked 'scp.exe' @(
        '-i', $SshKey, '-o', 'BatchMode=yes', $archive,
        "${RemoteUser}@${RemoteHost}:$remoteArchive"
    )

    $remoteScript = @"
`$ErrorActionPreference = 'Stop'
`$ProgressPreference = 'SilentlyContinue'
`$archive = '$($remoteArchive -replace '/', '\')'
`$destination = '$remoteRoot'
`$pythonRoot = '$pythonRoot'
`$python = Join-Path `$pythonRoot 'python.exe'
`$installer = Join-Path `$env:TEMP 'python-3.12.10-amd64.exe'

if (-not (Test-Path -LiteralPath `$python)) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -Uri 'https://www.python.org/ftp/python/3.12.10/python-3.12.10-amd64.exe' -OutFile `$installer
    `$signature = Get-AuthenticodeSignature -FilePath `$installer
    if (`$signature.Status -ne 'Valid' -or `$signature.SignerCertificate.Subject -notmatch 'Python Software Foundation') {
        throw "Python installer signature validation failed: `$(`$signature.Status)"
    }
    `$process = Start-Process -FilePath `$installer -ArgumentList @(
        '/quiet', 'InstallAllUsers=0', "TargetDir=`$pythonRoot", 'Include_pip=1',
        'Include_test=0', 'PrependPath=0', 'Shortcuts=0'
    ) -Wait -PassThru
    if (`$process.ExitCode -ne 0) {
        throw "Python installer failed with exit code `$(`$process.ExitCode)"
    }
}

`$numpyReady = & `$python -c "import numpy; raise SystemExit(0 if numpy.__version__ == '2.3.4' else 1)" 2>`$null
if (`$LASTEXITCODE -ne 0) {
    & `$python -m pip install --disable-pip-version-check --no-warn-script-location 'numpy==2.3.4'
    if (`$LASTEXITCODE -ne 0) { throw 'NumPy installation failed' }
}

New-Item -ItemType Directory -Path `$destination -Force | Out-Null
Expand-Archive -LiteralPath `$archive -DestinationPath `$destination -Force
Push-Location `$destination
try {
    & .\build.bat
    if (`$LASTEXITCODE -ne 0) { throw 'gemv_host build failed' }
    if (-not (Test-Path -LiteralPath '.\bin\gemv_host.exe')) { throw 'gemv_host.exe is missing' }
    if (-not (Test-Path -LiteralPath 'C:\Xilinx\XDMA\ddr_tool\bin\xdma_ddr.exe')) { throw 'xdma_ddr.exe is missing' }
    `$modelHash = (Get-FileHash -LiteralPath '.\model\model.bin' -Algorithm SHA256).Hash
    if (`$modelHash -ne '$expectedModelSha256') { throw "Remote model SHA256 mismatch: `$modelHash" }
    & `$python .\hardware_cli.py --help
    if (`$LASTEXITCODE -ne 0) { throw 'hardware_cli.py --help failed' }
    `$numpyVersion = & `$python -c 'import numpy; print(numpy.__version__)'
    Write-Output "REMOTE_PYTHON=`$(& `$python --version 2>&1)"
    Write-Output "REMOTE_NUMPY=`$numpyVersion"
    Write-Output "REMOTE_MODEL_SHA256=`$modelHash"
    Write-Output "REMOTE_GEMV_HOST=`$destination\bin\gemv_host.exe"
    Write-Output 'DEPLOYMENT_READY=1'
} finally {
    Pop-Location
}
"@

    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($remoteScript))
    Invoke-NativeChecked 'ssh.exe' @(
        '-i', $SshKey, '-o', 'BatchMode=yes', "$RemoteUser@$RemoteHost",
        "powershell.exe -NoProfile -EncodedCommand $encoded"
    )
} finally {
    if (Test-Path -LiteralPath $archive) {
        Remove-Item -LiteralPath $archive -Force
    }
    if (Test-Path -LiteralPath $stage) {
        $resolvedStage = (Resolve-Path -LiteralPath $stage).Path
        $resolvedTemp = (Resolve-Path -LiteralPath $env:TEMP).Path
        if (-not $resolvedStage.StartsWith($resolvedTemp, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Refusing to remove staging path outside TEMP: $resolvedStage"
        }
        Remove-Item -LiteralPath $resolvedStage -Recurse -Force
    }
}

Write-Host 'Deployment finished. No bitstream was programmed and no reboot was requested.'
