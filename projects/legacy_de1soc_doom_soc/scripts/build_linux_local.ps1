[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$projectRoot = Split-Path -Parent $PSScriptRoot
$buildRoot = Join-Path $projectRoot 'build\linux-3.12'
$kernelRoot = Join-Path $buildRoot 'linux-socfpga-507abb469931ebf60cc12b48dbd13611c11d2af3'
$configArchive = Join-Path $buildRoot 'config.gz'
$toolchainArchive = Join-Path $buildRoot 'gcc-linaro-arm-linux-gnueabihf-4.8-2013.08_win32.zip'
$toolchainXzArchive = "$toolchainArchive.xz"
$toolchainRoot = Join-Path $buildRoot 'toolchain'
$msysRoot = Join-Path $buildRoot 'msys64'
$bash = Join-Path $msysRoot 'usr\bin\bash.exe'
$outputRoot = Join-Path $buildRoot 'out'
$expectedToolchainMd5 = '5C9540D672CDC62BE24925AC21A8B667'
$expectedToolchainXzMd5 = '7911906DEC4611AD7238B2159AD37246'
$expectedToolchainZipFromXzMd5 = '4732F68DA981C19F69B0CE1FEE4B1E2D'
$localVersion = '-00307-g507abb4-dirty'

foreach ($requiredPath in @($kernelRoot, $configArchive, $bash)) {
    if (-not (Test-Path -LiteralPath $requiredPath)) {
        throw "Required build input is missing: $requiredPath"
    }
}

$archiveReady = Test-Path -LiteralPath $toolchainArchive
if ($archiveReady) {
    $archiveMd5 = (Get-FileHash -Algorithm MD5 -LiteralPath $toolchainArchive).Hash
    $archiveReady = ($archiveMd5 -eq $expectedToolchainMd5 -or
        $archiveMd5 -eq $expectedToolchainZipFromXzMd5)
}
if (-not $archiveReady) {
    if (-not (Test-Path -LiteralPath $toolchainXzArchive)) {
        throw "A complete toolchain ZIP or ZIP.XZ is required under $buildRoot"
    }
    $actualXzMd5 = (Get-FileHash -Algorithm MD5 -LiteralPath $toolchainXzArchive).Hash
    if ($actualXzMd5 -ne $expectedToolchainXzMd5) {
        throw "Linaro ZIP.XZ MD5 mismatch: expected $expectedToolchainXzMd5, got $actualXzMd5"
    }
    $env:MSYSTEM = 'MSYS'
    $env:CHERE_INVOKING = '1'
    $env:DOOMGPU_TOOLCHAIN_XZ = $toolchainXzArchive
    $env:DOOMGPU_TOOLCHAIN_ZIP = $toolchainArchive
    & $bash -lc 'xz -dc "$DOOMGPU_TOOLCHAIN_XZ" > "$DOOMGPU_TOOLCHAIN_ZIP"'
    if ($LASTEXITCODE -ne 0) {
        throw 'Failed to decompress the verified Linaro ZIP.XZ archive'
    }
}

$actualToolchainMd5 = (Get-FileHash -Algorithm MD5 -LiteralPath $toolchainArchive).Hash
if ($actualToolchainMd5 -ne $expectedToolchainMd5 -and
    $actualToolchainMd5 -ne $expectedToolchainZipFromXzMd5) {
    throw "Linaro ZIP MD5 mismatch: got $actualToolchainMd5"
}

$compiler = Get-ChildItem -LiteralPath $toolchainRoot -Recurse -Filter 'arm-linux-gnueabihf-gcc.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $compiler) {
    New-Item -ItemType Directory -Force -Path $toolchainRoot | Out-Null
    Expand-Archive -LiteralPath $toolchainArchive -DestinationPath $toolchainRoot -Force
    $compiler = Get-ChildItem -LiteralPath $toolchainRoot -Recurse -Filter 'arm-linux-gnueabihf-gcc.exe' | Select-Object -First 1
}
if (-not $compiler) {
    throw 'arm-linux-gnueabihf-gcc.exe was not found after extracting the verified archive'
}

$env:MSYSTEM = 'MSYS'
$env:CHERE_INVOKING = '1'

function Convert-ToMsysPath([string]$path) {
    $env:DOOMGPU_CONVERT_PATH = $path
    $converted = & $bash -lc 'cygpath -u "$DOOMGPU_CONVERT_PATH"'
    if ($LASTEXITCODE -ne 0) {
        throw "cygpath failed for $path"
    }
    return $converted.Trim()
}

$kernelMsys = Convert-ToMsysPath $kernelRoot
$configMsys = Convert-ToMsysPath $configArchive
$linuxMsys = Convert-ToMsysPath (Join-Path $projectRoot 'linux')
$compilerDirMsys = Convert-ToMsysPath $compiler.Directory.FullName
$crossPrefix = "$compilerDirMsys/arm-linux-gnueabihf-"

$compilerVersion = & $compiler.FullName --version | Select-Object -First 1
Write-Host "Target compiler: $compilerVersion"

$buildCommand = @"
set -euo pipefail
kernel='$kernelMsys'
linux='$linuxMsys'
cross='$crossPrefix'
gzip -dc '$configMsys' > "`$kernel/.config"
make -C "`$kernel" ARCH=arm CROSS_COMPILE="`$cross" LOCALVERSION='$localVersion' olddefconfig
release=`$(make -s -C "`$kernel" ARCH=arm CROSS_COMPILE="`$cross" LOCALVERSION='$localVersion' kernelrelease)
test "`$release" = '3.12.0-00307-g507abb4-dirty'
make -j`$(nproc) -C "`$kernel" ARCH=arm CROSS_COMPILE="`$cross" LOCALVERSION='$localVersion' HOSTCFLAGS=-fcommon modules_prepare
make -j`$(nproc) -C "`$kernel" M="`$linux" ARCH=arm CROSS_COMPILE="`$cross" LOCALVERSION='$localVersion' KCFLAGS='-marm -march=armv7-a' modules
make -C "`$linux/userspace" clean
make -j`$(nproc) -C "`$linux/userspace" CROSS_COMPILE="`$cross" CFLAGS='-O2 -g -marm -march=armv7-a' LDFLAGS=-static
file "`$linux/doomgpu.ko" "`$linux/userspace/doomgpu-smoke"
strings "`$linux/doomgpu.ko" | grep -F 'vermagic=3.12.0-00307-g507abb4-dirty'
"@

& $bash -lc $buildCommand
if ($LASTEXITCODE -ne 0) {
    throw "ARM Linux build failed with exit code $LASTEXITCODE"
}

New-Item -ItemType Directory -Force -Path $outputRoot | Out-Null
Copy-Item -LiteralPath (Join-Path $projectRoot 'linux\doomgpu.ko') -Destination (Join-Path $outputRoot 'doomgpu.ko') -Force
Copy-Item -LiteralPath (Join-Path $projectRoot 'linux\userspace\doomgpu-smoke') -Destination (Join-Path $outputRoot 'doomgpu-smoke') -Force

Write-Host 'ARM Linux build completed.'
Write-Host "Outputs:"
Write-Host "  $(Join-Path $outputRoot 'doomgpu.ko')"
Write-Host "  $(Join-Path $outputRoot 'doomgpu-smoke')"
Write-Host 'Next: copy both files to the DE1-SoC, load doomgpu.ko with arena_phys=0x3c000000, then run doomgpu-smoke.'
